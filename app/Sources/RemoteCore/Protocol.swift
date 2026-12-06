import Foundation
import CoreGraphics
import CryptoKit
import Security

// MARK: - Message types

public enum MessageType: UInt8 {
    case hello = 0x01
    case authChallenge = 0x02
    case authResponse = 0x03
    case authResult = 0x04
    case ping = 0x05
    case pong = 0x06

    case input = 0x10
    case selectDisplay = 0x11
    case requestIDR = 0x12

    case clipboard = 0x20
    case fileHello = 0x21
    case fileBegin = 0x22
    case fileChunk = 0x23
    case fileEnd = 0x24
    case fileCancel = 0x25
    case fileReady = 0x26

    case videoFormat = 0x30
    case videoReady = 0x31
    case audioConfig = 0x32
    case displayList = 0x40
    case activeDisplay = 0x41
    case log = 0x50
    case notice = 0x51
    case kicked = 0x52
}

public struct Message {
    public let type: MessageType
    public let payload: Data

    public init(type: MessageType, payload: Data = Data()) {
        self.type = type
        self.payload = payload
    }
}

/// Frames messages as: u32 big-endian payload length, u8 type, payload.
public final class MessageChannel {
    public static let maxFrameLength = 16 * 1024 * 1024

    public var onMessage: ((Message) -> Void)?
    public var onProtocolError: ((ProtocolError) -> Void)?

    private var buffer = Data()
    private var consumed = 0

    public init() {}

    public func append(_ data: Data) {
        buffer.append(data)
        parse()
    }

    private func parse() {
        while buffer.count - consumed >= 5 {
            let base = buffer.startIndex + consumed
            let length = (Int(buffer[base]) << 24) | (Int(buffer[base + 1]) << 16)
                | (Int(buffer[base + 2]) << 8) | Int(buffer[base + 3])
            guard length >= 0, length <= Self.maxFrameLength else {
                onProtocolError?(.frameTooLarge(length))
                consumed = 0
                buffer.removeAll()
                return
            }
            guard buffer.count - consumed - 5 >= length else { break }
            let typeRaw = buffer[base + 4]
            let payload = buffer.subdata(in: (base + 5)..<(base + 5 + length))
            consumed += 5 + length
            if let type = MessageType(rawValue: typeRaw) {
                onMessage?(Message(type: type, payload: payload))
            }
        }
        if consumed > 0 {
            if consumed >= buffer.count {
                buffer.removeAll(keepingCapacity: true)
            } else {
                buffer.removeFirst(consumed)
            }
            consumed = 0
        }
    }

    public static func frame(_ type: MessageType, _ payload: Data = Data()) -> Data {
        var data = Data(capacity: payload.count + 5)
        let length = UInt32(payload.count)
        data.append(UInt8(truncatingIfNeeded: length >> 24))
        data.append(UInt8(truncatingIfNeeded: length >> 16))
        data.append(UInt8(truncatingIfNeeded: length >> 8))
        data.append(UInt8(truncatingIfNeeded: length))
        data.append(type.rawValue)
        data.append(payload)
        return data
    }
}

// MARK: - Auth helpers

public enum Auth {
    /// v2 adds a host proof to `authResult`; v1 remains readable for older peers.
    public static let currentProtocolVersion: UInt16 = 2

    public static func hmac(password: String, salt: Data) -> Data {
        let key = SymmetricKey(data: Data(password.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: salt, using: key)
        return Data(mac)
    }

    /// Proves to the client that the host also knows the pairing code.
    /// Without this, any host that accepts a TCP connection can impersonate the
    /// real host and receive clipboard/file data from the client. The proof
    /// binds every token that follows in `authResult`.
    public static func hostProof(password: String, salt: Data, tokens: [UInt64]) -> Data {
        var message = salt
        for token in tokens {
            var bigEndianToken = token.bigEndian
            withUnsafeBytes(of: &bigEndianToken) { message.append(contentsOf: $0) }
        }
        message.append(Data("HGD-HOST-PROOF-v2".utf8))
        return hmac(password: password, salt: message)
    }

    public static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var difference: UInt8 = 0
        for i in 0..<a.count { difference |= a[i] ^ b[i] }
        return difference == 0
    }

