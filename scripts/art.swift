// Draws assets/icon.png, assets/AppIcon.icns and assets/hero.png. Run: swift scripts/art.swift
import AppKit

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ h: Int, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [CGFloat(h >> 16 & 255) / 255, CGFloat(h >> 8 & 255) / 255, CGFloat(h & 255) / 255, a])!
}
let pink = 0xFF3B6B, blue = 0x2F80FF, green = 0x12B76A

func image(_ w: Int, _ h: Int, _ draw: (CGContext) -> Void) -> CGImage {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: 1, y: -1) // y points down
    draw(c); return c.makeImage()!
}
func save(_ i: CGImage, _ path: String) {
    let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(d, i, nil); CGImageDestinationFinalize(d)
}
func gradient(_ c: CGContext, _ colors: [CGColor], _ a: CGPoint, _ b: CGPoint) {
    c.drawLinearGradient(CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

/// The app's arrow with its tapering tail, tip at `p`. `from` is where the tail starts.
func pointer(_ c: CGContext, at p: CGPoint, scale s: CGFloat, color: Int, from: CGPoint, bend: CGFloat) {
    let head = CGPoint(x: p.x + 4 * s, y: p.y + 7 * s)
    let mid = CGPoint(x: (from.x + head.x) / 2 + bend, y: (from.y + head.y) / 2 + abs(bend) * 0.4)
    var left: [CGPoint] = [], right: [CGPoint] = []
    for i in 0...40 {
        let t = CGFloat(i) / 40, u = 1 - t
        let q = CGPoint(x: u * u * from.x + 2 * u * t * mid.x + t * t * head.x, y: u * u * from.y + 2 * u * t * mid.y + t * t * head.y)
        let d = CGPoint(x: 2 * u * (mid.x - from.x) + 2 * t * (head.x - mid.x), y: 2 * u * (mid.y - from.y) + 2 * t * (head.y - mid.y))
        let l = max(0.001, hypot(d.x, d.y)), w = 4.2 * s * t
        left.append(CGPoint(x: q.x - d.y / l * w, y: q.y + d.x / l * w)); right.append(CGPoint(x: q.x + d.y / l * w, y: q.y - d.x / l * w))
    }
    c.saveGState(); c.addLines(between: left + right.reversed()); c.closePath(); c.clip()
    gradient(c, [rgb(color, 0), rgb(color, 0.85)], from, head); c.restoreGState()

    let a = CGMutablePath()
    a.addLines(between: [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 17), CGPoint(x: 4.6, y: 13), CGPoint(x: 11.8, y: 12.4)].map { CGPoint(x: p.x + $0.x * s, y: p.y + $0.y * s) })
    a.closeSubpath()
    c.saveGState(); c.setShadow(offset: CGSize(width: 0, height: -1.2 * s), blur: 3 * s, color: rgb(0, 0.45))
    c.setLineJoin(.round); c.setLineWidth(3 * s); c.setStrokeColor(.white); c.addPath(a); c.strokePath(); c.restoreGState()
    c.addPath(a); c.setFillColor(rgb(color)); c.fillPath()
}
func box(_ c: CGContext, _ r: CGRect, _ radius: CGFloat, _ color: CGColor) {
    c.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)); c.setFillColor(color); c.fillPath()
}
func text(_ c: CGContext, _ s: String, _ p: CGPoint, _ size: CGFloat, _ weight: NSFont.Weight, _ color: CGColor) -> CGFloat {
    let l = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: NSColor(cgColor: color)!]))
    c.saveGState(); c.textMatrix = CGAffineTransform(scaleX: 1, y: -1); c.textPosition = CGPoint(x: p.x, y: p.y + size); CTLineDraw(l, c); c.restoreGState()
    return CTLineGetTypographicBounds(l, nil, nil, nil)
}

let icon = image(1024, 1024) { c in
    let r = CGRect(x: 100, y: 100, width: 824, height: 824), shape = CGPath(roundedRect: r, cornerWidth: 186, cornerHeight: 186, transform: nil)
    c.saveGState(); c.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0, 0.35)); c.addPath(shape); c.setFillColor(rgb(0x14161F)); c.fillPath(); c.restoreGState()
    c.saveGState(); c.addPath(shape); c.clip()
    gradient(c, [rgb(0x2B3047), rgb(0x10121A)], CGPoint(x: 300, y: 100), CGPoint(x: 700, y: 924))
    pointer(c, at: CGPoint(x: 630, y: 255), scale: 13, color: blue, from: CGPoint(x: 330, y: 200), bend: 20)
    pointer(c, at: CGPoint(x: 250, y: 385), scale: 13, color: green, from: CGPoint(x: 190, y: 800), bend: -60)
    pointer(c, at: CGPoint(x: 490, y: 480), scale: 21, color: pink, from: CGPoint(x: 330, y: 860), bend: 60)
    c.restoreGState()
}
save(icon, "assets/icon.png")

