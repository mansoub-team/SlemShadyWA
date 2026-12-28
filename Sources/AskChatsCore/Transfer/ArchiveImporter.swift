import Foundation

public enum ArchiveImporter {
    /// Returns the manifest without writing anything.
    public static func inspect(url: URL) throws -> ArchiveManifest {
        try PackageReader(url: url).manifest()
    }

    /// Checks the whole package first, then merges it under the ordinary merge rules.
    @discardableResult
    public static func importArchive(from url: URL, into store: ArchiveStore, mediaRoot: URL) throws -> MergeResult {
        let reader = PackageReader(url: url)
        let manifest = try reader.manifest()
        try reader.rejectLinks()
        let media = MediaImport(reader: reader, mediaRoot: mediaRoot)
        for account in manifest.accounts { try validate(account, reader: reader, media: media) }

        return try manifest.accounts.reduce(MergeResult()) { total, account in
            total + (try load(account, reader: reader, media: media, into: store))
        }
    }

    private static func validate(_ account: ArchiveManifest.Account, reader: PackageReader, media: MediaImport) throws {
        let counts = account.counts
        try reader.records(Seen<Contact>.self, .contacts, of: account, expected: counts.contacts) { _, _ in }
        try reader.records(Seen<Chat>.self, .chats, of: account, expected: counts.chats) { _, _ in }
        try reader.records(Seen<Message>.self, .messages, of: account, expected: counts.messages) { record, location in
            guard let path = record.value.media?.archivedPath else { return }
            do {
                try media.check(path)
            } catch TransferError.unsafePath {
                throw TransferError.badLine(file: location.file, line: location.line, reason: "the media path is not safe")
            }
        }
        try reader.records(ReplacedText.self, .edits, of: account, expected: counts.edits) { _, _ in }
        try reader.records(Seen<Reaction>.self, .reactions, of: account, expected: counts.reactions) { _, _ in }
    }

    private static func load(
        _ account: ArchiveManifest.Account, reader: PackageReader, media: MediaImport, into store: ArchiveStore
    ) throws -> MergeResult {
        let now = Date()
        try store.database.write { db in
            let lastBackupAt = account.lastBackupAt.map { min($0, now) }
            try RecordQueries.restoreAccount(db, account.id, label: account.label, lastBackupAt: lastBackupAt)
        }
        var batcher = ImportBatcher(store: store, account: account.id)
        let counts = account.counts
        try reader.records(Seen<Contact>.self, .contacts, of: account, expected: counts.contacts) { record, _ in
            try batcher.add { $0.contacts.append(record.notAfter(now)) }
        }
        try reader.records(Seen<Chat>.self, .chats, of: account, expected: counts.chats) { record, _ in
            try batcher.add { $0.chats.append(record.notAfter(now)) }
        }
        try reader.records(Seen<Message>.self, .messages, of: account, expected: counts.messages) { record, _ in
            var record = record
            if let path = record.value.media?.archivedPath {
                record.value.media?.archivedPath = try media.place(path)
            }
            try batcher.add { $0.messages.append(record.notAfter(now)) }
        }
        // History entries look their message up, so every message must be written first.
        try batcher.flush()
        try reader.records(ReplacedText.self, .edits, of: account, expected: counts.edits) { record, _ in
            try batcher.add { $0.edits.append(record) }
        }
        try reader.records(Seen<Reaction>.self, .reactions, of: account, expected: counts.reactions) { record, _ in
            var record = record.notAfter(now)
            record.value.sentAt = record.value.sentAt.map { min($0, now) }
            try batcher.add { $0.reactions.append(record) }
        }
        try batcher.flush()
        return batcher.result
    }
}

/// Collects records and merges them a transaction at a time.
private struct ImportBatcher {
    private static let size = 5000

    let store: ArchiveStore
    let account: AccountID
    private(set) var result = MergeResult()
    private var pending = VersionedBatch()
    private var count = 0

    init(store: ArchiveStore, account: AccountID) {
        self.store = store
        self.account = account
    }

    mutating func add(_ change: (inout VersionedBatch) -> Void) throws {
        change(&pending)
        count += 1
        if count >= Self.size { try flush() }
    }

    mutating func flush() throws {
        guard count > 0 else { return }
        result = result + (try store.merge(pending, into: account))
        pending = VersionedBatch()
        count = 0
    }
}
