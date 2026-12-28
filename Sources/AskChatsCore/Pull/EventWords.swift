import Foundation

/// What happened in a chat, as a sentence: who joined, who changed what. WhatsApp keeps only codes for these, so an
/// event it adds later is shown with its code rather than left out.
struct EventWords {
    static let you = "You", someone = "Someone"
    private static let namesShown = 8

    let row: JSONObject
    let isFromMe: Bool
    /// The name to show for an address, `you` for the archive's own number.
    let name: (String) -> String?

    /// Messages that WhatsApp Web announces and does not show.
    static func isForPhoneOnly(_ row: JSONObject) -> Bool {
        ["phone_only_feature", "view_once_unavailable_fanout"].contains(row.string("subtype") ?? "")
    }

    func text(_ type: String) -> String {
        let code = row.string("subtype") ?? ""
        return switch type {
        case "gp2": group(code)
        case "notification_template": notice(code)
        case "protocol": setting(code)
        case "e2e_notification":
            code.hasPrefix("encrypt") || code.isEmpty
                ? "Messages and calls are end-to-end encrypted" : "A security code changed"
        case "pinned_message":
            "\(actor ?? parameter(0).flatMap(name) ?? Self.someone) pinned a message"
        case "message_history_notice", "group-history":
            did("shared earlier messages with new members", passive: "Earlier messages were shared with new members")
        case "poll_add_option_decrypted":
            "\(actor ?? Self.someone) added a poll option: \(row.string("addedOption") ?? "")"
        case "album": "Album"
        case "biz_content_placeholder", "unknown": "A message that WhatsApp shows only on the phone"
        case "ciphertext": "A view-once message, which only the phone can open"
        default: other("Notice", code)
        }
    }

    // MARK: Groups

    private func group(_ code: String) -> String {
        switch code {
        case "create": return did("created the group\(titled)", passive: "The group\(titled) was created")
        case "subject": return did("changed the group name to\(titled)", passive: "The group name changed to\(titled)")
        case "description": return did("changed the group description", passive: "The group description changed")
        case "picture": return did("changed the group picture", passive: "The group picture changed")
        case "announce": return option(on: "only admins can send messages", off: "everyone can send messages")
        case "restrict": return option(on: "only admins can edit the group info", off: "everyone can edit the group info")
        case "membership_approval_mode": return option(on: "admins approve new members", off: "new members need no approval")
        case "community_hidden_group": return option(on: "the group is hidden in its community", off: "the group is shown in its community")
        case "member_add_mode": return changed("who can add members")
        case "member_share_group_history_mode": return changed("who can share earlier messages with new members")
        case "ephemeral": return disappearing()
        case "revoke_invite": return did("reset the invite link", passive: "The invite link was reset")
        case "community_create": return did("created the community", passive: "The community was created")
        case "empty_subgroup_create": return did("created a group in the community", passive: "A group was created in the community")
        case "sub_group_link", "sibling_group_link": return "\(linkedGroup) was added to the community"
        case "sub_group_unlink", "sibling_group_unlink": return "\(linkedGroup) was removed from the community"
        case "parent_group_unlink": return "The group was removed from its community"
        case "initial_pHash_mismatch": return "The list of members was updated"
        default: return members(code)
        }
    }

    private func members(_ code: String) -> String {
        let people = row.strings("recipients").map { name($0) ?? Self.someone }
        let actsAlone = people.count == 1 && (actor == nil || actor == people[0])
        guard !people.isEmpty else {
            return code.contains("add") || code.contains("join") ? "New members were added" : other("Group update", code)
        }
        switch code {
        case "add" where !actsAlone || actor == nil:
            return did("added \(Self.list(people, isObject: true))", passive: "\(Self.were(people)) added")
        case "add", "v4_add_invite_join", "linked_group_join": return "\(Self.list(people)) joined"
        case "invite": return "\(Self.list(people)) joined with the invite link"
        case "remove" where !actsAlone || actor == nil:
            return did("removed \(Self.list(people, isObject: true))", passive: "\(Self.were(people)) removed")
        case "remove", "leave": return "\(Self.list(people)) left"
        case "promote": return "\(Self.list(people)) became \(people.count > 1 ? "group admins" : "a group admin")"
        case "linked_group_promote":
            return "\(Self.list(people)) became \(people.count > 1 ? "community admins" : "a community admin")"
        case "demote", "linked_group_demote":
            return "\(Self.list(people)) \(people == [Self.you] || people.count > 1 ? "are" : "is") no longer "
                + (people.count > 1 ? "admins" : "an admin")
        case "modify": return "\(people[0]) changed to a new phone number"
        default:
            return code.contains("add") || code.contains("join")
                ? "\(Self.were(people)) added" : "\(other("Group update", code)): \(Self.list(people))"
        }
    }

