import CoreGraphics
import Testing
import PDFCustomCore

@Suite struct ScanTextTests {
    private func line(_ text: String) -> ScanLine {
        var words = [ScanLine.Word](), start = 0
        for word in text.split(separator: " ", omittingEmptySubsequences: false) {
            words.append(.init(start: start, length: word.count, rect: CGRect(x: start * 10, y: 0, width: word.count * 10, height: 12)))
            start += word.count + 1
        }
        return ScanLine(text: text, words: words)
    }

    @Test func findsTagsWhateverTheCaseOrSpacing() {
        #expect(line("FEED TO MCC-101 AND MCC-102").matches("mcc-101") == [8..<15])
        #expect(line("MCC- 101").matches("MCC-101") == [0..<8])
        #expect(line("Façade détail").matches("facade") == [0..<6])
        #expect(line("MCC-101").matches("TX").isEmpty)
        #expect(line("MCC").matches("  ").isEmpty)
    }

    @Test func lettersReadForDigitsMatchOnlyWhenTheQueryHasDigits() {
        #expect(line("MCC-1O1").matches("MCC-101") == [0..<7])
        #expect(line("CB-l2").matches("cb-12") == [0..<5])
        #expect(line("0IL TANK").matches("oil").isEmpty)
    }

    @Test func aMatchCoversTheWordsItTouches() {
        let feed = line("FEED TO MCC-101")
        #expect(feed.rect(of: 5..<15) == CGRect(x: 50, y: 0, width: 100, height: 12))
        #expect(feed.matches("e") == [1..<2, 2..<3])
    }
}
