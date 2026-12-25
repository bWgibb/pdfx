import AppKit
import PDFCustomCore
import SwiftUI

/// Remembers the open tabs and the page last read in each PDF.
@MainActor final class SessionStore {
    #if APP_TESTS
    static let suite = "local.bwgibb.pdfx.tests"
    private let defaults = UserDefaults(suiteName: SessionStore.suite)!
    /// The suite reuses file names, so tests turn this on only where they check it.
    var enabled = false
    private static let cleared: Void = UserDefaults.standard.removePersistentDomain(forName: suite)
    #else
    private let defaults = UserDefaults.standard
    var enabled = true
    #endif
    private(set) var places: ReadingPlaces

    init() {
        #if APP_TESTS
        _ = Self.cleared
        #endif
        places = ReadingPlaces()
        reload()
    }

    func reload() {
        places = defaults.data(forKey: "readingPlaces").flatMap { try? JSONDecoder().decode(ReadingPlaces.self, from: $0) } ?? ReadingPlaces()
    }

    var saved: SavedSession? {
        guard enabled, !Self.sandboxed else { return nil }
        return defaults.data(forKey: "openTabs").flatMap { try? JSONDecoder().decode(SavedSession.self, from: $0) }
    }

    /// A sandboxed app loses access to its files when it quits, so it can't reopen them.
    static let sandboxed = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil

    func save(_ session: SavedSession) {
        guard enabled, let data = try? JSONEncoder().encode(session) else { return }
        defaults.set(data, forKey: "openTabs")
    }

    func page(for url: URL) -> Int? { enabled ? places.page(for: url.path) : nil }

    func note(_ page: Int, for url: URL) {
        guard enabled, places.page(for: url.path) != page else { return }
        places.note(page, for: url.path)
        if let data = try? JSONEncoder().encode(places) { defaults.set(data, forKey: "readingPlaces") }
    }
}

extension AppModel {
    /// Saves shortly after a change, so a crash loses at most the last second.
    func noteSession() {
        guard sessionReady, sessionTask == nil else { return }
        sessionTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self else { return }
            sessionTask = nil
            saveSession()
        }
    }

    func saveSession() {
        guard sessionReady else { return }
        let kept = tabs.filter { $0.documentURL != nil && $0.comparison == nil }
        for tab in kept { notePlace(tab) }
        session.save(SavedSession(
            tabs: kept.map { SavedSession.Tab(path: $0.documentURL!.path, view: $0.savedView(slot: 0), sidebar: $0.showSidebar) },
            active: kept.firstIndex { $0 === controller } ?? 0,
            splits: splits.compactMap { split in
                guard let left = kept.firstIndex(where: { $0 === split.left.tab }),
                      let right = kept.firstIndex(where: { $0 === split.right.tab }) else { return nil }
                // Reversing the sides of one PDF shown twice puts its second viewer on the left.
                let second = split.isSameDocument ? split.left.tab.savedView(slot: 1) : nil
                return SavedSession.Split(left: left, right: right, rightView: second, linked: split.linked)
            }))
    }

    func notePlace(_ tab: PDFDocumentController) {
        guard tab.comparison == nil, tab.document != nil, let url = tab.documentURL else { return }
        session.note(tab.savedView(slot: 0).page, for: url)
    }

    /// Quitting keeps the open tabs for next time.
    func endSession() {
        saveSession()
        sessionReady = false
        for tab in tabs {
            tab.dropRecoveryCopy()
            tab.removeComparisonFile()
        }
    }

    /// Runs once at launch, before any file the user opened.
    func restoreSession(openingFile: Bool) {
        guard !sessionReady else { return }
        let recovered = Recovery.leftovers()
        var restored = [PDFDocumentController]()
        var active: PDFDocumentController?
        if preferences.reopenTabs, let saved = session.saved, !saved.tabs.isEmpty {
            restored = saved.tabs.map { tab in
                let controller = PDFDocumentController(preferences: preferences)
                controller.owner = self
                controller.documentURL = URL(fileURLWithPath: tab.path)
                controller.showSidebar = tab.sidebar
                controller.setSavedView(tab.view, slot: 0)
                controller.isDeferred = true
                return controller
            }
            active = restored[min(max(0, saved.active), restored.count - 1)]
            splits = saved.usableSplits.map { split in
                let same = split.left == split.right
                if same, let view = split.rightView { restored[split.left].setSavedView(view, slot: 1) }
                let left = Pane(tab: restored[split.left], slot: 0)
                return DocumentSplit(left: left, right: Pane(tab: restored[split.right], slot: same ? 1 : 0), active: left, linked: split.linked)
            }
        }
        for (id, entry) in recovered {
            let tab = restored.first { $0.isDeferred && $0.documentURL?.path == entry.path } ?? {
                let tab = PDFDocumentController(preferences: preferences)
                tab.owner = self
                restored.append(tab)
                return tab
            }()
            guard tab.openRecovered(id, entry) else {
                if tab.documentURL == nil { restored.removeAll { $0 === tab } }
                continue
            }
            active = tab
        }
        sessionReady = true
        Task(priority: .utility) { await ScanReader.shared.prune() }
        guard let active else { return }
        replaceTabs(restored, showing: active)
        if !openingFile { select(active) }
    }
}

extension PDFDocumentController {
    /// Opens a tab from last time, which waits until it is first shown.
    func loadDeferred() {
        guard isDeferred, document == nil, !isOpening, let url = documentURL else { return }
        loadFailure = nil
        open(url: url)
        Task { [weak self] in
            await self?.openTask?.value
            guard let self, document == nil else { return }
            if loadFailure == nil { loadFailure = "“\(url.lastPathComponent)” wasn’t opened." }
        }
    }
}

/// Stands in for a reopened tab until its PDF has loaded, or if it can't.
struct DeferredDocumentView: View {
    @EnvironmentObject private var appModel: AppModel
    @ObservedObject var controller: PDFDocumentController

    var body: some View {
        VStack(spacing: 14) {
            if let failure = controller.loadFailure {
                Image(systemName: "doc.questionmark").font(.system(size: 44)).foregroundStyle(.secondary)
                Text(failure).multilineTextAlignment(.center).frame(maxWidth: 440)
                HStack {
                    Button("Try Again") { controller.loadDeferred() }.buttonStyle(.borderedProminent)
                    Button("Close Tab") { appModel.close(controller) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
