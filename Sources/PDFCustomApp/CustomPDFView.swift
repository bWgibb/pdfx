import AppKit
import Combine
import PDFCustomCore
import PDFKit

@MainActor
final class CustomPDFView: PDFView {
    weak var documentController: PDFDocumentController? {
        didSet {
            guard documentController !== oldValue else { return }
            // Follow selection, undo and text edits that move a selected box.
            selectionWatch = documentController?.objectWillChange.sink { [weak self] _ in
                DispatchQueue.main.async { [weak self] in self?.scheduleSelectionOverlay() }
            }
        }
    }
    private var selectionWatch: AnyCancellable?
    /// 0 for a tab's own viewer, 1 for the second viewer of the same PDF in a split.
    var paneSlot = 0

    /// Runs `body` on this viewer's controller with this viewer as its target.
    @discardableResult func withController<T>(_ body: (PDFDocumentController) -> T) -> T? {
        guard let controller = documentController else { return nil }
        return controller.acting(self) { body(controller) }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { documentController?.paneDidBecomeActive(self) }
        return accepted
    }
    var calloutEdit: CalloutEdit?
    var selectionOverlay: SelectionOverlay?
    var selectionOverlayPending = false

    private var panStartLocation: NSPoint?
    private var panStartOrigin: NSPoint?
    private var dragStartPage: PDFPage?
    private var dragStartPoint: NSPoint?
    private var draggedAnnotation: PDFAnnotation?
    private var draggedAnnotationOriginalBounds: NSRect?
    private var dragLeader: TextMarkup.Leader?
    private var movePreview: MarkPreview?
    private var pendingBounds: CGRect?
    // Select Text: a click on highlighted text selects the highlight; a drag is left to PDFKit.
    private var pendingHighlightClick: (mark: PDFAnnotation, at: NSPoint)?
    private(set) var liveStroke: MarkPreview?
    weak var typingPreview: MarkPreview? { didSet { scheduleSelectionOverlay() } }

    func finishTyping() {
        typingPreview?.commitText()
        finishFormField()
    }

    func startTyping(page: PDFPage, start: CGPoint, end: CGPoint, callout: Bool = false, existing: PDFAnnotation? = nil) {
        guard let controller = documentController, let editor = preview(on: page) else { return }
        let font = existing?.font ?? TextMarkup.font(controller.preferences.noteFace, size: controller.preferences.noteSize)
        let crop = page.bounds(for: .cropBox)
        let dragged = abs(end.x - start.x) > 10
        let width = callout || !dragged ? min(220, crop.width) : abs(end.x - start.x)
        var x = dragged ? min(start.x, end.x) : start.x
        var y = max(start.y, end.y)
        if callout {
            x = end.x >= start.x ? end.x : end.x - width
            y = end.y + font.pointSize
            if !dragged && abs(end.y - start.y) < 10 {
                x = start.x + width + 72 < crop.maxX ? start.x + 72 : start.x - width - 72
                y = start.y + 64
            }
        }
        let rect = existing?.bounds ?? CGRect(x: x, y: y, width: width, height: 0)
        typingPreview = editor
        editor.editText(rect, on: page, controller: controller, font: font, existing: existing, tip: callout ? start : nil)
    }

    func clearFadeStrokes() {
        cancelGesture()
        documentView?.subviews.compactMap { $0 as? MarkPreview }.forEach { $0.removeFromSuperview() }
    }

    /// PDFKit registers its own undo steps while a form is filled in. The document's undo
    /// manager needs every step inside a group and throws otherwise, which stopped check boxes
    /// from changing. `syncForm` records the finished entries in the document's undo history.
    let pdfKitUndo = UndoManager()
    override var undoManager: UndoManager? { pdfKitUndo }

    var searchOverlay: SearchOverlay?

    // Links to a page in this PDF arrive here.
    override func perform(_ action: PDFAction) {
        if action is PDFActionGoTo || action is PDFActionNamed { withController { $0.noteJump() } }
        super.perform(action)
    }

    private var openingDocument: PDFDocument?
    private var inputMonitor: Any?
    private var wheelMonitor: Any?
    private var clickMonitor: Any?

