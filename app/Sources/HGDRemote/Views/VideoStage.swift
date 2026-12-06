import AppKit
import SwiftUI
import AVFoundation
import CoreMedia
import RemoteCore

// MARK: - Display layer

final class DisplayLayerView: NSView {
    let displayLayer = AVSampleBufferDisplayLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = NSColor.black.cgColor
        displayLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        layer = displayLayer
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func enqueue(_ sampleBuffer: CMSampleBuffer) {
        guard sampleBuffer.isValid else { return }
        if displayLayer.status == .failed {
            displayLayer.flushAndRemoveImage()
        } else if displayLayer.requiresFlushToResumeDecoding {
            displayLayer.flush()
        }
        displayLayer.enqueue(sampleBuffer)
    }

    func reset() {
        displayLayer.flushAndRemoveImage()
    }

    override func layout() {
        super.layout()
        displayLayer.frame = bounds
    }
}

final class VideoFrameSink {
    weak var view: DisplayLayerView?
    private var pending: CMSampleBuffer?

    func attach(_ view: DisplayLayerView) {
        self.view = view
        if let pending {
            view.enqueue(pending)
        }
    }

    func enqueue(_ sampleBuffer: CMSampleBuffer) {
        pending = sampleBuffer
        view?.enqueue(sampleBuffer)
    }

    func reset() {
        pending = nil
        view?.reset()
    }
}

struct DisplayLayerRepresentable: NSViewRepresentable {
    let sink: VideoFrameSink

    func makeNSView(context: Context) -> DisplayLayerView {
        let view = DisplayLayerView(frame: .zero)
        sink.attach(view)
        return view
    }

    func updateNSView(_ nsView: DisplayLayerView, context: Context) {
        if sink.view !== nsView {
            sink.attach(nsView)
        }
    }

    static func dismantleNSView(_ nsView: DisplayLayerView, coordinator: ()) {
        nsView.reset()
    }
}

// MARK: - Input capture

/// Small local pointer drawn above the video. `NSCursor.arrow.image` is empty
/// on current macOS releases, so the arrow is drawn by hand.
final class CursorBadgeView: NSView {
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 2, y: 2))
        path.line(to: NSPoint(x: 2, y: 17.5))
        path.line(to: NSPoint(x: 6.2, y: 13.4))
        path.line(to: NSPoint(x: 9.2, y: 20.5))
        path.line(to: NSPoint(x: 12.2, y: 19.1))
        path.line(to: NSPoint(x: 9.2, y: 12.2))
        path.line(to: NSPoint(x: 14.2, y: 12.2))
        path.close()

        NSColor.black.withAlphaComponent(0.85).setStroke()
        path.lineWidth = 3
        path.stroke()

        NSColor.white.setFill()
        path.fill()

        NSColor.black.setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

/// Transparent overlay that captures mouse/keyboard events, draws a local
/// cursor, and (in relative mode) keeps the pointer centred like a game client.
final class InputCaptureView: NSView {
    var onEvent: ((RemoteInputEvent) -> Void)?
    var onDisconnectHotkey: (() -> Void)?
    var onEscape: (() -> Void)?
    var onMouseActivity: (() -> Void)?

    var videoPixelSize: CGSize = .zero {
        didSet {
            guard videoPixelSize != oldValue else { return }
            updateCursorLayer()
            window?.invalidateCursorRects(for: self)
        }
    }
    var displayPixelWidth: CGFloat = 0
    var relativeMode = false {
        didSet {
            guard relativeMode != oldValue else { return }
            releaseRemoteInput()
            pendingMouseMove = nil
            pendingFlush?.cancel()
            pendingFlush = nil
            lastSentFlags = nil
            cursorPoint = CGPoint(x: bounds.midX, y: bounds.midY)
            warpToCenter()
            ignoreNextRelativeMove = relativeMode
            updateCursorLayer()
            window?.invalidateCursorRects(for: self)
        }
    }
    var showsCursor = true {
        didSet {
            guard showsCursor != oldValue else { return }
            if !showsCursor { releaseRemoteInput() }
            updateCursorLayer()
            window?.invalidateCursorRects(for: self)
        }
    }

