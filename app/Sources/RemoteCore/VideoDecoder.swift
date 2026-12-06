import Foundation
import VideoToolbox
import CoreMedia
import CoreVideo

public enum VideoDecoderError: Error, LocalizedError {
    case formatCreationFailed(OSStatus)
    case sessionCreationFailed(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .formatCreationFailed(let status): return "视频参数解析失败 (\(status))"
        case .sessionCreationFailed(let status): return "硬件解码器创建失败 (\(status))"
        }
    }
}

/// Hardware decoder for H.264 / HEVC. Emits decoded frames on its serial queue.
public final class VideoDecoder {
    public let format: VideoFormat
    public let formatDescription: CMVideoFormatDescription

    public var onDecodedFrame: ((CVImageBuffer, Int64) -> Void)?
    public var onError: ((String) -> Void)?

    private var session: VTDecompressionSession?
    private let queue = DispatchQueue(label: "hgd.video.decoder")
    private var frameCount: UInt64 = 0
    private var lastDecodeErrorLog = Date.distantPast
    private let formatCacheLock = NSLock()
    private var cachedImageFormat: CMVideoFormatDescription?
    private var cachedImageWidth = 0
    private var cachedImageHeight = 0
    private var cachedImagePixelFormat: OSType = 0

    public init(format: VideoFormat) throws {
        self.format = format
        guard let description = Self.makeFormatDescription(format: format) else {
            throw VideoDecoderError.formatCreationFailed(-1)
        }
        self.formatDescription = description

        var session: VTDecompressionSession?
        let decoderSpecification: [CFString: Any] = [
            kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: true
        ]
        let imageAttributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any]()
        ]
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: description,
            decoderSpecification: decoderSpecification as CFDictionary,
            imageBufferAttributes: imageAttributes as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &session
        )
        guard status == noErr, let session else {
            throw VideoDecoderError.sessionCreationFailed(status)
        }
        self.session = session
        VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
    }

    private static func makeFormatDescription(format: VideoFormat) -> CMVideoFormatDescription? {
        var pointers: [UnsafePointer<UInt8>] = []
        var sizes: [Int] = []
        var allocations: [UnsafeMutableRawPointer] = []
        defer { allocations.forEach { $0.deallocate() } }

        for set in format.parameterSets where !set.isEmpty {
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: set.count, alignment: 1)
            set.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), count: set.count)
            allocations.append(buffer)
            pointers.append(UnsafePointer(buffer.assumingMemoryBound(to: UInt8.self)))
            sizes.append(set.count)
        }
        guard !pointers.isEmpty else { return nil }

        var description: CMVideoFormatDescription?
        let status: OSStatus = pointers.withUnsafeBufferPointer { pointerBuffer in
            sizes.withUnsafeBufferPointer { sizeBuffer in
                if format.codec == .hevc {
                    return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: pointerBuffer.count,
                        parameterSetPointers: pointerBuffer.baseAddress!,
                        parameterSetSizes: sizeBuffer.baseAddress!,
                        nalUnitHeaderLength: 4,
                        extensions: nil,
                        formatDescriptionOut: &description
                    )
                } else {
                    return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: pointerBuffer.count,
                        parameterSetPointers: pointerBuffer.baseAddress!,
                        parameterSetSizes: sizeBuffer.baseAddress!,
                        nalUnitHeaderLength: 4,
                        formatDescriptionOut: &description
                    )
                }
            }
        }
        guard status == noErr else { return nil }
        return description
    }

    public func decode(data: Data, ptsMicros: Int64, keyframe: Bool) {
        queue.async { [weak self] in
            guard let self, let session = self.session else { return }
            guard data.count > 0 else { return }

            var blockBuffer: CMBlockBuffer?
            let blockStatus = CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault,
                memoryBlock: nil,
                blockLength: data.count,
                blockAllocator: kCFAllocatorDefault,
                customBlockSource: nil,
                offsetToData: 0,
                dataLength: data.count,
                flags: 0,
                blockBufferOut: &blockBuffer
            )
            guard blockStatus == kCMBlockBufferNoErr, let blockBuffer else { return }
            let copyStatus: OSStatus = data.withUnsafeBytes { ptr -> OSStatus in
                guard let base = ptr.baseAddress else { return -1 }
                return CMBlockBufferReplaceDataBytes(
                    with: base, blockBuffer: blockBuffer,
                    offsetIntoDestination: 0, dataLength: data.count
                )
            }
            guard copyStatus == kCMBlockBufferNoErr else { return }

            var timing = CMSampleTimingInfo(
                duration: .invalid,
                presentationTimeStamp: CMTime(value: ptsMicros, timescale: 1_000_000),
                decodeTimeStamp: .invalid
            )
            var sampleSize = data.count
            var sampleBuffer: CMSampleBuffer?
            let createStatus = withUnsafePointer(to: &timing) { timingPtr in
                withUnsafePointer(to: &sampleSize) { sizePtr in
                    CMSampleBufferCreateReady(
                        allocator: kCFAllocatorDefault,
                        dataBuffer: blockBuffer,
                        formatDescription: self.formatDescription,
                        sampleCount: 1,
                        sampleTimingEntryCount: 1,
                        sampleTimingArray: timingPtr,
                        sampleSizeEntryCount: 1,
                        sampleSizeArray: sizePtr,
                        sampleBufferOut: &sampleBuffer
                    )
                }
            }
            guard createStatus == noErr, let sampleBuffer else { return }

            let decodeStatus = VTDecompressionSessionDecodeFrame(
                session,
                sampleBuffer: sampleBuffer,
                flags: [],
                infoFlagsOut: nil
            ) { [weak self] status, _, imageBuffer, _, _ in
                guard let self else { return }
                if status != noErr {
                    let now = Date()
                    if now.timeIntervalSince(self.lastDecodeErrorLog) > 1.0 {
                        self.lastDecodeErrorLog = now
                        self.onError?("解码失败 (\(status))")
                    }
                    return
                }
                guard let imageBuffer else { return }
                self.frameCount += 1
                self.onDecodedFrame?(imageBuffer, ptsMicros)
            }
            if decodeStatus != noErr {
                let now = Date()
                if now.timeIntervalSince(self.lastDecodeErrorLog) > 1.0 {
                    self.lastDecodeErrorLog = now
                    self.onError?("送帧到解码器失败 (\(decodeStatus))")
                }
            }
        }
    }

    public var decodedFrameCount: UInt64 { queue.sync { frameCount } }

    public func invalidate() {
        queue.async { [weak self] in
            guard let self, let session = self.session else { return }
            self.session = nil
            VTDecompressionSessionWaitForAsynchronousFrames(session)
            VTDecompressionSessionInvalidate(session)
        }
    }

    /// Converts a decoded image buffer into a display-ready sample buffer.
    public func makeDisplaySampleBuffer(imageBuffer: CVImageBuffer, ptsMicros: Int64) -> CMSampleBuffer? {
        let width = CVPixelBufferGetWidth(imageBuffer)
        let height = CVPixelBufferGetHeight(imageBuffer)
        let pixelFormat = CVPixelBufferGetPixelFormatType(imageBuffer)
        let imageFormat: CMVideoFormatDescription
        formatCacheLock.lock()
        if let cached = cachedImageFormat,
           cachedImageWidth == width,
           cachedImageHeight == height,
           cachedImagePixelFormat == pixelFormat {
            imageFormat = cached
            formatCacheLock.unlock()
        } else {
            formatCacheLock.unlock()
            var created: CMVideoFormatDescription?
            let formatStatus = CMVideoFormatDescriptionCreateForImageBuffer(
                allocator: kCFAllocatorDefault,
                imageBuffer: imageBuffer,
                formatDescriptionOut: &created
            )
            guard formatStatus == noErr, let created else {
                print("[decoder] CMVideoFormatDescriptionCreateForImageBuffer failed: \(formatStatus)")
                return nil
            }
            formatCacheLock.lock()
            cachedImageFormat = created
            cachedImageWidth = width
            cachedImageHeight = height
            cachedImagePixelFormat = pixelFormat
            formatCacheLock.unlock()
            imageFormat = created
        }
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: ptsMicros, timescale: 1_000_000),
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let status = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: imageBuffer,
            formatDescription: imageFormat,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        )
        guard status == noErr, let sampleBuffer else {
            print("[decoder] CMSampleBufferCreateReadyWithImageBuffer failed: \(status)")
            onError?("显示帧封装失败 (\(status))")
            return nil
        }
        CMSetAttachment(
            sampleBuffer,
            key: kCMSampleAttachmentKey_DisplayImmediately,
            value: kCFBooleanTrue,
            attachmentMode: kCMAttachmentMode_ShouldPropagate
        )
        return sampleBuffer
    }
}
