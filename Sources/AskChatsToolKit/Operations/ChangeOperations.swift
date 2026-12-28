import AskChatsCore
import Foundation

/// The two things an agent may ask to change. Anything that gives more or takes away waits for the owner.
struct ChangeOperations: Sendable {
    let context: ToolContext
    private var link: AppLink { AppLink(context: context) }

    func setMode(_ arguments: Arguments) async throws -> Reply {
        let typed = try arguments.required("number")
        guard let mode = SyncMode(rawValue: try arguments.required("mode").lowercased()) else {
            throw ToolError.usage("mode must be automatic, ask or never.")
        }
        let account = try await number(typed)
        let decision = try await link.request(.setMode, ModeCommand(account: account, mode: mode), as: Decision.self)
        var reply = Reply(
            data: ["number": .string(account.rawValue), "mode_asked": .string(mode.rawValue), "decision": .string(decision.rawValue)],
            summary: "")
        switch decision {
        case .done:
            reply.summary = "\(account.masked) is now set to \(mode.rawValue)."
        case .nothingToDo:
            reply.summary = "\(account.masked) was already set to \(mode.rawValue)."
        case .waitingForUser:
            reply.summary = "Not changed yet. AskChats is asking the owner, who must confirm in the app. Do not say it is done."
            reply.outcome = .waitingForUser
        }
        return reply
    }

    /// A number the archive has not seen can still be named in full, to set it to never before it is ever read.
    private func number(_ typed: String) async throws -> AccountID {
        var book = try NumberBook.archived(context)
        if let found = try book.find(typed) { return found }
        let status = try await link.request(.status, NoParameters(), as: AppStatus.self)
        for number in status.numbers where !book.entries.contains(where: { $0.account == number.account }) {
            book.entries.append(.init(account: number.account, label: number.label, mode: number.mode))
        }
        if let found = try book.find(typed) { return found }
        return try NumberBook.whole(typed) ?? book.resolve(typed)
    }

    func remove(_ arguments: Arguments) async throws -> Reply {
        let typed = try arguments.required("number")
        let namesChat = try arguments.string("chat_id") ?? arguments.string("chat") != nil
        // "Older than" 90d keeps the last 90 days.
        let before = try arguments.string("before").map { try Period.span($0, context).start }
        let everything = try arguments.flag("all")
        guard namesChat || before != nil || everything else {
            throw ToolError.usage("Say which chats: chat_id or chat, before (a date), or all set to true for every chat of the number.")
        }
        guard !(namesChat && everything) else { throw ToolError.usage("Give one chat or all, not both.") }
        let book = try NumberBook.archived(context)
        let account = try book.resolve(typed)
        var chat: Chat?
        if namesChat {
            switch try ChatOperations(context: context).choose(context.openStore(), book, arguments) {
            case .several(let reply): return reply
            case .one(_, let found): chat = found
            }
        }
        let answer = try await link.request(
            .remove, RemovalRequest(account: account, chatID: chat?.id, before: before), as: RemovalAnswer.self)
        let preview = answer.preview
        var data: Fields = [
            "number": .string(account.rawValue), "decision": .string(answer.decision.rawValue),
            "chats": .int(preview.chats), "messages": .int(preview.messages),
        ]
        data["chat_id"] = .text(chat?.id)
        data["untrusted_chat_name"] = .untrusted(chat?.name, limit: 120)
        data["before"] = before.map { .string(context.stamp($0)) }
        data["oldest"] = preview.oldest.map { .string(context.stamp($0)) }
        data["newest"] = preview.newest.map { .string(context.stamp($0)) }
        var reply = Reply(data: data, summary: "")
        switch answer.decision {
        case .nothingToDo:
            reply.summary = "Nothing matches, so there is nothing to delete."
        case .waitingForUser:
            reply.summary = "Nothing deleted yet. AskChats shows \(preview.messages) message(s) in \(preview.chats) chat(s) "
                + "and waits for the owner's click in the app. Do not say they are deleted. "
                + "A deletion can be undone there for 30 days, and WhatsApp itself is not touched."
            reply.outcome = .waitingForUser
        case .done:
            reply.summary = "\(preview.messages) message(s) were removed from the archive."
        }
        return reply
    }
}
