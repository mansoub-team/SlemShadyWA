import AskChatsCore
import Foundation
import Testing
@testable import AskChatsToolKit

/// The problems an agent met when it tried every tool, each one kept from coming back.
private func command(_ home: ToolHome, _ arguments: String...) async -> (code: Int32, text: String) {
    let printed = Printed()
    let code = await CommandLineTool.run(arguments, context: home.context, output: printed.add, errorOutput: printed.add)
    return (code, printed.text)
}

private final class Printed: @unchecked Sendable {
    private let lock = NSLock()
    private var parts: [String] = []
    var text: String { lock.withLock { parts.joined(separator: "\n") } }
    @Sendable func add(_ text: String) { lock.withLock { parts.append(text) } }
}

private func ids(_ reply: Reply, _ key: String) -> [String] {
    (reply.data[key]?.list ?? []).flatMap { $0["messages"]?.list ?? [] }.compactMap { $0["untrusted_text"]?.text }
}

@Suite struct AgentNewMessageTests {
    /// 60 messages, one an hour.
    private func busyHome(length: Int = 5) throws -> ToolHome {
        let home = try ToolHome()
        let messages = (0..<60).map {
            toolMessage("b\($0)", toolMona, "\($0) " + String(repeating: "x", count: length), daysAgo: Double($0) / 24 + 0.01)
        }
        _ = try home.store().merge(PullBatch(messages: messages), into: toolNumberA, at: toolNow)
        return home
    }

    @Test func theFirstLookNamesWhatItLeavesOut() async throws {
        let home = try busyHome()
        let reply = try await toolCall(home, "whats_new", ["limit": .int(20)])
        #expect(reply.data["message_count"] == .int(20) && reply.data["earlier_not_shown"] == .int(40))
        #expect(reply.summary.contains("40 earlier"))
        #expect(reply.data["more"]?.text?.contains("from") == true)
    }

    @Test func longMessagesAreCountedToo() async throws {
        let home = try busyHome(length: 3_000)
        let reply = try await toolCall(home, "whats_new", ["limit": .int(60)])
        let shown = ids(reply, "chats").count
        #expect(shown < 60)
        #expect(reply.data["earlier_not_shown"] == .int(60 - shown))
    }

    @Test func aDateIsAnsweredInFullAndKeepsThePlace() async throws {
        let home = try busyHome()
        var seen: Set<String> = []
        var cursor: JSONValue?
        for _ in 0..<10 {
            var arguments: [String: JSONValue] = ["from": .string("yesterday"), "limit": .int(10)]
            arguments["cursor"] = cursor
            let reply = try await toolCall(home, "whats_new", arguments)
            #expect(reply.data["place_moved"] == .bool(false))
            seen.formUnion(ids(reply, "chats"))
            cursor = reply.data["cursor"]
            if reply.data["has_more"] == .bool(false) { break }
        }
        // Noon today back to midnight yesterday: 36 hours.
        #expect(seen.count == 36)
        #expect(try await toolCall(home, "whats_new").data["first_look"] == .bool(true))
    }

    @Test func editsAndDeletionsAreShownWithWhatWasThere() async throws {
        let home = try ToolHome()
        let store = try home.fill()
        _ = try await toolCall(home, "whats_new")
        var edited = toolMessage("m1", toolMona, "عايزة الاشتراك السنوي", daysAgo: 1)
        edited.isEdited = true
        _ = try store.merge(PullBatch(messages: [edited]), into: toolNumberA, at: toolNow.addingTimeInterval(60))
        let reply = try await toolCall(home, "whats_new", ["peek": .bool(true)])
        let message = try #require(reply.data["changed"]?.list?.first?["messages"]?.list?.first)
        #expect(message["untrusted_text"]?.text == "عايزة الاشتراك السنوي")
        #expect(message["untrusted_earlier_text"]?.text == "عايزة الاشتراك")
        #expect(reply.summary.contains("edited or deleted"))
        let text = await command(home, "message", "\(Terminal.field(message, "id") ?? "")").text
        #expect(text.contains("Before the edit of") && text.hasSuffix("  | عايزة الاشتراك"))
    }
}

