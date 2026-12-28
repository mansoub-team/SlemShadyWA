/// One WhatsApp Web page signed in to one number, however the browser is reached.
public protocol WhatsAppPage: Sendable {
    /// The number signed in right now, or `nil` when it cannot be read.
    func number() async throws -> AccountID?
    /// Runs one operation of `PageScript`. The page refuses if another number has signed in meanwhile.
    func call(_ operation: PageOperation) async throws -> JSONObject
}

/// The databases whose rows may be listed. No other one can be named.
public enum PageStore: String, Sendable, CaseIterable {
    case contact, chat
    case groupMetadata = "group-metadata"
}

/// Everything that can be asked of the page: a name and JSON arguments, never code.
public enum PageOperation: Sendable, Equatable {
    case preflight
    case records(PageStore, after: String?, count: Int)
    case messageIDs(after: String?, count: Int)
    case messages(ids: [String])
    case reactions
    case votes
    case state
    case files(messageIDs: [String])

    public var name: String {
        switch self {
        case .preflight: "preflight"
        case .records: "records"
        case .messageIDs: "messageIDs"
        case .messages: "messages"
        case .reactions: "reactions"
        case .votes: "votes"
        case .state: "state"
        case .files: "files"
        }
    }

    public var arguments: JSONValue {
        switch self {
        case .preflight, .reactions, .votes, .state:
            .object([:])
        case .records(let store, let after, let count):
            .object(["store": .string(store.rawValue), "after": Self.cursor(after), "count": .number(Double(count))])
        case .messageIDs(let after, let count):
            .object(["after": Self.cursor(after), "count": .number(Double(count))])
        case .messages(let ids):
            .object(["ids": .array(ids.map(JSONValue.string))])
        case .files(let messageIDs):
            .object(["messageIDs": .array(messageIDs.map(JSONValue.string))])
        }
    }

    /// The only operation that makes WhatsApp use the network.
    var downloads: Bool {
        if case .files = self { true } else { false }
    }

    private static func cursor(_ key: String?) -> JSONValue { key.map(JSONValue.string) ?? .null }
}