    public static func randomBytes(_ count: Int) -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { ptr in
            SecRandomCopyBytes(kSecRandomDefault, count, ptr.baseAddress!)
        }
        if status != errSecSuccess {
            var generator = SystemRandomNumberGenerator()
            data = Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
        }
        return data
    }

    public static func randomToken() -> UInt64 {
        var value: UInt64 = 0
        let status = withUnsafeMutableBytes(of: &value) { ptr in
            SecRandomCopyBytes(kSecRandomDefault, 8, ptr.baseAddress!)
        }
        if status != errSecSuccess {
            var generator = SystemRandomNumberGenerator()
            value = UInt64.random(in: .min ... .max, using: &generator)
        }
        return value
    }

    /// 125-bit pairing code, grouped for transcription. The alphabet excludes
    /// ambiguous characters (I/L/O/0/1). A 6-digit legacy code is still
    /// accepted when loaded from an existing install, but new codes are not
    /// offline-crackable.
    public static func randomPassword() -> String {
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        let bytes = randomBytes(25)
        let characters = bytes.map { alphabet[Int($0) % alphabet.count] }
        return stride(from: 0, to: characters.count, by: 5).map {
            String(characters[$0..<min($0 + 5, characters.count)])
        }.joined(separator: "-")
    }
}

// MARK: - Clipboard

public enum ClipboardContent: Equatable, Sendable {
    case text(String)
    case png(Data)
}

public func clipboardSummary(_ content: ClipboardContent) -> String {
    switch content {
    case .text: return "文本"
    case .png(let data): return "图片（\(max(1, data.count / 1024)) KB）"
    }
}

public enum ClipboardPayload {
    public static let maxTextLength = 1_000_000
    public static let maxImageBytes = 12 * 1024 * 1024

    public static func encode(_ content: ClipboardContent) -> Data {
        var writer = ByteWriter()
        switch content {
        case .text(let text):
            writer.u8(0)
            writer.string(String(text.prefix(maxTextLength)))
        case .png(let data):
            writer.u8(1)
            writer.blob(data, maxLength: maxImageBytes)
        }
        return writer.data
    }

    public static func decode(_ data: Data) -> ClipboardContent? {
        var reader = ByteReader(data)
        guard let kind = reader.u8() else { return nil }
        switch kind {
        case 0:
            guard let text = reader.string(maxLength: maxTextLength) else { return nil }
            return .text(text)
        case 1:
            guard let png = reader.blob(maxLength: maxImageBytes) else { return nil }
            return .png(png)
        default:
            return nil
        }
    }
}

// MARK: - Video

public enum VideoCodec: UInt8 {
    case h264 = 1
    case hevc = 2
}

public struct VideoFormat: Equatable {
    public let codec: VideoCodec
    public let width: Int
    public let height: Int
    public let parameterSets: [Data]

    public init(codec: VideoCodec, width: Int, height: Int, parameterSets: [Data]) {
        self.codec = codec
        self.width = width
        self.height = height
        self.parameterSets = parameterSets
    }

    public var codecLabel: String {
        codec == .hevc ? "HEVC" : "H.264"
    }

    public func encodePayload() -> Data {
        var w = ByteWriter()
        w.u8(codec.rawValue)
        w.u32(UInt32(width))
        w.u32(UInt32(height))
        w.u8(UInt8(parameterSets.count))
        for set in parameterSets { w.blob(set, maxLength: 4096) }
        return w.data
    }

    public static func decodePayload(_ data: Data) -> VideoFormat? {
        var r = ByteReader(data)
        guard let codecRaw = r.u8(), let codec = VideoCodec(rawValue: codecRaw),
              let width = r.u32(), let height = r.u32(),
              let count = r.u8(), count > 0, count < 8 else { return nil }
        var sets: [Data] = []
        for _ in 0..<count {
            guard let set = r.blob(maxLength: 4096) else { return nil }
            sets.append(set)
        }
        return VideoFormat(codec: codec, width: Int(width), height: Int(height), parameterSets: sets)
    }
}

