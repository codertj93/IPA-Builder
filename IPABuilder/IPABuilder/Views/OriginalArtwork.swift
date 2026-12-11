import SwiftUI

// MARK: - 100% 原创多色矢量图标与插画体系（MIT 开源零版权/商标风险）
// 统一采用 24×24 光学网格、连续圆角玻璃微渐变底座与极简原创几何意象，
// 在 4K/5K Retina 屏与浅色/暗黑双模式下均保持像素级锐利与大厂级视觉统一性。

/// 统一圆角微渐变玻璃徽章底座（v1.1.0 Direction A：Apple 精工立体风 — 零离屏 .shadow() 渲染开销，120Hz 丝滑）
struct OriginalVectorBadge<Glyph: View>: View {
    let gradientColors: [Color]
    var size: CGFloat = 28
    var isDimmed: Bool = false
    @ViewBuilder let glyph: () -> Glyph

    private var cornerRadius: CGFloat { size * 0.28 }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: gradientColors,
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            // 顶部光学折射高光带（单层极速着色，无离屏光栅化与阴影开销）
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.32), Color.white.opacity(0.04), Color.clear],
                        startPoint: .top,
                        endPoint: .center
                    )
                )

            glyph()
                .frame(width: size * 0.56, height: size * 0.56)
        }
        .frame(width: size, height: size)
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.46), Color.white.opacity(0.14), Color.black.opacity(0.16)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.75
                )
        )
        .opacity(isDimmed ? 0.55 : 1.0)
    }
}

// MARK: - v1.1.0 Direction A：Apple 精工立体风全站模块 / 打包类型 / 流水线定制图标

/// 100% 原创等距构建立方体几何符号（打包与日志核心意象）
private struct StudioIsometricCubeShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let top = CGPoint(x: w * 0.50, y: h * 0.08)
        let rightTop = CGPoint(x: w * 0.88, y: h * 0.28)
        let rightBot = CGPoint(x: w * 0.88, y: h * 0.72)
        let bot = CGPoint(x: w * 0.50, y: h * 0.92)
        let leftBot = CGPoint(x: w * 0.12, y: h * 0.72)
        let leftTop = CGPoint(x: w * 0.12, y: h * 0.28)
        let center = CGPoint(x: w * 0.50, y: h * 0.49)

        var p = Path()
        p.move(to: top)
        p.addLine(to: rightTop)
        p.addLine(to: rightBot)
        p.addLine(to: bot)
        p.addLine(to: leftBot)
        p.addLine(to: leftTop)
        p.closeSubpath()

        p.move(to: leftTop)
        p.addLine(to: center)
        p.addLine(to: rightTop)
        p.move(to: center)
        p.addLine(to: bot)
        return p
    }
}

/// 100% 原创 Bento 仪表板几何符号（工程概览核心意象）
private struct StudioBentoGridView: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let gap = max(1.4, w * 0.11)
            let cr = max(1.6, w * 0.14)
            let halfW = (w - gap) / 2
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: cr, style: .continuous)
                    .fill(.white)
                    .frame(width: halfW, height: h * 0.56)
                RoundedRectangle(cornerRadius: cr, style: .continuous)
                    .fill(.white.opacity(0.76))
                    .frame(width: halfW, height: h * 0.32)
                    .offset(x: 0, y: h * 0.56 + gap)
                RoundedRectangle(cornerRadius: cr, style: .continuous)
                    .fill(.white.opacity(0.82))
                    .frame(width: halfW, height: h * 0.34)
                    .offset(x: halfW + gap, y: 0)
                RoundedRectangle(cornerRadius: cr, style: .continuous)
                    .fill(.white)
                    .frame(width: halfW, height: h * 0.54)
                    .offset(x: halfW + gap, y: h * 0.34 + gap)
            }
        }
    }
}

/// 100% 原创叠层档案库几何符号（产物与历史核心意象）
private struct StudioArchiveStackView: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack {
                ForEach(0..<3, id: \.self) { idx in
                    let inset = CGFloat(2 - idx) * w * 0.06
                    let yOff = CGFloat(idx - 1) * h * 0.25
                    RoundedRectangle(cornerRadius: max(2, h * 0.14), style: .continuous)
                        .fill(Color.white.opacity(idx == 0 ? 1.0 : (idx == 1 ? 0.78 : 0.54)))
                        .frame(width: w - inset * 2, height: h * 0.24)
                        .offset(y: yOff)
                }
            }
            .frame(width: w, height: h)
        }
    }
}

