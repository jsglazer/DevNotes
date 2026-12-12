// make-icon.swift: draws the DevNotes app icon with CoreGraphics and writes the asset catalog.
//
//   swift scripts/make-icon.swift Sources/DevNotesApp/Resources/Assets.xcassets
//
// Design: dark teal tile with a faint grid, circuit traces, and a glowing cyan spiral notebook with a pencil across it, in the style of DevTex, DevSticky and DevPDF.
// iOS gets a full-bleed opaque square (the system masks it); macOS gets the rounded tile inside the 1024 grid, with a shadow.
// `s` is pixels per design unit: CoreGraphics shadows ignore the transform, so they scale by hand.
import AppKit

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: swift make-icon.swift <Assets.xcassets>\n".utf8))
    exit(1)
}
let catalog = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF)/255, green: CGFloat((hex >> 8) & 0xFF)/255, blue: CGFloat(hex & 0xFF)/255, alpha: a) }
func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
struct Pal { var main, deep, top, bottom, fill, white: UInt32; var halo: CGFloat }
let palette = Pal(main: 0x22E5FF, deep: 0x00A8D6, top: 0x0B3A4C, bottom: 0x030D14, fill: 0x06202B, white: 0xEDFEFF, halo: 0.32)

func base(_ ctx: CGContext, _ p: Pal, _ s: CGFloat, mac: Bool, traces: [[CGPoint]]) {
    ctx.translateBy(x: 0, y: 1024); ctx.scaleBy(x: 1, y: -1)
    ctx.setLineCap(.round); ctx.setLineJoin(.round)
    let tile = mac ? CGRect(x: 100, y: 100, width: 824, height: 824) : CGRect(x: 0, y: 0, width: 1024, height: 1024)
    let path = mac ? CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil) : CGPath(rect: tile, transform: nil)
    if mac {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -12*s), blur: 28*s, color: color(0, 0.45))
        ctx.addPath(path); ctx.setFillColor(color(p.bottom)); ctx.fillPath(); ctx.restoreGState()
    }
    ctx.addPath(path); ctx.clip()
    ctx.drawLinearGradient(CGGradient(colorsSpace: space, colors: [color(p.top), color(p.bottom)] as CFArray, locations: [0,1])!, start: pt(0,tile.minY), end: pt(0,tile.maxY), options: [])
    ctx.drawRadialGradient(CGGradient(colorsSpace: space, colors: [color(p.main,p.halo), color(p.main,0)] as CFArray, locations: [0,1])!, startCenter: pt(512,500), startRadius: 0, endCenter: pt(512,500), endRadius: 450, options: [])
    ctx.setStrokeColor(color(p.main, 0.07)); ctx.setLineWidth(2)
    for g in stride(from: tile.minX, through: tile.maxX, by: 64) { ctx.move(to: pt(g,tile.minY)); ctx.addLine(to: pt(g,tile.maxY)); ctx.move(to: pt(tile.minX,g)); ctx.addLine(to: pt(tile.maxX,g)) }
    ctx.strokePath()
    for t in traces {
        ctx.addLines(between: t); ctx.setStrokeColor(color(p.deep, 0.9)); ctx.setLineWidth(11); ctx.strokePath()
        let n = CGRect(x: t.last!.x-18, y: t.last!.y-18, width: 36, height: 36)
        ctx.setFillColor(color(p.bottom)); ctx.fillEllipse(in: n)
        ctx.setStrokeColor(color(p.main)); ctx.setLineWidth(9); ctx.strokeEllipse(in: n)
    }
}
func neon(_ ctx: CGContext, _ path: CGPath, _ c: UInt32, _ w: CGFloat, _ blur: CGFloat, _ glow: UInt32, _ s: CGFloat) {
    ctx.saveGState(); ctx.setShadow(offset: .zero, blur: blur*s, color: color(glow, 0.95))
    ctx.addPath(path); ctx.setStrokeColor(color(c)); ctx.setLineWidth(w); ctx.strokePath(); ctx.restoreGState()
}
func line(_ ctx: CGContext, _ a: CGPoint, _ b: CGPoint, _ c: CGColor, _ w: CGFloat) { ctx.addLines(between: [a,b]); ctx.setStrokeColor(c); ctx.setLineWidth(w); ctx.strokePath() }

