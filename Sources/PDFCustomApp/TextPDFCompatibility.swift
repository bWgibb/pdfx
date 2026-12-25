import Foundation

// Repair two specific defects in PDFKit's freshly generated classic-xref
// output. Never parse a user's input PDF here. Only inspect indexed objects,
// never search inside stream payloads, and only rewrite the private stage.
enum TextPDFCompatibility {
    private struct Patch {
        let range: Range<Int>
        let bytes: Data
    }

    static func normalize(_ staged: URL) throws {
        let data = try Data(contentsOf: staged, options: .alwaysMapped)
        let tail = max(0, data.count - 1024)..<data.count
        guard let marker = data.range(of: Data("startxref\n".utf8), options: .backwards, in: tail),
              let xref = Int(String(decoding: data[marker.upperBound...].prefix(while: { (48...57).contains($0) }), as: UTF8.self)),
              xref >= 0, xref < marker.lowerBound else { throw CocoaError(.fileReadCorruptFile) }
        // Other writer formats (e.g. compressed xref streams) are left alone.
        guard data[xref...].starts(with: "xref\n0 ".utf8),
              let headerEnd = data[(xref+7)...].firstIndex(of: 10),
              let count = Int(String(decoding: data[xref+7..<headerEnd], as: UTF8.self)),
              count > 0, count <= (marker.lowerBound-headerEnd-1)/20 else { return }
        let table = headerEnd+1
        guard data[(table+count*20)...].drop(while: { $0 == 10 }).starts(with: "trailer".utf8) else { return }
        var records = [(offset: Int, row: Int)]()
        for i in 1..<count {
            let row = table + 20*i
            if data[row+17] == 102 { continue }
            guard data[row+17] == 110, let offset = Int(String(decoding: data[row..<row+10], as: UTF8.self)),
                  offset >= 0, offset < xref else { throw CocoaError(.fileReadCorruptFile) }
            records.append((offset, row))
        }
        records.sort { $0.offset < $1.offset }
        var edits = [Patch]()
        let font = Data("<< /Length1 ".utf8)
        let terminator = Data(" >> \nstream\n".utf8)
        let appearance = try NSRegularExpression(pattern: #"/DA\s+(/[-A-Za-z0-9_.]+(?:#2320|#20)[0-9.]+(?:#2320|#20)Tf(?:(?:#2320|#20)[0-9.]+){3}(?:#2320|#20)rg)(?=\s|/|>)"#)
        for (i, record) in records.enumerated() {
            let end = i+1 == records.count ? xref : records[i+1].offset
            guard record.offset < end else { throw CocoaError(.fileReadCorruptFile) }
            guard let newline = data[record.offset..<min(record.offset+40,end)].firstIndex(of: 10) else { continue }
            let body = newline+1
            if data[body..<end].starts(with: font) {
                let digits = body+font.count
                guard let space = data[digits..<min(digits+12,end)].firstIndex(of: 32),
                      let n = Int(String(decoding: data[digits..<space], as: UTF8.self)), n >= 0,
                      data[space..<end].starts(with: terminator) else { continue }
                let payload = space+terminator.count
                guard n <= end-payload, data[(payload+n)..<end].starts(with: "\nendstream\nendobj".utf8)
                else { throw CocoaError(.fileReadCorruptFile) }
                edits.append(Patch(range: space..<space, bytes: Data(" /Length \(n)".utf8)))
                continue
            }
            let prefix = body..<min(end,body+1024)
            guard data.range(of: Data("/AAPL:AKExtras".utf8), in: prefix) != nil,
                  data.range(of: Data("/Subtype /FreeText".utf8), in: prefix) != nil,
                  data.range(of: Data("\nstream\n".utf8), in: body..<end) == nil else { continue }
            // Mask PDF strings before matching dictionary keys. Each byte
            // becomes one ASCII character so offsets still refer to the file.
            var depth = 0, escape = false
            let masked: [UInt8] = data[body..<end].map { byte in
                if escape { escape = false; return 32 }
                if depth > 0 && byte == 92 { escape = true }
                if byte == 40 { depth += 1 }
                if byte == 41 && depth > 0 { depth -= 1; return 32 }
                return depth == 0 && byte < 128 ? byte : 32
            }
            let text = String(decoding: masked, as: UTF8.self) as NSString
            for match in appearance.matches(in: text as String, range: NSRange(location:0,length:text.length)) {
                let r = match.range(at: 1)
                let value = text.substring(with:r).replacingOccurrences(of:"#2320",with:" ").replacingOccurrences(of:"#20",with:" ")
                edits.append(Patch(range:(body+r.location)..<(body+NSMaxRange(r)), bytes:Data("(\(value))".utf8)))
            }
        }
        guard !edits.isEmpty else { return }
        var index = data.subdata(in: xref..<marker.upperBound)
        var delta = 0, cursor = 0
        for record in records {
            while cursor < edits.count && edits[cursor].range.lowerBound < record.offset {
                delta += edits[cursor].bytes.count - edits[cursor].range.count
                cursor += 1
            }
            let pos = record.row-xref
            guard record.offset + delta < 10_000_000_000 else { throw CocoaError(.fileWriteOutOfSpace) }
            index.replaceSubrange(pos..<pos+10, with: String(format:"%010lld",Int64(record.offset+delta)).utf8)
        }
        let out = staged.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        let files = FileManager.default
        guard files.createFile(atPath:out.path,contents:nil) else { throw CocoaError(.fileWriteUnknown) }
        defer { try? files.removeItem(at:out) }
        let handle = try FileHandle(forWritingTo:out)
        do {
            var at = 0
            for patch in edits {
                try handle.write(contentsOf:data[at..<patch.range.lowerBound])
                try handle.write(contentsOf:patch.bytes)
                at = patch.range.upperBound
            }
            try handle.write(contentsOf:data[at..<xref])
            let newOffset = try handle.offset()
            try handle.write(contentsOf:index)
            try handle.write(contentsOf:Data("\(newOffset)\n%%EOF\n".utf8))
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        _ = try files.replaceItemAt(staged, withItemAt:out)
    }
}
