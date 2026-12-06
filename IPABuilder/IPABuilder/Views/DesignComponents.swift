import SwiftUI
import AppKit

/// 统一大厂同心圆角层级规范（全站严格使用 style: .continuous 苹果超椭圆平滑曲线）
enum AppRadius {
    static let floatingBar: CGFloat = 18  // 全局悬浮迷你构建条 / 拖放弹层
    static let card: CGFloat = 15         // 主卡片容器 (SurfaceCard)
    static let innerCard: CGFloat = 11    // 嵌套子卡片（打包类型卡、指标卡、结果卡、主题卡、队列行）
    static let control: CGFloat = 9       // 侧边栏项、分发/通知芯片、分段底槽
    static let input: CGFloat = 8         // 输入框、搜索框、代码日志框、缩略图内框
    static let badge: CGFloat = 6         // 微型标签与图标底框
}

/// 统一大厂精细描边规范（彻底告别粗糙过粗的 1.5~2pt 灰框，采用 Retina 精细高光描边）
enum AppStroke {
    static let hairline: CGFloat = 0.75   // 常态高光玻璃细边
    static let selected: CGFloat = 1.25   // 选中态主题渐变细边
}

/// 统一大厂字体层级规范（Google Fonts Plus Jakarta Sans + Inter + JetBrains Mono，按字重精准级联系统苹方）：
/// - 标题与核心数字指标：Plus Jakarta Sans（现代几何优雅感）
/// - 界面正文与控件标签：Inter（高清晰光学字号，Linear / Raycast / Figma 同款）
/// - 构建日志、Bundle ID、UDID、Commit Hash：JetBrains Mono（开发者首选等宽字体）
enum AppFont {
    static var heroTitle: Font { AppTypography.font(role: .display, size: 22, weight: .bold) }
    static var pageTitle: Font { AppTypography.font(role: .display, size: 17, weight: .bold) }
    static var sectionTitle: Font { AppTypography.font(role: .display, size: 15, weight: .semibold) }
    static var metricNumber: Font { AppTypography.font(role: .display, size: 20, weight: .bold) }
    static var navItem: Font { AppTypography.font(role: .ui, size: 13.5, weight: .medium) }
    static var navItemActive: Font { AppTypography.font(role: .ui, size: 13.5, weight: .semibold) }
    static var body: Font { AppTypography.font(role: .ui, size: 13, weight: .regular) }
    static var bodyMedium: Font { AppTypography.font(role: .ui, size: 13, weight: .medium) }
    static var bodySemibold: Font { AppTypography.font(role: .ui, size: 13, weight: .semibold) }
    static var secondary: Font { AppTypography.font(role: .ui, size: 12.5, weight: .regular) }
    static var caption: Font { AppTypography.font(role: .ui, size: 12, weight: .medium) }
    static var captionRegular: Font { AppTypography.font(role: .ui, size: 12, weight: .regular) }
    static var mono: Font { AppTypography.font(role: .mono, size: 12.5, weight: .regular) }
    static var monoMedium: Font { AppTypography.font(role: .mono, size: 12.5, weight: .medium) }
    static var monoSmall: Font { AppTypography.font(role: .mono, size: 11.8, weight: .regular) }

    static func display(_ size: CGFloat, weight: AppTypography.Weight = .bold) -> Font {
        AppTypography.font(role: .display, size: size, weight: weight)
    }

    static func ui(_ size: CGFloat, weight: AppTypography.Weight = .regular) -> Font {
        AppTypography.font(role: .ui, size: size, weight: weight)
    }

    static func code(_ size: CGFloat, weight: AppTypography.Weight = .regular) -> Font {
        AppTypography.font(role: .mono, size: size, weight: weight)
    }
}

