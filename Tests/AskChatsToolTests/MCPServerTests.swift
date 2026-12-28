import AskChatsCore
import Darwin
import Foundation
import Testing
@testable import AskChatsToolKit

/// The server on the far end of two pipes, as an agent sees it.
private final class ToolMCPClient: @unchecked Sendable {
    private let toServer: Int32
    private var fromServer: AsyncStream<String>.Iterator
    private let server: Task<Void, Never>
    private var lastID = 0

    init(_ context: ToolContext) {
        var request: [Int32] = [0, 0], answer: [Int32] = [0, 0]
        precondition(pipe(&request) == 0 && pipe(&answer) == 0)
        toServer = request[1]
        let (input, output) = (request[0], answer[1])
        server = Task {
            await MCPServer(context: context, input: input, output: output).run()
            close(input)
            close(output)
        }
        let (lines, continuation) = AsyncStream.makeStream(of: String.self)
        let source = answer[0]
        Thread {
            var buffer = Data()
            var chunk = [UInt8](repeating: 0, count: 65_536)
            while true {
                let count = chunk.withUnsafeMutableBytes { Darwin.read(source, $0.baseAddress, $0.count) }
                guard count > 0 else { break }
                buffer.append(contentsOf: chunk[0..<count])
                while let end = buffer.firstIndex(of: 0x0A) {
                    continuation.yield(String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self))
                    buffer = Data(buffer[buffer.index(after: end)...])
                }
            }
            close(source)
            continuation.finish()
        }.start()
        fromServer = lines.makeAsyncIterator()
    }

    func send(_ line: String) {
        let data = Array((line + "\n").utf8)
        var sent = 0
        while sent < data.count {
            let count = data.withUnsafeBytes { Darwin.write(toServer, $0.baseAddress! + sent, data.count - sent) }
            precondition(count > 0)
            sent += count
        }
    }

    func next() async throws -> JSONValue {
        let line = try #require(await fromServer.next())
        let message = try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))
        #expect(message["jsonrpc"] == .string("2.0"))
        return message
    }

    /// Sends a request and returns the whole answer to it.
    func request(_ method: String, _ params: [String: JSONValue] = [:]) async throws -> JSONValue {
        lastID += 1
        let message = JSONValue.object([
            "jsonrpc": .string("2.0"), "id": .int(lastID), "method": .string(method), "params": .object(params),
        ])
        send(Wire.string(message))
        let answer = try await next()
        #expect(answer["id"] == .int(lastID))
        return answer
    }

    func call(_ tool: String, _ arguments: [String: JSONValue] = [:]) async throws -> JSONValue {
        let answer = try await request("tools/call", ["name": .string(tool), "arguments": .object(arguments)])
        return try #require(answer["result"])
    }

    /// The structured result of a call that must succeed.
    func data(_ tool: String, _ arguments: [String: JSONValue] = [:]) async throws -> JSONValue {
        let result = try await call(tool, arguments)
        #expect(result["isError"] == .bool(false), "\(tool): \(Wire.string(result))")
        return try #require(result["structuredContent"])
    }

    /// Ends the input and waits for the server to stop.
    func finish() async {
        close(toServer)
        await server.value
    }
}

private func toolSyncAnswer(_ state: SyncProgress, running: Bool) throws -> JSONValue {
    try .encoding(SyncAnswer(isRunning: running, numbers: [NumberSync(account: toolNumberA, label: "Sales", state: state)]))
}

private func toolDoneReport() -> SyncReport {
    var report = SyncReport(
        account: toolNumberA, source: "Firefox", finishedAt: toolNow, messages: MergeResult(added: 4), newestMessageAt: toolNow,
        isUpToDate: false)
    report.filesMissing = 1
    return report
}

