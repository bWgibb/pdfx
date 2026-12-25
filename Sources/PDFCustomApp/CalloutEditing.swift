import AppKit
import PDFKit

// Bluebeam-style editing of text boxes and callouts. A selected box shows
// eight handles that resize it; a callout also shows a handle on its arrow
// tip. Dragging the box moves only the box, dragging the tip moves only the
// tip, and dragging the leader moves the whole callout. The leader always
// starts at the midpoint of the box side nearest the tip.
enum CalloutDrag {
    case resize(dx: Int, dy: Int)   // -1 moves the min edge, 1 the max edge, 0 neither
    case tip
    case whole

    var actionName: String {
        switch self {
        case .resize: "Resize Text Box"
        case .tip: "Move Callout Arrow"
        case .whole: "Move Callout"
        }
    }
}

struct CalloutEdit {
    let box: PDFAnnotation
    let page: PDFPage
    let drag: CalloutDrag
    let start: CGPoint
    let bounds: CGRect
    let tip: CGPoint?
}

// Draws the selection outline and handles above the page. It never takes
// mouse events; CustomPDFView hit-tests the handles itself.
final class SelectionOverlay: NSView {
    private let outline = CAShapeLayer()
    private let knobs = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for shape in [outline, knobs] {
            shape.anchorPoint = .zero
            layer?.addSublayer(shape)
        }
        outline.fillColor = nil
        outline.strokeColor = NSColor.controlAccentColor.cgColor
        knobs.fillColor = NSColor.white.cgColor
        knobs.strokeColor = NSColor.controlAccentColor.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    // Match the document view so local offsets keep their direction.
    override var isFlipped: Bool { superview?.isFlipped ?? false }

    // All geometry is in the superview's (document view's) coordinates.
    func show(box: CGRect, handles: [CGPoint], tip: CGPoint?, knob: CGFloat, line: CGFloat, scale: CGFloat) {
        let pad = knob * 2
        var extent = box
        if let tip { extent = extent.union(CGRect(origin: tip, size: .zero)) }
        frame = extent.insetBy(dx: -pad, dy: -pad)
        let origin = frame.origin
        func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - origin.x, y: p.y - origin.y) }
        let rect = CGMutablePath()
        rect.addRect(CGRect(origin: local(box.origin), size: box.size))
        let squares = CGMutablePath()
        for point in handles {
            let p = local(point)
            squares.addRect(CGRect(x: p.x - knob / 2, y: p.y - knob / 2, width: knob, height: knob))
        }
        if let tip {
            let p = local(tip)
            squares.addEllipse(in: CGRect(x: p.x - knob * 0.6, y: p.y - knob * 0.6, width: knob * 1.2, height: knob * 1.2))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shape in [outline, knobs] {
            shape.frame = bounds
            shape.lineWidth = line
            shape.contentsScale = scale
        }
        outline.lineDashPattern = [NSNumber(value: Double(line * 4)), NSNumber(value: Double(line * 3))]
        outline.path = rect
        knobs.path = squares
        CATransaction.commit()
        isHidden = false
    }
}

extension CustomPDFView {
    static let handleOffsets = [(-1, -1), (0, -1), (1, -1), (1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0)]

    // The selected markup in this view's document, outlined on the page.
    var selectedMarkup: PDFAnnotation? {
        guard let controller = documentController, typingPreview == nil,
              let mark = controller.selectedAnnotation, let page = mark.page, page.document === document else { return nil }
        return mark
    }

    // The selected box when it can be edited with handles.
    var editableSelection: PDFAnnotation? {
        guard let controller = documentController, controller.canEdit, typingPreview == nil,
              let box = controller.selectedAnnotation, box.type == "FreeText", box.removalColor == nil,
              let page = box.page, page.document === document else { return nil }
        return box
    }

