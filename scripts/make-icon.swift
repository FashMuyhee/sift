// Draws Sift's app icon: a sieve holding coloured chunks, with fine grains falling through.
// Usage: swift scripts/make-icon.swift Support/AppIcon.png
// Follows the macOS icon grid: 1024 canvas, 824 rounded square, soft drop shadow.
import AppKit

let size: CGFloat = 1024
let output = CommandLine.arguments.dropFirst().first ?? "AppIcon.png"

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let cg = NSGraphicsContext.current!.cgContext

// Background: the rounded square, with the system-style shadow under it.
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)
cg.saveGState()
cg.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
color(0x1B1F4B).setFill()
tilePath.fill()
cg.restoreGState()
cg.saveGState()
tilePath.addClip()
NSGradient(colors: [color(0x3A3F9E), color(0x1E2366), color(0x0D1030)])!.draw(in: tile, angle: -90)
// A soft glow behind the sieve.
NSGradient(colors: [color(0x5B8CFF, 0.35), color(0x5B8CFF, 0)])!
    .draw(fromCenter: NSPoint(x: 512, y: 560), radius: 0, toCenter: NSPoint(x: 512, y: 560), radius: 420, options: [])

// Grains falling through, finer and fainter further down.
let grains: [(CGFloat, CGFloat, CGFloat)] = [
    (452, 330, 15), (512, 318, 17), (572, 330, 15),
    (482, 262, 11), (542, 256, 12), (512, 200, 8), (462, 196, 7), (562, 202, 7),
]
for (x, y, r) in grains {
    color(0xBFD4FF, 0.35 + r / 30).setFill()
    NSBezierPath(ovalIn: NSRect(x: x - r, y: y - r, width: r * 2, height: r * 2)).fill()
}

// Chunks kept in the sieve, in Sift's category colours.
let chunks: [(CGFloat, CGFloat, CGFloat, CGFloat, UInt32)] = [
    (338, 560, 118, -12, 0xFF9F0A), // developer orange
    (468, 590, 132, 8, 0x0A84FF),   // apps blue
    (610, 568, 110, -6, 0x30C8C8),  // duplicates teal
    (552, 690, 84, 18, 0xFF5E8A),   // pink
    (420, 700, 70, -20, 0xFFD60A),  // yellow
]
for (x, y, s, angle, hex) in chunks {
    cg.saveGState()
    cg.translateBy(x: x + s / 2, y: y + s / 2)
    cg.rotate(by: angle * .pi / 180)
    let rect = NSRect(x: -s / 2, y: -s / 2, width: s, height: s)
    let path = NSBezierPath(roundedRect: rect, xRadius: s * 0.24, yRadius: s * 0.24)
    cg.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: NSColor.black.withAlphaComponent(0.3).cgColor)
    NSGradient(colors: [color(hex).blended(withFraction: 0.25, of: .white)!, color(hex)])!.draw(in: path, angle: -90)
    cg.restoreGState()
}

// The sieve: a shallow bowl with a mesh, a rim, and a handle.
let rimY: CGFloat = 600
let bowl = NSBezierPath()
bowl.move(to: NSPoint(x: 232, y: rimY))
bowl.curve(to: NSPoint(x: 792, y: rimY), controlPoint1: NSPoint(x: 262, y: 360), controlPoint2: NSPoint(x: 762, y: 360))
bowl.close()
cg.saveGState()
cg.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.4).cgColor)
NSGradient(colors: [color(0xF4F7FF), color(0xB9C4E8)])!.draw(in: bowl, angle: -90)
cg.restoreGState()
// Mesh holes, clipped to the bowl.
cg.saveGState()
bowl.addClip()
color(0x1E2366, 0.55).setFill()
var row = 0
var y: CGFloat = rimY - 34
while y > 380 {
    var x: CGFloat = 248 + (row % 2 == 0 ? 0 : 20)
    while x < 790 {
        NSBezierPath(ovalIn: NSRect(x: x - 7, y: y - 7, width: 14, height: 14)).fill()
        x += 40
    }
    y -= 34
    row += 1
}
cg.restoreGState()
// Handle, behind the rim on the right.
let handle = NSBezierPath(roundedRect: NSRect(x: 770, y: rimY - 22, width: 112, height: 44), xRadius: 22, yRadius: 22)
NSGradient(colors: [color(0xE3E9FA), color(0xA9B5DD)])!.draw(in: handle, angle: -90)
// Rim.
let rim = NSBezierPath(roundedRect: NSRect(x: 214, y: rimY - 20, width: 596, height: 40), xRadius: 20, yRadius: 20)
NSGradient(colors: [color(0xFFFFFF), color(0xCDD6F2)])!.draw(in: rim, angle: -90)

cg.restoreGState()
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output))
print("Wrote \(output)")
