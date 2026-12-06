import Foundation
import CoreGraphics
import ApplicationServices
import AppKit

/// Injects remote mouse/keyboard events into this Mac using CGEvent.
/// Requires Accessibility permission (TCC).
public final class InputInjector {
    /// Marks events posted by this injector so a co-located client can tell
    /// them apart from physical input and avoid a feedback loop.
    public static let injectedEventTag: Int64 = 0x48474452

    /// macOS discards synthetic keyboard events while a password/secure field
    /// holds Secure Input. Fail closed instead of relying on that OS behavior.
    public static func isSecureInputActive() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              let pid = session["kCGSSessionSecureInputPID"] as? Int else { return false }
        return pid > 0
    }

    public var onSecureInputBlocked: (() -> Void)?

    private let queue = DispatchQueue(label: "hgd.input.injector")
    private var displayID: CGDirectDisplayID
    private var bounds: CGRect
    private var lastPoint: CGPoint
    private var flags: CGEventFlags = []
    private var leftDown = false
    private var rightDown = false
    private var otherDown = false
    private var pressedKeys: Set<UInt16> = []
    private var pressedModifierKeys: Set<UInt16> = []
    private var scrollAccumX: Double = 0
    private var scrollAccumY: Double = 0
    private var virtualX: CGFloat
    private var virtualY: CGFloat
    private var pointScale: CGFloat
    private let eventSource: CGEventSource?

    public init(displayID: CGDirectDisplayID) {
        self.displayID = displayID
        self.eventSource = CGEventSource(stateID: .hidSystemState)
        bounds = CGDisplayBounds(displayID)
        let pixels = max(1, CGDisplayCopyDisplayMode(displayID)?.pixelWidth ?? CGDisplayPixelsWide(displayID))
        pointScale = bounds.width / CGFloat(pixels)
        lastPoint = CGPoint(x: bounds.midX, y: bounds.midY)
        virtualX = bounds.midX
        virtualY = bounds.midY
    }

    public func updateDisplay(_ displayID: CGDirectDisplayID) {
        queue.async { [weak self] in
            guard let self else { return }
            releaseButtonsLocked()
            updateDisplayLocked(displayID)
        }
    }

    public func handle(_ event: RemoteInputEvent) {
        queue.async { [weak self] in
            guard let self else { return }
            switch event {
            case .mouseMove(let x, let y):
                guard x.isFinite, y.isFinite else { return }
                let nx = min(max(x, 0), 1)
                let ny = min(max(y, 0), 1)
                let raw = CGPoint(
                    x: self.bounds.minX + CGFloat(nx) * self.bounds.width,
                    y: self.bounds.minY + CGFloat(ny) * self.bounds.height
                )
                let point = self.clamp(raw)
                self.virtualX = point.x
                self.virtualY = point.y
                self.moveCursor(to: point, dragging: self.leftDown ? .left : (self.rightDown ? .right : (self.otherDown ? .center : nil)))
            case .mouseMoveRelative(let dx, let dy):
                guard dx.isFinite, dy.isFinite else { return }
                self.virtualX += CGFloat(dx) * self.pointScale
                self.virtualY += CGFloat(dy) * self.pointScale
                let point = self.clamp(CGPoint(x: self.virtualX, y: self.virtualY))
                self.virtualX = point.x
                self.virtualY = point.y
                let dragging: CGMouseButton? = self.leftDown ? .left : (self.rightDown ? .right : (self.otherDown ? .center : nil))
                self.moveCursor(to: point, dragging: dragging)
            case .mouseButton(let button, let down, let clickCount):
                self.postButton(button: button, down: down, clickCount: clickCount)
            case .scroll(let dx, let dy):
                self.postScroll(dx: dx, dy: dy)
            case .key(let keyCode, let down, let flagsByte):
                guard keyCode <= 127 else { return }
                guard !Self.isSecureInputActive() else {
                    self.releaseAllLocked()
                    self.onSecureInputBlocked?()
                    return
                }
                self.flags = Self.cgFlags(from: flagsByte)
                if Self.isModifierKey(keyCode) {
                    if down { self.pressedModifierKeys.insert(keyCode) } else { self.pressedModifierKeys.remove(keyCode) }
                } else if down {
                    self.pressedKeys.insert(keyCode)
                } else {
                    self.pressedKeys.remove(keyCode)
                }
                self.postKey(keyCode: keyCode, down: down, isModifier: Self.isModifierKey(keyCode))
            case .flags(let flagsByte):
                guard !Self.isSecureInputActive() else {
                    self.releaseAllLocked()
                    self.onSecureInputBlocked?()
                    return
                }
                self.applyFlags(Self.cgFlags(from: flagsByte))
            }
        }
    }

    /// Releases any buttons/modifiers that may still be held when a session ends.
    /// Captures self strongly: callers drop their reference immediately after
    /// this call, and a weak capture would let the injector deallocate before
    /// the up-events are posted.
    public func releaseAll() {
        queue.async { [self] in
            self.releaseAllLocked()
        }
    }

    private func releaseAllLocked() {
        releaseButtonsLocked()
        let keys = self.pressedKeys
        self.pressedKeys.removeAll()
        let modifiers = self.pressedModifierKeys
        self.pressedModifierKeys.removeAll()
        let old = self.flags
        self.flags = []
        for key in keys {
            self.postKey(keyCode: key, down: false, isModifier: false)
        }
        for key in modifiers {
            self.postKey(keyCode: key, down: false, isModifier: true)
        }
        for (mask, keyCode) in Self.modifierKeys where old.contains(mask) {
            self.postFlagsChanged(keyCode: keyCode)
        }
    }

    /// Releases held input and rebinds to a new display on the injector's own
    /// serial queue, so input after a display switch cannot overtake the
    /// release of the old button/key state.
    public func reset(displayID: CGDirectDisplayID) {
        queue.async { [self] in
            releaseButtonsLocked()
            let keys = pressedKeys
            pressedKeys.removeAll()
            let oldFlags = flags
            flags = []
            for key in keys {
                postKey(keyCode: key, down: false, isModifier: false)
            }
            for (mask, keyCode) in Self.modifierKeys where oldFlags.contains(mask) {
                postFlagsChanged(keyCode: keyCode)
            }
            updateDisplayLocked(displayID)
        }
    }

    private func updateDisplayLocked(_ displayID: CGDirectDisplayID) {
        self.displayID = displayID
        bounds = CGDisplayBounds(displayID)
        let pixels = max(1, CGDisplayCopyDisplayMode(displayID)?.pixelWidth ?? CGDisplayPixelsWide(displayID))
        pointScale = bounds.width / CGFloat(pixels)
        virtualX = bounds.midX
        virtualY = bounds.midY
        lastPoint = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    private func releaseButtonsLocked() {
        scrollAccumX = 0
        scrollAccumY = 0
        if leftDown { leftDown = false; postButton(button: 0, down: false) }
        if rightDown { rightDown = false; postButton(button: 1, down: false) }
        if otherDown { otherDown = false; postButton(button: 2, down: false) }
    }

    private func resolveEventSource() -> CGEventSource? {
        eventSource ?? CGEventSource(stateID: .hidSystemState)
    }

    private func moveCursor(to point: CGPoint, dragging button: CGMouseButton?) {
        let point = clamp(point)
        guard let source = resolveEventSource() else { return }
        let type: CGEventType
        let mouseButton: CGMouseButton
        switch button {
        case .left:
            type = .leftMouseDragged; mouseButton = .left
        case .right:
            type = .rightMouseDragged; mouseButton = .right
        case .center:
            type = .otherMouseDragged; mouseButton = .center
        case nil:
            type = .mouseMoved; mouseButton = .left
        @unknown default:
            type = .mouseMoved; mouseButton = .left
        }
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: mouseButton) else { return }
        event.flags = flags
        event.setIntegerValueField(.eventSourceUserData, value: Self.injectedEventTag)
        event.post(tap: .cghidEventTap)
        lastPoint = point
    }

    private func postButton(button: UInt8, down: Bool, clickCount: UInt8 = 1) {
        guard button <= 2, let source = resolveEventSource() else { return }
        let type: CGEventType
        let mouseButton: CGMouseButton
        switch button {
        case 1:
            type = down ? .rightMouseDown : .rightMouseUp
            mouseButton = .right
            rightDown = down
        case 2:
            type = down ? .otherMouseDown : .otherMouseUp
            mouseButton = .center
            otherDown = down
        default:
            type = down ? .leftMouseDown : .leftMouseUp
            mouseButton = .left
            leftDown = down
        }
        let point = clamp(lastPoint)
        lastPoint = point
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: mouseButton) else { return }
        event.flags = flags
        event.setIntegerValueField(.mouseEventClickState, value: Int64(max(1, clickCount)))
        event.setIntegerValueField(.eventSourceUserData, value: Self.injectedEventTag)
        event.post(tap: .cghidEventTap)
    }

    private func postScroll(dx: Double, dy: Double) {
        guard dx.isFinite, dy.isFinite, let source = resolveEventSource() else { return }
        scrollAccumX = min(max(scrollAccumX + dx, -1_000_000), 1_000_000)
        scrollAccumY = min(max(scrollAccumY + dy, -1_000_000), 1_000_000)
        let wholeY = scrollAccumY.rounded(.towardZero)
        let wholeX = scrollAccumX.rounded(.towardZero)
        let wheel1 = Int32(clamping: Int(wholeY))
        let wheel2 = Int32(clamping: Int(wholeX))
        scrollAccumX -= Double(wheel2)
        scrollAccumY -= Double(wheel1)
        guard wheel1 != 0 || wheel2 != 0 else { return }
        guard let event = CGEvent(
            scrollWheelEvent2Source: source,
            units: .pixel,
            wheelCount: 2,
            wheel1: wheel1,
            wheel2: wheel2,
            wheel3: 0
        ) else { return }
        event.flags = flags
        event.setIntegerValueField(.eventSourceUserData, value: Self.injectedEventTag)
        event.post(tap: .cghidEventTap)
    }

    private func postKey(keyCode: UInt16, down: Bool, isModifier: Bool) {
        guard let source = resolveEventSource() else { return }
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: down) else { return }
        event.flags = flags
        if isModifier {
            event.type = .flagsChanged
        }
        event.setIntegerValueField(.eventSourceUserData, value: Self.injectedEventTag)
        event.post(tap: .cghidEventTap)
    }

    private func applyFlags(_ newFlags: CGEventFlags) {
        let old = flags
        flags = newFlags
        for (mask, keyCode) in Self.modifierKeys where old.contains(mask) != newFlags.contains(mask) {
            postFlagsChanged(keyCode: keyCode)
        }
    }

    private func postFlagsChanged(keyCode: UInt16 = 0) {
        guard let source = resolveEventSource() else { return }
        let down: Bool
        switch keyCode {
        case 0x38, 0x3C: down = flags.contains(.maskShift)
        case 0x3B, 0x3E: down = flags.contains(.maskControl)
        case 0x3A, 0x3D: down = flags.contains(.maskAlternate)
        case 0x37, 0x36: down = flags.contains(.maskCommand)
        case 0x39: down = flags.contains(.maskAlphaShift)
        case 0x3F: down = flags.contains(.maskSecondaryFn)
        default: down = false
        }
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: down) else { return }
        event.type = .flagsChanged
        event.flags = flags
        event.setIntegerValueField(.eventSourceUserData, value: Self.injectedEventTag)
        event.post(tap: .cghidEventTap)
    }

    private static let modifierKeys: [(CGEventFlags, UInt16)] = [
        (.maskShift, 0x38),
        (.maskControl, 0x3B),
        (.maskAlternate, 0x3A),
        (.maskCommand, 0x37),
        (.maskAlphaShift, 0x39),
        (.maskSecondaryFn, 0x3F)
    ]

    private func clamp(_ point: CGPoint) -> CGPoint {
        guard point.x.isFinite, point.y.isFinite else {
            return CGPoint(x: bounds.midX, y: bounds.midY)
        }
        let maxX = max(bounds.minX, bounds.maxX - 1)
        let maxY = max(bounds.minY, bounds.maxY - 1)
        return CGPoint(
            x: min(max(point.x, bounds.minX), maxX),
            y: min(max(point.y, bounds.minY), maxY)
        )
    }

    // MARK: - Flag conversion

    public static func isModifierKey(_ keyCode: UInt16) -> Bool {
        switch keyCode {
        case 0x36, 0x37, 0x38, 0x39, 0x3A, 0x3B, 0x3C, 0x3D, 0x3E, 0x3F:
            return true
        default:
            return false
        }
    }

    public static func protocolFlags(from modifiers: NSEvent.ModifierFlags) -> UInt8 {
        var flags: CGEventFlags = []
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        if modifiers.contains(.capsLock) { flags.insert(.maskAlphaShift) }
        if modifiers.contains(.function) { flags.insert(.maskSecondaryFn) }
        return protocolFlags(from: flags)
    }

    public static func protocolFlags(from flags: CGEventFlags) -> UInt8 {
        var result: UInt8 = 0
        if flags.contains(.maskShift) { result |= 1 << 0 }
        if flags.contains(.maskControl) { result |= 1 << 1 }
        if flags.contains(.maskAlternate) { result |= 1 << 2 }
        if flags.contains(.maskCommand) { result |= 1 << 3 }
        if flags.contains(.maskAlphaShift) { result |= 1 << 4 }
        if flags.contains(.maskSecondaryFn) { result |= 1 << 5 }
        return result
    }

    public static func cgFlags(from byte: UInt8) -> CGEventFlags {
        var flags: CGEventFlags = []
        if byte & (1 << 0) != 0 { flags.insert(.maskShift) }
        if byte & (1 << 1) != 0 { flags.insert(.maskControl) }
        if byte & (1 << 2) != 0 { flags.insert(.maskAlternate) }
        if byte & (1 << 3) != 0 { flags.insert(.maskCommand) }
        if byte & (1 << 4) != 0 { flags.insert(.maskAlphaShift) }
        if byte & (1 << 5) != 0 { flags.insert(.maskSecondaryFn) }
        return flags
    }

    public static var hasAccessibilityPermission: Bool {
        AXIsProcessTrusted()
    }

    @discardableResult
    public static func requestAccessibilityPermission() -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }
}
