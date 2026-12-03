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

    var color: Color {
        switch self {
        case .oceanBlue:
            return Color(red: 0.16, green: 0.46, blue: 0.96)
        case .auroraPurple:
            return Color(red: 0.49, green: 0.30, blue: 0.94)
        case .emeraldMint:
            return Color(red: 0.06, green: 0.65, blue: 0.48)
        case .amberGold:
            return Color(red: 0.92, green: 0.42, blue: 0.10)
        case .crimsonRose:
            return Color(red: 0.88, green: 0.18, blue: 0.36)
        }
    }

    var secondaryGradientColor: Color {
        switch self {
        case .oceanBlue:
            return Color(red: 0.10, green: 0.72, blue: 0.94)
        case .auroraPurple:
            return Color(red: 0.72, green: 0.34, blue: 0.96)
        case .emeraldMint:
            return Color(red: 0.12, green: 0.80, blue: 0.68)
        case .amberGold:
            return Color(red: 0.98, green: 0.66, blue: 0.18)
        case .crimsonRose:
            return Color(red: 0.96, green: 0.38, blue: 0.52)
        }
    }
}

/// 100% 原创窗口氛围背景与自定义壁纸方案（默认「极光流云」门面背景，支持一键切换或导入用户本地图片）
nonisolated enum AppBackdropStyle: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case auroraGlass
    case oceanSilk
    case sunsetMist
    case pureMinimal
    case customImage

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auroraGlass: return "极光流云"
        case .oceanSilk: return "深海丝绸"
        case .sunsetMist: return "暮光云霞"
        case .pureMinimal: return "纯净极简"
        case .customImage: return "自定义壁纸"
        }
    }

    var subtitle: String {
        switch self {
        case .auroraGlass: return "默认门面"
        case .oceanSilk: return "静谧蓝青"
        case .sunsetMist: return "暖霞流光"
        case .pureMinimal: return "经典纯色"
        case .customImage: return "本地图片"
        }
    }

    /// 内置 4 套预设（自定义壁纸在右侧以独立上传卡展示）
    static var builtInPresets: [AppBackdropStyle] {
        [.auroraGlass, .oceanSilk, .sunsetMist, .pureMinimal]
    }

    var usesGlassSurface: Bool {
        self != .pureMinimal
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

extension EnvironmentValues {
    var isGlassBackdropEnabled: Bool {
        get { self[GlassBackdropEnabledKey.self] }
        set { self[GlassBackdropEnabledKey.self] = newValue }
    }

    var appGlassIntensity: AppGlassIntensity {
        get { self[GlassIntensityKey.self] }
        set { self[GlassIntensityKey.self] = newValue }
    }
}
