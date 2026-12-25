import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension PDFDocumentController {
    /// The PDF's file, ready to drag into another app. Unsaved edits are saved first, so the
    /// receiver gets what is on screen. Returns nil and sets `errorMessage` if the file can't go.
    func fileForDrag() -> URL? {
        pdfView?.finishTyping()
        guard document != nil, let url = documentURL else { return nil }
        let name = url.lastPathComponent
        guard pendingRemovals.isEmpty else {
            errorMessage = "“\(name)” has marked redactions that aren’t applied yet, so its file still contains the original content. Choose Apply & Save Copy, then drag the new copy."
            return nil
        }
        if isDirty && isSigned {
            errorMessage = "“\(name)” is digitally signed, and saving your changes to it would break the signature. Use Save As, then drag the copy."
            return nil
        }
        if isDirty {
            save(to: url)
            guard !isDirty else {
                if errorMessage == nil { errorMessage = "Couldn’t save “\(name)”, so it wasn’t attached." }
                return nil
            }
        }
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            errorMessage = "“\(name)” is no longer at its original location. Use Save As to write it again."
            return nil
        }
        return url
    }
}

/// Lies over a tab's name or the toolbar's file icon and drags the PDF out, as Finder does.
struct FileDragArea: NSViewRepresentable {
    @EnvironmentObject private var model: AppModel
    let tab: PDFDocumentController
    var click: () -> Void = {}

    func makeNSView(context: Context) -> FileDragView { FileDragView() }

    func updateNSView(_ view: FileDragView, context: Context) {
        view.tab = tab
        view.model = model
        view.click = click
    }
}

final class FileDragView: NSView, NSDraggingSource {
    /// How far the pointer moves before a press becomes a drag. A drag can save the file, so
    /// this is wider than usual to keep an unsteady click a click.
    static let threshold: CGFloat = 8
    weak var tab: PDFDocumentController?
    weak var model: AppModel?
    var click: () -> Void = {}
    private var press: NSEvent?
    #if APP_TESTS
    /// Stands in for the real drag, which would follow the pointer and drop on whatever is under it.
    static var started: ((URL) -> Void)?
    #endif

    // Right-clicks, hovering and scrolling belong to the SwiftUI tab underneath.
    override func hitTest(_ point: NSPoint) -> NSView? {
        switch NSApp.currentEvent?.type {
        case .leftMouseDown, .leftMouseDragged, .leftMouseUp: super.hitTest(point)
        default: nil
        }
    }

    // A drag from a window behind the email leaves the email in front, as in Finder.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) { press = event }

    override func mouseDragged(with event: NSEvent) {
        guard let press, let tab else { return }
        let from = press.locationInWindow, to = event.locationInWindow
        guard hypot(to.x - from.x, to.y - from.y) >= Self.threshold else { return }
        self.press = nil
        let saving = tab.isDirty
        guard let url = tab.fileForDrag() else { showError(of: tab); return }
        // Saving a large PDF takes a moment. Don't start a drag after the button was released.
        if saving, window?.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .eventTracking, dequeue: false) != nil { return }
        startDrag(url, press)
    }

    override func mouseUp(with event: NSEvent) {
        guard press != nil else { return }
        press = nil
        if bounds.contains(convert(event.locationInWindow, from: nil)) { click() }
    }

    private func startDrag(_ url: URL, _ press: NSEvent) {
        #if APP_TESTS
        Self.started?(url)
        #else
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let point = convert(press.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: point.x - 24, y: point.y - 24, width: 48, height: 48),
                              contents: NSWorkspace.shared.icon(forFile: url.path))
        beginDraggingSession(with: [item], event: press, source: self)
        #endif
    }

    /// The window shows only the current tab's messages, so bring the tab forward first.
    private func showError(of tab: PDFDocumentController) {
        guard let message = tab.errorMessage else { return }
        tab.errorMessage = nil
        model?.select(tab)
        NSApp.activate()
        DispatchQueue.main.async { tab.errorMessage = message }
    }

    /// Other apps get a copy, never the original. pdfx itself already has the file open.
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
}

/// The toolbar's handle for dragging the PDF out, there even when no tab bar is shown.
struct FileDragIcon: View {
    let controller: PDFDocumentController

    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(for: .pdf))
            .resizable()
            .frame(width: 22, height: 22)
            .frame(width: 26, height: 26)
            .contentShape(Rectangle())
            .overlay(FileDragArea(tab: controller))
            .help("Drag into an email or a folder to attach or copy this PDF. Unsaved changes are saved first.")
            .accessibilityHidden(true)
    }
}
