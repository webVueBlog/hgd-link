import Foundation
import Darwin

public enum FileTransferError: Error, LocalizedError {
    case cannotRead(String)
    case cannotCreate(String)
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .cannotRead(let m): return "无法读取文件：\(m)"
        case .cannotCreate(let m): return "无法创建文件：\(m)"
        case .writeFailed(let m): return "写入文件失败：\(m)"
        }
    }
}

public enum TransferPayload {
    public static func begin(id: UInt32, name: String, size: UInt64) -> Data {
        var w = ByteWriter(reserving: 64)
        w.u32(id)
        w.string(name)
        w.u64(size)
        return w.data
    }

    public static func decodeBegin(_ data: Data) -> (UInt32, String, UInt64)? {
        var r = ByteReader(data)
        guard let id = r.u32(), let name = r.string(maxLength: 1024), let size = r.u64() else { return nil }
        return (id, name, size)
    }

    public static func chunk(id: UInt32, data: Data) -> Data {
        var w = ByteWriter(reserving: data.count + 4)
        w.u32(id)
        w.raw(data)
        return w.data
    }

    public static func decodeChunk(_ data: Data) -> (UInt32, Data)? {
        guard data.count >= 4 else { return nil }
        let id = (UInt32(data[0]) << 24) | (UInt32(data[1]) << 16) | (UInt32(data[2]) << 8) | UInt32(data[3])
        return (id, data.subdata(in: 4..<data.count))
    }

    public static func end(id: UInt32) -> Data {
        var w = ByteWriter(reserving: 4)
        w.u32(id)
        return w.data
    }

    public static func id(_ data: Data) -> UInt32? {
        guard data.count >= 4 else { return nil }
        return (UInt32(data[0]) << 24) | (UInt32(data[1]) << 16) | (UInt32(data[2]) << 8) | UInt32(data[3])
    }
}