/// Pencil with its point at `tip`, rising up-right. Local x runs from the point to the eraser.
func pencil(_ ctx: CGContext, _ p: Pal, tip: CGPoint, length L: CGFloat, width W: CGFloat, _ s: CGFloat) {
    ctx.saveGState(); ctx.translateBy(x: tip.x, y: tip.y); ctx.rotate(by: -.pi/4)
    let h = W/2, cone = W*1.15, er = W*0.62
    let sil = CGMutablePath()
    sil.move(to: pt(0,0)); sil.addLine(to: pt(cone,-h)); sil.addLine(to: pt(L-24,-h))
    sil.addQuadCurve(to: pt(L,-h+24), control: pt(L,-h)); sil.addLine(to: pt(L,h-24)); sil.addQuadCurve(to: pt(L-24,h), control: pt(L,h))
    sil.addLine(to: pt(cone,h)); sil.closeSubpath()
    ctx.saveGState(); ctx.setShadow(offset: .zero, blur: 44*s, color: color(p.main, 1))
    ctx.addPath(sil); ctx.setFillColor(color(p.white)); ctx.fillPath(); ctx.restoreGState()
    ctx.saveGState(); ctx.addPath(sil); ctx.clip()
    // three facets of the barrel
    for (i, c) in [p.white, 0x9FF4FF, p.main].enumerated() { ctx.setFillColor(color(c)); ctx.fill(CGRect(x: cone, y: -h + CGFloat(i)*W/3, width: L-cone, height: W/3+1)) }
    ctx.setFillColor(color(p.white)); ctx.fill(CGRect(x: 0, y: -h, width: cone, height: W))
    ctx.setFillColor(color(p.main)); ctx.fill(CGRect(x: 0, y: -h, width: cone*0.36, height: W))
    ctx.setFillColor(color(p.fill)); ctx.fill(CGRect(x: cone-6, y: -h, width: 12, height: W))
    ctx.fill(CGRect(x: L-er-34, y: -h, width: 12, height: W)); ctx.fill(CGRect(x: L-er, y: -h, width: 12, height: W))
    ctx.restoreGState(); ctx.restoreGState()
}

func draw(_ ctx: CGContext, _ s: CGFloat, mac: Bool) {
    let p = palette
    base(ctx, p, s, mac: mac, traces: [[pt(730,560),pt(838,560)],[pt(730,680),pt(800,680),pt(838,718)],[pt(580,790),pt(580,862)],[pt(400,790),pt(400,862)]])
    let r = CGPath(roundedRect: CGRect(x: 290, y: 235, width: 440, height: 555), cornerWidth: 44, cornerHeight: 44, transform: nil)
    ctx.addPath(r); ctx.setFillColor(color(p.fill, 0.96)); ctx.fillPath()
    neon(ctx, r, p.main, 13, 28, p.main, s)
    line(ctx, pt(366,242), pt(366,783), color(p.main,0.35), 7)
    for y in stride(from: CGFloat(300), through: 725, by: 85) { line(ctx, pt(250,y), pt(326,y), color(p.fill), 34); line(ctx, pt(250,y), pt(326,y), color(p.main), 20) }
    for (y,x) in [(335,560),(425,520),(515,470),(700,660)] as [(CGFloat,CGFloat)] { line(ctx, pt(420,y), pt(x,y), color(p.main, y == 335 ? 0.9 : 0.35), 20) }
    pencil(ctx, p, tip: pt(455,655), length: 490, width: 104, s)
}

func render(_ size: Int, mac: Bool) -> Data {
    let alpha: CGImageAlphaInfo = mac ? .premultipliedLast : .noneSkipLast // iOS icons must be opaque
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: alpha.rawValue)!
    let s = CGFloat(size) / 1024
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: s, y: s)
    draw(ctx, s, mac: mac)
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

let iconSet = catalog.appendingPathComponent("AppIcon.appiconset", isDirectory: true)
try FileManager.default.createDirectory(at: iconSet, withIntermediateDirectories: true)
var images: [[String: String]] = [["filename": "ios-1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"]]
try render(1024, mac: false).write(to: iconSet.appendingPathComponent("ios-1024.png"))
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
        try render(points * scale, mac: true).write(to: iconSet.appendingPathComponent(name))
        images.append(["filename": name, "idiom": "mac", "scale": "\(scale)x", "size": "\(points)x\(points)"])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys]).write(to: iconSet.appendingPathComponent("Contents.json"))
print("Wrote \(images.count) icon images to \(iconSet.path)")
