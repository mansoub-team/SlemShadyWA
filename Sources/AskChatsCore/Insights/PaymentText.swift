import Foundation

/// Text prepared for reading payments: one spelling for digits, separators and Arabic letters.
struct PaymentText {
    struct Line {
        /// As written, with plain digits and no invisible marks; used for names and references.
        var raw: String
        /// Also folded and lowercased; every pattern is written for this form.
        var folded: String

        /// The part of `raw` at a place found in `folded`. Folding keeps one character for one.
        func original(_ range: Range<String.Index>) -> String {
            guard raw.count == folded.count else { return String(folded[range]) }
            let start = folded.distance(from: folded.startIndex, to: range.lowerBound)
            let length = folded.distance(from: range.lowerBound, to: range.upperBound)
            return String(raw.dropFirst(start).prefix(length))
        }
    }

    let lines: [Line]
    /// All folded lines, for wording that may be anywhere.
    let folded: String

    /// Long pasted texts are cut; a payment is never that far down.
    private static let maximumLength = 4_000

    init(_ text: String) {
        lines = text.prefix(Self.maximumLength).split(whereSeparator: \.isNewline).compactMap { part in
            let raw = Self.plain(String(part))
            return raw.isEmpty ? nil : Line(raw: raw, folded: SearchText.normalize(raw))
        }
        folded = lines.map(\.folded).joined(separator: "\n")
    }

    private static func plain(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        var lastWasSpace = true
        for scalar in text.precomposedStringWithCompatibilityMapping.unicodeScalars {
            var scalar = scalar
            switch scalar.value {
            case 0x0660...0x0669: scalar = Unicode.Scalar(scalar.value - 0x0660 + 0x30)!
            case 0x06F0...0x06F9: scalar = Unicode.Scalar(scalar.value - 0x06F0 + 0x30)!
            case 0x066B: scalar = "."
            case 0x060C, 0x066C: scalar = ","
            case 0x0610...0x061A, 0x061C, 0x0640, 0x064B...0x065F, 0x0670, 0x200B...0x200F,
                 0x202A...0x202E, 0x2066...0x2069, 0xFEFF:
                continue
            default: break
            }
            let isSpace = scalar.properties.isWhitespace
            if isSpace, lastWasSpace { continue }
            scalars.append(isSpace ? " " : scalar)
            lastWasSpace = isSpace
        }
        return String(scalars).trimmingCharacters(in: .whitespaces)
    }
}

/// A compiled pattern. Payment texts are matched thousands of times, so patterns are built once.
struct Pattern: @unchecked Sendable {
    // NSRegularExpression is immutable and documented as safe to use from several threads.
    private let expression: NSRegularExpression

    init(_ pattern: String) {
        // Patterns are literals in this module; a bad one fails the first test that touches it.
        expression = try! NSRegularExpression(pattern: pattern)
    }

    func matches(_ text: String) -> Bool {
        expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    func first(in text: String) -> Match? {
        expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)).map { Match(result: $0, text: text) }
    }

    func all(in text: String) -> [Match] {
        expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { Match(result: $0, text: text) }
    }

    func removing(from text: String) -> String {
        expression.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
    }

    struct Match {
        let result: NSTextCheckingResult
        let text: String
        var range: Range<String.Index> { Range(result.range, in: text)! }

        func range(_ group: Int) -> Range<String.Index>? { Range(result.range(at: group), in: text) }
        subscript(group: Int) -> String? { range(group).map { String(text[$0]) } }
    }
}
