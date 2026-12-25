import CoreGraphics
import Foundation

/// A line of text read from the picture of a page. Rectangles are in the page's own coordinates.
public struct ScanLine: Codable, Equatable, Sendable {
    public struct Word: Codable, Equatable, Sendable {
        /// Position in the line, counted in characters.
        public let start: Int
        public let length: Int
        public let rect: CGRect

        public init(start: Int, length: Int, rect: CGRect) {
            self.start = start
            self.length = length
            self.rect = rect
        }
    }

    public let text: String
    public let words: [Word]

    public init(text: String, words: [Word]) {
        self.text = text
        self.words = words
    }

    public var rect: CGRect { words.reduce(CGRect.null) { $0.union($1.rect) } }

    /// Where `query` appears, as character ranges of `text`. Case, accents and spaces are
    /// ignored. When the query has a digit, letters that scans confuse with digits match too:
    /// O with 0, and I or l with 1.
    public func matches(_ query: String) -> [Range<Int>] {
        let digits = query.contains(where: \.isNumber)
        let wanted = Self.fold(query, digits: digits).map(\.character)
        let line = Self.fold(text, digits: digits)
        guard !wanted.isEmpty, line.count >= wanted.count else { return [] }
        var found = [Range<Int>]()
        var i = 0
        while i + wanted.count <= line.count {
            if (0..<wanted.count).allSatisfy({ line[i + $0].character == wanted[$0] }) {
                found.append(line[i].index..<line[i + wanted.count - 1].index + 1)
                i += wanted.count
            } else { i += 1 }
        }
        return found
    }

    /// The words a match touches.
    public func rect(of range: Range<Int>) -> CGRect {
        words.filter { $0.start < range.upperBound && $0.start + $0.length > range.lowerBound }
            .reduce(CGRect.null) { $0.union($1.rect) }
    }

    private static func fold(_ text: String, digits: Bool) -> [(character: Character, index: Int)] {
        var result = [(character: Character, index: Int)]()
        for (index, character) in text.enumerated() where !character.isWhitespace {
            for folded in String(character).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) {
                switch folded {
                case "o" where digits: result.append(("0", index))
                case "i" where digits, "l" where digits, "|" where digits: result.append(("1", index))
                default: result.append((folded, index))
                }
            }
        }
        return result
    }
}
