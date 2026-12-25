import AppKit
import PDFCustomCore
import PDFKit
import SwiftUI

/// Two revisions laid over each other in a new PDF.
struct Comparison {
    let old: URL
    let new: URL
    let file: URL
    let pages: Int
    let changedPages: Int
}

struct ComparisonProgress {
    var done = 0
    var total = 0
}

struct CompareError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Builds the overlay as vectors, so it stays sharp at any zoom and its text can be searched.
enum DrawingCompare {
    /// Ink only in the old drawing is red, ink only in the new one is green. The two layers are
    /// multiplied, so ink in both turns black.
    private static let oldInk = CGColor(srgbRed: 0.9, green: 0, blue: 0, alpha: 1)
    private static let newInk = CGColor(srgbRed: 0, green: 0.62, blue: 0.1, alpha: 1)

    static func make(old: URL, new: URL, to file: URL, progress: @escaping @Sendable (Int, Int) -> Void) async throws -> Comparison {
        func open(_ url: URL) throws -> CGPDFDocument {
            guard let pdf = CGPDFDocument(url as CFURL), pdf.numberOfPages > 0 else {
                throw CompareError("Couldn’t read “\(url.lastPathComponent)”.")
            }
            guard pdf.isUnlocked, !pdf.isEncrypted else {
                throw CompareError("“\(url.lastPathComponent)” is protected, so it can’t be compared.")
            }
            return pdf
        }
        let a = try open(old), b = try open(new)
        let pairs = try pages(a, b)
        guard let context = CGContext(file as CFURL, mediaBox: nil, [kCGPDFContextCreator: "pdfx"] as CFDictionary) else {
            throw CompareError("Couldn’t write the comparison.")
        }
        var closed = false
        defer { if !closed { context.closePDF() } }
        var outline = [[String: Any]](), changed = 0
        for (n, pair) in pairs.enumerated() {
            try Task.checkCancellation()
            progress(n, pairs.count)
            let before = pair.old.flatMap { a.page(at: $0 + 1) }, after = pair.new.flatMap { b.page(at: $0 + 1) }
            guard let base = after ?? before else { continue }
            let title = autoreleasepool { () -> String in
                let size = base.shown(scale: 1).size
                var fit = CGAffineTransform.identity, areas = 0
                if let before, let after { (fit, areas) = match(before, after) }
                var box = CGRect(origin: .zero, size: size)
                context.beginPDFPage([kCGPDFContextMediaBox: Data(bytes: &box, count: MemoryLayout<CGRect>.size)] as CFDictionary)
                context.setFillColor(gray: 1, alpha: 1)
                context.fill(box)
                if let before { layer(before, ink: oldInk, box: box, move: fit, in: context) }
                if let after { layer(after, ink: newInk, box: box, move: .identity, in: context) }
                context.endPDFPage()
                if after == nil { return "Removed page (old \(pair.old! + 1))" }
                if before == nil { return "Page \(pair.new! + 1) · new page" }
                return "Page \(pair.new! + 1) · " + (areas == 0 ? "no changes" : areas == 1 ? "1 changed area" : "\(areas) changed areas")
            }
            if !title.hasSuffix("no changes") { changed += 1 }
            outline.append([kCGPDFOutlineTitle as String: title, kCGPDFOutlineDestination as String: n + 1])
        }
        // Core Graphics drops the whole outline if its root has a title.
        CGPDFContextSetOutline(context, [kCGPDFOutlineChildren: outline] as CFDictionary)
        context.closePDF()
        closed = true
        try Task.checkCancellation()
        return Comparison(old: old, new: new, file: file, pages: pairs.count, changedPages: changed)
    }

    private static func layer(_ page: CGPDFPage, ink: CGColor, box: CGRect, move: CGAffineTransform, in context: CGContext) {
        context.saveGState()
        context.setBlendMode(.multiply)
        context.beginTransparencyLayer(in: box, auxiliaryInfo: nil)
        context.setBlendMode(.normal)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(box)
        context.saveGState()
        context.concatenate(page.shown(scale: 1).transform.concatenating(move))
        context.clip(to: page.getBoxRect(.cropBox))
        context.drawPDFPage(page)
        context.restoreGState()
        // Take the colour out, then turn black into this layer's ink and leave white alone.
        context.setBlendMode(.color)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(box)
        context.setBlendMode(.screen)
        context.setFillColor(ink)
        context.fill(box)
        context.endTransparencyLayer()
        context.restoreGState()
    }