/// 精致的 macOS 悬浮高亮修饰器，让每个可点击条目都具备大厂级桌面触感
struct HoverHighlightModifier: ViewModifier {
    var cornerRadius: CGFloat = 9
    var isSelected: Bool = false
    var accent: Color = .accentColor
    @State private var isHovering = false
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .background {
                if colorScheme == .light {
                    ZStack {
                        if isSelected {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .fill(Color.white.opacity(isHovering ? 0.84 : 0.72))
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .fill(accent.opacity(isHovering ? 0.16 : 0.12))
                        } else if isHovering {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .fill(Color.white.opacity(0.48))
                        }
                    }
                } else {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(darkBackgroundColor)
                }
            }
            .onHover { hovering in
                isHovering = hovering
            }
    }

    private var darkBackgroundColor: Color {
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

/// 侧边栏极速按压反馈按钮样式：鼠标按下瞬间（mouseDown）即给干脆的轻压反馈，消除普通 plain 按钮在抬起前无响应的迟钝感
struct SidebarPressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .opacity(configuration.isPressed ? 0.84 : 1.0)
            .animation(.easeOut(duration: 0.07), value: configuration.isPressed)
    }
}

/// 统一的大厂级 macOS 卡片容器（v1.1.0 V2：Obsidian Glass Studio / Warm Ceramic Liquid Glass 光学材质升级）：
/// - 夜间模式：烟熏炭黑通透 Liquid Glass + 顶向微光光泽层 + 左上 0.75pt 折射高光描边；
/// - 白天模式：温润霜白瓷质 Liquid Glass + 顶光纯白内倒角 + 外圈冷调细轮廓；
/// - 切换至「纯净极简」模式时自动回归原生高对比度纯色卡片。
struct SurfaceCard<Content: View>: View {
    var padding: CGFloat = 18
    @ViewBuilder var content: Content

    @Environment(\.isGlassBackdropEnabled) private var isGlassEnabled
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        content
            .padding(padding)
            .background {
                if isGlassEnabled {
                    // 关键图形学约束：绝不在包含 .ultraThinMaterial 的容器外层叠加 .shadow()！
                    // macOS CoreAnimation 对带阴影的视图会触发离屏光栅化，直接破坏 CABackdropLayer 实时毛玻璃透视。
                    ZStack {
                        RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                            .fill(.ultraThinMaterial)
                        if colorScheme == .dark {
                            RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color(red: 0.12, green: 0.135, blue: 0.175).opacity(0.40),
                                            Color(red: 0.085, green: 0.10, blue: 0.135).opacity(0.36)
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                        } else {
                            RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color.white.opacity(0.68),
                                            Color(red: 1.0, green: 1.0, blue: 0.992).opacity(0.54)
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                        }
                    }
                } else {
                    RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                        .shadow(color: .black.opacity(0.04), radius: 8, x: 0, y: 3)
                }
            }
            .overlay {
                if isGlassEnabled && colorScheme == .light {
                    // 白天模式双层光学倒角：内缘顶光纯白高光 + 外圈冷蓝灰 0.75pt 轮廓线，彻底告别“白叠白”扁平感
                    ZStack {
                        RoundedRectangle(cornerRadius: AppRadius.card - 0.75, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.96), Color.white.opacity(0.30), Color.white.opacity(0.06)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1.0
                            )
                            .padding(0.75)
                        RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                            .strokeBorder(Color(red: 0.08, green: 0.14, blue: 0.26).opacity(0.11), lineWidth: AppStroke.hairline)
                    }
                } else {
                    RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: isGlassEnabled
                                    ? [
                                        Color.white.opacity(0.24),
                                        Color.white.opacity(0.09),
                                        Color.white.opacity(0.04)
                                    ]
                                    : [Color.primary.opacity(0.10), Color.primary.opacity(0.06)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: AppStroke.hairline
                        )
                }
            }
    }
}

/// 旗舰级物理触感主操作按钮样式（顶部 1pt 内高光 + 极微上下明度梯度 + 零离屏阴影 + 干脆按压回弹）
struct TactilePrimaryButtonStyle: ButtonStyle {
    var accent: Color = .accentColor
    var cornerRadius: CGFloat = 10
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                accent.opacity(isEnabled ? (configuration.isPressed ? 0.90 : 1.0) : 0.45),
                                accent.opacity(isEnabled ? (configuration.isPressed ? 0.78 : 0.84) : 0.36)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            }
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.38), Color.white.opacity(0.08), Color.black.opacity(0.18)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.85
                    )
            )
            .scaleEffect(configuration.isPressed ? 0.982 : 1.0)
            .animation(.easeOut(duration: 0.10), value: configuration.isPressed)
    }
}

