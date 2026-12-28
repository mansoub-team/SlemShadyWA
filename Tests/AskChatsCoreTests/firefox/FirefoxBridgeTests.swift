import Foundation
import Testing
@testable import AskChatsCore

private let me = "201000000001", other = "201000000002", third = "201000000004", friend = "201000000003@c.us"
private let support = "Library/Application Support"

private func row(_ stanza: String) -> [String: Any] {
    ["id": "false_\(friend)_\(stanza)", "t": 1_700_000_000,
     "model": ["type": "chat", "t": 1_700_000_000, "body": "text \(stanza)", "from": friend]]
}

private func reader(_ bridge: FirefoxBridge, expected: String? = me, running: Bool = true) -> WebTabReader {
    WebTabReader(firefox: bridge, expected: expected.flatMap(AccountID.init(rawValue:)), isRunning: { _ in running })
}

private func source(account number: String) -> DetectedSource {
    DetectedSource(id: "x", kind: .firefox, appName: "Firefox", bundleID: "org.mozilla.firefox",
                   account: account(number), readiness: .ready)
}

private actor Calls {
    private(set) var all: [String] = []
    func add(_ call: String) { all.append(call) }
}

@Suite struct FirefoxBridgeTests {
    @Test func matchesPagesByNumberAcrossProfilesAndTabs() async throws {
        let bridge = FirefoxBridge()
        let work = try await FakeFirefoxProfile(tabs: [1: other, 2: nil], messages: [other: [row("B")]])
        let home = try await FakeFirefoxProfile(tabs: [1: me, 7: third], messages: [me: [row("A")], third: [row("C")]])
        let first = try await work.connect(to: bridge), second = try await home.connect(to: bridge)
        #expect(await bridge.tabs().compactMap(\.number).map(\.rawValue).sorted() == [me, other, third])

        for (number, stanza) in [(me, "A"), (other, "B"), (third, "C")] {
            let sink = RecordingSink()
            let reader = reader(bridge, expected: number)
            #expect(try await reader.currentAccount() == account(number))
            try await reader.pull(options: PullOptions(recheckSince: .distantPast), into: sink)
            #expect(await sink.messages.map(\.key.stanzaID) == [stanza])
        }
        let page = try await bridge.page(for: try #require(account(third)))
        #expect(try await page.number() == account(third))
        await #expect(throws: SourceError.notReady(.needsWhatsAppTab)) {
            try await bridge.page(for: try #require(account("201000000009")))
        }
        await #expect(throws: SourceError.notReady(.needsWhatsAppTab)) {
            try await reader(bridge, expected: "201000000009").currentAccount()
        }

        await second.close()
        #expect(await firefoxEventually { await bridge.tabs().compactMap(\.number).map(\.rawValue) == [other] })
        await first.close()
        #expect(await firefoxEventually { await !bridge.isConnected })
    }

