import Testing
@testable import AskChatsCore

private let me = "201000000001", other = "201000000002", friend = "201000000003@c.us"
private let now: TimeInterval = 1_700_000_000

private func row(_ stanza: String, type: String = "chat", age days: Double = 100, extra: [String: Any] = [:]) -> [String: Any] {
    var model: [String: Any] = ["type": type, "t": now - days * 86400, "body": "text \(stanza)", "from": friend]
    model.merge(extra) { $1 }
    return ["id": "false_\(friend)_\(stanza)", "t": model["t"] ?? 0, "msgRowOpaqueData": "SECRET-OPAQUE", "model": model]
}

private func reader(
    _ browser: FakeBrowser, expected: String? = me, app: BrowserApp? = nil, running: Bool = true,
    settings: WebPullSettings = WebPullSettings(listPage: 3, pollInterval: .zero, timeout: .seconds(2))
) throws -> WebTabReader {
    let chrome = try #require(app ?? BrowserApp.known(bundleID: chromeID))
    return WebTabReader(
        browser: chrome, expected: expected.flatMap(AccountID.init(rawValue:)), runner: browser,
        isRunning: { _ in running }, settings: settings)
}

private let options = PullOptions(recheckSince: Date(timeIntervalSince1970: now - 30 * 86400))

private func key(_ stanza: String) -> MessageKey { MessageKey(chatID: friend, stanzaID: stanza) }

@Suite struct WebTabReaderTests {
    @Test func choosesTheTabWithTheExpectedNumber() async throws {
        let browser = FakeBrowser()
        try await browser.addTab("11", number: other)
        try await browser.addTab("22", number: me, messages: [row("A")])
        let reader = try reader(browser)
        #expect(try await reader.currentAccount() == account(me))
        let sink = RecordingSink()
        try await reader.pull(options: options, into: sink)
        #expect(await sink.messages.map(\.key.stanzaID) == ["A"])
    }

    @Test func reportsTheOnlyOtherNumberSoTheEngineCanRefuse() async throws {
        let browser = FakeBrowser()
        try await browser.addTab("11", number: other)
        #expect(try await reader(browser).currentAccount() == account(other))
    }

    @Test func refusesToGuessBetweenNumbers() async throws {
        let browser = FakeBrowser()
        try await browser.addTab("11", number: other)
        try await browser.addTab("22", number: "201000000004")
        await #expect(throws: SourceError.notReady(.needsWhatsAppTab)) { try await reader(browser).currentAccount() }
        await #expect(throws: SourceError.accountUnreadable) { try await reader(browser, expected: nil).currentAccount() }
    }

