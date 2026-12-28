import Foundation
import GRDB

public enum ArchiveExporter {
    /// Writes a `.askchats` folder. An earlier AskChats package at `url` is replaced; anything else is left alone.
    @discardableResult
    public static func exportArchive(
        store: ArchiveStore, accounts: [AccountID], to url: URL, mediaRoot: URL
    ) throws -> ExportReport {
        let files = FileManager.default
        let replacing = SafePaths.itemType(url) != nil
        if replacing, (try? ArchiveImporter.inspect(url: url)) == nil { throw TransferError.destinationExists }

        // Built beside the destination, so a failed export never leaves a half package under the real name.
        let staging = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        try files.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: staging) }

        var seen: Set<AccountID> = []
        var mediaPaths: [String] = []
        var seenMedia: Set<String> = []
        let entries = try store.database.read { db in
            try accounts.filter { seen.insert($0).inserted }.map { account in
                try write(db, account: account, into: staging) { path in
                    if seenMedia.insert(path).inserted { mediaPaths.append(path) }
                }
            }
        }
        var media = MediaCollector(source: mediaRoot, target: staging.appendingPathComponent(PackageLayout.media))
        for path in mediaPaths { try media.collect(path) }
        let manifest = ArchiveManifest(
            formatVersion: ArchiveManifest.currentVersion, appName: AppInfo.name, createdAt: Date(), accounts: entries)
        try TransferCoding.encoder().encode(manifest).write(to: staging.appendingPathComponent(PackageLayout.manifest))

        if replacing {
            _ = try files.replaceItemAt(url, withItemAt: staging)
        } else {
            try files.moveItem(at: staging, to: url)
        }
        return ExportReport(manifest: manifest, missingMedia: media.missing.count)
    }

    private static func write(
        _ db: Database, account: AccountID, into package: URL, onMedia: (String) -> Void
    ) throws -> ArchiveManifest.Account {
        let folder = package.appendingPathComponent("accounts/\(account.rawValue)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func writer(_ file: RecordFile) throws -> LineWriter {
            try LineWriter(url: package.appendingPathComponent(PackageLayout.path(file, account: account)))
        }
        let contacts = try writer(.contacts), chats = try writer(.chats), messages = try writer(.messages)
        let edits = try writer(.edits), reactions = try writer(.reactions)

        try RecordQueries.contacts(db, account) { try contacts.write($0) }
        try RecordQueries.chats(db, account) { try chats.write($0) }
        try RecordQueries.messages(db, account) { record in
            try messages.write(record)
            if let path = record.value.media?.archivedPath { onMedia(path) }
        }
        try RecordQueries.edits(db, account) { try edits.write($0) }
        try RecordQueries.reactions(db, account) { try reactions.write($0) }
        for writer in [contacts, chats, messages, edits, reactions] { try writer.close() }

        let info = try RecordQueries.account(db, account)
        let counts = ArchiveManifest.Counts(
            contacts: contacts.count, chats: chats.count, messages: messages.count,
            edits: edits.count, reactions: reactions.count)
        return ArchiveManifest.Account(id: account, label: info.label, lastBackupAt: info.lastBackupAt, counts: counts)
    }
}

/// Copies the media files an export refers to, once each.
private struct MediaCollector {
    let source: URL
    let target: URL
    var missing: Set<String> = []

    mutating func collect(_ path: String) throws {
        let found: URL?
        do {
            found = try SafePaths.regularFile(path, under: source)
        } catch TransferError.unsafePath {
            found = nil
        }
        guard let found else {
            missing.insert(path)
            return
        }
        let destination = try SafePaths.destination(path, under: target)
        guard SafePaths.itemType(destination) == nil else { return }
        try FileManager.default.copyItem(at: found, to: destination)
    }
}
