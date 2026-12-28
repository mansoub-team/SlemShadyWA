import AskChatsCore
import Foundation

/// Searching, listing and reading chats, and one message in full.
struct ChatOperations: Sendable {
    let context: ToolContext

    // MARK: Search

    func search(_ arguments: Arguments) throws -> Reply {
        let store = try context.openStore()
        let book = try NumberBook.of(store)
        var account = try context.account(arguments, book)
        var chatID: String?
        if try arguments.string("chat_id") ?? arguments.string("chat") != nil {
            switch try choose(store, book, arguments) {
            case .several(let reply): return reply
            case .one(let number, let chat): (account, chatID) = (number, chat.id)
            }
        }
        let query = try arguments.required("query")
        let period = try Period.read(arguments, context)
        let limit = try arguments.count("limit", default: 20, in: 1...100)
        let offset = try arguments.offset
        let wanted = offset + limit + 1
        let hits = try store.search(query, account: account, chatID: chatID, from: period.from, to: period.to, limit: wanted)
        let slice = try Slice.take(total: hits.count, offset: offset, limit: limit) { index in
            let hit = hits[index]
            return .record([
                "number": .string(hit.account.rawValue), "label": .text(book.label(hit.account)), "chat_id": .string(hit.chat.id),
                "untrusted_chat_name": .untrusted(hit.chat.name, limit: 120),
            ]).merging(try message(store, hit.message, in: hit.chat, textLimit: 600))
        }
        let fresh = Freshness.of(book, account, context)
        var data = slice.paging(total: hits.count < wanted ? hits.count : nil)
        data["results"] = .array(slice.items)
        data["data_as_of"] = fresh.data
        let summary = slice.items.isEmpty
            ? "Nothing found. Try another word or spelling: names and Arabic words are matched as written. \(fresh.sentence)"
            : "\(slice.items.count) match(es), newest first.\(slice.hasMore ? " There is more." : "") \(fresh.sentence)"
        return Reply(data: data, summary: summary, lines: slice.items.flatMap { item in
            [Terminal.join([
                Terminal.field(item, "label") ?? Terminal.field(item, "number"), Terminal.field(item, "untrusted_chat_name"),
                Terminal.field(item, "chat_id"),
            ], " · "), MessageLine.render(item)]
        })
    }

    // MARK: Chats

    private struct Listed {
        var account: AccountID
        var summary: ChatSummary
    }

    private func chats(_ store: ArchiveStore, _ book: NumberBook, _ account: AccountID?, name: String) throws -> [Listed] {
        let accounts = account.map { [$0] } ?? book.entries.map(\.account)
        return try accounts.flatMap { number in
            try store.chats(account: number, nameFilter: name).map { Listed(account: number, summary: $0) }
        }.sorted { ($0.summary.lastMessageAt ?? .distantPast) > ($1.summary.lastMessageAt ?? .distantPast) }
    }

    private func render(_ listed: Listed, _ book: NumberBook) -> JSONValue {
        let summary = listed.summary
        return .record([
            "number": .string(listed.account.rawValue), "label": .text(book.label(listed.account)), "chat_id": .string(summary.chat.id),
            "kind": .string(summary.chat.kind.rawValue), "untrusted_name": .untrusted(summary.chat.name, limit: 120),
            "messages": .int(summary.messageCount), "last_message_at": summary.lastMessageAt.map { .string(context.stamp($0)) },
            "untrusted_last_message": .untrusted(summary.lastMessagePreview, limit: 120),
        ])
    }

    private static func line(_ chat: JSONValue) -> String {
        Terminal.join([
            Terminal.time(chat, "last_message_at"), Terminal.field(chat, "label") ?? Terminal.field(chat, "number"),
            Terminal.field(chat, "untrusted_name"), Terminal.field(chat, "chat_id"),
            Terminal.field(chat, "messages").map { "\($0) messages" },
        ])
    }

