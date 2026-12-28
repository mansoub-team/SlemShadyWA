import Testing
@testable import AskChatsCore

private let me = "201000000001", friend = "201000000002@c.us", other = "201000000003@c.us", unknown = "55500000000009@lid"
private let group = "120363000000000001@g.us"

private let directory = ContactDirectory(rows: [
    JSONObject(["id": friend, "name": "Omar"]), JSONObject(["id": other, "name": "Nada"]),
    JSONObject(["id": "55500000000001@lid", "phoneNumber": "\(me)@c.us", "pushname": "My own name"]),
])

private func words(_ type: String, _ code: String, _ fields: [String: Any] = [:], mine: Bool = false) -> String? {
    var row: [String: Any] = ["id": "\(mine)_\(group)_A", "type": type, "subtype": code]
    row.merge(fields) { $1 }
    return WebMapper(directory: directory, account: AccountID(rawValue: me)).message(JSONObject(row))?.text
}

@Suite struct EventWordsTests {
    @Test func whoCameAndWent() {
        #expect(words("gp2", "add", ["author": friend, "recipients": [other]]) == "Omar added Nada")
        #expect(words("gp2", "add", ["recipients": [other, friend]], mine: true) == "You added Nada and Omar")
        #expect(words("gp2", "add", ["author": friend, "recipients": ["55500000000001@lid", other]]) == "Omar added you and Nada")
        #expect(words("gp2", "add", ["recipients": [other]]) == "Nada was added")
        #expect(words("gp2", "add", ["author": other, "recipients": [other]]) == "Nada joined")
        #expect(words("gp2", "invite", ["author": other, "recipients": [other]]) == "Nada joined with the invite link")
        #expect(words("gp2", "linked_group_join", ["recipients": [other]]) == "Nada joined")
        #expect(words("gp2", "remove", ["author": friend, "recipients": [other]]) == "Omar removed Nada")
        #expect(words("gp2", "remove", ["author": other, "recipients": [other]]) == "Nada left")
        #expect(words("gp2", "leave", ["recipients": ["\(me)@c.us"]]) == "You left")
    }

    @Test func rolesAndSettings() {
        #expect(words("gp2", "promote", ["recipients": [other]]) == "Nada became a group admin")
        #expect(words("gp2", "demote", ["recipients": [other]]) == "Nada is no longer an admin")
        #expect(words("gp2", "demote", ["recipients": [other, friend]]) == "Nada and Omar are no longer admins")
        #expect(words("gp2", "demote", ["recipients": ["\(me)@c.us"]]) == "You are no longer an admin")
        #expect(words("gp2", "announce", ["author": friend, "params": ["on"]])
            == "Omar changed a group setting: only admins can send messages")
        #expect(words("gp2", "announce", ["params": ["off"]]) == "A group setting changed: everyone can send messages")
        #expect(words("gp2", "create", ["author": friend, "body": "Shop"]) == "Omar created the group “Shop”")
        #expect(words("gp2", "subject", ["body": "Shop 2"], mine: true) == "You changed the group name to “Shop 2”")
    }

    @Test(arguments: [
        ("86400", "24 hours"), ("604800", "7 days"), ("7776000", "90 days"),
    ])
    func disappearingMessages(seconds: String, time: String) {
        #expect(words("gp2", "ephemeral", ["author": friend, "params": [seconds, friend]])
            == "Omar set messages to disappear after \(time)")
        #expect(words("protocol", "ephemeral_setting", ["ephemeral": Double(seconds) ?? 0], mine: true)
            == "You set messages to disappear after \(time)")
    }

    @Test func disappearingMessagesTurnedOff() {
        #expect(words("gp2", "ephemeral", ["author": friend, "params": ["0"]]) == "Omar turned off disappearing messages")
        #expect(words("protocol", "ephemeral_setting") == "Disappearing messages were turned off")
    }

    @Test func usernamesKeepTheirPlaces() {
        #expect(words("notification_template", "change_username", ["params": ["", "omar.shop", friend]])
            == "Omar set the username omar.shop")
        #expect(words("notification_template", "change_username", ["params": ["omar", "omar.shop", friend]])
            == "Omar changed their username from omar to omar.shop")
        #expect(words("notification_template", "change_username", ["params": ["omar", "", friend]])
            == "Omar removed their username")
    }

    @Test func pinsPollsAndSharedHistory() {
        #expect(words("pinned_message", "", ["params": [friend]]) == "Omar pinned a message")
        #expect(words("poll_add_option_decrypted", "", ["author": friend, "addedOption": "Friday"])
            == "Omar added a poll option: Friday")
        #expect(words("message_history_notice", "") == "Earlier messages were shared with new members")
        #expect(words("unknown", "phone_only_feature") == "A message that WhatsApp shows only on the phone")
        #expect(words("ciphertext", "view_once_unavailable_fanout") == "A view-once message, which only the phone can open")
        #expect(words("ciphertext", "") == nil)
    }

    @Test func aLongListOfPeopleIsCutShort() {
        let people = (10..<40).map { "2010000000\($0)@c.us" }
        let text = words("gp2", "add", ["author": friend, "recipients": people]) ?? ""
        #expect(text.hasPrefix("Omar added 201000000010, ") && text.hasSuffix(" and 22 others"))
    }

    /// Whatever WhatsApp invents next still leaves a trace, and nobody without a name is shown as an address.
    @Test(arguments: ["gp2", "notification_template", "protocol", "notification", "broadcast_notification", "e2e_notification"])
    func nothingIsEverLeftEmpty(type: String) throws {
        for code in ["", "brand_new_thing", "add", "remove", "promote", "modify", "ephemeral", "sub_group_link"] {
            for fields in [[:], ["recipients": [unknown]], ["params": [unknown, ""]], ["author": unknown]] as [[String: Any]] {
                let text = try #require(words(type, code, fields))
                #expect(!text.isEmpty && !text.contains("@") && !text.contains("_"), "\(text)")
            }
        }
        #expect(words("gp2", "brand_new_thing") == "Group update: brand new thing")
    }

    @Test func messagesMadeOfParts() {
        #expect(words("groups_v4_invite", "", ["inviteGroup": "Shop", "comment": "come in"])
            == "Group invitation: Shop\ncome in")
        #expect(words("interactive", "", ["title": "Offer", "body": "Half price"]) == "Offer\nHalf price")
        #expect(words("interactive_response", "") == "Answered a form")
        #expect(words("template_button_reply", "", ["body": "Yes"]) == "Yes")
    }
}
