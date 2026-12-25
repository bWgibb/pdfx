import AppKit
import PDFCustomCore
import PDFKit

extension AppTests {
    static func testMarkup(_ c: PDFDocumentController, _ view: CustomPDFView, _ window: NSWindow, _ sample: URL) async {
        let dir = URL(fileURLWithPath: ".build/native")
        let result = dir.appendingPathComponent("removal-test.pdf")
        let notes = dir.appendingPathComponent("notes-test.pdf")
        guard let page = c.document?.page(at: 0) else { return }
        func mouse(_ kind: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1) {
            let p = view.convert(view.convert(point, from: page), to: nil)
            window.sendEvent(NSEvent.mouseEvent(with: kind, location:p, modifierFlags:[], timestamp:ProcessInfo.processInfo.systemUptime, windowNumber:window.windowNumber, context:nil, eventNumber:0, clickCount:clicks, pressure:1)!)
        }
        func gesture(_ start: CGPoint, _ end: CGPoint, clicks: Int = 1) {
            mouse(.leftMouseDown, start, clicks: clicks)
            mouse(.leftMouseDragged, end, clicks: clicks)
            mouse(.leftMouseUp, end, clicks: clicks)
        }
        func type(_ content: String) {
            guard let field = window.firstResponder as? NSTextView else { check(false,"inline text editor focused"); return }
            field.insertText(content, replacementRange:field.selectedRange())
            key("\r", window:window)
        }
        c.focusViewer()
        key("t",window:window)
        await pause()
        let cancelPoint = CGPoint(x: 140, y: 520)
        gesture(cancelPoint, cancelPoint)
        await pause(80)
        if let field = window.firstResponder as? NSTextView {
            field.insertText("Cancelled", replacementRange:field.selectedRange())
            key("\u{1b}",window:window)
            await pause(80)
        }
        check(page.annotations.isEmpty && view.typingPreview == nil && !c.isDirty, "Escape cancels text without adding a box")
        gesture(CGPoint(x:65,y:550), CGPoint(x:230,y:500))
        await pause()
        check((window.firstResponder as? NSTextView)?.string == "" && page.annotations.isEmpty,"blank inline text box")
        if let field = window.firstResponder as? NSTextView {
            field.insertText("A long multiline note for a drawing\nSecond line", replacementRange:field.selectedRange())
            await pause(130)
            if let root = window.contentView, let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
                root.cacheDisplay(in: root.bounds, to: bitmap)
                try? bitmap.representation(using:.png,properties:[:])?.write(to:dir.appendingPathComponent("inline-test.png"))
            }
            key("\r", window:window)
        }
        await pause()
        if let box = page.annotations.first {
            check(box.type == "FreeText" && box.bounds.height > 52 && abs(box.bounds.width - 165) < 1, "text wraps and grows in dragged width")
            let old = box.bounds
            c.setNoteFont(box, font:TextMarkup.font("HelveticaNeue-Bold", size: 24))
            check(box.font?.pointSize == 24 && box.bounds.height > old.height, "font size reflows text")
            c.documentUndo.undo()
            check(box.bounds == old && box.font?.pointSize == 16, "undo font change")
            let p = CGPoint(x:box.bounds.midX,y:box.bounds.midY)
            gesture(p,p,clicks:2)
            await pause()
            type("Replace this note")
            check(box.contents == "Replace this note" && page.annotations.count == 1, "double-click edits existing text")
        } else { check(false,"text committed") }
        c.setToolMode(.callout)
        await pause()
        gesture(CGPoint(x:90,y:400),CGPoint(x:300,y:470))
        await pause()
        type("Check the conduit")
        await pause()
        if let box = page.annotations.last, let arrow = TextMarkup.partner(box) {
            check(arrow.type == "Line" && arrow.endLineStyle == .closedArrow,"callout arrow attached")
            let tip = arrow.bounds.minX + arrow.endPoint.x
            let start = arrow.bounds.minX + arrow.startPoint.x
            c.setToolMode(.selectAnnotation)
            await pause(100)
            let origin = CGPoint(x:box.bounds.midX, y:box.bounds.midY)
            let beforeMove = box.bounds
            let beforeArrow = arrow.bounds
            let destination = CGPoint(x: origin.x + 45, y: origin.y)
            mouse(.leftMouseDown, origin)
            mouse(.leftMouseDragged, destination)
            await pause(50)
            let draft = view.documentView?.subviews.compactMap { $0 as? MarkPreview }.last
            let label = draft?.layer?.sublayers?.last
            let image = label?.contents.flatMap { CFGetTypeID($0 as CFTypeRef) == CGImage.typeID ? ($0 as! CGImage) : nil }
            check(draft?.ink.path != nil && image != nil && box.bounds == beforeMove && arrow.bounds == beforeArrow &&
                  !box.shouldDisplay && !arrow.shouldDisplay, "live drag previews the pair before committing geometry")
            if let image {
                let bitmap = NSBitmapImageRep(cgImage: image)
                var textPixels = 0
                for x in 4..<(image.width - 4) {
                    for y in 4..<(image.height - 4) {
                        if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                           color.alphaComponent > 0.5 && color.redComponent - color.greenComponent > 0.3 {
                            textPixels += 1
                        }
                    }
                }
                check(textPixels > 8, "moving callout contains readable red text")
            }
            c.setToolMode(.line)
            check(box.shouldDisplay && arrow.shouldDisplay && box.bounds == beforeMove && arrow.bounds == beforeArrow &&
                  draft?.superview == nil, "changing tools cancels drag and restores both originals")
            c.setToolMode(.selectAnnotation)
            c.selectedAnnotation = box
            await pause(100)
            gesture(origin,CGPoint(x: origin.x+45,y:origin.y))
            await pause(120)
            check(abs(arrow.bounds.minX + arrow.endPoint.x - tip) < 1 && abs(arrow.bounds.minX + arrow.startPoint.x - start) > 10,"callout target stays put")
            check(box.shouldDisplay && arrow.shouldDisplay && abs(box.bounds.minX - beforeMove.minX - 45) < 1,
                  "release commits final callout and restores visibility")
            c.documentUndo.undo()
            check(box.bounds == beforeMove && box.shouldDisplay && arrow.shouldDisplay, "one undo reverses complete move")
            c.documentUndo.redo()
            check(abs(box.bounds.minX - beforeMove.minX - 45) < 1 && arrow.shouldDisplay, "redo restores the move")
            let width = CGFloat(c.annotationStyle.lineWidth)
            check(box.border?.lineWidth == width && arrow.border?.lineWidth == width, "callout matches drawing weight")
            check(box.bounds.width < 200, "short callout avoids excess opaque space")
            // Inspect a strip at 4x. PDFKit can draw the live border as a
            // fixed number of screen pixels despite recording points on disk.
            if let strip = CGContext(data:nil, width:64, height:8, bitsPerComponent:8, bytesPerRow:256,
                                     space:CGColorSpaceCreateDeviceRGB(), bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue),
               let pixels = strip.data?.assumingMemoryBound(to: UInt8.self) {
                strip.setFillColor(NSColor.white.cgColor)
                strip.fill(CGRect(x:0,y:0,width:64,height:8))
                strip.scaleBy(x:4,y:4)
                strip.translateBy(x:-box.bounds.minX,y: -box.bounds.minY-4)
                box.draw(with:.cropBox,in:strip)
                let red = (0..<64).prefix { pixels[4 * $0] > 150 && pixels[4 * $0 + 1] < 120 }.count
                check(abs(CGFloat(red) - width * 4) <= 1, "live callout border uses the text colour and scales with zoom (\(red) px)")
            } else { check(false, "live callout border sample") }
            func leaderStart() -> CGPoint { CGPoint(x: arrow.bounds.minX + arrow.startPoint.x, y: arrow.bounds.minY + arrow.startPoint.y) }
            func tipPoint() -> CGPoint { CGPoint(x: arrow.bounds.minX + arrow.endPoint.x, y: arrow.bounds.minY + arrow.endPoint.y) }
            func startsAtNearestMidpoint() -> Bool {
                let b = box.bounds, tip = tipPoint()
                let mids = [CGPoint(x: b.minX, y: b.midY), CGPoint(x: b.maxX, y: b.midY), CGPoint(x: b.midX, y: b.minY), CGPoint(x: b.midX, y: b.maxY)]
                let nearest = mids.min { hypot($0.x - tip.x, $0.y - tip.y) < hypot($1.x - tip.x, $1.y - tip.y) }!
                return hypot(leaderStart().x - nearest.x, leaderStart().y - nearest.y) < 0.5
            }
            check(startsAtNearestMidpoint(), "leader starts at the box side midpoint nearest the tip")
            // Bluebeam-style editing with the text tool: handles resize, the tip
            // handle moves the arrow, and the leader moves the whole callout.
            c.setToolMode(.selectText)
            await pause()
            let grab = CGPoint(x: box.bounds.midX, y: box.bounds.midY)
            gesture(grab, grab)
            await pause()
            check(c.selectedAnnotation === box && c.toolState.activeMode == .selectText, "text tool selects a callout")
            check(view.selectionOverlay?.isHidden == false && view.selectionOverlay?.superview != nil, "selected callout shows handles")
            let before = box.bounds, tipBefore = tipPoint()
            gesture(CGPoint(x: before.maxX, y: before.midY), CGPoint(x: before.maxX + 60, y: before.midY))
            await pause()
            check(abs(box.bounds.width - before.width - 60) < 1 && box.bounds.minX == before.minX &&
                  hypot(tipPoint().x - tipBefore.x, tipPoint().y - tipBefore.y) < 0.5 && startsAtNearestMidpoint(),
                  "side handle widens the box and keeps the tip")
            c.documentUndo.undo()
            check(box.bounds == before && startsAtNearestMidpoint(), "one undo reverses a resize")
            gesture(CGPoint(x: before.minX, y: before.midY), CGPoint(x: before.maxX + 200, y: before.midY))
            await pause()
            if let font = box.font, let text = box.contents {
                check(box.bounds.width >= 3 * font.pointSize - 0.5 &&
                      box.bounds.height >= TextMarkup.minimumHeight(text, font: font, width: box.bounds.width) - 0.5,
                      "narrowing a box keeps its text visible")
            }
            c.documentUndo.undo()
            gesture(CGPoint(x: before.maxX, y: before.maxY), CGPoint(x: before.maxX + 30, y: before.maxY + 40))
            await pause()
            check(abs(box.bounds.maxX - before.maxX - 30) < 1 && abs(box.bounds.maxY - before.maxY - 40) < 1 &&
                  abs(box.bounds.minY - before.minY) < 0.5 && abs(box.bounds.minX - before.minX) < 0.5,
                  "corner handle resizes both ways from the opposite corner")
            c.documentUndo.undo()
            check(box.bounds == before, "undo corner resize")
            let newTip = CGPoint(x: tipBefore.x + 20, y: tipBefore.y - 30)
            gesture(tipBefore, newTip)
            await pause()
            check(hypot(tipPoint().x - newTip.x, tipPoint().y - newTip.y) < 1 && box.bounds == before && startsAtNearestMidpoint(),
                  "tip handle moves only the arrow tip")
            c.documentUndo.undo()
            check(hypot(tipPoint().x - tipBefore.x, tipPoint().y - tipBefore.y) < 0.5, "undo restores the tip")
            let mid = CGPoint(x: (leaderStart().x + tipBefore.x) / 2, y: (leaderStart().y + tipBefore.y) / 2)
            gesture(mid, CGPoint(x: mid.x + 25, y: mid.y + 15))
            await pause()
            check(abs(box.bounds.minX - before.minX - 25) < 0.5 && abs(box.bounds.minY - before.minY - 15) < 0.5 &&
                  hypot(tipPoint().x - tipBefore.x - 25, tipPoint().y - tipBefore.y - 15) < 0.5 && box.bounds.size == before.size,
                  "dragging the leader moves the whole callout")
            c.documentUndo.undo()
            check(box.bounds == before && hypot(tipPoint().x - tipBefore.x, tipPoint().y - tipBefore.y) < 0.5, "undo whole-callout move")
            gesture(CGPoint(x: before.midX, y: before.midY), CGPoint(x: before.midX - 30, y: before.midY + 20))
            await pause()
            check(abs(box.bounds.minX - before.minX + 30) < 0.5 && hypot(tipPoint().x - tipBefore.x, tipPoint().y - tipBefore.y) < 0.5 &&
                  startsAtNearestMidpoint(), "dragging the box with the text tool moves it and re-anchors the leader")
            c.documentUndo.undo()
            await pause()
            let away = CGPoint(x: before.minX, y: before.maxY + 60)
            check(view.bounds.contains(view.convert(away, from: page)) && page.annotation(at: away) == nil, "blank point beside the callout is visible")
            // PDFKit's text selection tracks the mouse until a real mouse-up,
            // so queue the release before the press.
            let release = view.convert(view.convert(away, from: page), to: nil)
            NSApp.postEvent(NSEvent.mouseEvent(with: .leftMouseUp, location: release, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!, atStart: false)
            mouse(.leftMouseDown, away)
            await pause()
            check(c.selectedAnnotation == nil && view.selectionOverlay?.isHidden != false, "clicking away clears the selection and handles")
            c.setToolMode(.selectAnnotation)
            c.selectedAnnotation = box
            await pause()
            let blank = CGPoint(x: 270, y: 402)
            gesture(blank, blank)
            check(c.selectedAnnotation == nil, "blank space inside leader bounds does not select a callout")
            await pause()
            let onLeader = CGPoint(x: arrow.bounds.minX + (arrow.startPoint.x + arrow.endPoint.x)/2, y: arrow.bounds.minY + (arrow.startPoint.y + arrow.endPoint.y)/2)
            gesture(onLeader, onLeader)
            check(c.selectedAnnotation === box, "clicking the leader selects its box")
            await pause()
            let crop = page.bounds(for: .cropBox)
            let centre = CGPoint(x:box.bounds.midX, y:box.bounds.midY)
            gesture(centre, CGPoint(x:crop.minX+3, y:crop.maxY-3))
            check(crop.contains(box.bounds), "dragging a callout into a corner keeps all text on the page")
            c.documentUndo.undo()
            await pause()
            gesture(centre, CGPoint(x:90,y:400))
            check(!box.bounds.insetBy(dx:-10,dy:-10).contains(CGPoint(x:90,y:400)), "moving a callout leaves the arrow visible")
            c.documentUndo.undo()
            await pause()
            c.setToolMode(.callout)
            await pause()
            let edgeTip = CGPoint(x:crop.maxX-110, y:250)
            gesture(edgeTip, CGPoint(x:crop.maxX-48,y:250))
            await pause()
            type("Check clearance")
            await pause()
            if let edge = page.annotations.last, edge !== box {
                check(!edge.bounds.insetBy(dx:-10,dy:-10).contains(edgeTip) && crop.contains(edge.bounds), "edge callout leaves its own target clear")
                let mid = CGPoint(x:edge.bounds.midX,y:edge.bounds.midY)
                gesture(mid, mid, clicks:2)
                await pause()
                if let field = window.firstResponder as? NSTextView {
                    let inset = field.textContainerInset.width + (field.textContainer?.lineFragmentPadding ?? 0)
                    check(abs(inset - 2) < 0.1, "inline text uses the PDF text inset")
                    key("\u{1b}",window:window)
                } else { check(false,"edge callout reopens for editing") }
                c.documentUndo.undo()
            } else { check(false,"edge callout created") }
            c.setToolMode(.selectAnnotation)
            await pause()
            c.removeAnnotation(box,from:page,actionName:"Delete Callout")
            check(page.annotations.count == 1,"delete callout as one")
            c.documentUndo.undo()
            check(page.annotations.count == 3,"undo restores callout")
            await pause(150)
            let savedBounds = box.bounds
            mouse(.leftMouseDown, CGPoint(x: savedBounds.midX, y: savedBounds.midY))
            mouse(.leftMouseDragged, CGPoint(x: savedBounds.midX - 12, y: savedBounds.midY))
            check(!box.shouldDisplay && !arrow.shouldDisplay, "save test starts during a real preview")
            c.save(to:notes)
            let reload = PDFDocument(url: notes)
            let box2 = reload?.page(at:0)?.annotations.first { $0.contents == "Check the conduit" }
            check(box2.flatMap { TextMarkup.partner($0) }?.type == "Line", "callout linked after reopen")
            check(box.shouldDisplay && arrow.shouldDisplay && box.bounds == savedBounds &&
                  box2?.shouldDisplay == true && box2.flatMap { TextMarkup.partner($0) }?.shouldDisplay == true,
                  "save mid-drag cancels preview and writes both marks visibly")
            check(box2?.border?.lineWidth == width && box2.flatMap { TextMarkup.partner($0) }?.border?.lineWidth == width, "callout line weight survives save and reopen")
            // The saved appearance carries the coloured border to other readers.
            if let saved = box2, saved.hasAppearanceStream,
               let strip = CGContext(data:nil, width:64, height:8, bitsPerComponent:8, bytesPerRow:256,
                                     space:CGColorSpaceCreateDeviceRGB(), bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue),
               let pixels = strip.data?.assumingMemoryBound(to: UInt8.self) {
                strip.setFillColor(NSColor.white.cgColor)
                strip.fill(CGRect(x:0,y:0,width:64,height:8))
                strip.scaleBy(x:4,y:4)
                strip.translateBy(x:-saved.bounds.minX,y: -saved.bounds.minY-4)
                saved.draw(with:.cropBox,in:strip)
                let red = (0..<64).prefix { pixels[4 * $0] > 150 && pixels[4 * $0 + 1] < 120 }.count
                check(abs(CGFloat(red) - width * 4) <= 2, "saved callout border uses the text colour (\(red) px)")
            } else { check(false, "saved callout appearance") }
            for face in ["IBMPlexSans", "IBMPlexSans-Bold", "IBMPlexSerif-Regular", "IBMPlexSerif-Bold"] {
                let font = TextMarkup.font(face, size: 16)
                check(TextMarkup.faces.contains(face) && font.fontName == face && font.displayName?.hasPrefix("IBM Plex") == true,
                      "font menu offers \(font.displayName ?? face)")
            }
            c.setNoteFont(box, font: TextMarkup.font("IBMPlexSerif-Regular", size: 16))
            c.save(to: notes)
            let plex = PDFDocument(url: notes)?.page(at: 0)?.annotations.first { $0.contents == "Check the conduit" }
            check(box.font?.fontName == "IBMPlexSerif-Regular" && plex?.font?.fontName == "IBMPlexSerif-Regular",
                  "IBM Plex Serif text survives save and reopen")
            c.documentUndo.undo()
        } else { check(false,"callout created") }
        // Highlight: text under the pointer gives a text highlight; a drawing
        // area, or Shift, gives an area highlight.
        c.setToolMode(.highlight)
        c.fitPage()
        await pause(250)
        let onText = CGPoint(x: 70, y: 708), bandStart = CGPoint(x: 320, y: 600), bandEnd = CGPoint(x: 480, y: 660)
        check(view.highlightStartsOnText(at: view.convert(onText, from: page)), "highlight finds selectable text under the pointer")
        check(!view.highlightStartsOnText(at: view.convert(bandStart, from: page)), "highlight finds no text in a filled drawing area")
        let before = page.annotations.count
        gesture(bandStart, bandEnd)
        await pause()
        if page.annotations.count == before + 1, let area = page.annotations.last, area.type == "Highlight" {
            check(abs(area.bounds.width - 160) < 1 && abs(area.bounds.height - 60) < 1 && area.quadrilateralPoints?.count == 4,
                  "drag away from text draws an area highlight")
            c.documentUndo.undo()
            check(page.annotations.count == before, "one undo removes the area highlight")
        } else { check(false, "area highlight created") }
        func shifted(_ kind: NSEvent.EventType, _ point: CGPoint) {
            let p = view.convert(view.convert(point, from: page), to: nil)
            window.sendEvent(NSEvent.mouseEvent(with: kind, location: p, modifierFlags: [.shift], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
        shifted(.leftMouseDown, CGPoint(x: 60, y: 702))
        shifted(.leftMouseDragged, CGPoint(x: 200, y: 726))
        shifted(.leftMouseUp, CGPoint(x: 200, y: 726))
        await pause()
        if page.annotations.count == before + 1, let area = page.annotations.last, area.type == "Highlight" {
            check(abs(area.bounds.width - 140) < 1 && abs(area.bounds.height - 24) < 1, "Shift-drag over text draws an area highlight")
            c.documentUndo.undo()
        } else { check(false, "Shift area highlight created") }
        c.setToolMode(.redact)
        c.fitPage()
        await pause(250)
        check(view.bounds.contains(view.convert(CGPoint(x:32,y:745),from:page)), "redaction target visible after inspector closes")
        gesture(CGPoint(x:32,y:745), CGPoint(x:480,y:680))
        await pause()
        if c.pendingRemovals.isEmpty {
            print("No removal", c.toolState.activeMode, c.errorMessage as Any, view.currentPage === page, view.bounds, view.convert(CGPoint(x:32,y:745),from:page))
        }
        check(c.pendingRemovals.count == 1 && c.pendingRemovals.first?.removalColor == .black,"black mark pending")
        c.documentUndo.undo()
        check(c.pendingRemovals.isEmpty,"undo removal")
        c.documentUndo.redo()
        check(c.pendingRemovals.count == 1,"redo removal")
        c.setToolMode(.whiteout)
        await pause()
        gesture(CGPoint(x:260,y:660),CGPoint(x:170,y:600))
        await pause()
        check(c.pendingRemovals.count == 2 && c.pendingRemovals.last?.removalColor == .white,"whiteout reverse drag")
        guard c.pendingRemovals.count == 2 else { c.markSaved(); return }
        if let source = c.documentURL {
            c.save(to:source)
            check(c.errorMessage != nil && c.isDirty,"removals cannot overwrite original")
            c.errorMessage = nil
        }
        for n in 1...4 {
            let p = c.document!.page(at:n)!
            p.setBounds(CGRect(x:20,y:15,width:560,height:755),for:.cropBox)
            p.rotation = (n-1)*90
            for original in Array(c.pendingRemovals.prefix(2)) {
                let mask = PDFAnnotation(bounds: original.bounds, forType:.square,withProperties:nil)
                mask.setValue(original.value(forAnnotationKey:.name)!, forAnnotationKey:.name)
                mask.color = .clear
                mask.interiorColor = .clear
                c.addAnnotation(mask,to:p,actionName:"Test")
            }

        }
        c.save(to:result)
        await pause(280)

        check(c.documentURL?.standardizedFileURL == result.standardizedFileURL && !c.isDirty && c.pendingRemovals.isEmpty && c.document?.pageCount == 5, "apply removals saves new copy")
        check(c.document?.string?.contains("Jacket") != true && c.document?.page(at:0)?.annotations.isEmpty == true && PDFDocument(url:sample)?.string?.contains("Jacket") == true,"copy drops hidden text and preserves original")
        if c.isDirty { c.markSaved() }
        c.errorMessage = nil
    }
}
