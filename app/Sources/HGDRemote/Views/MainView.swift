import SwiftUI
import RemoteCore

struct MainView: View {
    @StateObject private var host = HostViewModel.shared
    @StateObject private var client = ClientViewModel.shared
    @StateObject private var uiState = ClientUIState.shared
    @State private var mode = 0

    var body: some View {
        ZStack {
            AppBackground()

            VStack(spacing: 0) {
                if !uiState.hideHeader {
                    header
                    Rectangle()
                        .fill(Theme.stroke)
                        .frame(height: 1)
                        .transition(.opacity)
                }
                Group {
                    if mode == 0 {
                        HostPane(model: host)
                    } else {
                        ClientPane(model: client)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 880, minHeight: 600)
        .preferredColorScheme(.dark)
        .overlay(alignment: .top) {
            if mode == 0, let toast = host.toast {
                ToastView(text: toast)
                    .padding(.top, 72)
            }
        }
        .onAppear(perform: handleLaunchArguments)
    }

    /// Development hooks for automated end-to-end testing:
    ///   --auto-host
    ///   --auto-client <host> <port> <code>
    private func handleLaunchArguments() {
        let arguments = CommandLine.arguments
        if arguments.contains("--auto-host") {
            host.start()
        }
        if let index = arguments.firstIndex(of: "--auto-client"), arguments.count > index + 3 {
            let address = arguments[index + 1]
            let port = UInt16(arguments[index + 2]) ?? HostService.controlPort
            let code = arguments[index + 3]
            mode = 1
            client.connect(host: address, password: code, port: port)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            LogoMark(size: 30)

            VStack(alignment: .leading, spacing: 1) {
                Text("HGD 远程")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                Text("高清 · 高帧率 · 局域网直连")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 12)

            ModeSwitch(mode: $mode)

            Spacer(minLength: 12)

            statusBadge
                .frame(minWidth: 126, alignment: .trailing)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Theme.background.opacity(0.6))
    }

    private var statusBadge: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(mode == 0 ? host.statusColor : (client.isConnected ? Theme.good : .secondary))
                .frame(width: 6, height: 6)
            Text(mode == 0 ? host.statusTitle : client.statusText)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule(style: .continuous).fill(Color.white.opacity(0.05)))
    }
}