    static func handlePoint(_ rect: CGRect, _ dx: Int, _ dy: Int) -> CGPoint {
        CGPoint(x: rect.midX + CGFloat(dx) * rect.width / 2, y: rect.midY + CGFloat(dy) * rect.height / 2)
    }

    // Page-space distance that covers a few screen points.
    private func pageSlop(_ points: CGFloat) -> CGFloat { points / max(0.01, scaleFactor) }

    func calloutHandle(at viewPoint: NSPoint) -> (PDFAnnotation, PDFPage, CalloutDrag)? {
        guard let box = editableSelection, let page = box.page else { return nil }
        let p = convert(viewPoint, to: page)
        let reach = pageSlop(6)
        if let tip = TextMarkup.Leader(box)?.tip, hypot(p.x - tip.x, p.y - tip.y) <= reach { return (box, page, .tip) }
        for (dx, dy) in Self.handleOffsets {
            let h = Self.handlePoint(box.bounds, dx, dy)
            if abs(p.x - h.x) <= reach && abs(p.y - h.y) <= reach { return (box, page, .resize(dx: dx, dy: dy)) }
        }
        return nil
    }

    func beginCalloutEdit(_ box: PDFAnnotation, page: PDFPage, drag: CalloutDrag, at viewPoint: NSPoint) {
        calloutEdit = CalloutEdit(box: box, page: page, drag: drag, start: convert(viewPoint, to: page),
                                  bounds: box.bounds, tip: TextMarkup.Leader(box)?.tip)
    }

