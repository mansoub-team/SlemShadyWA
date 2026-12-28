import Foundation
import Testing
@testable import AskChatsCore

private actor Steps {
    private(set) var all: [FreshenStep] = []
    func add(_ step: FreshenStep) { all.append(step) }
}

private func state(_ connected: Bool = true, syncing: Bool = false, newest: Double? = 1) -> SyncState {
    SyncState(isConnected: connected, isSyncing: syncing, newestMessageAt: newest.map(day))
}

private func run(
    _ reader: SetupFakeReader, source: DetectedSource = setupSource(), opener: SetupFakeOpener = SetupFakeOpener()
) async throws -> (Freshness, [FreshenStep]) {
    let steps = Steps()
    let clock = reader.clock
    let freshener = Freshener(opener: opener, now: { clock.now }, sleep: { clock.advance($0) })
    let result = try await freshener.bringUpToDate(source, reader: reader) { await steps.add($0) }
    return (result, await steps.all)
}

@Suite struct SetupFreshenerTests {
    @Test func anOpenAndQuietWhatsAppIsNotOpenedAgain() async throws {
        let opener = SetupFakeOpener()
        var reader = SetupFakeReader()
        reader.state = { _ in state() }
        let (result, steps) = try await run(reader, opener: opener)
        #expect(result == Freshness(newestMessageAt: day(1), isUpToDate: true, openedWhatsApp: false))
        #expect(steps == [.checkingForMore, .upToDate(newest: day(1))])
        #expect(await opener.opened == 0)
        #expect(reader.clock.elapsed == 5)
    }

    @Test func opensThenWaitsUntilNothingNewArrives() async throws {
        let opener = SetupFakeOpener(running: false)
        var reader = SetupFakeReader()
        reader.state = { time in
            if time < 4 { throw SourceError.notReady(time == 0 ? .needsAppOpen : .needsWhatsAppTab) }
            if time < 30 { return state(syncing: true, newest: time) }
            return state(newest: 30)
        }
        let (result, steps) = try await run(reader, opener: opener)
        #expect(result == Freshness(newestMessageAt: day(30), isUpToDate: true, openedWhatsApp: true))
        #expect(steps == [
            .openingWhatsApp, .waitingForWhatsApp, .receivingMessages, .checkingForMore, .upToDate(newest: day(30)),
        ])
        #expect(await opener.opened == 1)
        #expect(reader.clock.elapsed == 35)
    }

    @Test func givesAJustOpenedAppTimeToStartReceiving() async throws {
        let opener = SetupFakeOpener(running: false)
        var reader = SetupFakeReader()
        reader.state = { time in state(time > 0) }
        let source = setupSource(.whatsAppMacApp)
        let (result, steps) = try await run(reader, source: source, opener: opener)
        #expect(result.isUpToDate && result.openedWhatsApp)
        #expect(steps.first == .openingWhatsApp)
        #expect(reader.clock.elapsed == 12)
    }

    @Test func aPageThatIsStillLoadingIsNotTakenForAnIdleOne() async throws {
        var reader = SetupFakeReader()
        reader.state = { time in
            time < 8 ? SyncState(isConnected: true, isSyncing: false, newestMessageAt: day(1), isConfirmed: false) : state()
        }
        let (result, steps) = try await run(reader)
        #expect(result.isUpToDate && result.isConfirmed)
        #expect(steps == [.waitingForWhatsApp, .checkingForMore, .upToDate(newest: day(1))])
        #expect(reader.clock.elapsed == 13)
    }

    @Test func aPageThatNeverSaysWhetherItIsConnectedIsReadAnyway() async throws {
        var reader = SetupFakeReader()
        reader.state = { _ in
            SyncState(isConnected: true, isSyncing: false, newestMessageAt: day(1), isConfirmed: false)
        }
        let (result, _) = try await run(reader)
        #expect(!result.isUpToDate && !result.isConfirmed)
        #expect(reader.clock.elapsed < 45)
    }

    @Test func aTimeOutSaysHowRecentTheDataIsAndIsNotAnError() async throws {
        var reader = SetupFakeReader()
        reader.state = { time in state(syncing: true, newest: time.rounded()) }
        let (result, steps) = try await run(reader)
        #expect(!result.isUpToDate && result.newestMessageAt == day(180))
        #expect(steps.last == .gaveUp(newest: day(180)))
    }

    @Test func beingSignedOutSaysWhatToDo() async throws {
        var reader = SetupFakeReader()
        reader.account = { _ in throw SourceError.accountUnreadable }
        await #expect(throws: FreshenError.signedOut(appName: "Test Browser")) { try await run(reader) }
        #expect(reader.clock.elapsed == 45)
        #expect(FreshenError.signedOut(appName: "Safari").localizedDescription.contains("Linked devices"))
    }

    @Test func aTabThatCannotBeReadYetIsOpenedRatherThanCalledSignedOut() async throws {
        let opener = SetupFakeOpener()
        var reader = SetupFakeReader()
        reader.account = { time in
            if time < 6 { throw SourceError.accountUnreadable }
            return accountA
        }
        let (result, _) = try await run(reader, opener: opener)
        #expect(result.isUpToDate && result.openedWhatsApp)
        #expect(await opener.opened == 1)
    }

    @Test func aMissingSettingStopsAtOnce() async throws {
        var reader = SetupFakeReader()
        reader.account = { _ in throw SourceError.notReady(.needsSetting("Turn it on.")) }
        let opener = SetupFakeOpener()
        await #expect(throws: SourceError.notReady(.needsSetting("Turn it on."))) {
            try await run(reader, opener: opener)
        }
        #expect(await opener.opened == 0)
        #expect(reader.clock.elapsed == 0)
    }

    @Test func opensTheRightProfileWhenOnlyAnotherNumberIsOpen() async throws {
        let opener = SetupFakeOpener()
        var reader = SetupFakeReader()
        reader.account = { time in time < 6 ? accountB : accountA }
        let (result, _) = try await run(reader, opener: opener)
        #expect(result.isUpToDate)
        #expect(await opener.opened == 1)
    }

    @Test func neverHavingAnAnswerIsAnError() async throws {
        var reader = SetupFakeReader()
        reader.account = { _ in throw SourceError.notReady(.needsWhatsAppTab) }
        await #expect(throws: SourceError.notReady(.needsWhatsAppTab)) { try await run(reader) }
        #expect(reader.clock.elapsed == 180)
    }
}
