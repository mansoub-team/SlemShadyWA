import Foundation

/// What one import did.
public struct PhoneExportImportResult: Sendable, Equatable {
    public var chatID: String
    public var added = 0
    public var updated = 0
    /// Left out because a sync had already archived them.
    public var alreadySynced = 0
    public var filesSaved = 0
    /// Files the chat mentions that the export does not hold.
    public var filesMissing = 0
}

public enum PhoneExportImporter {
    private static let batchSize = 5000

    /// Writes one previewed export. Running it again, or with a longer export of the same chat, adds nothing twice.
    @discardableResult
    public static func run(
        _ preview: PhoneExportPreview, choices: PhoneExportChoices, store: ArchiveStore, mediaFolder: MediaFolder
    ) throws -> PhoneExportImportResult {
        guard let account = choices.account else { throw PhoneExportError.missingNumber }
        let transcript = try transcript(preview, order: choices.dateOrder)
        if choices.ownerName == nil, !preview.isGroup, transcript.participants.count > 1 {
            throw PhoneExportError.missingOwner
        }
        let directory = try store.phoneExportDirectory(account: account)
        let chatID = choices.chatID ?? directory.chatID(name: choices.chatName, isGroup: preview.isGroup)
        let existing = directory.chats.first { $0.id == chatID }
        let isGroup = existing.map { $0.kind == .group }
            ?? (chatID.hasSuffix("@g.us") || (preview.isGroup && ImportedMessage.isImported(chatID: chatID)))
        try adopt(into: chatID, isGroup: isGroup, name: choices.chatName, directory: directory, account: account, store: store)

        let builder = ExportDraftBuilder(
            export: preview.export, directory: directory, chatID: chatID, isGroup: isGroup, choices: choices)
        let drafts = builder.drafts(transcript.lines)
        var plan = ExportPlan(drafts: drafts, rows: try store.phoneExportRows(account: account, chatID: chatID))
        plan.make()

        var result = PhoneExportImportResult(chatID: chatID)
        result.alreadySynced = plan.alreadySynced
        result.filesMissing = drafts.count { $0.file == nil && ($0.isOmitted || $0.message.media?.fileName != nil) }
        let writer = ExportWriter(export: preview.export, account: account, store: store, media: mediaFolder)

        // When this content was seen: about when the export was made, so a longer one counts as newer.
        let seenAt = min(drafts.compactMap(\.message.sentAt).max() ?? .now, .now)
        let chat = existing == nil ? Chat(id: chatID, kind: isGroup ? .group : .person, name: choices.chatName) : nil
        for start in stride(from: 0, to: plan.writes.count, by: batchSize) {
            var messages: [Message] = []
            for write in plan.writes[start..<min(start + batchSize, plan.writes.count)] {
                var message = write.message
                if let file = write.file, let path = try writer.save(file) {
                    message.media?.archivedPath = path
                    result.filesSaved += 1
                }
                messages.append(message)
            }
            let batch = PullBatch(chats: start == 0 ? chat.map { [$0] } ?? [] : [], messages: messages)
            let merged = try store.merge(batch, into: account, at: seenAt)
            result.added += merged.added
            result.updated += merged.updated
        }
        var pendingFills: [(rowID: Int64, message: Message, path: String, replaces: Bool)] = []
        for fill in plan.fills {
            guard let file = fill.draft.file, let path = try writer.save(file) else { continue }
            var message = fill.draft.message
            message.media?.archivedPath = path
            pendingFills.append((rowID: fill.rowID, message: message, path: path, replaces: fill.replaces))
            result.filesSaved += 1
            if pendingFills.count >= 500 {
                result.updated += try store.phoneExportApplyFills(pendingFills)
                pendingFills.removeAll(keepingCapacity: true)
            }
        }
        if !pendingFills.isEmpty {
            result.updated += try store.phoneExportApplyFills(pendingFills)
        }
        try store.phoneExportStopFetching(account: account, chatID: chatID)
        return result
    }

    private static func transcript(_ preview: PhoneExportPreview, order: ExportDateOrder) throws -> PhoneExportTranscript {
        if order == preview.transcript.dateOrder { return preview.transcript }
        let possible = preview.possibleDateOrders
        guard possible.isEmpty || possible.contains(order) else { throw PhoneExportError.dateOrderImpossible }
        return preview.reading(as: order).transcript
    }

    /// An earlier import of this chat that had no real chat to go to follows it now.
    private static func adopt(
        into chatID: String, isGroup: Bool, name: String, directory: ExportDirectory, account: AccountID,
        store: ArchiveStore
    ) throws {
        let earlier = ExportDirectory.newChatID(name)
        // A group and a person can share a name; only the same sort of chat is brought over.
        guard !ImportedMessage.isImported(chatID: chatID),
              directory.chats.contains(where: { $0.id == earlier && ($0.kind == .group) == isGroup }) else { return }
        try store.database.write { try PhoneExportSQL.move($0, account: account, from: earlier, to: chatID) }
    }
}

