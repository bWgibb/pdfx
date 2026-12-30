import AppKit
import Combine
import CryptoKit
import Observation
import PDFCustomCore
import PDFKit

@MainActor
final class PDFDocumentController: NSObject, ObservableObject {
    enum Field { case page, search }
    @Published var focusRequest: Field?
    @Published var isOpening = false
    @Published var searching = false
    @Published var searchQuery: String?
    var openTask: Task<Void, Never>?
    var sourceDate: Date?
    var hasEditedText = false

    // FileChanges.swift
    var sourceDigest: SHA256.Digest?
    var changeCheck: Task<Void, Never>?
    /// The file date the user has already been told about.
    var noticedDate: Date?
    /// What the file holds on each page whose markups were touched.
    var savedMarks = [Int: [SavedMark]]()
    @Published var notice: FileNotice?
    /// The file on disk carries a digital signature, which saving over it would break.
    var isSigned = false

    // FormEntries.swift
    var formEntries: [FormEntry]?
    var formTask: Task<Void, Never>?
    var formStep: (field: PDFAnnotation, revision: UUID)?
    var formEdited = false

    // Recovery.swift
    var recoveryID = UUID()
    var recoveryStale = false
    var recoveryCost: TimeInterval = 0
    var recoveryTask: Task<Void, Never>?
    var recoveryWrite: Task<Void, Never>?

    // Session.swift
    /// Reopened from last time and not loaded yet.
    @Published var isDeferred = false
    @Published var loadFailure: String?

    // History.swift
    @Published var backSpots = [ReadingSpot]()
    @Published var forwardSpots = [ReadingSpot]()

    // DrawingCompare.swift
    @Published var comparison: Comparison?
    weak var thumbnails: PageThumbnails?
    /// Set once pages are moved, rotated, inserted or deleted. The document's Quartz
    /// copy keeps the file's original pages, so the sidebar must read PDFPage objects.
    weak var restructuredDocument: PDFDocument?
    enum FitMode { case width, page }
    private(set) var fitMode: FitMode? {
        get { fitModes[slot] }
        set { fitModes[slot] = newValue }
    }
    var canEdit: Bool { document?.isEncrypted == false && document?.allowsCommenting == true }

    func requestFocus(_ field: Field) { focusRequest = field }
    func focusViewer() {
        guard let pdfView else { return }
        pdfView.window?.makeFirstResponder(pdfView)
    }

    @Published var document: PDFDocument?
    @Published var documentURL: URL?
    @Published var errorMessage: String?
    @Published var isDirty = false {
        didSet {
            guard isDirty != oldValue else { return }
            if isDirty { noteUnsavedChange() } else { dropRecoveryCopy() }
        }
    }
    @Published var pendingRemovals: [PDFAnnotation] = []
    @Published var showSidebar = true
    @Published var sidebarMode: SidebarMode = .thumbnails
    @Published var searchText = "" {
        didSet {
            guard searchQuery != nil && oldValue != searchText else { return }
            if searchText.isEmpty { resetSearch() } else { clearResults() }
        }
    }
    @Published var searchResults: [SearchHit] = []
    @Published var selectedSearchIndex: Int?
    /// Pages read so far while searching scans, and how many there are.
    @Published var scanProgress: (done: Int, total: Int)?
    var scanTask: Task<Void, Never>?
    var findingText = false
    /// Matches not yet in `searchResults`, and the task that adds them.
    var foundText = [SearchHit]()
    var foundTask: Task<Void, Never>?
    let scanText = NSMapTable<PDFPage, ScanPageText>.weakToStrongObjects()
    var sidebarBeforeSearch: SidebarMode?
    var fadeEnabled: Bool { selection.fadeEnabled }

    func toggleFade() {
        guard !toolState.activeMode.isRemoval else { return }
        pdfView?.cancelGesture()
        selection.fadeEnabled.toggle()
        if !fadeEnabled && !canEdit && toolState.activeMode.isAnnotationCreationMode { escapeToSelect() }
    }

    // Only views reading the active tool should update on a shortcut.
    // Publishing through the whole controller invalidates the PDF and sidebar.
    @Observable fileprivate final class ToolSelection {
        var state = ToolModeState()
        var fadeEnabled = false
    }
    private let selection = ToolSelection()
    var toolState: ToolModeState {
        get { selection.state }
        set { if selection.state != newValue { selection.state = newValue } }
    }
    @Published var selectedAnnotation: PDFAnnotation? {
        // Every edit of an existing markup starts by selecting it.
        willSet { noteSavedMarks(on: newValue?.page) }
    }
    @Published var annotationStyle = AnnotationStyle()
    /// The active viewer scrolls through pages instead of turning them.
    @Published private(set) var isContinuous = false
    @Published var currentPageIndex = 0 {
        didSet { if currentPageIndex != oldValue { owner?.noteSession() } }
    }