    /// How to lay the old page on the new one, and how many separate places differ.
    private static func match(_ old: CGPDFPage, _ new: CGPDFPage) -> (CGAffineTransform, Int) {
        let from = old.shown(scale: 1).size, to = new.shown(scale: 1).size
        guard from.width > 0, from.height > 0, to.width > 0, to.height > 0 else { return (.identity, 0) }
        // The same sheet plotted at another size. Other sizes are compared at true scale.
        let ratio = to.width / from.width
        let zoom = abs(to.height / from.height / ratio - 1) < 0.01 ? ratio : 1
        let scale = min(2, (12_000_000 / (to.width * to.height)).squareRoot())
        guard let a = inkMap(old, scale: scale * zoom), let b = inkMap(new, scale: scale) else { return (CGAffineTransform(scaleX: zoom, y: zoom), 0) }
        // Maps run down from the top edge, so convert the offset to a page's upward y.
        var shift = DrawingMatch.offset(old: a, new: b)
        if hypot(shift.dx, shift.dy) / scale < 0.15 { shift = .zero }
        let up = CGFloat(b.height - a.height) / scale - shift.dy / scale
        let dx = Int(shift.dx.rounded()), dy = Int(shift.dy.rounded())
        let points = a.unmatched(in: b, dx: dx, dy: dy) + b.unmatched(in: a, dx: -dx, dy: -dy).map { ($0.x + dx, $0.y + dy) }
        // Areas within about 18 pt of each other are one change. A few stray pixels are none.
        let areas = DrawingMatch.areas(points.map { (max(0, $0.0), max(0, $0.1)) }, cell: max(4, Int(18 * scale)), minimum: max(4, Int(3 * scale)))
        return (CGAffineTransform(scaleX: zoom, y: zoom).concatenating(CGAffineTransform(translationX: shift.dx / scale, y: up)), areas)
    }

    private static func inkMap(_ page: CGPDFPage, scale: CGFloat) -> InkMap? {
        guard let context = page.grayImage(scale: scale), let data = context.data else { return nil }
        let count = context.width * context.height
        let bytes = UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: count)
        return InkMap(width: context.width, height: context.height, ink: bytes.map { 255 - $0 })
    }

    private static func pages(_ a: CGPDFDocument, _ b: CGPDFDocument) throws -> [(old: Int?, new: Int?)] {
        let old = a.numberOfPages, new = b.numberOfPages
        if old == new { return DrawingMatch.pairs(old: old, new: new) { _, _ in 0 } }
        guard old * new <= 250_000 else { throw CompareError("These PDFs have too many pages to match. Extract the sheets to compare first.") }
        func small(_ pdf: CGPDFDocument) throws -> [[Float]] {
            try (1...pdf.numberOfPages).map { n in
                try Task.checkCancellation()
                return autoreleasepool {
                    guard let page = pdf.page(at: n), case let size = page.shown(scale: 1).size, size.width > 0,
                          let map = inkMap(page, scale: 160 / max(size.width, size.height)) else { return [] }
                    // Every map gets the same size, with the average removed.
                    var values = [Float](repeating: 0, count: 160 * 160)
                    for y in 0..<min(160, map.height) { for x in 0..<min(160, map.width) { values[y * 160 + x] = Float(map.ink[y * map.width + x]) } }
                    let mean = values.reduce(0, +) / Float(values.count)
                    let centered = values.map { $0 - mean }
                    let length = centered.reduce(0) { $0 + $1 * $1 }.squareRoot()
                    return length > 0 ? centered.map { $0 / length } : []
                }
            }
        }
        let before = try small(a), after = try small(b)
        return DrawingMatch.pairs(old: old, new: new) { i, j in
            guard !before[i].isEmpty, !after[j].isEmpty else { return before[i].isEmpty && after[j].isEmpty ? 1 : 0 }
            return Double(zip(before[i], after[j]).reduce(0) { $0 + $1.0 * $1.1 })
        }
    }
}

