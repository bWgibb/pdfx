import AppKit
import PDFCustomCore
import PDFKit

extension AppTests {
    /// PDFKit acts on links and fields only in the key window, and no window is key while the
    /// Mac's screen is locked.
    private static let windowCountsAsKey: Void = {
        let answer: @convention(block) (AnyObject) -> Bool = { _ in true }
        if let method = class_getInstanceMethod(NSWindow.self, #selector(getter: NSWindow.isKeyWindow)) {
            method_setImplementation(method, imp_implementationWithBlock(answer))
        }
    }()

    /// Clicks a link or form field.
    static func tap(_ point: CGPoint, _ page: PDFPage, in view: CustomPDFView) async {
        _ = windowCountsAsKey
        guard let window = view.window else { return }
        let place = view.convert(view.convert(point, from: page), to: nil)
        func event(_ kind: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: kind, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        // A field's own text editor takes clicks itself once PDFKit has put it there.
        if let editor = window.contentView?.hitTest(place) as? NSTextView {
            window.makeFirstResponder(editor)
            return
        }
        view.mouseMoved(with: event(.mouseMoved))
        // PDFKit's page view passes a real press on to the PDF view, but drops a made-up one.
        // PDFKit then waits for the release inside mouseDown.
        NSApp.postEvent(event(.leftMouseUp), atStart: false)
        view.mouseDown(with: event(.leftMouseDown))
        view.mouseUp(with: event(.leftMouseUp))
        await pause(400)
    }

    /// Opens a file in a new tab and waits until it is on screen.
    static func show(_ url: URL, _ model: AppModel) async -> PDFDocumentController {
        model.open(url: url)
        await wait { !model.loading && model.controller.documentURL?.lastPathComponent == url.lastPathComponent && model.controller.pdfView?.window != nil }
        await pause(450)
        return model.controller
    }

    static func square(_ tab: PDFDocumentController, page: Int = 0, at point: CGPoint = CGPoint(x: 60, y: 120), text: String = "") {
        let mark = PDFAnnotation(bounds: CGRect(origin: point, size: CGSize(width: 80, height: 60)), forType: .square, withProperties: nil)
        AnnotationToolController.apply(style: AnnotationStyle(), to: mark)
        mark.contents = text
        tab.addAnnotation(mark, to: tab.document!.page(at: page)!, actionName: "Test mark")
    }

    static func squares(_ pdf: PDFDocument?, page: Int = 0) -> Int { pdf?.page(at: page)?.annotations.filter { $0.type == "Square" }.count ?? -1 }

    /// Replaces a file as a sync program does, with a later date.
    static func replace(_ url: URL, with data: Data, later seconds: Double) {
        try! data.write(to: url, options: .atomic)
        try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: seconds)], ofItemAtPath: url.path)
    }

    static func closeAlert(_ response: NSApplication.ModalResponse, during body: () -> Void) {
        let timer = Timer(timeInterval: 0.2, repeats: false) { _ in MainActor.assumeIsolated { NSApp.stopModal(withCode: response) } }
        RunLoop.main.add(timer, forMode: .modalPanel)
        body()
        timer.invalidate()
    }

    static func rawPDF(_ objects: [String]) -> Data {
        var bytes = Data("%PDF-1.7\n".utf8), table = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for (i, body) in objects.enumerated() {
            table += String(format: "%010d 00000 n \n", bytes.count)
            bytes.append(Data("\(i + 1) 0 obj\n\(body)\nendobj\n".utf8))
        }
        let start = bytes.count
        bytes.append(Data((table + "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(start)\n%%EOF\n").utf8))
        return bytes
    }

    /// A one-page PDF with a filled signature field. The signature value is a placeholder.
    static func signedFixture(_ url: URL) {
        let slot = "/ByteRange [0 0000000000 0000000000 0000000000]"
        var bytes = rawPDF(signedObjects(slot))
        let start = bytes.range(of: Data("/Contents <".utf8))!.upperBound - 1, end = start + 130
        let range = String(format: "/ByteRange [0 %010d %010d %010d]", start, end, bytes.count - end)
        bytes.replaceSubrange(bytes.range(of: Data(slot.utf8))!, with: Data(range.utf8))
        try! bytes.write(to: url)
    }

    static func signedObjects(_ range: String) -> [String] {
        ["<< /Type /Catalog /Pages 2 0 R /AcroForm << /SigFlags 3 /Fields [4 0 R] >> >>",
         "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
         "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Annots [4 0 R] >>",
         "<< /Type /Annot /Subtype /Widget /FT /Sig /T (Engineer) /F 132 /Rect [0 0 0 0] /P 3 0 R /V 5 0 R >>",
         "<< /Type /Sig /Filter /Adobe.PPKLite /SubFilter /adbe.pkcs7.detached \(range) /Contents <\(String(repeating: "00", count: 64))> >>"]
    }

    /// Damaged or hostile files can claim sizes that don't fit in a number.
    static func testHugeNumbers(_ dir: URL) {
        let url = dir.appendingPathComponent("Huge.pdf"), huge = Int.max
        try! rawPDF(signedObjects("/ByteRange [\(huge) \(huge) \(huge) \(huge)]")).write(to: url)
        check(PDFDocument(url: url).map { SignedPDF.isSigned($0, at: url) } != nil, "a signature with impossible offsets doesn't crash pdfx")
        try! rawPDF(["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
                     "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /XObject << /A 4 0 R >> >> >>",
                     "<< /Type /XObject /Subtype /Image /Width \(huge) /Height \(huge) /BitsPerComponent 1 /ColorSpace /DeviceGray /Length 1 >>\nstream\n0\nendstream"]).write(to: url)
        let source = PDFDocument(url: url)?.page(at: 0).flatMap { ScanSource($0) }
        check(source != nil && source?.key.isEmpty == false, "nor does a picture with an impossible size")
    }

    static func testSafety(_ model: AppModel, _ window: NSWindow, _ dir: URL) async {
        await testForms(model, window, dir)
        await testSigned(model, dir)
        await testFileChanges(model, window, dir)
        await testKeepingMarkups(model, dir)
        await testRecovery(model, dir)
        testHugeNumbers(dir)
    }

    static func testForms(_ model: AppModel, _ window: NSWindow, _ dir: URL) async {
        let url = dir.appendingPathComponent("Form.pdf")
        fixture(url, pages: 2)
        let made = PDFDocument(url: url)!
        let name = PDFAnnotation(bounds: CGRect(x: 60, y: 500, width: 200, height: 24), forType: .widget, withProperties: nil)
        name.widgetFieldType = .text
        name.fieldName = "name"
        name.font = .systemFont(ofSize: 14)
        let agree = PDFAnnotation(bounds: CGRect(x: 60, y: 450, width: 20, height: 20), forType: .widget, withProperties: nil)
        agree.widgetFieldType = .button
        agree.widgetControlType = .checkBoxControl
        agree.fieldName = "agree"
        agree.buttonWidgetStateString = "Yes"
        for field in [name, agree] { made.page(at: 0)!.addAnnotation(field) }
        check(made.write(to: url), "write form fixture")

        let tab = await show(url, model)
        guard let view = tab.pdfView, let page = tab.document?.page(at: 0),
              let text = page.annotations.first(where: { $0.fieldName == "name" }),
              let box = page.annotations.first(where: { $0.fieldName == "agree" }) else { check(false, "form opens"); return }
        check(!tab.isDirty, "a form opens unedited")
        await tap(CGPoint(x: 70, y: 460), page, in: view)
        tab.syncForm()
        check(box.buttonWidgetState == .onState, "clicking a check box ticks it")
        check(tab.isDirty, "a ticked box counts as an unsaved change")
        tab.documentUndo.undo()
        check(box.buttonWidgetState == .offState && !tab.isDirty, "undo clears the box")
        tab.documentUndo.redo()
        check(box.buttonWidgetState == .onState && tab.isDirty, "redo ticks it again")

        await tap(CGPoint(x: 120, y: 512), page, in: view)
        check(view.formEditor != nil, "clicking a text field starts typing in it")
        for letter in ["A", "d", "a"] { key(letter, window: window); await pause(30) }
        check(text.widgetStringValue == "Ada" && tab.isDirty, "typing fills in the field (\(text.widgetStringValue ?? "nil"))")
        func editorText() -> String? { view.fieldEditors.first?.string }
        view.finishTyping()
        check(window.firstResponder === view, "finishing leaves the field")
        tab.documentUndo.undo()
        check((text.widgetStringValue ?? "").isEmpty && editorText() == "" && box.buttonWidgetState == .onState, "one undo removes the typed word and leaves the box")
        await pause(700)
        check(tab.documentUndo.canRedo, "the next look at the form doesn't take the undo for a new entry")
        tab.documentUndo.redo()
        check(text.widgetStringValue == "Ada" && editorText() == "Ada", "redo restores the word")

        // The reported case: type, then drag into an email or save without leaving the field.
        await tap(CGPoint(x: 120, y: 512), page, in: view)
        (window.firstResponder as? NSTextView)?.insertText("Grace", replacementRange: NSRange(location: 0, length: 3))
        check(tab.fileForDrag() == url && !tab.isDirty, "dragging the file out saves the form first (\(tab.errorMessage ?? "no error"))")
        let saved = PDFDocument(url: url)?.page(at: 0)?.annotations ?? []
        check(saved.first { $0.fieldName == "name" }?.widgetStringValue == "Grace", "the attached file has the typed text (\(saved.first { $0.fieldName == "name" }?.widgetStringValue ?? "nil"), shown \(text.widgetStringValue ?? "nil"))")
        check(saved.first { $0.fieldName == "agree" }?.buttonWidgetState == .onState, "the attached file has the ticked box")

        tab.documentUndo.undo()
        check(tab.isDirty && !tab.editsAreOnlyMarkups, "undoing a saved entry is an unsaved change to the form")
        tab.documentUndo.redo()
        check(!tab.isDirty, "and redo returns to the saved form")

        await tap(CGPoint(x: 70, y: 460), page, in: view)
        closeAlert(.alertThirdButtonReturn) { model.close(tab) }
        check(model.tabs.contains(tab) && tab.isDirty, "closing a changed form asks first")
        tab.documentUndo.undo()

        // Fields on a page from another form. PDFKit keeps fields with the same name in step.
        let extra = dir.appendingPathComponent("Extra form.pdf")
        fixture(extra, pages: 1)
        let more = PDFDocument(url: extra)!
        let site = PDFAnnotation(bounds: CGRect(x: 60, y: 500, width: 200, height: 24), forType: .widget, withProperties: nil)
        site.widgetFieldType = .text
        site.fieldName = "site"
        more.page(at: 0)!.addAnnotation(site)
        more.write(to: extra)
        check(tab.formEntries != nil && tab.insertPages(from: [extra], after: 0), "insert a page from another form")
        let added = tab.document?.page(at: 1)?.annotations.first { $0.fieldName == "site" }
        tab.markSaved()
        added?.widgetStringValue = "Mill"
        await pause(700)
        check(added != nil && tab.isDirty, "an entry on the added page is an unsaved change")
        tab.documentUndo.undo()
        check((added?.widgetStringValue ?? "").isEmpty && !tab.isDirty, "and can be undone")
        tab.documentUndo.undo()
        check(tab.document?.pageCount == 2, "before the page itself")
        tab.markSaved()
        model.close(tab)
        await pause(300)
    }

    static func testSigned(_ model: AppModel, _ dir: URL) async {
        let url = dir.appendingPathComponent("Signed.pdf")
        signedFixture(url)
        let original = try! Data(contentsOf: url)
        let tab = await show(url, model)
        check(tab.isSigned, "a signed PDF is recognised")
        SignedPDF.questions = 0
        SignedPDF.answer = .cancel
        defer { SignedPDF.answer = nil }
        tab.save()
        check(SignedPDF.questions == 0 && (try! Data(contentsOf: url)) == original, "saving an unedited signed PDF leaves it alone")
        square(tab)
        tab.save()
        check(SignedPDF.questions == 1 && tab.isDirty && (try! Data(contentsOf: url)) == original, "saving over a signature asks, and Cancel keeps the file")
        check(tab.fileForDrag() == nil && tab.errorMessage != nil && (try! Data(contentsOf: url)) == original, "dragging an edited signed PDF never breaks the signature")
        tab.errorMessage = nil
        let copy = dir.appendingPathComponent("Signed-marked up.pdf")
        tab.save(to: copy)
        check(SignedPDF.questions == 1 && !tab.isDirty && squares(PDFDocument(url: copy)) == 1 && (try! Data(contentsOf: url)) == original,
              "Save As keeps the signed original and doesn't ask")
        check(!SignedPDF.isSigned(PDFDocument(url: copy)!, at: copy), "the copy's broken signature no longer counts")
        model.close(tab)
        await pause(300)

        let again = await show(url, model)
        square(again)
        SignedPDF.answer = .overwrite
        again.save()
        check(!again.isDirty && squares(PDFDocument(url: url)) == 1, "Save Anyway saves")
        square(again, at: CGPoint(x: 200, y: 120))
        again.save()
        check(SignedPDF.questions == 2 && !again.isDirty, "the warning appears once")
        model.close(again)
        await pause(300)
        let plain = dir.appendingPathComponent("Plain.pdf")
        fixture(plain, pages: 1)
        check(!SignedPDF.isSigned(PDFDocument(url: plain)!, at: plain), "an unsigned PDF isn't")
    }

    static func testFileChanges(_ model: AppModel, _ window: NSWindow, _ dir: URL) async {
        let url = dir.appendingPathComponent("Synced.pdf"), other = dir.appendingPathComponent("Synced-new.pdf")
        fixture(url, pages: 5)
        fixture(other, pages: 6)
        let old = try! Data(contentsOf: url), newer = try! Data(contentsOf: other)
        let tab = await show(url, model)
        await wait { tab.sourceDigest != nil }
        func isUpdated() -> Bool { if case .updated = tab.notice { true } else { false } }
        func conflict() -> FileUpdate? { if case .conflict(let update) = tab.notice { update } else { nil } }
        func missing() -> [CarriedMark]? { if case .missingMarkups(let marks, _) = tab.notice { marks } else { nil } }

        // Google Drive resets a file's date after it uploads it.
        let shown = tab.document
        try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 5)], ofItemAtPath: url.path)
        square(tab)
        tab.save()
        check(tab.errorMessage == nil && !tab.isDirty, "a new date with the same content doesn't block saving")
        check(tab.document === shown && tab.notice == nil, "or reload the page")

        tab.goToPage(index: 3)
        tab.actualSize()
        tab.scale(by: 1.6)
        await pause(300)
        let origin = tab.pdfView!.pdfScrollView!.contentView.bounds.origin
        replace(url, with: newer, later: 20)
        await wait { tab.document?.pageCount == 6 }
        await pause(500)
        check(tab.document?.pageCount == 6 && !tab.isDirty, "a file replaced on disk is shown without reopening")
        let now = tab.pdfView!.pdfScrollView!.contentView.bounds.origin
        check(tab.currentPageIndex == 3 && abs(tab.pdfView!.scaleFactor - 1.6) < 0.01 && hypot(now.x - origin.x, now.y - origin.y) < 2,
              "at the same page, zoom and position (\(tab.currentPageIndex), \(tab.pdfView!.scaleFactor))")
        check(missing()?.count == 1, "it says a saved markup isn't in the new version")
        await picture(window.contentView!, "file-updated")
        if let marks = missing() {
            tab.notice = nil
            tab.add(marks)
            check(squares(tab.document) == 1 && tab.isDirty, "and adds it back")
            tab.documentUndo.undo()
            check(squares(tab.document) == 0 && !tab.isDirty, "as one undo step")
        }

        square(tab, page: 1, text: "Mine")
        replace(url, with: old, later: 40)
        await wait { conflict() != nil }
        check(conflict() != nil && tab.document?.pageCount == 6 && tab.isDirty, "unsaved edits stay on screen when the file changes")
        tab.save()
        check(tab.errorMessage != nil && (try! Data(contentsOf: url)) == old, "saving can't overwrite the newer file")
        tab.errorMessage = nil
        await pause(200)
        if let update = conflict() {
            check(update.hasEveryPage && tab.editsAreOnlyMarkups, "the markups can move to the new version")
            tab.accept(update, keepingMarkups: true)
        }
        await pause(400)
        check(tab.document?.pageCount == 5 && squares(tab.document, page: 1) == 1 && tab.isDirty && tab.notice == nil, "Update and Keep My Markups moves them")
        tab.save()
        check(!tab.isDirty && tab.errorMessage == nil && squares(PDFDocument(url: url), page: 1) == 1 && PDFDocument(url: url)?.pageCount == 5,
              "and they save into the new version (\(tab.errorMessage ?? "no error"), \(squares(PDFDocument(url: url), page: 1)))")

        square(tab, page: 0)
        replace(url, with: newer, later: 60)
        await wait { conflict() != nil }
        if let update = conflict() { tab.accept(update, keepingMarkups: false) }
        await pause(300)
        check(tab.document?.pageCount == 6 && !tab.isDirty && squares(tab.document) == 0, "Discard Mine shows the new version")
        check(!Recovery.leftovers().contains { $0.entry.path == url.path }, "and drops the recovery copy")

        // Half-written files are left for the next look.
        replace(url, with: newer.prefix(newer.count / 3), later: 80)
        await pause(3500)
        check(tab.document?.pageCount == 6 && tab.errorMessage == nil, "a half-written file is ignored")
        replace(url, with: old, later: 100)
        await wait { tab.document?.pageCount == 5 }
        await pause(300)
        check(tab.document?.pageCount == 5 && (isUpdated() || missing() != nil), "until it is complete")
        try! FileManager.default.removeItem(at: url)
        await pause(2600)
        check(tab.document?.pageCount == 5 && tab.errorMessage == nil, "a deleted file stays open")
        model.close(tab)
        await pause(300)
    }

    /// Edits to markups that the file already had, when another program then rewrites the file.
    static func testKeepingMarkups(_ model: AppModel, _ dir: URL) async {
        let url = dir.appendingPathComponent("Shared.pdf")
        fixture(url, pages: 3)
        let places = [60, 160, 260, 360].map { CGPoint(x: $0, y: 120) }, moved = CGRect(x: 160, y: 300, width: 80, height: 60)
        let tab = await show(url, model)
        for place in places { square(tab, at: place) }
        tab.save()
        await wait { tab.sourceDigest != nil }
        func conflict(_ tab: PDFDocumentController) -> FileUpdate? { if case .conflict(let update) = tab.notice { update } else { nil } }
        /// The other program keeps every markup and adds a page.
        func rewrite(later: Double) {
            let pdf = PDFDocument(url: url)!
            pdf.insert(PDFPage(), at: pdf.pageCount)
            replace(url, with: pdf.dataRepresentation()!, later: later)
        }
        func marks(_ pdf: PDFDocument?) -> [PDFAnnotation] { (pdf?.page(at: 0)?.annotations ?? []).filter { $0.type == "Square" } }
        func at(_ point: CGPoint, _ pdf: PDFDocument?) -> [PDFAnnotation] { marks(pdf).filter { hypot($0.bounds.minX - point.x, $0.bounds.minY - point.y) < 1 } }
        func isGreen(_ mark: PDFAnnotation?) -> Bool {
            guard let c = mark?.color.usingColorSpace(.sRGB) else { return false }
            return c.greenComponent > 0.9 && c.redComponent < 0.1 && mark?.border?.lineWidth == 7
        }
        var green = AnnotationStyle()
        green.color = RGBAColor(red: 0, green: 1, blue: 0)
        green.lineWidth = 7
        func restyle(_ tab: PDFDocumentController, _ mark: PDFAnnotation) {
            tab.selectedAnnotation = mark
            let old = AnnotationToolController.style(from: mark, fallback: tab.annotationStyle)
            AnnotationToolController.apply(style: green, to: mark)
            tab.registerStyleChange(for: mark, from: old)
        }
        guard let page = tab.document?.page(at: 0), let first = at(places[0], tab.document).first, let second = at(places[1], tab.document).first,
              let third = at(places[2], tab.document).first else { check(false, "shared markups"); return }
        restyle(tab, first)
        tab.selectedAnnotation = second
        let before = second.bounds
        second.bounds = moved
        tab.registerBoundsChange(for: second, from: before, to: moved)
        tab.selectedAnnotation = third
        tab.removeAnnotation(third, from: page, actionName: "Delete Annotation")
        check(tab.isDirty && marks(tab.document).count == 3, "one markup restyled, one moved, one deleted, one untouched")
        rewrite(later: 20)
        await wait { conflict(tab) != nil }
        if let update = conflict(tab) { tab.accept(update, keepingMarkups: true) } else { check(false, "conflict") }
        await pause(400)
        func isKept(_ pdf: PDFDocument?) -> Bool {
            marks(pdf).count == 3 && isGreen(at(places[0], pdf).first) && at(places[1], pdf).isEmpty && at(moved.origin, pdf).count == 1
                && at(places[2], pdf).isEmpty && at(places[3], pdf).count == 1 && !isGreen(at(places[3], pdf).first)
        }
        check(tab.document?.pageCount == 4 && isKept(tab.document), "the new version gets the restyle, the move and the deletion, with no duplicates (\(marks(tab.document).map(\.bounds)))")
        tab.documentUndo.undo()
        check(marks(tab.document).count == 4 && places.allSatisfy { at($0, tab.document).count == 1 } && !tab.isDirty, "one undo shows the new version as it was")
        tab.documentUndo.redo()
        tab.save()
        check(!tab.isDirty && tab.errorMessage == nil && isKept(PDFDocument(url: url)), "and the edits save into it (\(tab.errorMessage ?? "no error"))")

        // Undo reaches back past the save.
        await wait { tab.sourceDigest != nil }
        tab.documentUndo.undo()
        rewrite(later: 40)
        await wait { conflict(tab) != nil }
        if let update = conflict(tab) { tab.accept(update, keepingMarkups: true) } else { check(false, "second conflict") }
        await pause(400)
        check(marks(tab.document).count == 4 && places.allSatisfy { at($0, tab.document).count == 1 } && !isGreen(at(places[0], tab.document).first),
              "an undo of saved edits moves over too (\(marks(tab.document).map(\.bounds)))")
        tab.save()
        await wait { tab.sourceDigest != nil }

        // The message can be closed, and the user can go on marking up.
        square(tab, at: moved.origin)
        let shorter = dir.appendingPathComponent("Shorter.pdf")
        fixture(shorter, pages: 2)
        replace(url, with: try! Data(contentsOf: shorter), later: 60)
        await wait { conflict(tab) != nil }
        tab.notice = nil
        await pause(3500)
        check(tab.notice == nil, "a closed message stays closed")
        tab.save()
        tab.errorMessage = nil
        await wait { conflict(tab) != nil }
        check(conflict(tab)?.hasEveryPage == true, "until saving fails, which brings the choices back")
        square(tab, page: 4)
        if let update = conflict(tab) { tab.accept(update, keepingMarkups: true) }
        check(tab.document?.pageCount == 5 && squares(tab.document, page: 4) == 1 && tab.isDirty && conflict(tab)?.hasEveryPage == false,
              "a markup on a page the new version lacks is never dropped")
        tab.notice = nil
        tab.markSaved()
        model.close(tab)
        await pause(300)

        // The same after a crash, where the edits come back from a recovery copy.
        try? FileManager.default.removeItem(at: Recovery.folder)
        fixture(url, pages: 3)
        let crashed = await show(url, model)
        for place in places { square(crashed, at: place) }
        crashed.save()
        await wait { crashed.sourceDigest != nil }
        guard let page = crashed.document?.page(at: 0), let first = at(places[0], crashed.document).first,
              let third = at(places[2], crashed.document).first else { check(false, "crash markups"); return }
        restyle(crashed, first)
        crashed.removeAnnotation(third, from: page, actionName: "Delete Annotation")
        crashed.recoveryStale = true
        crashed.writeRecoveryCopy()
        await crashed.recoveryWrite?.value
        let next = AppModel()
        next.restoreSession(openingFile: false)
        let back = next.controller
        check(back.isDirty && marks(back.document).count == 3, "recovered edits to saved markups")
        rewrite(later: 80)
        back.checkForFileChange()
        await wait { conflict(back) != nil }
        if let update = conflict(back) { back.accept(update, keepingMarkups: true) } else { check(false, "recovered conflict") }
        check(back.document?.pageCount == 4 && marks(back.document).count == 3 && isGreen(at(places[0], back.document).first) && at(places[2], back.document).isEmpty,
              "move to a newer version as well (\(marks(back.document).map(\.bounds)))")
        next.sessionReady = false
        back.markSaved()
        crashed.markSaved()
        model.close(crashed)
        await pause(300)
    }

    static func testRecovery(_ model: AppModel, _ dir: URL) async {
        let url = dir.appendingPathComponent("Crash.pdf")
        fixture(url, pages: 4)
        try? FileManager.default.removeItem(at: Recovery.folder)
        let quiet = Recovery.quiet
        Recovery.quiet = { 0 }
        defer { Recovery.quiet = quiet }
        let tab = await show(url, model)
        tab.goToPage(index: 2)
        square(tab, page: 2, text: "Unsaved")
        await pause(1400)
        check(Recovery.leftovers().isEmpty, "no recovery copy while the user is busy")
        Recovery.quiet = { 60 }
        await wait { !Recovery.leftovers().isEmpty }
        await tab.recoveryWrite?.value
        let left = Recovery.leftovers()
        check(left.count == 1 && left.first?.entry.path == url.path && left.first?.entry.page == 2, "a pause writes a recovery copy")
        check(squares(left.first.flatMap { Recovery.document($0.id) }, page: 2) == 1 && squares(PDFDocument(url: url), page: 2) == 0, "it holds the markup and the file is untouched")
        tab.documentUndo.undo()
        check(!tab.isDirty && Recovery.leftovers().isEmpty, "undoing every edit deletes it")
        tab.documentUndo.redo()
        await wait { !Recovery.leftovers().isEmpty }
        await tab.recoveryWrite?.value

        // A second model stands in for the next launch.
        let next = AppModel()
        next.restoreSession(openingFile: false)
        let back = next.controller
        check(back.documentURL?.path == url.path && back.isDirty && squares(back.document, page: 2) == 1, "the next launch brings the edits back")
        if case .recovered = back.notice { check(true, "and says so") } else { check(false, "and says so") }
        check(back.savedView(slot: 0).page == 2, "on the page being read")
        back.save()
        check(!back.isDirty && back.errorMessage == nil && squares(PDFDocument(url: url), page: 2) == 1, "saving puts them in the original file")
        check(Recovery.leftovers().isEmpty, "and deletes the recovery copy")
        next.sessionReady = false
        await wait { tab.sourceDate == fileDate(url) || tab.notice != nil }
        tab.markSaved()
        model.close(tab)
        await pause(300)
        // Another running pdfx keeps its own copies.
        let id = UUID(), place = Recovery.place(id)
        try! FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let gone = Recovery.Entry(path: url.path, date: nil, page: 0, saved: Date(), process: 999_999, onlyMarkups: true)
        try! JSONEncoder().encode(gone).write(to: place.appending(path: "about.json"))
        check(Recovery.leftovers().count == 1, "a copy from a stopped pdfx is offered")
        check(PDFDocumentController(preferences: model.preferences).openRecovered(id, gone) == false, "a copy without its PDF is skipped")
        try! FileManager.default.removeItem(at: place.appending(path: "about.json"))
        _ = Recovery.leftovers()
        check(FileManager.default.fileExists(atPath: place.path), "a copy being written is left alone")
        try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -100_000)], ofItemAtPath: place.path)
        _ = Recovery.leftovers()
        check(!FileManager.default.fileExists(atPath: place.path), "and one that was never finished goes after a day")
    }
}
