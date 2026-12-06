import AppKit
import Foundation

let size: CGFloat = 1024
let image = NSImage(size: NSSize(width: size, height: size))
image.lockFocus()

let outer = NSRect(x: 42, y: 42, width: size - 84, height: size - 84)
let outerPath = NSBezierPath(roundedRect: outer, xRadius: 220, yRadius: 220)
let gradient = NSGradient(colors: [
    NSColor(calibratedRed: 0.24, green: 0.58, blue: 1.0, alpha: 1),
    NSColor(calibratedRed: 0.41, green: 0.25, blue: 0.96, alpha: 1)
])
gradient?.draw(in: outerPath, angle: -50)

NSColor.white.withAlphaComponent(0.16).setStroke()
outerPath.lineWidth = 6
outerPath.stroke()

// Monitor body
let screen = NSRect(x: 214, y: 322, width: 596, height: 414)
let screenPath = NSBezierPath(roundedRect: screen, xRadius: 46, yRadius: 46)
NSColor.white.setStroke()
screenPath.lineWidth = 40
screenPath.stroke()

// Stand
let stand = NSBezierPath(roundedRect: NSRect(x: 462, y: 262, width: 100, height: 64), xRadius: 18, yRadius: 18)
NSColor.white.setFill()
stand.fill()
let base = NSBezierPath(roundedRect: NSRect(x: 352, y: 190, width: 320, height: 52), xRadius: 26, yRadius: 26)
base.fill()

// Play/remote glyph inside the screen
let triangle = NSBezierPath()
triangle.move(to: NSPoint(x: 468, y: 430))
triangle.line(to: NSPoint(x: 468, y: 628))
triangle.line(to: NSPoint(x: 640, y: 529))
triangle.close()
NSColor.white.setFill()
triangle.fill()

// Small signal dot
let dot = NSBezierPath(ovalIn: NSRect(x: 700, y: 640, width: 52, height: 52))
NSColor.white.withAlphaComponent(0.9).setFill()
dot.fill()

image.unlockFocus()

guard let tiff = image.tiffRepresentation,
      let bitmap = NSBitmapImageRep(data: tiff),
      let png = bitmap.representation(using: .png, properties: [:]) else {
    print("icon render failed")
    exit(1)
}
let output = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png")
try png.write(to: output)
print("wrote \(output.path)")