/// 侧边栏与全局命令面板统一 Apple 精工圆角模块图标（7 大核心模块各自拥有独立光影色域与层次）
struct StudioModuleIcon: View {
    let tab: WorkspaceTab
    var size: CGFloat = 22
    var isSelected: Bool = false

    private var colors: [Color] {
        switch tab {
        case .overview:
            return [Color(red: 0.22, green: 0.58, blue: 1.00), Color(red: 0.10, green: 0.36, blue: 0.88)]
        case .build:
            return [Color(red: 0.42, green: 0.48, blue: 1.00), Color(red: 0.26, green: 0.24, blue: 0.78)]
        case .history:
            return [Color(red: 0.12, green: 0.78, blue: 0.58), Color(red: 0.04, green: 0.50, blue: 0.44)]
        case .ipaInspector:
            return [Color(red: 0.12, green: 0.72, blue: 0.98), Color(red: 0.06, green: 0.42, blue: 0.76)]
        case .devices:
            return [Color(red: 0.16, green: 0.80, blue: 0.48), Color(red: 0.04, green: 0.52, blue: 0.32)]
        case .signingAssets:
            return [Color(red: 0.98, green: 0.68, blue: 0.20), Color(red: 0.78, green: 0.40, blue: 0.08)]
        case .distribute:
            return [Color(red: 0.46, green: 0.46, blue: 0.98), Color(red: 0.18, green: 0.42, blue: 0.94)]
        case .settings:
            return [Color(red: 0.46, green: 0.52, blue: 0.64), Color(red: 0.26, green: 0.31, blue: 0.42)]
        }
    }

    var body: some View {
        OriginalVectorBadge(gradientColors: colors, size: size) {
            switch tab {
            case .overview:
                StudioBentoGridView()
                    .padding(1)
            case .build:
                StudioIsometricCubeShape()
                    .stroke(.white, style: StrokeStyle(lineWidth: max(1.3, size * 0.085), lineCap: .round, lineJoin: .round))
            case .history:
                StudioArchiveStackView()
            case .ipaInspector:
                Image(systemName: "magnifyingglass")
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.bold)
                    .foregroundStyle(.white)
                    .padding(1)
            case .devices:
                Image(systemName: "iphone")
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.semibold)
                    .foregroundStyle(.white)
                    .padding(1)
            case .signingAssets:
                Image(systemName: "checkmark.shield.fill")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.white)
            case .distribute:
                DeltaGliderShape()
                    .fill(.white)
            case .settings:
                Image(systemName: "slider.horizontal.3")
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.semibold)
                    .foregroundStyle(.white)
                    .padding(1)
            }
        }
    }
}

/// 4 大打包类型 Apple 精工圆角徽章（替代单薄线性图标）
struct StudioPackagingBadge: View {
    let type: PackagingType
    var size: CGFloat = 30
    var isSelected: Bool = false
    var isAvailable: Bool = true

    private var colors: [Color] {
        guard isAvailable else {
            return [Color(white: 0.42), Color(white: 0.28)]
        }
        switch type {
        case .development:
            return [Color(red: 0.20, green: 0.58, blue: 1.00), Color(red: 0.10, green: 0.36, blue: 0.88)]
        case .adHoc:
            return [Color(red: 0.10, green: 0.76, blue: 0.58), Color(red: 0.04, green: 0.50, blue: 0.42)]
        case .testFlight:
            return [Color(red: 0.26, green: 0.52, blue: 1.00), Color(red: 0.22, green: 0.28, blue: 0.86)]
        case .enterprise:
            return [Color(red: 0.58, green: 0.40, blue: 0.98), Color(red: 0.34, green: 0.22, blue: 0.78)]
        }
    }

    var body: some View {
        OriginalVectorBadge(gradientColors: colors, size: size, isDimmed: !isAvailable) {
            switch type {
            case .development:
                StudioIsometricCubeShape()
                    .stroke(.white, style: StrokeStyle(lineWidth: max(1.5, size * 0.075), lineCap: .round, lineJoin: .round))
            case .adHoc:
                Image(systemName: "iphone.radiowaves.left.and.right")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.white)
            case .testFlight:
                DeltaGliderShape()
                    .fill(.white)
            case .enterprise:
                Image(systemName: "building.2.fill")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.white)
            }
        }
    }
}