/// 30-byte header prepended to every video datagram.
public struct VideoPacketHeader {
    public static let magic: UInt32 = 0x4847_4456 // "HGDV"
    public static let size = 30

    public var keyframe: Bool
    public var frameID: UInt32
    public var ptsMicros: UInt64
    public var chunkIndex: UInt16
    public var chunkCount: UInt16
    public var token: UInt64

    public init(keyframe: Bool, frameID: UInt32, ptsMicros: UInt64, chunkIndex: UInt16, chunkCount: UInt16, token: UInt64) {
        self.keyframe = keyframe
        self.frameID = frameID
        self.ptsMicros = ptsMicros
        self.chunkIndex = chunkIndex
        self.chunkCount = chunkCount
        self.token = token
    }

    public func encode() -> Data {
        var w = ByteWriter(reserving: Self.size)
        w.u32(Self.magic)
        w.u8(1)
        w.u8(keyframe ? 1 : 0)
        w.u32(frameID)
        w.u64(ptsMicros)
        w.u16(chunkIndex)
        w.u16(chunkCount)
        w.u64(token)
        return w.data
    }

    public static func decode(_ data: Data) -> (VideoPacketHeader, Data)? {
        guard data.count >= size else { return nil }
        return data.withUnsafeBytes { raw -> (VideoPacketHeader, Data)? in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let magic = (UInt32(base[0]) << 24) | (UInt32(base[1]) << 16) | (UInt32(base[2]) << 8) | UInt32(base[3])
            guard magic == Self.magic, base[4] == 1 else { return nil }
            let flags = base[5]
            let frameID = (UInt32(base[6]) << 24) | (UInt32(base[7]) << 16) | (UInt32(base[8]) << 8) | UInt32(base[9])
            var pts: UInt64 = 0
            for i in 10..<18 { pts = (pts << 8) | UInt64(base[i]) }
            let chunkIndex = (UInt16(base[18]) << 8) | UInt16(base[19])
            let chunkCount = (UInt16(base[20]) << 8) | UInt16(base[21])
            var token: UInt64 = 0
            for i in 22..<30 { token = (token << 8) | UInt64(base[i]) }
            let header = VideoPacketHeader(
                keyframe: (flags & 1) != 0,
                frameID: frameID,
                ptsMicros: pts,
                chunkIndex: chunkIndex,
                chunkCount: chunkCount,
                token: token
            )
            return (header, data.dropFirst(size))
        }
    }

    /// Writes the 30-byte header directly into a destination buffer (must have capacity >= 30).
    public func write(into buffer: UnsafeMutablePointer<UInt8>) {
        buffer[0] = UInt8(truncatingIfNeeded: Self.magic >> 24)
        buffer[1] = UInt8(truncatingIfNeeded: Self.magic >> 16)
        buffer[2] = UInt8(truncatingIfNeeded: Self.magic >> 8)
        buffer[3] = UInt8(truncatingIfNeeded: Self.magic)
        buffer[4] = 1
        buffer[5] = keyframe ? 1 : 0
        buffer[6] = UInt8(truncatingIfNeeded: frameID >> 24)
        buffer[7] = UInt8(truncatingIfNeeded: frameID >> 16)
        buffer[8] = UInt8(truncatingIfNeeded: frameID >> 8)
        buffer[9] = UInt8(truncatingIfNeeded: frameID)
        buffer[10] = UInt8(truncatingIfNeeded: ptsMicros >> 56)
        buffer[11] = UInt8(truncatingIfNeeded: ptsMicros >> 48)
        buffer[12] = UInt8(truncatingIfNeeded: ptsMicros >> 40)
        buffer[13] = UInt8(truncatingIfNeeded: ptsMicros >> 32)
        buffer[14] = UInt8(truncatingIfNeeded: ptsMicros >> 24)
        buffer[15] = UInt8(truncatingIfNeeded: ptsMicros >> 16)
        buffer[16] = UInt8(truncatingIfNeeded: ptsMicros >> 8)
        buffer[17] = UInt8(truncatingIfNeeded: ptsMicros)
        buffer[18] = UInt8(truncatingIfNeeded: chunkIndex >> 8)
        buffer[19] = UInt8(truncatingIfNeeded: chunkIndex)
        buffer[20] = UInt8(truncatingIfNeeded: chunkCount >> 8)
        buffer[21] = UInt8(truncatingIfNeeded: chunkCount)
        buffer[22] = UInt8(truncatingIfNeeded: token >> 56)
        buffer[23] = UInt8(truncatingIfNeeded: token >> 48)
        buffer[24] = UInt8(truncatingIfNeeded: token >> 40)
        buffer[25] = UInt8(truncatingIfNeeded: token >> 32)
        buffer[26] = UInt8(truncatingIfNeeded: token >> 24)
        buffer[27] = UInt8(truncatingIfNeeded: token >> 16)
        buffer[28] = UInt8(truncatingIfNeeded: token >> 8)
        buffer[29] = UInt8(truncatingIfNeeded: token)
    }
}

