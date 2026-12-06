import Foundation
import AppKit
import ScreenCaptureKit
import CoreMedia
import CoreVideo

public enum CaptureError: Error, LocalizedError {
    case noDisplay
    case noPermission
    case sckFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noDisplay: return "没有找到可共享的显示器"
        case .noPermission: return "缺少屏幕录制权限，请在系统设置中授权"
        case .sckFailed(let message): return "屏幕采集失败：\(message)"
        }
    }
}

/// Wraps ScreenCaptureKit and delivers video/audio sample buffers on serial queues.
public final class CaptureEngine: NSObject, SCStreamOutput, SCStreamDelegate {
    public var onVideoFrame: ((CMSampleBuffer) -> Void)?
    public var onAudioBuffer: ((CMSampleBuffer) -> Void)?
    public var onError: ((String) -> Void)?

    private var stream: SCStream?
    private let videoQueue = DispatchQueue(label: "hgd.capture.video")
    private let audioQueue = DispatchQueue(label: "hgd.capture.audio")
    private var running = false

    public override init() {
        super.init()
    }

    public func start(displayID: CGDirectDisplayID, width: Int, height: Int, fps: Int, captureAudio: Bool) async throws {
        stop()
        guard Permissions.hasScreenRecording else {
            // Never trigger the system TCC prompt from the capture hot path.
            // The UI asks the user to add the app in System Settings instead.
            throw CaptureError.noPermission
        }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw CaptureError.sckFailed(error.localizedDescription)
        }

        guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
            throw CaptureError.noDisplay
        }

        // Hide our own windows from the capture to avoid mirror feedback.
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundle = Bundle.main.bundleIdentifier
        let ownWindows = content.windows.filter { window in
            if let app = window.owningApplication {
                return app.processID == ownPID || (ownBundle != nil && app.bundleIdentifier == ownBundle)
            }
            return false
        }
        let filter = SCContentFilter(display: display, excludingWindows: ownWindows)

        let config = SCStreamConfiguration()
        config.width = max(2, width)
        config.height = max(2, height)
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, fps)))
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        config.scalesToFit = true
        config.showsCursor = false
        config.queueDepth = 3
        config.capturesAudio = captureAudio
        if captureAudio {
            config.sampleRate = 48000
            config.channelCount = 2
            config.excludesCurrentProcessAudio = true
        }

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
        if captureAudio {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        }
        do {
            try await stream.startCapture()
        } catch {
            throw CaptureError.sckFailed(error.localizedDescription)
        }
        self.stream = stream
        running = true
    }

    public func stop() {
        running = false
        guard let stream else { return }
        self.stream = nil
        stream.stopCapture { _ in }
    }

    public var isRunning: Bool { running }

    // MARK: - SCStreamOutput

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }
        switch type {
        case .screen:
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let statusRaw = attachments.first?[.status] as? Int,
                  let status = SCFrameStatus(rawValue: statusRaw),
                  status == .complete else {
                return
            }
            onVideoFrame?(sampleBuffer)
        case .audio:
            onAudioBuffer?(sampleBuffer)
        case .microphone:
            break
        @unknown default:
            break
        }
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        running = false
        self.stream = nil
        onError?(error.localizedDescription)
    }
}

public enum Permissions {
    public static var hasScreenRecording: Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    public static func requestScreenRecording() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    public static var hasAccessibility: Bool {
        AXIsProcessTrusted()
    }

    @discardableResult
    public static func requestAccessibility() -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    public static func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    public static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    public static func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }
}

// ScreenCaptureKit delivers callbacks on its own serial queues; `CaptureEngine`
// only mutates its stream/state from those callbacks and the serial start/stop
// path. Checked conformance is not expressible because the framework types are
// not Sendable; this is an explicit, documented exception.
extension CaptureEngine: @unchecked Sendable {}
