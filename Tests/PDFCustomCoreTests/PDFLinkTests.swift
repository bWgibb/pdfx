import Foundation
import PDFCustomCore
import Testing

private let settings = PDFLinkSettings(server: URL(string: "https://server.example:8443")!, folders: ["drive": "Cloud/My Drive"])

@Test
func linkFindsTheDriveFileAndTheServerCopy() throws {
    let path = "drive/01.%20Plans/Plan%20%28rev%20B%29%20%231%20%C3%A9%2050%25.pdf"
    let link = try #require(PDFLink(URL(string: "pdfx://open/\(path)?size=20&modified=1000")!))
    #expect(link.path == ["01. Plans", "Plan (rev B) #1 é 50%.pdf"])
    #expect(settings.localFile(for: link, home: URL(filePath: "/Users/me"))?.path == "/Users/me/Cloud/My Drive/01. Plans/Plan (rev B) #1 é 50%.pdf")
    let download = settings.download(for: link)
    #expect(download.path(percentEncoded: false) == "/drive/01. Plans/Plan (rev B) #1 é 50%.pdf")
    #expect(download.query() == "raw" && download.host() == "server.example")
    #expect(link.copyName(1) == "Plan (rev B) #1 é 50% (server copy).pdf")
    #expect(link.copyName(2) == "Plan (rev B) #1 é 50% (server copy 2).pdf")
}

@Test
func linkCannotLeaveItsFolderOrNameAnotherKindOfFile() {
    for text in ["pdfx://open/drive/../x.pdf", "pdfx://open/drive/%2e%2e/x.pdf", "pdfx://open/drive/a%2Fb.pdf", "pdfx://open/drive//x.pdf",
                 "pdfx://open/drive/x.txt", "pdfx://open/x.pdf", "pdfx://open/drive/a%00.pdf", "pdfx://other/drive/x.pdf",
                 "https://open/drive/x.pdf", "pdfx://open", "pdfx://open/drive/%FF.pdf"] {
        #expect(URL(string: text).flatMap { PDFLink($0) } == nil, "\(text)")
    }
}

@Test
func linkReportsToThePageThatSentIt() throws {
    let id = "0F8FAD5B-D9CB-469F-A165-70867728950E"
    let link = try #require(PDFLink(URL(string: "pdfx://open/drive/x.pdf?size=20&modified=1000&id=\(id.lowercased())")!))
    #expect(link.size == 20 && settings.report(for: link)?.absoluteString == "https://server.example:8443/opened/\(id)")
    for text in ["pdfx://open/drive/x.pdf", "pdfx://open/drive/x.pdf?id=../x"] {
        #expect(settings.report(for: try #require(PDFLink(URL(string: text)!))) == nil)
    }
}

@Test
func serverCopyWinsOnlyWhenTheMacFileIsBehind() throws {
    let link = try #require(PDFLink(URL(string: "pdfx://open/drive/x.pdf?size=20&modified=1000")!))
    func date(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }
    #expect(link.isNewer(thanSize: 10, modified: date(900)))
    #expect(!link.isNewer(thanSize: 10, modified: date(1100)))
    #expect(!link.isNewer(thanSize: 20, modified: date(900)))
    #expect(!link.isNewer(thanSize: 10, modified: date(998.5)))
    let bare = try #require(PDFLink(URL(string: "pdfx://open/drive/x.pdf")!))
    #expect(!bare.isNewer(thanSize: 10, modified: date(0)))
}

@Test
func foldersOnlyOnTheServerHaveNoLocalFile() throws {
    let link = try #require(PDFLink(URL(string: "pdfx://open/projects/app/x.pdf")!))
    #expect(settings.localFile(for: link, home: URL(filePath: "/Users/me")) == nil)
    #expect(PDFLinkSettings(info: ["CFBundleName": "pdfx"]) == nil)
}