/// 26-byte header prepended to every PCM audio datagram.
public struct AudioPacketHeader {
    public static let magic: UInt32 = 0x4847_4441 // "HGDA"
    public static let size = 26

    public var seq: UInt32
    public var frames: UInt32
    public var chunkIndex: UInt16
    public var chunkCount: UInt16
    public var token: UInt64

    public init(seq: UInt32, frames: UInt32, chunkIndex: UInt16, chunkCount: UInt16, token: UInt64) {
        self.seq = seq
        self.frames = frames
        self.chunkIndex = chunkIndex
        self.chunkCount = chunkCount
        self.token = token
    }

    public func encode() -> Data {
        var w = ByteWriter(reserving: Self.size)
        w.u32(Self.magic)
        w.u8(1)
        w.u8(0)
        w.u32(seq)
        w.u32(frames)
        w.u16(chunkIndex)
        w.u16(chunkCount)
        w.u64(token)
        return w.data
    }

    public static func decode(_ data: Data) -> (AudioPacketHeader, Data)? {
        guard data.count >= size else { return nil }
        return data.withUnsafeBytes { raw -> (AudioPacketHeader, Data)? in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let magic = (UInt32(base[0]) << 24) | (UInt32(base[1]) << 16) | (UInt32(base[2]) << 8) | UInt32(base[3])
            guard magic == Self.magic, base[4] == 1 else { return nil }
            let seq = (UInt32(base[6]) << 24) | (UInt32(base[7]) << 16) | (UInt32(base[8]) << 8) | UInt32(base[9])
            let frames = (UInt32(base[10]) << 24) | (UInt32(base[11]) << 16) | (UInt32(base[12]) << 8) | UInt32(base[13])
            let chunkIndex = (UInt16(base[14]) << 8) | UInt16(base[15])
            let chunkCount = (UInt16(base[16]) << 8) | UInt16(base[17])
            var token: UInt64 = 0
            for i in 18..<26 { token = (token << 8) | UInt64(base[i]) }
            let header = AudioPacketHeader(seq: seq, frames: frames, chunkIndex: chunkIndex, chunkCount: chunkCount, token: token)
            return (header, data.dropFirst(size))
        }
    }

    /// Writes the 26-byte header directly into a destination buffer (must have capacity >= 26).
    public func write(into buffer: UnsafeMutablePointer<UInt8>) {
        buffer[0] = UInt8(truncatingIfNeeded: Self.magic >> 24)
        buffer[1] = UInt8(truncatingIfNeeded: Self.magic >> 16)
        buffer[2] = UInt8(truncatingIfNeeded: Self.magic >> 8)
        buffer[3] = UInt8(truncatingIfNeeded: Self.magic)
        buffer[4] = 1
        buffer[5] = 0
        buffer[6] = UInt8(truncatingIfNeeded: seq >> 24)
        buffer[7] = UInt8(truncatingIfNeeded: seq >> 16)
        buffer[8] = UInt8(truncatingIfNeeded: seq >> 8)
        buffer[9] = UInt8(truncatingIfNeeded: seq)
        buffer[10] = UInt8(truncatingIfNeeded: frames >> 24)
        buffer[11] = UInt8(truncatingIfNeeded: frames >> 16)
        buffer[12] = UInt8(truncatingIfNeeded: frames >> 8)
        buffer[13] = UInt8(truncatingIfNeeded: frames)
        buffer[14] = UInt8(truncatingIfNeeded: chunkIndex >> 8)
        buffer[15] = UInt8(truncatingIfNeeded: chunkIndex)
        buffer[16] = UInt8(truncatingIfNeeded: chunkCount >> 8)
        buffer[17] = UInt8(truncatingIfNeeded: chunkCount)
        buffer[18] = UInt8(truncatingIfNeeded: token >> 56)
        buffer[19] = UInt8(truncatingIfNeeded: token >> 48)
        buffer[20] = UInt8(truncatingIfNeeded: token >> 40)
        buffer[21] = UInt8(truncatingIfNeeded: token >> 32)
        buffer[22] = UInt8(truncatingIfNeeded: token >> 24)
        buffer[23] = UInt8(truncatingIfNeeded: token >> 16)
        buffer[24] = UInt8(truncatingIfNeeded: token >> 8)
        buffer[25] = UInt8(truncatingIfNeeded: token)
    }
}

