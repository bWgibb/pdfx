import AppKit
import PDFKit

/// A wheel event aimed at one point of the window, optionally tagged with wheel notches.
private final class SplitWheel: NSEvent {
    var target: NSWindow?
    var point = NSPoint.zero
    var amount: CGFloat = 0
    var notches: Int32?
    override var type: NSEvent.EventType { .scrollWheel }
    override var cgEvent: CGEvent? {
        guard let notches else { return nil }
        let tagged = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 0, wheel2: 0, wheel3: 0)
        tagged?.setIntegerValueField(.eventSourceUserData, value: 0x4D41_5750 << 32 | Int64(UInt32(bitPattern: notches)))
        return tagged
    }
    override var window: NSWindow? { target }
    override var windowNumber: Int { target?.windowNumber ?? 0 }
    override var locationInWindow: NSPoint { point }
    override var scrollingDeltaY: CGFloat { amount }
    override var deltaY: CGFloat { amount }
    override var scrollingDeltaX: CGFloat { 0 }
    override var deltaX: CGFloat { 0 }
    override var isDirectionInvertedFromDevice: Bool { false }
    override var timestamp: TimeInterval { ProcessInfo.processInfo.systemUptime }
    override var hasPreciseScrollingDeltas: Bool { false }
    override var momentumPhase: NSEvent.Phase { [] }
    override var phase: NSEvent.Phase { [] }
    override var modifierFlags: NSEvent.ModifierFlags { [] }
}

