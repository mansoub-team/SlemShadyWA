import AskChatsCore
import Foundation

/// Asking the app how the numbers stand and to bring them up to date.
struct SyncOperations: Sendable {
    let context: ToolContext
    private var link: AppLink { AppLink(context: context) }

    /// The longest one tool call waits, under the time agents allow a tool.
    static let longestAgentWait = 50

    // MARK: Status

    func status() async throws -> Reply {
        var app: AppStatus?
        var problem: String?
        do {
            app = try await link.request(.status, NoParameters(), as: AppStatus.self)
        } catch let error as ToolError where error.code == .unreachable {
            problem = error.message
        }
        let book = try NumberBook.archived(context)
        let numbers = app?.numbers ?? book.entries.map {
            NumberStatus(account: $0.account, label: $0.label, mode: $0.mode, chats: 0, messages: 0, lastSyncAt: $0.lastSyncAt, sources: [])
        }
        // Only the archive can count when the app is not there to say.
        var counted: [AccountSummary] = []
        if app == nil, context.hasArchive { counted = try context.openStore().accounts() }
        func caughtUp(_ account: AccountID) -> Date? { book.entries.first { $0.account == account }?.caughtUpAt }
        var data: Fields = [
            "app": .string(app == nil ? "not_reachable" : "running"),
            "archive_exists": .bool(context.hasArchive),
            "numbers": .array(numbers.map { number in
                let archived = counted.first { $0.id == number.account }
                return .record([
                    "number": .string(number.account.rawValue), "label": .text(number.label), "mode": .string(number.mode.rawValue),
                    "chats": .int(archived?.chatCount ?? number.chats), "messages": .int(archived?.messageCount ?? number.messages),
                    "last_sync_at": number.lastSyncAt.map { .string(context.stamp($0)) } ?? .string("never"),
                    "caught_up_at": caughtUp(number.account).map { .string(context.stamp($0)) } ?? .string("unknown"),
                    "up_to_date_then": number.lastSyncAt.map { last in .bool(caughtUp(number.account).map { $0 >= last } ?? false) },
                    "sources": app == nil ? nil : .array(number.sources.map(source)),
                ])
            }),
        ]
        data["app_problem"] = .text(problem)
        if let app {
            data["app_version"] = .string(app.version)
            data["open_questions"] = .int(app.openQuestions)
            if let waiting = app.waiting, !waiting.isEmpty { data["waiting_for_owner"] = .array(waiting.map { question($0, book) }) }
            data["numbers_not_added"] = app.numbersToAdd.map { .int($0) }
            data["unreadable_sources"] = .array(app.unknownSources.map(source))
        }
        var summary = numbers.isEmpty
            ? "No WhatsApp number yet. The owner adds one in AskChats with Add Number."
            : "\(numbers.count) number\(numbers.count == 1 ? "" : "s")."
        if !numbers.isEmpty, let more = app?.numbersToAdd, more > 0 {
            summary += " \(more) more on this Mac, which the owner can add in AskChats."
        }
        let behind = numbers.filter { number in number.lastSyncAt.map { last in caughtUp(number.account).map { $0 < last } ?? true } ?? false }
        if !behind.isEmpty {
            summary += " \(behind.count) had not caught up with WhatsApp at the last sync, so newer messages may be missing."
        }
        if let open = app?.openQuestions, open > 0 { summary += " \(open) question(s) wait for the owner's click in AskChats." }
        if let problem { summary += " \(problem)" }
        return Reply(data: data, summary: summary, lines: Self.statusLines(data))
    }

    private func source(_ source: SourceStatus) -> JSONValue {
        .record(["name": .string(source.name), "ready": .bool(source.isReady), "needs": .text(source.needs)])
    }

    private func question(_ question: WaitingQuestion, _ book: NumberBook) -> JSONValue {
        .record([
            "number": .string(question.account.rawValue), "label": .text(book.label(question.account)),
            "asks": .string(question.kind.rawValue), "messages": question.messages.map { .int($0) },
        ])
    }

    private static func line(_ source: JSONValue) -> String {
        let state = source["ready"]?.flag == true ? "ready" : Terminal.field(source, "needs") ?? "not ready"
        return "    \(Terminal.field(source, "name") ?? "source"): \(state)"
    }

