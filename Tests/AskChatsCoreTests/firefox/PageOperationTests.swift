import Foundation
import Testing
@testable import AskChatsCore

private let me = "201000000001", other = "201000000002", friend = "201000000003@c.us"
private let group = "120363000000000001@g.us", hidden = "55500000000001@lid"

private func message(_ id: String, _ model: [String: Any]) -> [String: Any] {
    ["id": id, "t": 1_700_000_000, "model": model]
}

private func media(
    _ id: String, path: String, size: Int = 3, extra: [String: Any] = [:]
) -> [String: Any] {
    var model: [String: Any] = [
        "type": "document", "directPath": path, "mediaKey": "SECRET-KEY", "size": size, "mimetype": "application/pdf",
    ]
    model.merge(extra) { $1 }
    return message(id, model)
}

private func request(
    _ stanza: String, chat: String = friend, fromMe: Bool = false, name: String? = "invoice.PDF"
) -> MediaRequest {
    MediaRequest(
        id: 1, key: MessageKey(chatID: chat, stanzaID: stanza), isFromMe: fromMe, senderID: nil, kind: .document,
        media: MediaInfo(fileName: name), sentAt: nil)
}

private func reader(
    _ browser: FakeBrowser, expected: String? = me, piece: Int = 1_000_000
) throws -> WebTabReader {
    let chrome = try #require(BrowserApp.known(bundleID: chromeID))
    let settings = WebPullSettings(listPage: 3, pollInterval: .zero, timeout: .seconds(30), replyPiece: piece)
    return WebTabReader(
        browser: chrome, expected: expected.flatMap(AccountID.init(rawValue:)), runner: browser,
        isRunning: { _ in true }, settings: settings)
}

private func patterned(_ count: Int) -> Data { Data((0..<count).map { UInt8($0 % 251) }) }

@Suite struct PageFileTests {
    private func browser(_ messages: sending [[String: Any]], contacts: sending [[String: Any]] = []) async throws -> FakeBrowser {
        let browser = FakeBrowser()
        try await browser.addTab("1", number: me, messages: messages, contacts: contacts)
        return browser
    }

    @Test func fetchesOneFileAndNeverCarriesItsKey() async throws {
        let browser = try await browser([media("false_\(friend)_A", path: "size:1000")])
        let file = try await reader(browser).file(for: request("A"))
        #expect(file == MediaFile(data: patterned(1000), fileExtension: "pdf"))
        #expect(await !browser.replies.joined().contains("SECRET"))
        #expect(await browser.evaluate("JSON.stringify(attributes)", inTab: "1") == "{}")
    }

    @Test func findsGroupOwnAndHiddenIdentityMessages() async throws {
        let browser = try await browser(
            [
                media("false_\(group)_G_201000000003@c.us", path: "size:1"),
                media("true_\(friend)_M", path: "size:2"),
                media("false_\(hidden)_H", path: "size:3"),
                media("false_201000000003@s.whatsapp.net_S", path: "size:4"),
                media("false_\(friend)_AB", path: "size:5"),
            ],
            contacts: [["id": hidden, "phoneNumber": friend]])
        let reader = try reader(browser)
        #expect(try await reader.file(for: request("G", chat: group)).data.count == 1)
        #expect(try await reader.file(for: request("M", fromMe: true)).data.count == 2)
        #expect(try await reader.file(for: request("H")).data.count == 3)
        #expect(try await reader.file(for: request("S")).data.count == 4)
        // Neither a longer stanza ID, nor the other direction, nor another chat is this message.
        for wrong in [request("A"), request("M"), request("G")] {
            await #expect(throws: SourceError.fileUnavailable) { try await reader.file(for: wrong) }
        }
    }

    @Test(arguments: [
        "status:404", "status:410", "name:MediaNotFoundError", "name:MediaNotOnPhone",
    ])
    func saysWhenWhatsAppNoLongerHasTheFile(path: String) async throws {
        let browser = try await browser([media("false_\(friend)_A", path: path)])
        await #expect(throws: SourceError.fileUnavailable) { try await reader(browser).file(for: request("A")) }
    }