    func updateCalloutEdit(to viewPoint: NSPoint) {
        guard let edit = calloutEdit, let controller = documentController else { return }
        let p = convert(viewPoint, to: edit.page)
        let crop = edit.page.bounds(for: .cropBox)
        var d = CGPoint(x: p.x - edit.start.x, y: p.y - edit.start.y)
        let b = edit.bounds
        switch edit.drag {
        case .tip:
            guard let tip = edit.tip else { return }
            let moved = CGPoint(x: min(max(tip.x + d.x, crop.minX), crop.maxX), y: min(max(tip.y + d.y, crop.minY), crop.maxY))
            controller.setCalloutGeometry(edit.box, bounds: b, tip: moved)
        case .whole:
            d.x = min(max(d.x, crop.minX - b.minX), crop.maxX - b.maxX)
            d.y = min(max(d.y, crop.minY - b.minY), crop.maxY - b.maxY)
            let tip = edit.tip.map { CGPoint(x: min(max($0.x + d.x, crop.minX), crop.maxX), y: min(max($0.y + d.y, crop.minY), crop.maxY)) }
            controller.setCalloutGeometry(edit.box, bounds: b.offsetBy(dx: d.x, dy: d.y), tip: tip)
        case let .resize(dx, dy):
            let font = edit.box.font ?? TextMarkup.font(nil, size: nil)
            let text = edit.box.contents ?? ""
            let minWidth = min(crop.width, 3 * font.pointSize)
            var minX = b.minX, maxX = b.maxX, minY = b.minY, maxY = b.maxY
            if dx < 0 { minX = max(crop.minX, min(b.minX + d.x, b.maxX - minWidth)) }
            if dx > 0 { maxX = min(crop.maxX, max(b.maxX + d.x, b.minX + minWidth)) }
            // Never hide text: the box is at least as tall as its wrapped text.
            let minHeight = min(crop.height, TextMarkup.minimumHeight(text, font: font, width: maxX - minX))
            if dy < 0 { minY = min(b.minY + d.y, maxY - minHeight) }
            if dy > 0 { maxY = max(b.maxY + d.y, minY + minHeight) }
            if dy == 0 && maxY - minY < minHeight { minY = maxY - minHeight }
            if minY < crop.minY { maxY += crop.minY - minY; minY = crop.minY }
            if maxY > crop.maxY { minY -= maxY - crop.maxY; maxY = crop.maxY }
            controller.setCalloutGeometry(edit.box, bounds: CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY), tip: edit.tip)
        }
        updateSelectionOverlay()
    }

    func finishCalloutEdit() {
        guard let edit = calloutEdit else { return }
        calloutEdit = nil
        documentController?.registerCalloutChange(edit.box, from: (edit.bounds, edit.tip), actionName: edit.drag.actionName)
        updateSelectionOverlay()
    }

    func cancelCalloutEdit() {
        guard let edit = calloutEdit else { return }
        calloutEdit = nil
        documentController?.setCalloutGeometry(edit.box, bounds: edit.bounds, tip: edit.tip)
        updateSelectionOverlay()
    }

    // Every markup can be picked up with the text selection tool too, as with
    // Bluebeam's single Select tool. Unfilled shapes and pen strokes respond
    // only on their lines, so text inside them stays selectable, and a
    // highlight over text waits for a click (see textHighlight(at:)).
    func grabsMarkup(at viewPoint: NSPoint) -> Bool {
        if calloutHandle(at: viewPoint) != nil { return true }
        guard documentController?.canEdit == true, let page = page(for: viewPoint, nearest: false),
              let mark = markup(at: convert(viewPoint, to: page), on: page, bordersOnly: true) else { return false }
        return !mark.isTextHighlight
    }

    func scheduleSelectionOverlay() {
        guard !selectionOverlayPending else { return }
        selectionOverlayPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            selectionOverlayPending = false
            updateSelectionOverlay()
        }
    }

    // `moving` shows the handles at a box position not yet written to the PDF.
    func updateSelectionOverlay(moving: CGRect? = nil) {
        // Drawing tools select each new mark for Delete; outline it only for the select tools.
        let selecting = [.selectText, .selectAnnotation].contains(documentController?.toolState.activeMode)
        guard let canvas = documentView, let box = selectedMarkup, let page = box.page,
              selecting || box === editableSelection, box.shouldDisplay || moving != nil else {
            selectionOverlay?.isHidden = true
            return
        }
        let overlay: SelectionOverlay
        if let existing = selectionOverlay, existing.superview === canvas {
            overlay = existing
        } else {
            selectionOverlay?.removeFromSuperview()
            overlay = SelectionOverlay(frame: .zero)
            selectionOverlay = overlay
        }
        if overlay.superview == nil || canvas.subviews.last !== overlay {
            canvas.addSubview(overlay, positioned: .above, relativeTo: nil)
        }
        func doc(_ point: CGPoint) -> CGPoint { canvas.convert(convert(point, from: page), from: self) }
        let rect = moving ?? box.bounds
        let a = doc(rect.origin), b = doc(CGPoint(x: rect.maxX, y: rect.maxY))
        let docRect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
        // Text boxes and callouts get handles; other markups an outline only.
        let editable = box === editableSelection
        let handles = editable ? Self.handleOffsets.map { doc(Self.handlePoint(rect, $0.0, $0.1)) } : []
        let tip = editable ? TextMarkup.Leader(box).map { doc($0.tip) } : nil
        let unit = canvas.convert(NSSize(width: 1, height: 1), from: self).width
        overlay.show(box: docRect, handles: handles, tip: tip, knob: 7 * abs(unit), line: abs(unit),
                     scale: (window?.backingScaleFactor ?? 2) * max(1, scaleFactor))
    }

    func cursor(for drag: CalloutDrag) -> NSCursor {
        guard case let .resize(dx, dy) = drag else { return .crosshair }
        if #available(macOS 15.0, *) {
            let position: NSCursor.FrameResizePosition = switch (dx, dy) {
            case (-1, -1): .bottomLeft
            case (0, -1): .bottom
            case (1, -1): .bottomRight
            case (1, 0): .right
            case (1, 1): .topRight
            case (0, 1): .top
            case (-1, 1): .topLeft
            default: .left
            }
            return .frameResize(position: position, directions: .all)
        }
        return dy == 0 ? .resizeLeftRight : dx == 0 ? .resizeUpDown : .crosshair
    }
}
