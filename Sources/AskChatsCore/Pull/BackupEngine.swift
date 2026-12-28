import Foundation

/// Proof that the user said yes to backing up this exact number: just now, or once for all by making it automatic.
public struct BackupApproval: Sendable {
    public let account: AccountID
    public let approvedAt: Date
    public init(userApproved account: AccountID, at date: Date = .now) { self.account = account; approvedAt = date }

    /// The yes given once for all. `nil` unless the user made this number automatic.
    public static func standing(for account: AccountID, in store: ArchiveStore, at date: Date = .now) throws -> BackupApproval? {
        try store.mode(for: account) == .automatic ? BackupApproval(userApproved: account, at: date) : nil
    }

    static let validity: TimeInterval = 10 * 60
    func isValid(at date: Date) -> Bool { (0...Self.validity).contains(date.timeIntervalSince(approvedAt)) }
}

public enum BackupError: Error, Equatable, LocalizedError {
    case approvalExpired
    case numberIsOff(AccountID)

    public var errorDescription: String? {
        switch self {
        case .approvalExpired: "The approval is too old. Confirm the number again."
        case .numberIsOff(let account): "\(account.masked) is set to never sync. Nothing was read."
        }
    }
}

public struct BackupProgress: Sendable, Equatable {
    public var done: Int
    public var total: Int
    public init(done: Int, total: Int) { self.done = done; self.total = total }
}

/// Runs one backup: checks the approval, checks the live number against it, then merges what the reader finds.
public struct BackupEngine: Sendable {
    public static let recheckWindow: TimeInterval = 30 * 24 * 60 * 60
    private let store: ArchiveStore

    public init(store: ArchiveStore) { self.store = store }

    public func run(
        _ reader: any SourceReader, sourceID: String, approval: BackupApproval, now: Date = .now,
        onProgress: @escaping @Sendable (BackupProgress) async -> Void = { _ in }
    ) async throws -> MergeResult {
        guard approval.isValid(at: now) else { throw BackupError.approvalExpired }
        let live = try await reader.currentAccount()
        guard live == approval.account else {
            throw SourceError.accountChanged(expected: approval.account, found: live)
        }
        guard try store.mode(for: live) != .never else { throw BackupError.numberIsOff(live) }
        let run = try store.beginRun(account: live, sourceID: sourceID, at: now)
        let sink = StoreSink(store: store, account: live, mergedAt: now, onProgress: onProgress)
        do {
            let isBetterReader = try store.mappingVersion(of: live) < reader.mappingVersion
            let since = isBetterReader ? Date.distantPast : now.addingTimeInterval(-Self.recheckWindow)
            try await reader.pull(options: PullOptions(recheckSince: since), into: sink)
            if isBetterReader { try store.setMappingVersion(reader.mappingVersion, of: live) }
            let result = await sink.result
            try store.finishRun(run, result: result, error: nil, at: .now)
            return result
        } catch {
            try? store.finishRun(run, result: await sink.result, error: error.localizedDescription, at: .now)
            throw error
        }
    }
}

private actor StoreSink: PullSink {
    let store: ArchiveStore
    let account: AccountID
    let mergedAt: Date
    let onProgress: @Sendable (BackupProgress) async -> Void
    private(set) var result = MergeResult()

    init(store: ArchiveStore, account: AccountID, mergedAt: Date, onProgress: @escaping @Sendable (BackupProgress) async -> Void) {
        self.store = store; self.account = account; self.mergedAt = mergedAt; self.onProgress = onProgress
    }

    func missing(from keys: [MessageKey]) throws -> Set<MessageKey> {
        try refuseIfOff()
        return try store.missing(from: keys, account: account)
    }

    func receive(_ batch: PullBatch) throws {
        try refuseIfOff()
        result = result + (try store.merge(batch, into: account, at: mergedAt))
    }

    /// The user can switch a number off while a long read runs.
    private func refuseIfOff() throws {
        guard try store.mode(for: account) != .never else { throw BackupError.numberIsOff(account) }
    }
    func progress(done: Int, total: Int) async { await onProgress(BackupProgress(done: done, total: total)) }
}
