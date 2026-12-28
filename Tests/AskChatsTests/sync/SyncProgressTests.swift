import AskChatsCore
import Foundation
import Testing
@testable import AskChats

private let sales = AccountID(rawValue: "201000000001")!
private let start = Date(timeIntervalSince1970: 1_800_000_000)

private let firefox = DetectedSource(
    id: "firefox/a", kind: .firefox, appName: "Firefox", bundleID: "x", account: sales, readiness: .ready)
private let request = BackupRequest(source: firefox, account: sales, label: nil, lastBackupAt: nil)

@Suite struct TimeLeftTests {
    private func left(_ steps: [(TimeInterval, SyncStep)]) -> TimeInterval? {
        var estimate = TimeLeft()
        for (seconds, step) in steps { estimate.follow(step, at: start.addingTimeInterval(seconds)) }
        return estimate.seconds
    }

    @Test func comesFromTheSpeedOfTheStepSoFar() {
        #expect(left([(0, .savingFiles(done: 0, total: 100)), (10, .savingFiles(done: 25, total: 100))]) == 30)
        // The time an earlier step took says nothing about this one.
        #expect(left([
            (0, .readingMessages(done: 0, total: 10)), (100, .savingFiles(done: 0, total: 100)),
            (110, .savingFiles(done: 50, total: 100)),
        ]) == 10)
    }

    @Test func saysNothingBeforeItCanKnow() {
        #expect(left([(0, .savingFiles(done: 0, total: 100)), (4, .savingFiles(done: 50, total: 100))]) == nil)
        #expect(left([(0, .savingFiles(done: 0, total: 1_000)), (60, .savingFiles(done: 1, total: 1_000))]) == nil)
        #expect(left([(0, .checkingForMore), (60, .checkingForMore)]) == nil)
    }

    @Test func isGivenInRoundWords() {
        #expect(Strings.Sync.timeLeft(20) == "less than a minute left")
        #expect(Strings.Sync.timeLeft(130) == "about 2 min left")
        #expect(Strings.Sync.timeLeft(4_000) == "about 2 h left")
    }
}

@Suite struct SyncWordsTests {
    @Test func theUserHearsWhenWhatsAppMayBeClosed() {
        #expect(Strings.Sync.advice(.readingMessages(done: 1, total: 2)) == Strings.Backup.keepOpen)
        #expect(Strings.Sync.advice(.savingFiles(done: 1, total: 2)) == Strings.Backup.messagesReady)
        #expect(Strings.Sync.advice(.readingPictures(done: 1, total: 2)) == Strings.Backup.finishedWithWhatsApp)
    }

    @Test func aConnectedWhatsAppIsNotSaidToBeConnecting() {
        #expect(!Strings.Sync.step(.checkingForMore).contains("connect"))
        #expect(!Strings.Status.syncing(.checkingForMore).contains("waiting"))
    }
}

/// Goes through the steps it is told to, one at a time, and then ends as told.
private actor StepRunner: SyncRunning {
    private var gate: CheckedContinuation<Void, Never>?
    private var isOpen = false
    let steps: [SyncStep]
    let error: (any Error)?
    init(_ steps: [SyncStep], error: (any Error)? = nil) { self.steps = steps; self.error = error }

    func finish() { isOpen = true; gate?.resume(); gate = nil }

    func run(
        _ source: DetectedSource, approval: BackupApproval, onStep: @escaping @Sendable (SyncStep) async -> Void
    ) async throws -> SyncReport {
        for step in steps { await onStep(step) }
        await withTaskCancellationHandler {
            if !isOpen, !Task.isCancelled { await withCheckedContinuation { gate = $0 } }
        } onCancel: { Task { await self.finish() } }
        if Task.isCancelled { throw SourceError.scriptFailed("cut off") }
        if let error { throw error }
        return DemoBackupRunner.report(for: approval.account, source: source.title)
    }
}

@MainActor @Suite struct BackgroundSyncTests {
    private func start(_ runner: StepRunner) async throws -> (BackupModel, SyncCenter) {
        let sync = SyncCenter(runner: runner, client: ArchiveClient(archive: try ArchiveStore(inMemory: ())))
        let backup = BackupModel(sync: sync)
        backup.ask(request)
        backup.start(approval: BackupApproval(userApproved: sales))
        while sync.activity?.step == nil { try await Task.sleep(for: .milliseconds(2)) }
        return (backup, sync)
    }

    private func settle(_ backup: BackupModel) async throws {
        while backup.stage.isRunning { try await Task.sleep(for: .milliseconds(2)) }
    }

    @Test func aHiddenSyncGoesOnAndEndsQuietly() async throws {
        let runner = StepRunner([.readingMessages(done: 1, total: 2)])
        let (backup, sync) = try await start(runner)
        backup.hide()
        #expect(backup.request == nil && sync.isBusy && backup.stage.isRunning)
        await runner.finish()
        try await settle(backup)
        #expect(backup.request == nil && backup.stage == .confirm)
        guard case .done = sync.progress[sales] else { Issue.record("The sync has to finish."); return }
    }

    @Test func askingAgainShowsTheRunningSync() async throws {
        let runner = StepRunner([.readingMessages(done: 1, total: 2)])
        let (backup, _) = try await start(runner)
        backup.hide()
        backup.ask(request)
        #expect(backup.request == request && backup.stage.isRunning)
        await runner.finish()
        try await settle(backup)
        guard case .finished = backup.stage else { Issue.record("An open sheet shows the result."); return }
    }

    @Test func aHiddenSyncThatFailsComesBack() async throws {
        let runner = StepRunner([.readingMessages(done: 1, total: 2)], error: SourceError.fileUnavailable)
        let (backup, _) = try await start(runner)
        backup.hide()
        await runner.finish()
        try await settle(backup)
        guard case .failed = backup.stage else { Issue.record("A failure must be shown."); return }
        #expect(backup.request == request)
    }

    @Test func stoppingFromTheStatusBarIsNotAFailure() async throws {
        let (backup, sync) = try await start(StepRunner([.readingMessages(done: 1, total: 2)]))
        backup.hide()
        sync.stop()
        try await settle(backup)
        #expect(backup.request == nil && !sync.isBusy)
        guard case .failed(let words) = sync.progress[sales] else { Issue.record("It did not finish."); return }
        #expect(words.contains(Strings.Failure.stopped))
    }

    @Test func theChatsAppearAsSoonAsTheirMessagesAreStored() async throws {
        let runner = StepRunner([
            .readingMessages(done: 1, total: 1), .savingFiles(done: 0, total: 9), .savingFiles(done: 1, total: 9),
        ])
        let sync = SyncCenter(runner: runner, client: ArchiveClient(archive: try ArchiveStore(inMemory: ())))
        var reloads = 0
        sync.onFinish = { reloads += 1 }
        let run = Task { try await sync.run(firefox, account: sales, approve: { BackupApproval(userApproved: sales) }) }
        while reloads == 0 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(sync.isBusy && reloads == 1)
        await runner.finish()
        _ = try await run.value
        #expect(reloads == 2)
    }
}