    @Test func saysWhatIsMissing() async throws {
        let bridge = FirefoxBridge()
        await #expect(throws: SourceError.notReady(.needsAppOpen)) {
            try await reader(bridge, running: false).currentAccount()
        }
        let extensionNeeded = SourceError.notReady(.needsSetting(FirefoxSetup.extensionSteps))
        await #expect(throws: extensionNeeded) { try await reader(bridge).currentAccount() }
        await #expect(throws: extensionNeeded) { try await bridge.page(for: try #require(account(me))) }
        let empty = try await FakeFirefoxProfile(tabs: [:])
        let connection = try await empty.connect(to: bridge)
        await #expect(throws: SourceError.notReady(.needsWhatsAppTab)) { try await reader(bridge).currentAccount() }
        await connection.close()
    }

    @Test func aTabThatClosesIsLookedForAgain() async throws {
        let bridge = FirefoxBridge()
        let profile = try await FakeFirefoxProfile(tabs: [1: me])
        let first = try await profile.connect(to: bridge)
        let reader = reader(bridge)
        #expect(try await reader.syncState().isConnected)
        await first.close()
        #expect(await firefoxEventually { await !bridge.isConnected })
        await #expect(throws: SourceError.self) { try await reader.syncState() }
        let again = try await profile.connect(to: bridge)
        #expect(try await reader.syncState().isConnected)
        await again.close()
    }

    @Test func turnsTheExtensionsErrorsIntoWhatToDo() async throws {
        let bridge = FirefoxBridge()
        let profile = try await FakeFirefoxProfile(tabs: [1: me])
        let connection = try await profile.connect(to: bridge)
        let tab = try #require(await bridge.tabs().first)
        let number = try #require(account(me))
        let gone = FirefoxTab(number: number, container: nil, tab: 99, connection: tab.connection)
        let page = try #require(await bridge.page(of: gone, account: number))
        await #expect(throws: SourceError.notReady(.needsWhatsAppTab)) { try await page.call(.state) }
        await connection.close()
    }

    @Test func aStoppedDownloadIsAlsoStoppedInThePage() async throws {
        let (app, helper) = try firefoxSocketPair()
        let asked = Calls()
        let extensionSide = LinkConnection(helper) { _, params in
            await asked.add((params["operation"]?.text ?? "") + " \(params["arguments"]?["messageIDs"]?.list?.count ?? -1)")
            try await Task.sleep(for: .seconds(60))
            return .null
        }
        let appSide = LinkConnection(app)
        extensionSide.start()
        appSide.start()
        let page = FirefoxPage(
            connection: appSide, tab: 1, account: try #require(account(me)), timeout: .seconds(30), listTimeout: .seconds(1))
        for (operation, name) in [(PageOperation.state, "state -1"), (.files(messageIDs: ["a", "b"]), "files 2")] {
            let call = Task { try await page.call(operation) }
            #expect(await firefoxEventually { await asked.all.last == name })
            call.cancel()
            await #expect(throws: CancellationError.self) { try await call.value }
        }
        #expect(await firefoxEventually { await asked.all.count == 3 })
        #expect(await asked.all == ["state -1", "files 2", "files 0"], "Only a download has something to stop.")
        await appSide.close()
        await extensionSide.close()
    }

    @Test func aFirefoxCallerMayOnlySayHello() async throws {
        let bridge = FirefoxBridge()
        let (app, caller) = try firefoxSocketPair()
        bridge.accept(app) { method, _ in .string("handled \(method)") }
        let connection = LinkConnection(caller)
        connection.start()
        #expect(try await connection.request("sync") == .string("handled sync"))
        #expect(await !bridge.isConnected)
        _ = try await connection.request("hello", .object(["role": .string("firefox")]))
        #expect(await bridge.isConnected)
        await #expect(throws: LinkError.refused("The browser extension cannot ask for anything.")) {
            try await connection.request("sync")
        }
        await connection.close()
        #expect(await firefoxEventually { await !bridge.isConnected })
    }

    @Test func theFactoryReadsFirefoxSources() throws {
        #expect(try SourceReaderFactory.reader(for: source(account: me), firefox: FirefoxBridge()) is WebTabReader)
        #expect(try SourceReaderFactory.reader(for: source(account: me)) is WebTabReader)
    }
}

@Suite struct FirefoxDiscoveryTests {
    private func scan(
        _ home: TempFolder, _ bridge: FirefoxBridge, running: Set<String> = ["org.mozilla.firefox"]
    ) async -> [DetectedSource] {
        await EmbeddedWhatsAppScanner(environment: environment(home, running: running), firefox: bridge).scan()
    }

    private func profile(_ home: TempFolder, _ name: String) throws {
        try home.folder("\(support)/Firefox/Profiles/\(name)/storage/default/https+++web.whatsapp.com")
    }

    @Test func asksForFirefoxThenTheExtensionThenTheTab() async throws {
        let home = try TempFolder()
        try profile(home, "a.work")
        let bridge = FirefoxBridge()
        #expect(await scan(home, bridge, running: []).map(\.readiness) == [.needsAppOpen])
        #expect(await scan(home, bridge).map(\.readiness) == [.needsSetting(FirefoxSetup.extensionSteps)])
        #expect(await scan(home, bridge, running: ["org.mozilla.nightly"]).map(\.readiness)
            == [.needsSetting(FirefoxSetup.extensionSteps)])
        let empty = try await FakeFirefoxProfile(tabs: [:])
        let connection = try await empty.connect(to: bridge)
        #expect(await scan(home, bridge).map(\.readiness) == [.needsWhatsAppTab])
        await connection.close()
    }

    @Test func listsTheNumbersTheExtensionSeesOpen() async throws {
        let home = try TempFolder()
        try profile(home, "a.work")
        let bridge = FirefoxBridge()
        let fake = try await FakeFirefoxProfile(tabs: [1: me, 2: me, 3: other])
        let connection = try await fake.connect(to: bridge)
        let found = await scan(home, bridge)
        // The profile on disk has no readable number, so it gives way to the two the extension names.
        #expect(found.map(\.id) == ["org.mozilla.firefox/\(me)", "org.mozilla.firefox/\(other)"])
        #expect(found.map(\.account) == [account(me), account(other)])
        #expect(found.allSatisfy { $0.readiness == .ready && $0.kind == .firefox })
        await connection.close()
    }
}

