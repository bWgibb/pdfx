import AppKit
import PDFCustomCore
import PDFKit

@MainActor
enum AnnotationToolController {
    static func makeDraftAnnotation(mode: ToolMode, start: NSPoint, style: AnnotationStyle) -> PDFAnnotation {
        let initialBounds = NSRect(x: start.x, y: start.y, width: 1, height: 1)
        let annotation: PDFAnnotation

        switch mode {
        case .rectangle:
            annotation = PDFAnnotation(bounds: initialBounds, forType: .square, withProperties: nil)
        case .line, .arrow:
            annotation = PDFAnnotation(bounds: initialBounds, forType: .line, withProperties: nil)
            annotation.startPoint = .zero
            annotation.endPoint = .zero
            if mode == .arrow {
                annotation.endLineStyle = .closedArrow
            }
        case .freehand:
            annotation = PDFAnnotation(bounds: initialBounds, forType: .ink, withProperties: nil)
        default:
            annotation = PDFAnnotation(bounds: initialBounds, forType: .square, withProperties: nil)
        }

        apply(style: style, to: annotation)
        return annotation
    }

    static func updateDraftAnnotation(_ annotation: PDFAnnotation, start: NSPoint, end: NSPoint) {
        let bounds = NSRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: max(abs(end.x - start.x), 1),
            height: max(abs(end.y - start.y), 1)
        )

        if annotation.type == "Line" {
            let frame = bounds.insetBy(dx: -8, dy: -8)
            let a = NSPoint(x: start.x - frame.minX, y: start.y - frame.minY)
            let b = NSPoint(x: end.x - frame.minX, y: end.y - frame.minY)
            if annotation.bounds != frame { annotation.bounds = frame }
            if annotation.startPoint != a { annotation.startPoint = a }
            if annotation.endPoint != b { annotation.endPoint = b }
        } else {
            annotation.bounds = bounds
        }
    }

    static func addTextNote(at viewPoint: NSPoint, in pdfView: PDFView, controller: PDFDocumentController) {
        guard let view = pdfView as? CustomPDFView, let page = view.page(for: viewPoint, nearest: false) else { return }
        let point = view.convert(viewPoint, to: page)
        view.startTyping(page: page, start: point, end: point)
    }

    static func makeText(_ text: String, bounds: CGRect, font: NSFont, style: AnnotationStyle) -> PDFAnnotation {
        let annotation = TextBoxAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
        annotation.contents = text
        annotation.font = font
        apply(style: style, to: annotation)
        return annotation
    }

    static func highlightCurrentSelection(in pdfView: PDFView, controller: PDFDocumentController) {
        guard let selection = pdfView.currentSelection else { return }

        let lines = selection.selectionsByLine()
        for page in selection.pages {
            let boundsList = lines.compactMap { lineSelection -> NSRect? in
                guard lineSelection.pages.contains(page) else { return nil }
                return lineSelection.bounds(for: page)
            }

            if controller.fadeEnabled {
                if !boundsList.isEmpty {
                    (pdfView as? CustomPDFView)?.preview(on: page)?.highlight(boundsList, style: controller.preferences.annotationStyle, duration: controller.preferences.fadeDuration)
                }
                continue
            }
            for bounds in boundsList where !bounds.isEmpty {
                let annotation = PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil)
                var style = AnnotationStyle.highlight
                style.color = controller.preferences.annotationStyle.color
                apply(style: style, to: annotation)
                controller.addAnnotation(annotation, to: page, actionName: "Highlight Text")
            }
        }
    }

    static func deleteSelectedAnnotation(controller: PDFDocumentController) {
        guard let annotation = controller.selectedAnnotation,
              let page = annotation.page else { return }
        controller.removeAnnotation(annotation, from: page, actionName: "Delete Annotation")
    }

    static func apply(style: AnnotationStyle, to annotation: PDFAnnotation) {
        annotation.color = NSColor(rgba: style.color).withAlphaComponent(CGFloat(style.opacity))
        if annotation.type == "FreeText" {
            annotation.fontColor = NSColor(rgba: style.color).withAlphaComponent(style.opacity)
            annotation.color = .white
        }
        annotation.interiorColor = NSColor(rgba: style.interiorColor)
        // Assign the completed border. Mutating it after assignment can leave
        // PDFKit's serialized /BS without /W, silently reverting to 1 pt.
        let border = PDFBorder()
        border.lineWidth = CGFloat(style.lineWidth)
        annotation.border = border
        // Unnamed markups carry the Mac account's full name, so comment lists show who made them.
        annotation.userName = style.author.isEmpty ? NSFullUserName() : style.author
        TextMarkup.sync(annotation)
    }

    static func style(from annotation: PDFAnnotation, fallback: AnnotationStyle) -> AnnotationStyle {
        AnnotationStyle(
            color: RGBAColor(nsColor: annotation.type == "FreeText" ? annotation.fontColor ?? .black : annotation.color),
            interiorColor: RGBAColor(nsColor: annotation.interiorColor ?? NSColor(rgba: fallback.interiorColor)),
            opacity: Double((annotation.type == "FreeText" ? annotation.fontColor ?? .black : annotation.color).alphaComponent),
            lineWidth: Double(annotation.border?.lineWidth ?? CGFloat(fallback.lineWidth)),
            author: annotation.userName ?? fallback.author
        )
    }
}