/// Saves files from the export into the archive.
private struct ExportWriter {
    let export: PhoneExport
    let account: AccountID
    let store: ArchiveStore
    let media: MediaFolder

    func save(_ name: String) throws -> String? {
        guard let data = try export.data(of: name) else { return nil }
        return try media.save(data, account: account, fileExtension: ExportMedia.fileExtension(of: name))
    }
}

/// Sorts the drafts into what to write, what to skip and which archived messages only need their file.
private struct ExportPlan {
    struct Write {
        var message: Message
        var file: String?
    }

    struct Fill {
        var rowID: Int64
        var draft: ExportDraft
        /// The archived message only said a file was left out, so all of it is replaced.
        var replaces: Bool
    }

    let drafts: [ExportDraft]
    let rows: [ExportRow]
    var fills: [Fill] = []
    var alreadySynced = 0
    private var chosen: [Int: Write] = [:]
    private var claimed: Set<Int64> = []

    var writes: [Write] { chosen.keys.sorted().compactMap { chosen[$0] } }

    init(drafts: [ExportDraft], rows: [ExportRow]) {
        self.drafts = drafts
        self.rows = rows
    }

    mutating func make() {
        var rest = writeKnown()
        rest = skipSynced(rest)
        rest = writeChanged(rest)
        rest = skipImported(rest)
        for index in rest { chosen[index] = Write(message: drafts[index].message, file: drafts[index].file) }
    }

    /// Lines imported before under the same ID.
    private mutating func writeKnown() -> [Int] {
        let imported = Dictionary(
            rows.filter(\.isImported).map { ($0.stanzaID, $0) }, uniquingKeysWith: { first, _ in first })
        return drafts.indices.filter { index in
            let draft = drafts[index]
            guard let row = imported[draft.message.key.stanzaID] else { return true }
            claimed.insert(row.rowID)
            // Deleted here, already edited by a newer export, or completed by an export with media: leave it alone.
            guard !row.probe.isRemoved, !draft.isOmitted || row.isOmitted,
                  !(row.isEdited && !draft.message.isEdited) else { return false }
            var message = draft.message
            message.media?.archivedPath = row.archivedPath
            chosen[index] = Write(message: message, file: row.archivedPath == nil ? draft.file : nil)
            return false
        }
    }

    private mutating func skipSynced(_ rest: [Int]) -> [Int] {
        let synced = rows.filter { !$0.isImported }
        let pairs = ExportMatcher.pair(rest.map { drafts[$0].probe }, with: synced.map(\.probe))
        alreadySynced = pairs.count
        for (position, match) in pairs {
            let draft = drafts[rest[position]], row = synced[match]
            // The export often still holds a file WhatsApp no longer has.
            if draft.file != nil, row.hasMedia, row.archivedPath == nil, !row.probe.isRemoved {
                fills.append(Fill(rowID: row.rowID, draft: draft, replaces: false))
            }
        }
        return rest.indices.filter { pairs[$0] == nil }.map { rest[$0] }
    }

    /// A longer export shows an earlier line as edited or deleted: the same message, changed.
    private mutating func writeChanged(_ rest: [Int]) -> [Int] {
        let changed = rest.filter { drafts[$0].probe.isDeleted || drafts[$0].message.isEdited }
        guard !changed.isEmpty else { return rest }
        var open: [Double: [ExportRow]] = [:]
        for row in rows where row.isImported && !row.isOmitted && !claimed.contains(row.rowID) && !row.probe.isRemoved {
            open[row.probe.time, default: []].append(row)
        }
        var taken: Set<Int> = []
        for index in changed {
            let draft = drafts[index]
            let sender = draft.message.senderName.map(ExportText.nameKey)
            guard let position = open[draft.probe.time]?.firstIndex(where: {
                $0.probe.isFromMe == draft.probe.isFromMe && $0.senderName.map(ExportText.nameKey) == sender
            }), let row = open[draft.probe.time]?.remove(at: position) else { continue }
            var message = draft.message
            message.key.stanzaID = row.stanzaID
            message.media?.archivedPath = row.archivedPath
            chosen[index] = Write(message: message, file: row.archivedPath == nil ? draft.file : nil)
            claimed.insert(row.rowID)
            taken.insert(index)
        }
        return rest.filter { !taken.contains($0) }
    }

    /// The same messages from another kind of export: with media, or from the other phone.
    private mutating func skipImported(_ rest: [Int]) -> [Int] {
        let earlier = rows.filter { $0.isImported && !claimed.contains($0.rowID) }
        let pairs = ExportMatcher.pair(rest.map { drafts[$0].probe }, with: earlier.map(\.probe))
        for (position, match) in pairs {
            let draft = drafts[rest[position]], row = earlier[match]
            guard draft.file != nil, !row.probe.isRemoved else { continue }
            if row.isOmitted || (row.hasMedia && row.archivedPath == nil) {
                fills.append(Fill(rowID: row.rowID, draft: draft, replaces: row.isOmitted))
            }
        }
        return rest.indices.filter { pairs[$0] == nil }.map { rest[$0] }
    }
}