    weak var owner: AppModel?
    let documentUndo = UndoManager()

    // A tab normally has one viewer, slot 0. When its PDF is shown on both sides of a split,
    // a second viewer takes slot 1. Both show the same PDFDocument, so markups, undo and
    // saving are shared; page, zoom and scroll position belong to each viewer.
    private final class ViewRef {
        weak var view: CustomPDFView?
        init(_ view: CustomPDFView) { self.view = view }
    }
    // SwiftUI can build a viewer more than once and discard either copy, so each slot keeps
    // every viewer registered for it and uses the one in a window.
    private var viewRefs = [Int: [ViewRef]]()
    /// The viewer the toolbar, sidebar, menus and keyboard act on.
    private(set) var focusedSlot = 0
    /// Set while one viewer's own events (wheel, pinch, resize) act through this controller.
    private weak var actingView: CustomPDFView?
    private var slot: Int { actingView?.paneSlot ?? focusedSlot }
    var pdfView: CustomPDFView? { actingView ?? view(slot: focusedSlot) }
    func view(slot: Int) -> CustomPDFView? {
        guard let refs = viewRefs[slot] else { return nil }
        var fallback: CustomPDFView?
        for ref in refs.reversed() {
            guard let view = ref.view else { continue }
            if view.window != nil { return view }
            if fallback == nil { fallback = view }
        }
        return fallback
    }
    var liveViews: [CustomPDFView] { viewRefs.keys.sorted().compactMap { view(slot: $0) } }
    private func isRegistered(_ view: CustomPDFView) -> Bool {
        viewRefs[view.paneSlot]?.contains { $0.view === view } == true
    }

    typealias Viewport = (page: Int, scale: CGFloat, origin: CGPoint?, continuous: Bool)
    private var viewports = [Int: Viewport]()
    private var viewport: Viewport? {
        get { viewports[slot] }
        set { viewports[slot] = newValue }
    }
    private var fitModes = [Int: FitMode]()
    private var pageIndexes = [Int: Int]()

    /// Where a viewer is, or will be once its tab is shown.
    func savedView(slot: Int) -> SavedSession.View {
        let fit: SavedSession.View.Fit? = switch fitModes[slot] ?? nil {
        case .page: .page
        case .width: .width
        case nil: nil
        }
        // A saved position is waiting to be restored, so the viewer isn't there yet.
        if viewports[slot] == nil, let view = view(slot: slot), let document, let page = view.currentPage, page.document === document {
            return .init(page: document.index(for: page), scale: view.scaleFactor, origin: view.pdfScrollView?.contentView.bounds.origin,
                         continuous: view.displayMode == .singlePageContinuous, fit: fit)
        }
        guard let saved = viewports[slot] else { return .init(page: pageIndexes[slot] ?? 0, fit: .page) }
        return .init(page: saved.page, scale: saved.scale, origin: saved.origin, continuous: saved.continuous, fit: fit)
    }

    func setSavedView(_ saved: SavedSession.View, slot: Int) {
        viewports[slot] = (max(0, saved.page), saved.scale, saved.origin, saved.continuous)
        fitModes[slot] = switch saved.fit {
        case .page: .page
        case .width: .width
        case nil: nil
        }
        pageIndexes[slot] = max(0, saved.page)
    }

    /// Opens at `page` with the default zoom.
    private func startAt(_ page: Int) {
        guard viewports[0] == nil, page > 0 else { return }
        setSavedView(.init(page: page, fit: preferences.defaultZoomMode == .fitPage ? .page : preferences.defaultZoomMode == .fitWidth ? .width : nil), slot: 0)
    }

    /// A new version of the file can have fewer pages.
    func keepViewports(within count: Int) {
        for (slot, saved) in viewports where saved.page >= count { viewports[slot]?.page = count - 1 }
    }

    /// A viewer left the window: stop using it. It registers again if it returns.
    func unregister(_ view: CustomPDFView) {
        viewRefs[view.paneSlot]?.removeAll { $0.view == nil || $0.view === view }
        if viewRefs[view.paneSlot]?.isEmpty == true { viewRefs[view.paneSlot] = nil }
    }

    func register(_ view: CustomPDFView) {
        var refs = viewRefs[view.paneSlot] ?? []
        if refs.last?.view === view { return }
        refs.removeAll { $0.view == nil || $0.view === view }
        refs.append(ViewRef(view))
        viewRefs[view.paneSlot] = refs
    }

    /// Runs `body` with `view` standing in for the focused viewer, so a wheel turn or resize
    /// in the other side of a split moves that side only.
    func acting<T>(_ view: CustomPDFView, _ body: () -> T) -> T {
        guard view.documentController === self, isRegistered(view) else { return body() }
        let saved = actingView
        actingView = view
        defer { actingView = saved }
        return body()
    }

