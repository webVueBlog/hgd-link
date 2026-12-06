import Foundation

/// Serializes pointer moves to the remote host without flooding the control
/// channel. One instance per input surface; call from the main thread.
///
/// - `sendMove` throttles to `moveInterval` and always delivers the final
///   position via `flush()` (a scheduled 12 ms tail flush).
/// - `sendFlags` de-duplicates modifier bytes unless forced.
/// - `cancel` drops a pending move without sending.
public final class PointerEventDispatcher {
    public var onEvent: ((RemoteInputEvent) -> Void)?
    public var moveInterval: CFAbsoluteTime = 0.008
    public var flushDelay: TimeInterval = 0.012

    private var lastMoveSentAt: CFAbsoluteTime = 0
    private var pendingMove: (x: Double, y: Double)?
    private var pendingFlush: DispatchWorkItem?
    private var lastFlags: UInt8?

    public init() {}

    public func sendMove(x: Double, y: Double, force: Bool = false) {
        let now = CFAbsoluteTimeGetCurrent()
        if force || now - lastMoveSentAt >= moveInterval {
            cancelPendingFlush()
            pendingMove = nil
            lastMoveSentAt = now
            onEvent?(.mouseMove(x: x, y: y))
        } else {
            pendingMove = (x, y)
            scheduleFlush()
        }
    }

    public func flush() {
        cancelPendingFlush()
        guard let pending = pendingMove else { return }
        pendingMove = nil
        lastMoveSentAt = CFAbsoluteTimeGetCurrent()
        onEvent?(.mouseMove(x: pending.x, y: pending.y))
    }

    public func cancel() {
        cancelPendingFlush()
        pendingMove = nil
    }

    public func sendFlags(_ flags: UInt8, force: Bool = false) {
        guard force || lastFlags != flags else { return }
        lastFlags = flags
        onEvent?(.flags(flags))
    }

    public func resetFlags() {
        lastFlags = nil
    }

    /// Record a flags state that was already transmitted by another event
    /// (e.g. a key event), so the next mouse move does not duplicate it.
    public func rememberFlags(_ flags: UInt8) {
        lastFlags = flags
    }

    private func scheduleFlush() {
        cancelPendingFlush()
        let item = DispatchWorkItem { [weak self] in
            self?.pendingFlush = nil
            self?.flush()
        }
        pendingFlush = item
        DispatchQueue.main.asyncAfter(deadline: .now() + flushDelay, execute: item)
    }

    private func cancelPendingFlush() {
        pendingFlush?.cancel()
        pendingFlush = nil
    }
}
