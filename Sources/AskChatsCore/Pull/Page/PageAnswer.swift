import Foundation

/// Turns the text `PageScript` answers with into the operation's result or the error it stands for.
enum PageAnswer {
    static func object(from reply: String, account: AccountID) throws -> JSONObject {
        guard let parsed = try? JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any] else {
            throw SourceError.unexpectedData("the page's answer was not readable")
        }
        let envelope = JSONObject(parsed)
        if let ok = parsed["ok"] as? [String: Any] { return JSONObject(ok) }
        if parsed["ok"] != nil { return JSONObject([:]) }
        let detail = Redaction.scrub(envelope.string("detail") ?? "unknown")
        switch envelope.string("error") {
        case "account":
            guard let found = envelope.string("found").flatMap(AccountID.init(rawValue:)) else {
                throw SourceError.accountUnreadable
            }
            throw SourceError.accountChanged(expected: account, found: found)
        case "missing": throw SourceError.unexpectedData("\(detail) is missing")
        default: throw SourceError.unexpectedData("the page reported \(detail)")
        }
    }
}
