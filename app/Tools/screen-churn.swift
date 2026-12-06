// Dev-only benchmark helper: displays a full-screen animated gradient so
// ScreenCaptureKit keeps producing frames at the display refresh rate.
import AppKit
import QuartzCore

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

guard let screen = NSScreen.main else { exit(1) }
let window = NSWindow(
    contentRect: screen.frame,
    styleMask: [.borderless],
    backing: .buffered,
    defer: false,
    screen: screen
)
window.level = .normal
window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
window.ignoresMouseEvents = true
window.hasShadow = false

let view = NSView(frame: screen.frame)
view.wantsLayer = true
let gradient = CAGradientLayer()
gradient.frame = view.bounds
gradient.startPoint = CGPoint(x: 0, y: 0)
gradient.endPoint = CGPoint(x: 1, y: 1)
let colorsA = [NSColor.systemRed.cgColor, NSColor.systemBlue.cgColor, NSColor.systemGreen.cgColor]
let colorsB = [NSColor.systemPurple.cgColor, NSColor.systemTeal.cgColor, NSColor.systemOrange.cgColor]
gradient.colors = colorsA
let animation = CABasicAnimation(keyPath: "colors")
animation.fromValue = colorsA
animation.toValue = colorsB
animation.duration = 0.8
animation.autoreverses = true
animation.repeatCount = .infinity
animation.timingFunction = CAMediaTimingFunction(name: .linear)
gradient.add(animation, forKey: "colors")
view.layer?.addSublayer(gradient)
window.contentView = view
window.orderFrontRegardless()

print("screen churn running at \(screen.frame.size)")
app.run()
