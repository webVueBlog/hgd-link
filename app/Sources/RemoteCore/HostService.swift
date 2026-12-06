import Foundation
import AppKit
import CoreGraphics
import CoreMedia

public struct HostSettings: Sendable, Equatable {
    public var quality: QualityPreset
    public var fps: Int
    public var audioEnabled: Bool
    public var clipboardEnabled: Bool
    public var allowIncomingFiles: Bool
    public var preferredDisplayID: CGDirectDisplayID?
    public var codecPreference: CodecPreference

    public init(quality: QualityPreset = .high, fps: Int = 60,
                audioEnabled: Bool = true, clipboardEnabled: Bool = true,
                allowIncomingFiles: Bool = true,
                preferredDisplayID: CGDirectDisplayID? = nil,
                codecPreference: CodecPreference = .automatic) {
        self.quality = quality
        self.fps = fps
        self.audioEnabled = audioEnabled
        self.clipboardEnabled = clipboardEnabled
        self.allowIncomingFiles = allowIncomingFiles
        self.preferredDisplayID = preferredDisplayID
        self.codecPreference = codecPreference
    }
}

public enum HostState: Equatable {
    case stopped
    case starting
    case waiting
    case connected(client: String)
    case failed(String)
}

public protocol HostServiceDelegate: AnyObject {
    func hostService(_ service: HostService, didChangeState state: HostState)
    func hostService(_ service: HostService, didUpdateStats stats: HostStats)
    func hostService(_ service: HostService, didUpdateDisplays displays: [DisplayInfo])
    func hostService(_ service: HostService, didLog message: String)
    func hostService(_ service: HostService, didUpdateTransfer progress: TransferProgress)
    func hostService(_ service: HostService, didReceiveClipboard text: String)
}

private final class HostClientSession {
    let connection: TCPConnection
    let channel = MessageChannel()
    let salt: Data = Auth.randomBytes(32)
    var name = "未知设备"
    var videoPort: UInt16 = 0
    var audioPort: UInt16 = 0
    var protocolVersion: UInt16 = 1
    var token: UInt64 = 0
    var videoToken: UInt64 = 0
    var audioToken: UInt64 = 0
    var fileToken: UInt64 = 0
    var authenticated = false
    var lastActivityAt = Date()

    init(connection: TCPConnection) {
        self.connection = connection
    }
}

private struct HostVideoContext {
    let generation: Int
    let token: UInt64
    let destination: sockaddr_in
    let controlConnection: TCPConnection
}

private struct HostAudioContext {
    let token: UInt64
    let destination: sockaddr_in
}

final class LockedCounter {
    private var value: UInt64 = 0
    private let lock = NSLock()

    func add(_ amount: UInt64 = 1) {
        guard amount != 0 else { return }
        lock.lock()
        value += amount
        lock.unlock()
    }

    @discardableResult
    func take() -> UInt64 {
        lock.lock()
        let current = value
        value = 0
        lock.unlock()
        return current
    }

    func current() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

public final class HostService {
    public static let controlPort: UInt16 = 17999
    public static let filePort: UInt16 = 18001
    public static let videoPort: UInt16 = 18000
    public static let audioPort: UInt16 = 18002

    public weak var delegate: HostServiceDelegate?

    public private(set) var state: HostState = .stopped {
        didSet {
            let snapshot = state
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.delegate?.hostService(self, didChangeState: snapshot)
            }
        }
    }

    public private(set) var settings: HostSettings
    /// Thread-safe snapshot for UI reads. Never call from `controlQueue`.
    public var settingsSnapshot: HostSettings {
        controlQueue.sync { settings }
    }
    public private(set) var password: String
    public private(set) var rotatedLegacyCode = false
    public private(set) var displays: [DisplayInfo] = []

    public var localAddresses: [String] { UDPChannel.localIPv4Addresses() }

    private let controlQueue = DispatchQueue(label: "hgd.host.control")
    private let videoQueue = DispatchQueue(label: "hgd.host.video")
    private let audioQueue = DispatchQueue(label: "hgd.host.audio")

    private var controlServer: TCPServer?
    private var fileServer: TCPServer?
    private var videoUDP: UDPChannel?
    private var audioUDP: UDPChannel?

    private var activeSession: HostClientSession?
    private var pendingSessions: [HostClientSession] = []
    private var fileConnection: TCPConnection?
    private var fileChannel: MessageChannel?
    /// Keeps accepted file connections alive until they authenticate;
    /// otherwise ARC may release them before the first read.
    private var pendingFileConnections: [TCPConnection] = []

    private var capture: CaptureEngine?
    private var captureRetryCount = 0
    private var encoder: VideoEncoder?
    private var audioEncoder: AudioCaptureEncoder?
    private var injector: InputInjector?
    private var clipboard: ClipboardSync?
    private var fileReceiver: FileReceiver?
    private let fileSender = FileSender()

    private var statsTimer: DispatchSourceTimer?
    private var isRunning = false
    private var currentDisplayID: CGDirectDisplayID?
    private var userActivity: NSObjectProtocol?
    private var waitingActivity: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?

    private struct AuthFailureRecord {
        var count: Int
        var firstAt: Date
    }
    private var authFailures: [String: AuthFailureRecord] = [:]
    private var secureInputNotified = false

    private var transferCounter: UInt32 = UInt32.random(in: 1...(UInt32.max / 2))

    // Video pipeline state — only touched on videoQueue.
    private var videoContext: HostVideoContext?
    private var videoReadyFlag = false
    private var formatSentFlag = false
    private var cachedKeyframe: EncodedVideoFrame?
    private var cachedKeyframeAt: CFAbsoluteTime = 0
    private var awaitingFreshIDR = true
    private var frameCounter: UInt32 = 0
    private var pipelineGeneration = 0
    private let simulatedFrameDropEvery: Int =
        max(0, Int(ProcessInfo.processInfo.environment["HGD_TEST_DROP_FRAMES"] ?? "") ?? 0)
    private var transmittedFrameCount: UInt64 = 0
    private var videoPacketBuffer = [UInt8](repeating: 0, count: VideoPacketHeader.size + 1400)

