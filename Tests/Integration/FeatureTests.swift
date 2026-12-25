import AppKit
import PDFCustomCore
import PDFKit

extension AppTests {
    static func testFeatures(_ model: AppModel, _ window: NSWindow, _ dir: URL) async {
        await testCloud(model, window, dir)
        await testHistory(model, window, dir)
        await testResults(model, window, dir)
        await testScans(model, window, dir)
        await testLongSearch(model, dir)
        await testCompare(model, window, dir)
        await testSession(model, window, dir)
    }

    static func testCloud(_ model: AppModel, _ window: NSWindow, _ dir: URL) async {
        let url = dir.appendingPathComponent("Cloud.pdf")
        fixture(url, pages: 1)
        // A rectangle from another app, whose drawn appearance must survive.
        let made = PDFDocument(url: url)!
        let foreign = PDFAnnotation(bounds: CGRect(x: 400, y: 100, width: 90, height: 70), forType: .square, withProperties: nil)
        foreign.color = .blue
        foreign.interiorColor = .green
        made.page(at: 0)!.addAnnotation(foreign)
        made.write(to: url)
        let tab = await show(url, model)
        guard let view = tab.pdfView, let page = tab.document?.page(at: 0) else { check(false, "cloud page"); return }
        tab.focusViewer()
        key("u", window: window)
        check(tab.toolState.activeMode == .cloud, "U picks the cloud tool")
        for (kind, point) in [(NSEvent.EventType.leftMouseDown, CGPoint(x: 100, y: 300)), (.leftMouseDragged, CGPoint(x: 240, y: 400)), (.leftMouseUp, CGPoint(x: 300, y: 420))] {
            let place = view.convert(view.convert(point, from: page), to: nil)
            window.sendEvent(NSEvent.mouseEvent(with: kind, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
            if kind == .leftMouseDragged { check((view.liveStroke?.ink.path.map { NSBezierPath(cgPath: $0).elementCount } ?? 0) > 12, "the drag shows scallops") }
        }
        await pause()
        guard let cloud = page.annotations.last, cloud.isPdfxCloud else { check(false, "a drag adds a cloud"); return }
        check(cloud.isCloud && abs(cloud.bounds.width - 200) < 1 && cloud.isHollowShape, "a drag adds an unfilled cloud")
        check(CommentIndex.label(cloud, callout: false) == "Cloud" && CommentIndex.label(foreign, callout: false) == "Rectangle", "the comments list calls it a cloud")
        tab.setToolMode(.selectText)
        check(view.markup(at: CGPoint(x: 104, y: 350), on: page, bordersOnly: true) === cloud && view.markup(at: CGPoint(x: 200, y: 360), on: page, bordersOnly: true) == nil,
              "its edge can be clicked and its middle can't")
        func picture(_ pdf: PDFDocument?) -> NSBitmapImageRep? {
            guard let page = pdf?.page(at: 0), let context = CGContext(data: nil, width: 1224, height: 1584, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.setFillColor(.white)
            context.fill(CGRect(x: 0, y: 0, width: 1224, height: 1584))
            context.scaleBy(x: 2, y: 2)
            page.draw(with: .cropBox, to: context)
            return context.makeImage().map(NSBitmapImageRep.init(cgImage:))
        }
        func ink(_ image: NSBitmapImageRep?, _ rect: CGRect) -> Int {
            var count = 0
            guard let image else { return -1 }
            for x in Int(rect.minX * 2)..<Int(rect.maxX * 2) { for y in Int((792 - rect.maxY) * 2)..<Int((792 - rect.minY) * 2) {
                if let c = image.colorAt(x: x, y: y), min(c.redComponent, c.greenComponent, c.blueComponent) < 0.6 { count += 1 }
            } }
            return count
        }
        let before = picture(tab.document)
        tab.save()
        let saved = PDFDocument(url: url)
        let kept = saved?.page(at: 0)?.annotations.first { $0.isCloud }
        check(kept != nil && !tab.isDirty, "the cloud is saved with the standard's cloudy border")
        // Opened without pdfx's drawing code, as another app would show it.
        let edge = CGRect(x: 98, y: 298, width: 204, height: 124), inside = CGRect(x: 135, y: 335, width: 130, height: 50), green = CGRect(x: 410, y: 110, width: 70, height: 50)
        let after = picture(saved)
        print("cloud ink", ink(before, edge), ink(after, edge), "inside", ink(after, inside), "foreign", ink(before, green), ink(after, green))
        check(ink(after, edge) > 1000 && abs(ink(after, edge) - ink(before, edge)) < ink(before, edge) / 5 && ink(after, inside) == 0, "other apps show the scallops")
        check(ink(after, green) > 8000 && ink(before, green) > 8000, "another app's rectangle keeps its look")
        after.flatMap { $0.representation(using: .png, properties: [:]) }.map { try? $0.write(to: URL(fileURLWithPath: ".build/native/cloud.png")) }
        tab.documentUndo.undo()
        check(!page.annotations.contains(cloud), "undo removes the cloud")
        tab.markSaved()
        model.close(tab)
        await pause(300)
    }

    static func testHistory(_ model: AppModel, _ window: NSWindow, _ dir: URL) async {
        let url = dir.appendingPathComponent("Linked.pdf")
        // Core Graphics writes the link, as CAD exports do. PDFKit writes new ones without their page.
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(url as CFURL, mediaBox: &box, nil)!
        for index in 0..<8 {
            context.beginPDFPage(nil)
            context.stroke(CGRect(x: 60, y: 300, width: 120, height: 30))
            if index == 1 { context.setDestination("detail" as CFString, for: CGRect(x: 60, y: 300, width: 120, height: 30)) }
            if index == 5 { context.addDestination("detail" as CFString, at: CGPoint(x: 0, y: 792)) }
            context.endPDFPage()
        }
        context.closePDF()
        let tab = await show(url, model)
        guard let view = tab.pdfView, let page = tab.document?.page(at: 1) else { check(false, "linked page"); return }
        tab.goToPage(index: 1)
        tab.fitWidth()
        view.layoutDocumentView()
        await pause(350)
        let clip = view.pdfScrollView!.contentView
        clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: clip.documentRect.height / 3)).origin)
        await pause(200)
        let origin = clip.bounds.origin, scale = view.scaleFactor
        check(tab.backSpots.isEmpty, "nothing to go back to yet")
        /// Command with the key at `code`, as the keyboard sends it.
        func press(_ code: CGKeyCode) {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
            event.flags = .maskCommand
            if let key = NSEvent(cgEvent: event) { _ = NSApp.mainMenu?.performKeyEquivalent(with: key) }
        }
        await tap(CGPoint(x: 100, y: 315), page, in: view)
        await wait { tab.currentPageIndex == 5 }
        check(tab.currentPageIndex == 5 && tab.backSpots.count == 1, "a link jumps and remembers where from (page \(tab.currentPageIndex), \(tab.backSpots.map(\.index)))")
        press(33)
        await pause(500)
        let now = view.pdfScrollView!.contentView.bounds.origin
        check(tab.currentPageIndex == 1 && abs(view.scaleFactor - scale) < 0.01 && hypot(now.x - origin.x, now.y - origin.y) < 3,
              "Command-[ returns to the same place (\(tab.currentPageIndex), \(now) from \(origin))")
        press(30)
        await pause(400)
        check(tab.currentPageIndex == 5, "Command-] goes forward again (page \(tab.currentPageIndex))")
        tab.goToNextPage()
        await pause(200)
        check(tab.backSpots.count == 1, "turning a page isn't a jump")
        tab.goBack()
        await pause(300)
        check(tab.currentPageIndex == 1 && tab.backSpots.isEmpty && tab.forwardSpots.count == 1, "back from a page past the link")
        model.close(tab)
        await pause(300)
    }

