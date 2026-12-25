import AppKit
import PDFKit

/// Copies of PDFs with unsaved edits, so a crash or power loss doesn't take the edits with it.
/// A copy is deleted as soon as its edits are saved, undone or discarded.
@MainActor enum Recovery {
    #if APP_TESTS
    static var folder = FileManager.default.temporaryDirectory.appending(path: "pdfx-test-recovery-\(getpid())")
    #else
    static var folder = URL.applicationSupportDirectory.appending(path: "pdfx/Recovery")
    #endif
    /// Seconds since the user last touched the keyboard, mouse or trackpad.
    static var quiet: () -> Double = {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    struct Entry: Codable {
        let path: String
        let date: Date?
        let page: Int
        let saved: Date
        let process: Int32
        /// Whether the edits can move to a newer version of the file.
        let onlyMarkups: Bool
    }

    static func place(_ id: UUID) -> URL { folder.appending(path: id.uuidString) }

    /// Edits left by a pdfx that is no longer running, oldest first.
    static func leftovers() -> [(id: UUID, entry: Entry)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap { name -> (id: UUID, entry: Entry)? in
            guard let id = UUID(uuidString: name) else { return nil }
            // Stopped before its first copy was finished, so there is nothing to bring back.
            if !FileManager.default.fileExists(atPath: place(id).appending(path: "about.json").path),
               let date = fileDate(place(id)), date.timeIntervalSinceNow < -86_400 { remove(id); return nil }
            guard let data = try? Data(contentsOf: place(id).appending(path: "about.json")),
                  let entry = try? JSONDecoder().decode(Entry.self, from: data) else { return nil }
            if entry.process != getpid(), let app = NSRunningApplication(processIdentifier: entry.process),
               app.bundleIdentifier == Bundle.main.bundleIdentifier { return nil }
            return (id, entry)
        }.sorted { $0.entry.saved < $1.entry.saved }
    }

    static func document(_ id: UUID) -> PDFDocument? {
        // Read it whole, because the copy is replaced and deleted while the PDF is open.
        (try? Data(contentsOf: place(id).appending(path: "document.pdf"))).flatMap(PDFDocument.init(data:))
    }

    static func remove(_ id: UUID) { try? FileManager.default.removeItem(at: place(id)) }
}

/// Puts a finished copy in place. A crash part-way leaves the previous copy.
private func store(_ staged: URL, in folder: URL, about: Data, repairText: Bool) -> Bool {
    do {
        if repairText { try TextPDFCompatibility.normalize(staged) }
        let files = FileManager.default, copy = folder.appending(path: "document.pdf")
        if files.fileExists(atPath: copy.path) { _ = try files.replaceItemAt(copy, withItemAt: staged) }
        else { try files.moveItem(at: staged, to: copy) }
        try about.write(to: folder.appending(path: "about.json"), options: .atomic)
        return true
    } catch { return false }
}

extension PDFDocumentController {
    /// PDFKit writes on the main thread, so wait for a pause in the work. A PDF that takes
    /// long to write waits for a longer one.
    func noteUnsavedChange() {
        recoveryStale = true
        guard recoveryTask == nil else { return }
        let began = Date()
        recoveryTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, isDirty, recoveryStale else { break }
                let slow = recoveryCost > 0.5
                let wait = slow ? 20.0 : 3.0
                let overdue = -began.timeIntervalSinceNow > (slow ? 300 : 60)
                guard Recovery.quiet() >= (overdue ? 1 : wait), !isBusy else { continue }
                writeRecoveryCopy()
                break
            }
            self?.recoveryTask = nil
        }
    }

    private var isBusy: Bool {
        NSEvent.pressedMouseButtons != 0 || liveViews.contains { $0.typingPreview != nil }
    }

    func writeRecoveryCopy() {
        guard isDirty, recoveryStale, comparison == nil, let document, !document.isEncrypted, let url = documentURL else { return }
        recoveryStale = false
        let id = recoveryID, folder = Recovery.place(id), staged = folder.appending(path: "next.pdf")
        let entry = Recovery.Entry(path: url.path, date: sourceDate, page: currentPageIndex, saved: Date(), process: getpid(), onlyMarkups: editsAreOnlyMarkups)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil,
              let about = try? JSONEncoder().encode(entry) else { return }
        let start = Date()
        guard document.write(to: staged) else { return }
        recoveryCost = -start.timeIntervalSinceNow
        let repair = hasEditedText
        recoveryWrite = Task { [weak self] in
            _ = await Task.detached(priority: .utility) { store(staged, in: folder, about: about, repairText: repair) }.value
            // The edits may have been saved or undone meanwhile.
            if self?.isDirty != true || self?.recoveryID != id { Recovery.remove(id) }
        }
    }

    func dropRecoveryCopy() {
        recoveryTask?.cancel()
        recoveryTask = nil
        recoveryStale = false
        Recovery.remove(recoveryID)
    }

    /// Shows edits from a recovery copy as unsaved changes to the original file.
    func openRecovered(_ id: UUID, _ entry: Recovery.Entry) -> Bool {
        guard let pdf = Recovery.document(id), pdf.pageCount > 0 else { return false }
        documentURL = URL(fileURLWithPath: entry.path)
        begin(pdf, at: entry.page)
        sourceDate = entry.date
        let original = PDFDocument(url: URL(fileURLWithPath: entry.path))
        isSigned = original.map { SignedPDF.isSigned($0, at: documentURL) } ?? false
        recoveryID = id
        hasEditedText = true
        for index in 0..<pdf.pageCount {
            pendingRemovals += (pdf.page(at: index)?.annotations ?? []).filter { $0.removalColor != nil }
        }
        formEdited = !entry.onlyMarkups
        markUnsaved()
        // Pages may have been rearranged, so nothing here can be matched to the file by position.
        if original?.pageCount != pdf.pageCount { restructuredDocument = pdf }
        else if let original, fileDate(URL(fileURLWithPath: entry.path)) == entry.date { noteSavedMarks(from: original) }
        notice = .recovered(entry.saved)
        return true
    }

    func discardRecovered() {
        guard let url = documentURL else { return }
        markSaved()
        notice = nil
        open(url: url)
    }
}
