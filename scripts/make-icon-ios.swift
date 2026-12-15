// Draws the iPhone app icon: same artwork as make-icon.swift, but full-bleed and opaque
// (iOS applies its own mask). Usage: xcrun swift scripts/make-icon-ios.swift Phone/Resources/Assets.xcassets/AppIcon.appiconset
import AppKit

let set = URL(fileURLWithPath: CommandLine.arguments[1])
let px = 1024
let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
let s = CGFloat(px)
NSGradient(colors: [NSColor(red: 0.27, green: 0.22, blue: 0.62, alpha: 1), NSColor(red: 0.95, green: 0.45, blue: 0.35, alpha: 1)])!
    .draw(in: NSRect(x: 0, y: 0, width: s, height: s), angle: -60)
let cfg = NSImage.SymbolConfiguration(pointSize: s * 0.5, weight: .semibold)
    .applying(.init(paletteColors: [.white, NSColor(white: 1, alpha: 0.75)]))
if let sym = NSImage(systemSymbolName: "moon.stars.fill", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
    let sz = sym.size
    sym.draw(in: NSRect(x: (s - sz.width) / 2, y: (s - sz.height) / 2, width: sz.width, height: sz.height))
}
NSGraphicsContext.restoreGraphicsState()
try! NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent("icon_1024.png"))
