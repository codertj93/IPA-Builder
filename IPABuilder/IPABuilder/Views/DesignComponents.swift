import SwiftUI
import AppKit

/// 统一大厂同心圆角层级规范（全站严格使用 style: .continuous 苹果超椭圆平滑曲线）
enum AppRadius {
    static let floatingBar: CGFloat = 18  // 全局悬浮迷你构建条 / 拖放弹层
    static let sheet: CGFloat = 16        // 弹窗 Sheet 主容器
    static let card: CGFloat = 15         // 主卡片容器 (SurfaceCard)
    static let innerCard: CGFloat = 11    // 嵌套子卡片（打包类型卡、指标卡、结果卡、主题卡、队列行）
    static let control: CGFloat = 9       // 侧边栏项、分发/通知芯片、分段底槽
    static let input: CGFloat = 8         // 输入框、搜索框、代码日志框、缩略图内框
    static let badge: CGFloat = 6         // 微型标签与图标底框

    /// 苹果同心圆角几何公式：R_inner = max(badge, R_outer - padding)
    static func concentric(outer: CGFloat, padding: CGFloat) -> CGFloat {
        max(badge, outer - padding)
    }
}

/// 统一大厂精细描边规范（彻底告别粗糙过粗的 1.5~2pt 灰框，采用 Retina 精细高光描边）
enum AppStroke {
    static let hairline: CGFloat = 0.75   // 常态高光玻璃细边
    static let selected: CGFloat = 1.25   // 选中态主题渐变细边

    static func physicalPixel(displayScale: CGFloat) -> CGFloat {
        1.0 / max(displayScale, 1.0)
    }
}

/// 统一双模式光学描边令牌（杜绝业务视图散写 Color.white/black.opacity）
enum AppBorder {
    static func innerWell(for scheme: ColorScheme) -> Color {
        scheme == .light
            ? Color(red: 0.08, green: 0.14, blue: 0.26).opacity(0.09)
            : Color.white.opacity(0.10)
    }

    static func controlIdle(for scheme: ColorScheme) -> Color {
        scheme == .light
            ? Color(red: 0.08, green: 0.14, blue: 0.26).opacity(0.12)
            : Color.white.opacity(0.13)
    }

    static func controlHover(for scheme: ColorScheme) -> Color {
        scheme == .light
            ? Color(red: 0.08, green: 0.14, blue: 0.26).opacity(0.22)
            : Color.white.opacity(0.24)
    }

    static func controlSelected(_ accent: Color, for scheme: ColorScheme) -> Color {
        accent.opacity(scheme == .light ? 0.62 : 0.72)
    }

    static func semantic(_ color: Color, for scheme: ColorScheme) -> Color {
        color.opacity(scheme == .light ? 0.32 : 0.36)
    }
}


/// 统一 4pt 空间栅格与表单列宽规范
enum AppSpacing {
    static let pagePadding: CGFloat = 20
    static let sectionGap: CGFloat = 14
    static let cardPadding: CGFloat = 16
    static let compactCardPadding: CGFloat = 14
    static let innerGap: CGFloat = 10
    static let controlGap: CGFloat = 8
    static let iconTextGap: CGFloat = 6
    static let formLabelWidth: CGFloat = 116
    static let compactFormLabelWidth: CGFloat = 96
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
    static var micro: Font { AppTypography.font(role: .ui, size: 11, weight: .medium) }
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
            .clipShape(RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous))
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

