import AppKit
import CoreGraphics
import Combine
import RemoteCore

/// Same-Mac control bridge.
///
/// The client window is hidden, physical mouse events are swallowed and sent
/// through the normal client→host channel, and the host injects them back with
/// `InputInjector.injectedEventTag`. The tap lets tagged events through, so
/// they reach the frontmost app instead of looping back into the client.
/// Keyboard events are not captured: they go straight to the frontmost app.
final class SelfControlController: ObservableObject {
    static let shared = SelfControlController()

    @Published private(set) var isActive = false

    private let model = ClientViewModel.shared
    private weak var mainWindow: NSWindow?
    private var statusPanel: NSPanel?
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var stateSubscription: AnyCancellable?
    private var lastSentFlags: UInt8?
    private var lastMoveSentAt: CFAbsoluteTime = 0
    private var pendingMove: (x: Double, y: Double)?
    private var pendingFlush: DispatchWorkItem?
    private var tapFailures = 0

    private init() {}

    @discardableResult
    func start() -> Bool {
        guard !isActive else { return true }
        guard model.isConnected else {
            model.showToast("请先连接主机，再开启本机自控")
            return false
        }
        guard model.isLocalConnection else {
            model.showToast("本机自控仅用于连接这台 Mac 的主机")
            return false
        }
        guard Permissions.hasAccessibility else {
            model.showToast("请先授权辅助功能，再开启本机自控")
            Permissions.openAccessibilitySettings()
            return false
        }
        guard Permissions.hasScreenRecording else {
            model.showToast("请先授权屏幕录制，再开启本机自控")
            Permissions.openScreenRecordingSettings()
            return false
        }
        guard let display = model.activeDisplay, display.isMain else {
            model.showToast("本机自控仅支持主机主显示器")
            return false
        }
        guard let window = NSApp.windows.first(where: { $0.title == "HGD 远程" && $0.isVisible })
                ?? NSApp.mainWindow else {
            model.showToast("未找到主窗口")
            return false
        }
        guard !window.styleMask.contains(.fullScreen) else {
            model.showToast("请先退出全屏，再开启本机自控")
            return false
        }
        guard installTap() else {
            model.showToast("无法创建鼠标监听：请确认辅助功能授权")
            Permissions.openAccessibilitySettings()
            return false
        }

        let panel = makeStatusPanel()
        statusPanel = panel
        panel.orderFrontRegardless()

        mainWindow = window
        window.orderOut(nil)
        NSApp.deactivate()

        isActive = true
        tapFailures = 0
        lastSentFlags = nil
        stateSubscription = model.$state.sink { [weak self] state in
            guard let self else { return }
            if self.isActive, !Self.isConnected(state) {
                DispatchQueue.main.async { self.stop() }
            }
        }
        return true
    }

    func stop() {
        guard isActive else { return }
        isActive = false
        stateSubscription?.cancel()
        stateSubscription = nil
        pendingFlush?.cancel()
        pendingFlush = nil
        pendingMove = nil
        removeTap()
        statusPanel?.close()
        statusPanel = nil
        mainWindow?.makeKeyAndOrderFront(nil)
        mainWindow = nil
        NSApp.activate(ignoringOtherApps: true)
    }

    private static func isConnected(_ state: ClientState) -> Bool {
        if case .connected = state { return true }
        return false
    }