/// 5 阶段构建流水线圆形精工玻璃金属徽章（V2 旗舰核心视觉焦点）
enum StudioPipelineNodeState {
    case pending
    case active
    case completed
    case failed
}

struct StudioPipelineMedallion: View {
    let stage: BuildStage
    let state: StudioPipelineNodeState
    var accent: Color = .accentColor
    var size: CGFloat = 36

    @Environment(\.colorScheme) private var colorScheme

    private var ringColor: Color {
        switch state {
        case .completed: return Color(red: 0.18, green: 0.78, blue: 0.54)
        case .active: return accent
        case .failed: return Color(red: 0.95, green: 0.36, blue: 0.40)
        case .pending: return colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.12)
        }
    }

    private var fillGradient: [Color] {
        switch state {
        case .completed:
            return [Color(red: 0.16, green: 0.76, blue: 0.52).opacity(colorScheme == .dark ? 0.28 : 0.18), Color(red: 0.08, green: 0.54, blue: 0.38).opacity(colorScheme == .dark ? 0.18 : 0.10)]
        case .active:
            return [accent, accent.opacity(0.76)]
        case .failed:
            return [Color(red: 0.95, green: 0.34, blue: 0.38).opacity(0.28), Color(red: 0.78, green: 0.18, blue: 0.24).opacity(0.18)]
        case .pending:
            return colorScheme == .dark
                ? [Color.white.opacity(0.06), Color.white.opacity(0.03)]
                : [Color.white.opacity(0.84), Color.black.opacity(0.03)]
        }
    }

    private var iconColor: Color {
        switch state {
        case .completed: return colorScheme == .dark ? Color(red: 0.32, green: 0.92, blue: 0.68) : Color(red: 0.06, green: 0.62, blue: 0.42)
        case .active: return .white
        case .failed: return colorScheme == .dark ? Color(red: 1.0, green: 0.50, blue: 0.52) : Color(red: 0.84, green: 0.16, blue: 0.20)
        case .pending: return .secondary
        }
    }

    var body: some View {
        ZStack {
            if state == .active || state == .completed {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [ringColor.opacity(state == .active ? 0.34 : 0.16), Color.clear],
                            center: .center,
                            startRadius: size * 0.35,
                            endRadius: (size + 12) * 0.5
                        )
                    )
                    .frame(width: size + 12, height: size + 12)
            }

            // 不透明纯色遮罩背板，确保底层水平连接进度轨优雅隐匿于徽章背后，绝不穿刺图标内部
            Circle()
                .fill(colorScheme == .dark ? Color(red: 0.09, green: 0.105, blue: 0.145) : Color(red: 0.965, green: 0.962, blue: 0.955))
                .frame(width: size, height: size)

            Circle()
                .fill(LinearGradient(colors: fillGradient, startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: size, height: size)

            Circle()
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            state == .active ? Color.white.opacity(0.60) : ringColor.opacity(0.85),
                            ringColor.opacity(0.35)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: state == .active ? 1.5 : 1.15
                )
                .frame(width: size, height: size)

            Image(systemName: state == .completed ? "checkmark" : stage.iconName)
                .font(.system(size: size * 0.39, weight: state == .completed ? .bold : .semibold))
                .foregroundStyle(iconColor)
        }
        .frame(width: size + 10, height: size + 10)
    }
}

/// 工程就绪度检查项精工圆角状态徽章（V2 浅色/暗夜统一精工质感）
struct StudioStatusMedallion: View {
    let severity: ReadinessSeverity
    var size: CGFloat = 22

    private var colors: [Color] {
        switch severity {
        case .passed:
            return [Color(red: 0.14, green: 0.80, blue: 0.56), Color(red: 0.05, green: 0.56, blue: 0.40)]
        case .warning:
            return [Color(red: 0.98, green: 0.68, blue: 0.18), Color(red: 0.86, green: 0.42, blue: 0.06)]
        case .blocker:
            return [Color(red: 0.98, green: 0.34, blue: 0.38), Color(red: 0.80, green: 0.14, blue: 0.22)]
        }
    }

    private var symbol: String {
        switch severity {
        case .passed: return "checkmark"
        case .warning: return "exclamationmark"
        case .blocker: return "xmark"
        }
    }

