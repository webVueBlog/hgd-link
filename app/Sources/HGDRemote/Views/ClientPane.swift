import SwiftUI
import AppKit
import RemoteCore

struct ClientPane: View {
    @ObservedObject var model: ClientViewModel
    @ObservedObject private var selfControl = SelfControlController.shared
    @AppStorage("hgd.host") private var storedHost = ""
    @AppStorage("hgd.port") private var storedPort = "17999"

    @State private var host = ""
    @State private var port = "17999"
    @State private var password = ""
    @State private var isFullscreen = false
    @State private var showVolumePopover = false
    @State private var showChrome = true
    @State private var hideChromeWorkItem: DispatchWorkItem?
    @State private var lastMouseActivity = Date.distantPast
    @State private var escapeMonitor: Any?
    @StateObject private var savedHosts = SavedHostStore.shared
    @State private var showSaveHost = false
    @State private var saveHostName = ""
    @State private var showClientLogs = false

    var body: some View {
        Group {
            if model.isConnected {
                stage
            } else {
                connectForm
            }
        }
        .onAppear {
            if host.isEmpty { host = storedHost }
            if !storedPort.isEmpty { port = storedPort }
            installEscapeMonitor()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in
            isFullscreen = true
            ClientUIState.shared.hideHeader = true
            showChrome = true
            scheduleChromeHide()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in
            isFullscreen = false
            ClientUIState.shared.hideHeader = false
            hideChromeWorkItem?.cancel()
            showChrome = true
        }
        .onDisappear {
            ClientUIState.shared.hideHeader = false
            hideChromeWorkItem?.cancel()
            removeEscapeMonitor()
        }
    }