    // Audio pipeline state — only touched on audioQueue.
    private var audioContext: HostAudioContext?
    private var audioReadyFlag = false
    private var nextAudioSequence: UInt32 = 0
    private var audioPacketBuffer = [UInt8](repeating: 0, count: AudioPacketHeader.size + 1400)

    private let capturedFrames = LockedCounter()
    private let sentBytes = LockedCounter()
    private let droppedFrames = LockedCounter()

    private static let passwordDefaultsKey = "hgd.host.password"

    public init(settings: HostSettings = HostSettings()) {
        self.settings = settings
        if let forced = ProcessInfo.processInfo.environment["HGD_PASSWORD"], forced.count >= 4 {
            self.password = forced
        } else if let saved = HostCredentialStore.load(), (4...128).contains(saved.count) {
            self.password = saved
        } else if let legacy = UserDefaults.standard.string(forKey: Self.passwordDefaultsKey),
                  (4...12).contains(legacy.count) {
            // One-time migration from v1.1's plaintext UserDefaults storage.
            // A legacy short code is replaced (not migrated as-is): keeping a
            // 6-digit verifier would keep the offline-cracking risk forever.
            let generated = Auth.randomPassword()
            if HostCredentialStore.save(generated) {
                self.password = generated
                self.rotatedLegacyCode = true
                UserDefaults.standard.removeObject(forKey: Self.passwordDefaultsKey)
            } else {
                self.password = legacy
            }
        } else {
            let generated = Auth.randomPassword()
            self.password = generated
            HostCredentialStore.save(generated)
            UserDefaults.standard.removeObject(forKey: Self.passwordDefaultsKey)
        }
        fileReceiver = FileReceiver()
        fileReceiver?.onProgress = { [weak self] progress in
            guard let self else { return }
            DispatchQueue.main.async { self.delegate?.hostService(self, didUpdateTransfer: progress) }
        }
        fileReceiver?.onCompleted = { [weak self] name, url in
            guard let self else { return }
            self.log("已接收文件：\(name)")
            DispatchQueue.main.async {
                self.delegate?.hostService(self, didLog: "已接收文件 \(name)，保存在 \(url.deletingLastPathComponent().path)")
            }
        }
        fileSender.onProgress = { [weak self] progress in
            guard let self else { return }
            DispatchQueue.main.async { self.delegate?.hostService(self, didUpdateTransfer: progress) }
        }
        fileSender.onFinished = { [weak self] name in
            guard let self else { return }
            self.controlQueue.async { self.log("文件已发送：\(name)") }
        }
        fileSender.onFailed = { [weak self] message in
            guard let self else { return }
            self.controlQueue.async { self.log("发送文件失败：\(message)") }
        }
    }

    // MARK: - Lifecycle

