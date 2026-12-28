import Foundation

/// The start of a message line: `[date, time] ` on iPhone, `date, time - ` on Android.
struct ExportHeader {
    /// The three date numbers as written, with how many digits the first and last had.
    var date: (first: Int, second: Int, third: Int, firstDigits: Int)
    var hour: Int
    var minute: Int
    var second: Int?
    var isBracketed: Bool
    /// Everything after the header.
    var rest: String

    init?(_ line: Substring) {
        var scan = Scanner(line.unicodeScalars)
        scan.skipMarks()
        isBracketed = scan.take("[")
        scan.skip()
        guard let a = scan.number(), a.digits != 3, let separator = scan.dateSeparator(),
              let b = scan.number(), b.digits <= 2, scan.dateSeparator() == separator,
              let c = scan.number(), a.digits == 4 ? c.digits <= 2 : (c.digits == 2 || c.digits == 4)
        else { return nil }
        _ = scan.take(".")
        scan.skip()
        _ = scan.take(",") || scan.take("،")
        scan.skip()
        for word in ["à", "às", "um", "at", "klo", "kl.", "الساعة", "في"] where scan.take(word) { break }
        scan.skip()
        let before = scan.dayHalf()
        scan.skip()
        guard let h = scan.number(), h.digits <= 2, scan.take(":") || scan.take("."),
              let m = scan.number(), m.digits == 2 else { return nil }
        var seconds: Int?
        if scan.take(":") || scan.take(".") {
            guard let s = scan.number(), s.digits == 2 else { return nil }
            seconds = s.value
        }
        scan.skip()
        let half = scan.dayHalf() ?? before
        scan.skip()
        if isBracketed {
            guard scan.take("]") else { return nil }
        } else {
            guard scan.take("-") || scan.take("–") else { return nil }
        }
        // Only the one space the format puts here: marks after it belong to the message.
        _ = scan.take(exactly: " ")
        var hourValue = h.value
        if let half {
            guard (1...12).contains(hourValue) else { return nil }
            hourValue = hourValue % 12 + (half == .afternoon ? 12 : 0)
        }
        guard hourValue <= 23, m.value <= 59, (seconds ?? 0) <= 60,
              Self.isDate(a.value, b.value, c.value, yearFirst: a.digits == 4) else { return nil }
        date = (a.value, b.value, c.value, a.digits)
        hour = hourValue
        minute = m.value
        second = seconds.map { min($0, 59) }
        rest = scan.rest
    }

    private static func isDate(_ a: Int, _ b: Int, _ c: Int, yearFirst: Bool) -> Bool {
        if yearFirst { return (1...12).contains(b) && (1...31).contains(c) }
        return (1...31).contains(a) && (1...31).contains(b) && min(a, b) <= 12
    }

    private enum DayHalf { case morning, afternoon }

    /// Walks the scalars, stepping over the invisible marks that sit between the parts.
    private struct Scanner {
        private let scalars: Substring.UnicodeScalarView
        private var index: Substring.UnicodeScalarView.Index

        init(_ scalars: Substring.UnicodeScalarView) {
            self.scalars = scalars
            index = scalars.startIndex
        }

        var rest: String { String(Substring(scalars[index...])) }
        private var current: Unicode.Scalar? { index < scalars.endIndex ? scalars[index] : nil }

        private mutating func advance() { scalars.formIndex(after: &index) }

        mutating func skipMarks() {
            while let c = current, ExportText.isMark(c) { advance() }
        }

        mutating func skip() {
            while let c = current, ExportText.isMark(c) || c.properties.isWhitespace { advance() }
        }

        mutating func take(exactly scalar: Unicode.Scalar) -> Bool {
            guard current == scalar else { return false }
            advance()
            return true
        }

        /// Case does not matter. Nothing moves unless the whole word is there.
        mutating func take(_ word: String) -> Bool {
            let start = index
            skipMarks()
            for wanted in word.unicodeScalars {
                guard let c = current, c == wanted || c.properties.lowercaseMapping == String(wanted) else {
                    index = start
                    return false
                }
                advance()
            }
            return true
        }

        /// Western, Arabic-Indic or Persian digits.
        mutating func number() -> (value: Int, digits: Int)? {
            skipMarks()
            var value = 0, digits = 0
            while let c = current, digits < 5 {
                let zero: UInt32
                switch c.value {
                case 0x30...0x39: zero = 0x30
                case 0x660...0x669: zero = 0x660
                case 0x6F0...0x6F9: zero = 0x6F0
                default: return (1...4).contains(digits) ? (value, digits) : nil
                }
                value = value * 10 + Int(c.value - zero)
                digits += 1
                advance()
            }
            return (1...4).contains(digits) ? (value, digits) : nil
        }

        mutating func dateSeparator() -> Unicode.Scalar? {
            skip()
            guard let c = current, c == "/" || c == "-" || c == "." else { return nil }
            advance()
            skip()
            return c
        }

        mutating func dayHalf() -> DayHalf? {
            let words: [(String, DayHalf)] = [
                ("a. m.", .morning), ("p. m.", .afternoon), ("a.m.", .morning), ("p.m.", .afternoon),
                ("am", .morning), ("pm", .afternoon), ("vorm.", .morning), ("nachm.", .afternoon),
                ("صباحًا", .morning), ("صباحاً", .morning), ("صباحا", .morning), ("مساءً", .afternoon), ("مساء", .afternoon),
                ("ص", .morning), ("م", .afternoon),
            ]
            for (word, half) in words where take(word) { return half }
            return nil
        }
    }
}
