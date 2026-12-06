import Foundation
import SwiftUI
import AppKit
import CoreMedia
import ServiceManagement
import RemoteCore

final class ClientUIState: ObservableObject {
    static let shared = ClientUIState()
    @Published var hideHeader = false
}

// MARK: - Host

final class HostViewModel: ObservableObject, HostServiceDelegate {
    static let shared = HostViewModel()

    @Published var state: HostState = .stopped
    @Published var stats = HostStats()
    @Published var displays: [DisplayInfo] = []
    @Published var logs: [String] = []
    @Published var quality: QualityPreset = .high
    @Published var fps: Int = 60
    @Published var codecPreference: CodecPreference = .automatic
    @Published var audioEnabled = true
    @Published var clipboardEnabled = true
    @Published var allowIncomingFiles = true
    @Published var password = ""
    @Published var credentialNotice: String?
    @Published var addresses: [String] = []
    @Published var hasScreenPermission = false
    @Published var hasAXPermission = false
    @Published var launchAtLogin = false
    @Published var autoStartHost = false
    @Published var transfers: [TransferProgress] = []
    @Published var toast: String?

    let service: HostService
    private var toastWorkItem: DispatchWorkItem?
    private var permissionTimer: Timer?
    private var preferredDisplayID: CGDirectDisplayID?

    init(service: HostService = HostService()) {
        self.service = service
        self.service.delegate = self
        password = service.currentPassword
        if service.rotatedLegacyCode {
            credentialNotice = "连接码已升级为高熵格式（旧 6 位码不再使用）。请在控制端重新输入并保存设备。"
        }
        addresses = service.localAddresses
        displays = DisplayInfo.queryAll()
        launchAtLogin = SMAppService.mainApp.status == .enabled
        autoStartHost = UserDefaults.standard.bool(forKey: "hgd.autoStartHost")
        loadSettings()
        refreshPermissions()
        startPermissionPolling()
    }

    var localHostName: String {
        let name = ProcessInfo.processInfo.hostName
        return name.hasSuffix(".local") ? name : "\(name).local"
    }

