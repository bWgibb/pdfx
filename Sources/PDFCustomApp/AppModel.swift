import AppKit
import Combine
import PDFCustomCore
import PDFKit
import UniformTypeIdentifiers

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var controller: PDFDocumentController { didSet { noteSession() } }
    @Published private(set) var tabs: [PDFDocumentController] { didSet { noteSession() } }
    @Published var preferences: ViewerPreferences
    @Published private(set) var loading = false
    /// Pairs of tabs shown side by side. Each pair appears as one tab, as in Chrome.
    @Published var splits = [DocumentSplit]() { didSet { noteSession() } }
    let session = SessionStore()
    var sessionTask: Task<Void, Never>?
    /// False until last time's tabs are back, so an empty window can't replace them.
    var sessionReady = false
    /// The drawing comparison under way.
    @Published var comparing: ComparisonProgress?
    var compareTask: Task<Void, Never>?
    let paneLink = PaneLink()
    private let preferencesStore = PreferencesStore()
    var linkedFile = LinkedFile()
    /// Links whose file has been found, waiting for it to open.
    private var linkReports = [(file: URL, link: URL)]()
    private var queue = [URL]()
    private var failures = [String]()
    private(set) var openPanel: NSOpenPanel?

    init() {
        let settings = preferencesStore.load()
        let first = PDFDocumentController(preferences: settings)
        preferences = settings
        controller = first
        tabs = [first]
        first.owner = self
        // Another app, Google Drive or an agent can replace a file that is open here.
        Task { [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(2), tolerance: .seconds(1))
                guard let self else { return }
                for tab in shownTabs { tab.checkForFileChange() }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tabs.forEach { $0.writeRecoveryCopy() } }
        }
    }

    private var shownTabs: [PDFDocumentController] { activeSplit?.tabs ?? [controller] }

    /// The tabs from last time, in place of the empty one a launch starts with.
    func replaceTabs(_ restored: [PDFDocumentController], showing tab: PDFDocumentController) {
        tabs = restored
        controller = tab
    }

    /// Adds a tab that didn't come from opening a file, and shows it.
    func show(new tab: PDFDocumentController) {
        tab.owner = self
        add(tab)
        select(tab)
    }

    /// The window with no PDF open: one tab, with nothing in it.
    var isEmpty: Bool { tabs.count == 1 && controller.document == nil && !controller.isDeferred }

    /// Adds a tab, in place of the empty one if no PDF is open.
    private func add(_ tab: PDFDocumentController) {
        guard !tabs.contains(tab) else { return }
        if isEmpty { replaceTabs([tab], showing: tab) } else { tabs.append(tab) }
    }

    func openDocumentWithPanel() {
        if let openPanel { openPanel.makeKeyAndOrderFront(nil); return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        openPanel = panel
        panel.begin { [weak self, weak panel] result in
            self?.openPanel = nil
            self?.finishOpen(result, selections: panel?.urls ?? [])
        }
    }

    func finishOpen(_ result: NSApplication.ModalResponse, selections: [URL]) {
        if result == .OK { open(urls: selections) }
    }

    func tab(for url: URL) -> PDFDocumentController? {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        return tabs.first { $0.documentURL?.standardizedFileURL.resolvingSymlinksInPath().path == path }
    }

    func open(url: URL) { open(urls: [url]) }

    // Serial opens preserve Finder order and avoid a burst of decoding. Only
    // the final selected tab needs a live viewer and thumbnail renderer.
    func open(urls: [URL]) {
        queue.append(contentsOf: urls.filter { $0.isFileURL || PDFLink.isLink($0) })
        guard !loading, !queue.isEmpty else { return }
        loading = true
        openNext(selecting: nil)
    }

    private func openNext(selecting previous: PDFDocumentController?) {
        var last = previous
        while !queue.isEmpty {
            let url = queue.removeFirst()
            if !url.isFileURL {
                let finder = linkedFile, fallback = last
                Task { [weak self] in
                    do {
                        let file = try await finder.file(for: url)
                        self?.queue.insert(file, at: 0)
                        self?.linkReports.append((file, url))
                    } catch { self?.failures.append(error.localizedDescription) }
                    self?.openNext(selecting: fallback)
                }
                return
            }
            if let existing = tab(for: url) { last = existing; continue }
            let tab = controller.document == nil && !controller.isDeferred ? controller : PDFDocumentController(preferences: preferences)
            tab.owner = self
            tab.open(url: url)
            let fallback = last
            Task { [weak self] in
                await tab.openTask?.value
                guard let self else { return }
                var next = fallback
                if tab.document != nil {
                    add(tab)
                    tab.preferences = preferences
                    next = tab
                } else if let error = tab.errorMessage {
                    failures.append(error)
                    tab.errorMessage = nil
                }
                openNext(selecting: next)
            }
            return
        }
        loading = false
        // With nothing opened, a tab from last time may still be waiting to load.
        select(last ?? controller)
        for (file, link) in linkReports where tab(for: file) != nil { linkedFile.reportOpen(link) }
        linkReports.removeAll()
        if !failures.isEmpty {
            controller.errorMessage = failures.joined(separator: "\n")
            failures.removeAll()
        }
    }

    func select(_ tab: PDFDocumentController) {
        guard tabs.contains(tab) else { return }
        if controller !== tab {
            // Moving between the two sides of the split on screen keeps both viewers.
            if activeSplit?.contains(tab) != true { pauseShown() }
            controller = tab
        }
        if let i = splitIndex(containing: tab) {
            let pane = splits[i].pane(showing: tab)
            if splits[i].active != pane { splits[i].active = pane }
        }
        updateLink()
        for shown in shownTabs { shown.loadDeferred() }
        tab.checkForFileChange()
        DispatchQueue.main.async { [weak self, weak tab] in
            if self?.controller === tab { tab?.focusViewer() }
        }
    }

    func select(_ entry: TabEntry) {
        switch entry {
        case .single(let tab): select(tab)
        case .split(let split): select(split.active.tab)
        }
    }

    func cycle(_ step: Int) {
        let list = entries
        guard list.count > 1, let i = list.firstIndex(where: { $0.contains(controller) }) else { return }
        select(list[(i + step + list.count) % list.count])
    }

    func close(_ tab: PDFDocumentController) {
        guard let index = tabs.firstIndex(of: tab), !isEmpty else { return }
        tab.pdfView?.finishTyping()
        if tab.isDirty { select(tab) }
        guard tab.confirmSaveBeforeDestructiveAction() else { return }
        if tabs.count == 1 {
            // Closing the last PDF leaves the window open and empty. Only quitting ends the app.
            let empty = PDFDocumentController(preferences: preferences)
            empty.owner = self
            tabs.append(empty)
        }
        var partner: PDFDocumentController?
        if let i = splitIndex(containing: tab) {
            let split = splits[i]
            if activeSplit?.id == split.id { pauseShown() }
            splits.remove(at: i)
            if split.isSameDocument { tab.closeSecondCopy(keeping: 0) }
            partner = split.partner(of: tab)
        }
        if tab === controller { select(partner ?? tabs[index + 1 < tabs.count ? index + 1 : index - 1]) }
        updateLink()
        notePlace(tab)
        tab.dropRecoveryCopy()
        tab.forgetForm()
        tabs.remove(at: index)
        tab.removeComparisonFile()
        tab.openTask?.cancel()
        tab.resetSearch()
        tab.document?.delegate = nil
        tab.documentUndo.removeAllActions()
    }

    func confirmQuit() -> Bool {
        controller.pdfView?.finishTyping()
        for tab in tabs where tab.isDirty {
            select(tab)
            if !tab.confirmSaveBeforeDestructiveAction() { return false }
        }
        endSession()
        return true
    }

    func updatePreferences(_ update: (inout ViewerPreferences) -> Void) {
        let wasRestoring = preferences.restoreLastTool
        update(&preferences)
        for tab in tabs {
            tab.preferences = preferences
            if tab.toolState.activeMode.isAnnotationCreationMode { tab.annotationStyle = preferences.annotationStyle }
        }
        if !wasRestoring && preferences.restoreLastTool { controller.rememberTool() }
        try? preferencesStore.save(preferences)
    }

    func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        let items = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !items.isEmpty else { return false }
        Task { @MainActor in
            var urls = [URL]()
            for item in items {
                let url: URL? = await withCheckedContinuation { continuation in
                    item.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { value, _ in
                        if let data = value as? Data {
                            continuation.resume(returning: URL(dataRepresentation: data, relativeTo: nil))
                        } else { continuation.resume(returning: value as? URL) }
                    }
                }
                if let url, url.isFileURL { urls.append(url) }
            }
            if urls.isEmpty { controller.errorMessage = "Drop a local PDF file here." }
            else { open(urls: urls) }
        }
        return true
    }
}

