import Foundation
import AppKit

/// Two-way text + image clipboard sync. All pasteboard access and timer state
/// runs on the main thread; callers can invoke it from any queue.
public final class ClipboardSync {
    public var isEnabled = true
    public var onLocalContent: ((ClipboardContent) -> Void)?
    public var onAppliedRemote: (() -> Void)?

    private var timer: Timer?
    private var lastChangeCount: Int
    private let pasteboard: NSPasteboard
    private let maxTextLength = ClipboardPayload.maxTextLength
    private let maxImageBytes = ClipboardPayload.maxImageBytes

    public init(pasteboard: NSPasteboard? = nil) {
        let resolved = pasteboard ?? Self.resolvedPasteboard()
        self.pasteboard = resolved
        lastChangeCount = resolved.changeCount
    }

    /// Allows headless tests to use a private pasteboard via an env variable,
    /// so automated checks never touch the user's real clipboard.
    private static func resolvedPasteboard() -> NSPasteboard {
        if let name = ProcessInfo.processInfo.environment["HGD_CLIPBOARD_PASTEBOARD"],
           !name.isEmpty {
            return NSPasteboard(name: NSPasteboard.Name(name))
        }
        return .general
    }

    public func start() {
        onMain {
            self.stopLocked()
            self.lastChangeCount = self.pasteboard.changeCount
            let timer = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in
                self?.poll()
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    public func stop() {
        onMain {
            self.stopLocked()
        }
    }

    private func stopLocked() {
        timer?.invalidate()
        timer = nil
    }

    private func poll() {
        guard isEnabled else { return }
        let count = pasteboard.changeCount
        guard count != lastChangeCount else { return }
        lastChangeCount = count

        if let text = pasteboard.string(forType: .string),
           !text.isEmpty,
           text.count <= maxTextLength {
            onLocalContent?(.text(text))
            return
        }
        if let png = readImage(pasteboard) {
            onLocalContent?(.png(png))
        }
    }

    public func apply(_ content: ClipboardContent) {
        onMain {
            let pasteboard = self.pasteboard
            switch content {
            case .text(let text):
                guard !text.isEmpty, text.count <= self.maxTextLength else { return }
                if pasteboard.string(forType: .string) == text {
                    self.lastChangeCount = pasteboard.changeCount
                    return
                }
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
            case .png(let data):
                guard !data.isEmpty, data.count <= self.maxImageBytes else { return }
                if pasteboard.data(forType: .png) == data {
                    self.lastChangeCount = pasteboard.changeCount
                    return
                }
                pasteboard.clearContents()
                pasteboard.setData(data, forType: .png)
                if let rep = NSBitmapImageRep(data: data),
                   let tiff = rep.representation(using: .tiff, properties: [:]) {
                    pasteboard.setData(tiff, forType: .tiff)
                }
            }
            self.lastChangeCount = pasteboard.changeCount
            self.onAppliedRemote?()
        }
    }

    private func readImage(_ pasteboard: NSPasteboard) -> Data? {
        if let png = pasteboard.data(forType: .png), png.count <= maxImageBytes {
            return png
        }
        guard let tiff = pasteboard.data(forType: .tiff),
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]),
              png.count <= maxImageBytes else {
            return nil
        }
        return png
    }

    private func onMain(_ block: @escaping () -> Void) {
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }
}