    static func testResults(_ model: AppModel, _ window: NSWindow, _ dir: URL) async {
        let url = dir.appendingPathComponent("Results.pdf")
        fixture(url, pages: 6)
        let tab = await show(url, model)
        guard let view = tab.pdfView else { check(false, "results viewer"); return }
        tab.showSidebar = true
        tab.sidebarMode = .outline
        tab.goToPage(index: 2)
        await pause(200)
        tab.searchText = "sample page"
        tab.performSearch()
        await wait { !tab.searching }
        await pause(400)
        check(tab.searchResults.count == 6 && tab.sidebarMode == .results, "a search opens the results list")
        check(tab.searchResults.map(\.index) == Array(0..<6), "in page order")
        let hit = tab.searchResults[3]
        check(hit.snippet.match.lowercased() == "sample page" && hit.snippet.before.contains("Jacket") && hit.snippet.after.contains("4"),
              "each result shows the words around it (\(hit.snippet))")
        check(!hit.snippet.before.contains("3") && !hit.snippet.after.contains("Jacket"), "and none from the next page")
        tab.show(hit)
        await pause(500)
        check(tab.currentPageIndex == 3 && tab.selectedSearchIndex == 3, "choosing a result goes to its page")
        if let overlay = view.searchOverlay {
            let box = view.convert(hit.rects[0], from: tab.document!.page(at: 3)!)
            let shown = view.convert(overlay.convert(overlay.boxes.current, to: nil), from: nil)
            check(!overlay.isHidden && abs(shown.midX - box.midX) < 4 && abs(shown.midY - box.midY) < 4 && shown.width >= box.width, "and marks the match on the page")
        } else { check(false, "match is marked") }
        await snapshot(window.contentView!, name: "results")
        tab.zoomIn()
        await pause(300)
        if let overlay = view.searchOverlay {
            let box = view.convert(hit.rects[0], from: tab.document!.page(at: 3)!)
            let shown = view.convert(overlay.convert(overlay.boxes.current, to: nil), from: nil)
            check(abs(shown.midX - box.midX) < 5 && abs(shown.midY - box.midY) < 5, "the mark follows a zoom")
        }
        tab.goBack()
        await pause(300)
        check(tab.currentPageIndex == 2, "Back returns to the page before the search")
        // Two matches on one page.
        tab.searchText = "a"
        tab.performSearch()
        await wait { !tab.searching }
        await pause(300)
        check(tab.searchResults.filter { $0.index == 0 }.count > 2 && !(view.searchOverlay?.boxes.all.isNull ?? true), "every match on the page is marked")
        tab.searchText = ""
        await pause(150)
        check(tab.sidebarMode == .outline && tab.searchResults.isEmpty && view.searchOverlay?.isHidden == true, "clearing the search removes the marks and the list")
        model.close(tab)
        await pause(300)
    }