/// App 图标自适应环境光晕（Visual Heartbeat：提取当前 iOS 工程 App Icon 主色，在概览页 Hero 后方渲染克制柔光）
struct AppIconAmbientGlow: View {
    let iconPath: String?
    var fallbackAccent: Color = .accentColor
    @Environment(\.colorScheme) private var colorScheme

    private var glowColor: Color {
        if let rgb = MediaCacheService.shared.dominantAccentRGB(forIconPath: iconPath) {
            return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
        }
        return fallbackAccent
    }

    var body: some View {
        RadialGradient(
            colors: [
                glowColor.opacity(colorScheme == .dark ? 0.26 : 0.17),
                glowColor.opacity(colorScheme == .dark ? 0.08 : 0.05),
                Color.clear
            ],
            center: .init(x: 0.14, y: 0.36),
            startRadius: 8,
            endRadius: 240
        )
        .allowsHitTesting(false)
    }
}

/// 硬件加速骨架屏占位块（替代扫描/解包态呆板转圈，呈现 Raycast / Craft 级微动效体验）
struct StudioShimmerBlock: View {
    var height: CGFloat = 16
    var width: CGFloat? = nil
    var cornerRadius: CGFloat = 6

    @State private var phase: CGFloat = -0.8
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let baseColor = colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.065)
        let highlightColor = colorScheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.75)

        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(baseColor)
            .frame(width: width, height: height)
            .overlay {
                if !reduceMotion {
                    GeometryReader { geo in
                        LinearGradient(
                            colors: [.clear, highlightColor, .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: max(60, geo.size.width * 0.45))
                        .offset(x: phase * (geo.size.width + 80))
                    }
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                }
            }
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 1.35).repeatForever(autoreverses: false)) {
                    phase = 1.2
                }
            }
    }
}

/// 工程深度扫描骨架屏（替代 ProjectOverviewView 纯文字转圈）
struct ProjectScanSkeletonView: View {
    let projectPath: String

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SurfaceCard(padding: 20) {
                HStack(spacing: 18) {
                    StudioShimmerBlock(height: 68, width: 68, cornerRadius: 16)
                    VStack(alignment: .leading, spacing: 10) {
                        StudioShimmerBlock(height: 22, width: 200, cornerRadius: 7)
                        HStack(spacing: 8) {
                            StudioShimmerBlock(height: 20, width: 78, cornerRadius: 10)
                            StudioShimmerBlock(height: 20, width: 96, cornerRadius: 10)
                            StudioShimmerBlock(height: 20, width: 84, cornerRadius: 10)
                        }
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在深度扫描 iOS 工程与 Git 上下文 · \(projectPath)")
                                .font(AppFont.monoSmall)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    Spacer()
                }
            }

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 18),
                    GridItem(.flexible(), spacing: 18)
                ],
                spacing: 18
            ) {
                SurfaceCard(padding: 18) {
                    VStack(alignment: .leading, spacing: 12) {
                        StudioShimmerBlock(height: 18, width: 150)
                        Divider()
                        StudioShimmerBlock(height: 14)
                        StudioShimmerBlock(height: 14)
                        StudioShimmerBlock(height: 14, width: 220)
                    }
                }
                SurfaceCard(padding: 18) {
                    VStack(alignment: .leading, spacing: 12) {
                        StudioShimmerBlock(height: 18, width: 140)
                        Divider()
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                            StudioShimmerBlock(height: 62, cornerRadius: 11)
                            StudioShimmerBlock(height: 62, cornerRadius: 11)
                            StudioShimmerBlock(height: 62, cornerRadius: 11)
                            StudioShimmerBlock(height: 62, cornerRadius: 11)
                        }
                    }
                }
            }
        }
    }
}

