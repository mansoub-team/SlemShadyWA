import AskChatsCore
import Foundation
import Observation

enum FirefoxSetupStage: Equatable {
    case idle
    case opening
    /// Firefox shows its own Add question; the app waits for the add-on to call in.
    case waiting
    /// This build carries no add-on.
    case noAddOn
    case timedOut
    case failed(String)
}

/// What went wrong with one app, in words.
struct PlaceProblem: Equatable {
    var bundleID: String
    var message: String
}

/// The browsers and apps on this Mac, and what setting each one up needs.
@MainActor @Observable
final class PlacesModel {
    static let firefoxPoll = Duration.seconds(2)
    static let firefoxPolls = 150

    private(set) var groups: [PlaceGroup] = []
    private(set) var firefox = Machine.FirefoxState()
    private(set) var firefoxStage = FirefoxSetupStage.idle
    /// The bundle ID of the browser being closed and opened again.
    private(set) var restarting: String?
    var problem: PlaceProblem?
    /// Profiles (`bundleID/profileID`) with "Allow JavaScript from Apple Events" on.
    private(set) var allowing: Set<String> = []
    private var running: Set<String> = []

    /// Asked after something changed, so sources and readiness are read again.
    @ObservationIgnored var onChange: () async -> Void = {}

    private let machine: Machine
    private let work: WorkTracker
    private var firefoxTask: Task<Void, Never>?

    init(machine: Machine, work: WorkTracker) {
        self.machine = machine
        self.work = work
    }

    var places: [Place] { groups.flatMap(\.places) }

    /// WhatsApps whose number cannot be read until one step is done.
    var needingStep: [Place] {
        places.filter { $0.hasWhatsApp && $0.account == nil && nextStep(for: $0).isSetup }
    }

    func place(_ id: String) -> Place? {
        // Safari's id gains the number once a tab shows it.
        places.first { $0.id == id } ?? places.first { id.hasPrefix($0.source.bundleID + "/") && $0.kind == .safari }
    }

    /// The place to set up or open for a number: where a sync would read it.
    func place(for account: AccountID, preferring source: DetectedSource?) -> Place? {
        source.flatMap { found in places.first { $0.id == found.id } } ?? places.first { $0.account == account }
    }

    func refresh(sources: [DetectedSource]) async {
        let browsers = await machine.browsers()
        running = Set(browsers.filter(\.isRunning).map(\.bundleID))
        groups = PlaceGroup.build(browsers: browsers, sources: sources)
        var on: Set<String> = []
        for place in places where place.kind == .chromiumBrowser {
            if let profile = place.source.profileID, await machine.allowsAppleEvents(place.source.bundleID, profile) {
                on.insert(settingKey(place))
            }
        }
        allowing = on
        firefox = await machine.firefox()
    }

    func nextStep(for place: Place) -> NextStep {
        NextStep.of(
            place, appleEvents: allowing.contains(settingKey(place)), firefox: firefox,
            isRunning: running.contains(place.source.bundleID) || place.source.readiness != .needsAppOpen)
    }

    // MARK: Chromium

    private func settingKey(_ place: Place) -> String { "\(place.source.bundleID)/\(place.source.profileID ?? "")" }

    private func profiles(of bundleID: String, where include: (Place) -> Bool) -> [String] {
        var seen: Set<String> = []
        return places.filter { $0.source.bundleID == bundleID && include($0) }
            .compactMap(\.source.profileID).filter { seen.insert($0).inserted }
    }

    /// Chromium browsers with the setting on, so that Settings can turn it off again.
    var browsersAllowing: [PlaceGroup] {
        groups.compactMap { group in
            var copy = group
            copy.places = group.places.filter { $0.kind == .chromiumBrowser && allowing.contains(settingKey($0)) }
            return copy.places.isEmpty ? nil : copy
        }
    }

    /// Turns the setting on for the profiles with WhatsApp. Only ever called by the user's click.
    func setUpChromium(_ bundleID: String) async {
        await setAppleEvents(true, bundleID, profiles(of: bundleID, where: \.hasWhatsApp))
    }

    func turnOffChromium(_ bundleID: String) async {
        await setAppleEvents(false, bundleID, profiles(of: bundleID) { allowing.contains(settingKey($0)) })
    }

    private func setAppleEvents(_ on: Bool, _ bundleID: String, _ profiles: [String]) async {
        guard restarting == nil, !profiles.isEmpty else { return }
        restarting = bundleID
        problem = nil
        // An update must not relaunch the app while a browser is closed on its behalf.
        work.begin()
        do {
            _ = try await machine.setAppleEvents(on, bundleID, profiles)
        } catch {
            problem = PlaceProblem(bundleID: bundleID, message: error.localizedDescription)
        }
        await onChange()
        work.end()
        restarting = nil
    }

    // MARK: Firefox

    /// Puts the helper file in place, shows the add-on to Firefox and waits for it to call in.
    func setUpFirefox(profileID: String?) {
        firefoxTask?.cancel()
        firefoxStage = .opening
        firefoxTask = Task { await connectFirefox(profileID: profileID) }
    }

    func waitForFirefox() async { await firefoxTask?.value }

    private func connectFirefox(profileID: String?) async {
        do {
            try machine.installFirefoxHelper()
            firefox = await machine.firefox()
            if !firefox.connected {
                let folder = profileID.map {
                    URL.applicationSupportDirectory.appendingPathComponent("Firefox/Profiles/\($0)", isDirectory: true)
                }
                guard try await machine.openFirefoxAddOn(folder) else {
                    firefoxStage = .noAddOn
                    return
                }
                firefoxStage = .waiting
                for _ in 0..<Self.firefoxPolls where !firefox.connected {
                    try await machine.pause(Self.firefoxPoll)
                    firefox = await machine.firefox()
                }
            }
            firefoxStage = firefox.connected ? .idle : .timedOut
            await onChange()
        } catch is CancellationError {
            return
        } catch {
            firefoxStage = .failed(error.localizedDescription)
        }
    }

    /// Keeps "Connected" current while a Firefox screen is showing.
    func refreshFirefox() async {
        let now = await machine.firefox()
        guard now != firefox else { return }
        let connectedChanged = now.connected != firefox.connected
        firefox = now
        if connectedChanged {
            if now.connected, firefoxStage != .opening { firefoxStage = .idle }
            await onChange()
        }
    }

    func removeFirefoxHelper() async {
        firefoxTask?.cancel()
        firefoxStage = .idle
        do {
            try machine.removeFirefoxHelper()
        } catch {
            problem = PlaceProblem(bundleID: "org.mozilla.firefox", message: error.localizedDescription)
        }
        await onChange()
    }

    // MARK: Other steps

    func openWhatsApp(_ place: Place) async {
        problem = nil
        do {
            try await machine.openWhatsApp(place.source)
        } catch {
            problem = PlaceProblem(bundleID: place.source.bundleID, message: error.localizedDescription)
        }
    }

    func openFullDiskAccess() async { await machine.openFullDiskAccess() }

    func allowControl(_ place: Place) async {
        await machine.allowControl(place.source.bundleID)
        await onChange()
    }
}
