import Foundation

/// One spreadsheet cell. The writer decides how a value looks, so every table follows the same rules.
public enum CSVCell: Sendable, Hashable {
    /// Unknown, or does not apply. Never written as zero.
    case empty
    /// Free text. Defused when a spreadsheet would run it as a formula.
    case text(String)
    /// Exact value, written with at most `places` decimals and no grouping.
    case number(Rational, places: Int = 4)
    /// ISO date, 2026-12-21.
    case date(LocalDate)
    /// 24-hour time, 09:05.
    case time(LocalTime)
    /// Fixed word such as `.code("state", "planned")`, translated with the label "state.planned" when there is one.
    case code(String, String)

    public static func number(ifKnown value: Rational?) -> CSVCell { value.map { .number($0) } ?? .empty }
    public static func flag(_ value: Bool) -> CSVCell { .code("flag", value ? "yes" : "no") }
}

/// Cell separator together with the decimal separator that goes with it.
public enum CSVDialect: String, Sendable, Hashable, CaseIterable {
    /// Comma between cells, dot in numbers.
    case comma
    /// Semicolon between cells, comma in numbers. What spreadsheets with Ukrainian or Polish settings expect.
    case semicolon

    var separator: String { self == .comma ? "," : ";" }
    var decimalSeparator: String { self == .comma ? "." : "," }
}

/// Rows for a spreadsheet, written as RFC 4180 text.
public struct CSVTable: Sendable, Equatable {
    /// Identifiers such as `protein_g`. They end up in the header when the app has no label for them, so a
    /// column with a measured value names its unit here.
    public let columns: [String]
    public let rows: [[CSVCell]]

    /// Precondition: every row has one cell per column.
    public init(columns: [String], rows: [[CSVCell]]) {
        precondition(rows.allSatisfy { $0.count == columns.count }, "A row does not match the columns")
        self.columns = columns
        self.rows = rows
    }

    /// `labels` holds the localised header for each column (with its unit) and words for `CSVCell.code`.
    public func text(_ dialect: CSVDialect, labels: [String: String] = [:]) -> String {
        let header = columns.map { CSVCell.text(labels[$0] ?? $0) }
        return ([header] + rows).map { row in
            row.map { write($0, dialect, labels) }.joined(separator: dialect.separator) + "\r\n"
        }.joined()
    }

    /// UTF-8 file. Without the byte order mark some spreadsheet programs garble Cyrillic.
    public func data(_ dialect: CSVDialect, labels: [String: String] = [:], byteOrderMark: Bool = true) -> Data {
        Data((byteOrderMark ? "\u{FEFF}" : "").utf8) + Data(text(dialect, labels: labels).utf8)
    }

    private func write(_ cell: CSVCell, _ dialect: CSVDialect, _ labels: [String: String]) -> String {
        switch cell {
        case .empty: ""
        case .text(let text): Self.quoted(Self.defused(text))
        case .number(let value, let places):
            value.text(places: places, trimmingZeros: true)
                .replacingOccurrences(of: ".", with: dialect.decimalSeparator)
        case .date(let date): date.iso
        case .time(let time): time.text
        case .code(let group, let word): Self.quoted(Self.defused(labels[group + "." + word] ?? word))
        }
    }

    /// Spreadsheets run a cell that starts with one of these as a formula, quoted or not. A leading
    /// apostrophe makes it plain text.
    private static let formulaStarts: Set<Unicode.Scalar> = [
        "=", "+", "-", "@", "\t", "\r", "\n", "\u{FF1D}", "\u{FF0B}", "\u{FF0D}", "\u{FF20}",
    ]

    private static func defused(_ text: String) -> String {
        // Some programs trim blanks before they look for a formula.
        guard let first = text.unicodeScalars.first(where: { $0 != " " && $0 != "\u{00A0}" }),
              formulaStarts.contains(first) else { return text }
        return "'" + text
    }

    /// Both separators are quoted in either dialect, because files get opened with the wrong one.
    private static let quotedScalars: Set<Unicode.Scalar> = ["\"", ",", ";", "\t", "\r", "\n"]

    private static func quoted(_ text: String) -> String {
        let scalars = text.unicodeScalars
        guard scalars.contains(where: quotedScalars.contains) || scalars.first == " " || scalars.last == " " else {
            return text
        }
        // Scalars rather than characters: a quote with an accent on top is still a quote to a spreadsheet.
        var result = "\"".unicodeScalars
        for scalar in scalars {
            result.append(scalar)
            if scalar == "\"" { result.append(scalar) }
        }
        result.append("\"")
        return String(result)
    }
}
