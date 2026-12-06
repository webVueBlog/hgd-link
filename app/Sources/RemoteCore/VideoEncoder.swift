import Foundation
import VideoToolbox
import CoreMedia
import CoreVideo

public struct EncodedVideoFrame {
    public let data: Data
    public let ptsMicros: Int64
    public let keyframe: Bool
}

public enum VideoEncoderError: Error, LocalizedError {
    case creationFailed(OSStatus)
    case configurationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .creationFailed(let status): return "硬件编码器创建失败 (\(status))"
        case .configurationFailed(let name): return "编码器参数设置失败：\(name)"
        }
    }
}

/// Bounds how many captured frames may be waiting inside the encoder. Without
/// this, a 4.7 MP/120 screen can queue hundreds of megabytes behind a slower
/// encoder. Drop before encoding so frame IDs stay contiguous.
public final class EncodeCredit: @unchecked Sendable {
    private let limit: Int
    private var inFlight = 0
    private let lock = NSLock()

    public init(limit: Int = 3) {
        self.limit = max(1, limit)
    }

    public func acquire() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard inFlight < limit else { return false }
        inFlight += 1
        return true
    }

    public func release() {
        lock.lock()
        inFlight = max(0, inFlight - 1)
        lock.unlock()
    }

    public var current: Int {
        lock.lock()
        defer { lock.unlock() }
        return inFlight
    }
}

/// Hardware H.264 / HEVC encoder with low-latency, no-B-frame settings.
public final class VideoEncoder {
    public let codec: VideoCodec
    public let width: Int
    public let height: Int
    public let fps: Int
    public let bitrate: Int

    public var onEncodedFrame: ((EncodedVideoFrame) -> Void)?
    public var onParameterSets: ((VideoFormat) -> Void)?
    public var onError: ((String) -> Void)?
    public var onDroppedFrame: (() -> Void)?
    /// Called exactly once for every accepted `encode` call, on the encoder
    /// queue. The host uses it to release a capture-to-encode credit.
    public var onFrameFinished: (() -> Void)?

    private var session: VTCompressionSession?
    private let queue = DispatchQueue(label: "hgd.video.encoder")
    private var forceKeyframeNext = false
    private var lastParameterData: Data?
    private var frameCount: UInt64 = 0

