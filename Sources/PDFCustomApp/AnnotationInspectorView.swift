import AppKit
import PDFCustomCore
import SwiftUI

struct AnnotationInspectorView: View {
    @ObservedObject var controller: PDFDocumentController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Annotation")
                .font(.headline)

            if let selected = controller.selectedAnnotation, selected.removalColor == nil {
                controls
            } else {
                Text(controller.selectedAnnotation == nil
                     ? "Click a markup to select it. Drag it to move it, or press Delete to remove it."
                     : "Redaction mark selected. Press Delete to remove it.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor))
        .onChange(of: controller.selectedAnnotation, initial: true) { _, _ in loadSelectedStyle() }
    }

    @ViewBuilder private var controls: some View {
        if let annotation = controller.selectedAnnotation, annotation.type == "FreeText" {
            FontControls(controller: controller, annotation: annotation)
            HStack {
                Text("Width")
                Slider(value: Binding(get: { annotation.bounds.width }, set: { value in
                    guard let font = annotation.font else { return }
                    controller.setNoteFont(annotation, font: font, width: value)
                }), in: 48...max(49, annotation.page?.bounds(for: .cropBox).width ?? 612))
                Text("\(Int(annotation.bounds.width)) pt").monospacedDigit()
            }
            TextField("Text", text: Binding(
                get: { annotation.contents ?? "" },
                set: { controller.updateNote(annotation, text: $0) }
            ), axis: .vertical)
            .lineLimit(1...5)
            .textFieldStyle(.roundedBorder)
            .onSubmit { controller.focusViewer() }
        }

        ColorPicker(controller.selectedAnnotation?.type == "FreeText" ? "Text colour" : "Stroke", selection: Binding(
            get: { Color(rgba: controller.annotationStyle.color) },
            set: { controller.annotationStyle.color = RGBAColor(nsColor: NSColor($0)); applyStyle() }
        ))

        if controller.selectedAnnotation?.type != "FreeText" {
            ColorPicker("Fill", selection: Binding(
            get: { Color(rgba: controller.annotationStyle.interiorColor) },
            set: { controller.annotationStyle.interiorColor = RGBAColor(nsColor: NSColor($0)); applyStyle() }
            ))
        }

        VStack(alignment: .leading) {
            Text("Opacity")
            Slider(value: Binding(
                get: { controller.annotationStyle.opacity },
                set: { controller.annotationStyle.opacity = $0; applyStyle() }
            ), in: 0.1...1)
        }

        VStack(alignment: .leading) {
            Text("Line Width")
            Slider(value: Binding(
                get: { controller.annotationStyle.lineWidth },
                set: { controller.annotationStyle.lineWidth = $0; applyStyle() }
            ), in: 0...12, step: 0.5)
        }

        TextField("Author", text: Binding(
            get: { controller.annotationStyle.author },
            set: { controller.annotationStyle.author = $0; applyStyle() }
        ))
        .textFieldStyle(.roundedBorder)

        Divider()

        Button(role: .destructive) {
            AnnotationToolController.deleteSelectedAnnotation(controller: controller)
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    private func loadSelectedStyle() {
        guard let annotation = controller.selectedAnnotation else { return }
        controller.annotationStyle = AnnotationToolController.style(from: annotation, fallback: controller.preferences.annotationStyle)
    }

    private func applyStyle() {
        guard let annotation = controller.selectedAnnotation else { return }
        let oldStyle = AnnotationToolController.style(from: annotation, fallback: controller.annotationStyle)
        AnnotationToolController.apply(style: controller.annotationStyle, to: annotation)
        controller.registerStyleChange(for: annotation, from: oldStyle)
    }
}
