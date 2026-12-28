import Foundation
import JavaScriptCore
@testable import AskChatsCore

/// A browser with WhatsApp tabs, driven through the same calls the real scripts receive.
actor FakeBrowser: AppleScriptRunner {
    private var pages: [(id: String, context: JSContext)] = []
    private(set) var calls: [String] = []
    private(set) var replies: [String] = []
    enum Start: Hashable { case address, code }
    /// How each question was put into the page.
    private(set) var starts: [Start] = []
    private var failure: AppleScriptError?
    private var swallowNavigation = false

    /// Adds a tab signed in as `number`, holding the given stores.
    func addTab(_ id: String, number: String, messages: sending [[String: Any]] = [], contacts: sending [[String: Any]] = [],
                chats: sending [[String: Any]] = [], groups: sending [[String: Any]] = [],
                reactions: sending [[String: Any]] = [], votes: sending [[String: Any]]? = []) throws {
        try addTab(id, script: FakeWhatsAppPage.script(
            number: number, messages: messages, contacts: contacts, chats: chats, groups: groups, reactions: reactions,
            votes: votes))
    }

    /// Adds a tab showing the page `script` sets up.
    func addTab(_ id: String, script: String) throws {
        guard let context = JSContext() else { throw AppleScriptError(number: 0, message: "no JavaScript") }
        let base64: @convention(block) (String) -> String = { binary in
            Data(binary.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) }).base64EncodedString()
        }
        context.setObject(base64, forKeyedSubscript: "btoa" as NSString)
        context.evaluateScript(script)
        pages.append((id, context))
    }

    @discardableResult
    func evaluate(_ code: String, inTab id: String) -> String {
        guard let context = pages.first(where: { $0.id == id })?.context else { return "ASKC_NO_TAB" }
        context.exception = nil
        let value = context.evaluateScript(code)
        if let exception = context.exception { return "EXCEPTION \(exception)" }
        return value?.isString == true ? value?.toString() ?? "" : ""
    }

    func fail(with error: AppleScriptError) { failure = error }
    func ignoreNavigation() { swallowNavigation = true }

    func run(_ source: String, handler: String, arguments: [String]) async throws -> String {
        calls.append(handler)
        if let failure { throw failure }
        switch handler {
        case "askclisttabs": return pages.map { "\($0.id)\n" }.joined()
        case "askcevaluate":
            let reply = evaluate(arguments[1], inTab: arguments[0])
            replies.append(reply)
            return reply
        case "askcask":
            let start = arguments[1]
            if !start.isEmpty {
                // Chrome gets a `javascript:` address, Safari the code itself.
                let isAddress = start.hasPrefix("javascript:")
                guard let code = isAddress ? String(start.dropFirst(11)).removingPercentEncoding : start else {
                    return "ASKC_NO_TAB"
                }
                starts.append(isAddress ? .address : .code)
                if !swallowNavigation { _ = evaluate(code, inTab: arguments[0]) }
            }
            let reply = evaluate(arguments[2], inTab: arguments[0])
            replies.append(reply)
            return reply.isEmpty ? "ASKC_NO_ANSWER" : reply
        default: return "ASKC_NO_TAB"
        }
    }
}
