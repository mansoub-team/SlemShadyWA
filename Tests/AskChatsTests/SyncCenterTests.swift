import AskChatsCore
import Foundation
import Testing
@testable import AskChats

private let sales = AccountID(rawValue: "201000000001")!
private let coaching = AccountID(rawValue: "201000000002")!

private func source(_ account: AccountID?, _ readiness: Readiness = .ready, kind: SourceKind = .firefox) -> DetectedSource {
    DetectedSource(id: "\(kind)/\(account?.rawValue ?? "none")", kind: kind, appName: "Firefox", bundleID: "x", account: account, readiness: readiness)
}

private func summary(_ account: AccountID, _ mode: SyncMode, last: Date? = nil) -> AccountSummary {
    AccountSummary(id: account, label: nil, chatCount: 1, messageCount: 1, lastBackupAt: last, mode: mode, caughtUpAt: last)
}

@Suite struct SyncPlanTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func decide(_ mode: SyncMode?, _ found: DetectedSource?, _ trigger: SyncPlan.Trigger, hoursAgo: Double? = nil) -> SyncPlan.Decision {
        let last = hoursAgo.map { now.addingTimeInterval(-$0 * 3600) }
        return SyncPlan.decide(sales, summary: mode.map { summary(sales, $0, last: last) }, sources: found.map { [$0] } ?? [], trigger: trigger)
    }

    @Test func aNumberThatIsOffIsNeverStartedOrAsked() {
        for trigger in [SyncPlan.Trigger.user, .agent, .timer(now: now, every: 0)] {
            #expect(decide(.never, source(sales), trigger) == .off)
        }
    }

    @Test func onlyAutomaticNumbersStartByThemselves() {
        #expect(decide(.automatic, source(sales), .agent) == .start(source(sales)))
        #expect(decide(.ask, source(sales), .agent) == .ask(source(sales)))
        #expect(decide(nil, source(sales), .agent) == .ask(source(sales)))
        #expect(decide(.ask, source(sales), .timer(now: now, every: 0)) == .skip)
    }

    @Test func theTimerDoesNotOpenAClosedBrowserMoreThanOnceADay() {
        let timer = SyncPlan.Trigger.timer(now: now, every: 3 * 3600)
        #expect(decide(.automatic, source(sales, .needsAppOpen), timer, hoursAgo: 5) == .skip)
        #expect(decide(.automatic, source(sales, .needsAppOpen), timer, hoursAgo: 25) == .start(source(sales, .needsAppOpen)))
        #expect(decide(.automatic, source(sales), timer, hoursAgo: 5) == .start(source(sales)))
        #expect(decide(.automatic, source(sales), timer, hoursAgo: 1) == .skip)
    }

    @Test func aMissingSettingIsExplained() {
        #expect(decide(.automatic, source(sales, .needsSetting("Turn it on.")), .agent) == .failed("Turn it on."))
    }

    @Test func theMacAppIsPreferredWhenItHasTheNumber() {
        let mac = source(sales, .needsAppOpen, kind: .whatsAppMacApp)
        #expect([source(sales), mac].best(for: sales) == mac)
        #expect([source(sales), source(sales, .needsPermission("x"), kind: .whatsAppMacApp)].best(for: sales) == source(sales))
    }
}

/// Records the order of syncs and whether two ever overlap.
private actor SlowRunner: SyncRunning {
    private(set) var started: [AccountID] = []
    private(set) var overlapped = false
    private var isRunning = false
    let failing: AccountID?
    init(failing: AccountID? = nil) { self.failing = failing }

    func run(_ source: DetectedSource, approval: BackupApproval, onStep: @escaping @Sendable (SyncStep) async -> Void) async throws -> SyncReport {
        overlapped = overlapped || isRunning
        isRunning = true
        defer { isRunning = false }
        started.append(approval.account)
        await onStep(.receivingMessages)
        try await Task.sleep(for: .milliseconds(30))
        if approval.account == failing { throw SourceError.fileUnavailable }
        return DemoBackupRunner.report(for: approval.account, source: source.title)
    }
}

@MainActor @Suite struct SyncCenterTests {
    private func centre(_ runner: SlowRunner, modes: [(AccountID, SyncMode)]) throws -> (SyncCenter, ArchiveStore) {
        let store = try ArchiveStore(inMemory: ())
        for (account, mode) in modes { try store.setMode(mode, for: account) }
        let sync = SyncCenter(runner: runner, client: ArchiveClient(archive: store))
        sync.lookAround = { ((try? store.accounts()) ?? [], modes.map { source($0.0) }) }
        return (sync, store)
    }

