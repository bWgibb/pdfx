import CoreGraphics
import Testing
import PDFCustomCore

@Suite struct DrawingMatchTests {
    /// Outlined boxes on blank paper.
    private func sheet(_ boxes: [(Int, Int, Int, Int)], dx: Int = 0, dy: Int = 0) -> InkMap {
        let w = 400, h = 300
        var ink = [UInt8](repeating: 0, count: w * h)
        for (x, y, bw, bh) in boxes {
            for i in 0..<bw { for row in [y, y + bh] { ink[(row + dy) * w + x + i + dx] = 255 } }
            for i in 0...bh { for column in [x, x + bw] { ink[(y + i + dy) * w + column + dx] = 255 } }
        }
        return InkMap(width: w, height: h, ink: ink)
    }
    private let plan = [(20, 20, 340, 250), (60, 60, 80, 50), (200, 130, 60, 90)]

    @Test func anUnmovedDrawingStaysExactlyInPlace() {
        #expect(DrawingMatch.offset(old: sheet(plan), new: sheet(plan)) == .zero)
        #expect(DrawingMatch.offset(old: sheet(plan), new: sheet(plan + [(300, 200, 30, 20)])) == .zero)
    }

    @Test func aShiftedDrawingIsMovedBack() {
        let v = DrawingMatch.offset(old: sheet(plan), new: sheet(plan + [(300, 200, 30, 20)], dx: 13, dy: -9))
        #expect(abs(v.dx - 13) < 0.3 && abs(v.dy + 9) < 0.3)
    }

    @Test func changesAreCountedByArea() {
        let old = sheet(plan), new = sheet(plan + [(300, 200, 30, 20), (150, 30, 20, 15)])
        #expect(old.unmatched(in: new, dx: 0, dy: 0).isEmpty)
        let added = new.unmatched(in: old, dx: 0, dy: 0)
        #expect(DrawingMatch.areas(added, cell: 20, minimum: 8) == 2)
        #expect(DrawingMatch.areas([(3, 3)], cell: 20, minimum: 8) == 0)
    }

    @Test func anInsertedSheetStandsAlone() {
        let old = ["E1", "E2", "E3"], new = ["E1", "E1A", "E2", "E3"]
        let pairs = DrawingMatch.pairs(old: 3, new: 4) { old[$0] == new[$1] ? 1 : 0.1 }
        #expect(pairs.map(\.old) == [0, nil, 1, 2])
        #expect(pairs.map(\.new) == [0, 1, 2, 3])
        let same = DrawingMatch.pairs(old: 2, new: 2) { _, _ in 0 }
        #expect(same.map(\.old) == [0, 1])
        let removed = DrawingMatch.pairs(old: 4, new: 3) { new[$0] == old[$1] ? 1 : 0.1 }
        #expect(removed.map(\.new) == [0, nil, 1, 2])
    }

    @Test func aCloudStaysInsideItsRectangle() {
        for rect in [CGRect(x: 10, y: 20, width: 200, height: 90), CGRect(x: -5, y: 0, width: 30, height: 300), CGRect(x: 0, y: 0, width: 12, height: 10)] {
            let box = CloudPath.path(in: rect).boundingBoxOfPath
            #expect(rect.insetBy(dx: -0.01, dy: -0.01).contains(box))
            #expect(box.width > rect.width * 0.8 && box.height > rect.height * 0.7)
        }
    }
}
