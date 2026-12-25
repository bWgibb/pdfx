import PDFKit
import SwiftUI

struct SidebarView: View {
    @ObservedObject var controller: PDFDocumentController

    var body: some View {
        VStack(spacing: 0) {
            Picker("Sidebar", selection: $controller.sidebarMode) {
                ForEach(SidebarMode.allCases) { mode in
                    Image(systemName: mode.symbol)
                        .accessibilityLabel(mode.rawValue)
                        .help(mode.rawValue)
                        .tag(mode)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .padding(8)

            Divider()

            switch controller.sidebarMode {
            case .thumbnails:
                ThumbnailSidebarView(controller: controller)
            case .outline:
                OutlineSidebarView(controller: controller)
            case .comments:
                CommentsSidebarView(controller: controller)
            case .results:
                SearchResultsView(controller: controller)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }
}

struct ThumbnailSidebarView: NSViewRepresentable {
    @ObservedObject var controller: PDFDocumentController

    func makeNSView(context: Context) -> ThumbnailScrollView {
        let scroll = ThumbnailScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = scroll.pages
        controller.thumbnails = scroll.pages
        return scroll
    }

    func updateNSView(_ scroll: ThumbnailScrollView, context: Context) {
        scroll.pages.update(controller)
    }
}

final class ThumbnailScrollView: NSScrollView {
    let pages = PageThumbnails()

    override func layout() {
        super.layout()
        pages.resize(to: contentSize.width)
    }
}

// A serial reader owns its own PDFKit objects. Only the rendered pixels
// cross actors. Edited and password-protected files use the live document.
actor PreviewReader {
    let url: URL
    private var pdf: PDFDocument?
    let date: Date?
    init(_ url: URL, date: Date?) {
        self.url = url
        self.date = date
    }

    func page(at index: Int) -> PDFPage? {
        guard !Task.isCancelled else { return nil }
        if pdf == nil {
            if let date {
                let file = URL(fileURLWithPath: url.path)
                guard (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate == date else { return nil }
            }
            pdf = PDFDocument(url: url)
        }
        return pdf?.page(at: index)
    }

    func render(_ index: Int, size: NSSize) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        return autoreleasepool {
            page(at: index)?.thumbnail(of: size, for: .cropBox)
                .cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
    }
}

// Row offsets depend only on page geometry and the live clip width.
// Rasterize just the visible pages, independently of divider motion.
//
// Previews are cached by a key that follows each PDFPage, not by position, so
// moving, deleting or inserting pages (and undoing that) reuses every preview
// already drawn. Only a rotated, duplicated or newly inserted page renders again.
final class PageThumbnails: NSView {
    weak var controller: PDFDocumentController?
    private weak var document: PDFDocument?
    private var pendingKey: Int?
    private(set) var reader: PreviewReader?
    private var pending: Task<Void, Never>?
    private let images = NSCache<NSNumber, NSImage>()
    // Previews in view, held outside the cache. NSCache drops entries to stay
    // under its cost limit and under memory pressure. Dropping one in view made
    // it render again and push out another, forever, when more previews fit on
    // screen than the limit allows (a narrow sidebar on a tall window).
    private var onScreen = [Int: NSImage]()
    private var ratios = [CGFloat]()
    private var keys = [Int]()
    private var nextKey = 0
    // Keys of pages removed from the document, for undo and moves.
    private let pageKeys = NSMapTable<PDFPage, NSNumber>.weakToStrongObjects()
    private(set) var frames = [NSRect]()
    private(set) var selected = -1
    /// Pages the context menu and drags act on. A plain click or page turn resets it to the current page.
    private(set) var chosen = IndexSet()
    private var anchor: Int?
    private(set) var dropGap: Int?
    private var dragged = IndexSet()
    private var ghost: NSView?
    private var ghostOffset = NSPoint.zero
    private let footer: CGFloat = 26
    #if APP_TESTS
    nonisolated(unsafe) static var renders = 0
    #endif
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func update(_ controller: PDFDocumentController) {
        self.controller = controller
        let count = controller.document?.pageCount ?? 0
        let changed = document !== controller.document || ratios.count != count
        let url = !controller.isDirty && controller.document?.isEncrypted == false ? controller.documentURL : nil
        if changed || reader?.url != url || reader?.date != controller.sourceDate {
            reader = url.map { PreviewReader($0, date: controller.sourceDate) }
        }
        guard changed || selected != controller.currentPageIndex else { return }
        if changed {
            cancelPending()
            images.removeAllObjects()
            onScreen.removeAll()
            images.totalCostLimit = 24 * 1024 * 1024
            document = controller.document
            selected = -1
            chosen = []
            anchor = nil
            // The Quartz document is fastest, but only matches until pages are rearranged.
            let pdf = controller.restructuredDocument === document ? nil : document?.documentRef
            ratios = (0..<(document?.pageCount ?? 0)).map { index in
                let page = pdf?.page(at: index + 1)
                let box = page?.getBoxRect(.cropBox) ?? document?.page(at: index)?.bounds(for: .cropBox) ?? .zero
                guard box.width > 0, box.height > 0 else { return 1 }
                let rotation = page.map { Int($0.rotationAngle) } ?? document?.page(at: index)?.rotation ?? 0
                return rotation % 180 == 0 ? box.height / box.width : box.width / box.height
            }
            keys = Array(0..<ratios.count)
            nextKey = ratios.count
            pageKeys.removeAllObjects()
            frames.removeAll()
            resize(to: enclosingScrollView?.contentSize.width ?? 0)
        }
        if selected != controller.currentPageIndex {
            selected = controller.currentPageIndex
            chosen = IndexSet(integer: selected)
            anchor = selected
            revealSelection()
        }
        needsDisplay = true
    }

    private func cancelPending() {
        pending?.cancel()
        pending = nil
        pendingKey = nil
    }

    private func key(_ index: Int) -> NSNumber? {
        keys.indices.contains(index) ? NSNumber(value: keys[index]) : nil
    }

    // Called for the actual mutation, including each undo/redo, before
    // SwiftUI can coalesce notifications for edits on different pages.
    func invalidate(_ page: PDFPage?) {
        guard let document else { return }
        reader = nil
        guard let page, page.document === document else {
            cancelPending()
            images.removeAllObjects()
            onScreen.removeAll()
            needsDisplay = true
            return
        }
        let index = document.index(for: page)
        guard let key = key(index) else { return }
        if pendingKey == key.intValue { cancelPending() }
        images.removeObject(forKey: key)
        onScreen[key.intValue] = nil
        if frames.indices.contains(index) {
            setNeedsDisplay(frames[index].insetBy(dx: -3, dy: -3))
        }
    }

    // MARK: Page operations

    private static func ratio(of page: PDFPage) -> CGFloat {
        let box = page.bounds(for: .cropBox)
        guard box.width > 0, box.height > 0 else { return 1 }
        return page.rotation % 180 == 0 ? box.height / box.width : box.width / box.height
    }

    /// `indices` ascending, where `pages` were before removal.
    func pagesRemoved(at indices: [Int], pages: [PDFPage]) {
        // The live document no longer matches the file on disk.
        reader = nil
        cancelPending()
        for (index, page) in zip(indices, pages) where keys.indices.contains(index) {
            pageKeys.setObject(NSNumber(value: keys[index]), forKey: page)
        }
        for index in indices.reversed() where keys.indices.contains(index) {
            keys.remove(at: index)
            ratios.remove(at: index)
        }
        relayout()
    }

    /// `indices` ascending, the final positions of `pages`.
    func pagesInserted(at indices: [Int], pages: [PDFPage]) {
        reader = nil
        cancelPending()
        for (index, page) in zip(indices, pages) where index <= keys.count {
            let key = pageKeys.object(forKey: page)?.intValue ?? newKey()
            keys.insert(key, at: index)
            ratios.insert(Self.ratio(of: page), at: index)
        }
        relayout()
    }

    func pagesRotated(at indices: [Int]) {
        reader = nil
        cancelPending()
        for index in indices where keys.indices.contains(index) {
            guard let page = document?.page(at: index) else { continue }
            images.removeObject(forKey: NSNumber(value: keys[index]))
            onScreen[keys[index]] = nil
            keys[index] = newKey()
            ratios[index] = Self.ratio(of: page)
        }
        relayout()
    }

    func choose(_ indices: IndexSet) {
        chosen = indices.filteredIndexSet { $0 < ratios.count }
        anchor = chosen.first
        selected = controller?.currentPageIndex ?? selected
        needsDisplay = true
    }

    private func newKey() -> Int {
        defer { nextKey += 1 }
        return nextKey
    }

    // Lay rows out again at the same width, keeping the scroll position.
    private func relayout() {
        let origin = enclosingScrollView?.contentView.bounds.origin
        layoutFrames(width: bounds.width)
        if let clip = enclosingScrollView?.contentView, let origin {
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
            enclosingScrollView?.reflectScrolledClipView(clip)
        }
        needsDisplay = true
    }

    private func layoutFrames(width: CGFloat) {
        var y: CGFloat = 9
        frames = ratios.map { ratio in
            let w = min(width - 24, 620 / ratio)
            let rect = NSRect(x: (width - w) / 2, y: y, width: w, height: w * ratio)
            y += rect.height + footer
            return rect
        }
        setFrameSize(NSSize(width: width, height: ceil(y)))
    }

    private func revealSelection() {
        guard frames.indices.contains(selected) else { return }
        var rect = frames[selected]
        rect.size.height += footer
        scrollToVisible(rect.insetBy(dx: 0, dy: -4))
    }

    func resize(to width: CGFloat) {
        guard width > 24, width != bounds.width || frames.count != ratios.count else { return }
        let old = visibleRect
        let keepSelected = frames.indices.contains(selected) && old.contains(frames[selected])
        let anchor = frames.firstIndex { $0.maxY + footer > old.midY }
        let offset = anchor.map { (old.midY - frames[$0].minY) / (frames[$0].height + footer) }
        layoutFrames(width: width)
        if let i = anchor, let offset, frames.indices.contains(i), old.minY > 0 {
            let center = frames[i].minY + offset * (frames[i].height + footer)
            scroll(NSPoint(x: 0, y: center - old.height / 2))
        }
        if anchor == nil || keepSelected { revealSelection() }
        needsDisplay = true
    }

    func cachedImage(_ index: Int) -> NSImage? {
        guard let key = key(index) else { return nil }
        return onScreen[key.intValue] ?? images.object(forKey: key)
    }

    private func requestImage(_ index: Int) {
        guard pending == nil, let key = key(index) else { return }
        let width = min(396, 620 / ratios[index])
        let size = NSSize(width: width, height: width * ratios[index])
        pendingKey = key.intValue
        #if APP_TESTS
        Self.renders += 1
        #endif
        pending = Task { [weak self, reader] in
            let pixels = await reader?.render(index, size: size)
            guard !Task.isCancelled, let self else { return }
            pending = nil
            pendingKey = nil
            let image = pixels.map { NSImage(cgImage: $0, size: size) }
                ?? document?.page(at: index)?.thumbnail(of: size, for: .cropBox)
                ?? NSImage(size: size)
            let cost = image.representations.reduce(0) { $0 + $1.pixelsWide * $1.pixelsHigh * 4 }
            images.setObject(image, forKey: key, cost: max(1, cost))
            onScreen[key.intValue] = image
            setNeedsDisplay(visibleRect)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let region = dirtyRect.intersection(visibleRect)
        if frames.indices.contains(selected), region.intersects(frames[selected]), cachedImage(selected) == nil {
            requestImage(selected)
        }
        for (i, rect) in frames.enumerated() {
            if rect.minY > region.maxY + 3 { break }
            guard rect.maxY + footer >= region.minY else { continue }
            NSColor.white.setFill()
            rect.fill()
            let image = cachedImage(i)
            if image == nil { requestImage(i) }
            // Pages being dragged stay faint in place until the drop.
            image?.draw(in: rect, from: .zero, operation: .sourceOver, fraction: dragged.contains(i) ? 0.35 : 1, respectFlipped: true, hints: nil)
            if chosen.contains(i) {
                NSColor.controlAccentColor.setStroke()
                let outline = NSBezierPath(rect: rect.insetBy(dx: -1.5, dy: -1.5))
                outline.lineWidth = 3
                outline.stroke()
            }
            let title = NSAttributedString(string: String(i + 1), attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: selected == i ? .bold : .regular),
                .foregroundColor: NSColor.labelColor
            ])
            title.draw(at: NSPoint(x: rect.midX - title.size().width / 2, y: rect.maxY + 5))
        }
        if let rect = dropIndicator(dropGap), rect.intersects(region) {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
        }
        holdVisiblePreviews()
    }

    // Keep exactly the previews in view; ones scrolled away go back to the cache's care.
    private func holdVisiblePreviews() {
        let rect = visibleRect
        var lo = 0, hi = frames.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if frames[mid].maxY + footer < rect.minY { lo = mid + 1 } else { hi = mid }
        }
        var held = [Int: NSImage]()
        var i = lo
        while i < frames.count, frames[i].minY <= rect.maxY {
            if let key = key(i), let image = onScreen[key.intValue] ?? images.object(forKey: key) { held[key.intValue] = image }
            i += 1
        }
        onScreen = held
    }

    #if APP_TESTS
    /// Empties the cache as memory pressure would.
    func purgeCache() { images.removeAllObjects() }
    #endif

    private func index(at event: NSEvent) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        return frames.firstIndex { $0.insetBy(dx: 0, dy: -4).union($0.offsetBy(dx: 0, dy: 19)).contains(point) }
    }

    // MARK: Selection and dragging

    // AppKit's tracking loop: the press owns the mouse until release, so a
    // drag needs no per-frame state outside this method, and Escape cancels.
    override func mouseDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.control) {
            if let menu = menu(for: event) { NSMenu.popUpContextMenu(menu, with: event, for: self) }
            return
        }
        guard let window, let i = index(at: event) else { return }
        if flags.contains(.command) {
            if chosen.contains(i) { chosen.remove(i) } else { chosen.insert(i) }
            anchor = i
            needsDisplay = true
            return
        }
        if flags.contains(.shift) {
            let from = anchor ?? selected
            chosen = from >= 0 ? IndexSet(integersIn: min(from, i)...max(from, i)) : IndexSet(integer: i)
            needsDisplay = true
            return
        }
        if !chosen.contains(i) {
            chosen = IndexSet(integer: i)
            anchor = i
            needsDisplay = true
        }
        let start = event.locationInWindow
        var last = event.locationInWindow
        var dragging = false
        defer {
            if dragging {
                NSEvent.stopPeriodicEvents()
                endDrag()
            }
        }
        tracking: while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .keyDown, .periodic]) {
            switch next.type {
            case .leftMouseDragged:
                last = next.locationInWindow
                if !dragging, hypot(last.x - start.x, last.y - start.y) > 4, canReorder {
                    dragging = true
                    beginDrag(from: i, at: start)
                    NSEvent.startPeriodicEvents(afterDelay: 0.1, withPeriod: 0.03)
                }
                if dragging { updateDrag(at: last) }
            case .periodic:
                if dragging, autoscroll(toward: last) { updateDrag(at: last) }
            case .keyDown where next.keyCode == 53:
                break tracking
            case .leftMouseUp:
                if dragging {
                    if let gap = dropGap { controller?.movePages(at: dragged, to: gap) }
                } else if index(at: next) == i {
                    chosen = IndexSet(integer: i)
                    anchor = i
                    needsDisplay = true
                    if controller?.currentPageIndex != i { controller?.noteJump() }
                    controller?.goToPage(index: i)
                    controller?.focusViewer()
                }
                break tracking
            default:
                break
            }
        }
    }

    private var canReorder: Bool {
        controller?.canEdit == true && ratios.count > 1 && chosen.count < ratios.count
    }

    private func beginDrag(from index: Int, at location: NSPoint) {
        dragged = chosen
        let rect = frames[index]
        let scale = min(1, 120 / max(1, rect.width))
        let size = NSSize(width: rect.width * scale, height: rect.height * scale)
        let view = DragGhost(frame: NSRect(origin: .zero, size: size), image: cachedImage(index), count: dragged.count)
        let point = convert(location, from: nil)
        ghostOffset = NSPoint(x: (point.x - rect.minX) * scale, y: (point.y - rect.minY) * scale)
        addSubview(view)
        ghost = view
        for i in dragged where frames.indices.contains(i) { setNeedsDisplay(frames[i]) }
    }

    private func updateDrag(at location: NSPoint) {
        let point = convert(location, from: nil)
        ghost?.setFrameOrigin(NSPoint(x: point.x - ghostOffset.x, y: point.y - ghostOffset.y))
        // Over the PDF or outside the list there is no drop target.
        let inside = point.x >= bounds.minX && point.x <= bounds.maxX && visibleRect.insetBy(dx: 0, dy: -footer).contains(NSPoint(x: visibleRect.midX, y: point.y))
        var gap = inside ? frames.firstIndex { $0.midY > point.y } ?? frames.count : nil
        if let g = gap {
            // A drop that leaves the order unchanged shows no line.
            let sources = Array(dragged)
            let first = g - sources.filter { $0 < g }.count
            if Array(first..<first + sources.count) == sources { gap = nil }
        }
        guard gap != dropGap else { return }
        for rect in [dropIndicator(dropGap), dropIndicator(gap)].compactMap({ $0 }) { setNeedsDisplay(rect.insetBy(dx: -2, dy: -2)) }
        dropGap = gap
    }

    private func dropIndicator(_ gap: Int?) -> NSRect? {
        guard let gap, !frames.isEmpty, gap <= frames.count else { return nil }
        let y = gap < frames.count ? frames[gap].minY - 5 : frames[frames.count - 1].maxY + footer - 5
        return NSRect(x: 8, y: y - 1.5, width: max(0, bounds.width - 16), height: 3)
    }

    /// Scrolls when the pointer rests near or beyond the list's top or bottom edge.
    private func autoscroll(toward location: NSPoint) -> Bool {
        guard let scroll = enclosingScrollView else { return false }
        let clip = scroll.contentView
        let p = clip.convert(location, from: nil)
        let b = clip.bounds
        guard p.x >= b.minX, p.x <= b.maxX else { return false }
        let edge: CGFloat = 32
        let overshoot = p.y < b.minY + edge ? p.y - (b.minY + edge) : p.y > b.maxY - edge ? p.y - (b.maxY - edge) : 0
        guard overshoot != 0 else { return false }
        var rect = b
        rect.origin.y += max(-40, min(40, overshoot * 0.5))
        clip.scroll(to: clip.constrainBoundsRect(rect).origin)
        scroll.reflectScrolledClipView(clip)
        return clip.bounds.origin != b.origin
    }

    private func endDrag() {
        ghost?.removeFromSuperview()
        ghost = nil
        if let rect = dropIndicator(dropGap) { setNeedsDisplay(rect.insetBy(dx: -2, dy: -2)) }
        for i in dragged where frames.indices.contains(i) { setNeedsDisplay(frames[i]) }
        dropGap = nil
        dragged = []
    }

    // MARK: Context menu

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let controller, let document = controller.document, let i = index(at: event) else { return nil }
        if !chosen.contains(i) {
            chosen = IndexSet(integer: i)
            anchor = i
            needsDisplay = true
        }
        let pages = chosen
        let noun = PDFDocumentController.pageNoun(pages.count)
        let editable = controller.canEdit
        let after = pages.last ?? i
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ symbol: String, enabled: Bool = editable, _ action: @escaping () -> Void) {
            let item = ActionMenuItem(title: title, action: action)
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.isEnabled = enabled
            menu.addItem(item)
        }
        add("Rotate Left", "rotate.left") { controller.rotatePages(at: pages, by: -90) }
        add("Rotate Right", "rotate.right") { controller.rotatePages(at: pages, by: 90) }
        menu.addItem(.separator())
        add("Duplicate \(noun)", "plus.square.on.square") { controller.duplicatePages(at: pages) }
        add("Insert Blank Page After", "doc.badge.plus") { controller.insertBlankPage(after: after) }
        add("Insert Pages from File…", "doc.on.doc") { controller.insertPagesWithPanel(after: after) }
        menu.addItem(.separator())
        add("Extract \(noun)…", "square.and.arrow.up", enabled: !document.isEncrypted) { controller.extractPagesWithPanel(pages) }
        menu.addItem(.separator())
        add("Delete \(noun)", "trash", enabled: editable && pages.count < document.pageCount) { controller.deletePages(at: pages) }
        menu.addItem(.separator())
        add("Select All Pages", "checkmark.circle", enabled: true) { [weak self] in
            guard let self else { return }
            chosen = IndexSet(integersIn: 0..<ratios.count)
            needsDisplay = true
        }
        return menu
    }
}

