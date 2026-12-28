import Foundation
import GRDB
import Testing
@testable import AskChatsCore

private func event(_ text: String?, kind: MessageKind = .system) -> Message { message("e", text: text, kind: kind) }

@Suite struct EventMergeTests {
    @Test func newWordsForAnEventAreNotAnEdit() throws {
        let store = try memoryStore()
        for (index, words) in ["201000000011 joined", "Omar joined"].enumerated() {
            _ = try store.merge(batch(event(words)), into: accountA, at: day(Double(index)))
        }
        let kept = try #require(try allMessages(store).first?.message)
        #expect(kept.text == "Omar joined" && !kept.isEdited && !kept.isDeletedAtSource)
    }

    @Test func aMessageThatGotReadableIsNotAnEdit() throws {
        let store = try memoryStore()
        _ = try store.merge(batch(event("Half price", kind: .unknown)), into: accountA, at: day(1))
        _ = try store.merge(batch(event("Offer\nHalf price", kind: .text)), into: accountA, at: day(2))
        let kept = try #require(try allMessages(store).first?.message)
        #expect(kept.text == "Offer\nHalf price" && kept.kind == .text && !kept.isEdited)
    }

    @Test func whoDeletedAMessageIsLearntLater() throws {
        let store = try memoryStore()
        _ = try store.merge(batch(message("lost", text: nil, kind: .deleted), message("kept", text: "the price")),
                            into: accountA, at: day(1))
        let byAdmin = ["lost", "kept"].map { message($0, text: "Deleted by an admin (Omar)", kind: .deleted, deleted: true) }
        _ = try store.merge(PullBatch(messages: byAdmin), into: accountA, at: day(2))
        let texts = Dictionary(uniqueKeysWithValues: try allMessages(store).map { ($0.message.key.stanzaID, $0.message) })
        #expect(texts["lost"]?.text == "Deleted by an admin (Omar)")
        #expect(texts["kept"]?.text == "the price" && texts["kept"]?.isDeletedAtSource == true)
    }

    @Test func aVoteAndAReactionStandSideBySide() throws {
        let store = try memoryStore()
        let key = MessageKey(chatID: chatOne, stanzaID: "1")
        func put(_ emoji: String, isVote: Bool, at date: Date) throws {
            let reaction = Reaction(message: key, senderID: "s", emoji: emoji, isVote: isVote)
            _ = try store.merge(PullBatch(reactions: [reaction]), into: accountA, at: date)
        }
        _ = try store.merge(batch(message("1", kind: .poll)), into: accountA, at: day(1))
        try put("☑ Friday", isVote: true, at: day(2))
        try put("👍", isVote: false, at: day(2))
        #expect(Set(try allMessages(store)[0].reactions.map(\.emoji)) == ["☑ Friday", "👍"])
        try put("", isVote: true, at: day(3))
        #expect(try allMessages(store)[0].reactions.map(\.emoji) == ["👍"])
    }

    @Test func anExportFromBeforeVotesIsStillRead() throws {
        let old = #"{"message":{"chatID":"a@c.us","stanzaID":"1"},"senderID":"s","emoji":"👍"}"#
        #expect(try JSONDecoder().decode(Reaction.self, from: Data(old.utf8)).isVote == false)
    }

    @Test func anOlderArchiveKeepsItsReactionsAndLosesItsAlbumFiles() throws {
        let scratch = try Scratch()
        let url = scratch.path("archive.sqlite")
        do {
            let old = try DatabaseQueue(path: url.path)
            try Schema.migrator.migrate(old, upTo: "v2")
            try old.write { db in
                try db.execute(sql: "INSERT INTO account (id) VALUES (?)", arguments: [accountA.rawValue])
                for (stanza, type) in [("pic", "image"), ("frame", "album")] {
                    try db.execute(sql: """
                        INSERT INTO message (account, chatID, stanzaID, isFromMe, sortAt, kind, sourceType, hasMedia,
                            isForwarded, isStarred, isEdited, isDeletedAtSource, versionAt, confirmedAt)
                        VALUES (?, ?, ?, 0, 1, 'image', ?, 1, 0, 0, 0, 0, 0, 0)
                        """, arguments: [accountA.rawValue, chatOne, stanza, type])
                    try db.execute(sql: "INSERT INTO mediaAttempt (messageID, attempts, lastAt, reason) VALUES (?, 1, 0, '')",
                                   arguments: [db.lastInsertedRowID])
                }
                try db.execute(sql: """
                    INSERT INTO reaction (account, chatID, stanzaID, senderID, emoji, seenAt) VALUES (?, ?, 'pic', 's', '👍', 0)
                    """, arguments: [accountA.rawValue, chatOne])
            }
            try old.close()
        }
        let store = try ArchiveStore(url: url)
        let kept = Dictionary(uniqueKeysWithValues: try allMessages(store).map { ($0.message.key.stanzaID, $0) })
        #expect(kept["pic"]?.reactions.map(\.emoji) == ["👍"] && kept["pic"]?.message.media != nil)
        #expect(kept["frame"]?.message.kind == .system && kept["frame"]?.message.media == nil)
        #expect(try store.database.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM mediaAttempt") } == 1)
        #expect(try store.mappingVersion(of: accountA) == 0)
    }
}

/// Remembers how far back each sync looked.
private actor VersionedReader: SourceReader {
    nonisolated let mappingVersion: Int
    private var failures: Int
    private(set) var since: [Date] = []

    init(version: Int, failures: Int = 0) { mappingVersion = version; self.failures = failures }

    func currentAccount() -> AccountID { accountA }

    func pull(options: PullOptions, into sink: any PullSink) async throws {
        since.append(options.recheckSince)
        try await sink.receive(PullBatch(messages: [message("1")]))
        failures -= 1
        if failures >= 0 { throw SourceError.unexpectedData("broken off") }
    }
}

@Suite struct MappingVersionTests {
    private func sync(_ reader: VersionedReader, _ store: ArchiveStore) async throws {
        _ = try await BackupEngine(store: store).run(
            reader, sourceID: "test", approval: BackupApproval(userApproved: accountA, at: day(1)), now: day(1))
    }

    @Test func aBetterReaderReadsEverythingOnceMore() async throws {
        let store = try memoryStore()
        let reader = VersionedReader(version: 2, failures: 1)
        // A sync that broke off does not count.
        await #expect(throws: (any Error).self) { try await sync(reader, store) }
        try await sync(reader, store)
        try await sync(reader, store)
        let since = await reader.since
        #expect(since[0] == .distantPast && since[1] == .distantPast)
        #expect(since[2] > .distantPast)
        let plain = VersionedReader(version: 0)
        try await sync(plain, try memoryStore())
        #expect(await plain.since[0] > .distantPast)
    }
}
