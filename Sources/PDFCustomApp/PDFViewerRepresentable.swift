import PDFKit
import SwiftUI

struct PDFViewerRepresentable: NSViewRepresentable {
    @ObservedObject var controller: PDFDocumentController
    /// 1 for the second viewer of the same PDF in a split.
    var slot = 0

    func makeNSView(context: Context) -> CustomPDFView {
        let view = CustomPDFView()
        view.paneSlot = slot
        view.documentController = controller
        view.maxScaleFactor = 8
        view.minScaleFactor = 0.01
        view.backgroundColor = .windowBackgroundColor
        controller.attach(pdfView: view)
        controller.owner?.paneViewsChanged()
        return view
    }

    func updateNSView(_ nsView: CustomPDFView, context: Context) {
        if nsView.document !== controller.document {
            nsView.document = controller.document
        }
        nsView.documentController = controller
        controller.register(nsView)
    }
}