    @Test func saysWhenThereIsNoTabAndNeverStartsAClosedBrowser() async throws {
        let browser = FakeBrowser()
        await #expect(throws: SourceError.notReady(.needsWhatsAppTab)) { try await reader(browser).currentAccount() }
        let closed = FakeBrowser()
        await #expect(throws: SourceError.notReady(.needsAppOpen)) {
            try await reader(closed, running: false).currentAccount()
        }
        #expect(await closed.calls.isEmpty)
    }

    @Test func pullsContactsChatsMessagesAndReactions() async throws {
        let browser = FakeBrowser()
        try await browser.addTab(
            "1", number: me, messages: [row("A"), row("B")],
            contacts: [["id": friend, "name": "Friend", "tcToken": "SECRET-TOKEN"]],
            chats: [["id": friend, "archive": true]],
            reactions: [["parentMsgKey": "false_\(friend)_A", "reactionText": "❤️", "senderUserJid": friend,
                         "timestamp": now]])
        let sink = RecordingSink()
        try await reader(browser).pull(options: options, into: sink)
        #expect(await sink.contacts.map(\.name) == ["Friend"])
        #expect(await sink.chats == [Chat(id: friend, kind: .person, name: "Friend", isArchived: true)])
        #expect(await sink.messages.map(\.text) == ["text A", "text B"])
        #expect(await sink.messages.first?.senderName == "Friend")
        #expect(await sink.reactions.map(\.emoji) == ["❤️"])
        #expect(await sink.reported.last?.done == 2)
        #expect(await sink.reported.last?.total == 2)
    }

    @Test func readsWhatEachPersonVotedFor() async throws {
        let poll = row("P", type: "poll_creation", extra: [
            "pollName": "When?", "pollOptions": [["name": "Friday", "localId": 0], ["name": "Sunday", "localId": 7]]])
        func vote(_ sender: String, _ chosen: [Int], on stanza: String = "P") -> [String: Any] {
            ["parentMsgKey": "false_\(friend)_\(stanza)", "sender": sender, "senderTimestampMs": now * 1_000,
             "selectedOptionLocalIds": chosen]
        }
        let browser = FakeBrowser()
        try await browser.addTab(
            "1", number: me, messages: [poll], contacts: [["id": friend, "name": "Friend"]],
            votes: [vote(friend, [0, 7]), vote("\(me)@c.us", []), vote(friend, [3]), vote(friend, [0], on: "gone")])
        let sink = RecordingSink()
        try await reader(browser).pull(options: options, into: sink)
        // An option that is not in the poll and a poll that is not there say nothing.
        #expect(await sink.reactions.map(\.emoji) == ["☑ Friday, Sunday", ""])
        #expect(await sink.reactions.allSatisfy(\.isVote))
        #expect(await sink.reactions.first?.senderName == "Friend")
        #expect(await sink.messages.map(\.text) == ["When?\n• Friday\n• Sunday"])
    }

    @Test func aPageWithoutVotesIsReadAllTheSame() async throws {
        let browser = FakeBrowser()
        try await browser.addTab("1", number: me, messages: [row("A")], votes: nil)
        let sink = RecordingSink()
        try await reader(browser).pull(options: options, into: sink)
        #expect(await sink.messages.map(\.text) == ["text A"])
    }

    @Test func readsOnlyMissingAndRecentMessages() async throws {
        let browser = FakeBrowser()
        let rows = [row("old-archived"), row("old-new"), row("recent-archived", age: 1),
                    row("a", age: 200), row("b", age: 200), row("c", age: 200), row("d", age: 200)]
        try await browser.addTab("1", number: me, messages: rows)
        let archived = Set(["old-archived", "recent-archived", "a", "b", "c", "d"].map(key))
        let sink = RecordingSink(archived: archived)
        try await reader(browser).pull(options: options, into: sink)
        #expect(await sink.asked.count == 7)
        #expect(await sink.messages.map(\.key.stanzaID).sorted() == ["old-new", "recent-archived"])
    }

    @Test func readsTwoThousandAtATime() async throws {
        let browser = FakeBrowser()
        let rows = (0..<4100).map { row("m\(10000 + $0)") }
        try await browser.addTab("1", number: me, messages: rows)
        let sink = RecordingSink()
        try await reader(browser, settings: WebPullSettings(pollInterval: .zero)).pull(options: options, into: sink)
        #expect(await sink.messages.count == 4100)
        #expect(await browser.evaluate("JSON.stringify(bulkReads)", inTab: "1") == "[2000,2000,100]")
    }

    @Test func leavesNothingBehindAndNeverCarriesSecretsOrThumbnails() async throws {
        let browser = FakeBrowser()
        let thumbnail = "/9j/SECRET-THUMB"
        try await browser.addTab("1", number: me, messages: [
            row("img", type: "image", extra: ["body": thumbnail, "mediaKey": "SECRET-KEY", "caption": "sunset"]),
            row("loc", type: "location", extra: ["body": thumbnail, "lat": 1.5, "lng": 2.5]),
            row("new", type: "brand_new", extra: ["body": String(repeating: "QUJD", count: 100)]),
            row("card", type: "vcard", extra: ["body": "BEGIN:VCARD\nFN:Sam\nTEL;type=CELL:+20 100\nPHOTO:SECRET-PHOTO\nEND:VCARD"]),
            row("quote", extra: ["quotedStanzaID": "img", "quotedMsg": ["type": "image", "body": thumbnail]]),
        ])
        let sink = RecordingSink()
        try await reader(browser).pull(options: options, into: sink)
        let replies = await browser.replies.joined()
        #expect(!replies.contains("SECRET") && !replies.contains("QUJD"))
        #expect(await browser.evaluate("JSON.stringify(attributes)", inTab: "1") == "{}")
        let texts = Dictionary(uniqueKeysWithValues: await sink.messages.map { ($0.key.stanzaID, $0) })
        #expect(texts["img"]?.text == "sunset")
        #expect(texts["loc"]?.text == "1.5, 2.5")
        #expect(texts["new"]?.kind == .unknown && texts["new"]?.text == nil)
        #expect(texts["card"]?.text == "Sam +20 100")
        #expect(texts["quote"]?.quotedText == "[image]")
    }

    @Test(arguments: [
        "delete modules.WAWebSchemaMessage", "delete modules.WAWebDBMessageSerialization.messageFromDbRow",
        "delete modules.WAWebSchemaReactions", "delete DATA.stores['group-metadata']", "require = undefined",
        "DATA.stores.message = [[17, {}]]", "DATA.stores.contact = [[1, {}], [2, {}], [3, {}], [4, {}]]",
    ])
    func pullsNothingWhenWhatsAppHasChanged(damage: String) async throws {
        let browser = FakeBrowser()
        try await browser.addTab("1", number: me, messages: [row("A")], contacts: [["id": friend, "name": "F"]])
        await browser.evaluate(damage, inTab: "1")
        let sink = RecordingSink()
        do {
            try await reader(browser).pull(options: options, into: sink)
            Issue.record("expected an error")
        } catch let error as SourceError {
            guard case .unexpectedData = error else { Issue.record("wrong error \(error)"); return }
        }
        #expect(await sink.batches.isEmpty)
    }

    @Test func skipsAnUnreadableMessageButFailsWhenNoneCanBeRead() async throws {
        func broken() -> [String: Any] { row("bad").merging(["broken": true]) { $1 } }
        let browser = FakeBrowser()
        try await browser.addTab("1", number: me, messages: [row("good"), broken()])
        let sink = RecordingSink()
        try await reader(browser).pull(options: options, into: sink)
        #expect(await sink.messages.map(\.key.stanzaID) == ["good"])

        let allBroken = FakeBrowser()
        try await allBroken.addTab("1", number: me, messages: [broken()])
        await #expect(throws: SourceError.self) {
            try await reader(allBroken).pull(options: options, into: RecordingSink())
        }
    }

    @Test func stopsWhenTheTabSignsIntoAnotherNumber() async throws {
        let browser = FakeBrowser()
        try await browser.addTab("1", number: me, messages: [row("A")])
        let reader = try reader(browser)
        _ = try await reader.currentAccount()
        await browser.evaluate("stored['last-wid-md'] = '\"\(other)@c.us\"'", inTab: "1")
        let expected = try #require(account(me)), found = try #require(account(other))
        await #expect(throws: SourceError.accountChanged(expected: expected, found: found)) {
            try await reader.pull(options: options, into: RecordingSink())
        }
    }

    @Test func givesUpWhenThePageNeverAnswers() async throws {
        let browser = FakeBrowser()
        try await browser.addTab("1", number: me)
        await browser.ignoreNavigation()
        let slow = WebPullSettings(pollInterval: .milliseconds(5), timeout: .milliseconds(30))
        await #expect(throws: SourceError.scriptFailed("WhatsApp did not answer in time")) {
            try await reader(browser, settings: slow).pull(options: options, into: RecordingSink())
        }
    }

    @Test func safariRunsTheCodeInThePageItself() async throws {
        let browser = FakeBrowser()
        try await browser.addTab("7/1", number: me, messages: [row("A")])
        let sink = RecordingSink()
        try await reader(browser, app: .safari).pull(options: options, into: sink)
        #expect(await sink.messages.count == 1)
        #expect(await Set(browser.starts) == [.code])
    }

    @Test func permissionAndSettingErrorsSayWhatToDo() async throws {
        let browser = FakeBrowser()
        await browser.fail(with: AppleScriptError(number: -1743, message: "Not authorised"))
        do {
            _ = try await reader(browser).currentAccount()
            Issue.record("expected an error")
        } catch SourceError.notReady(.needsPermission(let text)) {
            #expect(text.contains("Privacy & Security > Automation"))
        }
    }
}