/// IPA 深度解包体检骨架屏
struct IPAInspectSkeletonView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SurfaceCard(padding: 22) {
                HStack(spacing: 18) {
                    StudioShimmerBlock(height: 64, width: 64, cornerRadius: 15)
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 9) {
                            ProgressView().controlSize(.small)
                            Text("正在深度解包并体检 IPA 安装包...")
                                .font(AppFont.sectionTitle)
                        }
                        Text("正在解析签名证书、内嵌描述文件、App Store 提审合规项与包体积分布")
                            .font(AppFont.secondary)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            StudioShimmerBlock(height: 18, width: 90, cornerRadius: 9)
                            StudioShimmerBlock(height: 18, width: 110, cornerRadius: 9)
                            StudioShimmerBlock(height: 18, width: 80, cornerRadius: 9)
                        }
                    }
                    Spacer()
                }
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 18), GridItem(.flexible(), spacing: 18)], spacing: 18) {
                SurfaceCard(padding: 18) {
                    VStack(alignment: .leading, spacing: 12) {
                        StudioShimmerBlock(height: 18, width: 140)
                        StudioShimmerBlock(height: 14)
                        StudioShimmerBlock(height: 14, width: 200)
                        StudioShimmerBlock(height: 46, cornerRadius: 10)
                    }
                }
                SurfaceCard(padding: 18) {
                    VStack(alignment: .leading, spacing: 12) {
                        StudioShimmerBlock(height: 18, width: 130)
                        StudioShimmerBlock(height: 22, cornerRadius: 8)
                        StudioShimmerBlock(height: 14)
                        StudioShimmerBlock(height: 14, width: 180)
                    }
                }
            }
        }
    }
}

/// 统一精细玻璃描边修饰器（支持静态内嵌卡片与选中态渐变高光细边；白天模式自动增强轮廓锐度）
struct InteractiveGlassBorderModifier: ViewModifier {
    var isSelected: Bool
    var cornerRadius: CGFloat
    var accent: Color
    var secondaryAccent: Color
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: isSelected
                            ? [
                                accent.opacity(colorScheme == .dark ? 0.88 : 0.96),
                                secondaryAccent.opacity(colorScheme == .dark ? 0.58 : 0.70)
                            ]
                            : (colorScheme == .dark
                                ? [Color.white.opacity(0.14), Color.primary.opacity(0.07)]
                                : [Color(red: 0.08, green: 0.15, blue: 0.30).opacity(0.11), Color(red: 0.08, green: 0.15, blue: 0.30).opacity(0.16)]),
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: isSelected ? AppStroke.selected : AppStroke.hairline
                )
        )
    }
}

/// 语义化内嵌控件槽背景（白天呈现清透纯白瓷槽，夜间保持极简深邃微透，彻底解决白天子控件灰蒙模糊问题）
struct ElevatedInnerWellBackground: View {
    var cornerRadius: CGFloat = AppRadius.innerCard
    var isSelected: Bool = false
    var accent: Color = .accentColor
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            if colorScheme == .light {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.white.opacity(isSelected ? 0.82 : 0.56))
                if isSelected {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(accent.opacity(0.10))
                }
            } else {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(isSelected ? accent.opacity(0.11) : Color.primary.opacity(0.03))
            }
        }
    }
}

extension View {
    func interactiveGlassBorder(
        isSelected: Bool,
        cornerRadius: CGFloat = AppRadius.innerCard,
        accent: Color = .accentColor,
        secondaryAccent: Color? = nil
    ) -> some View {
        modifier(
            InteractiveGlassBorderModifier(
                isSelected: isSelected,
                cornerRadius: cornerRadius,
                accent: accent,
                secondaryAccent: secondaryAccent ?? accent.opacity(0.65)
            )
        )
    }
}

/// 硬件加速流光渐变进度条（60/120fps 原生 SwiftUI 零依赖动效）
struct ShimmerProgressBar: View {
    var progress: Double
    var accent: Color = .accentColor
    var secondaryAccent: Color = .accentColor.opacity(0.7)
    var isAnimating: Bool = false

    @State private var shimmerPhase: CGFloat = -0.6

    var body: some View {
        GeometryReader { geo in
            let clamped = max(0, min(1, progress))
            let fillWidth = max(clamped > 0 ? 8 : 0, geo.size.width * clamped)

            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.09))

                Capsule(style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [accent, secondaryAccent],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: fillWidth)
                    .overlay {
                        if isAnimating && clamped > 0.02 && clamped < 1.0 {
                            LinearGradient(
                                colors: [Color.white.opacity(0.0), Color.white.opacity(0.45), Color.white.opacity(0.0)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: max(48, fillWidth * 0.45))
                            .offset(x: shimmerPhase * fillWidth)
                            .clipShape(Capsule(style: .continuous))
                        }
                    }
                    .animation(.spring(response: 0.35, dampingFraction: 0.85), value: clamped)
            }
        }
        .onAppear {
            guard isAnimating else { return }
            withAnimation(.linear(duration: 1.45).repeatForever(autoreverses: false)) {
                shimmerPhase = 1.2
            }
        }
        .onChange(of: isAnimating) { _, active in
            if active {
                shimmerPhase = -0.6
                withAnimation(.linear(duration: 1.45).repeatForever(autoreverses: false)) {
                    shimmerPhase = 1.2
                }
            }
        }
    }
}

