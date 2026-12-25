import Foundation

public enum ToolModeEvent: Equatable, Sendable {
    case selectMode(ToolMode)
    case spacebarDown
    case spacebarUp
    case escape
}

public struct ToolModeState: Equatable, Sendable {
    public private(set) var activeMode: ToolMode
    public private(set) var priorMode: ToolMode
    public private(set) var isTemporaryPanActive: Bool

    public init(activeMode: ToolMode = .selectText) {
        self.activeMode = activeMode
        self.priorMode = activeMode
        self.isTemporaryPanActive = false
    }

    public mutating func handle(_ event: ToolModeEvent) {
        switch event {
        case let .selectMode(mode):
            activeMode = mode
            priorMode = mode
            isTemporaryPanActive = false
        case .spacebarDown:
            guard !isTemporaryPanActive else { return }
            priorMode = activeMode
            activeMode = .pan
            isTemporaryPanActive = true
        case .spacebarUp:
            guard isTemporaryPanActive else { return }
            activeMode = priorMode
            isTemporaryPanActive = false
        case .escape:
            activeMode = .selectText
            priorMode = .selectText
            isTemporaryPanActive = false
        }
    }
}