    var body: some View {
        OriginalVectorBadge(gradientColors: colors, size: size) {
            Image(systemName: symbol)
                .resizable()
                .scaledToFit()
                .fontWeight(.bold)
                .foregroundStyle(.white)
                .padding(1.5)
        }
    }
}

/// 统一卡片区块标题精工圆角图标（自动依据图标语义映射高雅大厂色域，彻底替换单调单色底框）
struct StudioSectionBadge: View {
    let icon: String
    var customColors: [Color]? = nil
    var fallbackAccent: Color = .accentColor
    var size: CGFloat = 28

    private var resolvedColors: [Color] {
        if let customColors { return customColors }
        let lower = icon.lowercased()
        if lower.contains("shield") || lower.contains("seal") || lower.contains("key") || lower.contains("signature") {
            return [Color(red: 0.98, green: 0.68, blue: 0.20), Color(red: 0.80, green: 0.42, blue: 0.08)]
        }
        if lower.contains("archive") || lower.contains("chart") || lower.contains("clock") || lower.contains("checkmark") {
            return [Color(red: 0.12, green: 0.78, blue: 0.58), Color(red: 0.05, green: 0.52, blue: 0.42)]
        }
        if lower.contains("branch") || lower.contains("terminal") || lower.contains("cube") || lower.contains("cpu") || lower.contains("hammer") {
            return [Color(red: 0.40, green: 0.46, blue: 1.00), Color(red: 0.24, green: 0.26, blue: 0.80)]
        }
        if lower.contains("paperplane") || lower.contains("bell") || lower.contains("envelope") || lower.contains("icloud") {
            return [Color(red: 0.16, green: 0.68, blue: 0.98), Color(red: 0.12, green: 0.42, blue: 0.90)]
        }
        if lower.contains("paint") || lower.contains("sparkles") || lower.contains("wand") {
            return [Color(red: 0.62, green: 0.38, blue: 0.98), Color(red: 0.36, green: 0.24, blue: 0.84)]
        }
        return [fallbackAccent, fallbackAccent.opacity(0.76)]
    }

    var body: some View {
        OriginalVectorBadge(gradientColors: resolvedColors, size: size) {
            Image(systemName: icon)
                .resizable()
                .scaledToFit()
                .fontWeight(.semibold)
                .foregroundStyle(.white)
                .padding(0.5)
        }
    }
}

// MARK: - 原创几何矢量路径（100% 原创绘制）

/// 原创折纸双翼意象（用于即时协作通知渠道）
private struct OrigamiWingShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var p = Path()
        p.move(to: CGPoint(x: w * 0.10, y: h * 0.22))
        p.addLine(to: CGPoint(x: w * 0.92, y: h * 0.44))
        p.addLine(to: CGPoint(x: w * 0.44, y: h * 0.58))
        p.closeSubpath()

        p.move(to: CGPoint(x: w * 0.18, y: h * 0.84))
        p.addLine(to: CGPoint(x: w * 0.44, y: h * 0.58))
        p.addLine(to: CGPoint(x: w * 0.86, y: h * 0.52))
        p.addLine(to: CGPoint(x: w * 0.34, y: h * 0.90))
        p.closeSubpath()
        return p
    }
}

/// 原创闪电脉冲意象（用于办公群急速推送）
private struct PulseBoltShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var p = Path()
        p.move(to: CGPoint(x: w * 0.58, y: h * 0.08))
        p.addLine(to: CGPoint(x: w * 0.20, y: h * 0.54))
        p.addLine(to: CGPoint(x: w * 0.49, y: h * 0.54))
        p.addLine(to: CGPoint(x: w * 0.40, y: h * 0.92))
        p.addLine(to: CGPoint(x: w * 0.82, y: h * 0.44))
        p.addLine(to: CGPoint(x: w * 0.53, y: h * 0.44))
        p.closeSubpath()
        return p
    }
}

/// 原创双层棱镜对谈意象（用于企业协作群）
private struct DialoguePrismShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var p = Path()
        p.addRoundedRect(
            in: CGRect(x: w * 0.10, y: h * 0.16, width: w * 0.62, height: h * 0.46),
            cornerSize: CGSize(width: w * 0.14, height: h * 0.14)
        )
        p.addRoundedRect(
            in: CGRect(x: w * 0.34, y: h * 0.42, width: w * 0.56, height: h * 0.42),
            cornerSize: CGSize(width: w * 0.13, height: h * 0.13)
        )
        return p
    }
}