    @Test func otherDownloadFailuresAreNotTakenForAMissingFile() async throws {
        let browser = try await browser([media("false_\(friend)_A", path: "status:500")])
        await #expect(throws: SourceError.unexpectedData("the page reported a download error Error")) {
            try await reader(browser).file(for: request("A"))
        }
    }

    @Test func leavesTextAndViewOnceAlone() async throws {
        let browser = try await browser([
            message("false_\(friend)_T", ["type": "chat", "body": "hello"]),
            media("false_\(friend)_V", path: "size:3", extra: ["isViewOnce": true]),
        ])
        for stanza in ["T", "V", "gone"] {
            await #expect(throws: SourceError.fileUnavailable) { try await reader(browser).file(for: request(stanza)) }
        }
        #expect(await browser.evaluate("JSON.stringify(downloads)", inTab: "1") == "[]")
    }

    @Test func refusesFilesOverTheLimit() async throws {
        let limit = 25 * 1024 * 1024
        let browser = try await browser([
            media("false_\(friend)_said", path: "size:3", size: limit + 1),
            media("false_\(friend)_grew", path: "size:\(limit + 1)", size: 3),
        ])
        await #expect(throws: MediaTooLarge()) { try await reader(browser).file(for: request("said")) }
        #expect(await browser.evaluate("JSON.stringify(downloads)", inTab: "1") == "[]")
        await #expect(throws: MediaTooLarge()) { try await reader(browser).file(for: request("grew")) }
    }

    @Test func aFileAtTheLimitCrossesAppleScriptInPieces() async throws {
        let limit = 25 * 1024 * 1024
        let browser = try await browser([media("false_\(friend)_A", path: "size:\(limit)", size: limit)])
        let file = try await reader(browser).file(for: request("A"))
        #expect(file.data == patterned(limit))
        // Base64 of 25 MB is about 35 million characters.
        #expect(await browser.replies.filter { $0.utf8.count > 900_000 }.count >= 30)
        #expect(await browser.replies.allSatisfy { $0.utf8.count < 1_100_000 })
    }

    @Test(arguments: [1, 2, 7])
    func answersReadInPiecesArriveWhole(piece: Int) async throws {
        let words = "مرحبا \u{301} 👩‍👩‍👧 \" \\ end"
        let browser = FakeBrowser()
        try await browser.addTab("1", number: me, messages: [
            message("false_\(friend)_A", ["type": "chat", "body": words, "t": 1_700_000_000]),
        ])
        let sink = RecordingSink()
        try await reader(browser, piece: piece).pull(
            options: PullOptions(recheckSince: .distantPast), into: sink)
        #expect(await sink.messages.map(\.text) == [words])
    }

    @Test func anotherNumbersPageIsNeverAskedForFiles() async throws {
        let browser = FakeBrowser()
        try await browser.addTab("1", number: other, messages: [media("false_\(friend)_A", path: "size:3")])
        let expected = try #require(account(me)), found = try #require(account(other))
        await #expect(throws: SourceError.accountChanged(expected: expected, found: found)) {
            try await reader(browser).file(for: request("A"))
        }
        await #expect(throws: SourceError.accountChanged(expected: expected, found: found)) {
            try await reader(browser).syncState()
        }
        #expect(await browser.evaluate("JSON.stringify(downloads)", inTab: "1") == "[]")
    }

    /// Six files whose downloads end only when `finish` is evaluated in the page.
    private func slowPage() async throws -> (FakeBrowser, [MediaRequest]) {
        let names = ["A", "B", "C", "D", "E", "F"]
        let browser = FakeBrowser()
        try await browser.addTab("1", number: me, messages: names.map { media("false_\(friend)_\($0)", path: "size:3") })
        await browser.evaluate("""
            var held = [], finish = () => held.splice(0).forEach(done => done());
            modules.WAWebDownloadManager.downloadManager.downloadAndMaybeDecrypt = options => {
              downloads.push(options.directPath);
              return new Promise(done => held.push(() => done(new Uint8Array(3).buffer))) }; ''
            """, inTab: "1")
        return (browser, names.map { request($0) })
    }

    private func waitFor(_ count: Int, downloadsIn browser: FakeBrowser) async throws {
        for _ in 0..<2_000 where await browser.evaluate("'' + downloads.length", inTab: "1") != "\(count)" {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(await browser.evaluate("'' + downloads.length", inTab: "1") == "\(count)")
    }

    @Test func aStoppedRunStartsNoFurtherDownload() async throws {
        let (browser, wanted) = try await slowPage()
        let reader = try reader(browser)
        let run = Task { try await reader.files(for: wanted) }
        try await waitFor(3, downloadsIn: browser)
        run.cancel()
        await #expect(throws: CancellationError.self) { try await run.value }
        await browser.evaluate("finish()", inTab: "1")
        #expect(await browser.evaluate("'' + downloads.length", inTab: "1") == "3")
        #expect(await browser.evaluate("'' + ('data-askc-files' in attributes)", inTab: "1") == "false")
    }

    @Test func aNewerRunTakesOverSoTwoNeverDownloadSideBySide() async throws {
        let (browser, wanted) = try await slowPage()
        let first = try reader(browser), second = try reader(browser)
        let old = Task { try await first.files(for: wanted) }
        try await waitFor(3, downloadsIn: browser)
        let new = Task { try await second.files(for: [wanted[5]]) }
        try await waitFor(4, downloadsIn: browser)
        await browser.evaluate("finish()", inTab: "1")
        let file = FileOutcome.file(MediaFile(data: Data(count: 3), fileExtension: "pdf"))
        #expect(try await old.value == [file, file, file, .notTried, .notTried, .notTried])
        #expect(try await new.value == [file])
        #expect(await browser.evaluate("'' + downloads.length", inTab: "1") == "4")
        #expect(await browser.evaluate("JSON.stringify(attributes)", inTab: "1") == "{}")
    }

    @Test func namesFilesAfterTheirType() {
        #expect(FileEnding.of(name: nil, mimeType: "audio/ogg; codecs=opus") == "ogg")
        #expect(FileEnding.of(name: "noending", mimeType: "image/jpeg") == "jpg")
        #expect(FileEnding.of(name: "a.DocX", mimeType: "image/jpeg") == "docx")
        #expect(FileEnding.of(name: nil, mimeType: "application/pdf") == "pdf")
        #expect(FileEnding.of(name: nil, mimeType: nil) == nil)
    }
}

