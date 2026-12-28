import Foundation

public enum FreshenStep: Sendable, Equatable {
    case openingWhatsApp
    /// Not connected yet, or still loading.
    case waitingForWhatsApp
    case receivingMessages
    /// Connected, and nothing is arriving. It has to stay that way for a few seconds.
    case checkingForMore
    case upToDate(newest: Date?)
    case gaveUp(newest: Date?)
}

public struct FreshenLimits: Sendable, Equatable {
    /// After this long the sync goes on with whatever has arrived.
    public var total: Duration
    /// How long nothing new must arrive before WhatsApp counts as caught up.
    public var quiet: Duration
    /// The least time given to a WhatsApp that was only just opened to start receiving.
    public var afterOpening: Duration
    /// How long a page may take to show that it is signed in.
    public var grace: Duration
    /// How long the Firefox add-on may take to call in again, which it tries on its own.
    public var connection: Duration
    /// How long a tab without a number may take to load before the wanted profile is opened beside it.
    public var tabLoading: Duration
    /// How long a page may leave open whether it is connected. A loading page soon knows; one that never does
    /// is read all the same, and the result says so.
    public var unconfirmed: Duration
    public var poll: Duration

    public init(
        total: Duration = .seconds(180), quiet: Duration = .seconds(5), afterOpening: Duration = .seconds(12),
        grace: Duration = .seconds(45), connection: Duration = .seconds(75), tabLoading: Duration = .seconds(10),
        unconfirmed: Duration = .seconds(30), poll: Duration = .seconds(1)
    ) {
        self.total = total; self.quiet = quiet; self.afterOpening = afterOpening
        self.grace = grace; self.connection = connection
        self.tabLoading = tabLoading; self.unconfirmed = unconfirmed; self.poll = poll
    }
}

public struct Freshness: Sendable, Equatable {
    public var newestMessageAt: Date?
    /// `false` when the time limit passed first, or when the source cannot tell.
    public var isUpToDate: Bool
    public var openedWhatsApp: Bool
    /// `false` when the source cannot tell whether WhatsApp was connected; then it is never `isUpToDate`.
    public var isConfirmed: Bool

    public init(newestMessageAt: Date?, isUpToDate: Bool, openedWhatsApp: Bool, isConfirmed: Bool = true) {
        self.newestMessageAt = newestMessageAt; self.isUpToDate = isUpToDate; self.openedWhatsApp = openedWhatsApp
        self.isConfirmed = isConfirmed
    }
}

public enum FreshenError: Error, Equatable, LocalizedError {
    case signedOut(appName: String)

    public var errorDescription: String? {
        switch self {
        case .signedOut(let appName):
            "WhatsApp is signed out in \(appName). Open it there, link the number again from your phone "
                + "(Settings > Linked devices), then sync."
        }
    }
}

/// Makes sure a sync starts from WhatsApp's latest messages: opens WhatsApp when needed and waits
/// until it has caught up with the phone. Reads no messages. Do not call it for a number set to never.
public struct Freshener: Sendable {
    private let opener: any WhatsAppOpening
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void

    public init(
        opener: any WhatsAppOpening = SourceOpener(), now: @escaping @Sendable () -> Date = { .now },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.opener = opener
        self.now = now
        self.sleep = sleep
    }

    public func bringUpToDate(
        _ source: DetectedSource, reader: any SourceReader, limits: FreshenLimits = FreshenLimits(),
        onStep: @escaping @Sendable (FreshenStep) async -> Void = { _ in }
    ) async throws -> Freshness {
        var run = Run(started: now())
        while true {
            try Task.checkCancellation()
            let answer: Result<SyncState, any Error>
            do {
                answer = .success(try await state(of: source, reader))
            } catch let error as CancellationError {
                throw error
            } catch {
                answer = .failure(error)
            }
            switch answer {
            case .success(let state):
                // The Mac app's database can be read while the app is closed, so it does not fail first.
                if source.kind == .whatsAppMacApp, !state.isConnected, run.openedAt == nil {
                    try await open(source, &run, onStep)
                }
                let step = run.take(state, at: now(), isPage: source.kind != .whatsAppMacApp, limits)
                if run.isCaughtUp(at: now(), limits) {
                    await onStep(.upToDate(newest: run.newest))
                    return run.freshness(isUpToDate: true)
                }
                await run.report(step, to: onStep)
            case .failure(let error):
                try await handle(error, source, &run, limits, onStep)
            }
            if Self.since(run.started, now()) >= limits.total {
                // Never having had an answer means there is nothing to carry on with.
                if !run.answered, let failure = run.failure { throw failure }
                await onStep(.gaveUp(newest: run.newest))
                return run.freshness(isUpToDate: false)
            }
            try await sleep(limits.poll)
        }
    }

    private func state(of source: DetectedSource, _ reader: any SourceReader) async throws -> SyncState {
        // With several profiles, a browser reader can find another number's tab before this one's is open.
        if source.kind != .whatsAppMacApp, let expected = source.account {
            let found = try await reader.currentAccount()
            guard found == expected else { throw SourceError.accountChanged(expected: expected, found: found) }
        }
        return try await reader.syncState()
    }

