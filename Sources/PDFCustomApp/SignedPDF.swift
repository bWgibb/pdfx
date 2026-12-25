import AppKit
import PDFKit

/// Finds digital signatures. Saving a markup rewrites the file, which breaks them.
enum SignedPDF {
    static func isSigned(_ document: PDFDocument, at url: URL?) -> Bool {
        guard let catalog = document.documentRef?.catalog else { return false }
        var form: CGPDFDictionaryRef?, fields: CGPDFArrayRef?
        guard CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form), let form,
              CGPDFDictionaryGetArray(form, "Fields", &fields), let fields else { return false }
        // Damaged files can nest fields in a loop.
        var left = 20_000
        func signed(_ fields: CGPDFArrayRef, inherited: Bool, depth: Int) -> Bool {
            guard depth < 32 else { return false }
            for i in 0..<CGPDFArrayGetCount(fields) {
                left -= 1
                guard left > 0 else { return false }
                var field: CGPDFDictionaryRef?
                guard CGPDFArrayGetDictionary(fields, i, &field), let field else { continue }
                var type: UnsafePointer<CChar>?, value: CGPDFDictionaryRef?, kids: CGPDFArrayRef?
                let isSignature = CGPDFDictionaryGetName(field, "FT", &type) ? type.map { String(cString: $0) } == "Sig" : inherited
                if isSignature, CGPDFDictionaryGetDictionary(field, "V", &value), let value, inPlace(value, url) { return true }
                if CGPDFDictionaryGetArray(field, "Kids", &kids), let kids,
                   signed(kids, inherited: isSignature, depth: depth + 1) { return true }
            }
            return false
        }
        return signed(fields, inherited: false, depth: 0)
    }

    /// A copy saved by pdfx keeps the signature's entry although it is broken. A working one says
    /// which bytes it covers, and its own value starts right after the first of them.
    private static func inPlace(_ signature: CGPDFDictionaryRef, _ url: URL?) -> Bool {
        var range: CGPDFArrayRef?, start: CGPDFInteger = 0, length: CGPDFInteger = 0
        guard let url, CGPDFDictionaryGetArray(signature, "ByteRange", &range), let range,
              CGPDFArrayGetInteger(range, 0, &start), CGPDFArrayGetInteger(range, 1, &length), start >= 0, length > 0,
              case let (offset, tooBig) = start.addingReportingOverflow(length), !tooBig,
              let file = try? FileHandle(forReadingFrom: url) else { return true }
        defer { try? file.close() }
        do {
            try file.seek(toOffset: UInt64(offset))
            return try file.read(upToCount: 1) == Data("<".utf8)
        } catch { return true }
    }

    enum Choice { case copy, overwrite, cancel }

    #if APP_TESTS
    @MainActor static var answer: Choice?
    @MainActor static var questions = 0
    #endif

    @MainActor static func askBeforeSaving(_ name: String) -> Choice {
        #if APP_TESTS
        questions += 1
        if let answer { return answer }
        #endif
        let alert = NSAlert()
        alert.messageText = "“\(name)” is digitally signed"
        alert.informativeText = "Saving your changes here breaks the signature, so other people will see it as invalid. Save a copy to keep the signed original as it is."
        alert.addButton(withTitle: "Save a Copy…")
        alert.addButton(withTitle: "Save Anyway")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        return switch alert.runModal() {
        case .alertFirstButtonReturn: .copy
        case .alertSecondButtonReturn: .overwrite
        default: .cancel
        }
    }
}