    private func loadSettings() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "hgd.quality") != nil,
           let savedQuality = QualityPreset(rawValue: defaults.integer(forKey: "hgd.quality")) {
            quality = savedQuality
        }
        let savedFPS = defaults.integer(forKey: "hgd.fps")
        if [30, 60, 120].contains(savedFPS) { fps = savedFPS }
        if defaults.object(forKey: "hgd.codec") != nil,
           let savedCodec = CodecPreference(rawValue: defaults.integer(forKey: "hgd.codec")) {
            codecPreference = savedCodec
        }
        if defaults.object(forKey: "hgd.audio") != nil { audioEnabled = defaults.bool(forKey: "hgd.audio") }
        if defaults.object(forKey: "hgd.clipboard") != nil { clipboardEnabled = defaults.bool(forKey: "hgd.clipboard") }
        if defaults.object(forKey: "hgd.incomingFiles") != nil { allowIncomingFiles = defaults.bool(forKey: "hgd.incomingFiles") }
        if let savedDisplay = defaults.object(forKey: "hgd.display") as? Int, savedDisplay > 0 {
            preferredDisplayID = CGDirectDisplayID(savedDisplay)
        }
        applySettings()
    }

    deinit {
        permissionTimer?.invalidate()
    }

    var isRunning: Bool {
        switch state {
        case .waiting, .connected: return true
        default: return false
        }
    }

    var isConnected: Bool {
        if case .connected = state { return true }
        return false
    }

    var statusTitle: String {
        switch state {
        case .stopped: return "未启动"
        case .starting: return "正在启动…"
        case .waiting: return "等待连接"
        case .connected(let client): return "已连接 · \(client)"
        case .failed: return "启动失败"
        }
    }

    var statusDetail: String {
        switch state {
        case .stopped: return "启动后，控制端输入下方地址与连接码即可控制这台 Mac。"
        case .starting: return "正在打开网络监听与采集器…"
        case .waiting: return "保持本机唤醒，确保与控制端处于同一局域网。"
        case .connected: return "画面正在以硬件编码实时传输。"
        case .failed(let message): return message
        }
    }

    var primaryAddress: String {
        addresses.first(where: { !$0.hasPrefix("169.254.") }) ?? addresses.first ?? "127.0.0.1"
    }

    var statusColor: Color {
        switch state {
        case .connected: return .green
        case .waiting: return Color(red: 0.35, green: 0.62, blue: 1.0)
        case .starting: return .orange
        case .failed: return .red
        case .stopped: return .secondary
        }
    }

    func start() {
        guard !isRunning else { return }
        refreshPermissions()
        guard hasScreenPermission else {
            showToast("屏幕录制未授权：请在右侧权限卡点「去授权」，添加安装版 App 后点「重启 App」")
            return
        }
        if !hasAXPermission {
            showToast("辅助功能未授权：将以仅观看模式启动，授权后鼠标键盘才可用")
        }
        do {
            try service.start()
        } catch {
            showToast("启动失败：\(error.localizedDescription)")
        }
        addresses = service.localAddresses
        refreshPermissions()
    }

    private func startPermissionPolling() {
        permissionTimer?.invalidate()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            self?.refreshPermissions()
        }
        RunLoop.main.add(timer, forMode: .common)
        permissionTimer = timer
    }

    func stop() {
        service.stop()
    }

    func toggle() {
        isRunning ? stop() : start()
    }

    func applySettings() {
        service.update(settings: HostSettings(
            quality: quality,
            fps: fps,
            audioEnabled: audioEnabled,
            clipboardEnabled: clipboardEnabled,
            allowIncomingFiles: allowIncomingFiles,
            preferredDisplayID: preferredDisplayID,
            codecPreference: codecPreference
        ))
        let defaults = UserDefaults.standard
        defaults.set(quality.rawValue, forKey: "hgd.quality")
        defaults.set(fps, forKey: "hgd.fps")
        defaults.set(codecPreference.rawValue, forKey: "hgd.codec")
        defaults.set(audioEnabled, forKey: "hgd.audio")
        defaults.set(clipboardEnabled, forKey: "hgd.clipboard")
        defaults.set(allowIncomingFiles, forKey: "hgd.incomingFiles")
    }

    func disconnectClient() {
        service.disconnectClient()
    }

    func switchToDisplay(_ displayID: CGDirectDisplayID) {
        preferredDisplayID = displayID
        UserDefaults.standard.set(Int(displayID), forKey: "hgd.display")
        service.selectDisplay(displayID)
    }

    func cancelTransfer(id: UInt32) {
        service.cancelTransfer(id: id)
    }

    func refreshPermissions() {
        let screen = Permissions.hasScreenRecording
        let ax = Permissions.hasAccessibility
        let wasGranted = hasScreenPermission
        if screen != hasScreenPermission { hasScreenPermission = screen }
        if ax != hasAXPermission { hasAXPermission = ax }
        if screen && !wasGranted && isConnected {
            service.restartCapture()
        }
        if autoStartHost && screen && !isRunning && !isConnected {
            DispatchQueue.main.async { [weak self] in
                self?.autoStartIfNeeded()
            }
        }
        let newAddresses = service.localAddresses
        if newAddresses != addresses { addresses = newAddresses }
    }

    @discardableResult
    func requestScreenPermission() -> Bool {
        Permissions.openScreenRecordingSettings()
        showToast("在屏幕录制中删除旧条目，用 + 添加 \(Bundle.main.bundlePath)，然后点「重启 App」")
        return Permissions.hasScreenRecording
    }

    @discardableResult
    func requestAccessibilityPermission() -> Bool {
        Permissions.openAccessibilitySettings()
        showToast("在辅助功能中用 + 添加 \(Bundle.main.bundlePath)，授权后会自动刷新")
        return Permissions.hasAccessibility
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        guard enabled == false || Bundle.main.bundlePath.hasPrefix("/Applications/") else {
            launchAtLogin = false
            showToast("请先把 HGD 安装到 /Applications，再开启登录时启动")
            return
        }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            let status = SMAppService.mainApp.status
            launchAtLogin = status == .enabled
            UserDefaults.standard.set(enabled, forKey: "hgd.launchAtLogin")
            if enabled && status == .requiresApproval {
                showToast("登录项需要批准：请在系统设置 → 通用 → 登录项中允许 HGD")
                SMAppService.openSystemSettingsLoginItems()
            } else {
                showToast(enabled ? "已开启登录时启动" : "已关闭登录时启动")
            }
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
            UserDefaults.standard.set(launchAtLogin, forKey: "hgd.launchAtLogin")
            showToast("登录项设置失败：\(error.localizedDescription)")
        }
    }

    func setAutoStartHost(_ enabled: Bool) {
        autoStartHost = enabled
        UserDefaults.standard.set(enabled, forKey: "hgd.autoStartHost")
        if enabled && !isRunning {
            start()
        }
        showToast(enabled ? "已开启自动托管：登录后自动启动主机" : "已关闭自动托管")
    }

    /// Called after app launch; starts the host when the user enabled
    /// unattended access and the Screen Recording permission is present.
    func autoStartIfNeeded() {
        guard autoStartHost, !isRunning else { return }
        start()
    }

    /// Restart the installed app so a newly granted Screen Recording
    /// permission takes effect (macOS may not apply it to a running process).
    func restartApp() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.arguments = ["-n", Bundle.main.bundlePath]
        do {
            try task.run()
        } catch {
            showToast("重启失败：\(error.localizedDescription)")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            NSApp.terminate(nil)
        }
    }

    func openScreenSettings() {
        Permissions.openScreenRecordingSettings()
    }

    func openAccessibilitySettings() {
        Permissions.openAccessibilitySettings()
    }

    func newPassword() {
        password = service.regeneratePassword()
        showToast("连接码已刷新")
    }

    func copy(_ text: String, concealed: Bool = false) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        if concealed {
            pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        }
        showToast("已复制")
    }

    /// Redacted, support-friendly snapshot. Never includes the pairing code or
    /// a raw IP/hostname; users can paste it into an issue safely.
    var diagnosticReport: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        #if arch(arm64)
        let arch = "arm64"
        #elseif arch(x86_64)
        let arch = "x86_64"
        #else
        let arch = "unknown"
        #endif
        let screen = hasScreenPermission ? "已授权" : "未授权"
        let ax = hasAXPermission ? "已授权" : "未授权"
        let login = launchAtLogin ? "开" : "关"
        let auto = autoStartHost ? "开" : "关"
        return """
        HGD Link \(version) (\(build))
        macOS \(os) \(arch)
        主机状态：\(statusTitle)
        屏幕录制：\(screen)
        辅助功能：\(ax)
        本机地址：\(addresses.count) 个（已省略）
        .local：可用
        显示器：\(displays.count) 个
        端口：17999 TCP / 18000 UDP / 18001 TCP / 18002 UDP
        连接码：\(password.count) 字符（钥匙串）
        登录启动：\(login) / 自动托管：\(auto)
        """
    }

    func copyDiagnostics() {
        copy(diagnosticReport)
    }

    /// One-click connection package for the client's paste button. Uses the
    /// `.local` hostname so a DHCP address change does not invalidate it.
    func copyConnectionInfo() {
        let info = "hgd://\(localHostName):\(HostService.controlPort)?code=\(password)"
        copy(info, concealed: true)
        showToast("已复制连接信息，可在控制端直接粘贴")
    }

    func sendFile(url: URL) {
        service.sendFile(url: url) { [weak self] ok in
            guard let self else { return }
            self.showToast(ok ? "开始发送 \(url.lastPathComponent)" : "文件通道未就绪")
        }
    }

    func sendFiles(urls: [URL]) {
        let urls = urls.filter { $0.isFileURL }
        let directories = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        let files = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true }
        guard !files.isEmpty else {
            if !directories.isEmpty {
                showToast("暂不支持文件夹，请压缩后发送")
            }
            return
        }
        var started = 0
        let group = DispatchGroup()
        for url in files {
            group.enter()
            service.sendFile(url: url) { ok in
                if ok { started += 1 }
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            guard let self else { return }
            let skipped = directories.count
            if started == 0 {
                self.showToast(skipped > 0 ? "文件未发送；文件夹暂不支持，请压缩后发送" : "文件通道未就绪")
            } else {
                let base = started == 1 ? "开始发送 \(files[0].lastPathComponent)" : "开始发送 \(started) 个文件"
                self.showToast(skipped > 0 ? "\(base)，跳过 \(skipped) 个文件夹" : base)
            }
        }
    }

    func showToast(_ message: String) {
        toast = message
        AccessibilityNotification.Announcement(message).post()
        toastWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            withAnimation(.easeOut(duration: 0.2)) { self?.toast = nil }
        }
        toastWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: item)
    }

    private func appendLog(_ message: String) {
        logs.append(message)
        if logs.count > 200 { logs.removeFirst(logs.count - 200) }
    }

    private func upsertTransfer(_ progress: TransferProgress) {
        if let index = transfers.firstIndex(where: { $0.id == progress.id && $0.direction == progress.direction }) {
            transfers[index] = progress
        } else {
            transfers.append(progress)
        }
        if progress.finished || progress.failed {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                self?.transfers.removeAll { $0.id == progress.id && $0.direction == progress.direction }
            }
        }
    }

    // MARK: HostServiceDelegate

    func hostService(_ service: HostService, didChangeState state: HostState) {
        self.state = state
        if case .failed(let message) = state { appendLog("错误：\(message)") }
        if case .connected = state { refreshPermissions() }
    }

    func hostService(_ service: HostService, didUpdateStats stats: HostStats) {
        self.stats = stats
    }

    func hostService(_ service: HostService, didUpdateDisplays displays: [DisplayInfo]) {
        self.displays = displays
    }

    func hostService(_ service: HostService, didLog message: String) {
        appendLog(message)
    }

    func hostService(_ service: HostService, didUpdateTransfer progress: TransferProgress) {
        upsertTransfer(progress)
    }

    func hostService(_ service: HostService, didReceiveClipboard text: String) {
        showToast("已同步控制端剪贴板")
    }
}

