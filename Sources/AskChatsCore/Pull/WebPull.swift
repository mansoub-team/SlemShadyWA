import Foundation

/// The steps of one pull: check, contacts and chats, the list of messages, the messages, reactions and votes.
struct WebPull {
    let page: any WhatsAppPage
    let account: AccountID
    let settings: WebPullSettings
    let options: PullOptions
    let sink: any PullSink

    func run() async throws {
        _ = try await page.call(.preflight)
        let directory = ContactDirectory(rows: try await records(.contact))
        let mapper = WebMapper(directory: directory, account: account)
        let chats = mapper.chats(try await records(.chat), groups: try await records(.groupMetadata))
        try await sink.receive(PullBatch(contacts: directory.contacts, chats: chats))
        let wanted = try await wantedMessages(mapper, knownChats: Set(chats.map(\.id)))
        try await readMessages(wanted, mapper)
        let reactions = mapper.reactions(try await page.call(.reactions).objects("rows"))
            + mapper.votes(try await page.call(.votes).objects("rows"))
        if !reactions.isEmpty { try await sink.receive(PullBatch(reactions: reactions)) }
    }

    private func records(_ store: PageStore) async throws -> [JSONObject] {
        var rows: [JSONObject] = [], after: String?
        repeat {
            let reply = try await page.call(.records(store, after: after, count: settings.listPage))
            rows += reply.objects("rows")
            after = try cursor(reply)
        } while after != nil
        return rows
    }

    /// Where the next page starts. Stopping quietly on an unexpected key would lose what follows it.
    private func cursor(_ reply: JSONObject) throws -> String? {
        guard let next = reply.raw["next"], !(next is NSNull) else { return nil }
        guard let key = next as? String else { throw SourceError.unexpectedData("a database key is not text") }
        return key
    }

    /// Lists every message and keeps those not archived yet or recent enough to have changed.
    private func wantedMessages(_ mapper: WebMapper, knownChats: Set<String>) async throws -> [String] {
        var wanted: [String] = [], after: String?, known = knownChats
        repeat {
            let reply = try await page.call(.messageIDs(after: after, count: settings.listPage))
            let listed = reply.objects("rows").compactMap { row in
                row.string("id").flatMap { raw in
                    MessageID(raw).map { (raw: raw, key: mapper.key($0), time: row.number("t")) }
                }
            }
            let newChats = listed.map(\.key.chatID).filter { known.insert($0).inserted }
            if !newChats.isEmpty {
                try await sink.receive(PullBatch(chats: newChats.map(mapper.placeholderChat)))
            }
            let missing = try await sink.missing(from: listed.map(\.key))
            let since = options.recheckSince.timeIntervalSince1970
            // A message with no readable time is read again rather than assumed unchanged.
            wanted += listed.filter { missing.contains($0.key) || ($0.time ?? since) >= since }.map(\.raw)
            after = try cursor(reply)
        } while after != nil
        return wanted
    }

    private func readMessages(_ ids: [String], _ mapper: WebMapper) async throws {
        var done = 0, read = 0, unreadable = 0
        await sink.progress(done: 0, total: ids.count)
        for start in stride(from: 0, to: ids.count, by: settings.chunk) {
            try Task.checkCancellation()
            let chunk = Array(ids[start..<min(start + settings.chunk, ids.count)])
            let rows = try await page.call(.messages(ids: chunk)).objects("rows")
            let messages = rows.filter { $0.string("error") == nil && !$0.bool("gone") }.compactMap(mapper.message)
            unreadable += rows.filter { $0.string("error") != nil }.count
            read += messages.count
            if read == 0, unreadable >= Self.hopeless { break }
            if !messages.isEmpty {
                try await sink.receive(PullBatch(messages: MessageDeduplicator.merge(messages)))
            }
            done += chunk.count
            await sink.progress(done: done, total: ids.count)
        }
        if read == 0, unreadable > 0 {
            throw SourceError.unexpectedData("none of the messages could be read")
        }
    }

    /// This many failures without one success means the format changed, not that a few rows are bad.
    private static let hopeless = 200
}