    /// A click or keyboard focus moved to `view`.
    func paneDidBecomeActive(_ view: CustomPDFView) {
        guard actingView == nil, isRegistered(view) else { return }
        if view.paneSlot != focusedSlot {
            pdfView?.finishTyping()
            pdfView?.cancelGesture()
            focusedSlot = view.paneSlot
            refreshCurrentPageIndex()
        }
        owner?.paneBecameActive(self)
    }

    /// Whether `view` is the viewer that should hold keyboard focus.
    func isActivePane(_ view: CustomPDFView) -> Bool {
        view.paneSlot == focusedSlot && (owner?.controller ?? self) === self
    }

    /// Starts a second viewer of this PDF at the first one's page and zoom.
    func prepareSecondCopy() {
        viewports[1] = viewports[0]
        fitModes[1] = fitModes[0]
        pageIndexes[1] = pageIndexes[0]
    }

    /// Ends the second viewer. Keeping slot 1 moves its page and zoom to the remaining viewer.
    func closeSecondCopy(keeping kept: Int) {
        if kept == 1 {
            viewports[0] = viewports[1]
            fitModes[0] = fitModes[1]
            pageIndexes[0] = pageIndexes[1]
        }
        viewports[1] = nil
        fitModes[1] = nil
        pageIndexes[1] = nil
        viewRefs[1] = nil
        focusedSlot = 0
        let page = pageIndexes[0] ?? 0
        if page != currentPageIndex { currentPageIndex = page }
    }

    /// The other viewer's page before a page edit, which PDFKit would otherwise leave at the
    /// same position: deleting page 1 would move it from page 5 to what was page 6.
    private var otherPanePages = [(view: CustomPDFView, page: PDFPage?, index: Int)]()

    func notePagesInOtherPanes() {
        otherPanePages = liveViews.filter { $0 !== pdfView }.map { view in
            (view, view.currentPage, view.currentPage.flatMap { document?.index(for: $0) } ?? 0)
        }
    }

    func restorePagesInOtherPanes() {
        let saved = otherPanePages
        otherPanePages = []
        guard let document, document.pageCount > 0 else { return }
        for (view, page, index) in saved where view.window != nil {
            acting(view) {
                if let page, page.document === document, document.index(for: page) < document.pageCount {
                    if view.currentPage !== page { go(to: page) }
                } else {
                    goToPage(index: min(max(0, index), document.pageCount - 1))
                }
                view.layoutDocumentView()
                if fitMode != nil { view.scheduleRefit() }
                refreshCurrentPageIndex()
            }
        }
    }

    /// Redraws markups in the other viewer of this PDF after an edit in one of them.
    private func refreshOtherPanes() {
        guard liveViews.count > 1 else { return }
        let source = pdfView
        DispatchQueue.main.async { [weak self, weak source] in
            guard let self else { return }
            for view in liveViews where view !== source {
                for page in view.visiblePages { view.annotationsChanged(on: page) }
                view.scheduleResolutionUpdate()
            }
        }
    }

    func pauseViewer() {
        for view in liveViews { acting(view) { pause(view) } }
    }

    private func pause(_ view: CustomPDFView) {
        view.pageTurn.clear()
        view.finishTyping()
        view.cancelGesture()
        view.clearFadeStrokes()
        view.cancelInitialPositioning()
        if toolState.isTemporaryPanActive { handleSpacebarUp() }
        refreshCurrentPageIndex()
        viewport = (slot == focusedSlot ? currentPageIndex : pageIndexes[slot] ?? 0, view.scaleFactor, view.pdfScrollView?.contentView.bounds.origin,
                    view.displayMode == .singlePageContinuous)
    }
    var preferences: ViewerPreferences

    init(preferences: ViewerPreferences) {
        self.preferences = preferences
        self.showSidebar = preferences.showSidebarOnOpen
        self.annotationStyle = preferences.annotationStyle
    }

    func reattachViewers() {
        for view in liveViews { attach(pdfView: view) }
    }

    func attach(pdfView: CustomPDFView) {
        register(pdfView)
        acting(pdfView) { configure(pdfView) }
    }

    private func configure(_ pdfView: CustomPDFView) {
        documentUndo.levelsOfUndo = 80
        documentUndo.groupsByEvent = false
        pdfView.displayMode = viewport?.continuous == true ? .singlePageContinuous : .singlePage
        pdfView.displayDirection = .vertical
        pdfView.displaysPageBreaks = true
        pdfView.autoScales = false
        pdfView.pageTurn.clear()
        pdfView.document = document
        DispatchQueue.main.async { [weak self, weak pdfView, weak document] in
            guard let self, let pdfView, view(slot: pdfView.paneSlot) === pdfView, document === self.document,
                  owner?.isShowing(self) != false else { return }
            acting(pdfView) { settle(pdfView, document: document) }
        }
    }

