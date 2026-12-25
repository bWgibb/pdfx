import AppKit
import CryptoKit
import PDFCustomCore
import PDFKit
import SwiftUI

/// A message about the open file, shown in a bar above the page.
enum FileNotice {
    /// The file changed on disk and pdfx now shows the new version.
    case updated
    /// As above, but the new version lacks markups the old one had.
    case missingMarkups([CarriedMark], beyondEnd: Int)
    /// The file changed on disk while this window has unsaved edits.
    case conflict(FileUpdate)
    /// Unsaved edits brought back after pdfx stopped without quitting.
    case recovered(Date)
}

struct CarriedMark {
    /// Nil for a markup the user deleted.
    let annotation: PDFAnnotation?
    let page: Int
    /// The new version's copy of the same markup, which this one changes or deletes.
    let replaced: PDFAnnotation?
}

/// A markup as the file holds it, to tell what the user has changed since.
struct SavedMark {
    /// The markup in the open document. Nil when the user had already deleted it.
    let mark: PDFAnnotation?
    let name: String?
    let place: String
    let look: String

    @MainActor init(_ saved: PDFAnnotation, now mark: PDFAnnotation?) {
        self.mark = mark
        (name, place, look) = (saved.markName, saved.markPlace, saved.markLook)
    }
}

private extension PDFAnnotation {
    var isCarried: Bool { isSelectableMarkup && removalColor == nil }

    var markName: String? { (value(forAnnotationKey: .name) as? String).flatMap { $0.isEmpty ? nil : $0 } }

    /// Finds the same markup in another copy of the file. Most markups have no name.
    var markPlace: String {
        let b = bounds.integral
        return "\(type ?? "") \(markName ?? "") \(b.minX) \(b.minY) \(b.width) \(b.height) \(contents ?? "")"
    }

    /// Everything the user can change in a markup. Another program's copy of the same markup can
    /// differ slightly here, so compare this only within one open document.
    @MainActor var markLook: String {
        func shade(_ color: NSColor?) -> String {
            guard let color else { return "-" }
            let c = RGBAColor(nsColor: color)
            return [c.red, c.green, c.blue, c.alpha].map { String(Int(($0 * 255).rounded())) }.joined(separator: ",")
        }
        func spot(_ point: CGPoint) -> String { String(format: "%.1f,%.1f", point.x, point.y) }
        var parts = [markPlace, spot(bounds.origin), spot(CGPoint(x: bounds.width, y: bounds.height)), shade(color), shade(interiorColor),
                     String(format: "%.2f", border?.lineWidth ?? -1), userName ?? ""]
        if type == "FreeText" { parts += [shade(fontColor), font?.fontName ?? "", "\(font?.pointSize ?? 0)"] }
        if type == "Line" { parts += [spot(startPoint), spot(endPoint)] }
        return parts.joined(separator: " ")
    }
}

/// A stamp or other mark whose look is a drawing stored in the old file. This draws the old
/// mark, and PDFKit saves that drawing as the new mark's look.
final class CarriedAnnotation: PDFAnnotation {
    /// Holds on to the old document, which owns the drawing.
    var source: (mark: PDFAnnotation, document: PDFDocument, bounds: CGRect)?

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard let source else { super.draw(with: box, in: context); return }
        context.saveGState()
        context.translateBy(x: bounds.minX - source.bounds.minX, y: bounds.minY - source.bounds.minY)
        source.mark.draw(with: box, in: context)
        context.restoreGState()
    }
}

struct FileUpdate {
    let pdf: PDFDocument
    let date: Date
    /// False when a markup is on a page the new version doesn't have.
    let hasEveryPage: Bool
}

func fileDate(_ url: URL) -> Date? {
    // A new URL each time: URL caches the values it has already read.
    try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
}

private func fileDigest(_ url: URL) -> SHA256.Digest? {
    // Read in pieces. A mapped file that another program shortens part-way would crash pdfx.
    guard let file = try? FileHandle(forReadingFrom: URL(fileURLWithPath: url.path)) else { return nil }
    defer { try? file.close() }
    var hash = SHA256()
    do {
        while let piece = try autoreleasepool(invoking: { try file.read(upToCount: 4 << 20) }), !piece.isEmpty { hash.update(data: piece) }
    } catch { return nil }
    return hash.finalize()
}

