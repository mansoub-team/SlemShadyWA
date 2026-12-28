import AskChatsCore
import Foundation

typealias Fields = [String: JSONValue]

extension JSONValue {
    static func int(_ value: Int) -> JSONValue { .number(Double(value)) }
    static func int(_ value: Int64) -> JSONValue { .number(Double(value)) }

    /// Through the written form, so that 1234.56 stays 1234.56.
    static func amount(_ value: Decimal) -> JSONValue { .number(Double("\(value)") ?? 0) }

    /// An object without the fields that have no value.
    static func record(_ pairs: KeyValuePairs<String, JSONValue?>) -> JSONValue {
        var fields: Fields = [:]
        for (key, value) in pairs { if let value { fields[key] = value } }
        return .object(fields)
    }

    static func text(_ value: String?) -> JSONValue? { value.flatMap { $0.isEmpty ? nil : .string($0) } }

    /// `true`, or left out.
    static func mark(_ value: Bool) -> JSONValue? { value ? .bool(true) : nil }

    /// Words written by other people, cut so that one of them cannot fill the whole answer.
    static func untrusted(_ value: String?, limit: Int = 1_500) -> JSONValue? {
        guard let value, !value.isEmpty else { return nil }
        let scalars = value.unicodeScalars
        guard scalars.count > limit else { return .string(value) }
        return .string(String(String.UnicodeScalarView(scalars.prefix(limit))) + " …[cut]")
    }

    /// The whole length of a text that `untrusted` cuts at `limit`.
    static func cutLength(_ value: String?, limit: Int) -> JSONValue? {
        (value?.unicodeScalars.count).flatMap { $0 > limit ? .int($0) : nil }
    }

    /// Whether anything written by other people is inside.
    var holdsUntrusted: Bool {
        switch self {
        case .object(let fields): fields.contains { $0.key.hasPrefix("untrusted_") || $0.value.holdsUntrusted }
        case .array(let list): list.contains(where: \.holdsUntrusted)
        default: false
        }
    }

    var byteCount: Int { (try? Wire.encoder().encode(self).count) ?? 0 }
}

enum Wire {
    static func encoder(pretty: Bool = false) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted] : [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    static func string(_ value: JSONValue, pretty: Bool = false) -> String {
        (try? encoder(pretty: pretty).encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }
}

/// A slice of a list that fits in one answer.
struct Slice {
    /// About 20,000 tokens for one answer, with room left for what surrounds the list.
    static let budget = 42_000

    var items: [JSONValue]
    var offset: Int
    var hasMore: Bool

    /// `total` is how many there are; `item` is only called for the ones that may be shown.
    static func take(total: Int, offset: Int, limit: Int, budget: Int = budget, item: (Int) throws -> JSONValue) rethrows -> Slice {
        var items: [JSONValue] = []
        var used = 0
        var index = max(offset, 0)
        while index < total, items.count < limit {
            let next = try item(index)
            used += next.byteCount
            if used > budget, !items.isEmpty { break }
            items.append(next)
            index += 1
        }
        return Slice(items: items, offset: offset, hasMore: index < total)
    }

    /// The paging fields every list answer carries. `total` is left out when it is not known.
    func paging(total: Int?) -> Fields {
        var fields: Fields = ["offset": .int(offset), "returned": .int(items.count), "has_more": .bool(hasMore)]
        if let total { fields["total"] = .int(total) }
        if hasMore {
            fields["next_offset"] = .int(offset + items.count)
            fields["more"] = .string("There is more. Ask again with offset \(offset + items.count).")
        }
        return fields
    }
}