    private func settle(_ pdfView: CustomPDFView, document: PDFDocument?) {
            pdfView.window?.contentView?.layoutSubtreeIfNeeded()
            if let saved = viewport, let page = document?.page(at: saved.page) {
                viewport = nil
                pdfView.jump(to: page)
                switch fitMode {
                case .width: fitWidth()
                case .page: fitPage()
                case nil: pdfView.scaleFactor = saved.scale
                }
                pdfView.layoutDocumentView()
                if fitMode != .page { pdfView.positionFirstPage(restoring: saved.origin) }
                refreshCurrentPageIndex()
                if isActivePane(pdfView) { focusViewer() }
                return
            }
            switch preferences.defaultZoomMode {
            case .fitWidth: fitWidth()
            case .fitPage: fitPage()
            case .actualSize: actualSize()
            }
            pdfView.layoutDocumentView()
            pdfView.goToFirstPage(nil)
            pdfView.positionFirstPage()
            refreshCurrentPageIndex()
            if isActivePane(pdfView) { focusViewer() }
    }

    func setContinuous(_ enabled: Bool) {
        guard let view = pdfView, let page = view.currentPage else { return }
        view.cancelInitialPositioning()
        view.pageTurn.clear()
        view.clearFadeStrokes()
        view.displayMode = enabled ? .singlePageContinuous : .singlePage
        noteDisplayMode()
        view.jump(to: page)
        switch fitMode {
        case .width: fitWidth()
        case .page: fitPage()
        case nil: break
        }
        focusViewer()
    }

    func fitPage() {
        guard let view = pdfView, let page = view.currentPage ?? document?.page(at: 0),
              let scroll = view.pdfScrollView else { return }
        // Record the mode before the size checks: a view without its final size yet
        // refits when it gets one (setFrameSize → scheduleRefit).
        fitMode = .page
        let box = page.bounds(for: view.displayBox)
        let rotated = page.rotation % 180 != 0
        let width = rotated ? box.height : box.width
        let height = rotated ? box.width : box.height
        let viewport = scroll.contentSize
        guard width > 0, height > 0, viewport.width > 24, viewport.height > 24 else { return }
        view.cancelInitialPositioning()
        view.autoScales = false
        let scale: CGFloat
        if view.displayMode == .singlePage {
            view.layoutDocumentView()
            guard let fit = singlePageFitScale else { return }
            scale = fit
        } else {
            // Continuous mode fits the current sheet within the scrolling document.
            scale = min((viewport.width - 16) / width, (viewport.height - 16) / height)
        }
        view.scaleFactor = min(view.maxScaleFactor, max(view.minScaleFactor, scale))
        view.layoutDocumentView()
        // In continuous mode PDFKit can keep a partially scrolled page after zooming.
        let clip = scroll.contentView
        let rect = clip.convert(view.convert(box, from: page), from: view)
        var target = clip.bounds
        target.origin = NSPoint(x: rect.midX - target.width / 2, y: rect.midY - target.height / 2)
        clip.scroll(to: clip.constrainBoundsRect(target).origin)
        scroll.reflectScrolledClipView(clip)
        refreshCurrentPageIndex()
    }

    /// The scale that shows the whole current page in Single Page view. Nil in Continuous view,
    /// where zooming out further shows more pages rather than a gap.
    var singlePageFitScale: CGFloat? {
        guard let view = pdfView, view.displayMode == .singlePage,
              min(view.bounds.width, view.bounds.height) > 24 else { return nil }
        // PDFKit scales the page border too. Its fit scale includes that border
        // and uses the full viewport even when the previous zoom had scrollers.
        let fit = view.scaleFactorForSizeToFit
        guard fit.isFinite, fit > 0 else { return nil }
        return fit * (1 - 1 / min(view.bounds.width, view.bounds.height))
    }

    func setToolMode(_ mode: ToolMode) {
        guard document != nil else { return }
        pdfView?.finishTyping()
        if mode.isAnnotationCreationMode && (!fadeEnabled || mode.isRemoval) && !canEdit {
            errorMessage = "This PDF is protected and can only be viewed."
            return
        }
        pdfView?.cancelGesture()
        let selecting: Set<ToolMode> = [.selectText, .selectAnnotation]
        let keepSelection = selecting.contains(mode) && selecting.contains(toolState.activeMode)
        toolState.handle(.selectMode(mode))
        if mode == .highlight, pdfView?.currentSelection?.string?.isEmpty == false, let pdfView {
            AnnotationToolController.highlightCurrentSelection(in: pdfView, controller: self)
            pdfView.clearSelection()
        }
        // V and M share the selection; any other tool clears it.
        if !keepSelection, selectedAnnotation != nil { selectedAnnotation = nil }
        pdfView?.scheduleSelectionOverlay()
        if mode.isAnnotationCreationMode, annotationStyle != preferences.annotationStyle {
            annotationStyle = preferences.annotationStyle
        }
        rememberTool()
    }

