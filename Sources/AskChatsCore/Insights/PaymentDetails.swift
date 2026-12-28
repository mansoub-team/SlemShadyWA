import Foundation

/// The reference number, printed date and names of a receipt.
enum PaymentDetails {
    private static let referenceLabel = Pattern(
        #"(?:\breference(?: (?:number|no\.?|id|code))?\b|\bref\b\.?(?: (?:number|no\.?|id))?|\btransaction (?:id|number|no\b\.?|reference)|\btr[xn](?: (?:id|no\b\.?|number))?\b|\btxn(?: (?:id|no\b\.?|number))?\b|\boperation (?:number|no\b)|(?:الرقم|رقم) ?(?:ال)?(?:مرجعي|مرجع|عمليه|معامله|تحويل))"#)
    private static let referenceValue = Pattern(#"^ ?[:#\-.]* ?([a-z0-9](?:[a-z0-9]|[- ](?=[a-z0-9])){5,31})(?![a-z0-9])"#)
    private static let referenceAlone = Pattern(#"^[:# ]*([a-z0-9](?:[a-z0-9]|[- ](?=[a-z0-9])){5,31})[: ]*$"#)
    private static let phone = Pattern(#"^(?:(?:\+|00)?2)?01[0125]\d{8}$"#)

    static func reference(_ lines: [PaymentText.Line]) -> String? {
        for (index, line) in lines.enumerated() {
            guard let label = referenceLabel.first(in: line.folded) else { continue }
            let tail = String(line.folded[label.range.upperBound...])
            if let found = referenceValue.first(in: tail), let range = found.range(1) {
                let skipped = tail.distance(from: tail.startIndex, to: range.lowerBound)
                let start = line.folded.index(label.range.upperBound, offsetBy: skipped)
                let end = line.folded.index(start, offsetBy: tail[range].count)
                if isReference(String(tail[range])) { return line.original(start..<end) }
            }
            // Screenshots often put the value on the line under the label, or above it in Arabic layouts.
            for neighbour in [index + 1, index - 1] where lines.indices.contains(neighbour) {
                let other = lines[neighbour]
                guard let found = referenceAlone.first(in: other.folded), let range = found.range(1),
                      isReference(String(other.folded[range])) else { continue }
                return other.original(range)
            }
        }
        return nil
    }

    /// A wallet's number is often printed after "transfer number"; it names the account, not the transfer.
    private static func isReference(_ text: String) -> Bool {
        let compact = text.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "")
        return compact.filter(\.isNumber).count >= 4 && !phone.matches(compact)
    }

    private static let months = [
        "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec",
        "يناير", "فبراير", "مارس", "ابريل", "مايو", "يونيو", "يوليو", "اغسطس", "سبتمبر", "اكتوبر", "نوفمبر", "ديسمبر",
    ]
    private static let monthName = #"(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec|يناير|فبراير|مارس|ابريل|مايو|يونيو|يوليو|اغسطس|سبتمبر|اكتوبر|نوفمبر|ديسمبر)[a-z]*\.?"#
    private static let dayMonthName = Pattern(#"(?<!\d)(\d{1,2})[ \-]?"# + monthName + #"[ \-,]*(20\d\d)"#)
    private static let monthNameDay = Pattern(monthName + #" (\d{1,2}),? (20\d\d)"#)
    private static let yearFirst = Pattern(#"(?<!\d)(20\d\d)-(\d{1,2})-(\d{1,2})(?!\d)"#)
    private static let dayFirst = Pattern(#"(?<!\d)(\d{1,2})[/.\-](\d{1,2})[/.\-](20\d\d|\d{2})(?!\d)"#)
    private static let time = Pattern(#"(?<!\d)(\d{1,2}):(\d{2})(?::\d{2})? ?(am|pm|ص|م(?![\p{L}]))?"#)

    /// Day before month, as written in Egypt. The time is taken from the same or a neighbouring line.
    static func date(_ lines: [PaymentText.Line], timeZone: TimeZone) -> Date? {
        for (index, line) in lines.enumerated() {
            guard let (day, month, year) = day(line.folded) else { continue }
            var components = DateComponents(year: year, month: month, day: day)
            let near = [index, index + 1, index - 1, index + 2, index - 2].filter(lines.indices.contains)
            if let match = near.lazy.compactMap({ time.first(in: lines[$0].folded) }).first,
               var hour = match[1].flatMap({ Int($0) }), let minute = match[2].flatMap({ Int($0) }), hour < 24, minute < 60 {
                if let half = match[3], hour <= 12 { hour = hour % 12 + (half == "pm" || half == "م" ? 12 : 0) }
                components.hour = hour
                components.minute = minute
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            components.calendar = calendar
            if components.isValidDate { return calendar.date(from: components) }
        }
        return nil
    }

    private static func day(_ text: String) -> (day: Int, month: Int, year: Int)? {
        func month(_ name: String?) -> Int? { name.flatMap(months.firstIndex(of:)).map { $0 % 12 + 1 } }
        func number(_ match: Pattern.Match, _ group: Int) -> Int { match[group].flatMap { Int($0) } ?? 0 }
        if let match = dayMonthName.first(in: text), let found = month(match[2]) {
            return (number(match, 1), found, number(match, 3))
        }
        if let match = monthNameDay.first(in: text), let found = month(match[1]) {
            return (number(match, 2), found, number(match, 3))
        }
        if let match = yearFirst.first(in: text) { return (number(match, 3), number(match, 2), number(match, 1)) }
        if let match = dayFirst.first(in: text) {
            var a = number(match, 1), b = number(match, 2), year = number(match, 3)
            if year < 100 { year += 2_000 }
            // Egypt writes day first, so only flip when the second field cannot be a month.
            if b > 12, a <= 12 { swap(&a, &b) }
            return (a, b, year)
        }
        return nil
    }

    private static let fromLabel = Pattern(
        #"^(?:from|sender(?: name)?|من|المرسل|اسم المرسل|من حساب)(?: ?:|$)|^(?:from|sender) "#
        + #"|^(?:من حساب|اسم المرسل|المرسل|من(?! (?:رقم|فضلك|حساب))) "#)
    private static let toLabel = Pattern(
        #"^(?:to|receiver(?: name)?|recipient|beneficiary|الي|المستلم|اسم المستلم|المرسل اليه|المستفيد|الي حساب)(?: ?:|$)|^(?:to|receiver|recipient) "#
        + #"|^(?:الي حساب|اسم المستلم|المرسل اليه|المستلم|المستفيد|الي(?! (?:رقم|حساب))) "#)
    private static let fromNumber = Pattern(#"(?:من رقم|\bfrom) ?:? ?((?:\+?2)?01[0125]\d{8})"#)
    private static let toNumber = Pattern(#"(?:لرقم|الي رقم|علي رقم|\bto) ?:? ?((?:\+?2)?01[0125]\d{8})"#)

    static func sender(_ lines: [PaymentText.Line]) -> String? { party(lines, fromLabel, fromNumber) }
    static func receiver(_ lines: [PaymentText.Line]) -> String? { party(lines, toLabel, toNumber) }

    private static func party(_ lines: [PaymentText.Line], _ label: Pattern, _ number: Pattern) -> String? {
        for (index, line) in lines.enumerated() {
            guard let match = label.first(in: line.folded) else { continue }
            var value = line.original(match.range.upperBound..<line.folded.endIndex)
            if value.trimmingCharacters(in: .whitespaces).isEmpty, lines.indices.contains(index + 1) {
                let next = lines[index + 1]
                if !fromLabel.matches(next.folded), !toLabel.matches(next.folded) { value = next.raw }
            }
            let name = value.trimmingCharacters(in: CharacterSet(charactersIn: " :-"))
            if (2...60).contains(name.count), name.contains(where: \.isLetter) || phone.matches(name) { return name }
        }
        return lines.lazy.compactMap { number.first(in: $0.folded)?[1] }.first
    }
}