// MARK: Split view

/// One side of a split: a tab's viewer. A PDF shown on both sides uses its slots 0 and 1.
struct Pane: Equatable {
    let tab: PDFDocumentController
    let slot: Int
    static func == (a: Pane, b: Pane) -> Bool { a.tab === b.tab && a.slot == b.slot }
}

/// Two viewers side by side in one tab, as in Chrome's split view: two different PDFs, or
/// two viewers of one PDF that share its markups, undo history and saving.
struct DocumentSplit: Identifiable, Equatable {
    let id = UUID()
    var left: Pane
    var right: Pane
    /// The side the toolbar, sidebar and keyboard act on.
    var active: Pane
    /// Scrolling, zooming and page turns in one side move the other.
    var linked = false

    var isSameDocument: Bool { left.tab === right.tab }
    var tabs: [PDFDocumentController] { isSameDocument ? [left.tab] : [left.tab, right.tab] }
    func contains(_ tab: PDFDocumentController) -> Bool { left.tab === tab || right.tab === tab }
    func partner(of tab: PDFDocumentController) -> PDFDocumentController? {
        isSameDocument ? nil : left.tab === tab ? right.tab : left.tab
    }
    @MainActor func pane(showing tab: PDFDocumentController) -> Pane {
        isSameDocument ? Pane(tab: tab, slot: tab.focusedSlot) : left.tab === tab ? left : right
    }
}

