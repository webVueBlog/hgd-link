import AppKit
import Foundation

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "site/assets"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func color(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(calibratedRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

let size = 1024
let image = NSImage(size: NSSize(width: size, height: size))
image.lockFocus()
let canvas = NSRect(x: 0, y: 0, width: size, height: size)
let bg = NSBezierPath(roundedRect: canvas, xRadius: 220, yRadius: 220)
bg.addClip()
NSGradient(colors: [color(0x07101F), color(0x0E1D36), color(0x102A4A)])!.draw(in: canvas, angle: 55)

// soft glow
for (cx, cy, r, col) in [(760.0, 760.0, 260.0, color(0x2DE1C2, 0.12)), (260.0, 300.0, 300.0, color(0x4C7DFF, 0.14))] {
    let g = NSGradient(colors: [col, col.withAlphaComponent(0)])!
    g.draw(in: NSBezierPath(ovalIn: NSRect(x: cx-r, y: cy-r, width: r*2, height: r*2)), relativeCenterPosition: .zero)
}

// H monogram
let left = NSBezierPath(roundedRect: NSRect(x: 268, y: 286, width: 132, height: 452), xRadius: 66, yRadius: 66)
let right = NSBezierPath(roundedRect: NSRect(x: 624, y: 286, width: 132, height: 452), xRadius: 66, yRadius: 66)
let cross = NSBezierPath(roundedRect: NSRect(x: 268, y: 446, width: 488, height: 132), xRadius: 66, yRadius: 66)
NSGradient(colors: [color(0x6FE7FF), color(0x4C7DFF), color(0x8A5CFF)])!.draw(in: cross, angle: 0)
NSGradient(colors: [color(0x6FE7FF), color(0x3AA7FF)])!.draw(in: left, angle: 90)
NSGradient(colors: [color(0x8A5CFF), color(0x4C7DFF)])!.draw(in: right, angle: 90)

// link ring + cursor
let ring = NSBezierPath(ovalIn: NSRect(x: 640, y: 560, width: 178, height: 178))
color(0x0B1424, 0.9).setFill(); ring.fill()
ring.lineWidth = 18
color(0x6FE7FF, 0.95).setStroke(); ring.stroke()
let cursor = NSBezierPath()
cursor.move(to: NSPoint(x: 708, y: 708))
cursor.line(to: NSPoint(x: 708, y: 604))
cursor.line(to: NSPoint(x: 740, y: 638))
cursor.line(to: NSPoint(x: 764, y: 590))
cursor.line(to: NSPoint(x: 792, y: 604))
cursor.line(to: NSPoint(x: 768, y: 650))
cursor.line(to: NSPoint(x: 812, y: 650))
cursor.close()
color(0xFFFFFF).setFill(); cursor.fill()
color(0x07101F).setStroke(); cursor.lineWidth = 8; cursor.stroke()

// subtle border
let border = NSBezierPath(roundedRect: canvas.insetBy(dx: 8, dy: 8), xRadius: 214, yRadius: 214)
color(0xFFFFFF, 0.10).setStroke(); border.lineWidth = 4; border.stroke()
image.unlockFocus()

guard let tiff = image.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff) else { fatalError("image") }
let png = rep.representation(using: .png, properties: [:])!
try! png.write(to: URL(fileURLWithPath: "\(outDir)/app-icon-1024.png"))

let sizes = [512, 256, 128, 64, 32, 16]
for s in sizes {
    let img = NSImage(size: NSSize(width: s, height: s))
    img.lockFocus()
    image.draw(in: NSRect(x: 0, y: 0, width: s, height: s))
    img.unlockFocus()
    if let t = img.tiffRepresentation, let r = NSBitmapImageRep(data: t),
       let d = r.representation(using: .png, properties: [:]) {
        try! d.write(to: URL(fileURLWithPath: "\(outDir)/app-icon-\(s).png"))
    }
}
print("icon written to \(outDir)")
