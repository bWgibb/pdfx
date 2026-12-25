import CoreGraphics
import Foundation

/// How dark each spot of a page is, for lining up two revisions of a drawing.
public struct InkMap: Sendable {
    public let width: Int
    public let height: Int
    /// 0 is blank paper and 255 is solid ink, row by row.
    public let ink: [UInt8]

    public init(width: Int, height: Int, ink: [UInt8]) {
        precondition(ink.count == width * height)
        self.width = width
        self.height = height
        self.ink = ink
    }

    func profiles() -> (columns: [Float], rows: [Float]) {
        var columns = [Float](repeating: 0, count: width), rows = [Float](repeating: 0, count: height)
        ink.withUnsafeBufferPointer { ink in
            for y in 0..<height {
                var sum: Float = 0
                for x in 0..<width {
                    let value = Float(ink[y * width + x])
                    sum += value
                    columns[x] += value
                }
                rows[y] = sum
            }
        }
        return (columns, rows)
    }

    /// Ink in this map with none in `other` close to the same spot, once this map is moved by
    /// `dx`, `dy`. `reach` forgives lines that land a pixel apart.
    public func unmatched(in other: InkMap, dx: Int, dy: Int, reach: Int = 1) -> [(x: Int, y: Int)] {
        var result = [(x: Int, y: Int)]()
        ink.withUnsafeBufferPointer { mine in
            other.ink.withUnsafeBufferPointer { theirs in
                for y in 0..<height {
                    for x in 0..<width where mine[y * width + x] > 110 {
                        let tx = x + dx, ty = y + dy
                        var matched = false
                        search: for ny in max(0, ty - reach)...max(0, ty + reach) where ny < other.height {
                            for nx in max(0, tx - reach)...max(0, tx + reach) where nx < other.width {
                                if theirs[ny * other.width + nx] > 50 { matched = true; break search }
                            }
                        }
                        if !matched { result.append((tx, ty)) }
                    }
                }
            }
        }
        return result
    }
}

public enum DrawingMatch {
    /// How far to move `old` so that it lies on `new`, in pixels. Drawings have long straight
    /// lines, so the ink totals of each column and row line up sharply at one offset.
    public static func offset(old: InkMap, new: InkMap) -> CGVector {
        let a = old.profiles(), b = new.profiles()
        let shift = CGVector(dx: shift(a.columns, b.columns), dy: shift(a.rows, b.rows))
        guard shift != .zero else { return .zero }
        // Two unrelated sheets can still have a best offset. Use it only when it clearly helps.
        func cost(_ v: CGVector) -> Int {
            let dx = Int(v.dx.rounded()), dy = Int(v.dy.rounded())
            return old.unmatched(in: new, dx: dx, dy: dy).count + new.unmatched(in: old, dx: -dx, dy: -dy).count
        }
        let still = cost(.zero), moved = cost(shift)
        if abs(shift.dx) < 1, abs(shift.dy) < 1 { return moved <= still ? shift : .zero }
        return Double(moved) < 0.8 * Double(still) ? shift : .zero
    }

    static func shift(_ a: [Float], _ b: [Float]) -> Double {
        let reach = max(1, min(a.count, b.count) / 8)
        func score(_ k: Int) -> Double {
            let from = max(0, -k), to = min(a.count, b.count - k)
            guard to - from > min(a.count, b.count) / 2 else { return -1 }
            var ab: Double = 0, aa: Double = 0, bb: Double = 0
            for i in from..<to {
                let x = Double(a[i]), y = Double(b[i + k])
                ab += x * y
                aa += x * x
                bb += y * y
            }
            return aa > 0 && bb > 0 ? ab / (aa * bb).squareRoot() : 0
        }
        let still = score(0)
        var best = 0, top = still
        for k in -reach...reach {
            let value = score(k)
            if value > top { (best, top) = (k, value) }
        }
        // The same drawing in the same place: leave it exactly there.
        if still > 0.9999 || top - still < 0.0005 { return 0 }
        let before = score(best - 1), after = score(best + 1)
        let curve = before - 2 * top + after
        let fine = curve < 0 ? 0.5 * (before - after) / curve : 0
        return Double(best) + max(-0.5, min(0.5, fine))
    }

    /// Pairs the pages of two sets in order. A page with no good partner stands alone, so an
    /// inserted sheet doesn't put every later sheet beside the wrong one.
    public static func pairs(old: Int, new: Int, likeness: (Int, Int) -> Double) -> [(old: Int?, new: Int?)] {
        if old == new { return (0..<old).map { ($0, $0) } }
        let alone = 0.35
        var table = [[Double]](repeating: [Double](repeating: 0, count: new + 1), count: old + 1)
        var cells = [[Double]](repeating: [Double](repeating: 0, count: new), count: old)
        for i in 0...old { table[i][0] = Double(i) * alone }
        for j in 0...new { table[0][j] = Double(j) * alone }
        for i in 0..<old {
            for j in 0..<new {
                cells[i][j] = likeness(i, j)
                table[i + 1][j + 1] = max(table[i][j] + cells[i][j], table[i][j + 1] + alone, table[i + 1][j] + alone)
            }
        }
        var i = old, j = new
        var result = [(old: Int?, new: Int?)]()
        while i > 0 || j > 0 {
            if i > 0, j > 0, table[i][j] == table[i - 1][j - 1] + cells[i - 1][j - 1] {
                i -= 1; j -= 1
                result.append((i, j))
            } else if j > 0, table[i][j] == table[i][j - 1] + alone {
                j -= 1
                result.append((nil, j))
            } else {
                i -= 1
                result.append((i, nil))
            }
        }
        return result.reversed()
    }

    /// Groups changed spots that sit close together, so one moved note counts once.
    public static func areas(_ points: [(x: Int, y: Int)], cell: Int, minimum: Int) -> Int {
        struct Cell: Hashable { let x: Int, y: Int }
        var counts = [Cell: Int]()
        for point in points { counts[Cell(x: point.x / cell, y: point.y / cell), default: 0] += 1 }
        var left = Set(counts.keys), areas = 0
        while let first = left.popFirst() {
            var queue = [first], total = 0
            while let next = queue.popLast() {
                total += counts[next] ?? 0
                for dx in -1...1 { for dy in -1...1 {
                    if let near = left.remove(Cell(x: next.x + dx, y: next.y + dy)) { queue.append(near) }
                } }
            }
            if total >= minimum { areas += 1 }
        }
        return areas
    }
}
