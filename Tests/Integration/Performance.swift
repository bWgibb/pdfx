import AppKit
import PDFKit
import PDFCustomCore

extension AppTests {
    static func benchmark(_ model: AppModel, source: URL) async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Benchmark.pdf")
        try fm.copyItem(at: source, to: url)
        let c = model.controller
        let start = CACurrentMediaTime()
        c.open(url: url)
        await c.openTask?.value
        await wait {
            c.pdfView?.currentPage != nil && c.pdfView?.window?.isVisible == true &&
                c.thumbnails?.window === c.pdfView?.window
        }
        print("open ms", (CACurrentMediaTime()-start)*1000)
        guard let view = c.pdfView, let window = view.window, window.isVisible, let thumbs = c.thumbnails,
              thumbs.window === window, let pdf = c.document, pdf.pageCount > 0 else {
            print("Viewer did not mount with an unlocked PDF and visible thumbnails")
            throw CocoaError(.fileReadUnknown)
        }
        window.setContentSize(NSSize(width:1200,height:850))
        c.fitPage()
        await pause(500)
        func measure(_ name: String, _ iterations: Int, _ body: (Int) -> Void) {
            var samples = [Double]()
            for i in 0..<iterations {
                let t = CACurrentMediaTime()
                autoreleasepool { body(i) }
                samples.append((CACurrentMediaTime()-t)*1000)
            }
            samples.sort()
            print(name, "ms median", samples[iterations/2], "p95", samples[iterations*95/100], "n",iterations)
            fflush(nil)
        }
        measure("direct jump dispatch", 16) { i in
            let destination = (i+1) % pdf.pageCount
            c.goToPage(index:destination)
            precondition(view.currentPage === pdf.page(at:destination) && c.currentPageIndex == destination)
        }
        await pause(500)
        // Force synchronous rasterization to distinguish event latency from
        // the cost of producing pixels. PDFKit's on-screen tiles are asynchronous.
        let bitmap = CGContext(data:nil,width:1100,height:780,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
        measure("direct jump + draw",12) { i in
            let destination = (17+i) % pdf.pageCount
            c.goToPage(index:destination)
            let page = pdf.page(at:destination)!
            precondition(view.currentPage === page && view.visiblePages.contains(page))
            let crop = page.bounds(for:.cropBox)
            bitmap.saveGState()
            let scale = min(1100/crop.width,780/crop.height)
            bitmap.scaleBy(x:scale,y:scale)
            bitmap.translateBy(x:-crop.minX,y:-crop.minY)
            view.draw(page,to:bitmap)
            bitmap.restoreGState()
            bitmap.flush()
        }
        let target = min(20, pdf.pageCount-1)
        c.goToPage(index:target)
        await pause(500)
        measure("zoom dispatch", 20) { i in c.scale(by:i%2==0 ? 1.1 : 1/1.1) }
        c.fitPage()
        await pause(600)
        guard let page = pdf.page(at:target) else { throw CocoaError(.fileReadUnknown) }
        func visible() -> [Int] {
            thumbs.frames.indices.filter { thumbs.frames[$0].intersects(thumbs.visibleRect) }
        }
        func settle() async throws {
            for _ in 0..<1500 {
                thumbs.displayIfNeeded()
                if !visible().isEmpty && visible().allSatisfy({ thumbs.cachedImage($0) != nil }) { return }
                await pause(1)
            }
            print("Missing thumbnails", visible().filter { thumbs.cachedImage($0) == nil }, thumbs.visibleRect)
            throw CocoaError(.fileReadUnknown)
        }
        try await settle()
        guard visible().contains(target) else { throw CocoaError(.fileReadUnknown) }
        print("visible rows",visible().count,"RSS MiB",rss())
        let crop = page.bounds(for:.cropBox)
        let note = AnnotationToolController.makeText("Detail", bounds:CGRect(x:crop.midX,y:crop.midY,width:115,height:40),
             font:TextMarkup.font(nil,size:16),style:AnnotationStyle())
        c.addAnnotation(note,to:page,actionName:"Add")
        thumbs.update(c)
        try await settle()
        var kept = 0, possible = 0
        var times = [Double]()
        for i in 0..<9 {
            let neighbors = visible().filter { $0 != target }.map { ($0, thumbs.cachedImage($0)) }
            let t = CACurrentMediaTime()
            c.updateNote(note,text:"Detail \(i)")
            thumbs.update(c)
            try await settle()
            times.append(1000*(CACurrentMediaTime()-t))
            possible += neighbors.count
            kept += neighbors.filter { thumbs.cachedImage($0.0) === $0.1 }.count
        }
        print("edit to previews ready ms median",times.sorted()[4],"neighbors reused",kept,"of",possible)
        fflush(nil)
        let output = dir.appendingPathComponent("Edited.pdf")
        measure("save as",3) { _ in c.save(to:output) }
        guard c.errorMessage == nil, PDFDocument(url:output)?.page(at:target)?.annotations.contains(where:{$0.contents=="Detail 8"}) == true else {
            throw CocoaError(.fileWriteUnknown)
        }
        print("RSS after save MiB",rss())
        let synthetic = dir.appendingPathComponent("Plan.pdf")
        fixture(synthetic,pages:1)
        c.open(url:synthetic)
        await c.openTask?.value
        await pause(300)
        guard let sheet = c.document?.page(at:0) else { throw CocoaError(.fileReadUnknown) }
        c.setToolMode(.selectAnnotation)
        let box = AnnotationToolController.makeText("Check",bounds:CGRect(x:300,y:340,width:100,height:35),
             font:TextMarkup.font(nil,size:16),style:AnnotationStyle())
        let arrow = AnnotationToolController.makeDraftAnnotation(mode:.arrow,start:.zero,style:AnnotationStyle())
        AnnotationToolController.updateDraftAnnotation(arrow,start:CGPoint(x:300,y:350),end:CGPoint(x:150,y:120))
        TextMarkup.pair(box:box,arrow:arrow)
        for count in [0, 100, 500, 1000] {
            if count > 0 { sheet.removeAnnotation(box); sheet.removeAnnotation(arrow) }
            while sheet.annotations.count < count {
                let i = sheet.annotations.count
                let a = PDFAnnotation(bounds:CGRect(x:(i%40)*12+12,y:(i/40)*10+10,width:8,height:8),forType:.square,withProperties:nil)
                sheet.addAnnotation(a)
            }
            sheet.addAnnotation(arrow); sheet.addAnnotation(box)
            c.selectedAnnotation = box
            await pause(160)
            func mouse(_ kind: NSEvent.EventType, x: CGFloat) {
                let p = view.convert(view.convert(CGPoint(x:x,y:355),from:sheet),to:nil)
                window.sendEvent(NSEvent.mouseEvent(with:kind,location:p,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                    windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!)
            }
            mouse(.leftMouseDown,x:320)
            measure("callout drag \(count)",121) { i in mouse(.leftMouseDragged,x:320+CGFloat(i%41)) }
            mouse(.leftMouseUp,x:358)
            precondition(abs(box.bounds.minX-338)<0.1 && abs(arrow.bounds.minX+arrow.endPoint.x-150)<0.1)
            c.documentUndo.undo()
            precondition(abs(box.bounds.minX-300)<0.1)
        }
        print("BENCHMARK COMPLETE")
    }
}
