import SwiftUI
import AppKit
import CoreImage.CIFilterBuiltins

/// 统一 macOS HIG 字体层级规范（全面杜绝 10pt/10.5pt 过小字体，确保 Retina 屏下清晰舒适）
enum AppFont {
    static let heroTitle = Font.system(size: 22, weight: .bold, design: .rounded)
    static let pageTitle = Font.system(size: 17, weight: .bold)
    static let sectionTitle = Font.system(size: 15, weight: .semibold)
    static let navItem = Font.system(size: 13.5, weight: .medium)
    static let navItemActive = Font.system(size: 13.5, weight: .semibold)
    static let body = Font.system(size: 13, weight: .regular)
    static let bodyMedium = Font.system(size: 13, weight: .medium)
    static let bodySemibold = Font.system(size: 13, weight: .semibold)
    static let secondary = Font.system(size: 12.5, weight: .regular)
    static let caption = Font.system(size: 12, weight: .medium)
    static let captionRegular = Font.system(size: 12, weight: .regular)
    static let mono = Font.system(size: 12.5, design: .monospaced)
    static let monoSmall = Font.system(size: 12, design: .monospaced)
}

/// 精致的 macOS 悬浮高亮修饰器，让每个可点击条目都具备大厂级桌面触感
struct HoverHighlightModifier: ViewModifier {
    var cornerRadius: CGFloat = 9
    var isSelected: Bool = false
    var accent: Color = .accentColor
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(backgroundColor)
            )
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.14)) {
                    isHovering = hovering
                }
            }
    }

    private var backgroundColor: Color {
        if isSelected {
            return accent.opacity(isHovering ? 0.19 : 0.14)
        }
        return isHovering ? Color.primary.opacity(0.06) : Color.clear
    }
}

extension View {
    func hoverHighlight(cornerRadius: CGFloat = 9, isSelected: Bool = false, accent: Color = .accentColor) -> some View {
        modifier(HoverHighlightModifier(cornerRadius: cornerRadius, isSelected: isSelected, accent: accent))
    }
}

/// 统一的大厂级 macOS 卡片容器，带清晰的层次对比与深浅色自适应边框
struct SurfaceCard<Content: View>: View {
    var padding: CGFloat = 18
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.085), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.03), radius: 6, x: 0, y: 2)
    }
}

/// 状态徽章胶囊（升级为清晰可读的 12pt 字号与舒适内边距）
struct StatusPill: View {
    var text: String
    var icon: String? = nil
    var tint: Color = .accentColor

    var body: some View {
        HStack(spacing: 5) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .foregroundStyle(tint)
        .background(
            Capsule(style: .continuous)
                .fill(tint.opacity(0.13))
        )
    }
}

/// 区域标题栏（清晰 15pt 标题 + 12.5pt 副标题）
struct SectionHeaderRow<Trailing: View>: View {
    var title: String
    var subtitle: String? = nil
    var icon: String
    @ViewBuilder var trailing: Trailing

    init(title: String, subtitle: String? = nil, icon: String, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 11) {
            Image(systemName: icon)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 30, height: 30)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(AppFont.sectionTitle)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
    }
}

/// 真实 iOS App Icon 显示视图
struct ProjectAppIconView: View {
    var iconPath: String?
    var fallbackTitle: String
    var size: CGFloat = 44

    var body: some View {
        Group {
            if let path = iconPath, let nsImage = NSImage(contentsOfFile: path) {
                Image(nsImage: nsImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            } else {
                ZStack {
                    LinearGradient(
                        colors: [Color(red: 0.22, green: 0.42, blue: 0.96), Color(red: 0.10, green: 0.78, blue: 0.92)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Text(String(fallbackTitle.prefix(1)).uppercased())
                        .font(.system(size: size * 0.44, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.10), radius: 3, x: 0, y: 1.5)
    }
}

/// 二维码渲染视图
struct QRCodeImageView: View {
    var content: String
    var size: CGFloat = 170

    var body: some View {
        if let nsImage = generateQR(from: content) {
            Image(nsImage: nsImage)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .padding(10)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
            Image(systemName: "qrcode")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
        }
    }

    private func generateQR(from string: String) -> NSImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else { return nil }
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
    }
}

enum ClipboardHelper {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

enum FormatHelper {
    /// 友好格式化字节数，避免中文界面出现英文 "Zero KB"
    static func bytes(_ count: Int64) -> String {
        guard count > 0 else { return "0 MB" }
        return ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }
}

/// 支持明文 / 密文一键切换（眼睛图标）的密钥输入框：
/// - API Key / Token / 加签密钥默认明文显示，便于核对与粘贴，同时支持一键切换密文防录屏泄露；
/// - 密码类字段支持设置 defaultRevealed = false，默认掩码并随时可点击眼睛查看明文。
struct RevealableSecretField: View {
    let placeholder: String
    @Binding var text: String
    var useMonospace: Bool
    @State private var isRevealed: Bool

    init(
        _ placeholder: String,
        text: Binding<String>,
        defaultRevealed: Bool = true,
        useMonospace: Bool = true
    ) {
        self.placeholder = placeholder
        self._text = text
        self.useMonospace = useMonospace
        self._isRevealed = State(initialValue: defaultRevealed)
    }

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if isRevealed {
                    TextField(placeholder, text: $text)
                } else {
                    SecureField(placeholder, text: $text)
                }
            }
            .textFieldStyle(.plain)
            .font(useMonospace ? AppFont.mono : AppFont.body)

            Button {
                isRevealed.toggle()
            } label: {
                Image(systemName: isRevealed ? "eye.slash" : "eye")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isRevealed ? "隐藏内容（共享屏幕或录屏时防泄露）" : "显示明文")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.9)
        )
    }
}
