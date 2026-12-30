import SwiftUI

struct ToolbarView: View {
    @EnvironmentObject private var appModel: AppModel
    @ObservedObject var controller: PDFDocumentController
    @State private var pageText = "1"
    @FocusState private var editingPage: Bool

    var body: some View {
        HStack(spacing: 8) {
            FileDragIcon(controller: controller)
            Button { appModel.openDocumentWithPanel() } label: { Image(systemName: "folder") }
                .help("Open PDF (⌘O)")
            Button {
                controller.showSidebar.toggle()
            } label: {
                Image(systemName: "sidebar.left")
            }
            .help("Toggle sidebar (⌘B or B)")

            Divider()
                .frame(height: 22)

            Button { controller.goBack() } label: { Image(systemName: "arrow.uturn.backward") }
                .help("Back to where you were before the last jump (⌘[)")
                .disabled(controller.backSpots.isEmpty)

            Button {
                controller.goToPreviousPage()
            } label: {
                Image(systemName: controller.isContinuous ? "chevron.up" : "chevron.left")
                    .frame(width: 12, height: 12)
            }
            .help(controller.isContinuous ? "Previous page (K)" : "Previous page (← or K)")

            HStack(spacing: 4) {
                TextField("Page", text: $pageText)
                    .font(.system(.body, design: .monospaced))
                    .multilineTextAlignment(.trailing)
                    .frame(width: 42)
                    .textFieldStyle(.roundedBorder)
                    .focused($editingPage)
                    .help("Go to page (⌥⌘G)")
                    .onChange(of: controller.focusRequest) { _, field in
                        if field == .page {
                            editingPage = true
                            controller.focusRequest = nil
                        }
                    }
                    .onChange(of: editingPage) { _, active in
                        if !active { pageText = String(controller.currentPageIndex + 1) }
                    }
                    .onExitCommand { editingPage = false; controller.focusViewer() }
                    .onSubmit {
                        if let n = Int(pageText), n > 0, n <= controller.document?.pageCount ?? 0 {
                            if n - 1 != controller.currentPageIndex { controller.noteJump() }
                            controller.goToPage(index: n - 1)
                        }
                        pageText = String(controller.currentPageIndex + 1)
                        editingPage = false
                        controller.focusViewer()
                    }

                Text("/ \(max(controller.document?.pageCount ?? 0, 1))")
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .frame(minWidth: 88)

            Button {
                controller.goToNextPage()
            } label: {
                Image(systemName: controller.isContinuous ? "chevron.down" : "chevron.right")
                    .frame(width: 12, height: 12)
            }
            .help(controller.isContinuous ? "Next page (J)" : "Next page (→ or J)")

            Divider()
                .frame(height: 22)

            Button {
                controller.zoomOut()
            } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .help("Zoom out (⌘− or ⌘ scroll down)")

            Button {
                controller.zoomIn()
            } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .help("Zoom in (⌘+ or ⌘ scroll up)")

            Button {
                controller.fitWidth()
            } label: {
                Image(systemName: "arrow.left.and.right")
            }
            .help("Fit width (⌘0)")

            Button { controller.fitPage(); controller.focusViewer() } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
            }
            .help("Fit page (Z or ⌘2)")

            Button {
                controller.actualSize()
            } label: {
                Image(systemName: "1.magnifyingglass")
            }
            .help("Actual size (⌘1)")

            ToolOptions(controller: controller)

            Spacer(minLength: 8)

            SearchPanelView(controller: controller)
                .frame(minWidth: 190, maxWidth: 300)
        }
        .buttonStyle(.bordered)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.bar)
        .onChange(of: controller.currentPageIndex, initial: true) { _, newValue in
            if !editingPage { pageText = "\(newValue + 1)" }
        }
    }
}

private struct ToolOptions: View {
    let controller: PDFDocumentController

    var body: some View {
        let mode = controller.toolState.activeMode
        // Reuse the native menus instead of rebuilding them on every T or C.
        FontControls(controller: controller, annotation: nil)
            .frame(width: mode.isTextTool ? nil : 0, height: mode.isTextTool ? nil : 0)
            .opacity(mode.isTextTool ? 1 : 0)
            .allowsHitTesting(mode.isTextTool)
            .accessibilityHidden(!mode.isTextTool)
        if mode.isRemoval {
            Text(mode.displayName + " · Drag an area")
                .font(.callout.weight(.medium)).lineLimit(1)
        }
    }
}
