import AppKit
import PDFKit

// Inspect the app's layer tree, even when the display is asleep. This measures
// content availability before the compositor, not physical presentation time.
extension AppTests {
    private static func flipFixture(_ url: URL) {
        var box = CGRect(x: 0, y: 0, width: 1100, height: 760)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        let simple = ProcessInfo.processInfo.environment["PDFX_FLIP_BENCHMARK"] == "light"
        for i in 0...10 {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(i.isMultiple(of: 2) ? CGColor(red: 0.55, green: 0.75, blue: 1, alpha: 1)
                                                 : CGColor(red: 1, green: 0.75, blue: 0.55, alpha: 1))
            ctx.fill(box)
            ctx.setLineWidth(0.8)
            for j in 0..<(simple ? 120 : 12_000) {
                let x = (j * 73 + i * 91) % 1100
                let y = (j * 137 + i * 29) % 760
                ctx.strokeEllipse(in: CGRect(x: x, y: y, width: 9, height: 6))
            }
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fill(CGRect(x: 10 + i * 90, y: 600, width: 80, height: 140))
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    static func benchmarkFlips(_ c: PDFDocumentController) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        flipFixture(url)
        c.open(url: url)
        await c.openTask?.value
        await wait { c.pdfView?.window?.isVisible == true && c.pdfView?.currentPage != nil }
        guard let view = c.pdfView, let window = view.window else { throw CocoaError(.fileReadUnknown) }
        window.setContentSize(NSSize(width: 1200, height: 850))
        c.showSidebar = true
        await pause(400)
        c.fitPage()
        await pause(600)
        print("flip window", window.frame.size, view.bounds, view.scaleFactor, window.backingScaleFactor, "rss", rss())
        let baseline = ProcessInfo.processInfo.environment["PDFX_DISABLE_PREFETCH"] != nil
        var ready = [Double](), native = [Double](), dispatch = [Double]()
        var hits = 0, partial = 0
        for index in Array(1...10) + Array((0..<10).reversed()) {
            let start = CACurrentMediaTime()
            if index > c.currentPageIndex { c.goToNextPage() } else { c.goToPreviousPage() }
            dispatch.append((CACurrentMediaTime() - start) * 1000)
            guard let canvas = view.documentView, let root = canvas.layer, let page = view.currentPage,
                  c.currentPageIndex == index, c.document?.page(at: index) === page else {
                throw CocoaError(.fileReadUnknown)
            }
            let rect = canvas.convert(view.convert(page.bounds(for: .cropBox), from: page), from: view)
            let preview = view.pageTurn.cover
            var available: Double?, complete: Double?
            var exposed = false
            repeat {
                let (loaded, total) = tileCounts(root)
                let ms = (CACurrentMediaTime() - start) * 1000
                let covered = preview?.superlayer === root && preview?.contents != nil &&
                    preview?.frame.insetBy(dx: -1, dy: -1).contains(rect) == true
                let done = total > 0 && loaded == total
                if !covered && loaded > 0 && !done { exposed = true }
                // Discard an early "complete" sample if PDFKit replaces the tiles at a new scale.
                complete = done ? (complete ?? ms) : nil
                available = covered || done ? (available ?? ms) : nil
                await pause(1)
            } while CACurrentMediaTime() - start < 0.28
            guard let available, let complete, view.pageTurn.cover == nil else {
                print("No stable PDFKit tiles for page", index + 1)
                throw CocoaError(.fileReadUnknown)
            }
            if let preview {
                guard autoreleasepool(invoking: { validPreview(preview, index: index) }) else {
                    print("Wrong preview pixels on page", index + 1)
                    throw CocoaError(.fileReadCorruptFile)
                }
                hits += 1
            }
            if exposed { partial += 1 }
            ready.append(available)
            native.append(complete)
            print("flip index", index, "dispatch", dispatch.last!, "whole", available, "tiles", complete,
                  "partial", exposed, "preview", preview != nil)
            await pause(20)
        }
        func report(_ name: String, _ values: [Double]) {
            let sorted = values.sorted()
            print(name, "ms median", (sorted[9] + sorted[10]) / 2, "p95", sorted[18])
        }
        print("prefetch", !baseline, "turns", ready.count, "hits", hits, "uncovered partial", partial, "rss", rss())
        report("dispatch", dispatch)
        report("whole page", ready)
        report("native tiles", native)
        guard baseline ? hits == 0 : hits > 0 else { throw CocoaError(.fileReadUnknown) }

        // Rapid reversal, manual zoom and an edit must never expose an obsolete page.
        c.goToNextPage()
        let first = view.pageTurn.cover
        c.goToPreviousPage()
        guard first?.superlayer == nil, c.currentPageIndex == 0 else { throw CocoaError(.fileReadUnknown) }
        c.scale(by: 1.5)
        c.goToNextPage()
        guard view.pageTurn.cover == nil else { throw CocoaError(.fileReadUnknown) }
        c.fitPage()
        await pause(400)
        guard let page = c.document?.page(at: 0) else { throw CocoaError(.fileReadUnknown) }
        let mark = PDFAnnotation(bounds: CGRect(x: 60, y: 70, width: 60, height: 40), forType: .square, withProperties: nil)
        c.addAnnotation(mark, to: page, actionName: "Edit before turn")
        c.goToPreviousPage()
        guard c.isDirty, view.pageTurn.cover == nil, view.currentPage === page else { throw CocoaError(.fileReadUnknown) }
        c.documentUndo.undo()
        print("PASS rapid reversal, manual zoom and edit invalidation")
    }

    private static func tileCounts(_ root: CALayer) -> (Int, Int) {
        var loaded = 0, total = 0
        func visit(_ layer: CALayer) {
            if String(describing: type(of: layer)) == "PDFPageLayerTile" {
                total += 1
                if layer.contents != nil { loaded += 1 }
            } else {
                layer.sublayers?.forEach(visit)
            }
        }
        visit(root)
        return (loaded, total)
    }

    // Check the unique black marker and the colour in all four quadrants.
    // Do this outside the timing loop so sampling pixels cannot slow down a turn.
    private static func validPreview(_ layer: CALayer, index: Int) -> Bool {
        guard let ctx = CGContext(data: nil, width: 110, height: 76, bitsPerComponent: 8, bytesPerRow: 440,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let pixels = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        ctx.scaleBy(x: 110 / layer.bounds.width, y: 76 / layer.bounds.height)
        layer.render(in: ctx)
        for i in 0...10 {
            let offset = 4 * (8 * 110 + 5 + 9 * i)
            if (pixels[offset] < 30) != (i == index) { return false }
        }
        for x in [24, 84] {
            for y in [22, 56] {
                let offset = 4 * (y * 110 + x)
                let delta = Int(pixels[offset]) - Int(pixels[offset + 2])
                if index.isMultiple(of: 2) ? delta > -30 : delta < 30 { return false }
            }
        }
        return true
    }
}