    private static func statusLines(_ data: Fields) -> [String] {
        let waiting = (data["waiting_for_owner"]?.list ?? []).map { question in
            Terminal.join([
                "Waiting for a click in AskChats:", Terminal.field(question, "asks"), Terminal.field(question, "label"),
                Terminal.field(question, "number"), Terminal.field(question, "messages").map { "\($0) messages" },
            ])
        }
        let unreadable = (data["unreadable_sources"]?.list ?? []).map(line)
        return waiting + (data["numbers"]?.list ?? []).flatMap { number in
            let head = Terminal.join([
                Terminal.field(number, "number"), Terminal.field(number, "label"),
                "mode \(Terminal.field(number, "mode") ?? "ask")", "\(Terminal.field(number, "messages") ?? "0") messages",
                "last sync \(Terminal.time(number, "last_sync_at") ?? "never")",
                number["up_to_date_then"]?.flag == false ? "(not caught up)" : nil,
            ])
            return [head] + (number["sources"]?.list ?? []).map(line)
        } + (unreadable.isEmpty ? [] : ["Found, but the number cannot be read:"] + unreadable)
    }

    // MARK: Sync

    func sync(_ arguments: Arguments, waitByDefault: Int, longest: Int) async throws -> Reply {
        let typed = try arguments.strings("numbers")
        let wait = try arguments.count("wait_seconds", default: waitByDefault, in: 0...longest)
        // Starting the app counts against the time the caller waits.
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(wait)
        let accounts = typed.isEmpty ? nil : try await resolve(typed)
        var answer = try await link.request(.sync, SyncCommand(accounts: accounts), as: SyncAnswer.self)
        let asked = Set(answer.numbers.map(\.account))
        while answer.numbers.contains(where: { Self.isBusy($0.state) }), clock.now < deadline {
            try await Task.sleep(for: context.pollEvery)
            var next = try await link.request(.syncStatus, NoParameters(), as: SyncAnswer.self, launching: false)
            next.numbers = next.numbers.filter { asked.contains($0.account) }
            // A number the app no longer lists was refused in the app.
            answer = next
        }
        if asked.isEmpty {
            return Reply(data: ["numbers": .array([]), "running": .bool(false)],
                         summary: "No number to sync. Open AskChats and connect a WhatsApp number.")
        }
        return try report(answer)
    }

    func syncStatus(_ arguments: Arguments) async throws -> Reply {
        let typed = try arguments.strings("numbers")
        let wanted = typed.isEmpty ? nil : try await resolve(typed, launching: false)
        var answer: SyncAnswer
        do {
            answer = try await link.request(.syncStatus, NoParameters(), as: SyncAnswer.self, launching: false)
        } catch LinkError.notRunning {
            let book = try NumberBook.archived(context)
            let fresh = Freshness.of(book, nil, context)
            return Reply(
                data: ["running": .bool(false), "numbers": .array([]), "data_as_of": fresh.data],
                summary: "AskChats is not running, so no sync is in progress. \(fresh.sentence)")
        }
        if let wanted { answer.numbers = answer.numbers.filter { wanted.contains($0.account) } }
        if answer.numbers.isEmpty {
            let fresh = Freshness.of(try NumberBook.archived(context), nil, context)
            return Reply(
                data: ["running": .bool(answer.isRunning), "numbers": .array([]), "data_as_of": fresh.data],
                summary: "No sync has been asked for since AskChats opened. \(fresh.sentence)")
        }
        return try report(answer)
    }

    /// Labels and last digits, looked up in the archive first and then among what the app found.
    private func resolve(_ typed: [String], launching: Bool = true) async throws -> [AccountID] {
        var book = try NumberBook.archived(context)
        var asked = false
        var found: [AccountID] = []
        for query in typed {
            var account = try book.find(query)
            if account == nil, !asked, launching {
                asked = true
                let status = try await link.request(.status, NoParameters(), as: AppStatus.self)
                for number in status.numbers where !book.entries.contains(where: { $0.account == number.account }) {
                    book.entries.append(.init(account: number.account, label: number.label, mode: number.mode))
                }
                account = try book.find(query)
            }
            found.append(try account ?? NumberBook.whole(query) ?? book.resolve(query))
        }
        return found
    }

    private static func isBusy(_ state: SyncProgress) -> Bool {
        switch state {
        case .waiting, .running: true
        default: false
        }
    }

    private func report(_ answer: SyncAnswer) throws -> Reply {
        // Also for a number that was not synced now: its answers come from that earlier time.
        let book = try NumberBook.archived(context)
        let numbers = answer.numbers.map { number in
            let last = book.entries.first { $0.account == number.account }?.lastSyncAt
            return describe(number).merging(.object(["last_sync_at": .string(last.map(context.stamp) ?? "never")]))
        }
        let busy = answer.numbers.filter { Self.isBusy($0.state) }.count
        let needsYes = answer.numbers.contains { $0.state == .needsYes }
        let failed = answer.numbers.contains { if case .failed = $0.state { true } else { false } }
        var parts: [String] = []
        if busy > 0 { parts.append("Still syncing \(busy) number(s). Call sync_status again in a while; the archive is not final yet.") }
        if needsYes { parts.append("The owner must say yes in the AskChats app before that number is read. Nothing was read from it.") }
        if failed { parts.append("At least one sync failed; the reason and the next step are given.") }
        let off = answer.numbers.filter { $0.state == .off }.count
        if off > 0 { parts.append("\(off) number(s) are set to never and were not read.") }
        if answer.numbers.contains(where: { if case .done = $0.state { true } else { false } }), busy == 0, !needsYes, !failed {
            parts.insert("Sync finished.", at: 0)
        }
        return Reply(
            data: ["running": .bool(busy > 0), "numbers": .array(numbers)], summary: parts.joined(separator: " "),
            lines: numbers.map { number in
                Terminal.join([
                    Terminal.field(number, "number"), Terminal.field(number, "label"), Terminal.field(number, "explanation", limit: 600),
                ])
            },
            outcome: failed ? .syncFailed : needsYes ? .waitingForUser : .ok)
    }