    public func start() throws {
        let initialDisplays = DisplayInfo.queryAll()
        try controlQueue.sync {
            guard !isRunning else { return }
            state = .starting
            authFailures.removeAll()
            displays = initialDisplays
            notifyDisplays()

            if let screenObserver {
                NotificationCenter.default.removeObserver(screenObserver)
            }
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.refreshDisplaysOnMain()
            }

            var control: TCPServer?
            var file: TCPServer?
            var video: UDPChannel?
            var audio: UDPChannel?
            do {
                control = try TCPServer(port: Self.controlPort)
                file = try TCPServer(port: Self.filePort)
                video = try UDPChannel(port: Self.videoPort, receiveBufferSize: 2 * 1024 * 1024)
                audio = try UDPChannel(port: Self.audioPort, receiveBufferSize: 2 * 1024 * 1024)
            } catch {
                control?.stop()
                file?.stop()
                video?.close()
                audio?.close()
                if let screenObserver {
                    NotificationCenter.default.removeObserver(screenObserver)
                    self.screenObserver = nil
                }
                state = .failed(error.localizedDescription)
                throw error
            }

            control!.onAccept = { [weak self] connection in
                self?.acceptControl(connection)
            }
            file!.onAccept = { [weak self] connection in
                self?.acceptFile(connection)
            }
            controlServer = control
            fileServer = file
            videoUDP = video
            audioUDP = audio
            isRunning = true

            control!.start()
            file!.start()
            startStatsTimer()

            state = .waiting
            beginWaitingKeepAwake()
            log("主机已就绪，控制端口 \(Self.controlPort)，视频端口 \(Self.videoPort)")
        }
    }

    public func stop() {
        controlQueue.async { [weak self] in
            guard let self, self.isRunning else { return }
            self.isRunning = false
            self.stopPipeline()
            self.controlServer?.stop(); self.controlServer = nil
            self.fileServer?.stop(); self.fileServer = nil
            self.videoUDP?.close(); self.videoUDP = nil
            self.audioUDP?.close(); self.audioUDP = nil
            self.statsTimer?.cancel(); self.statsTimer = nil
            self.clipboard?.stop(); self.clipboard = nil
            self.injector?.releaseAll(); self.injector = nil
            self.fileReceiver?.cancelAll()
            self.endKeepAwake()
            for pending in self.pendingFileConnections { pending.close() }
            self.pendingFileConnections.removeAll()
            self.fileConnection?.close(); self.fileConnection = nil
            self.fileChannel = nil
            self.activeSession?.connection.close(); self.activeSession = nil
            for pending in self.pendingSessions {
                pending.connection.close()
            }
            self.pendingSessions.removeAll()
            self.currentDisplayID = nil
            self.endWaitingKeepAwake()
            if let screenObserver = self.screenObserver {
                NotificationCenter.default.removeObserver(screenObserver)
                self.screenObserver = nil
            }
            self.state = .stopped
            self.log("主机已停止")
        }
    }

    /// Disconnects the currently connected client while keeping the host running.
    public func disconnectClient(reason: String = "主机已主动断开当前连接") {
        controlQueue.async { [weak self] in
            guard let self, let session = self.activeSession else { return }
            var noticeWriter = ByteWriter()
            noticeWriter.string(reason)
            session.connection.send(MessageChannel.frame(.notice, noticeWriter.data))
            session.connection.send(MessageChannel.frame(.kicked))
            self.teardownActiveSession(session, closeAfterDrain: true, reason: reason)
        }
    }

    public func update(settings newSettings: HostSettings) {
        controlQueue.async { [weak self] in
            guard let self else { return }
            let previous = self.settings
            self.settings = newSettings
            self.clipboard?.isEnabled = newSettings.clipboardEnabled
            guard self.activeSession != nil else { return }
            if previous.audioEnabled != newSettings.audioEnabled {
                var writer = ByteWriter()
                writer.u8(newSettings.audioEnabled ? 1 : 0)
                self.activeSession?.connection.send(MessageChannel.frame(.audioConfig, writer.data))
            }
            let needsRestart = previous.quality != newSettings.quality
                || previous.fps != newSettings.fps
                || previous.audioEnabled != newSettings.audioEnabled
                || previous.preferredDisplayID != newSettings.preferredDisplayID
                || previous.codecPreference != newSettings.codecPreference
            if needsRestart {
                let target = newSettings.preferredDisplayID
                    ?? self.currentDisplayID
                    ?? self.displays.first?.id
                    ?? CGMainDisplayID()
                self.startPipeline(
                    displayID: target,
                    videoDestination: self.currentDestination(),
                    audioDestination: self.currentAudioDestination()
                )
            }
        }
    }

    public func refreshDisplays() {
        if Thread.isMainThread {
            refreshDisplaysOnMain()
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.refreshDisplaysOnMain()
            }
        }
    }

    private func refreshDisplaysOnMain() {
        let snapshot = DisplayInfo.queryAll()
        controlQueue.async { [weak self] in
            guard let self else { return }
            self.displays = snapshot
            self.notifyDisplays()
            guard !snapshot.isEmpty, let session = self.activeSession else { return }
            session.connection.send(MessageChannel.frame(.displayList, DisplayInfo.encodeList(snapshot)))
            if let current = self.currentDisplayID,
               !snapshot.contains(where: { $0.id == current }) {
                let target = snapshot.first(where: { $0.isMain })?.id ?? snapshot[0].id
                self.sendNotice("共享的显示器已断开，已自动切换到其他显示器")
                self.startPipeline(
                    displayID: target,
                    videoDestination: self.currentDestination(),
                    audioDestination: self.currentAudioDestination()
                )
            }
        }
    }

    @discardableResult
    public func regeneratePassword() -> String {
        controlQueue.sync {
            let generated = Auth.randomPassword()
            password = generated
            HostCredentialStore.save(generated)
            UserDefaults.standard.removeObject(forKey: Self.passwordDefaultsKey)
            return generated
        }
    }

    public var currentPassword: String {
        controlQueue.sync { password }
    }

    /// Switch the shared display on demand (host-side picker).
    /// Sends clipboard content directly to the connected client.
    /// Used by the host clipboard monitor and by automated tests.
    public func sendClipboardContent(_ content: ClipboardContent) {
        controlQueue.async { [weak self] in
            self?.sendClipboardLocked(content)
        }
    }

    private func sendClipboardLocked(_ content: ClipboardContent) {
        guard let session = activeSession, session.authenticated, settings.clipboardEnabled else { return }
        let payload = ClipboardPayload.encode(content)
        let frame = MessageChannel.frame(.clipboard, payload)
        // Keep large clipboard images off the control channel; otherwise a
        // 12 MB image would queue ahead of mouse/keyboard events.
        if let fileConnection, !fileConnection.isClosed {
            fileConnection.send(frame)
        } else {
            session.connection.send(frame)
        }
    }

    public func selectDisplay(_ displayID: CGDirectDisplayID) {
        controlQueue.async { [weak self] in
            guard let self, self.isRunning else { return }
            guard self.displays.contains(where: { $0.id == displayID }) else { return }
            self.startPipeline(
                displayID: displayID,
                videoDestination: self.currentDestination(),
                audioDestination: self.currentAudioDestination()
            )
        }
    }

    /// Restarts the capture pipeline in place, keeping the session and code.
    /// Used after the user grants Screen Recording while already connected.
    public func restartCapture() {
        controlQueue.async { [weak self] in
            guard let self, self.isRunning, self.activeSession != nil else { return }
            let target = self.currentDisplayID
                ?? self.displays.first(where: { $0.isMain })?.id
                ?? self.displays.first?.id
                ?? CGMainDisplayID()
            self.log("权限状态已变化，正在重启画面采集")
            self.startPipeline(
                displayID: target,
                videoDestination: self.currentDestination(),
                audioDestination: self.currentAudioDestination()
            )
        }
    }

    public func cancelTransfer(id: UInt32) {
        controlQueue.async { [weak self] in
            guard let self else { return }
            var writer = ByteWriter()
            writer.u32(id)
            self.fileConnection?.send(MessageChannel.frame(.fileCancel, writer.data))
            self.fileSender.cancel(id: id)
            self.fileReceiver?.cancel(id: id)
        }
    }

    /// Sends a local file to the connected client.
    public func sendFile(url: URL, completion: ((Bool) -> Void)? = nil) {
        controlQueue.async { [weak self] in
            guard let self else { return }
            guard let connection = self.fileConnection, !connection.isClosed else {
                self.log("文件通道未就绪，请确认控制端已连接")
                DispatchQueue.main.async {
                    self.delegate?.hostService(self, didLog: "文件通道未就绪")
                    completion?(false)
                }
                return
            }
            self.transferCounter &+= 1
            self.fileSender.send(url: url, id: self.transferCounter, over: connection)
            DispatchQueue.main.async { completion?(true) }
        }
    }

    // MARK: - Control connection

    private func acceptControl(_ connection: TCPConnection) {
        controlQueue.async { [weak self, connection] in
            guard let self else { connection.close(); return }
            guard self.isRunning else { connection.close(); return }
            if self.isAuthThrottled(connection.peerHost) {
                self.sendAuthFailure(connection, reason: "尝试过于频繁，请 1 分钟后再试")
                return
            }
            // Limit concurrent unauthenticated handshakes to avoid resource exhaustion.
            while self.pendingSessions.count >= 8 {
                let oldest = self.pendingSessions.removeFirst()
                oldest.connection.close(reason: "连接排队超时")
            }

            let session = HostClientSession(connection: connection)
            self.pendingSessions.append(session)
            session.channel.onMessage = { [weak self, weak session] message in
                guard let self, let session else { return }
                self.controlQueue.async { self.handleControlMessage(message, session: session) }
            }
            session.channel.onProtocolError = { [weak connection] _ in
                connection?.close()
            }
            connection.onData = { [weak session] data in
                session?.channel.append(data)
            }
            connection.onClose = { [weak self, weak session] reason in
                guard let self, let session else { return }
                self.controlQueue.async { self.controlConnectionClosed(session, reason: reason) }
            }
            connection.start()

            // The challenge is sent after `hello`, so the host knows whether
            // the client understands protocol v2 (host proof). Sending it
            // before the hello would force every peer to v1.
            self.log("收到来自 \(connection.peerHost) 的连接")

            self.controlQueue.asyncAfter(deadline: .now() + 10) { [weak self, weak session] in
                guard let self, let session,
                      self.pendingSessions.contains(where: { $0 === session }),
                      !session.authenticated else { return }
                self.log("连接认证超时，已断开")
                session.connection.close(reason: "认证超时")
            }
        }
    }

    private func sendAuthFailure(_ connection: TCPConnection, reason: String) {
        var writer = ByteWriter()
        writer.u8(0)
        writer.string(reason)
        connection.send(MessageChannel.frame(.authResult, writer.data))
        connection.closeWhenDrained()
        log("拒绝连接：\(reason)")
    }

    private func handleControlMessage(_ message: Message, session: HostClientSession) {
        switch message.type {
        case .hello:
            guard !session.authenticated else { return }
            var reader = ByteReader(message.payload)
            guard let version = reader.u16(), version == 1 || version == 2 else {
                sendAuthFailure(session.connection, reason: "协议版本不匹配")
                return
            }
            guard let name = reader.string(maxLength: 256),
                  let videoPort = reader.u16(),
                  let audioPort = reader.u16() else {
                session.connection.close()
                return
            }
            session.protocolVersion = version
            session.name = name.isEmpty ? "未知设备" : name
            session.videoPort = videoPort
            session.audioPort = audioPort

            var challenge = ByteWriter()
            challenge.blob(session.salt)
            challenge.string(Host.current().localizedName ?? "Mac")
            challenge.u16(version)
            session.connection.send(MessageChannel.frame(.authChallenge, challenge.data))

        case .authResponse:
            guard pendingSessions.contains(where: { $0 === session }), !session.authenticated else { return }
            guard session.videoPort != 0, session.audioPort != 0 else {
                sendAuthFailure(session.connection, reason: "握手顺序错误")
                return
            }
            let response = message.payload
            guard response.count == 32 else {
                sendAuthFailure(session.connection, reason: "认证数据无效")
                return
            }
            let expected = Auth.hmac(password: password, salt: session.salt)
            guard Auth.constantTimeEqual(expected, response) else {
                recordAuthFailure(session.connection.peerHost)
                sendAuthFailure(session.connection, reason: "连接码错误")
                return
            }
            authFailures.removeValue(forKey: session.connection.peerHost)
            authenticate(session)

        default:
            guard session === activeSession, session.authenticated else { return }
            handleAuthenticatedMessage(message, session: session)
        }
    }

    private func authenticate(_ session: HostClientSession) {
        guard let videoDestination = UDPChannel.address(host: session.connection.peerHost, port: session.videoPort),
              let audioDestination = UDPChannel.address(host: session.connection.peerHost, port: session.audioPort) else {
            sendAuthFailure(session.connection, reason: "无法确定控制端网络地址")
            return
        }

        pendingSessions.removeAll { $0 === session }

        // If another client is currently connected (or left a stale session),
        // cleanly hand over control to the newly authenticated client.
        if let previous = activeSession, previous !== session {
            let notice = "当前连接已被新设备（\(session.name)）接管"
            var noticeWriter = ByteWriter()
            noticeWriter.string(notice)
            previous.connection.send(MessageChannel.frame(.notice, noticeWriter.data))
            previous.connection.send(MessageChannel.frame(.kicked))
            teardownActiveSession(previous, closeAfterDrain: true, reason: notice, updateStateToWaiting: false)
        }

        activeSession = session
        session.authenticated = true
        session.lastActivityAt = Date()
        secureInputNotified = false
        audioQueue.sync { nextAudioSequence = 0 }
        session.token = Auth.randomToken()
        if session.protocolVersion >= 2 {
            session.videoToken = Auth.randomToken()
            session.audioToken = Auth.randomToken()
            session.fileToken = Auth.randomToken()
        } else {
            // v1 peers only understand one token.
            session.videoToken = session.token
            session.audioToken = session.token
            session.fileToken = session.token
        }

        // Reply with token, host info, settings and the display list.
        var writer = ByteWriter()
        writer.u8(1)
        writer.u64(session.token)
        writer.string(Host.current().localizedName ?? "Mac")
        writer.u8(settings.audioEnabled ? 1 : 0)
        writer.u8(settings.clipboardEnabled ? 1 : 0)
        writer.blob(DisplayInfo.encodeList(displays))
        if session.protocolVersion >= 2 {
            writer.u64(session.videoToken)
            writer.u64(session.audioToken)
            writer.u64(session.fileToken)
            writer.blob(Auth.hostProof(
                password: password,
                salt: session.salt,
                tokens: [session.token, session.videoToken, session.audioToken, session.fileToken]
            ))
        }
        session.connection.send(MessageChannel.frame(.authResult, writer.data))

        state = .connected(client: session.name)
        captureRetryCount = 0
        log("控制端 \(session.name) 已连接")
        beginKeepAwake()
        if !Permissions.hasAccessibility {
            sendNotice("主机未开启“辅助功能”权限，画面可正常查看，但鼠标键盘无法控制")
        }

        let clipboard = ClipboardSync()
        clipboard.isEnabled = settings.clipboardEnabled
        clipboard.onLocalContent = { [weak self] content in
            guard let self else { return }
            self.controlQueue.async {
                self.sendClipboardLocked(content)
            }
        }
        clipboard.start()
        self.clipboard = clipboard

        let target = settings.preferredDisplayID ?? displays.first?.id ?? CGMainDisplayID()
        startPipeline(displayID: target, videoDestination: videoDestination, audioDestination: audioDestination)
    }

    private func handleAuthenticatedMessage(_ message: Message, session: HostClientSession) {
        session.lastActivityAt = Date()
        switch message.type {
        case .input:
            guard message.payload.count <= 32 else { return }
            if let event = RemoteInputEvent.decode(message.payload) {
                injector?.handle(event)
            }

        case .selectDisplay:
            var reader = ByteReader(message.payload)
            guard let displayID = reader.u32() else { return }
            guard displays.contains(where: { $0.id == displayID }) else { return }
            settings.preferredDisplayID = displayID
            let target = CGDirectDisplayID(displayID)
            log("切换到显示器 \(displayID)")
            startPipeline(displayID: target, videoDestination: currentDestination(), audioDestination: currentAudioDestination())

        case .requestIDR:
            videoQueue.async { [weak self] in
                guard let self else { return }
                self.awaitingFreshIDR = true
                let age = CFAbsoluteTimeGetCurrent() - self.cachedKeyframeAt
                if self.formatSentFlag, self.cachedKeyframe != nil, age < 0.35 {
                    self.flushCachedKeyframe(force: true)
                }
            }
            encoder?.forceKeyframe()

        case .videoReady:
            videoQueue.async { [weak self] in
                guard let self else { return }
                self.videoReadyFlag = true
                self.awaitingFreshIDR = true
                self.flushCachedKeyframe()
            }
            encoder?.forceKeyframe()
            audioQueue.async { [weak self] in
                self?.audioReadyFlag = true
            }
            log("控制端已准备好接收画面")

        case .ping:
            guard message.payload.count == 8 else { return }
            var writer = ByteWriter()
            writer.raw(message.payload)
            session.connection.send(MessageChannel.frame(.pong, writer.data))

        case .clipboard:
            handleClipboardMessage(message)

        default:
            break
        }
    }

    private func currentDestination() -> sockaddr_in? {
        guard let session = activeSession else { return nil }
        return UDPChannel.address(host: session.connection.peerHost, port: session.videoPort)
    }

    private func currentAudioDestination() -> sockaddr_in? {
        guard let session = activeSession else { return nil }
        return UDPChannel.address(host: session.connection.peerHost, port: session.audioPort)
    }

    private func controlConnectionClosed(_ session: HostClientSession, reason: String?) {
        if let index = pendingSessions.firstIndex(where: { $0 === session }) {
            pendingSessions.remove(at: index)
            return
        }
        guard session === activeSession else { return }
        teardownActiveSession(session, closeAfterDrain: false, reason: reason, updateStateToWaiting: true)
    }

    private func teardownActiveSession(_ session: HostClientSession,
                                       closeAfterDrain: Bool,
                                       reason: String?,
                                       updateStateToWaiting: Bool = true) {
        guard session === activeSession else { return }
        activeSession = nil
        injector?.releaseAll()
        injector = nil
        endKeepAwake()
        fileReceiver?.cancelAll()
        for pending in pendingFileConnections { pending.close() }
        pendingFileConnections.removeAll()
        fileConnection?.close()
        fileConnection = nil
        fileChannel = nil
        clipboard?.stop()
        clipboard = nil
        stopPipeline()
        if closeAfterDrain {
            session.connection.closeWhenDrained()
        } else {
            session.connection.close()
        }
        if isRunning && updateStateToWaiting {
            state = .waiting
            log("控制端已断开\(reason.map { "：\($0)" } ?? "")")
        }
    }

    // MARK: - Video pipeline

    private func startPipeline(displayID: CGDirectDisplayID,
                               videoDestination: sockaddr_in?,
                               audioDestination: sockaddr_in?) {
        guard let session = activeSession,
              let videoDestination,
              let audioDestination,
              let display = displays.first(where: { $0.id == displayID }) ?? displays.first else {
            return
        }

        stopPipeline()

        currentDisplayID = display.id
        settings.preferredDisplayID = display.id
        if let injector {
            injector.reset(displayID: display.id)
        } else {
            injector = InputInjector(displayID: display.id)
        }
        injector?.onSecureInputBlocked = { [weak self] in
            guard let self else { return }
            self.controlQueue.async {
                guard !self.secureInputNotified else { return }
                self.secureInputNotified = true
                self.sendNotice("主机开启了安全输入（密码/安全输入框），键盘输入已暂停；鼠标仍可用。")
            }
        }

        var displayWriter = ByteWriter()
        displayWriter.u32(display.id)
        session.connection.send(MessageChannel.frame(.activeDisplay, displayWriter.data))

        let (width, height) = settings.quality.captureSize(
            pixelWidth: display.pixelWidth,
            pixelHeight: display.pixelHeight
        )
        let fps = settings.fps
        let qualityPreset = settings.quality
        let bitrate = qualityPreset.bitrate(fps: fps)
        let preferredCodec: VideoCodec = settings.codecPreference == .h264 ? .h264 : .hevc
        guard let encoder = VideoEncoder(width: width, height: height, fps: fps,
                                         bitrate: bitrate, preferredCodec: preferredCodec) else {
            log("无法创建视频编码器")
            return
        }
        self.encoder = encoder
        encoder.onError = { [weak self] message in
            guard let self else { return }
            self.controlQueue.async { self.log("编码器：\(message)") }
        }
        encoder.onDroppedFrame = { [weak self] in
            self?.droppedFrames.add()
        }

        pipelineGeneration &+= 1
        let generation = pipelineGeneration
        let videoToken = session.videoToken
        let audioToken = session.audioToken
        let controlConnection = session.connection
        videoQueue.sync {
            videoContext = HostVideoContext(
                generation: generation,
                token: videoToken,
                destination: videoDestination,
                controlConnection: controlConnection
            )
            videoReadyFlag = false
            formatSentFlag = false
            cachedKeyframe = nil
            cachedKeyframeAt = 0
            awaitingFreshIDR = true
            frameCounter = 0
        }

        encoder.onParameterSets = { [weak self] format in
            guard let self else { return }
            self.videoQueue.async {
                self.sendVideoFormat(format, generation: generation)
            }
        }
        encoder.onEncodedFrame = { [weak self] frame in
            guard let self else { return }
            self.videoQueue.async {
                self.sendEncodedFrame(frame, generation: generation)
            }
        }

        let audioEncoder: AudioCaptureEncoder?
        if settings.audioEnabled {
            let startingSequence = audioQueue.sync { nextAudioSequence }
            let audio = AudioCaptureEncoder(sampleRate: 48000, startingSequence: startingSequence)
            audio.onPayload = { [weak self] payload, frames, seq in
                guard let self else { return }
                self.audioQueue.async {
                    self.nextAudioSequence = seq &+ 1
                    self.sendAudioPayload(payload, frames: frames, seq: seq)
                }
            }
            audio.onError = { [weak self] message in
                guard let self else { return }
                self.controlQueue.async { self.log("音频：\(message)") }
            }
            self.audioEncoder = audio
            audioQueue.sync {
                audioContext = HostAudioContext(token: audioToken, destination: audioDestination)
                audioReadyFlag = false
            }
            audioEncoder = audio
        } else {
            self.audioEncoder = nil
            audioQueue.sync {
                audioContext = nil
                audioReadyFlag = false
            }
            audioEncoder = nil
        }

        let capture = CaptureEngine()
        self.capture = capture
        let encodeCredit = EncodeCredit(limit: 3)
        encoder.onFrameFinished = { encodeCredit.release() }
        capture.onVideoFrame = { [weak self, weak encoder] sampleBuffer in
            guard let self, let encoder,
                  let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            guard encodeCredit.acquire() else {
                self.droppedFrames.add()
                return
            }
            self.capturedFrames.add()
            encoder.encode(pixelBuffer: pixelBuffer, pts: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        }
        capture.onAudioBuffer = { [weak audioEncoder] sampleBuffer in
            audioEncoder?.consume(sampleBuffer)
        }
        capture.onError = { [weak self] message in
            guard let self else { return }
            self.controlQueue.async {
                self.handleCaptureError(message)
            }
        }

        let audioEnabled = settings.audioEnabled
        Task { [weak self] in
            do {
                try await capture.start(
                    displayID: display.id,
                    width: width,
                    height: height,
                    fps: fps,
                    captureAudio: audioEnabled
                )
                self?.controlQueue.async {
                    guard let self else { return }
                    if self.capture !== capture {
                        capture.stop()
                    } else {
                        self.log("画面采集中：\(width)×\(height) @ \(fps)fps，\(encoder.codec == .hevc ? "HEVC" : "H.264")，\(bitrate / 1_000_000) Mbps")
                    }
                }
            } catch {
                self?.controlQueue.async {
                    guard let self else { return }
                    self.sendNotice("屏幕采集失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private func handleCaptureError(_ message: String) {
        log("屏幕采集错误：\(message)")
        guard isRunning, let session = activeSession else { return }
        captureRetryCount += 1
        guard captureRetryCount <= 3 else {
            sendNotice("屏幕采集失败：\(message)；请检查屏幕录制权限与共享显示器")
            return
        }
        sendNotice("屏幕采集异常，正在恢复画面…")
        let target = currentDisplayID ?? settings.preferredDisplayID ?? CGMainDisplayID()
        let videoDestination = currentDestination()
        let audioDestination = currentAudioDestination()
        controlQueue.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self, self.activeSession === session, self.isRunning else { return }
            self.startPipeline(displayID: target,
                               videoDestination: videoDestination,
                               audioDestination: audioDestination)
        }
    }

    private func stopPipeline() {
        let captureToStop = capture
        let encoderToStop = encoder
        videoQueue.sync {
            pipelineGeneration &+= 1
            videoContext = nil
            videoReadyFlag = false
            formatSentFlag = false
            cachedKeyframe = nil
            cachedKeyframeAt = 0
            awaitingFreshIDR = false
        }
        audioQueue.sync {
            audioContext = nil
            audioReadyFlag = false
        }
        captureToStop?.onVideoFrame = nil
        captureToStop?.onAudioBuffer = nil
        captureToStop?.stop()
        encoderToStop?.invalidate()
        capture = nil
        encoder = nil
        audioEncoder = nil
    }

    private func sendVideoFormat(_ format: VideoFormat, generation: Int) {
        guard let context = videoContext, context.generation == generation else { return }
        context.controlConnection.send(MessageChannel.frame(.videoFormat, format.encodePayload()))
        formatSentFlag = true
        videoReadyFlag = false
        awaitingFreshIDR = true
    }

    private func sendEncodedFrame(_ frame: EncodedVideoFrame, generation: Int) {
        guard let context = videoContext, context.generation == generation else { return }
        if frame.keyframe {
            cachedKeyframe = frame
            cachedKeyframeAt = CFAbsoluteTimeGetCurrent()
            if formatSentFlag && videoReadyFlag {
                awaitingFreshIDR = false
            }
        }
        guard formatSentFlag, videoReadyFlag else { return }
        if !frame.keyframe && awaitingFreshIDR { return }
        transmit(frame, context: context)
    }

    /// Re-sends the most recent IDR. Used for startup on static screens and
    /// for client IDR requests when the screen is not changing.
    private func flushCachedKeyframe(force: Bool = false) {
        guard formatSentFlag, videoReadyFlag,
              let context = videoContext,
              let frame = cachedKeyframe else { return }
        transmit(frame, context: context, ptsMicros: force ? Self.uptimeMicros() : nil)
    }

    private static func uptimeMicros() -> UInt64 {
        UInt64(ProcessInfo.processInfo.systemUptime * 1_000_000)
    }

    private func transmit(_ frame: EncodedVideoFrame, context: HostVideoContext, ptsMicros: UInt64? = nil) {
        guard let udp = videoUDP else { return }
        transmittedFrameCount &+= 1
        if simulatedFrameDropEvery > 0,
           !frame.keyframe,
           transmittedFrameCount % UInt64(simulatedFrameDropEvery) == 0 {
            droppedFrames.add()
            return
        }
        frameCounter &+= 1
        let frameID = frameCounter
        let chunkSize = 1400
        let chunkCount = max(1, (frame.data.count + chunkSize - 1) / chunkSize)
        guard chunkCount <= Int(UInt16.max) else { return }
        let pts = ptsMicros ?? UInt64(max(0, frame.ptsMicros))

        var sentAll = true
        frame.data.withUnsafeBytes { rawData in
            guard let srcBase = rawData.baseAddress else { return }
            videoPacketBuffer.withUnsafeMutableBufferPointer { dstBuf in
                guard let dstBase = dstBuf.baseAddress else { return }
                for index in 0..<chunkCount {
                    let start = index * chunkSize
                    let length = min(frame.data.count - start, chunkSize)
                    let header = VideoPacketHeader(
                        keyframe: frame.keyframe,
                        frameID: frameID,
                        ptsMicros: pts,
                        chunkIndex: UInt16(index),
                        chunkCount: UInt16(chunkCount),
                        token: context.token
                    )
                    header.write(into: dstBase)
                    if length > 0 {
                        memcpy(dstBase.advanced(by: VideoPacketHeader.size), srcBase.advanced(by: start), length)
                    }
                    if !udp.send(bytes: dstBase, count: VideoPacketHeader.size + length, to: context.destination) {
                        sentAll = false
                        break
                    }
                }
            }
        }
        if sentAll {
            sentBytes.add(UInt64(frame.data.count + chunkCount * VideoPacketHeader.size))
        } else {
            droppedFrames.add()
        }
    }

    private func sendAudioPayload(_ payload: Data, frames: Int, seq: UInt32) {
        guard audioReadyFlag, let context = audioContext, let udp = audioUDP else { return }
        let chunkSize = 1400
        let chunkCount = max(1, (payload.count + chunkSize - 1) / chunkSize)
        guard chunkCount <= Int(UInt16.max) else { return }
        payload.withUnsafeBytes { rawData in
            guard let srcBase = rawData.baseAddress else { return }
            audioPacketBuffer.withUnsafeMutableBufferPointer { dstBuf in
                guard let dstBase = dstBuf.baseAddress else { return }
                for index in 0..<chunkCount {
                    let start = index * chunkSize
                    let length = min(payload.count - start, chunkSize)
                    let header = AudioPacketHeader(
                        seq: seq,
                        frames: UInt32(frames),
                        chunkIndex: UInt16(index),
                        chunkCount: UInt16(chunkCount),
                        token: context.token
                    )
                    header.write(into: dstBase)
                    if length > 0 {
                        memcpy(dstBase.advanced(by: AudioPacketHeader.size), srcBase.advanced(by: start), length)
                    }
                    if !udp.send(bytes: dstBase, count: AudioPacketHeader.size + length, to: context.destination) {
                        return
                    }
                }
            }
        }
    }

    // MARK: - File channel

    private func acceptFile(_ connection: TCPConnection) {
        controlQueue.async { [weak self, connection] in
            guard let self else { connection.close(); return }
            self.log("文件端口收到连接 \(connection.peerHost)")
            guard self.isRunning, let session = self.activeSession else {
                connection.close()
                return
            }
            while self.pendingFileConnections.count >= 8 {
                let oldest = self.pendingFileConnections.removeFirst()
                oldest.close(reason: "文件通道排队超时")
            }
            self.pendingFileConnections.append(connection)
            let channel = MessageChannel()
            var authenticated = false
            channel.onMessage = { [weak self, weak connection] message in
                guard let self, let connection else { return }
                if !authenticated {
                    guard message.type == .fileHello else { connection.close(); return }
                    var reader = ByteReader(message.payload)
                    guard let token = reader.u64() else { connection.close(); return }
                    guard connection.peerHost == session.connection.peerHost,
                          token == session.fileToken else {
                        connection.close()
                        return
                    }
                    authenticated = true
                    self.controlQueue.async {
                        self.pendingFileConnections.removeAll { $0 === connection }
                        guard self.activeSession === session else { connection.close(); return }
                        self.fileConnection?.close()
                        self.fileConnection = connection
                        self.fileChannel = channel
                        connection.send(MessageChannel.frame(.fileReady))
                        self.log("文件通道已建立")
                    }
                    return
                }
                self.controlQueue.async { self.handleFileMessage(message) }
            }
            channel.onProtocolError = { [weak connection] _ in connection?.close() }
            connection.onData = { data in channel.append(data) }
            connection.onClose = { [weak self, weak connection] _ in
                self?.controlQueue.async {
                    guard let self, let connection else { return }
                    self.pendingFileConnections.removeAll { $0 === connection }
                    if self.fileConnection === connection {
                        self.fileReceiver?.cancelAll()
                        self.fileConnection = nil
                        self.fileChannel = nil
                    }
                }
            }
            connection.start()

            self.controlQueue.asyncAfter(deadline: .now() + 10) { [weak self, weak connection] in
                guard let self, let connection else { return }
                if self.fileConnection !== connection && !connection.isClosed {
                    connection.close(reason: "文件通道认证超时")
                }
            }
        }
    }

    private func handleClipboardMessage(_ message: Message) {
        guard settings.clipboardEnabled,
              let content = ClipboardPayload.decode(message.payload) else { return }
        clipboard?.apply(content)
        let summary = clipboardSummary(content)
        log("已同步控制端剪贴板\(summary)")
        DispatchQueue.main.async {
            self.delegate?.hostService(self, didReceiveClipboard: summary)
        }
    }

    private func handleFileMessage(_ message: Message) {
        switch message.type {
        case .clipboard:
            handleClipboardMessage(message)
        case .fileBegin:
            guard let (id, name, size) = TransferPayload.decodeBegin(message.payload) else { return }
            guard settings.allowIncomingFiles else {
                var writer = ByteWriter()
                writer.u32(id)
                fileConnection?.send(MessageChannel.frame(.fileCancel, writer.data))
                log("已拒绝文件接收（主机设置关闭）：\(name)")
                return
            }
            log("开始接收文件 \(name)（\(size) 字节）")
            fileReceiver?.begin(id: id, name: name, size: size)
        case .fileChunk:
            guard let (id, data) = TransferPayload.decodeChunk(message.payload),
                  data.count <= 128 * 1024 else { return }
            fileReceiver?.chunk(id: id, data: data)
        case .fileEnd:
            guard let id = TransferPayload.id(message.payload) else { return }
            fileReceiver?.end(id: id)
        case .fileCancel:
            guard let id = TransferPayload.id(message.payload) else { return }
            fileSender.cancel(id: id)
            fileReceiver?.cancel(id: id)
        default:
            break
        }
    }

    // MARK: - Stats

    private func startStatsTimer() {
        guard statsTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: controlQueue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            self?.emitStats()
        }
        timer.resume()
        statsTimer = timer
    }

    private func emitStats() {
        // Evict stale/half-open client sessions that stopped sending heartbeats.
        if let session = activeSession, Date().timeIntervalSince(session.lastActivityAt) > 12 {
            log("控制端心跳超时，已自动释放连接")
            teardownActiveSession(session, closeAfterDrain: false, reason: "心跳超时", updateStateToWaiting: true)
        }
        var stats = HostStats()
        stats.captureFPS = Double(capturedFrames.take())
        stats.sentMbps = Double(sentBytes.take()) * 8 / 1_000_000
        stats.droppedFrames = Int(droppedFrames.current())
        stats.clientName = activeSession?.name
        if let encoder {
            stats.width = encoder.width
            stats.height = encoder.height
            stats.codec = encoder.codec == .hevc ? "HEVC" : "H.264"
        }
        if let currentDisplayID {
            stats.displayName = displays.first(where: { $0.id == currentDisplayID })?.name ?? ""
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.hostService(self, didUpdateStats: stats)
        }
    }

    // MARK: - Helpers

    private func sendNotice(_ text: String) {
        log(text)
        guard let session = activeSession, session.authenticated else { return }
        var writer = ByteWriter()
        writer.string(text)
        session.connection.send(MessageChannel.frame(.notice, writer.data))
    }

    private func beginWaitingKeepAwake() {
        guard waitingActivity == nil else { return }
        waitingActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled, .idleDisplaySleepDisabled],
            reason: "HGD Link 正在等待控制端连接"
        )
    }

    private func endWaitingKeepAwake() {
        if let waitingActivity {
            ProcessInfo.processInfo.endActivity(waitingActivity)
            self.waitingActivity = nil
        }
    }

    private func beginKeepAwake() {
        guard userActivity == nil else { return }
        userActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled, .idleDisplaySleepDisabled],
            reason: "HGD 远程正在被控制"
        )
    }

    private func endKeepAwake() {
        if let userActivity {
            ProcessInfo.processInfo.endActivity(userActivity)
            self.userActivity = nil
        }
    }

    private func isAuthThrottled(_ ip: String) -> Bool {
        guard let record = authFailures[ip] else { return false }
        if Date().timeIntervalSince(record.firstAt) > 60 {
            authFailures.removeValue(forKey: ip)
            return false
        }
        return record.count >= 8
    }

    private func recordAuthFailure(_ ip: String) {
        var record = authFailures[ip] ?? AuthFailureRecord(count: 0, firstAt: Date())
        if Date().timeIntervalSince(record.firstAt) > 60 {
            record = AuthFailureRecord(count: 0, firstAt: Date())
        }
        record.count += 1
        authFailures[ip] = record
    }

    private func notifyDisplays() {
        let snapshot = displays
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.hostService(self, didUpdateDisplays: snapshot)
        }
    }

    private func log(_ message: String) {
        print("[HOST] \(message)")
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.hostService(self, didLog: message)
        }
    }
}

// Host state is confined to `controlQueue`/`videoQueue`/`audioQueue`; the only
// cross-queue values are `LockedCounter`, immutable snapshots, and callbacks
// dispatched to the main queue. The networking API predates strict concurrency,
// so this is an explicit exception documented in docs/ARCHITECTURE.md.
extension HostService: @unchecked Sendable {}
