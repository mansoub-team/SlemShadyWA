import Testing
@testable import AskChatsCore

private let me = "201000000001", friend = "201000000002"
private let group = "201000000001-1600000000@g.us"

private var directory: ContactDirectory {
    ContactDirectory(rows: [
        JSONObject(["id": "\(friend)@c.us", "name": "Friend"]),
        JSONObject(["id": "55500000000001@lid", "phoneNumber": "\(friend)@c.us", "pushname": "F"]),
        JSONObject(["id": "55500000000002@lid", "pushname": "Stranger"]),
    ])
}

private func message(_ fields: [String: Any], id: String = "false_201000000002@c.us_AAA") -> Message? {
    var row = fields
    row["id"] = id
    return WebMapper(directory: directory, account: AccountID(rawValue: me)).message(JSONObject(row))
}

@Suite struct WebMapperTests {
    @Test func parsesMessageIDs() throws {
        let direct = try #require(MessageID("true_201000000002@c.us_3EB0AA"))
        #expect(direct.isFromMe)
        #expect(direct.chat == "201000000002@c.us")
        #expect(direct.stanza == "3EB0AA")
        #expect(direct.participant == nil)
        let inGroup = try #require(MessageID("false_\(group)_3EB0BB_201000000002:4@c.us"))
        #expect(!inGroup.isFromMe)
        #expect(inGroup.participant == "201000000002:4@c.us")
        #expect(MessageID("nonsense") == nil)
        #expect(MessageID("maybe_201000000002@c.us_1") == nil)
        #expect(MessageID("true__1") == nil)
    }

    @Test func oneWayToWriteAnAddress() {
        #expect(WhatsAppID.normalized("201000000002:12@s.whatsapp.net") == "201000000002@c.us")
        #expect(WhatsAppID.normalized(group) == group)
        #expect(directory.canonical("55500000000001@lid") == "201000000002@c.us")
        #expect(directory.canonical("55500000000002@lid") == "55500000000002@lid")
    }

    @Test(arguments: [
        ("chat", MessageKind.text), ("image", .image), ("video", .video), ("ptv", .video), ("ptt", .voice),
        ("audio", .audio), ("document", .document), ("sticker", .sticker), ("gif", .gif), ("vcard", .contact),
        ("multi_vcard", .contact), ("location", .location), ("live_location", .location), ("poll_creation", .poll),
        ("call_log", .call), ("revoked", .deleted), ("gp2", .system), ("e2e_notification", .system),
        ("notification_template", .system), ("protocol", .system), ("something_new", .unknown),
        ("album", .system), ("pinned_message", .system), ("message_history_notice", .system), ("ciphertext", .unknown),
        ("poll_add_option_decrypted", .system), ("groups_v4_invite", .text), ("interactive", .text),
    ])
    func mapsTypes(type: String, kind: MessageKind) throws {
        let mapped = try #require(message(["type": type]))
        #expect(mapped.kind == kind)
        #expect(mapped.sourceType == type)
    }

    @Test func aPlainTextMessage() throws {
        let mapped = try #require(message(["type": "chat", "body": "hello", "t": 1_700_000_000, "from": "\(friend)@c.us"]))
        #expect(mapped.key == MessageKey(chatID: "\(friend)@c.us", stanzaID: "AAA"))
        #expect(mapped.text == "hello")
        #expect(mapped.sentAt == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(mapped.senderName == "Friend")
        #expect(mapped.senderID == "\(friend)@c.us")
        #expect(mapped.media == nil && !mapped.isFromMe && !mapped.isEdited && !mapped.isDeletedAtSource)
    }

    @Test func aMessageWithALinkPreview() throws {
        let mapped = try #require(message(["type": "chat", "body": "see https://example.org", "url": "https://example.org"]))
        #expect(mapped.kind == .link)
        #expect(mapped.text == "see https://example.org")
    }

    @Test func senderNamesComeThroughLids() throws {
        let known = try #require(message(["type": "chat", "author": "55500000000001@lid"], id: "false_\(group)_B1"))
        #expect(known.senderName == "Friend")
        #expect(known.senderID == "\(friend)@c.us")
        let stranger = try #require(message(["type": "chat"], id: "false_\(group)_B2_55500000000002@lid"))
        #expect(stranger.senderName == "Stranger")
        let nameless = try #require(message(["type": "chat", "author": "201000000003@c.us"], id: "false_\(group)_B3"))
        #expect(nameless.senderName == "201000000003")
        let chat = try #require(message(["type": "chat"], id: "false_55500000000001@lid_B4"))
        #expect(chat.key.chatID == "\(friend)@c.us")
    }

    @Test func aGroupNoticeWithoutAnAuthorHasNoSender() throws {
        let mapped = try #require(message(["type": "gp2", "from": group], id: "false_\(group)_N1"))
        #expect(mapped.senderID == nil && mapped.senderName == nil)
    }

    @Test func ownMessagesHaveNoSenderName() throws {
        let mapped = try #require(message(["type": "chat", "from": "\(me)@c.us"], id: "true_\(friend)@c.us_C1"))
        #expect(mapped.isFromMe && mapped.senderName == nil && mapped.senderID == nil)
    }

