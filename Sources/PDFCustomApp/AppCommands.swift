import PDFCustomCore
import SwiftUI

struct AppCommands: Commands {
    let appModel: AppModel
    var controller: PDFDocumentController { appModel.controller }
    @Environment(\.openWindow) private var openWindow

    private var undoManager: UndoManager? {
        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView { return editor.undoManager }
        return controller.activeUndoManager
    }

    private func showResource(_ name: String, _ ext: String) {
        if let url = Bundle.main.url(forResource: name, withExtension: ext) {
            NSWorkspace.shared.open(url)
        } else {
            controller.errorMessage = "The requested help file is missing from this copy of pdfx."
        }
    }

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button("pdfx Quick Guide") { showResource("Help", "html") }
            Button("Privacy Policy") { showResource("Privacy", "html") }
            Button("Licence") { showResource("Licence", "txt") }
        }

        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { undoManager?.undo() }.keyboardShortcut("z")
            Button("Redo") { undoManager?.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
        }

        CommandGroup(replacing: .newItem) {
            Button("Open…") {
                openWindow(id: "reader")
                appModel.openDocumentWithPanel()
            }.keyboardShortcut("o")
            Button("Close Tab") { appModel.closeActive() }.keyboardShortcut("w")
            Button("Next Tab") { appModel.cycle(1) }.keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Previous Tab") { appModel.cycle(-1) }.keyboardShortcut("[", modifiers: [.command, .shift])
            Button("Compare with File…") { appModel.compareWithPanel() }
            Menu("Open Recent") {
                ForEach(NSDocumentController.shared.recentDocumentURLs, id: \.self) { url in
                    Button(url.lastPathComponent) {
                        openWindow(id: "reader")
                        appModel.open(url: url)
                    }
                }
            }
        }

        CommandGroup(replacing: .saveItem) {
            Group {
                Button("Save") { controller.save() }.keyboardShortcut("s")
                Button("Save As…") { controller.saveAsWithPanel() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                Button("Export Flattened Copy…") { controller.exportFlattenedWithPanel() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Button("Export Comments…") { controller.exportCommentsWithPanel() }
                    .keyboardShortcut("e", modifiers: [.command, .option])
            }
        }

        CommandGroup(replacing: .printItem) {
            Button("Print…") { controller.printWithPanel() }.keyboardShortcut("p")
        }

        CommandGroup(after: .pasteboard) {
            Group {
                Button("Find…") { controller.requestFocus(.search) }.keyboardShortcut("f")
                Button("Find Next") { controller.nextSearchResult() }.keyboardShortcut("g")
                Button("Find Previous") { controller.previousSearchResult() }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
            }
        }
        CommandGroup(after: .sidebar) {
            Group {
                Button("Single Page") { controller.setContinuous(false) }
                Button("Continuous Scrolling") { controller.setContinuous(true) }
                Divider()
                Button("Split View with Second Copy") { appModel.splitWithSecondCopy(controller) }
                Button("Reverse Split View") {
                    if let split = appModel.activeSplit { appModel.reverse(split.id) }
                }
                Button("Scroll and Zoom Sides Together") { appModel.toggleLinked() }
                Button("Separate Split View") {
                    if let split = appModel.activeSplit { appModel.separate(split.id) }
                }
                Divider()
                Button("Toggle Sidebar") { controller.showSidebar.toggle() }
                    .keyboardShortcut("b")
                Button("Zoom In") { controller.zoomIn() }.keyboardShortcut("=")
                Button("Zoom Out") { controller.zoomOut() }.keyboardShortcut("-")
                Button("Fit Width") { controller.fitWidth() }.keyboardShortcut("0")
                Button("Actual Size") { controller.actualSize() }.keyboardShortcut("1")
                Button("Fit Page (Z)") { controller.fitPage() }.keyboardShortcut("2")
                Divider()
                Button("Back") { controller.goBack() }.keyboardShortcut("[")
                Button("Forward") { controller.goForward() }.keyboardShortcut("]")
                Button("Go to Page…") { controller.requestFocus(.page) }
                    .keyboardShortcut("g", modifiers: [.command, .option])
                Button("Next Page") { controller.goToNextPage() }.keyboardShortcut(.downArrow, modifiers: .command)
                Button("Previous Page") { controller.goToPreviousPage() }.keyboardShortcut(.upArrow, modifiers: .command)
            }
        }
        CommandMenu("Tools") {
            Button("Toggle Fade (F)") {
                controller.toggleFade()
                controller.focusViewer()
            }
            Divider()
            ForEach(ToolMode.allCases) { mode in
                Button(mode.labeled(mode.displayName)) {
                    controller.setToolMode(mode)
                    controller.focusViewer()
                }
            }
        }
    }
}

extension ToolMode {
    func labeled(_ title: String) -> String { "\(title) (\(key.uppercased()))" }

    var key: String {
        switch self {
        case .selectText: "v"
        case .pan: "p"
        case .selectAnnotation: "m"
        case .highlight: "h"
        case .textNote: "t"
        case .callout: "c"
        case .redact: "x"
        case .whiteout: "w"
        case .rectangle: "r"
        case .cloud: "u"
        case .line: "l"
        case .arrow: "a"
        case .freehand: "d"
        }
    }
}
