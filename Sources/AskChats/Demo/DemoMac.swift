import AskChatsCore
import Foundation
import os

/// The invented Mac of the demo: its browsers and apps, Chrome's setting and Firefox. Nothing real is touched.
final class DemoMac: Sendable {
    static let chromeShop = "com.google.Chrome/Default"
    static let chromeWarehouse = "com.google.Chrome/Profile 1"
    static let chromePersonal = "com.google.Chrome/Profile 2"
    static let firefoxProfile = "k3x9.default-release"
    static let firefoxSales = "org.mozilla.firefox/\(firefoxProfile)"
    /// How often Firefox is asked before the invented add-on calls in.
    private static let pollsUntilConnected = 4

    private struct State: Sendable {
        var allowing: Set<String> = [DemoMac.chromeShop, "com.brave.Browser/Default"]
        var firefox = Machine.FirefoxState()
        var polls: Int?
    }

    private let findsNothing: Bool
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(findsNothing: Bool = false) {
        self.findsNothing = findsNothing
    }

    var machine: Machine {
        Machine(
            browsers: { [self] in findsNothing ? [] : Self.browsers },
            allowsAppleEvents: { [self] bundleID, profile in
                state.withLock { $0.allowing.contains("\(bundleID)/\(profile)") }
            },
            setAppleEvents: { [self] on, bundleID, profiles in
                try await Task.sleep(for: .milliseconds(800))
                state.withLock { state in
                    for profile in profiles {
                        if on {
                            state.allowing.insert("\(bundleID)/\(profile)")
                        } else {
                            state.allowing.remove("\(bundleID)/\(profile)")
                        }
                    }
                }
                return ChromiumSetupResult(changedProfiles: profiles, restarted: true)
            },
            firefox: { [self] in
                state.withLock { state in
                    if let polls = state.polls {
                        state.polls = polls + 1
                        if polls + 1 >= Self.pollsUntilConnected { state.firefox.connected = true }
                    }
                    return state.firefox
                }
            },
            installFirefoxHelper: { [self] in state.withLock { $0.firefox.helperInstalled = true } },
            removeFirefoxHelper: { [self] in
                state.withLock {
                    $0.firefox = Machine.FirefoxState()
                    $0.polls = nil
                }
            },
            refreshFirefoxHelper: {},
            openFirefoxAddOn: { [self] _ in
                state.withLock { $0.polls = 0 }
                return true
            },
            openWhatsApp: { _ in throw DemoRefusal() },
            openFullDiskAccess: {},
            allowControl: { _ in },
            pause: { try await Task.sleep(for: $0) }
        )
    }

    func sources() -> [DetectedSource] {
        guard !findsNothing else { return [] }
        let current = state.withLock { $0 }
        func chromium(
            _ id: String, _ app: String, _ bundleID: String, _ profile: String, _ name: String?, _ account: AccountID
        ) -> DetectedSource {
            DetectedSource(
                id: id, kind: .chromiumBrowser, appName: app, bundleID: bundleID, profileID: profile,
                profileName: name, account: account,
                readiness: current.allowing.contains(id)
                    ? .ready
                    : .needsSetting("In \(app), turn on View > Developer > Allow JavaScript from Apple Events."))
        }
        return [
            chromium(Self.chromeShop, "Google Chrome", "com.google.Chrome", "Default", "Shop", DemoNumbers.shop),
            chromium(Self.chromeWarehouse, "Google Chrome", "com.google.Chrome", "Profile 1", "Warehouse",
                     DemoNumbers.warehouse),
            chromium("com.brave.Browser/Default", "Brave", "com.brave.Browser", "Default", nil, DemoNumbers.newLine),
            DetectedSource(
                id: "net.whatsapp.WhatsApp", kind: .whatsAppMacApp, appName: "WhatsApp",
                bundleID: "net.whatsapp.WhatsApp", account: DemoNumbers.warehouse, readiness: .ready),
            DetectedSource(
                id: Self.firefoxSales, kind: .firefox, appName: "Firefox", bundleID: "org.mozilla.firefox",
                profileID: Self.firefoxProfile, profileName: "default-release", account: DemoNumbers.sales,
                readiness: current.firefox.connected ? .ready : .needsSetting(FirefoxSetup.extensionSteps)),
            DetectedSource(
                id: "app/Ferdium/whatsapp", kind: .otherApp, appName: "Ferdium", bundleID: "",
                readiness: .notSupportedYet("AskChats cannot sync WhatsApp inside Ferdium yet. "
                    + "Link this number to a browser instead.")),
        ]
    }

    private static var browsers: [InstalledBrowser] {
        func profile(
            _ id: String, _ name: String, _ account: AccountID? = nil, hasWhatsApp: Bool? = nil
        ) -> BrowserProfile {
            BrowserProfile(id: id, name: name, hasWhatsApp: hasWhatsApp ?? (account != nil), account: account)
        }
        return [
            InstalledBrowser(name: "Google Chrome", bundleID: "com.google.Chrome", isRunning: true, profiles: [
                profile("Default", "Shop", DemoNumbers.shop), profile("Profile 1", "Warehouse", DemoNumbers.warehouse),
                // WhatsApp Web was used here, but no number can be read from it until the owner links one again.
                profile("Profile 2", "Personal", hasWhatsApp: true),
            ]),
            InstalledBrowser(name: "Brave", bundleID: "com.brave.Browser", isRunning: true, profiles: [
                profile("Default", "Default", DemoNumbers.newLine),
            ]),
            InstalledBrowser(name: "Safari", bundleID: "com.apple.Safari", isRunning: false, profiles: [
                profile("", "Safari"),
            ]),
            InstalledBrowser(name: "Firefox", bundleID: "org.mozilla.firefox", isRunning: true, profiles: [
                profile(firefoxProfile, "default-release", DemoNumbers.sales), profile("p7q2.work", "Work"),
            ]),
        ]
    }
}

/// The demo opens nothing, and says so where the button was pressed.
struct DemoRefusal: Error, LocalizedError {
    var errorDescription: String? { Strings.App.demoRefusal }
}
