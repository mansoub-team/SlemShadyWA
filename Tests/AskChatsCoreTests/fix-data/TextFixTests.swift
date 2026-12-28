import Foundation
import GRDB
import Testing
@testable import AskChatsCore

@Suite struct FixLocationTests {
    private let link = "https://maps.google.com/?q=30.05,31.33"

    @Test func wordsAfterTheLocationLabelAreKept() throws {
        let line = "الموقع: ١٢ شارع عباس العقاد الدور التالت \(link)"
        let part = try #require(ExportBody.parts(line, hasSender: true, files: []).parts.first)
        #expect(part.text?.contains("١٢ شارع عباس العقاد الدور التالت") == true)
    }

    @Test(arguments: ["location:", "Location:", "الموقع:", "\u{200E}Location:"])
    func theBareLabelIsStillALocation(label: String) throws {
        let part = try #require(ExportBody.parts("\(label) \(link)", hasSender: true, files: []).parts.first)
        #expect(part.kind == .location && part.text == "30.05, 31.33")
    }
}

/// Each pattern that sees chat text must stay quick on a line made to make it backtrack.
@Suite(.serialized) struct FixHostileLineTests {
    static let size = 100_000

    static let lines: [(String, String)] = [
        ("spaces in a tag", "<a:" + String(repeating: " ", count: size) + "x"),
        ("open tags", String(repeating: "<a: ", count: size / 4)),
        ("marks in a tag", "x <" + String(repeating: "\u{200E}", count: size)),
        ("spaces", "x" + String(repeating: " ", count: size) + "x"),
        ("digits", String(repeating: "1", count: size)),
        ("spaced digits", String(repeating: "1 ", count: size / 2)),
        ("dotted digits", String(repeating: "1.", count: size / 2)),
        ("colons", String(repeating: ": ", count: size / 2)),
        ("brackets", String(repeating: "([<", count: size / 3)),
        ("closed brackets", String(repeating: ") ", count: size / 2)),
        ("bracket then spaces", "Option: (a)" + String(repeating: " ", count: size) + "x"),
        ("links", String(repeating: "https://maps.google.com/", count: size / 24) + " x"),
        ("mentions", String(repeating: "@\u{2068}", count: size / 2)),
        ("stars", String(repeating: "*", count: size)),
        ("at signs", String(repeating: "a", count: size) + "@"),
        ("bullets", String(repeating: " • 1", count: size / 4)),
        ("dates", String(repeating: "1 jan ", count: size / 6)),
    ]

    private func quick(_ what: String, _ work: () -> Void) {
        // This thread's own time, so that a busy Mac does not make a quick pattern look slow.
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        work()
        let took = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e9
        #expect(took < 1, "\(what) took \(took) s")
    }

    @Test(arguments: lines.map(\.0))
    func isReadInUnderASecond(name: String) throws {
        let line = try #require(Self.lines.first { $0.0 == name }?.1)
        quick("parser") { _ = PhoneExportParser.parse("26/12/2026, 10:16 pm - Omar: \(line)", knownSenders: ["Omar"]) }
        quick("no sender") { _ = PhoneExportParser.parse("26/12/2026, 10:16 pm - \(line)") }
        for body in [line, "\u{200E}" + line, "Poll:\nOption: \(line)", "a.jpg (file attached)\n\(line)",
                     "\(line) https://maps.google.com/?q=1,2", "\(line) • 2 pages <attached: a.pdf>"] {
            quick("body") { _ = ExportBody.parts(body, hasSender: true, files: []) }
        }
        quick("comparable") { _ = ExportText.comparable(line) }
        quick("name") { _ = ExportText.nameKey(line) }
        for words in [line, "InstaPay successful EGP\n\(line)", "حولت \(line) جنيه"] {
            quick("receipt") { _ = PaymentParser.parse(words, from: .screenshot) }
            quick("claim") { _ = PaymentParser.parse(words, from: .claimed) }
        }
    }
}

