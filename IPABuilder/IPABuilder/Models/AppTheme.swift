import SwiftUI
import AppKit

enum AppThemeMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "白天模式"
        case .dark: return "夜间模式"
        }
    }

    var shortTitle: String {
        switch self {
        case .system: return "系统"
        case .light: return "白天"
        case .dark: return "夜间"
        }
    }

    var iconName: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.stars.fill"
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    func applyToApplication() {
        guard let app = NSApp else { return }
        let targetAppearance: NSAppearance?
        switch self {
        case .system:
            targetAppearance = nil
        case .light:
            targetAppearance = NSAppearance(named: .aqua)
        case .dark:
            targetAppearance = NSAppearance(named: .darkAqua)
        }
        app.appearance = targetAppearance
        // macOS 14–27 已知问题：仅改 app.appearance 时，曾被 preferredColorScheme 覆写过的 NSWindow
        // 在切回「跟随系统 (nil)」时可能残留旧外观；必须同步重置所有窗口的 window.appearance
        for window in app.windows {
            window.appearance = targetAppearance
        }
    }
}

/// 5 套 100% 原创桌面级强调色主题，兼顾浅色与暗黑模式下的高对比度与柔和质感
nonisolated enum AppAccentPalette: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case oceanBlue
    case auroraPurple
    case emeraldMint
    case amberGold
    case crimsonRose

    var id: String { rawValue }

    var title: String {
        switch self {
        case .oceanBlue: return "深海蓝"
        case .auroraPurple: return "极光紫"
        case .emeraldMint: return "翡翠绿"
        case .amberGold: return "琥珀橙"
        case .crimsonRose: return "绯红粉"
        }
    }

    var subtitle: String {
        switch self {
        case .oceanBlue: return "经典沉稳"
        case .auroraPurple: return "灵感优雅"
        case .emeraldMint: return "清新通透"
        case .amberGold: return "温暖活力"
        case .crimsonRose: return "鲜明质感"
        }
    }

    /// 白天模式沉稳高对比 RGB（瓷白毛玻璃与主按钮均达 WCAG AA+ 对比度）
    var lightComponents: (r: Double, g: Double, b: Double) {
        switch self {
        case .oceanBlue:    return (0.10, 0.44, 0.94)
        case .auroraPurple: return (0.46, 0.26, 0.90)
        case .emeraldMint:  return (0.04, 0.56, 0.40)
        case .amberGold:    return (0.84, 0.36, 0.06)
        case .crimsonRose:  return (0.82, 0.14, 0.32)
        }
    }

    /// 夜间模式控件填充与 `.tint` RGB（保证白色主按钮文案清晰可读，同时较浅色更明亮通透）
    var darkComponents: (r: Double, g: Double, b: Double) {
        switch self {
        case .oceanBlue:    return (0.15, 0.56, 1.00)
        case .auroraPurple: return (0.58, 0.40, 1.00)
        case .emeraldMint:  return (0.10, 0.68, 0.50)
        case .amberGold:    return (0.90, 0.48, 0.12)
        case .crimsonRose:  return (0.94, 0.28, 0.46)
        }
    }

    /// 夜间模式透底前景高光 RGB（用于深海/极光毛玻璃上的图标、指示条与文字，L≈0.44-0.66，绝不与深色背景糊成一团）
    var darkForegroundComponents: (r: Double, g: Double, b: Double) {
        switch self {
        case .oceanBlue:    return (0.48, 0.80, 1.00)
        case .auroraPurple: return (0.78, 0.64, 1.00)
        case .emeraldMint:  return (0.36, 0.92, 0.74)
        case .amberGold:    return (1.00, 0.74, 0.36)
        case .crimsonRose:  return (1.00, 0.54, 0.68)
        }
    }

    /// 按浅色/深色自动返回透底高可读前景色（适用于侧边栏图标、指示条、徽章文本）
    func readableForeground(for colorScheme: ColorScheme) -> Color {
        let c = colorScheme == .dark ? darkForegroundComponents : lightComponents
        return Color(red: c.r, green: c.g, blue: c.b)
    }

    /// 动态双态系统级强调色：随当前窗口浅色/深色外观自动切换明度，确保任何背景与控件下均清晰锐利
    var color: Color {
        let light = lightComponents
        let dark = darkComponents
        return Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let c = isDark ? dark : light
            return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1.0)
        })
    }

    var secondaryGradientColor: Color {
        let (light, dark): ((Double, Double, Double), (Double, Double, Double)) = {
            switch self {
            case .oceanBlue:    return ((0.08, 0.68, 0.92), (0.34, 0.90, 1.00))
            case .auroraPurple: return ((0.68, 0.32, 0.94), (0.86, 0.62, 1.00))
            case .emeraldMint:  return ((0.10, 0.74, 0.62), (0.42, 0.96, 0.84))
            case .amberGold:    return ((0.96, 0.62, 0.16), (1.00, 0.82, 0.44))
            case .crimsonRose:  return ((0.94, 0.34, 0.50), (1.00, 0.64, 0.74))
            }
        }()
        return Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let c = isDark ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1.0)
        })
    }

    /// 相对亮度（WCAG 2.1 线性化亮度，用于单测与对比度守卫）
    static func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
        func linearize(_ v: Double) -> Double {
            v <= 0.03928 ? (v / 12.92) : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }
}

