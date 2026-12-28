import Foundation

/// The dates a question is about. Like the archive's queries, it includes `from` and ends before `to`.
struct Period: Equatable {
    var from: Date?
    var to: Date?

    static let help = "today, yesterday, 7d (the last 7 days), this-month, last-month or a date such as 2026-12-31"

    /// `to` includes the whole day it names, except that 3d leaves the last 3 days out.
    static func read(_ arguments: Arguments, _ context: ToolContext) throws -> Period {
        let period = Period(
            from: try arguments.string("from").map { try span($0, context).start },
            to: try arguments.string("to").map {
                let span = try span($0, context)
                return isCount($0) ? span.start : span.end
            })
        // An empty answer to a period that cannot hold anything would read as "nothing happened".
        if let from = period.from {
            guard from <= context.now() else { throw ToolError.usage("from is in the future.") }
            if let to = period.to, from >= to { throw ToolError.usage("from must be before to. Check the two dates.") }
        }
        return period
    }

    private static func isCount(_ word: String) -> Bool { word.trimmingCharacters(in: .whitespaces).lowercased().hasSuffix("d") }

    /// Said with an answer, so that "last-month" on its own is not taken for that month alone. `nil` without dates.
    func sentence(_ context: ToolContext) -> String? {
        func day(_ date: Date) -> String { String(context.stamp(date).prefix(10)) }
        let last = to.map { day($0.addingTimeInterval(-1)) }
        return switch (from.map(day), last) {
        case (nil, nil): nil
        case (let from?, let last?): from == last ? "On \(from)." : "From \(from) to \(last)."
        case (let from?, nil): "From \(from) until now."
        case (nil, let last?): "Up to \(last)."
        }
    }

    /// The days one word stands for.
    static func span(_ word: String, _ context: ToolContext) throws -> (start: Date, end: Date) {
        let calendar = context.calendar
        let today = calendar.startOfDay(for: context.now())
        let text = western(word.trimmingCharacters(in: .whitespaces).lowercased())
        func days(_ count: Int, from date: Date) throws -> Date {
            guard let moved = calendar.date(byAdding: .day, value: count, to: date) else { throw unknown(word) }
            return moved
        }
        func month(_ offset: Int) throws -> (Date, Date) {
            let parts = calendar.dateComponents([.year, .month], from: today)
            guard let this = calendar.date(from: parts),
                  let start = calendar.date(byAdding: .month, value: offset, to: this),
                  let end = calendar.date(byAdding: .month, value: 1, to: start) else { throw unknown(word) }
            return (start, end)
        }
        switch text {
        case "today": return (today, try days(1, from: today))
        case "yesterday": return (try days(-1, from: today), today)
        case "this-month": return try month(0)
        case "last-month": return try month(-1)
        default: break
        }
        if text.hasSuffix("d"), let count = Int(text.dropLast()), (1...36_500).contains(count) {
            return (try days(1 - count, from: today), try days(1, from: today))
        }
        let parts = text.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 3, let year = parts[0], let monthNumber = parts[1], let day = parts[2], year > 1_999,
              let start = calendar.date(from: DateComponents(year: year, month: monthNumber, day: day)),
              calendar.component(.day, from: start) == day, calendar.component(.month, from: start) == monthNumber
        else { throw unknown(word) }
        return (start, try days(1, from: start))
    }

    private static func unknown(_ word: String) -> ToolError {
        ToolError.usage("\"\(word.prefix(40))\" is not a date. Use \(help).")
    }

    /// Arabic-Indic digits as Western ones.
    static func western(_ text: String) -> String {
        String(text.map { character in
            guard !character.isASCII, let value = character.wholeNumberValue, (0...9).contains(value) else { return character }
            return Character(String(value))
        })
    }
}
