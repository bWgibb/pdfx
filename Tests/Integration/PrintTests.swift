import AppKit
import PDFKit

extension AppTests {
    /// Prints to PDF files and opens the print panel, but never sends a job to a printer.
    static func testPrinting(_ model: AppModel, _ window: NSWindow, _ dir: URL) async {
        let url = dir.appendingPathComponent("Print set.pdf")
        // Letter, 11 x 17 landscape, Letter shown sideways by its rotation, and a small landscape page.
        let sizes = [CGSize(width: 612, height: 792), CGSize(width: 1224, height: 792), CGSize(width: 612, height: 792), CGSize(width: 300, height: 200)]
        let context = CGContext(url as CFURL, mediaBox: nil, nil)!
        for (i, size) in sizes.enumerated() {
            var box = CGRect(origin: .zero, size: size)
            context.beginPDFPage([kCGPDFContextMediaBox as String: Data(bytes: &box, count: MemoryLayout<CGRect>.size)] as CFDictionary)
            context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
            context.fill(box)
            context.setFillColor(.white)
            context.fill(box.insetBy(dx: 6, dy: 6))
            context.textPosition = CGPoint(x: 40, y: size.height - 60)
            let text = NSAttributedString(string: "Sheet \(i + 1)", attributes: [.font: NSFont.systemFont(ofSize: 26)])
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
            context.endPDFPage()
        }
        context.closePDF()
        guard let pages = PDFDocument(url: url) else { check(false, "print fixture"); return }
        pages.page(at: 2)?.rotation = 90
        pages.write(to: url)
        model.finishOpen(.OK, selections: [url])
        await wait { !model.loading && model.controller.documentURL == url && model.controller.pdfView?.window != nil }
        await pause(400)
        let c = model.controller
        guard c.documentURL == url, let page = c.document?.page(at: 0), let view = c.pdfView else { check(false, "print fixture opens"); return }
        let original = try? Data(contentsOf: url)

        func printed(_ name: String, _ change: (NSPrintInfo) -> Void = { _ in }) -> PDFDocument? {
            let info = NSPrintInfo.shared.copy() as! NSPrintInfo
            let file = URL(fileURLWithPath: ".build/native/print-\(name).pdf").absoluteURL
            try? FileManager.default.removeItem(at: file)
            info.paperSize = NSSize(width: 612, height: 792)
            info.jobDisposition = .save
            info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = file
            guard let operation = c.printOperation(info) else { return nil }
            change(operation.printInfo)
            operation.showsPrintPanel = false
            operation.showsProgressPanel = false
            return operation.run() ? PDFDocument(url: file) : nil
        }
        /// Where the coloured pixels of a printed sheet are, in points from its lower-left corner.
        func extent(_ sheet: PDFPage?, _ match: (NSColor) -> Bool) -> NSRect {
            guard let sheet else { return .null }
            let size = sheet.bounds(for: .mediaBox).size
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                                          samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            let context = NSGraphicsContext(bitmapImageRep: bitmap)!.cgContext
            context.setFillColor(.white)
            context.fill(CGRect(origin: .zero, size: size))
            sheet.draw(with: .mediaBox, to: context)
            var found = NSRect.null
            for x in 0..<bitmap.pixelsWide {
                for y in 0..<bitmap.pixelsHigh where bitmap.colorAt(x: x, y: y).map(match) == true {
                    found = found.union(NSRect(x: x, y: bitmap.pixelsHigh - 1 - y, width: 1, height: 1))
                }
            }
            return found
        }
        let blue: (NSColor) -> Bool = { $0.blueComponent > 0.7 && $0.redComponent < 0.4 && $0.greenComponent < 0.4 }
        let green: (NSColor) -> Bool = { $0.greenComponent > 0.7 && $0.redComponent < 0.5 && $0.blueComponent < 0.5 }
        let black: (NSColor) -> Bool = { $0.redComponent < 0.2 && $0.blueComponent < 0.2 && $0.greenComponent < 0.2 }
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) <= 2.5 }
        func centred(_ r: NSRect, _ area: NSRect) -> Bool { near(r.midX, area.midX) && near(r.midY, area.midY) }

        let mark = PDFAnnotation(bounds: NSRect(x: 100, y: 300, width: 200, height: 100), forType: .square, withProperties: nil)
        mark.interiorColor = .green
        c.addAnnotation(mark, to: page, actionName: "Print check")
        view.startTyping(page: page, start: CGPoint(x: 320, y: 600), end: CGPoint(x: 520, y: 560))
        await pause(150)
        (window.firstResponder as? NSTextView)?.insertText("Typed before printing", replacementRange: NSRange(location: NSNotFound, length: 0))
        await pause(100)

        let paper = NSPrintInfo.shared.copy() as! NSPrintInfo
        paper.paperSize = NSSize(width: 612, height: 792)
        let area = paper.imageablePageBounds
        let plain = printed("plain")
        check(plain?.pageCount == 4 && plain?.page(at: 0)?.bounds(for: .mediaBox).size == NSSize(width: 612, height: 792), "every page prints on its own sheet")
        let edges = (0..<4).map { extent(plain?.page(at: $0), blue) }
        print("printable", area, "printed", edges)
        check(edges.prefix(3).allSatisfy { area.insetBy(dx: -1.5, dy: -1.5).contains($0) && centred($0, area) &&
            (near($0.width, area.width) || near($0.height, area.height)) }, "large pages shrink to the printable area, centred, with no edge cut off")
        check(edges[1].height > edges[1].width && edges[2].height > edges[2].width, "wide pages turn to fill upright paper")
        check(near(edges[3].width, 300) && near(edges[3].height, 200) && centred(edges[3], area), "a small page prints actual size and upright")
        let mask = extent(plain?.page(at: 0), green), fit = min(area.width / 612, area.height / 792)
        check(near(mask.width, 200 * fit) && near(mask.minX, edges[0].minX + 100 * fit) && near(mask.minY, edges[0].minY + 300 * fit), "unsaved markups print in place")
        check(plain?.page(at: 0)?.string?.contains("Typed before printing") == true && plain?.page(at: 0)?.string?.contains("Sheet 1") == true,
              "text being typed prints, and text stays text")
        check(c.isDirty && (try? Data(contentsOf: url)) == original, "printing leaves the file and its unsaved changes alone")

        let half = printed("half") { $0.scalingFactor = 0.5 }
        let small = extent(half?.page(at: 0), blue)
        check(half?.pageCount == 4 && near(small.width, edges[0].width / 2) && centred(small, area), "the panel's scaling applies (\(small))")
        let sideways = printed("landscape") { $0.orientation = .landscape }
        let wide = extent(sideways?.page(at: 1), blue)
        check(sideways?.page(at: 1)?.bounds(for: .mediaBox).width == 792 && wide.width > wide.height, "landscape paper keeps a wide page level (\(wide))")
        let one = printed("range") {
            $0.dictionary()[NSPrintInfo.AttributeKey.allPages] = false
            $0.dictionary()[NSPrintInfo.AttributeKey.firstPage] = 2
            $0.dictionary()[NSPrintInfo.AttributeKey.lastPage] = 2
        }
        check(one?.pageCount == 1 && one?.page(at: 0)?.string?.contains("Sheet 2") == true, "a page range prints only those pages")

        // The panel's Save as PDF must not keep text under a mark.
        let cover = PDFAnnotation(bounds: NSRect(x: 30, y: 715, width: 200, height: 60), forType: .square, withProperties: nil)
        cover.interiorColor = .black
        cover.setValue("pdfx-redact-print", forAnnotationKey: .name)
        c.addAnnotation(cover, to: page, actionName: "Redact")
        let covered = printed("redacted")
        let hidden = extent(covered?.page(at: 0), black)
        check(c.pendingRemovals.count == 1 && covered?.pageCount == 4 && (covered?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
              hidden.width > 180 * fit, "marked redactions print as image-only pages with no text underneath")
        check(c.document?.page(at: 0) === page && c.pendingRemovals.first === cover && page.string?.contains("Sheet 1") == true &&
              (try? Data(contentsOf: url)) == original, "printing leaves the marks pending and the original alone")
        c.documentUndo.undo()

        window.makeFirstResponder(view)
        key("p", .command, window: window)
        await wait { window.attachedSheet != nil }
        await pause(500)
        let sheet = window.attachedSheet
        check(sheet != nil && c.toolState.activeMode != .pan, "Command-P opens the print panel")
        c.printWithPanel()
        await pause(200)
        check(window.attachedSheet === sheet && window.sheets.count <= 1, "a second Command-P keeps the one panel")
        if let sheet { window.endSheet(sheet, returnCode: .cancel) }
        await wait { window.attachedSheet == nil }
        check(window.attachedSheet == nil && c.errorMessage == nil, "cancelling the panel returns to the PDF")

        // A protected PDF that forbids printing.
        let locked = dir.appendingPathComponent("No printing.pdf")
        let options: [PDFDocumentWriteOption: Any] = [.ownerPasswordOption: "owner", .userPasswordOption: "",
                                                      .accessPermissionsOption: PDFAccessPermissions.allowsContentCopying.rawValue]
        PDFDocument(url: url)?.write(to: locked, withOptions: options)
        model.finishOpen(.OK, selections: [locked])
        await wait { !model.loading && model.controller.documentURL == locked && model.controller.pdfView?.window != nil }
        await pause(300)
        let p = model.controller
        check(p.document?.allowsPrinting == false && p.printOperation() == nil && p.errorMessage?.contains("allow printing") == true, "a PDF that forbids printing says so")
        p.errorMessage = nil
        await pause(500)
        for tab in [c, p] { tab.isDirty = false; model.close(tab) }
        await pause(300)
    }
}
