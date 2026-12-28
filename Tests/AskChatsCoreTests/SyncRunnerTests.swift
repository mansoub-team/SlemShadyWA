import Foundation
import Testing
@testable import AskChatsCore

/// A WhatsApp that has one message and one picture, and counts what is asked of it.
private actor OneChatReader: SourceReader {
    let live: AccountID
    private(set) var asked: [String] = []
    init(live: AccountID) { self.live = live }

    func currentAccount() -> AccountID { live }
    func syncState() -> SyncState {
        asked.append("state")
        return SyncState(isConnected: true, isSyncing: false, newestMessageAt: day(1))
    }
    func pull(options: PullOptions, into sink: any PullSink) async throws {
        asked.append("pull")
        try await sink.receive(PullBatch(messages: [
            message("t", text: "hi", at: day(0)),
            message("p", text: nil, at: day(1), kind: .image, media: MediaInfo(mimeType: "image/jpeg")),
        ]))
    }
    func file(for request: MediaRequest) -> MediaFile {
        asked.append("file")
        return MediaFile(data: Data("picture".utf8), fileExtension: "jpg")
    }
}

private struct FixedWords: TextRecognizing {
    var languages: [String] { ["ar-SA", "en-US"] }
    func text(in url: URL) throws -> String { "InstaPay 500 EGP" }
}

private actor Opened: WhatsAppOpening {
    private(set) var count = 0
    func isRunning(_ source: DetectedSource) -> Bool { true }
    func open(_ source: DetectedSource) -> OpenOutcome { count += 1; return .opened }
}

@Suite struct SyncRunnerTests {
    private let source = DetectedSource(
        id: "firefox/a", kind: .firefox, appName: "Firefox", bundleID: "org.mozilla.firefox", profileName: "Sales",
        account: accountA, readiness: .ready)

    private func runner(
        _ store: ArchiveStore, _ reader: OneChatReader, _ opened: Opened, _ scratch: Scratch,
        settings: SyncSettings = SyncSettings()
    ) -> SyncRunner {
        let clock = Clock()
        return SyncRunner(
            store: store, media: MediaFolder(root: scratch.path("media")), settings: { settings },
            freshener: Freshener(opener: opened, now: { clock.now }, sleep: { clock.advance($0) }),
            recognizer: FixedWords(), makeReader: { _ in reader })
    }

    @Test func oneSyncBringsMessagesFilesAndTheirWords() async throws {
        let store = try memoryStore(), reader = OneChatReader(live: accountA), scratch = try Scratch()
        let report = try await runner(store, reader, Opened(), scratch).run(source, approval: BackupApproval(userApproved: accountA))
        #expect(report.messages.added == 2 && report.filesSaved == 1 && report.picturesRead == 1)
        #expect(report.isUpToDate && report.newestMessageAt == day(1) && report.notes.isEmpty)
        #expect(report.source == "Firefox · Sales")
        #expect(try store.search("instapay", account: accountA, limit: 5).count == 1)
    }

    @Test func everythingThatNeedsWhatsAppComesBeforeThePictures() async throws {
        let steps = StepList(), reader = OneChatReader(live: accountA)
        _ = try await runner(try memoryStore(), reader, Opened(), try Scratch())
            .run(source, approval: BackupApproval(userApproved: accountA)) { await steps.add($0) }
        // The last count of pictures is passed on without holding up the sync.
        while await steps.all.last != .readingPictures(done: 1, total: 1) { await Task.yield() }
        let all = await steps.all
        #expect(all.contains(.checkingForMore))
        let end = all.firstIndex { !$0.needsWhatsApp } ?? 0
        #expect(all[end...].allSatisfy { !$0.needsWhatsApp })
        let stored = all.firstIndex { $0.hasMessages } ?? 0
        #expect(end > stored && stored > 0)
        #expect(all[..<stored].allSatisfy { !$0.hasMessages } && all[stored...].allSatisfy(\.hasMessages))
    }

    @Test func filesNotAskedForYetAreNotCalledMissing() async throws {
        let store = try memoryStore(), reader = OneChatReader(live: accountA)
        let settings = SyncSettings(pace: MediaPace(files: 0))
        let report = try await runner(store, reader, Opened(), try Scratch(), settings: settings)
            .run(source, approval: BackupApproval(userApproved: accountA))
        #expect(report.filesSaved == 0 && report.filesMissing == 0 && report.filesWaiting == 1)
    }

    @Test func aStopWhileFilesAreSavedEndsTheSyncAndKeepsTheMessages() async throws {
        let store = try memoryStore(), reader = OneChatReader(live: accountA), scratch = try Scratch(), steps = StepList()
        let runner = runner(store, reader, Opened(), scratch)
        await #expect(throws: CancellationError.self) {
            try await runner.run(source, approval: BackupApproval(userApproved: accountA)) { step in
                await steps.add(step)
                if case .savingFiles = step { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        #expect(try store.accounts().first?.messageCount == 2)
        #expect(await !reader.asked.contains("file"))
        #expect(await steps.all.allSatisfy(\.needsWhatsApp), "Pictures are not read after a stop.")
    }

    @Test func aNumberThatIsOffIsNotEvenOpened() async throws {
        let store = try memoryStore(), reader = OneChatReader(live: accountA), opened = Opened()
        try store.setMode(.never, for: accountA)
        await #expect(throws: BackupError.numberIsOff(accountA)) {
            try await runner(store, reader, opened, try Scratch()).run(source, approval: BackupApproval(userApproved: accountA))
        }
        #expect(await reader.asked.isEmpty)
        #expect(await opened.count == 0)
    }

    @Test func aYesForAnotherNumberStartsNothing() async throws {
        let reader = OneChatReader(live: accountA)
        await #expect(throws: SourceError.accountUnreadable) {
            try await runner(try memoryStore(), reader, Opened(), try Scratch())
                .run(source, approval: BackupApproval(userApproved: accountB))
        }
        #expect(await reader.asked.isEmpty)
    }
}

private actor StepList {
    private(set) var all: [SyncStep] = []
    func add(_ step: SyncStep) { all.append(step) }
}

/// Time that passes only when somebody sleeps.
private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { time } }
    func advance(_ duration: Duration) { lock.withLock { time += Double(duration.components.seconds) } }
}
