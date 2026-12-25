import AppKit
import CryptoKit
import PDFCustomCore
import PDFKit
import Vision

final class ScanPageText {
    let lines: [ScanLine]
    init(_ lines: [ScanLine]) { self.lines = lines }
}

extension CGPDFPage {
    /// The page's size as shown, and the transform from page coordinates to it at `scale`.
    func shown(scale: CGFloat) -> (size: CGSize, transform: CGAffineTransform) {
        let box = getBoxRect(.cropBox)
        let turn = ((rotationAngle % 360) + 360) % 360
        let transform = switch turn {
        case 90: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: -box.minY, ty: box.maxX)
        case 180: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: box.maxX, ty: box.maxY)
        case 270: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: box.maxY, ty: -box.minX)
        default: CGAffineTransform(translationX: -box.minX, y: -box.minY)
        }
        let size = turn % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
        return (CGSize(width: size.width * scale, height: size.height * scale), transform.concatenating(CGAffineTransform(scaleX: scale, y: scale)))
    }

    /// Draws the page in greys on white, as shown, without its markups.
    func grayImage(scale: CGFloat) -> CGContext? {
        let (size, transform) = shown(scale: scale)
        guard size.width.isFinite, size.height.isFinite, max(size.width, size.height) < 100_000 else { return nil }
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())
        guard width > 0, height > 0, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.concatenate(transform)
        context.clip(to: getBoxRect(.cropBox))
        context.drawPDFPage(self)
        return context
    }
}

/// A page that shows text as a picture or as drawn lines, so PDFKit finds none in it.
/// Core Graphics draws one PDF from several threads safely, as PDFKit itself does.
struct ScanSource: @unchecked Sendable {
    let page: CGPDFPage
    /// The page's drawing instructions and pictures.
    private let streams: [CGPDFStreamRef]

    @MainActor init?(_ page: PDFPage) {
        guard let page = page.pageRef, let dictionary = page.dictionary else { return nil }
        self.page = page
        var parts = [CGPDFStreamRef](), hasPicture = false
        func length(_ stream: CGPDFStreamRef) -> Int {
            var length: CGPDFInteger = 0
            if let dictionary = CGPDFStreamGetDictionary(stream) { CGPDFDictionaryGetInteger(dictionary, "Length", &length) }
            return min(max(0, length), 1 << 30)
        }
        var stream: CGPDFStreamRef?, streams: CGPDFArrayRef?
        if CGPDFDictionaryGetStream(dictionary, "Contents", &stream), let stream { parts.append(stream) }
        else if CGPDFDictionaryGetArray(dictionary, "Contents", &streams), let streams {
            for i in 0..<CGPDFArrayGetCount(streams) where CGPDFArrayGetStream(streams, i, &stream) { if let stream { parts.append(stream) } }
        }
        // A page with next to no drawing on it has nothing to read.
        if parts.reduce(0, { $0 + length($1) }) > 2048 { hasPicture = true }
        var node: CGPDFDictionaryRef? = dictionary, resources: CGPDFDictionaryRef?, objects: CGPDFDictionaryRef?
        for _ in 0..<16 {
            guard let current = node else { break }
            if CGPDFDictionaryGetDictionary(current, "Resources", &resources) { break }
            if !CGPDFDictionaryGetDictionary(current, "Parent", &node) { break }
        }
        if let resources, CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects {
            CGPDFDictionaryApplyBlock(objects, { _, object, _ in
                var stream: CGPDFStreamRef?, kind: UnsafePointer<CChar>?
                guard CGPDFObjectGetValue(object, .stream, &stream), let stream, let about = CGPDFStreamGetDictionary(stream),
                      CGPDFDictionaryGetName(about, "Subtype", &kind), let kind else { return true }
                parts.append(stream)
                if String(cString: kind) == "Image" {
                    var width: CGPDFInteger = 0, height: CGPDFInteger = 0
                    CGPDFDictionaryGetInteger(about, "Width", &width)
                    CGPDFDictionaryGetInteger(about, "Height", &height)
                    // A damaged file can claim any size, so don't multiply the whole numbers.
                    if Double(width) * Double(height) > 10_000 { hasPicture = true }
                } else if length(stream) > 2048 { hasPicture = true }
                return true
            }, nil)
        }
        guard hasPicture else { return nil }
        self.streams = parts
    }

