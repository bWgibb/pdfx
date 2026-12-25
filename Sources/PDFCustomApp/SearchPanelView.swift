import SwiftUI

struct SearchPanelView: View {
    @ObservedObject var controller: PDFDocumentController
    @FocusState private var focused: Bool

    private var status: String {
        let count = controller.searchResults.count
        if controller.searching && count == 0 {
            return controller.scanProgress.map { "Reading scans \($0.done + 1)/\($0.total)" } ?? "Finding…"
        }
        if count == 0 { return "No matches" }
        let suffix = count == PDFDocumentController.matchLimit || controller.searching ? "+" : ""
        return "\((controller.selectedSearchIndex ?? 0) + 1)/\(count)\(suffix)"
    }

    var body: some View {
        HStack(spacing: 4) {
            TextField("Find  ⌘F", text: $controller.searchText)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { controller.performSearch() }
                .onExitCommand {
                    controller.searchText = ""
                    focused = false
                    DispatchQueue.main.async { controller.focusViewer() }
                }
                .onChange(of: controller.focusRequest) { _, field in
                    if field == .search {
                        focused = true
                        controller.focusRequest = nil
                    }
                }
            if controller.searchQuery != nil {
                Text(status).font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
            }
            Button { controller.performSearch() } label: { Image(systemName: "magnifyingglass") }
                .help("Search (Return)")
            Group {
                Button { controller.previousSearchResult() } label: { Image(systemName: "chevron.left") }
                    .help("Previous match (⇧⌘G)")
                Button { controller.nextSearchResult() } label: { Image(systemName: "chevron.right") }
                    .help("Next match (⌘G)")
            }.disabled(controller.searchResults.isEmpty)
        }
    }
}
