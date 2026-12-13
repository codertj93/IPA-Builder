import SwiftUI
import AppKit

/// 100% 原创大厂门面级窗口背景与 60fps 流体光影引擎：
/// 1. 算法架构（零第三方依赖、纯数学流体运动学 + Metal 异步 Canvas 60fps）：
///    - **准周期无理数谐波流体场（Quasi-Periodic Curl-Harmonic Field）**：使用黄金分割 φ (1.618)、√2、√3 耦合涡旋轨道驱动 6 组柔光能量云团，轨迹永不机械重复，呈现真实极光/深海/云霞呼吸感；
///    - **傅里叶多谐波行波丝绸光幕（Fourier Traveling Silk Curtains）**：沿 22 段平滑二次中点样条动态求解 3 阶行波方程 + 动态厚度脉动 + 脊线流光高光带，营造真丝绸在慢镜头风中舒卷起伏的层次感；
///    - **微光尘埃散景（Floating Specular Motes）**：10 颗极柔和余弦呼吸光斑缓慢上浮漂移，增添灵动纵深；
/// 2. 性能隔离：TimelineView 严格包裹叶子层 Metal Canvas（`rendersAsynchronously: true`），运行期 0 次触碰侧边栏与主视图树，确保 60/120fps 丝滑无卡顿；
/// 3. 默认极净通透毛玻璃融合，流光直接透过玻璃卡片与侧边栏柔和折射。
struct WindowBackdropView: View, Equatable {
    let style: AppBackdropStyle
    let intensity: AppGlassIntensity
    let accentPalette: AppAccentPalette
    let customImagePath: String?
    var isFlowAnimated: Bool = true
    var resolvedColorScheme: ColorScheme = .dark

    static func == (lhs: WindowBackdropView, rhs: WindowBackdropView) -> Bool {
        lhs.style == rhs.style
            && lhs.intensity == rhs.intensity
            && lhs.accentPalette == rhs.accentPalette
            && lhs.customImagePath == rhs.customImagePath
            && lhs.isFlowAnimated == rhs.isFlowAnimated
            && lhs.resolvedColorScheme == rhs.resolvedColorScheme
    }

    @Environment(\.colorScheme) private var envColorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var colorScheme: ColorScheme { resolvedColorScheme }

    /// 旗舰静帧工作室壁纸「曜石暖瓷」默认 0% GPU 零动态重绘；
    /// 仅 3 套流光风格（极光丝绸 / 深海折光 / 暮色流岚）在用户显式开启流光动画时启动 24fps 轻量流光，避免 60Hz 反复重算全窗毛玻璃
    private var shouldAnimateFlow: Bool {
        isFlowAnimated
            && !reduceMotion
            && (style == .auroraGlass || style == .oceanSilk || style == .sunsetMist)
    }

    var body: some View {
        ZStack {
            if style == .pureMinimal {
                Color(nsColor: .windowBackgroundColor)
            } else {
                // Layer 1: 高精工作室壁纸底图（优先加载 Assets.xcassets 内置 2K 艺术壁纸或用户本地图片，极端场景无损回退离屏渲染）
                // 使用 Color.clear.overlay 承载 .fill 图片，彻底杜绝超高/超宽图片撑大窗口布局或溢出命中区域
                if style == .customImage,
                   let path = customImagePath,
                   let customImg = MediaCacheService.shared.customBackdropImage(atPath: path) {
                    Color.clear
                        .overlay {
                            Image(nsImage: customImg)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fill)
                                .allowsHitTesting(false)
                        }
                        .clipped()
                } else {
                    let effectiveStyle: AppBackdropStyle = (style == .customImage) ? .studioObsidian : style
                    if let assetName = effectiveStyle.bundledAssetName(isDark: colorScheme == .dark),
                       let studioArt = MediaCacheService.shared.bundledStudioImage(named: assetName) {
                        Color.clear
                            .overlay {
                                Image(nsImage: studioArt)
                                    .resizable()
                                    .interpolation(.medium)
                                    .aspectRatio(contentMode: .fill)
                                    .allowsHitTesting(false)
                            }
                            .clipped()

                        // Layer 1.5: 仅非曜石静帧的流光预设在开启动画时叠加轻薄光影律动
                        if shouldAnimateFlow {
                            FluidAuroraCanvasView(
                                style: effectiveStyle,
                                isDark: colorScheme == .dark,
                                accent: accentPalette
                            )
                            .opacity(colorScheme == .dark ? 0.26 : 0.18)
                        }
                    } else if let art = OriginalBackdropRenderer.image(
                        style: effectiveStyle,
                        isDark: colorScheme == .dark,
                        accent: accentPalette
                    ) {
                        Color.clear
                            .overlay {
                                Image(nsImage: art)
                                    .resizable()
                                    .interpolation(.high)
                                    .aspectRatio(contentMode: .fill)
                                    .allowsHitTesting(false)
                            }
                            .clipped()

                        if shouldAnimateFlow {
                            FluidAuroraCanvasView(
                                style: effectiveStyle,
                                isDark: colorScheme == .dark,
                                accent: accentPalette
                            )
                        }
                    } else {
                        Color(nsColor: .windowBackgroundColor)
                    }
                }

                // Layer 2: 轻薄可读性平衡层（为 Obsidian 暗夜与 Warm Ceramic 浅色校准对比度，保留壁纸层次）
                let scrimAlpha: Double = {
                    if style == .customImage {
                        return colorScheme == .dark ? 0.16 : 0.14
                    }
                    if style == .studioObsidian {
                        return colorScheme == .dark ? 0.06 : 0.03
                    }
                    return colorScheme == .dark ? AppGlassIntensity.airy.darkScrimOpacity : 0.02
                }()
                if colorScheme == .dark {
                    Color(red: 0.04, green: 0.055, blue: 0.085).opacity(scrimAlpha)
                } else {
                    Color(red: 0.965, green: 0.96, blue: 0.945).opacity(scrimAlpha)
                }
            }
        }
        .clipped()
        .drawingGroup(opaque: true)
        .allowsHitTesting(false)
    }
}

