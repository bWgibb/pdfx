import AppKit
import PDFKit
import UniformTypeIdentifiers

// Page edits from the thumbnail sidebar: move, delete, rotate, duplicate,
// insert and extract. Each is one undo step. PDFKit keeps every PDFPage with
// its markups after removal, so undo puts back the same pages and the sidebar
// reuses their previews. Pending redactions follow their pages.
extension PDFDocumentController {
    static func pageNoun(_ count: Int) -> String { count == 1 ? "Page" : "\(count) Pages" }

    // MARK: Public operations

    func movePages(at indices: IndexSet, to gap: Int) {
        guard canEdit, let document, !indices.isEmpty, let last = indices.last, last < document.pageCount else { return }
        let sources = Array(indices)
        let start = min(gap, document.pageCount) - sources.filter { $0 < gap }.count
        let targets = Array(start..<start + sources.count)
        guard targets != sources else { return }
        let pages = sources.compactMap { document.page(at: $0) }
        movePages(pages, to: targets, actionName: sources.count == 1 ? "Move Page" : "Move Pages")
    }

    func deletePages(at indices: IndexSet) {
        guard canEdit, let document, !indices.isEmpty, indices.count < document.pageCount,
              let last = indices.last, last < document.pageCount else { return }
        removePages(indices.compactMap { document.page(at: $0) }, actionName: indices.count == 1 ? "Delete Page" : "Delete Pages")
    }

    func rotatePages(at indices: IndexSet, by degrees: Int) {
        guard canEdit, let document, !indices.isEmpty, let last = indices.last, last < document.pageCount else { return }
        rotate(indices.compactMap { document.page(at: $0) }, by: degrees, actionName: degrees < 0 ? "Rotate Left" : "Rotate Right")
    }

    func duplicatePages(at indices: IndexSet) {
        guard canEdit, let document, let last = indices.last, last < document.pageCount else { return }
        let copies = indices.compactMap { document.page(at: $0)?.copy() as? PDFPage }
        insertPages(copies, at: Array(last + 1..<last + 1 + copies.count), actionName: copies.count == 1 ? "Duplicate Page" : "Duplicate Pages")
    }

    func insertBlankPage(after index: Int) {
        guard canEdit, let document, let reference = document.page(at: index) else { return }
        let blank = PDFPage()
        blank.setBounds(reference.bounds(for: .mediaBox), for: .mediaBox)
        blank.setBounds(reference.bounds(for: .cropBox), for: .cropBox)
        blank.rotation = reference.rotation
        insertPages([blank], at: [index + 1], actionName: "Insert Blank Page")
    }

    /// Inserts every page of each PDF after `index`. Returns false and explains when a file can't be used.
    @discardableResult
    func insertPages(from urls: [URL], after index: Int) -> Bool {
        guard canEdit, let document, index < document.pageCount else { return false }
        var pages = [PDFPage]()
        for url in urls {
            guard let source = PDFDocument(url: url), source.pageCount > 0 else {
                errorMessage = "Couldn’t read “\(url.lastPathComponent)” as a PDF."
                return false
            }
            // Saving would carry its pages out without their protection.
            guard !source.isEncrypted else {
                errorMessage = "“\(url.lastPathComponent)” is protected. Open an unprotected copy to insert its pages."
                return false
            }
            // Parse text boxes as pdfx's class, so callouts from pdfx files keep their coloured border.
            source.delegate = self
            pages += (0..<source.pageCount).compactMap { source.page(at: $0)?.copy() as? PDFPage }
            source.delegate = nil
        }
        guard !pages.isEmpty else { return false }
        insertPages(pages, at: Array(index + 1..<index + 1 + pages.count), actionName: "Insert Pages")
        return true
    }