/// 原创三角滑翔翼意象（用于 TestFlight / 飞行分发）
private struct DeltaGliderShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var p = Path()
        p.move(to: CGPoint(x: w * 0.88, y: h * 0.14))
        p.addLine(to: CGPoint(x: w * 0.12, y: h * 0.48))
        p.addLine(to: CGPoint(x: w * 0.46, y: h * 0.58))
        p.addLine(to: CGPoint(x: w * 0.56, y: h * 0.88))
        p.closeSubpath()
        return p
    }
}

/// 原创叠层双翼菱标（用于跨端引擎技术栈）
private struct LayeredChevronShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var p = Path()
        // 上翼
        p.move(to: CGPoint(x: w * 0.54, y: h * 0.10))
        p.addLine(to: CGPoint(x: w * 0.86, y: h * 0.10))
        p.addLine(to: CGPoint(x: w * 0.40, y: h * 0.56))
        p.addLine(to: CGPoint(x: w * 0.24, y: h * 0.40))
        p.closeSubpath()
        // 下翼
        p.move(to: CGPoint(x: w * 0.54, y: h * 0.50))
        p.addLine(to: CGPoint(x: w * 0.86, y: h * 0.50))
        p.addLine(to: CGPoint(x: w * 0.56, y: h * 0.80))
        p.addLine(to: CGPoint(x: w * 0.78, y: h * 0.90))
        p.addLine(to: CGPoint(x: w * 0.44, y: h * 0.90))
        p.addLine(to: CGPoint(x: w * 0.28, y: h * 0.74))
        p.closeSubpath()
        return p
    }
}

// MARK: - 渠道、邮箱与技术栈统一多色原创徽章

struct DistributionPlatformBadge: View {
    let platform: DistributionPlatform
    var size: CGFloat = 28

    var body: some View {
        switch platform {
        case .pgyer:
            OriginalVectorBadge(
                gradientColors: [Color(red: 0.08, green: 0.78, blue: 0.62), Color(red: 0.04, green: 0.56, blue: 0.52)],
                size: size
            ) {
                Canvas { ctx, sz in
                    let center = CGPoint(x: sz.width * 0.5, y: sz.height * 0.44)
                    // 原创蒲公英放射星芒意象
                    for i in 0..<8 {
                        let angle = Double(i) * .pi / 4.0
                        let r = min(sz.width, sz.height) * 0.36
                        let end = CGPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r)
                        var ray = Path()
                        ray.move(to: center)
                        ray.addLine(to: end)
                        ctx.stroke(ray, with: .color(.white.opacity(0.92)), style: StrokeStyle(lineWidth: max(1.2, sz.width * 0.08), lineCap: .round))
                        let dotR = max(1.2, sz.width * 0.075)
                        ctx.fill(Path(ellipseIn: CGRect(x: end.x - dotR, y: end.y - dotR, width: dotR * 2, height: dotR * 2)), with: .color(.white))
                    }
                    var stem = Path()
                    stem.move(to: center)
                    stem.addLine(to: CGPoint(x: sz.width * 0.5, y: sz.height * 0.92))
                    ctx.stroke(stem, with: .color(.white.opacity(0.88)), style: StrokeStyle(lineWidth: max(1.4, sz.width * 0.095), lineCap: .round))
                }
            }
        case .firIm:
            OriginalVectorBadge(
                gradientColors: [Color(red: 1.0, green: 0.54, blue: 0.22), Color(red: 0.92, green: 0.26, blue: 0.30)],
                size: size
            ) {
                Image(systemName: "flame.fill")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.white)
            }
        case .testFlight:
            OriginalVectorBadge(
                gradientColors: [Color(red: 0.16, green: 0.62, blue: 1.0), Color(red: 0.18, green: 0.34, blue: 0.92)],
                size: size
            ) {
                DeltaGliderShape()
                    .fill(.white)
            }
        case .s3OTA:
            OriginalVectorBadge(
                gradientColors: [Color(red: 0.08, green: 0.72, blue: 0.68), Color(red: 0.06, green: 0.44, blue: 0.78)],
                size: size
            ) {
                Image(systemName: "externaldrive.badge.icloud")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.white)
            }
        case .customHTTP:
            OriginalVectorBadge(
                gradientColors: [Color(red: 0.52, green: 0.38, blue: 0.98), Color(red: 0.32, green: 0.24, blue: 0.84)],
                size: size
            ) {
                Image(systemName: "arrow.up.forward.circle.fill")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.white)
            }
        }
    }
}

