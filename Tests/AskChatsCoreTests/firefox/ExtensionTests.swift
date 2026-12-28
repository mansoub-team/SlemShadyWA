import Darwin
import Foundation
import Testing
@testable import AskChatsCore

private let me = "201000000001", other = "201000000002", friend = "201000000003@c.us"

@discardableResult
private func run(_ program: String, _ arguments: [String]) throws -> (status: Int32, output: String) {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: program)
    process.arguments = arguments
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    return (process.terminationStatus, output)
}

private func repository(_ path: String) -> String { firefoxRepository.appendingPathComponent(path).path }

@Suite struct ExtensionFileTests {
    @Test func theCommittedPageScriptIsTheOneInTheApp() throws {
        let committed = try String(contentsOfFile: repository("Extension/firefox/page.js"), encoding: .utf8)
        #expect(committed == PageScript.extensionFile, "Run scripts/make-extension.sh and commit page.js.")
        let scratch = try TempFolder()
        let made = scratch.url.appendingPathComponent("page.js")
        let result = try run("/bin/bash", [repository("scripts/make-extension.sh"), "--page", made.path])
        #expect(result.status == 0, "\(result.output)")
        #expect(try String(contentsOf: made, encoding: .utf8) == PageScript.extensionFile)
    }

    @Test(.enabled(if: firefoxNode != nil)) func theExtensionPassesItsNodeTests() throws {
        let node = try #require(firefoxNode)
        for file in ["firefox/page.js", "firefox/protocol.js", "firefox/background.js", "tests/harness.js"] {
            #expect(try run(node, ["--check", repository("Extension/\(file)")]).status == 0, "\(file)")
        }
        let result = try run(node, ["--test", repository("Extension/tests/extension.test.js")])
        #expect(result.status == 0, "\(result.output)")
    }

    /// The app and the extension must agree on every operation's name and arguments.
    @Test(.enabled(if: firefoxNode != nil)) func theExtensionAcceptsEveryOperationTheAppSends() throws {
        let operations: [PageOperation] = [
            .preflight, .records(.contact, after: nil, count: 4000), .records(.chat, after: "k", count: 4000),
            .records(.groupMetadata, after: nil, count: 1), .messageIDs(after: nil, count: 4000),
            .messages(ids: ["false_\(friend)_A"]), .reactions, .votes, .state, .files(messageIDs: ["false_\(friend)_A"]),
        ]
        let requests = operations.enumerated().map { index, operation in
            LinkMessage(id: index, method: "call", params: .object([
                "tab": .number(1), "account": .string(me), "operation": .string(operation.name),
                "arguments": operation.arguments,
            ]))
        }
        let scratch = try TempFolder()
        let file = try scratch.file("requests.json", JSONEncoder().encode(requests))
        let program = """
            const vm = require('node:vm'), fs = require('node:fs');
            const context = vm.createContext({});
            vm.runInContext(fs.readFileSync(process.argv[1], 'utf8'), context);
            const protocol = vm.runInContext('askchatsProtocol', context);
            const requests = JSON.parse(fs.readFileSync(process.argv[2], 'utf8'));
            const refused = requests.filter(r => protocol.parse(r).error).map(r => r.params.operation);
            const unsent = protocol.operationNames.filter(n => !requests.some(r => r.params.operation === n));
            console.log(JSON.stringify([refused, unsent]));
            """
        let result = try run(
            try #require(firefoxNode), ["-e", program, repository("Extension/firefox/protocol.js"), file.path])
        #expect(result.output.trimmingCharacters(in: .whitespacesAndNewlines) == "[[],[]]", "\(result.output)")
    }
}

/// The extension's own scripts, run by node, talking through the real relay to the real bridge and reader.
@Suite struct FirefoxEndToEndTests {
    private func row(_ stanza: String) -> [String: Any] {
        ["id": "false_\(friend)_\(stanza)", "t": 1_700_000_000, "model": [
            "type": "document", "t": 1_700_000_000, "from": friend, "caption": "مرحبا \(stanza) 👋",
            "directPath": "size:2000000", "mediaKey": "SECRET-KEY", "size": 2_000_000, "mimetype": "application/pdf",
        ]]
    }

    private func tab(_ id: Int, _ script: String, url: String = "https://web.whatsapp.com/", discarded: Bool = false)
        -> [String: Any] {
        ["id": id, "url": url, "container": "firefox-container-\(id)", "script": script, "discarded": discarded]
    }

    @Test(.enabled(if: firefoxNode != nil), .timeLimit(.minutes(1)))
    func readsThroughTheExtension() async throws {
        signal(SIGPIPE, SIG_IGN)
        let mine = try FakeWhatsAppPage.script(
            number: me, messages: [row("A")], chats: [["id": friend, "t": 1_700_000_000]])
        let theirs = try FakeWhatsAppPage.script(number: other)
        let scratch = try TempFolder()
        let setup = try scratch.json("tabs.json", ["tabs": [
            tab(1, mine), tab(2, theirs), tab(3, theirs, discarded: true), tab(4, theirs, url: "https://example.com/"),
        ]])

        let node = Process(), input = Pipe(), output = Pipe()
        node.executableURL = URL(fileURLWithPath: try #require(firefoxNode))
        node.arguments = [repository("Extension/tests/harness.js"), setup.path]
        node.standardInput = input
        node.standardOutput = output
        try node.run()
        defer { node.terminate() }

        let bridge = FirefoxBridge()
        let (app, helper) = try firefoxSocketPair()
        let link = bridge.accept(app)
        let firefox = LinkChannel(
            input: output.fileHandleForReading.fileDescriptor, output: input.fileHandleForWriting.fileDescriptor)
        let relay = Task.detached { FirefoxRelay.run(browser: firefox, app: helper) }
        #expect(await firefoxEventually { await bridge.isConnected })

        let tabs = await bridge.tabs()
        #expect(tabs.map(\.number) == [account(me), account(other), nil])
        #expect(tabs.map(\.container) == ["firefox-container-1", "firefox-container-2", "firefox-container-3"])

        let reader = WebTabReader(firefox: bridge, expected: account(me))
        #expect(try await reader.currentAccount() == account(me))
        let sink = RecordingSink()
        try await reader.pull(options: PullOptions(recheckSince: .distantPast), into: sink)
        #expect(await sink.messages.map(\.text) == ["مرحبا A 👋"])
        #expect(try await reader.syncState().newestMessageAt == Date(timeIntervalSince1970: 1_700_000_000))
        let request = MediaRequest(
            id: 1, key: MessageKey(chatID: friend, stanzaID: "A"), isFromMe: false, senderID: nil, kind: .document,
            media: MediaInfo(fileName: nil), sentAt: nil)
        let file = try await reader.file(for: request)
        #expect(file == MediaFile(data: Data((0..<2_000_000).map { UInt8($0 % 251) }), fileExtension: "pdf"))

        // What the app's side refuses to send, the extension refuses to run.
        let refused = LinkError.refused("The request was not understood.")
        await #expect(throws: refused) {
            try await link.request("call", .object(["code": .string("alert(1)")]))
        }
        await #expect(throws: refused) { try await link.request("eval") }

        await link.close()
        await relay.value
    }
}