    private func installEscapeMonitor() {
        guard escapeMonitor == nil else { return }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53, isFullscreen {
                NSApp.keyWindow?.toggleFullScreen(nil)
                return nil
            }
            return event
        }
    }

    private func removeEscapeMonitor() {
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
        }
        escapeMonitor = nil
    }

    private func mouseActivityDetected() {
        if !showChrome {
            showChrome = true
        }
        guard isFullscreen else { return }
        let now = Date()
        if now.timeIntervalSince(lastMouseActivity) > 0.4 {
            lastMouseActivity = now
            scheduleChromeHide()
        }
    }

    private func scheduleChromeHide() {
        guard isFullscreen else { return }
        hideChromeWorkItem?.cancel()
        let item = DispatchWorkItem {
            guard isFullscreen else { return }
            withAnimation(.easeInOut(duration: 0.25)) { showChrome = false }
        }
        hideChromeWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: item)
    }

    // MARK: - Connection form

    private var connectForm: some View {
        ZStack {
            VStack(spacing: 18) {
                LogoMark(size: 54)
                VStack(spacing: 6) {
                    Text("连接到远程主机")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                    Text("同一局域网内输入主机地址与连接码，即可高清高帧率控制")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Text("仅连接你信任的局域网主机；连接未加密，远程访问建议使用 VPN。")
                        .font(.system(size: 9.5))
                        .foregroundStyle(Theme.warn.opacity(0.9))
                        .multilineTextAlignment(.center)
                }

                savedHostsBar

                GlassCard {
                    VStack(alignment: .leading, spacing: 14) {
                        FormField(
                            label: "主机地址",
                            placeholder: "例如 192.168.1.8",
                            text: $host,
                            onSubmit: connect
                        )
                        .onChange(of: host) { _, _ in model.clearProbeResult() }
                        HStack(alignment: .bottom, spacing: 10) {
                            FormField(
                                label: "端口",
                                placeholder: "17999",
                                text: $port,
                                width: 110,
                                onSubmit: connect
                            )
                            .onChange(of: port) { _, _ in model.clearProbeResult() }
                            FormField(
                                label: "连接码",
                                placeholder: "主机上显示的高熵连接码（兼容旧 6 位）",
                                text: $password,
                                secure: true,
                                trailingButtonTitle: "粘贴",
                                trailingAction: pasteConnectionInfo,
                                onSubmit: connect
                            )
                            .onChange(of: password) { _, _ in model.clearProbeResult() }
                        }

                        HStack(spacing: 10) {
                            Button {
                                saveHostName = model.hostName.isEmpty ? host : model.hostName
                                showSaveHost = true
                            } label: {
                                Label("保存当前设备", systemImage: "bookmark")
                                    .font(.system(size: 10.5, weight: .medium))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Theme.accent)
                            Spacer()
                            Text("连接码存入钥匙串")
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 8) {
                            Button {
                                model.testConnection(
                                    host: host,
                                    port: UInt16(port.trimmingCharacters(in: .whitespaces)) ?? HostService.controlPort
                                )
                            } label: {
                                HStack(spacing: 5) {
                                    if model.probing {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Image(systemName: "antenna.radiowaves.left.and.right")
                                            .font(.system(size: 10, weight: .semibold))
                                    }
                                    Text(model.probing ? "检测中…" : "测试连接")
                                }
                            }
                            .buttonStyle(SecondaryButtonStyle())
                            .disabled(model.probing || model.isBusy)
                        }

                        if let message = model.probeMessage {
                            Label(
                                message,
                                systemImage: model.probeSucceeded
                                    ? "checkmark.circle.fill"
                                    : "xmark.octagon.fill"
                            )
                            .font(.system(size: 10.5))
                            .foregroundStyle(model.probeSucceeded ? Theme.good : Theme.warn)
                            .fixedSize(horizontal: false, vertical: true)
                        }

                        Button {
                            connect()
                        } label: {
                            HStack(spacing: 6) {
                                if model.isBusy {
                                    ProgressView().controlSize(.small).tint(.white)
                                } else {
                                    Image(systemName: "arrow.right.circle.fill")
                                        .font(.system(size: 12, weight: .semibold))
                                }
                                Text(model.isBusy ? "正在连接…" : "连接")
                            }
                        }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(model.isBusy)

                        Toggle(isOn: Binding(
                            get: { model.autoReconnect },
                            set: { model.setAutoReconnect($0) }
                        )) {
                            Text("断线后持续自动重连（可手动断开）")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        .toggleStyle(.switch)
                        .controlSize(.mini)

                        Toggle(isOn: Binding(
                            get: { model.clipboardEnabled },
                            set: { model.setClipboardEnabled($0) }
                        )) {
                            Text("同步剪贴板（关闭可防止密码管理器内容外发）")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        .toggleStyle(.switch)
                        .controlSize(.mini)

                        if let failure = model.failureMessage, !model.probeSucceeded, failure != model.probeMessage {
                            Label(failure, systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Theme.warn)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(width: 380)

                HStack(spacing: 16) {
                    hint("lock.shield", "连接码认证")
                    hint("bolt.horizontal", "硬件编解码")
                    hint("wifi", "局域网直连")
                    Spacer(minLength: 0)
                    Button("诊断日志") { showClientLogs = true }
                        .buttonStyle(.plain)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(Theme.accent)
                }

                if let toast = model.toast {
                    ToastView(text: toast)
                }
            }
            .padding(.vertical, 20)
        }
        .alert("保存当前设备", isPresented: $showSaveHost) {
            TextField("设备名称", text: $saveHostName)
            Button("保存") {
                let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedHost.isEmpty else {
                    model.showToast("请先填写主机地址")
                    return
                }
                let portValue = UInt16(port.trimmingCharacters(in: .whitespaces)) ?? HostService.controlPort
                savedHosts.add(name: saveHostName, host: trimmedHost, port: portValue, code: password)
                model.showToast("已保存设备")
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("连接码会存入登录钥匙串，不写入明文配置；主机更换连接码后需要重新保存。")
        }
        .sheet(isPresented: $showClientLogs) {
            clientLogSheet
        }
    }

    private var clientLogSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("客户端诊断日志")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Button("复制") { model.copyLogs() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Button("关闭") { showClientLogs = false }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
            }
            ScrollView {
                Text(model.logs.suffix(200).joined(separator: "\n"))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.75))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("日志可能包含主机地址；分享到 issue 前请自行脱敏。")
                .font(.system(size: 9.5))
                .foregroundStyle(Theme.warn.opacity(0.9))
        }
        .padding(18)
        .frame(width: 560, height: 380)
    }

    @ViewBuilder
    private var savedHostsBar: some View {
        if !savedHosts.hosts.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("已保存设备")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(savedHosts.hosts) { saved in
                            Button {
                                applySavedHost(saved)
                            } label: {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(saved.name)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .lineLimit(1)
                                    Text("\(saved.host):\(saved.port)")
                                        .font(.system(size: 8.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Color.white.opacity(0.06))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("删除设备", role: .destructive) {
                                    savedHosts.remove(saved)
                                }
                            }
                        }
                    }
                }
            }
            .frame(width: 380, alignment: .leading)
        }
    }

    private func applySavedHost(_ saved: SavedHost) {
        host = saved.host
        port = String(saved.port)
        password = savedHosts.code(for: saved) ?? ""
        model.clearProbeResult()
    }

    private func hint(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 9))
            Text(text)
                .font(.system(size: 9.5))
        }
        .foregroundStyle(.secondary)
    }

    private func pasteConnectionInfo() {
        guard let raw = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            model.showToast("剪贴板没有文本")
            return
        }
        if let components = URLComponents(string: raw),
           components.scheme?.lowercased() == "hgd" {
            if let newHost = components.host, !newHost.isEmpty { host = newHost }
            if let newPort = components.port { port = String(newPort) }
            if let code = components.queryItems?.first(where: { $0.name == "code" })?.value {
                password = code
            }
            model.clearProbeResult()
            model.showToast("已粘贴连接信息")
        } else {
            password = raw
            model.clearProbeResult()
            model.showToast("已粘贴连接码")
        }
    }

    private func connect() {
        guard !model.isBusy else { return }
        storedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        storedPort = port
        let portValue = UInt16(port.trimmingCharacters(in: .whitespaces)) ?? HostService.controlPort
        model.connect(host: host, password: password, port: portValue)
    }

    // MARK: - Live stage

    private var stage: some View {
        ZStack {
            Color.black

            DisplayLayerRepresentable(sink: model.frameSink)

            if model.videoSize == .zero {
                VStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)
                    Text("正在接收画面…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.55))
                }
                .allowsHitTesting(false)
            }

            InputCaptureRepresentable(
                model: model,
                videoSize: model.videoSize,
                displayPixelWidth: CGFloat(model.activeDisplay?.pixelWidth ?? 0),
                onActivity: { mouseActivityDetected() },
                onKeyboardCaptureChanged: { captured in
                    model.showToast(captured
                        ? "键盘已交给远程；⌃⌘K 可释放给本机"
                        : "键盘已释放给本机；Tab 可切到工具栏，⌃⌘K 恢复")
                    showChrome = true
                    scheduleChromeHide()
                }
            )

        }
        .overlay(alignment: .top) {
            if showChrome {
                topBar
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            if showChrome {
                bottomBar
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = model.toast {
                ToastView(text: toast)
                    .padding(.bottom, 84)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: showChrome)
        .background(Color.black)
        .clipped()
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter { $0.isFileURL }
            guard !files.isEmpty else { return false }
            model.sendFiles(urls: files)
            return true
        }
    }

    private var volumePopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("声音")
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
                Text("\(Int(model.volume * 100))%")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: Binding(
                    get: { model.volume },
                    set: { model.setVolume($0) }
                ),
                in: 0...1
            )
            HStack {
                Button(model.muted ? "取消静音" : "静音") {
                    model.toggleMute()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.accent)
                Spacer()
                Text(model.hostAudioEnabled ? "主机声音已开启" : "主机未开启声音")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 235)
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(Theme.good)
                    .frame(width: 7, height: 7)
                Text(model.hostName.isEmpty ? "远程主机" : model.hostName)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                if model.videoSize.width > 0 {
                    Text("\(Int(model.videoSize.width))×\(Int(model.videoSize.height))")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.55))
                    if !model.videoCodec.isEmpty {
                        Text(model.videoCodec)
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Theme.accent.opacity(0.15)))
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule(style: .continuous).fill(Color.black.opacity(0.5)))
            .overlay(Capsule(style: .continuous).strokeBorder(.white.opacity(0.06), lineWidth: 1))

            Spacer(minLength: 6)

            HStack(spacing: 4) {
                displayMenu
                if model.isLocalConnection {
                    GlassIconButton(
                        icon: "cursorarrow.rays",
                        active: selfControl.isActive,
                        help: "本机自控：由本机主机注入鼠标（⌃⌘Q 退出）"
                    ) {
                        if selfControl.isActive {
                            selfControl.stop()
                        } else {
                            _ = selfControl.start()
                        }
                    }
                }
                GlassIconButton(
                    icon: "computermouse.fill",
                    active: model.relativeMouse,
                    help: "相对鼠标模式（适合 3D / FPS 游戏）"
                ) {
                    model.relativeMouse.toggle()
                }
                if model.hostAudioEnabled {
                    GlassIconButton(
                        icon: model.muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                        active: model.muted,
                        help: "声音与音量"
                    ) {
                        showVolumePopover.toggle()
                    }
                    .popover(isPresented: $showVolumePopover, arrowEdge: .top) {
                        volumePopover
                    }
                }
                GlassIconButton(icon: "paperplane.fill", help: "发送文件到主机") {
                    pickFile()
                }
                GlassIconButton(
                    icon: "chart.bar.fill",
                    active: model.showStats,
                    help: "性能统计"
                ) {
                    model.showStats.toggle()
                }
                GlassIconButton(
                    icon: isFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                    help: "全屏"
                ) {
                    NSApp.keyWindow?.toggleFullScreen(nil)
                }
                GlassIconButton(
                    icon: "xmark",
                    tint: Color(red: 1.0, green: 0.5, blue: 0.5),
                    help: "断开连接（⌃⌘Q）"
                ) {
                    model.disconnect()
                }
            }
            .padding(4)
            .background(Capsule(style: .continuous).fill(Color.black.opacity(0.5)))
            .overlay(Capsule(style: .continuous).strokeBorder(.white.opacity(0.06), lineWidth: 1))
        }
    }

    private var displayMenu: some View {
        Menu {
            ForEach(model.displays) { display in
                Button {
                    model.selectDisplay(display.id)
                } label: {
                    if display.id == model.activeDisplayID {
                        Label("\(display.name) · \(display.resolutionLabel)", systemImage: "checkmark")
                    } else {
                        Text("\(display.name) · \(display.resolutionLabel)")
                    }
                }
            }
        } label: {
            Image(systemName: model.displays.count > 1 ? "display.2" : "display")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color.white.opacity(0.10)))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("切换显示器")
    }

    private var bottomBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            if !model.transfers.isEmpty {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(model.transfers) { progress in
                        TransferRow(progress: progress) {
                            model.cancelTransfer(id: progress.id)
                        }
                    }
                    Button("打开接收文件夹") {
                        NSWorkspace.shared.open(defaultTransferDirectory())
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Theme.accent)
                }
                .padding(11)
                .frame(width: 250)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.black.opacity(0.55))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                )
            }
            Spacer(minLength: 0)
            if model.showStats {
                statsPanel
            }
        }
    }

    private var statsPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("实时性能")
                    .font(.system(size: 9.5, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(model.relativeMouse ? "相对鼠标" : "绝对鼠标")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 16) {
                StatCell(
                    value: "\(Int(model.stats.decodeFPS.rounded()))",
                    label: "FPS",
                    tint: model.stats.decodeFPS >= 50 ? Theme.good : Theme.warn
                )
                StatCell(
                    value: String(format: "%.1f", model.stats.receivedMbps),
                    label: "Mbps"
                )
                StatCell(
                    value: String(format: "%.0f", model.stats.rttMs),
                    label: "延迟 ms",
                    tint: model.stats.rttMs > 60 ? Theme.warn : .white
                )
            }
            HStack(spacing: 10) {
                if model.stats.width > 0 {
                    Text("\(model.stats.width)×\(model.stats.height)")
                }
                if !model.stats.codec.isEmpty {
                    Text(model.stats.codec)
                }
                if model.stats.droppedFrames > 0 {
                    Text("丢帧 \(model.stats.droppedFrames)")
                        .foregroundStyle(Theme.warn)
                }
            }
            .font(.system(size: 9.5))
            .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.black.opacity(0.55))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
        .frame(width: 268, alignment: .leading)
    }

    private func pickFile() {
        let panel = NSOpenPanel()
        panel.title = "发送文件到主机"
        panel.prompt = "发送"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            model.sendFiles(urls: panel.urls)
        }
    }
}
