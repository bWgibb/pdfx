import Foundation

public struct RGBAColor: Codable, Equatable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public static let yellow = RGBAColor(red: 1, green: 0.86, blue: 0.2, alpha: 0.65)
    public static let blue = RGBAColor(red: 0.1, green: 0.36, blue: 0.9, alpha: 1)
    public static let red = RGBAColor(red: 1, green: 0.21, blue: 0.27, alpha: 1)
}

public struct AnnotationStyle: Codable, Equatable, Sendable {
    public var color: RGBAColor
    public var interiorColor: RGBAColor
    public var opacity: Double
    public var lineWidth: Double
    public var author: String

    public init(
        color: RGBAColor = .red,
        interiorColor: RGBAColor = RGBAColor(red: 0.1, green: 0.36, blue: 0.9, alpha: 0.08),
        opacity: Double = 1,
        lineWidth: Double = 2,
        author: String = ""
    ) {
        self.color = color
        self.interiorColor = interiorColor
        self.opacity = opacity
        self.lineWidth = lineWidth
        self.author = author
    }

    public static let highlight = AnnotationStyle(
        color: .yellow,
        interiorColor: .yellow,
        opacity: 0.65,
        lineWidth: 0
    )
}
