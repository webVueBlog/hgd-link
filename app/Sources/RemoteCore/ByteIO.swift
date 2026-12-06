import Foundation

/// Lightweight binary reader/writer used by the wire protocol.
/// All multi-byte values are big-endian.
public struct ByteWriter {
    public private(set) var data = Data()

    public init(reserving capacity: Int = 256) {
        data.reserveCapacity(capacity)
    }

    public mutating func u8(_ v: UInt8) { data.append(v) }

    public mutating func u16(_ v: UInt16) {
        data.append(UInt8(truncatingIfNeeded: v >> 8))
        data.append(UInt8(truncatingIfNeeded: v))
    }

    public mutating func u32(_ v: UInt32) {
        data.append(UInt8(truncatingIfNeeded: v >> 24))
        data.append(UInt8(truncatingIfNeeded: v >> 16))
        data.append(UInt8(truncatingIfNeeded: v >> 8))
        data.append(UInt8(truncatingIfNeeded: v))
    }

    public mutating func u64(_ v: UInt64) {
        for shift in stride(from: 56, through: 0, by: -8) {
            data.append(UInt8(truncatingIfNeeded: v >> UInt64(shift)))
        }
    }

    public mutating func f64(_ v: Double) {
        u64(v.bitPattern)
    }

    public mutating func bool(_ v: Bool) {
        u8(v ? 1 : 0)
    }

    public mutating func string(_ s: String) {
        let bytes = Data(s.utf8)
        u32(UInt32(bytes.count))
        data.append(bytes)
    }

    public mutating func raw(_ d: Data) {
        data.append(d)
    }

    public mutating func blob(_ d: Data, maxLength: Int = 8 * 1024 * 1024) {
        let limited = d.count > maxLength ? d.prefix(maxLength) : d
        u32(UInt32(limited.count))
        data.append(limited)
    }
}

public struct ByteReader {
    private let data: Data
    private var offset: Int
    public private(set) var error: ProtocolError?

    public init(_ data: Data) {
        self.data = data
        self.offset = data.startIndex
    }

    public var remaining: Int { data.endIndex - offset }

    public mutating func u8() -> UInt8? {
        guard remaining >= 1 else { recordError("u8"); return nil }
        defer { offset += 1 }
        return data[offset]
    }

    public mutating func u16() -> UInt16? {
        guard remaining >= 2 else { recordError("u16"); return nil }
        defer { offset += 2 }
        return (UInt16(data[offset]) << 8) | UInt16(data[offset + 1])
    }

    public mutating func u32() -> UInt32? {
        guard remaining >= 4 else { recordError("u32"); return nil }
        defer { offset += 4 }
        var v: UInt32 = 0
        for i in 0..<4 { v = (v << 8) | UInt32(data[offset + i]) }
        return v
    }

    public mutating func u64() -> UInt64? {
        guard remaining >= 8 else { recordError("u64"); return nil }
        defer { offset += 8 }
        var v: UInt64 = 0
        for i in 0..<8 { v = (v << 8) | UInt64(data[offset + i]) }
        return v
    }

    public mutating func f64() -> Double? {
        guard let bits = u64() else { return nil }
        return Double(bitPattern: bits)
    }

    public mutating func bool() -> Bool? {
        guard let b = u8() else { return nil }
        return b != 0
    }

    public mutating func string(maxLength: Int = 1 * 1024 * 1024) -> String? {
        guard let len = u32() else { return nil }
        guard Int(len) <= maxLength, remaining >= Int(len) else { recordError("string"); return nil }
        defer { offset += Int(len) }
        return String(decoding: data[offset..<(offset + Int(len))], as: UTF8.self)
    }

    public mutating func blob(maxLength: Int = 8 * 1024 * 1024) -> Data? {
        guard let len = u32() else { return nil }
        guard Int(len) <= maxLength, remaining >= Int(len) else { recordError("blob"); return nil }
        defer { offset += Int(len) }
        return Data(data[offset..<(offset + Int(len))])
    }

    private mutating func recordError(_ what: String) {
        if error == nil { error = .malformed(what) }
    }
}

public enum ProtocolError: Error, LocalizedError {
    case malformed(String)
    case frameTooLarge(Int)
    case authFailed(String)
    case connectionClosed

    public var errorDescription: String? {
        switch self {
        case .malformed(let what): return "协议数据损坏 (\(what))"
        case .frameTooLarge(let size): return "数据帧过大 (\(size) 字节)"
        case .authFailed(let reason): return "认证失败：\(reason)"
        case .connectionClosed: return "连接已断开"
        }
    }
}
