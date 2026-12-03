import Foundation
import AppKit
import SwiftUI
import CoreText

/// 100% 开源免费商用（SIL OFL 1.1）大厂混排字体引擎：
/// - 标题与核心数字指标：Google Fonts `Plus Jakarta Sans`（现代几何优雅感）
/// - 常规界面与正文控件：Google Fonts `Inter`（Linear / Figma / Raycast 同款高清晰光学字号字体）
/// - 实时构建日志与代码标识：Google Fonts `JetBrains Mono`（极清晰 `0/O` 与 `1/l/I` 开发者等宽字体）
/// - 中文字符回退：通过 CoreText `cascadeList` 按字重精准级联至 macOS 原生 `PingFang SC`（苹方），
///   确保中英混排基线对齐、字重一致，同时整包仅增重 ~1.2 MB。
enum AppTypography {
    enum Role: String {
        case display // Plus Jakarta Sans -> PingFang SC
        case ui      // Inter -> PingFang SC
        case mono    // JetBrains Mono -> PingFang SC

        var familyName: String {
            switch self {
            case .display: return "Plus Jakarta Sans"
            case .ui: return "Inter"
            case .mono: return "JetBrains Mono"
            }
        }
    }

    enum Weight: Int {
        case regular = 400
        case medium = 500
        case semibold = 600
        case bold = 700

        var pingFangPostScriptName: String {
            switch self {
            case .regular: return "PingFangSC-Regular"
            case .medium: return "PingFangSC-Medium"
            case .semibold, .bold: return "PingFangSC-Semibold"
            }
        }

        var nsWeight: NSFont.Weight {
            switch self {
            case .regular: return .regular
            case .medium: return .medium
            case .semibold: return .semibold
            case .bold: return .bold
            }
        }
    }

    private final class BundleToken {}

    private static var hasRegisteredFonts = false
    private static var registeredFontFileCount = 0
    private static var fontCache: [String: NSFont] = [:]

    // OpenType Variable Font 4-byte axis identifiers ('wght' & 'opsz')
    private static let wghtAxisKey = NSNumber(value: 0x77676874 as UInt32)
    private static let opszAxisKey = NSNumber(value: 0x6F70737A as UInt32)

    private static let bundledFontFiles: [String] = [
        "PlusJakartaSans-Variable",
        "Inter-Variable",
        "JetBrainsMono-Variable"
    ]

    /// 幂等注册内置 Google Variable Fonts（同时兼容主 App 与 XCTest 运行环境）
    @discardableResult
    static func registerBundledFonts() -> Int {
        if hasRegisteredFonts {
            return registeredFontFileCount
        }
        hasRegisteredFonts = true

        let candidateBundles: [Bundle] = [Bundle.main, Bundle(for: BundleToken.self)]
        var registeredURLs = Set<URL>()

        for fileName in bundledFontFiles {
            var foundURL: URL?
            for bundle in candidateBundles {
                if let url = bundle.url(forResource: fileName, withExtension: "ttf")
                    ?? bundle.url(forResource: fileName, withExtension: "ttf", subdirectory: "Fonts") {
                    foundURL = url
                    break
                }
            }
            guard let url = foundURL, registeredURLs.insert(url).inserted else { continue }

            var errorRef: Unmanaged<CFError>?
            let ok = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &errorRef)
            if ok {
                registeredFontFileCount += 1
            } else if let cfErr = errorRef?.takeRetainedValue() {
                let code = CFErrorGetCode(cfErr)
                // kCTFontManagerErrorAlreadyRegistered == 105
                if code == CTFontManagerError.alreadyRegistered.rawValue {
                    registeredFontFileCount += 1
                }
            }
        }
        return registeredFontFileCount
    }

    /// 获取带精准 Variable 字重轴与 PingFang SC 中文级联的缓存 NSFont（O(1) 零抖动）
    static func nsFont(role: Role, size: CGFloat, weight: Weight = .regular) -> NSFont {
        if !hasRegisteredFonts {
            registerBundledFonts()
        }

        let cacheKey = "\(role.rawValue)_\(Int(round(size * 10)))_\(weight.rawValue)"
        if let cached = fontCache[cacheKey] {
            return cached
        }

        var variation: [NSNumber: NSNumber] = [
            wghtAxisKey: NSNumber(value: Double(weight.rawValue))
        ]
        if role == .ui {
            // Inter 支持光学字号轴 (14...32)，按实际渲染字号自动校准字怀与笔画清晰度
            let clampedOpsz = min(32.0, max(14.0, Double(size)))
            variation[opszAxisKey] = NSNumber(value: clampedOpsz)
        }

        let pingFangCascade = NSFontDescriptor(name: weight.pingFangPostScriptName, size: size)
        let attributes: [NSFontDescriptor.AttributeName: Any] = [
            .family: role.familyName,
            .variation: variation,
            .cascadeList: [pingFangCascade]
        ]

        let descriptor = NSFontDescriptor(fontAttributes: attributes)
        let resolved: NSFont
        if let custom = NSFont(descriptor: descriptor, size: size),
           custom.familyName?.localizedCaseInsensitiveContains(role.familyName) == true {
            resolved = custom
        } else {
            // 极端降级保护：若测试/预览环境未打包字体资源，无缝回退至原生 macOS 系统字体
            if role == .mono {
                resolved = NSFont.monospacedSystemFont(ofSize: size, weight: weight.nsWeight)
            } else {
                resolved = NSFont.systemFont(ofSize: size, weight: weight.nsWeight)
            }
        }

        fontCache[cacheKey] = resolved
        return resolved
    }

    /// 供 SwiftUI 使用的语义字体构造方法
    static func font(role: Role, size: CGFloat, weight: Weight = .regular) -> Font {
        Font(nsFont(role: role, size: size, weight: weight))
    }
}
