import AskChatsCore
import Foundation

/// What arrived since this caller last asked.
struct NewOperation: Sendable {
    let context: ToolContext
    /// Whose place is kept: the agent's name, or the command line.
    let client: String

    func run(_ arguments: Arguments) throws -> Reply {
        let store = try context.openStore()
        let book = try NumberBook.of(store)
        let account = try context.account(arguments, book)
        let given = try arguments.string("cursor")
        let from = try Period.read(arguments, context).from
        // A question about a date or an earlier answer is not a look at what is new, so it leaves the place alone.
        let keepsPlace = try arguments.flag("peek") || given != nil || from != nil
        let cursors = Cursors(folder: context.folders.root)
        // A look at one number must not move the place kept for all of them.
        let key = Terminal.join([client, account?.rawValue], "|")
        let cursor = given ?? (from == nil ? cursors.load(key) : nil)
        var limit = try arguments.count("limit", default: 100, in: 1...500)
        var page: NewMessagePage
        var chats: [JSONValue], changed: [JSONValue]
        while true {
            do {
                page = try NewMessages.since(store, cursor, from: from, accounts: account.map { [$0] }, limit: limit)
            } catch InsightError.badCursor {
                throw ToolError.usage(InsightError.badCursor.localizedDescription)
            }
            chats = page.chats.map { render($0, book) }
            changed = page.changed.map { render($0, book) }
            // Fewer messages rather than cut chats, so that the cursor stays right.
            if JSONValue.array(chats + changed).byteCount <= Slice.budget || limit == 1 { break }
            limit /= 2
        }
        if !keepsPlace { try cursors.save(page.cursor, for: key) }

        let fresh = Freshness.of(book, account, context)
        let isFirstLook = cursor == nil && from == nil
        var data: Fields = [
            "chats": .array(chats), "message_count": .int(Self.total(page.chats)), "cursor": .string(page.cursor),
            "has_more": .bool(page.hasMore), "first_look": .bool(isFirstLook), "place_moved": .bool(!keepsPlace),
            "data_as_of": fresh.data,
        ]
        if !changed.isEmpty { data["changed"] = .array(changed) }
        if page.earlier > 0 {
            data["earlier_not_shown"] = .int(page.earlier)
            data["more"] = .string("For everything since a day, ask with from, such as yesterday or 7d.")
        }
        if page.hasMore {
            data["more"] = .string(keepsPlace
                ? "There is more. Ask again with this cursor\(from == nil ? "" : " and the same from")."
                : "There is more. Ask again without a cursor for the next part.")
        }
        return Reply(
            data: data, summary: "\(Self.summary(page, isFirstLook: isFirstLook)) \(fresh.sentence) Sync first for anything newer.",
            lines: Self.lines(chats) + (changed.isEmpty ? [] : ["", "Edited or deleted since the last look:"] + Self.lines(changed))
                + (page.hasMore ? [keepsPlace ? "More: --cursor \(page.cursor)" : "More: askchats new"] : []))
    }

    private static func total(_ chats: [NewMessageChat]) -> Int { chats.reduce(0) { $0 + $1.messages.count } }

    private static func summary(_ page: NewMessagePage, isFirstLook: Bool) -> String {
        let count = total(page.chats), changed = total(page.changed)
        var parts: [String] = []
        if count > 0 {
            parts.append("\(count) message\(count == 1 ? "" : "s") in \(page.chats.count) chat\(page.chats.count == 1 ? "" : "s").")
        } else if changed == 0 {
            parts.append(isFirstLook ? "The archive has no messages yet." : "Nothing new.")
        }
        if changed > 0 { parts.append("\(changed) seen before \(changed == 1 ? "was" : "were") edited or deleted.") }
        if page.earlier > 0 {
            parts.append("This is the first look, so only the newest are here: \(page.earlier) earlier message(s) are in the archive.")
        }
        if page.hasMore { parts.append("There is more.") }
        return parts.joined(separator: " ")
    }

    private func render(_ chat: NewMessageChat, _ book: NumberBook) -> JSONValue {
        .record([
            "number": .string(chat.account.rawValue), "label": .text(book.label(chat.account)), "chat_id": .string(chat.chatID),
            "kind": .string(chat.kind.rawValue), "untrusted_name": .untrusted(chat.name, limit: 120), "phone": .text(chat.phone),
            "messages": .array(chat.messages.map { message in
                .record([
                    "id": .int(message.rowID), "from_me": .bool(message.isFromMe),
                    "untrusted_sender": chat.kind == .person || message.isFromMe ? nil : .untrusted(message.senderName, limit: 120),
                    "sent_at": message.sentAt.map { .string(context.stamp($0)) }, "kind": .string(message.kind.rawValue),
                    "untrusted_text": .untrusted(message.text), "text_length": .cutLength(message.text, limit: 1_500),
                    "untrusted_picture_words": .untrusted(message.pictureText),
                    "untrusted_file_name": .untrusted(message.fileName, limit: 150), "has_file": .mark(message.archivedPath != nil),
                    "deleted_in_whatsapp": .mark(message.isDeleted), "edited": .mark(message.earlierText != nil),
                    "untrusted_earlier_text": .untrusted(message.earlierText),
                ])
            }),
        ])
    }

    private static func lines(_ chats: [JSONValue]) -> [String] {
        chats.flatMap { chat in
            let head = Terminal.join([
                Terminal.field(chat, "label") ?? Terminal.field(chat, "number"), Terminal.field(chat, "untrusted_name"),
            ], " · ")
            return ["", head] + (chat["messages"]?.list ?? []).map(MessageLine.render)
        }
    }
}

/// One message on one terminal line.
enum MessageLine {
    /// Who, when and what kind, without the words.
    static func head(_ message: JSONValue) -> String {
        let sender = message["from_me"]?.flag == true ? "me" : Terminal.field(message, "untrusted_sender") ?? "them"
        let kind = Terminal.field(message, "kind") ?? "text"
        return Terminal.join([
            "  #\(Terminal.field(message, "id") ?? "")", Terminal.time(message, "sent_at"), "\(sender):",
            kind == "text" ? nil : "[\(kind)]", marks(message), Terminal.field(message, "untrusted_file_name"),
        ], " ")
    }

    static func render(_ message: JSONValue) -> String {
        Terminal.join([
            head(message), Terminal.field(message, "untrusted_text", limit: 500),
            Terminal.field(message, "untrusted_picture_words", limit: 200).map { "(in the picture: \($0))" },
            Terminal.field(message, "untrusted_earlier_text", limit: 200).map { "(before the edit: \($0))" },
        ], " ")
    }

    private static func marks(_ message: JSONValue) -> String? {
        let names = [("deleted_in_whatsapp", "deleted in WhatsApp"), ("edited", "edited"), ("forwarded", "forwarded"), ("starred", "starred")]
        let set = names.filter { message[$0.0]?.flag == true }.map(\.1)
        return set.isEmpty ? nil : "[\(set.joined(separator: ", "))]"
    }
}
