import AskChatsCore
import Foundation

/// The answer to one command or tool call, in a form for programs and one for people.
public struct Reply: Sendable {
    public enum Outcome: Sendable { case ok, waitingForUser, ambiguous, syncFailed }

    /// What `--json` prints and agents receive.
    var data: Fields
    /// One or two sentences without anything written by other people.
    var summary: String
    /// The details for a terminal, below the summary.
    var lines: [String] = []
    var outcome: Outcome = .ok
    /// A JPEG, for agents that can look at pictures.
    var picture: Data?

    var exitCode: Int32 {
        switch outcome {
        case .ok: 0
        case .ambiguous: ToolError.Code.ambiguous.rawValue
        case .waitingForUser: 6
        case .syncFailed: 7
        }
    }
}

/// Text on its way to a terminal.
enum Terminal {
    /// Without the characters that could move the cursor, clear the screen or reorder a line.
    static func clean(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { scalar in
            if scalar == "\n" || scalar == "\t" { return true }
            if scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value) { return false }
            return !(0x202A...0x202E).contains(scalar.value) && !(0x2066...0x2069).contains(scalar.value)
        }))
    }

    /// One line, so that words inside a message cannot pass for another line of the answer.
    static func line(_ text: String, limit: Int = 200) -> String {
        let joined = clean(text).split(whereSeparator: { $0.isNewline }).joined(separator: " ")
        return joined.count > limit ? String(joined.prefix(limit)) + "…" : joined
    }

    /// Every line marked, so that words inside a text cannot pass for part of the answer.
    static func block(_ text: String) -> [String] {
        clean(text).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { "  | \($0)" }
    }

    static func field(_ value: JSONValue?, _ key: String, limit: Int = 200) -> String? {
        switch value?[key] {
        case .string(let text): line(text, limit: limit)
        case .number(let number): Int64(exactly: number).map(String.init) ?? String(number)
        default: nil
        }
    }

    /// `2026-12-26 14:05` from a stamp with seconds and offset.
    static func time(_ value: JSONValue?, _ key: String) -> String? {
        field(value, key).map { String($0.prefix(16)).replacingOccurrences(of: "T", with: " ") }
    }

    static func join(_ parts: [String?], _ separator: String = "  ") -> String {
        parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: separator)
    }
}
