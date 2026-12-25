import PDFCustomCore
import SwiftUI

struct DrawingBar: View {
    @EnvironmentObject private var model: AppModel
    let controller: PDFDocumentController
    @State private var showColors = false
    @State private var showWeights = false
    @State private var showTimer = false
    private let tools: [(ToolMode, String)] = [
        (.selectText, "cursorarrow"), (.pan, "hand.raised"), (.selectAnnotation, "cursorarrow.motionlines"),
        (.rectangle, "rectangle"), (.cloud, "cloud"), (.line, "line.diagonal"), (.arrow, "arrow.down.left"),
        (.textNote, "textformat"), (.callout, "text.bubble"), (.highlight, "highlighter"), (.freehand, "pencil.tip"),
        (.redact, "rectangle.fill"), (.whiteout, "eraser")
    ]
    private let palette: [RGBAColor] = [
        .red, .init(red: 1, green: 0.55, blue: 0), .init(red: 1, green: 0.83, blue: 0),
        .init(red: 0.16, green: 0.8, blue: 0.35), .init(red: 0, green: 0.75, blue: 0.85),
        .blue, .init(red: 0.65, green: 0.3, blue: 1), .init(red: 1, green: 0.2, blue: 0.64),
        .init(red: 1, green: 1, blue: 1), .init(red: 0.5, green: 0.5, blue: 0.5), .init(red: 0, green: 0, blue: 0)
    ]
    private var style: AnnotationStyle { model.preferences.annotationStyle }
    private func update(_ change: (inout AnnotationStyle) -> Void) {
        model.updatePreferences { change(&$0.annotationStyle) }
        if controller.toolState.activeMode.isAnnotationCreationMode { controller.annotationStyle = style }
    }

    var body: some View {
        let activeMode = controller.toolState.activeMode
        HStack(spacing: 10) {
            HStack(spacing: 0) {
                ForEach(tools, id: \.0) { mode, icon in
                    if [.rectangle, .textNote, .freehand, .redact].contains(mode) {
                        Divider().frame(height: 14).padding(.horizontal, 1)
                    }
                    ToolButton(controller: controller, mode: mode, icon: icon, active: activeMode == mode)
                }
            }
            .background(Color.primary.opacity(0.09), in: Capsule())
            chip("Drawing colour", visible: $showColors) {
                Circle().fill(Color(rgba: style.color)).overlay(Circle().stroke(.white, lineWidth: 1)).frame(width: 15, height: 15)
            }
            .popover(isPresented: $showColors, arrowEdge: .bottom) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(24)), count: 4), spacing: 8) {
                    ForEach(palette.indices, id: \.self) { index in
                        let color = palette[index]
                        Button {
                            update { $0.color = color }
                            showColors = false
                        } label: {
                            Circle().fill(Color(rgba: color)).frame(width: 21, height: 21)
                                .overlay(Circle().stroke(.primary.opacity(0.25)))
                                .overlay(Circle().stroke(style.color == color ? Color.accentColor : .clear, lineWidth: 2).padding(-2))
                        }.accessibilityLabel(["Red","Orange","Yellow","Green","Cyan","Blue","Purple","Pink","White","Grey","Black"][index])
                    }
                    ColorPicker("Custom", selection: Binding(get: { Color(rgba: style.color) }, set: { color in
                        update { $0.color = RGBAColor(nsColor: NSColor(color)) }
                    }), supportsOpacity: false).labelsHidden()
                }.padding(14)
            }
            chip("Line weight", visible: $showWeights) {
                Capsule().frame(width: 15, height: min(8, max(1, style.lineWidth))).rotationEffect(.degrees(-45))
            }
            .popover(isPresented: $showWeights, arrowEdge: .bottom) {
                VStack(spacing: 3) {
                    ForEach([0.5, 1, 2, 3, 4, 6, 8, 12], id: \.self) { weight in
                        Button {
                            update { $0.lineWidth = weight }
                            showWeights = false
                        } label: {
                            HStack {
                                Image(systemName: "checkmark").opacity(weight == style.lineWidth ? 1 : 0)
                                Capsule().frame(width: 64, height: weight)
                                Text("\(weight.formatted()) pt").monospacedDigit().frame(width: 42, alignment: .trailing)
                            }.frame(height: 22).contentShape(Rectangle())
                        }
                    }
                }.padding(10)
            }
            HStack(spacing: 0) {
                Button {
                    controller.toggleFade()
                    controller.focusViewer()
                } label: {
                    Label("Fade", systemImage: "timer")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 70, height: 26)
                        .foregroundStyle(controller.fadeEnabled ? Color.white : Color.primary)
                        .background(controller.fadeEnabled ? Color.blue : Color.clear, in: Capsule())
                        .contentShape(Rectangle())
                }
                .accessibilityValue(controller.fadeEnabled ? "On" : "Off")
                .accessibilityAddTraits(controller.fadeEnabled ? .isSelected : [])
                .help("Fade (F) · Apply to new marks only")
                chip("Fade duration", visible: $showTimer) {
                    Text("\(model.preferences.fadeDuration.formatted())s").monospacedDigit().frame(minWidth: 36)
                }
                .popover(isPresented: $showTimer, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Disappear after \(model.preferences.fadeDuration.formatted()) seconds")
                        Slider(value: Binding(get: { model.preferences.fadeDuration }, set: { seconds in
                            model.updatePreferences { $0.fadeDuration = seconds }
                        }), in: 0.5...30, step: 0.5)
                        HStack {
                            ForEach([1, 2, 5, 10, 30], id: \.self) { n in
                                Button("\(n)s") {
                                    model.updatePreferences { $0.fadeDuration = Double(n) }
                                    showTimer = false
                                }.buttonStyle(.bordered)
                            }
                        }
                    }.padding(14)
                }
            }
            .background(Color.primary.opacity(0.09), in: Capsule())
            .disabled(activeMode.isRemoval)
            .opacity(activeMode.isRemoval ? 0.35 : 1)
        }
        .buttonStyle(.plain)
        .padding(.bottom, 7)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private func chip<Content: View>(_ title: String, visible: Binding<Bool>, @ViewBuilder content: () -> Content) -> some View {
        Button { visible.wrappedValue.toggle() } label: {
            HStack(spacing: 5) {
                content()
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
            }.padding(.horizontal, 8).frame(height: 26).background(Color.primary.opacity(0.16), in: Capsule())
        }.help(title).accessibilityLabel(title)
    }
}

// A pointer crossing the strip only changes the hovered button.
private struct ToolButton: View {
    let controller: PDFDocumentController
    let mode: ToolMode
    let icon: String
    let active: Bool
    @State private var hover = false

    var body: some View {
        Button {
            controller.setToolMode(mode)
            controller.focusViewer()
        } label: {
            Group {
                if mode == .redact {
                    RoundedRectangle(cornerRadius: 2).fill(.black)
                        .overlay(RoundedRectangle(cornerRadius: 2).stroke(.white.opacity(0.86), lineWidth: 1))
                        .frame(width: 17, height: 12)
                } else {
                    Image(systemName: icon)
                }
            }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(active ? Color.white : Color.primary)
                .frame(width: 36, height: 25)
                .background(active ? Color.blue : Color.primary.opacity(hover ? 0.12 : 0), in: Capsule())
                .contentShape(Rectangle())
        }
        .onHover { hover = $0 }
        .accessibilityLabel(mode.labeled(mode.displayName))
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(mode.labeled(mode.displayName))
    }
}
