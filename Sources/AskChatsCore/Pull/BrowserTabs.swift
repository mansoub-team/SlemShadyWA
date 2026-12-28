import Foundation

/// The few things AskChats asks of a browser's tabs.
struct BrowserTabs {
    let browser: BrowserApp
    let runner: any AppleScriptRunner

    /// IDs of the tabs showing WhatsApp Web.
    func whatsAppTabIDs() async throws -> [String] {
        let reply = try await run(BrowserScripts.listTabs(browser), BrowserScripts.listHandler, [])
        return reply.split(whereSeparator: \.isNewline).map(String.init)
    }

    /// Runs JavaScript beside the page (Chromium) or in it (Safari) and returns its text result.
    func evaluate(_ code: String, inTab tab: String) async throws -> String {
        let reply = try await run(BrowserScripts.evaluate(browser), BrowserScripts.evaluateHandler, [tab, code])
        return Self.unquoted(reply)
    }

    /// Runs `code` in the page's own world, where WhatsApp's modules are, then waits for what `read` returns.
    /// `nil` when there is no answer yet; ask again without `code` to go on waiting.
    func ask(_ code: String?, thenRead read: String, tab: String) async throws -> String? {
        let start = switch (browser.engine, code) {
        case (_, nil): ""
        // Safari's script needs a result to return, and errors such as a missing setting must surface.
        case (.safari, let code?): code + ";'sent'"
        case (.chromium, let code?): "javascript:" + Self.percentEncoded(code)
        }
        let reply = try await run(BrowserScripts.ask(browser), BrowserScripts.askHandler, [tab, start, read])
        return reply == BrowserScripts.noAnswer ? nil : Self.unquoted(reply)
    }

    /// The number signed in to the tab, or `nil` when it cannot be read.
    func number(inTab tab: String) async throws -> AccountID? {
        AccountID(rawValue: try await evaluate(PageScript.numberProbe, inTab: tab))
    }

    private func run(_ source: String, _ handler: String, _ arguments: [String]) async throws -> String {
        let reply: String
        do {
            reply = try await runner.run(source, handler: handler, arguments: arguments)
        } catch let error as AppleScriptError {
            throw SourceError.scripting(error, browser: browser)
        }
        if reply == BrowserScripts.notRunning { throw SourceError.notReady(.needsAppOpen) }
        if reply == BrowserScripts.noTab { throw SourceError.notReady(.needsWhatsAppTab) }
        return reply
    }

    static func percentEncoded(_ code: String) -> String {
        let unreserved = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")
        return code.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    /// Some browsers (Arc) hand results back as JSON strings.
    private static func unquoted(_ reply: String) -> String {
        guard reply.hasPrefix("\""),
              let value = try? JSONSerialization.jsonObject(with: Data(reply.utf8), options: .fragmentsAllowed),
              let text = value as? String else { return reply }
        return text
    }
}