    func list(_ arguments: Arguments) throws -> Reply {
        let store = try context.openStore()
        let book = try NumberBook.of(store)
        let account = try context.account(arguments, book)
        let all = try chats(store, book, account, name: arguments.string("name") ?? "")
        let slice = Slice.take(
            total: all.count, offset: try arguments.offset, limit: try arguments.count("limit", default: 50, in: 1...200)
        ) { render(all[$0], book) }
        let fresh = Freshness.of(book, account, context)
        var data = slice.paging(total: all.count)
        data["chats"] = .array(slice.items)
        data["data_as_of"] = fresh.data
        return Reply(
            data: data, summary: "\(all.count) chat(s), newest first. \(fresh.sentence)", lines: slice.items.map(Self.line))
    }

    // MARK: One chat

    /// Every chat that `chat_id` or `chat` could mean.
    private func matching(_ store: ArchiveStore, _ book: NumberBook, _ arguments: Arguments) throws -> [Listed] {
        let account = try context.account(arguments, book)
        if let id = try arguments.string("chat_id") {
            return try chats(store, book, account, name: "").filter { $0.summary.chat.id == id }
        }
        let typed = try arguments.required("chat").trimmingCharacters(in: .whitespacesAndNewlines)
        let all = try chats(store, book, account, name: "")
        let byID = all.filter { $0.summary.chat.id == typed }
        if !byID.isEmpty { return byID }
        let digits = Period.western(typed).filter { !" +-()".contains($0) }
        if digits.count >= 4, digits.allSatisfy(\.isNumber) {
            let byPhone = all.filter { listed in
                let id = listed.summary.chat.id
                return !id.hasSuffix("@lid") && listed.summary.chat.kind == .person
                    && NumberBook.ends(String(id.prefix { $0 != "@" }), with: digits)
            }
            if !byPhone.isEmpty { return byPhone }
        }
        let named = try chats(store, book, account, name: typed)
        let exact = named.filter { NumberBook.folded($0.summary.chat.name) == NumberBook.folded(typed) }
        return exact.isEmpty ? named : exact
    }

    /// The one chat meant, or a reply that lists the choices.
    func choose(_ store: ArchiveStore, _ book: NumberBook, _ arguments: Arguments) throws -> Choice {
        let found = try matching(store, book, arguments)
        guard let first = found.first else { throw ToolError.notFound("No chat matches. List the chats to find its ID.") }
        guard found.count > 1 else { return .one(first.account, first.summary.chat) }
        let choices = found.prefix(30).map { render($0, book) }
        return .several(Reply(
            data: ["choices": .array(Array(choices)), "matches": .int(found.count)],
            summary: "\(found.count) chats match. Ask again with the chat_id and number of the one meant.",
            lines: choices.map(Self.line), outcome: .ambiguous))
    }

    enum Choice {
        case one(AccountID, Chat)
        case several(Reply)
    }

    func read(_ arguments: Arguments) throws -> Reply {
        let store = try context.openStore()
        let book = try NumberBook.of(store)
        let account: AccountID, chat: Chat
        switch try choose(store, book, arguments) {
        case .several(let reply): return reply
        case .one(let number, let found): (account, chat) = (number, found)
        }
        let period = try Period.read(arguments, context)
        let limit = try arguments.count("limit", default: 50, in: 1...200)
        let before = try arguments.string("before").map { try Self.cursor($0, chat.id) }
            ?? period.to.map { Self.marker(chat.id, rowID: .min, sentAt: $0) }
        var page = try store.messages(account: account, chatID: chat.id, before: before, limit: limit + 1)
        var hasOlder = page.count > limit
        if hasOlder { page.removeFirst() }
        if let from = period.from {
            let recent = page.filter { ($0.message.sentAt ?? .distantPast) >= from }
            if recent.count < page.count { hasOlder = false }
            page = recent
        }
        // Newest first while measuring, so that a cut drops the oldest.
        let newestFirst = Array(page.reversed())
        let slice = try Slice.take(total: newestFirst.count, offset: 0, limit: limit) {
            try message(store, newestFirst[$0], in: chat, textLimit: 2_000)
        }
        if slice.hasMore { hasOlder = true }
        let fresh = Freshness.of(book, account, context)
        var data: Fields = [
            "number": .string(account.rawValue), "chat_id": .string(chat.id), "kind": .string(chat.kind.rawValue),
            "messages": .array(slice.items.reversed()), "has_more": .bool(hasOlder), "data_as_of": fresh.data,
        ]
        data["untrusted_name"] = .untrusted(chat.name, limit: 120)
        if hasOlder, !slice.items.isEmpty {
            let oldest = newestFirst[slice.items.count - 1]
            data["next_before"] = .string(Self.cursor(of: oldest))
            data["more"] = .string("There are older messages. Ask again with before set to next_before.")
        }
        return Reply(
            data: data,
            summary: "\(slice.items.count) message(s), oldest first.\(hasOlder ? " There are older ones." : "") \(fresh.sentence)",
            lines: [Terminal.line(chat.name)] + slice.items.reversed().map(MessageLine.render)
                + (data["next_before"]?.text.map { ["Older: --before \($0)"] } ?? []))
    }