    public init?(width: Int, height: Int, fps: Int, bitrate: Int, preferredCodec: VideoCodec) {
        let evenWidth = max(2, width - width % 2)
        let evenHeight = max(2, height - height % 2)
        self.width = evenWidth
        self.height = evenHeight
        self.fps = max(1, fps)
        self.bitrate = max(1_000_000, bitrate)

        var createdCodec = preferredCodec
        var createdSession = Self.makeSession(
            codec: preferredCodec, width: evenWidth, height: evenHeight,
            fps: self.fps, bitrate: self.bitrate
        )
        if createdSession == nil && preferredCodec == .hevc {
            createdCodec = .h264
            createdSession = Self.makeSession(
                codec: .h264, width: evenWidth, height: evenHeight,
                fps: self.fps, bitrate: self.bitrate
            )
        }
        guard let session = createdSession else { return nil }
        self.codec = createdCodec
        self.session = session

        VTCompressionSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTCompressionSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTCompressionSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: self.fps * 2))
        VTCompressionSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: NSNumber(value: 2.0))
        VTCompressionSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: self.fps))
        VTCompressionSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: self.bitrate))
        let maxBytesPerSec = Int(Double(self.bitrate) / 8.0 * 1.25)
        VTCompressionSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: [NSNumber(value: maxBytesPerSec), NSNumber(value: 1)] as CFArray)
        let profile: CFString = createdCodec == .hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel
        VTCompressionSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: profile)
        VTCompressionSessionPrepareToEncodeFrames(session)
    }

    private static func makeSession(codec: VideoCodec, width: Int, height: Int, fps: Int, bitrate: Int) -> VTCompressionSession? {
        var session: VTCompressionSession?
        let codecType: CMVideoCodecType = codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
        let specification: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true,
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true
        ]
        let imageAttributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any]()
        ]
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: codecType,
            encoderSpecification: specification as CFDictionary,
            imageBufferAttributes: imageAttributes as CFDictionary,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &session
        )
        guard status == noErr else { return nil }
        return session
    }

    public func encode(pixelBuffer: CVPixelBuffer, pts: CMTime) {
        queue.async { [weak self] in
            guard let self else { return }
            guard let session = self.session else {
                self.onFrameFinished?()
                return
            }
            var frameProperties: CFDictionary?
            if self.forceKeyframeNext {
                frameProperties = [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
                self.forceKeyframeNext = false
            }
            self.frameCount += 1
            var infoFlags: VTEncodeInfoFlags = []
            let status = VTCompressionSessionEncodeFrame(
                session,
                imageBuffer: pixelBuffer,
                presentationTimeStamp: pts,
                duration: .invalid,
                frameProperties: frameProperties,
                infoFlagsOut: &infoFlags
            ) { [weak self] status, encodeFlags, sampleBuffer in
                guard let self else { return }
                self.onFrameFinished?()
                if status != noErr {
                    if status != -12902 { // kVTVideoEncoderMalfunctionErr: transient, keep going
                        self.onError?("编码失败 (\(status))")
                    }
                    return
                }
                if (encodeFlags.rawValue & VTEncodeInfoFlags.frameDropped.rawValue) != 0 {
                    self.onDroppedFrame?()
                    return
                }
                guard let sampleBuffer else { return }
                self.handleEncodedSample(sampleBuffer)
            }
            if status != noErr {
                self.onError?("送帧到编码器失败 (\(status))")
                self.onFrameFinished?()
            }
        }
    }

    public func forceKeyframe() {
        queue.async { [weak self] in
            self?.forceKeyframeNext = true
        }
    }

    private func handleEncodedSample(_ sampleBuffer: CMSampleBuffer) {
        guard let format = CMSampleBufferGetFormatDescription(sampleBuffer) else { return }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]]
        let notSync = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false
        let isKeyframe = !notSync

        if isKeyframe, let parameterSets = Self.parameterSets(from: format, codec: codec) {
            var parameterData = Data()
            for set in parameterSets { parameterData.append(set) }
            if parameterData != lastParameterData {
                lastParameterData = parameterData
                let videoFormat = VideoFormat(
                    codec: codec,
                    width: Int(CMVideoFormatDescriptionGetDimensions(format).width),
                    height: Int(CMVideoFormatDescriptionGetDimensions(format).height),
                    parameterSets: parameterSets
                )
                onParameterSets?(videoFormat)
            }
        }

        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        let length = CMBlockBufferGetDataLength(dataBuffer)
        guard length > 0 else { return }
        var data = Data(count: length)
        let copyStatus = data.withUnsafeMutableBytes { ptr -> OSStatus in
            guard let base = ptr.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(dataBuffer, atOffset: 0, dataLength: length, destination: base)
        }
        guard copyStatus == kCMBlockBufferNoErr else { return }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let ptsMicros = Int64((CMTimeGetSeconds(pts) * 1_000_000).rounded())
        onEncodedFrame?(EncodedVideoFrame(data: data, ptsMicros: ptsMicros, keyframe: isKeyframe))
    }

    private static func parameterSets(from format: CMVideoFormatDescription, codec: VideoCodec) -> [Data]? {
        var count = 0
        if codec == .hevc {
            let status = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                format, parameterSetIndex: 0,
                parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil
            )
            guard status == noErr, count > 0 else { return nil }
            var sets: [Data] = []
            for i in 0..<count {
                var pointer: UnsafePointer<UInt8>?
                var size = 0
                let s = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                    format, parameterSetIndex: i,
                    parameterSetPointerOut: &pointer, parameterSetSizeOut: &size,
                    parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
                )
                if s == noErr, let pointer, size > 0 {
                    sets.append(Data(bytes: pointer, count: size))
                }
            }
            return sets
        } else {
            let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                format, parameterSetIndex: 0,
                parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil
            )
            guard status == noErr, count > 0 else { return nil }
            var sets: [Data] = []
            for i in 0..<count {
                var pointer: UnsafePointer<UInt8>?
                var size = 0
                let s = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    format, parameterSetIndex: i,
                    parameterSetPointerOut: &pointer, parameterSetSizeOut: &size,
                    parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
                )
                if s == noErr, let pointer, size > 0 {
                    sets.append(Data(bytes: pointer, count: size))
                }
            }
            return sets
        }
    }

    public func invalidate() {
        queue.async { [weak self] in
            guard let self, let session = self.session else { return }
            self.session = nil
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
        }
    }
}

private func VTCompressionSessionSetProperty(_ session: VTCompressionSession, key: CFString, value: CFTypeRef?) {
    VTSessionSetProperty(session, key: key, value: value)
}

// Encoder state and VideoToolbox calls are confined to `queue`; callbacks are
// delivered on that queue or documented VideoToolbox queues. VideoToolbox is
// not Sendable, so this is an explicit exception rather than a compiler claim.
extension VideoEncoder: @unchecked Sendable {}