/// The file's new date, once two readings agree. Nil while nothing changed or a write is under way.
private func settledDate(_ url: URL, after known: Date) async -> Date? {
    guard let first = fileDate(url), first != known else { return nil }
    try? await Task.sleep(for: .milliseconds(400))
    return fileDate(url) == first ? first : nil
}

extension PDFDocumentController {
    /// Remembers what the file holds, so a new date alone (Google Drive resets dates after an
    /// upload) isn't taken for a new version.
    func noteFileContents() {
        sourceDigest = nil
        noticedDate = nil
        guard let url = documentURL, let date = sourceDate else { return }
        Task { [weak self] in
            let digest = await Task.detached(priority: .utility) { fileDate(url) == date ? fileDigest(url) : nil }.value
            guard let self, documentURL == url, sourceDate == date else { return }
            sourceDigest = digest
        }
    }

    /// Whether the file still holds what was opened or last saved, whatever its date.
    func fileIsUnchanged(_ url: URL) -> Bool {
        if fileDate(url) == sourceDate { return true }
        guard let sourceDigest else { return false }
        return fileDigest(url) == sourceDigest
    }

    /// Looks for a newer version of the file on disk and shows it, or offers to.
    func checkForFileChange() {
        guard changeCheck == nil, !isOpening, comparison == nil,
              let document, let url = documentURL, let known = sourceDate else { return }
        changeCheck = Task { [weak self, weak document] in
            await self?.lookForNewVersion(of: document, at: url, after: known)
            self?.changeCheck = nil
        }
    }

    private func lookForNewVersion(of shown: PDFDocument?, at url: URL, after known: Date) async {
        guard let date = await settledDate(url, after: known), date != noticedDate else { return }
        func current() -> Bool { document === shown && documentURL == url && sourceDate == known && !isOpening }
        guard current() else { return }
        if let digest = sourceDigest {
            let now = await Task.detached(priority: .utility) { fileDigest(url) }.value
            guard current() else { return }
            if now == digest { sourceDate = date; return }
        }
        // Don't pull the page out from under a drag or a half-typed note. The next check tries again.
        func busy() -> Bool {
            NSEvent.pressedMouseButtons != 0 || liveViews.contains { $0.typingPreview != nil || $0.formEditor != nil }
        }
        guard !busy(), let pdf = await loadPDF(url), fileDate(url) == date, current(), !busy(),
              !pdf.isLocked, pdf.pageCount > 0, pdf.page(at: 0)?.bounds(for: .cropBox).isEmpty == false else { return }
        pdf.delegate = self
        noticedDate = date
        let (marks, beyondEnd) = missingMarks(from: pdf)
        if isDirty {
            notice = .conflict(FileUpdate(pdf: pdf, date: date, hasEveryPage: beyondEnd == 0))
        } else {
            show(pdf, date: date)
            // A markup that the new version moved or reworded isn't missing.
            let gone = marks.filter { $0.replaced == nil && $0.annotation != nil }
            notice = gone.isEmpty && beyondEnd == 0 ? .updated : .missingMarkups(gone, beyondEnd: beyondEnd)
        }
    }

    /// Whether the unsaved edits are only markups, which can move to another version of the file.
    var editsAreOnlyMarkups: Bool { pendingRemovals.isEmpty && !formEdited && restructuredDocument !== document }

    /// Call before changing any markup on `page`.
    func noteSavedMarks(on page: PDFPage?) {
        // Recovered edits are already in the document, so its markups aren't what the file holds.
        guard savedRevision != nil, let document, let page, page.document === document else { return }
        let index = document.index(for: page)
        if savedMarks[index] == nil { savedMarks[index] = Self.marks(on: page) }
    }

    private static func marks(on page: PDFPage) -> [SavedMark] {
        page.annotations.filter(\.isCarried).map { SavedMark($0, now: $0) }
    }

    /// The file now holds what is on screen. Undo can still change the pages edited before that.
    func refreshSavedMarks(everyPage: Bool) {
        guard let document else { savedMarks = [:]; return }
        for index in everyPage ? Array(0..<document.pageCount) : Array(savedMarks.keys) {
            savedMarks[index] = document.page(at: index).map(Self.marks)
        }
    }

