import AppKit
import PDFKit

extension AppTests {
    /// Runs the wheel zoom to rest without waiting on the display, which may be asleep.
    static func settleZoom(_ view: CustomPDFView) {
        for _ in 0..<240 where view.zoomGlide.isActive { view.zoomGlide.advance(by: 1 / 60) }
    }

    /// Command-wheel zoom eases between uneven wheel events. Needs a document of three or more pages.
    static func zoomTests(_ c: PDFDocumentController, _ view: CustomPDFView) async {
        c.goToPage(index: 1)
        // Larger than the view, or the page is centred and cannot follow the pointer.
        c.actualSize()
        c.scale(by: 3)
        await pause()
        let glide = view.zoomGlide
        let point = NSPoint(x: view.bounds.midX + 40, y: view.bounds.midY + 30)
        let start = view.scaleFactor

        // No suspension point until the next pause, so the display link cannot run in between.
        glide.add(0.3, at: point)
        check(glide.isActive && view.scaleFactor == start, "a wheel event only sets the zoom target")
        let anchor = ZoomAnchor(point, in: view)!
        var last = start, largest: CGFloat = 0, drift: CGFloat = 0, rising = true
        for _ in 0..<240 where glide.isActive {
            glide.advance(by: 1 / 60)
            let scale = view.scaleFactor, shown = view.convert(anchor.pagePoint, from: anchor.page)
            rising = rising && scale > last
            largest = max(largest, log(scale / last))
            drift = max(drift, hypot(shown.x - point.x, shown.y - point.y))
            last = scale
        }
        check(rising && largest < 0.12, "one large wheel event becomes many small steps (largest \(largest))")
        check(abs(view.scaleFactor - start * exp(0.3)) < 0.0001, "wheel zoom ends at the full amount")
        check(!glide.isActive, "wheel zoom stops when it arrives")
        check(drift < 2, "the page point under the pointer stays put throughout (\(drift) pt)")

        for _ in 0..<5 { glide.add(0.05, at: point) }
        glide.add(-0.55, at: point)
        settleZoom(view)
        check(abs(view.scaleFactor - start) < 0.0001, "wheel events add up and reverse exactly")

        for _ in 0..<30 { glide.add(0.4, at: point) }
        check(glide.target <= view.maxScaleFactor, "wheel zoom respects the maximum")
        settleZoom(view)
        glide.add(0.4, at: point)
        check(!glide.isActive, "no work at the maximum zoom")

        func interrupted(_ label: String, _ action: () -> Void) {
            c.actualSize()
            glide.add(0.4, at: point)
            glide.advance(by: 1 / 60)
            action()
            let scale = view.scaleFactor
            glide.advance(by: 1 / 60)
            check(!glide.isActive && view.scaleFactor == scale, label)
        }
        interrupted("Z during a wheel zoom wins") { c.fitPage() }
        check(c.fitMode == .page, "Z keeps Fit Page after a wheel zoom")
        interrupted("Command-1 during a wheel zoom wins") { c.actualSize() }
        interrupted("a zoom step during a wheel zoom wins") { c.zoomIn(centeredAt: point) }
        interrupted("a page turn ends the wheel zoom") { c.goToNextPage() }
        c.fitPage()
        await pause()
    }

    private final class Pinch: NSEvent {
        var amount: CGFloat = 0
        var point = NSPoint.zero
        override var type: NSEvent.EventType { .magnify }
        override var magnification: CGFloat { amount }
        override var locationInWindow: NSPoint { point }
    }

