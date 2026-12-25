import PDFCustomCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct DocumentWindow: View {
    @EnvironmentObject private var appModel: AppModel

    @ObservedObject var controller: PDFDocumentController
    @AppStorage("sidebarWidth") private var sidebarWidth = 206.0
    @State private var dragWidth: CGFloat?
    @Environment(\.dismiss) private var dismiss

    @ViewBuilder var body: some View {
        if #available(macOS 15, *) {
            content.dismissalConfirmationDialog("Save changes before closing?", shouldPresent: appModel.tabs.contains(where: { $0.isDirty })) {
                Button("Save All") {
                    for tab in appModel.tabs where tab.isDirty {
                        tab.save()
                        if tab.isDirty { appModel.select(tab); return }
                    }
                    dismiss()
                }
                Button("Discard All", role: .destructive) {
                    for tab in appModel.tabs { tab.isDirty = false }
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            }
        } else {
            content
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            if appModel.tabs.count > 1 || !appModel.splits.isEmpty {
                TabBar()
                Divider()
            }
            if controller.document != nil {
                // Keyed by tab so that moving between the two sides of a split resets their state.
                ToolbarView(controller: controller)
                    .id(ObjectIdentifier(controller))
                DrawingBar(controller: controller)
                    .id(ObjectIdentifier(controller))
                if !controller.pendingRemovals.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.shield")
                        Text("\(controller.pendingRemovals.count) pending · Original content is still readable until you save an image-only copy.")
                        Spacer()
                        Button("Apply & Save Copy…") { controller.save() }
                            .buttonStyle(.borderedProminent)
                    }.padding(.horizontal, 12).padding(.vertical, 5).background(Color.orange.opacity(0.15))
                }
                FileNoticeBar(controller: controller)
                if let comparison = controller.comparison { ComparisonBar(comparison: comparison) }
                Divider()
            }

            if controller.document == nil && controller.isDeferred {
                DeferredDocumentView(controller: controller)
            } else if controller.document == nil {
                EmptyDocumentView()
                    .environmentObject(appModel)
            } else {
                HStack(spacing: 0) {
                    if controller.showSidebar {
                        SidebarView(controller: controller)
                            .id(ObjectIdentifier(controller))
                            .frame(width: dragWidth ?? sidebarWidth)
                        SidebarDivider(width: dragWidth ?? sidebarWidth) { width, finished in
                            if finished {
                                sidebarWidth = width
                                dragWidth = nil
                                controller.focusViewer()
                            } else {
                                dragWidth = width
                            }
                        }
                        .frame(width: 7)
                        .frame(maxHeight: .infinity)
                        .help("Drag to resize the sidebar. Double-click to reset.")
                    }

                    Group {
                        if let split = appModel.activeSplit {
                            SplitPanes(split: split)
                        } else {
                            PDFViewerRepresentable(controller: controller)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    // Docked for the whole time M is active: showing it only on selection
                    // resized the page under the pointer at Fit Page, mid-click.
                    if controller.toolState.activeMode == .selectAnnotation {
                        Divider()
                        AnnotationInspectorView(controller: controller)
                            .id(ObjectIdentifier(controller))
                            .frame(width: 260)
                    }
                }
            }
        }
        .navigationTitle((controller.documentURL?.lastPathComponent ?? "pdfx") + (controller.isDirty ? " — Edited" : ""))
        .overlay(alignment: .top) {
            if controller.isOpening || appModel.loading {
                ProgressView("Opening PDF…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            } else if let comparing = appModel.comparing {
                VStack(spacing: 8) {
                    ProgressView(value: Double(comparing.done), total: Double(max(1, comparing.total))) { Text("Comparing drawings…") }
                        .frame(width: 220)
                    Button("Cancel") { appModel.cancelComparison() }
                }
                .padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .onChange(of: controller.showSidebar) { _, shown in
            guard !shown else { return }
            // Hiding a sidebar list that had the keyboard leaves no view with it. Give it to the page.
            Task { @MainActor in
                if let window = controller.pdfView?.window, window.firstResponder === window { controller.focusViewer() }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            appModel.acceptDrop(providers)
        }
        .alert(
            "pdfx",
            isPresented: Binding(
                get: { controller.errorMessage != nil },
                set: { if !$0 { controller.errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { controller.errorMessage = nil }
        } message: {
            Text(controller.errorMessage ?? "")
        }
    }
}

struct EmptyDocumentView: View {
    @EnvironmentObject private var appModel: AppModel

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "doc.richtext")
                .font(.system(size: 52))
                .foregroundStyle(.secondary)

            Text("Open a PDF")
                .font(.title2)
                .fontWeight(.semibold)

            Button {
                appModel.openDocumentWithPanel()
            } label: {
                Label("Open PDF", systemImage: "folder")
            }
            .buttonStyle(.borderedProminent)
            Text("Drop a PDF here or press ⌘O").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