@Suite struct FirefoxSetupTests {
    private func setup(_ home: TempFolder) throws -> FirefoxSetup {
        let tool = try home.file("AskChats.app/Contents/Helpers/askchats", Data("x".utf8))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        return FirefoxSetup(tool: tool, home: home.url)
    }

    @Test func writesAndRemovesTheHostFile() async throws {
        let home = try TempFolder()
        let setup = try setup(home)
        #expect(!setup.isInstalled)
        try setup.remove()
        try setup.install()
        try setup.install()
        #expect(setup.isInstalled)
        #expect(setup.manifest.path.hasSuffix(
            "Library/Application Support/Mozilla/NativeMessagingHosts/com.elbedwehy.askchats.json"))
        let written = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: setup.manifest)) as? [String: Any])
        #expect(written["name"] as? String == "com.elbedwehy.askchats")
        #expect(written["type"] as? String == "stdio")
        #expect(written["path"] as? String == setup.tool.path)
        #expect(written["allowed_extensions"] as? [String] == ["askchats@elbedwehy.com"])
        #expect(await setup.status(FirefoxBridge()) == FirefoxSetup.Status(isInstalled: true, isConnected: false))
        #expect(!FirefoxSetup(tool: home.url.appendingPathComponent("moved"), home: home.url).isInstalled)
        try setup.remove()
        #expect(!FileManager.default.fileExists(atPath: setup.manifest.path))
    }

    @Test func refusesAMissingHelperAndLeavesOtherFilesAlone() throws {
        let home = try TempFolder()
        let missing = FirefoxSetup(tool: home.url.appendingPathComponent("nothing"), home: home.url)
        #expect(throws: FirefoxSetupError.toolMissing) { try missing.install() }
        try home.file(
            "Library/Application Support/Mozilla/NativeMessagingHosts/com.elbedwehy.askchats.json", Data("{}".utf8))
        try missing.remove()
        #expect(FileManager.default.fileExists(atPath: missing.manifest.path))
    }
}

@Suite struct FirefoxRelayTests {
    private let manifest = "/x/NativeMessagingHosts/com.elbedwehy.askchats.json"

    @Test func knowsWhenFirefoxStartedTheCommand() {
        #expect(FirefoxRelay.start(arguments: [manifest, "askchats@elbedwehy.com"]) == .firefox)
        #expect(FirefoxRelay.start(arguments: ["firefox-host"]) == .firefox)
        #expect(FirefoxRelay.start(arguments: [manifest, "other@example.com"]) == .refused)
        #expect(FirefoxRelay.start(arguments: [manifest]) == .refused)
        #expect(FirefoxRelay.start(arguments: []) == .other)
        #expect(FirefoxRelay.start(arguments: ["mcp"]) == .other)
    }

    private func body(_ message: LinkMessage) throws -> Data { try JSONEncoder().encode(message) }

    private func read(_ channel: LinkChannel) throws -> LinkMessage {
        try JSONDecoder().decode(LinkMessage.self, from: try #require(try channel.receive()))
    }

    @Test(.timeLimit(.minutes(1))) func passesAnswersAndRequestsAndNothingElse() async throws {
        let (firefox, hostToFirefox) = try firefoxSocketPair()
        let (app, hostToApp) = try firefoxSocketPair()
        let ended = Task.detached { FirefoxRelay.run(browser: hostToFirefox, app: hostToApp) }

        let hello = try read(app)
        #expect(hello == LinkMessage(id: 0, method: "hello", params: .object(["role": .string("firefox")])))
        try app.send(body(LinkMessage(id: 0, result: .object([:]))))
        try app.send(body(LinkMessage(id: 1, method: "pages")))
        // The answer to hello stays with the helper, so the request is the first thing Firefox sees.
        #expect(try read(firefox) == LinkMessage(id: 1, method: "pages"))

        try firefox.send(body(LinkMessage(id: 5, method: "delete")))
        try firefox.send(body(LinkMessage(id: 1, result: .string("ok"))))
        #expect(try read(app) == LinkMessage(id: 1, result: .string("ok")))

        let large = JSONValue.string(String(repeating: "x", count: FirefoxRelay.browserLimit))
        try app.send(body(LinkMessage(id: 2, method: "call", params: large)))
        #expect(try read(app) == LinkMessage(id: 2, error: "The request is too large for Firefox."))

        app.shutDown()
        await ended.value
        firefox.closeDescriptors()
    }
}
