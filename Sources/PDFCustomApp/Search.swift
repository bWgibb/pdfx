import PDFCustomCore
import PDFKit
import SwiftUI

/// One match, from the PDF's own text or from text read out of a scan.
@MainActor final class SearchHit: Identifiable {
    typealias Snippet = (before: String, match: String, after: String)
    let page: PDFPage
    let index: Int
    /// Nil for a match in a scan, which has no text to select.
    let selection: PDFSelection?
    private let line: ScanLine?
    private let range: Range<Int>

    init(_ selection: PDFSelection, page: PDFPage, index: Int) {
        (self.selection, self.page, self.index) = (selection, page, index)
        (line, range) = (nil, 0..<0)
    }

    init(_ line: ScanLine, range: Range<Int>, page: PDFPage, index: Int) {
        (selection, self.page, self.index) = (nil, page, index)
        (self.line, self.range) = (line, range)
    }

    /// Where the match is, in page coordinates. One rectangle for each line of text.
    private(set) lazy var rects: [CGRect] = {
        guard let selection else { return line.map { [$0.rect(of: range)] } ?? [] }
        return selection.selectionsByLine().map { $0.bounds(for: page) }.filter { !$0.isEmpty }
    }()

    private(set) lazy var snippet: Snippet = {
        func flat(_ text: some StringProtocol) -> String {
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        if let line {
            let text = Array(line.text)
            return (String(text[max(0, range.lowerBound - 30)..<range.lowerBound]), String(text[range]),
                    String(text[range.upperBound..<min(text.count, range.upperBound + 60)]))
        }
        // Take the words around it from this page only. Extending the selection runs on into the
        // pages before and after.
        guard let selection, selection.numberOfTextRanges(on: page) > 0, let text = page.string as NSString? else {
            return ("", flat(selection?.string ?? ""), "")
        }
        let first = selection.range(at: 0, on: page), last = selection.range(at: selection.numberOfTextRanges(on: page) - 1, on: page)
        guard first.location != NSNotFound, NSMaxRange(last) <= text.length else { return ("", flat(selection.string ?? ""), "") }
        let start = max(0, first.location - 30), end = min(text.length, NSMaxRange(last) + 60)
        let before = text.substring(with: NSRange(location: start, length: first.location - start))
        let after = text.substring(with: NSRange(location: NSMaxRange(last), length: end - NSMaxRange(last)))
        return (flat(before) + (before.last?.isWhitespace == true ? " " : ""), flat(selection.string ?? ""),
                (after.first?.isWhitespace == true ? " " : "") + flat(after))
    }()
}

extension PDFDocumentController: @preconcurrency PDFDocumentDelegate {
    nonisolated func `class`(forAnnotationType type: String) -> AnyClass {
        switch type {
        case "FreeText": TextBoxAnnotation.self
        case "Square": ShapeAnnotation.self
        default: PDFAnnotation.self
        }
    }

    static var matchLimit: Int { 1000 }

    /// Forgets the results and leaves the results list open for the next search.
    func clearResults() {
        searchQuery = nil
        if document?.isFinding == true { document?.cancelFindString() }
        scanTask?.cancel()
        scanTask = nil
        scanProgress = nil
        findingText = false
        foundTask?.cancel()
        foundTask = nil
        foundText = []
        searchResults.removeAll()
        selectedSearchIndex = nil
        searching = false
        pdfView?.clearSelection()
        for view in liveViews { view.updateSearchOverlay() }
    }

    /// Ends the search and returns the sidebar to what it showed before.
    func resetSearch() {
        clearResults()
        if let mode = sidebarBeforeSearch, sidebarMode == .results { sidebarMode = mode }
        sidebarBeforeSearch = nil
    }

    func performSearch() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let document, !query.isEmpty else { resetSearch(); return }
        if query == searchQuery { nextSearchResult(); return }
        clearResults()
        searching = true
        findingText = true
        searchQuery = query
        document.beginFindString(query, withOptions: [.caseInsensitive])
        searchScans(for: query, in: document)
    }

