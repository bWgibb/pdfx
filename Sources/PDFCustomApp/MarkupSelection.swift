import PDFKit

// Which markups the select tools pick up. V and M both select them; M also
// shows the inspector. Links, form fields and popups are never selected.
extension PDFAnnotation {
    /// pdfx's own markups plus the common ones other apps write (Bluebeam clouds
    /// are Polygons, ellipses are Circles, sticky notes are Text).
    static let selectableTypes: Set<String> = [
        "FreeText", "Highlight", "Line", "Ink", "Square", "Circle", "Polygon", "PolyLine",
        "Underline", "StrikeOut", "Squiggly", "Text", "Stamp", "Caret", "FileAttachment",
    ]
    /// PDFKit keeps these drawings relative to the bounds, so moving the bounds
    /// moves the whole mark. Polygon and PolyLine store page-space vertices that
    /// other readers redraw from, and text markups belong to their text, so
    /// those can be selected and deleted but not dragged.
    static let movableTypes: Set<String> = ["FreeText", "Highlight", "Line", "Ink", "Square", "Circle", "Stamp", "Text"]

    var isSelectableMarkup: Bool { Self.selectableTypes.contains(type ?? "") }
    var isMovableMarkup: Bool { Self.movableTypes.contains(type ?? "") }

    /// A highlight laid over text, as opposed to an area highlight on a drawing.
    /// Select Text selects it on a click and never drags it, wherever the press lands.
    var isTextHighlight: Bool {
        guard type == "Highlight", let page, page.numberOfCharacters > 0 else { return false }
        return !(page.selection(for: bounds)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// An outlined Square or Circle with no fill, which Select Text picks up
    /// only by its border so text inside it stays selectable.
    var isHollowShape: Bool {
        guard type == "Square" || type == "Circle" else { return false }
        return (interiorColor?.alphaComponent ?? 0) < 0.05
    }
}
