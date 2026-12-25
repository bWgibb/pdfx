import AppKit
import PDFCustomCore
import PDFKit

// Draw in page coordinates. Only a completed permanent gesture enters PDFKit.
final class MarkPreview: NSView, NSTextViewDelegate {
    private(set) var ink = CAShapeLayer()
    private var transform = CGAffineTransform.identity
    private(set) var mode = ToolMode.freehand
    private var style = AnnotationStyle()
    private(set) var start = CGPoint.zero
    private(set) var end = CGPoint.zero
    private var pointCount = 0
    private var polyline: NSBezierPath?
    private var path = CGMutablePath()
    private var completedBounds = CGRect.null
    // TextKit groups keystrokes by event. The document groups completed
    // markups explicitly, so each editing session needs its own undo stack.
    private let typingUndo = UndoManager()
    func undoManager(for view: NSTextView) -> UndoManager? { typingUndo }
    private var editor: NSTextView?
    private weak var controller: PDFDocumentController?
    private weak var page: PDFPage?
    private var editing: PDFAnnotation?
    private var initialRect = CGRect.zero
    private var noteRect = CGRect.zero
    private var tip: CGPoint?
    private var editingTip: CGPoint?
    private var temporary = false
    private var movingBox: CALayer?
    private var restoreMarks: (() -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let editor, editor.isEditable else { return nil }
        return editor.hitTest(convert(point, from: superview))
    }

    func configure(page: PDFPage, view: PDFView) {
        func local(_ point: CGPoint) -> CGPoint { convert(view.convert(point, from: page), from: view) }
        let origin = local(.zero)
        let x = local(CGPoint(x: 1, y: 0)), y = local(CGPoint(x: 0, y: 1))
        transform = CGAffineTransform(a: x.x - origin.x, b: x.y - origin.y,
                                      c: y.x - origin.x, d: y.y - origin.y, tx: origin.x, ty: origin.y)
        wantsLayer = true
        layer?.masksToBounds = true
        ink.anchorPoint = .zero
        ink.contentsScale = (window?.backingScaleFactor ?? 2) * max(1, view.scaleFactor)
        ink.fillColor = nil
        ink.lineCap = .round
        ink.lineJoin = .round
        layer?.addSublayer(ink)
    }

    // Render the text once at display resolution. Core Animation moves it
    // and a vector leader without asking PDFKit to rebuild either appearance.
    // Oversize boxes use the ordinary PDFKit drag path.
    func prepareMove(_ box: PDFAnnotation, leader: TextMarkup.Leader) -> Bool {
        let rect = box.bounds
        let scale = ink.contentsScale
        let width = ceil(rect.width * scale), height = ceil(rect.height * scale)
        let arrow = leader.arrow
        guard box.shouldDisplay, arrow.shouldDisplay, width > 0, height > 0,
              width <= 4096, height <= 4096, width * height <= 2_000_000,
              let context = CGContext(data: nil, width: Int(width), height: Int(height),
                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.scaleBy(x: width / rect.width, y: height / rect.height)
        context.translateBy(x: -rect.minX, y: -rect.minY)
        box.draw(with: .cropBox, in: context)
        guard let image = context.makeImage() else { return false }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let label = CALayer()
        label.anchorPoint = .zero
        label.bounds = CGRect(origin: .zero, size: rect.size)
        label.contents = image
        var orientation = transform
        orientation.tx = 0
        orientation.ty = 0
        label.setAffineTransform(orientation)
        layer?.addSublayer(label)
        movingBox = label
        ink.lineWidth = arrow.border?.lineWidth ?? 1
        ink.strokeColor = arrow.color.cgColor
        ink.fillColor = ink.strokeColor
        mode = .arrow
        box.shouldDisplay = false
        arrow.shouldDisplay = false
        restoreMarks = {
            box.shouldDisplay = true
            arrow.shouldDisplay = true
        }
        return true
    }

    func moveBox(to rect: CGRect, tip: CGPoint) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        movingBox?.position = rect.origin.applying(transform)
        start = TextMarkup.anchor(rect, toward: tip)
        end = tip
        let shape = CGMutablePath()
        drawLine(shape)
        displayPath(shape)
        CATransaction.commit()
    }

    override func viewWillMove(toSuperview newSuperview: NSView?) {
        if newSuperview == nil {
            restoreMarks?()
            restoreMarks = nil
        }
        super.viewWillMove(toSuperview: newSuperview)
    }