    private let cursorView = CursorBadgeView(frame: NSRect(x: 0, y: 0, width: 18, height: 24))
    private let cursorHotSpot = CGPoint(x: 2, y: 2)
    private var cursorPoint = CGPoint.zero
    private var mouseInside = false
    private var trackingArea: NSTrackingArea?
    private var keyMonitor: Any?
    private var resignKeyObserver: NSObjectProtocol?
    private var becomeKeyObserver: NSObjectProtocol?
    private var resignActiveObserver: NSObjectProtocol?
    private var becomeActiveObserver: NSObjectProtocol?
    private var sentButtons: Set<UInt8> = []
    private var lastMouseMoveSentAt: CFAbsoluteTime = 0
    private var pendingMouseMove: (x: Double, y: Double)?
    private var pendingFlush: DispatchWorkItem?
    private var lastSentFlags: UInt8?
    private var sentKeys: Set<UInt16> = []
    private var ignoreNextRelativeMove = false

    private static let hiddenCursor: NSCursor = {
        let image = NSImage(size: NSSize(width: 1, height: 1))
        return NSCursor(image: image, hotSpot: .zero)
    }()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        cursorView.isHidden = true
        cursorView.wantsLayer = true
        addSubview(cursorView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        removeKeyMonitor()
        if let resignKeyObserver {
            NotificationCenter.default.removeObserver(resignKeyObserver)
        }
        if let becomeKeyObserver {
            NotificationCenter.default.removeObserver(becomeKeyObserver)
        }
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
        }
        if let becomeActiveObserver {
            NotificationCenter.default.removeObserver(becomeActiveObserver)
        }
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            removeKeyMonitor()
            removeWindowObservers()
            removeAppObservers()
            releaseRemoteInput()
            pendingFlush?.cancel()
            pendingFlush = nil
            pendingMouseMove = nil
            return
        }
        installKeyMonitorIfNeeded()
        installWindowObservers()
        installAppObservers()
        updateCursorLayer()
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            if window.firstResponder == nil || window.firstResponder is NSWindow {
                window.makeFirstResponder(self)
            }
        }
    }

    func stopKeyMonitoring() {
        removeKeyMonitor()
        releaseRemoteInput()
        pendingFlush?.cancel()
        pendingFlush = nil
        pendingMouseMove = nil
    }

    private func installWindowObservers() {
        removeWindowObservers()
        guard let window else { return }
        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.releaseRemoteInput()
            self.updateCursorLayer()
            self.window?.invalidateCursorRects(for: self)
        }
        becomeKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.lastSentFlags = nil
            if self.relativeMode {
                self.warpToCenter()
                self.ignoreNextRelativeMove = true
            }
            self.updateCursorLayer()
            self.window?.invalidateCursorRects(for: self)
        }
    }

    private func removeWindowObservers() {
        if let resignKeyObserver {
            NotificationCenter.default.removeObserver(resignKeyObserver)
            self.resignKeyObserver = nil
        }
        if let becomeKeyObserver {
            NotificationCenter.default.removeObserver(becomeKeyObserver)
            self.becomeKeyObserver = nil
        }
    }

    private func installAppObservers() {
        removeAppObservers()
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.releaseRemoteInput()
            self.updateCursorLayer()
            self.window?.invalidateCursorRects(for: self)
        }
        becomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.lastSentFlags = nil
            if self.relativeMode {
                self.warpToCenter()
                self.ignoreNextRelativeMove = true
            }
            self.updateCursorLayer()
            self.window?.invalidateCursorRects(for: self)
        }
    }

    private func removeAppObservers() {
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
            self.resignActiveObserver = nil
        }
        if let becomeActiveObserver {
            NotificationCenter.default.removeObserver(becomeActiveObserver)
            self.becomeActiveObserver = nil
        }
    }

    /// Releases buttons/modifiers on the remote side when focus or the view
    /// goes away, so nothing sticks on the host.
    private func releaseRemoteInput() {
        pendingFlush?.cancel()
        pendingFlush = nil
        pendingMouseMove = nil
        let keys = sentKeys
        sentKeys.removeAll()
        let buttons = sentButtons
        sentButtons.removeAll()
        guard onEvent != nil else { return }
        for button in buttons {
            onEvent?(.mouseButton(button: button, down: false, clickCount: 1))
        }
        let regularKeys = keys.filter { !InputInjector.isModifierKey($0) }
        let modifierKeys = keys.filter { InputInjector.isModifierKey($0) && $0 != 0x39 }
        for key in regularKeys {
            onEvent?(.key(keyCode: key, down: false, flags: 0))
        }
        for key in modifierKeys {
            onEvent?(.key(keyCode: key, down: false, flags: 0))
        }
        lastSentFlags = 0
        onEvent?(.flags(0))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        // Hide the system cursor only over the actual video content, not over
        // letterbox bars or the floating toolbar.
        guard showsCursor, NSApp.isActive, window?.isKeyWindow == true else { return }
        addCursorRect(contentRect, cursor: Self.hiddenCursor)
    }

    override func layout() {
        super.layout()
        updateCursorLayer()
        window?.invalidateCursorRects(for: self)
    }

    private func updateCursorLayer() {
        let active = NSApp.isActive && (window?.isKeyWindow == true)
        let insideContent = relativeMode || contentRect.contains(cursorPoint)
        cursorView.isHidden = !(active && showsCursor && mouseInside && insideContent)
        cursorView.frame.origin = CGPoint(
            x: cursorPoint.x - cursorHotSpot.x,
            y: cursorPoint.y - cursorHotSpot.y
        )
    }

    // MARK: Mouse

    override func mouseEntered(with event: NSEvent) {
        onMouseActivity?()
        mouseInside = true
        let location = convert(event.locationInWindow, from: nil)
        if relativeMode {
            cursorPoint = CGPoint(x: bounds.midX, y: bounds.midY)
            warpToCenter()
            ignoreNextRelativeMove = true
        } else {
            cursorPoint = location
        }
        updateCursorLayer()
        guard NSApp.isActive, window?.isKeyWindow == true, !relativeMode else { return }
        sendFlagsIfNeeded(event.modifierFlags)
        _ = sendAbsoluteMove(at: location)
    }

    override func mouseExited(with event: NSEvent) {
        flushPendingMouseMove()
        mouseInside = false
        updateCursorLayer()
    }

    override func mouseMoved(with event: NSEvent) {
        handleMove(event)
    }

    override func mouseDragged(with event: NSEvent) {
        handleMove(event)
    }

    override func rightMouseDragged(with event: NSEvent) {
        handleMove(event)
    }

    override func otherMouseDragged(with event: NSEvent) {
        handleMove(event)
    }

    private func handleMove(_ event: NSEvent) {
        onMouseActivity?()
        guard NSApp.isActive, window?.isKeyWindow == true else { return }
        let location = convert(event.locationInWindow, from: nil)

        if relativeMode {
            cursorPoint = CGPoint(x: bounds.midX, y: bounds.midY)
            if ignoreNextRelativeMove {
                ignoreNextRelativeMove = false
                warpToCenter()
                updateCursorLayer()
                return
            }
            let content = contentRect
            let referencePixelWidth = displayPixelWidth > 0 ? displayPixelWidth : videoPixelSize.width
            if content.width > 0, referencePixelWidth > 0 {
                let scale = referencePixelWidth / content.width
                let dx = Double(event.deltaX * scale)
                let dy = Double(event.deltaY * scale)
                if abs(dx) > 0.001 || abs(dy) > 0.001 {
                    onEvent?(.mouseMoveRelative(dx: dx, dy: dy))
                }
            }
            warpToCenter()
            updateCursorLayer()
            return
        }

        cursorPoint = location
        let content = contentRect
        if content.contains(location) {
            sendFlagsIfNeeded(event.modifierFlags)
            let x = Double((location.x - content.minX) / content.width)
            let y = Double((location.y - content.minY) / content.height)
            if x >= 0, x <= 1, y >= 0, y <= 1 {
                let now = CFAbsoluteTimeGetCurrent()
                if now - lastMouseMoveSentAt >= 0.008 {
                    sendMouseMove(x, y)
                } else {
                    pendingMouseMove = (x, y)
                    schedulePendingFlush()
                }
            }
        } else {
            // Flush the last point inside the video so the remote cursor does
            // not stop short when the local pointer leaves the content.
            flushPendingMouseMove()
        }
        updateCursorLayer()
    }

    private func sendMouseMove(_ x: Double, _ y: Double) {
        pendingMouseMove = nil
        pendingFlush?.cancel()
        pendingFlush = nil
        lastMouseMoveSentAt = CFAbsoluteTimeGetCurrent()
        onEvent?(.mouseMove(x: x, y: y))
    }

    private func schedulePendingFlush() {
        pendingFlush?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.pendingFlush = nil
            self?.flushPendingMouseMove()
        }
        pendingFlush = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.012, execute: item)
    }

    private func flushPendingMouseMove() {
        pendingFlush?.cancel()
        pendingFlush = nil
        guard let pending = pendingMouseMove else { return }
        sendMouseMove(pending.x, pending.y)
    }

    /// Sends the current pointer position ignoring the move throttle. Called
    /// before every button/scroll so clicks can never land at a stale point.
    @discardableResult
    private func sendAbsoluteMove(at location: CGPoint) -> Bool {
        let content = contentRect
        guard content.width > 0, content.height > 0, content.contains(location) else { return false }
        let x = Double((location.x - content.minX) / content.width)
        let y = Double((location.y - content.minY) / content.height)
        guard x >= 0, x <= 1, y >= 0, y <= 1 else { return false }
        sendMouseMove(x, y)
        return true
    }

    private func sendFlagsIfNeeded(_ modifiers: NSEvent.ModifierFlags, force: Bool = false) {
        let flags = InputInjector.protocolFlags(from: modifiers)
        guard force || lastSentFlags != flags else { return }
        lastSentFlags = flags
        onEvent?(.flags(flags))
    }

    private func beginButton(_ button: UInt8, event: NSEvent) {
        onMouseActivity?()
        window?.makeFirstResponder(self)
        let location = convert(event.locationInWindow, from: nil)
        guard relativeMode || contentRect.contains(location) else { return }
        sendFlagsIfNeeded(event.modifierFlags, force: true)
        if relativeMode {
            warpToCenter()
        } else {
            _ = sendAbsoluteMove(at: location)
        }
        sendButton(button, down: true, event: event)
    }

    override func mouseDown(with event: NSEvent) {
        beginButton(0, event: event)
    }

    override func mouseUp(with event: NSEvent) {
        sendButton(0, down: false, event: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        beginButton(1, event: event)
    }

    override func rightMouseUp(with event: NSEvent) {
        sendButton(1, down: false, event: event)
    }

    override func otherMouseDown(with event: NSEvent) {
        beginButton(2, event: event)
    }

    override func otherMouseUp(with event: NSEvent) {
        sendButton(2, down: false, event: event)
    }

    private func sendButton(_ button: UInt8, down: Bool, event: NSEvent) {
        flushPendingMouseMove()
        let location = convert(event.locationInWindow, from: nil)
        if relativeMode {
            cursorPoint = CGPoint(x: bounds.midX, y: bounds.midY)
        } else {
            cursorPoint = location
        }
        updateCursorLayer()
        sendFlagsIfNeeded(event.modifierFlags)
        if down {
            guard relativeMode || contentRect.contains(convert(event.locationInWindow, from: nil)) else {
                return
            }
        } else {
            guard sentButtons.contains(button) else { return }
        }
        let clickCount = UInt8(clamping: max(1, event.clickCount))
        if down {
            sentButtons.insert(button)
        } else {
            sentButtons.remove(button)
        }
        onEvent?(.mouseButton(button: button, down: down, clickCount: clickCount))
    }

    override func scrollWheel(with event: NSEvent) {
        onMouseActivity?()
        guard NSApp.isActive, window?.isKeyWindow == true else { return }
        let location = convert(event.locationInWindow, from: nil)
        guard relativeMode || contentRect.contains(location) else { return }
        sendFlagsIfNeeded(event.modifierFlags, force: true)
        flushPendingMouseMove()
        if relativeMode {
            warpToCenter()
        } else {
            _ = sendAbsoluteMove(at: location)
        }
        let factor = event.hasPreciseScrollingDeltas ? 1.0 : 10.0
        let dx = Double(event.scrollingDeltaX) * factor
        let dy = Double(event.scrollingDeltaY) * factor
        guard abs(dx) > 0.01 || abs(dy) > 0.01 else { return }
        onEvent?(.scroll(dx: dx, dy: dy))
    }

    // MARK: Keyboard

    private func installKeyMonitorIfNeeded() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            self?.handleKeyEvent(event) ?? event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
    }

    private func handleKeyEvent(_ event: NSEvent) -> NSEvent? {
        guard let window, window.isVisible, event.window === window else { return event }
        switch event.type {
        case .keyDown:
            if event.keyCode == 12,
               event.modifierFlags.contains(.command),
               event.modifierFlags.contains(.control) {
                onDisconnectHotkey?()
                return nil
            }
            if event.keyCode == 53, window.styleMask.contains(.fullScreen) {
                onEscape?()
                return nil
            }
            let flags = InputInjector.protocolFlags(from: event.modifierFlags)
            sentKeys.insert(event.keyCode)
            onEvent?(.key(keyCode: event.keyCode, down: true, flags: flags))
            return nil
        case .keyUp:
            let flags = InputInjector.protocolFlags(from: event.modifierFlags)
            sentKeys.remove(event.keyCode)
            onEvent?(.key(keyCode: event.keyCode, down: false, flags: flags))
            return nil
        case .flagsChanged:
            let flags = InputInjector.protocolFlags(from: event.modifierFlags)
            lastSentFlags = flags
            if InputInjector.isModifierKey(event.keyCode) {
                let down = modifierIsDown(keyCode: event.keyCode, flags: event.modifierFlags)
                if event.keyCode != 0x39 {
                    if down { sentKeys.insert(event.keyCode) } else { sentKeys.remove(event.keyCode) }
                }
                onEvent?(.key(
                    keyCode: event.keyCode,
                    down: down,
                    flags: flags
                ))
            } else {
                onEvent?(.flags(flags))
            }
            return nil
        default:
            return event
        }
    }

    private func modifierIsDown(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        switch keyCode {
        case 0x38, 0x3C: return flags.contains(.shift)
        case 0x3B, 0x3E: return flags.contains(.control)
        case 0x3A, 0x3D: return flags.contains(.option)
        case 0x37, 0x36: return flags.contains(.command)
        case 0x39: return true
        case 0x3F: return flags.contains(.function)
        default: return false
        }
    }

    // MARK: Helpers

    private var contentRect: CGRect {
        guard videoPixelSize.width > 0, videoPixelSize.height > 0 else { return bounds }
        return AVMakeRect(aspectRatio: videoPixelSize, insideRect: bounds)
    }

    private func warpToCenter() {
        guard NSApp.isActive, let window, window.isKeyWindow else { return }
        let windowPoint = convert(CGPoint(x: bounds.midX, y: bounds.midY), to: nil)
        let screenPoint = window.convertPoint(toScreen: windowPoint)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        CGWarpMouseCursorPosition(CGPoint(x: screenPoint.x, y: primaryHeight - screenPoint.y))
    }
}

struct InputCaptureRepresentable: NSViewRepresentable {
    let model: ClientViewModel
    let videoSize: CGSize
    let displayPixelWidth: CGFloat
    var onActivity: (() -> Void)? = nil

    func makeNSView(context: Context) -> InputCaptureView {
        let view = InputCaptureView(frame: .zero)
        configure(view)
        return view
    }

    func updateNSView(_ nsView: InputCaptureView, context: Context) {
        configure(nsView)
    }

    static func dismantleNSView(_ nsView: InputCaptureView, coordinator: ()) {
        nsView.stopKeyMonitoring()
    }

    private func configure(_ view: InputCaptureView) {
        view.videoPixelSize = videoSize
        view.displayPixelWidth = displayPixelWidth
        view.relativeMode = model.relativeMouse
        view.showsCursor = model.isConnected
        view.onMouseActivity = onActivity
        view.onEvent = { [weak model] event in
            model?.sendInput(event)
        }
        view.onDisconnectHotkey = { [weak model] in
            model?.disconnect()
            model?.showToast("已断开连接")
        }
        view.onEscape = {
            NSApp.keyWindow?.toggleFullScreen(nil)
        }
    }
}
