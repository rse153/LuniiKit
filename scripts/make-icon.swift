// Draws the app icons: a crescent moon and two sparkles on a purple-to-coral gradient.
// The artwork is drawn from plain geometry (no SF Symbols, whose licence excludes app icons).
// Run from the repository root:   xcrun swift scripts/make-icon.swift
// Writes the Mac asset catalog, Resources/AppIcon.icns (used by scripts/build-app.sh) and the iPhone icon.
import AppKit

/// Geometry in fractions of the canvas, measured from its centre (x to the right, y upwards).
/// Each shape is a sharp "core" that is then grown by a rounding radius, which rounds its tips.
enum Art {
    // Crescent core: outer circle from tip B round to tip A, then a curve from A back to B.
    static let moonCentre = CGPoint(x: 0.00055, y: -0.03625), moonRadius: CGFloat = 0.17494
    static let moonA = CGPoint(x: -0.06202, y: 0.12712), moonB = CGPoint(x: 0.16217, y: -0.10323)
    static let moonC1 = CGPoint(x: -0.13038, y: -0.03096), moonC2 = CGPoint(x: 0.01203, y: -0.16425)
    static let moonRound: CGFloat = 0.01403
    /// Four-pointed sparkles: tips at `h` from the centre, each side a curve with controls (a, b) and (b, a) × h.
    struct Sparkle { var centre: CGPoint; var h, a, b, round: CGFloat }
    static let sparkles = [
        Sparkle(centre: CGPoint(x: 0.06056, y: 0.17411), h: 0.04438, a: 0.0569, b: 0.2724, round: 0.00594),
        Sparkle(centre: CGPoint(x: 0.15940, y: 0.06097), h: 0.07165, a: 0.0816, b: 0.2089, round: 0.00862),
    ]
}

let topColor = NSColor(red: 0.27, green: 0.22, blue: 0.62, alpha: 1)
let bottomColor = NSColor(red: 0.95, green: 0.45, blue: 0.35, alpha: 1)

func crescent(_ p: (CGPoint) -> CGPoint, _ unit: CGFloat) -> CGPath {
    let o = p(Art.moonCentre), a = p(Art.moonA), b = p(Art.moonB)
    let path = CGMutablePath()
    path.move(to: b)
    path.addArc(center: o, radius: Art.moonRadius * unit, startAngle: atan2(b.y - o.y, b.x - o.x),
                endAngle: atan2(a.y - o.y, a.x - o.x), clockwise: true)
    path.addCurve(to: b, control1: p(Art.moonC1), control2: p(Art.moonC2))
    path.closeSubpath()
    return path
}

func sparkle(_ k: Art.Sparkle, _ p: @escaping (CGPoint) -> CGPoint) -> CGPath {
    // One side, from the top tip to the right tip; the others are quarter turns of it.
    let side = [CGPoint(x: k.a, y: k.b), CGPoint(x: k.b, y: k.a), CGPoint(x: 1, y: 0)]
    let at = { (v: CGPoint, turn: Int) -> CGPoint in
        var v = v
        for _ in 0..<turn { v = CGPoint(x: -v.y, y: v.x) }
        return p(CGPoint(x: k.centre.x + v.x * k.h, y: k.centre.y + v.y * k.h))
    }
    let path = CGMutablePath()
    path.move(to: at(CGPoint(x: 0, y: 1), 0))
    for turn in [0, 3, 2, 1] { path.addCurve(to: at(side[2], turn), control1: at(side[0], turn), control2: at(side[1], turn)) }
    path.closeSubpath()
    return path
}

/// Fills `path` and strokes it with round joins: the shape grows by `grow` with rounded corners.
func fillRounded(_ ctx: CGContext, _ path: CGPath, grow: CGFloat) {
    ctx.addPath(path); ctx.fillPath()
    ctx.setLineWidth(2 * grow); ctx.setLineJoin(.round)
    ctx.addPath(path); ctx.strokePath()
}

/// Draws the moon and sparkles on a canvas of side `s`, artwork scaled by `scale` around the centre.
func drawArt(_ ctx: CGContext, side s: CGFloat, scale: CGFloat, moon: CGColor = .white, stars: CGColor = .white, starAlpha: CGFloat = 0.75) {
    let u = s * scale
    let p = { (v: CGPoint) in CGPoint(x: s / 2 + v.x * u, y: s / 2 + v.y * u) }
    ctx.setFillColor(moon); ctx.setStrokeColor(moon)
    fillRounded(ctx, crescent(p, u), grow: Art.moonRound * u)
    // Sparkles drawn in one layer so that fill and stroke don't add up where they overlap.
    ctx.setFillColor(stars); ctx.setStrokeColor(stars)
    ctx.setAlpha(starAlpha); ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    for k in Art.sparkles { fillRounded(ctx, sparkle(k, p), grow: k.round * u) }
    ctx.endTransparencyLayer(); ctx.setAlpha(1)
}

/// Mac icon: gradient squircle with a 10 % margin, transparent around it.
func macIcon(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px), inset = s * 0.1, rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    NSGradient(colors: [topColor, bottomColor])!
        .draw(in: NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225), angle: -60)
    drawArt(NSGraphicsContext.current!.cgContext, side: s, scale: 1)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

/// iPhone icon: full-bleed and opaque (iOS applies its own mask), artwork a little larger.
func phoneIcon(_ px: Int) -> Data {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    let s = CGFloat(px)
    NSGradient(colors: [topColor, bottomColor])!.draw(in: NSRect(x: 0, y: 0, width: s, height: s), angle: -60)
    drawArt(ctx, side: s, scale: 0.5 / 0.42)
    NSGraphicsContext.restoreGraphicsState()
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

let fm = FileManager.default
let macSet = URL(fileURLWithPath: "Xcode/Resources/Assets.xcassets/AppIcon.appiconset")
let iconset = fm.temporaryDirectory.appendingPathComponent("AppIcon-\(ProcessInfo.processInfo.processIdentifier).iconset")
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for (name, px) in [("icon_\(base)x\(base).png", base), ("icon_\(base)x\(base)@2x.png", base * 2)] {
        let png = macIcon(px)
        try png.write(to: macSet.appendingPathComponent(name))
        try png.write(to: iconset.appendingPathComponent(name))
    }
}
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"]
try iconutil.run(); iconutil.waitUntilExit()
try? fm.removeItem(at: iconset)
guard iconutil.terminationStatus == 0 else { fatalError("iconutil failed") }
try phoneIcon(1024).write(to: URL(fileURLWithPath: "Phone/Resources/Assets.xcassets/AppIcon.appiconset/icon_1024.png"))
print("Icons written")
