import Foundation
import AVFoundation
import CoreMedia

/// Captures system audio PCM from ScreenCaptureKit, resamples to 48 kHz stereo
/// float32 (non-interleaved) and produces raw payloads for the wire.
public final class AudioCaptureEncoder {
    public var onPayload: ((Data, Int, UInt32) -> Void)?
    public var onError: ((String) -> Void)?

    private let queue = DispatchQueue(label: "hgd.audio.encoder")
    private let targetFormat: AVAudioFormat
    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?
    private var sequence: UInt32 = 0

    public init(sampleRate: Double = 48000, startingSequence: UInt32 = 0) {
        self.sequence = startingSequence
        targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 2,
            interleaved: false
        )!
    }

    public func consume(_ sampleBuffer: CMSampleBuffer) {
        queue.async { [weak self] in
            guard let self else { return }
            guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer) else { return }
            let format = AVAudioFormat(cmAudioFormatDescription: formatDescription)
            guard let sourceBuffer = Self.makePCMBuffer(from: sampleBuffer, format: format) else {
                return
            }
            if self.converter == nil || self.sourceFormat != format {
                self.sourceFormat = format
                self.converter = AVAudioConverter(from: format, to: self.targetFormat)
                // High-quality resampling is unnecessary for real-time playback.
                self.converter?.sampleRateConverterQuality = .min
            }
            guard let converter = self.converter else { return }

            let sourceFrames = Int(sourceBuffer.frameLength)
            let expected = AVAudioFrameCount(Double(sourceFrames) * self.targetFormat.sampleRate / format.sampleRate) + 64
            guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: self.targetFormat, frameCapacity: expected) else { return }

            var supplied = false
            var conversionError: NSError?
            let status = converter.convert(to: outputBuffer, error: &conversionError) { _, inputStatus in
                if supplied {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                supplied = true
                inputStatus.pointee = .haveData
                return sourceBuffer
            }
            guard status != .error else {
                if let conversionError {
                    self.onError?("音频重采样失败：\(conversionError.localizedDescription)")
                }
                return
            }
            let frames = Int(outputBuffer.frameLength)
            guard frames > 0, let channels = outputBuffer.floatChannelData else { return }
            var payload = Data(capacity: frames * 2 * MemoryLayout<Float>.size)
            for channel in 0..<2 {
                let bytes = UnsafeRawBufferPointer(start: channels[channel], count: frames * MemoryLayout<Float>.size)
                payload.append(contentsOf: bytes)
            }
            self.sequence &+= 1
            self.onPayload?(payload, frames, self.sequence)
        }
    }

    private static func makePCMBuffer(from sampleBuffer: CMSampleBuffer, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frames > 0 else { return nil }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)

        let channelCount = max(1, Int(format.channelCount))
        let abl = AudioBufferList.allocate(maximumBuffers: channelCount)
        defer { free(abl.unsafeMutablePointer) }
        var blockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: abl.unsafeMutablePointer,
            bufferListSize: AudioBufferList.sizeInBytes(maximumBuffers: channelCount),
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: UInt32(kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment),
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return nil }

        let source = UnsafeMutableAudioBufferListPointer(abl.unsafeMutablePointer)
        let destination = buffer.mutableAudioBufferList
        let destinationList = UnsafeMutableAudioBufferListPointer(destination)
        let count = min(source.count, destinationList.count)
        for i in 0..<count {
            let src = source[i]
            var dst = destinationList[i]
            guard let srcData = src.mData, let dstData = dst.mData else { continue }
            let bytes = min(Int(src.mDataByteSize), Int(dst.mDataByteSize))
            if bytes > 0 { memcpy(dstData, srcData, bytes) }
            dst.mDataByteSize = UInt32(bytes)
        }
        return buffer
    }
}