    func begin(at point: CGPoint, mode: ToolMode, style: AnnotationStyle) {
        self.mode = mode
        self.style = style
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        ink.strokeColor = NSColor(rgba: style.color).withAlphaComponent(style.opacity).cgColor
        ink.lineWidth = max(0.5, style.lineWidth)
        start = point
        end = point
        if mode.isRemoval {
            ink.fillColor = (mode == .redact ? NSColor.black : NSColor.white).cgColor
            ink.strokeColor = NSColor.controlAccentColor.cgColor
            ink.lineWidth = 1
        } else if mode == .rectangle || mode == .textNote {
            ink.fillColor = NSColor(rgba: style.interiorColor).cgColor
        } else if mode == .arrow {
            ink.fillColor = ink.strokeColor
        } else if mode == .highlight {
            ink.fillColor = NSColor(rgba: style.color).withAlphaComponent(0.45).cgColor
            ink.strokeColor = nil
        } else if mode == .freehand {
            pointCount = 1
            path.move(to: point)
            path.addLine(to: CGPoint(x: point.x + 0.001, y: point.y))
            displayPath(path)
        }
    }

    func append(_ point: CGPoint) {
        guard point != end else { return }
        let previous = end
        end = point
        let shape = CGMutablePath()
        switch mode {
        case .freehand:
            pointCount += 1
            let mid = CGPoint(x: (previous.x + point.x) / 2, y: (previous.y + point.y) / 2)
            if pointCount == 3 {
                // A two-point drag remains a single straight line. Once a
                // curve starts, sample it incrementally for the PDF ink list.
                let line = NSBezierPath()
                line.move(to: start)
                polyline = line
                sampleCurve(control: start, to: CGPoint(x: (start.x + previous.x) / 2, y: (start.y + previous.y) / 2))
            }
            if pointCount >= 3 { sampleCurve(control: previous, to: mid) }
            path.addQuadCurve(to: mid, control: previous)
            // Keep the mutable tail short. Joined round caps are invisible
            // for opaque ink. Translucent ink stays one path to avoid seams.
            if pointCount.isMultiple(of: 128), style.opacity == 1 {
                finishSegment(at: mid)
            }
            shape.addPath(path)
            shape.addLine(to: point)
        case .rectangle, .textNote, .redact, .whiteout, .highlight:
            shape.addRect(CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y).standardized)
        case .cloud:
            shape.addPath(CloudPath.path(in: CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y).standardized
                .insetBy(dx: ink.lineWidth / 2, dy: ink.lineWidth / 2)))
        case .callout:
            shape.move(to: point)
            shape.addLine(to: start)
        case .line, .arrow:
            drawLine(shape)
        default: return
        }
        displayPath(shape)
    }

    private func sampleCurve(control: CGPoint, to: CGPoint) {
        guard let polyline else { return }
        let from = polyline.currentPoint
        let error = hypot(from.x - 2 * control.x + to.x, from.y - 2 * control.y + to.y)
        let steps = min(32, max(1, Int(ceil(sqrt(error * 2)))))
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps), u = 1 - t
            polyline.line(to: CGPoint(x: u*u*from.x + 2*u*t*control.x + t*t*to.x,
                                      y: u*u*from.y + 2*u*t*control.y + t*t*to.y))
        }
    }

    private func finishSegment(at midpoint: CGPoint) {
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        displayPath(path)
        completedBounds = completedBounds.union(path.boundingBox)
        let tail = CAShapeLayer()
        tail.anchorPoint = .zero
        tail.contentsScale = ink.contentsScale
        tail.strokeColor = ink.strokeColor
        tail.lineWidth = ink.lineWidth
        tail.fillColor = nil
        tail.lineCap = .round
        tail.lineJoin = .round
        layer.addSublayer(tail)
        ink = tail
        path = CGMutablePath()
        path.move(to: midpoint)
    }

    func updateInkScale(_ scale: CGFloat) {
        for case let piece as CAShapeLayer in layer?.sublayers ?? [] {
            piece.contentsScale = scale
        }
    }

    private func drawLine(_ shape: CGMutablePath) {
        shape.move(to: start)
        shape.addLine(to: end)
        if mode == .arrow {
            let angle = atan2(end.y - start.y, end.x - start.x)
            let length = min(hypot(end.x - start.x, end.y - start.y), max(6, ink.lineWidth * 5))
            for offset in [-0.42, 0.42] {
                shape.addLine(to: CGPoint(x: end.x - length * cos(angle + offset), y: end.y - length * sin(angle + offset)))
            }
            shape.addLine(to: end)
        }
    }

    func annotation() -> PDFAnnotation? {
        let extent = mode == .freehand ? completedBounds.union(path.boundingBox).union(CGRect(origin: end, size: .zero)) :
            CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y).standardized
        guard max(extent.width, extent.height) >= 2 else { return nil }
        if mode.isRemoval {
            guard extent.width >= 1, extent.height >= 1 else { return nil }
            let mask = PDFAnnotation(bounds: extent, forType: .square, withProperties: nil)
            let key = mode == .redact ? "pdfx-redact-" : "pdfx-whiteout-"
            guard mask.setValue(key + UUID().uuidString, forAnnotationKey: .name), mask.removalColor != nil else { return nil }
            mask.color = mode == .redact ? .black : .white
            mask.interiorColor = mask.color
            mask.border = PDFBorder()
            mask.border?.lineWidth = 0
            return mask
        }
        if mode == .cloud {
            guard extent.width >= 6, extent.height >= 6 else { return nil }
            return PDFAnnotation.cloud(in: extent, style: style)
        }
        if mode == .highlight {
            // An area highlight is a standard Highlight annotation whose one
            // quadrilateral is the dragged rectangle, so it matches text highlights.
            guard extent.width >= 2, extent.height >= 2 else { return nil }
            let mark = PDFAnnotation(bounds: extent, forType: .highlight, withProperties: nil)
            let w = extent.width, h = extent.height
            mark.quadrilateralPoints = [NSValue(point: CGPoint(x: 0, y: h)), NSValue(point: CGPoint(x: w, y: h)),
                                        NSValue(point: .zero), NSValue(point: CGPoint(x: w, y: 0))]
            AnnotationToolController.apply(style: style, to: mark)
            return mark
        }
        let result = AnnotationToolController.makeDraftAnnotation(mode: mode, start: start, style: style)
        if mode == .freehand {
            let local = polyline ?? NSBezierPath()
            if local.isEmpty { local.move(to: start) }
            local.line(to: end)
            result.bounds = local.bounds.insetBy(dx: -8, dy: -8)
            local.transform(using: AffineTransform(translationByX: -result.bounds.minX, byY: -result.bounds.minY))
            result.add(local)
        } else {
            AnnotationToolController.updateDraftAnnotation(result, start: start, end: end)
        }
        return result
    }

    func highlight(_ rects: [CGRect], style: AnnotationStyle, duration: Double) {
        ink.fillColor = NSColor(rgba: style.color).withAlphaComponent(0.45).cgColor
        path.addRects(rects)
        displayPath(path)
        fade(after: duration)
    }

    func editText(_ rect: CGRect, on page: PDFPage, controller: PDFDocumentController, font: NSFont,
                  existing: PDFAnnotation?, tip: CGPoint?) {
        self.controller = controller
        self.page = page
        self.tip = tip
        editing = existing
        editingTip = existing.flatMap { TextMarkup.Leader($0)?.tip }
        temporary = existing == nil && controller.fadeEnabled
        initialRect = rect
        style = controller.annotationStyle
        if tip == nil { style.lineWidth = 0 }
        let field = NSTextView(frame: .zero)
        field.isRichText = false
        field.allowsUndo = true
        field.isAutomaticQuoteSubstitutionEnabled = false
        field.isAutomaticDashSubstitutionEnabled = false
        field.isAutomaticSpellingCorrectionEnabled = false
        field.font = font
        field.textColor = existing?.fontColor ?? NSColor(rgba: style.color)
        field.backgroundColor = .white
        field.insertionPointColor = .black
        field.textContainer?.lineFragmentPadding = 0
        field.textContainerInset = NSSize(width: TextMarkup.horizontalInset, height: 4)
        field.isVerticallyResizable = false
        field.isHorizontallyResizable = false
        field.textContainer?.widthTracksTextView = true
        field.string = existing?.contents ?? ""
        field.wantsLayer = true
        field.layer?.borderColor = NSColor.controlAccentColor.cgColor
        field.layer?.borderWidth = 1
        field.delegate = self
        editor = field
        addSubview(field)
        layoutText()
        window?.makeFirstResponder(field)
        field.selectAll(nil)
    }

    func changeFont(_ font: NSFont) {
        editor?.font = font
        layoutText()
    }

    private func layoutText() {
        guard let page, let field = editor, let font = field.font else { return }
        let target = tip ?? editingTip
        var rect = initialRect
        if let tip {
            // Grow away from the release point. A short label should not
            // cover a fixed 220 pt strip of the drawing.
            let natural = (field.string as NSString).size(withAttributes: [.font: font]).width
            let width = min(rect.width, max(3 * font.pointSize, ceil(natural) + 12))
            if rect.maxX <= tip.x { rect.origin.x = rect.maxX - width }
            rect.size.width = width
        }
        noteRect = TextMarkup.fitted(rect, text: field.string, font: font, on: page, tip: target)
        field.frame = noteRect.applying(transform)
        if let tip {
            let anchor = TextMarkup.anchor(noteRect, toward: tip)
            let pointer = CGMutablePath()
            pointer.move(to: anchor)
            pointer.addLine(to: tip)
            let angle = atan2(tip.y-anchor.y, tip.x-anchor.x)
            for delta in [-0.4, 0.4] {
                pointer.addLine(to: CGPoint(x: tip.x - 11*cos(angle+delta), y: tip.y - 11*sin(angle+delta)))
            }
            pointer.addLine(to: tip)
            ink.strokeColor = field.textColor?.cgColor
            ink.fillColor = ink.strokeColor
            ink.lineWidth = style.lineWidth
            displayPath(pointer)
        }
    }

    func textDidChange(_ notification: Notification) { layoutText() }
    func textDidEndEditing(_ notification: Notification) { commitText() }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) { commitText(cancel: true); return true }
        if selector == #selector(NSResponder.insertNewline(_:)) {
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { textView.insertNewlineIgnoringFieldEditor(nil) }
            else { commitText() }
            return true
        }
        return false
    }

    func commitText(cancel: Bool = false) {
        guard let field = editor else { return }
        editor = nil
        field.delegate = nil
        controller?.pdfView?.typingPreview = nil
        let text = field.string.trimmingCharacters(in: .whitespacesAndNewlines)
        if window?.firstResponder === field { controller?.focusViewer() }
        guard !cancel, !text.isEmpty, let page, let controller, controller.document === page.document,
              let font = field.font else { removeFromSuperview(); return }
        if temporary {
            field.isEditable = false
            field.isSelectable = false
            field.layer?.borderWidth = 0
            fade(after: controller.preferences.fadeDuration)
            return
        }
        removeFromSuperview()
        if let editing {
            if editing.font?.fontName != font.fontName || editing.font?.pointSize != font.pointSize {
                controller.setNoteFont(editing, font: font)
            }
            controller.updateNote(editing, text: text)
            return
        }
        guard controller.canEdit else { return }
        let box = AnnotationToolController.makeText(text, bounds: noteRect, font: font, style: style)
        if let tip {
            let arrow = AnnotationToolController.makeDraftAnnotation(mode: .arrow, start: tip, style: style)
            AnnotationToolController.updateDraftAnnotation(arrow, start: TextMarkup.anchor(noteRect, toward: tip), end: tip)
            TextMarkup.pair(box: box, arrow: arrow)
            controller.setCallout(box, arrow: arrow, page: page, present: true)
        } else {
            controller.addAnnotation(box, to: page, actionName: "Add Text Box")
        }
    }

    private func displayPath(_ curve: CGPath) {
        guard let local = curve.copy(using: &transform) else { return }
        let pad = ink.lineWidth / 2 + 1
        let region = local.boundingBox.insetBy(dx: -pad, dy: -pad).integral.intersection(bounds)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if region.isEmpty {
            ink.path = nil
            CATransaction.commit()
            return
        }
        ink.bounds = region
        ink.position = region.origin
        ink.path = local
        CATransaction.commit()
    }

    func fade(after duration: Double) {
        guard let layer else { removeFromSuperview(); return }
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 1, 0]
        fade.keyTimes = [0, NSNumber(value: 1 - min(0.32, duration * 0.3) / duration), 1]
        fade.timingFunctions = [CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(name: .easeInEaseOut)]
        fade.duration = duration
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            DispatchQueue.main.async { self?.removeFromSuperview() }
        }
        layer.opacity = 0
        layer.add(fade, forKey: "fade")
        CATransaction.commit()
    }
}