    func rememberTool() {
        guard preferences.restoreLastTool else { return }
        UserDefaults.standard.set(toolState.priorMode.rawValue, forKey: "lastTool")
    }

    func handleSpacebarDown() {
        toolState.handle(.spacebarDown)
    }

    func handleSpacebarUp() {
        toolState.handle(.spacebarUp)
    }

    func escapeToSelect() {
        pdfView?.cancelGesture()
        toolState.handle(.escape)
        rememberTool()
        if selectedAnnotation != nil { selectedAnnotation = nil }
    }

    func goToNextPage() {
        pdfView?.cancelInitialPositioning()
        pdfView?.goToNextPage(nil)
        refreshCurrentPageIndex()
    }

    func goToPreviousPage() {
        pdfView?.cancelInitialPositioning()
        pdfView?.goToPreviousPage(nil)
        refreshCurrentPageIndex()
    }

    func go(to page: PDFPage) {
        pdfView?.cancelInitialPositioning()
        pdfView?.jump(to: page)
        refreshCurrentPageIndex()
    }

    func goToPage(index: Int) {
        guard index >= 0, index < (document?.pageCount ?? 0), let page = document?.page(at: index) else { return }
        go(to: page)
    }

    func zoomIn(centeredAt point: NSPoint? = nil) {
        scale(by: 1.2, centeredAt: point)
    }

    func zoomOut(centeredAt point: NSPoint? = nil) {
        scale(by: 1 / 1.2, centeredAt: point)
    }

    func actualSize() {
        fitMode = nil
        pdfView?.autoScales = false
        pdfView?.scaleFactor = 1
    }

    func fitWidth() {
        fitMode = .width
        guard let pdfView, let page = pdfView.currentPage ?? document?.page(at: 0) else { return }
        pdfView.autoScales = false
        let pageBounds = page.bounds(for: pdfView.displayBox)
        let width = page.rotation % 180 == 0 ? pageBounds.width : pageBounds.height
        guard width > 0 else { return }
        let visibleWidth = pdfView.bounds.width
        let insetAllowance: CGFloat = 36
        let scale = min(pdfView.maxScaleFactor, max(pdfView.minScaleFactor, (visibleWidth - insetAllowance) / width))
        if visibleWidth > insetAllowance && abs(pdfView.scaleFactor - scale) > 0.0001 {
            pdfView.scaleFactor = scale
        }
    }

    func leaveFitMode() {
        pdfView?.autoScales = false
        fitMode = nil
    }

    func scale(by multiplier: CGFloat, centeredAt point: NSPoint? = nil) {
        guard let pdfView else { return }
        leaveFitMode()
        setScale(pdfView.scaleFactor * multiplier, holding: point.flatMap { ZoomAnchor($0, in: pdfView) })
    }

    /// Zoom from a trackpad gesture. Zooming out stops at Fit Page; the zoom-out command and
    /// button still go smaller.
    func gestureScale(by multiplier: CGFloat, centeredAt point: NSPoint) {
        if multiplier < 1, let pdfView, let fit = singlePageFitScale, pdfView.scaleFactor * multiplier <= fit {
            if fitMode != .page && pdfView.scaleFactor > fit { fitPage() }
            return
        }
        scale(by: multiplier, centeredAt: point)
    }

    /// Setting PDFView's scale redraws every visible tile. Without `redraw` only the scroll
    /// view's magnification changes, which PDFView also reports as its scale, and the tiles
    /// already drawn are stretched.
    func setScale(_ scale: CGFloat, holding anchor: ZoomAnchor?, redraw: Bool = true) {
        guard let pdfView else { return }
        let newScale = min(max(scale, pdfView.minScaleFactor), pdfView.maxScaleFactor)
        guard newScale != pdfView.scaleFactor else { return }
        if !redraw, let scroll = pdfView.pdfScrollView {
            scroll.magnification = newScale
        } else {
            pdfView.scaleFactor = newScale
        }
        guard let anchor, let clipView = pdfView.pdfScrollView?.contentView else { return }
        let newViewPoint = pdfView.convert(anchor.pagePoint, from: anchor.page)
        var origin = clipView.bounds.origin
        let before = clipView.convert(anchor.viewPoint, from: pdfView)
        let after = clipView.convert(newViewPoint, from: pdfView)
        origin.x += after.x - before.x
        origin.y += after.y - before.y
        clipView.scroll(to: clipView.constrainBoundsRect(NSRect(origin: origin, size: clipView.bounds.size)).origin)
        pdfView.pdfScrollView?.reflectScrolledClipView(clipView)
    }