    /// Zooming out with the wheel or a pinch stops with the whole page filling the view.
    static func fitStopTests(_ c: PDFDocumentController, _ view: CustomPDFView) async {
        c.setContinuous(false)
        c.goToPage(index: 1)
        await pause()
        let glide = view.zoomGlide
        let corner = NSPoint(x: view.bounds.midX + 150, y: view.bounds.midY - 200)
        func pageRect() -> NSRect { view.convert(view.currentPage!.bounds(for: view.displayBox), from: view.currentPage!) }
        func fitted() -> Bool {
            let rect = pageRect()
            return c.fitMode == .page && view.bounds.insetBy(dx: 1, dy: 1).contains(rect)
                && (rect.width > view.bounds.width - 40 || rect.height > view.bounds.height - 40)
        }
        func stops(_ label: String) async {
            c.fitPage()
            let fit = view.scaleFactor, home = pageRect()
            c.scale(by: 2.7, centeredAt: corner)
            for _ in 0..<15 { glide.add(-0.24, at: corner) }
            var last = view.scaleFactor, smallest = last, jump: CGFloat = 0, rect = pageRect()
            for _ in 0..<240 where glide.isActive {
                glide.advance(by: 1 / 60)
                let now = pageRect()
                // The last frame switches to Fit Page; it must not shift the page visibly.
                if !glide.isActive { jump = max(abs(now.midX - rect.midX), abs(now.midY - rect.midY), abs(now.width - rect.width)) }
                last = view.scaleFactor; smallest = min(smallest, last); rect = now
            }
            check(abs(last - fit) < 0.0001 && smallest > fit * 0.999 && fitted(), "\(label): wheel zoom-out stops at Fit Page (\(last) for \(fit))")
            check(abs(rect.midX - home.midX) < 1 && abs(rect.midY - home.midY) < 1, "\(label): page ends centred as Z leaves it")
            check(jump < 4, "\(label): no jump on arrival (\(jump) pt)")
            glide.add(-0.24, at: corner)
            check(!glide.isActive && view.scaleFactor == last && c.fitMode == .page, "\(label): more zoom-out does nothing")
            check(view.pdfScrollView!.scrollerStyle == NSScroller.preferredScrollerStyle, "\(label): scroll bars return to the system style")
            await pause()
            check(fitted(), "\(label): still fitted after layout")
        }
        await stops("portrait")
        let page = view.currentPage!
        page.rotation = 90
        view.layoutDocumentView()
        await pause()
        await stops("landscape")
        page.rotation = 0
        view.layoutDocumentView()
        await pause()
        c.fitPage()
        let fit = view.scaleFactor

        glide.add(0.3, at: corner)
        settleZoom(view)
        check(abs(view.scaleFactor - fit * exp(0.3)) < 0.001 && c.fitMode == nil, "zooming in from Fit Page works as before")
        glide.add(-2, at: corner)
        glide.advance(by: 1 / 60)
        glide.add(0.5, at: corner)
        settleZoom(view)
        check(abs(view.scaleFactor - fit * exp(0.5)) < 0.001 && c.fitMode == nil, "turning back before the stop zooms in again")
        check(view.pdfScrollView!.scrollerStyle == NSScroller.preferredScrollerStyle, "turning back restores the scroll bars")

        c.fitPage()
        c.zoomOut()
        let small = view.scaleFactor
        check(small < fit * 0.9, "the zoom-out command still goes below Fit Page")
        glide.add(-0.2, at: corner)
        check(!glide.isActive && view.scaleFactor == small, "wheel zoom-out leaves a smaller page alone")
        glide.add(0.1, at: corner)
        settleZoom(view)
        check(abs(view.scaleFactor - small * exp(0.1)) < 0.001, "wheel zoom-in works below Fit Page")

        func pinch(_ amount: CGFloat) {
            let event = Pinch()
            event.amount = amount
            event.point = view.convert(corner, to: nil)
            view.magnify(with: event)
        }
        c.fitPage()
        pinch(0.5)
        check(abs(view.scaleFactor - fit * 1.5) < 0.001, "pinch zooms in")
        for _ in 0..<10 { pinch(-0.1) }
        check(abs(view.scaleFactor - fit) < 0.0001 && fitted(), "pinch zoom-out stops at Fit Page")

        c.scale(by: 2, centeredAt: corner)
        glide.add(-3, at: corner)
        glide.advance(by: 1 / 60)
        let frame = view.window!.frame
        view.window!.setContentSize(NSSize(width: 1000, height: 700))
        settleZoom(view)
        await pause(200)
        check(fitted(), "a window resize during the zoom still ends at Fit Page")
        view.window!.setFrame(frame, display: true)
        await pause(200)
        check(fitted(), "the page stays fitted when the window changes afterwards")

        c.setContinuous(true)
        await pause()
        c.fitPage()
        let sheet = view.scaleFactor
        glide.add(-0.4, at: corner)
        settleZoom(view)
        check(view.scaleFactor < sheet * 0.7, "Continuous view still zooms out to several pages")
        c.setContinuous(false)
        c.fitPage()
        await pause()
    }

    private final class ShiftWheel: NSEvent {
        var target: NSWindow?, point = NSPoint.zero, x: CGFloat = 0, y: CGFloat = 0
        var flags: NSEvent.ModifierFlags = .shift
        override var type: NSEvent.EventType { .scrollWheel }
        override var cgEvent: CGEvent? { nil }
        override var window: NSWindow? { target }
        override var windowNumber: Int { target?.windowNumber ?? 0 }
        override var locationInWindow: NSPoint { point }
        override var scrollingDeltaX: CGFloat { x }
        override var scrollingDeltaY: CGFloat { y }
        override var hasPreciseScrollingDeltas: Bool { true }
        override var isDirectionInvertedFromDevice: Bool { false }
        override var timestamp: TimeInterval { ProcessInfo.processInfo.systemUptime }
        override var momentumPhase: NSEvent.Phase { [] }
        override var phase: NSEvent.Phase { [] }
        override var modifierFlags: NSEvent.ModifierFlags { flags }
    }

    /// Shift plus the vertical wheel scrolls sideways and never turns the page.
    static func sidewaysTests(_ c: PDFDocumentController, _ view: CustomPDFView) async {
        guard let clip = view.pdfScrollView?.contentView else { check(false, "scroll view"); return }
        func wheel(x: CGFloat = 0, y: CGFloat = 0, flags: NSEvent.ModifierFlags = .shift) {
            let event = ShiftWheel()
            event.target = view.window
            event.point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            event.x = x
            event.y = y
            event.flags = flags
            NSApp.sendEvent(event)
        }
        c.goToPage(index: 1)
        c.actualSize()
        c.scale(by: 3)
        await pause()
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 100, y: clip.bounds.minY), size: clip.bounds.size)).origin)
        let start = clip.bounds.origin
        wheel(y: -60)
        check(abs(clip.bounds.minX - start.x - 20) < 1 && clip.bounds.minY == start.y, "Shift-wheel down scrolls right by the wheel distance")
        wheel(y: 60)
        check(abs(clip.bounds.minX - start.x) < 1 && clip.bounds.minY == start.y, "Shift-wheel up scrolls back left")
        wheel(x: -60, flags: [.shift, .capsLock])
        check(abs(clip.bounds.minX - start.x - 20) < 1, "a wheel turn macOS already made sideways keeps its direction")
        for _ in 0..<100 { wheel(y: -120) }
        let edge = clip.bounds.origin
        wheel(y: -120)
        check(clip.bounds.origin == edge && edge.y == start.y && c.currentPageIndex == 1, "Shift-wheel stops at the page edge")
        c.fitPage()
        await pause()
        let fitted = clip.bounds.origin
        for _ in 0..<5 { wheel(y: -120) }
        await pause()
        check(c.currentPageIndex == 1 && hypot(clip.bounds.minX - fitted.x, clip.bounds.minY - fitted.y) < 1,
              "Shift-wheel leaves a fitted page alone")
    }
}