// MARK: - Input

public enum RemoteInputEvent {
    /// Absolute normalized position inside the shared display (0...1).
    case mouseMove(x: Double, y: Double)
    case mouseMoveRelative(dx: Double, dy: Double)
    case mouseButton(button: UInt8, down: Bool, clickCount: UInt8)
    case scroll(dx: Double, dy: Double)
    case key(keyCode: UInt16, down: Bool, flags: UInt8)
    case flags(UInt8)

    public func encode() -> Data {
        var w = ByteWriter(reserving: 24)
        switch self {
        case .mouseMove(let x, let y):
            w.u8(0); w.f64(x); w.f64(y)
        case .mouseMoveRelative(let dx, let dy):
            w.u8(1); w.f64(dx); w.f64(dy)
        case .mouseButton(let button, let down, let clickCount):
            w.u8(2); w.u8(button); w.bool(down); w.u8(clickCount)
        case .scroll(let dx, let dy):
            w.u8(3); w.f64(dx); w.f64(dy)
        case .key(let keyCode, let down, let flags):
            w.u8(4); w.u16(keyCode); w.bool(down); w.u8(flags)
        case .flags(let flags):
            w.u8(5); w.u8(flags)
        }
        return w.data
    }

    public static func decode(_ data: Data) -> RemoteInputEvent? {
        var r = ByteReader(data)
        guard let kind = r.u8() else { return nil }
        switch kind {
        case 0:
            guard let x = r.f64(), let y = r.f64() else { return nil }
            return .mouseMove(x: x, y: y)
        case 1:
            guard let dx = r.f64(), let dy = r.f64() else { return nil }
            return .mouseMoveRelative(dx: dx, dy: dy)
        case 2:
            guard let button = r.u8(), let down = r.bool(), let clickCount = r.u8() else { return nil }
            return .mouseButton(button: button, down: down, clickCount: clickCount)
        case 3:
            guard let dx = r.f64(), let dy = r.f64() else { return nil }
            return .scroll(dx: dx, dy: dy)
        case 4:
            guard let keyCode = r.u16(), let down = r.bool(), let flags = r.u8() else { return nil }
            return .key(keyCode: keyCode, down: down, flags: flags)
        case 5:
            guard let flags = r.u8() else { return nil }
            return .flags(flags)
        default:
            return nil
        }
    }
}

// MARK: - Display + quality

public struct DisplayInfo: Identifiable, Equatable, Sendable {
    public let id: CGDirectDisplayID
    public let name: String
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let pointWidth: Double
    public let pointHeight: Double
    public let isMain: Bool

    public init(id: CGDirectDisplayID, name: String, pixelWidth: Int, pixelHeight: Int,
                pointWidth: Double, pointHeight: Double, isMain: Bool) {
        self.id = id
        self.name = name
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.pointWidth = pointWidth
        self.pointHeight = pointHeight
        self.isMain = isMain
    }

    public var resolutionLabel: String { "\(pixelWidth) × \(pixelHeight)" }

