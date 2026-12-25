import PDFKit

// Source PDFs may contain text under images, form data, annotations, history
// and attachments. Only opaque pixels from the final composition leave here.
enum RemovalExporter {
    enum Failure: Error { case invalidPage, invalidMark, writeFailed }

    static func write(_ document: PDFDocument, marks: [PDFAnnotation], to url: URL) throws -> PDFDocument {
        var groups = [Int: [PDFAnnotation]]()
        guard !marks.isEmpty else { throw Failure.invalidMark }
        for mark in marks {
            guard let page = mark.page, page.document === document, mark.removalColor != nil,
                  document.index(for: page) < document.pageCount else { throw Failure.invalidMark }
            groups[document.index(for: page), default: []].append(mark)
        }
        let stage = try PDFStaging(for: url)
        defer { stage.discard() }
        let temp = stage.file
        guard let output = CGContext(temp as CFURL, mediaBox: nil, nil) else { throw Failure.writeFailed }
        do {
            for i in 0..<document.pageCount {
                try autoreleasepool {
                    guard let page = document.page(at: i) else { throw Failure.invalidPage }
                    try render(page, masks: groups[i] ?? [], into: output)
                }
            }
        } catch {
            output.closePDF()
            throw error
        }
        output.closePDF()
        guard let verified = PDFDocument(url: temp), verified.pageCount == document.pageCount else { throw Failure.writeFailed }
        for i in 0..<verified.pageCount {
            guard let page = verified.page(at: i), page.annotations.isEmpty,
                  page.pageRef != nil else { throw Failure.writeFailed }
        }
        try stage.commit(to: url)
        guard let copy = PDFDocument(url: url) else { throw Failure.writeFailed }
        return copy
    }

    private static func render(_ page: PDFPage, masks: [PDFAnnotation], into output: CGContext) throws {
        let crop = page.bounds(for: .cropBox)
        let transform = page.transform(for: .cropBox)
        let box = crop.applying(transform).standardized
        guard box.width > 0, box.height > 0, box.width <= 14400, box.height <= 14400,
              abs(box.minX) < 0.01, abs(box.minY) < 0.01 else { throw Failure.invalidPage }
        var media = CGRect(origin: .zero, size: box.size)
        let data = Data(bytes: &media, count: MemoryLayout<CGRect>.size)
        let scale = min(3, 12000 / max(box.width, box.height))
        let width = Int(ceil(box.width * scale)), height = Int(ceil(box.height * scale))
        let sx = CGFloat(width) / box.width, sy = CGFloat(height) / box.height
        let pixels = CGAffineTransform(scaleX: sx, y: sy)
        let fills: [(CGRect, CGColor)] = try masks.map { mark in
            let rect = mark.bounds.intersection(crop).applying(transform).applying(pixels)
            guard !rect.isEmpty, !rect.isNull, let color = mark.removalColor else { throw Failure.invalidMark }
            return (rect.integral.insetBy(dx: -1, dy: -1), color.cgColor)
        }
        output.beginPDFPage([kCGPDFContextMediaBox as String: data] as CFDictionary)
        defer { output.endPDFPage() }
        // At most about 16 MiB of raw bitmap per strip, even on a plot sheet.
        let rows = max(1, 4_000_000 / width)
        for y in stride(from: 0, to: height, by: rows) {
            try autoreleasepool {
                let h = min(rows, height - y)
                guard let bitmap = CGContext(data: nil, width: width, height: h, bitsPerComponent: 8,
                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Failure.writeFailed }
                bitmap.setFillColor(gray: 1, alpha: 1)
                bitmap.fill(CGRect(x: 0, y: 0, width: width, height: h))
                bitmap.translateBy(x: 0, y: -CGFloat(y))
                bitmap.saveGState()
                bitmap.scaleBy(x: sx, y: sy)
                page.draw(with: .cropBox, to: bitmap)
                bitmap.restoreGState()
                bitmap.setShouldAntialias(false)
                bitmap.setBlendMode(.copy)
                for (rect, color) in fills {
                    bitmap.setFillColor(color)
                    bitmap.fill(rect)
                }
                guard let image = bitmap.makeImage() else { throw Failure.writeFailed }
                output.draw(image, in: CGRect(x: 0, y: CGFloat(y)/sy, width: box.width, height: CGFloat(h)/sy))
            }
        }
    }
}

extension PDFAnnotation {
    var removalColor: NSColor? {
        guard let name = value(forAnnotationKey: .name) as? String else { return nil }
        if name.hasPrefix("pdfx-redact-") { return .black }
        if name.hasPrefix("pdfx-whiteout-") { return .white }
        return nil
    }
}
