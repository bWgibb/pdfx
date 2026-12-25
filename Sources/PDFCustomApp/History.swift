import AppKit
import PDFKit

/// A spot in the PDF to return to after a jump.
struct ReadingSpot {
    weak var page: PDFPage?
    let index: Int
    let scale: CGFloat
    let origin: CGPoint
    let fit: PDFDocumentController.FitMode?
}

// Back returns from jumps: links, the outline, thumbnails, comments, search and Go to Page.
// Turning pages one at a time isn't a jump.
extension PDFDocumentController {
    private var spot: ReadingSpot? {
        guard let view = pdfView, let page = view.currentPage, let document, page.document === document,
              let clip = view.pdfScrollView?.contentView else { return nil }
        return ReadingSpot(page: page, index: document.index(for: page), scale: view.scaleFactor, origin: clip.bounds.origin, fit: fitMode)
    }

    private func same(_ a: ReadingSpot, _ b: ReadingSpot) -> Bool {
        a.index == b.index && (a.fit == .page && b.fit == .page ||
            abs(a.scale / b.scale - 1) < 0.01 && hypot(a.origin.x - b.origin.x, a.origin.y - b.origin.y) < 4)
    }

    /// Call before a jump.
    func noteJump() {
        guard let spot else { return }
        if let last = backSpots.last, same(last, spot) {} else { backSpots.append(spot) }
        if backSpots.count > 100 { backSpots.removeFirst() }
        forwardSpots = []
    }

    func goBack() { travel(from: \.backSpots, to: \.forwardSpots) }
    func goForward() { travel(from: \.forwardSpots, to: \.backSpots) }

    private func travel(from source: ReferenceWritableKeyPath<PDFDocumentController, [ReadingSpot]>,
                        to other: ReferenceWritableKeyPath<PDFDocumentController, [ReadingSpot]>) {
        guard let here = spot, let document else { return }
        // A jump that went nowhere left a spot that is still on screen.
        while let last = self[keyPath: source].last, same(last, here) { self[keyPath: source].removeLast() }
        guard let target = self[keyPath: source].popLast() else { return }
        self[keyPath: other].append(here)
        let page = target.page.flatMap { $0.document === document && document.index(for: $0) < document.pageCount ? $0 : nil }
            ?? document.page(at: min(target.index, document.pageCount - 1))
        guard let page, let view = pdfView else { return }
        go(to: page)
        switch target.fit {
        case .page: fitPage()
        case .width: fitWidth()
        case nil:
            leaveFitMode()
            view.scaleFactor = target.scale
        }
        view.layoutDocumentView()
        if target.fit != .page { view.positionFirstPage(restoring: target.origin) }
        refreshCurrentPageIndex()
        focusViewer()
    }
}
