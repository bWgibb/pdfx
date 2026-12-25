import SwiftUI

struct TabBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 3) {
                    ForEach(model.entries) { entry in
                        Group {
                            switch entry {
                            case .single(let tab): DocumentTab(tab: tab, active: tab === model.controller)
                            case .split(let split): SplitTab(split: split)
                            }
                        }
                        .id(entry.id)
                    }
                }.padding(.horizontal, 8)
            }
            .onChange(of: model.controller, initial: true) { _, tab in
                if let entry = model.entries.first(where: { $0.contains(tab) }) {
                    proxy.scrollTo(entry.id, anchor: .center)
                }
            }
        }
        .padding(.vertical, 4)
        .background(.bar)
    }
}

@MainActor private func fileName(_ tab: PDFDocumentController) -> String {
    tab.documentURL?.lastPathComponent ?? "PDF"
}

private struct DocumentTab: View {
    @EnvironmentObject var model: AppModel
    let tab: PDFDocumentController
    let active: Bool

    var body: some View {
        TabSide(tab: tab, bold: active, closeHelp: "Close tab (⌘W)") { model.close(tab) } select: { model.select(tab) }
            .padding(.leading, 4).padding(.trailing, 12)
            .background(.primary.opacity(active ? 0.17 : 0.04), in: RoundedRectangle(cornerRadius: 7))
            .contextMenu {
                if model.canSplit(tab) {
                    Button("Split View with “\(fileName(model.controller))”") { model.split(tab) }
                }
                Button("Split View with Second Copy") { model.splitWithSecondCopy(tab) }
                    .disabled(tab.document == nil)
                if model.canCompare(tab), let url = tab.documentURL, let current = model.controller.documentURL {
                    Divider()
                    Button("Compare with “\(fileName(model.controller))”") { model.compare(current, url) }
                }
                Divider()
                Button("Close Tab") { model.close(tab) }
            }
    }
}

/// Two PDFs, or two copies of one, merged into one tab, as in Chrome's split view.
private struct SplitTab: View {
    @EnvironmentObject var model: AppModel
    let split: DocumentSplit

    var body: some View {
        let shown = model.activeSplit?.id == split.id
        HStack(spacing: 2) {
            Image(systemName: "rectangle.split.2x1")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.leading, 6)
                .accessibilityHidden(true)
            if split.isSameDocument {
                side(split.left, bold: shown, closeHelp: "Close the second copy")
            } else {
                side(split.left, bold: shown && split.active == split.left, closeHelp: "Close this side (⌘W when active)")
                Divider().frame(height: 16)
                side(split.right, bold: shown && split.active == split.right, closeHelp: "Close this side (⌘W when active)")
            }
        }
        .padding(.trailing, 12)
        .background(.primary.opacity(shown ? 0.17 : 0.04), in: RoundedRectangle(cornerRadius: 7))
        .contextMenu {
            Button("Reverse Sides") { model.reverse(split.id) }
            Toggle("Scroll and Zoom Together", isOn: Binding(
                get: { split.linked },
                set: { model.setLinked($0, for: split.id) }
            ))
            if !split.isSameDocument, let left = split.left.tab.documentURL, let right = split.right.tab.documentURL,
               split.left.tab.comparison == nil, split.right.tab.comparison == nil {
                Button("Compare Sides") { model.compare(left, right) }
            }
            Divider()
            Button("Separate Sides") { model.separate(split.id) }
            Button("Close Left Side") { model.close(side: split.left, of: split.id) }
            Button("Close Right Side") { model.close(side: split.right, of: split.id) }
        }
    }

    private func side(_ pane: Pane, bold: Bool, closeHelp: String) -> some View {
        TabSide(tab: pane.tab, bold: bold, maxWidth: 180, closeHelp: closeHelp) {
            if split.isSameDocument { model.separate(split.id) } else { model.close(pane.tab) }
        } select: {
            model.select(pane.tab)
        }
    }
}

/// A tab's close button and file name. Dragging the name drags the PDF's file.
private struct TabSide: View {
    @ObservedObject var tab: PDFDocumentController
    let bold: Bool
    var maxWidth: CGFloat = 220
    let closeHelp: String
    let close: () -> Void
    let select: () -> Void
    @State private var hoverClose = false

    var body: some View {
        HStack(spacing: 3) {
            Button(action: close) {
                Image(systemName: tab.isDirty && !hoverClose ? "circle.fill" : "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 20, height: 20)
                    .background(.primary.opacity(hoverClose ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
            }
            .onHover { hoverClose = $0 }
            .help(closeHelp)
            .accessibilityLabel("Close " + fileName(tab))
            Button(action: select) {
                Text(fileName(tab))
                    .font(.system(size: 12, weight: bold ? .semibold : .regular))
                    .lineLimit(1).truncationMode(.middle)
                    .frame(minWidth: 90, maxWidth: maxWidth, minHeight: 26)
                    .contentShape(Rectangle())
            }
            .overlay(FileDragArea(tab: tab, click: select))
            .help(tab.documentURL?.path ?? "")
            .accessibilityAddTraits(bold ? .isSelected : [])
        }
        .buttonStyle(.plain)
    }
}