let set = NSTemporaryDirectory() + "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: set, withIntermediateDirectories: true)
for n in [16, 32, 128, 256, 512] { for k in [1, 2] {
    let px = n * k
    save(image(px, px) { c in c.interpolationQuality = .high; c.translateBy(x: 0, y: CGFloat(px)); c.scaleBy(x: 1, y: -1); c.draw(icon, in: CGRect(x: 0, y: 0, width: px, height: px)) },
         "\(set)/icon_\(n)x\(n)\(k == 2 ? "@2x" : "").png")
} }
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil"); p.arguments = ["-c", "icns", set, "-o", "assets/AppIcon.icns"]
try! p.run(); p.waitUntilExit()

save(image(1800, 900) { c in
    gradient(c, [rgb(0x232842), rgb(0x0F1118)], .zero, CGPoint(x: 1800, y: 900))
    func window(_ r: CGRect, _ title: String) {
        c.saveGState(); c.setShadow(offset: CGSize(width: 0, height: -14), blur: 50, color: rgb(0, 0.55)); box(c, r, 22, rgb(0xF7F8FA)); c.restoreGState()
        for (i, k) in [0xFF5F57, 0xFEBC2E, 0x28C840].enumerated() { c.setFillColor(rgb(k)); c.fillEllipse(in: CGRect(x: r.minX + 24 + CGFloat(i) * 32, y: r.minY + 22, width: 19, height: 19)) }
        _ = text(c, title, CGPoint(x: r.minX + 140, y: r.minY + 17), 23, .semibold, rgb(0x3A3F4B))
        c.setFillColor(rgb(0xE3E6EB)); c.fill(CGRect(x: r.minX, y: r.minY + 62, width: r.width, height: 2))
    }
    func rows(_ r: CGRect, _ widths: [CGFloat]) { for (i, w) in widths.enumerated() { box(c, CGRect(x: r.minX, y: r.minY + CGFloat(i) * 46, width: w, height: 18), 9, rgb(0xDDE1E8)) } }
    func label(_ p: CGPoint, _ who: String, _ what: String, _ color: Int, from: CGPoint, bend: CGFloat) {
        pointer(c, at: p, scale: 3, color: color, from: from, bend: bend)
        let w = max(measure(who, 27, .bold), measure(what, 27, .regular))
        box(c, CGRect(x: p.x + 40, y: p.y + 48, width: w + 40, height: 84), 20, rgb(color))
        _ = text(c, who, CGPoint(x: p.x + 60, y: p.y + 54), 27, .bold, .white); _ = text(c, what, CGPoint(x: p.x + 60, y: p.y + 88), 27, .regular, .white)
    }
    func measure(_ s: String, _ size: CGFloat, _ w: NSFont.Weight) -> CGFloat { NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: w)]).size().width }
    window(CGRect(x: 110, y: 90, width: 800, height: 520), "Notes"); rows(CGRect(x: 160, y: 200, width: 0, height: 0), [420, 560, 380, 610, 300, 500])
    window(CGRect(x: 1010, y: 70, width: 680, height: 460), "Browser"); rows(CGRect(x: 1060, y: 180, width: 0, height: 0), [520, 340, 470]); box(c, CGRect(x: 1060, y: 340, width: 210, height: 64), 16, rgb(0xCBD5E6))
    window(CGRect(x: 640, y: 430, width: 720, height: 400), "Your work"); rows(CGRect(x: 690, y: 540, width: 0, height: 0), [560, 430, 600, 500, 260])
    label(CGPoint(x: 330, y: 330), "claude", "adding the packing list", pink, from: CGPoint(x: 150, y: 560), bend: 50)
    label(CGPoint(x: 1200, y: 372), "helper", "filling in the form", blue, from: CGPoint(x: 1560, y: 180), bend: -50)
    // The user's own cursor: plain black, no name, no tail.
    let q = CGPoint(x: 1010, y: 660), a = CGMutablePath()
    a.addLines(between: [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 16), CGPoint(x: 3.7, y: 12.6), CGPoint(x: 6.2, y: 18.4), CGPoint(x: 8.7, y: 17.3), CGPoint(x: 6.3, y: 11.7), CGPoint(x: 11.3, y: 11.5)].map { CGPoint(x: q.x + $0.x * 3, y: q.y + $0.y * 3) }); a.closeSubpath()
    c.setLineJoin(.round); c.setLineWidth(7); c.setStrokeColor(.white); c.addPath(a); c.strokePath(); c.addPath(a); c.setFillColor(rgb(0)); c.fillPath()
    _ = text(c, "you", CGPoint(x: q.x + 46, y: q.y + 32), 27, .medium, rgb(0x3A3F4B))
}, "assets/hero.png")