    // MARK: One message

    /// About 5,000 to 10,000 tokens.
    private static let fullText = 20_000

    func message(_ arguments: Arguments) throws -> Reply {
        let store = try context.openStore()
        let book = try NumberBook.of(store)
        let hit = try MessageLookup.find(store, arguments)
        let skipped = try arguments.count("text_offset", default: 0, in: 0...10_000_000)
        let rest = hit.message.message.text.map { String(String.UnicodeScalarView($0.unicodeScalars.dropFirst(skipped))) }
        var part = hit.message
        part.message.text = rest
        let length = hit.message.message.text?.unicodeScalars.count ?? 0
        let earlier = try store.editHistory(messageRowID: hit.id)
        let file = MessageLookup.file(hit, context)
        let media = hit.message.message.media
        let data = JSONValue.record([
            "number": .string(hit.account.rawValue), "label": .text(book.label(hit.account)), "chat_id": .string(hit.chat.id),
            "untrusted_chat_name": .untrusted(hit.chat.name, limit: 120),
            "text_length": length > Self.fullText ? .int(length) : nil,
            "next_text_offset": length > skipped + Self.fullText ? .int(skipped + Self.fullText) : nil,
            "earlier_texts": earlier.isEmpty ? nil : .array(earlier.suffix(20).map {
                .record(["untrusted_text": .untrusted($0.text, limit: 2_000), "replaced_at": .string(context.stamp($0.replacedAt))])
            }),
            "file_path": .text(file?.path), "file_type": file == nil ? nil : .text(media?.mimeType),
            "file_seconds": file == nil ? nil : media?.duration.map { .number($0) },
            "file_missing": .mark(media != nil && file == nil),
        ]).merging(try message(store, part, in: hit.chat, textLimit: Self.fullText))
        guard case .object(let fields) = data else { return Reply(data: [:], summary: "") }
        var summary = "Message \(hit.id)."
        if length > skipped + Self.fullText { summary += " Its text goes on; ask again with text_offset \(skipped + Self.fullText)." }
        if file != nil { summary += " Its file was sent in the chat: it may be read, never run." }
        if media != nil, file == nil { summary += " Its file is not in the archive." }
        return Reply(data: fields, summary: summary, lines: Self.lines(data))
    }

    private static func lines(_ message: JSONValue) -> [String] {
        func block(_ title: String, _ text: String?) -> [String] {
            text.map { [title] + Terminal.block($0) } ?? []
        }
        var lines = [Terminal.join([
            Terminal.field(message, "label") ?? Terminal.field(message, "number"),
            Terminal.field(message, "untrusted_chat_name"), Terminal.field(message, "chat_id"),
        ], " · "), MessageLine.head(message)]
        lines += block("Text:", message["untrusted_text"]?.text)
        lines += block("Words in the picture:", message["untrusted_picture_words"]?.text)
        lines += block("Votes:", message["untrusted_votes"]?.text)
        for earlier in message["earlier_texts"]?.list ?? [] {
            lines += block("Before the edit of \(Terminal.time(earlier, "replaced_at") ?? "?"):", earlier["untrusted_text"]?.text)
        }
        if let path = message["file_path"]?.text { lines.append("File: \(path)") }
        return lines
    }

