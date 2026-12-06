import Foundation
import Darwin
import AppKit
import CoreGraphics

public enum SocketError: Error, LocalizedError {
    case createFailed(String)
    case bindFailed(String)
    case listenFailed(String)
    case connectFailed(String)
    case invalidAddress(String)

    public var errorDescription: String? {
        switch self {
        case .createFailed(let m): return "无法创建套接字：\(m)"
        case .bindFailed(let m): return "端口绑定失败：\(m)"
        case .listenFailed(let m): return "监听失败：\(m)"
        case .connectFailed(let m): return "连接失败：\(m)"
        case .invalidAddress(let m): return "地址无效：\(m)"
        }
    }
}

private func errnoString() -> String {
    String(cString: strerror(errno))
}

private func setNonBlocking(_ fd: Int32) {
    let flags = fcntl(fd, F_GETFL, 0)
    if flags >= 0 {
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
    }
}

private func configureTCPSocket(_ fd: Int32) {
    var yes: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))
    setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &yes, socklen_t(MemoryLayout<Int32>.size))
    var idle: Int32 = 5
    setsockopt(fd, IPPROTO_TCP, TCP_KEEPALIVE, &idle, socklen_t(MemoryLayout<Int32>.size))
    var interval: Int32 = 2
    setsockopt(fd, IPPROTO_TCP, TCP_KEEPINTVL, &interval, socklen_t(MemoryLayout<Int32>.size))
    var count: Int32 = 3
    setsockopt(fd, IPPROTO_TCP, TCP_KEEPCNT, &count, socklen_t(MemoryLayout<Int32>.size))
}

/// A reliable, ordered, length-framed TCP connection. All callbacks are
/// delivered on the connection's private serial queue.
public final class TCPConnection {
    public let fd: Int32
    public let peerHost: String
    public let peerPort: UInt16

    public var onData: ((Data) -> Void)?
    public var onClose: ((String?) -> Void)?

    private let queue: DispatchQueue
    private let queueKey = DispatchSpecificKey<UInt8>()
    private var readSource: DispatchSourceRead?
    private var writeSource: DispatchSourceWrite?
    private var writeQueue: [Data] = []
    private var writeHead = 0
    private var writeOffset = 0
    private var pendingWriteBytes = 0
    private var closed = false
    private var closeAfterDrain = false
    private var closeReported = false
    private var readBuffer = [UInt8](repeating: 0, count: 64 * 1024)

    public init(fd: Int32, peerHost: String, peerPort: UInt16, queueName: String) {
        self.fd = fd
        self.peerHost = peerHost
        self.peerPort = peerPort
        self.queue = DispatchQueue(label: queueName)
        self.queue.setSpecific(key: queueKey, value: 1)
    }

    public var isClosed: Bool {
        if DispatchQueue.getSpecific(key: queueKey) != nil { return closed }
        return queue.sync { closed }
    }

