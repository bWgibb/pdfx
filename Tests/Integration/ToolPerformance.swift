import AppKit
import PDFCustomCore
import PDFKit

extension AppTests {
    static func benchmarkTools(_ c: PDFDocumentController) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        fixture(url, pages: 1)
        defer { try? FileManager.default.removeItem(at: url) }
        c.open(url: url)
        await c.openTask?.value
        await wait { c.pdfView?.window?.isVisible == true && c.pdfView?.currentPage != nil }
        guard let view = c.pdfView, let window = view.window, let page = view.currentPage else {
            throw CocoaError(.fileReadUnknown)
        }
        window.setContentSize(NSSize(width: 1200, height: 850))
        c.fitPage()
        c.focusViewer()
        await pause(450)

        func measure(_ label: String, _ count: Int, _ body: (Int) -> Void) {
            var samples = [Double]()
            for i in 0..<count {
                let t = CACurrentMediaTime()
                autoreleasepool { body(i) }
                samples.append((CACurrentMediaTime() - t) * 1000)
            }
            samples.sort()
            let median = (samples[(count - 1) / 2] + samples[count / 2]) / 2
            print(label, "ms median", median, "p95", samples[count * 95 / 100], "n", count)
        }
        func mouse(_ kind: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
            let p = view.convert(view.convert(CGPoint(x: x, y: y), from: page), to: nil)
            window.sendEvent(NSEvent.mouseEvent(with: kind, location: p, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
        let modes: [ToolMode] = [.rectangle, .line, .arrow, .freehand, .textNote, .callout, .highlight, .selectAnnotation]
        func switchTool(_ mode: ToolMode) {
            key(mode.key, window: window)
            precondition(c.toolState.activeMode == mode)
        }
        measure("Shortcut", 160) { switchTool(modes[$0 % modes.count]) }
        measure("Shortcut + layout", 64) {
            switchTool(modes[$0 % modes.count])
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
        }
        for mode in [ToolMode.rectangle, .line, .arrow, .freehand] {
            switchTool(mode)
            await pause(90)
            mouse(.leftMouseDown, 100, 480)
            measure("\(mode.rawValue) drag", 240) { i in mouse(.leftMouseDragged, 100 + CGFloat(i), 510) }
            precondition(view.liveStroke?.mode == mode)
            if mode == .freehand {
                for block in 1...16 {
                    func sample(_ i: Int) {
                        let angle = CGFloat(block * 240 + i) * 0.023
                        mouse(.leftMouseDragged, 300 + 140 * cos(angle), 430 + 105 * sin(angle))
                    }
                    if block == 16 { measure("Pen tail", 240, sample) }
                    else { for i in 0..<240 { sample(i) } }
                }
                measure("Pen tail + flush", 80) { i in
                    mouse(.leftMouseDragged, 350, 420 + CGFloat(i))
                    CATransaction.flush()
                }
            }
            let t = CACurrentMediaTime()
            mouse(.leftMouseUp, 350, 510)
            print(mode.rawValue, "commit ms", (CACurrentMediaTime() - t) * 1000)
            precondition(page.annotations.count == 1 && c.isDirty)
            if mode == .freehand {
                let elements = page.annotations.first?.paths?.first?.elementCount ?? 0
                print("Ink elements", elements)
                precondition(elements >= 4160)
            }
            c.documentUndo.undo()
            precondition(page.annotations.isEmpty && !c.isDirty)
        }
        switchTool(.rectangle)
        measure("Rectangle + undo", 60) { _ in
            mouse(.leftMouseDown, 100, 500)
            mouse(.leftMouseDragged, 180, 530)
            mouse(.leftMouseUp, 180, 530)
            precondition(page.annotations.count == 1)
            c.documentUndo.undo()
        }
        print("Simple page RSS", rss())
        let style = AnnotationStyle()
        let box = AnnotationToolController.makeText("Check", bounds: CGRect(x: 300, y: 340, width: 100, height: 35),
            font: TextMarkup.font(nil, size: 16), style: style)
        let arrow = AnnotationToolController.makeDraftAnnotation(mode: .arrow, start: .zero, style: style)
        AnnotationToolController.updateDraftAnnotation(arrow, start: CGPoint(x: 300, y: 350), end: CGPoint(x: 150, y: 120))
        TextMarkup.pair(box: box, arrow: arrow)
        switchTool(.selectAnnotation)
        for count in [0, 1000] {
            if count > 0 { page.removeAnnotation(box); page.removeAnnotation(arrow) }
            for i in 0..<count {
                let bounds = CGRect(x: (i % 40) * 12 + 12, y: (i / 40) * 10 + 10, width: 8, height: 8)
                page.addAnnotation(PDFAnnotation(bounds: bounds, forType: .square, withProperties: nil))
            }
            page.addAnnotation(arrow)
            page.addAnnotation(box)
            c.selectedAnnotation = box
            await pause(350)
            mouse(.leftMouseDown, 320, 355)
            measure("Move callout \(count)", 240) { i in mouse(.leftMouseDragged, 320 + CGFloat(i % 41), 355) }
            measure("Move + flush \(count)", 80) { i in
                mouse(.leftMouseDragged, 320 + CGFloat(i % 41), 355)
                CATransaction.flush()
            }
            mouse(.leftMouseUp, 358, 355)
            precondition(abs(box.bounds.minX - 338) < 0.1 && abs(arrow.bounds.minX + arrow.endPoint.x - 150) < 0.1)
            c.documentUndo.undo()
            precondition(abs(box.bounds.minX - 300) < 0.1)
            // Include setup, release, undo and layer submission. A fast move
            // handler alone could just shift the work to the end of a drag.
            measure("Full drag + undo \(count)", 7) { _ in
                mouse(.leftMouseDown, 320, 355)
                for i in 1...120 {
                    mouse(.leftMouseDragged, 320 + CGFloat(i) / 3, 355)
                    CATransaction.flush()
                }
                mouse(.leftMouseUp, 360, 355)
                precondition(abs(box.bounds.minX - 340) < 0.1 && arrow.shouldDisplay && box.shouldDisplay)
                c.documentUndo.undo()
                CATransaction.flush()
                precondition(abs(box.bounds.minX - 300) < 0.1 && !c.isDirty)
            }
            view.startTyping(page: page, start: .zero, end: .zero, existing: box)
            guard let field = window.firstResponder as? NSTextView else { throw CocoaError(.fileReadUnknown) }
            measure("Inline typing \(count)", 80) { _ in
                field.insertText("x", replacementRange: field.selectedRange())
            }
            precondition(field.string.count == 80)
            view.typingPreview?.commitText(cancel: true)
            measure("Inspector typing \(count)", 60) { i in c.updateNote(box, text: "Note \(i)") }
            precondition(box.contents == "Note 59")
            for _ in 0..<60 { c.documentUndo.undo() }
            precondition(!c.isDirty && box.contents == "Check")
        }
        print("Dense page RSS", rss())
        print("TOOL BENCHMARK COMPLETE")
    }
}