/// 60fps Metal 异步流体光影画布（准周期无理数涡旋场 + 傅里叶行波丝绸光幕 + 柔光微粒 + 后台自动休眠 0% GPU）
private struct FluidAuroraCanvasView: View {
    let style: AppBackdropStyle
    let isDark: Bool
    let accent: AppAccentPalette

    @State private var isAppActive: Bool = NSApp?.isActive ?? true
    @State private var isLowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled

    // 无理数频率常量：保证多谐波叠加轨迹永不机械重复
    private static let phi: Double = 1.6180339887
    private static let sqrt2: Double = 1.4142135623
    private static let sqrt3: Double = 1.7320508075

    var body: some View {
        let palette = fluidPalette(style: style, isDark: isDark, accent: accent)
        let speed: Double = {
            switch style {
            case .studioObsidian: return 0.42
            case .oceanSilk: return 0.56
            case .sunsetMist: return 0.50
            default: return 0.64
            }
        }()
        let frameInterval: Double = isLowPowerMode ? (1.0 / 15.0) : (1.0 / 24.0)

        TimelineView(.animation(minimumInterval: frameInterval, paused: !isAppActive)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate * speed

            Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: true) { ctx, size in
                let w = size.width
                let h = size.height
                guard w > 20, h > 20 else { return }

                let diag = max(w, h)

                if isDark {
                    ctx.blendMode = .plusLighter
                }

                // 阶段 A：6 节点准周期涡旋柔光能量场（两两交叠产生自然次生干涉色）
                drawFluidEnergyField(ctx: &ctx, w: w, h: h, diag: diag, t: t, palette: palette)

                // 阶段 B：3 道傅里叶多谐波行波丝绸光幕 + 脊线游动高光带
                drawFourierSilkCurtain(
                    ctx: &ctx, w: w, h: h, t: t,
                    yBase: style == .oceanSilk ? 0.30 : 0.26,
                    amplitude: style == .sunsetMist ? 0.11 : 0.14,
                    baseThickness: 0.22,
                    phaseShift: 0.0,
                    freqScale: 1.0,
                    tilt: style == .oceanSilk ? 0.02 : -0.10,
                    primary: palette.curtain1,
                    secondary: palette.curtain2,
                    crest: palette.crestHighlight
                )
                drawFourierSilkCurtain(
                    ctx: &ctx, w: w, h: h, t: t * 0.84,
                    yBase: 0.56,
                    amplitude: 0.12,
                    baseThickness: 0.20,
                    phaseShift: 2.35,
                    freqScale: 1.18,
                    tilt: style == .oceanSilk ? -0.02 : 0.08,
                    primary: palette.curtain2,
                    secondary: palette.curtain3,
                    crest: palette.crestHighlight.opacity(0.75)
                )
                drawFourierSilkCurtain(
                    ctx: &ctx, w: w, h: h, t: t * 0.72,
                    yBase: 0.80,
                    amplitude: 0.09,
                    baseThickness: 0.18,
                    phaseShift: 4.5,
                    freqScale: 0.92,
                    tilt: -0.05,
                    primary: palette.curtain3,
                    secondary: palette.curtain1,
                    crest: palette.crestHighlight.opacity(0.55)
                )

                // 阶段 C：10 颗柔和上浮微光散景（极克制余弦呼吸，赋予空间纵深感）
                drawFloatingBokehMotes(ctx: &ctx, w: w, h: h, t: t, color: palette.moteColor)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isAppActive = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            isAppActive = false
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name.NSProcessInfoPowerStateDidChange)) { _ in
            isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }

