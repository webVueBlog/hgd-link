import Foundation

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
        ?? FileManager.default.homeDirectoryForCurrentUser
    let dir = downloads.appendingPathComponent("HGD远程接收", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// Writes incoming files into `~/Downloads/HGD远程接收/`.
public final class FileReceiver {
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
            if self.incoming[id] != nil { self.removeFile(id) }
            let safeName = Self.sanitize(name)
            let url = Self.uniqueURL(in: self.destination, name: safeName)
            guard FileManager.default.createFile(atPath: url.path, contents: nil),
                  let handle = try? FileHandle(forWritingTo: url) else {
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
            do {
                try file.handle.write(contentsOf: data)
            } catch {
                self.onFailed?("写入文件失败：\(error.localizedDescription)")
                self.onProgress?(TransferProgress(
                    id: id, fileName: file.name, fraction: 0, bytesPerSecond: 0,
                    direction: .receiving, finished: false, failed: true
                ))
                self.removeFile(id)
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
            try? file.handle.close()
            self.incoming.removeValue(forKey: id)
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
        if base.isEmpty || base == "." || base == ".." { base = "未命名文件" }
        return String(base.prefix(240))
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
        cancelledIDs.insert(id)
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
                if data.isEmpty { break }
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
