import PDFKit

/// The page point to hold still under a view point while the scale changes.
struct ZoomAnchor {
    let page: PDFPage
    let pagePoint: CGPoint
    let viewPoint: NSPoint

    @MainActor init?(_ point: NSPoint, in view: PDFView) {
        guard let page = view.page(for: point, nearest: true) else { return nil }
        self.page = page
        pagePoint = view.convert(point, to: page)
        viewPoint = point
    }
}

/// Eases the page toward the zoom the wheel has asked for, one step per display frame.
/// A mouse wheel sends a few uneven events per notch, some worth 30% at once; applying each
/// as it arrives looks like jumps. The display link exists only while the zoom is moving.
@MainActor final class ZoomGlide: NSObject {
    /// How much of the trackpad's zoom the wheel gets for the same travel. Lower means more
    /// notches for the same zoom. It also scales the per-event limit, so fast turns slow alike.
    static let wheelShare: CGFloat = 0.6
    /// Time constant in seconds: 95% of a step is done after three of these.
    static let settle = 0.045
    /// Between redraws the drawn page is stretched, which costs far less than a redraw per frame.
    static let redrawInterval = 0.1

    private weak var view: CustomPDFView?
    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval = 0
    private var sinceRedraw: CFTimeInterval = 0
    private var anchor: ZoomAnchor?
    private var shown: CGFloat = 1
    private(set) var target: CGFloat = 1
    /// The target is Fit Page, so the glide ends in that mode.
    private var endsAtFit = false {
        didSet {
            // Permanent scroll bars, which macOS shows with a mouse, take 17 points from the page
            // and vanish once it fits, so the page would jump sideways at the very end. Floating
            // them for the glide gives that space back at the start instead.
            guard endsAtFit != oldValue, let scroll = view?.pdfScrollView else { return }
            scroll.scrollerStyle = endsAtFit ? .overlay : NSScroller.preferredScrollerStyle
        }
    }
    var isActive: Bool { link != nil }

    init(_ view: CustomPDFView) { self.view = view }

    /// Adds wheel travel, as a natural-log zoom amount, to the target.
    func add(_ amount: CGFloat, at point: NSPoint) {
        guard let view, let controller = view.documentController else { return }
        controller.acting(view) { add(amount, at: point, view: view, controller: controller) }
    }

    private func add(_ amount: CGFloat, at point: NSPoint, view: CustomPDFView, controller: PDFDocumentController) {
        if isActive && view.scaleFactor != shown { stop() }
        let base = isActive ? target : view.scaleFactor
        var next = min(max(base * exp(amount), view.minScaleFactor), view.maxScaleFactor)
        var reachesFit = false
        // Zooming out stops at Fit Page. A page already that small or smaller stays as it is.
        if amount < 0, let fit = controller.singlePageFitScale, next <= fit {
            if !isActive && (controller.fitMode == .page || base <= fit) { return }
            next = min(base, fit)
            reachesFit = next == fit
        }
        guard isActive || next != base else { return }
        // Hold one page point for the whole glide; re-reading it each frame would drift.
        if !isActive || anchor.map({ hypot($0.viewPoint.x - point.x, $0.viewPoint.y - point.y) > 1 }) != false {
            anchor = ZoomAnchor(point, in: view)
        }
        guard anchor != nil else { stop(); return }
        target = next
        endsAtFit = reachesFit
        guard !isActive else { return }
        shown = view.scaleFactor
        controller.leaveFitMode()
        lastFrame = 0
        sinceRedraw = 0
        let link = view.displayLink(target: self, selector: #selector(frame))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func frame(_ link: CADisplayLink) {
        let elapsed = lastFrame > 0 ? link.targetTimestamp - lastFrame : link.duration
        lastFrame = link.targetTimestamp
        advance(by: elapsed)
    }

    func advance(by elapsed: CFTimeInterval) {
        guard isActive else { return }
        guard let view else { stop(); return }
        if view.withController({ _ in advanceGlide(by: elapsed) }) == nil { stop() }
    }

    private func advanceGlide(by elapsed: CFTimeInterval) {
        // Anything else that sets the zoom or turns the page wins over the glide.
        guard let view, let anchor, let controller = view.documentController, view.scaleFactor == shown,
              controller.fitMode == nil, view.visiblePages.contains(anchor.page) else { stop(); return }
        let remaining = log(target / shown)
        let done = abs(remaining) < 0.002
        sinceRedraw += elapsed
        let redraw = done || sinceRedraw >= Self.redrawInterval
        if redraw { sinceRedraw = 0 }
        controller.setScale(done ? target : shown * exp(remaining * (1 - exp(-elapsed / Self.settle))),
                            holding: anchor, redraw: redraw)
        shown = view.scaleFactor
        if done {
            endGlide()
            if endsAtFit { controller.fitPage() }
            endsAtFit = false
        }
    }

    func stop() {
        endGlide()
        endsAtFit = false
    }

    private func endGlide() {
        guard let link else { return }
        link.invalidate()
        self.link = nil
        anchor = nil
        view?.scheduleResolutionUpdate()
    }
}