    private func makeStatusPanel() -> NSPanel {
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let frame = NSRect(
            x: screen.visibleFrame.maxX - 396,
            y: screen.visibleFrame.maxY - 56,
            width: 384,
            height: 44
        )
        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 384, height: 44))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.84).cgColor
        container.layer?.cornerRadius = 12
        container.layer?.borderWidth = 1
        container.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor

        let label = NSTextField(labelWithString: "本机自控中 · 鼠标已接管 · 键盘直达前台 App · ⌃⌘Q 退出")
        label.frame = NSRect(x: 12, y: 12, width: 360, height: 20)
        label.font = .systemFont(ofSize: 11.5, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        container.addSubview(label)
        panel.contentView = container
        return panel
    }

    private func installTap() -> Bool {
        let types: [CGEventType] = [
            .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged,
            .otherMouseDown, .otherMouseUp, .otherMouseDragged,
            .scrollWheel, .keyDown
        ]
        var mask = CGEventMask(0)
        for type in types {
            mask |= CGEventMask(1) << CGEventMask(type.rawValue)
        }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let controller = Unmanaged<SelfControlController>.fromOpaque(refcon).takeUnretainedValue()
                return controller.handle(type: type, event: event)
            },
            userInfo: refcon
        ) else {
            return false
        }
        self.tap = tap
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            self.tap = nil
            return false
        }
        tapSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func removeTap() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let tapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes)
        }
        tap = nil
        tapSource = nil
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            tapFailures += 1
            if tapFailures >= 3 {
                DispatchQueue.main.async { self.stop() }
            } else if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        // Events injected by the host must reach the frontmost app, otherwise
        // this tap would swallow them and create a feedback loop.
        if event.getIntegerValueField(.eventSourceUserData) == InputInjector.injectedEventTag {
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown {
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            if keyCode == 12,
               event.flags.contains(.maskControl),
               event.flags.contains(.maskCommand) {
                DispatchQueue.main.async { self.stop() }
                return nil
            }
            // Keyboard goes directly to the frontmost app.
            return Unmanaged.passUnretained(event)
        }

        guard let bounds = activeDisplayBounds() else { return nil }
        let point = event.location
        let x = min(max((point.x - bounds.minX) / bounds.width, 0), 1)
        let y = min(max((point.y - bounds.minY) / bounds.height, 0), 1)

        switch type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            forwardMove(x: Double(x), y: Double(y))
        case .leftMouseDown, .leftMouseUp:
            forwardButton(button: 0, down: type == .leftMouseDown,
                          x: Double(x), y: Double(y), event: event)
        case .rightMouseDown, .rightMouseUp:
            forwardButton(button: 1, down: type == .rightMouseDown,
                          x: Double(x), y: Double(y), event: event)
        case .otherMouseDown, .otherMouseUp:
            forwardButton(button: 2, down: type == .otherMouseDown,
                          x: Double(x), y: Double(y), event: event)
        case .scrollWheel:
            forwardScroll(x: Double(x), y: Double(y), event: event)
        default:
            return Unmanaged.passUnretained(event)
        }
        return nil
    }

    private func activeDisplayBounds() -> CGRect? {
        guard let display = model.activeDisplay, display.isMain else { return nil }
        return CGDisplayBounds(CGMainDisplayID())
    }

    private func forwardMove(x: Double, y: Double) {
        let now = CFAbsoluteTimeGetCurrent()
        if now - lastMoveSentAt >= 0.008 {
            sendMove(x: x, y: y)
        } else {
            pendingMove = (x, y)
            scheduleFlush()
        }
    }

    private func sendMove(x: Double, y: Double) {
        pendingMove = nil
        pendingFlush?.cancel()
        pendingFlush = nil
        lastMoveSentAt = CFAbsoluteTimeGetCurrent()
        model.sendInput(.mouseMove(x: x, y: y))
    }

    private func scheduleFlush() {
        pendingFlush?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, let pending = self.pendingMove else { return }
            self.sendMove(x: pending.x, y: pending.y)
        }
        pendingFlush = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.012, execute: item)
    }

    private func flushPendingMove() {
        pendingFlush?.cancel()
        pendingFlush = nil
        guard let pending = pendingMove else { return }
        sendMove(x: pending.x, y: pending.y)
    }

    private func forwardButton(button: UInt8, down: Bool, x: Double, y: Double, event: CGEvent) {
        flushPendingMove()
        sendFlags(event.flags, force: true)
        sendMove(x: x, y: y)
        let click = event.getIntegerValueField(.mouseEventClickState)
        let clickCount = UInt8(clamping: max(1, Int(click)))
        model.sendInput(.mouseButton(button: button, down: down, clickCount: clickCount))
    }

    private func forwardScroll(x: Double, y: Double, event: CGEvent) {
        flushPendingMove()
        sendFlags(event.flags, force: true)
        sendMove(x: x, y: y)
        let nsEvent = NSEvent(cgEvent: event)
        let factor = (nsEvent?.hasPreciseScrollingDeltas ?? false) ? 1.0 : 10.0
        let dx = Double(nsEvent?.scrollingDeltaX ?? 0) * factor
        let dy = Double(nsEvent?.scrollingDeltaY ?? 0) * factor
        guard abs(dx) > 0.01 || abs(dy) > 0.01 else { return }
        model.sendInput(.scroll(dx: dx, dy: dy))
    }

    private func sendFlags(_ flags: CGEventFlags, force: Bool = false) {
        let byte = InputInjector.protocolFlags(from: flags)
        guard force || lastSentFlags != byte else { return }
        lastSentFlags = byte
        model.sendInput(.flags(byte))
    }
}
