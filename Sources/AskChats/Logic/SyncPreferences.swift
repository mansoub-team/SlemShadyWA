import AskChatsCore
import Foundation

/// Which files a sync saves. Everything but video by default, which would fill the disk.
enum FileChoice: String, CaseIterable, Sendable {
    case pictures, documents, voice, video

    static let standard: Set<FileChoice> = [.pictures, .documents, .voice]

    var kinds: Set<MessageKind> {
        switch self {
        case .pictures: [.image]
        case .documents: [.document]
        case .voice: [.voice, .audio]
        case .video: [.video, .gif]
        }
    }
}

extension Preferences {
    /// When a sync of this number last began, whether or not it worked. Kept as `number:seconds`.
    func lastAttempt(_ account: AccountID) -> Date? {
        strings(.attempts)?.lazy.compactMap { entry -> Date? in
            let parts = entry.split(separator: ":")
            guard parts.count == 2, parts[0] == account.rawValue, let seconds = Double(parts[1]) else { return nil }
            return Date(timeIntervalSinceReferenceDate: seconds)
        }.first
    }

    func noteAttempt(_ account: AccountID, at date: Date = .now) {
        let others = (strings(.attempts) ?? []).filter { !$0.hasPrefix(account.rawValue + ":") }
        set(others + ["\(account.rawValue):\(date.timeIntervalSinceReferenceDate)"], for: .attempts)
    }

    var fileChoices: Set<FileChoice> {
        strings(.files).map { Set($0.compactMap(FileChoice.init(rawValue:))) } ?? FileChoice.standard
    }

    func setFileChoices(_ choices: Set<FileChoice>) {
        set(choices.map(\.rawValue).sorted(), for: .files)
    }

    /// Read at the start of each sync, so a change in Settings counts for the next one.
    var syncSettings: SyncSettings {
        SyncSettings(fileKinds: fileChoices.reduce(into: []) { $0.formUnion($1.kinds) })
    }
}