    /// Works out what recovered edits changed, from the file they were made in.
    func noteSavedMarks(from original: PDFDocument) {
        guard let document, document.pageCount == original.pageCount else { return }
        for index in 0..<document.pageCount {
            var mine = (document.page(at: index)?.annotations ?? []).filter(\.isCarried).map { ($0, $0.markName, $0.markPlace) }
            savedMarks[index] = (original.page(at: index)?.annotations ?? []).filter(\.isCarried).map { saved in
                let name = saved.markName, place = saved.markPlace
                let same = mine.firstIndex { name != nil ? $0.1 == name : $0.2 == place }
                return SavedMark(saved, now: same.map { mine.remove(at: $0).0 })
            }
        }
    }

    /// Markups on the open pages that `pdf` doesn't have, as copies ready to add to it, and the
    /// ones in `pdf` that the user has changed or deleted here.
    private func missingMarks(from pdf: PDFDocument) -> (marks: [CarriedMark], beyondEnd: Int) {
        var marks = [CarriedMark](), beyondEnd = 0
        guard let document else { return ([], 0) }
        for index in 0..<document.pageCount {
            let mine = (document.page(at: index)?.annotations ?? []).filter(\.isCarried), saved = savedMarks[index]
            let deleted = (saved ?? []).filter { old in !mine.contains { $0 === old.mark } }
            guard !mine.isEmpty || !deleted.isEmpty else { continue }
            guard index < pdf.pageCount else { beyondEnd += mine.count; continue }
            var theirs = (pdf.page(at: index)?.annotations ?? []).filter(\.isCarried).map { (mark: $0, name: $0.markName, place: $0.markPlace) }
            func take(_ name: String?, _ place: String) -> PDFAnnotation? {
                let same = theirs.firstIndex { name != nil && $0.name == name } ?? theirs.firstIndex { $0.place == place }
                return same.map { theirs.remove(at: $0).mark }
            }
            for old in deleted {
                if let copy = take(old.name, old.place) { marks.append(CarriedMark(annotation: nil, page: index, replaced: copy)) }
            }
            for mark in mine {
                let old = saved?.first { $0.mark === mark }
                let copy = take(old?.name ?? mark.markName, old?.place ?? mark.markPlace)
                // Nothing says which recovered markups were edited if the file changed in between,
                // so there the user's version of each one is kept.
                let changed = old.map { $0.look != mark.markLook } ?? (saved == nil && savedRevision == nil)
                if copy != nil && !changed { continue }
                marks.append(CarriedMark(annotation: Self.rebuilt(mark, from: document), page: index, replaced: copy))
            }
        }
        return (marks, beyondEnd)
    }

    /// The same markup for another document. PDFKit shows an annotation's `copy()` there but
    /// leaves it out of the saved file, because the copy still points to its old page.
    private static func rebuilt(_ mark: PDFAnnotation, from document: PDFDocument) -> PDFAnnotation {
        var values = mark.annotationKeyValues
        for key in ["/P", "/Parent", "/Popup", "/IRT", "/AP", "/Rect", "/Subtype"] { values[AnyHashable(key)] = nil }
        let kind = mark.type ?? "", type = PDFAnnotationSubtype(rawValue: "/" + kind)
        let result: PDFAnnotation
        switch kind {
        case "FreeText":
            result = TextBoxAnnotation(bounds: mark.bounds, forType: type, withProperties: values)
            result.font = mark.font
            result.fontColor = mark.fontColor
        case "Square": result = ShapeAnnotation(bounds: mark.bounds, forType: type, withProperties: values)
        case "Line", "Ink", "Highlight", "Circle", "Underline", "StrikeOut":
            result = PDFAnnotation(bounds: mark.bounds, forType: type, withProperties: values)
        default:
            let carried = CarriedAnnotation(bounds: mark.bounds, forType: type, withProperties: values)
            carried.source = (mark, document, mark.bounds)
            result = carried
        }
        if let border = mark.border { result.border = border }
        return result
    }

    /// Replaces the open pages with a newer version, at the same page, zoom and scroll position.
    private func show(_ pdf: PDFDocument, date: Date) {
        pauseViewer()
        keepViewports(within: pdf.pageCount)
        clearResults()
        discardEdits()
        sourceDate = date
        document = pdf
        pdf.delegate = self
        isSigned = SignedPDF.isSigned(pdf, at: documentURL)
        reattachViewers()
        noteFileContents()
    }

