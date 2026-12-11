import Foundation
import SwiftUI

// MARK: - v1.2.0 打包工作台双模式与发版配方增强模型

/// 打包工作台交互模式：新手 3 步场景向导 ↔ 专家全参数配方
nonisolated enum BuildWorkbenchMode: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case wizard
    case expert

    var id: String { rawValue }

    var title: String {
        switch self {
        case .wizard: return "向导模式"
        case .expert: return "专家模式"
        }
    }

    var iconName: String {
        switch self {
        case .wizard: return "wand.and.stars"
        case .expert: return "slider.horizontal.3"
        }
    }
}

/// 发版环境防错色标（杜绝测试环境配置误发到生产提审）
nonisolated enum ReleaseEnvironmentTag: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case none
    case development
    case testing
    case staging
    case production

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "未标记"
        case .development: return "开发环境"
        case .testing: return "测试环境"
        case .staging: return "预发环境"
        case .production: return "生产环境"
        }
    }

    var shortBadge: String {
        switch self {
        case .none: return ""
        case .development: return "DEV"
        case .testing: return "TEST"
        case .staging: return "UAT"
        case .production: return "PROD"
        }
    }

    var swiftUIColor: Color {
        switch self {
        case .none: return .secondary
        case .development: return .blue
        case .testing: return .green
        case .staging: return .orange
        case .production: return .red
        }
    }
}

/// Build 号自增策略（根治旧版改写工程文件触发自身 Git 脏工作区警告的矛盾）
nonisolated enum BuildIncrementStrategy: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case none
    case injectOnly
    case writeToSource

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "不自增"
        case .injectOnly: return "仅本次编译注入（不修改源码）"
        case .writeToSource: return "写回工程源码文件"
        }
    }

    var shortTitle: String {
        switch self {
        case .none: return "不自增"
        case .injectOnly: return "编译注入（推荐）"
        case .writeToSource: return "写回源码"
        }
    }
}

/// 非提审内测包动态图标角标水印配置（物理零源码触碰，TestFlight 硬锁禁用）
nonisolated struct BuildIconBadgeConfig: Codable, Sendable, Hashable {
    var enabled: Bool = false
    /// 自定义角标文本（留空则自动根据环境/打包类型与 Build 号生成，如 "TEST · 904"）
    var customText: String = ""
    /// 丝带色系标识：auto / blue / green / orange / red / purple
    var ribbonTint: String = "auto"

    enum CodingKeys: String, CodingKey {
        case enabled, customText, ribbonTint
    }

    init(enabled: Bool = false, customText: String = "", ribbonTint: String = "auto") {
        self.enabled = enabled
        self.customText = customText
        self.ribbonTint = ribbonTint
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        customText = try c.decodeIfPresent(String.self, forKey: .customText) ?? ""
        ribbonTint = try c.decodeIfPresent(String.self, forKey: .ribbonTint) ?? "auto"
    }

    func resolvedLabel(packagingType: PackagingType, envTag: ReleaseEnvironmentTag, buildNumber: String) -> String {
        let trimmed = customText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let prefix = envTag.shortBadge.isEmpty ? packagingType.shortTitle.uppercased() : envTag.shortBadge
        let cleanBuild = buildNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleanBuild.isEmpty ? prefix : "\(prefix) \(cleanBuild)"
    }
}

/// 工程级 Deep Link / Universal Link 快捷测试模板
nonisolated struct ProjectDeepLinkTemplate: Identifiable, Codable, Sendable, Hashable {
    var id: UUID = UUID()
    var title: String
    /// 支持动态占位符，例如 "myapp://order/{orderId}"
    var urlTemplate: String

    enum CodingKeys: String, CodingKey {
        case id, title, urlTemplate
    }

    init(id: UUID = UUID(), title: String, urlTemplate: String) {
        self.id = id
        self.title = title
        self.urlTemplate = urlTemplate
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        urlTemplate = try c.decodeIfPresent(String.self, forKey: .urlTemplate) ?? ""
    }

    /// 提取 URL 模板中所有 `{placeholder}` 占位符名称（保序去重）
    var placeholderKeys: [String] {
        guard let regex = try? NSRegularExpression(pattern: "\\{([A-Za-z0-9_]+)\\}") else { return [] }
        let ns = urlTemplate as NSString
        let matches = regex.matches(in: urlTemplate, range: NSRange(location: 0, length: ns.length))
        var seen: Set<String> = []
        var keys: [String] = []
        for m in matches where m.numberOfRanges >= 2 {
            let key = ns.substring(with: m.range(at: 1))
            if seen.insert(key).inserted {
                keys.append(key)
            }
        }
        return keys
    }

    func materialize(with values: [String: String]) -> String {
        var result = urlTemplate
        for (k, v) in values {
            result = result.replacingOccurrences(of: "{\(k)}", with: v)
        }
        return result
    }
}

// MARK: - 私有云 S3 兼容 HTTPS OTA 分发模型

