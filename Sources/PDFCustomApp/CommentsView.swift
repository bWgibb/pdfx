import AppKit
import PDFCustomCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct CommentItem: Identifiable {
    let annotation: PDFAnnotation
    let pageIndex: Int
    let record: CommentRecord
    var id: ObjectIdentifier { ObjectIdentifier(annotation) }
}

/// Every markup in a document, in page order. A pdfx callout is saved as a text box
/// plus a separate arrow; the list shows the pair once, as a Callout.
enum CommentIndex {
    private static let skipped: Set<String> = ["Link", "Widget", "Popup"]

    static func items(in document: PDFDocument) -> [CommentItem] {
        var result: [CommentItem] = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let marks = page.annotations
            guard !marks.isEmpty else { continue }
            var pdfxNames = Set<String>()
            for mark in marks {
                if let name = mark.value(forAnnotationKey: .name) as? String, name.hasPrefix("pdfx-") { pdfxNames.insert(name) }
            }
            func hasPartner(_ name: String, _ prefix: String) -> Bool { pdfxNames.contains(prefix + name.dropFirst(9)) }
            for mark in marks {
                let type = mark.type ?? ""
                guard !skipped.contains(type), mark.removalColor == nil else { continue }
                let name = mark.value(forAnnotationKey: .name) as? String ?? ""
                if name.hasPrefix("pdfx-tip-"), hasPartner(name, "pdfx-box-") { continue }
                let callout = name.hasPrefix("pdfx-box-") && hasPartner(name, "pdfx-tip-")
                result.append(CommentItem(annotation: mark, pageIndex: index, record: CommentRecord(
                    page: index + 1,
                    pageLabel: page.label ?? String(index + 1),
                    type: label(mark, callout: callout),
                    author: mark.userName ?? "",
                    date: mark.modificationDate,
                    text: mark.contents ?? "",
                    color: hex(type == "FreeText" ? mark.fontColor ?? mark.color : mark.color))))
            }
        }
        return result
    }

    static func label(_ mark: PDFAnnotation, callout: Bool) -> String {
        if mark.isCloud { return "Cloud" }
        return switch mark.type ?? "" {
        case "FreeText": callout ? "Callout" : "Text box"
        case "Line": mark.startLineStyle != .none || mark.endLineStyle != .none ? "Arrow" : "Line"
        case "Square": "Rectangle"
        case "Circle": "Ellipse"
        case "Ink": "Pen"
        case "Highlight": "Highlight"
        case "Underline": "Underline"
        case "StrikeOut": "Strikethrough"
        case "Squiggly": "Squiggly underline"
        case "Text": "Note"
        case "Stamp": "Stamp"
        case "Polygon": "Polygon"
        case "PolyLine": "Polyline"
        case "Caret": "Caret"
        case "FileAttachment": "Attachment"
        case let other: other.isEmpty ? "Markup" : other
        }
    }

    static func hex(_ color: NSColor?) -> String {
        // Report the RGB values stored in the PDF. Converting between colour spaces shifts them.
        guard var color = color?.usingType(.componentBased), color.alphaComponent > 0 else { return "" }
        if color.colorSpace.colorSpaceModel != .rgb, let rgb = color.usingColorSpace(.deviceRGB) { color = rgb }
        func byte(_ value: CGFloat) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(color.redComponent), byte(color.greenComponent), byte(color.blueComponent))
    }
}

extension PDFDocumentController {
    /// Shows the markup and selects it, switching to the markup tool when it can be edited.
    func reveal(_ item: CommentItem) {
        guard let document, let page = document.page(at: item.pageIndex), item.annotation.page === page else { return }
        noteJump()
        goToPage(index: item.pageIndex)
        if fitMode != .page { pdfView?.go(to: item.annotation.bounds.insetBy(dx: -40, dy: -40), on: page) }
        refreshCurrentPageIndex()
        let editable = item.annotation.isSelectableMarkup
        if canEdit && editable {
            // Text boxes are editable from Select Text; other markups need the markup tool.
            let mode = toolState.activeMode
            if mode != .selectAnnotation && !(mode == .selectText && item.annotation.type == "FreeText") {
                setToolMode(.selectAnnotation)
            }
            selectedAnnotation = item.annotation
        } else if selectedAnnotation != nil {
            selectedAnnotation = nil
        }
    }

    func exportComments(to url: URL) throws {
        try CommentCSV.data(commentItems().map(\.record)).write(to: url, options: .atomic)
    }

    func exportCommentsWithPanel() {
        guard let documentURL, document != nil else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.title = "Export comments"
        panel.message = "One row per markup: page, type, author, date, comment text and colour."
        panel.nameFieldStringValue = documentURL.deletingPathExtension().lastPathComponent + "-comments.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try exportComments(to: url) }
        catch { errorMessage = "Couldn’t export comments to “\(url.lastPathComponent)”. \(error.localizedDescription)" }
    }
}

struct CommentsSidebarView: View {
    @ObservedObject var controller: PDFDocumentController

    private static let dateFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()

    var body: some View {
        let items = controller.commentItems()
        VStack(spacing: 0) {
            HStack {
                Text(items.count == 1 ? "1 comment" : "\(items.count) comments")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Export…") { controller.exportCommentsWithPanel() }
                    .disabled(items.isEmpty)
                    .help("Save every comment to a CSV file for Excel or a script")
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            Divider()
            if items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "text.bubble").font(.title2).foregroundStyle(.secondary)
                    Text("No comments").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { scroll in
                    List {
                        ForEach(pages(items), id: \.self) { pageIndex in
                            Section(pageTitle(items, pageIndex)) {
                                ForEach(items.filter { $0.pageIndex == pageIndex }) { item in
                                    row(item).id(item.id)
                                }
                            }
                        }
                    }
                    .listStyle(.sidebar)
                    .onChange(of: controller.selectedAnnotation.map(ObjectIdentifier.init)) { _, id in
                        if let id, items.contains(where: { $0.id == id }) { scroll.scrollTo(id) }
                    }
                }
            }
        }
    }

    private func pages(_ items: [CommentItem]) -> [Int] {
        var seen: [Int] = []
        for item in items where seen.last != item.pageIndex { seen.append(item.pageIndex) }
        return seen
    }

    private func pageTitle(_ items: [CommentItem], _ pageIndex: Int) -> String {
        let label = items.first { $0.pageIndex == pageIndex }?.record.pageLabel ?? ""
        return label == String(pageIndex + 1) ? "Page \(label)" : "Page \(pageIndex + 1) · \(label)"
    }

    private func row(_ item: CommentItem) -> some View {
        let record = item.record
        let selected = controller.selectedAnnotation === item.annotation
        return Button { controller.reveal(item); controller.focusViewer() } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Circle().fill(Color(nsColor: NSColor(hex: record.color) ?? .tertiaryLabelColor)).frame(width: 8, height: 8)
                    Text(record.type).fontWeight(.medium)
                    Spacer(minLength: 0)
                }
                if !record.text.isEmpty {
                    Text(record.text).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
                let meta = [record.author, record.date.map(Self.dateFormat.string(from:)) ?? ""].filter { !$0.isEmpty }
                if !meta.isEmpty {
                    Text(meta.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .padding(.vertical, 3).padding(.horizontal, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private extension NSColor {
    convenience init?(hex: String) {
        guard hex.count == 7, hex.first == "#", let value = Int(hex.dropFirst(), radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                  blue: CGFloat(value & 255) / 255, alpha: 1)
    }
}
