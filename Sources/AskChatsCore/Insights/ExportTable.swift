import Foundation

public enum ExportCell: Codable, Sendable, Hashable {
    case text(String)
    /// Kept as text, so no spreadsheet turns it into a number. Written with the country code.
    case phone(String)
    case number(Decimal)
    case date(Date)
    case empty

    static func optional(_ text: String?) -> Self { text.nonEmpty.map(Self.text) ?? .empty }
    static func optional(phone: String?) -> Self {
        phone.nonEmpty.map { .phone($0.hasPrefix("+") ? $0 : "+" + $0) } ?? .empty
    }
    static func optional(_ date: Date?) -> Self { date.map(Self.date) ?? .empty }
}

public struct ExportTable: Codable, Sendable, Hashable {
    /// Used as the sheet's name.
    public var name: String
    public var columns: [String]
    public var rows: [[ExportCell]]

    public init(name: String, columns: [String], rows: [[ExportCell]]) {
        self.name = name; self.columns = columns; self.rows = rows
    }
}

public enum TableFormat: String, Codable, Sendable, CaseIterable { case csv, xlsx }

/// Writes tables that open in Excel, Numbers and Google Sheets.
public enum TableFile {
    /// Returns where the file is. An existing file is never replaced; a number is added to the name instead.
    @discardableResult
    public static func write(
        _ table: ExportTable, as format: TableFormat, to url: URL, rightToLeft: Bool = false, timeZone: TimeZone = .current
    ) throws -> URL {
        let data = switch format {
        case .csv: csv(table, timeZone: timeZone)
        case .xlsx: xlsx(table, rightToLeft: rightToLeft, timeZone: timeZone)
        }
        return try NewFile.write(data, to: url)
    }
}