struct BotPlatformBadge: View {
    let platform: BotPlatform
    var size: CGFloat = 28

    var body: some View {
        switch platform {
        case .feishu:
            OriginalVectorBadge(
                gradientColors: [Color(red: 0.08, green: 0.82, blue: 0.72), Color(red: 0.14, green: 0.46, blue: 0.98)],
                size: size
            ) {
                OrigamiWingShape()
                    .fill(.white)
            }
        case .dingTalk:
            OriginalVectorBadge(
                gradientColors: [Color(red: 0.14, green: 0.64, blue: 1.0), Color(red: 0.06, green: 0.38, blue: 0.92)],
                size: size
            ) {
                PulseBoltShape()
                    .fill(.white)
            }
        case .weCom:
            OriginalVectorBadge(
                gradientColors: [Color(red: 0.16, green: 0.56, blue: 0.96), Color(red: 0.10, green: 0.72, blue: 0.54)],
                size: size
            ) {
                DialoguePrismShape()
                    .fill(.white.opacity(0.95))
            }
        case .slack:
            OriginalVectorBadge(
                gradientColors: [Color(red: 0.78, green: 0.24, blue: 0.58), Color(red: 0.42, green: 0.20, blue: 0.72)],
                size: size
            ) {
                Canvas { ctx, sz in
                    let stroke = max(1.6, sz.width * 0.15)
                    let cols: [Color] = [
                        .white,
                        Color(red: 0.52, green: 0.92, blue: 1.0),
                        Color(red: 0.60, green: 1.0, blue: 0.76),
                        Color(red: 1.0, green: 0.88, blue: 0.48)
                    ]
                    let rects = [
                        CGRect(x: sz.width * 0.14, y: sz.height * 0.30, width: sz.width * 0.72, height: stroke),
                        CGRect(x: sz.width * 0.14, y: sz.height * 0.62, width: sz.width * 0.72, height: stroke),
                        CGRect(x: sz.width * 0.30, y: sz.height * 0.14, width: stroke, height: sz.height * 0.72),
                        CGRect(x: sz.width * 0.62, y: sz.height * 0.14, width: stroke, height: sz.height * 0.72)
                    ]
                    for (idx, r) in rects.enumerated() {
                        ctx.fill(Path(roundedRect: r, cornerRadius: stroke / 2), with: .color(cols[idx]))
                    }
                }
            }
        case .customWebhook:
            OriginalVectorBadge(
                gradientColors: [Color(red: 0.36, green: 0.42, blue: 0.58), Color(red: 0.22, green: 0.26, blue: 0.40)],
                size: size
            ) {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.white)
            }
        }
    }
}

struct EmailProviderBadge: View {
    let provider: EmailProviderPreset
    var size: CGFloat = 28

    private var gradientColors: [Color] {
        switch provider {
        case .qq:
            return [Color(red: 0.16, green: 0.66, blue: 0.98), Color(red: 0.12, green: 0.42, blue: 0.90)]
        case .exmailQQ:
            return [Color(red: 0.22, green: 0.48, blue: 0.96), Color(red: 0.12, green: 0.28, blue: 0.74)]
        case .netease163:
            return [Color(red: 0.96, green: 0.28, blue: 0.30), Color(red: 0.78, green: 0.12, blue: 0.18)]
        case .aliyunEnterprise:
            return [Color(red: 1.0, green: 0.56, blue: 0.16), Color(red: 0.92, green: 0.34, blue: 0.08)]
        case .feishuMail:
            return [Color(red: 0.08, green: 0.78, blue: 0.72), Color(red: 0.14, green: 0.48, blue: 0.96)]
        case .gmail:
            return [Color(red: 0.94, green: 0.32, blue: 0.28), Color(red: 0.86, green: 0.18, blue: 0.34)]
        case .outlook:
            return [Color(red: 0.10, green: 0.56, blue: 0.94), Color(red: 0.06, green: 0.34, blue: 0.76)]
        case .custom:
            return [Color(red: 0.44, green: 0.46, blue: 0.62), Color(red: 0.26, green: 0.28, blue: 0.42)]
        }
    }

    var body: some View {
        OriginalVectorBadge(gradientColors: gradientColors, size: size) {
            Image(systemName: provider == .custom ? "server.rack" : "envelope.fill")
                .resizable()
                .scaledToFit()
                .foregroundStyle(.white)
        }
    }
}

