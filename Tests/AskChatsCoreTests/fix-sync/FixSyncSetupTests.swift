import Foundation
import GRDB
import Testing
@testable import AskChatsCore

private let chrome = "com.google.Chrome"

private actor FixSyncOpener: WhatsAppOpening {
    private(set) var asked: [String] = []
    func isRunning(_ source: DetectedSource) -> Bool { true }
    func open(_ source: DetectedSource) -> OpenOutcome { asked.append("open"); return .unreadableTab }
    func openAnyway(_ source: DetectedSource) -> OpenOutcome { asked.append("anyway"); return .opened }
}

/// Reports whether anything reached the sink after the number was switched off.
private struct FixSyncSwitchedOffReader: SourceReader {
    var store: ArchiveStore
    var asksFirst: Bool
    func currentAccount() async throws -> AccountID { accountA }
    func pull(options: PullOptions, into sink: any PullSink) async throws {
        try await sink.receive(batch(message("before")))
        try store.setMode(.never, for: accountA)
        if asksFirst { _ = try await sink.missing(from: [MessageKey(chatID: chatOne, stanzaID: "x")]) }
        try await sink.receive(batch(message("after")))
    }
}

private func freshen(_ reader: SetupFakeReader, _ opener: FixSyncOpener) async throws -> Freshness {
    let clock = reader.clock
    return try await Freshener(opener: opener, now: { clock.now }, sleep: { clock.advance($0) })
        .bringUpToDate(setupSource(), reader: reader)
}

private func pictures(_ count: Int) throws -> (ArchiveStore, Scratch, MediaFolder) {
    let store = try memoryStore()
    let messages = (1...count).map { number in
        message("m\(number)", at: day(Double(number)), kind: .image, media: MediaInfo(mimeType: "image/jpeg"))
    }
    _ = try store.merge(PullBatch(messages: messages), into: accountA, at: day(0))
    let scratch = try Scratch()
    return (store, scratch, MediaFolder(root: scratch.path("media")))
}

@Suite struct FixSyncSetupTests {
    @Test func largeFilesAreNotedAndNeverStopTheRun() async throws {
        let (store, _, folder) = try pictures(8)
        var reader = SetupFakeReader()
        reader.files = { _ in throw MediaTooLarge() }
        reader.state = { _ in SyncState(isConnected: false, isSyncing: false, newestMessageAt: nil) }
        let result = try await MediaSync.fetchMissing(
            account: accountA, reader: reader, store: store, folder: folder, kinds: [.image], sleep: { _ in })
        #expect(result == MediaSyncResult(unavailable: 8))
        let reasons = try await store.database.read { try String.fetchAll($0, sql: "SELECT DISTINCT reason FROM mediaAttempt") }
        #expect(reasons == ["too large"])
    }

    @Test func aLargeFileStartsTheFailureCountAgain() async throws {
        let (store, _, folder) = try pictures(9)
        var reader = SetupFakeReader()
        reader.files = { request in
            if request.key.stanzaID == "m5" { throw MediaTooLarge() }
            throw SourceError.scriptFailed("no")
        }
        let result = try await MediaSync.fetchMissing(
            account: accountA, reader: reader, store: store, folder: folder, kinds: [.image], sleep: { _ in })
        #expect(result.unavailable == 9 && result.stopped == nil)
    }

    @Test(arguments: [false, true])
    func aNumberSwitchedOffDuringASyncStopsIt(asksFirst: Bool) async throws {
        let store = try memoryStore()
        await #expect(throws: BackupError.numberIsOff(accountA)) {
            try await BackupEngine(store: store).run(
                FixSyncSwitchedOffReader(store: store, asksFirst: asksFirst), sourceID: "test",
                approval: BackupApproval(userApproved: accountA))
        }
        #expect(try allMessages(store).map(\.message.key.stanzaID) == ["before"])
    }

    @Test func aTabWithoutANumberIsGivenTimeAndThenTheRightProfileIsOpenedOnce() async throws {
        let opener = FixSyncOpener()
        var reader = SetupFakeReader()
        reader.account = { time in
            if time < 30 { throw SourceError.accountUnreadable }
            return accountA
        }
        let result = try await freshen(reader, opener)
        #expect(result.isUpToDate && result.openedWhatsApp)
        #expect(await opener.asked == ["open", "anyway"])
    }

    @Test func aTabThatOnlyNeededLoadingOpensNothingMore() async throws {
        let opener = FixSyncOpener()
        var reader = SetupFakeReader()
        reader.account = { time in
            if time < 6 { throw SourceError.accountUnreadable }
            return accountA
        }
        #expect(try await freshen(reader, opener).isUpToDate)
        #expect(await opener.asked == ["open"])
    }

    @Test func aProfileThatStaysSignedOutIsStillCalledSignedOut() async throws {
        let opener = FixSyncOpener()
        var reader = SetupFakeReader()
        reader.account = { _ in throw SourceError.accountUnreadable }
        await #expect(throws: FreshenError.signedOut(appName: "Test Browser")) { try await freshen(reader, opener) }
        #expect(await opener.asked == ["open", "anyway"])
    }

    @Test func theOpenerOpensTheWantedProfileOnlyWhenAsked() async throws {
        let launcher = SetupFakeLauncher()
        let opener = SourceOpener(
            launcher: launcher, isRunning: { _ in true },
            tabs: FakeTabLookup(fallback: .tabs([WhatsAppTab(id: "1", number: nil)])))
        #expect(try await opener.open(setupSource()) == .unreadableTab)
        #expect(await launcher.runs.isEmpty)
        #expect(try await opener.openAnyway(setupSource()) == .opened)
        #expect(await launcher.runs.first?.contains("--profile-directory=Default") == true)
        // Safari cannot be told which profile, so a second tab would help nobody.
        let safari = setupSource(.safari, bundleID: "com.apple.Safari", profile: nil)
        #expect(try await opener.open(safari) == .alreadyOpen)
    }

    @Test func aClosedSafariStillOffersTheNumbersItWasReadFrom() async throws {
        let home = try TempFolder()
        var closed = environment(home)
        closed.safariNumbers = { [accountA] }
        let found = await SafariScanner(environment: closed).scan()
        #expect(found.map(\.id) == ["com.apple.Safari/\(accountA.rawValue)"])
        #expect(found.first?.readiness == .needsAppOpen && found.first?.canSync == true)
        var empty = environment(home, running: ["com.apple.Safari"])
        empty.safariNumbers = { [accountA] }
        #expect(await SafariScanner(environment: empty).scan().map(\.readiness) == [.needsWhatsAppTab])
    }

    @Test func theLastSuccessfulSyncSaysWhetherANumberLivesInSafari() throws {
        let store = try memoryStore()
        func ran(_ account: AccountID, _ source: String, at date: Date, error: String? = nil) throws {
            let run = try store.beginRun(account: account, sourceID: source, at: date)
            try store.finishRun(run, result: MergeResult(), error: error, at: date)
        }
        try ran(accountA, "com.google.Chrome/Default", at: day(0))
        try ran(accountA, "com.apple.Safari/\(accountA.rawValue)", at: day(1))
        try ran(accountA, "com.google.Chrome/Default", at: day(2), error: "closed")
        try ran(accountB, "com.apple.Safari/\(accountB.rawValue)", at: day(0))
        try ran(accountB, "com.google.Chrome/Default", at: day(1))
        #expect(SafariScanner.numbers(lastReadFromSafariIn: store) == [accountA])
    }
}
