import Foundation

public enum ToolMode: String, CaseIterable, Codable, Equatable, Identifiable, Sendable {
    case selectText
    case pan
    case selectAnnotation
    case highlight
    case textNote
    case callout
    case redact
    case whiteout
    case rectangle
    case cloud
    case line
    case arrow
    case freehand

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .selectText: "Select Text"
        case .pan: "Pan"
        case .selectAnnotation: "Select Markup"
        case .highlight: "Highlight"
        case .textNote: "Text Box"
        case .callout: "Callout"
        case .redact: "Redact"
        case .whiteout: "Whiteout"
        case .rectangle: "Rectangle"
        case .cloud: "Cloud"
        case .line: "Line"
        case .arrow: "Arrow"
        case .freehand: "Pen"
        }
    }

    public var isRemoval: Bool { self == .redact || self == .whiteout }
    public var isTextTool: Bool { self == .textNote || self == .callout }

    public var isAnnotationCreationMode: Bool {
        switch self {
        case .highlight, .textNote, .callout, .redact, .whiteout, .rectangle, .cloud, .line, .arrow, .freehand:
            true
        case .selectText, .pan, .selectAnnotation:
            false
        }
    }
}