nonisolated enum S3ProviderPreset: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case aliyunOSS
    case tencentCOS
    case cloudflareR2
    case awsS3
    case customMinIO

    var id: String { rawValue }

    var title: String {
        switch self {
        case .aliyunOSS: return "阿里云 OSS"
        case .tencentCOS: return "腾讯云 COS"
        case .cloudflareR2: return "Cloudflare R2"
        case .awsS3: return "AWS S3"
        case .customMinIO: return "自建 MinIO / S3 兼容"
        }
    }

    var endpointPlaceholder: String {
        switch self {
        case .aliyunOSS: return "https://oss-cn-hangzhou.aliyuncs.com"
        case .tencentCOS: return "https://cos.ap-guangzhou.myqcloud.com"
        case .cloudflareR2: return "https://<account-id>.r2.cloudflarestorage.com"
        case .awsS3: return "https://s3.us-east-1.amazonaws.com"
        case .customMinIO: return "https://s3.internal.example.com"
        }
    }

    var defaultRegion: String {
        switch self {
        case .aliyunOSS: return "oss-cn-hangzhou"
        case .tencentCOS: return "ap-guangzhou"
        case .cloudflareR2: return "auto"
        case .awsS3: return "us-east-1"
        case .customMinIO: return "us-east-1"
        }
    }
}

// MARK: - App Store Connect 云端构建追踪与编译耗时模型

nonisolated enum ASCBuildProcessingState: String, Codable, Sendable, Hashable {
    case unknown
    case uploaded
    case processing
    case valid
    case failed
    case invalid

    var title: String {
        switch self {
        case .unknown: return "未追踪"
        case .uploaded: return "已上传等待处理"
        case .processing: return "Apple 处理中"
        case .valid: return "TestFlight 已就绪"
        case .failed: return "处理失败"
        case .invalid: return "审核校验未通过"
        }
    }

    var isTerminal: Bool {
        self == .valid || self == .failed || self == .invalid
    }
}

nonisolated struct BuildTimingTaskEntry: Identifiable, Codable, Sendable, Hashable {
    var id: String { taskName }
    var taskName: String
    var invocationCount: Int = 1
    var durationSeconds: Double

    var formattedDuration: String {
        if durationSeconds < 1.0 {
            return String(format: "%.2fs", durationSeconds)
        }
        return String(format: "%.1fs", durationSeconds)
    }
}

// MARK: - 多版本 Xcode 探测模型

nonisolated struct InstalledXcodeInfo: Identifiable, Codable, Sendable, Hashable {
    var id: String { developerDir }
    var appPath: String
    var developerDir: String
    var displayName: String
    var version: String
    var buildVersion: String
    var isActiveDefault: Bool = false

    var pickerLabel: String {
        let ver = version.isEmpty ? displayName : "Xcode \(version)"
        return isActiveDefault ? "\(ver)（系统默认）" : "\(ver) (\(displayName))"
    }
}

// MARK: - 仓库级脱敏团队规范 (.ipabuilder.json，严禁含任何密钥)

nonisolated struct RepoTeamLaneSpec: Identifiable, Codable, Sendable, Hashable {
    var id: String { name }
    var name: String
    var packagingType: PackagingType = .adHoc
    var scheme: String = ""
    var configuration: String = "Release"
    var environmentTag: ReleaseEnvironmentTag = .testing
    var buildIncrementStrategy: BuildIncrementStrategy = .injectOnly
    var extraXcodebuildArgs: String = ""
    var flutterFlavor: String = ""
    var flutterDartDefineFile: String = ""
    var flutterObfuscate: Bool = false
    var iconBadge: BuildIconBadgeConfig = BuildIconBadgeConfig()
    var runUnitTestsBeforeBuild: Bool = false
}

nonisolated struct RepoTeamTemplate: Codable, Sendable, Hashable {
    var schemaVersion: Int = 1
    var projectHint: String = ""
    var recommendedXcodeVersion: String = ""
    var lanes: [RepoTeamLaneSpec] = []
    var deepLinks: [ProjectDeepLinkTemplate] = []

    enum CodingKeys: String, CodingKey {
        case schemaVersion, projectHint, recommendedXcodeVersion, lanes, deepLinks
    }

    init(
        schemaVersion: Int = 1,
        projectHint: String = "",
        recommendedXcodeVersion: String = "",
        lanes: [RepoTeamLaneSpec] = [],
        deepLinks: [ProjectDeepLinkTemplate] = []
    ) {
        self.schemaVersion = schemaVersion
        self.projectHint = projectHint
        self.recommendedXcodeVersion = recommendedXcodeVersion
        self.lanes = lanes
        self.deepLinks = deepLinks
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        projectHint = try c.decodeIfPresent(String.self, forKey: .projectHint) ?? ""
        recommendedXcodeVersion = try c.decodeIfPresent(String.self, forKey: .recommendedXcodeVersion) ?? ""
        lanes = try c.decodeIfPresent([RepoTeamLaneSpec].self, forKey: .lanes) ?? []
        deepLinks = try c.decodeIfPresent([ProjectDeepLinkTemplate].self, forKey: .deepLinks) ?? []
    }
}

// MARK: - 多受众 Release Notes 格式化受众类型

nonisolated enum ReleaseNotesAudience: String, CaseIterable, Identifiable, Sendable {
    case engineering
    case teamQA
    case appStoreReview

    var id: String { rawValue }

    var title: String {
        switch self {
        case .engineering: return "研发技术版"
        case .teamQA: return "测试 / 业务群版"
        case .appStoreReview: return "App Store 提审版"
        }
    }
}