public func defaultTransferDirectory() -> URL {
    let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
    let dir = downloads.appendingPathComponent("HGD远程接收", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
    return dir
}

/// Writes incoming files into `~/Downloads/HGD远程接收/`.
public final class FileReceiver {
    public static let maxFileBytes: UInt64 = 8 * 1024 * 1024 * 1024
    public static let maxConcurrentFiles = 8

    public var onProgress: ((TransferProgress) -> Void)?
    public var onCompleted: ((String, URL) -> Void)?
    public var onFailed: ((String) -> Void)?

    private struct Incoming {
        let handle: FileHandle
        let url: URL
        let name: String
        let total: UInt64
        var received: UInt64
        let started: Date
        var lastEmit: Date
        var lastBytes: UInt64
    }

    private var incoming: [UInt32: Incoming] = [:]
    private let queue = DispatchQueue(label: "hgd.file.receiver")
    private let destination: URL

    public init(destination: URL = defaultTransferDirectory()) {
        self.destination = destination
    }

    public func begin(id: UInt32, name: String, size: UInt64) {
        queue.async { [weak self] in
            guard let self else { return }
            guard size <= Self.maxFileBytes else {
                self.onFailed?("文件超过 8 GB 上限：\(Self.sanitize(name))")
                return
            }
            guard self.incoming.count < Self.maxConcurrentFiles else {
                self.onFailed?("同时接收的文件过多，请稍后重试")
                return
            }
            if self.incoming[id] != nil { self.removeFile(id) }
            let safeName = Self.sanitize(name)
            var handle: FileHandle?
            var url: URL?
            for _ in 0..<64 {
                let candidate = Self.uniqueURL(in: self.destination, name: safeName)
                if let opened = Self.createExclusive(at: candidate) {
                    handle = opened
                    url = candidate
                    break
                }
            }
            guard let handle, let url else {
                self.onFailed?("无法创建文件：\(safeName)")
                self.onProgress?(TransferProgress(
                    id: id, fileName: safeName, fraction: 0, bytesPerSecond: 0,
                    direction: .receiving, finished: false, failed: true
                ))
                return
            }
            self.incoming[id] = Incoming(
                handle: handle, url: url, name: safeName, total: size,
                received: 0, started: Date(), lastEmit: .distantPast, lastBytes: 0
            )
            self.emitProgress(id: id, force: true)
        }
    }

    public func chunk(id: UInt32, data: Data) {
        queue.async { [weak self] in
            guard let self, var file = self.incoming[id] else { return }
            guard file.received + UInt64(data.count) <= file.total else {
                self.failIncoming(id: id, reason: "文件超出声明大小，已中止")
                return
            }
            do {
                try file.handle.write(contentsOf: data)
            } catch {
                self.failIncoming(id: id, reason: "写入文件失败：\(error.localizedDescription)")
                return
            }
            file.received += UInt64(data.count)
            self.incoming[id] = file
            self.emitProgress(id: id, force: false)
        }
    }

    public func end(id: UInt32) {
        queue.async { [weak self] in
            guard let self, let file = self.incoming[id] else { return }
            guard file.received == file.total else {
                self.failIncoming(id: id, reason: "文件不完整（\(file.received)/\(file.total) 字节），已删除")
                return
            }
            try? file.handle.close()
            self.incoming.removeValue(forKey: id)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.url.path)
            Self.quarantine(file.url)
            self.emitProgress(id: id, file: file, force: true, finished: true)
            self.onCompleted?(file.name, file.url)
        }
    }

    public func cancel(id: UInt32) {
        queue.async { [weak self] in
            guard let self, let file = self.incoming[id] else { return }
            try? file.handle.close()
            try? FileManager.default.removeItem(at: file.url)
            self.incoming.removeValue(forKey: id)
            self.onProgress?(TransferProgress(
                id: id, fileName: file.name, fraction: 0, bytesPerSecond: 0,
                direction: .receiving, finished: false, failed: true
            ))
        }
    }

    public func cancelAll() {
        queue.async { [weak self] in
            guard let self else { return }
            for (id, file) in self.incoming {
                try? file.handle.close()
                try? FileManager.default.removeItem(at: file.url)
                self.incoming.removeValue(forKey: id)
            }
        }
    }

    private func removeFile(_ id: UInt32) {
        if let file = incoming.removeValue(forKey: id) {
            try? file.handle.close()
            try? FileManager.default.removeItem(at: file.url)
        }
    }

    private func failIncoming(id: UInt32, reason: String) {
        guard let file = incoming.removeValue(forKey: id) else { return }
        try? file.handle.close()
        try? FileManager.default.removeItem(at: file.url)
        onFailed?(reason)
        onProgress?(TransferProgress(
            id: id, fileName: file.name, fraction: 0, bytesPerSecond: 0,
            direction: .receiving, finished: false, failed: true
        ))
    }

    private func emitProgress(id: UInt32, file: Incoming? = nil, force: Bool, finished: Bool = false) {
        guard var info = file ?? incoming[id] else { return }
        let now = Date()
        guard force || now.timeIntervalSince(info.lastEmit) > 0.1 else { return }
        let elapsed = max(0.001, now.timeIntervalSince(info.lastEmit))
        let delta = Double(info.received - info.lastBytes)
        let rate = info.lastEmit == .distantPast ? 0 : delta / elapsed
        info.lastEmit = now
        info.lastBytes = info.received
        if self.incoming[id] != nil { self.incoming[id] = info }
        let fraction = finished ? 1.0 : (info.total > 0 ? Double(info.received) / Double(info.total) : 0)
        onProgress?(TransferProgress(
            id: id, fileName: info.name, fraction: min(1, fraction),
            bytesPerSecond: rate, direction: .receiving, finished: finished, failed: false
        ))
    }

    private static func sanitize(_ name: String) -> String {
        var base = (name as NSString).lastPathComponent
        base = base.replacingOccurrences(of: "/", with: "_")
        base = base.replacingOccurrences(of: ":", with: "_")
        var forbidden = CharacterSet.controlCharacters
        forbidden.insert(charactersIn: "\u{200E}\u{200F}\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}")
        var cleaned = ""
        for scalar in base.unicodeScalars where !forbidden.contains(scalar) {
            cleaned.unicodeScalars.append(scalar)
        }
        base = cleaned
        if base.isEmpty || base == "." || base == ".." { base = "未命名文件" }
        // File-name limits are in UTF-8 bytes, not Characters. A 240-char CJK
        // name would exceed 255 bytes and fail to create.
        var result = ""
        var bytes = 0
        for character in base {
            let piece = String(character)
            let count = piece.utf8.count
            guard bytes + count <= 240 else { break }
            result.append(character)
            bytes += count
        }
        return result.isEmpty ? "未命名文件" : result
    }

    private static func createExclusive(at url: URL) -> FileHandle? {
        let descriptor = url.path.withCString {
            open($0, O_CREAT | O_EXCL | O_WRONLY, mode_t(S_IRUSR | S_IWUSR))
        }
        guard descriptor >= 0 else { return nil }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    /// Marks received files as quarantined so Gatekeeper warns before opening a
    /// file that arrived over the network.
    private static func quarantine(_ url: URL) {
        let value = "0081;00000000;HGD Link;"
        _ = value.withCString { valuePointer in
            url.path.withCString { pathPointer in
                setxattr(pathPointer, "com.apple.quarantine", valuePointer, strlen(valuePointer), 0, 0)
            }
        }
    }

    private static func uniqueURL(in directory: URL, name: String) -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = directory.appendingPathComponent(name)
        var index = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            let suffix = index == 1 ? " (1)" : " (\(index))"
            let fileName = ext.isEmpty ? base + suffix : base + suffix + "." + ext
            candidate = directory.appendingPathComponent(fileName)
            index += 1
            if index > 999 { break }
        }
        return candidate
    }
}

/// Streams a local file over an authenticated file channel with backpressure.
public final class FileSender {
    public var onProgress: ((TransferProgress) -> Void)?
    public var onFinished: ((String) -> Void)?
    public var onFailed: ((String) -> Void)?

    private let queue = DispatchQueue(label: "hgd.file.sender")
    private let chunkSize = 128 * 1024
    private let cancelLock = NSLock()
    private var cancelledIDs = Set<UInt32>()

    public init() {}

