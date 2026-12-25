import Foundation

public enum ShortcutModifier: String, CaseIterable, Codable, Hashable, Sendable {
    case command
    case option
    case control
    case shift
}

public enum ShortcutAction: String, CaseIterable, Codable, Hashable, Sendable {
    case nextPage
    case previousPage
    case zoomIn
    case zoomOut
    case fitPage
    case fitWidth
    case actualSize
    case search
    case save
    case saveAs
    case open
    case deleteAnnotation
    case escapeToSelect
}

public struct ShortcutBinding: Codable, Hashable, Sendable {
    public var key: String
    public var modifiers: Set<ShortcutModifier>

    public init(key: String, modifiers: Set<ShortcutModifier> = []) {
        self.key = key.lowercased()
        self.modifiers = modifiers
    }
}

public struct ShortcutManager: Codable, Equatable, Sendable {
    public private(set) var bindings: [ShortcutAction: ShortcutBinding]

    public init(bindings: [ShortcutAction: ShortcutBinding] = ShortcutManager.defaultBindings) {
        self.bindings = bindings
    }

    public mutating func setBinding(_ binding: ShortcutBinding, for action: ShortcutAction) {
        bindings[action] = binding
    }

    public func action(for key: String, modifiers: Set<ShortcutModifier>) -> ShortcutAction? {
        let normalized = ShortcutBinding(key: key, modifiers: modifiers)
        if let match = bindings.first(where: { $0.value == normalized }) { return match.key }
        // Preferences saved before Fit Page was added lack this binding.
        if bindings[.fitPage] == nil && normalized == Self.defaultBindings[.fitPage] { return .fitPage }
        return nil
    }

    public static let defaultBindings: [ShortcutAction: ShortcutBinding] = [
        .nextPage: ShortcutBinding(key: "j"),
        .previousPage: ShortcutBinding(key: "k"),
        .zoomIn: ShortcutBinding(key: "=", modifiers: [.command]),
        .zoomOut: ShortcutBinding(key: "-", modifiers: [.command]),
        .fitPage: ShortcutBinding(key: "z"),
        .fitWidth: ShortcutBinding(key: "0", modifiers: [.command]),
        .actualSize: ShortcutBinding(key: "1", modifiers: [.command]),
        .search: ShortcutBinding(key: "f", modifiers: [.command]),
        .save: ShortcutBinding(key: "s", modifiers: [.command]),
        .saveAs: ShortcutBinding(key: "s", modifiers: [.command, .shift]),
        .open: ShortcutBinding(key: "o", modifiers: [.command]),
        .deleteAnnotation: ShortcutBinding(key: "\u{7F}"),
        .escapeToSelect: ShortcutBinding(key: "\u{1B}")
    ]
}