    private func describe(_ number: NumberSync) -> JSONValue {
        var fields: Fields = ["number": .string(number.account.rawValue)]
        fields["label"] = .text(number.label)
        let state: String
        let explanation: String
        switch number.state {
        case .waiting:
            (state, explanation) = ("waiting", "Waiting for its turn.")
        case .running(let step):
            (state, explanation) = ("running", Self.words(step))
            func progress(_ phase: String, _ done: Int, _ total: Int) {
                fields["phase"] = .string(phase)
                fields["completed"] = .int(done)
                fields["total"] = .int(total)
                if total > 0 {
                    fields["phase_percent"] = .int(Int(min(100, max(0, Double(done) * 100 / Double(total)))))
                }
            }
            switch step {
            case .readingMessages(let done, let total): progress("messages", done, total)
            case .savingFiles(let done, let total): progress("files", done, total)
            case .readingPictures(let done, let total): progress("pictures", done, total)
            default: break
            }
        case .needsYes:
            (state, explanation) = ("needs_yes_in_app", "Waiting for the owner's yes in the AskChats app. Nothing read yet.")
        case .off:
            (state, explanation) = ("off", "This number is set to never sync.")
        case .failed(let reason):
            (state, explanation) = ("failed", "Failed. \(reason)")
        case .done(let report):
            state = "done"
            var words = "Done: \(report.messages.added) new, \(report.messages.updated) updated"
            if report.messages.keptAfterDeletion > 0 {
                words += ", \(report.messages.keptAfterDeletion) deleted in WhatsApp but kept here"
            }
            if report.isUpToDate {
                words += ". Up to date."
            } else if report.isConfirmed {
                words += ". WhatsApp was still receiving from the phone, so newer messages may be missing."
            } else {
                words += ". AskChats cannot tell whether the WhatsApp app was connected, so this is only up to its "
                    + "newest message and newer messages may be missing."
            }
            if report.filesMissing > 0 {
                words += " \(report.filesMissing) file(s) could not be saved: WhatsApp no longer has them, or they are too large."
            }
            if report.filesWaiting > 0 {
                words += " \(report.filesWaiting) older file(s) are not saved yet; each sync saves some more."
            }
            explanation = words
            fields["source"] = .string(report.source)
            fields["finished_at"] = .string(context.stamp(report.finishedAt))
            fields["newest_message_at"] = report.newestMessageAt.map { .string(context.stamp($0)) }
            fields["up_to_date"] = .bool(report.isUpToDate)
            fields["new_messages"] = .int(report.messages.added)
            fields["updated_messages"] = .int(report.messages.updated)
            fields["kept_after_deletion"] = .int(report.messages.keptAfterDeletion)
            fields["files_saved"] = .int(report.filesSaved)
            fields["files_missing"] = .int(report.filesMissing)
            fields["files_waiting"] = .int(report.filesWaiting)
            fields["pictures_read"] = .int(report.picturesRead)
            if !report.notes.isEmpty { fields["notes"] = .array(report.notes.map { .string($0) }) }
        }
        fields["state"] = .string(state)
        fields["explanation"] = .string(explanation)
        return .object(fields)
    }

    private static func words(_ step: SyncStep?) -> String {
        switch step {
        case nil: "Starting."
        case .openingWhatsApp: "Opening WhatsApp to get the latest messages."
        case .waitingForWhatsApp: "Waiting for WhatsApp to connect."
        case .receivingMessages: "WhatsApp is receiving messages from the phone."
        case .checkingForMore: "Checking that nothing new is still arriving."
        case .readingMessages(let done, let total): "Reading messages: \(done) of \(total)."
        case .savingFiles(let done, let total):
            "The messages are stored and can be read now. Saving files: \(done) of \(total)."
        case .readingPictures(let done, let total):
            "Finished with WhatsApp. Reading the words in pictures: \(done) of \(total)."
        }
    }
}