enum TabEntry: Identifiable {
    case single(PDFDocumentController)
    case split(DocumentSplit)

    var id: AnyHashable {
        switch self {
        case .single(let tab): AnyHashable(ObjectIdentifier(tab))
        case .split(let split): AnyHashable(split.id)
        }
    }

    func contains(_ tab: PDFDocumentController) -> Bool {
        switch self {
        case .single(let single): single === tab
        case .split(let split): split.contains(tab)
        }
    }
}

extension AppModel {
    var activeSplit: DocumentSplit? { split(containing: controller) }
    func split(containing tab: PDFDocumentController) -> DocumentSplit? { splits.first { $0.contains(tab) } }
    func splitIndex(containing tab: PDFDocumentController) -> Int? { splits.firstIndex { $0.contains(tab) } }
    private func splitIndex(_ id: UUID) -> Int? { splits.firstIndex { $0.id == id } }

    /// Identifies what the window shows, so its viewers are rebuilt only when that changes.
    var displayID: AnyHashable { activeSplit.map { AnyHashable($0.id) } ?? AnyHashable(ObjectIdentifier(controller)) }

    func isShowing(_ tab: PDFDocumentController) -> Bool { tab === controller || activeSplit?.contains(tab) == true }

    /// The tab bar's items: each split appears once, where its first tab is.
    var entries: [TabEntry] {
        var seen = Set<UUID>()
        var result = [TabEntry]()
        for tab in tabs {
            if let split = split(containing: tab) {
                if seen.insert(split.id).inserted { result.append(.split(split)) }
            } else {
                result.append(.single(tab))
            }
        }
        return result
    }

