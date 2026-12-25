import CoreGraphics
import Foundation

/// The tabs that were open, so the next launch can bring them back.
public struct SavedSession: Codable, Equatable, Sendable {
    public struct View: Codable, Equatable, Sendable {
        public enum Fit: String, Codable, Sendable { case page, width }
        public var page: Int
        public var scale: CGFloat
        public var origin: CGPoint?
        public var continuous: Bool
        public var fit: Fit?

        public init(page: Int, scale: CGFloat = 1, origin: CGPoint? = nil, continuous: Bool = false, fit: Fit? = nil) {
            self.page = page
            self.scale = scale
            self.origin = origin
            self.continuous = continuous
            self.fit = fit
        }
    }

    public struct Tab: Codable, Equatable, Sendable {
        public var path: String
        public var view: View
        public var sidebar: Bool

        public init(path: String, view: View, sidebar: Bool) {
            self.path = path
            self.view = view
            self.sidebar = sidebar
        }
    }

    /// Two tabs shown side by side, by position. The same position twice is one PDF on both sides.
    public struct Split: Codable, Equatable, Sendable {
        public var left: Int
        public var right: Int
        public var rightView: View?
        public var linked: Bool

        public init(left: Int, right: Int, rightView: View? = nil, linked: Bool) {
            self.left = left
            self.right = right
            self.rightView = rightView
            self.linked = linked
        }
    }

    public var tabs: [Tab]
    public var active: Int
    public var splits: [Split]

    public init(tabs: [Tab] = [], active: Int = 0, splits: [Split] = []) {
        self.tabs = tabs
        self.active = active
        self.splits = splits
    }

    /// Splits whose tabs exist, each tab in one split at most.
    public var usableSplits: [Split] {
        var used = Set<Int>()
        return splits.filter { split in
            let sides = Set([split.left, split.right])
            guard sides.allSatisfy(tabs.indices.contains), used.isDisjoint(with: sides) else { return false }
            used.formUnion(sides)
            return true
        }
    }
}

/// The page last read in each PDF, newest first.
public struct ReadingPlaces: Codable, Equatable, Sendable {
    struct Place: Codable, Equatable, Sendable {
        let path: String
        let page: Int
    }

    private var places = [Place]()
    public static let limit = 300

    public init() {}

    public func page(for path: String) -> Int? { places.first { $0.path == path }?.page }

    public mutating func note(_ page: Int, for path: String) {
        if places.first == Place(path: path, page: page) { return }
        places.removeAll { $0.path == path }
        places.insert(Place(path: path, page: page), at: 0)
        if places.count > Self.limit { places.removeLast(places.count - Self.limit) }
    }
}