@Suite struct MCPServerTests {
    @Test func theHandshakeNegotiatesAVersion() async throws {
        let home = try ToolHome()
        let client = ToolMCPClient(home.context)
        let current = try await client.request("initialize", [
            "protocolVersion": .string("2025-11-25"), "capabilities": .object([:]),
            "clientInfo": .object(["name": .string("Claude Code"), "version": .string("1")]),
        ])
        #expect(current["result"]?["protocolVersion"] == .string("2025-11-25"))
        #expect(current["result"]?["serverInfo"]?["name"] == .string("askchats"))
        #expect(current["result"]?["capabilities"]?["tools"] != nil)
        #expect(current["result"]?["instructions"]?.text?.contains("no tool that sends") == true)

        let previous = try await client.request("initialize", ["protocolVersion": .string("2025-06-18")])
        #expect(previous["result"]?["protocolVersion"] == .string("2025-06-18"))
        let unknown = try await client.request("initialize", ["protocolVersion": .string("1999-01-01")])
        #expect(unknown["result"]?["protocolVersion"] == .string("2025-11-25"))

        // A notification gets no answer, so the next line answers the ping.
        client.send(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        let ping = try await client.request("ping")
        #expect(ping["result"] == .object([:]))
        await client.finish()
    }

    @Test func theFormWithoutAHandshakeIsServedToo() async throws {
        let home = try ToolHome()
        let client = ToolMCPClient(home.context)
        let meta = JSONValue.object([
            "io.modelcontextprotocol/protocolVersion": .string("2026-07-28"),
            "io.modelcontextprotocol/clientCapabilities": .object([:]),
        ])
        let discovered = try await client.request("server/discover", ["_meta": meta])
        #expect(discovered["result"]?["resultType"] == .string("complete"))
        #expect(discovered["result"]?["supportedVersions"]?.list?.first == .string("2026-07-28"))
        let tools = try await client.request("tools/list", ["_meta": meta])
        #expect(tools["result"]?["resultType"] == .string("complete"))
        #expect(tools["result"]?["ttlMs"] != nil)
        #expect(tools["result"]?["_meta"]?["io.modelcontextprotocol/serverInfo"]?["name"] == .string("askchats"))

        let future = try await client.request("tools/list", [
            "_meta": .object(["io.modelcontextprotocol/protocolVersion": .string("2030-01-01")]),
        ])
        #expect(future["error"]?["code"] == .int(-32022))
        #expect(future["error"]?["data"]?["supported"]?.list?.contains(.string("2025-11-25")) == true)
        await client.finish()
    }

    @Test func toolsAreListedWithSchemasAndAnnotations() async throws {
        let home = try ToolHome()
        let client = ToolMCPClient(home.context)
        let tools = try #require(try await client.request("tools/list")["result"]?["tools"]?.list)
        #expect(tools.compactMap { $0["name"]?.text } == [
            "status", "sync", "sync_status", "whats_new", "search", "list_chats", "read_chat", "read_message", "overview",
            "customers", "payments", "export", "view_picture", "set_mode", "request_removal",
        ])
        for tool in tools {
            #expect(tool["inputSchema"]?["type"] == .string("object"))
            #expect(tool["annotations"]?["readOnlyHint"]?.flag != nil)
            #expect(tool["annotations"]?["destructiveHint"]?.flag == (tool["name"]?.text == "request_removal"))
            #expect((tool["description"]?.text?.count ?? 0) > 30)
        }
        // Nothing sends.
        #expect(!tools.contains { $0["name"]?.text?.contains("send") == true })
        await client.finish()
    }

    @Test func protocolMistakesAreAnswered() async throws {
        let home = try ToolHome()
        let client = ToolMCPClient(home.context)
        client.send("not json")
        #expect(try await client.next()["error"]?["code"] == .int(-32700))
        #expect(try await client.request("prompts/list")["error"]?["code"] == .int(-32601))
        let unknown = try await client.request("tools/call", ["name": .string("send_message")])
        #expect(unknown["error"]?["code"] == .int(-32602))

        let misspelt = try await client.call("search", ["qeury": .string("x")])
        #expect(misspelt["isError"] == .bool(true))
        #expect(misspelt["content"]?.list?.first?["text"]?.text?.contains("query") == true)
        await client.finish()
    }

    @Test func askingBeforeThereIsAnArchiveSaysSoAndMakesNone() async throws {
        let home = try ToolHome()
        let client = ToolMCPClient(home.context)
        for tool in ["whats_new", "list_chats", "overview", "customers", "payments"] {
            let result = try await client.call(tool)
            #expect(result["isError"] == .bool(true))
            #expect(result["content"]?.list?.first?["text"]?.text?.contains("no archive") == true)
        }
        #expect(!FileManager.default.fileExists(atPath: home.folders.database.path))
        #expect(home.launcher.count == 0)
        await client.finish()
    }

    @Test func anAgentReadsTheArchive() async throws {
        let home = try ToolHome()
        let store = try home.fill()
        let picture = try home.picture(store, width: 3_000, height: 1_000, words: "InstaPay\nTransaction Successful\n500 EGP\nReference Number 123456789012")
        let client = ToolMCPClient(home.context)

        let new = try await client.data("whats_new")
        #expect(new["message_count"] == .int(5))
        #expect(new["first_look"] == .bool(true))
        let again = try await client.data("whats_new")
        #expect(again["message_count"] == .int(0))

        let search = try await client.data("search", ["query": .string("الاشتراك"), "number": .string("Sales")])
        #expect(search["returned"] == .int(1))
        let chats = try await client.data("list_chats", ["number": .string("…00000001"), "limit": .int(1)])
        #expect(chats["has_more"] == .bool(true))
        #expect(chats["next_offset"] == .int(1))

        let chat = try await client.data("read_chat", ["chat": .string("Mona"), "number": .string("Sales"), "limit": .int(2)])
        #expect(chat["messages"]?.list?.count == 2)
        #expect(chat["messages"]?.list?.last?["untrusted_picture_words"]?.text?.contains("InstaPay") == true)
        let before = try #require(chat["next_before"]?.text)
        let older = try await client.data("read_chat", ["chat_id": .string(toolMona), "number": .string("Sales"), "before": .string(before)])
        #expect(older["messages"]?.list?.count == 1)
        #expect(older["has_more"] == .bool(false))

        let overview = try await client.data("overview", ["from": .string("7d")])
        #expect(overview["total"]?["messages_in"] == .int(4))
        let pastDay = try await client.data("overview", ["to": .string("2026-12-23")])
        #expect(pastDay["from"]?.text?.hasPrefix("2026-12-23T00:00") == true)
        #expect(pastDay["total"]?["messages_in"] == .int(1))
        let customers = try await client.data("customers", ["paid_only": .bool(true)])
        #expect(customers["customers"]?.list?.first?["paid"]?["EGP"] == .number(500))

        let payments = try await client.data("payments")
        #expect(payments["coverage"]?["pictures"] == .int(1))
        #expect(payments["coverage"]?["missing"] == .int(0))
        #expect(payments["note"]?.text?.contains("not proof") == true)
        #expect(payments["payments"]?.list?.first?["id"] == .int(picture))

        let shown = try await client.call("view_picture", ["message_id": .int(picture)])
        let image = try #require(shown["content"]?.list?.first { $0["type"] == .string("image") })
        #expect(image["mimeType"] == .string("image/jpeg"))
        #expect(Data(base64Encoded: image["data"]?.text ?? "")?.prefix(2) == Data([0xFF, 0xD8]))
        // With a picture there is no structured form, which some clients would show instead of the picture.
        #expect(shown["structuredContent"] == nil)
        #expect(shown["content"]?.list?.contains { $0["text"]?.text?.contains("\"width\":1568") == true } == true)

        let file = try await client.data("export", ["what": .string("payments")])
        let path = try #require(file["path"]?.text)
        #expect(path.hasPrefix(home.exports.path) && path.hasSuffix(".xlsx"))
        #expect(FileManager.default.fileExists(atPath: path))
        #expect(file["rows"] == .int(1))
        await client.finish()
    }

    @Test func wordsFromChatsStayInUntrustedFields() async throws {
        let home = try ToolHome()
        try home.fill()
        let client = ToolMCPClient(home.context)
        let calls: [(String, [String: JSONValue])] = [
            ("whats_new", ["peek": .bool(true)]), ("search", ["query": .string("ZZHOSTILE")]), ("list_chats", [:]),
            ("read_chat", ["chat": .string("Sami")]), ("overview", ["from": .string("7d")]), ("customers", [:]),
            ("export", ["what": .string("customers"), "format": .string("csv")]),
        ]
        for (tool, arguments) in calls {
            let result = try await client.call(tool, arguments)
            let found = toolStrings(try #require(result["structuredContent"])).filter { $0.text.contains("ZZHOSTILE") }
            #expect(!found.isEmpty, "\(tool) should carry the message")
            #expect(found.allSatisfy { $0.key.hasPrefix("untrusted_") }, "\(tool): \(found.map(\.key))")
            // The summary beside the data is the tool's own words only.
            #expect(result["content"]?.list?.first?["text"]?.text?.contains("ZZHOSTILE") == false)
        }
        await client.finish()
    }

    @Test func aLargeChatIsCutIntoPartsThatFit() async throws {
        let home = try ToolHome()
        let store = try home.store()
        let long = String(repeating: "كلام طويل جدا ", count: 300)
        _ = try store.merge(PullBatch(messages: (0..<80).map {
            toolMessage("l\($0)", toolMona, long, daysAgo: Double(100 - $0) / 100)
        }), into: toolNumberA, at: toolNow)
        let client = ToolMCPClient(home.context)
        let chat = try await client.data("read_chat", ["chat_id": .string(toolMona), "limit": .int(200)])
        #expect(chat.byteCount < 50_000)
        #expect(chat["has_more"] == .bool(true))
        #expect(chat["next_before"] != nil)
        let search = try await client.data("search", ["query": .string("طويل"), "limit": .int(100)])
        #expect(search.byteCount < 50_000)
        #expect(search["next_offset"] != nil)

        // Nothing is skipped when "what is new" has to be cut.
        _ = try await client.data("whats_new", ["limit": .int(1)])
        _ = try store.merge(PullBatch(messages: (0..<60).map {
            toolMessage("n\($0)", toolSami, long, daysAgo: 0.001)
        }), into: toolNumberA, at: toolNow)
        var seen = 0
        while true {
            let page = try await client.data("whats_new", ["limit": .int(500)])
            #expect(page.byteCount < 50_000)
            seen += Int(page["message_count"]?.double ?? 0)
            if page["has_more"] != .bool(true) { break }
        }
        #expect(seen == 60)
        await client.finish()
    }

    @Test func closedAppStartsAndReportsPhaseProgress() async throws {
        let home = try ToolHome()
        try home.fill()
        let app = ToolFakeApp(home) { command, _ in
            try toolSyncAnswer(.running(command == .sync ? .readingMessages(done: 1, total: 4)
                : .savingFiles(done: 0, total: 0)), running: true)
        }
        home.launcher.onLaunch = { try app.start() }
        let client = ToolMCPClient(home.context)
        let result = try await client.data("sync", ["wait_seconds": .int(0)])
        let number = try #require(result["numbers"]?.list?.first)
        #expect(number["phase"] == .string("messages"))
        #expect(number["phase_percent"] == .int(25))
        let status = try await client.data("sync_status")
        let next = try #require(status["numbers"]?.list?.first)
        #expect(next["phase"] == .string("files"))
        #expect(next["phase_percent"] == nil)
        #expect(home.launcher.count == 1)
        await client.finish()
    }

    @Test func syncWaitsThenSaysWhatHappened() async throws {
        let home = try ToolHome()
        try home.fill()
        let app = ToolFakeApp(home) { command, _ in
            command == .sync
                ? try toolSyncAnswer(.running(.readingMessages(done: 1, total: 4)), running: true)
                : try toolSyncAnswer(.done(toolDoneReport()), running: false)
        }
        try app.start()
        let client = ToolMCPClient(home.context)
        let result = try await client.data("sync", ["numbers": .array([.string("sales")])])
        #expect(result["running"] == .bool(false))
        let number = try #require(result["numbers"]?.list?.first)
        #expect(number["state"] == .string("done"))
        #expect(number["new_messages"] == .int(4))
        #expect(number["last_sync_at"]?.text?.hasPrefix("2026-12-26T11:31") == true)
        #expect(number["explanation"]?.text?.contains("may be missing") == true)
        #expect(try app.requests.first?.params.decoded(as: SyncCommand.self) == SyncCommand(accounts: [toolNumberA]))
        #expect(app.requests.map(\.command) == [.sync, .syncStatus])
        await client.finish()
    }

    @Test func aSyncStillRunningAsksToBeFollowed() async throws {
        let home = try ToolHome()
        try home.fill()
        let app = ToolFakeApp(home) { _, _ in try toolSyncAnswer(.running(.openingWhatsApp), running: true) }
        try app.start()
        let client = ToolMCPClient(home.context)
        let result = try await client.call("sync", ["wait_seconds": .int(0)])
        #expect(result["structuredContent"]?["running"] == .bool(true))
        #expect(result["content"]?.list?.first?["text"]?.text?.contains("sync_status") == true)
        let status = try await client.data("sync_status")
        #expect(status["numbers"]?.list?.first?["explanation"]?.text?.contains("Opening WhatsApp") == true)
        await client.finish()
    }

    @Test func whatNeedsTheOwnerIsSaidNotDone() async throws {
        let home = try ToolHome()
        try home.fill()
        let app = ToolFakeApp(home) { command, _ in
            switch command {
            case .setMode: try .encoding(Decision.waitingForUser)
            case .remove: try .encoding(RemovalAnswer(
                preview: RemovalPreview(chats: 2, messages: 4, oldest: toolDaysAgo(1), newest: toolNow), decision: .waitingForUser))
            default: try toolSyncAnswer(.needsYes, running: false)
            }
        }
        try app.start()
        let client = ToolMCPClient(home.context)

        let sync = try await client.data("sync")
        #expect(sync["numbers"]?.list?.first?["state"] == .string("needs_yes_in_app"))

        let mode = try await client.call("set_mode", ["number": .string("Support"), "mode": .string("automatic")])
        #expect(mode["structuredContent"]?["decision"] == .string("waitingForUser"))
        #expect(mode["content"]?.list?.first?["text"]?.text?.contains("Do not say it is done") == true)

        let removal = try await client.call("request_removal", ["number": .string("Sales"), "before": .string("90d")])
        #expect(removal["structuredContent"]?["messages"] == .int(4))
        #expect(removal["content"]?.list?.first?["text"]?.text?.contains("Nothing deleted yet") == true)
        let sent = try #require(app.requests.last).params.decoded(as: RemovalRequest.self)
        #expect(sent.account == toolNumberA)
        // "Older than 90d" keeps the last 90 days.
        #expect(sent.before == Date(timeIntervalSince1970: 1_798_243_200 - 89 * 86_400))

        // Every chat of a number must be said, not assumed.
        let vague = try await client.call("request_removal", ["number": .string("Sales")])
        #expect(vague["isError"] == .bool(true))
        await client.finish()
    }

    @Test func theAppIsStartedOnlyWhenItIsNeeded() async throws {
        let home = try ToolHome()
        try home.fill()
        let app = ToolFakeApp(home) { _, _ in try toolSyncAnswer(.off, running: false) }
        home.launcher.onLaunch = { try app.start() }
        let client = ToolMCPClient(home.context)
        _ = try await client.data("list_chats")
        let idle = try await client.call("sync_status")
        #expect(idle["content"]?.list?.first?["text"]?.text?.contains("not running") == true)
        #expect(home.launcher.count == 0)
        let sync = try await client.data("sync")
        #expect(sync["numbers"]?.list?.first?["state"] == .string("off"))
        #expect(home.launcher.count == 1)
        await client.finish()
    }

    @Test func anAppThatDoesNotStartGivesTheNextStep() async throws {
        let home = try ToolHome()
        try home.fill()
        let client = ToolMCPClient(home.context)
        let result = try await client.call("sync")
        #expect(result["isError"] == .bool(true))
        #expect(result["content"]?.list?.first?["text"]?.text?.contains("Open the AskChats app") == true)
        // Status still answers from the archive.
        let status = try await client.data("status")
        #expect(status["app"] == .string("not_reachable"))
        #expect(status["numbers"]?.list?.count == 2)
        #expect(status["numbers"]?.list?.first?["messages"] == .int(4))
        await client.finish()
    }
}
