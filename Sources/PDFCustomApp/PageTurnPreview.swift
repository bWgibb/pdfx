import PDFKit

// Use the sidebar's serial PDF reader when available so the two previews
// can share PDFKit's decoded page data. Only the pixels leave the actor.
extension PreviewReader {
    func render(_ index: Int, viewport: CGSize) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        return autoreleasepool {
            guard let page = page(at: index) else { return nil }
            let box = page.bounds(for: .cropBox).applying(page.transform(for: .cropBox))
            guard box.width > 0, box.height > 0 else { return nil }
            let scale = min(viewport.width / box.width, viewport.height / box.height,
                            sqrt(2_000_000 / (box.width * box.height)))
            let w = ceil(box.width * scale), h = ceil(box.height * scale)
            guard w >= 1, h >= 1, w <= 8192, h <= 8192,
                  let bitmap = CGContext(data: nil, width: Int(w), height: Int(h), bitsPerComponent: 8,
                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue) else { return nil }
            bitmap.setFillColor(gray: 1, alpha: 1)
            bitmap.fill(CGRect(x: 0, y: 0, width: w, height: h))
            bitmap.scaleBy(x: w / box.width, y: h / box.height)
            page.draw(with: .cropBox, to: bitmap)
            return bitmap.makeImage()
        }
    }
}

@MainActor
final class PageTurnPreview {
    #if APP_TESTS
    private static let disabled = ProcessInfo.processInfo.environment["PDFX_DISABLE_PREFETCH"] != nil
    #endif
    private weak var document: PDFDocument?
    private var reader: PreviewReader?
    private var images = [Int: CGImage]()
    private var viewport = CGSize.zero
    private var pending: Task<Void, Never>?
    private var position = -1
    private(set) var cover: CALayer?

    func clear() {
        pending?.cancel()
        pending = nil
        reader = nil
        images.removeAll()
        position = -1
        hide()
    }

    func hide() {
        guard let cover else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cover.removeFromSuperlayer()
        CATransaction.commit()
        self.cover = nil
    }

    private func eligible(_ view: CustomPDFView, _ c: PDFDocumentController) -> Bool {
        #if APP_TESTS
        if Self.disabled { return false }
        #endif
        return view.window != nil && view.displayMode == .singlePage && c.fitMode == .page &&
            view.displayBox == .cropBox && view.document === c.document && c.document?.isEncrypted == false &&
            !c.isDirty && c.pendingRemovals.isEmpty
    }

    func prepare(_ view: CustomPDFView, controller c: PDFDocumentController) {
        guard eligible(view, c), let pdf = view.document, let page = view.currentPage,
              let url = c.documentURL, let date = c.sourceDate, let factor = view.window?.backingScaleFactor
        else { clear(); return }
        let size = CGSize(width: view.bounds.width * factor, height: view.bounds.height * factor)
        if document !== pdf || reader?.url != url || reader?.date != date {
            clear()
            document = pdf
            if let shared = c.thumbnails?.reader, shared.url == url, shared.date == date {
                reader = shared
            } else {
                reader = PreviewReader(url, date: date)
            }
        }
        if viewport != size {
            images.removeAll()
            position = -1
            viewport = size
        }
        let index = pdf.index(for: page)
        guard index != position, index < pdf.pageCount, let reader else { return }
        // Keep the current image for an immediate reversal. Three images at
        // two megapixels each use about 23 MiB, excluding PDFKit and CA storage.
        let direction = index > position ? 1 : -1
        position = index
        pending?.cancel()
        let neighbors = [index + direction, index - direction].filter { (0..<pdf.pageCount).contains($0) }
        images = images.filter { $0.key == index || neighbors.contains($0.key) }
        let missing = neighbors.filter { images[$0] == nil }
        pending = Task(priority: .utility) { [weak self] in
            for target in missing {
                let image = await reader.render(target, viewport: size)
                guard !Task.isCancelled else { return }
                self?.images[target] = image
            }
        }
    }

    func show(_ view: CustomPDFView, page: PDFPage, index: Int, controller c: PDFDocumentController) {
        hide()
        guard eligible(view, c), document === view.document, reader?.url == c.documentURL,
              reader?.date == c.sourceDate, let image = images[index],
              let canvas = view.documentView, let root = canvas.layer else { return }
        let frame = canvas.convert(view.convert(page.bounds(for: .cropBox), from: page), from: view)
        let layer = CALayer()
        layer.frame = frame
        layer.contents = image
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.addSublayer(layer)
        CATransaction.commit()
        cover = layer

        // Only observe PDFKit's layer tree. If it changes, fall back to native drawing.
        let start = CACurrentMediaTime()
        Task { [weak self, weak view, weak layer, weak page] in
            while let self, let layer, cover === layer {
                let elapsed = CACurrentMediaTime() - start
                guard let view, view.currentPage === page, layer.superlayer === view.documentView?.layer,
                      view.displayMode == .singlePage, elapsed < 0.25,
                      view.hasUnfinishedTiles ?? (elapsed < 0.03) else { hide(); return }
                try? await Task.sleep(for: .milliseconds(4))
            }
        }
    }
}

extension CustomPDFView {
    // PDFKit can attach the page layer one run-loop turn after navigation.
    fileprivate var hasUnfinishedTiles: Bool? {
        var found = false
        func unfinished(_ layer: CALayer) -> Bool {
            if String(describing: type(of: layer)) == "PDFPageLayerTile" {
                found = true
                return layer.contents == nil
            }
            return layer.sublayers?.contains(where: { unfinished($0) }) == true
        }
        guard let root = documentView?.layer else { return false }
        if unfinished(root) { return true }
        return found ? false : nil
    }
}
