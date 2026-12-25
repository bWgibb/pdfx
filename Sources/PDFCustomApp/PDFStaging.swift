import Foundation

// A sandbox extension covers the selected URL, not arbitrary siblings.
// Foundation supplies a private directory on the destination volume.
struct PDFStaging {
    let directory: URL
    var file: URL { directory.appendingPathComponent("document.pdf") }

    init(for destination: URL) throws {
        directory = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                appropriateFor: destination, create: true)
    }

    func discard() { try? FileManager.default.removeItem(at: directory) }

    func commit(to destination: URL) throws {
        let files = FileManager.default
        if files.fileExists(atPath: destination.path) {
            _ = try files.replaceItemAt(destination, withItemAt: file)
        } else {
            try files.moveItem(at: file, to: destination)
        }
    }
}