/// 100% 原创旗舰级工作室壁纸与自定义背景方案（默认「曜石暖瓷」v1.1 门面，暗夜曜石折影 / 浅色温润瓷境双模式原生适配）
nonisolated enum AppBackdropStyle: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case studioObsidian
    case auroraGlass
    case oceanSilk
    case sunsetMist
    case pureMinimal
    case customImage

    var id: String { rawValue }

    var title: String {
        switch self {
        case .studioObsidian: return "曜石暖瓷"
        case .auroraGlass: return "极光丝绸"
        case .oceanSilk: return "深海折光"
        case .sunsetMist: return "暮色流岚"
        case .pureMinimal: return "纯净极简"
        case .customImage: return "自定义壁纸"
        }
    }

    var subtitle: String {
        switch self {
        case .studioObsidian: return "旗舰工作室"
        case .auroraGlass: return "流光幻彩"
        case .oceanSilk: return "静谧蓝青"
        case .sunsetMist: return "暖霞绸缎"
        case .pureMinimal: return "经典纯色"
        case .customImage: return "本地图片"
        }
    }

    /// 内置 5 套预设（自定义壁纸在右侧以独立上传卡展示，共 6 格 3×2 画廊排版）
    static var builtInPresets: [AppBackdropStyle] {
        [.studioObsidian, .auroraGlass, .oceanSilk, .sunsetMist, .pureMinimal]
    }

    var usesGlassSurface: Bool {
        self != .pureMinimal
    }

    /// 对应内置于 Assets.xcassets 的 2K Retina 原创静帧艺术壁纸名（暗夜/浅色各自独立构图与光学调校）
    func bundledAssetName(isDark: Bool) -> String? {
        switch self {
        case .studioObsidian:
            return isDark ? "WallpaperStudioObsidianDark" : "WallpaperStudioObsidianLight"
        case .auroraGlass:
            return isDark ? "WallpaperAuroraDark" : "WallpaperAuroraLight"
        case .oceanSilk:
            return isDark ? "WallpaperOceanDark" : "WallpaperOceanLight"
        case .sunsetMist:
            return isDark ? "WallpaperSunsetDark" : "WallpaperSunsetLight"
        case .pureMinimal, .customImage:
            return nil
        }
    }
}

/// 窗口毛玻璃融合强度：无论用户选择内置背景还是高饱和自定义壁纸，均能确保正文与代码日志清晰易读
nonisolated enum AppGlassIntensity: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case airy
    case balanced
    case frosted

    var id: String { rawValue }

    var title: String {
        switch self {
        case .airy: return "通透轻纱"
        case .balanced: return "标准磨砂"
        case .frosted: return "柔和深邃"
        }
    }

    /// 背景画布上的轻薄可读性平衡幕布（全站默认极净通透毛玻璃，让流光动画清晰穿透融合）
    var darkScrimOpacity: Double {
        switch self {
        case .airy: return 0.04
        case .balanced: return 0.08
        case .frosted: return 0.20
        }
    }

    var lightScrimOpacity: Double {
        switch self {
        case .airy: return 0.04
        case .balanced: return 0.10
        case .frosted: return 0.22
        }
    }

    /// 卡片毛玻璃叠加不透明度（极净通透，背景流光清晰可见同时正文保持高对比度）
    var cardTintOpacity: Double {
        switch self {
        case .airy: return 0.24
        case .balanced: return 0.30
        case .frosted: return 0.46
        }
    }
}

// MARK: - SwiftUI Environment Key for Glass Surface Awareness

private struct GlassBackdropEnabledKey: EnvironmentKey {
    static let defaultValue: Bool = true
}

private struct GlassIntensityKey: EnvironmentKey {
    static let defaultValue: AppGlassIntensity = .airy
}

private struct AppAccentPaletteKey: EnvironmentKey {
    static let defaultValue: AppAccentPalette = .oceanBlue
}

extension EnvironmentValues {
    var isGlassBackdropEnabled: Bool {
        get { self[GlassBackdropEnabledKey.self] }
        set { self[GlassBackdropEnabledKey.self] = newValue }
    }

    var appGlassIntensity: AppGlassIntensity {
        get { self[GlassIntensityKey.self] }
        set { self[GlassIntensityKey.self] = newValue }
    }

    var appAccentPalette: AppAccentPalette {
        get { self[AppAccentPaletteKey.self] }
        set { self[AppAccentPaletteKey.self] = newValue }
    }
}