    // MARK: Search navigation

    func nextSearchResult() {
        guard !searchResults.isEmpty else { return }
        selectedSearchIndex = ((selectedSearchIndex ?? -1) + 1) % searchResults.count
        goToSelectedSearchResult()
    }

    func previousSearchResult() {
        guard !searchResults.isEmpty else { return }
        selectedSearchIndex = ((selectedSearchIndex ?? 0) - 1 + searchResults.count) % searchResults.count
        goToSelectedSearchResult()
    }

    func goToSelectedSearchResult() {
        pdfView?.cancelInitialPositioning()
        guard let selectedSearchIndex, searchResults.indices.contains(selectedSearchIndex) else { return }
        let hit = searchResults[selectedSearchIndex]
        if let selection = hit.selection {
            pdfView?.setCurrentSelection(selection, animate: true)
            pdfView?.go(to: selection)
        } else if hit.page.document === document {
            pdfView?.clearSelection()
            go(to: hit.page)
            if fitMode != .page, let rect = hit.rects.first { pdfView?.go(to: rect.insetBy(dx: -40, dy: -40), on: hit.page) }
        }
        refreshCurrentPageIndex()
        for view in liveViews { view.updateSearchOverlay() }
    }

    private func noteDisplayMode() {
        guard slot == focusedSlot, let mode = pdfView?.displayMode else { return }
        let continuous = mode == .singlePageContinuous || mode == .twoUpContinuous
        if continuous != isContinuous { isContinuous = continuous }
    }

    func refreshCurrentPageIndex() {
        noteDisplayMode()
        guard let document, let page = pdfView?.currentPage else {
            if slot == focusedSlot { currentPageIndex = 0 }
            return
        }
        guard page.document === document else { return }
        let index = document.index(for: page)
        let previous = slot == focusedSlot ? currentPageIndex : pageIndexes[slot]
        if index < document.pageCount, index != previous {
            if pdfView?.displayMode == .singlePage { pdfView?.clearFadeStrokes() }
            if let view = pdfView { view.pageTurn.show(view, page: page, index: index, controller: self) }
            pageIndexes[slot] = index
            if slot == focusedSlot { currentPageIndex = index }
            if fitMode == .page, pdfView?.displayMode == .singlePage {
                pdfView?.scheduleRefit()
            }
        }
    }

    private(set) var revision = UUID()
    private(set) var savedRevision: UUID?

    /// Bumped by every recorded markup edit, undo and redo, so the Comments list rebuilds.
    @Published private(set) var commentsVersion = 0
    private var commentCache: (version: Int, document: ObjectIdentifier, items: [CommentItem])?

    func commentItems() -> [CommentItem] {
        guard let document else { return [] }
        if let cache = commentCache, cache.version == commentsVersion, cache.document == ObjectIdentifier(document) {
            return cache.items
        }
        let items = CommentIndex.items(in: document)
        commentCache = (commentsVersion, ObjectIdentifier(document), items)
        return items
    }

    func markSaved() {
        refreshSavedMarks(everyPage: savedRevision == nil && isDirty)
        savedRevision = revision
        isDirty = false
    }

    /// Marks recovered edits as unsaved, with nothing to undo.
    func markUnsaved() {
        savedRevision = nil
        isDirty = true
    }

    /// Forgets the open document's edits, before another takes its place.
    func discardEdits() {
        document?.delegate = nil
        documentUndo.removeAllActions()
        pendingRemovals = []
        hasEditedText = false
        selectedAnnotation = nil
        restructuredDocument = nil
        forgetForm()
        markSaved()
        savedMarks = [:]
    }

    /// Starts showing a document that was just opened.
    func begin(_ pdf: PDFDocument, at page: Int? = nil) {
        pdfView?.cancelGesture()
        pdfView?.clearFadeStrokes()
        resetSearch()
        discardEdits()
        notice = nil
        backSpots = []
        forwardSpots = []
        searchText = ""
        currentPageIndex = 0
        if !isDeferred { showSidebar = preferences.showSidebarOnOpen }
        annotationStyle = preferences.annotationStyle
        let lastTool = UserDefaults.standard.string(forKey: "lastTool").flatMap(ToolMode.init(rawValue:))
        let restore = preferences.restoreLastTool && !pdf.isEncrypted && pdf.allowsCommenting
        toolState = ToolModeState(activeMode: restore ? lastTool ?? .selectText : .selectText)
        if let page { startAt(page) }
        isDeferred = false
        document = pdf
        pdf.delegate = self
        isSigned = SignedPDF.isSigned(pdf, at: documentURL)
        reattachViewers()
    }

