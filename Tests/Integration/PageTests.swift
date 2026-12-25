import AppKit
import PDFCustomCore
import PDFKit

// Thumbnail sidebar page editing through window events: drag to reorder,
// multiple selection, the context menu, extraction and undo.
extension AppTests {
    static func testPages(_ c: PDFDocumentController, _ view: CustomPDFView, _ window: NSWindow) async {
        let dir = URL(fileURLWithPath: ".build/native")
        let source = dir.appendingPathComponent("pages-test.pdf")
        let extracted = dir.appendingPathComponent("pages-extract.pdf")
        let redactedOut = dir.appendingPathComponent("pages-extract-redacted.pdf")
        let saved = dir.appendingPathComponent("pages-saved.pdf")
        for url in [extracted, redactedOut, saved] { try? FileManager.default.removeItem(at: url) }
        fixture(source, pages: 6)
        c.open(url: source)
        await c.openTask?.value
        await pause(400)
        c.showSidebar = true
        c.sidebarMode = .thumbnails
        await pause(300)
        guard let document = c.document, let thumbs = c.thumbnails, thumbs.frames.count == 6 else {
            check(false, "open pages fixture with thumbnails"); return
        }
        func order() -> [Int] {
            (0..<document.pageCount).map { i in
                Int(document.page(at: i)?.string?.components(separatedBy: "page ").last?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0
            }
        }
        func location(_ index: Int, dy: CGFloat = 0) -> NSPoint {
            let r = thumbs.frames[index]
            return thumbs.convert(NSPoint(x: r.midX, y: r.midY + dy), to: nil)
        }
        func event(_ kind: NSEvent.EventType, _ at: NSPoint, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.mouseEvent(with: kind, location: at, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        // The sidebar tracks a press until release, so queue the rest first.
        func press(_ start: NSPoint, then rest: [NSEvent], flags: NSEvent.ModifierFlags = []) async {
            for e in rest { NSApp.postEvent(e, atStart: false) }
            window.sendEvent(event(.leftMouseDown, start, flags))
            await pause(250)
        }
        func gap(after index: Int) -> NSPoint {
            let r = thumbs.frames[index]
            return thumbs.convert(NSPoint(x: r.midX, y: r.maxY + 12), to: nil)
        }
        func waitForPreviews(_ indices: [Int]) async {
            await wait {
                thumbs.displayIfNeeded()
                return indices.allSatisfy { thumbs.cachedImage($0) != nil }
            }
        }
        check(order() == [1, 2, 3, 4, 5, 6], "pages fixture in order")

        // A markup on page 2 and a pending redaction on page 4.
        let rect = PDFAnnotation(bounds: CGRect(x: 100, y: 100, width: 120, height: 60), forType: .square, withProperties: nil)
        AnnotationToolController.apply(style: c.annotationStyle, to: rect)
        if let second = document.page(at: 1) { c.addAnnotation(rect, to: second, actionName: "Add Rectangle") }
        c.goToPage(index: 3)
        await pause(200)
        if let fourth = document.page(at: 3) {
            c.setToolMode(.redact)
            func mouse(_ kind: NSEvent.EventType, _ point: CGPoint) {
                window.sendEvent(event(kind, view.convert(view.convert(point, from: fourth), to: nil)))
            }
            mouse(.leftMouseDown, CGPoint(x: 50, y: 690))
            mouse(.leftMouseDragged, CGPoint(x: 200, y: 720))
            mouse(.leftMouseUp, CGPoint(x: 300, y: 740))
            await pause()
            c.escapeToSelect()
        }
        check(c.pendingRemovals.count == 1 && c.pendingRemovals.first?.page === document.page(at: 3), "redaction pending on page 4")
        c.goToPage(index: 0)
        await pause(300)
        await waitForPreviews([0, 1, 2])
        let previews = (0..<3).map { thumbs.cachedImage($0) }

        // Drag page 1 below page 2.
        let start = location(0)
        await press(start, then: [event(.leftMouseDragged, NSPoint(x: start.x, y: start.y - 20)),
                                  event(.leftMouseDragged, gap(after: 1)), event(.leftMouseUp, gap(after: 1))])
        check(order() == [2, 1, 3, 4, 5, 6] && c.isDirty, "dragging a thumbnail moves the page (\(order()))")
        check(thumbs.chosen == IndexSet(integer: 1) && thumbs.dropGap == nil && thumbs.subviews.isEmpty, "moved page stays selected; drag visuals removed")
        check(thumbs.cachedImage(1) === previews[0] && thumbs.cachedImage(0) === previews[1] && thumbs.cachedImage(2) === previews[2],
              "moved pages keep their previews without rendering again")
        check(rect.page === document.page(at: 0) && c.pendingRemovals.first?.page === document.page(at: 3), "markups travel with their pages")
        c.documentUndo.undo()
        await pause()
        check(order() == [1, 2, 3, 4, 5, 6] && thumbs.cachedImage(0) === previews[0], "one undo restores the order and previews")
        c.documentUndo.redo()
        await pause()
        check(order() == [2, 1, 3, 4, 5, 6], "redo moves it again")
        c.documentUndo.undo()
        await pause()

        // Escape cancels a drag.
        let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                      charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
        await press(location(0), then: [event(.leftMouseDragged, gap(after: 1)), escape, event(.leftMouseUp, gap(after: 1))])
        check(order() == [1, 2, 3, 4, 5, 6] && thumbs.subviews.isEmpty, "Escape cancels a drag")

        // Command-click two pages, then drag them together below page 3.
        window.sendEvent(event(.leftMouseDown, location(0), .command))
        window.sendEvent(event(.leftMouseDown, location(1), .command))
        await pause()
        check(thumbs.chosen == IndexSet(integer: 1), "Command-click toggles pages off and on")
        window.sendEvent(event(.leftMouseDown, location(0), .command))
        await pause()
        check(thumbs.chosen == IndexSet([0, 1]), "Command-click adds a page")
        // The pending-removal banner can push this drop point below the list.
        // Bring it into view before converting the drag coordinates to the window.
        let target = thumbs.frames[2]
        thumbs.scrollToVisible(NSRect(x: target.midX, y: target.midY, width: 1, height: 20))
        await press(location(1), then: [event(.leftMouseDragged, location(1, dy: 30)), event(.leftMouseDragged, location(2, dy: 8)),
                                        event(.leftMouseUp, location(2, dy: 8))])
        check(order() == [3, 1, 2, 4, 5, 6] && thumbs.chosen == IndexSet([1, 2]), "dragging two chosen pages moves both in order (\(order()))")
        c.documentUndo.undo()
        await pause()

        // A click without dragging still turns to the page.
        await press(location(2), then: [event(.leftMouseUp, location(2))])
        check(c.currentPageIndex == 2 && thumbs.chosen == IndexSet(integer: 2), "a click on a thumbnail turns to its page")
        thumbs.scrollToVisible(thumbs.frames[0])
        window.sendEvent(event(.leftMouseDown, location(0), .shift))
        await pause()
        check(thumbs.chosen == IndexSet(integersIn: 0...2), "Shift-click selects a range")

        // Context menu.
        func menu(at index: Int) -> NSMenu? {
            thumbs.menu(for: event(.rightMouseDown, location(index)))
        }
        func run(_ menu: NSMenu?, _ title: String) -> Bool {
            guard let menu, let i = menu.items.firstIndex(where: { $0.title == title }), menu.items[i].isEnabled else { return false }
            menu.performActionForItem(at: i)
            return true
        }
        let titles = menu(at: 1)?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? []
        check(titles == ["Rotate Left", "Rotate Right", "Duplicate 3 Pages", "Insert Blank Page After", "Insert Pages from File…",
                         "Extract 3 Pages…", "Delete 3 Pages", "Select All Pages"],
              "right-click inside the selection offers its actions (\(titles))")
        thumbs.choose(IndexSet(integer: 2))
        let single = menu(at: 1)
        check(thumbs.chosen == IndexSet(integer: 1) && single?.items.first { $0.title == "Delete Page" } != nil,
              "right-click outside the selection chooses that page")
        let before = thumbs.frames[1]
        check(run(single, "Rotate Right") && document.page(at: 1)?.rotation == 90 &&
              thumbs.frames[1].width > thumbs.frames[1].height && before.height > before.width, "Rotate Right turns the page and its thumbnail")
        c.documentUndo.undo()
        await pause()
        check(document.page(at: 1)?.rotation == 0 && thumbs.frames[1].size == before.size, "undo rotation")
        check(run(menu(at: 1), "Rotate Left") && document.page(at: 1)?.rotation == 270, "Rotate Left")
        c.documentUndo.undo()

        check(run(menu(at: 1), "Duplicate Page") && order() == [1, 2, 2, 3, 4, 5, 6] &&
              document.page(at: 2)?.annotations.count == 1 && document.page(at: 2)?.annotations.first !== rect,
              "Duplicate copies the page and its markups")
        c.documentUndo.undo()
        check(order() == [1, 2, 3, 4, 5, 6], "undo duplicate")

        check(run(menu(at: 0), "Insert Blank Page After") && document.pageCount == 7 &&
              (document.page(at: 1)?.string ?? "").isEmpty && document.page(at: 1)?.bounds(for: .mediaBox) == document.page(at: 0)?.bounds(for: .mediaBox),
              "Insert Blank Page adds a page of the same size")
        c.documentUndo.undo()

        check(run(menu(at: 3), "Delete Page") && order() == [1, 2, 3, 5, 6] && c.pendingRemovals.isEmpty,
              "Delete removes the page and its pending redaction")
        c.documentUndo.undo()
        await pause()
        check(order() == [1, 2, 3, 4, 5, 6] && c.pendingRemovals.count == 1, "undo delete restores the page and its redaction")

        _ = run(menu(at: 0), "Select All Pages")
        check(thumbs.chosen.count == 6 && menu(at: 0)?.items.first { $0.title == "Delete 6 Pages" }?.isEnabled == false,
              "Select All chosen; deleting every page is unavailable")

        // Extract without touching the open document.
        let dirty = c.isDirty, count = document.pageCount
        c.extractPages(IndexSet([1, 4]), to: extracted)
        if let out = PDFDocument(url: extracted) {
            let texts = (0..<out.pageCount).map { out.page(at: $0)?.string ?? "" }
            check(out.pageCount == 2 && texts[0].contains("page 2") && texts[1].contains("page 5") &&
                  out.page(at: 0)?.annotations.count == 1 && c.isDirty == dirty && document.pageCount == count,
                  "Extract writes the chosen pages with their markups and leaves the document alone")
        } else { check(false, "extracted PDF opens") }
        c.extractPages(IndexSet([2, 3]), to: redactedOut)
        if let out = PDFDocument(url: redactedOut) {
            check(out.pageCount == 2 && (0..<2).allSatisfy { (out.page(at: $0)?.string ?? "").isEmpty && out.page(at: $0)?.annotations.isEmpty == true },
                  "extracting a page with a pending redaction writes an image-only copy")
        } else { check(false, "redacted extract opens") }
        check(PDFDocumentController.rangeText(IndexSet([0, 2, 3, 4, 8])) == "1, 3-5, 9", "extract file name lists page ranges")

        // Insert pages from a file, then save and reopen.
        check(c.insertPages(from: [extracted], after: 5) && document.pageCount == 8 && order().suffix(2) == [2, 5],
              "Insert Pages from File adds every page after the chosen one")
        c.documentUndo.undo()
        c.movePages(at: IndexSet(integer: 5), to: 0)
        c.escapeToSelect()
        // Saving with a pending redaction writes an image-only copy, so drop it first.
        if let mark = c.pendingRemovals.first, let page = mark.page { c.removeAnnotation(mark, from: page, actionName: "Delete") }
        c.save(to: saved)
        await pause(200)
        if let reopened = PDFDocument(url: saved) {
            let texts = (0..<reopened.pageCount).map { reopened.page(at: $0)?.string ?? "" }
            check(reopened.pageCount == 6 && texts[0].contains("page 6") && texts[1].contains("page 1") && !c.isDirty,
                  "a reordered PDF saves in its new order")
        } else { check(false, "reopen reordered PDF") }

        // A sidebar rebuilt after page edits (here by switching tabs) reads the edited pages.
        c.rotatePages(at: IndexSet(integer: 0), by: 90)
        c.sidebarMode = .comments
        await pause(200)
        c.sidebarMode = .thumbnails
        await pause(300)
        if let rebuilt = c.thumbnails, rebuilt !== thumbs, rebuilt.frames.count == 6 {
            check(rebuilt.frames[0].width > rebuilt.frames[0].height && rebuilt.frames[1].height > rebuilt.frames[1].width,
                  "a rebuilt sidebar shows edited pages, not the file's originals")
        } else { check(false, "sidebar rebuilt after switching tabs") }
        c.documentUndo.undo()
        await pause()

        // Large document: a move touches only the moved page's data.
        let large = dir.appendingPathComponent("pages-large.pdf")
        fixture(large, pages: 1200)
        c.open(url: large)
        await c.openTask?.value
        await pause(500)
        guard let big = c.document, big.pageCount == 1200 else { check(false, "open 1,200-page fixture"); return }
        guard let thumbs = c.thumbnails else { check(false, "thumbnails for the large fixture"); return }
        await wait {
            thumbs.displayIfNeeded()
            return thumbs.cachedImage(0) != nil && thumbs.cachedImage(1) != nil
        }
        let first = thumbs.cachedImage(0), next = thumbs.cachedImage(1)
        var times = [Double]()
        for _ in 0..<5 {
            let t = Date()
            c.movePages(at: IndexSet(integer: 1199), to: 2)
            thumbs.displayIfNeeded()
            times.append(-t.timeIntervalSinceNow * 1000)
        }
        let median = times.sorted()[2]
        print("page move ms on 1,200 pages", times.map { Int($0) })
        check(median < 60 && thumbs.cachedImage(0) === first && thumbs.cachedImage(1) === next,
              "moving a page in a 1,200-page PDF takes \(Int(median)) ms and keeps visible previews")
        for _ in 0..<5 { c.documentUndo.undo() }
        c.isDirty = false

        // Narrowest sidebar on a tall window: more previews in view than the cache's cost limit holds.
        let savedWidth = UserDefaults.standard.object(forKey: "sidebarWidth")
        let savedFrame = window.frame
        UserDefaults.standard.set(174.0, forKey: "sidebarWidth")
        window.setFrame(NSRect(x: savedFrame.minX, y: savedFrame.minY, width: savedFrame.width, height: 1800), display: true)
        await pause(400)
        func inView() -> (shown: Int, cached: Int) {
            let shown = thumbs.frames.indices.filter { thumbs.frames[$0].intersects(thumbs.visibleRect) }
            return (shown.count, shown.filter { thumbs.cachedImage($0) != nil }.count)
        }
        await wait { thumbs.displayIfNeeded(); let v = inView(); return v.shown > 0 && v.shown == v.cached }
        var renders = PageThumbnails.renders
        for _ in 0..<40 { thumbs.displayIfNeeded(); await pause(25) }
        let narrow = inView()
        check(narrow.shown >= 8 && narrow.cached == narrow.shown && PageThumbnails.renders == renders,
              "narrow sidebar settles: \(narrow.cached) of \(narrow.shown) previews in view, \(PageThumbnails.renders - renders) renders in 1 s")
        thumbs.purgeCache()
        thumbs.setNeedsDisplay(thumbs.visibleRect)
        renders = PageThumbnails.renders
        for _ in 0..<20 { thumbs.displayIfNeeded(); await pause(25) }
        let purged = inView()
        check(purged.cached == purged.shown && PageThumbnails.renders == renders,
              "previews in view survive a cache purge without rendering again")
        if let savedWidth { UserDefaults.standard.set(savedWidth, forKey: "sidebarWidth") } else { UserDefaults.standard.removeObject(forKey: "sidebarWidth") }
        window.setFrame(savedFrame, display: true)
        await pause(300)
    }
}