    /// Switches to the new version from a conflict, with or without this window's markups.
    func accept(_ update: FileUpdate, keepingMarkups: Bool) {
        for view in liveViews { view.finishTyping() }
        // The user can go on editing while the message is up, or finish typing just above.
        guard !keepingMarkups || editsAreOnlyMarkups else { return }
        let (marks, beyondEnd) = keepingMarkups ? missingMarks(from: update.pdf) : ([], 0)
        guard beyondEnd == 0 else {
            notice = .conflict(FileUpdate(pdf: update.pdf, date: update.date, hasEveryPage: false))
            return
        }
        notice = nil
        show(update.pdf, date: update.date)
        add(marks)
    }

    /// Adds markups from the earlier version, as one undo step.
    func add(_ marks: [CarriedMark]) {
        let placed = marks.compactMap { mark in document?.page(at: mark.page).map { (mark.annotation, mark.replaced, $0) } }
        if !placed.isEmpty { setMarks(placed, present: true) }
    }

    private func setMarks(_ marks: [(mark: PDFAnnotation?, replaced: PDFAnnotation?, page: PDFPage)], present: Bool) {
        if selectedAnnotation != nil { selectedAnnotation = nil }
        for (mark, replaced, page) in marks {
            noteSavedMarks(on: page)
            if let replaced { if present { page.removeAnnotation(replaced) } else { page.addAnnotation(replaced) } }
            if let mark { if present { page.addAnnotation(mark) } else { page.removeAnnotation(mark) } }
            if mark?.type == "FreeText" || replaced?.type == "FreeText" { hasEditedText = true }
            thumbnails?.invalidate(page)
        }
        recordChange("Bring Over Markups") { $0.setMarks(marks, present: !present) }
    }
}

struct FileNoticeBar: View {
    @ObservedObject var controller: PDFDocumentController

    var body: some View {
        if let notice = controller.notice {
            HStack(spacing: 10) {
                switch notice {
                case .updated:
                    Image(systemName: "arrow.triangle.2.circlepath")
                    Text("This file changed on disk. You’re seeing the new version.")
                    Spacer()
                case .missingMarkups(let marks, let beyondEnd):
                    Image(systemName: "arrow.triangle.2.circlepath")
                    Text(Self.missingText(marks.count, beyondEnd))
                    Spacer()
                    if !marks.isEmpty {
                        Button(marks.count == 1 ? "Add It Back" : "Add Them Back") {
                            controller.notice = nil
                            controller.add(marks)
                            controller.focusViewer()
                        }.buttonStyle(.borderedProminent)
                    }
                case .conflict(let update):
                    Image(systemName: "exclamationmark.triangle")
                    Text("This file changed on disk. Your unsaved edits are on the older version.")
                    Spacer()
                    if update.hasEveryPage && controller.editsAreOnlyMarkups {
                        Button("Update and Keep My Markups") {
                            controller.accept(update, keepingMarkups: true)
                            controller.focusViewer()
                        }.buttonStyle(.borderedProminent)
                    }
                    Button("Save a Copy…") { controller.saveAsWithPanel() }
                    Button("Discard Mine") {
                        controller.accept(update, keepingMarkups: false)
                        controller.focusViewer()
                    }.help("Show the new version without your unsaved edits")
                case .recovered(let date):
                    Image(systemName: "clock.arrow.circlepath")
                    Text("pdfx closed unexpectedly. These are your unsaved edits from \(date.formatted(date: .abbreviated, time: .shortened)).")
                    Spacer()
                    Button("Save") { controller.save() }.buttonStyle(.borderedProminent)
                    Button("Discard") { controller.discardRecovered() }
                }
                Button { controller.notice = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .help("Hide this message")
                    .accessibilityLabel("Hide this message")
            }
            .lineLimit(2)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(tint.opacity(0.15))
            .task(id: controller.sourceDate) {
                guard case .updated = notice else { return }
                try? await Task.sleep(for: .seconds(6))
                if !Task.isCancelled, case .updated = controller.notice { controller.notice = nil }
            }
        }
    }

    private var tint: Color {
        switch controller.notice {
        case .updated: .blue
        default: .orange
        }
    }

    static func missingText(_ marks: Int, _ beyondEnd: Int) -> String {
        var text = "This file changed on disk."
        if marks > 0 { text += marks == 1 ? " 1 markup from the earlier version isn’t in it." : " \(marks) markups from the earlier version aren’t in it." }
        if beyondEnd > 0 { text += beyondEnd == 1 ? " 1 was on a page it no longer has." : " \(beyondEnd) were on pages it no longer has." }
        return text
    }
}