    /// A file name for this page's saved text. It depends only on what the page shows, so a scan
    /// isn't read again after markups are saved in it or the file is renamed.
    var key: String {
        var hash = SHA256()
        hash.update(data: Data("1 \(page.rotationAngle) \(page.getBoxRect(.cropBox))".utf8))
        // The order in which a PDF lists its pictures can change when it is saved.
        let parts = streams.map { stream -> String in
            var format = CGPDFDataFormat.raw
            return SHA256.hash(data: CGPDFStreamCopyData(stream, &format).map { $0 as Data } ?? Data()).map { String(format: "%02x", $0) }.joined()
        }
        hash.update(data: Data(parts.sorted().joined().utf8))
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Reads text from pictures of pages with macOS's own text recognition. Nothing leaves the Mac.
actor ScanReader {
    static let shared = ScanReader()
    #if APP_TESTS
    static let folder = FileManager.default.temporaryDirectory.appending(path: "pdfx-test-scans-\(getpid())")
    private(set) var pagesRead = 0
    #else
    static let folder = URL.cachesDirectory.appending(path: "pdfx/ScanText")
    #endif

    /// Nil when cancelled.
    func lines(_ source: ScanSource, remember: Bool) -> [ScanLine]? {
        let file = remember ? Self.folder.appending(path: source.key + ".json") : nil
        if let file, let data = try? Data(contentsOf: file), let known = try? JSONDecoder().decode([ScanLine].self, from: data) { return known }
        guard let lines = read(source.page) else { return nil }
        #if APP_TESTS
        pagesRead += 1
        #endif
        if let file, let data = try? JSONEncoder().encode(lines) {
            try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? data.write(to: file, options: .atomic)
        }
        return lines
    }

    /// Deletes text read more than four months ago.
    func prune() {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where (fileDate(file) ?? .now).timeIntervalSinceNow < -120 * 86_400 { try? FileManager.default.removeItem(at: file) }
    }

    // Recognition shrinks a large picture and loses 6 to 8 pt text, so read a sheet in tiles.
    // They overlap by more than a long tag. Drawings also carry text that reads upward.
    private func read(_ page: CGPDFPage) -> [ScanLine]? {
        let size = page.shown(scale: 1).size
        guard size.width > 0, size.height > 0 else { return [] }
        let scale = min(200 / 72, (100_000_000 / (size.width * size.height)).squareRoot())
        let back = page.shown(scale: scale).transform.inverted()
        guard let context = page.grayImage(scale: scale), let image = context.makeImage(), let pixels = context.data else { return [] }
        let tile = 1600, step = 1400
        var result = [ScanLine]()
        for top in stride(from: 0, to: max(1, image.height - 200), by: step) {
            for left in stride(from: 0, to: max(1, image.width - 200), by: step) {
                if Task.isCancelled { return nil }
                let area = CGRect(x: left, y: top, width: min(tile, image.width - left), height: min(tile, image.height - top))
                guard hasInk(pixels, rowBytes: context.bytesPerRow, area), let piece = image.cropping(to: area) else { continue }
                // From the tile's corner to the page: the picture's rows run down, the page's run up.
                let corner = CGPoint(x: area.minX, y: CGFloat(image.height) - area.maxY)
                for upward in [false, true] {
                    result += autoreleasepool { recognize(piece, upward: upward) { $0.offsetBy(dx: corner.x, dy: corner.y).applying(back) } }
                }
            }
        }
        return result
    }

    private func hasInk(_ data: UnsafeMutableRawPointer, rowBytes: Int, _ area: CGRect) -> Bool {
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var dark = 0
        for y in stride(from: Int(area.minY), to: Int(area.maxY), by: 2) {
            for x in stride(from: Int(area.minX), to: Int(area.maxX), by: 2) where bytes[y * rowBytes + x] < 160 { dark += 1 }
            if dark > 12 { return true }
        }
        return false
    }

    private func recognize(_ image: CGImage, upward: Bool, place: (CGRect) -> CGRect) -> [ScanLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        // Correction turns tags such as "PNL-1A" into words.
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: image, orientation: upward ? .right : .up).perform([request])
        let width = CGFloat(image.width), height = CGFloat(image.height)
        return (request.results ?? []).compactMap { found in
            guard let best = found.topCandidates(1).first, best.confidence >= 0.3 else { return nil }
            var words = [ScanLine.Word]()
            for part in best.string.split(whereSeparator: \.isWhitespace) {
                guard let box = try? best.boundingBox(for: part.startIndex..<part.endIndex)?.boundingBox else { continue }
                let rect = upward
                    ? CGRect(x: width * (1 - box.maxY), y: height * box.minX, width: width * box.height, height: height * box.width)
                    : CGRect(x: width * box.minX, y: height * box.minY, width: width * box.width, height: height * box.height)
                words.append(.init(start: best.string.distance(from: best.string.startIndex, to: part.startIndex), length: part.count, rect: place(rect)))
            }
            return words.isEmpty ? nil : ScanLine(text: best.string, words: words)
        }
    }
}