/// A menu item that runs a closure, so the context menu can capture the pages it acts on.
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, action handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func run() { handler() }
}

/// The small page image that follows the pointer while pages are dragged.
final class DragGhost: NSView {
    init(frame: NSRect, image: NSImage?, count: Int) {
        super.init(frame: frame)
        wantsLayer = true
        guard let layer else { return }
        layer.backgroundColor = NSColor.white.cgColor
        layer.contents = image
        layer.contentsGravity = .resize
        layer.opacity = 0.85
        layer.borderColor = NSColor.controlAccentColor.cgColor
        layer.borderWidth = 2
        layer.shadowOpacity = 0.3
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 0, height: -2)
        guard count > 1 else { return }
        let badge = CATextLayer()
        badge.string = "\(count)"
        badge.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        badge.fontSize = 11
        badge.alignmentMode = .center
        badge.foregroundColor = NSColor.white.cgColor
        badge.backgroundColor = NSColor.controlAccentColor.cgColor
        badge.cornerRadius = 9
        badge.contentsScale = 2
        badge.frame = CGRect(x: frame.width - 14, y: frame.height - 14, width: 22, height: 18)
        layer.masksToBounds = false
        layer.addSublayer(badge)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct OutlineSidebarView: View {
    @ObservedObject var controller: PDFDocumentController

    var body: some View {
        if let root = controller.document?.outlineRoot, root.numberOfChildren > 0 {
            List {
                ForEach(OutlineNode.children(of: root)) { node in
                    OutlineNodeView(node: node, controller: controller)
                }
            }
            .listStyle(.sidebar)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "list.bullet.indent")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("No outline")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct OutlineNode: Identifiable {
    var id: ObjectIdentifier { ObjectIdentifier(outline) }
    let outline: PDFOutline

    var label: String {
        outline.label ?? "Untitled"
    }

    static func children(of outline: PDFOutline) -> [OutlineNode] {
        (0..<outline.numberOfChildren).compactMap { index in
            outline.child(at: index).map(OutlineNode.init(outline:))
        }
    }
}

struct OutlineNodeView: View {
    let node: OutlineNode
    @ObservedObject var controller: PDFDocumentController

    var body: some View {
        if node.outline.numberOfChildren > 0 {
            DisclosureGroup {
                ForEach(OutlineNode.children(of: node.outline)) { child in
                    OutlineNodeView(node: child, controller: controller)
                }
            } label: {
                outlineButton
            }
        } else {
            outlineButton
        }
    }

    private var outlineButton: some View {
        Button {
            if let destination = node.outline.destination ?? (node.outline.action as? PDFActionGoTo)?.destination {
                controller.noteJump()
                controller.pdfView?.go(to: destination)
                controller.refreshCurrentPageIndex()
            }
        } label: {
            Text(node.label)
                .lineLimit(1)
        }
        .buttonStyle(.plain)
    }
}

/// A vertical divider that resizes the view to its left: the sidebar, or the left side of a split.
struct SidebarDivider: NSViewRepresentable {
    let width: CGFloat
    var limits: ClosedRange<CGFloat> = 174...420
    var reset: CGFloat = 206
    let resize: (CGFloat, Bool) -> Void

    func makeNSView(context: Context) -> SidebarHandle { SidebarHandle() }

    func updateNSView(_ handle: SidebarHandle, context: Context) {
        handle.width = width
        handle.limits = limits
        handle.reset = reset
        handle.resize = resize
    }
}

final class SidebarHandle: NSView {
    var width: CGFloat = 206
    var limits: ClosedRange<CGFloat> = 174...420
    var reset: CGFloat = 206
    var resize: ((CGFloat, Bool) -> Void)?
    private var start: (x: CGFloat, width: CGFloat)?
    private var monitor: Any?

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: floor(bounds.midX), y: 0, width: 1, height: bounds.height).fill()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        start = nil
        guard window != nil else { return }
        // Keep the drag as it crosses from the divider into PDFKit's scrolling surface.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            self?.trackDivider(event) == true ? nil : event
        }
    }

    private func trackDivider(_ event: NSEvent) -> Bool {
        guard let window, event.window === window else { return false }
        let x = event.locationInWindow.x
        if event.type == .leftMouseDown {
            start = nil
            // SwiftUI hosts can report a visibleRect as large as the whole window.
            // Only start a resize when the pointer actually hits this divider.
            guard bounds.contains(convert(event.locationInWindow, from: nil)),
                  window.contentView?.hitTest(event.locationInWindow) === self else { return false }
            if event.clickCount == 2 { resize?(reset, true) }
            else { start = (x, width) }
            return true
        }
        guard let start else { return false }
        let finished = event.type == .leftMouseUp
        let proposed = (start.width + x - start.x).rounded()
        resize?(min(limits.upperBound, max(limits.lowerBound, proposed)), finished)
        if finished { self.start = nil }
        return true
    }
}
