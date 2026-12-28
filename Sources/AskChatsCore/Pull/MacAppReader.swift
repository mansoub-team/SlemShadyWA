import Foundation
import GRDB

/// Why a file was left where it is although WhatsApp has it.
struct MediaTooLarge: Error, Equatable, LocalizedError {
    var errorDescription: String? { "This file is larger than 100 MB, so it was not copied. Open it in WhatsApp." }
}

/// Reads the WhatsApp Mac app's database and downloaded files, read-only.
public struct MacAppReader: SourceReader {
    private let databaseFile: URL
    private let isRunning: @Sendable (String) -> Bool
    private let fileLimit: Int
    private let seen = MacAppSyncMemory()
    private static let chunk = 800
    private static let listPage = 5000
    /// The app keeps downloaded files here, beside its database.
    private static let mediaFolder = "Message"

    public init(database: URL) { self.init(database: database, isRunning: ScanEnvironment.runningApplicationCheck) }

    init(database: URL, isRunning: @escaping @Sendable (String) -> Bool, fileLimit: Int = 100 * 1024 * 1024) {
        databaseFile = database
        self.isRunning = isRunning
        self.fileLimit = fileLimit
    }

    public func currentAccount() async throws -> AccountID {
        let queue = try open()
        let owner: AccountID?
        do {
            owner = try await queue.read { try MacAppDatabase.owner($0) }
        } catch is DatabaseError {
            throw SourceError.unexpectedData("the group members could not be read")
        }
        guard let owner else { throw SourceError.accountUnreadable }
        return owner
    }

    public func pull(options: PullOptions, into sink: any PullSink) async throws {
        let queue = try open()
        // Everything that can reveal an unfamiliar database happens before the first batch is sent.
        let (directory, schema, rows) = try await queue.read { database in
            let schema = try MacAppSchema(database)
            let directory = try MacAppDirectory(database, schema: schema)
            return (directory, schema, try MacAppRows.index(database, directory: directory))
        }
        let chats = directory.chats + directory.placeholderChats(for: rows.map(\.key.chatID))
        try await sink.receive(PullBatch(contacts: directory.contacts, chats: chats))
        let wanted = try await wanted(rows, since: options.recheckSince, sink: sink)
        var done = 0
        await sink.progress(done: 0, total: wanted.count)
        for start in stride(from: 0, to: wanted.count, by: Self.chunk) {
            try Task.checkCancellation()
            let slice = wanted[start..<min(start + Self.chunk, wanted.count)]
            let keys = slice.flatMap(\.rowIDs)
            let messages = try await queue.read { database in
                try MacAppRows.messages(database, rowIDs: keys, schema: schema, directory: directory)
            }
            try await sink.receive(PullBatch(messages: MessageDeduplicator.merge(messages)))
            done += slice.count
            await sink.progress(done: done, total: wanted.count)
        }
    }

    /// The app says nothing about its connection, so running counts as connected, and anything new
    /// since the last call counts as still receiving. Only a message from someone else arriving while
    /// this reader watches shows that it really is connected.
    public func syncState() async throws -> SyncState {
        let queue = try open()
        let mark: MacAppSyncMemory.Mark
        do {
            mark = try await queue.read { database in
                let row = try Row.fetchOne(database, sql: """
                    SELECT MAX(Z_PK) AS last, MAX(ZMESSAGEDATE) AS newest,
                        MAX(CASE WHEN ZISFROMME IS NOT 1 THEN Z_PK END) AS incoming
                    FROM ZWAMESSAGE
                    """)
                return MacAppSyncMemory.Mark(lastRow: row?["last"], newest: row?["newest"], incoming: row?["incoming"])
            }
        } catch is DatabaseError {
            throw SourceError.unexpectedData("the messages could not be read")
        }
        let running = isRunning(MacAppDatabase.bundleID)
        let look = seen.look(at: mark)
        return SyncState(
            isConnected: running, isSyncing: running && look.changed, newestMessageAt: MacAppRows.date(mark.newest),
            isConfirmed: running && look.received)
    }

    /// Only files the app has already downloaded can be copied.
    public func file(for request: MediaRequest) async throws -> MediaFile {
        let queue = try open()
        let paths = try await queue.read { database in
            // Refuses a database that no longer has the expected columns.
            _ = try MacAppSchema(database)
            return try MacAppRows.filePaths(database, key: request.key)
        }
        let root = databaseFile.deletingLastPathComponent().appendingPathComponent(Self.mediaFolder, isDirectory: true)
        guard SafePaths.itemType(root) == .typeDirectory else { throw SourceError.fileUnavailable }
        for path in paths {
            // A path that leaves the folder or passes through a link is never followed.
            guard let found = (try? SafePaths.regularFile(path, under: root)) ?? nil else { continue }
            return try read(found)
        }
        throw SourceError.fileUnavailable
    }

    private func read(_ file: URL) throws -> MediaFile {
        guard let handle = try? FileHandle(forReadingFrom: file) else { throw SourceError.fileUnavailable }
        defer { try? handle.close() }
        guard try handle.seekToEnd() <= UInt64(fileLimit) else { throw MediaTooLarge() }
        try handle.seek(toOffset: 0)
        let data = try handle.readToEnd() ?? Data()
        guard !data.isEmpty else { throw SourceError.fileUnavailable }
        return MediaFile(data: data, fileExtension: file.pathExtension.isEmpty ? nil : file.pathExtension)
    }

    private func wanted(_ rows: [MacAppRows.Indexed], since: Date, sink: any PullSink) async throws -> [MacAppRows.Indexed] {
        var wanted: [MacAppRows.Indexed] = []
        for start in stride(from: 0, to: rows.count, by: Self.listPage) {
            let page = rows[start..<min(start + Self.listPage, rows.count)]
            let missing = try await sink.missing(from: page.map(\.key))
            wanted += page.filter { missing.contains($0.key) || ($0.sentAt ?? since) >= since }
        }
        return wanted
    }

    private func open() throws -> DatabaseQueue {
        switch MacAppDatabase.access(databaseFile) {
        case .missing: throw SourceError.unexpectedData("the WhatsApp database is not there")
        case .denied: throw SourceError.notReady(.needsPermission(MacAppScanner.accessSteps))
        case .readable: return try MacAppDatabase.openReadOnly(databaseFile)
        }
    }
}

/// What the database held at the last look.
private final class MacAppSyncMemory: @unchecked Sendable {
    struct Mark: Equatable, Sendable {
        var lastRow: Int64?
        var newest: Double?
        var incoming: Int64?
    }

    private let lock = NSLock()
    private var last: Mark?
    private var received = false

    /// Whether anything changed since the last look, and whether a message has arrived since the first.
    func look(at mark: Mark) -> (changed: Bool, received: Bool) {
        lock.withLock {
            defer { last = mark }
            if let last, (mark.incoming ?? 0) > (last.incoming ?? 0) { received = true }
            return (last.map { $0 != mark } ?? false, received)
        }
    }
}