/// 100% 原创矢量徽章：主流 Crash / APM dSYM 符号表上传平台
struct DSYMPlatformBadge: View {
    let platform: DSYMUploadPlatform
    var size: CGFloat = 28

    private var gradientColors: [Color] {
        switch platform {
        case .bugly:
            return [Color(red: 0.14, green: 0.68, blue: 0.96), Color(red: 0.12, green: 0.40, blue: 0.88)]
        case .firebase:
            return [Color(red: 1.0, green: 0.66, blue: 0.14), Color(red: 0.94, green: 0.34, blue: 0.12)]
        case .sentry:
            return [Color(red: 0.56, green: 0.34, blue: 0.96), Color(red: 0.34, green: 0.18, blue: 0.72)]
        case .umeng:
            return [Color(red: 0.12, green: 0.74, blue: 0.66), Color(red: 0.08, green: 0.48, blue: 0.78)]
        case .customHTTP:
            return [Color(red: 0.40, green: 0.46, blue: 0.62), Color(red: 0.24, green: 0.28, blue: 0.42)]
        }
    }

    private var symbolName: String {
        switch platform {
        case .bugly: return "ant.fill"
        case .firebase: return "flame.fill"
        case .sentry: return "shield.lefthalf.filled"
        case .umeng: return "waveform.path.ecg"
        case .customHTTP: return "arrow.up.doc.fill"
        }
    }

    var body: some View {
        OriginalVectorBadge(gradientColors: gradientColors, size: size) {
            Image(systemName: symbolName)
                .resizable()
                .scaledToFit()
                .foregroundStyle(.white)
        }
    }
}

struct TechStackBadge: View {
    let stack: ProjectTechStack
    var size: CGFloat = 24

    var body: some View {
        switch stack {
        case .nativeIOS:
            OriginalVectorBadge(
                gradientColors: [Color(red: 0.24, green: 0.50, blue: 0.96), Color(red: 0.14, green: 0.30, blue: 0.78)],
                size: size
            ) {
                Image(systemName: "apple.logo")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.white)
            }
        case .flutter:
            OriginalVectorBadge(
                gradientColors: [Color(red: 0.22, green: 0.76, blue: 1.0), Color(red: 0.06, green: 0.42, blue: 0.88)],
                size: size
            ) {
                LayeredChevronShape()
                    .fill(.white)
            }
        case .reactNative:
            OriginalVectorBadge(
                gradientColors: [Color(red: 0.10, green: 0.76, blue: 0.86), Color(red: 0.08, green: 0.48, blue: 0.74)],
                size: size
            ) {
                Image(systemName: "atom")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.white)
            }
        case .hybridOther:
            OriginalVectorBadge(
                gradientColors: [Color(red: 0.56, green: 0.36, blue: 0.96), Color(red: 0.34, green: 0.24, blue: 0.82)],
                size: size
            ) {
                Image(systemName: "square.stack.3d.up.fill")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.white)
            }
        }
    }
}

// MARK: - 100% 原创 3D 光学玻璃主视觉与空状态插画（v1.1.0 Direction A）

/// 统一 3D 主视觉光学玻璃展示画框（让内置 3D 渲染插画在浅色暖瓷与暗夜曜石下均无缝融合，绝无生硬黑框切割感）
struct Studio3DArtworkFrame: View {
    let assetName: String
    var accent: Color = .accentColor
    var size: CGFloat = 126
    var isHighlighted: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let cr = size * 0.24
        ZStack {
            // 柔和环境光晕
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            accent.opacity(isHighlighted ? 0.34 : (colorScheme == .dark ? 0.24 : 0.16)),
                            accent.opacity(0.05),
                            Color.clear
                        ],
                        center: .center,
                        startRadius: size * 0.10,
                        endRadius: size * 0.72
                    )
                )
                .frame(width: size * 1.42, height: size * 1.42)

            if let img = MediaCacheService.shared.bundledStudioImage(named: assetName) {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: cr, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: cr, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(colorScheme == .dark ? 0.34 : 0.85),
                                        accent.opacity(isHighlighted ? 0.65 : 0.22),
                                        Color.black.opacity(colorScheme == .dark ? 0.28 : 0.12)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: isHighlighted ? 1.5 : 1.0
                            )
                    )
                    .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.26 : 0.12), radius: 10, x: 0, y: 5)
            }
        }
        .frame(width: size * 1.32, height: size * 1.18)
    }
}