// MARK: - Client

final class ClientViewModel: ObservableObject, ClientServiceDelegate {
    static let shared = ClientViewModel()

    @Published var state: ClientState = .idle
    @Published var hostName = ""
    @Published var stats = ClientStats()
    @Published var displays: [DisplayInfo] = []
    @Published var activeDisplayID: CGDirectDisplayID?
    @Published var videoSize: CGSize = .zero
    @Published var videoCodec = ""
    @Published var relativeMouse = false
    @Published var muted = false
    @Published var autoReconnect = true
    @Published var volume: Double = 0.8
    @Published var isLocalConnection = false
    @Published var clipboardEnabled = true
    @Published var probing = false
    @Published var probeMessage: String?
    @Published var probeSucceeded = false
    @Published var showStats = true
    @Published var hostAudioEnabled = true
    @Published var hostClipboardEnabled = true
    @Published var logs: [String] = []
    @Published var transfers: [TransferProgress] = []
    @Published var toast: String?

    let frameSink = VideoFrameSink()
    let service: ClientService
    private var toastWorkItem: DispatchWorkItem?
    private var activity: NSObjectProtocol?

    init(service: ClientService = ClientService()) {
        self.service = service
        self.service.delegate = self
        clipboardEnabled = UserDefaults.standard.object(forKey: "hgd.clientClipboard") as? Bool ?? true
        autoReconnect = UserDefaults.standard.object(forKey: "hgd.clientReconnect") as? Bool ?? true
        service.setClipboardEnabled(clipboardEnabled)
        service.setAutoReconnect(autoReconnect)
    }

