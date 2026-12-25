import PDFKit

enum FlattenedPDFExporter {
    // Stage privately before replacing the destination. PDFKit may still map the original file for lazy page reads.
    static func write(document: PDFDocument, to url: URL, flatten: Bool, normalizeText: Bool = false) throws {
        let stage = try PDFStaging(for: url)
        defer { stage.discard() }
        let staged = stage.file
        let options: [PDFDocumentWriteOption: Any] = flatten ? [.burnInAnnotationsOption: true] : [:]
        guard document.write(to: staged, withOptions: options) else { throw CocoaError(.fileWriteUnknown) }
        if normalizeText { try TextPDFCompatibility.normalize(staged) }
        guard let check = PDFDocument(url: staged), check.pageCount == document.pageCount,
              check.pageCount > 0, check.page(at: check.pageCount - 1) != nil else {
            throw CocoaError(.fileWriteUnknown)
        }
        try stage.commit(to: url)
    }
}