    func didMatchString(_ match: PDFSelection) {
        guard searching, let document, let page = match.pages.first, page.document === document else { return }
        // Matches come in page order, so the page is usually the last one or just after it.
        let near = foundText.last?.index ?? searchResults.last?.index ?? 0
        let index = (near...near + 1).first { document.page(at: $0) === page } ?? document.index(for: page)
        foundText.append(SearchHit(match, page: page, index: index))
        // Show the first match at once. A common word can match a thousand times, so show the
        // rest in batches instead of rebuilding the list for each.
        if searchResults.isEmpty || searchResults.count + foundText.count >= Self.matchLimit { showFoundText(); return }
        guard foundTask == nil else { return }
        foundTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            if !Task.isCancelled { self?.showFoundText() }
        }
    }

    private func showFoundText() {
        foundTask?.cancel()
        foundTask = nil
        let hits = foundText
        foundText = []
        add(hits)
    }

    func documentDidEndDocumentFind(_ notification: Notification) {
        guard notification.object as? PDFDocument === document else { return }
        // Cancelling a search also ends it, sometimes after the next one began.
        if !foundText.isEmpty { showFoundText() }
        findingText = false
        finishSearchIfDone()
    }

    private func finishSearchIfDone() {
        if !findingText && scanTask == nil { searching = false }
    }

    /// Adds matches in page order. The match on screen stays the selected one.
    private func add(_ hits: [SearchHit]) {
        guard !hits.isEmpty else { return }
        var all = searchResults, selected = selectedSearchIndex
        for hit in hits where all.count < Self.matchLimit {
            // Most matches belong at the end, so this usually stops at once.
            var at = all.count
            while at > 0, all[at - 1].index > hit.index { at -= 1 }
            all.insert(hit, at: at)
            if let now = selected { if at <= now { selected = now + 1 } } else { selected = at }
        }
        searchResults = all
        if selectedSearchIndex == nil {
            if showSidebar, sidebarMode != .results {
                sidebarBeforeSearch = sidebarMode
                sidebarMode = .results
            }
            noteJump()
            selectedSearchIndex = selected
            goToSelectedSearchResult()
        } else if selected != selectedSearchIndex { selectedSearchIndex = selected }
        for view in liveViews { view.scheduleResolutionUpdate() }
        if searchResults.count == Self.matchLimit {
            document?.cancelFindString()
            scanTask?.cancel()
            scanTask = nil
            scanProgress = nil
            findingText = false
            searching = false
        }
    }

    func show(_ hit: SearchHit) {
        guard let i = searchResults.firstIndex(where: { $0 === hit }) else { return }
        selectedSearchIndex = i
        goToSelectedSearchResult()
        focusViewer()
    }

    // MARK: Scans

    /// Reads the pages that are pictures of text, then looks for `query` in them. Each page is
    /// read once and remembered.
    private func searchScans(for query: String, in document: PDFDocument) {
        scanTask = Task { [weak self] in
            var pages = [(page: PDFPage, index: Int)]()
            // Looking at a page takes a few milliseconds, so let the window respond in between.
            var rested = ContinuousClock.now
            func rest() async {
                guard rested.duration(to: .now) > .milliseconds(8) else { return }
                await Task.yield()
                rested = .now
            }
            for index in 0..<document.pageCount {
                guard let page = document.page(at: index) else { continue }
                if ScanSource(page) != nil { pages.append((page, index)) }
                await rest()
                if Task.isCancelled { return }
            }
            let remember = !document.isEncrypted
            // Start with the page on screen, where the user is looking.
            let here = self?.currentPageIndex ?? 0
            pages = pages.filter { $0.index >= here } + pages.filter { $0.index < here }
            for (n, (page, index)) in pages.enumerated() {
                await rest()
                if Task.isCancelled { return }
                let text: [ScanLine]
                if let known = self?.scanText.object(forKey: page) {
                    text = known.lines
                } else {
                    // Counting characters makes PDFKit read the page's text, so leave it until needed.
                    guard page.numberOfCharacters < 100, let source = ScanSource(page) else { continue }
                    self?.scanProgress = (n, pages.count)
                    guard let lines = await ScanReader.shared.lines(source, remember: remember) else { break }
                    self?.scanText.setObject(ScanPageText(lines), forKey: page)
                    text = lines
                }
                guard let self, !Task.isCancelled else { return }
                var taken = searchResults.filter { $0.page === page }.flatMap(\.rects)
                var hits = [SearchHit]()
                for line in text {
                    for range in line.matches(query) {
                        let hit = SearchHit(line, range: range, page: page, index: index)
                        // Tiles overlap, so text near an edge is read twice.
                        guard let rect = hit.rects.first, !rect.isEmpty, !taken.contains(where: { Self.overlap($0, rect) }) else { continue }
                        taken.append(rect)
                        hits.append(hit)
                    }
                }
                add(hits.sorted { ($0.rects[0].midY, $1.rects[0].midX) > ($1.rects[0].midY, $0.rects[0].midX) })
                if Task.isCancelled { return }
            }
            guard let self, !Task.isCancelled else { return }
            scanTask = nil
            scanProgress = nil
            finishSearchIfDone()
        }
    }

    private static func overlap(_ a: CGRect, _ b: CGRect) -> Bool {
        let both = a.intersection(b)
        return !both.isNull && both.width * both.height > 0.4 * min(a.width * a.height, b.width * b.height)
    }
}

// MARK: Highlights

/// Marks every match on the visible pages. It never takes mouse events.
final class SearchOverlay: NSView {
    private let all = CAShapeLayer()
    private let current = CAShapeLayer()
    /// The page shown when this was drawn, in Single Page view.
    weak var page: PDFPage?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for shape in [all, current] {
            shape.anchorPoint = .zero
            layer?.addSublayer(shape)
        }
        all.fillColor = NSColor.systemYellow.withAlphaComponent(0.4).cgColor
        current.fillColor = NSColor.systemOrange.withAlphaComponent(0.45).cgColor
        current.strokeColor = NSColor.systemOrange.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isFlipped: Bool { superview?.isFlipped ?? false }