    /// A press anywhere in this viewer makes it the active side of a split, including on
    /// text, where PDFKit's own page view takes the click.
    private func activateOnClick(_ event: NSEvent) {
        guard let window, event.window === window, let controller = documentController else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point), visibleRect.contains(point),
              window.contentView?.hitTest(event.locationInWindow)?.isDescendant(of: self) == true else { return }
        pageTurn.hide()
        if (window.firstResponder as? NSView)?.isDescendant(of: self) != true { window.makeFirstResponder(self) }
        controller.paneDidBecomeActive(self)
    }

    // PDFKit's go(to: PDFPage) blocks on a background preview even if the
    // next input immediately supersedes that page. A destination with no
    // position or zoom requests the same viewport without that wait.
    func jump(to page: PDFPage) {
        guard displayMode == .singlePage else { go(to: page); return }
        let unspecified = kPDFDestinationUnspecifiedValue
        go(to: PDFDestination(page: page, at: CGPoint(x: unspecified, y: unspecified)))
    }

    let pageTurn = PageTurnPreview()
    private(set) lazy var zoomGlide = ZoomGlide(self)

    func cancelInitialPositioning() {
        zoomGlide.stop()
        endInitialPositioning()
    }

    private func endInitialPositioning() {
        openingDocument = nil
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
        inputMonitor = nil
    }

    // PDFKit can restore an earlier scroll origin after its first scale/layout pass.
    // Settle once after layout, but never move the page after the user intervenes.
    func positionFirstPage(restoring origin: NSPoint? = nil) {
        cancelInitialPositioning()
        restoreScroll(origin)
        openingDocument = document
        inputMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .otherMouseDown, .keyDown, .scrollWheel, .magnify]) { [weak self] event in
            self?.endInitialPositioning()
            return event
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self, weak document] in
            guard let self, let document, openingDocument === document else { return }
            cancelInitialPositioning()
            guard self.document === document else { return }
            restoreScroll(origin)
            withController { $0.refreshCurrentPageIndex() }
        }
    }

    private func restoreScroll(_ origin: NSPoint?) {
        guard let origin, let scroll = pdfScrollView else { scrollToEdge(top: true); return }
        let clip = scroll.contentView
        let proposed = NSRect(origin: origin, size: clip.bounds.size)
        clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
        scroll.reflectScrolledClipView(clip)
    }

    private func scrollToEdge(top: Bool) {
        guard let scroll = pdfScrollView, let content = scroll.documentView else { return }
        let clip = scroll.contentView
        var rect = clip.bounds
        let topY = content.isFlipped ? content.frame.minY : content.frame.maxY - rect.height
        let bottomY = content.isFlipped ? content.frame.maxY - rect.height : content.frame.minY
        rect.origin.y = top ? topY : bottomY
        clip.scroll(to: clip.constrainBoundsRect(rect).origin)
        scroll.reflectScrolledClipView(clip)
    }

    /// True when the view shows the top (or bottom) edge of the displayed page.
    func isScrolledToEdge(top: Bool) -> Bool {
        guard let scroll = pdfScrollView, let content = scroll.documentView else { return true }
        let visible = scroll.contentView.bounds, frame = content.frame
        let atTop = content.isFlipped ? visible.minY <= frame.minY + 1 : visible.maxY >= frame.maxY - 1
        let atBottom = content.isFlipped ? visible.maxY >= frame.maxY - 1 : visible.minY <= frame.minY + 1
        return top ? atTop : atBottom
    }

    private func scrollWithinPage(by points: CGFloat) {
        guard let scroll = pdfScrollView, let content = scroll.documentView else { return }
        let clip = scroll.contentView
        guard clip.frame.height > 0 else { return }
        var rect = clip.bounds
        let distance = points * rect.height / clip.frame.height
        rect.origin.y += content.isFlipped ? -distance : distance
        clip.scroll(to: clip.constrainBoundsRect(rect).origin)
        scroll.reflectScrolledClipView(clip)
    }

    private func scrollSideways(by points: CGFloat) {
        guard let scroll = pdfScrollView else { return }
        let clip = scroll.contentView
        guard clip.frame.width > 0 else { return }
        var rect = clip.bounds
        rect.origin.x -= points * rect.width / clip.frame.width
        clip.scroll(to: clip.constrainBoundsRect(rect).origin)
        scroll.reflectScrolledClipView(clip)
    }

    var pdfScrollView: NSScrollView? { documentView?.enclosingScrollView }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = bounds.size != newSize
        super.setFrameSize(newSize)
        if changed { scheduleRefit() }
    }

    func scheduleRefit() {
        guard let mode = withController({ $0.fitMode }), mode != nil, !refitPending else { return }
        refitPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            refitPending = false
            withController { controller in
                switch controller.fitMode {
                case .width: controller.fitWidth()
                case .page: controller.fitPage()
                case nil: break
                }
            }
        }
    }

    private var refitPending = false
    private var resolutionPending = false

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        scheduleResolutionUpdate()
    }

    @objc func scheduleResolutionUpdate() {
        hideStaleHighlights()
        guard !resolutionPending else { return }
        resolutionPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.045) { [weak self] in
            guard let self else { return }
            resolutionPending = false
            // Redrawing every markup mid-zoom would cost frames; the glide asks again when it ends.
            if !zoomGlide.isActive { refreshMarkupResolution() }
            updateSelectionOverlay()
            updateSearchOverlay()
            withController { pageTurn.prepare(self, controller: $0) }
        }
    }

    @objc private func pageChanged() {
        DispatchQueue.main.async { [weak self] in self?.withController { $0.refreshCurrentPageIndex() } }
    }

    @objc private func lostFocus() {
        if documentController?.toolState.isTemporaryPanActive == true { documentController?.handleSpacebarUp() }
        cancelGesture()
    }

    @objc func cancelGesture() {
        cancelCalloutEdit()
        if let movePreview {
            movePreview.removeFromSuperview()
            self.movePreview = nil
            // A sidebar redraw mid-gesture may have sampled the hidden pair.
            documentController?.thumbnails?.invalidate(dragStartPage)
        }
        pendingBounds = nil
        liveStroke?.removeFromSuperview()
        liveStroke = nil
        if let original = draggedAnnotationOriginalBounds, let draggedAnnotation, draggedAnnotation.bounds != original {
            draggedAnnotation.bounds = original
            dragLeader?.move(to: original)
        }
        dragLeader = nil
        draggedAnnotation = nil
        draggedAnnotationOriginalBounds = nil
        dragStartPoint = nil
        dragStartPage = nil
        pendingHighlightClick = nil
        if panStartLocation != nil { endPan() }
    }

    // PDFKit hit-tests into its own page subviews. Keep native selection and links,
    // but route drawing and panning gestures on the document to this view.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let target = super.hitTest(point)
        if NSApp.currentEvent?.type == .scrollWheel { return target }
        if let active = typingPreview, let target, target.isDescendant(of: active) { return target }
        if NSApp.currentEvent?.type == .leftMouseDown, NSApp.currentEvent?.clickCount == 2, documentController?.canEdit == true,
           let page = page(for: convert(point, from: superview), nearest: false),
           markup(at: convert(convert(point, from: superview), to: page), on: page)?.type == "FreeText" { return self }
        // The text tool picks up markups as Bluebeam's Select tool does, and a
        // click away from a selected one clears the selection before selecting text.
        if documentController?.toolState.activeMode == .selectText, let target, let documentView, target.isDescendant(of: documentView),
           selectedMarkup != nil || grabsMarkup(at: convert(point, from: superview))
            || textHighlight(at: convert(point, from: superview)) != nil { return self }
        guard let mode = documentController?.toolState.activeMode, mode != .selectText,
              let target, let documentView, target.isDescendant(of: documentView) else { return target }
        return self
    }

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        for name in [Notification.Name.PDFViewScaleChanged, .PDFViewVisiblePagesChanged, .PDFViewPageChanged, .PDFViewDocumentChanged] {
            center.removeObserver(self, name: name, object: self)
            if window != nil {
                center.addObserver(self, selector: #selector(scheduleResolutionUpdate), name: name, object: self)
            }
        }
        center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
        if let clip = pdfScrollView?.contentView, window != nil {
            clip.postsBoundsChangedNotifications = true
            center.addObserver(self, selector: #selector(scheduleResolutionUpdate), name: NSView.boundsDidChangeNotification, object: clip)
        }
        observeForms()
        if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor); self.wheelMonitor = nil }
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor); self.clickMonitor = nil }
        for name in [Notification.Name.NSUndoManagerWillUndoChange, .NSUndoManagerWillRedoChange] {
            center.removeObserver(self, name: name, object: nil)
            if window != nil, let manager = documentController?.documentUndo {
                center.addObserver(self, selector: #selector(cancelGesture), name: name, object: manager)
            }
        }
        guard let window else {
            pageTurn.clear()
            cancelGesture()
            cancelInitialPositioning()
            documentController?.unregister(self)
            return
        }
        documentController?.register(self)
        // Intercept before PDFKit dispatches the event to its nested scroll view.
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            if !event.modifierFlags.contains(.command) { zoomGlide.stop() }
            return handleZoomWheel(event) || handleSidewaysWheel(event) || handleWheelPaging(event) ? nil : event
        }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            self?.activateOnClick(event)
            return event
        }
        center.addObserver(self, selector: #selector(pageChanged), name: .PDFViewPageChanged, object: self)
        center.addObserver(self, selector: #selector(lostFocus), name: NSWindow.didResignKeyNotification, object: window)
        window.isRestorable = false
        // In a split only the active side takes the keyboard.
        if documentController?.isActivePane(self) != false { window.makeFirstResponder(self) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = ShortcutModifier.from(event.modifierFlags)
        if window?.firstResponder === self,
           event.charactersIgnoringModifiers?.lowercased() == "z",
           flags == [.command] || flags == [.command, .shift] {
            let manager = documentController?.documentUndo
            if flags.contains(.shift) { manager?.redo() } else { manager?.undo() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard let controller = documentController else {
            super.keyDown(with: event)
            return
        }

        let flags = ShortcutModifier.from(event.modifierFlags)
        if event.keyCode == 48 && (flags == [.control] || flags == [.control, .shift]) {
            controller.owner?.cycle(flags.contains(.shift) ? -1 : 1)
            return
        }
        if event.charactersIgnoringModifiers == " ", flags.isEmpty {
            guard !event.isARepeat else { return }
            controller.handleSpacebarDown()
            NSCursor.openHand.set()
            return
        }

        if handleShortcut(event, controller: controller) {
            return
        }

        super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " " {
            documentController?.handleSpacebarUp()
            NSCursor.arrow.set()
            return
        }

        super.keyUp(with: event)
    }

    override func magnify(with event: NSEvent) {
        zoomGlide.stop()
        let point = convert(event.locationInWindow, from: nil)
        withController { $0.gestureScale(by: max(0.1, 1 + event.magnification), centeredAt: point) }
    }

    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 { beginPan(at: convert(event.locationInWindow, from: nil)) }
        else { super.otherMouseDown(with: event) }
    }

    override func otherMouseDragged(with event: NSEvent) {
        if event.buttonNumber == 2 { updatePan(to: convert(event.locationInWindow, from: nil)) }
        else { super.otherMouseDragged(with: event) }
    }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { endPan() } else { super.otherMouseUp(with: event) }
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard let controller = documentController, [.selectText, .selectAnnotation].contains(controller.toolState.activeMode),
              let (_, _, drag) = calloutHandle(at: convert(event.locationInWindow, from: nil)) else { return }
        cursor(for: drag).set()
    }

    override func mouseDown(with event: NSEvent) {
        if draggedAnnotation != nil || calloutEdit != nil { cancelGesture() }
        pendingHighlightClick = nil
        window?.makeFirstResponder(self)
        guard let controller = documentController else {
            super.mouseDown(with: event)
            return
        }

        let point = convert(event.locationInWindow, from: nil)
        controller.refreshCurrentPageIndex()

        if event.buttonNumber == 2 || controller.toolState.activeMode == .pan {
            beginPan(at: point)
            return
        }

        if (event.clickCount == 2 || (controller.toolState.activeMode == .textNote && !controller.fadeEnabled)),
           controller.canEdit, let page = page(for: point, nearest: false),
           let note = markup(at: convert(point, to: page), on: page), note.type == "FreeText" {
            startTyping(page: page, start: .zero, end: .zero, existing: note)
            return
        }

        let selecting = [.selectText, .selectAnnotation].contains(controller.toolState.activeMode)
        if selecting, let (box, page, drag) = calloutHandle(at: point) {
            beginCalloutEdit(box, page: page, drag: drag, at: point)
            return
        }

        switch controller.toolState.activeMode {
        case .selectText:
            if grabsMarkup(at: point) {
                beginAnnotationSelectionOrDrag(at: point, controller: controller, bordersOnly: true)
                return
            }
            if controller.selectedAnnotation != nil { controller.selectedAnnotation = nil }
            pendingHighlightClick = textHighlight(at: point).map { ($0, point) }
            super.mouseDown(with: event)
            // PDFKit tracks a text selection until release inside mouseDown.
            if NSApp.currentEvent?.type == .leftMouseUp, let up = NSApp.currentEvent { finishHighlightClick(up) }
        case .selectAnnotation:
            beginAnnotationSelectionOrDrag(at: point, controller: controller)
        case .highlight:
            // Text under the pointer gets a text highlight. Anywhere else, or
            // with Shift held, the drag draws an area highlight.
            if !event.modifierFlags.contains(.shift), highlightStartsOnText(at: point) {
                super.mouseDown(with: event)
                return
            }
            guard let page = page(for: point, nearest: false), let preview = preview(on: page) else { return }
            var style = AnnotationStyle.highlight
            style.color = controller.preferences.annotationStyle.color
            dragStartPage = page
            preview.begin(at: convert(point, to: page), mode: .highlight, style: style)
            liveStroke = preview
        case .textNote, .callout, .redact, .whiteout, .rectangle, .cloud, .line, .arrow, .freehand:
            guard let page = page(for: point, nearest: false), let preview = preview(on: page) else { return }
            dragStartPage = page
            preview.begin(at: convert(point, to: page), mode: controller.toolState.activeMode, style: controller.annotationStyle)
            liveStroke = preview
        case .pan:
            beginPan(at: point)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard documentController != nil else {
            super.mouseDragged(with: event)
            return
        }

        let point = convert(event.locationInWindow, from: nil)

        if panStartLocation != nil {
            updatePan(to: point)
            return
        }

        if let liveStroke, let page = dragStartPage {
            liveStroke.append(convert(point, to: page))
            return
        }
        if calloutEdit != nil {
            updateCalloutEdit(to: point)
            return
        }
        if let draggedAnnotation, let originalBounds = draggedAnnotationOriginalBounds, let page = dragStartPage, let dragStartPoint {
            let pagePoint = convert(point, to: page)
            let dx = pagePoint.x - dragStartPoint.x
            let dy = pagePoint.y - dragStartPoint.y
            let proposed = originalBounds.offsetBy(dx: dx, dy: dy)
            let bounds = draggedAnnotation.type == "FreeText"
                ? TextMarkup.placed(proposed, in: page.bounds(for: .cropBox), clearOf: dragLeader?.tip)
                : proposed
            guard bounds != (pendingBounds ?? draggedAnnotation.bounds) else { return }
            if let dragLeader, pendingBounds == nil, let draft = preview(on: page) {
                if draft.prepareMove(draggedAnnotation, leader: dragLeader) { movePreview = draft }
                else { draft.removeFromSuperview() }
            }
            pendingBounds = bounds
            if let movePreview, let dragLeader {
                movePreview.moveBox(to: bounds, tip: dragLeader.tip)
            } else {
                draggedAnnotation.bounds = bounds
                dragLeader?.move(to: bounds)
            }
            updateSelectionOverlay(moving: bounds)
            return
        }

        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        guard let controller = documentController else {
            super.mouseUp(with: event)
            return
        }

        if panStartLocation != nil {
            endPan()
            return
        }
        if calloutEdit != nil {
            finishCalloutEdit()
            return
        }

        if let stroke = liveStroke, let page = dragStartPage {
            stroke.append(convert(convert(event.locationInWindow, from: nil), to: page))
            if stroke.mode.isTextTool {
                stroke.removeFromSuperview()
                startTyping(page: page, start: stroke.start, end: stroke.end, callout: stroke.mode == .callout)
            } else if controller.fadeEnabled && !stroke.mode.isRemoval {
                stroke.fade(after: controller.preferences.fadeDuration)
            } else {
                if let annotation = stroke.annotation() {
                    if stroke.mode.isRemoval {
                        let clipped = annotation.bounds.intersection(page.bounds(for: .cropBox))
                        if !clipped.isEmpty {
                            annotation.bounds = clipped
                            controller.addAnnotation(annotation, to: page, actionName: stroke.mode.displayName)
                        }
                    } else {
                        controller.addAnnotation(annotation, to: page, actionName: draftActionName(for: stroke.mode))
                    }
                }
                stroke.removeFromSuperview()
            }
            dragStartPage = nil
            liveStroke = nil
            return
        }
        if draggedAnnotation != nil {
            if let draggedAnnotation, let originalBounds = draggedAnnotationOriginalBounds {
                if let movePreview, let pendingBounds, let dragLeader {
                    if pendingBounds != originalBounds {
                        draggedAnnotation.bounds = pendingBounds
                        dragLeader.move(to: pendingBounds)
                    } else {
                        controller.thumbnails?.invalidate(dragStartPage)
                    }
                    movePreview.removeFromSuperview()
                    self.movePreview = nil
                }
                controller.registerBoundsChange(
                    for: draggedAnnotation,
                    from: originalBounds,
                    to: draggedAnnotation.bounds
                )
            }
            pendingBounds = nil
            dragLeader = nil
            draggedAnnotation = nil
            draggedAnnotationOriginalBounds = nil
            dragStartPage = nil
            dragStartPoint = nil
            return
        }


        if controller.toolState.activeMode == .highlight {
            super.mouseUp(with: event)
            AnnotationToolController.highlightCurrentSelection(in: self, controller: controller)
            clearSelection()
            return
        }

        super.mouseUp(with: event)
        finishHighlightClick(event)
    }

    /// A release within a few points of the press on highlighted text selects the highlight.
    private func finishHighlightClick(_ up: NSEvent) {
        guard let pending = pendingHighlightClick else { return }
        pendingHighlightClick = nil
        let point = convert(up.locationInWindow, from: nil)
        guard hypot(point.x - pending.at.x, point.y - pending.at.y) < 4, pending.mark.page?.document === document else { return }
        clearSelection()
        documentController?.selectedAnnotation = pending.mark
    }

    private func handleZoomWheel(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command), let window, event.window === window,
              let controller = documentController, event.scrollingDeltaY != 0 else { return false }
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point), visibleRect.contains(point) else { return false }
        if event.momentumPhase.isEmpty {
            let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.007 : 0.16)
            let amount = max(-0.4, min(delta, 0.4))
            // Trackpads already send small steps at the display rate; only a wheel needs easing.
            if event.phase.isEmpty {
                zoomGlide.add(amount * ZoomGlide.wheelShare, at: point)
            } else {
                zoomGlide.stop()
                controller.acting(self) { controller.gestureScale(by: exp(amount), centeredAt: point) }
            }
        }
        return true
    }

    /// Shift turns the vertical wheel sideways. macOS does this itself only for plain line
    /// events; some mouse helpers send pixel events, which stay vertical. Trackpads scroll both ways.
    private func handleSidewaysWheel(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .shift, .control, .option]) == .shift,
              event.phase.isEmpty, event.momentumPhase.isEmpty,
              let window, event.window === window else { return false }
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point), visibleRect.contains(point) else { return false }
        // Already sideways when macOS made the turn.
        let delta = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.scrollingDeltaX
        if delta != 0 { scrollSideways(by: event.hasPreciseScrollingDeltas ? delta : delta * 10) }
        return true
    }

    /// A mouse helper can tag each plain wheel event with the whole wheel notches
    /// turned since the previous event: "MAWP" in the upper half of the user-data field and a
    /// signed count below it, positive toward the start of the document. Nil when untagged,
    /// as for trackpads or when no helper is running.
    static func wheelNotches(_ event: NSEvent) -> Int? {
        guard event.type == .scrollWheel, let value = event.cgEvent?.getIntegerValueField(.eventSourceUserData),
              value >> 32 == 0x4D41_5750 else { return nil }
        return Int(Int32(truncatingIfNeeded: value))
    }

    /// In Single Page and Two Pages view each wheel notch turns exactly one page. The mouse's
    /// fine wheel sends many events per notch, which PDFKit would otherwise turn into several
    /// pages. A page taller than the view scrolls normally until its edge; at the edge the
    /// next notch turns the page. Continuous view, trackpads and untagged events are untouched.
    func handleWheelPaging(_ event: NSEvent) -> Bool {
        guard displayMode == .singlePage || displayMode == .twoUp,
              let notches = Self.wheelNotches(event), let window, event.window === window,
              let controller = documentController else { return false }
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point), visibleRect.contains(point) else { return false }
        controller.acting(self) { turnPages(notches: notches, event: event, controller: controller) }
        return true
    }

    private func turnPages(notches: Int, event: NSEvent, controller: PDFDocumentController) {
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 10
        let towardStart = notches != 0 ? notches > 0 : delta > 0
        if notches != 0 && isScrolledToEdge(top: towardStart) {
            for _ in 0..<abs(notches) {
                if towardStart { controller.goToPreviousPage() } else { controller.goToNextPage() }
            }
            // PDFKit keeps the old scroll offset when it turns a page taller than the view.
            // Forward continues from the new page's top, back from the previous page's end.
            layoutDocumentView()
            if !isScrolledToEdge(top: !towardStart) { scrollToEdge(top: !towardStart) }
        } else if delta != 0 && !isScrolledToEdge(top: towardStart) {
            scrollWithinPage(by: delta)
            controller.refreshCurrentPageIndex()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if handleZoomWheel(event) || handleSidewaysWheel(event) || handleWheelPaging(event) { return }
        super.scrollWheel(with: event)
        withController { $0.refreshCurrentPageIndex() }
    }

    private func handleShortcut(_ event: NSEvent, controller: PDFDocumentController) -> Bool {
        let key = event.charactersIgnoringModifiers ?? ""
        let modifiers = ShortcutModifier.from(event.modifierFlags)
        // Continuous view keeps PDFKit's own sideways scrolling on these keys.
        if modifiers.isEmpty, displayMode == .singlePage || displayMode == .twoUp {
            switch event.specialKey {
            case .rightArrow?: controller.goToNextPage(); return true
            case .leftArrow?: controller.goToPreviousPage(); return true
            default: break
            }
        }
        if modifiers.isEmpty {
            if let mode = ToolMode.allCases.first(where: { $0.key == key.lowercased() }) {
                controller.setToolMode(mode)
                return true
            }
            switch key.lowercased() {
            case "f": if !event.isARepeat { controller.toggleFade() }; return true
            case "/": controller.requestFocus(.search); return true
            case "g": controller.requestFocus(.page); return true
            case "b": controller.showSidebar.toggle(); return true
            case "+", "=": controller.zoomIn(); return true
            case "-": controller.zoomOut(); return true
            default: break
            }
        }
        if key == "+" && modifiers.contains(.command) { controller.zoomIn(); return true }
        // Forward Delete (fn-Delete) removes the selected markup like Delete.
        if key == String(UnicodeScalar(NSDeleteFunctionKey)!), modifiers.isEmpty, controller.selectedAnnotation != nil {
            AnnotationToolController.deleteSelectedAnnotation(controller: controller)
            return true
        }
        guard let action = controller.preferences.shortcutManager.action(for: key, modifiers: modifiers) else {
            return false
        }

        switch action {
        case .nextPage:
            controller.goToNextPage()
        case .previousPage:
            controller.goToPreviousPage()
        case .zoomIn:
            controller.zoomIn(centeredAt: convert(event.locationInWindow, from: nil))
        case .zoomOut:
            controller.zoomOut(centeredAt: convert(event.locationInWindow, from: nil))
        case .fitPage:
            controller.fitPage()
        case .fitWidth:
            controller.fitWidth()
        case .actualSize:
            controller.actualSize()
        case .search:
            controller.requestFocus(.search)
        case .save:
            controller.save()
        case .saveAs:
            controller.saveAsWithPanel()
        case .open:
            return false
        case .deleteAnnotation:
            AnnotationToolController.deleteSelectedAnnotation(controller: controller)
        case .escapeToSelect:
            controller.escapeToSelect()
        }

        return true
    }

    private func beginPan(at point: NSPoint) {
        zoomGlide.stop()
        guard let clipView = pdfScrollView?.contentView else { return }
        panStartLocation = point
        panStartOrigin = clipView.bounds.origin
        NSCursor.closedHand.set()
    }

    private func updatePan(to point: NSPoint) {
        guard let clipView = pdfScrollView?.contentView,
              let panStartLocation,
              let panStartOrigin else { return }

        let dx = panStartLocation.x - point.x
        let dy = (panStartLocation.y - point.y) * (isFlipped == clipView.isFlipped ? 1 : -1)
        var proposed = clipView.bounds
        proposed.origin = NSPoint(x: panStartOrigin.x + dx, y: panStartOrigin.y + dy)
        clipView.scroll(to: clipView.constrainBoundsRect(proposed).origin)
        pdfScrollView?.reflectScrolledClipView(clipView)
    }

    private func endPan() {
        panStartLocation = nil
        panStartOrigin = nil
        if documentController?.toolState.activeMode == .pan { NSCursor.openHand.set() }
        else { NSCursor.arrow.set() }
    }

    // The topmost selectable markup under the point. PDFKit's annotation(at:)
    // accepts the whole bounding rectangle of a diagonal line and returns links
    // and popups that hide the markup beneath, so test each markup here. Thin
    // strokes get a few screen points of reach. With `bordersOnly`, an unfilled
    // rectangle or ellipse is picked up by its outline only.
    func markup(at point: CGPoint, on page: PDFPage, bordersOnly: Bool = false) -> PDFAnnotation? {
        let slop = 5 / max(0.01, scaleFactor)
        for mark in page.annotations.reversed() where mark.shouldDisplay && mark.isSelectableMarkup {
            let width = mark.border?.lineWidth ?? 1
            let reach = slop + width * 0.5
            guard mark.bounds.insetBy(dx: -slop, dy: -slop).contains(point) else { continue }
            if mark.type == "Line" {
                let a = mark.startPoint, b = mark.endPoint
                let x = point.x - mark.bounds.minX - a.x, y = point.y - mark.bounds.minY - a.y
                let dx = b.x - a.x, dy = b.y - a.y
                let t = min(1, max(0, (x*dx + y*dy) / max(0.0001, dx*dx + dy*dy)))
                if hypot(x - t*dx, y - t*dy) <= reach { return mark }
                continue
            }
            // Pen strokes are paths relative to the bounds origin.
            if bordersOnly, mark.type == "Ink", let paths = mark.paths, !paths.isEmpty {
                let local = CGPoint(x: point.x - mark.bounds.minX, y: point.y - mark.bounds.minY)
                let hit = paths.contains {
                    $0.cgPath.copy(strokingWithWidth: 2 * reach, lineCap: .round, lineJoin: .round, miterLimit: 10).contains(local)
                }
                if !hit { continue }
            }
            if bordersOnly && mark.isHollowShape {
                let border = width + reach + (mark.isCloud ? CloudPath.depth(mark.bounds) : 0)
                let inner = mark.bounds.insetBy(dx: border, dy: border)
                if !inner.isEmpty && inner.contains(point) { continue }
            }
            return mark
        }
        return nil
    }

    /// A highlight over selectable text at the point, which Select Text selects
    /// on a click and leaves to PDFKit on a drag.
    func textHighlight(at viewPoint: NSPoint) -> PDFAnnotation? {
        guard documentController?.canEdit == true, let page = page(for: viewPoint, nearest: false),
              let mark = markup(at: convert(viewPoint, to: page), on: page, bordersOnly: true),
              mark.isTextHighlight else { return nil }
        return mark
    }

    private func beginAnnotationSelectionOrDrag(at point: NSPoint, controller: PDFDocumentController, bordersOnly: Bool = false) {
        guard let page = page(for: point, nearest: false) else {
            controller.selectedAnnotation = nil
            return
        }

        let pagePoint = convert(point, to: page)
        guard let annotation = markup(at: pagePoint, on: page, bordersOnly: bordersOnly) else {
            controller.selectedAnnotation = nil
            return
        }

        guard controller.canEdit else {
            controller.selectedAnnotation = nil
            return
        }
        let mark = annotation.type == "Line" ? (TextMarkup.partner(annotation) ?? annotation) : annotation
        if controller.selectedAnnotation !== mark { controller.selectedAnnotation = mark }
        guard mark.removalColor == nil, mark.isMovableMarkup else { return }
        // Dragging a callout's leader moves the box and its tip together.
        if mark !== annotation {
            beginCalloutEdit(mark, page: page, drag: .whole, at: point)
            return
        }
        draggedAnnotation = mark
        dragLeader = TextMarkup.Leader(mark)
        draggedAnnotationOriginalBounds = mark.bounds
        dragStartPage = page
        dragStartPoint = pagePoint
    }

    // PDFKit's characterIndex(at:) reports a character even on pages with no
    // text layer, so test for selectable, non-blank text a few points around
    // the press instead.
    func highlightStartsOnText(at viewPoint: NSPoint) -> Bool {
        guard let page = page(for: viewPoint, nearest: false), page.numberOfCharacters > 0 else { return false }
        let p = convert(viewPoint, to: page), r = 4 / max(0.01, scaleFactor)
        let text = page.selection(for: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))?.string ?? ""
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func preview(on page: PDFPage) -> MarkPreview? {
        guard let canvas = documentView else { return nil }
        let frame = canvas.convert(convert(page.bounds(for: displayBox), from: page), from: self)
        let preview = MarkPreview(frame: frame)
        canvas.addSubview(preview, positioned: .above, relativeTo: nil)
        preview.configure(page: page, view: self)
        return preview
    }

    private func draftActionName(for mode: ToolMode) -> String {
        switch mode {
        case .rectangle:
            "Add Rectangle"
        case .cloud:
            "Add Cloud"
        case .line:
            "Add Line"
        case .arrow:
            "Add Arrow"
        case .freehand:
            "Add Pen Markup"
        case .highlight:
            "Add Area Highlight"
        default:
            "Add Annotation"
        }
    }
}

extension ShortcutModifier {
    static func from(_ flags: NSEvent.ModifierFlags) -> Set<ShortcutModifier> {
        var result: Set<ShortcutModifier> = []
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.shift) { result.insert(.shift) }
        return result
    }
}