@Suite struct PageStateTests {
    private func state(_ changes: String = "") async throws -> SyncState {
        let browser = FakeBrowser()
        try await browser.addTab("1", number: me, chats: [["id": friend, "t": 1_600_000_000], ["id": group, "t": 1_700_000_000]])
        await browser.evaluate(changes, inTab: "1")
        return try await reader(browser).syncState()
    }

    private let newest = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func missingModulesCountAsIdleButLeaveTheConnectionOpen() async throws {
        #expect(try await state()
            == SyncState(isConnected: true, isSyncing: false, newestMessageAt: newest, isConfirmed: false))
        let bare = try await state("require = undefined; delete DATA.stores.chat")
        #expect(bare == SyncState(isConnected: true, isSyncing: false, newestMessageAt: nil, isConfirmed: false))
    }

    @Test(arguments: [
        ("modules.WAWebSocketModel = {Socket: {state: 'CONNECTED', hasSynced: true}}", true, false),
        ("modules.WAWebSocketModel = {Socket: {state: 'OPENING'}}", false, false),
        ("modules.WAWebSocketModel = {Socket: {state: 'CONNECTED', hasSynced: false}}", true, true),
        ("modules.WAWebOfflineHandler = {OfflineMessageHandler: {isResumeFromRestartComplete: () => false}}", true, true),
        ("modules.WAWebOfflineHandler = {OfflineMessageHandler: {isResumeFromRestartComplete: () => true, "
            + "isResumeOnSocketDisconnectInProgress: () => true}}", true, true),
        ("modules.WAWebOfflineHandler = {OfflineMessageHandler: {isResumeFromRestartComplete: () => { throw 1 }}}",
         true, false),
        ("modules.WAWebHistorySyncProgressModel = {getHistorySyncProgressModel: () => "
            + "({incomplete: true, realProgress: 40, remainingPausedSeconds: null})}", true, true),
        ("modules.WAWebHistorySyncProgressModel = {getHistorySyncProgressModel: () => "
            + "({incomplete: true, realProgress: 100, remainingPausedSeconds: null})}", true, false),
    ])
    func readsWhatWhatsAppSaysAboutItself(changes: String, isConnected: Bool, isSyncing: Bool) async throws {
        let found = try await state(changes)
        #expect(found == SyncState(
            isConnected: isConnected, isSyncing: isSyncing, newestMessageAt: newest,
            isConfirmed: changes.contains("WAWebSocketModel")))
    }
}
