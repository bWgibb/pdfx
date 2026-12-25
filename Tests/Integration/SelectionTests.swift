import AppKit
import PDFCustomCore
import PDFKit

// Selecting, moving and deleting markups with the select tools, through real
// window events at Fit Page, as a reviewer does after drawing.
extension AppTests {
    static func testSelection(_ c: PDFDocumentController, _ view: CustomPDFView, _ window: NSWindow) async {
        let source = URL(fileURLWithPath: ".build/native/selection-test.pdf")
        fixture(source, pages: 2)
        c.open(url: source)
        await c.openTask?.value
        await pause(400)
        guard let page = c.document?.page(at: 0) else { check(false, "open selection fixture"); return }
        c.focusViewer()
        c.fitPage()
        await pause(300)

        func mouse(_ kind: NSEvent.EventType, _ point: CGPoint) {
            let p = view.convert(view.convert(point, from: page), to: nil)
            window.sendEvent(NSEvent.mouseEvent(with: kind, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
        func click(_ point: CGPoint) async {
            mouse(.leftMouseDown, point)
            mouse(.leftMouseUp, point)
            await pause()
        }
        // Pauses between events let SwiftUI lay out mid-drag, as during a real drag.
        func drag(_ points: [CGPoint]) async {
            mouse(.leftMouseDown, points[0])
            await pause(250)
            for p in points.dropFirst() { mouse(.leftMouseDragged, p); await pause(30) }
            mouse(.leftMouseUp, points.last!)
            await pause(200)
        }
        // PDFKit's text selection tracks the mouse inside mouseDown until a
        // queued release, so queue the rest of the gesture before the press.
        func textGesture(_ points: [CGPoint]) async {
            for (i, point) in points.enumerated().dropFirst() {
                let p = view.convert(view.convert(point, from: page), to: nil)
                NSApp.postEvent(NSEvent.mouseEvent(with: i == points.count - 1 ? .leftMouseUp : .leftMouseDragged, location: p,
                                                   modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!,
                                atStart: false)
            }
            mouse(.leftMouseDown, points[0])
            await pause(250)
        }
        var outlined: Bool { view.selectionOverlay?.superview != nil && view.selectionOverlay?.isHidden == false }
        func moved(_ mark: PDFAnnotation, from old: CGRect, by dx: CGFloat, _ dy: CGFloat) -> Bool {
            abs(mark.bounds.minX - old.minX - dx) < 0.5 && abs(mark.bounds.minY - old.minY - dy) < 0.5 && mark.bounds.size == old.size
        }

        // A rectangle drawn with R, then Escape back to Select Text (V).
        key("r", window: window)
        await drag([CGPoint(x: 100, y: 300), CGPoint(x: 180, y: 350), CGPoint(x: 250, y: 400)])
        guard let rect = page.annotations.last, rect.type == "Square" else { check(false, "draw rectangle"); return }
        key("\u{1b}", window: window)
        await pause()
        check(c.toolState.activeMode == .selectText && c.selectedAnnotation == nil && !outlined, "Escape returns to V with nothing selected")
        await click(CGPoint(x: 175, y: 350))
        check(c.selectedAnnotation === rect && outlined, "V: a click inside a drawn rectangle selects and outlines it")
        var old = rect.bounds
        await drag([CGPoint(x: 175, y: 350), CGPoint(x: 195, y: 340), CGPoint(x: 215, y: 330)])
        check(moved(rect, from: old, by: 40, -20) && c.selectedAnnotation === rect, "V: dragging the rectangle moves it")
        c.documentUndo.undo()
        check(rect.bounds == old, "one undo puts the rectangle back")
        c.documentUndo.redo()
        check(moved(rect, from: old, by: 40, -20), "redo moves it again")
        key("\u{7f}", window: window)
        await pause()
        check(!page.annotations.contains(rect) && c.selectedAnnotation == nil && !outlined, "V: Delete removes the selected rectangle")
        c.documentUndo.undo()
        await pause()
        check(page.annotations.contains(rect), "undo restores the deleted rectangle")
        c.selectedAnnotation = nil
        await pause()

        // A pen stroke shaped like a V: only the stroke picks it up in V.
        key("d", window: window)
        await drag([CGPoint(x: 100, y: 250), CGPoint(x: 125, y: 215), CGPoint(x: 150, y: 180),
                    CGPoint(x: 175, y: 215), CGPoint(x: 200, y: 250)])
        guard let ink = page.annotations.last, ink.type == "Ink" else { check(false, "draw pen stroke"); return }
        key("\u{1b}", window: window)
        await pause()
        await click(CGPoint(x: 150, y: 240))
        check(c.selectedAnnotation == nil, "V: a click in the empty middle of a pen stroke does not pick it up")
        await click(CGPoint(x: 112.5, y: 232.5))
        check(c.selectedAnnotation === ink && outlined, "V: a click on the pen line selects it")
        old = ink.bounds
        await drag([CGPoint(x: 112.5, y: 232.5), CGPoint(x: 122.5, y: 222.5), CGPoint(x: 132.5, y: 212.5)])
        check(moved(ink, from: old, by: 20, -20), "V: dragging the pen stroke moves it")
        key(String(UnicodeScalar(NSDeleteFunctionKey)!), window: window)
        await pause()
        check(!page.annotations.contains(ink), "Forward Delete removes the selected stroke")

        // Markups written by other apps.
        let hollow = PDFAnnotation(bounds: CGRect(x: 300, y: 100, width: 200, height: 150), forType: .square, withProperties: nil)
        hollow.color = .blue
        let circle = PDFAnnotation(bounds: CGRect(x: 350, y: 400, width: 100, height: 80), forType: .circle, withProperties: nil)
        circle.color = .red
        circle.interiorColor = .yellow
        let cloud = PDFAnnotation(bounds: CGRect(x: 60, y: 440, width: 120, height: 90),
                                  // PDFKit has no Polygon constant; its subtype strings share one format.
                                  forType: PDFAnnotationSubtype(rawValue: PDFAnnotationSubtype.square.rawValue.replacingOccurrences(of: "Square", with: "Polygon")),
                                  withProperties: nil)
        cloud.color = NSColor.red
        for mark in [hollow, circle, cloud] { page.addAnnotation(mark) }
        await pause()
        await click(CGPoint(x: 400, y: 175))
        check(c.selectedAnnotation == nil, "V: the inside of an unfilled rectangle stays free for text selection")
        await click(CGPoint(x: 301, y: 175))
        check(c.selectedAnnotation === hollow, "V: an unfilled rectangle is picked up by its outline")
        await click(CGPoint(x: 400, y: 440))
        check(c.selectedAnnotation === circle && outlined, "V: another app's filled ellipse is selectable")
        old = circle.bounds
        await drag([CGPoint(x: 400, y: 440), CGPoint(x: 380, y: 450), CGPoint(x: 370, y: 455)])
        check(moved(circle, from: old, by: -30, 15), "V: the ellipse moves")
        await click(CGPoint(x: 120, y: 485))
        check(c.selectedAnnotation === cloud, "V: another app's polygon (Bluebeam cloud) is selectable")
        old = cloud.bounds
        await drag([CGPoint(x: 120, y: 485), CGPoint(x: 160, y: 485)])
        check(cloud.bounds == old && c.selectedAnnotation === cloud, "a polygon is not dragged, since other readers redraw it from its vertices")
        key("\u{7f}", window: window)
        await pause()
        check(!page.annotations.contains(cloud), "Delete removes the polygon")

        // A highlight over text: a click selects it, a drag still selects text.
        if let line = c.document?.findString("Sample", withOptions: []).first, !line.bounds(for: page).isEmpty {
            let box = line.bounds(for: page)
            let highlight = PDFAnnotation(bounds: box, forType: .highlight, withProperties: nil)
            highlight.color = NSColor.yellow.withAlphaComponent(0.5)
            page.addAnnotation(highlight)
            c.selectedAnnotation = nil
            await pause()
            await textGesture([CGPoint(x: box.midX, y: box.midY), CGPoint(x: box.midX, y: box.midY)])
            check(c.selectedAnnotation === highlight && highlight.bounds == box, "V: a click on highlighted text selects the highlight")
            await textGesture([CGPoint(x: box.minX + 2, y: box.midY), CGPoint(x: box.midX, y: box.midY), CGPoint(x: box.maxX - 2, y: box.midY)])
            check(highlight.bounds == box && c.selectedAnnotation == nil,
                  "V: a drag across highlighted text leaves the highlight in place and unselected for text selection")
            // Whether PDFKit selects text from synthetic drags, on and off a highlight (diagnostic only).
            print("NOTE text after drag on highlight:", view.currentSelection?.string ?? "nothing")
            view.clearSelection()
            if let plain = c.document?.findString("Jacket", withOptions: []).first?.bounds(for: page), !plain.isEmpty {
                await textGesture([CGPoint(x: plain.minX + 2, y: plain.midY), CGPoint(x: plain.maxX - 2, y: plain.midY)])
                print("NOTE text after drag on plain text:", view.currentSelection?.string ?? "nothing")
            }
            view.clearSelection()
        } else { check(false, "find fixture text") }

        // M: the inspector is docked for the whole tool, so a selection never
        // resizes the page under the pointer mid-drag.
        await click(CGPoint(x: 175, y: 350))
        check(c.selectedAnnotation === rect, "V selects before switching tools")
        key("m", window: window)
        await pause(400)
        check(c.selectedAnnotation === rect && outlined, "V to M keeps the selection")
        c.selectedAnnotation = nil
        await pause(300)
        let frame = view.frame, scale = view.scaleFactor
        old = rect.bounds
        await drag([CGPoint(x: 160, y: 330), CGPoint(x: 175, y: 330), CGPoint(x: 190, y: 330)])
        check(view.frame == frame && abs(view.scaleFactor - scale) < 0.0001, "M: selecting keeps the page size and position")
        check(c.selectedAnnotation === rect && moved(rect, from: old, by: 30, 0), "M: the rectangle follows the pointer exactly")
        await click(CGPoint(x: 400, y: 175))
        check(c.selectedAnnotation === hollow, "M: the inside of an unfilled rectangle selects it")
        await click(CGPoint(x: 560, y: 760))
        check(c.selectedAnnotation == nil && !outlined && view.frame == frame, "M: a click on empty page clears the selection")
        key("\u{1b}", window: window)
        await pause(300)
        c.isDirty = false
    }
}