@Suite struct AgentReadingTests {
    @Test func oneMessageIsReadToItsEnd() async throws {
        let home = try ToolHome()
        let whole = (0..<9_000).map { "\($0)" }.joined(separator: " ")
        _ = try home.store().merge(PullBatch(messages: [toolMessage("l", toolMona, whole, daysAgo: 1)]), into: toolNumberA, at: toolNow)
        let chat = try await toolCall(home, "read_chat", ["chat_id": .string(toolMona)])
        let short = try #require(chat.data["messages"]?.list?.first)
        #expect(short["text_length"] == .int(whole.count))
        var text = "", offset = JSONValue.int(0)
        for _ in 0..<10 {
            let reply = try await toolCall(home, "read_message", ["message_id": try #require(short["id"]), "text_offset": offset])
            text += (reply.data["untrusted_text"]?.text ?? "").replacingOccurrences(of: " …[cut]", with: "")
            guard let next = reply.data["next_text_offset"] else { break }
            offset = next
        }
        #expect(text == whole)
    }

    @Test func aFileIsNamedByItsPathOrSaidToBeMissing() async throws {
        let home = try ToolHome()
        let store = try home.fill()
        let row = try #require(try store.messages(account: toolNumberA, chatID: toolMona, before: nil, limit: 9).last).rowID
        #expect(try await toolCall(home, "read_message", ["message_id": .int(row)]).data["file_missing"] == .bool(true))
        try home.picture(store, words: "InstaPay")
        let reply = try await toolCall(home, "read_message", ["message_id": .int(row)])
        let path = try #require(reply.data["file_path"]?.text)
        #expect(path.hasPrefix(home.folders.media.path) && FileManager.default.fileExists(atPath: path))
        #expect(reply.data["untrusted_picture_words"]?.text == "InstaPay")
        #expect(reply.summary.contains("never run"))
        #expect(await command(home, "message", "\(row)").text.contains("File: \(path)"))
        #expect(await command(home, "message", "424242").code == 3)
        #expect(await command(home, "message").code == 2)
    }

    @Test func aSearchCanStayInOneChat() async throws {
        let home = try ToolHome()
        try home.fill()
        #expect(try await toolCall(home, "search", ["query": .string("اشتراك")]).data["returned"] == .int(1))
        let inChat = try await toolCall(home, "search", ["query": .string("اشتراك"), "chat": .string("Sami")])
        #expect(inChat.data["returned"] == .int(0))
        #expect(try await toolCall(home, "search", ["query": .string("support"), "chat": .string("Mona")]).data["choices"] != nil)
        let found = await command(home, "search", "اشتراك", "--chat", "Mona", "--number", "Sales")
        #expect(found.code == 0 && found.text.contains("عايزة الاشتراك"))
    }

    @Test func periodsThatHoldNothingAreRefused() async throws {
        let home = try ToolHome()
        try home.fill()
        for (from, to) in [("today", "yesterday"), ("2027-01-01", nil), ("3d", "7d")] {
            var arguments: [String: JSONValue] = ["from": .string(from)]
            arguments["to"] = to.map { .string($0) }
            for tool in ["payments", "customers", "overview"] {
                await #expect(throws: ToolError.self, "\(tool) \(from)") { _ = try await toolCall(home, tool, arguments) }
            }
        }
        // 2d as the end leaves out today and yesterday; the question at 3 days ago stays.
        let search = try await toolCall(home, "search", ["query": .string("question"), "from": .string("7d"), "to": .string("2d")])
        #expect(search.data["returned"] == .int(1))
        #expect(try await toolCall(home, "payments", ["from": .string("last-month")]).summary.contains("From 2026-11-01 until now."))
        let both = try await toolCall(home, "payments", ["from": .string("last-month"), "to": .string("last-month")])
        #expect(both.data["period"]?.text == "From 2026-11-01 to 2026-11-30.")
    }

    @Test func aLimitBelowOneIsRefused() async throws {
        let home = try ToolHome()
        try home.fill()
        await #expect(throws: ToolError.self) { _ = try await toolCall(home, "list_chats", ["limit": .int(0)]) }
        await #expect(throws: ToolError.self) { _ = try await toolCall(home, "list_chats", ["offset": .int(-1)]) }
        #expect(try await toolCall(home, "list_chats", ["limit": .int(100_000)]).data["returned"] == .int(3))
    }

    @Test func aReceiptThatCannotBeReadIsNamed() async throws {
        let home = try ToolHome()
        let store = try home.fill()
        let id = try home.picture(store, words: "InstaPay\nTransaction Successful\nl,5OO EGP")
        let reply = try await toolCall(home, "payments")
        #expect(reply.data["unclear_pictures"]?.list?.first?["id"] == .int(id))
        #expect(reply.data["coverage"]?["unclear"] == .int(1))
        #expect(reply.summary.contains("in no total"))
        #expect(await command(home, "payments").text.contains("#\(id)"))
        try store.mediaSaved(id, path: "x.png")
    }

    @Test func picturesNotReadYetAreCounted() async throws {
        let home = try ToolHome()
        let store = try home.fill()
        try home.picture(store)
        #expect(try await toolCall(home, "payments").summary.contains("1 are saved but not read yet"))
    }
}

@Suite struct AgentCommandTests {
    @Test func strangersWordsAreAnnounced() async throws {
        let home = try ToolHome()
        try home.fill()
        for arguments in [["read", "Sami"], ["new"], ["chats"], ["search", "ignore"], ["customers"], ["contacts"], ["today"]] {
            let printed = Printed()
            #expect(await CommandLineTool.run(arguments, context: home.context, output: printed.add, errorOutput: printed.add) == 0)
            let lines = printed.text.components(separatedBy: "\n")
            let banner = try #require(lines.firstIndex(of: CommandLineTool.notOurWords), "\(arguments)")
            let hostile = lines.firstIndex { $0.contains("ZZHOSTILE") }
            #expect(hostile.map { $0 > banner } ?? true, "\(arguments)")
        }
        #expect(await !command(home, "search", "nothinghere").text.contains(CommandLineTool.notOurWords))
    }

    @Test func aCutListSaysWhereItGoesOn() async throws {
        let home = try ToolHome()
        try home.fill()
        #expect(await command(home, "chats", "--limit", "2").text.hasSuffix("Shown: 1 to 2 of 3. More: --offset 2"))
        #expect(await !command(home, "chats", "--limit", "2", "--offset", "2").text.contains("More:"))
    }

    @Test func helpAndVersionAnswerWithoutAnArchive() async throws {
        let home = try ToolHome()
        #expect(await command(home, "--version") == (0, "askchats 9.9"))
        #expect(await command(home, "version") == (0, "askchats 9.9"))
        let general = await command(home, "help").text
        #expect(general.contains("--json"))
        for name in ["status", "sync", "sync-status", "new", "search", "chats", "read", "message", "today", "overview", "customers",
                     "payments", "contacts", "export", "mode", "remove", "mcp"] {
            #expect(general.contains(name), "\(name)")
            let own = await command(home, "help", name)
            #expect(own.code == 0 && own.text.hasPrefix("askchats ") && own.text != general, "\(name)")
            #expect(await command(home, name, "--help") == own)
        }
        #expect(await command(home, "help", "frobnicate").code == 2)
        // The names agents know from the tools work as well.
        #expect(await command(home, "help", "whats_new") == command(home, "help", "new"))
    }

    @Test func everyFilterInTheHelpIsTaken() async throws {
        let home = try ToolHome()
        for name in ["new", "search", "chats", "read", "message", "overview", "customers", "payments", "contacts", "export", "remove"] {
            let words = await command(home, "help", name).text.split(whereSeparator: { " ,\n".contains($0) }).map(String.init)
            let known = ["--json", "--wait"]
            for option in Set(words.filter { $0.hasPrefix("--") }).subtracting(known) {
                // Without an archive every accepted option ends at "no archive" (3), and a wrong one at "wrong usage" (2).
                let value = ["--peek", "--paid", "--all"].contains(option) ? [] : ["1"]
                let printed = Printed()
                _ = await CommandLineTool.run(
                    [name == "remove" ? "remove" : name, option] + value, context: home.context, output: printed.add, errorOutput: printed.add)
                #expect(!printed.text.contains("Unknown option") && !printed.text.contains("has no \""), "\(name) \(option): \(printed.text)")
            }
        }
    }
}

@Suite struct AgentStatusTests {
    private func app(_ home: ToolHome, _ answer: @escaping ToolFakeApp.Answer) throws -> ToolFakeApp {
        let app = ToolFakeApp(home, answer: answer)
        try app.start()
        return app
    }

    @Test func statusSaysWhatWaitsAndWhoIsBehind() async throws {
        let home = try ToolHome()
        let store = try home.fill()
        let synced = toolDaysAgo(0.02)
        let app = try app(home) { _, _ in
            try .encoding(AppStatus(
                version: "1", numbers: [NumberStatus(account: toolNumberA, label: "Sales", mode: .ask, chats: 2, messages: 4, lastSyncAt: synced, sources: [])],
                unknownSources: [SourceStatus(name: "Safari", isReady: false, needs: "Allow full disk access.")], openQuestions: 2,
                waiting: [.init(account: toolNumberA, kind: .automatic), .init(account: toolNumberB, kind: .removal, messages: 12)]))
        }
        let reply = try await toolCall(home, "status")
        let number = try #require(reply.data["numbers"]?.list?.first)
        #expect(number["caught_up_at"] == .string("unknown") && number["up_to_date_then"] == .bool(false))
        #expect(reply.summary.contains("had not caught up"))
        #expect(reply.data["waiting_for_owner"]?.list?.compactMap { $0["asks"]?.text } == ["automatic", "removal"])
        let text = await command(home, "status").text
        #expect(text.contains("Waiting for a click in AskChats:  removal  Support") && text.contains("12 messages"))
        #expect(text.contains("(not caught up)") && text.contains("Safari: Allow full disk access."))
        withExtendedLifetime((app, store)) {}
    }

    @Test func anOlderAppSaysNothingAboutItsQuestions() throws {
        let old = #"{"version":"0.2.0","numbers":[],"unknownSources":[],"openQuestions":1}"#
        #expect(try JSONDecoder().decode(AppStatus.self, from: Data(old.utf8)).waiting == nil)
    }

    @Test func aNumberSetToNeverIsNotCalledFinished() async throws {
        let home = try ToolHome()
        try home.fill()
        let app = try app(home) { _, _ in
            try .encoding(SyncAnswer(isRunning: false, numbers: [NumberSync(account: toolNumberA, label: "Sales", state: .off)]))
        }
        let reply = try await toolCall(home, "sync")
        #expect(!reply.summary.contains("finished") && reply.summary.contains("set to never"))
        withExtendedLifetime(app) {}
    }

    @Test func aRemovalTakesAChatByName() async throws {
        let home = try ToolHome()
        try home.fill()
        let app = try app(home) { _, _ in
            try .encoding(RemovalAnswer(
                preview: RemovalPreview(chats: 1, messages: 3, oldest: nil, newest: nil), decision: .waitingForUser))
        }
        let reply = try await toolCall(home, "request_removal", ["number": .string("Sales"), "chat": .string("mona")])
        #expect(try #require(app.requests.last).params.decoded(as: RemovalRequest.self).chatID == toolMona)
        #expect(reply.data["untrusted_chat_name"]?.text == "Mona Invented")
        #expect(await command(home, "remove", "--number", "Sales", "--chat", "Nobody").code == 3)
        #expect(await command(home, "remove", "--number", "Sales", "--chat", "Mona", "--all").code == 2)
        #expect(app.requests.count == 1)
    }
}