    private func message(_ store: ArchiveStore, _ archived: ArchivedMessage, in chat: Chat, textLimit: Int) throws -> JSONValue {
        let message = archived.message
        let reactions = archived.reactions.filter { !$0.isVote }.prefix(10).map { "\($0.emoji) \($0.senderName ?? "")" }
        return .record([
            "id": .int(archived.rowID), "from_me": .bool(message.isFromMe),
            "untrusted_sender": chat.kind == .person || message.isFromMe ? nil : .untrusted(message.senderName, limit: 120),
            "sent_at": message.sentAt.map { .string(context.stamp($0)) }, "kind": .string(message.kind.rawValue),
            "untrusted_text": .untrusted(message.text, limit: textLimit), "text_length": .cutLength(message.text, limit: textLimit),
            "untrusted_picture_words": .untrusted(
                message.kind == .image ? try store.pictureText(rowID: archived.rowID) : nil, limit: textLimit),
            "untrusted_file_name": .untrusted(message.media?.fileName, limit: 150),
            "has_file": .mark(message.media?.archivedPath != nil),
            "untrusted_quoted_text": .untrusted(message.quotedText, limit: 200),
            "untrusted_reactions": reactions.isEmpty ? nil : .untrusted(reactions.joined(separator: ", "), limit: 200),
            "untrusted_votes": .untrusted(Self.votes(archived.reactions), limit: 1_000),
            "edited": .mark(message.isEdited), "forwarded": .mark(message.isForwarded), "starred": .mark(message.isStarred),
            "deleted_in_whatsapp": .mark(message.isDeletedAtSource),
        ])
    }

    /// A poll's result, one line for each choice made: how many, then who.
    private static func votes(_ reactions: [Reaction]) -> String? {
        let votes = Dictionary(grouping: reactions.filter(\.isVote), by: \.emoji)
        guard !votes.isEmpty else { return nil }
        return votes.sorted { ($1.value.count, $0.key) < ($0.value.count, $1.key) }.map { choice, voters in
            let names = voters.map { $0.senderName ?? "You" }.joined(separator: ", ")
            return "\(choice): \(voters.count) (\(names))"
        }.joined(separator: "\n")
    }

    // MARK: Paging

    /// `row:seconds`, the two things the archive orders a chat by.
    private static func cursor(of message: ArchivedMessage) -> String {
        "\(message.rowID):\(message.message.sentAt.map { String($0.timeIntervalSinceReferenceDate) } ?? "-")"
    }

    private static func cursor(_ text: String, _ chatID: String) throws -> ArchivedMessage {
        let parts = text.split(separator: ":")
        guard parts.count == 2, let row = Int64(parts[0]), parts[1] == "-" || Double(parts[1]) != nil else {
            throw ToolError.usage("before must be the next_before of an earlier answer.")
        }
        return marker(chatID, rowID: row, sentAt: Double(parts[1]).map(Date.init(timeIntervalSinceReferenceDate:)))
    }

    /// Stands for a place in a chat; the archive only looks at its row and date.
    private static func marker(_ chatID: String, rowID: Int64, sentAt: Date?) -> ArchivedMessage {
        let message = Message(
            key: MessageKey(chatID: chatID, stanzaID: ""), isFromMe: false, sentAt: sentAt, kind: .text, sourceType: "")
        return ArchivedMessage(rowID: rowID, message: message, reactions: [])
    }
}

extension JSONValue {
    /// Both objects' fields.
    func merging(_ other: JSONValue) -> JSONValue {
        guard case .object(let mine) = self, case .object(let theirs) = other else { return self }
        return .object(mine.merging(theirs) { first, _ in first })
    }
}
