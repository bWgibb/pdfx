import AppKit
import ScreenCaptureKit
import PDFKit
import PDFCustomCore

@MainActor enum AppTests {
    static var failures = 0
    static var checks = 0
    static var started = false
    static func check(_ condition: Bool, _ label: String) {
        checks += 1
        if !condition { failures += 1 }
        print(condition ? "PASS" : "FAIL", label)
        fflush(nil)
    }

    static func pause(_ ms: Int = 120) async { try? await Task.sleep(for: .milliseconds(ms)) }

    static func wait(_ condition: () -> Bool) async {
        for _ in 0..<200 {
            if condition() { return }
            await pause(25)
        }
    }

    static func removeFiles(_ dir: URL) {
        for folder in [dir, Recovery.folder, ScanReader.folder] { try? FileManager.default.removeItem(at: folder) }
    }

    static func rss() -> Int {
        var info = mach_task_basic_info()
        var size = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &size)
            }
        }
        return status == KERN_SUCCESS ? Int(info.resident_size / 1048576) : -1
    }

    static func fixture(_ url: URL, pages: Int) {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        for i in 1...pages {
            autoreleasepool {
                ctx.beginPDFPage(nil)
                ctx.setFillColor(CGColor(red: 0.06, green: 0.48, blue: 0.72, alpha: 1))
                ctx.fill(CGRect(x: 45, y: 585, width: 520, height: 90))
                ctx.textPosition = CGPoint(x: 50, y: 700)
                let line = NSAttributedString(string: "Jacket • Sample page \(i)", attributes: [.font: NSFont.systemFont(ofSize: 26)])
                CTLineDraw(CTLineCreateWithAttributedString(line), ctx)
                ctx.endPDFPage()
            }
        }
        ctx.closePDF()
    }

    static func key(_ value: String, _ flags: NSEvent.ModifierFlags = [], up: Bool = false, window: NSWindow) {
        let codes: [String: UInt16] = ["b":11,"o":31,"j":38,"k":40,"g":5,"f":3,"s":1,"z":6," ":49,"\r":36,"\u{f702}":123,"\u{f703}":124,"\u{1b}":53,"\u{7f}":51,"p":35,"[":33,"]":30]
        let event = NSEvent.keyEvent(with: up ? .keyUp : .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: value, charactersIgnoringModifiers: value, isARepeat: false, keyCode: codes[value.lowercased()] ?? 0)!
        if flags.contains(.command), let menu = NSApp.mainMenu {
            let handled = menu.performKeyEquivalent(with: event)
            if handled { return }
        }
        if flags.contains(.command), !up, window.performKeyEquivalent(with: event) { return }
        window.sendEvent(event)
    }

    /// Command-B hides and shows the sidebar wherever the keyboard focus is.
    static func testSidebarKey(_ c: PDFDocumentController, _ view: CustomPDFView, _ window: NSWindow, wide: CGFloat) async {
        func press(_ shown: Bool, _ label: String) async {
            key("b", .command, window: window)
            await pause(250)
            check(c.showSidebar == shown && (abs(view.bounds.width - wide) < 2) == shown, label)
        }
        c.focusViewer()
        await press(false, "Command-B hides the sidebar")
        check(view.bounds.width > wide + 100 && window.firstResponder === view, "the page takes the sidebar's space and keeps the keyboard")
        await press(true, "Command-B shows the sidebar again")
        c.requestFocus(.search)
        await pause()
        check(window.firstResponder is NSTextView, "search field focused")
        await press(false, "Command-B hides the sidebar from the search field")
        check(window.firstResponder is NSTextView, "the search field keeps the keyboard")
        await press(true, "Command-B shows the sidebar from the search field")
        c.focusViewer()
        // A click in a sidebar list gives it the keyboard.
        let mode = c.sidebarMode
        guard let page = c.document?.page(at: 0) else { check(false, "page for the comments list"); return }
        c.addAnnotation(PDFAnnotation(bounds: CGRect(x: 90, y: 450, width: 85, height: 60), forType: .square, withProperties: nil),
                        to: page, actionName: "Sidebar check")
        c.sidebarMode = .comments
        await pause(400)
        let list = window.contentView.flatMap { descendants($0).first { $0 is NSTableView } }
        check(list.map { window.makeFirstResponder($0) && window.firstResponder === $0 } ?? false, "comments list has the keyboard")
        await press(false, "Command-B hides the sidebar from its own list")
        check(window.firstResponder === view, "the page takes the keyboard from a hidden sidebar (\(type(of: window.firstResponder!)))")
        let index = c.currentPageIndex
        key("j", window: window)
        await pause()
        check(c.currentPageIndex == index + 1, "J turns the page after the sidebar is hidden")
        c.goToPage(index: index)
        await pause()
        await press(true, "Command-B shows the sidebar after its list had focus")
        c.documentUndo.undo()
        c.sidebarMode = mode
        c.focusViewer()
        await pause(250)
    }

    static func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    /// The window as it looks on screen, or nil when the tests run offscreen.
    static func screenImage(of view: NSView) async -> NSBitmapImageRep? {
        guard #available(macOS 14.4, *), ProcessInfo.processInfo.environment["PDF_OFFSCREEN"] == nil,
              let content = try? await SCShareableContent.currentProcess,
              let window = content.windows.first(where: { Int($0.windowID) == view.window?.windowNumber }) else { return nil }
        let config = SCStreamConfiguration()
        config.width = Int(window.frame.width)
        config.height = Int(window.frame.height)
        config.showsCursor = false
        do {
            let filter = SCContentFilter(desktopIndependentWindow: window)
            return NSBitmapImageRep(cgImage: try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config))
        } catch { print("window image unavailable", error) }
        return nil
    }

    static func snapshot(_ view: NSView, name: String) async {
        if let image = await screenImage(of: view) { inspect(image, name: name); return }
        let bounds = view.bounds
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: bounds) else { check(false, "snapshot"); return }
        view.cacheDisplay(in: bounds, to: bitmap)
        if let pdf = NSApp.windows.compactMap({ $0.contentView }).flatMap({ descendants($0) }).compactMap({ $0 as? CustomPDFView }).first,
           let page = pdf.currentPage, let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext {
            // cacheDisplay omits tiled surfaces. Exercise PDFView's own draw method at its visible coordinates.
            let rect = pdf.convert(pdf.convert(page.bounds(for: .cropBox), from: page), to: nil)
            context.clip(to: pdf.convert(pdf.bounds, to: nil))
            context.translateBy(x: rect.minX, y: rect.minY)
            context.scaleBy(x: pdf.scaleFactor, y: pdf.scaleFactor)
            pdf.draw(page, to: context)
        }
        inspect(bitmap, name: name)
    }

    static func inspect(_ bitmap: NSBitmapImageRep, name: String) {
        let data = bitmap.representation(using: .png, properties: [:])!
        try! data.write(to: URL(fileURLWithPath: ".build/native/\(name).png"))
        var blue = 0
        for x in stride(from: bitmap.pixelsWide / 3, to: bitmap.pixelsWide, by: 12) {
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 12) {
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                   color.blueComponent > 0.55, color.blueComponent - color.redComponent > 0.4, color.greenComponent - color.redComponent > 0.15 { blue += 1 }
            }
        }
        check(blue > 80, "rendered fixture band at visible page coordinates (\(blue) samples)")
    }

    static func run(_ model: AppModel, delegate: AppDelegate) async {
        // A test build opened from Finder or Spotlight must not run the suite: it writes into .build and quits.
        let env = ProcessInfo.processInfo.environment
        guard env["PDFX_APP_TESTS"] != nil, env["LAUNCH_PROBE"] == nil, !started else { return }
        started = true
        // The test binary has no app bundle, so load the bundled fonts from the source tree.
        TextMarkup.registerBundledFonts(from: URL(fileURLWithPath: "Store/Resources"))
        if env["PDFX_FLIP_BENCHMARK"] != nil {
            do { try await benchmarkFlips(model.controller); exit(0) }
            catch { print("Flip benchmark failed", error); exit(1) }
        }
        if ProcessInfo.processInfo.environment["PDFX_TOOL_BENCHMARK"] != nil {
            do { try await benchmarkTools(model.controller); exit(0) }
            catch { print("Tool benchmark failed", error); exit(1) }
        }
        if let file = ProcessInfo.processInfo.environment["PDFX_BENCHMARK"] {
            do { try await benchmark(model, source: URL(fileURLWithPath:file)); exit(0) }
            catch { print("Benchmark failed", error); exit(1) }
        }
        await pause(500)
        let c = model.controller
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { removeFiles(dir) }
        let sample = dir.appendingPathComponent("Plan • résumé #1.PDF")
        let large = dir.appendingPathComponent("long.pdf")
        let broken = dir.appendingPathComponent("broken.pdf")
        let output = dir.appendingPathComponent("edited.pdf")
        let flat = dir.appendingPathComponent("flattened.pdf")
        fixture(sample, pages: 5)
        try! Data("not a PDF".utf8).write(to: broken)
        if env["LINKS_ONLY"] != nil {
            await testLinks(model, delegate, dir)
            print("TOTAL", checks, "FAILURES", failures)
            removeFiles(dir)
            exit(failures == 0 ? 0 : 1)
        }
        print("empty RSS", rss())
        check(c.pdfView == nil && c.document == nil, "launch empty")
        if let empty = NSApp.windows.first(where: { $0.isVisible }) {
            key("o", .command, window: empty)
            await pause(550)
            guard let panel = model.openPanel else { check(false, "Open panel"); exit(1) }
            check(panel.isVisible && panel.allowsMultipleSelection && panel.allowedContentTypes == [.pdf], "Command-O displays native PDF picker")
            panel.cancel(nil)
            await wait { model.openPanel == nil }
            check(model.openPanel == nil && c.document == nil, "cancel picker")
        }
        let baseline = Date()
        model.finishOpen(.OK, selections: [sample])
        await wait { c.pdfView?.visiblePages.first != nil && c.pdfView?.window != nil }
        print("first visible page ms", Int(-baseline.timeIntervalSinceNow * 1000))
        guard let view = c.pdfView, let window = view.window, let page = c.document?.page(at: 0) else {
            check(false, "mounted viewer"); exit(1)
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window.setContentSize(NSSize(width: 1150, height: 800))
        window.makeKeyAndOrderFront(nil)
        await pause(650)
        check(window.isVisible && view.document === c.document && view.visiblePages.contains(page) && view.bounds.width > 300, "visible viewer after launch then Open")
        await snapshot(window.contentView!, name: "reader")
        check(c.thumbnails?.controller === c, "thumbnails attached")
        check(view.displayMode == .singlePage && view.visiblePages.count == 1, "single-page default")
        let pageRect = view.convert(page.bounds(for: .cropBox), from: page)
        check(abs(view.bounds.maxY - pageRect.maxY) < 25, "first page starts at top")
        check(c.fitMode == .page && pageRect.minX >= view.bounds.minX - 1 && pageRect.maxX <= view.bounds.maxX + 1 &&
              pageRect.minY >= view.bounds.minY - 1 && pageRect.maxY <= view.bounds.maxY + 1 &&
              (pageRect.height > view.bounds.height - 30 || pageRect.width > view.bounds.width - 30),
              "opens at Fit Page: whole first page visible and filling the view (\(Int(pageRect.width))x\(Int(pageRect.height)) in \(Int(view.bounds.width))x\(Int(view.bounds.height)))")
        if let thumbs = c.thumbnails {
            func marked(_ image: NSImage?) -> Bool {
                guard let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return false }
                let bitmap = NSBitmapImageRep(cgImage: cg)
                // Center of the red square on the 612 x 792 fixture, in top-down bitmap coordinates.
                guard let color = bitmap.colorAt(x: cg.width * 132 / 612, y: cg.height * 312 / 792)?
                    .usingColorSpace(.sRGB) else { return false }
                return color.redComponent > 0.8 && color.greenComponent < 0.4 && color.blueComponent < 0.4
            }
            func waitForPreview(replacing prior: NSImage?) async {
                await wait {
                    thumbs.displayIfNeeded()
                    return thumbs.cachedImage(0) != nil && thumbs.cachedImage(0) !== prior && thumbs.cachedImage(1) != nil
                }
            }
            await waitForPreview(replacing: nil)
            let cover = thumbs.cachedImage(0)
            let neighbor = thumbs.cachedImage(1)
            let mark = PDFAnnotation(bounds: CGRect(x: 90, y: 450, width: 85, height: 60), forType: .square, withProperties: nil)
            mark.interiorColor = .red
            c.addAnnotation(mark, to: page, actionName: "Preview check")
            await waitForPreview(replacing: cover)
            let changed = thumbs.cachedImage(0)
            check(cover != nil && !marked(cover) && marked(changed), "edit paints mark in changed preview")
            check(neighbor != nil && neighbor === thumbs.cachedImage(1), "edit preserves unrelated preview")
            c.documentUndo.undo()
            await waitForPreview(replacing: changed)
            let restored = thumbs.cachedImage(0)
            check(restored != nil && !marked(restored) && neighbor === thumbs.cachedImage(1) && !c.isDirty,
                  "undo removes mark from only the changed preview")
            c.documentUndo.redo()
            await waitForPreview(replacing: restored)
            check(marked(thumbs.cachedImage(0)) && neighbor === thumbs.cachedImage(1) && c.isDirty,
                  "redo repaints mark and preserves unrelated preview")
            c.documentUndo.undo()
            await pause()
        }
        c.scale(by:1.75)
        let priorScale = view.scaleFactor
        let priorOrigin = view.pdfScrollView!.contentView.bounds.origin
        for index in [3,1,4,2] { c.goToPage(index:index) }
        await pause(200)
        let newOrigin = view.pdfScrollView!.contentView.bounds.origin
        check(c.currentPageIndex == 2 && view.currentPage === c.document?.page(at:2) &&
              view.visiblePages.contains(view.currentPage!) && c.thumbnails?.selected == 2,
              "rapid jumps display and select the last requested page")
        check(abs(view.scaleFactor-priorScale)<0.001 && hypot(newOrigin.x-priorOrigin.x,newOrigin.y-priorOrigin.y)<2,
              "direct jumps preserve manual zoom and scroll position")
        c.goToPage(index:0)
        c.fitWidth()
        await pause(200)
        if let draft = view.preview(on: page) {
            draft.begin(at: CGPoint(x: 50, y: 420), mode: .freehand, style: AnnotationStyle())
            for i in 1...511 {
                draft.append(CGPoint(x: 50 + CGFloat(i), y: 420 + 25 * sin(CGFloat(i) / 17)))
            }
            let pieces = draft.layer?.sublayers?.compactMap { $0 as? CAShapeLayer } ?? []
            let ink = draft.annotation()
            check(pieces.count == 5 && pieces.allSatisfy { $0.path != nil }, "long stroke keeps completed segments visible")
            if let ink, let path = ink.paths?.first {
                check(path.elementCount >= 512 && abs(path.bounds.minX + ink.bounds.minX - 50) < 1 &&
                      abs(path.currentPoint.x + ink.bounds.minX - 561) < 1, "segmented preview produces one complete PDF ink path")
            } else { check(false, "long ink annotation") }
            draft.removeFromSuperview()
        }
        if ProcessInfo.processInfo.environment["SIDEBAR_ONLY"] != nil {
            await testSidebarKey(c, view, window, wide: view.bounds.width)
            print("TOTAL", checks, "FAILURES", failures)
            removeFiles(dir)
            exit(failures == 0 ? 0 : 1)
        }
        if ProcessInfo.processInfo.environment["SPLIT_ONLY"] != nil {
            await testSplit(model, window, dir)
            print("TOTAL", checks, "FAILURES", failures)
            removeFiles(dir)
            exit(failures == 0 ? 0 : 1)
        }
        if ProcessInfo.processInfo.environment["DRAG_ONLY"] != nil {
            await testFileDrag(model, window, dir)
            print("TOTAL", checks, "FAILURES", failures)
            removeFiles(dir)
            exit(failures == 0 ? 0 : 1)
        }
        if ProcessInfo.processInfo.environment["PRINT_ONLY"] != nil {
            await testPrinting(model, window, dir)
            print("TOTAL", checks, "FAILURES", failures)
            removeFiles(dir)
            exit(failures == 0 ? 0 : 1)
        }
        if env["SAFETY_ONLY"] != nil {
            await testSafety(model, window, dir)
            print("TOTAL", checks, "FAILURES", failures)
            removeFiles(dir)
            exit(failures == 0 ? 0 : 1)
        }
        if env["FEATURES_ONLY"] != nil {
            await testFeatures(model, window, dir)
            print("TOTAL", checks, "FAILURES", failures)
            removeFiles(dir)
            exit(failures == 0 ? 0 : 1)
        }
        await testMarkup(c, view, window, sample)
        await testComments(c, view, window)
        await testSelection(c, view, window)
        await testPages(c, view, window)
        if ProcessInfo.processInfo.environment["MARKS_ONLY"] != nil {
            print("TOTAL", checks, "FAILURES", failures)
            removeFiles(dir)
            exit(failures == 0 ? 0 : 1)
        }
        c.open(url: sample)
        await c.openTask?.value
        await pause(500)
        guard let page = c.document?.page(at: 0) else { exit(1) }
        if ProcessInfo.processInfo.environment["TABS_ONLY"] != nil {
            fixture(output, pages: 4)
            fixture(large, pages: 12)
            c.open(url: large)
            await c.openTask?.value
            await pause(300)
            await testTabs(model, delegate, window, dir, sample, output, broken)
            print("TOTAL", checks, "FAILURES", failures)
            removeFiles(dir)
            exit(failures == 0 ? 0 : 1)
        }
        key("j", window: window)
        await pause()
        check(c.currentPageIndex == 1, "J advances page")
        key("k", window: window)
        await pause()
        check(c.currentPageIndex == 0, "K returns")
        let left = "\u{f702}", right = "\u{f703}"
        let arrows: NSEvent.ModifierFlags = [.function, .numericPad]
        key(right, arrows, window: window)
        await pause()
        check(c.currentPageIndex == 1, "right arrow advances page")
        key(left, arrows, window: window)
        await pause()
        check(c.currentPageIndex == 0, "left arrow returns")
        c.scale(by: 3)
        await pause()
        key(right, arrows, window: window)
        await pause()
        check(c.currentPageIndex == 1, "right arrow turns a zoomed page")
        key(left, arrows, window: window)
        await pause()
        check(c.currentPageIndex == 0, "left arrow turns a zoomed page back")
        c.fitPage()
        c.setContinuous(true)
        await pause()
        check(c.isContinuous, "toolbar shows up and down in continuous view")
        key(right, arrows, window: window)
        await pause()
        check(c.currentPageIndex == 0, "right arrow leaves the page in continuous view")
        c.setContinuous(false)
        await pause()
        check(!c.isContinuous, "toolbar shows left and right in single-page view")
        key("f", .command, window: window)
        await pause()
        check(window.firstResponder is NSTextView, "Command-F focuses search")
        if let field = window.firstResponder as? NSTextView {
            field.selectAll(nil)
            field.insertText("jacket", replacementRange: field.selectedRange())
            key("\r", window: window)
        }
        await pause(250)
        await wait { !c.searching }
        check(c.searchResults.count == 5 && c.selectedSearchIndex == 0, "search hits and first selection")
        key("g", .command, window: window)
        await pause()
        check(c.selectedSearchIndex == 1, "Command-G")
        key("\u{1b}", window: window)
        await pause()
        check(window.firstResponder === view, "Escape returns to reader")
        c.resetSearch()
        c.focusViewer()
        key("g", window: window)
        await pause()
        if let field = window.firstResponder as? NSTextView {
            field.selectAll(nil)
            field.insertText("4", replacementRange: field.selectedRange())
            key("\r", window: window)
        }
        await pause()
        check(c.currentPageIndex == 3, "G then page and Return")
        c.goToPage(index: Int.min)
        c.goToPage(index: Int.max)
        c.goToPage(index: 0)
        c.focusViewer()
        await pause()
        key("r", window: window)
        key(" ", window: window)
        check(c.toolState.activeMode == .pan, "temporary pan")
        key(" ", up: true, window: window)
        check(c.toolState.activeMode == .rectangle, "release restores tool")
        func drag(_ start: NSPoint, _ end: NSPoint) {
            for (kind, point) in [(NSEvent.EventType.leftMouseDown, start), (.leftMouseDragged, end), (.leftMouseUp, end)] {
                let loc = view.convert(view.convert(point, from: page), to: nil)
                let e = NSEvent.mouseEvent(with: kind, location: loc, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                window.sendEvent(e)
            }
        }
        check(!c.fadeEnabled, "Fade defaults off")
        key("f", window: window)
        await pause()
        check(c.fadeEnabled && c.toolState.activeMode == .rectangle, "F toggles Fade without changing tool")
        key("d", window: window)
        await pause()
        check(c.fadeEnabled && c.toolState.activeMode == .freehand, "Fade stays on when switching to Pen")
        let oldPreferences = c.preferences
        c.preferences.annotationStyle = AnnotationStyle()
        c.preferences.fadeDuration = 2
        c.setToolMode(.freehand)
        func strokes() -> [MarkPreview] { view.documentView?.subviews.compactMap { $0 as? MarkPreview } ?? [] }
        for i in 0...64 {
            let angle = Double(i) * .pi / 32
            let point = NSPoint(x: 250 + cos(angle) * 62, y: 520 + sin(angle) * 62)
            let loc = view.convert(view.convert(point, from: page), to: nil)
            let event = NSEvent.mouseEvent(with: i == 0 ? .leftMouseDown : i == 64 ? .leftMouseUp : .leftMouseDragged,
                location: loc, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            window.sendEvent(event)
        }
        await pause(140)
        let first = strokes().first
        check(first?.layer?.animation(forKey: "fade")?.duration == 2 && first?.layer?.presentation()?.opacity == 1, "Fade Pen holds for default duration")
        check((first?.ink.bounds.width ?? 999) < 135 && (first?.ink.contentsScale ?? 0) >= 1, "local Fade Pen raster bounds")
        check(first?.ink.strokeColor == NSColor(rgba: .red).cgColor && first?.ink.lineCap == .round && first?.ink.path?.boundingBoxOfPath.width ?? 0 > 120, "red vector circle and round caps")
        if let first, let center = first.ink.path?.boundingBoxOfPath {
            let point = view.convert(first.convert(NSPoint(x: center.midX, y: center.midY), to: view), to: page)
            check(hypot(point.x - 250, point.y - 520) < 1, "Fade Pen follows PDF coordinates")
        }
        check(!c.isDirty && c.activeUndoManager?.canUndo != true && page.annotations.isEmpty, "temporary stroke leaves PDF and undo untouched")
        let copy = c.document?.dataRepresentation().flatMap { PDFDocument(data: $0) }
        check(copy?.page(at: 0)?.annotations.isEmpty == true, "serialized PDF excludes Fade Pen")
        c.preferences.fadeDuration = 0.5
        c.preferences.annotationStyle.lineWidth = 6
        c.preferences.annotationStyle.color = .blue
        c.setToolMode(.freehand)
        drag(NSPoint(x: 180, y: 540), NSPoint(x: 220, y: 580))
        await pause(100)
        check(strokes().count == 2 && strokes().last?.ink.lineWidth == 6 && strokes().last?.ink.strokeColor == NSColor(rgba: .blue).cgColor, "adjustable independent strokes")
        await pause(520)
        check(strokes().count == 1 && strokes().first === first, "shorter stroke removed first")
        await pause(1030)
        let opacity = first?.layer?.presentation()?.opacity ?? -1
        check(opacity > 0 && opacity < 1, "partial opacity during fade")
        await pause(450)
        check(strokes().isEmpty, "faded layers released")
        for mode in [ToolMode.rectangle, .line, .arrow] {
            c.setToolMode(mode)
            drag(NSPoint(x: 240, y: 520), NSPoint(x: 120, y: 560))
            check(strokes().last?.mode == mode && strokes().last?.ink.path != nil && page.annotations.isEmpty && !c.isDirty, "temporary " + mode.rawValue)
        }
        if let match = c.document?.findString("Jacket", withOptions: []).first {
            view.setCurrentSelection(match, animate: false)
            c.setToolMode(.highlight)
            check(strokes().count == 4 && page.annotations.isEmpty && !c.isDirty, "temporary highlight")
        }
        c.setToolMode(.textNote)
        AnnotationToolController.addTextNote(at: view.convert(NSPoint(x: 185, y: 540), from: page), in: view, controller: c)
        await pause(90)
        if let field = window.firstResponder as? NSTextView {
            field.insertText("Test temporary note", replacementRange: field.selectedRange())
            key("\r", window: window)
            await pause(80)
            check(strokes().last?.layer?.animation(forKey: "fade") != nil && !c.isDirty, "temporary note fades on Return")
        } else { check(false, "temporary note accepts typing") }
        await pause(670)
        check(strokes().isEmpty && page.annotations.isEmpty && !c.isDirty && c.activeUndoManager?.canUndo != true, "all temporary marks removed without edits")
        c.focusViewer()
        key("f", window: window)
        check(!c.fadeEnabled, "F restores permanent mode")

        c.setToolMode(.rectangle)
        await pause()
        drag(NSPoint(x: 80, y: 560), NSPoint(x: 190, y: 500))
        await pause(200)
        check(c.isDirty && page.annotations.count == 1 && c.selectedAnnotation?.type == "Square", "mouse rectangle")
        check(page.annotations.first?.border?.lineWidth == 6 && page.annotations.first?.color == NSColor(rgba: .blue), "global colour and weight carry into box")
        c.preferences = oldPreferences
        check(c.activeUndoManager?.canUndo == true, "undo available")
        key("z", .command, window: window)
        await pause()
        check(page.annotations.isEmpty && !c.isDirty, "undo rectangle to clean state")
        key("Z", [.command, .shift], window: window)
        await pause()
        check(page.annotations.count == 1 && c.isDirty, "redo rectangle")
        for (mode, y) in [(ToolMode.line, 470), (.arrow, 410), (.freehand, 350)] {
            c.setToolMode(mode)
            await pause()
            drag(NSPoint(x: 90, y: y), NSPoint(x: 245, y: y - 30))
            await pause()
        }
        check(page.annotations.count == 4, "line, arrow, ink")
        for factor in [1.0, 1.5, 3.0] {
            view.scaleFactor = factor
            view.go(to: CGRect(x: 60, y: 330, width: 200, height: 240), on: page)
            await pause(330)
            let layers = view.markupLayers
            let target = window.backingScaleFactor * factor
            print("SCALE", target, layers.map { $0.contentsScale })
            check(layers.count == 4 && layers.allSatisfy { abs($0.contentsScale - target) < 0.01 }, "markup resolution at " + String(factor))
        }
        c.fitWidth()
        await pause()
        let firstLine = page.annotations.first { $0.type == "Line" }
        if let firstLine {
            check(abs(firstLine.bounds.minX + firstLine.startPoint.x - 90) < 1 && abs(firstLine.bounds.minY + firstLine.startPoint.y - 470) < 1, "annotation-local line geometry")
        }
        check(page.annotations.contains(where: { $0.endLineStyle == .closedArrow }), "arrow ending")
        c.save(to: output)
        let saved = PDFDocument(url: output)
        check(!c.isDirty && saved?.page(at: 0)?.annotations.count == 4 && PDFDocument(url: sample)?.page(at: 0)?.annotations.isEmpty == true, "Save As and original preservation")
        check(saved?.page(at: 0)?.annotations.last?.paths?.first?.elementCount == 2, "ink survived round trip")
        c.save(to: flat, flatten: true)
        let exported = PDFDocument(url: flat)
        check(exported?.pageCount == 5 && exported?.page(at: 0)?.annotations.isEmpty == true && page.annotations.count == 4, "flatten without mutating editor")
        check(c.errorMessage == nil, "no unexpected write errors")
        c.save(to: output, flatten: true)
        check(c.errorMessage != nil && PDFDocument(url: output)?.page(at: 0)?.annotations.count == 4, "prevent flatten over source")
        c.errorMessage = nil
        c.setToolMode(.textNote)
        await pause()
        AnnotationToolController.addTextNote(at: view.convert(NSPoint(x: 170, y: 570), from: page), in: view, controller: c)
        await pause()
        if let field = window.firstResponder as? NSTextView {
            field.insertText("Initial note", replacementRange: field.selectedRange())
            key("\r", window: window)
            await pause()
        }
        if let note = c.selectedAnnotation {
            c.updateNote(note, text: "Verify change")
            await pause()
            key("s", .command, window: window)
            await pause()
            check(!c.isDirty && PDFDocument(url: output)?.page(at: 0)?.annotations.contains(where: { $0.contents == "Verify change" }) == true, "Command-S persists edited note")
            c.focusViewer()
            key("\u{7f}", window: window)
            await pause()
            check(c.isDirty && page.annotations.count == 4, "delete selected note")
            c.activeUndoManager?.undo()
            check(!c.isDirty && page.annotations.count == 5, "undo to save point")
        } else { check(false, "note selected") }
        c.setToolMode(.selectText)
        if let match = c.document?.findString("Jacket", withOptions: []).first {
            view.setCurrentSelection(match, animate: false)
            c.setToolMode(.highlight)
            check(page.annotations.last?.type == "Highlight", "highlight existing selection")
        } else { check(false, "find highlight text") }
        let existing = c.document
        model.open(url: output)
        await c.openTask?.value
        check(c.document === existing && c.isDirty, "reopening unsaved file keeps edits")
        model.finishOpen(.cancel, selections: [sample])
        check(c.document === existing && c.isDirty, "cancel leaves edited file alone")
        c.save(to: dir.appendingPathComponent("absent/fail.pdf"))
        check(c.isDirty && c.errorMessage != nil, "write failure keeps dirty state")
        c.errorMessage = nil
        c.save()
        check(!c.isDirty && c.errorMessage == nil, "repeat atomic save")
        c.errorMessage = nil
        try! Data(contentsOf: sample).write(to: output)
        try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 5)], ofItemAtPath: output.path)
        c.save()
        check(c.errorMessage != nil, "external modification blocks overwrite")
        c.errorMessage = nil
        c.open(url: broken)
        await c.openTask?.value
        check(c.errorMessage != nil && c.document === view.document && c.documentURL == output, "malformed PDF preserves previous document")
        c.errorMessage = nil
        c.open(url: sample)
        await c.openTask?.value
        await pause(300)
        let provider = NSItemProvider(object: sample as NSURL)
        check(model.acceptDrop([provider]), "accept dropped file URL")
        await wait { c.documentURL == sample }
        check(c.documentURL == sample && view.document?.pageCount == 5, "drop loads through reader")
        delegate.application(NSApp, open: [sample])
        await c.openTask?.value
        await pause()
        check(model.tabs.count == 1 && view.document?.pageCount == 5 && c.documentURL == sample && c.activeUndoManager?.canUndo != true, "Finder duplicate focuses tab")
        check(view.displayMode == .singlePage, "single page on replacement")
        c.setToolMode(.pan)
        c.goToPage(index: 1)
        // Panning and cursor-anchored zoom need a page larger than the view; the file opened at Fit Page.
        c.fitWidth()
        await pause()
        let startY = view.pdfScrollView!.contentView.bounds.minY
        let center = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
        for (kind, offset) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseDragged, 60.0), (.leftMouseUp, 60.0)] {
            let loc = view.convert(NSPoint(x: center.x, y: center.y + offset), to: nil)
            window.sendEvent(NSEvent.mouseEvent(with: kind, location: loc, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
        check(abs(view.pdfScrollView!.contentView.bounds.minY - startY) > 10, "pan moves the scroll clip")
        let before = view.scaleFactor
        let anchor = view.currentPage!
        let anchorPoint = view.convert(center, to: anchor)
        c.zoomIn(centeredAt: center)
        let projected = view.convert(anchorPoint, from: anchor)
        check(hypot(projected.x - center.x, projected.y - center.y) < 2, "cursor remains anchored during zoom")
        check(view.scaleFactor > before, "zoom in")
        c.zoomOut(centeredAt: center)
        check(abs(view.scaleFactor - before) < 0.01, "zoom round trip")
        c.actualSize()
        check(abs(view.scaleFactor - 1) < 0.01, "actual size")
        c.focusViewer()
        c.scale(by: 2.5, centeredAt: center)
        let zoomedPage = view.currentPage!
        key("z", window: window)
        await pause(240)
        func fits(_ page: PDFPage) -> Bool {
            let rect = view.convert(page.bounds(for: view.displayBox), from: page)
            return view.currentPage === page && view.bounds.insetBy(dx: 1, dy: 1).contains(rect)
                && (rect.width > view.bounds.width - 40 || rect.height > view.bounds.height - 40)
        }
        func checkFit(_ name: String) {
            let scroll = view.pdfScrollView!
            let clip = scroll.contentView
            let page = view.currentPage!
            let rect = view.convert(page.bounds(for: view.displayBox), from: page)
            print("GEOM", name, view.bounds.size, clip.bounds, clip.documentRect, scroll.documentView!.frame, rect, view.pageBreakMargins, scroll.verticalScroller?.isHidden as Any, scroll.horizontalScroller?.isHidden as Any, view.scaleFactor, view.scaleFactorForSizeToFit)
            check(fits(page) && clip.documentRect.height <= clip.bounds.height + 0.001 && clip.documentRect.width <= clip.bounds.width + 0.001 && scroll.verticalScroller?.isEnabled != true && scroll.horizontalScroller?.isEnabled != true, name + " no scroll")
        }
        checkFit("Z after zoom")
        check(fits(zoomedPage), "Z fits whole current page after zoom")
        key("1", .command, window: window)
        await pause()
        check(abs(view.scaleFactor - 1) < 0.01, "Command-1 retains actual size")
        key("z", window: window)
        await pause()
        check(fits(zoomedPage), "Z restores fit from actual size")
        checkFit("Z from actual size")
        let initialFrame = window.frame
        for size in [NSSize(width: 1011, height: 813), NSSize(width: 1254, height: 944), NSSize(width: 1120, height: 695)] {
            window.setContentSize(size)
            await pause(180)
            checkFit("resize")
            key("z", window: window)
            await pause()
            checkFit("repeat Z")
        }
        window.setFrame(initialFrame, display: true)
        await pause(200)
        let tools = NSApp.mainMenu?.items.first(where: { $0.title == "Tools" })?.submenu?.items.map(\.title) ?? []
        check(ToolMode.allCases.allSatisfy { tools.contains($0.labeled($0.displayName)) }, "all Tools menu shortcuts")
        func dragDivider(_ delta: CGFloat, clicks: Int = 1, from point: NSPoint? = nil, live: (() -> Void)? = nil) async {
            let origin = point ?? view.convert(NSPoint(x: -3.5, y: view.bounds.midY), to: nil)
            for (kind, dx) in [(NSEvent.EventType.leftMouseDown, CGFloat.zero), (.leftMouseDragged, delta * 0.1), (.leftMouseDragged, delta), (.leftMouseUp, delta)] {
                let location = NSPoint(x: origin.x + dx, y: origin.y)
                let e = NSEvent.mouseEvent(with: kind, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
                NSApp.sendEvent(e)
                await pause(45)
                if kind == .leftMouseDragged { live?() }
            }
        }
        if let root = window.contentView {
            check(NSApp.modalWindow == nil && window.attachedSheet == nil, "no modal window after Open")
            let originalWidth = view.bounds.width
            await dragDivider(-125, from: view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil))
            await pause()
            check(c.showSidebar && abs(view.bounds.width - originalWidth) < 1, "drag on PDF never resizes sidebar")
            await dragDivider(-80, from: view.convert(NSPoint(x: 25, y: view.bounds.midY), to: nil))
            await pause()
            check(abs(view.bounds.width - originalWidth) < 1, "crossing divider from PDF cannot start resize")
            let wide = root.bounds.width - 213
            await dragDivider(302 - (view.convert(.zero as NSPoint, to: nil).x - 7))
            await pause(300)
            check(abs(wide - view.bounds.width - 96) < 2, "sidebar drag resizes viewer")
            check(fits(zoomedPage), "page stays fitted during sidebar resize")
            checkFit("sidebar resize")
            func click(_ point: NSPoint) async {
                let now = ProcessInfo.processInfo.systemUptime
                let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: now, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: now + 0.075, windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0)!
                NSApp.postEvent(down, atStart: false)
                NSApp.postEvent(up, atStart: false)
                await pause(300)
            }
            let barY = view.convert(NSPoint(x: 0, y: view.bounds.maxY), to: nil).y + 21
            await click(NSPoint(x: root.bounds.midX + 18, y: barY))
            check(c.toolState.activeMode == .freehand, "toolbar selects Pen")
            await click(NSPoint(x: root.bounds.midX + 264, y: barY))
            check(c.fadeEnabled && c.toolState.activeMode == .freehand, "toolbar toggles Fade")
            await click(NSPoint(x: root.bounds.midX + 264, y: barY))
            check(!c.fadeEnabled, "toolbar toggles Fade off")
            for (dx, name) in [(136.0, "colour"), (193.0, "weight"), (333.0, "timer")] {
                let windows = Set(NSApp.windows.filter { $0.isVisible && $0.alphaValue > 0.1 }.map(\.windowNumber))
                await click(NSPoint(x: root.bounds.midX + dx, y: barY))
                let popup = NSApp.windows.first { $0.isVisible && !windows.contains($0.windowNumber) && $0.frame.width > 65 }
                check(popup != nil, "toolbar opens " + name)
                await click(NSPoint(x: 60, y: barY))
                await pause(160)
            }
            c.setToolMode(.selectText)
            c.focusViewer()
            await pause()
            func tab(_ mode: SidebarMode) async {
                let segment = CGFloat(SidebarMode.allCases.firstIndex(of: mode)!)
                guard let picker = descendants(window.contentView!).compactMap({ $0 as? NSSegmentedControl })
                    .first(where: { $0.segmentCount == SidebarMode.allCases.count }) else { check(false, "sidebar tabs"); return }
                let frame = picker.convert(picker.bounds, to: nil)
                await click(NSPoint(x: frame.minX + frame.width * (segment + 0.5) / CGFloat(picker.segmentCount), y: frame.midY))
                check(c.sidebarMode == mode, "click \(mode.rawValue) tab")
            }
            await tab(.comments)
            await tab(.outline)
            await dragDivider(-40)
            await pause(200)
            check(abs(wide - view.bounds.width - 56) < 2, "outline drag resizes viewer")
            await tab(.thumbnails)
            if let thumbs = c.thumbnails {
                if let index = thumbs.frames.indices.first(where: {
                    let rect = thumbs.frames[$0]
                    return $0 != c.currentPageIndex && thumbs.visibleRect.contains(NSPoint(x: rect.midX, y: rect.midY))
                }) {
                    let rect = thumbs.frames[index]
                    let point = thumbs.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
                    await click(point)
                    check(view.currentPage === c.document?.page(at: index), "click thumbnail navigates")
                    check(thumbs.selected == index, "thumbnail selection tracks active page")
                } else { check(false, "no alternate thumbnail") }
            } else { check(false, "thumbnail view remounted") }
            c.fitWidth()
            await pause()
            var lastWidth = c.thumbnails?.frames.first?.width ?? 0
            var lastScale = view.scaleFactor
            await dragDivider(100, live: {
                let width = c.thumbnails?.frames.first?.width ?? 0
                check(width > lastWidth && view.scaleFactor < lastScale, "live thumbnail and main PDF resize before mouse-up")
                lastWidth = width
                lastScale = view.scaleFactor
            })
            await dragDivider(-100)
            c.fitPage()
            await pause()
            await click(NSPoint(x: root.bounds.midX - 240, y: barY))
            check(c.toolState.activeMode == .rectangle, "toolbar click selects Box")
            check(abs(wide - view.bounds.width - 56) < 2, "tool click leaves sidebar alone")
            c.setToolMode(.selectText)
            await testSidebarKey(c, view, window, wide: wide - 56)
            check(abs(wide - view.bounds.width - 56) < 2, "width survives hide and show")
            await dragDivider(0)
            await dragDivider(0, clicks: 2)
            await pause(200)
            check(abs(wide - view.bounds.width) < 2, "double click restores sidebar")
        } else { check(false, "resize handle mounted") }
        c.fitWidth()
        await pause()
        c.setContinuous(true)
        await pause()
        check(view.displayMode == .singlePageContinuous, "optional continuous mode")
        c.setContinuous(false)
        await pause()
        check(view.displayMode == .singlePage, "return to single page")
        let wheelPoint = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
        final class Wheel: NSEvent {
            var target: NSWindow?
            var number = 0
            var point = NSPoint.zero
            var amount: CGFloat = 0
            var command = false
            var notches: Int32?
            override var type: NSEvent.EventType { .scrollWheel }
            override var cgEvent: CGEvent? {
                guard let notches else { return nil }
                let tagged = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 0, wheel2: 0, wheel3: 0)
                tagged?.setIntegerValueField(.eventSourceUserData, value: 0x4D41_5750 << 32 | Int64(UInt32(bitPattern: notches)))
                return tagged
            }
            override var window: NSWindow? { target }
            override var windowNumber: Int { number }
            override var locationInWindow: NSPoint { point }
            override var scrollingDeltaY: CGFloat { amount }
            override var deltaY: CGFloat { amount }
            override var scrollingDeltaX: CGFloat { 0 }
            override var isDirectionInvertedFromDevice: Bool { false }
            override var timestamp: TimeInterval { ProcessInfo.processInfo.systemUptime }
            override var deltaX: CGFloat { 0 }
            override var hasPreciseScrollingDeltas: Bool { false }
            override var momentumPhase: NSEvent.Phase { [] }
            override var phase: NSEvent.Phase { [] }
            override var modifierFlags: NSEvent.ModifierFlags { command ? .command : [] }
        }
        func wheel(_ amount: Int32, command: Bool) {
            let event = Wheel()
            event.target = window
            event.number = window.windowNumber
            event.point = view.convert(wheelPoint, to: nil)
            event.amount = CGFloat(amount)
            event.command = command
            if command {
                NSApp.sendEvent(event)
            } else {
                let native = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: amount, wheel2: 0, wheel3: 0)!
                native.flags = []
                view.pdfScrollView?.scrollWheel(with: NSEvent(cgEvent: native)!)
            }
        }
        let initialZoom = view.scaleFactor
        let wheelPage = view.currentPage!
        let anchorBefore = view.convert(wheelPoint, to: wheelPage)
        wheel(1, command: true)
        settleZoom(view)
        await pause()
        check(view.scaleFactor > initialZoom, "Command-wheel up zooms in")
        check(abs(log(view.scaleFactor / initialZoom) - 0.16 * 0.6) < 0.001, "one wheel line zooms about 10%")
        let mapped = view.convert(anchorBefore, from: wheelPage)
        check(hypot(mapped.x - wheelPoint.x, mapped.y - wheelPoint.y) < 3, "wheel zoom anchored")
        wheel(-1, command: true)
        settleZoom(view)
        await pause()
        check(abs(view.scaleFactor - initialZoom) < 0.01, "Command-wheel down restores scale")
        let oldOrigin = view.pdfScrollView?.contentView.bounds.origin
        wheel(-2, command: false)
        await pause(250)
        check(abs(view.scaleFactor - initialZoom) < 0.001 && view.pdfScrollView?.contentView.bounds.origin != oldOrigin, "unmodified wheel scrolls")
        await zoomTests(c, view)
        await fitStopTests(c, view)
        await sidewaysTests(c, view)
        // A mouse helper can tag wheel events with whole notches; Single Page turns one page per notch.
        func notchWheel(_ notches: Int32, amount: Int32 = 0) {
            let event = Wheel()
            event.target = window
            event.number = window.windowNumber
            event.point = view.convert(wheelPoint, to: nil)
            event.amount = CGFloat(amount)
            event.notches = notches
            NSApp.sendEvent(event)
        }
        c.fitPage()
        c.goToPage(index: 1)
        await pause()
        notchWheel(-1, amount: -3)
        await pause()
        check(c.currentPageIndex == 2, "one wheel notch down turns one page")
        let restOrigin = view.pdfScrollView!.contentView.bounds.origin
        notchWheel(0, amount: -3)
        notchWheel(0, amount: -3)
        await pause()
        check(c.currentPageIndex == 2 && view.pdfScrollView!.contentView.bounds.origin == restOrigin, "rest of the notch turns no more pages")
        notchWheel(1, amount: 3)
        await pause()
        check(c.currentPageIndex == 1, "one wheel notch up turns back one page")
        notchWheel(-2)
        await pause()
        check(c.currentPageIndex == 3, "two notches turn two pages")
        notchWheel(2)
        await pause()
        check(c.currentPageIndex == 1, "two notches back")
        c.setContinuous(true)
        await pause()
        notchWheel(-1)
        await pause()
        check(c.currentPageIndex == 1, "continuous view ignores notch tags")
        c.setContinuous(false)
        await pause()
        c.goToPage(index: 1)
        c.scale(by: 3)
        await pause()
        check(!view.isScrolledToEdge(top: false), "zoomed page is taller than the view")
        let tallIndex = c.currentPageIndex
        let tallOrigin = view.pdfScrollView!.contentView.bounds.origin
        notchWheel(-1, amount: -3)
        await pause()
        check(c.currentPageIndex == tallIndex && view.pdfScrollView!.contentView.bounds.origin != tallOrigin, "tall page scrolls before turning")
        for _ in 0..<200 where !view.isScrolledToEdge(top: false) { notchWheel(0, amount: -40) }
        await pause()
        check(c.currentPageIndex == tallIndex && view.isScrolledToEdge(top: false), "tall page scrolls to its end without turning")
        notchWheel(-1, amount: -3)
        await pause()
        check(c.currentPageIndex == tallIndex + 1 && view.isScrolledToEdge(top: true), "notch at the end turns to the next page's top")
        notchWheel(1, amount: 3)
        await pause()
        check(c.currentPageIndex == tallIndex && view.isScrolledToEdge(top: false), "notch at the top turns back to the previous page's end")
        c.fitWidth()
        let shown = view.bounds.width
        c.showSidebar = false
        await pause(250)
        check(view.bounds.width > shown && view.scaleFactor > before, "refit after sidebar collapse")
        fixture(large, pages: 1200)
        let t = Date()
        c.open(url: large)
        await c.openTask?.value
        await wait { view.currentPage?.document === c.document }
        print("1200 pages ms", Int(-t.timeIntervalSinceNow * 1000), "RSS", rss())
        c.goToPage(index: 1199)
        await pause(350)
        check(c.currentPageIndex == 1199 && view.visiblePages.contains(c.document!.page(at: 1199)!), "last of 1200 pages")
        c.searchText = "sample"
        c.performSearch()
        await wait { !c.searching }
        check(c.searchResults.count == 1000, "bounded search on 1200 pages (\(c.searchResults.count))")
        print("search RSS", rss())
        c.searchText = "unlikely-no-match"
        c.performSearch()
        c.searchText = "page 1199"
        c.performSearch()
        await wait { !c.searching }
        check(c.searchResults.count == 1 && c.searchResults.first?.page == c.document?.page(at: 1198), "cancel and immediately replace search")
        c.open(url: sample)
        c.open(url: broken)
        c.open(url: large)
        await c.openTask?.value
        await pause()
        check(c.documentURL == large && c.errorMessage == nil, "newest open wins")
        c.open(url: dir.appendingPathComponent("missing.pdf"))
        await c.openTask?.value
        check(c.documentURL == large && c.errorMessage != nil, "missing file preserves current PDF")
        c.errorMessage = nil
        if let file = ProcessInfo.processInfo.environment["PDF_TEST_FILE"], file.hasSuffix(".pdf") {
            let real = URL(fileURLWithPath: file)
            let start = Date()
            c.open(url: real)
            await c.openTask?.value
            await wait { view.visiblePages.first?.document === c.document }
            print("catalogue ms", Int(-start.timeIntervalSinceNow * 1000), "pages", c.document?.pageCount ?? 0, "RSS", rss())
            check(c.documentURL == real && !view.visiblePages.isEmpty && view.document === c.document, "real PDF displayed")
            await pause(1000)
            print("catalogue settled RSS", rss())
            if real.lastPathComponent == "2023-barkman-spaces-catalogue.pdf" {
                c.focusViewer()
                key("z", window: window)
                await pause(250)
                checkFit("cover")
                c.goToPage(index: 20)
                await pause(180)
                checkFit("turn to spread")
                key("z", window: window)
                await pause(180)
                checkFit("spread")
                await pause(450)
                if let thumbs = c.thumbnails, thumbs.frames.count > 21 {
                    await wait { thumbs.cachedImage(20) != nil }
                    let cached = thumbs.cachedImage(20)
                    let preview = cached?.representations.first
                    check(abs(Double(preview?.pixelsWide ?? 0) / Double(max(1, preview?.pixelsHigh ?? 0)) - 2) < 0.05, "page 21 raster matches spread")
                    c.fitWidth()
                    await pause()
                    let delta = 390 - (view.convert(.zero as NSPoint, to: nil).x - 7)
                    var prior = thumbs.frames[20].width
                    var scale = view.scaleFactor
                    await dragDivider(delta, live: {
                        let frame = thumbs.frames[20]
                        check(frame.width > prior && view.scaleFactor < scale && thumbs.cachedImage(20) === cached,
                              "catalogue live resize reuses raster")
                        prior = frame.width
                        scale = view.scaleFactor
                    })
                    await pause()
                    let r = thumbs.frames[20]
                    let gap = thumbs.frames[21].minY - r.maxY
                    print("catalogue thumbnail", r, "gap", gap, "visible", thumbs.visibleRect)
                    check(abs(r.width / r.height - 2) < 0.05 && gap <= 28, "compact landscape thumbnail")
                    check(thumbs.visibleRect.contains(r) && thumbs.selected == 20 && r.width >= 340, "catalogue thumbnail follows page 21")
                    await dragDivider(-delta)
                } else { check(false, "catalogue thumbnail layout") }
            }
            let isReleased = { [weak firstDoc = c.document] in firstDoc == nil }
            var samples = [Int]()
            for i in 0..<20 {
                c.open(url: i.isMultiple(of: 2) ? sample : real)
                await c.openTask?.value
                await pause(95)
                if i % 4 == 3 { samples.append(rss()) }
            }
            await pause(600)
            print("20 switches RSS MiB (every 4)", samples, "settled", rss())
            check(isReleased(), "prior catalogue released")
            check(c.documentURL == real && c.errorMessage == nil && view.visiblePages.first?.document === c.document, "20 alternating opens")
        }
        await testTabs(model, delegate, window, dir, sample, output, broken)
        await testSplit(model, window, dir)
        await testFileDrag(model, window, dir)
        await testPrinting(model, window, dir)
        await testLinks(model, delegate, dir)
        await testSafety(model, window, dir)
        await testFeatures(model, window, dir)
        print("TOTAL", checks, "FAILURES", failures)
        removeFiles(dir)
        exit(failures == 0 ? 0 : 1)
    }

    static func testTabs(_ model: AppModel, _ delegate: AppDelegate, _ window: NSWindow, _ dir: URL, _ sample: URL, _ output: URL, _ broken: URL) async {
        let c = model.controller
        let extra = dir.appendingPathComponent("Second.pdf")
        let third = dir.appendingPathComponent("Third.pdf")
        fixture(extra, pages: 6)
        fixture(third, pages: 7)
        model.finishOpen(.OK, selections: [sample, extra, extra])
        await wait { !model.loading && model.controller.pdfView?.window != nil }
        await pause(400)
        check(model.tabs.count == 3 && model.controller.documentURL == extra, "multi-select picker opens unique tabs")
        let edited = model.controller
        await snapshot(window.contentView!, name: "tabs")
        func clickTab(_ x: CGFloat) async {
            let location = NSPoint(x: x, y: window.contentView!.bounds.height - 46)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let e = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                NSApp.postEvent(e, atStart: false)
            }
            await pause(350)
        }
        await clickTab(80)
        check(model.controller === c, "mouse selects original tab")
        model.select(edited)
        await pause(400)
        edited.goToPage(index: 3)
        edited.actualSize()
        edited.scale(by: 1.8)
        edited.searchText = "tab query"
        let a = PDFAnnotation(bounds: NSRect(x: 50, y: 120, width: 40, height: 60), forType: .square, withProperties: nil)
        edited.addAnnotation(a, to: edited.document!.page(at: 3)!, actionName: "Test edit")
        await pause(300)
        let tabOrigin = edited.pdfView?.pdfScrollView?.contentView.bounds.origin
        delegate.application(NSApp, open: [broken, third, sample])
        await wait { !model.loading }
        await pause(350)
        check(model.tabs.count == 4 && model.controller.documentURL == sample && model.controller.errorMessage != nil, "Finder mixed batch preserves valid tabs")
        model.controller.errorMessage = nil
        await pause(320)
        check(edited.pdfView == nil && edited.thumbnails == nil, "inactive tab releases viewer and thumbnails")
        check(model.controller.activeUndoManager?.canUndo == false && !model.controller.isDirty, "undo and dirty state isolated between tabs")
        model.controller.save(to: extra)
        check(model.controller.errorMessage != nil && model.controller.documentURL == sample, "Save As protects another open tab")
        model.controller.errorMessage = nil
        model.open(url: extra)
        await pause(550)
        check(model.controller === edited && model.tabs.count == 4 && edited.pdfView?.currentPage === edited.document?.page(at: 3), "duplicate selects edited tab and restores page")
        check(abs((edited.pdfView?.scaleFactor ?? 0) - 1.8) < 0.01 && edited.searchText == "tab query", "tab keeps zoom and search")
        if let origin = edited.pdfView?.pdfScrollView?.contentView.bounds.origin, let tabOrigin {
            print("tab origins", origin, tabOrigin)
            check(hypot(origin.x - tabOrigin.x, origin.y - tabOrigin.y) < 2, "tab restores scroll origin")
        }
        let dismiss = CancelAlertProbe()
        dismiss.perform(#selector(CancelAlertProbe.cancel), with: nil, afterDelay: 0.2, inModes: [.modalPanel, .default])
        model.close(edited)
        check(model.tabs.count == 4 && model.controller === edited && edited.isDirty, "cancel close preserves edited tab")
        edited.activeUndoManager?.undo()
        check(a.page == nil && !edited.isDirty, "tab retains undo history")
        edited.focusViewer()
        key("w", .command, window: window)
        await pause(350)
        check(model.tabs.count == 3 && !model.tabs.contains(edited) && window.isVisible, "Command W closes only one tab")
        let prior = model.controller
        key("]", [.command, .shift], window: window)
        await pause(250)
        check(model.controller !== prior, "cycle tabs")
        key("[", [.command, .shift], window: window)
        await pause(250)
        check(model.controller === prior, "cycle tabs back")
        let more = [extra, output].map { NSItemProvider(object: $0 as NSURL) }
        check(model.acceptDrop(more), "accept multiple drops")
        await wait { model.tabs.count == 5 && !model.loading }
        await pause(400)
        check(model.tabs.count == 5 && model.controller.documentURL == output && model.controller.pdfView?.window === window, "multi-drop opens both PDFs in order")
        for tab in model.tabs where tab !== c { model.close(tab) }
        await pause(250)
        check(model.tabs.count == 1 && model.controller === c, "closing other tabs leaves original")
    }
}

@MainActor private final class CancelAlertProbe: NSObject {
    @objc func cancel() {
        if let modal = NSApp.modalWindow {
            NSApp.stopModal(withCode: .alertThirdButtonReturn)
            modal.orderOut(nil)
        }
    }
}
