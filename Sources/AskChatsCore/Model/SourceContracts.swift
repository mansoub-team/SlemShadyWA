import Foundation

public enum SourceKind: String, Codable, Sendable {
    case chromiumBrowser, safari, firefox, whatsAppMacApp, otherApp
}

/// What stands between a detected WhatsApp and a backup.
public enum Readiness: Hashable, Sendable {
    case ready
    case needsAppOpen
    case needsWhatsAppTab
    /// The Firefox add-on has connected before and calls in by itself; a sync only has to wait for it.
    case needsConnection
    /// A setting the user must turn on themselves. The text says exactly where it is.
    case needsSetting(String)
    /// macOS has not allowed access yet.
    case needsPermission(String)
    case notSupportedYet(String)
}

/// One WhatsApp found on this Mac. Finding it reads the number only, never chats.
public struct DetectedSource: Identifiable, Hashable, Sendable {
    /// Stable across scans, e.g. `com.google.Chrome/Default`.
    public var id: String
    public var kind: SourceKind
    public var appName: String
    public var bundleID: String
    public var profileID: String?
    public var profileName: String?
    public var account: AccountID?
    public var readiness: Readiness
    public var dataLocation: URL?

    public init(id: String, kind: SourceKind, appName: String, bundleID: String, profileID: String? = nil,
                profileName: String? = nil, account: AccountID? = nil, readiness: Readiness, dataLocation: URL? = nil) {
        self.id = id; self.kind = kind; self.appName = appName; self.bundleID = bundleID
        self.profileID = profileID; self.profileName = profileName; self.account = account
        self.readiness = readiness; self.dataLocation = dataLocation
    }
}

public protocol SourceScanner: Sendable {
    /// Must never throw or prompt: a source it cannot read is returned with a matching `readiness`.
    func scan() async -> [DetectedSource]
}

public struct PullOptions: Sendable {
    /// Messages newer than this are read again even when already archived, to catch edits and deletions.
    public var recheckSince: Date
    public init(recheckSince: Date) { self.recheckSince = recheckSince }
}

/// Where a reader sends what it finds. Implemented by the backup engine.
public protocol PullSink: Sendable {
    /// Which of these are not archived yet. Readers ask before reading content, so a second backup stays small.
    func missing(from keys: [MessageKey]) async throws -> Set<MessageKey>
    func receive(_ batch: PullBatch) async throws
    func progress(done: Int, total: Int) async
}

public protocol SourceReader: Sendable {
    /// Reads the number that is signed in right now, directly from the live source.
    func currentAccount() async throws -> AccountID
    /// Read-only: must not open chats, mark anything as read, or send anything.
    func pull(options: PullOptions, into sink: any PullSink) async throws
    /// How far WhatsApp itself has caught up with the phone.
    func syncState() async throws -> SyncState
    /// The file of one message. Throws `fileUnavailable` when WhatsApp no longer has it.
    func file(for request: MediaRequest) async throws -> MediaFile
    /// The files of several messages, in the same order. May return fewer than asked for, never none.
    func files(for requests: [MediaRequest]) async throws -> [FileOutcome]
    /// Bytes. Larger files are not asked for.
    var largestFile: Int { get }
    /// Goes up when the reader learns to say more about a message. The next sync then reads all messages again, once.
    var mappingVersion: Int { get }
}

extension SourceReader {
    public func syncState() async throws -> SyncState { SyncState(isConnected: true, isSyncing: false, newestMessageAt: nil) }
    public func file(for request: MediaRequest) async throws -> MediaFile { throw SourceError.fileUnavailable }
    public var largestFile: Int { 100 * 1024 * 1024 }
    public var mappingVersion: Int { 0 }
}

public struct SyncState: Sendable, Equatable {
    public var isConnected: Bool
    /// Messages are still arriving from the phone.
    public var isSyncing: Bool
    public var newestMessageAt: Date?
    /// `false` when the source cannot tell whether WhatsApp is connected, so quiet does not mean caught up.
    public var isConfirmed: Bool

    public init(isConnected: Bool, isSyncing: Bool, newestMessageAt: Date?, isConfirmed: Bool = true) {
        self.isConnected = isConnected; self.isSyncing = isSyncing; self.newestMessageAt = newestMessageAt
        self.isConfirmed = isConfirmed
    }
}

public struct MediaFile: Sendable, Equatable {
    public var data: Data
    public var fileExtension: String?
    public init(data: Data, fileExtension: String?) { self.data = data; self.fileExtension = fileExtension }
}

public enum SourceError: Error, Equatable, LocalizedError {
    case notReady(Readiness)
    case accountUnreadable
    case accountChanged(expected: AccountID, found: AccountID)
    case scriptFailed(String)
    case unexpectedData(String)
    case fileUnavailable

    public var errorDescription: String? {
        switch self {
        case .notReady(let readiness):
            switch readiness {
            case .ready: "Ready."
            case .needsAppOpen: "Open the app first."
            case .needsWhatsAppTab: "Open web.whatsapp.com in this browser first."
            case .needsConnection:
                "The AskChats extension has not connected yet. Keep Firefox open and try again. If it still does not, "
                    + "check that the extension is on and allowed on web.whatsapp.com."
            case .needsSetting(let text), .needsPermission(let text), .notSupportedYet(let text): text
            }
        case .accountUnreadable: "Could not read which number is signed in."
        case .accountChanged(let expected, let found):
            "You approved \(expected.masked), but \(found.masked) is signed in now. Nothing was read."
        case .scriptFailed(let detail): "The browser did not answer: \(detail)"
        case .fileUnavailable: "WhatsApp no longer has this file."
        case .unexpectedData(let detail): "WhatsApp's data was not in the expected form: \(detail)"
        }
    }
}