    public func cancel(id: UInt32) {
        cancelLock.lock()
        if cancelledIDs.count < 1_024 {
            cancelledIDs.insert(id)
        }
        cancelLock.unlock()
    }

    private func isCancelled(_ id: UInt32) -> Bool {
        cancelLock.lock()
        defer { cancelLock.unlock() }
        return cancelledIDs.contains(id)
    }

    private func clearCancelled(_ id: UInt32) {
        cancelLock.lock()
        cancelledIDs.remove(id)
        cancelLock.unlock()
    }

    public func send(url: URL, id: UInt32, over channel: TCPConnection,
                     maxPendingBytes: Int = 2 * 1024 * 1024,
                     maxBytesPerSecond: Double = 40 * 1024 * 1024) {
        queue.async { [weak self] in
            guard let self else { return }
            let name = url.lastPathComponent
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let sizeNumber = attributes[.size] as? NSNumber else {
                self.onFailed?("无法读取文件：\(name)")
                self.onProgress?(TransferProgress(
                    id: id, fileName: name, fraction: 0, bytesPerSecond: 0,
                    direction: .sending, finished: false, failed: true
                ))
                return
            }
            let total = sizeNumber.uint64Value
            guard total <= FileReceiver.maxFileBytes else {
                self.onFailed?("文件超过 8 GB 上限：\(name)")
                return
            }
            guard let handle = try? FileHandle(forReadingFrom: url) else {
                self.onFailed?("无法读取文件：\(name)")
                self.onProgress?(TransferProgress(
                    id: id, fileName: name, fraction: 0, bytesPerSecond: 0,
                    direction: .sending, finished: false, failed: true
                ))
                return
            }
            defer { try? handle.close() }

            channel.send(MessageChannel.frame(.fileBegin, TransferPayload.begin(id: id, name: name, size: total)))
            var sent: UInt64 = 0
            let started = Date()
            var lastEmit = Date.distantPast
            var lastBytes: UInt64 = 0

            while sent < total {
                if self.isCancelled(id) {
                    self.clearCancelled(id)
                    channel.send(MessageChannel.frame(.fileCancel, TransferPayload.end(id: id)))
                    self.onProgress?(TransferProgress(
                        id: id, fileName: name,
                        fraction: total > 0 ? Double(sent) / Double(total) : 0,
                        bytesPerSecond: 0, direction: .sending, finished: false, failed: true
                    ))
                    return
                }
                if channel.isClosed {
                    self.onFailed?("连接已断开，文件传输中断")
                    self.onProgress?(TransferProgress(
                        id: id, fileName: name,
                        fraction: total > 0 ? Double(sent) / Double(total) : 0,
                        bytesPerSecond: 0, direction: .sending, finished: false, failed: true
                    ))
                    return
                }
                if channel.pendingBytes() > maxPendingBytes {
                    usleep(3_000)
                    continue
                }
                let data: Data
                do {
                    data = try handle.read(upToCount: self.chunkSize) ?? Data()
                } catch {
                    self.onFailed?("读取文件失败：\(error.localizedDescription)")
                    self.onProgress?(TransferProgress(
                        id: id, fileName: name,
                        fraction: total > 0 ? Double(sent) / Double(total) : 0,
                        bytesPerSecond: 0, direction: .sending, finished: false, failed: true
                    ))
                    return
                }
                if data.isEmpty {
                    if sent < total {
                        self.onFailed?("源文件在发送过程中变短，传输已中止")
                        self.onProgress?(TransferProgress(
                            id: id, fileName: name,
                            fraction: total > 0 ? Double(sent) / Double(total) : 0,
                            bytesPerSecond: 0, direction: .sending, finished: false, failed: true
                        ))
                        return
                    }
                    break
                }
                channel.send(MessageChannel.frame(.fileChunk, TransferPayload.chunk(id: id, data: data)))
                sent += UInt64(data.count)

                // Soft pacing so bulk transfer doesn't starve the video stream.
                let expectedTime = Double(sent) / maxBytesPerSecond
                let elapsed = Date().timeIntervalSince(started)
                if elapsed < expectedTime {
                    let wait = Int((expectedTime - elapsed) * 1_000_000)
                    if wait > 0 { usleep(useconds_t(min(wait, 50_000))) }
                }

                let now = Date()
                if now.timeIntervalSince(lastEmit) > 0.1 {
                    let interval = max(0.001, now.timeIntervalSince(lastEmit))
                    let rate = Double(sent - lastBytes) / interval
                    lastEmit = now
                    lastBytes = sent
                    self.onProgress?(TransferProgress(
                        id: id, fileName: name,
                        fraction: total > 0 ? Double(sent) / Double(total) : 0,
                        bytesPerSecond: rate, direction: .sending, finished: false, failed: false
                    ))
                }
            }
            channel.send(MessageChannel.frame(.fileEnd, TransferPayload.end(id: id)))
            self.onProgress?(TransferProgress(
                id: id, fileName: name, fraction: 1, bytesPerSecond: 0,
                direction: .sending, finished: true, failed: false
            ))
            self.onFinished?(name)
        }
    }
}
