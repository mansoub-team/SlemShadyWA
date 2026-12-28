import Foundation

/// One tab of a connected Firefox. The extension runs the operation; only its name and arguments are sent.
struct FirefoxPage: WhatsAppPage {
    let connection: LinkConnection
    let tab: Int
    let account: AccountID
    let timeout: Duration
    let listTimeout: Duration

    func number() async throws -> AccountID? {
        let tabs = try await translating {
            try await FirefoxBridge.tabs(of: connection, id: 0, timeout: listTimeout)
        }
        guard let found = tabs.first(where: { $0.tab == tab }) else { throw SourceError.notReady(.needsWhatsAppTab) }
        return found.number
    }

    func call(_ operation: PageOperation) async throws -> JSONObject {
        let result: JSONValue
        do {
            result = try await translating {
                try await connection.request("call", parameters(of: operation), timeout: timeout)
            }
        } catch {
            if operation.downloads { stopDownloads() }
            throw error
        }
        guard let reply = result["reply"]?.text else {
            throw SourceError.unexpectedData("the page's answer was not readable")
        }
        return try PageAnswer.object(from: reply, account: account)
    }

    private func parameters(of operation: PageOperation) -> JSONValue {
        .object([
            "tab": .number(Double(tab)), "account": .string(account.rawValue),
            "operation": .string(operation.name), "arguments": operation.arguments,
        ])
    }

    /// An empty list takes over from the run nobody waits for any more, so the page fetches no further file.
    /// In a task of its own, because the one that ends here may have been cancelled.
    private func stopDownloads() {
        Task { _ = try? await connection.request("call", parameters(of: .files(messageIDs: [])), timeout: listTimeout) }
    }

    /// The extension's word for a tab that is gone.
    static let noTab = "no-tab"

    private func translating<T>(_ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch LinkError.refused(Self.noTab) {
            throw SourceError.notReady(.needsWhatsAppTab)
        } catch LinkError.refused(let reason) {
            throw SourceError.scriptFailed(Redaction.scrub(reason))
        } catch LinkError.timedOut {
            throw SourceError.scriptFailed("WhatsApp did not answer in time")
        } catch is LinkError {
            throw SourceError.scriptFailed("the AskChats extension disconnected. Keep Firefox open and try again.")
        }
    }
}

/// The WhatsApp tabs of every connected Firefox profile.
struct FirefoxPageFinder: PageFinder {
    let bridge: FirefoxBridge
    let isRunning: @Sendable (String) -> Bool

    func find() async throws -> PageSearch {
        guard await bridge.isConnected else {
            guard FirefoxApp.isRunning(isRunning) else { throw SourceError.notReady(.needsAppOpen) }
            throw SourceError.notReady(
                bridge.hasConnectedBefore ? .needsConnection : .needsSetting(FirefoxSetup.extensionSteps))
        }
        let tabs = await bridge.tabs()
        guard !tabs.isEmpty else { throw SourceError.notReady(.needsWhatsAppTab) }
        var search = PageSearch(pages: [])
        for tab in tabs {
            guard let account = tab.number, let page = await bridge.page(of: tab, account: account) else { continue }
            search.pages.append(FoundPage(page: page, account: account))
        }
        return search
    }
}

/// The editions of Firefox that the extension works in.
enum FirefoxApp {
    static let bundleIDs = ["org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly"]

    static func isRunning(_ check: (String) -> Bool) -> Bool { bundleIDs.contains(where: check) }
}