    func pauseShown() {
        for tab in activeSplit?.tabs ?? [controller] { tab.pauseViewer() }
    }

    /// Whether `tab` can join the current tab in a new split.
    func canSplit(_ tab: PDFDocumentController) -> Bool {
        tab !== controller && (tab.document != nil || tab.isDeferred) && controller.document != nil
            && split(containing: tab) == nil && activeSplit == nil
    }

    /// Shows the current tab on the left and `tab` on the right, merged into one tab.
    func split(_ tab: PDFDocumentController) {
        guard canSplit(tab), let i = tabs.firstIndex(of: tab) else { return }
        pauseShown()
        tabs.remove(at: i)
        tabs.insert(tab, at: (tabs.firstIndex(of: controller) ?? tabs.count - 1) + 1)
        let left = Pane(tab: controller, slot: 0)
        splits.append(DocumentSplit(left: left, right: Pane(tab: tab, slot: 0), active: left))
        select(controller)
    }

    /// Shows `tab`'s PDF on both sides, so two pages can be read at once.
    func splitWithSecondCopy(_ tab: PDFDocumentController) {
        guard tabs.contains(tab), tab.document != nil, split(containing: tab) == nil else { return }
        select(tab)
        tab.pauseViewer()
        tab.prepareSecondCopy()
        let left = Pane(tab: tab, slot: 0)
        splits.append(DocumentSplit(left: left, right: Pane(tab: tab, slot: 1), active: left))
        select(tab)
    }

    func reverse(_ id: UUID) {
        guard let i = splitIndex(id) else { return }
        if activeSplit?.id == id { pauseShown() }
        let left = splits[i].left
        splits[i].left = splits[i].right
        splits[i].right = left
        updateLink()
    }

    /// Returns both sides to ordinary tabs. A second copy of one PDF closes.
    func separate(_ id: UUID) {
        guard let i = splitIndex(id) else { return }
        let split = splits[i]
        let shown = activeSplit?.id == id
        if shown { pauseShown() }
        splits.remove(at: i)
        if split.isSameDocument { split.left.tab.closeSecondCopy(keeping: split.active.slot) }
        if shown { select(split.active.tab) } else { updateLink() }
    }

    /// Closes one side. For two copies of one PDF the document stays open on the other side.
    func close(side: Pane, of id: UUID) {
        guard let i = splitIndex(id) else { return }
        if splits[i].isSameDocument {
            splits[i].active = splits[i].left == side ? splits[i].right : splits[i].left
            separate(id)
        } else {
            close(side.tab)
        }
    }

    /// Command-W: closes the active side of a split, as Chrome does, or the tab.
    func closeActive() {
        if let split = activeSplit { close(side: split.active, of: split.id) } else { close(controller) }
    }

    func setLinked(_ linked: Bool, for id: UUID) {
        guard let i = splitIndex(id), splits[i].linked != linked else { return }
        splits[i].linked = linked
        updateLink()
    }

    func toggleLinked() {
        if let split = activeSplit { setLinked(!split.linked, for: split.id) }
    }

    /// A viewer in the split on screen took the keyboard.
    func paneBecameActive(_ tab: PDFDocumentController) {
        guard let i = splitIndex(containing: tab), isShowing(tab) else { return }
        if controller !== tab { controller = tab }
        let pane = splits[i].pane(showing: tab)
        if splits[i].active != pane { splits[i].active = pane }
    }

    /// A viewer was created; link the new pair if the split on screen is linked.
    func paneViewsChanged() {
        DispatchQueue.main.async { [weak self] in self?.updateLink() }
    }

    func updateLink() {
        guard let split = activeSplit, split.linked,
              let left = split.left.tab.view(slot: split.left.slot),
              let right = split.right.tab.view(slot: split.right.slot) else { paneLink.unbind(); return }
        paneLink.bind(left, right)
    }
}