    public static func encodeList(_ displays: [DisplayInfo]) -> Data {
        var w = ByteWriter(reserving: 64 * displays.count)
        w.u8(UInt8(clamping: displays.count))
        for d in displays {
            w.u32(d.id)
            w.string(d.name)
            w.u32(UInt32(d.pixelWidth))
            w.u32(UInt32(d.pixelHeight))
            w.f64(d.pointWidth)
            w.f64(d.pointHeight)
            w.bool(d.isMain)
        }
        return w.data
    }

    public static func decodeList(_ data: Data) -> [DisplayInfo] {
        var r = ByteReader(data)
        guard let count = r.u8() else { return [] }
        var result: [DisplayInfo] = []
        for _ in 0..<count {
            guard let id = r.u32(), let name = r.string(),
                  let pw = r.u32(), let ph = r.u32(),
                  let ptw = r.f64(), let pth = r.f64(),
                  let main = r.bool() else { break }
            result.append(DisplayInfo(
                id: id, name: name,
                pixelWidth: Int(pw), pixelHeight: Int(ph),
                pointWidth: ptw, pointHeight: pth, isMain: main
            ))
        }
        return result
    }
}

public enum CodecPreference: Int, CaseIterable, Sendable {
    case automatic = 0
    case hevc = 1
    case h264 = 2

    public var title: String {
        switch self {
        case .automatic: return "自动"
        case .hevc: return "HEVC"
        case .h264: return "H.264"
        }
    }
}

public enum QualityPreset: Int, CaseIterable, Sendable {
    case smooth = 0
    case balanced = 1
    case high = 2
    case ultra = 3

    public var title: String {
        switch self {
        case .smooth: return "流畅"
        case .balanced: return "均衡"
        case .high: return "高清"
        case .ultra: return "极致"
        }
    }

    public var maxDimension: Int {
        switch self {
        case .smooth: return 1280
        case .balanced: return 1920
        case .high: return 2560
        case .ultra: return 3840
        }
    }

    public var detail: String {
        switch self {
        case .smooth: return "1280 上限 · 适合弱网"
        case .balanced: return "1080p · 日常办公"
        case .high: return "1440p · 高清"
        case .ultra: return "4K · 极致清晰"
        }
    }

    public func bitrate(fps: Int) -> Int {
        let base: Int
        switch self {
        case .smooth: base = 8
        case .balanced: base = 16
        case .high: base = 30
        case .ultra: base = 60
        }
        let scale = max(0.5, min(2.0, Double(fps) / 60.0))
        return Int(Double(base) * scale) * 1_000_000
    }

    /// Aspect-preserving capture size in pixels.
    public func captureSize(pixelWidth: Int, pixelHeight: Int) -> (Int, Int) {
        guard pixelWidth > 0, pixelHeight > 0 else { return (1280, 720) }
        let maxDim = CGFloat(maxDimension)
        let width = CGFloat(pixelWidth)
        let height = CGFloat(pixelHeight)
        let scale = min(1.0, maxDim / max(width, height))
        var w = Int((width * scale).rounded(.down))
        var h = Int((height * scale).rounded(.down))
        // H.264/HEVC encoders want even dimensions.
        w -= w % 2
        h -= h % 2
        return (max(w, 2), max(h, 2))
    }
}

// MARK: - Stats + transfers

public struct HostStats: Sendable {
    public init() {}
    public var captureFPS: Double = 0
    public var sentMbps: Double = 0
    public var droppedFrames: Int = 0
    public var clientName: String?
    public var width: Int = 0
    public var height: Int = 0
    public var codec: String = ""
    public var displayName: String = ""
}

public struct ClientStats: Sendable {
    public init() {}
    public var decodeFPS: Double = 0
    public var receivedMbps: Double = 0
    public var rttMs: Double = 0
    public var droppedFrames: Int = 0
    public var width: Int = 0
    public var height: Int = 0
    public var codec: String = ""
    public var audioPacketsPerSecond: Double = 0
    public var audioPlayedFramesPerSecond: Double = 0
}

public struct TransferProgress: Sendable, Identifiable {
    public enum Direction: Sendable, Equatable {
        case sending, receiving
    }
    public let id: UInt32
    public var fileName: String
    public var fraction: Double
    public var bytesPerSecond: Double
    public var direction: Direction
    public var finished: Bool
    public var failed: Bool
}
