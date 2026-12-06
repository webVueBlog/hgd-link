import SwiftUI
import Combine
import AppKit
import RemoteCore

struct HostPane: View {
    @ObservedObject var model: HostViewModel
    @State private var passwordVisible = false
    @State private var showRefreshConfirmation = false

    private let permissionTimer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(spacing: 16) {
                statusCard
                connectionCard
                unattendedCard
                if !model.transfers.isEmpty {
                    transfersCard
                }
                Spacer(minLength: 0)
            }
            .frame(width: 356)
            .frame(maxHeight: .infinity, alignment: .top)

            VStack(spacing: 16) {
                HStack(alignment: .top, spacing: 16) {
                    settingsCard
                    permissionsCard
                }
                displaysCard
                logCard
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .padding(18)
        .dropDestination(for: URL.self) { urls, _ in
            guard model.isConnected, !urls.isEmpty else { return false }
            model.sendFiles(urls: urls)
            return true
        }
        .onAppear { model.refreshPermissions() }
        .onReceive(permissionTimer) { _ in model.refreshPermissions() }
    }

    private var statusCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(model.statusColor)
                        .frame(width: 9, height: 9)
                        .shadow(color: model.statusColor.opacity(0.8), radius: 6)
                    Text(model.statusTitle)
                        .font(.system(size: 16, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                    if model.isConnected {
                        Image(systemName: "wave.3.right.circle.fill")
                            .foregroundStyle(Theme.good)
                    }
                }
                Text(model.statusDetail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if model.isRunning && !model.hasAXPermission {
                    HStack(spacing: 6) {
                        Image(systemName: "hand.raised.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.warn)
                        Text("辅助功能未授权：控制端只能观看，无法操作")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.warn)
                        Spacer(minLength: 4)
                        Button("去开启") {
                            model.openAccessibilitySettings()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                    }
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Theme.warn.opacity(0.08))
                    )
                }

                if model.isRunning && !model.hasScreenPermission {
                    HStack(spacing: 6) {
                        Image(systemName: "rectangle.badge.xmark")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.warn)
                        Text("屏幕录制未授权：控制端看不到画面")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.warn)
                        Spacer(minLength: 4)
                        Button("去开启") {
                            model.openScreenSettings()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                    }
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Theme.warn.opacity(0.08))
                    )
                }

                if model.isConnected {
                    HStack(spacing: 18) {
                        StatCell(
                            value: String(format: "%.0f", model.stats.captureFPS),
                            label: "采集 FPS",
                            tint: Theme.good
                        )
                        StatCell(
                            value: String(format: "%.1f", model.stats.sentMbps),
                            label: "Mbps"
                        )
                        StatCell(
                            value: model.stats.width > 0 ? "\(model.stats.width)×\(model.stats.height)" : "—",
                            label: model.stats.codec.isEmpty ? "分辨率" : model.stats.codec
                        )
                    }
                    .padding(.top, 2)
                }

                Button {
                    model.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: model.isRunning ? "stop.fill" : "play.fill")
                            .font(.system(size: 10, weight: .bold))
                        Text(model.isRunning ? "停止主机" : "启动主机")
                    }
                }
                .buttonStyle(PrimaryButtonStyle(
                    tint: model.isRunning ? Color(red: 0.78, green: 0.25, blue: 0.28) : Theme.accent,
                    secondaryTint: model.isRunning ? Color(red: 0.52, green: 0.13, blue: 0.18) : nil
                ))
                .padding(.top, 2)

                if model.isConnected {
                    HStack(spacing: 8) {
                        Button {
                            pickFileForClient()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "paperplane.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("发送文件")
                            }
                        }
                        .buttonStyle(SecondaryButtonStyle())

                        Button {
                            model.disconnectClient()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "person.fill.xmark")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("断开控制端")
                            }
                        }
                        .buttonStyle(SecondaryButtonStyle())
                    }
                }
            }
        }
    }

    private var connectionCard: some View {
        GlassCard(title: "连接信息") {
            VStack(alignment: .leading, spacing: 11) {
                KVRow(key: "局域网地址", value: model.primaryAddress, mono: true, copyable: true) {
                    model.copy(model.primaryAddress)
                }
                KVRow(key: "主机名", value: model.localHostName, mono: true, copyable: true) {
                    model.copy(model.localHostName)
                }
                KVRow(key: "控制端口", value: "\(HostService.controlPort)", mono: true, copyable: true) {
                    model.copy("\(HostService.controlPort)")
                }
                if model.addresses.count > 1 {
                    Text("其他地址：" + model.addresses.dropFirst().joined(separator: "  "))
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Divider().overlay(Theme.stroke)

                HStack(spacing: 10) {
                    Text("连接码")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    Text(displayedPassword)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .tracking(0.6)
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.65)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                    Button {
                        model.copy(model.password, concealed: true)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("复制连接码")
                    .accessibilityLabel("复制连接码")
                    Button {
                        passwordVisible.toggle()
                    } label: {
                        Image(systemName: passwordVisible ? "eye" : "eye.slash")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(passwordVisible ? "隐藏" : "显示")
                    .accessibilityLabel(passwordVisible ? "隐藏连接码" : "显示连接码")
                    Button {
                        showRefreshConfirmation = true
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.accent)
                    }
                    .buttonStyle(.plain)
                    .help("刷新连接码")
                    .accessibilityLabel("刷新连接码")
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    model.copy(model.password, concealed: true)
                }
                .accessibilityAction(named: "复制连接码") {
                    model.copy(model.password, concealed: true)
                }

                HStack(spacing: 10) {
                    Button {
                        model.copyConnectionInfo()
                    } label: {
                        Label("复制连接信息（地址 + 端口 + 连接码）", systemImage: "link")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.accent)
                    .accessibilityLabel("复制连接信息")
                    .accessibilityHint("包含地址、端口和连接码；控制端点粘贴即可")
                    Spacer()
                    Text("控制端点「粘贴」即可填入")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }
                .alert("刷新连接码？", isPresented: $showRefreshConfirmation) {
                    Button("刷新", role: .destructive) { model.newPassword() }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("已保存的设备需要使用新连接码；当前已连接的会话不会被断开。")
                }

                if let notice = model.credentialNotice {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "key.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                        Text(notice)
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button("知道了") { model.credentialNotice = nil }
                            .buttonStyle(.plain)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                    }
                }

                Text("在控制端输入该地址与连接码即可建立连接。连接码保存在登录钥匙串中，重启 App 后仍然有效；刷新后新连接需使用新码，已连接的会话需要手动断开。")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func pickFileForClient() {
        let panel = NSOpenPanel()
        panel.title = "发送文件到控制端"
        panel.prompt = "发送"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            model.sendFiles(urls: panel.urls)
        }
    }

    private var displayedPassword: String {
        guard passwordVisible else { return "••• •••" }
        let raw = model.password
        guard raw.count == 6 else { return raw }
        let index = raw.index(raw.startIndex, offsetBy: 3)
        return String(raw[..<index]) + " " + String(raw[index...])
    }

    private var settingsCard: some View {
        GlassCard(title: "画质与性能") {
            VStack(alignment: .leading, spacing: 11) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("画质")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(model.quality.detail)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Picker("", selection: $model.quality) {
                        ForEach(QualityPreset.allCases, id: \.self) { preset in
                            Text(preset.title).tag(preset)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .onChange(of: model.quality) { _, _ in model.applySettings() }
                }

                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("帧率")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(model.fps >= 120 ? "极致顺滑" : (model.fps >= 60 ? "流畅" : "省带宽"))
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                    }
                    Picker("", selection: $model.fps) {
                        Text("30").tag(30)
                        Text("60").tag(60)
                        Text("120").tag(120)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .onChange(of: model.fps) { _, _ in model.applySettings() }
                    if model.fps >= 120 {
                        Text("120fps 需要 120Hz 显示器与足够编码吞吐；M1 Pro 实测 1440p≈96fps、2704×1756（4.7MP）≈76fps，超出会按实际能力出帧。")
                            .font(.system(size: 9))
                            .foregroundStyle(Theme.warn.opacity(0.9))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("编码器")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("自动优先 HEVC")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                    }
                    Picker("", selection: $model.codecPreference) {
                        ForEach(CodecPreference.allCases, id: \.self) { preference in
                            Text(preference.title).tag(preference)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .onChange(of: model.codecPreference) { _, _ in model.applySettings() }
                }

                Toggle(isOn: $model.audioEnabled) {
                    Text("转发系统声音")
                        .font(.system(size: 11.5))
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .onChange(of: model.audioEnabled) { _, _ in model.applySettings() }

                Toggle(isOn: $model.clipboardEnabled) {
                    Text("同步剪贴板文字")
                        .font(.system(size: 11.5))
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .onChange(of: model.clipboardEnabled) { _, _ in model.applySettings() }

                Toggle(isOn: $model.allowIncomingFiles) {
                    Text("允许控制端发送文件（写入 Downloads，自动隔离）")
                        .font(.system(size: 11.5))
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .onChange(of: model.allowIncomingFiles) { _, _ in model.applySettings() }

                Text("修改画质、帧率、编码器或声音会在连接中实时重启画面，约 1 秒恢复。")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var unattendedCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: "power")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                    Text("无人值守")
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                }
                Toggle("登录时启动 HGD Link", isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { model.setLaunchAtLogin($0) }
                ))
                Toggle("启动后自动开始托管", isOn: Binding(
                    get: { model.autoStartHost },
                    set: { model.setAutoStartHost($0) }
                ))
                Text("需要屏幕录制 + 辅助功能授权。主机保持运行后，另一台电脑可随时连接。")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
        }
    }

    private var permissionsCard: some View {
        GlassCard(title: "系统权限") {
            VStack(alignment: .leading, spacing: 13) {
                PermissionRow(
                    title: "屏幕录制",
                    subtitle: model.hasScreenPermission ? "已可采集屏幕画面" : "用于采集主机画面",
                    granted: model.hasScreenPermission
                ) {
                    model.requestScreenPermission()
                }
                PermissionRow(
                    title: "辅助功能",
                    subtitle: model.hasAXPermission ? "已可注入鼠标键盘" : "用于远程控制鼠标键盘",
                    granted: model.hasAXPermission
                ) {
                    model.requestAccessibilityPermission()
                }
                Divider().overlay(Theme.stroke)
                HStack(spacing: 8) {
                    Button("刷新状态") {
                        model.refreshPermissions()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    Button("打开系统设置") {
                        model.openScreenSettings()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    Button("重启 App") {
                        model.restartApp()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.accent)
                }
                Text("当前 App：\(Bundle.main.bundlePath)")
                    .font(.system(size: 8.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("授权后若画面仍为黑色，请退出并重新打开本应用。")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var displaysCard: some View {
        GlassCard(title: "显示器") {
            VStack(alignment: .leading, spacing: 8) {
                if model.displays.isEmpty {
                    Text("没有检测到显示器")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.displays) { display in
                        Button {
                            model.switchToDisplay(display.id)
                        } label: {
                            HStack(spacing: 9) {
                                Image(systemName: display.isMain ? "display" : "display.2")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.white.opacity(0.65))
                                    .frame(width: 18)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(display.name)
                                        .font(.system(size: 11.5, weight: .medium))
                                    Text("\(display.resolutionLabel) · \(Int(display.pointWidth))pt")
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if model.isConnected, display.name == model.stats.displayName {
                                    Text("正在共享")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(Theme.good)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2.5)
                                        .background(Capsule().fill(Theme.good.opacity(0.12)))
                                } else if display.isMain {
                                    Text("主屏")
                                        .font(.system(size: 9, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2.5)
                                        .background(Capsule().fill(Color.white.opacity(0.07)))
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!model.isConnected)
                        .help(model.isConnected ? "点击切换到这块屏幕" : "连接后可点击切换")
                    }
                    Text("控制端连接后可点击这里或使用控制端工具条切换共享屏幕。")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                }
            }
        }
    }

    private var logCard: some View {
        GlassCard(title: "运行日志") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        model.copyDiagnostics()
                    } label: {
                        Label("复制诊断信息", systemImage: "doc.on.doc")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.accent)
                    Spacer()
                    Text("不含连接码/IP")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            if model.logs.isEmpty {
                                Text("等待运行…")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(Array(model.logs.suffix(120).enumerated()), id: \.offset) { _, line in
                                    Text(line)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.white.opacity(0.62))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .textSelection(.enabled)
                                }
                            }
                            Color.clear.frame(height: 1).id("bottom")
                        }
                    }
                    .frame(minHeight: 70, maxHeight: .infinity)
                    .onChange(of: model.logs.count) { _, _ in
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo("bottom", anchor: .bottom)
                        }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var transfersCard: some View {
        GlassCard(title: "文件传输") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(model.transfers) { progress in
                    TransferRow(progress: progress) {
                        model.cancelTransfer(id: progress.id)
                    }
                }
                Button("打开接收文件夹") {
                    NSWorkspace.shared.open(defaultTransferDirectory())
                }
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Theme.accent)
            }
        }
    }
}
