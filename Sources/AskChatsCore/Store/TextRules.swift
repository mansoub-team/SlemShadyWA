import Foundation

extension String? {
    /// `nil` for a missing or empty string, so "empty never replaces a value" has one meaning.
    var nonEmpty: String? {
        switch self {
        case .some(let value) where !value.isEmpty: value
        default: nil
        }
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

/// Folds Arabic and Latin spelling variants and the three kinds of digits. Used for both the search index and the query.
enum SearchText {
    private static let letters: [Unicode.Scalar: Unicode.Scalar] = [
        "أ": "ا", "إ": "ا", "آ": "ا", "ٱ": "ا", "ى": "ي", "ة": "ه", "ؤ": "و", "ئ": "ي",
    ]

    /// Tashkeel, Quranic marks, tatweel and invisible direction marks.
    private static let dropped: [ClosedRange<UInt32>] = [
        0x0610...0x061A, 0x061C...0x061C, 0x0640...0x0640, 0x064B...0x065F, 0x0670...0x0670,
        0x06D6...0x06DC, 0x06DF...0x06E8, 0x06EA...0x06ED, 0x200E...0x200F, 0x2066...0x2069,
    ]

    /// Arabic-Indic and Persian digits.
    private static func westernDigit(_ scalar: Unicode.Scalar) -> Unicode.Scalar? {
        switch scalar.value {
        case 0x0660...0x0669: Unicode.Scalar(scalar.value - 0x0660 + 0x30)
        case 0x06F0...0x06F9: Unicode.Scalar(scalar.value - 0x06F0 + 0x30)
        default: nil
        }
    }

    static func normalize(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.precomposedStringWithCanonicalMapping.unicodeScalars {
            if dropped.contains(where: { $0.contains(scalar.value) }) { continue }
            scalars.append(letters[scalar] ?? westernDigit(scalar) ?? scalar)
        }
        return String(scalars).lowercased()
    }

    /// What the index holds: the text as written, then the other forms somebody may look for.
    static func indexed(_ text: String) -> String {
        let plain = normalize(text)
        var seen: Set<String> = []
        let forms = (words(plain).flatMap(stems) + groupedNumbers(plain) + emoji(plain)).filter { seen.insert($0).inserted }
        return forms.isEmpty ? plain : plain + "\n" + forms.joined(separator: " ")
    }

    /// An FTS5 expression built only from quoted runs of letters and digits, so user input is never syntax.
    static func matchExpression(for query: String) -> String? {
        let words = words(namingEmoji(joiningNumbers(normalize(query)))).prefix(32)
        return words.isEmpty ? nil : words.enumerated().map { index, word in
            let typed = "\"\(word)\"" + (index == words.count - 1 ? "*" : "")
            // "السعر" also means "سعر" and "بسعر". One letter is only taken off in the index: "كتاب" is not "تاب".
            return withoutArticle(word).map { "(\(typed) OR \"\($0)\")" } ?? typed
        }.joined(separator: " AND ")
    }

    private static func words(_ plain: String) -> [String] {
        let wordCharacters = CharacterSet.alphanumerics
        return plain.unicodeScalars
            .split { !wordCharacters.contains($0) }
            .filter { $0.contains { !$0.properties.isDefaultIgnorableCodePoint && $0.properties.generalCategory != .nonspacingMark } }
            .map { String($0) }
    }
}

// MARK: Arabic words

/// Arabic writes "the", "and", "with", "to" and "like" onto the word. These take them off again.
extension SearchText {
    /// Longest first.
    private static let articles = ["وبال", "فبال", "وكال", "وال", "فال", "بال", "كال", "ولل", "فلل", "لل", "ال"]
    /// What is left must still look like a word.
    private static let shortestStem = 3

    private static func without(_ prefix: String, _ word: String) -> String? {
        guard word.hasPrefix(prefix), word.count >= prefix.count + shortestStem else { return nil }
        return String(word.dropFirst(prefix.count))
    }

    static func withoutArticle(_ word: String) -> String? {
        articles.lazy.compactMap { without($0, word) }.first
    }

    static func stems(_ word: String) -> [String] {
        if let stem = withoutArticle(word) { return [stem] }
        var stems: [String] = []
        for letters in [["و", "ف"], ["ب", "ل", "ك"]] {
            if let stem = letters.lazy.compactMap({ without($0, stems.last ?? word) }).first { stems.append(stem) }
        }
        return stems
    }
}

// MARK: Numbers and emoji

extension SearchText {
    /// 1,500 and 1.500, with the Arabic marks too.
    private static let grouped = Pattern(#"(?<![\d.,])\d{1,3}(?:[.,'’،٬]\d{3})+(?!\d)"#)
    private static let zeroFraction = Pattern(#"(?<=\d)[.,٫]0{1,2}(?![\d.,])"#)

    private static func groupedNumbers(_ plain: String) -> [String] {
        guard plain.contains(where: \.isNumber) else { return [] }
        return grouped.all(in: plain).map { String(plain[$0.range]).filter(\.isNumber) }
    }

    /// "1,500.00" as "1500", which is also how the index knows it.
    private static func joiningNumbers(_ plain: String) -> String {
        guard plain.contains(where: \.isNumber) else { return plain }
        var result = zeroFraction.removing(from: plain)
        for match in grouped.all(in: result).reversed() {
            result.replaceSubrange(match.range, with: String(result[match.range]).filter(\.isNumber))
        }
        return result
    }

    /// The index has no place for symbols, so an emoji is known by its code.
    private static func name(_ scalar: Unicode.Scalar) -> String? {
        let isEmoji = scalar.properties.isEmojiPresentation || (scalar.properties.isEmoji && scalar.value > 0x2000)
        guard isEmoji, !scalar.properties.isEmojiModifier else { return nil }
        return "emoji" + String(scalar.value, radix: 16)
    }

    private static func emoji(_ plain: String) -> [String] { plain.unicodeScalars.compactMap(name) }

    private static func namingEmoji(_ plain: String) -> String {
        plain.unicodeScalars.map { scalar in name(scalar).map { " \($0) " } ?? String(scalar) }.joined()
    }
}
