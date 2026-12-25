import AppKit
import PDFKit

/// What a form field holds. Check boxes and radio buttons use the state, the others the text.
struct FormValue: Equatable {
    var text: String?
    var state: Int

    init(_ field: PDFAnnotation) {
        // An empty field has no text at first, but "" once undo has cleared it.
        text = field.widgetFieldType == .button ? nil : field.widgetStringValue ?? ""
        state = field.buttonWidgetState.rawValue
    }

    func write(to field: PDFAnnotation) {
        if field.widgetFieldType == .button {
            if let state = PDFWidgetCellState(rawValue: state) { field.buttonWidgetState = state }
        } else {
            field.widgetStringValue = text ?? ""
        }
    }
}

// PDFKit fills in forms itself and tells no one that a value changed. Without this, a filled
// form counted as unchanged: closing the tab lost the entries without a prompt.
extension PDFDocumentController {
    typealias FormEntry = (field: PDFAnnotation, value: FormValue)

    /// The user clicked a field or started typing in one. Note every value before it changes.
    func formTouched() {
        guard let document, formEntries == nil else { return }
        formEntries = (0..<document.pageCount).flatMap { document.page(at: $0).map(Self.formFields) ?? [] }
        // Choice menus and radio groups change after the click that opens them.
        formTask = Task { [weak self, weak document] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(400))
                guard let self, let document, self.document === document else { return }
                syncForm()
            }
        }
    }

    private static func formFields(_ page: PDFPage) -> [FormEntry] {
        page.annotations.filter { $0.type == "Widget" }.map { ($0, FormValue($0)) }
    }

    /// Pages were duplicated, inserted or put back. Watch their fields too.
    func watchForms(on pages: [PDFPage]) {
        guard let formEntries else { return }
        let known = Set(formEntries.map { ObjectIdentifier($0.field) })
        self.formEntries = formEntries + pages.flatMap(Self.formFields).filter { !known.contains(ObjectIdentifier($0.field)) }
    }

    func forgetForm() {
        formTask?.cancel()
        formTask = nil
        formEntries = nil
        formStep = nil
        formEdited = false
    }

    /// Records any change to a field as an edit. Typing in one field is one undo step.
    func syncForm() {
        guard let entries = formEntries else { return }
        var before = [FormEntry]()
        for (i, entry) in entries.enumerated() {
            let now = FormValue(entry.field)
            guard now != entry.value else { continue }
            before.append(entry)
            formEntries?[i].value = now
        }
        let typing = liveViews.contains { $0.formEditor != nil }
        defer { if !typing { formStep = nil } }
        guard !before.isEmpty else { return }
        formEdited = true
        if typing, let step = formStep, step.revision == revision, revision != savedRevision,
           before.allSatisfy({ step.field === $0.field || step.field.fieldName == $0.field.fieldName }) {
            thumbnails?.invalidate(before[0].field.page)
            noteUnsavedChange()
            return
        }
        recordForm(before)
        formStep = typing ? (before[0].field, revision) : nil
    }

    private func recordForm(_ before: [FormEntry]) {
        recordEdit("Fill In Form", on: before.first?.field.page) { $0.applyForm(before) }
    }

    private func applyForm(_ values: [FormEntry]) {
        let now = values.map { (field: $0.field, value: FormValue($0.field)) }
        // Undoing an entry that was saved is an unsaved change to the form as well.
        formEdited = true
        for (field, value) in values {
            value.write(to: field)
            if let i = formEntries?.firstIndex(where: { $0.field === field }) { formEntries?[i].value = value }
            guard let page = field.page else { continue }
            for view in liveViews {
                view.updateFormEditor(of: field, on: page)
                view.annotationsChanged(on: page)
            }
        }
        recordForm(now)
    }
}

extension CustomPDFView {
    /// PDFKit's text editor for a form field, while it has the keyboard.
    var formEditor: NSTextView? {
        guard let editor = window?.firstResponder as? NSTextView, editor.isDescendant(of: self) else { return nil }
        var parent = editor.superview
        while let view = parent, view !== self {
            if view is MarkPreview { return nil }
            parent = view.superview
        }
        return editor
    }

    /// PDFKit leaves its text editor over the last field clicked, even after the keyboard goes
    /// elsewhere. Undo has to change the text there too, or the old text stays on screen.
    func updateFormEditor(of field: PDFAnnotation, on page: PDFPage) {
        guard page.document === document else { return }
        let middle = convert(CGPoint(x: field.bounds.midX, y: field.bounds.midY), from: page), text = field.widgetStringValue ?? ""
        for editor in fieldEditors where convert(editor.bounds, from: editor).contains(middle) && editor.string != text { editor.string = text }
    }

    var fieldEditors: [NSTextView] {
        func inside(_ view: NSView) -> [NSTextView] {
            view.subviews.flatMap { view in (view as? NSTextView).map { [$0] } ?? (view is MarkPreview ? [] : inside(view)) }
        }
        return documentView.map(inside) ?? []
    }

    func observeForms() {
        let center = NotificationCenter.default
        for name in [Notification.Name.PDFViewAnnotationHit, .PDFViewAnnotationWillHit] {
            center.removeObserver(self, name: name, object: self)
            if window != nil { center.addObserver(self, selector: #selector(annotationHit(_:)), name: name, object: self) }
        }
        for name in [NSText.didBeginEditingNotification, NSText.didChangeNotification, NSText.didEndEditingNotification] {
            center.removeObserver(self, name: name, object: nil)
            if window != nil { center.addObserver(self, selector: #selector(formTextChanged(_:)), name: name, object: nil) }
        }
    }

    @objc private func annotationHit(_ note: Notification) {
        guard (note.userInfo?["PDFAnnotationHit"] as? PDFAnnotation)?.type == "Widget" else { return }
        documentController?.formTouched()
    }

    @objc private func formTextChanged(_ note: Notification) {
        guard let editor = note.object as? NSTextView, editor === formEditor else { return }
        documentController?.formTouched()
        documentController?.syncForm()
    }

    /// Ends typing in a form field, so its value is in the PDF before a save or close.
    func finishFormField() {
        if formEditor != nil { window?.makeFirstResponder(self) }
        documentController?.syncForm()
        pdfKitUndo.removeAllActions()
    }
}