extension AppModel {
    /// Compares two files as saved on disk. The one changed longer ago is taken as the old drawing.
    func compare(_ a: URL, _ b: URL) {
        let swap = (fileDate(a) ?? .distantPast) > (fileDate(b) ?? .distantPast)
        compare(old: swap ? b : a, new: swap ? a : b)
    }

    func compare(old: URL, new: URL, replacing previous: PDFDocumentController? = nil) {
        compareTask?.cancel()
        comparing = ComparisonProgress()
        let folder = FileManager.default.temporaryDirectory.appending(path: "pdfx-compare-\(UUID().uuidString)")
        let name = "\(new.deletingPathExtension().lastPathComponent) compared with \(old.deletingPathExtension().lastPathComponent)"
        let file = folder.appending(path: String(name.prefix(180)) + ".pdf")
        let report: @Sendable (Int, Int) -> Void = { [weak self] done, total in
            Task { @MainActor in
                if self?.comparing != nil { self?.comparing = ComparisonProgress(done: done, total: total) }
            }
        }
        compareTask = Task { [weak self] in
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let result = try await DrawingCompare.make(old: old, new: new, to: file, progress: report)
                guard let self, !Task.isCancelled else { throw CancellationError() }
                let tab = PDFDocumentController(preferences: preferences)
                tab.owner = self
                tab.comparison = result
                tab.open(url: file)
                await tab.openTask?.value
                guard tab.document != nil else { throw CompareError(tab.errorMessage ?? "Couldn’t open the comparison.") }
                tab.showSidebar = result.pages > 1
                if result.pages > 1 { tab.sidebarMode = .outline }
                comparing = nil
                show(new: tab)
                if let previous, previous !== tab, tabs.contains(previous), !previous.isDirty { close(previous) }
            } catch {
                try? FileManager.default.removeItem(at: folder)
                guard let self, !Task.isCancelled else { return }
                comparing = nil
                if !(error is CancellationError) { controller.errorMessage = error.localizedDescription }
            }
        }
    }

    func cancelComparison() {
        compareTask?.cancel()
        compareTask = nil
        comparing = nil
    }

    func compareWithPanel() {
        guard let url = controller.documentURL, controller.document != nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.title = "Compare drawings"
        panel.message = "Choose the other revision of “\(url.lastPathComponent)”."
        panel.prompt = "Compare"
        if panel.runModal() == .OK, let other = panel.url { compare(url, other) }
    }

    func canCompare(_ tab: PDFDocumentController) -> Bool {
        tab !== controller && tab.documentURL != nil && tab.comparison == nil
            && controller.document != nil && controller.documentURL != nil && controller.comparison == nil
    }
}

extension PDFDocumentController {
    /// The comparison was saved under its own name, so it is now an ordinary PDF.
    func leaveComparison() {
        removeComparisonFile()
        comparison = nil
    }

    func removeComparisonFile() {
        guard let comparison else { return }
        try? FileManager.default.removeItem(at: comparison.file.deletingLastPathComponent())
    }
}

struct ComparisonBar: View {
    @EnvironmentObject private var model: AppModel
    let comparison: Comparison

    var body: some View {
        HStack(spacing: 14) {
            legend(Color(.sRGB, red: 0.9, green: 0, blue: 0), "Only in \(comparison.old.lastPathComponent)")
            legend(Color(.sRGB, red: 0, green: 0.62, blue: 0.1), "Only in \(comparison.new.lastPathComponent)")
            legend(.black, "In both")
            Spacer(minLength: 8)
            if comparison.pages > 1 {
                Text("\(comparison.changedPages) of \(comparison.pages) pages changed").foregroundStyle(.secondary).fixedSize()
            } else if comparison.changedPages == 0 {
                Text("No changes found").foregroundStyle(.secondary).fixedSize()
            }
            Button("Swap Old and New") { model.compare(old: comparison.new, new: comparison.old, replacing: model.controller) }
                .disabled(model.comparing != nil)
                .fixedSize()
        }
        .lineLimit(1).truncationMode(.middle)
        .padding(.horizontal, 12).padding(.vertical, 5)
        .background(.bar)
    }

    private func legend(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color).overlay(RoundedRectangle(cornerRadius: 2).stroke(.primary.opacity(0.3))).frame(width: 14, height: 10)
            Text(text).help(text)
        }
    }
}