    func setAutoReconnect(_ enabled: Bool) {
        autoReconnect = enabled
        UserDefaults.standard.set(enabled, forKey: "hgd.clientReconnect")
        service.setAutoReconnect(enabled)
    }

    func setClipboardEnabled(_ enabled: Bool) {
        clipboardEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "hgd.clientClipboard")
        service.setClipboardEnabled(enabled)
    }

    var isRetrying: Bool {
        if case .failed = state { return autoReconnect }
        return false
    }

    var isConnected: Bool {
        if case .connected = state { return true }
        return false
    }

    var isBusy: Bool {
        switch state {
        case .connecting, .authenticating: return true
        default: return false
        }
    }

    var failureMessage: String? {
        if case .failed(let message) = state { return message }
        return nil
    }

    var activeDisplay: DisplayInfo? {
        displays.first(where: { $0.id == activeDisplayID })
    }

    var statusText: String {
        switch state {
        case .idle: return "未连接"
        case .connecting: return "正在连接…"
        case .authenticating: return "正在验证…"
        case .connected: return "已连接"
        case .failed: return "连接失败"
        }
    }

    func testConnection(host: String, port: UInt16) {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            probeSucceeded = false
            probeMessage = "请输入主机地址"
            return
        }
        probing = true
        probeMessage = nil
        if case .failed = state { state = .idle }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = ClientService.probeHost(host: trimmed, port: port)
            DispatchQueue.main.async {
                self.probing = false
                switch result {
                case .success(let name):
                    self.probeSucceeded = true
                    self.probeMessage = "可以连接到 \(name)"
                case .failure(let message):
                    self.probeSucceeded = false
                    self.probeMessage = message
                }
            }
        }
    }

    func clearProbeResult() {
        probeMessage = nil
        probeSucceeded = false
        if case .failed = state { state = .idle }
    }

    func connect(host: String, password: String, port: UInt16) {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            showToast("请输入主机地址")
            return
        }
        probeMessage = nil
        probeSucceeded = false
        isLocalConnection = Self.isLocalHost(trimmed)
        service.setVolume(volume)
        service.setClipboardEnabled(clipboardEnabled)
        service.connect(host: trimmed, password: password, controlPort: port, autoReconnect: autoReconnect)
    }

    func disconnect() {
        isLocalConnection = false
        service.disconnect()
    }

    private static func isLocalHost(_ host: String) -> Bool {
        let value = host.lowercased()
        if value == "localhost" || value == "127.0.0.1" || value == "::1" || value == "[::1]" {
            return true
        }
        return UDPChannel.localIPv4Addresses().contains(value)
    }

    func selectDisplay(_ id: CGDirectDisplayID) {
        service.selectDisplay(id)
        showToast("正在切换显示器…")
    }

    func toggleMute() {
        muted.toggle()
        service.setMuted(muted)
        showToast(muted ? "已静音" : "声音已开启")
    }

    func setVolume(_ value: Double) {
        volume = value
        service.setVolume(value)
    }

    func cancelTransfer(id: UInt32) {
        service.cancelTransfer(id: id)
    }

    func sendFile(url: URL) {
        service.sendFile(url: url) { [weak self] ok in
            guard let self else { return }
            self.showToast(ok ? "开始发送 \(url.lastPathComponent)" : "文件通道尚未就绪")
        }
    }

    func sendFiles(urls: [URL]) {
        let urls = urls.filter { $0.isFileURL }
        let directories = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        let files = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true }
        if !directories.isEmpty { showToast("暂不支持文件夹，请压缩后发送") }
        guard !files.isEmpty else { return }
        var started = 0
        let group = DispatchGroup()
        for url in files {
            group.enter()
            service.sendFile(url: url) { ok in
                if ok { started += 1 }
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            guard let self else { return }
            if started == 0 {
                self.showToast("文件通道尚未就绪")
            } else {
                self.showToast(started == 1 ? "开始发送 \(files[0].lastPathComponent)" : "开始发送 \(started) 个文件")
            }
        }
    }

    func sendInput(_ event: RemoteInputEvent) {
        // Test hook: keep the local cursor loop free of injected host events
        // when both ends run on the same Mac.
        if ProcessInfo.processInfo.environment["HGD_TEST_NO_INPUT"] != nil { return }
        service.send(event)
    }

    func showToast(_ message: String) {
        toast = message
        AccessibilityNotification.Announcement(message).post()
        toastWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            withAnimation(.easeOut(duration: 0.2)) { self?.toast = nil }
        }
        toastWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: item)
    }

    func copyLogs() {
        let text = logs.suffix(200).joined(separator: "\n")
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        showToast("已复制诊断日志")
    }

    private func appendLog(_ message: String) {
        logs.append(message)
        if logs.count > 200 { logs.removeFirst(logs.count - 200) }
    }

    private func upsertTransfer(_ progress: TransferProgress) {
        if let index = transfers.firstIndex(where: { $0.id == progress.id && $0.direction == progress.direction }) {
            transfers[index] = progress
        } else {
            transfers.append(progress)
        }
        if progress.finished || progress.failed {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                self?.transfers.removeAll { $0.id == progress.id && $0.direction == progress.direction }
            }
        }
    }

    // MARK: ClientServiceDelegate

    func clientService(_ service: ClientService, didChangeState state: ClientState) {
        self.state = state
        switch state {
        case .connected:
            beginClientActivity()
        case .idle, .failed:
            endClientActivity()
        default:
            break
        }
        switch state {
        case .idle:
            frameSink.reset()
            videoSize = .zero
            videoCodec = ""
        case .failed(let message):
            appendLog("错误：\(message)")
            showToast(message)
        default:
            break
        }
    }

    private func beginClientActivity() {
        guard activity == nil else { return }
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "HGD Link remote control session"
        )
    }

    private func endClientActivity() {
        if let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }

    func clientService(_ service: ClientService, didReceiveVideoFormat format: VideoFormat) {
        videoSize = CGSize(width: format.width, height: format.height)
        videoCodec = format.codecLabel
        frameSink.reset()
    }

    func clientService(_ service: ClientService, didDecodeFrame sampleBuffer: CMSampleBuffer, ptsMicros: Int64) {
        frameSink.enqueue(sampleBuffer)
    }

    func clientService(_ service: ClientService, didUpdateStats stats: ClientStats) {
        self.stats = stats
    }

    func clientService(_ service: ClientService, didUpdateDisplays displays: [DisplayInfo], activeDisplayID: CGDirectDisplayID?) {
        self.displays = displays
        self.activeDisplayID = activeDisplayID
    }

    func clientService(_ service: ClientService, didLog message: String) {
        appendLog(message)
    }

    func clientService(_ service: ClientService, didReceiveHostInfo name: String, audioEnabled: Bool, clipboardEnabled: Bool) {
        hostName = name
        hostAudioEnabled = audioEnabled
        hostClipboardEnabled = clipboardEnabled
    }

    func clientService(_ service: ClientService, didUpdateTransfer progress: TransferProgress) {
        upsertTransfer(progress)
    }

    func clientService(_ service: ClientService, didReceiveClipboard text: String) {
        showToast("已同步主机剪贴板")
    }

    func clientService(_ service: ClientService, didReceiveNotice message: String) {
        appendLog("主机提示：\(message)")
        showToast(message)
    }
}
