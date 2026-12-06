import Foundation
import Darwin
import CoreMedia
import CoreVideo
import RemoteCore

/// Dev-only synthetic encoder benchmark. Verifies that the hardware encoder
/// can sustain the requested resolution/frame rate independently of the actual
/// display refresh rate. Run with `--encoder-bench`.
enum EncoderBenchmark {
    static func runAll() {
        run(width: 1920, height: 1080, fps: 120)
        run(width: 2560, height: 1440, fps: 120)
        run(width: 2704, height: 1756, fps: 120)
        run(width: 2704, height: 1756, fps: 60)
    }

    private static func run(width: Int, height: Int, fps: Int) {
        print("BENCH === \(width)x\(height) @ \(fps) ===")
        guard let encoder = VideoEncoder(
            width: width, height: height, fps: fps,
            bitrate: fps >= 120 ? 120_000_000 : 60_000_000,
            preferredCodec: .hevc
        ) else {
            print("BENCH encoder creation FAILED")
            return
        }

        let lock = NSLock()
        var outputs: [EncodedVideoFrame] = []
        var capturedFormat: VideoFormat?
        var firstOutputAt: Date?
        var lastOutputAt: Date?
        encoder.onParameterSets = { format in
            lock.lock()
            if capturedFormat == nil { capturedFormat = format }
            lock.unlock()
            print("BENCH format: \(format.codecLabel) \(format.width)x\(format.height)")
        }
        encoder.onEncodedFrame = { frame in
            lock.lock()
            let now = Date()
            if firstOutputAt == nil { firstOutputAt = now }
            lastOutputAt = now
            outputs.append(frame)
            lock.unlock()
        }
        var dropped = 0
        encoder.onDroppedFrame = {
            lock.lock()
            dropped += 1
            lock.unlock()
        }
        encoder.onError = { message in print("BENCH encoder: \(message)") }

        let bufferCount = 6
        var buffers: [CVPixelBuffer] = []
        for _ in 0..<bufferCount {
            var pixelBuffer: CVPixelBuffer?
            let attributes: [CFString: Any] = [
                kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA
            ]
            CVPixelBufferCreate(
                kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                attributes as CFDictionary, &pixelBuffer
            )
            guard let pixelBuffer else { continue }
            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
                let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
                let pattern = UInt8(buffers.count * 40 + 20)
                for row in 0..<height {
                    memset(base.advanced(by: row * bytesPerRow), Int32(pattern &+ UInt8(row % 64)), bytesPerRow)
                }
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            buffers.append(pixelBuffer)
        }
        guard buffers.count == bufferCount else {
            print("BENCH pixel buffer creation FAILED")
            return
        }

        let seconds = 1.5
        let total = Int(Double(fps) * seconds)
        let start = Date()
        for index in 0..<total {
            let buffer = buffers[index % bufferCount]
            encoder.encode(
                pixelBuffer: buffer,
                pts: CMTime(value: Int64(index), timescale: CMTimeScale(fps))
            )
            let target = Double(index + 1) / Double(fps)
            let elapsed = Date().timeIntervalSince(start)
            if elapsed < target {
                usleep(useconds_t((target - elapsed) * 1_000_000))
            }
        }

        Thread.sleep(forTimeInterval: 2.0)
        let sendDuration = Date().timeIntervalSince(start)
        lock.lock()
        let encoded = outputs
        let format = capturedFormat
        let droppedFrames = dropped
        let encodeFirst = firstOutputAt
        let encodeLast = lastOutputAt
        lock.unlock()
        encoder.invalidate()

        let bytes = encoded.reduce(0) { $0 + $1.data.count }
        var encodeFPS = 0.0
        if let encodeFirst, let encodeLast, encoded.count > 1 {
            let span = encodeLast.timeIntervalSince(encodeFirst)
            if span > 0 { encodeFPS = Double(encoded.count - 1) / span }
        }
        print(String(
            format: "BENCH encode: %d/%d frames, dropped %d, send %.2fs -> %.1f fps, %.1f Mbps avg",
            encoded.count, total, droppedFrames, sendDuration,
            encodeFPS,
            Double(bytes) * 8 / sendDuration / 1_000_000
        ))

        guard let format, let decoder = try? VideoDecoder(format: format) else {
            print("BENCH decoder creation FAILED")
            return
        }
        let decodeLock = NSLock()
        var decodedCount = 0
        var firstDecodeAt: Date?
        var lastDecodeAt: Date?
        decoder.onDecodedFrame = { imageBuffer, pts in
            _ = decoder.makeDisplaySampleBuffer(imageBuffer: imageBuffer, ptsMicros: pts)
            let now = Date()
            decodeLock.lock()
            if firstDecodeAt == nil { firstDecodeAt = now }
            lastDecodeAt = now
            decodedCount += 1
            decodeLock.unlock()
        }
        let decodeStart = Date()
        for frame in encoded {
            decoder.decode(data: frame.data, ptsMicros: frame.ptsMicros, keyframe: frame.keyframe)
        }
        waitForStableOutput { decodeLock.lock(); defer { decodeLock.unlock() }; return decodedCount }
        let decodeDuration = Date().timeIntervalSince(decodeStart)
        decodeLock.lock()
        let decoded = decodedCount
        let decodeFirst = firstDecodeAt
        let decodeLast = lastDecodeAt
        decodeLock.unlock()
        decoder.invalidate()
        var decodeFPS = 0.0
        if let decodeFirst, let decodeLast, decoded > 1 {
            let span = decodeLast.timeIntervalSince(decodeFirst)
            if span > 0 { decodeFPS = Double(decoded - 1) / span }
        }
        print(String(format: "BENCH decode: %d/%d frames in %.2fs -> %.1f fps",
                     decoded, encoded.count, decodeDuration, decodeFPS))
        print("")
    }

    private static func waitForStableOutput(_ counter: () -> Int, timeout: TimeInterval = 6) {
        let start = Date()
        var last = -1
        var stableTicks = 0
        while Date().timeIntervalSince(start) < timeout {
            Thread.sleep(forTimeInterval: 0.1)
            let current = counter()
            if current == last {
                stableTicks += 1
                if stableTicks >= 8 { return }
            } else {
                stableTicks = 0
                last = current
            }
        }
    }
}
