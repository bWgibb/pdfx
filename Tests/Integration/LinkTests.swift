import AppKit
import PDFCustomCore

extension AppTests {
    /// pdfx:// links, with made-up folders and a server address that refuses connections.
    static func testLinks(_ model: AppModel, _ delegate: AppDelegate, _ dir: URL) async {
        let original = model.linkedFile
        defer { model.linkedFile = original }
        let drive = dir.appending(path: "Cloud/My Drive/01. Plans")
        try! FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        let plan = drive.appending(path: "Plan (rev B) #1 é.pdf")
        fixture(plan, pages: 2)
        let size = try! FileManager.default.attributesOfItem(atPath: plan.path)[.size] as! Int64
        model.linkedFile = LinkedFile(
            settings: PDFLinkSettings(server: URL(string: "http://127.0.0.1:9")!, folders: ["drive": "Cloud/My Drive"]),
            home: dir, copies: dir.appending(path: "Copies"))
        let link = "pdfx://open/drive/01.%20Plans/Plan%20%28rev%20B%29%20%231%20%C3%A9.pdf"
        let now = Int(Date().timeIntervalSince1970)

        delegate.application(NSApp, open: [URL(string: "\(link)?size=\(size)&modified=\(now)")!])
        await wait { !model.loading }
        check(model.controller.document?.pageCount == 2, "a link opens this Mac's own synced file")
        check(model.controller.documentURL?.standardizedFileURL.path == plan.standardizedFileURL.path, "the link opens the original, not a copy")
        let tabs = model.tabs.count
        model.open(url: URL(string: link)!)
        await wait { !model.loading }
        check(model.tabs.count == tabs, "the same link selects its open tab")

        func failure(_ text: String, _ words: String, _ label: String) async {
            model.controller.errorMessage = nil
            model.open(url: URL(string: text)!)
            await wait { !model.loading }
            check(model.controller.errorMessage?.contains(words) == true && model.tabs.count == tabs, label)
            model.controller.errorMessage = nil
        }
        await failure("\(link)?size=\(size + 1)&modified=\(now + 60)", "127.0.0.1 didn’t answer", "a newer server file is not swapped for the old local one")
        await failure("pdfx://open/projects/app/x.pdf", "127.0.0.1 didn’t answer", "a server-only PDF with the server away gives a message")
        await failure("pdfx://open/drive/../secret.pdf", "can’t open this link", "a link out of the folder is refused")
    }
}
