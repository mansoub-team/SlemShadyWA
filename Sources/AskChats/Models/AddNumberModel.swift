import AskChatsCore
import Observation

/// What the Add Number sheet shows: the list, or the one step a place needs before its number can be read.
@MainActor @Observable
final class AddNumberModel {
    /// The place whose setup step is shown instead of the list.
    private(set) var settingUp: String?
    /// A number that is added already and waits for this step, so that its first sync can be confirmed after it.
    let continuing: AccountID?

    init(settingUp: String? = nil, continuing: AccountID? = nil) {
        self.settingUp = settingUp
        self.continuing = continuing
    }

    func setUp(_ place: Place) { settingUp = place.id }
    func backToList() { settingUp = nil }

    /// Numbers found on this Mac that are not added yet, once each, in a fixed order. Numbers found only where
    /// syncing cannot work at all are left out.
    nonisolated static func candidates(added: Set<AccountID>, sources: [DetectedSource]) -> [AccountID] {
        var seen: Set<AccountID> = []
        return sources
            .filter { source in
                if case .notSupportedYet = source.readiness { return false }
                return true
            }
            .compactMap(\.account)
            .filter { !added.contains($0) && seen.insert($0).inserted }
            .sorted { $0.rawValue < $1.rawValue }
    }
}
