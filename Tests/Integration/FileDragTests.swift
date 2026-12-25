import AppKit
import PDFKit

extension AppTests {
    /// Dragging a tab or the toolbar's file icon into another app. The drag itself is replaced
    /// by a recorder, because a real one would follow the pointer of whoever is at the Mac.
    static func testFileDrag(_ model: AppModel, _ window: NSWindow, _ dir: URL) async {
        let base = model.controller
        let firstURL = dir.appendingPathComponent("Drag A • plan #1.pdf")
        let secondURL = dir.appendingPathComponent("Drag B.pdf")
        fixture(firstURL, pages: 3)
        fixture(secondURL, pages: 3)
        var dragged = [URL]()
        FileDragView.started = { dragged.append($0) }
        defer { FileDragView.started = nil }

        func handles(_ tab: PDFDocumentController) -> [FileDragView] {
            descendants(window.contentView!).compactMap { $0 as? FileDragView }.filter { $0.tab === tab }
        }
        func tabHandle(_ tab: PDFDocumentController) -> FileDragView? { handles(tab).first { $0.bounds.width > 60 } }
        func icon(_ tab: PDFDocumentController) -> FileDragView? { handles(tab).first { $0.bounds.width < 40 } }
        func post(_ type: NSEvent.EventType, _ view: NSView, dx: CGFloat = 0, dy: CGFloat = 0) {
            let p = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            NSApp.postEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: p.x + dx, y: p.y + dy), modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false)
        }
        func drag(_ view: NSView?, by dx: CGFloat = 4, _ dy: CGFloat = -60) async {
            guard let view else { check(false, "drag handle exists"); return }
            dragged = []
            post(.leftMouseDown, view)
            await pause(60)
            post(.leftMouseDragged, view, dx: dx, dy: dy)
            await pause(400)
            post(.leftMouseUp, view, dx: dx, dy: dy)
            await pause(350)
        }
        func edit(_ tab: PDFDocumentController) {
            let mark = PDFAnnotation(bounds: NSRect(x: 60, y: 120, width: 80, height: 60), forType: .square, withProperties: nil)
            tab.addAnnotation(mark, to: tab.document!.page(at: 0)!, actionName: "Drag check")
        }
        func savedMarks(_ url: URL) -> Int { PDFDocument(url: url)?.page(at: 0)?.annotations.count ?? -1 }
        func bytes(_ url: URL) -> Data? { try? Data(contentsOf: url) }

        check(model.tabs.count == 1 && tabHandle(base) == nil && icon(base) != nil, "one open PDF has a file icon to drag and no tab bar")
        base.isDirty = false
        await drag(icon(base))
        check(dragged == [base.documentURL!], "the toolbar icon drags the only open PDF")

        model.finishOpen(.OK, selections: [firstURL, secondURL])
        await wait { !model.loading && model.controller.documentURL == secondURL && model.controller.pdfView?.window != nil }
        await pause(400)
        guard let a = model.tab(for: firstURL), let b = model.tab(for: secondURL) else { check(false, "drag fixtures open"); return }
        await snapshot(window.contentView!, name: "filedrag")

        // A clean PDF in a tab behind the current one.
        let original = bytes(firstURL)
        await drag(tabHandle(a))
        check(dragged == [firstURL] && bytes(firstURL) == original && model.controller === b,
              "dragging a tab drags its own file, unchanged, and keeps the current tab")

        // Clicks still work, including an unsteady one, and never save.
        edit(a)
        let unsaved = bytes(firstURL)
        await drag(tabHandle(a), by: 3, 2)
        check(dragged.isEmpty && model.controller === a && a.isDirty && bytes(firstURL) == unsaved,
              "an unsteady click selects the tab without dragging or saving")

        // Unsaved markups are saved before the drag.
        await drag(tabHandle(a))
        check(dragged == [firstURL] && !a.isDirty && savedMarks(firstURL) == 1, "dragging saves unsaved markups first")
        edit(a)
        model.select(b)
        await pause(300)
        await drag(tabHandle(a))
        check(dragged == [firstURL] && !a.isDirty && savedMarks(firstURL) == 2 && model.controller === b,
              "dragging a background tab saves it without switching to it")
        edit(a)
        if let handle = tabHandle(a) {
            dragged = []
            post(.leftMouseDown, handle)
            post(.leftMouseDragged, handle, dy: -60)
            post(.leftMouseUp, handle, dy: -60)
            await pause(600)
            check(dragged.isEmpty && !a.isDirty, "letting go while the PDF saves starts no drag")
        }

        // Text still being typed counts as unsaved.
        model.select(a)
        await wait { a.pdfView?.window != nil }
        await pause(300)
        if let view = a.pdfView, let page = view.currentPage {
            let before = savedMarks(firstURL)
            view.startTyping(page: page, start: CGPoint(x: 100, y: 400), end: CGPoint(x: 300, y: 360))
            await pause(150)
            (window.firstResponder as? NSTextView)?.insertText("Typed before the drag", replacementRange: NSRange(location: NSNotFound, length: 0))
            await pause(100)
            await drag(icon(a))
            let text = PDFDocument(url: firstURL)?.page(at: 0)?.annotations.compactMap(\.contents) ?? []
            check(dragged == [firstURL] && savedMarks(firstURL) == before + 1 && text.contains("Typed before the drag"),
                  "dragging finishes and saves text being typed")
        }

        // Marked redactions block the drag: the file still has the original content.
        let secret = bytes(secondURL)
        b.pendingRemovals = [PDFAnnotation(bounds: NSRect(x: 40, y: 580, width: 200, height: 60), forType: .square, withProperties: nil)]
        b.isDirty = true
        await drag(tabHandle(b))
        await pause(400)
        check(dragged.isEmpty && bytes(secondURL) == secret && b.isDirty, "unapplied redactions block the drag and leave the file alone")
        check(model.controller === b && b.errorMessage?.contains("redactions") == true && window.attachedSheet != nil,
              "the blocked tab comes forward and says why")
        b.errorMessage = nil
        b.pendingRemovals = []
        b.isDirty = false
        await pause(500)

        // A failed save blocks it too.
        edit(b)
        // A new version arrives while the edit is unsaved.
        fixture(secondURL, pages: 4)
        try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: secondURL.path)
        await drag(tabHandle(b))
        await pause(400)
        check(dragged.isEmpty && b.isDirty && b.errorMessage?.contains("changed on disk") == true && savedMarks(secondURL) == 0,
              "a failed save drags nothing and shows the error")
        b.errorMessage = nil
        b.isDirty = false
        await pause(500)

        // Each side of a split drags its own file.
        model.select(b)
        model.split(a)
        await wait { a.pdfView?.window != nil && b.pdfView?.window != nil }
        await pause(500)
        await drag(tabHandle(a))
        let right = dragged
        await drag(tabHandle(b))
        check(right == [firstURL] && dragged == [secondURL], "each name in a split tab drags its own file")
        if let split = model.activeSplit { model.separate(split.id) }
        await pause(400)

        // Right-clicks reach the tab's menu through the handle.
        if let handle = tabHandle(a) {
            final class Menus: NSObject {
                var titles = [String]()
                @objc func began(_ note: Notification) {
                    guard let menu = note.object as? NSMenu else { return }
                    titles += menu.items.map(\.title)
                    menu.perform(#selector(NSMenu.cancelTracking), with: nil, afterDelay: 0.1, inModes: [.eventTracking, .default, .common])
                }
            }
            let menus = Menus()
            NotificationCenter.default.addObserver(menus, selector: #selector(Menus.began), name: NSMenu.didBeginTrackingNotification, object: nil)
            post(.rightMouseDown, handle)
            post(.rightMouseUp, handle)
            await pause(700)
            NotificationCenter.default.removeObserver(menus)
            check(menus.titles.contains("Close Tab"), "right-clicking a tab's name still opens its menu (\(menus.titles))")

            // What another app receives.
            let board = NSPasteboard(name: NSPasteboard.Name("pdfx-drag-test"))
            board.clearContents()
            board.writeObjects([firstURL as NSURL])
            let read = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
            print("drag types", board.types?.map(\.rawValue) ?? [])
            check(read?.first?.path == firstURL.path, "the drag carries the file's own path and name")
            board.releaseGlobally()
        }

        for tab in model.tabs where tab !== base { tab.isDirty = false; model.close(tab) }
        await pause(300)
        check(model.tabs.count == 1 && model.controller === base, "drag tabs close cleanly")
    }
}