/// 旗舰级物理触感主操作按钮样式（统一 8pt 规整几何圆角 + 精确同形裁剪 + 对称极细高光轮廓 + 零离屏阴影）
struct TactilePrimaryButtonStyle: ButtonStyle {
    var accent: Color = .accentColor
    var cornerRadius: CGFloat = AppRadius.input
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        configuration.label
            .foregroundStyle(.white)
            .background {
                shape.fill(
                    LinearGradient(
                        colors: [
                            accent.opacity(isEnabled ? (configuration.isPressed ? 0.90 : 1.0) : 0.45),
                            accent.opacity(isEnabled ? (configuration.isPressed ? 0.80 : 0.88) : 0.36)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(
                    Color.white.opacity(isEnabled ? 0.20 : 0.10),
                    lineWidth: 0.5
                )
            )
            .contentShape(shape)
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.09), value: configuration.isPressed)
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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                        if isAnimating && !reduceMotion && clamped > 0.02 && clamped < 1.0 {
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
            guard isAnimating, !reduceMotion else { return }
            withAnimation(.linear(duration: 1.45).repeatForever(autoreverses: false)) {
                shimmerPhase = 1.2
            }
        }
        .onChange(of: isAnimating) { _, active in
            if active && !reduceMotion {
                shimmerPhase = -0.6
                withAnimation(.linear(duration: 1.45).repeatForever(autoreverses: false)) {
                    shimmerPhase = 1.2
                }
            } else {
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) {
                    shimmerPhase = -0.6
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

/// 统一日期时间展示。
///
/// 界面语言固定为中文，但如果用 `Date.formatted` 跟随系统区域，中文界面里会冒出
/// “Oct 8, 2027”“11:00 PM”这类英文月份/12 小时制，和周围文案割裂。这里统一格式。
enum AppDateFormat {
    static let dateOnly: DateFormatter = make("yyyy-MM-dd")
    static let dateTime: DateFormatter = make("yyyy-MM-dd HH:mm")
    static let time: DateFormatter = make("HH:mm")
    static let timeSeconds: DateFormatter = make("HH:mm:ss")

    static func formatDate(_ date: Date) -> String { dateOnly.string(from: date) }
    static func formatDateTime(_ date: Date) -> String { dateTime.string(from: date) }
    static func formatTime(_ date: Date) -> String { time.string(from: date) }
    static func formatTimeSeconds(_ date: Date) -> String { timeSeconds.string(from: date) }

    private static func make(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = format
        return formatter
    }
}

/// Toast / 状态行只负责文案，图标由控件统一提供。
/// 这里兜底剥掉文案里自带的 emoji（✅ ⚠️ 等），避免出现「控件图标 + 文案 emoji」两个感叹号/两个对勾。
enum ToastTextNormalizer {
    static func normalized(_ message: String) -> String {
        let scalars = Array(message.unicodeScalars)
        var index = 0
        while index < scalars.count,
              scalars[index].properties.isWhitespace || isDecorSymbol(scalars[index]) {
            index += 1
        }
        return String(String.UnicodeScalarView(scalars[index...]))
    }

    private static func isDecorSymbol(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x2600...0x27BF,   // 杂项符号与装饰符号：✅ ❌ ⚠ ✈ 等
             0x2B00...0x2BFF,
             0x1F300...0x1FAFF, // 彩色 emoji
             0xFE0F,            // emoji 变体选择符
             0x200D:            // 零宽连接符
            return true
        default:
            return false
        }
    }
}

/// 开关行的图标呈现方式。
enum SettingsRowIconStyle {
    /// 高饱和渐变方块（区块标题等处沿用，视觉权重高）。
    case badge
    /// 低饱和着色方块（密集设置列表使用，避免一排彩色方块造成噪点）。
    case quiet
}

/// 统一 macOS 系统设置级开关行组件：左图标 + 标题/说明上下排布 + 右侧开关严格垂线对齐。
///
/// 排版约束：标题恒为 13pt medium，说明恒为 12pt secondary——`compact` 只收紧留白与图标尺寸，
/// 不再降字号。此前 compact 把标题压到与说明同号，主次关系会倒置。
struct SettingsToggleRow: View {
    var icon: String? = nil
    var title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool
    var compact: Bool = false
    var iconStyle: SettingsRowIconStyle = .badge

    @Environment(\.appAccentPalette) private var appAccentPalette

    var body: some View {
        HStack(alignment: .center, spacing: compact ? 9 : 11) {
            if let icon {
                switch iconStyle {
                case .badge:
                    StudioSectionBadge(
                        icon: icon,
                        fallbackAccent: appAccentPalette.color,
                        size: compact ? 24 : 26
                    )
                case .quiet:
                    QuietGlyphBadge(
                        icon: icon,
                        tint: appAccentPalette.color,
                        size: compact ? 22 : 24
                    )
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(AppFont.bodyMedium)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .help(title)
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
                .controlSize(compact ? .mini : .small)
                .tint(appAccentPalette.color)
                .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, compact ? 8 : 10)
    }
}

/// 设置分组内的横向表单行：固定 96pt 标签列 + 自适应控件列。
///
/// 所有设置面板共用同一套行内边距（12/9）与标签列宽，保证跨分组的控件左边缘严格对齐。
struct SettingFormRow<Control: View>: View {
    let label: String
    @ViewBuilder var control: Control

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(label)
                .font(AppFont.caption)
                .foregroundStyle(.secondary)
                .frame(width: 96, alignment: .leading)
                .lineLimit(1)
            control
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }
}

/// 设置分组内的纵向表单行：标签与提示在上，控件独占一行，适用于长标签与多行说明。
struct SettingStackedFieldRow<Control: View>: View {
    let label: String
    var hint: String? = nil
    @ViewBuilder var control: Control

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(AppFont.caption)
                .foregroundStyle(.secondary)
            if let hint, !hint.isEmpty {
                Text(hint)
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            control
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }
}

/// 设置分组内的行分隔线：左右各留 12pt，与行内边距对齐。
struct SettingRowDivider: View {
    var body: some View {
        Divider().padding(.horizontal, 12)
    }
}

/// 低饱和图标底框：同色系浅底 + 主色细线图标，用于密集设置列表，避免彩色渐变方块堆叠造成视觉噪音。
struct QuietGlyphBadge: View {
    let icon: String
    var tint: Color = .accentColor
    var size: CGFloat = 24

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        RoundedRectangle(cornerRadius: max(6, size * 0.30), style: .continuous)
            .fill(tint.opacity(colorScheme == .dark ? 0.20 : 0.13))
            .frame(width: size, height: size)
            .overlay(
                Image(systemName: icon)
                    .font(.system(size: size * 0.48, weight: .semibold))
                    .foregroundStyle(tint.opacity(colorScheme == .dark ? 0.95 : 0.88))
            )
            .overlay(
                RoundedRectangle(cornerRadius: max(6, size * 0.30), style: .continuous)
                    .strokeBorder(tint.opacity(0.16), lineWidth: AppStroke.hairline)
            )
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
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(title)
                if let subtitle, !subtitle.isEmpty {
                    // 副标题不设行数上限：窄窗口下固定 2 行会把末尾挤成「单字孤儿行」，
                    // 视觉上等同于文案被截断。让它自然折行、宽度不足时完整下排，
                    // 悬停再用完整文案兜底。
                    Text(subtitle)
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(subtitle)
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

/// 高性能零模糊列表行容器（Tier-2 光学材质）：
/// 专用于 `BuildHistoryView`、`SigningAssetsView` 等长列表滚动行，彻底剔除逐行 `.ultraThinMaterial` (`CABackdropLayer`)
/// 高斯模糊重绘风暴，保留暗夜烟熏曜石与浅色温润暖瓷的通透视觉层次，同时将长列表滚动锁定 120Hz。
struct ListRowSurface<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder var content: Content

    @Environment(\.isGlassBackdropEnabled) private var isGlassEnabled
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        content
            .padding(padding)
            .clipShape(RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous))
            .background {
                if isGlassEnabled {
                    RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                        .fill(
                            colorScheme == .dark
                                ? Color(red: 0.11, green: 0.125, blue: 0.16).opacity(0.76)
                                : Color(red: 0.992, green: 0.988, blue: 0.980).opacity(0.84)
                        )
                } else {
                    RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                    .strokeBorder(
                        colorScheme == .light
                            ? Color(red: 0.08, green: 0.14, blue: 0.26).opacity(0.11)
                            : Color.white.opacity(0.11),
                        lineWidth: AppStroke.hairline
                    )
            )
    }
}

/// 扩大清除操作的命中区，同时保持搜索框在输入前后的高度一致。
struct SearchClearButton: View {
    @Binding var text: String

    var body: some View {
        Button { text = "" } label: {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("清除搜索内容")
        .help("清除搜索内容")
        .frame(height: 14)
    }
}

/// 统一毛玻璃搜索框组件（轻量化半透明底色，杜绝在玻璃卡片内双层嵌套 `.ultraThinMaterial` 引发额外 GPU 模糊开销）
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
                SearchClearButton(text: $text)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5.5)
        .background {
            if isGlassEnabled {
                RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                    .fill(colorScheme == .light ? Color.white.opacity(0.76) : Color(red: 0.12, green: 0.135, blue: 0.175).opacity(0.68))
            } else {
                RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                .strokeBorder(AppBorder.controlIdle(for: colorScheme), lineWidth: AppStroke.hairline)
        )
    }
}

// MARK: - 精细分割线、自适应流式布局与原生系统共享

/// Retina 物理 1px（0.5pt）精细分割线，彻底替代毛玻璃背景上偏粗偏硬的原生 1pt Divider()
struct AppDivider: View {
    enum Style {
        case full
        case inset(CGFloat)
        case subtleFade
    }

    var style: Style = .full
    var axis: Axis = .horizontal

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    private var lineColor: Color {
        colorScheme == .light
            ? Color(red: 0.08, green: 0.14, blue: 0.26).opacity(0.09)
            : Color.white.opacity(0.085)
    }

    private var thickness: CGFloat {
        AppStroke.physicalPixel(displayScale: displayScale)
    }

    var body: some View {
        switch axis {
        case .horizontal:
            horizontalBody
        case .vertical:
            Rectangle()
                .fill(lineColor)
                .frame(width: thickness)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var horizontalBody: some View {
        switch style {
        case .full:
            Rectangle()
                .fill(lineColor)
                .frame(height: thickness)
                .accessibilityHidden(true)
        case .inset(let leading):
            Rectangle()
                .fill(lineColor)
                .frame(height: thickness)
                .padding(.leading, leading)
                .accessibilityHidden(true)
        case .subtleFade:
            LinearGradient(
                colors: [lineColor.opacity(0), lineColor, lineColor, lineColor.opacity(0)],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(height: thickness)
            .accessibilityHidden(true)
        }
    }
}

/// 工程徽章和工具栏使用同一套换行规则，避免同一宽度下测量与摆放的行数不同。
typealias FlowLayout = AppFlowLayout

/// 按行居中不同高度的控件。末尾操作组可以独占下一行，保持右边缘稳定。
struct AppFlowLayout: Layout {
    var horizontalSpacing: CGFloat
    var verticalSpacing: CGFloat
    var trailingLast: Bool

    init(spacing: CGFloat = AppSpacing.controlGap, trailingLast: Bool = false) {
        horizontalSpacing = spacing
        verticalSpacing = spacing
        self.trailingLast = trailingLast
    }

    func makeCache(subviews: Subviews) -> [CGSize] {
        subviews.map { $0.sizeThatFits(.unspecified) }
    }

    /// - Parameters:
    ///   - sizes: 控件的固有尺寸，超宽控件按可用宽度重新测量。
    ///   - width: 父视图提出的行宽，未指定时使用单行自然宽度。
    ///   - includeFrames: 仅测量时跳过逐项坐标分配。
    /// - Returns: 与摆放阶段共用的尺寸和相对坐标。
    func arrangement(_ sizes: [CGSize], width: CGFloat?, includeFrames: Bool = true) -> (size: CGSize, frames: [CGRect]) {
        let limit = max(0, width ?? .infinity)
        var frames: [CGRect] = []
        if includeFrames { frames.reserveCapacity(sizes.count) }
        var y: CGFloat = 0
        var widest: CGFloat = 0
        var start = 0
        while start < sizes.count {
            var end = start
            var rowWidth: CGFloat = 0
            var height: CGFloat = 0
            while end < sizes.count {
                let next = rowWidth + (end == start ? 0 : horizontalSpacing) + sizes[end].width
                if end > start && next > limit { break }
                rowWidth = next
                height = max(height, sizes[end].height)
                end += 1
            }
            if start > 0 { y += verticalSpacing }
            if includeFrames {
                var x: CGFloat = 0
                for index in start..<end {
                    let size = sizes[index]
                    if trailingLast && index == sizes.count - 1 && limit.isFinite {
                        x = max(x, limit - size.width)
                    }
                    frames.append(CGRect(x: x, y: y + (height - size.height) / 2, width: size.width, height: size.height))
                    x += size.width + horizontalSpacing
                }
            }
            widest = max(widest, rowWidth)
            y += height
            start = end
        }
        return (CGSize(width: limit.isFinite ? limit : widest, height: y), frames)
    }

    private func measured(_ subviews: Subviews, ideal: [CGSize], width: CGFloat?) -> [CGSize] {
        guard let width, ideal.contains(where: { $0.width > width }) else { return ideal }
        return subviews.indices.map { index in
            ideal[index].width > width
                ? subviews[index].sizeThatFits(.init(width: max(0, width), height: nil))
                : ideal[index]
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) -> CGSize {
        arrangement(measured(subviews, ideal: cache, width: proposal.width), width: proposal.width, includeFrames: false).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) {
        let sizes = measured(subviews, ideal: cache, width: bounds.width)
        for (view, frame) in zip(subviews, arrangement(sizes, width: bounds.width).frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       proposal: ProposedViewSize(frame.size))
        }
    }
}

/// macOS 原生系统共享 / AirDrop 触发按钮（零第三方服务，传给身旁同事 Mac 最直观）
struct NativeSharePickerButton: NSViewRepresentable {
    var title: String = "分享 / AirDrop"
    var items: [Any]

    func makeNSView(context: Context) -> NSButton {
        let btn = NSButton(title: title, target: context.coordinator, action: #selector(Coordinator.showPicker(_:)))
        btn.bezelStyle = .rounded
        btn.controlSize = .small
        btn.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: title)
        btn.imagePosition = .imageLeading
        btn.font = AppTypography.nsFont(role: .ui, size: 12, weight: .medium)
        return btn
    }

    func updateNSView(_ nsView: NSButton, context: Context) {
        context.coordinator.items = items
        nsView.title = title
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(items: items)
    }

    final class Coordinator: NSObject {
        var items: [Any]
        init(items: [Any]) { self.items = items }

        @MainActor @objc func showPicker(_ sender: NSButton) {
            guard !items.isEmpty else { return }
            let picker = NSSharingServicePicker(items: items)
            picker.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        }
    }
}

/// 弹窗身份与本次输入一起发布，避免首次展示时读取上一轮的草稿。
@Observable
final class SheetDraft<Value>: Identifiable {
    let id = UUID()
    var value: Value
    init(_ value: Value) { self.value = value }
}