    public func start() {
        queue.async { [self] in
            guard !closed else { return }
            let fd = self.fd
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: self.queue)
            source.setEventHandler { [weak self] in self?.readAvailable() }
            source.setCancelHandler {
                _ = Darwin.close(fd)
            }
            self.readSource = source
            source.resume()

            configureTCPSocket(self.fd)
        }
    }

    public func send(_ data: Data) {
        guard !data.isEmpty else { return }
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            self.writeQueue.append(data)
            self.pendingWriteBytes += data.count
            self.flush()
        }
    }

    /// Bytes still waiting to be written to the kernel.
    public func pendingBytes() -> Int {
        if DispatchQueue.getSpecific(key: queueKey) != nil { return pendingWriteBytes }
        return queue.sync { pendingWriteBytes }
    }

    public func close(reason: String? = nil) {
        queue.async { [self] in
            closeNow(reason: reason)
        }
    }

    /// Flushes queued writes before closing — used for auth rejection replies.
    public func closeWhenDrained() {
        queue.async { [self] in
            guard !closed else { return }
            writeHead >= writeQueue.count ? closeNow(reason: nil) : (closeAfterDrain = true)
        }
    }

    private func closeNow(reason: String?) {
        guard !closed else { return }
        closed = true
        writeQueue.removeAll()
        writeHead = 0
        writeOffset = 0
        pendingWriteBytes = 0
        readSource?.cancel()
        if readSource == nil { _ = Darwin.close(fd) }
        readSource = nil
        writeSource?.cancel()
        writeSource = nil
        if !closeReported {
            closeReported = true
            onClose?(reason)
        }
    }

    private func readAvailable() {
        guard !closed else { return }
        while true {
            let n = readBuffer.withUnsafeMutableBytes { ptr -> Int in
                Darwin.recv(fd, ptr.baseAddress, ptr.count, 0)
            }
            if n > 0 {
                onData?(Data(readBuffer[0..<n]))
            } else if n == 0 {
                closeNow(reason: "对端关闭了连接")
                return
            } else {
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    return
                } else if errno == EINTR {
                    continue
                } else {
                    closeNow(reason: errnoString())
                    return
                }
            }
        }
    }

    private func flush() {
        guard !closed else { return }
        while writeHead < writeQueue.count {
            let chunk = writeQueue[writeHead]
            let written: Int = chunk.withUnsafeBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return Darwin.send(fd, base.advanced(by: writeOffset), chunk.count - writeOffset, 0)
            }
            if written > 0 {
                writeOffset += written
                if writeOffset >= chunk.count {
                    pendingWriteBytes -= chunk.count
                    writeOffset = 0
                    writeHead += 1
                    if writeHead >= writeQueue.count {
                        writeQueue.removeAll(keepingCapacity: true)
                        writeHead = 0
                    } else if writeHead >= 64 {
                        writeQueue.removeFirst(writeHead)
                        writeHead = 0
                    }
                }
            } else if written < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                ensureWriteSource()
                return
            } else if written < 0 && errno == EINTR {
                continue
            } else {
                closeNow(reason: written == 0 ? nil : errnoString())
                return
            }
        }
        cancelWriteSource()
        if closeAfterDrain {
            closeAfterDrain = false
            closeNow(reason: nil)
        }
    }

    private func ensureWriteSource() {
        guard writeSource == nil, !closed else { return }
        let source = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.flush()
        }
        writeSource = source
        source.resume()
    }

    private func cancelWriteSource() {
        writeSource?.cancel()
        writeSource = nil
    }
}

public final class TCPServer {
    public let port: UInt16
    public var onAccept: ((TCPConnection) -> Void)?
    public var onError: ((String) -> Void)?

    private let listenFD: Int32
    private let queue: DispatchQueue
    private var source: DispatchSourceRead?
    private var stopped = false

    public init(port: UInt16) throws {
        self.port = port
        self.queue = DispatchQueue(label: "hgd.server.\(port)")
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError.createFailed(errnoString()) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)
        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let message = errnoString()
            _ = Darwin.close(fd)
            throw SocketError.bindFailed("\(port)：\(message)")
        }
        guard listen(fd, 32) == 0 else {
            let message = errnoString()
            _ = Darwin.close(fd)
            throw SocketError.listenFailed(message)
        }
        setNonBlocking(fd)
        self.listenFD = fd
    }

    public func start() {
        queue.async { [self] in
            guard !stopped else { return }
            let listenFD = self.listenFD
            let source = DispatchSource.makeReadSource(fileDescriptor: listenFD, queue: self.queue)
            source.setEventHandler { [weak self] in self?.acceptAvailable() }
            source.setCancelHandler {
                _ = Darwin.close(listenFD)
            }
            self.source = source
            source.resume()
        }
    }

    private func acceptAvailable() {
        guard !stopped else { return }
        while true {
            var storage = sockaddr_storage()
            var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let clientFD = withUnsafeMutablePointer(to: &storage) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    accept(listenFD, $0, &length)
                }
            }
            if clientFD < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK { return }
                if errno == EINTR { continue }
                onError?(errnoString())
                return
            }
            setNonBlocking(clientFD)
            configureTCPSocket(clientFD)

            var host = "未知"
            var port: UInt16 = 0
            if storage.ss_family == sa_family_t(AF_INET) {
                let addr = withUnsafePointer(to: &storage) {
                    $0.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                }
                port = UInt16(bigEndian: addr.sin_port)
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                var raw = addr.sin_addr
                if inet_ntop(AF_INET, &raw, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil {
                    host = String(cString: buffer)
                }
            }
            let connection = TCPConnection(
                fd: clientFD,
                peerHost: host,
                peerPort: port,
                queueName: "hgd.conn.\(port).\(clientFD)"
            )
            onAccept?(connection)
        }
    }

    public func stop() {
        queue.async { [self] in
            guard !stopped else { return }
            stopped = true
            source?.cancel()
            source = nil
        }
    }
}

