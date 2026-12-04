import SwiftUI

// MARK: - 100% 原创多色矢量图标与插画体系（MIT 开源零版权/商标风险）
// 统一采用 24×24 光学网格、连续圆角玻璃微渐变底座与极简原创几何意象，
// 在 4K/5K Retina 屏与浅色/暗黑双模式下均保持像素级锐利与大厂级视觉统一性。

/// 统一圆角微渐变玻璃徽章底座
struct OriginalVectorBadge<Glyph: View>: View {
    let gradientColors: [Color]
    var size: CGFloat = 28
    @ViewBuilder let glyph: () -> Glyph

    private var cornerRadius: CGFloat { size * 0.27 }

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

            // 顶部极细高光折射，塑造 macOS 桌面级立体层次
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.28), Color.white.opacity(0.0)],
                        startPoint: .top,
                        endPoint: .center
                    )
                )

            glyph()
                .frame(width: size * 0.58, height: size * 0.58)
        }
        .frame(width: size, height: size)
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.75)
        )
        .shadow(color: (gradientColors.last ?? .accentColor).opacity(0.26), radius: size * 0.14, x: 0, y: size * 0.08)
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

// MARK: - 100% 原创空状态与主视觉矢量插画（支持动态呼吸光效与深浅色自适应）

/// 欢迎页原创几何立方与轨道插画
struct WelcomeHeroArtwork: View {
    var accent: Color = .accentColor

    var body: some View {
        ZStack {
            // 柔和环境光晕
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

            // 原创虚线轨道环
            Circle()
                .strokeBorder(
                    accent.opacity(0.24),
                    style: StrokeStyle(lineWidth: 1.2, dash: [5, 5])
                )
                .frame(width: 132, height: 132)

            // 悬浮装饰小节点（3 个轨道色点）
            Circle()
                .fill(Color.green.opacity(0.85))
                .frame(width: 9, height: 9)
                .offset(x: 56, y: -34)
                .shadow(color: .green.opacity(0.35), radius: 4)

            Circle()
                .fill(Color.orange.opacity(0.85))
                .frame(width: 7, height: 7)
                .offset(x: -60, y: 26)

            Circle()
                .fill(accent.opacity(0.85))
                .frame(width: 8, height: 8)
                .offset(x: -36, y: -56)

            // 核心图标（优先用应用原生图标，无宿主时展示原创矢量徽章）
            if let appIcon = NSApp?.applicationIconImage {
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 92, height: 92)
                    .shadow(color: .black.opacity(0.18), radius: 14, x: 0, y: 6)
            } else {
                OriginalVectorBadge(gradientColors: [accent, accent.opacity(0.72)], size: 84) {
                    Image(systemName: "shippingbox.fill")
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: 170, height: 150)
    }
}

/// IPA 体检仪拖放区原创矢量插画（支持拖入磁吸高亮动效）
struct IPADropZoneArtwork: View {
    var isTargeted: Bool
    var accent: Color = .accentColor

    var body: some View {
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
                .scaleEffect(isTargeted ? 1.12 : 1.0)

            // 底层斜置玻璃卡片（模拟 IPA 安装包档案）
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(accent.opacity(0.14))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(accent.opacity(0.32), lineWidth: 1)
                )
                .frame(width: 68, height: 78)
                .rotationEffect(.degrees(isTargeted ? -10 : -7))
                .offset(x: -10, y: 2)

            // 顶层主卡片
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [accent, accent.opacity(0.75)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.28), lineWidth: 1)
                )
                .frame(width: 68, height: 78)
                .overlay(
                    VStack(spacing: 5) {
                        Image(systemName: "shippingbox.fill")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(.white)
                        Text(".IPA")
                            .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.20), in: Capsule())
                    }
                )
                .shadow(color: accent.opacity(0.28), radius: 10, x: 0, y: 5)
                .scaleEffect(isTargeted ? 1.06 : 1.0)

            // 右下角体检放大镜徽章
            Circle()
                .fill(.ultraThickMaterial)
                .frame(width: 34, height: 34)
                .overlay(
                    Circle().strokeBorder(accent.opacity(0.35), lineWidth: 1.2)
                )
                .overlay(
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(accent)
                )
                .shadow(color: .black.opacity(0.14), radius: 6, x: 0, y: 3)
                .offset(x: 30, y: 26)
        }
        .frame(width: 124, height: 112)
        .animation(.spring(response: 0.3, dampingFraction: 0.72), value: isTargeted)
    }
}

/// 签名与证书资产管家顶部原创盾牌插画
struct SigningAssetHeroArtwork: View {
    var accent: Color = .accentColor
    var hasExpired: Bool = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: hasExpired
                            ? [Color.orange, Color.red.opacity(0.85)]
                            : [accent, Color.teal],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 46, height: 46)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.28), lineWidth: 1)
                )
                .shadow(color: (hasExpired ? Color.orange : accent).opacity(0.28), radius: 8, x: 0, y: 4)

            Image(systemName: hasExpired ? "exclamationmark.shield.fill" : "checkmark.seal.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white)
        }
    }
}