/// 欢迎页 3D 光学玻璃立方与轨道主视觉（优先展示内置 3D 渲染艺术资产 HeroStudioCube）
struct WelcomeHeroArtwork: View {
    var accent: Color = .accentColor

    var body: some View {
        if MediaCacheService.shared.bundledStudioImage(named: "HeroStudioCube") != nil {
            Studio3DArtworkFrame(assetName: "HeroStudioCube", accent: accent, size: 132)
        } else {
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [accent.opacity(0.24), accent.opacity(0.06), Color.clear],
                            center: .center,
                            startRadius: 12,
                            endRadius: 84
                        )
                    )
                    .frame(width: 168, height: 168)

                OriginalVectorBadge(gradientColors: [accent, accent.opacity(0.72)], size: 88) {
                    StudioIsometricCubeShape()
                        .stroke(.white, style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
                }
            }
            .frame(width: 170, height: 150)
        }
    }
}

/// IPA 体检仪拖放区 3D 光学棱镜主视觉（优先展示内置 3D 渲染艺术资产 HeroIPAPrism，支持拖入磁吸高亮动效）
struct IPADropZoneArtwork: View {
    var isTargeted: Bool
    var accent: Color = .accentColor

    var body: some View {
        Group {
            if MediaCacheService.shared.bundledStudioImage(named: "HeroIPAPrism") != nil {
                Studio3DArtworkFrame(
                    assetName: "HeroIPAPrism",
                    accent: Color(red: 0.12, green: 0.72, blue: 0.98),
                    size: 118,
                    isHighlighted: isTargeted
                )
                .scaleEffect(isTargeted ? 1.05 : 1.0)
            } else {
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [accent.opacity(isTargeted ? 0.30 : 0.16), Color.clear],
                                center: .center,
                                startRadius: 8,
                                endRadius: 62
                            )
                        )
                        .frame(width: 124, height: 124)

                    OriginalVectorBadge(
                        gradientColors: [Color(red: 0.12, green: 0.72, blue: 0.98), Color(red: 0.06, green: 0.42, blue: 0.76)],
                        size: 74
                    ) {
                        Image(systemName: "magnifyingglass")
                            .resizable()
                            .scaledToFit()
                            .fontWeight(.bold)
                            .foregroundStyle(.white)
                    }
                    .scaleEffect(isTargeted ? 1.06 : 1.0)
                }
                .frame(width: 124, height: 112)
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.72), value: isTargeted)
    }
}

/// 签名与证书资产管家顶部 Apple 精工拉丝金盾牌徽章
struct SigningAssetHeroArtwork: View {
    var accent: Color = .accentColor
    var hasExpired: Bool = false

    var body: some View {
        OriginalVectorBadge(
            gradientColors: hasExpired
                ? [Color(red: 1.00, green: 0.54, blue: 0.18), Color(red: 0.86, green: 0.22, blue: 0.20)]
                : [Color(red: 0.98, green: 0.72, blue: 0.24), Color(red: 0.76, green: 0.42, blue: 0.08)],
            size: 48
        ) {
            Image(systemName: hasExpired ? "exclamationmark.shield.fill" : "checkmark.shield.fill")
                .resizable()
                .scaledToFit()
                .foregroundStyle(.white)
        }
    }
}

/// 产物库空状态 100% 原创翡翠磨砂玻璃叠层金库主视觉（彻底替代单调系统 archivebox 图标）
struct ArchiveVaultHeroArtwork: View {
    var body: some View {
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [Color(red: 0.12, green: 0.78, blue: 0.58).opacity(0.24), Color.clear],
                        center: .center,
                        startRadius: 8,
                        endRadius: 68
                    )
                )
                .frame(width: 136, height: 136)

            // 底层阴影叠盘
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(red: 0.06, green: 0.56, blue: 0.46).opacity(0.24))
                .frame(width: 78, height: 78)
                .rotationEffect(.degrees(-8))
                .offset(x: -10, y: 6)

            // 主精工翡翠玻璃金库徽章
            OriginalVectorBadge(
                gradientColors: [Color(red: 0.14, green: 0.82, blue: 0.60), Color(red: 0.04, green: 0.50, blue: 0.44)],
                size: 78
            ) {
                StudioArchiveStackView()
            }
        }
        .frame(width: 136, height: 112)
    }
}