/// UDP channel used for the low-latency video and audio streams.
public final class UDPChannel {
    public let fd: Int32
    public let localPort: UInt16
    private let stateLock = NSLock()
    private var source: DispatchSourceRead?
    private var readBuffer = [UInt8](repeating: 0, count: 65536)
    private var closed = false

    /// Binds to `0.0.0.0:port` (port 0 = ephemeral). Returns the actual port.
    public init(port: UInt16, receiveBufferSize: Int = 8 * 1024 * 1024) throws {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { throw SocketError.createFailed(errnoString()) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        var rcv = Int32(receiveBufferSize)
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcv, socklen_t(MemoryLayout<Int32>.size))
        var snd = Int32(4 * 1024 * 1024)
        setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &snd, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)
        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let message = errnoString()
            _ = Darwin.close(fd)
            throw SocketError.bindFailed("UDP \(port)：\(message)")
        }
        setNonBlocking(fd)

        var actual = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = getsockname(fd, $0, &length)
            }
        }
        self.fd = fd
        self.localPort = UInt16(bigEndian: actual.sin_port)
    }

    public func startReceiving(queue: DispatchQueue, handler: @escaping (Data) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            guard !self.closed, self.source == nil else {
                self.stateLock.unlock()
                return
            }
            let fd = self.fd
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in
                guard let self else { return }
                while true {
                    let n = self.readBuffer.withUnsafeMutableBytes { ptr -> Int in
                        Darwin.recv(self.fd, ptr.baseAddress, ptr.count, 0)
                    }
                    if n > 0 {
                        handler(Data(self.readBuffer[0..<n]))
                    } else if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                        return
                    } else if n < 0 && errno == EINTR {
                        continue
                    } else {
                        return
                    }
                }
            }
            source.setCancelHandler {
                _ = Darwin.close(fd)
            }
            self.source = source
            self.stateLock.unlock()
            source.resume()
        }
    }

    /// Sends without blocking. Returns false when the kernel buffer is full.
    @discardableResult
    public func send(_ data: Data, to address: sockaddr_in) -> Bool {
        data.withUnsafeBytes { ptr -> Bool in
            guard let base = ptr.baseAddress else { return false }
            return send(bytes: base, count: data.count, to: address)
        }
    }

    /// Zero-allocation send from a raw buffer.
    @discardableResult
    public func send(bytes: UnsafeRawPointer, count: Int, to address: sockaddr_in) -> Bool {
        var addr = address
        let sent = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.sendto(fd, bytes, count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return sent >= 0
    }

    public func close() {
        stateLock.lock()
        guard !closed else {
            stateLock.unlock()
            return
        }
        closed = true
        let activeSource = source
        source = nil
        stateLock.unlock()
        if let activeSource {
            activeSource.cancel()
        } else {
            _ = Darwin.close(fd)
        }
    }

    public static func address(host: String, port: UInt16) -> sockaddr_in? {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        var raw = in_addr()
        guard inet_pton(AF_INET, host, &raw) == 1 else { return nil }
        addr.sin_addr = raw
        return addr
    }

    public static func localIPv4Addresses() -> [String] {
        var entries: [(priority: Int, ip: String)] = []
        var seen = Set<String>()
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let list = interfaces else { return [] }
        defer { freeifaddrs(list) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = list
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let flags = Int32(entry.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            guard let addr = entry.pointee.ifa_addr, addr.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(
                addr, socklen_t(addr.pointee.sa_len),
                &host, socklen_t(host.count),
                nil, 0, NI_NUMERICHOST
            )
            if result == 0 {
                let ip = String(cString: host)
                guard !ip.isEmpty, !seen.contains(ip) else { continue }
                seen.insert(ip)
                let ifName = entry.pointee.ifa_name.map { String(cString: $0) } ?? ""
                let priority: Int
                if ip.hasPrefix("169.254.") {
                    priority = 90
                } else if ifName == "en0" {
                    priority = 0
                } else if ifName.hasPrefix("en") {
                    priority = 10
                } else if ifName.hasPrefix("utun") || ifName.hasPrefix("tun") || ifName.hasPrefix("bridge") || ifName.hasPrefix("awdl") || ifName.hasPrefix("llw") {
                    priority = 70
                } else {
                    priority = 40
                }
                entries.append((priority, ip))
            }
        }
        return entries.sorted { $0.priority < $1.priority }.map(\.ip)
    }
}

public enum TCPClient {
    private static func friendlyConnectError(_ code: Int32) -> String {
        switch code {
        case ECONNREFUSED:
            return "主机未启动或端口不正确：请先在主机端点击「启动主机」，并确认地址与端口（默认 17999）"
        case ETIMEDOUT:
            return "连接超时：请检查主机防火墙、本地网络权限，并确认两台设备在同一局域网"
        case EHOSTUNREACH, ENETUNREACH:
            return "无法到达主机：请检查 IP 地址是否正确、两台设备是否在同一局域网"
        case ECONNRESET:
            return "连接被主机重置，请稍后重试"
        default:
            return String(cString: strerror(code))
        }
    }

    /// Blocking connect with timeout, safe to call from a background queue.
    public static func connect(host: String, port: UInt16, timeout: TimeInterval = 5) throws -> TCPConnection {
        var hints = addrinfo(
            ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_STREAM, ai_protocol: 0,
            ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil
        )
        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, String(port), &hints, &result)
        guard status == 0, let list = result else {
            throw SocketError.connectFailed("无法解析地址 \(host)：\(String(cString: gai_strerror(status)))")
        }
        defer { freeaddrinfo(list) }

        var lastError = "未知错误"
        var cursor: UnsafeMutablePointer<addrinfo>? = list
        while let info = cursor {
            cursor = info.pointee.ai_next
            let fd = socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
            guard fd >= 0 else { lastError = errnoString(); continue }
            setNonBlocking(fd)

            let rc = Darwin.connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen)
            var connected = rc == 0
            if !connected && errno == EINPROGRESS {
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let pollResult = poll(&pfd, 1, Int32(timeout * 1000))
                if pollResult > 0 {
                    var err: Int32 = 0
                    var len = socklen_t(MemoryLayout<Int32>.size)
                    getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
                    if err == 0 {
                        connected = true
                    } else {
                        lastError = friendlyConnectError(err)
                    }
                } else if pollResult == 0 {
                    lastError = friendlyConnectError(ETIMEDOUT)
                } else {
                    lastError = errnoString()
                }
            } else if !connected {
                lastError = friendlyConnectError(errno)
            }

            if connected {
                configureTCPSocket(fd)
                return TCPConnection(fd: fd, peerHost: host, peerPort: port, queueName: "hgd.client.\(port)")
            }
            _ = Darwin.close(fd)
        }
        throw SocketError.connectFailed(lastError)
    }
}

public extension DisplayInfo {
    static func queryAll() -> [DisplayInfo] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        let screens = NSScreen.screens
        return ids.prefix(Int(count)).enumerated().map { index, id in
            let bounds = CGDisplayBounds(id)
            let screen = screens.first { screen in
                (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
            }
            let mode = CGDisplayCopyDisplayMode(id)
            return DisplayInfo(
                id: id,
                name: screen?.localizedName ?? "显示器 \(index + 1)",
                pixelWidth: mode?.pixelWidth ?? CGDisplayPixelsWide(id),
                pixelHeight: mode?.pixelHeight ?? CGDisplayPixelsHigh(id),
                pointWidth: Double(bounds.width),
                pointHeight: Double(bounds.height),
                isMain: CGMainDisplayID() == id
            )
        }
    }
}
