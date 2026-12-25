import AppKit
import PDFKit

extension PDFDocumentController {
    /// Shows the Mac's print panel for the open PDF, unsaved markups included.
    func printWithPanel() {
        guard let window = pdfView?.window, window.attachedSheet == nil, let operation = printOperation() else { return }
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    /// Returns nil and sets `errorMessage` if the PDF can't be printed.
    func printOperation(_ settings: NSPrintInfo = .shared) -> NSPrintOperation? {
        pdfView?.finishTyping()
        // A markup being dragged is hidden on its page until the drag ends.
        for view in liveViews { view.cancelGesture() }
        guard let document, let info = settings.copy() as? NSPrintInfo else { return nil }
        let name = documentURL?.lastPathComponent ?? "This PDF"
        guard document.allowsPrinting else {
            errorMessage = "“\(name)” is protected and doesn’t allow printing."
            return nil
        }
        let source: PDFDocument
        do { source = pendingRemovals.isEmpty ? document : try copyWithRemovalsApplied(document) }
        catch {
            errorMessage = "Couldn’t apply the marked redactions, so “\(name)” wasn’t printed. \(error.localizedDescription)"
            return nil
        }
        if let first = source.page(at: 0), first.printSize.width > first.printSize.height { info.orientation = .landscape }
        for margin in [\NSPrintInfo.leftMargin, \.rightMargin, \.topMargin, \.bottomMargin] { info[keyPath: margin] = 0 }
        let operation = NSPrintOperation(view: PrintView(source, info), printInfo: info)
        operation.jobTitle = documentURL?.deletingPathExtension().lastPathComponent
        operation.printPanel.options.formUnion([.showsCopies, .showsPageRange, .showsPaperSize, .showsOrientation, .showsScaling, .showsPreview])
        return operation
    }

    /// The print panel can also save a PDF, which would keep the content under a mark that is
    /// only drawn over it. Print the same image-only pages that Apply & Save Copy writes.
    private func copyWithRemovalsApplied(_ document: PDFDocument) throws -> PDFDocument {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("pdfx-print-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try RemovalExporter.write(document, marks: pendingRemovals, to: file)
        guard let copy = PDFDocument(data: try Data(contentsOf: file)) else { throw CocoaError(.fileReadCorruptFile) }
        return copy
    }
}

/// One sheet of paper per PDF page. PDFKit's own print operation puts a page that fills the
/// paper in its lower-left corner, where most printers can't print, and cuts off its edges.
final class PrintView: NSView {
    private let document: PDFDocument
    private let settings: NSPrintInfo

    init(_ document: PDFDocument, _ settings: NSPrintInfo) {
        self.document = document
        self.settings = settings
        super.init(frame: .zero)
        setFrameSize(NSSize(width: sheet.width, height: sheet.height * CGFloat(document.pageCount)))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The print panel changes these while it is open.
    private var info: NSPrintInfo { NSPrintOperation.current?.printInfo ?? settings }

    private var sheet: NSSize { info.paperSize }

    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        range.pointee = NSRange(location: 1, length: document.pageCount)
        setFrameSize(NSSize(width: sheet.width, height: sheet.height * CGFloat(document.pageCount)))
        return true
    }

    override func rectForPage(_ page: Int) -> NSRect {
        NSRect(origin: NSPoint(x: 0, y: CGFloat(page - 1) * sheet.height), size: sheet)
    }

    override func locationOfPrintRect(_ rect: NSRect) -> NSPoint { .zero }

    override func draw(_ dirtyRect: NSRect) {
        let index = Int(dirtyRect.midY / sheet.height)
        guard let context = NSGraphicsContext.current?.cgContext, index >= 0, index < document.pageCount,
              let page = document.page(at: index) else { return }
        let size = page.printSize, area = info.imageablePageBounds
        guard size.width > 0, size.height > 0, area.width > 0, area.height > 0 else { return }
        // Shrink to the printable area, never enlarge. Turn a page only if it prints larger that way.
        let upright = min(1, area.width / size.width, area.height / size.height)
        let turned = min(1, area.width / size.height, area.height / size.width)
        let paper = rectForPage(index + 1)
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: paper)
        context.translateBy(x: paper.minX + area.midX, y: paper.minY + area.midY)
        let turns = turned > upright + 0.001
        if turns { context.rotate(by: .pi / 2) }
        // AppKit leaves the panel's scaling to a view that sets its own page range.
        let scale = (turns ? turned : upright) * info.scalingFactor
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -size.width / 2, y: -size.height / 2)
        page.draw(with: .cropBox, to: context)
    }
}

private extension PDFPage {
    /// The page's size as shown, after its own rotation.
    var printSize: NSSize {
        let box = bounds(for: .cropBox).size
        return rotation % 180 == 0 ? box : NSSize(width: box.height, height: box.width)
    }
}