    /// Rectangles are in the superview's coordinates.
    func show(_ rects: [CGRect], current selected: [CGRect], line: CGFloat, scale: CGFloat) {
        frame = (rects + selected).reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -4 * line, dy: -4 * line)
        func path(_ rects: [CGRect]) -> CGPath {
            let path = CGMutablePath()
            for rect in rects { path.addRect(rect.offsetBy(dx: -frame.minX, dy: -frame.minY).insetBy(dx: -line, dy: -line)) }
            return path
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shape in [all, current] {
            shape.frame = bounds
            shape.contentsScale = scale
        }
        current.lineWidth = 1.5 * line
        all.path = path(rects)
        current.path = path(selected)
        CATransaction.commit()
        isHidden = false
    }

    #if APP_TESTS
    var boxes: (all: CGRect, current: CGRect) { (all.path?.boundingBox ?? .null, current.path?.boundingBox ?? .null) }
    #endif
}

extension CustomPDFView {
    func updateSearchOverlay() {
        guard let controller = documentController, !controller.searchResults.isEmpty, let canvas = documentView else {
            searchOverlay?.isHidden = true
            return
        }
        let pages = visiblePages
        let selected = controller.selectedSearchIndex.flatMap { controller.searchResults.indices.contains($0) ? controller.searchResults[$0] : nil }
        func doc(_ rect: CGRect, _ page: PDFPage) -> CGRect { canvas.convert(convert(rect, from: page), from: self) }
        var rects = [CGRect](), current = [CGRect]()
        for hit in controller.searchResults where pages.contains(where: { $0 === hit.page }) {
            let boxes = hit.rects.map { doc($0, hit.page) }
            if hit === selected { current += boxes } else { rects += boxes }
        }
        guard !rects.isEmpty || !current.isEmpty else { searchOverlay?.isHidden = true; return }
        let overlay = searchOverlay ?? SearchOverlay(frame: .zero)
        searchOverlay = overlay
        if overlay.superview !== canvas {
            // Under the selection handles, which keep themselves on top.
            canvas.addSubview(overlay, positioned: .above, relativeTo: nil)
        }
        overlay.page = currentPage
        let unit = abs(canvas.convert(NSSize(width: 1, height: 1), from: self).width)
        overlay.show(rects, current: current, line: unit, scale: (window?.backingScaleFactor ?? 2) * max(1, scaleFactor))
    }

    /// The highlights of the previous page must not flash over the next one.
    func hideStaleHighlights() {
        guard displayMode == .singlePage, let searchOverlay, !searchOverlay.isHidden, searchOverlay.page !== currentPage else { return }
        searchOverlay.isHidden = true
    }
}

// MARK: Results list

struct SearchResultsView: View {
    @ObservedObject var controller: PDFDocumentController

    private var summary: String {
        let count = controller.searchResults.count
        if count == 0 { return controller.searching ? "Finding…" : "No matches" }
        return "\(count)\(count == PDFDocumentController.matchLimit ? "+" : "") \(count == 1 ? "match" : "matches")"
    }

    var body: some View {
        if controller.searchQuery == nil {
            VStack(spacing: 8) {
                Image(systemName: "text.magnifyingglass").font(.title2).foregroundStyle(.secondary)
                Text("Search results appear here").foregroundStyle(.secondary)
                Button("Find…") { controller.requestFocus(.search) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(summary)
                    if let progress = controller.scanProgress {
                        Text("Reading scans \(progress.done + 1)/\(progress.total)").font(.caption)
                    }
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.vertical, 6)
                Divider()
                ScrollViewReader { scroll in
                    List {
                        ForEach(pages, id: \.index) { group in
                            Section(title(group)) {
                                ForEach(group.hits) { hit in row(hit).id(hit.id) }
                            }
                        }
                    }
                    .listStyle(.sidebar)
                    .onChange(of: controller.selectedSearchIndex) { _, index in
                        if let index, controller.searchResults.indices.contains(index) { scroll.scrollTo(controller.searchResults[index].id) }
                    }
                }
            }
        }
    }

    private struct Group {
        let index: Int
        var hits: [SearchHit]
    }

    private var pages: [Group] {
        var groups = [Group]()
        for hit in controller.searchResults {
            if groups.last?.index == hit.index { groups[groups.count - 1].hits.append(hit) }
            else { groups.append(Group(index: hit.index, hits: [hit])) }
        }
        return groups
    }

    private func title(_ group: Group) -> String {
        let number = String(group.index + 1), label = group.hits[0].page.label ?? number
        return (label == number ? "Page \(number)" : "Page \(number) · \(label)") + (group.hits.count > 1 ? "  (\(group.hits.count))" : "")
    }

    private func row(_ hit: SearchHit) -> some View {
        let text = hit.snippet
        let index = controller.selectedSearchIndex
        let selected = index.map { controller.searchResults.indices.contains($0) && controller.searchResults[$0] === hit } ?? false
        return Button { controller.show(hit) } label: {
            (Text(text.before).foregroundStyle(.secondary) + Text(text.match).bold() + Text(text.after).foregroundStyle(.secondary))
                .lineLimit(2)
                .padding(.vertical, 3).padding(.horizontal, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(selected ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(text.before + text.match + text.after)
    }
}
