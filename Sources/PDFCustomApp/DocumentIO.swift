import AppKit
import PDFCustomCore
import PDFKit

// Transfer each freshly opened document once. All subsequent PDFKit access is on the main actor.
func loadPDF(_ url: URL) async -> sending PDFDocument? {
    guard !Task.isCancelled, url.isFileURL, let pdf = PDFDocument(url: url) else { return nil }
    if !pdf.isLocked { _ = pdf.pageCount }
    return pdf
}

extension PDFDocumentController {
    func open(url: URL) {
        if documentURL?.resolvingSymlinksInPath() == url.resolvingSymlinksInPath(), isDirty {
            openTask?.cancel()
            isOpening = false
            focusViewer()
            return
        }
        openTask?.cancel()
        isOpening = true
        errorMessage = nil
        openTask = Task { [weak self] in
            // Read the date first, so a change during loading shows up as a later one.
            let date = fileDate(url)
            let candidate = await loadPDF(url)
            guard let self, !Task.isCancelled else { return }
            isOpening = false
            guard let pdf = candidate else {
                fail("Couldn’t open “\(url.lastPathComponent)”. Check that it’s a readable PDF and is available on this Mac.")
                return
            }
            if pdf.isLocked && !unlock(pdf, name: url.lastPathComponent) { return }
            guard pdf.pageCount > 0, let page = pdf.page(at: 0), !page.bounds(for: .cropBox).isEmpty else {
                fail("“\(url.lastPathComponent)” has no readable pages.")
                return
            }
            guard confirmSaveBeforeDestructiveAction(), !Task.isCancelled else { return }
            documentURL = url
            begin(pdf, at: owner?.session.page(for: url))
            sourceDate = date
            noteFileContents()
            owner?.noteSession()
            noteRecent(url)
        }
    }

    private func unlock(_ pdf: PDFDocument, name: String) -> Bool {
        let prompt = NSAlert()
        prompt.messageText = "Enter the password for “\(name)”"
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        prompt.accessoryView = field
        prompt.window.initialFirstResponder = field
        prompt.addButton(withTitle: "Unlock")
        prompt.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        while prompt.runModal() == .alertFirstButtonReturn {
            if pdf.unlock(withPassword: field.stringValue) { return true }
            prompt.informativeText = "Incorrect password. Try again."
            field.stringValue = ""
        }
        return false
    }

    /// A tab from last time says so in its own space instead of with an alert.
    private func fail(_ message: String) {
        if isDeferred { loadFailure = message } else { errorMessage = message }
    }

    private func noteRecent(_ url: URL) {
        guard comparison == nil else { return }
        #if !APP_TESTS
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        #endif
    }

    private func modificationDate(_ url: URL) -> Date? { fileDate(url) }

    func save() {
        pdfView?.finishTyping()
        if !pendingRemovals.isEmpty { chooseDestination(flatten: false); return }
        guard let url = documentURL else { return }
        if comparison != nil { chooseDestination(flatten: false); return }
        // Saving a signed file breaks its signature, so never do it for nothing.
        if isSigned && !isDirty { return }
        save(to: url)
    }

    func save(to url: URL, flatten: Bool = false) {
        guard let document else { return }
        pdfView?.finishTyping()
        pdfView?.cancelGesture()
        let destination = url.resolvingSymlinksInPath()
        if let other = owner?.tab(for: destination), other !== self {
            errorMessage = "That file is open in another tab. Choose a different filename."
            return
        }
        let sameFile = destination.standardizedFileURL == documentURL?.resolvingSymlinksInPath().standardizedFileURL
        if !pendingRemovals.isEmpty, let source = documentURL,
           let sourceID = try? source.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
           let destID = try? destination.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
           sourceID.isEqual(destID) {
            errorMessage = "The copy must use a different file from the original."
            return
        }
        if sameFile && !pendingRemovals.isEmpty {
            errorMessage = "Choose a new file for the image-only copy. The original must stay separate."
            return
        }
        // The comparison's own file is deleted as soon as it is saved under a name.
        if sameFile && comparison != nil {
            errorMessage = "This comparison isn’t saved yet. Use Save As to keep it with your markups. Then you can drag it into an email."
            return
        }
        if sameFile && (flatten || !fileIsUnchanged(destination)) {
            errorMessage = flatten ? "Choose a different file for the flattened copy." :
                "This file changed on disk. Use Save As to keep both versions."
            if !flatten {
                // Bring the choices back if the user closed that message.
                if case .conflict = notice {} else { noticedDate = nil }
                checkForFileChange()
            }
            return
        }
        if document.isEncrypted {
            errorMessage = "This PDF is encrypted. Saving could remove its protection. Open an unencrypted copy to edit it."
            return
        }
        if sameFile && isSigned {
            switch SignedPDF.askBeforeSaving(url.lastPathComponent) {
            case .copy: chooseDestination(flatten: false); return
            case .cancel: return
            case .overwrite: break
            }
        }
        do {
            if !pendingRemovals.isEmpty {
                let copy = try RemovalExporter.write(document, marks: pendingRemovals, to: destination)
                let index = currentPageIndex
                resetSearch()
                document.delegate = nil
                pdfView?.clearFadeStrokes()
                documentUndo.removeAllActions()
                selectedAnnotation = nil
                pendingRemovals = []
                hasEditedText = false
                forgetForm()
                notice = nil
                isSigned = false
                leaveComparison()
                documentURL = destination
                sourceDate = modificationDate(destination)
                self.document = copy
                copy.delegate = self
                markSaved()
                noteFileContents()
                if pdfView != nil {
                    reattachViewers()
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.document === copy else { return }
                        goToPage(index: index)
                    }
                }
                setToolMode(.selectText)
                noteRecent(destination)
                return
            }
            try FlattenedPDFExporter.write(document: document, to: destination, flatten: flatten, normalizeText: hasEditedText)
            if !flatten {
                documentURL = url
                sourceDate = modificationDate(destination)
                notice = nil
                // The file just written no longer has a valid signature to protect.
                isSigned = false
                formEdited = false
                leaveComparison()
                markSaved()
                noteFileContents()
                owner?.noteSession()
                noteRecent(url)
            }
        } catch {
            errorMessage = "Couldn’t save “\(url.lastPathComponent)”. \(error.localizedDescription)"
        }
    }

    func saveAsWithPanel() { chooseDestination(flatten: false) }
    func exportFlattenedWithPanel() { chooseDestination(flatten: true) }

    private func chooseDestination(flatten: Bool) {
        guard let documentURL else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        let removing = !pendingRemovals.isEmpty
        if removing {
            panel.title = "Apply removals and save a copy"
            panel.message = "This permanently applies the marked areas to a new PDF. All pages become images. Text search, links, forms and editable markups are lost in the copy. The original stays unchanged."
            panel.prompt = "Save Copy"
        }
        let suffix = removing ? "-redacted.pdf" : (flatten ? "-flattened.pdf" : isSigned ? "-marked up.pdf" : ".pdf")
        panel.nameFieldStringValue = documentURL.deletingPathExtension().lastPathComponent + suffix
        if panel.runModal() == .OK, let url = panel.url { save(to: url, flatten: flatten) }
    }
}