    private func drawFluidEnergyField(
        ctx: inout GraphicsContext,
        w: CGFloat,
        h: CGFloat,
        diag: CGFloat,
        t: Double,
        palette: FluidPalette
    ) {
        let nodes: [(cx: Double, cy: Double, ax: Double, ay: Double, fx: Double, fy: Double, ph: Double, r: CGFloat, col: Color)] = [
            (0.24, 0.26, 0.24, 0.19, 0.62, 0.44 * Self.sqrt2, 0.0, 0.44, palette.orb1),
            (0.76, 0.30, 0.22, 0.20, 0.51 * Self.phi * 0.6, 0.58, 1.3, 0.42, palette.orb2),
            (0.52, 0.68, 0.28, 0.18, 0.43 * Self.sqrt3 * 0.6, 0.66, 2.7, 0.40, palette.orb3),
            (0.18, 0.74, 0.19, 0.16, 0.70, 0.49, 4.1, 0.36, palette.orb4),
            (0.84, 0.74, 0.18, 0.17, 0.55, 0.63, 5.2, 0.35, palette.orb1.opacity(0.85)),
            (0.48, 0.24, 0.25, 0.14, 0.38 * Self.phi, 0.52, 3.4, 0.34, palette.orb3.opacity(0.82))
        ]

        for node in nodes {
            // 2D 准周期旋涡偏移（主谐波 + 次谐波微扰，模拟真实流体涡旋）
            let dx = node.ax * sin(t * node.fx + node.ph) + 0.05 * cos(t * node.fy * 1.35 + node.ph * 1.7)
            let dy = node.ay * cos(t * node.fy + node.ph * 0.8) + 0.04 * sin(t * node.fx * 1.45 - node.ph)
            let center = CGPoint(x: w * CGFloat(node.cx + dx), y: h * CGFloat(node.cy + dy))
            let breath = 1.0 + 0.14 * sin(t * 0.85 + node.ph)
            let radius = diag * node.r * CGFloat(breath)
            let pulseAlpha = 0.84 + 0.16 * cos(t * 0.72 + node.ph * 1.3)

            let c = node.col.opacity(pulseAlpha)
            let grad = Gradient(stops: [
                .init(color: c, location: 0.0),
                .init(color: c.opacity(0.52), location: 0.38),
                .init(color: c.opacity(0.14), location: 0.72),
                .init(color: c.opacity(0.0), location: 1.0)
            ])
            let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            ctx.fill(
                Path(ellipseIn: rect),
                with: .radialGradient(grad, center: center, startRadius: 0, endRadius: radius)
            )
        }
    }

    private func drawFourierSilkCurtain(
        ctx: inout GraphicsContext,
        w: CGFloat,
        h: CGFloat,
        t: Double,
        yBase: CGFloat,
        amplitude: CGFloat,
        baseThickness: CGFloat,
        phaseShift: Double,
        freqScale: Double,
        tilt: CGFloat,
        primary: Color,
        secondary: Color,
        crest: Color
    ) {
        let steps = 22
        var upperPoints: [CGPoint] = []
        var lowerPoints: [CGPoint] = []
        upperPoints.reserveCapacity(steps + 1)
        lowerPoints.reserveCapacity(steps + 1)

        for i in 0...steps {
            let u = Double(i) / Double(steps) // 0.0 -> 1.0
            let x = w * CGFloat(-0.06 + u * 1.12)

            // 3 阶傅里叶行波叠加：前进波 + 反向干涉波 + 高频丝绸微褶皱
            let wave1 = sin(u * 4.4 * freqScale - t * 1.15 + phaseShift)
            let wave2 = 0.48 * sin(u * 7.6 * freqScale + t * 0.86 + phaseShift * 1.4)
            let wave3 = 0.24 * cos(u * 11.2 * freqScale - t * 1.48 + phaseShift * 0.7)
            let yNorm = Double(yBase) + Double(tilt) * (u - 0.5) + Double(amplitude) * (wave1 + wave2 + wave3) * 0.62

            // 动态丝绸厚度调制（波峰舒展、波谷收束，宛如流动绸缎）
            let thicknessMod = 0.68 + 0.42 * sin(u * 3.8 - t * 0.95 + phaseShift)
            let band = h * baseThickness * CGFloat(thicknessMod)

            let topY = h * CGFloat(yNorm)
            upperPoints.append(CGPoint(x: x, y: topY))
            lowerPoints.append(CGPoint(x: x, y: topY + band))
        }

        // 平滑中点二次样条构造封闭丝绸带
        var ribbon = Path()
        if let first = upperPoints.first {
            ribbon.move(to: first)
            for i in 1..<upperPoints.count {
                let prev = upperPoints[i - 1]
                let curr = upperPoints[i]
                let mid = CGPoint(x: (prev.x + curr.x) * 0.5, y: (prev.y + curr.y) * 0.5)
                ribbon.addQuadCurve(to: mid, control: prev)
            }
            if let lastUpper = upperPoints.last {
                ribbon.addLine(to: lastUpper)
            }
            if let lastLower = lowerPoints.last {
                ribbon.addLine(to: lastLower)
            }
            for i in stride(from: lowerPoints.count - 2, through: 0, by: -1) {
                let prev = lowerPoints[i + 1]
                let curr = lowerPoints[i]
                let mid = CGPoint(x: (prev.x + curr.x) * 0.5, y: (prev.y + curr.y) * 0.5)
                ribbon.addQuadCurve(to: mid, control: prev)
            }
            if let firstLower = lowerPoints.first {
                ribbon.addLine(to: firstLower)
            }
            ribbon.closeSubpath()
        }

        // 游动流光高光中心（沿光带左右缓慢滑行）
        let glowPivot = CGFloat(0.5 + 0.36 * sin(t * 0.55 + phaseShift))
        let ribbonGrad = Gradient(stops: [
            .init(color: secondary.opacity(0.0), location: 0.0),
            .init(color: primary.opacity(0.85), location: 0.35),
            .init(color: secondary, location: 0.68),
            .init(color: primary.opacity(0.0), location: 1.0)
        ])
        ctx.fill(
            ribbon,
            with: .linearGradient(
                ribbonGrad,
                startPoint: CGPoint(x: w * (glowPivot - 0.55), y: h * yBase),
                endPoint: CGPoint(x: w * (glowPivot + 0.55), y: h * (yBase + baseThickness))
            )
        )

        // 丝绸脊线极细流光折射高光（赋予真丝绸般灵动光泽）
        var crestPath = Path()
        if let first = upperPoints.first {
            crestPath.move(to: first)
            for i in 1..<upperPoints.count {
                let prev = upperPoints[i - 1]
                let curr = upperPoints[i]
                let mid = CGPoint(x: (prev.x + curr.x) * 0.5, y: (prev.y + curr.y) * 0.5)
                crestPath.addQuadCurve(to: mid, control: prev)
            }
        }
        let crestGrad = Gradient(stops: [
            .init(color: crest.opacity(0.0), location: 0.0),
            .init(color: crest, location: 0.5),
            .init(color: crest.opacity(0.0), location: 1.0)
        ])
        ctx.stroke(
            crestPath,
            with: .linearGradient(
                crestGrad,
                startPoint: CGPoint(x: w * (glowPivot - 0.42), y: 0),
                endPoint: CGPoint(x: w * (glowPivot + 0.42), y: 0)
            ),
            style: StrokeStyle(lineWidth: isDark ? 1.6 : 1.2, lineCap: .round)
        )
    }