    func insertPagesWithPanel(after index: Int) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        panel.message = "Choose PDFs to insert after page \(index + 1)."
        panel.prompt = "Insert"
        if panel.runModal() == .OK { insertPages(from: panel.urls, after: index) }
    }

    /// True when any of these pages carries a redaction or whiteout not yet applied.
    func hasPendingRemovals(onPages indices: IndexSet) -> Bool {
        guard let document else { return false }
        return pendingRemovals.contains { mark in mark.page.map { indices.contains(document.index(for: $0)) } ?? false }
    }

    func extractPagesWithPanel(_ indices: IndexSet) {
        guard let document, !document.isEncrypted, !indices.isEmpty else { return }
        pdfView?.finishTyping()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.title = "Extract " + Self.pageNoun(indices.count)
        if hasPendingRemovals(onPages: indices) {
            panel.message = "Pending redactions on these pages are applied. Every extracted page becomes an image, without searchable text, links, forms or editable markups."
        }
        let base = documentURL?.deletingPathExtension().lastPathComponent ?? "Pages"
        panel.nameFieldStringValue = "\(base) \(indices.count == 1 ? "page" : "pages") \(Self.rangeText(indices)).pdf"
        if panel.runModal() == .OK, let url = panel.url { extractPages(indices, to: url) }
    }

    /// Writes copies of the pages, with their markups, to a new PDF. The open document is unchanged.
    func extractPages(_ indices: IndexSet, to url: URL) {
        guard let document, !indices.isEmpty else { return }
        guard !document.isEncrypted else {
            errorMessage = "This PDF is encrypted. Extracting could remove its protection."
            return
        }
        pdfView?.finishTyping()
        let destination = url.resolvingSymlinksInPath().standardizedFileURL
        if destination == documentURL?.resolvingSymlinksInPath().standardizedFileURL || owner?.tab(for: destination) != nil {
            errorMessage = "That file is open. Choose a different filename for the extracted pages."
            return
        }
        let extract = PDFDocument()
        for (position, index) in indices.enumerated() {
            guard let copy = document.page(at: index)?.copy() as? PDFPage else { continue }
            extract.insert(copy, at: position)
        }
        let pages = (0..<extract.pageCount).compactMap { extract.page(at: $0) }
        let marks = pages.flatMap { $0.annotations.filter { $0.removalColor != nil } }
        let text = hasEditedText || pages.contains { $0.annotations.contains { $0.type == "FreeText" } }
        do {
            if marks.isEmpty {
                try FlattenedPDFExporter.write(document: extract, to: url, flatten: false, normalizeText: text)
            } else {
                _ = try RemovalExporter.write(extract, marks: marks, to: url)
            }
        } catch {
            errorMessage = "Couldn’t extract pages to “\(url.lastPathComponent)”. \(error.localizedDescription)"
        }
    }

    /// "3", "3-5" or "1, 3-5, 9", counting from 1.
    static func rangeText(_ indices: IndexSet) -> String {
        indices.rangeView.map { $0.count == 1 ? "\($0.lowerBound + 1)" : "\($0.lowerBound + 1)-\($0.upperBound)" }
            .joined(separator: ", ")
    }

    // MARK: Undoable primitives

    private func beginPageEdit() -> PDFPage? {
        restructuredDocument = document
        notePagesInOtherPanes()
        pdfView?.finishTyping()
        pdfView?.cancelGesture()
        pdfView?.clearFadeStrokes()
        return pdfView?.currentPage
    }

    /// Shows `page` when it is still in the document, otherwise the page now at `fallback`.
    private func endPageEdit(showing page: PDFPage?, fallback: Int) {
        guard let document, document.pageCount > 0 else { return }
        if let page, page.document === document, document.index(for: page) < document.pageCount {
            if pdfView?.currentPage !== page { go(to: page) }
        } else {
            goToPage(index: min(max(0, fallback), document.pageCount - 1))
        }
        if fitMode != nil { pdfView?.scheduleRefit() }
        refreshCurrentPageIndex()
        restorePagesInOtherPanes()
    }

    private func removePages(_ pages: [PDFPage], actionName: String) {
        guard let document else { return }
        let current = beginPageEdit()
        let placed = pages.map { (document.index(for: $0), $0) }.sorted { $0.0 < $1.0 }
        guard let first = placed.first?.0, placed.allSatisfy({ $0.0 < document.pageCount }) else { return }
        pendingRemovals.removeAll { mark in pages.contains { $0 === mark.page } }
        if let selected = selectedAnnotation, pages.contains(where: { $0 === selected.page }) { selectedAnnotation = nil }
        for (index, _) in placed.reversed() { document.removePage(at: index) }
        thumbnails?.pagesRemoved(at: placed.map(\.0), pages: placed.map(\.1))
        endPageEdit(showing: current, fallback: first)
        thumbnails?.choose(IndexSet(integer: min(first, document.pageCount - 1)))
        recordChange(actionName) { $0.insertPages(placed.map(\.1), at: placed.map(\.0), actionName: actionName) }
    }

    /// `indices` are the final positions, ascending, paired with `pages`.
    private func insertPages(_ pages: [PDFPage], at indices: [Int], actionName: String) {
        guard let document, !pages.isEmpty, pages.count == indices.count else { return }
        _ = beginPageEdit()
        for (page, index) in zip(pages, indices) { document.insert(page, at: index) }
        let annotations = pages.flatMap(\.annotations)
        pendingRemovals += annotations.filter { $0.removalColor != nil }
        if annotations.contains(where: { $0.type == "FreeText" }) { hasEditedText = true }
        watchForms(on: pages)
        thumbnails?.pagesInserted(at: indices, pages: pages)
        endPageEdit(showing: pages[0], fallback: indices[0])
        thumbnails?.choose(IndexSet(indices))
        recordChange(actionName) { $0.removePages(pages, actionName: actionName) }
    }

    /// Moves `pages[i]` to final position `targets[i]`.
    private func movePages(_ pages: [PDFPage], to targets: [Int], actionName: String) {
        guard let document, pages.count == targets.count else { return }
        let current = beginPageEdit()
        let sources = pages.map { document.index(for: $0) }
        let removed = zip(sources, pages).sorted { $0.0 < $1.0 }
        for (index, _) in removed.reversed() { document.removePage(at: index) }
        let placed = zip(targets, pages).sorted { $0.0 < $1.0 }
        for (index, page) in placed { document.insert(page, at: index) }
        thumbnails?.pagesRemoved(at: removed.map(\.0), pages: removed.map(\.1))
        thumbnails?.pagesInserted(at: placed.map(\.0), pages: placed.map(\.1))
        endPageEdit(showing: current, fallback: targets.min() ?? 0)
        thumbnails?.choose(IndexSet(targets))
        recordChange(actionName) { $0.movePages(pages, to: sources, actionName: actionName) }
    }

    private func rotate(_ pages: [PDFPage], by degrees: Int, actionName: String) {
        guard let document else { return }
        let current = beginPageEdit()
        for page in pages { page.rotation = ((page.rotation + degrees) % 360 + 360) % 360 }
        thumbnails?.pagesRotated(at: pages.map { document.index(for: $0) })
        pdfView?.layoutDocumentView()
        endPageEdit(showing: current, fallback: 0)
        recordChange(actionName) { $0.rotate(pages, by: -degrees, actionName: actionName) }
    }
}
