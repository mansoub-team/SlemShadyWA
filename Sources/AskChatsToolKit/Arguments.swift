import AskChatsCore
import Foundation

/// What a command or a tool call was given, by name. The command line turns its options into the same names.
public struct Arguments: Sendable {
    var values: [String: JSONValue]

    public init(_ values: [String: JSONValue] = [:]) { self.values = values.filter { $0.value != .null } }

    func string(_ key: String) throws -> String? {
        switch values[key] {
        case nil: return nil
        case .string(let text): return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
        // A number is often sent bare.
        case .number(let number) where Int64(exactly: number) != nil: return String(Int64(number))
        default: throw ToolError.usage("\(key) must be text.")
        }
    }

    func required(_ key: String) throws -> String {
        guard let value = try string(key) else { throw ToolError.usage("\(key) is needed.") }
        return value
    }

    func flag(_ key: String) throws -> Bool {
        switch values[key] {
        case nil: false
        case .bool(let flag): flag
        default: throw ToolError.usage("\(key) must be true or false.")
        }
    }

    func integer(_ key: String) throws -> Int64? {
        switch values[key] {
        case nil: return nil
        case .number(let number): if let whole = Int64(exactly: number) { return whole }
        case .string(let text): if let whole = Int64(text) { return whole }
        default: break
        }
        throw ToolError.usage("\(key) must be a whole number.")
    }

    /// Asking for more than the most gives the most, and the answer says that there is more.
    func count(_ key: String, default fallback: Int, in range: ClosedRange<Int>) throws -> Int {
        guard let value = try integer(key) else { return fallback }
        guard value >= range.lowerBound else { throw ToolError.usage("\(key) must be at least \(range.lowerBound).") }
        return Int(clamping: min(value, Int64(range.upperBound)))
    }

    var offset: Int { get throws { try count("offset", default: 0, in: 0...1_000_000) } }

    /// A list, or one text.
    func strings(_ key: String) throws -> [String] {
        guard case .array(let list) = values[key] else { return try string(key).map { [$0] } ?? [] }
        return try list.compactMap { try Arguments([key: $0]).string(key) }
    }
}