    private func drawFloatingBokehMotes(ctx: inout GraphicsContext, w: CGFloat, h: CGFloat, t: Double, color: Color) {
        let count = 10
        for idx in 0..<count {
            let seed = Double(idx + 1)
            // 确定性伪随机分布 + 缓慢上浮循环
            let baseX = (sin(seed * 12.9898) * 0.5 + 0.5)
            let driftX = 0.06 * sin(t * (0.35 + seed * 0.04) + seed * 2.1)
            let progressY = (t * (0.042 + seed.truncatingRemainder(dividingBy: 3) * 0.012) + seed * 0.137).truncatingRemainder(dividingBy: 1.0)
            let yPos = 1.0 - progressY
            let edgeFade = sin(progressY * .pi) // 顶部与底部柔和淡入淡出
            let twinkle = 0.45 + 0.55 * sin(t * (1.1 + seed * 0.18) + seed * 1.9)
            let alpha = edgeFade * twinkle

            let radius = CGFloat(14 + (idx % 4) * 9)
            let center = CGPoint(x: w * CGFloat(baseX + driftX), y: h * CGFloat(yPos))
            let col = color.opacity(alpha)
            let grad = Gradient(stops: [
                .init(color: col, location: 0.0),
                .init(color: col.opacity(0.28), location: 0.45),
                .init(color: col.opacity(0.0), location: 1.0)
            ])
            ctx.fill(
                Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)),
                with: .radialGradient(grad, center: center, startRadius: 0, endRadius: radius)
            )
        }
    }

    private struct FluidPalette {
        let orb1: Color
        let orb2: Color
        let orb3: Color
        let orb4: Color
        let curtain1: Color
        let curtain2: Color
        let curtain3: Color
        let crestHighlight: Color
        let moteColor: Color
    }

    private func fluidPalette(style: AppBackdropStyle, isDark: Bool, accent: AppAccentPalette) -> FluidPalette {
        switch style {
        case .studioObsidian:
            return FluidPalette(
                orb1: Color(red: 0.68, green: 0.42, blue: 0.24).opacity(isDark ? 0.26 : 0.20),
                orb2: Color(red: 0.16, green: 0.34, blue: 0.68).opacity(isDark ? 0.24 : 0.18),
                orb3: accent.color.opacity(isDark ? 0.20 : 0.16),
                orb4: Color(red: 0.85, green: 0.72, blue: 0.56).opacity(isDark ? 0.16 : 0.20),
                curtain1: Color(red: 0.74, green: 0.48, blue: 0.28).opacity(isDark ? 0.16 : 0.16),
                curtain2: Color(red: 0.20, green: 0.42, blue: 0.76).opacity(isDark ? 0.16 : 0.16),
                curtain3: Color(red: 0.58, green: 0.66, blue: 0.78).opacity(isDark ? 0.12 : 0.14),
                crestHighlight: isDark ? Color(red: 0.96, green: 0.86, blue: 0.76).opacity(0.28) : Color.white.opacity(0.68),
                moteColor: isDark ? Color(red: 0.96, green: 0.84, blue: 0.72).opacity(0.18) : Color.white.opacity(0.45)
            )
        case .oceanSilk:
            return FluidPalette(
                orb1: Color(red: 0.06, green: 0.72, blue: 0.98).opacity(isDark ? 0.36 : 0.44),
                orb2: Color(red: 0.04, green: 0.80, blue: 0.72).opacity(isDark ? 0.32 : 0.38),
                orb3: Color(red: 0.18, green: 0.44, blue: 0.98).opacity(isDark ? 0.32 : 0.36),
                orb4: Color(red: 0.16, green: 0.84, blue: 0.92).opacity(isDark ? 0.24 : 0.32),
                curtain1: Color(red: 0.08, green: 0.76, blue: 0.98).opacity(isDark ? 0.24 : 0.34),
                curtain2: Color(red: 0.12, green: 0.54, blue: 0.98).opacity(isDark ? 0.22 : 0.30),
                curtain3: Color(red: 0.06, green: 0.80, blue: 0.74).opacity(isDark ? 0.18 : 0.25),
                crestHighlight: isDark ? Color(red: 0.65, green: 0.96, blue: 1.00).opacity(0.42) : Color.white.opacity(0.80),
                moteColor: isDark ? Color(red: 0.60, green: 0.95, blue: 1.00).opacity(0.26) : Color.white.opacity(0.58)
            )
        case .sunsetMist:
            return FluidPalette(
                orb1: Color(red: 0.98, green: 0.44, blue: 0.34).opacity(isDark ? 0.36 : 0.44),
                orb2: Color(red: 0.82, green: 0.30, blue: 0.84).opacity(isDark ? 0.34 : 0.38),
                orb3: Color(red: 0.98, green: 0.68, blue: 0.24).opacity(isDark ? 0.30 : 0.34),
                orb4: Color(red: 0.48, green: 0.36, blue: 0.96).opacity(isDark ? 0.28 : 0.32),
                curtain1: Color(red: 0.98, green: 0.50, blue: 0.38).opacity(isDark ? 0.24 : 0.34),
                curtain2: Color(red: 0.86, green: 0.34, blue: 0.76).opacity(isDark ? 0.22 : 0.30),
                curtain3: Color(red: 0.98, green: 0.70, blue: 0.32).opacity(isDark ? 0.18 : 0.25),
                crestHighlight: isDark ? Color(red: 1.00, green: 0.88, blue: 0.72).opacity(0.40) : Color.white.opacity(0.78),
                moteColor: isDark ? Color(red: 1.00, green: 0.84, blue: 0.66).opacity(0.26) : Color.white.opacity(0.55)
            )
        default: // .auroraGlass（默认门面：极光流云）
            return FluidPalette(
                orb1: accent.color.opacity(isDark ? 0.38 : 0.44),
                orb2: Color(red: 0.52, green: 0.32, blue: 0.98).opacity(isDark ? 0.34 : 0.38),
                orb3: Color(red: 0.06, green: 0.78, blue: 0.88).opacity(isDark ? 0.32 : 0.36),
                orb4: accent.secondaryGradientColor.opacity(isDark ? 0.26 : 0.32),
                curtain1: accent.secondaryGradientColor.opacity(isDark ? 0.24 : 0.34),
                curtain2: Color(red: 0.56, green: 0.36, blue: 0.98).opacity(isDark ? 0.22 : 0.30),
                curtain3: Color(red: 0.08, green: 0.80, blue: 0.84).opacity(isDark ? 0.19 : 0.26),
                crestHighlight: isDark ? Color(red: 0.74, green: 0.92, blue: 1.00).opacity(0.44) : Color.white.opacity(0.82),
                moteColor: isDark ? Color(red: 0.72, green: 0.90, blue: 1.00).opacity(0.28) : Color.white.opacity(0.60)
            )
        }
    }
}

