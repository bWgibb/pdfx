import Foundation

/// One markup as listed in the Comments sidebar and exported to CSV.
public struct CommentRecord: Equatable, Sendable {
    public var page: Int          // 1-based page number
    public var pageLabel: String  // the PDF's own page label, or the number
    public var type: String       // Callout, Text box, Rectangle, Highlight…
    public var author: String
    public var date: Date?
    public var text: String
    public var color: String      // #RRGGBB, empty when the markup has none

    public init(page: Int, pageLabel: String, type: String, author: String, date: Date?, text: String, color: String) {
        self.page = page
        self.pageLabel = pageLabel
        self.type = type
        self.author = author
        self.date = date
        self.text = text
        self.color = color
    }
}

/// RFC 4180 CSV (comma separated, CRLF rows, quoted fields), UTF-8 with a byte order
/// mark so Excel reads accented text. Python reads it with `encoding="utf-8-sig"`.
public enum CommentCSV {
    public static let header = ["Page", "Page Label", "Type", "Author", "Date", "Comment", "Colour"]

    public static func field(_ value: String) -> String {
        let special = value.contains { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }
        guard special || value.first == " " || value.last == " " else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    public static func text(_ records: [CommentRecord], timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var rows = [header.map(field).joined(separator: ",")]
        for record in records {
            rows.append([String(record.page), record.pageLabel, record.type, record.author,
                         record.date.map(formatter.string(from:)) ?? "", record.text, record.color]
                .map(field).joined(separator: ","))
        }
        return rows.joined(separator: "\r\n") + "\r\n"
    }

    public static func data(_ records: [CommentRecord], timeZone: TimeZone = .current) -> Data {
        Data([0xEF, 0xBB, 0xBF]) + Data(text(records, timeZone: timeZone).utf8)
    }
}