    // MARK: Notices and settings

    private func notice(_ code: String) -> String {
        switch code {
        case "change_username": return username()
        case "contact_info_card":
            return parameter(0).flatMap(name).map { "WhatsApp showed the contact details of \($0)" } ?? "Contact details"
        case "block_contact":
            return parameter(0) == "false" ? "You unblocked this contact" : "You blocked this contact"
        case "disappearing_mode": return disappearing()
        case _ where code.hasPrefix("biz_"): return "A WhatsApp notice about how this business handles its chats"
        default: return other("WhatsApp notice", code)
        }
    }

    private func setting(_ code: String) -> String {
        switch code {
        case "ephemeral_setting": disappearing()
        case "member_label": did("changed their label in the group", passive: "A member label changed")
        case "status_mention_message": did("mentioned this chat in a status", passive: "This chat was mentioned in a status")
        default: other("Update", code)
        }
    }

    private func username() -> String {
        let person = parameter(2).flatMap(name) ?? actor ?? "This contact"
        return switch (parameter(0), parameter(1)) {
        case (nil, let new?): "\(person) set the username \(new)"
        case (_?, nil): "\(person) removed their username"
        case (let old?, let new?): "\(person) changed their username from \(old) to \(new)"
        case (nil, nil): "\(person) changed their username"
        }
    }

    private func disappearing() -> String {
        guard let seconds = parameter(0).flatMap(Double.init) ?? row.number("ephemeral"), seconds > 0 else {
            return did("turned off disappearing messages", passive: "Disappearing messages were turned off")
        }
        let hours = Int((seconds / 3_600).rounded())
        let time = hours > 24 ? "\(hours / 24) days" : "\(hours) hours"
        return did(
            "set messages to disappear after \(time)", passive: "Messages were set to disappear after \(time)")
    }

    private func option(on: String, off: String) -> String {
        let words = parameter(0) == "off" ? off : on
        return did("changed a group setting: \(words)", passive: "A group setting changed: \(words)")
    }

    private func changed(_ what: String) -> String { did("changed \(what)", passive: "A setting changed: \(what)") }

    // MARK: Parts

    private var actor: String? { isFromMe ? Self.you : row.string("author").flatMap(name) }

    private var titled: String { row.string("body").map { " “\($0)”" } ?? "" }

    /// Named by its address or by its words.
    private var linkedGroup: String {
        let names = row.strings("params").compactMap { $0.contains("@") ? name($0) : $0.nonEmpty }
        return names.isEmpty ? "A group" : Self.list(names.map { "“\($0)”" })
    }

    private func parameter(_ index: Int) -> String? {
        let all = row.strings("params")
        return all.indices.contains(index) ? all[index].nonEmpty : nil
    }

    private func did(_ words: String, passive: String) -> String { actor.map { "\($0) \(words)" } ?? passive }

    private func other(_ what: String, _ code: String) -> String {
        code.isEmpty ? what : "\(what): \(code.replacingOccurrences(of: "_", with: " "))"
    }

    private static func were(_ people: [String]) -> String {
        "\(list(people)) \(people.count == 1 && people[0] != you ? "was" : "were")"
    }

    /// "Omar, Nada and you".
    private static func list(_ all: [String], isObject: Bool = false) -> String {
        var people = all.prefix(namesShown).enumerated().map { index, name in
            name == you && (isObject || index > 0) ? "you" : name
        }
        if all.count > namesShown { people.append("\(all.count - namesShown) others") }
        guard let last = people.popLast() else { return "" }
        return people.isEmpty ? last : "\(people.joined(separator: ", ")) and \(last)"
    }
}
