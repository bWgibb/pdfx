import Foundation
import PDFCustomCore
import Testing

@Test
func commentCSVQuotesOnlyWhatNeedsIt() {
    #expect(CommentCSV.field("Check the conduit") == "Check the conduit")
    #expect(CommentCSV.field("Move 2\", see A-101") == "\"Move 2\"\", see A-101\"")
    #expect(CommentCSV.field("line one\nline two") == "\"line one\nline two\"")
    #expect(CommentCSV.field(" padded") == "\" padded\"")
}

@Test
func commentCSVWritesHeaderRowsAndBOM() throws {
    let date = Date(timeIntervalSince1970: 1_797_200_000)
    let records = [
        CommentRecord(page: 1, pageLabel: "E-101", type: "Callout", author: "Alex Morgan", date: date, text: "Résumé, \"rev B\"", color: "#FF3645"),
        CommentRecord(page: 3, pageLabel: "3", type: "Rectangle", author: "", date: nil, text: "", color: "#000000"),
    ]
    let data = CommentCSV.data(records, timeZone: TimeZone(identifier: "America/Regina")!)
    #expect(Array(data.prefix(3)) == [0xEF, 0xBB, 0xBF])
    let text = String(decoding: data.dropFirst(3), as: UTF8.self)
    let rows = text.components(separatedBy: "\r\n")
    #expect(rows.count == 4 && rows[3].isEmpty)
    #expect(rows[0] == "Page,Page Label,Type,Author,Date,Comment,Colour")
    #expect(rows[1] == "1,E-101,Callout,Alex Morgan,2026-12-13 16:13:20,\"Résumé, \"\"rev B\"\"\",#FF3645")
    #expect(rows[2] == "3,3,Rectangle,,,,#000000")
}