@Suite struct FixStoreTests {
    @Test func reactionsDoNotReturnToRemovedMessages() throws {
        let store = try memoryStore()
        let scratch = try Scratch()
        let reaction = Reaction(message: MessageKey(chatID: chatOne, stanzaID: "a"), senderID: chatOne, emoji: "👍")
        _ = try store.merge(PullBatch(messages: [message("a")], reactions: [reaction]), into: accountA, at: day(1))
        _ = try store.remove(RemovalRequest(account: accountA, chatID: chatOne), at: day(1))
        try store.eraseExpiredRemovals(media: MediaFolder(root: scratch.url), now: day(40))
        _ = try store.merge(PullBatch(messages: [message("a")], reactions: [reaction]), into: accountA, at: day(41))
        let kept = try store.database.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM reaction") }
        #expect(kept == 0)
    }

    @Test(arguments: ["500", "٥٠٠", "۵۰۰"])
    func digitsAreFoundHoweverTheyWereTyped(query: String) throws {
        let store = try memoryStore()
        _ = try store.merge(batch(message("a", text: "المبلغ ٥٠٠"), message("b", text: "مبلغ ۵۰۰")),
                            into: accountA, at: day(1))
        #expect(try store.search(query, account: accountA, limit: 5).count == 2)
    }

    @Test func anOlderArchiveIsIndexedAgain() throws {
        let scratch = try Scratch()
        let url = scratch.path("archive.sqlite")
        do {
            let old = try DatabaseQueue(path: url.path)
            try Schema.migrator.migrate(old, upTo: "v1")
            try old.write { db in
                try db.execute(sql: "INSERT INTO account (id) VALUES (?)", arguments: [accountA.rawValue])
                // More than one batch, with the index the way version 1 built it.
                for index in 1...2_500 {
                    try db.execute(sql: """
                        INSERT INTO message (account, chatID, stanzaID, isFromMe, sortAt, kind, sourceType, text, hasMedia,
                            fileName, isForwarded, isStarred, isEdited, isDeletedAtSource, versionAt, confirmedAt)
                        VALUES (?, ?, ?, 0, ?, 'text', 'chat', '٥٠٠', 0, ?, 0, 0, 0, 0, 0, 0)
                        """, arguments: [accountA.rawValue, chatOne, "s\(index)", index, index == 1 ? "Invoice.pdf" : nil])
                    try db.execute(sql: "INSERT INTO messageSearch (rowid, body) VALUES (?, '٥٠٠')",
                                   arguments: [db.lastInsertedRowID])
                }
            }
            try old.close()
        }
        let store = try ArchiveStore(url: url)
        #expect(try store.search("500", account: accountA, limit: 5_000).count == 2_500)
        #expect(try store.search("invoice", account: accountA, limit: 5).count == 1)
        _ = try store.merge(batch(message("new", text: "after")), into: accountA, at: day(1))
        #expect(try store.search("after", account: accountA, limit: 5).map(\.message.rowID) == [2_501])
    }
}

@Suite struct FixAgentCopyTests {
    @Test func theCopyOfALinkedConfigStaysInThePrivateFolder() async throws {
        let scratch = try Scratch()
        let home = scratch.path("home"), dotfiles = scratch.path("dotfiles")
        let files = FileManager.default
        try files.createDirectory(at: home.appendingPathComponent(".cursor"), withIntermediateDirectories: true)
        let real = try scratch.write(#"{"mcpServers":{}}"#, to: "dotfiles/mcp.json")
        try files.createSymbolicLink(at: home.appendingPathComponent(".cursor/mcp.json"), withDestinationURL: real)
        let environment = AgentEnvironment(
            home: home, applications: [], skill: nil, find: { _ in nil }, run: { _, _ in 0 })
        _ = try await AgentApp(.cursor, environment: environment).connect(tool: scratch.path("askchats"))

        #expect(try files.contentsOfDirectory(atPath: dotfiles.path) == ["mcp.json"])
        let copies = home.appendingPathComponent("Library/Application Support/AskChats/copies")
        let names = try files.contentsOfDirectory(atPath: copies.path)
        #expect(names.count == 1 && names[0].hasPrefix("mcp.json.before-askchats-"))
        func mode(_ url: URL) throws -> Int { try files.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int ?? 0 }
        #expect(try mode(copies) == 0o700)
        #expect(try mode(copies.appendingPathComponent(names.first ?? "")) == 0o600)
    }
}
