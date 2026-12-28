import AskChatsCore
import Foundation
import Observation

/// Runs every sync, one at a time, whoever asked for it, and holds the questions that wait for the user.
@MainActor @Observable
final class SyncCenter {
    struct Activity: Equatable {
        var account: AccountID
        var source: String
        var step: SyncStep?
        var timeLeft = TimeLeft()
    }

    private(set) var activity: Activity?
    /// The latest state of each number asked for since the app opened.
    private(set) var progress: [AccountID: SyncProgress] = [:]
    /// Oldest first. The window shows them one after another.
    private(set) var questions: [AppQuestion] = []

    /// Reloads the lists: after a sync, and as soon as its messages are stored, while files still arrive.
    @ObservationIgnored var onFinish: () async -> Void = {}
    /// Supplies fresh numbers and sources before a plan is made.
    @ObservationIgnored var lookAround: () async -> (accounts: [AccountSummary], sources: [DetectedSource]) = { ([], []) }

    private let runner: any SyncRunning
    private let client: ArchiveClient
    private let preferences: Preferences
    private let now: () -> Date
    /// The runs asked for and not finished, in order, by number.
    private var jobs: [AccountID: [Task<SyncReport, any Error>]] = [:]
    private var last: Task<Void, Never>?
    private var running = 0

    init(
        runner: any SyncRunning, client: ArchiveClient, preferences: Preferences = .memory(),
        now: @escaping () -> Date = { .now }
    ) {
        self.runner = runner
        self.client = client
        self.preferences = preferences
        self.now = now
    }

    /// An update or quit should wait while this is true.
    var isBusy: Bool { running > 0 }

    // MARK: Running

    /// Waits for the syncs before it, then runs. `approve` is asked only when its turn comes, so an approval does
    /// not grow old in the queue and a number switched off meanwhile is not read.
    func run(
        _ source: DetectedSource, account: AccountID, approve: @escaping @MainActor () async throws -> BackupApproval,
        onStep: @escaping @MainActor (SyncStep) -> Void = { _ in }
    ) async throws -> SyncReport {
        let previous = last
        running += 1
        progress[account] = .waiting
        let job: Task<SyncReport, any Error> = Task { () throws -> SyncReport in
            try await Self.wait(for: previous)
            try Task.checkCancellation()
            preferences.noteAttempt(account)
            let approval = try await approve()
            // Cleared here, so that a sync stopped while queued leaves the running one's activity alone.
            defer { activity = nil }
            activity = Activity(account: account, source: source.title, step: nil)
            progress[account] = .running(nil)
            return try await runner.run(source, approval: approval) { step in await self.follow(step, onStep) }
        }
        // The next one waits for both: a job stopped in the queue ends before the ones in front of it.
        last = Task {
            _ = await previous?.value
            _ = try? await job.value
        }
        jobs[account, default: []].append(job)
        var result = await withTaskCancellationHandler { await job.result } onCancel: { job.cancel() }
        jobs[account]?.removeAll { $0 == job }
        // Stopping can surface as any error of the step it interrupts.
        if case .failure = result, job.isCancelled { result = .failure(CancellationError()) }
        running -= 1
        switch result {
        case .success(let report): progress[account] = .done(report)
        // A second request for the number that is running must not mark that run as failed.
        case .failure(let error) where activity?.account != account:
            progress[account] = .failed(FailureAdvice(error).text)
        case .failure: break
        }
        await onFinish()
        return try result.get()
    }

    /// Ends the sync that is running. What it stored so far stays.
    func stop() {
        guard let account = activity?.account else { return }
        jobs[account]?.first?.cancel()
    }

    /// Returns when `previous` is done, or throws as soon as this task is cancelled.
    private static func wait(for previous: Task<Void, Never>?) async throws {
        guard let previous else { return }
        // A stream stops waiting on cancellation, which a task's value does not.
        let (done, continuation) = AsyncStream.makeStream(of: Void.self)
        Task {
            await previous.value
            continuation.finish()
        }
        for await _ in done {}
        try Task.checkCancellation()
    }

    private func follow(_ step: SyncStep, _ onStep: @MainActor (SyncStep) -> Void) {
        guard let current = activity else { return }
        activity?.step = step
        activity?.timeLeft.follow(step, at: now())
        progress[current.account] = .running(step)
        onStep(step)
        if step.hasMessages, current.step?.hasMessages != true { Task { await onFinish() } }
    }

    /// Starts what may start, asks what must be asked, and returns at once.
    @discardableResult
    func sync(_ accounts: [AccountID]?, trigger: SyncPlan.Trigger) async -> SyncAnswer {
        let (known, sources) = await lookAround()
        // "Everything" means the numbers the user added, not every number that happens to be on this Mac.
        let wanted = (accounts ?? known.map(\.id)).uniqued()
        for account in wanted where !isActive(account) {
            let summary = known.first { $0.id == account }
            let plan = SyncPlan.decide(
                account, summary: summary, sources: sources, trigger: trigger,
                lastAttempt: preferences.lastAttempt(account))
            switch plan {
            case .skip: break
            case .off: progress[account] = .off
            case .failed(let reason): progress[account] = .failed(reason)
            case .ask:
                progress[account] = .needsYes
                ask(.sync(account))
            case .start(let source):
                progress[account] = .waiting
                Task { _ = try? await run(source, account: account, approve: { [client] in try await client.standingApproval(for: account) }) }
            }
        }
        return answer(for: wanted, known: known)
    }

    func answer(for accounts: [AccountID]? = nil, known: [AccountSummary]) -> SyncAnswer {
        let shown = accounts ?? progress.keys.sorted { $0.rawValue < $1.rawValue }
        let numbers = shown.compactMap { account in
            progress[account].map { state in
                NumberSync(account: account, label: known.first { $0.id == account }?.label, state: state)
            }
        }
        return SyncAnswer(isRunning: isBusy || numbers.contains { $0.state == .waiting }, numbers: numbers)
    }

    private func isActive(_ account: AccountID) -> Bool {
        switch progress[account] {
        case .waiting, .running: true
        default: false
        }
    }

    // MARK: Questions

    func ask(_ question: AppQuestion) {
        if !questions.contains(question) { questions.append(question) }
    }

    /// Only ever called by a click in the app.
    func answer(_ question: AppQuestion, yes: Bool) async throws {
        questions.removeAll { $0 == question }
        guard yes else {
            if case .sync(let account) = question { progress[account] = nil }
            return
        }
        switch question {
        case .sync(let account):
            let (_, sources) = await lookAround()
            guard let source = sources.best(for: account), source.canSync else {
                progress[account] = .failed(Strings.Failure.notOnThisMac(PhoneFormat.isolated(account)))
                return
            }
            Task { _ = try? await run(source, account: account, approve: { BackupApproval(userApproved: account) }) }
        case .automatic(let account):
            try await client.setMode(.automatic, for: account)
            await onFinish()
            await sync([account], trigger: .user)
        case .remove(let request, _):
            _ = try await client.remove(request)
            await onFinish()
        }
    }
}

extension FailureAdvice {
    /// One text for places without room for two, such as an agent's answer.
    var text: String { [message, nextStep].filter { !$0.isEmpty }.joined(separator: " ") }
}

private extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen: Set<Element> = []
        return filter { seen.insert($0).inserted }
    }
}
