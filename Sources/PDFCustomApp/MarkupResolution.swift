import PDFKit

extension CustomPDFView {
    // PDFKit tiles the page at display scale, but can leave annotation surfaces
    // at 1x, even after zoom. Only touch those surfaces, never the page tiles.
    // If the framework changes its layer layout, leave its drawing alone.
    var markupLayers: [CALayer] {
        guard let root = documentView?.layer else { return [] }
        var result = [CALayer]()
        func visit(_ layer: CALayer) {
            if String(describing: type(of: layer)) == "PDFPageLayerAnnotationEffect" {
                result.append(layer)
            } else {
                layer.sublayers?.forEach(visit)
            }
        }
        visit(root)
        return result
    }

    func refreshMarkupResolution() {
        guard let window, let canvas = documentView, let root = canvas.layer else { return }
        let target = window.backingScaleFactor * scaleFactor
        guard target.isFinite, target > 0 else { return }
        let visible = canvas.visibleRect
        let layers = markupLayers
        // Bound additional backing storage on dense drawings and large sheets.
        let area = layers.reduce(CGFloat.zero) { sum, layer in
            guard root.convert(layer.bounds, from: layer).intersects(visible) else { return sum }
            return sum + layer.bounds.width * layer.bounds.height
        }
        let limit = sqrt(8_000_000 / max(1, area))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for layer in layers {
            let extent = max(1, layer.bounds.width, layer.bounds.height)
            let onScreen = root.convert(layer.bounds, from: layer).intersects(visible)
            let scale = onScreen ? max(1, min(target, limit, 4096 / extent)) : 1
            guard abs(layer.contentsScale - scale) > 0.001 else { continue }
            layer.contentsScale = scale
            layer.setNeedsDisplay()
        }
        for case let preview as MarkPreview in canvas.subviews {
            preview.updateInkScale(max(1, target))
        }
    }
}
