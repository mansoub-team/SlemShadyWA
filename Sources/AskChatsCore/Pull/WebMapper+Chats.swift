import Foundation

extension WebMapper {
    func chats(_ rows: [JSONObject], groups: [JSONObject]) -> [Chat] {
        var subjects: [String: String] = [:]
        for group in groups {
            if let id = group.string("id"), let subject = group.string("subject") {
                subjects[WhatsAppID.normalized(id)] = subject
            }
        }
        var seen: Set<String> = []
        return rows.compactMap { row in
            guard let raw = row.string("id") else { return nil }
            let id = directory.canonical(raw)
            guard seen.insert(id).inserted else { return nil }
            let name = subjects[id] ?? row.string("name") ?? directory.name(id) ?? WhatsAppID.user(id)
            return Chat(id: id, kind: WhatsAppID.chatKind(id), name: name, isArchived: row.bool("archive"))
        }
    }

    /// For chats that have messages but no row in WhatsApp's chat list.
    func placeholderChat(_ id: String) -> Chat {
        Chat(id: id, kind: WhatsAppID.chatKind(id), name: directory.name(id) ?? WhatsAppID.user(id))
    }

    func reactions(_ rows: [JSONObject]) -> [Reaction] {
        rows.compactMap { reaction($0, emoji: $0.string("emoji") ?? "", isVote: false) }
    }

    /// The options each person chose in a poll.
    func votes(_ rows: [JSONObject]) -> [Reaction] {
        rows.compactMap { row in
            let choices = row.strings("choices")
            return reaction(row, emoji: choices.isEmpty ? "" : "☑ " + choices.joined(separator: ", "), isVote: true)
        }
    }

    private func reaction(_ row: JSONObject, emoji: String, isVote: Bool) -> Reaction? {
        guard let parent = row.string("msg").flatMap(MessageID.init),
              let sender = row.string("sender").map(directory.canonical) else { return nil }
        return Reaction(
            message: key(parent), senderID: sender,
            senderName: isOwn(sender) ? nil : directory.displayName(sender) ?? EventWords.someone,
            emoji: emoji, sentAt: row.number("ts").map(Self.date(secondsOrMilliseconds:)), isVote: isVote)
    }

    func isOwn(_ jid: String) -> Bool {
        account != nil && WhatsAppID.phone(directory.canonical(jid)) == account?.rawValue
    }

    private static func date(secondsOrMilliseconds value: Double) -> Date {
        Date(timeIntervalSince1970: value > 100_000_000_000 ? value / 1000 : value)
    }
}