/// 状态徽章胶囊（升级为清晰可读的 12pt 字号与舒适内边距；白天瓷釉细描边 + 夜间自动高光前景防融色）
struct StatusPill: View {
    var text: String
    var icon: String? = nil
    var tint: Color = .accentColor
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appAccentPalette) private var appAccentPalette

    private var resolvedForegroundTint: Color {
        guard colorScheme == .dark else { return tint }
        if tint == .accentColor {
            return appAccentPalette.readableForeground(for: .dark)
        }
        if tint == .blue {
            return Color(red: 0.48, green: 0.80, blue: 1.00)
        }
        if tint == .indigo {
            return Color(red: 0.68, green: 0.66, blue: 1.00)
        }
        if tint == .purple {
            return Color(red: 0.80, green: 0.64, blue: 1.00)
        }
        return tint
    }

    var body: some View {
        let fg = resolvedForegroundTint
        HStack(spacing: 5) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
            }
            Text(text)
                .font(AppFont.ui(12, weight: colorScheme == .light ? .semibold : .medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .foregroundStyle(fg)
        .background {
            if colorScheme == .light {
                ZStack {
                    Capsule(style: .continuous).fill(Color.white.opacity(0.65))
                    Capsule(style: .continuous).fill(tint.opacity(0.13))
                }
            } else {
                ZStack {
                    Capsule(style: .continuous).fill(Color.black.opacity(0.32))
                    Capsule(style: .continuous).fill(fg.opacity(0.16))
                }
            }
        }
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder(
                    fg.opacity(colorScheme == .light ? 0.24 : 0.42),
                    lineWidth: AppStroke.hairline
                )
        }
    }
}

/// 统一 macOS 系统设置级开关行组件：左图标 + 标题/说明上下排布 + 右侧开关严格垂线对齐
struct SettingsToggleRow: View {
    var icon: String? = nil
    var title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool
    var compact: Bool = false

    @Environment(\.appAccentPalette) private var appAccentPalette

    var body: some View {
        HStack(spacing: compact ? 9 : 11) {
            if let icon {
                StudioSectionBadge(
                    icon: icon,
                    fallbackAccent: appAccentPalette.color,
                    size: compact ? 24 : 26
                )
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(compact ? AppFont.caption : AppFont.bodyMedium)
                    .foregroundStyle(.primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 12)

            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(appAccentPalette.color)
                .fixedSize()
        }
        .padding(.horizontal, compact ? 10 : 12)
        .padding(.vertical, compact ? 7.5 : 10)
    }
}

/// 等宽液态玻璃下拉选择器：彻底解决 macOS 原生 NSPopUpButton 宽度随菜单文案跳动与留白割裂问题
struct GlassMenuPicker<Item: Hashable>: View {
    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String
    var placeholder: String = "请选择..."

    @State private var isHovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appAccentPalette) private var appAccentPalette

    private var displayTitle: String {
        if items.contains(selection) {
            return title(selection)
        }
        let fallback = title(selection)
        return fallback.isEmpty ? placeholder : fallback
    }

