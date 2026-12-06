import SwiftUI
import RemoteCore

enum Theme {
    static let background = Color(red: 0.055, green: 0.06, blue: 0.075)
    static let card = Color.white.opacity(0.045)
    static let cardStrong = Color.white.opacity(0.075)
    static let stroke = Color.white.opacity(0.08)
    static let accent = Color(red: 0.25, green: 0.62, blue: 1.0)
    static let accentDeep = Color(red: 0.42, green: 0.32, blue: 1.0)
    static let good = Color(red: 0.30, green: 0.86, blue: 0.62)
    static let warn = Color(red: 1.0, green: 0.66, blue: 0.3)
}

struct AppBackground: View {
    var body: some View {
        ZStack {
            Theme.background
            RadialGradient(
                colors: [Theme.accent.opacity(0.10), .clear],
                center: .topLeading,
                startRadius: 0,
                endRadius: 620
            )
            RadialGradient(
                colors: [Theme.accentDeep.opacity(0.08), .clear],
                center: .bottomTrailing,
                startRadius: 0,
                endRadius: 520
            )
        }
        .ignoresSafeArea()
    }
}

struct GlassCard<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(1.1)
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
            }
            content
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Theme.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.stroke, lineWidth: 1)
        )
    }
}

struct StatCell: View {
    let value: String
    let label: String
    var tint: Color = .white

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
            Text(label)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
        }
    }
}

struct GlassIconButton: View {
    let icon: String
    var active = false
    var tint: Color = .white
    var help: String = ""
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(active ? Color.black.opacity(0.85) : tint.opacity(0.9))
                .frame(width: 30, height: 30)
                .background(
                    Circle().fill(active ? Theme.accent : Color.white.opacity(0.10))
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var tint: Color = Theme.accent
    var secondaryTint: Color?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [tint, secondaryTint ?? tint.blend(with: Theme.accentDeep, by: 0.45)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .opacity(configuration.isPressed ? 0.8 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white.opacity(0.9))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.white.opacity(configuration.isPressed ? 0.13 : 0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

extension Color {
    func blend(with other: Color, by fraction: Double) -> Color {
        let a = NSColor(self).usingColorSpace(.sRGB) ?? .blue
        let b = NSColor(other).usingColorSpace(.sRGB) ?? .blue
        let f = min(max(fraction, 0), 1)
        return Color(
            red: Double(a.redComponent) * (1 - f) + Double(b.redComponent) * f,
            green: Double(a.greenComponent) * (1 - f) + Double(b.greenComponent) * f,
            blue: Double(a.blueComponent) * (1 - f) + Double(b.blueComponent) * f
        )
    }
}

struct PermissionRow: View {
    let title: String
    let subtitle: String
    let granted: Bool
    let action: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: granted ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                .font(.system(size: 15))
                .foregroundStyle(granted ? Theme.good : Theme.warn)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            if granted {
                Text("已授权")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Theme.good)
            } else {
                Button("去授权", action: action)
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.accent)
            }
        }
    }
}

struct TransferRow: View {
    let progress: TransferProgress
    var onCancel: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: progress.direction == .sending ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(progress.failed ? Color.red.opacity(0.8) : (progress.direction == .sending ? Theme.accent : Theme.good))
                Text(progress.fileName)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if progress.failed {
                    Text("失败")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.red.opacity(0.9))
                } else if progress.finished {
                    Text("完成")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.good)
                } else {
                    Text("\(Int(progress.fraction * 100))%")
                        .font(.system(size: 10, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    if let onCancel {
                        Button(action: onCancel) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("取消传输")
                    }
                }
            }
            ProgressView(value: progress.failed ? 1 : progress.fraction)
                .progressViewStyle(.linear)
                .tint(progress.failed ? .red.opacity(0.7) : (progress.direction == .sending ? Theme.accent : Theme.good))
                .controlSize(.small)
        }
    }
}

struct KVRow: View {
    let key: String
    let value: String
    var mono = false
    var copyable = false
    var copy: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            Text(key)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: mono ? 12 : 11.5, weight: mono ? .medium : .regular, design: mono ? .monospaced : .default))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
            if copyable, let copy {
                Button(action: copy) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("复制")
            }
        }
    }
}

struct FormField: View {
    let label: String
    let placeholder: String
    @Binding var text: String
    var width: CGFloat?
    var secure: Bool = false
    var trailingButtonTitle: String?
    var trailingAction: (() -> Void)?
    var onSubmit: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Group {
                if secure {
                    SecureField(placeholder, text: $text)
                } else {
                    TextField(placeholder, text: $text)
                }
            }
                .accessibilityLabel(Text(label))
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .padding(.horizontal, 10)
                .padding(.trailing, trailingButtonTitle == nil ? 0 : 42)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.07))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                )
                .overlay(alignment: .trailing) {
                    if let title = trailingButtonTitle, let action = trailingAction {
                        Button(title, action: action)
                            .buttonStyle(.plain)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                            .padding(.trailing, 10)
                            .accessibilityLabel("粘贴连接信息")
                            .accessibilityHint("从剪贴板填入地址、端口和连接码")
                    }
                }
                .frame(width: width)
                .onSubmit { onSubmit?() }
        }
    }
}

struct ModeSwitch: View {
    @Binding var mode: Int

    var body: some View {
        HStack(spacing: 3) {
            button(title: "作为主机", icon: "rectangle.on.rectangle", tag: 0)
            button(title: "控制远程", icon: "display", tag: 1)
        }
        .padding(3)
        .background(Capsule(style: .continuous).fill(Color.white.opacity(0.06)))
    }

    private func button(title: String, icon: String, tag: Int) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) { mode = tag }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(mode == tag ? .white : .secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(
                Capsule(style: .continuous)
                    .fill(mode == tag ? Color.white.opacity(0.12) : Color.clear)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct LogoMark: View {
    var size: CGFloat = 30

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Theme.accent, Theme.accentDeep],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: size, height: size)
            Image(systemName: "rectangle.inset.filled.and.person.filled")
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(.white)
        }
    }
}

struct ToastView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.white.opacity(0.92))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.black.opacity(0.65))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            )
            .transition(.opacity.combined(with: .move(edge: .bottom)))
    }
}