    // Group each operation explicitly. AppKit can otherwise coalesce several actions
    // (including a save between edits) into one run-loop undo group.
    func recordEdit(_ name: String, on page: PDFPage?, undo: @escaping @MainActor (PDFDocumentController) -> Void) {
        thumbnails?.invalidate(page)
        recordChange(name, undo: undo)
    }

    /// Records one undo step without touching thumbnails. Page operations
    /// update the sidebar themselves, keeping every unchanged preview.
    func recordChange(_ name: String, undo: @escaping @MainActor (PDFDocumentController) -> Void) {
        for view in liveViews { view.pageTurn.clear() }
        commentsVersion &+= 1
        refreshOtherPanes()
        pdfView?.scheduleResolutionUpdate()
        guard let manager = activeUndoManager else { revision = UUID(); isDirty = true; return }
        let newGroup = !manager.isUndoing && !manager.isRedoing
        if newGroup {
            manager.beginUndoGrouping()
            moveToRevision(UUID())
        }
        manager.registerUndo(withTarget: self, handler: undo)
        manager.setActionName(name)
        if newGroup { manager.endUndoGrouping() }
        if isDirty { noteUnsavedChange() }
    }

    private func moveToRevision(_ value: UUID) {
        let previous = revision
        activeUndoManager?.registerUndo(withTarget: self) { $0.moveToRevision(previous) }
        revision = value
        let dirty = revision != savedRevision
        if dirty != isDirty { isDirty = dirty }
    }

    // Keep only the most recently edited pair. Undo or deletion can detach
    // either end, so validate both identities before reusing it.
    private weak var lastBox: PDFAnnotation?
    private weak var lastArrow: PDFAnnotation?

    private func leader(for box: PDFAnnotation) -> TextMarkup.Leader? {
        if box === lastBox, let arrow = lastArrow, let page = box.page, arrow.page === page {
            return TextMarkup.Leader(arrow: arrow)
        }
        let leader = TextMarkup.Leader(box)
        lastBox = box
        lastArrow = leader?.arrow
        return leader
    }

    func updateNote(_ annotation: PDFAnnotation, text: String) {
        guard let page = annotation.page, page.document === document,
              annotation.contents != text, let font = annotation.font else { return }
        let bounds = TextMarkup.fitted(annotation.bounds, text: text, font: font, on: page, tip: leader(for: annotation)?.tip)
        replaceNote(annotation, text: text, font: font, bounds: bounds)
    }

    func setNoteFont(_ annotation: PDFAnnotation, font: NSFont, width: CGFloat? = nil) {
        guard let page = annotation.page, page.document === document else { return }
        var rect = annotation.bounds
        if let width { rect.size.width = width }
        let text = annotation.contents ?? ""
        let bounds = TextMarkup.fitted(rect, text: text, font: font, on: page, tip: leader(for: annotation)?.tip)
        replaceNote(annotation, text: text, font: font, bounds: bounds)
    }

    private func replaceNote(_ annotation: PDFAnnotation, text: String, font: NSFont, bounds: CGRect) {
        let oldText = annotation.contents ?? "", oldFont = annotation.font ?? .systemFont(ofSize: 16)
        let oldRect = annotation.bounds
        guard oldText != text || oldFont != font || oldRect != bounds else { return }
        noteSavedMarks(on: annotation.page)
        hasEditedText = true
        if oldFont != font { annotation.font = font }
        if oldText != text { annotation.contents = text }
        if oldRect != bounds {
            annotation.bounds = bounds
            leader(for: annotation)?.move(to: bounds)
        }
        recordEdit("Edit Text", on: annotation.page) { $0.replaceNote(annotation, text: oldText, font: oldFont, bounds: oldRect) }
        objectWillChange.send()
    }

    func setCallout(_ box: PDFAnnotation, arrow: PDFAnnotation, page: PDFPage, present: Bool) {
        noteSavedMarks(on: page)
        hasEditedText = true
        if present {
            page.addAnnotation(arrow)
            page.addAnnotation(box)
            selectedAnnotation = box
        } else {
            page.removeAnnotation(box)
            page.removeAnnotation(arrow)
            selectedAnnotation = nil
        }
        recordEdit(present ? "Add Callout" : "Delete Callout", on: page) {
            $0.setCallout(box, arrow: arrow, page: page, present: !present)
        }
    }

    var activeUndoManager: UndoManager? {
        documentUndo
    }

    func addAnnotation(_ annotation: PDFAnnotation, to page: PDFPage, actionName: String) {
        noteSavedMarks(on: page)
        if annotation.type == "FreeText" { hasEditedText = true }
        page.addAnnotation(annotation)
        selectedAnnotation = annotation
        registerUndoForAddedAnnotation(annotation, page: page, actionName: actionName)
    }