    private func settle(_ sync: SyncCenter) async throws {
        while sync.answer(known: []).isRunning { try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func numbersAreSyncedOneAfterTheOther() async throws {
        let runner = SlowRunner(failing: sales)
        let (sync, _) = try centre(runner, modes: [(sales, .automatic), (coaching, .automatic)])
        let first = await sync.sync(nil, trigger: .agent)
        #expect(first.isRunning && first.numbers.count == 2)
        try await settle(sync)
        #expect(await runner.started == [sales, coaching])
        #expect(await !runner.overlapped)
        guard case .failed = sync.progress[sales], case .done = sync.progress[coaching] else {
            Issue.record("One failure must not stop the next number.")
            return
        }
    }

    @Test func anAgentsRequestForAnAskNumberWaitsForTheUser() async throws {
        let runner = SlowRunner()
        let (sync, _) = try centre(runner, modes: [(sales, .ask)])
        #expect(await sync.sync([sales], trigger: .agent).numbers.map(\.state) == [.needsYes])
        await sync.sync([sales], trigger: .agent)
        #expect(sync.questions == [.sync(sales)])
        #expect(await runner.started.isEmpty)
        try await sync.answer(.sync(sales), yes: true)
        while await runner.started.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        try await settle(sync)
        #expect(sync.questions.isEmpty)
    }

    @Test func everythingMeansTheNumbersTheUserAdded() async throws {
        let runner = SlowRunner()
        let (sync, store) = try centre(runner, modes: [(sales, .automatic)])
        sync.lookAround = { ((try? store.accounts()) ?? [], [source(sales), source(coaching)]) }
        #expect(await sync.sync(nil, trigger: .agent).numbers.map(\.account) == [sales])
        try await settle(sync)
        #expect(sync.questions.isEmpty)
        #expect(await runner.started == [sales])
    }

    @Test func aNumberSwitchedOffWhileItWaitsIsNotRead() async throws {
        let runner = SlowRunner()
        let (sync, store) = try centre(runner, modes: [(sales, .automatic), (coaching, .automatic)])
        await sync.sync(nil, trigger: .agent)
        try store.setMode(.never, for: coaching)
        try await settle(sync)
        #expect(await runner.started == [sales])
    }

    @Test func aRemovalHappensOnlyAfterAYes() async throws {
        let (sync, store) = try centre(SlowRunner(), modes: [(sales, .ask)])
        let key = MessageKey(chatID: "201000000009@c.us", stanzaID: "a")
        _ = try store.merge(PullBatch(messages: [
            Message(key: key, isFromMe: false, sentAt: .now, kind: .text, sourceType: "chat", text: "x"),
        ]), into: sales, at: .now)
        let request = RemovalRequest(account: sales)
        let question = AppQuestion.remove(request, try store.previewRemoval(request))
        sync.ask(question)
        try await sync.answer(question, yes: false)
        #expect(try store.removals().isEmpty)
        sync.ask(question)
        try await sync.answer(question, yes: true)
        #expect(try store.removals().map(\.messages) == [1])
    }
}

@MainActor @Suite struct AgentLinkTests {
    private func link(_ mode: SyncMode) throws -> (AgentLink, AppModel, ArchiveStore) {
        let store = try ArchiveStore(inMemory: ())
        try store.setMode(mode, for: sales)
        var environment = AppEnvironment.demo()
        environment.archive = store
        let model = AppModel(environment: environment)
        return (AgentLink(model: model, version: "1", showWindow: {}), model, store)
    }

    private func setMode(_ link: AgentLink, _ mode: SyncMode) async throws -> Decision {
        try await link.answer("setMode", .encoding(ModeCommand(account: sales, mode: mode))).decoded(as: Decision.self)
    }

    @Test func anAgentCanMakeANumberMoreCarefulButNotLess() async throws {
        let (link, model, store) = try link(.ask)
        #expect(try await setMode(link, .automatic) == .waitingForUser)
        #expect(try store.mode(for: sales) == .ask)
        #expect(model.sync.questions == [.automatic(sales)])
        #expect(try await setMode(link, .never) == .done)
        #expect(try store.mode(for: sales) == .never)
        await #expect(throws: LinkError.self) { try await setMode(link, .ask) }
        #expect(try store.mode(for: sales) == .never)
    }

    @Test func unknownRequestsAreRefused() async throws {
        let (link, _, _) = try link(.ask)
        await #expect(throws: LinkError.self) { try await link.answer("send", .null) }
        await #expect(throws: (any Error).self) { try await link.answer("remove", .object(["account": .string("not a number")])) }
    }

    @Test func statusCarriesModesAndSources() async throws {
        let (link, _, _) = try link(.never)
        let status = try await link.answer("status", .null).decoded(as: AppStatus.self)
        #expect(status.numbers.map(\.account) == [sales] && status.numbers.first?.mode == .never)
        // Of the others found on this Mac an agent learns how many there are, not which.
        let more = try #require(status.numbersToAdd)
        #expect(more > 0)
    }
}