/// Plays back 48 kHz stereo float32 PCM received from the host.
/// Includes a small pre-buffer, volume control, playback statistics and
/// recovery from audio device configuration changes.
public final class AudioPlayer {
    public var isMuted = false {
        didSet { queue.async { self.applyVolume() } }
    }
    public var volume: Float = 0.8 {
        didSet { queue.async { self.applyVolume() } }
    }

    /// Frames actually rendered by the mixer, used for verification.
    var frameCounter: LockedCounter?

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 48000,
        channels: 2,
        interleaved: false
    )!
    private let queue = DispatchQueue(label: "hgd.audio.player")
    private var configured = false
    private var pending: [AVAudioPCMBuffer] = []
    private var hasStartedPlayback = false
    private let prebufferCount = 3
    private var configurationObserver: NSObjectProtocol?
    private let queueLock = NSLock()
    private var queuedFrames = 0
    private let maxQueuedFrames = 9_600 // 200 ms at 48 kHz

    public init() {}

    deinit {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
    }

    private func configureIfNeeded() {
        guard !configured else { return }
        configured = true
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 4096, format: nil) { [weak self] buffer, _ in
            self?.frameCounter?.add(UInt64(buffer.frameLength))
        }
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.queue.async { self.rebuildAfterConfigurationChange() }
        }
        engine.prepare()
        applyVolume()
    }

    private func applyVolume() {
        engine.mainMixerNode.outputVolume = isMuted ? 0 : max(0, min(1, volume))
    }

    private func rebuildAfterConfigurationChange() {
        guard configured else { return }
        engine.stop()
        node.stop()
        engine.disconnectNodeOutput(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        applyVolume()
        queueLock.lock()
        queuedFrames = 0
        queueLock.unlock()
        hasStartedPlayback = false
        pending.removeAll()
        do { try engine.start() } catch { return }
    }

    public func enqueue(payload: Data, frames: Int) {
        guard frames > 0 else { return }
        queue.async { [weak self] in
            guard let self else { return }
            self.configureIfNeeded()
            if !self.engine.isRunning {
                do { try self.engine.start() } catch { return }
            }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: self.format, frameCapacity: AVAudioFrameCount(frames)) else { return }
            buffer.frameLength = AVAudioFrameCount(frames)
            guard let channels = buffer.floatChannelData else { return }
            let planeBytes = frames * MemoryLayout<Float>.size
            guard payload.count >= planeBytes * 2 else { return }
            payload.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                memcpy(channels[0], base, planeBytes)
                memcpy(channels[1], base.advanced(by: planeBytes), planeBytes)
            }

            if !self.hasStartedPlayback {
                self.pending.append(buffer)
                guard self.pending.count >= self.prebufferCount else { return }
                self.hasStartedPlayback = true
                for pendingBuffer in self.pending {
                    self.schedule(pendingBuffer, frames: Int(pendingBuffer.frameLength))
                }
                self.pending.removeAll()
            } else {
                self.schedule(buffer, frames: frames)
            }
            if !self.node.isPlaying {
                self.node.play()
            }
        }
    }

    /// Bounds audio latency by dropping new buffers when the player queue is
    /// already more than 200 ms ahead.
    private func schedule(_ buffer: AVAudioPCMBuffer, frames: Int) {
        queueLock.lock()
        let queued = queuedFrames
        queueLock.unlock()
        if queued > maxQueuedFrames { return }
        queueLock.lock()
        queuedFrames += frames
        queueLock.unlock()
        node.scheduleBuffer(buffer) { [weak self] in
            guard let self else { return }
            self.queueLock.lock()
            self.queuedFrames = max(0, self.queuedFrames - frames)
            self.queueLock.unlock()
        }
    }

    public func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            if self.configured {
                self.engine.mainMixerNode.removeTap(onBus: 0)
            }
            self.node.stop()
            self.engine.stop()
            self.pending.removeAll()
            self.hasStartedPlayback = false
            self.queueLock.lock()
            self.queuedFrames = 0
            self.queueLock.unlock()
        }
    }
}