    func removeAnnotation(_ annotation: PDFAnnotation, from page: PDFPage, actionName: String) {
        if let other = TextMarkup.partner(annotation) {
            let isBox = annotation.type == "FreeText"
            setCallout(isBox ? annotation : other, arrow: isBox ? other : annotation, page: page, present: false)
            return
        }
        noteSavedMarks(on: page)
        page.removeAnnotation(annotation)
        selectedAnnotation = nil
        registerUndoForRemovedAnnotation(annotation, page: page, actionName: actionName)
    }

    func registerBoundsChange(for annotation: PDFAnnotation, from oldBounds: NSRect, to newBounds: NSRect) {
        guard oldBounds != newBounds else { return }
        if annotation.type == "FreeText" { hasEditedText = true }
        recordEdit("Move Annotation", on: annotation.page) { controller in
            let redoBounds = annotation.bounds
            annotation.bounds = oldBounds
            controller.leader(for: annotation)?.move(to: oldBounds)
            if controller.selectedAnnotation !== annotation { controller.selectedAnnotation = annotation }
            controller.registerBoundsChange(for: annotation, from: redoBounds, to: oldBounds)
        }
    }

    // One undo step for a callout edit: box move or resize, tip move, or both.
    func registerCalloutChange(_ box: PDFAnnotation, from old: (bounds: CGRect, tip: CGPoint?), actionName: String) {
        let new = (bounds: box.bounds, tip: leader(for: box)?.tip)
        guard old.bounds != new.bounds || old.tip != new.tip else { return }
        hasEditedText = true
        recordEdit(actionName, on: box.page) { controller in
            controller.setCalloutGeometry(box, bounds: old.bounds, tip: old.tip)
            if controller.selectedAnnotation !== box { controller.selectedAnnotation = box }
            controller.registerCalloutChange(box, from: new, actionName: actionName)
        }
    }

    func setCalloutGeometry(_ box: PDFAnnotation, bounds: CGRect, tip: CGPoint?) {
        if box.bounds != bounds { box.bounds = bounds }
        guard let arrow = leader(for: box)?.arrow else { return }
        let tip = tip ?? TextMarkup.Leader(arrow: arrow).tip
        AnnotationToolController.updateDraftAnnotation(arrow, start: TextMarkup.anchor(bounds, toward: tip), end: tip)
    }

    func registerStyleChange(for annotation: PDFAnnotation, from oldStyle: AnnotationStyle) {
        if annotation.type == "FreeText" { hasEditedText = true }
        recordEdit("Edit Annotation Style", on: annotation.page) { controller in
            let redoStyle = AnnotationToolController.style(from: annotation, fallback: controller.annotationStyle)
            AnnotationToolController.apply(style: oldStyle, to: annotation)
            controller.annotationStyle = oldStyle
            controller.selectedAnnotation = annotation
            controller.registerStyleChange(for: annotation, from: redoStyle)
        }
    }

    func registerUndoForAddedAnnotation(_ annotation: PDFAnnotation, page: PDFPage, actionName: String) {
        if annotation.removalColor != nil { pendingRemovals.append(annotation) }
        recordEdit(actionName, on: page) { controller in
            page.removeAnnotation(annotation)
            controller.selectedAnnotation = nil
            controller.registerUndoForRemovedAnnotation(annotation, page: page, actionName: actionName)
        }
    }

    func registerUndoForRemovedAnnotation(_ annotation: PDFAnnotation, page: PDFPage, actionName: String) {
        pendingRemovals.removeAll { $0 === annotation }
        recordEdit(actionName, on: page) { controller in
            page.addAnnotation(annotation)
            controller.selectedAnnotation = annotation
            controller.registerUndoForAddedAnnotation(annotation, page: page, actionName: actionName)
        }
    }

    func confirmSaveBeforeDestructiveAction() -> Bool {
        guard isDirty else { return true }

        let alert = NSAlert()
        alert.messageText = "Save changes before continuing?"
        alert.informativeText = (documentURL?.lastPathComponent ?? "This PDF") + " has unsaved annotations or edits."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.alertStyle = .warning

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            save()
            return !isDirty
        case .alertSecondButtonReturn:
            return true
        default:
            return false
        }
    }
}

enum SidebarMode: String, CaseIterable, Identifiable {
    case thumbnails = "Thumbnails"
    case outline = "Outline"
    case comments = "Comments"
    case results = "Search Results"

    var symbol: String {
        switch self {
        case .thumbnails: "rectangle.grid.1x2"
        case .outline: "list.bullet.indent"
        case .comments: "text.bubble"
        case .results: "text.magnifyingglass"
        }
    }

    var id: String { rawValue }
}