    var body: some View {
        Menu {
            ForEach(items, id: \.self) { item in
                Button {
                    selection = item
                } label: {
                    if item == selection {
                        Label(title(item), systemImage: "checkmark")
                    } else {
                        Text(title(item))
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Text(displayTitle)
                    .font(AppFont.bodyMedium)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 11)
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .background {
                RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                    .fill(
                        colorScheme == .light
                            ? Color.white.opacity(isHovering ? 0.90 : 0.74)
                            : Color.white.opacity(isHovering ? 0.11 : 0.07)
                    )
            }
            .overlay {
                RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                    .strokeBorder(
                        isHovering
                            ? appAccentPalette.readableForeground(for: colorScheme).opacity(0.45)
                            : (colorScheme == .light ? Color.black.opacity(0.11) : Color.white.opacity(0.14)),
                        lineWidth: AppStroke.hairline
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
    }
}

/// 等宽液态玻璃分段选择器：所有选项均分父容器宽度，与 GlassMenuPicker 严格共享同一左右边界与 30pt 高度
struct GlassSegmentedControl<Item: Hashable>: View {
    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appAccentPalette) private var appAccentPalette

    var body: some View {
        let fgAccent = appAccentPalette.readableForeground(for: colorScheme)
        HStack(spacing: 3) {
            ForEach(items, id: \.self) { item in
                let active = item == selection
                Button {
                    withAnimation(.snappy(duration: 0.16, extraBounce: 0)) {
                        selection = item
                    }
                } label: {
                    Text(title(item))
                        .font(AppFont.ui(12, weight: active ? .semibold : .medium))
                        .foregroundStyle(
                            active
                                ? (colorScheme == .dark ? Color.primary : fgAccent)
                                : Color.secondary
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                        .background {
                            if active {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                        .fill(colorScheme == .light ? Color.white.opacity(0.94) : Color.white.opacity(0.13))
                                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                        .fill(appAccentPalette.color.opacity(colorScheme == .light ? 0.12 : 0.22))
                                }
                                .overlay {
                                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                        .strokeBorder(
                                            fgAccent.opacity(colorScheme == .light ? 0.34 : 0.44),
                                            lineWidth: AppStroke.hairline
                                        )
                                }
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .frame(maxWidth: .infinity)
        .frame(height: 30)
        .background {
            RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                .fill(colorScheme == .light ? Color.black.opacity(0.05) : Color.black.opacity(0.24))
        }
        .overlay {
            RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                .strokeBorder(
                    colorScheme == .light ? Color.black.opacity(0.09) : Color.white.opacity(0.11),
                    lineWidth: AppStroke.hairline
                )
        }
    }
}

/// 区域标题栏（v1.1.0 Direction A：统一采用精工圆角立体徽章 + 15pt 标题 + 12.5pt 副标题）
struct SectionHeaderRow<Trailing: View>: View {
    var title: String
    var subtitle: String? = nil
    var icon: String
    var badgeColors: [Color]? = nil
    @ViewBuilder var trailing: Trailing
    @Environment(\.appAccentPalette) private var appAccentPalette

    init(
        title: String,
        subtitle: String? = nil,
        icon: String,
        badgeColors: [Color]? = nil,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.badgeColors = badgeColors
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 11) {
            StudioSectionBadge(
                icon: icon,
                customColors: badgeColors,
                fallbackAccent: appAccentPalette.color,
                size: 28
            )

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
        Color.clear
            .overlay {
                if let path = iconPath, let nsImage = MediaCacheService.shared.appIcon(atPath: path) {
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
                            .font(AppFont.display(size * 0.44, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: AppStroke.hairline)
            )
            .contentShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
    }
}

/// 二维码渲染视图（底层复用共享 CIContext + NSCache 缓存，60/120fps 零卡顿）
struct QRCodeImageView: View {
    var content: String
    var size: CGFloat = 170

    var body: some View {
        if let nsImage = MediaCacheService.shared.qrCodeImage(for: content) {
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
        .background(Color(nsColor: .textBackgroundColor).opacity(0.85), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.13), lineWidth: AppStroke.hairline)
        )
    }
}

/// 统一毛玻璃搜索框组件（适配白天霜白瓷质与夜间通透深色，彻底替代生硬的不透明系统黑框 roundedBorder）
struct AppGlassSearchField: View {
    var placeholder: String
    @Binding var text: String
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isGlassBackdropEnabled) private var isGlassEnabled

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(AppFont.captionRegular)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5.5)
        .background {
            if isGlassEnabled {
                ZStack {
                    RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                        .fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                        .fill(colorScheme == .light ? Color.white.opacity(0.62) : Color(nsColor: .controlBackgroundColor).opacity(0.24))
                }
            } else {
                RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                .strokeBorder(
                    colorScheme == .light
                        ? Color(red: 0.08, green: 0.15, blue: 0.30).opacity(0.14)
                        : Color.white.opacity(0.15),
                    lineWidth: AppStroke.hairline
                )
        )
    }
}