    /// A sheet saved as a picture, as a scanner makes it, turned by `rotation`.
    static func scanFixture(_ url: URL, _ sheets: [[(String, CGPoint, Bool)]], rotation: Int = 0) {
        let pdf = PDFDocument()
        for labels in sheets {
            let context = CGContext(data: nil, width: 2200, height: 1700, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 2200, height: 1700))
            context.scaleBy(x: 200 / 72, y: 200 / 72)
            for (text, point, upward) in labels {
                context.saveGState()
                context.translateBy(x: point.x, y: point.y)
                if upward { context.rotate(by: .pi / 2) }
                context.textPosition = .zero
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont(name: "Helvetica", size: 9)!])), context)
                context.restoreGState()
            }
            let data = NSMutableData()
            var box = CGRect(x: 0, y: 0, width: 792, height: 612)
            let page = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
            page.beginPDFPage(nil)
            page.draw(context.makeImage()!, in: box)
            page.endPDFPage()
            page.closePDF()
            let sheet = PDFDocument(data: data as Data)!.page(at: 0)!
            sheet.rotation = rotation
            pdf.insert(sheet, at: pdf.pageCount)
        }
        pdf.write(to: url)
    }

    static func testScans(_ model: AppModel, _ window: NSWindow, _ dir: URL) async {
        let url = dir.appendingPathComponent("Scan.pdf")
        scanFixture(url, [[("FEEDER 52-F1 TO MCC-101A", CGPoint(x: 80, y: 500), false), ("SPARE", CGPoint(x: 500, y: 90), false)],
                          [("PANEL LP-3", CGPoint(x: 300, y: 300), false), ("MCC-101A SECTION 2", CGPoint(x: 700, y: 150), true)]])
        try? FileManager.default.removeItem(at: ScanReader.folder)
        let tab = await show(url, model)
        check(tab.document?.page(at: 0)?.numberOfCharacters == 0, "the scan has no text of its own")
        func search(_ text: String) async {
            tab.searchText = text
            tab.performSearch()
            for _ in 0..<2400 where tab.searching { await pause(25) }
            await pause(300)
        }
        let start = Date()
        await search("mcc-101a")
        print("scan search ms", Int(-start.timeIntervalSinceNow * 1000), tab.searchResults.map { ($0.index, $0.snippet) })
        check(tab.searchResults.map(\.index) == [0, 1], "search finds a tag in scans, sideways text too")
        if let hit = tab.searchResults.first, let rect = hit.rects.first {
            check(abs(rect.minX - 80 - 72) < 20 && abs(rect.midY - 503) < 5 && rect.width > 30 && rect.width < 70, "at the right place on the sheet (\(rect))")
        }
        if let rect = tab.searchResults.last?.rects.first {
            check(rect.height > rect.width && abs(rect.midX - 697) < 6 && abs(rect.minY - 150) < 6, "and along sideways text (\(rect))")
        }
        await picture(window.contentView!, "scan-results")
        let read = await ScanReader.shared.pagesRead
        await search("LP-3")
        check(tab.searchResults.map(\.index) == [1], "a second search uses the text already read")
        let after = await ScanReader.shared.pagesRead
        check(after == read && read == 2, "each page is read once (\(after))")
        square(tab)
        tab.save()
        model.close(tab)
        await pause(300)
        let again = await show(url, model)
        again.searchText = "SPARE"
        again.performSearch()
        for _ in 0..<2400 where again.searching { await pause(25) }
        let reopened = await ScanReader.shared.pagesRead
        check(again.searchResults.count == 1 && reopened == 2, "a marked-up scan isn't read again when it is reopened (\(reopened))")
        model.close(again)
        await pause(300)

        let turned = dir.appendingPathComponent("Turned.pdf")
        scanFixture(turned, [[("RELAY 87T-2", CGPoint(x: 200, y: 400), true)]], rotation: 90)
        let side = await show(turned, model)
        side.searchText = "87T-2"
        side.performSearch()
        for _ in 0..<2400 where side.searching { await pause(25) }
        let rect = side.searchResults.first?.rects.first ?? .zero
        check(side.searchResults.count == 1 && rect.height > rect.width && abs(rect.midX - 197) < 6 && rect.minY > 420, "a rotated page is read as shown (\(rect))")
        model.close(side)
        await pause(300)
    }

    /// A picture for a person to look at, with no check on its colours.
    /// Saves a picture to look at. Offscreen it leaves out the PDF pages.
    static func picture(_ view: NSView, _ name: String) async {
        var image = await screenImage(of: view)
        if image == nil, let cached = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: cached)
            image = cached
        }
        guard let bitmap = image else { return }
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: ".build/native/\(name).png"))
    }

    static func drawing(_ url: URL, sheets: [(title: String, extra: Bool)], shift: CGPoint = .zero) {
        var box = CGRect(x: 0, y: 0, width: 1224, height: 792)
        let context = CGContext(url as CFURL, mediaBox: &box, nil)!
        for (title, extra) in sheets {
            context.beginPDFPage(nil)
            context.translateBy(x: shift.x, y: shift.y)
            context.setLineWidth(1.5)
            context.stroke(CGRect(x: 40, y: 40, width: 1100, height: 700))
            for i in 0..<5 { context.stroke(CGRect(x: 120 + i * 180, y: 420, width: 90, height: 120)) }
            func text(_ value: String, _ point: CGPoint) {
                context.textPosition = point
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: [.font: NSFont(name: "Helvetica", size: 22)!])), context)
            }
            text(title, CGPoint(x: 800, y: 70))
            text(extra ? "CB-2 1600A" : "CB-2 1200A", CGPoint(x: 300, y: 380))
            if extra { context.stroke(CGRect(x: 700, y: 180, width: 160, height: 90)) } else { context.stroke(CGRect(x: 200, y: 180, width: 100, height: 60)) }
            context.endPDFPage()
        }
        context.closePDF()
    }

    /// Looking for scanned pages in a long text PDF must not freeze the window.
    static func testLongSearch(_ model: AppModel, _ dir: URL) async {
        let url = dir.appendingPathComponent("Long.pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(url as CFURL, mediaBox: &box, nil)!
        let font = NSFont.systemFont(ofSize: 9)
        // Varied text, as in a real manual. pdfx looks closer at a page with this much on it.
        var seed: UInt64 = 7
        func word() -> String {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return String(seed >> 34, radix: 36)
        }
        for page in 0..<900 {
            autoreleasepool {
                context.beginPDFPage(nil)
                for line in 0..<58 {
                    context.textPosition = CGPoint(x: 40, y: 760 - CGFloat(line) * 12)
                    let text = "Page \(page) line \(line): " + (0..<12).map { _ in word() }.joined(separator: " ")
                    CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font])), context)
                }
                context.endPDFPage()
            }
        }
        context.closePDF()
        let tab = await show(url, model)
        check(tab.document?.page(at: 5).flatMap { ScanSource($0) } != nil, "long text pages get a closer look")
        var last = Date(), longest = 0.0
        let timer = Timer(timeInterval: 0.005, repeats: true) { _ in
            MainActor.assumeIsolated { longest = max(longest, -last.timeIntervalSinceNow); last = Date() }
        }
        RunLoop.main.add(timer, forMode: .common)
        let start = Date()
        tab.searchText = "transformer"
        tab.performSearch()
        for _ in 0..<2400 where tab.searching { await pause(25) }
        timer.invalidate()
        print("long search ms", Int(-start.timeIntervalSinceNow * 1000), "longest stall ms", Int(longest * 1000))
        check(!tab.searching && tab.searchResults.isEmpty && longest < 0.25, "searching 900 pages never freezes the window (\(Int(longest * 1000)) ms)")
        tab.searchText = "Page 899 line 7:"
        tab.performSearch()
        for _ in 0..<2400 where tab.searching { await pause(25) }
        check(tab.searchResults.map(\.index) == [899], "and still finds text on the last page")
        model.close(tab)
        await pause(300)
    }

    static func testCompare(_ model: AppModel, _ window: NSWindow, _ dir: URL) async {
        let old = dir.appendingPathComponent("E-101 Rev A.pdf"), new = dir.appendingPathComponent("E-101 Rev B.pdf")
        drawing(old, sheets: [("SHEET ONE", false), ("SHEET TWO", false)])
        // Rev B sits slightly off, as a second plot often does. Its first sheet didn't change.
        drawing(new, sheets: [("SHEET ONE", false), ("SHEET TWO", true)], shift: CGPoint(x: 5, y: -3))
        try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -5000)], ofItemAtPath: old.path)
        let base = await show(new, model)
        let count = model.tabs.count
        let start = Date()
        model.compare(new, old)
        await wait { model.controller.comparison != nil && model.controller.pdfView?.window != nil }
        await pause(500)
        print("compare ms", Int(-start.timeIntervalSinceNow * 1000))
        let tab = model.controller
        guard let result = tab.comparison, let pdf = tab.document else { check(false, "comparison opens (\(model.controller.errorMessage ?? "no error"))"); return }
        check(model.tabs.count == count + 1 && model.tabs.contains(base) && pdf.pageCount == 2, "a comparison opens in its own tab")
        check(result.old == old && result.new == new, "the older file is the old revision")
        let titles = (0..<(pdf.outlineRoot?.numberOfChildren ?? 0)).compactMap { pdf.outlineRoot?.child(at: $0)?.label }
        check(result.changedPages == 1 && titles.count == 2 && titles[0].contains("no changes") && titles[1].contains("3 changed areas"), "it lists what changed (\(titles))")
        func colours(_ index: Int, _ rect: CGRect) -> (red: Int, green: Int, black: Int) {
            guard let page = pdf.page(at: index), let context = CGContext(data: nil, width: 1224, height: 792, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return (0, 0, 0) }
            context.setFillColor(.white)
            context.fill(CGRect(x: 0, y: 0, width: 1224, height: 792))
            page.draw(with: .cropBox, to: context)
            let image = NSBitmapImageRep(cgImage: context.makeImage()!)
            if rect.width > 1000 { try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: ".build/native/compare-\(index).png")) }
            var found = (red: 0, green: 0, black: 0)
            for x in Int(rect.minX)..<Int(rect.maxX) { for y in Int(792 - rect.maxY)..<Int(792 - rect.minY) {
                guard let c = image.colorAt(x: x, y: y) else { continue }
                let (r, g) = (c.redComponent, c.greenComponent)
                if r > 0.6, g < 0.4 { found.red += 1 } else if g > 0.4, r < 0.4 { found.green += 1 } else if r < 0.3, g < 0.3 { found.black += 1 }
            } }
            return found
        }
        let whole = CGRect(x: 0, y: 0, width: 1224, height: 792)
        let same = colours(0, whole), changed = colours(1, whole)
        let removed = colours(1, CGRect(x: 195, y: 170, width: 120, height: 75)), added = colours(1, CGRect(x: 695, y: 170, width: 180, height: 105))
        print("compare colours", same, changed, removed, added)
        check(same.black > 800 && same.red + same.green < same.black / 20, "an unchanged sheet is black although it moved")
        check(removed.red > 200 && removed.green == 0 && removed.black == 0, "removed lines are red")
        check(added.green > 300 && added.red == 0 && added.black == 0, "added lines are green")
        check(pdf.findString("CB-2", withOptions: []).count >= 2, "the comparison's text can be searched")
        check(!tab.isDirty && FileManager.default.fileExists(atPath: result.file.path), "nothing to save yet")
        await picture(window.contentView!, "compare")
        model.compare(old: new, new: old, replacing: tab)
        await wait { model.controller !== tab && model.controller.comparison != nil }
        await pause(400)
        check(model.controller.comparison?.old == new && !model.tabs.contains(tab) && !FileManager.default.fileExists(atPath: result.file.path), "Swap replaces it and deletes the first")
        let swapped = model.controller, file = swapped.comparison!.file
        let kept = dir.appendingPathComponent("Kept comparison.pdf")
        square(swapped)
        check(swapped.fileForDrag() == nil && swapped.errorMessage != nil && swapped.isDirty && swapped.comparison != nil && FileManager.default.fileExists(atPath: file.path),
              "dragging a marked-up comparison asks to save it first and loses nothing")
        swapped.errorMessage = nil
        swapped.save(to: kept)
        check(swapped.comparison == nil && swapped.documentURL == kept && !swapped.isDirty && !FileManager.default.fileExists(atPath: file.path), "saving makes it an ordinary PDF")
        model.close(swapped)

        // An inserted sheet must not put later sheets beside the wrong ones.
        drawing(new, sheets: [("SHEET ONE", false), ("INSERTED DETAIL", true), ("SHEET TWO", false)])
        let folder = dir.appendingPathComponent("more")
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let inserted = try? await DrawingCompare.make(old: old, new: new, to: folder.appendingPathComponent("x.pdf"), progress: { _, _ in }) {
            let root = PDFDocument(url: inserted.file)?.outlineRoot
            let titles = (0..<(root?.numberOfChildren ?? 0)).compactMap { root?.child(at: $0)?.label }
            check(inserted.changedPages == 1 && titles.count == 3 && titles[1].contains("new page"), "an inserted sheet is shown as new (\(titles))")
        } else { check(false, "inserted sheet") }
        do {
            _ = try await DrawingCompare.make(old: dir.appendingPathComponent("none.pdf"), new: new, to: folder.appendingPathComponent("y.pdf"), progress: { _, _ in })
            check(false, "a missing file is reported")
        } catch { check(error.localizedDescription.contains("none.pdf"), "a missing file is reported") }
        model.select(base)
        await pause(200)
        base.markSaved()
        model.close(base)
        await pause(300)
    }

    static func testSession(_ model: AppModel, _ window: NSWindow, _ dir: URL) async {
        let names = ["Alpha.pdf", "Beta.pdf", "Gamma.pdf", "Delta.pdf"].map { dir.appendingPathComponent($0) }
        for (i, url) in names.enumerated() { fixture(url, pages: 5 + i) }
        // Start from an empty window, as after a launch.
        for tab in model.tabs { tab.markSaved() }
        model.splits = []
        func launch(opening: [URL] = []) async {
            for tab in model.tabs { tab.markSaved(); tab.documentUndo.removeAllActions() }
            model.pauseShown()
            model.splits = []
            let empty = PDFDocumentController(preferences: model.preferences)
            empty.owner = model
            model.sessionReady = false
            model.replaceTabs([empty], showing: empty)
            await pause(300)
            model.restoreSession(openingFile: !opening.isEmpty)
            if !opening.isEmpty { model.open(urls: opening) }
            await pause(300)
            await wait { !model.loading && model.controller.document != nil && model.controller.pdfView?.window != nil }
            await pause(500)
        }
        model.session.enabled = true
        defer { model.session.enabled = false; model.sessionReady = false }
        model.sessionReady = true
        for url in names.prefix(3) { _ = await show(url, model) }
        for tab in model.tabs where !names.contains(where: { $0 == tab.documentURL }) { model.close(tab) }
        guard let beta = model.tab(for: names[1]), let alpha = model.tab(for: names[0]) else { check(false, "session tabs"); return }
        model.select(alpha)
        await pause(300)
        alpha.goToPage(index: 4)
        await pause(200)
        model.select(beta)
        await pause(400)
        beta.goToPage(index: 2)
        beta.actualSize()
        beta.scale(by: 1.7)
        await pause(200)
        let origin = beta.pdfView!.pdfScrollView!.contentView.bounds.origin
        await pause(1300)
        // No saveSession() here: a crash must not lose the tabs either.
        await launch()
        check(model.tabs.map { $0.documentURL?.lastPathComponent } == ["Alpha.pdf", "Beta.pdf", "Gamma.pdf"], "the next launch reopens the tabs in order")
        check(model.controller.documentURL == names[1], "with the same one in front")
        check(model.tabs.filter { $0.document != nil }.count == 1, "the others load when first shown")
        let front = model.controller, now = front.pdfView?.pdfScrollView?.contentView.bounds.origin ?? .zero
        check(front.currentPageIndex == 2 && abs(front.pdfView!.scaleFactor - 1.7) < 0.01 && hypot(now.x - origin.x, now.y - origin.y) < 3,
              "at the same page, zoom and position (\(front.currentPageIndex), \(front.pdfView!.scaleFactor), \(now) from \(origin))")
        await picture(window.contentView!, "session")
        model.select(model.tabs[0])
        await wait { model.controller.document != nil && model.controller.pdfView?.window != nil }
        await pause(500)
        check(model.controller.currentPageIndex == 4 && !model.controller.isDeferred, "a waiting tab opens at its page")

        model.select(model.tabs[1])
        await pause(300)
        model.split(model.tabs[2])
        model.toggleLinked()
        await pause(500)
        model.saveSession()
        await launch(opening: [names[3]])
        check(model.tabs.count == 4 && model.controller.documentURL == names[3], "a clicked file opens in front of last time's tabs")
        check(model.splits.count == 1 && model.splits[0].linked && model.splits[0].left.tab.documentURL == names[1], "a split view comes back")
        model.select(model.splits[0].left.tab)
        await wait { model.splits[0].tabs.allSatisfy { $0.document != nil } }
        await pause(400)
        check(model.splits[0].tabs.allSatisfy { $0.document != nil && $0.pdfView?.window != nil }, "and loads both sides")

        try! FileManager.default.removeItem(at: names[0])
        model.saveSession()
        await launch(opening: [names[3]])
        model.select(model.tabs[0])
        await wait { model.controller.loadFailure != nil }
        check(model.controller.loadFailure != nil && model.controller.errorMessage == nil && model.tabs.count == 4, "a missing file says so in its tab")
        fixture(names[0], pages: 5)
        model.controller.loadDeferred()
        await wait { model.controller.document != nil }
        check(model.controller.document != nil && model.controller.loadFailure == nil, "Try Again opens it once it's back")

        // Reading places outlive the tab.
        let delta = model.tab(for: names[3])!
        model.select(delta)
        await wait { delta.document != nil && delta.pdfView?.window != nil }
        await pause(300)
        delta.goToPage(index: 6)
        await pause(200)
        model.close(delta)
        await pause(300)
        let reopened = await show(names[3], model)
        check(reopened.currentPageIndex == 6, "a closed PDF reopens at the page last read (\(reopened.currentPageIndex))")
        model.saveSession()
        model.preferences.reopenTabs = false
        model.sessionReady = false
        let kept = model.tabs.count
        model.restoreSession(openingFile: false)
        check(model.tabs.count == kept, "the setting turns reopening off")
        model.preferences.reopenTabs = true
        model.splits = []
        for tab in model.tabs.dropLast() { tab.markSaved(); model.close(tab) }
        await pause(300)

        // Command-W on the only PDF leaves the window open with nothing in it.
        let last = model.controller
        model.closeActive()
        await pause(300)
        check(model.isEmpty && model.controller !== last && last.pdfView?.window == nil, "closing the last PDF empties the window")
        check(window.isVisible && window.title == "pdfx", "and the window stays open")
        await picture(window.contentView!, "closed-last")
        let empty = model.controller
        model.closeActive()
        await pause(300)
        check(model.controller === empty && window.isVisible, "closing again does nothing")
        await pause(1200)
        check(model.session.saved?.tabs.isEmpty == true, "quitting then leaves nothing to reopen")
        await launch()
        check(model.isEmpty, "and the next launch starts empty")

        let first = await show(names[0], model)
        check(model.tabs == [first] && first.document != nil && first.pdfView?.window === window, "a PDF opens in the empty window")
        // The only PDF can close while the next one is still loading.
        model.open(url: names[1])
        model.close(first)
        check(model.isEmpty, "the last PDF closes while another loads")
        await wait { model.controller.document != nil && model.controller.pdfView?.window != nil }
        check(model.tabs.count == 1 && model.controller.documentURL == names[1] && model.controller.document != nil,
              "the loading PDF takes the empty tab's place")
    }
}
