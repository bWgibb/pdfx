import CoreGraphics

/// The scalloped outline of a revision cloud. It depends only on the rectangle, so the drag
/// preview, the saved markup and a reopened file all draw the same shape.
public enum CloudPath {
    /// The widest scallop, measured along the side it sits on.
    static func scallop(_ rect: CGRect) -> CGFloat { min(24, max(8, min(rect.width, rect.height) / 4)) }

    /// How far the scallops stand out from the straight sides. The outline stays inside `rect`.
    public static func depth(_ rect: CGRect) -> CGFloat { bulge * scallop(rect) }

    // An arc slightly larger than a half circle would need: radius 0.55 of its chord.
    private static let radius: CGFloat = 0.55
    private static let offset = (radius * radius - 0.25).squareRoot()
    private static let bulge = radius - offset

    public static func path(in rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        guard rect.width > 0, rect.height > 0 else { return path }
        let widest = scallop(rect), inset = depth(rect)
        let core = CGRect(x: rect.midX - max(1, rect.width - 2 * inset) / 2, y: rect.midY - max(1, rect.height - 2 * inset) / 2,
                          width: max(1, rect.width - 2 * inset), height: max(1, rect.height - 2 * inset))
        let corners = [CGPoint(x: core.minX, y: core.minY), CGPoint(x: core.maxX, y: core.minY),
                       CGPoint(x: core.maxX, y: core.maxY), CGPoint(x: core.minX, y: core.maxY)]
        path.move(to: corners[0])
        for i in 0..<4 {
            let a = corners[i], b = corners[(i + 1) % 4]
            let length = abs(b.x - a.x) + abs(b.y - a.y)
            let along = CGPoint(x: (b.x - a.x) / length, y: (b.y - a.y) / length)
            let outward = CGPoint(x: along.y, y: -along.x)
            let count = max(1, Int((length / widest).rounded(.up)))
            let chord = length / CGFloat(count)
            for n in 0..<count {
                let middle = (CGFloat(n) + 0.5) * chord
                let center = CGPoint(x: a.x + along.x * middle - outward.x * chord * offset,
                                     y: a.y + along.y * middle - outward.y * chord * offset)
                func angle(_ distance: CGFloat) -> CGFloat {
                    atan2(a.y + along.y * distance - center.y, a.x + along.x * distance - center.x)
                }
                path.addArc(center: center, radius: chord * radius, startAngle: angle(CGFloat(n) * chord),
                            endAngle: angle(CGFloat(n + 1) * chord), clockwise: false)
            }
        }
        path.closeSubpath()
        return path
    }
}
