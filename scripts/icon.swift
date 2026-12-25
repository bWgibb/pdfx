import AppKit
let root = URL(fileURLWithPath:"Store/Assets.xcassets")
let icon = root.appendingPathComponent("AppIcon.appiconset")
let info: [String:Any] = ["version":1, "author":"xcode"]
func json(_ data: [String:Any], in directory: URL) throws {
    try JSONSerialization.data(withJSONObject:data, options:[.prettyPrinted,.sortedKeys]).write(to:directory.appendingPathComponent("Contents.json"))
}
func color(_ hex:Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex>>16)/255, green:CGFloat((hex>>8)&255)/255, blue:CGFloat(hex&255)/255, alpha:alpha)
}
func render(_ size:Int) throws -> Data {
    let c = CGContext(data:nil,width:size,height:size,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x:CGFloat(size)/1024,y:CGFloat(size)/1024)
    func round(_ rect:CGRect,_ r:CGFloat) -> CGPath { CGPath(roundedRect:rect,cornerWidth:r,cornerHeight:r,transform:nil) }
    func fill(_ path:CGPath,_ value:Int) { c.addPath(path); c.setFillColor(color(value)); c.fillPath() }
    func gradient(_ path:CGPath,_ first:Int,_ last:Int) {
        c.saveGState(); c.addPath(path); c.clip()
        c.drawLinearGradient(CGGradient(colorsSpace:nil,colors:[color(first),color(last)] as CFArray,locations:[0,1])!,start:CGPoint(x:400,y:910),end:CGPoint(x:620,y:105),options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
        c.restoreGState()
    }
    let tile = round(CGRect(x:100,y:100,width:824,height:824),192)
    c.saveGState(); c.setShadow(offset:CGSize(width:0,height:-12),blur:24,color:color(0x111738,0.35));fill(tile,0x1548c0);c.restoreGState()
    gradient(tile,0x3586ff,0x112996)
    c.saveGState();c.translateBy(x:512,y:510);c.rotate(by:-0.115)
    let paper=CGMutablePath()
    paper.move(to:CGPoint(x:-220,y:247));paper.addArc(tangent1End:CGPoint(x:-220,y:300),tangent2End:CGPoint(x:-150,y:300),radius:53)
    paper.addLine(to:CGPoint(x:84,y:300));paper.addLine(to:CGPoint(x:220,y:164))
    paper.addArc(tangent1End:CGPoint(x:220,y:-300),tangent2End:CGPoint(x:150,y:-300),radius:53)
    paper.addArc(tangent1End:CGPoint(x:-220,y:-300),tangent2End:CGPoint(x:-220,y:-200),radius:53);paper.closeSubpath()
    c.setShadow(offset:CGSize(width:0,height:-14),blur:22,color:color(0x001039,0.45));fill(paper,0xffffff);c.setShadow(offset:.zero,blur:0,color:nil)
    gradient(paper,0xffffff,0xd0e6ff)
    let fold=CGMutablePath();fold.move(to:CGPoint(x:84,y:300));fold.addArc(tangent1End:CGPoint(x:84,y:164),tangent2End:CGPoint(x:220,y:164),radius:42);fold.addLine(to:CGPoint(x:220,y:164));fold.closeSubpath();fill(fold,0x91bbff)
    if size >= 32 {
        for (i,w) in [167,126,290,199].enumerated() { fill(round(CGRect(x:-149,y:[201,145,-177,-230][i],width:w,height:23),11),0x93afd8) }
    }
    c.restoreGState()
    c.setLineCap(.round);c.setLineJoin(.round)
    let check=CGMutablePath();check.move(to:CGPoint(x:244,y:488));check.addCurve(to:CGPoint(x:428,y:354),control1:CGPoint(x:302,y:500),control2:CGPoint(x:365,y:397));check.addCurve(to:CGPoint(x:826,y:685),control1:CGPoint(x:533,y:511),control2:CGPoint(x:680,y:627))
    c.setShadow(offset:CGSize(width:0,height:-8),blur:10,color:color(0x600c21,0.32))
    c.setStrokeColor(color(0xff394d));c.setLineWidth(size<64 ? 100:83);c.addPath(check);c.strokePath()
    return NSBitmapImageRep(cgImage:c.makeImage()!).representation(using:.png,properties:[:])!
}
var images=[[String:String]]()
for pts in [16,32,128,256,512] {
    for scale in [1,2] {
        let name="icon_\(pts)x\(pts)" + (scale == 2 ? "@2x":"") + ".png"
        try render(pts*scale).write(to:icon.appendingPathComponent(name))
        images.append(["idiom":"mac","scale":"\(scale)x","size":"\(pts)x\(pts)","filename":name])
    }
}
try json(["info":info],in:root)
try json(["images":images,"info":info],in:icon)
