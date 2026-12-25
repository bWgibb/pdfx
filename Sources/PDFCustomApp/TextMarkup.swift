import CoreText
import PDFKit
import PDFCustomCore
import SwiftUI

enum TextMarkup {
    // Match the PDFKit FreeText appearance when the inline editor closes.
    static let horizontalInset: CGFloat = 2
    static let faces = ["AvenirNext-Medium", "AvenirNext-DemiBold", "HelveticaNeue", "HelveticaNeue-Bold",
                        "IBMPlexSans", "IBMPlexSans-Bold", "IBMPlexSerif-Regular", "IBMPlexSerif-Bold", "Menlo-Regular", "Georgia"]

    // IBM Plex ships inside the app (SIL Open Font License, IBM-Plex-OFL.txt)
    // so every Mac offers it. A copy the user installed works the same way.
    static func registerBundledFonts(from directory: URL? = Bundle.main.resourceURL) {
        guard let directory, let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for url in files where url.pathExtension.lowercased() == "ttf" {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
    static func font(_ name: String?, size: CGFloat?) -> NSFont {
        let pts = min(144, max(6, size ?? 16))
        return NSFont(name: name ?? faces[0], size: pts) ?? .systemFont(ofSize: pts)
    }

    static func fitted(_ rect: CGRect, text: String, font: NSFont, on page: PDFPage, tip: CGPoint? = nil) -> CGRect {
        let crop = page.bounds(for: .cropBox)
        let w = min(crop.width, max(rect.width, 3 * font.pointSize))
        let h = min(crop.height, minimumHeight(text, font: font, width: w))
        let box = CGRect(x: rect.minX, y: rect.maxY - h, width: w, height: h)
        return placed(box, in: crop, clearOf: tip)
    }

    // Work in PDF coordinates, including non-zero crop origins. If clamping
    // would bury the arrow, choose the nearest side with room for a leader.
    static func placed(_ rect: CGRect, in crop: CGRect, clearOf tip: CGPoint?) -> CGRect {
        let w = min(crop.width, rect.width), h = min(crop.height, rect.height)
        let box = CGRect(x: min(max(crop.minX, rect.minX), crop.maxX - w),
                         y: min(max(crop.minY, rect.minY), crop.maxY - h), width: w, height: h)
        guard let tip else { return box }
        for gap: CGFloat in [18, 10, 1] {
            if !box.insetBy(dx: -gap, dy: -gap).contains(tip) { return box }
            let options = [
                box.offsetBy(dx: tip.x + gap - box.minX, dy: 0),
                box.offsetBy(dx: tip.x - gap - box.maxX, dy: 0),
                box.offsetBy(dx: 0, dy: tip.y + gap - box.minY),
                box.offsetBy(dx: 0, dy: tip.y - gap - box.maxY)
            ]
            if let best = options.filter({ crop.contains($0) }).min(by: {
                hypot($0.minX - box.minX, $0.minY - box.minY) < hypot($1.minX - box.minX, $1.minY - box.minY)
            }) { return best }
        }
        return box
    }

    // A leader belongs to a single gesture or text edit. Its fixed end
    // stays in page coordinates while the box moves around it.
    struct Leader {
        let arrow: PDFAnnotation
        let tip: CGPoint

        init?(_ box: PDFAnnotation) {
            guard box.type == "FreeText", let arrow = partner(box), arrow.type == "Line" else { return nil }
            self.init(arrow: arrow)
        }

        init(arrow: PDFAnnotation) {
            self.arrow = arrow
            tip = CGPoint(x: arrow.bounds.minX + arrow.endPoint.x, y: arrow.bounds.minY + arrow.endPoint.y)
        }

        @MainActor func move(to bounds: CGRect) {
            AnnotationToolController.updateDraftAnnotation(arrow, start: anchor(bounds, toward: tip), end: tip)
        }
    }

    // Persist the pair using each annotation's standard, unique PDF name.
    static func pair(box: PDFAnnotation, arrow: PDFAnnotation) {
        let id = UUID().uuidString
        box.setValue("pdfx-box-" + id, forAnnotationKey: .name)
        arrow.setValue("pdfx-tip-" + id, forAnnotationKey: .name)
    }

    static func partner(_ mark: PDFAnnotation) -> PDFAnnotation? {
        guard let name = mark.value(forAnnotationKey: .name) as? String,
              name.hasPrefix("pdfx-box-") || name.hasPrefix("pdfx-tip-") else { return nil }
        let other = (name.hasPrefix("pdfx-box-") ? "pdfx-tip-" : "pdfx-box-") + name.dropFirst(9)
        return mark.page?.annotations.first { ($0.value(forAnnotationKey: .name) as? String) == other }
    }

    // The leader starts at the midpoint of the box side nearest its tip.
    static func anchor(_ box: CGRect, toward tip: CGPoint) -> CGPoint {
        let sides = [CGPoint(x: box.minX, y: box.midY), CGPoint(x: box.maxX, y: box.midY),
                     CGPoint(x: box.midX, y: box.minY), CGPoint(x: box.midX, y: box.maxY)]
        return sides.min { hypot($0.x - tip.x, $0.y - tip.y) < hypot($1.x - tip.x, $1.y - tip.y) }!
    }

    // Smallest box that still shows all of the text at this width.
    static func minimumHeight(_ text: String, font: NSFont, width: CGFloat) -> CGFloat {
        let size = (text as NSString).boundingRect(with: NSSize(width: max(1, width - 2 * horizontalInset), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]).size
        return ceil(max(font.pointSize * 1.5, size.height) + 12)
    }

    @MainActor static func sync(_ box: PDFAnnotation) {
        guard let leader = Leader(box) else { return }
        leader.move(to: box.bounds)
        leader.arrow.color = box.fontColor ?? .black
        if let border = box.border, border.lineWidth > 0 { leader.arrow.border = border }
    }
}

struct FontControls: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var controller: PDFDocumentController
    let annotation: PDFAnnotation?
    private var font: NSFont {
        annotation?.font ?? TextMarkup.font(model.preferences.noteFace, size: model.preferences.noteSize)
    }

    private func choose(_ name: String, _ size: CGFloat) {
        let value = TextMarkup.font(name, size: size)
        if let annotation { controller.setNoteFont(annotation, font: value) }
        else {
            model.updatePreferences { $0.noteFace = name; $0.noteSize = value.pointSize }
            if let editor = controller.pdfView?.typingPreview {
                editor.changeFont(value)
            } else if let note = controller.selectedAnnotation, note.type == "FreeText" {
                controller.setNoteFont(note, font: value)
            }
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Menu {
                ForEach(TextMarkup.faces, id: \.self) { face in
                    let f = TextMarkup.font(face, size: font.pointSize)
                    Button(f.displayName ?? face) { choose(face, f.pointSize) }
                }
            } label: {
                Text(font.fontName == "AvenirNext-Medium" ? "Avenir Next" : (font.displayName ?? font.fontName)).lineLimit(1).frame(maxWidth: 110)
            }.frame(width: 122).help("Text font")
            Menu {
                ForEach([6, 8, 9, 10, 11, 12, 14, 16, 18, 20, 24, 28, 32, 36, 48, 60, 72, 96, 120, 144], id: \.self) { n in
                    Button("\(n) pt") { choose(font.fontName, CGFloat(n)) }
                }
            } label: { Text("\(Int(font.pointSize)) pt") }.frame(width: 64).help("Text size")
            Stepper("Size", value: Binding(get: { font.pointSize }, set: { choose(font.fontName, $0) }), in: 6...144, step: 1)
                .labelsHidden()
        }.controlSize(.small)
    }
}

// PDFKit always strokes a FreeText border in black, and its live border is
// measured in device pixels. A pdfx box keeps PDFKit's fill and text but
// draws the border band itself in the text colour. PDFKit records this
// drawing as the saved appearance, so other readers show the same border.
final class TextBoxAnnotation: PDFAnnotation {
    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard let width = border?.lineWidth, width > 0, bounds.width > 2 * width, bounds.height > 2 * width,
              (value(forAnnotationKey: .name) as? String)?.hasPrefix("pdfx-box-") == true else {
            super.draw(with: box, in: context)
            return
        }
        context.saveGState()
        context.clip(to: bounds.insetBy(dx: width, dy: width))
        super.draw(with: box, in: context)
        context.restoreGState()
        context.saveGState()
        let band = CGMutablePath()
        band.addRect(bounds)
        band.addRect(bounds.insetBy(dx: width, dy: width))
        context.addPath(band)
        context.setFillColor(color.cgColor)
        context.fillPath(using: .evenOdd)
        context.setStrokeColor((fontColor ?? .black).cgColor)
        context.setLineWidth(width)
        context.stroke(bounds.insetBy(dx: width / 2, dy: width / 2))
        context.restoreGState()
    }
}
