import PDFCustomCore
import PDFKit

extension PDFAnnotation {
    static let cloudPrefix = "pdfx-cloud-"

    /// A cloud drawn by pdfx.
    var isPdfxCloud: Bool { (value(forAnnotationKey: .name) as? String)?.hasPrefix(Self.cloudPrefix) == true }

    /// Any app's cloud: the PDF standard's cloudy border on a shape.
    var isCloud: Bool {
        guard ["Square", "Circle", "Polygon"].contains(type ?? "") else { return false }
        if isPdfxCloud { return true }
        return (value(forAnnotationKey: PDFAnnotationKey(rawValue: "/BE")) as? [AnyHashable: Any])?
            .contains { "\($0.key)".hasSuffix("S") && "\($0.value)".hasSuffix("C") } == true
    }

    /// A rectangle with the standard's cloudy border, so Acrobat and Bluebeam treat it as a cloud.
    @MainActor static func cloud(in rect: CGRect, style: AnnotationStyle) -> PDFAnnotation {
        let mark = ShapeAnnotation(bounds: rect, forType: .square, withProperties: nil)
        mark.setValue(cloudPrefix + UUID().uuidString, forAnnotationKey: .name)
        mark.setValue(["/S": "/C", "/I": 2] as NSDictionary, forAnnotationKey: PDFAnnotationKey(rawValue: "/BE"))
        let inset = CloudPath.depth(rect)
        mark.setValue([inset, inset, inset, inset] as NSArray, forAnnotationKey: PDFAnnotationKey(rawValue: "/RD"))
        var style = style
        // A filled cloud would hide what it points out.
        style.interiorColor.alpha = 0
        AnnotationToolController.apply(style: style, to: mark)
        return mark
    }
}

/// PDFKit draws a cloudy border as a plain rectangle. This draws the scallops, and PDFKit saves
/// that drawing as the appearance other readers show. Other rectangles are left to PDFKit.
final class ShapeAnnotation: PDFAnnotation {
    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard isPdfxCloud else { super.draw(with: box, in: context); return }
        let width = border?.lineWidth ?? 1
        let area = bounds.insetBy(dx: width / 2, dy: width / 2)
        guard area.width > 0, area.height > 0 else { return }
        context.saveGState()
        context.addPath(CloudPath.path(in: area))
        context.setLineWidth(width)
        context.setLineJoin(.round)
        context.setStrokeColor(color.cgColor)
        if let fill = interiorColor, fill.alphaComponent > 0 {
            context.setFillColor(fill.cgColor)
            context.drawPath(using: width > 0 ? .fillStroke : .fill)
        } else if width > 0 {
            context.strokePath()
        }
        context.restoreGState()
    }
}