    private func open(
        _ source: DetectedSource, _ run: inout Run, _ onStep: @Sendable (FreshenStep) async -> Void
    ) async throws {
        await run.report(.openingWhatsApp, to: onStep)
        let outcome = try await opener.open(source)
        run.didOpen = outcome == .opened
        run.openedAt = now()
        run.unreadableTabSince = outcome == .unreadableTab ? now() : nil
        run.quietSince = nil
    }

    /// The unreadable tab had time to load and the wanted number is still not there, so it was another
    /// profile's: the wanted one is opened, once, and given its own time.
    private func openBeside(
        _ source: DetectedSource, _ run: inout Run, _ onStep: @Sendable (FreshenStep) async -> Void
    ) async throws {
        await run.report(.openingWhatsApp, to: onStep)
        run.didOpen = try await opener.openAnyway(source) == .opened
        run.openedAt = now()
        run.unreadableTabSince = nil
        run.unreadableSince = nil
    }

    private static func mayBeAnotherProfile(_ error: any Error) -> Bool {
        switch error as? SourceError {
        case .accountUnreadable, .accountChanged, .notReady(.needsWhatsAppTab): true
        default: false
        }
    }

    /// Opens WhatsApp or keeps waiting; throws what waiting cannot mend.
    private func handle(
        _ error: any Error, _ source: DetectedSource, _ run: inout Run, _ limits: FreshenLimits,
        _ onStep: @Sendable (FreshenStep) async -> Void
    ) async throws {
        run.quietSince = nil
        run.failure = error
        let waited = run.openedAt.map { Self.since($0, now()) }
        if let shown = run.unreadableTabSince, Self.since(shown, now()) >= limits.tabLoading,
           Self.mayBeAnotherProfile(error) {
            return try await openBeside(source, &run, onStep)
        }
        switch error as? SourceError {
        case .notReady(.needsPermission), .notReady(.notSupportedYet):
            throw error
        case .notReady(.needsConnection):
            // The add-on calls in by itself; opening a tab would not hurry it.
            let first = run.connectingSince ?? now()
            run.connectingSince = first
            if Self.since(first, now()) >= limits.connection { throw error }
        case .notReady(let readiness):
            let needsOpening = readiness == .needsAppOpen || readiness == .needsWhatsAppTab
            if waited == nil {
                if !needsOpening, await opener.isRunning(source) { throw error }
                try await open(source, &run, onStep)
            } else if !needsOpening, let waited, waited >= limits.grace {
                throw error
            }
        case .accountChanged:
            if let waited {
                if waited >= limits.grace { throw error }
            } else {
                try await open(source, &run, onStep)
            }
        case .accountUnreadable where source.kind != .whatsAppMacApp:
            // A browser may have unloaded the tab, and then nothing in it can be read either.
            if waited == nil { try await open(source, &run, onStep) }
            let first = run.unreadableSince ?? now()
            run.unreadableSince = first
            if Self.since(first, now()) >= limits.grace { throw FreshenError.signedOut(appName: source.appName) }
        default:
            break
        }
        await run.report(.waitingForWhatsApp, to: onStep)
    }

    fileprivate static func since(_ start: Date, _ end: Date) -> Duration { .seconds(end.timeIntervalSince(start)) }
}

/// What is known while waiting.
private struct Run {
    let started: Date
    var openedAt: Date?
    var didOpen = false
    var newest: Date?
    var quietSince: Date?
    var unreadableSince: Date?
    /// When a tab without a number kept the opener from opening anything.
    var unreadableTabSince: Date?
    var connectingSince: Date?
    /// Since when a page has answered without knowing whether it is connected.
    var unconfirmedSince: Date?
    var isConfirmed = true
    var failure: (any Error)?
    var answered = false
    private var reported: FreshenStep?

    init(started: Date) { self.started = started }

    mutating func take(_ state: SyncState, at date: Date, isPage: Bool, _ limits: FreshenLimits) -> FreshenStep {
        if state.newestMessageAt != newest { quietSince = nil }
        newest = state.newestMessageAt
        answered = true
        isConfirmed = state.isConfirmed
        unreadableSince = nil
        connectingSince = nil
        unconfirmedSince = state.isConfirmed ? nil : unconfirmedSince ?? date
        // The Mac app never knows for sure, so only a page is given time to find out.
        let isLoading = isPage && unconfirmedSince.map { Freshener.since($0, date) < limits.unconfirmed } ?? false
        guard state.isConnected, !state.isSyncing, !isLoading else {
            quietSince = nil
            return state.isConnected && state.isSyncing ? .receivingMessages : .waitingForWhatsApp
        }
        quietSince = quietSince ?? date
        return .checkingForMore
    }

    func isCaughtUp(at date: Date, _ limits: FreshenLimits) -> Bool {
        guard let quietSince, Freshener.since(quietSince, date) >= limits.quiet else { return false }
        return openedAt.map { Freshener.since($0, date) >= limits.afterOpening } ?? true
    }

    /// Each step is told once, not at every poll.
    mutating func report(_ step: FreshenStep, to onStep: @Sendable (FreshenStep) async -> Void) async {
        guard step != reported else { return }
        reported = step
        await onStep(step)
    }

    func freshness(isUpToDate: Bool) -> Freshness {
        Freshness(
            newestMessageAt: newest, isUpToDate: isUpToDate && isConfirmed, openedWhatsApp: didOpen,
            isConfirmed: isConfirmed)
    }
}
