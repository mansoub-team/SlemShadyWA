import AskChatsCore
import Foundation
import Testing
import os
@testable import AskChats

private let shop = DemoNumbers.shop

private func found(
    _ kind: SourceKind, _ readiness: Readiness, account: AccountID? = shop, profile: String? = "Default"
) -> Place {
    Place(
        id: "p",
        source: DetectedSource(
            id: "p", kind: kind, appName: "App", bundleID: "b", profileID: profile, account: account, readiness: readiness),
        hasWhatsApp: true)
}

@Suite struct NextStepTests {
    private let off = Machine.FirefoxState()

    private func step(
        _ place: Place, appleEvents: Bool = true, firefox: Machine.FirefoxState? = nil, isRunning: Bool = true
    ) -> NextStep {
        NextStep.of(place, appleEvents: appleEvents, firefox: firefox ?? off, isRunning: isRunning)
    }

    @Test func chromeWithItsSettingOffIsSetUpFirst() {
        #expect(step(found(.chromiumBrowser, .needsAppOpen), appleEvents: false) == .setUpChromium)
        #expect(step(found(.chromiumBrowser, .ready)) == .sync(shop))
    }

    @Test func aProfileWithoutANumberOpensWhatsAppWeb() {
        #expect(step(found(.chromiumBrowser, .needsWhatsAppTab, account: nil), appleEvents: false) == .openWhatsApp)
        #expect(step(found(.firefox, .needsSetting("x"), account: nil)) == .openWhatsApp)
    }

    @Test func firefoxNeedsItsSetUpOnlyWhenItCannotWork() {
        let helper = Machine.FirefoxState(helperInstalled: true)
        #expect(step(found(.firefox, .needsAppOpen), isRunning: false) == .setUpFirefox)
        #expect(step(found(.firefox, .needsSetting("x")), firefox: helper) == .setUpFirefox)
        // Closed, with the helper in place: a sync opens it.
        #expect(step(found(.firefox, .needsAppOpen), firefox: helper, isRunning: false) == .sync(shop))
        #expect(step(found(.firefox, .ready), firefox: .init(helperInstalled: true, connected: true)) == .sync(shop))
    }

    @Test func theMacAppAsksForFullDiskAccessAndOtherAppsOfferNothingToSetUp() {
        #expect(step(found(.whatsAppMacApp, .needsPermission("x"), account: nil)) == .openFullDiskAccess)
        #expect(step(found(.whatsAppMacApp, .ready)) == .sync(shop))
        #expect(step(found(.otherApp, .notSupportedYet("x"))) == .checkAgain)
        #expect(step(found(.safari, .needsPermission("x"), account: nil, profile: nil)) == .allowControl)
    }
}

@Suite struct PlaceGroupTests {
    @Test func everyProfileIsListedWithOrWithoutWhatsApp() async {
        let mac = DemoMac()
        let groups = PlaceGroup.build(browsers: await mac.machine.browsers(), sources: mac.sources())
        #expect(groups.map(\.title) == ["Google Chrome", "Brave", "Safari", "Firefox", "WhatsApp", "Ferdium"])
        #expect(groups[0].places.map(\.title) == ["Shop", "Warehouse", "Personal"])
        #expect(groups[0].places.map(\.hasWhatsApp) == [true, true, true])
        #expect(groups[3].places.map(\.id) == [DemoMac.firefoxSales, "org.mozilla.firefox/p7q2.work"])
        #expect(groups.flatMap(\.places).count == Set(groups.flatMap(\.places).map(\.id)).count)
    }

    @Test func sourcesAreNotLostWhenNoBrowserListsThem() {
        let groups = PlaceGroup.build(browsers: [], sources: DemoMac().sources())
        #expect(groups.flatMap(\.places).count == DemoMac().sources().count)
        #expect(groups.first { $0.title == "Google Chrome" }?.places.count == 2)
    }
}

/// Records what the screens asked of the Mac.
private final class SpyMac: Sendable {
    struct State: Sendable {
        var turnedOn: [[String]] = []
        var installs = 0
        var opened = 0
        var firefox = Machine.FirefoxState()
        var connectsAfter = 2
    }

    let state = OSAllocatedUnfairLock(initialState: State())
    let demo = DemoMac()

    func machine(hasAddOn: Bool = true) -> Machine {
        var machine = demo.machine
        let change = machine.setAppleEvents
        machine.setAppleEvents = { [self] on, bundleID, profiles in
            state.withLock { $0.turnedOn.append(profiles) }
            return try await change(on, bundleID, profiles)
        }
        machine.installFirefoxHelper = { [self] in
            state.withLock {
                $0.installs += 1
                $0.firefox.helperInstalled = true
            }
        }
        machine.firefox = { [self] in state.withLock { $0.firefox } }
        machine.openFirefoxAddOn = { [self] _ in
            state.withLock { $0.opened += 1 }
            return hasAddOn
        }
        machine.pause = { [self] _ in
            state.withLock {
                $0.connectsAfter -= 1
                if $0.connectsAfter <= 0 { $0.firefox.connected = true }
            }
        }
        return machine
    }
}

@MainActor @Suite struct PlacesModelTests {
    private func model(_ spy: SpyMac, hasAddOn: Bool = true) async -> PlacesModel {
        let places = PlacesModel(machine: spy.machine(hasAddOn: hasAddOn), work: WorkTracker())
        await places.refresh(sources: spy.demo.sources())
        return places
    }

    @Test func setUpChromeTurnsTheSettingOnForTheProfilesWithWhatsApp() async throws {
        let spy = SpyMac()
        let places = await model(spy)
        let warehouse = try #require(places.place(DemoMac.chromeWarehouse))
        #expect(places.nextStep(for: warehouse) == .setUpChromium)
        places.onChange = { await places.refresh(sources: spy.demo.sources()) }
        await places.setUpChromium("com.google.Chrome")
        #expect(spy.state.withLock { $0.turnedOn } == [["Default", "Profile 1", "Profile 2"]])
        #expect(places.nextStep(for: try #require(places.place(DemoMac.chromeWarehouse))) == .sync(DemoNumbers.warehouse))
        #expect(places.browsersAllowing.map(\.title) == ["Google Chrome", "Brave"])
        await places.turnOffChromium("com.google.Chrome")
        #expect(places.browsersAllowing.map(\.title) == ["Brave"])
    }

    @Test func setUpFirefoxInstallsTheHelperAndWaitsForTheAddOn() async {
        let spy = SpyMac()
        let places = await model(spy)
        places.setUpFirefox(profileID: DemoMac.firefoxProfile)
        await places.waitForFirefox()
        #expect(places.firefox.connected && places.firefoxStage == .idle)
        #expect(spy.state.withLock { ($0.installs, $0.opened) } == (1, 1))
    }

    @Test func aBuildWithoutTheAddOnSaysSo() async {
        let spy = SpyMac()
        let places = await model(spy, hasAddOn: false)
        places.setUpFirefox(profileID: nil)
        await places.waitForFirefox()
        #expect(places.firefoxStage == .noAddOn)
    }

    @Test func theDemoOpensNothingAndSaysSo() async throws {
        let places = await model(SpyMac())
        await places.openWhatsApp(try #require(places.place(DemoMac.chromePersonal)))
        #expect(places.problem == PlaceProblem(bundleID: "com.google.Chrome", message: Strings.App.demoRefusal))
    }
}
