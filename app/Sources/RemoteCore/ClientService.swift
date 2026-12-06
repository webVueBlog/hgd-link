import Foundation
import AppKit
import CoreGraphics
import CoreMedia

public enum HostProbeResult: Sendable {
    case success(hostName: String)
    case failure(String)
}

public enum ClientState: Equatable {
    case idle
    case connecting
    case authenticating
    case connected
    case failed(String)
}

public protocol ClientServiceDelegate: AnyObject {
    func clientService(_ service: ClientService, didChangeState state: ClientState)
    func clientService(_ service: ClientService, didReceiveVideoFormat format: VideoFormat)
    func clientService(_ service: ClientService, didDecodeFrame sampleBuffer: CMSampleBuffer, ptsMicros: Int64)
    func clientService(_ service: ClientService, didUpdateStats stats: ClientStats)
    func clientService(_ service: ClientService, didUpdateDisplays displays: [DisplayInfo], activeDisplayID: CGDirectDisplayID?)
    func clientService(_ service: ClientService, didLog message: String)
    func clientService(_ service: ClientService, didReceiveHostInfo name: String, audioEnabled: Bool, clipboardEnabled: Bool)
    func clientService(_ service: ClientService, didUpdateTransfer progress: TransferProgress)
    func clientService(_ service: ClientService, didReceiveClipboard text: String)
    func clientService(_ service: ClientService, didReceiveNotice message: String)
}

private struct PendingVideoFrame {
    var chunks: [Data?]
    var keyframe: Bool
    var pts: UInt64
    var received: Int
    var bytes: Int
    let createdAt: Date
}

private struct PendingAudioFrame {
    var chunks: [Data?]
    var frames: Int
    var received: Int
    var bytes: Int
    let createdAt: Date
}

public final class ClientService {
    public weak var delegate: ClientServiceDelegate?