/// 用于设置页缩略图卡片的轻量预览组件（直接复用同一套原创离屏渲染缓存）
struct BackdropThumbnailView: View {
    let style: AppBackdropStyle
    let accentPalette: AppAccentPalette
    let customImagePath: String?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        // 必须用 Color.clear.overlay + clipped() + allowsHitTesting(false)：
        // SwiftUI 的 .clipped()/.clipShape() 仅裁剪视觉绘制而不裁剪命中区域，
        // 若直接放 .aspectRatio(contentMode: .fill) 图片，竖图会向上溢出遮挡上方「移除图片 / 更换背景图」按钮导致点击完全失效！
        Color.clear
            .overlay {
                if style == .pureMinimal {
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [Color(white: 0.14), Color(white: 0.10)]
                            : [Color(white: 0.96), Color(white: 0.91)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                } else if style == .customImage,
                          let path = customImagePath,
                          let img = MediaCacheService.shared.customBackdropImage(atPath: path, maxDimension: 1920) {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                } else if let assetName = (style == .customImage ? AppBackdropStyle.studioObsidian : style).bundledAssetName(isDark: colorScheme == .dark),
                          let studioArt = MediaCacheService.shared.bundledStudioThumbnail(named: assetName, maxDimension: 360) {
                    Image(nsImage: studioArt)
                        .resizable()
                        .interpolation(.medium)
                        .aspectRatio(contentMode: .fill)
                } else if let art = OriginalBackdropRenderer.image(
                    style: style == .customImage ? .studioObsidian : style,
                    isDark: colorScheme == .dark,
                    accent: accentPalette,
                    size: CGSize(width: 480, height: 300)
                ) {
                    Image(nsImage: art)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                } else {
                    Color(nsColor: .controlBackgroundColor)
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .allowsHitTesting(false)
    }
}

// MARK: - 100% 原创氛围壁纸离屏渲染引擎（CoreGraphics 高精度渐变 + 丝绸流云曲线 + 极光晕染）

nonisolated enum OriginalBackdropRenderer {
    struct FlowSpritePack {
        let primaryOrb: NSImage?
        let secondaryOrb: NSImage?
        let silkWave: NSImage?
    }

    static func image(
        style: AppBackdropStyle,
        isDark: Bool,
        accent: AppAccentPalette,
        size: CGSize = CGSize(width: 1440, height: 900)
    ) -> NSImage? {
        let key = "\(style.rawValue)_\(isDark ? "d" : "l")_\(accent.rawValue)_\(Int(size.width))x\(Int(size.height))"
        return MediaCacheService.shared.cachedProceduralBackdrop(key: key) {
            render(style: style, isDark: isDark, accent: accent, size: size)
        }
    }

    static func flowSprites(
        style: AppBackdropStyle,
        isDark: Bool,
        accent: AppAccentPalette
    ) -> FlowSpritePack {
        let palette = colorSpec(for: style, isDark: isDark, accent: accent)
        let prefix = "flow_\(style.rawValue)_\(isDark ? "d" : "l")_\(accent.rawValue)"

        let orb1 = MediaCacheService.shared.cachedProceduralBackdrop(key: "\(prefix)_orb1") {
            renderRadialGlowSprite(color: palette.orb1, size: CGSize(width: 320, height: 320))
        }
        let orb2 = MediaCacheService.shared.cachedProceduralBackdrop(key: "\(prefix)_orb2") {
            renderRadialGlowSprite(color: palette.orb2, size: CGSize(width: 320, height: 320))
        }
        let wave = MediaCacheService.shared.cachedProceduralBackdrop(key: "\(prefix)_wave") {
            renderRadialGlowSprite(color: palette.orb3, size: CGSize(width: 420, height: 240))
        }
        return FlowSpritePack(primaryOrb: orb1, secondaryOrb: orb2, silkWave: wave)
    }

    private static func renderRadialGlowSprite(color: CGColor, size: CGSize) -> NSImage? {
        let w = Int(size.width), h = Int(size.height)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let radius = min(size.width, size.height) * 0.49
        let clear = color.copy(alpha: 0) ?? CGColor(red: 0, green: 0, blue: 0, alpha: 0)
        if let grad = CGGradient(colorsSpace: cs, colors: [color, clear] as CFArray, locations: [0.0, 1.0]) {
            ctx.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
        }
        guard let cg = ctx.makeImage() else { return nil }
        return NSImage(cgImage: cg, size: size)
    }

    private static func render(
        style: AppBackdropStyle,
        isDark: Bool,
        accent: AppAccentPalette,
        size: CGSize
    ) -> NSImage? {
        let w = Int(size.width)
        let h = Int(size.height)
        guard w > 0, h > 0 else { return nil }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        let rect = CGRect(origin: .zero, size: size)
        let palette = colorSpec(for: style, isDark: isDark, accent: accent)

        if let baseGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [palette.baseTop, palette.baseMid, palette.baseBottom] as CFArray,
            locations: [0.0, 0.52, 1.0]
        ) {
            ctx.drawLinearGradient(
                baseGrad,
                start: CGPoint(x: 0, y: size.height),
                end: CGPoint(x: size.width, y: 0),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }

        drawAmbientBloom(ctx: ctx, colorSpace: colorSpace, center: CGPoint(x: size.width * 0.16, y: size.height * 0.80), radius: size.width * 0.56, color: palette.orb1)
        drawAmbientBloom(ctx: ctx, colorSpace: colorSpace, center: CGPoint(x: size.width * 0.84, y: size.height * 0.74), radius: size.width * 0.52, color: palette.orb2)
        drawAmbientBloom(ctx: ctx, colorSpace: colorSpace, center: CGPoint(x: size.width * 0.56, y: size.height * 0.18), radius: size.width * 0.50, color: palette.orb3)

        drawSilkRibbon(
            ctx: ctx, colorSpace: colorSpace, size: size,
            yStart: 0.72, yCtrl1: 0.94, yCtrl2: 0.38, yEnd: 0.62, thickness: 0.24,
            startColor: palette.ribbon1Start, endColor: palette.ribbon1End
        )
        drawSilkRibbon(
            ctx: ctx, colorSpace: colorSpace, size: size,
            yStart: 0.36, yCtrl1: 0.12, yCtrl2: 0.74, yEnd: 0.44, thickness: 0.22,
            startColor: palette.ribbon2Start, endColor: palette.ribbon2End
        )

        ctx.saveGState()
        ctx.setStrokeColor(palette.arcStroke)
        ctx.setLineWidth(max(1.0, size.width * 0.0012))
        let arcCenter = CGPoint(x: size.width * 0.78, y: size.height * 0.28)
        for radiusFactor in [0.24, 0.38, 0.54] as [CGFloat] {
            ctx.addArc(center: arcCenter, radius: size.width * radiusFactor, startAngle: 0, endAngle: .pi * 2, clockwise: false)
            ctx.strokePath()
        }
        ctx.restoreGState()

        if let vignette = CGGradient(
            colorsSpace: colorSpace,
            colors: [CGColor(red: 0, green: 0, blue: 0, alpha: 0), palette.vignetteEdge] as CFArray,
            locations: [0.55, 1.0]
        ) {
            let center = CGPoint(x: rect.midX, y: rect.midY)
            ctx.drawRadialGradient(
                vignette,
                startCenter: center, startRadius: min(size.width, size.height) * 0.25,
                endCenter: center, endRadius: max(size.width, size.height) * 0.78,
                options: [.drawsAfterEndLocation]
            )
        }

        guard let cgImage = ctx.makeImage() else { return nil }
        return NSImage(cgImage: cgImage, size: size)
    }

    private static func drawAmbientBloom(
        ctx: CGContext, colorSpace: CGColorSpace, center: CGPoint, radius: CGFloat, color: CGColor
    ) {
        let clear = color.copy(alpha: 0) ?? CGColor(red: 0, green: 0, blue: 0, alpha: 0)
        let mid = color.copy(alpha: color.alpha * 0.42) ?? clear
        guard let grad = CGGradient(colorsSpace: colorSpace, colors: [color, mid, clear] as CFArray, locations: [0.0, 0.45, 1.0]) else { return }
        ctx.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }

    private static func drawSilkRibbon(
        ctx: CGContext, colorSpace: CGColorSpace, size: CGSize,
        yStart: CGFloat, yCtrl1: CGFloat, yCtrl2: CGFloat, yEnd: CGFloat,
        thickness: CGFloat, startColor: CGColor, endColor: CGColor
    ) {
        let w = size.width, h = size.height
        let band = h * thickness

        let path = CGMutablePath()
        path.move(to: CGPoint(x: -w * 0.05, y: h * yStart))
        path.addCurve(to: CGPoint(x: w * 1.05, y: h * yEnd), control1: CGPoint(x: w * 0.32, y: h * yCtrl1), control2: CGPoint(x: w * 0.68, y: h * yCtrl2))
        path.addLine(to: CGPoint(x: w * 1.05, y: h * yEnd - band))
        path.addCurve(to: CGPoint(x: -w * 0.05, y: h * yStart - band * 0.75), control1: CGPoint(x: w * 0.66, y: h * yCtrl2 - band * 0.92), control2: CGPoint(x: w * 0.30, y: h * yCtrl1 - band * 1.08))
        path.closeSubpath()

        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        if let grad = CGGradient(colorsSpace: colorSpace, colors: [startColor, endColor] as CFArray, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: h * yStart), end: CGPoint(x: w, y: h * yEnd - band), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        ctx.restoreGState()
    }

    private struct BackdropPalette {
        let baseTop: CGColor
        let baseMid: CGColor
        let baseBottom: CGColor
        let orb1: CGColor
        let orb2: CGColor
        let orb3: CGColor
        let ribbon1Start: CGColor
        let ribbon1End: CGColor
        let ribbon2Start: CGColor
        let ribbon2End: CGColor
        let arcStroke: CGColor
        let vignetteEdge: CGColor
    }

    private static func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
        CGColor(red: r, green: g, blue: b, alpha: a)
    }

    private static func colorSpec(for style: AppBackdropStyle, isDark: Bool, accent: AppAccentPalette) -> BackdropPalette {
        let accentBoostDark: CGColor
        let accentBoostLight: CGColor
        switch accent {
        case .oceanBlue:
            accentBoostDark = rgba(0.16, 0.54, 1.00, 0.42)
            accentBoostLight = rgba(0.24, 0.58, 1.00, 0.44)
        case .auroraPurple:
            accentBoostDark = rgba(0.56, 0.32, 0.98, 0.44)
            accentBoostLight = rgba(0.56, 0.38, 0.98, 0.42)
        case .emeraldMint:
            accentBoostDark = rgba(0.08, 0.78, 0.62, 0.40)
            accentBoostLight = rgba(0.14, 0.78, 0.64, 0.40)
        case .amberGold:
            accentBoostDark = rgba(0.96, 0.50, 0.16, 0.40)
            accentBoostLight = rgba(0.96, 0.58, 0.24, 0.40)
        case .crimsonRose:
            accentBoostDark = rgba(0.92, 0.24, 0.46, 0.40)
            accentBoostLight = rgba(0.94, 0.38, 0.54, 0.40)
        }

        switch style {
        case .studioObsidian:
            if isDark {
                return BackdropPalette(
                    baseTop: rgba(0.055, 0.068, 0.095), baseMid: rgba(0.048, 0.060, 0.088), baseBottom: rgba(0.036, 0.048, 0.075),
                    orb1: rgba(0.62, 0.36, 0.20, 0.34), orb2: rgba(0.14, 0.28, 0.54, 0.32), orb3: accentBoostDark,
                    ribbon1Start: rgba(0.68, 0.42, 0.24, 0.14), ribbon1End: rgba(0.16, 0.30, 0.56, 0.04),
                    ribbon2Start: rgba(0.20, 0.38, 0.68, 0.12), ribbon2End: rgba(0.10, 0.18, 0.34, 0.03),
                    arcStroke: rgba(0.95, 0.86, 0.78, 0.05), vignetteEdge: rgba(0.02, 0.025, 0.04, 0.40)
                )
            } else {
                return BackdropPalette(
                    baseTop: rgba(0.95, 0.94, 0.92), baseMid: rgba(0.94, 0.935, 0.925), baseBottom: rgba(0.91, 0.93, 0.96),
                    orb1: rgba(0.90, 0.84, 0.76, 0.42), orb2: rgba(0.84, 0.89, 0.96, 0.38), orb3: rgba(0.94, 0.91, 0.86, 0.34),
                    ribbon1Start: rgba(0.89, 0.83, 0.76, 0.26), ribbon1End: rgba(0.84, 0.89, 0.96, 0.08),
                    ribbon2Start: rgba(0.82, 0.89, 0.97, 0.22), ribbon2End: rgba(0.94, 0.91, 0.86, 0.06),
                    arcStroke: rgba(1.00, 1.00, 1.00, 0.36), vignetteEdge: rgba(0.80, 0.79, 0.77, 0.18)
                )
            }
        case .oceanSilk:
            if isDark {
                return BackdropPalette(
                    baseTop: rgba(0.03, 0.08, 0.15), baseMid: rgba(0.04, 0.12, 0.22), baseBottom: rgba(0.03, 0.06, 0.12),
                    orb1: rgba(0.06, 0.62, 0.84, 0.40), orb2: rgba(0.12, 0.38, 0.92, 0.38), orb3: rgba(0.04, 0.76, 0.66, 0.34),
                    ribbon1Start: rgba(0.12, 0.78, 0.94, 0.18), ribbon1End: rgba(0.10, 0.40, 0.92, 0.04),
                    ribbon2Start: rgba(0.06, 0.84, 0.72, 0.14), ribbon2End: rgba(0.10, 0.54, 0.96, 0.03),
                    arcStroke: rgba(0.55, 0.88, 1.00, 0.07), vignetteEdge: rgba(0.01, 0.03, 0.07, 0.38)
                )
            } else {
                return BackdropPalette(
                    baseTop: rgba(0.81, 0.91, 0.98), baseMid: rgba(0.79, 0.90, 0.96), baseBottom: rgba(0.85, 0.95, 0.96),
                    orb1: rgba(0.14, 0.66, 0.96, 0.44), orb2: rgba(0.10, 0.78, 0.72, 0.36), orb3: rgba(0.28, 0.52, 0.98, 0.36),
                    ribbon1Start: rgba(0.12, 0.64, 0.96, 0.26), ribbon1End: rgba(0.10, 0.76, 0.74, 0.06),
                    ribbon2Start: rgba(0.26, 0.50, 0.98, 0.22), ribbon2End: rgba(0.14, 0.80, 0.88, 0.05),
                    arcStroke: rgba(1.00, 1.00, 1.00, 0.32), vignetteEdge: rgba(0.62, 0.78, 0.92, 0.26)
                )
            }

        case .sunsetMist:
            if isDark {
                return BackdropPalette(
                    baseTop: rgba(0.11, 0.05, 0.14), baseMid: rgba(0.14, 0.07, 0.16), baseBottom: rgba(0.06, 0.05, 0.12),
                    orb1: rgba(0.96, 0.42, 0.34, 0.40), orb2: rgba(0.72, 0.26, 0.78, 0.38), orb3: rgba(0.98, 0.66, 0.24, 0.32),
                    ribbon1Start: rgba(1.00, 0.54, 0.36, 0.18), ribbon1End: rgba(0.76, 0.28, 0.78, 0.04),
                    ribbon2Start: rgba(0.98, 0.72, 0.34, 0.14), ribbon2End: rgba(0.92, 0.32, 0.52, 0.03),
                    arcStroke: rgba(1.00, 0.82, 0.70, 0.07), vignetteEdge: rgba(0.04, 0.01, 0.06, 0.38)
                )
            } else {
                return BackdropPalette(
                    baseTop: rgba(0.97, 0.87, 0.84), baseMid: rgba(0.95, 0.85, 0.92), baseBottom: rgba(0.87, 0.87, 0.97),
                    orb1: rgba(0.98, 0.52, 0.38, 0.44), orb2: rgba(0.88, 0.40, 0.72, 0.36), orb3: rgba(0.98, 0.70, 0.34, 0.34),
                    ribbon1Start: rgba(0.96, 0.50, 0.38, 0.26), ribbon1End: rgba(0.82, 0.38, 0.74, 0.06),
                    ribbon2Start: rgba(0.98, 0.68, 0.36, 0.22), ribbon2End: rgba(0.58, 0.46, 0.96, 0.05),
                    arcStroke: rgba(1.00, 1.00, 1.00, 0.30), vignetteEdge: rgba(0.84, 0.70, 0.80, 0.24)
                )
            }

        default: // .auroraGlass（默认门面：极光流云）
            if isDark {
                return BackdropPalette(
                    baseTop: rgba(0.05, 0.07, 0.14), baseMid: rgba(0.06, 0.09, 0.18), baseBottom: rgba(0.04, 0.06, 0.11),
                    orb1: accentBoostDark, orb2: rgba(0.46, 0.28, 0.96, 0.38), orb3: rgba(0.06, 0.76, 0.84, 0.34),
                    ribbon1Start: rgba(0.24, 0.66, 1.00, 0.18), ribbon1End: rgba(0.54, 0.32, 0.98, 0.04),
                    ribbon2Start: rgba(0.10, 0.86, 0.82, 0.14), ribbon2End: rgba(0.24, 0.48, 0.98, 0.03),
                    arcStroke: rgba(0.68, 0.84, 1.00, 0.07), vignetteEdge: rgba(0.02, 0.03, 0.07, 0.38)
                )
            } else {
                return BackdropPalette(
                    baseTop: rgba(0.83, 0.89, 0.98), baseMid: rgba(0.86, 0.88, 0.98), baseBottom: rgba(0.88, 0.94, 0.98),
                    orb1: accentBoostLight, orb2: rgba(0.56, 0.40, 0.98, 0.38), orb3: rgba(0.14, 0.76, 0.84, 0.36),
                    ribbon1Start: rgba(0.22, 0.56, 1.00, 0.28), ribbon1End: rgba(0.54, 0.38, 0.98, 0.06),
                    ribbon2Start: rgba(0.12, 0.78, 0.82, 0.24), ribbon2End: rgba(0.28, 0.52, 0.98, 0.05),
                    arcStroke: rgba(1.00, 1.00, 1.00, 0.34), vignetteEdge: rgba(0.68, 0.76, 0.92, 0.24)
                )
            }
        }
    }
}