extension AppTests {
    static func testSplit(_ model: AppModel, _ window: NSWindow, _ dir: URL) async {
        let base = model.controller
        let firstURL = dir.appendingPathComponent("Split A.pdf")
        let secondURL = dir.appendingPathComponent("Split B.pdf")
        fixture(firstURL, pages: 5)
        fixture(secondURL, pages: 8)
        model.finishOpen(.OK, selections: [firstURL, secondURL])
        await wait { !model.loading && model.controller.documentURL == secondURL && model.controller.pdfView?.window != nil }
        await pause(400)
        guard let a = model.tab(for: firstURL), let b = model.tab(for: secondURL) else { check(false, "split fixtures open"); return }
        a.setToolMode(.selectText)
        b.setToolMode(.selectText)

        func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: nil) }
        func pageIndex(_ view: PDFView?) -> Int {
            guard let view, let page = view.currentPage, let document = view.document else { return -1 }
            return document.index(for: page)
        }
        func fits(_ view: PDFView) -> Bool {
            guard let page = view.currentPage else { return false }
            let rect = view.convert(page.bounds(for: .cropBox), from: page)
            return rect.minX >= -1 && rect.maxX <= view.bounds.maxX + 1 && rect.minY >= -1 && rect.maxY <= view.bounds.maxY + 1
                && (rect.width > view.bounds.width - 30 || rect.height > view.bounds.height - 30)
        }
        func click(_ view: NSView, clicks: Int = 1, at point: NSPoint? = nil) async {
            let location = view.convert(point ?? NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            for count in 1...clicks {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
                    NSApp.postEvent(event, atStart: false)
                }
            }
            await pause(350)
        }
        func notch(_ view: NSView, _ notches: Int32) async {
            let event = SplitWheel()
            event.target = window
            event.point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            event.amount = CGFloat(-3 * notches.signum())
            event.notches = notches
            NSApp.sendEvent(event)
            await pause(250)
        }
        func splitHandle() -> SidebarHandle? {
            guard let split = model.activeSplit, let left = split.left.tab.view(slot: split.left.slot) else { return nil }
            let edge = frame(left).maxX
            return descendants(window.contentView!).compactMap { $0 as? SidebarHandle }.first { abs(frame($0).minX - edge) < 2 }
        }
        func drag(_ handle: NSView, by delta: CGFloat) async {
            let start = handle.convert(NSPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
            for (type, x) in [(NSEvent.EventType.leftMouseDown, start.x), (.leftMouseDragged, start.x + delta / 2),
                              (.leftMouseDragged, start.x + delta), (.leftMouseUp, start.x + delta)] {
                let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: start.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                NSApp.postEvent(event, atStart: false)
            }
            await pause(450)
        }

        // Two different PDFs.
        check(model.canSplit(a) && !model.canSplit(b), "another tab can join the current tab in a split")
        b.goToPage(index: 2)
        await pause(200)
        model.split(a)
        await wait { a.pdfView?.window != nil && b.pdfView?.window != nil }
        await pause(600)
        guard let split = model.activeSplit, let left = b.pdfView, let right = a.pdfView else { check(false, "split shows both PDFs"); return }
        check(left !== right && left.window === window && right.window === window && frame(left).maxX <= frame(right).minX + 1
              && abs(frame(left).width - frame(right).width) < 12,
              "split shows two PDFs side by side in equal halves (\(Int(frame(left).width)) | \(Int(frame(right).width)))")
        check(split.left.tab === b && split.right.tab === a && model.controller === b && b.currentPageIndex == 2 && pageIndex(left) == 2,
              "the current PDF stays on the left at its page (\(b.currentPageIndex), \(pageIndex(left)), continuous \(left.displayMode == .singlePageContinuous))")
        check(model.entries.count == model.tabs.count - 1 && model.entries.contains { if case .split = $0 { true } else { false } },
              "the pair shows as one tab")
        check(left.visiblePages.first?.document === b.document && right.visiblePages.first?.document === a.document && fits(left) && fits(right),
              "both sides draw their own PDF at Fit Page")
        check(window.firstResponder === left, "the left side has the keyboard")
        await snapshot(window.contentView!, name: "split")

        await notch(right, -1)
        check(pageIndex(right) == 1 && pageIndex(left) == 2 && model.controller === b, "a wheel notch over the other side turns only that side")
        await click(right)
        check(model.controller === a && model.activeSplit?.active.tab === a && window.firstResponder === right, "a click makes that side active")
        check(a.thumbnails?.controller === a, "the sidebar follows the active side")
        key("j", window: window)
        await pause(250)
        check(a.currentPageIndex == 2 && pageIndex(left) == 2, "keys act on the active side only")

        if let handle = splitHandle() {
            let before = frame(left).width
            await drag(handle, by: 120)
            let after = frame(left).width
            check(abs(after - before - 120) < 4 && frame(right).width < before - 100, "dragging the divider resizes both sides (\(Int(before)) to \(Int(after)))")
            await pause(300)
            check(fits(left) && fits(right), "both sides stay at Fit Page while resized")
            check(abs(UserDefaults.standard.double(forKey: "splitFraction") - after / (frame(left).width + frame(right).width)) < 0.02,
                  "the divider position is remembered")
            if let handle = splitHandle() { await click(handle, clicks: 2) }
            check(abs(frame(left).width - frame(right).width) < 4, "double-clicking the divider restores equal halves")
        } else { check(false, "split divider") }

        model.select(base)
        await pause(450)
        check(model.activeSplit == nil && a.pdfView == nil && b.pdfView == nil && base.pdfView?.window === window,
              "another tab shows on its own and releases both sides")
        model.select(a)
        await wait { a.pdfView?.window != nil && b.pdfView?.window != nil }
        await pause(500)
        check(model.activeSplit?.id == split.id && model.controller === a && pageIndex(a.pdfView) == 2 && pageIndex(b.pdfView) == 2
              && window.firstResponder === a.pdfView, "the split tab returns with both pages and its active side")

        model.reverse(split.id)
        await wait { model.activeSplit?.left.tab === a && a.pdfView?.window != nil && b.pdfView?.window != nil }
        await pause(500)
        if let l = a.pdfView, let r = b.pdfView {
            check(frame(l).maxX <= frame(r).minX + 1 && pageIndex(l) == 2 && pageIndex(r) == 2, "reverse swaps the sides and keeps their pages")
        } else { check(false, "reversed split") }

        // Scroll and zoom together.
        guard let l = a.pdfView, let r = b.pdfView else { return }
        model.setLinked(true, for: split.id)
        await pause(200)
        check(model.paneLink.isBound, "linking binds the two sides")
        await notch(l, -1)
        check(pageIndex(l) == 3 && pageIndex(r) == 3, "linked: a page turn on one side turns the other")
        await notch(r, 2)
        check(pageIndex(l) == 1 && pageIndex(r) == 1, "linked: works from either side and keeps the page offset")
        let ratio = r.scaleFactor / l.scaleFactor
        let leftBefore = l.scaleFactor
        a.focusViewer()
        await pause(150)
        a.zoomIn()
        a.zoomIn()
        await pause(300)
        check(l.scaleFactor > leftBefore * 1.3 && abs(r.scaleFactor / l.scaleFactor - ratio) < 0.01,
              "linked: zoom follows by the same factor")
        let lo = l.pdfScrollView!.contentView.bounds.origin, ro = r.pdfScrollView!.contentView.bounds.origin
        if let scroll = l.pdfScrollView {
            let clip = scroll.contentView
            var rect = clip.bounds
            rect.origin.y -= 60
            clip.scroll(to: clip.constrainBoundsRect(rect).origin)
            scroll.reflectScrolledClipView(clip)
        }
        await pause(200)
        let ld = l.pdfScrollView!.contentView.bounds.origin.y - lo.y, rd = r.pdfScrollView!.contentView.bounds.origin.y - ro.y
        check(abs(ld) > 10 && abs(ld - rd) < 1, "linked: scrolling follows (\(ld), \(rd))")
        model.setLinked(false, for: split.id)
        await pause(150)
        a.goToNextPage()
        await pause(200)
        check(pageIndex(l) == 2 && pageIndex(r) == 1 && !model.paneLink.isBound, "unlinked: sides move on their own (\(pageIndex(l)), \(pageIndex(r)), bound \(model.paneLink.isBound))")

        model.separate(split.id)
        await pause(450)
        check(model.splits.isEmpty && model.tabs.contains(a) && model.tabs.contains(b) && model.controller === a && a.pdfView?.window === window
              && b.pdfView == nil, "separate returns both PDFs to ordinary tabs (\(model.splits.count) \(model.controller === a) \(a.pdfView?.window === window) b \(b.pdfView as Any))")
        model.split(b)
        await wait { a.pdfView?.window != nil && b.pdfView?.window != nil }
        await pause(450)
        let tabCount = model.tabs.count
        if let rightSide = b.pdfView { await click(rightSide) }
        key("w", .command, window: window)
        await pause(450)
        check(model.splits.isEmpty && model.tabs.count == tabCount - 1 && !model.tabs.contains(b) && model.controller === a
              && a.pdfView?.window === window, "Command-W closes the active side; the other fills the window")

        // One PDF on both sides.
        a.goToPage(index: 1)
        a.fitPage()
        await pause(200)
        model.splitWithSecondCopy(a)
        await wait { a.view(slot: 0)?.window != nil && a.view(slot: 1)?.window != nil }
        await pause(600)
        guard let one = a.view(slot: 0), let two = a.view(slot: 1), let copy = model.activeSplit else { check(false, "second copy shows"); return }
        check(copy.isSameDocument && one !== two && one.document === a.document && two.document === a.document
              && frame(one).maxX <= frame(two).minX + 1 && model.tabs.count == tabCount - 1,
              "the same PDF shows on both sides without opening it twice")
        check(pageIndex(one) == 1 && pageIndex(two) == 1 && fits(one) && fits(two), "the second copy starts at the same page and zoom")
        await notch(two, -2)
        check(pageIndex(two) == 3 && pageIndex(one) == 1 && a.currentPageIndex == 1, "each copy turns its own pages")
        await click(two)
        check(a.focusedSlot == 1 && a.currentPageIndex == 3 && a.pdfView === two && window.firstResponder === two
              && model.activeSplit?.active == Pane(tab: a, slot: 1), "a click makes the second copy active")
        check(a.thumbnails?.selected == 3, "the sidebar follows the active copy's page")
        a.zoomIn()
        await pause(250)
        check(two.scaleFactor > one.scaleFactor * 1.1 && a.fitMode == nil, "zoom acts on the active copy only")
        guard let page = a.document?.page(at: 1) else { return }
        let mark = PDFAnnotation(bounds: NSRect(x: 80, y: 300, width: 120, height: 90), forType: .square, withProperties: nil)
        mark.color = .red
        a.addAnnotation(mark, to: page, actionName: "Split edit")
        await pause(300)
        check(a.isDirty && one.currentPage === page && page.annotations.contains(mark), "a markup made in one copy is in the other")
        a.documentUndo.undo()
        await pause(200)
        check(!a.isDirty && !page.annotations.contains(mark), "both copies share one undo history")
        let pageCount = a.document?.pageCount ?? 0
        let oneShown = one.currentPage
        a.deletePages(at: IndexSet(integer: 0))
        await pause(350)
        check(a.document?.pageCount == pageCount - 1 && one.currentPage === oneShown && pageIndex(one) == 0 && pageIndex(two) == 2
              && fits(one), "deleting a page in one copy keeps the other on its page")
        a.documentUndo.undo()
        await pause(350)
        // Undo shows the restored page on the side that acted, as it does without a split.
        check(a.document?.pageCount == pageCount && pageIndex(one) == 1 && pageIndex(two) == 0 && !a.isDirty,
              "undo puts the page back in both copies (\(a.document?.pageCount ?? 0) one \(pageIndex(one)) two \(pageIndex(two)) dirty \(a.isDirty))")
        a.goToPage(index: 3)
        a.fitPage()
        model.setLinked(true, for: copy.id)
        await pause(200)
        await notch(two, 1)
        check(pageIndex(two) == 2 && pageIndex(one) == 0, "linked copies turn together and keep their offset (\(pageIndex(one)), \(pageIndex(two)))")
        model.setLinked(false, for: copy.id)
        key("w", .command, window: window)
        await pause(450)
        check(model.splits.isEmpty && model.tabs.contains(a) && a.focusedSlot == 0 && a.view(slot: 1) == nil
              && a.pdfView?.window === window && a.currentPageIndex == 0 && pageIndex(a.pdfView) == 0,
              "Command-W closes the active copy; the other stays at its page (\(model.splits.count) \(a.focusedSlot) \(a.view(slot: 1) as Any) \(a.currentPageIndex) \(pageIndex(a.pdfView)))")

        for tab in model.tabs where tab !== base { model.close(tab) }
        await pause(300)
        check(model.tabs.count == 1 && model.controller === base && model.splits.isEmpty, "split tabs close cleanly")
    }
}