    public private(set) var state: ClientState = .idle {
        didSet {
            let snapshot = state
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.delegate?.clientService(self, didChangeState: snapshot)
            }
        }
    }

    public private(set) var hostName = ""
    public private(set) var displays: [DisplayInfo] = []
    public private(set) var activeDisplayID: CGDirectDisplayID?
    public private(set) var videoFormat: VideoFormat?
    public private(set) var hostAudioEnabled = true
    public private(set) var hostClipboardEnabled = true
    public var autoReconnectEnabled = true

    public let localName = Host.current().localizedName ?? "Mac"

    private let controlQueue = DispatchQueue(label: "hgd.client.control")
    private let videoQueue = DispatchQueue(label: "hgd.client.video")
    private let audioQueue = DispatchQueue(label: "hgd.client.audio")

    private var controlConnection: TCPConnection?
    private var controlChannel: MessageChannel?
    private var fileConnection: TCPConnection?
    private var fileChannel: MessageChannel?
    private var fileChannelReady = false
    private var fileChannelRetries = 0
    private var videoUDP: UDPChannel?
    private var audioUDP: UDPChannel?
    private var decoder: VideoDecoder?
    private var audioPlayer: AudioPlayer?
    private var clipboard: ClipboardSync?

    private var pingTimer: DispatchSourceTimer?
    private var statsTimer: DispatchSourceTimer?

    private var hostAddress = ""
    private var hostControlPort: UInt16 = HostService.controlPort
    private var hostFilePort: UInt16 = HostService.filePort
    private var sessionPassword = ""
    private var fileToken: UInt64 = 0
    private var pendingSalt: Data?
    private var negotiatedProtocolVersion: UInt16 = 1
    private enum HandshakeState { case idle, awaitingChallenge, awaitingAuthResult, authenticated }
    private var handshakeState: HandshakeState = .idle
    private var handshakeTimeout: DispatchWorkItem?
    private var lastServerActivityAt = Date()
    private var lastRTT: Double = 0

    private static let maxVideoChunkPayload = 1_400
    private static let maxVideoFrameBytes = 16 * 1024 * 1024
    private static let maxPendingVideoBytes = 32 * 1024 * 1024
    private static let maxVideoForwardDelta: UInt32 = 256
    private static let maxAudioChunkPayload = 1_400
    private static let maxAudioFrameBytes = 384 * 1024
    private static let maxPendingAudioBytes = 4 * 1024 * 1024
    private static let maxAudioFrameAge: TimeInterval = 0.5

    private var connectionGeneration = 0
    private var reconnectAttempt = 0
    private var wasConnectedOnce = false
    private var manualDisconnect = false
    private var reconnectWorkItem: DispatchWorkItem?

    private var videoToken: UInt64 = 0
    private var haveKeyframe = false
    private var pendingVideo: [UInt32: PendingVideoFrame] = [:]
    private var lastDeliveredFrameID: UInt32 = 0
    private var lastIDRRequest: CFAbsoluteTime = 0
    private var lastTrimTime: CFAbsoluteTime = 0
    private var videoTrimTimer: DispatchSourceTimer?

    private var audioToken: UInt64 = 0
    private var pendingAudio: [UInt32: PendingAudioFrame] = [:]
    private var lastDeliveredAudioSeq: UInt32 = 0
    private var audioEnabledOnAudioQueue = true
    private var audioMuted = false
    private var audioVolume: Float = 0.8
    private var clientClipboardEnabled = true

    private let receivedBytes = LockedCounter()
    private let decodedFrames = LockedCounter()
    private let droppedFrames = LockedCounter()
    private let audioFrames = LockedCounter()
    private let audioPlayedFrames = LockedCounter()

    private let fileReceiver = FileReceiver()
    private let fileSender = FileSender()
    private var transferCounter: UInt32 = UInt32.random(in: 1...(UInt32.max / 2))

    public init() {
        fileReceiver.onProgress = { [weak self] progress in
            guard let self else { return }
            DispatchQueue.main.async { self.delegate?.clientService(self, didUpdateTransfer: progress) }
        }
        fileSender.onProgress = { [weak self] progress in
            guard let self else { return }
            DispatchQueue.main.async { self.delegate?.clientService(self, didUpdateTransfer: progress) }
        }
        fileSender.onFinished = { [weak self] name in
            guard let self else { return }
            self.log("文件已发送：\(name)")
        }
        fileSender.onFailed = { [weak self] message in
            guard let self else { return }
            self.controlQueue.async {
                self.log("发送文件失败：\(message)")
                DispatchQueue.main.async {
                    self.delegate?.clientService(self, didLog: "发送文件失败：\(message)")
                }
            }
        }
        fileReceiver.onCompleted = { [weak self] name, url in
            guard let self else { return }
            self.log("已接收文件：\(name)")
            DispatchQueue.main.async {
                self.delegate?.clientService(self, didLog: "已接收文件 \(name)，保存在 \(url.deletingLastPathComponent().path)")
            }
        }
    }

    // MARK: - Public API

    /// Connectivity check used by the client UI's「测试连接」button.
    /// Connects, waits for the authentication challenge and reads the host name.
    public static func probeHost(host: String, port: UInt16, timeout: TimeInterval = 3) -> HostProbeResult {
        do {
            let connection = try TCPClient.connect(host: host, port: port, timeout: timeout)
            let channel = MessageChannel()
            let semaphore = DispatchSemaphore(value: 0)
            let lock = NSLock()
            var result: HostProbeResult?
            let setResult = { (value: HostProbeResult) in
                lock.lock()
                if result == nil { result = value }
                lock.unlock()
                semaphore.signal()
            }
            channel.onMessage = { message in
                switch message.type {
                case .authChallenge:
                    var reader = ByteReader(message.payload)
                    if let _ = reader.blob(maxLength: 64),
                       let name = reader.string(maxLength: 256) {
                        setResult(.success(hostName: name))
                    } else {
                        setResult(.failure("主机响应格式异常"))
                    }
                case .authResult:
                    var reader = ByteReader(message.payload)
                    if let ok = reader.bool(), ok {
                        setResult(.success(hostName: "HGD 主机"))
                    } else {
                        let reason = reader.string(maxLength: 512) ?? "主机拒绝了连接"
                        setResult(.failure(reason))
                    }
                default:
                    break
                }
            }
            connection.onData = { channel.append($0) }
            connection.onClose = { _ in semaphore.signal() }
            connection.start()
            var hello = ByteWriter()
            hello.u16(Auth.currentProtocolVersion)
            hello.string("HGD Probe")
            hello.u16(1)
            hello.u16(1)
            connection.send(MessageChannel.frame(.hello, hello.data))
            _ = semaphore.wait(timeout: .now() + timeout + 1)
            let finalResult: HostProbeResult
            lock.lock()
            finalResult = result ?? .failure("主机未响应，请检查地址、防火墙和本地网络权限")
            lock.unlock()
            connection.close()
            return finalResult
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    public func connect(host: String, password: String,
                        controlPort: UInt16 = HostService.controlPort,
                        filePort: UInt16 = HostService.filePort,
                        autoReconnect: Bool? = nil) {
        controlQueue.async { [weak self] in
            guard let self else { return }
            guard self.state != .connecting, self.state != .authenticating, self.state != .connected else { return }
            if let autoReconnect { self.autoReconnectEnabled = autoReconnect }
            self.manualDisconnect = false
            self.reconnectAttempt = 0
            self.wasConnectedOnce = false
            self.beginConnection(host: host, password: password, controlPort: controlPort, filePort: filePort)
        }
    }

    private func beginConnection(host: String, password: String, controlPort: UInt16, filePort: UInt16) {
        guard !manualDisconnect else { return }
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        teardownConnections()
        hostAddress = host
        sessionPassword = password
        hostControlPort = controlPort
        hostFilePort = filePort
        negotiatedProtocolVersion = 1
        pendingSalt = nil
        handshakeState = .awaitingChallenge
        state = .connecting
        log("正在连接 \(host):\(controlPort)")

        connectionGeneration &+= 1
        let generation = connectionGeneration
        let deadline = DispatchWorkItem { [weak self] in
            guard let self,
                  self.connectionGeneration == generation,
                  self.handshakeState != .authenticated else { return }
            self.fail("认证超时，请检查主机地址、防火墙和连接码", allowRetry: true)
        }
        handshakeTimeout?.cancel()
        handshakeTimeout = deadline
        controlQueue.asyncAfter(deadline: .now() + 10, execute: deadline)

        let video: UDPChannel
        let audio: UDPChannel
        do {
            video = try UDPChannel(port: 0)
            audio = try UDPChannel(port: 0)
            self.videoUDP = video
            self.audioUDP = audio
            video.startReceiving(queue: self.videoQueue) { [weak self] data in
                self?.handleVideoPacket(data)
            }
            audio.startReceiving(queue: self.audioQueue) { [weak self] data in
                self?.handleAudioPacket(data)
            }
        } catch {
            fail(error.localizedDescription, allowRetry: true)
            return
        }

        let localVideoPort = video.localPort
        let localAudioPort = audio.localPort
        let localName = self.localName

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let connection = try TCPClient.connect(host: host, port: controlPort)
                self?.controlQueue.async { [weak self] in
                    guard let self else { connection.close(); return }
                    guard generation == self.connectionGeneration, !self.manualDisconnect else {
                        connection.close()
                        return
                    }
                    self.controlConnection = connection
                    self.lastServerActivityAt = Date()
                    let channel = MessageChannel()
                    self.controlChannel = channel
                    channel.onMessage = { [weak self] message in
                        guard let self else { return }
                        self.controlQueue.async {
                            guard generation == self.connectionGeneration else { return }
                            self.handleControlMessage(message)
                        }
                    }
                    channel.onProtocolError = { [weak self] _ in
                        guard let self else { return }
                        self.controlQueue.async {
                            guard generation == self.connectionGeneration else { return }
                            self.fail("协议解析失败")
                        }
                    }
                    connection.onData = { data in channel.append(data) }
                    connection.onClose = { [weak self] reason in
                        guard let self else { return }
                        self.controlQueue.async {
                            guard generation == self.connectionGeneration else { return }
                            self.handleUnexpectedClose(reason)
                        }
                    }
                    connection.start()

                    var hello = ByteWriter()
                    hello.u16(Auth.currentProtocolVersion)
                    hello.string(localName)
                    hello.u16(localVideoPort)
                    hello.u16(localAudioPort)
                    connection.send(MessageChannel.frame(.hello, hello.data))
                }
            } catch {
                self?.controlQueue.async { [weak self] in
                    guard let self, generation == self.connectionGeneration, !self.manualDisconnect else { return }
                    self.fail(error.localizedDescription, allowRetry: true)
                }
            }
        }
    }

    public func disconnect() {
        controlQueue.async { [weak self] in
            guard let self else { return }
            self.manualDisconnect = true
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            self.state = .idle
            self.teardownConnections()
            self.log("已断开连接")
        }
    }

    /// Applies the reconnect toggle immediately, not only on the next connect.
    /// Turning it off cancels a scheduled retry and returns a failed/retrying
    /// session to idle so the UI is no longer stuck.
    public func setAutoReconnect(_ enabled: Bool) {
        controlQueue.async { [weak self] in
            guard let self else { return }
            self.autoReconnectEnabled = enabled
            guard !enabled else { return }
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            switch self.state {
            case .failed:
                self.state = .idle
                self.log("已关闭自动重连")
            case .connecting, .authenticating:
                if self.wasConnectedOnce {
                    self.connectionGeneration &+= 1
                    self.manualDisconnect = true
                    self.state = .idle
                    self.teardownConnections()
                    self.log("已停止自动重连")
                }
            default:
                break
            }
        }
    }

    public func send(_ event: RemoteInputEvent) {
        controlQueue.async { [weak self] in
            guard let self, let connection = self.controlConnection else { return }
            connection.send(MessageChannel.frame(.input, event.encode()))
        }
    }

    public func selectDisplay(_ displayID: CGDirectDisplayID) {
        controlQueue.async { [weak self] in
            guard let self else { return }
            guard self.displays.contains(where: { $0.id == displayID }) else { return }
            self.activeDisplayID = displayID
            var writer = ByteWriter()
            writer.u32(displayID)
            self.controlConnection?.send(MessageChannel.frame(.selectDisplay, writer.data))
            let displays = self.displays
            DispatchQueue.main.async {
                self.delegate?.clientService(self, didUpdateDisplays: displays, activeDisplayID: displayID)
            }
        }
    }

    public func sendFile(url: URL, completion: ((Bool) -> Void)? = nil) {
        controlQueue.async { [weak self] in
            guard let self else { return }
            guard self.fileChannelReady,
                  let connection = self.fileConnection, !connection.isClosed else {
                DispatchQueue.main.async { completion?(false) }
                return
            }
            self.transferCounter &+= 1
            self.fileSender.send(url: url, id: self.transferCounter, over: connection)
            DispatchQueue.main.async { completion?(true) }
        }
    }

    public func setClipboardEnabled(_ enabled: Bool) {
        controlQueue.async { [weak self] in
            guard let self else { return }
            self.clientClipboardEnabled = enabled
            self.clipboard?.isEnabled = enabled && self.hostClipboardEnabled
        }
    }

    public func applyLocalClipboardContent(_ content: ClipboardContent) {
        controlQueue.async { [weak self] in
            guard let self, self.hostClipboardEnabled, self.clientClipboardEnabled else { return }
            let frame = MessageChannel.frame(.clipboard, ClipboardPayload.encode(content))
            // Large images go over the file channel so input stays responsive.
            if self.fileChannelReady,
               let fileConnection = self.fileConnection,
               !fileConnection.isClosed {
                fileConnection.send(frame)
            } else {
                self.controlConnection?.send(frame)
            }
        }
    }

    public func setMuted(_ muted: Bool) {
        audioQueue.async { [weak self] in
            guard let self else { return }
            self.audioMuted = muted
            self.audioPlayer?.isMuted = muted
        }
    }

    public func setVolume(_ volume: Double) {
        audioQueue.async { [weak self] in
            guard let self else { return }
            let clamped = Float(max(0, min(1, volume)))
            self.audioVolume = clamped
            self.audioPlayer?.volume = clamped
        }
    }

    public func cancelTransfer(id: UInt32) {
        controlQueue.async { [weak self] in
            guard let self else { return }
            var writer = ByteWriter()
            writer.u32(id)
            self.fileConnection?.send(MessageChannel.frame(.fileCancel, writer.data))
            self.fileSender.cancel(id: id)
            self.fileReceiver.cancel(id: id)
        }
    }

    public var isMuted: Bool {
        audioQueue.sync { audioMuted }
    }

    public var isFileChannelReady: Bool {
        controlQueue.sync { fileChannelReady }
    }

    // MARK: - Messages

    private func handleControlMessage(_ message: Message) {
        lastServerActivityAt = Date()
        if handshakeState != .authenticated {
            switch message.type {
            case .authChallenge, .authResult:
                break
            default:
                // A rogue host must not spoof UI/decoders before proving it
                // knows the pairing code.
                return
            }
        }
        switch message.type {
        case .authChallenge:
            guard handshakeState == .awaitingChallenge else {
                fail("认证握手顺序错误")
                return
            }
            var reader = ByteReader(message.payload)
            guard let salt = reader.blob(maxLength: 64),
                  let name = reader.string(maxLength: 256),
                  let version = reader.u16() else {
                fail("无法识别的认证请求")
                return
            }
            guard salt.count == 32 else {
                fail("主机认证数据无效")
                return
            }
            // A v2 client must not silently downgrade: a rogue v1 host could
            // omit the host proof and still receive clipboard/files.
            guard version == Auth.currentProtocolVersion else {
                fail("主机协议版本过旧或非 HGD Link 主机，请升级主机后重试")
                return
            }
            handshakeState = .awaitingAuthResult
            negotiatedProtocolVersion = version
            pendingSalt = salt
            hostName = name
            let hmac = Auth.hmac(password: sessionPassword, salt: salt)
            state = .authenticating
            controlConnection?.send(MessageChannel.frame(.authResponse, hmac))

        case .authResult:
            guard handshakeState == .awaitingAuthResult else {
                fail("认证握手顺序错误")
                return
            }
            var reader = ByteReader(message.payload)
            guard let ok = reader.bool() else { fail("认证响应无效"); return }
            if !ok {
                let reason = reader.string(maxLength: 512) ?? "连接码错误"
                fail(reason)
                return
            }
            guard let token = reader.u64(),
                  let name = reader.string(maxLength: 256),
                  let audio = reader.bool(),
                  let clipboard = reader.bool(),
                  let displayBlob = reader.blob(maxLength: 64 * 1024) else {
                fail("认证响应无效")
                return
            }
            if negotiatedProtocolVersion >= 2 {
                guard let salt = pendingSalt,
                      let videoToken = reader.u64(),
                      let audioToken = reader.u64(),
                      let fileToken = reader.u64(),
                      let proof = reader.blob(maxLength: 64),
                      proof.count == 32 else {
                    fail("主机身份校验失败；请确认连接码与主机一致")
                    return
                }
                let expected = Auth.hostProof(
                    password: sessionPassword,
                    salt: salt,
                    tokens: [token, videoToken, audioToken, fileToken]
                )
                guard Auth.constantTimeEqual(expected, proof) else {
                    fail("主机身份校验失败；请确认连接码与主机一致")
                    return
                }
                self.fileToken = fileToken
                videoQueue.sync { self.videoToken = videoToken }
                audioQueue.sync { self.audioToken = audioToken }
            } else {
                self.fileToken = token
            }
            pendingSalt = nil
            handshakeState = .authenticated
            handshakeTimeout?.cancel()
            handshakeTimeout = nil
            hostName = name
            hostAudioEnabled = audio
            hostClipboardEnabled = clipboard
            wasConnectedOnce = true
            reconnectAttempt = 0
            displays = DisplayInfo.decodeList(displayBlob)
            activeDisplayID = displays.first?.id
            videoQueue.sync {
                if negotiatedProtocolVersion < 2 { videoToken = token }
                haveKeyframe = false
                pendingVideo.removeAll()
                lastDeliveredFrameID = 0
            }
            audioQueue.sync {
                if negotiatedProtocolVersion < 2 { audioToken = token }
                pendingAudio.removeAll()
                lastDeliveredAudioSeq = 0
                audioEnabledOnAudioQueue = audio
            }
            startVideoTrimTimer()
            state = .connected
            fileChannelReady = false
            fileChannelRetries = 0
            setupClipboard()
            connectFileChannel()
            startTimers()
            log("已连接到 \(name)")
            let displaysSnapshot = displays
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.delegate?.clientService(
                    self, didReceiveHostInfo: name,
                    audioEnabled: audio, clipboardEnabled: clipboard
                )
                self.delegate?.clientService(
                    self, didUpdateDisplays: displaysSnapshot,
                    activeDisplayID: self.activeDisplayID
                )
            }

        case .videoFormat:
            guard let format = VideoFormat.decodePayload(message.payload) else { return }
            videoFormat = format
            do {
                let decoder = try VideoDecoder(format: format)
                decoder.onError = { [weak self] message in
                    guard let self else { return }
                    self.log("解码器：\(message)")
                    self.videoQueue.async { self.requestIDR() }
                }
                decoder.onDecodedFrame = { [weak self, weak decoder] imageBuffer, pts in
                    guard let self, let decoder else { return }
                    self.handleDecodedFrame(imageBuffer, pts: pts, decoder: decoder)
                }
                let oldDecoder = videoQueue.sync { () -> VideoDecoder? in
                    let existing = self.decoder
                    self.decoder = decoder
                    haveKeyframe = false
                    pendingVideo.removeAll()
                    lastDeliveredFrameID = 0
                    return existing
                }
                oldDecoder?.invalidate()
                controlConnection?.send(MessageChannel.frame(.videoReady))
                log("视频格式：\(format.width)×\(format.height) \(format.codecLabel)")
                DispatchQueue.main.async {
                    self.delegate?.clientService(self, didReceiveVideoFormat: format)
                }
            } catch {
                log("无法创建解码器：\(error.localizedDescription)")
                controlConnection?.send(MessageChannel.frame(.requestIDR))
            }

        case .pong:
            var reader = ByteReader(message.payload)
            guard let echo = reader.u64() else { return }
            let now = DispatchTime.now().uptimeNanoseconds / 1000
            if now >= echo {
                let rtt = Double(now - echo) / 1000.0
                if rtt >= 0 && rtt < 10_000 {
                    lastRTT = lastRTT == 0 ? rtt : lastRTT * 0.7 + rtt * 0.3
                }
            }

        case .audioConfig:
            var reader = ByteReader(message.payload)
            guard let enabled = reader.bool() else { return }
            hostAudioEnabled = enabled
            if enabled {
                audioQueue.async { [weak self] in
                    guard let self else { return }
                    self.audioEnabledOnAudioQueue = true
                    self.ensureAudioPlayer()
                }
            } else {
                audioQueue.async { [weak self] in
                    self?.audioEnabledOnAudioQueue = false
                    self?.pendingAudio.removeAll()
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.delegate?.clientService(
                    self, didReceiveHostInfo: self.hostName,
                    audioEnabled: enabled, clipboardEnabled: self.hostClipboardEnabled
                )
            }

        case .clipboard:
            handleClipboardMessage(message)

        case .notice:
            var reader = ByteReader(message.payload)
            guard let message = reader.string(maxLength: 2048) else { return }
            log("主机提示：\(message)")
            DispatchQueue.main.async {
                self.delegate?.clientService(self, didReceiveNotice: message)
            }

        case .activeDisplay:
            var reader = ByteReader(message.payload)
            guard let id = reader.u32() else { return }
            activeDisplayID = CGDirectDisplayID(id)
            let list = displays
            DispatchQueue.main.async {
                self.delegate?.clientService(self, didUpdateDisplays: list, activeDisplayID: CGDirectDisplayID(id))
            }

        case .displayList:
            let list = DisplayInfo.decodeList(message.payload)
            if !list.isEmpty {
                displays = list
                let active = activeDisplayID
                DispatchQueue.main.async {
                    self.delegate?.clientService(self, didUpdateDisplays: list, activeDisplayID: active)
                }
            }

        case .kicked:
            manualDisconnect = true
            fail("当前连接已被其他设备接管", allowRetry: false)

        default:
            break
        }
    }

    // MARK: - Timers / clipboard / files

    private func startTimers() {
        lastServerActivityAt = Date()
        pingTimer?.cancel()
        let ping = DispatchSource.makeTimerSource(queue: controlQueue)
        ping.schedule(deadline: .now() + 1, repeating: 1)
        ping.setEventHandler { [weak self] in
            guard let self, let connection = self.controlConnection else { return }
            if Date().timeIntervalSince(self.lastServerActivityAt) > 10 {
                self.log("主机心跳超时，正在尝试重连")
                self.handleUnexpectedClose("主机响应超时")
                return
            }
            let now = DispatchTime.now().uptimeNanoseconds / 1000
            var writer = ByteWriter()
            writer.u64(now)
            connection.send(MessageChannel.frame(.ping, writer.data))
        }
        ping.resume()
        pingTimer = ping

        statsTimer?.cancel()
        let stats = DispatchSource.makeTimerSource(queue: controlQueue)
        stats.schedule(deadline: .now() + 1, repeating: 1)
        stats.setEventHandler { [weak self] in
            self?.emitStats()
        }
        stats.resume()
        statsTimer = stats
    }

    private func emitStats() {
        guard state == .connected else { return }
        var snapshot = ClientStats()
        snapshot.decodeFPS = Double(decodedFrames.take())
        snapshot.receivedMbps = Double(receivedBytes.take()) * 8 / 1_000_000
        snapshot.rttMs = lastRTT
        snapshot.droppedFrames = Int(droppedFrames.current())
        snapshot.audioPacketsPerSecond = Double(audioFrames.take())
        snapshot.audioPlayedFramesPerSecond = Double(audioPlayedFrames.take())
        if let format = videoFormat {
            snapshot.width = format.width
            snapshot.height = format.height
            snapshot.codec = format.codecLabel
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.clientService(self, didUpdateStats: snapshot)
        }
    }

    private func setupClipboard() {
        clipboard?.stop()
        let sync = ClipboardSync()
        sync.isEnabled = hostClipboardEnabled && clientClipboardEnabled
        sync.onLocalContent = { [weak self] content in
            self?.applyLocalClipboardContent(content)
        }
        sync.start()
        clipboard = sync
    }

    private func connectFileChannel() {
        let host = hostAddress
        let port = hostFilePort
        let token = fileToken
        let generation = connectionGeneration
        fileChannelReady = false
        log("正在连接文件通道 \(host):\(port)")
        DispatchQueue.global(qos: .utility).async { [weak self] in
            do {
                let connection = try TCPClient.connect(host: host, port: port)
                self?.controlQueue.async { [weak self, connection] in
                    guard let self else { connection.close(); return }
                    guard generation == self.connectionGeneration, self.state == .connected else {
                        connection.close()
                        return
                    }
                    let channel = MessageChannel()
                    self.fileConnection?.close()
                    self.fileConnection = connection
                    self.fileChannel = channel
                    channel.onMessage = { [weak self, weak connection] message in
                        guard let self else { return }
                        if message.type == .fileReady {
                            self.controlQueue.async {
                                guard self.fileConnection === connection else { return }
                                self.fileChannelReady = true
                                self.log("文件通道已就绪")
                            }
                        } else {
                            self.controlQueue.async { self.handleFileMessage(message) }
                        }
                    }
                    channel.onProtocolError = { [weak connection] _ in connection?.close() }
                    connection.onData = { data in channel.append(data) }
                    connection.onClose = { [weak self, weak connection] _ in
                        self?.controlQueue.async {
                            guard let self, let connection else { return }
                            if self.fileConnection === connection {
                                self.fileReceiver.cancelAll()
                                self.fileConnection = nil
                                self.fileChannel = nil
                                self.fileChannelReady = false
                            }
                        }
                    }
                    connection.start()
                    var writer = ByteWriter()
                    writer.u64(token)
                    connection.send(MessageChannel.frame(.fileHello, writer.data))
                    self.log("文件通道已建立")

                    self.controlQueue.asyncAfter(deadline: .now() + 6) { [weak self, weak connection] in
                        guard let self, let connection,
                              self.fileConnection === connection,
                              !self.fileChannelReady else { return }
                        self.fileChannelRetries += 1
                        if self.fileChannelRetries > 2 {
                            self.log("文件通道认证失败，已停止重试")
                            connection.close()
                            return
                        }
                        self.log("文件通道未确认，正在重连（第 \(self.fileChannelRetries) 次）")
                        connection.close()
                        self.fileConnection = nil
                        self.fileChannel = nil
                        self.fileChannelReady = false
                        if self.state == .connected {
                            self.controlQueue.asyncAfter(deadline: .now() + 0.5) {
                                self.connectFileChannel()
                            }
                        }
                    }
                }
            } catch {
                self?.controlQueue.async { [weak self] in
                    guard let self, generation == self.connectionGeneration else { return }
                    self.log("文件通道连接失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private func handleClipboardMessage(_ message: Message) {
        guard hostClipboardEnabled, clientClipboardEnabled,
              let content = ClipboardPayload.decode(message.payload) else { return }
        clipboard?.apply(content)
        let summary = clipboardSummary(content)
        log("已同步主机剪贴板\(summary)")
        DispatchQueue.main.async {
            self.delegate?.clientService(self, didReceiveClipboard: summary)
        }
    }

    private func handleFileMessage(_ message: Message) {
        switch message.type {
        case .clipboard:
            handleClipboardMessage(message)
        case .fileBegin:
            guard let (id, name, size) = TransferPayload.decodeBegin(message.payload) else { return }
            log("开始接收文件 \(name)")
            fileReceiver.begin(id: id, name: name, size: size)
        case .fileChunk:
            guard let (id, data) = TransferPayload.decodeChunk(message.payload),
                  data.count <= 128 * 1024 else { return }
            fileReceiver.chunk(id: id, data: data)
        case .fileEnd:
            guard let id = TransferPayload.id(message.payload) else { return }
            fileReceiver.end(id: id)
        case .fileCancel:
            guard let id = TransferPayload.id(message.payload) else { return }
            fileSender.cancel(id: id)
            fileReceiver.cancel(id: id)
        default:
            break
        }
    }

    // MARK: - Video packets

    private func handleVideoPacket(_ data: Data) {
        guard videoToken != 0,
              let (header, payload) = VideoPacketHeader.decode(data),
              header.token == videoToken else { return }
        guard payload.count <= Self.maxVideoChunkPayload,
              header.ptsMicros <= UInt64(Int64.max) else { return }
        guard header.chunkCount > 0, Int(header.chunkCount) <= 8_192 else { return }
        receivedBytes.add(UInt64(data.count))

        // Discard late chunks belonging to frames older than what we already decoded.
        if lastDeliveredFrameID != 0 {
            let delta = header.frameID &- lastDeliveredFrameID
            if delta == 0 || delta > Self.maxVideoForwardDelta { return }
        }

        if let existing = pendingVideo[header.frameID], existing.chunks.count != Int(header.chunkCount) {
            pendingVideo.removeValue(forKey: header.frameID)
        }
        var frame: PendingVideoFrame
        if let existing = pendingVideo[header.frameID] {
            frame = existing
        } else {
            frame = PendingVideoFrame(
                chunks: [Data?](repeating: nil, count: Int(header.chunkCount)),
                keyframe: header.keyframe,
                pts: header.ptsMicros,
                received: 0,
                bytes: 0,
                createdAt: Date()
            )
        }
        let index = Int(header.chunkIndex)
        guard index < frame.chunks.count else { return }
        if frame.chunks[index] == nil {
            if frame.bytes + payload.count > Self.maxVideoFrameBytes {
                pendingVideo.removeValue(forKey: header.frameID)
                droppedFrames.add()
                requestIDR()
                return
            }
            frame.chunks[index] = payload
            frame.received += 1
            frame.bytes += payload.count
        }
        if frame.received == frame.chunks.count {
            pendingVideo.removeValue(forKey: header.frameID)
            deliverVideoFrame(frame, frameID: header.frameID)
        } else {
            pendingVideo[header.frameID] = frame
        }
        let now = CFAbsoluteTimeGetCurrent()
        if pendingVideo.count > 16 || now - lastTrimTime > 0.05 {
            lastTrimTime = now
            trimPendingVideoIfNeeded()
        }
    }

    private func deliverVideoFrame(_ frame: PendingVideoFrame, frameID: UInt32) {
        guard let decoder else {
            requestIDR()
            return
        }
        if lastDeliveredFrameID != 0 {
            let delta = frameID &- lastDeliveredFrameID
            if delta == 0 || delta > Self.maxVideoForwardDelta { return }
            if delta > 1 {
                // Whole frames were lost (not just fragments). Count the gap;
                // a non-keyframe cannot repair the reference chain.
                droppedFrames.add()
                if !frame.keyframe {
                    haveKeyframe = false
                    requestIDR()
                    return
                }
            }
        }
        if !haveKeyframe {
            guard frame.keyframe else {
                requestIDR()
                return
            }
            haveKeyframe = true
        }
        // Drop any older incomplete frames that were superseded by this frame.
        if !pendingVideo.isEmpty {
            var superseded: [UInt32] = []
            for id in pendingVideo.keys {
                let delta = frameID &- id
                if delta > 0 && delta <= 0x7FFF_FFFF {
                    superseded.append(id)
                }
            }
            if !superseded.isEmpty {
                for id in superseded {
                    pendingVideo.removeValue(forKey: id)
                    droppedFrames.add()
                }
                if !frame.keyframe {
                    requestIDR()
                }
            }
        }
        var totalSize = 0
        for chunk in frame.chunks {
            guard let chunk else { return }
            totalSize += chunk.count
        }
        guard frame.pts <= UInt64(Int64.max) else {
            droppedFrames.add()
            requestIDR()
            return
        }
        var data = Data(capacity: totalSize)
        for chunk in frame.chunks {
            if let chunk { data.append(chunk) }
        }
        lastDeliveredFrameID = frameID
        decoder.decode(data: data, ptsMicros: Int64(frame.pts), keyframe: frame.keyframe)
    }

    private func trimPendingVideoIfNeeded() {
        guard !pendingVideo.isEmpty else { return }
        let now = Date()
        var toRemove: [UInt32] = []
        for (id, frame) in pendingVideo {
            if now.timeIntervalSince(frame.createdAt) > 0.25 {
                toRemove.append(id)
            }
        }
        if pendingVideo.count > 24 {
            let sorted = pendingVideo.sorted { $0.value.createdAt < $1.value.createdAt }
            for entry in sorted.prefix(pendingVideo.count - 16) {
                toRemove.append(entry.key)
            }
        }
        let totalBytes = pendingVideo.values.reduce(0) { $0 + $1.bytes }
        if totalBytes > Self.maxPendingVideoBytes {
            let sorted = pendingVideo.sorted { $0.value.createdAt < $1.value.createdAt }
            var running = totalBytes
            for entry in sorted {
                guard running > Self.maxPendingVideoBytes else { break }
                toRemove.append(entry.key)
                running -= entry.value.bytes
            }
        }
        if !toRemove.isEmpty {
            for id in Set(toRemove) {
                pendingVideo.removeValue(forKey: id)
                droppedFrames.add()
            }
            requestIDR()
        }
    }

    private func requestIDR() {
        // Serialize the throttle and connection access on the control queue;
        // this method is called from the video queue on decode errors/drops.
        controlQueue.async { [weak self] in
            guard let self else { return }
            let now = CFAbsoluteTimeGetCurrent()
            guard now - self.lastIDRRequest > 0.4 else { return }
            self.lastIDRRequest = now
            self.controlConnection?.send(MessageChannel.frame(.requestIDR))
        }
    }

    private func handleDecodedFrame(_ imageBuffer: CVImageBuffer, pts: Int64, decoder: VideoDecoder) {
        decodedFrames.add()
        guard let sampleBuffer = decoder.makeDisplaySampleBuffer(imageBuffer: imageBuffer, ptsMicros: pts) else {
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.clientService(self, didDecodeFrame: sampleBuffer, ptsMicros: pts)
        }
    }

    // MARK: - Audio packets

    private func handleAudioPacket(_ data: Data) {
        guard audioToken != 0, audioEnabledOnAudioQueue,
              let (header, payload) = AudioPacketHeader.decode(data),
              header.token == audioToken else { return }
        guard payload.count <= Self.maxAudioChunkPayload,
              header.chunkCount > 0, header.chunkCount <= 256,
              header.frames > 0, header.frames <= 48_000,
              Int(header.frames) * 8 <= Self.maxAudioFrameBytes else { return }
        if lastDeliveredAudioSeq != 0 {
            let delta = header.seq &- lastDeliveredAudioSeq
            if delta == 0 || delta > 0x7FFF_FFFF { return }
        }
        let key = header.seq
        var frame: PendingAudioFrame
        if let existing = pendingAudio[key], existing.chunks.count != Int(header.chunkCount) {
            pendingAudio.removeValue(forKey: key)
        }
        if let existing = pendingAudio[key] {
            frame = existing
        } else {
            frame = PendingAudioFrame(
                chunks: [Data?](repeating: nil, count: Int(header.chunkCount)),
                frames: Int(header.frames),
                received: 0,
                bytes: 0,
                createdAt: Date()
            )
        }
        let index = Int(header.chunkIndex)
        guard index < frame.chunks.count else { return }
        if frame.chunks[index] == nil {
            if frame.bytes + payload.count > Self.maxAudioFrameBytes {
                pendingAudio.removeValue(forKey: key)
                return
            }
            frame.chunks[index] = payload
            frame.received += 1
            frame.bytes += payload.count
        }
        if frame.received == frame.chunks.count {
            pendingAudio.removeValue(forKey: key)
            let ordered = frame.chunks.compactMap { $0 }
            guard ordered.count == frame.chunks.count else { return }
            var audioData = Data(capacity: ordered.reduce(0) { $0 + $1.count })
            for chunk in ordered { audioData.append(chunk) }
            guard audioData.count == frame.frames * 8 else { return }
            lastDeliveredAudioSeq = header.seq
            audioFrames.add()
            ensureAudioPlayer()
            audioPlayer?.enqueue(payload: audioData, frames: frame.frames)
        } else {
            pendingAudio[key] = frame
        }
        let now = Date()
        if pendingAudio.count > 32 {
            let sorted = pendingAudio.sorted { $0.value.createdAt < $1.value.createdAt }
            for entry in sorted.prefix(pendingAudio.count - 16) {
                pendingAudio.removeValue(forKey: entry.key)
            }
        }
        let totalBytes = pendingAudio.values.reduce(0) { $0 + $1.bytes }
        if totalBytes > Self.maxPendingAudioBytes {
            let sorted = pendingAudio.sorted { $0.value.createdAt < $1.value.createdAt }
            var running = totalBytes
            for entry in sorted {
                guard running > Self.maxPendingAudioBytes else { break }
                pendingAudio.removeValue(forKey: entry.key)
                running -= entry.value.bytes
            }
        }
        let stale = pendingAudio.filter { now.timeIntervalSince($0.value.createdAt) > Self.maxAudioFrameAge }
        for key in stale.keys { pendingAudio.removeValue(forKey: key) }
    }

    private func ensureAudioPlayer() {
        guard audioPlayer == nil else { return }
        let player = AudioPlayer()
        player.isMuted = audioMuted
        player.volume = audioVolume
        player.frameCounter = audioPlayedFrames
        audioPlayer = player
    }

    // MARK: - Teardown

    private func fail(_ message: String, allowRetry: Bool = false) {
        state = .failed(message)
        log(message)
        teardownConnections()
        if allowRetry {
            scheduleReconnect()
        }
    }

    private func scheduleReconnect() {
        guard autoReconnectEnabled, !manualDisconnect else { return }
        reconnectAttempt += 1
        let delay = min(pow(2.0, Double(reconnectAttempt - 1)), 8.0)
        log("将在 \(Int(delay)) 秒后自动重连（第 \(reconnectAttempt) 次，持续重试）")
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.manualDisconnect else { return }
            self.beginConnection(
                host: self.hostAddress, password: self.sessionPassword,
                controlPort: self.hostControlPort, filePort: self.hostFilePort
            )
        }
        reconnectWorkItem = item
        controlQueue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func handleUnexpectedClose(_ reason: String?) {
        switch state {
        case .connected, .connecting, .authenticating:
            fail("与主机的连接已断开\(reason.map { "：\($0)" } ?? "")", allowRetry: true)
        default:
            break
        }
    }

    private func startVideoTrimTimer() {
        videoTrimTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: videoQueue)
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
        timer.setEventHandler { [weak self] in
            self?.trimPendingVideoIfNeeded()
        }
        timer.resume()
        videoTrimTimer = timer
    }

    private func stopVideoTrimTimer() {
        videoTrimTimer?.cancel()
        videoTrimTimer = nil
    }

    private func teardownConnections() {
        connectionGeneration &+= 1
        handshakeTimeout?.cancel()
        handshakeTimeout = nil
        handshakeState = .idle
        stopVideoTrimTimer()
        pingTimer?.cancel(); pingTimer = nil
        statsTimer?.cancel(); statsTimer = nil
        clipboard?.stop(); clipboard = nil
        fileReceiver.cancelAll()
        fileConnection?.close(); fileConnection = nil
        fileChannel = nil
        fileChannelReady = false
        controlConnection?.close(); controlConnection = nil
        controlChannel = nil
        videoUDP?.close(); videoUDP = nil
        audioUDP?.close(); audioUDP = nil
        videoQueue.sync {
            decoder?.invalidate()
            decoder = nil
            haveKeyframe = false
            pendingVideo.removeAll()
            videoToken = 0
        }
        audioQueue.sync {
            audioPlayer?.stop()
            audioPlayer = nil
            pendingAudio.removeAll()
            audioToken = 0
        }
        fileToken = 0
        pendingSalt = nil
        handshakeState = .idle
        videoFormat = nil
        displays = []
        activeDisplayID = nil
        lastRTT = 0
        receivedBytes.take()
        decodedFrames.take()
        droppedFrames.take()
        audioFrames.take()
        audioPlayedFrames.take()
    }

    private func log(_ message: String) {
        print("[CLIENT] \(message)")
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.clientService(self, didLog: message)
        }
    }
}