    @Test func mediaKeepsDetailsAndCaptionButNeverTheBody() throws {
        let mapped = try #require(message([
            "type": "document", "body": "/9j/thumbnail", "caption": "the invoice", "filename": "invoice.pdf",
            "mimetype": "application/pdf", "size": 2048, "duration": "12",
        ]))
        #expect(mapped.text == "the invoice")
        #expect(mapped.media == MediaInfo(mimeType: "application/pdf", fileName: "invoice.pdf", byteCount: 2048, duration: 12))
    }

    @Test func revokedAndEdited() throws {
        let revoked = try #require(message(["type": "revoked", "body": "left over"]))
        #expect(revoked.isDeletedAtSource && revoked.text == nil && revoked.kind == .deleted)
        let byAdmin = try #require(message(["type": "revoked", "subtype": "admin", "revokedBy": "\(friend)@c.us"]))
        #expect(byAdmin.isDeletedAtSource && byAdmin.text == "Deleted by an admin (Friend)")
        let edited = try #require(message(["type": "chat", "body": "v2", "edited": true]))
        #expect(edited.isEdited)
    }

    @Test func pollsLocationsAndCalls() throws {
        let poll = try #require(message(["type": "poll_creation", "pollName": "Lunch?", "pollOptions": ["Yes", "No"]]))
        #expect(poll.text == "Lunch?\n• Yes\n• No")
        let place = try #require(message([
            "type": "location", "lat": 30.5, "lng": 31.25, "loc": "The office", "body": "/9j/thumbnail",
        ]))
        #expect(place.text == "The office\n30.5, 31.25")
        let call = try #require(message(["type": "call_log", "callOutcome": "Missed", "isVideoCall": true]))
        #expect(call.text == "Video call: Missed")
        let answered = try #require(message(["type": "call_log", "callOutcome": "Connected", "callDuration": 65]))
        #expect(answered.text == "Voice call: Connected, 1:05")
    }

    @Test func sharedContactsShowNamesAndNumbers() throws {
        let mapped = try #require(message([
            "type": "vcard", "contacts": [["name": "Plumber", "phones": ["+20 100 000 0009"]]],
        ]))
        #expect(mapped.text == "Plumber +20 100 000 0009")
    }

    @Test func quotesForwardsAndStars() throws {
        let mapped = try #require(message([
            "type": "chat", "body": "yes", "quotedId": "Q1", "quotedText": "really?", "forwarded": true, "starred": true,
        ]))
        #expect(mapped.quotedStanzaID == "Q1" && mapped.quotedText == "really?")
        #expect(mapped.isForwarded && mapped.isStarred)
    }

    @Test func rowsWithoutAUsableIDAreRejected() {
        #expect(message(["type": "chat"], id: "broken") == nil)
    }

    @Test func buildsChatsWithTheBestName() {
        let chats = WebMapper(directory: directory, account: AccountID(rawValue: me)).chats(
            [
                JSONObject(["id": group, "name": "old name", "archive": true]),
                JSONObject(["id": "\(friend)@c.us"]),
                JSONObject(["id": "55500000000001@lid"]),
                JSONObject(["id": "123@newsletter", "name": "News"]),
                JSONObject(["id": "status@broadcast"]),
                JSONObject(["id": "201000000003@c.us"]),
            ],
            groups: [JSONObject(["id": group, "subject": "Team"])])
        #expect(chats.map(\.id) == [group, "\(friend)@c.us", "123@newsletter", "status@broadcast", "201000000003@c.us"])
        #expect(chats.map(\.name) == ["Team", "Friend", "News", "status", "201000000003"])
        #expect(chats.map(\.kind) == [.group, .person, .channel, .broadcast, .person])
        #expect(chats.map(\.isArchived) == [true, false, false, false, false])
    }

    @Test func readsReactions() {
        let mapper = WebMapper(directory: directory, account: AccountID(rawValue: me))
        let found = mapper.reactions([
            JSONObject(["msg": "false_\(group)_R1_201000000003@c.us", "emoji": "👍", "sender": "55500000000001@lid",
                        "ts": 1_700_000_000_000]),
            JSONObject(["msg": "true_\(friend)@c.us_R2", "emoji": "", "sender": "\(me)@c.us", "ts": 1_700_000_000]),
            JSONObject(["emoji": "x"]),
        ])
        #expect(found.map(\.emoji) == ["👍", ""])
        #expect(found.first?.message == MessageKey(chatID: group, stanzaID: "R1"))
        #expect(found.first?.senderName == "Friend")
        #expect(found.map(\.sentAt) == [Date(timeIntervalSince1970: 1_700_000_000), Date(timeIntervalSince1970: 1_700_000_000)])
    }

    @Test func repeatedMessagesKeepTheRicherCopy() {
        let key = MessageKey(chatID: "a@c.us", stanzaID: "1")
        let bare = Message(key: key, isFromMe: true, sentAt: nil, kind: .deleted, sourceType: "14", isDeletedAtSource: true)
        let full = Message(key: key, isFromMe: true, sentAt: .distantPast, kind: .text, sourceType: "0", text: "kept")
        for copies in [[bare, full], [full, bare]] {
            let merged = MessageDeduplicator.merge(copies)
            #expect(merged.count == 1)
            #expect(merged.first?.text == "kept")
            #expect(merged.first?.isDeletedAtSource == true)
        }
    }
}
