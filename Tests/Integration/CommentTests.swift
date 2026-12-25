import AppKit
import PDFCustomCore
import PDFKit

extension AppTests {
    static func hex(_ c: RGBAColor) -> String {
        String(format: "#%02X%02X%02X", Int((c.red * 255).rounded()), Int((c.green * 255).rounded()), Int((c.blue * 255).rounded()))
    }

    static func testComments(_ c: PDFDocumentController, _ view: CustomPDFView, _ window: NSWindow) async {
        let dir = URL(fileURLWithPath: ".build/native")
        let source = dir.appendingPathComponent("comments-test.pdf")
        let saved = dir.appendingPathComponent("comments-saved.pdf")
        let csv = dir.appendingPathComponent("comments-test.csv")
        // A note and a link written by another app, on page 3.
        fixture(source, pages: 3)
        if let doc = PDFDocument(url: source), let third = doc.page(at: 2) {
            let note = PDFAnnotation(bounds: CGRect(x: 300, y: 300, width: 20, height: 20), forType: .text, withProperties: nil)
            note.contents = "From another reviewer"
            note.userName = "Reviewer"
            third.addAnnotation(note)
            let link = PDFAnnotation(bounds: CGRect(x: 50, y: 50, width: 100, height: 20), forType: .link, withProperties: nil)
            link.url = URL(string: "https://example.com")
            third.addAnnotation(link)
            check(doc.write(to: source), "write comments fixture")
        }
        c.open(url: source)
        await c.openTask?.value
        await pause(400)
        guard let document = c.document, let first = document.page(at: 0), let second = document.page(at: 1) else {
            check(false, "open comments fixture"); return
        }
        c.sidebarMode = .comments
        await pause(200)
        var items = c.commentItems()
        check(items.count == 1 && items[0].record.type == "Note" && items[0].record.page == 3 &&
              items[0].record.author == "Reviewer" && items[0].record.text == "From another reviewer",
              "comments list shows another app's note and skips its link")

        func mouse(_ kind: NSEvent.EventType, _ point: CGPoint) {
            let p = view.convert(view.convert(point, from: first), to: nil)
            window.sendEvent(NSEvent.mouseEvent(with: kind, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
        c.goToPage(index: 0)
        c.setToolMode(.callout)
        await pause()
        mouse(.leftMouseDown, CGPoint(x: 90, y: 400))
        mouse(.leftMouseDragged, CGPoint(x: 300, y: 470))
        mouse(.leftMouseUp, CGPoint(x: 300, y: 470))
        await pause()
        let text = "Check the conduit, \"rev B\""
        if let field = window.firstResponder as? NSTextView {
            field.insertText(text, replacementRange: field.selectedRange())
            key("\r", window: window)
        } else { check(false, "callout editor focused") }
        await pause()
        let rect = PDFAnnotation(bounds: CGRect(x: 100, y: 100, width: 120, height: 60), forType: .square, withProperties: nil)
        AnnotationToolController.apply(style: c.annotationStyle, to: rect)
        c.addAnnotation(rect, to: second, actionName: "Add Rectangle")
        await pause()

        items = c.commentItems()
        let author = c.annotationStyle.author.isEmpty ? NSFullUserName() : c.annotationStyle.author
        let colour = hex(c.annotationStyle.color)
        check(items.map(\.record.type) == ["Callout", "Rectangle", "Note"] && items.map(\.record.page) == [1, 2, 3],
              "callout listed once, in page order (\(items.map(\.record.type)))")
        check(items.first?.record.text == text && items.first?.record.author == author && items.first?.record.date != nil &&
              items.first?.record.color == colour,
              "callout row has text, author \(author), date and stored colour (\(items.first?.record.color ?? "-"))")

        c.documentUndo.undo()
        await pause()
        check(c.commentItems().map(\.record.type) == ["Callout", "Note"], "undo removes the rectangle from the list")
        c.documentUndo.redo()
        await pause()
        items = c.commentItems()
        check(items.map(\.record.type) == ["Callout", "Rectangle", "Note"], "redo restores it")

        if let row = items.first(where: { $0.annotation === rect }) {
            c.setToolMode(.freehand)
            c.reveal(row)
            await pause(200)
            check(c.currentPageIndex == 1 && c.selectedAnnotation === rect && c.toolState.activeMode == .selectAnnotation,
                  "clicking a comment turns to its page and selects it")
        }
        await snapshot(window.contentView!, name: "comments")

        do {
            try c.exportComments(to: csv)
            let data = try Data(contentsOf: csv)
            let rows = String(decoding: data.dropFirst(3), as: UTF8.self).components(separatedBy: "\r\n")
            check(Array(data.prefix(3)) == [0xEF, 0xBB, 0xBF] && rows.count == 5 &&
                  rows[0] == CommentCSV.header.joined(separator: ",") &&
                  rows[1].hasPrefix("1,1,Callout,") && rows[1].contains("\"Check the conduit, \"\"rev B\"\"\"") &&
                  rows[3].hasPrefix("3,3,Note,Reviewer,"), "export writes one CSV row per comment")
        } catch { check(false, "export comments \(error)") }

        // Another reader sees the same comments after save.
        c.save(to: saved)
        await pause(300)
        if let reopened = PDFDocument(url: saved) {
            let again = CommentIndex.items(in: reopened).map(\.record)
            check(again.map(\.type) == ["Callout", "Rectangle", "Note"] && again.first?.text == text && again.first?.author == author &&
                  again.first?.color == colour,
                  "comments survive save and reopen (\(again.map { "\($0.type) \($0.author) \($0.color)" }))")
        } else { check(false, "reopen saved comments") }
        c.sidebarMode = .thumbnails
        await pause(200)
    }
}
