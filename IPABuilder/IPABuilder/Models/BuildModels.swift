import Foundation

/// 规范、简短、无冗余的 IPA 命名规则
nonisolated enum IPANamingRule: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case appVersionChannel
    case branchChannel
    case appVersionBuild

    var id: String { rawValue }

    var title: String {
        switch self {
        case .appVersionChannel: return "应用名_版本_类型 (推荐)"
        case .branchChannel: return "分支名_类型"
        case .appVersionBuild: return "应用名_版本_Build"
        }
    }

    var example: String {
        switch self {
        case .appVersionChannel: return "App_1.0.0_dev.ipa"
        case .branchChannel: return "main_dev.ipa"
        case .appVersionBuild: return "App_1.0.0_b12.ipa"
        }
    }

    /// 生成规范简短的 IPA 文件名（自动清理特殊字符并限制单段长度，杜绝过长与冗余）
    func resolveFileName(
        appName: String,
        version: String,
        build: String,
        branch: String,
        packType: PackagingType
    ) -> String {
        let cleanToken: (String, Int) -> String = { raw, maxLen in
            let asciiSafe = raw
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "", options: .regularExpression)
                .replacingOccurrences(of: "-{2,}", with: "-", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: "._-"))
            let truncated = asciiSafe.count > maxLen ? String(asciiSafe.prefix(maxLen)) : asciiSafe
            return truncated
        }

        let safeApp = {
            let token = cleanToken(appName, 20)
            return token.isEmpty ? "iOSApp" : token
        }()
        let safeVer = {
            let token = cleanToken(version, 14)
            return token.isEmpty ? "1.0" : token
        }()
        let safeBuild = {
            let token = cleanToken(build, 8)
            return token.isEmpty ? "1" : token
        }()
        let safeBranch = {
            let b = (branch.isEmpty || branch == "HEAD") ? safeApp : branch
            let token = cleanToken(b, 22)
            return token.isEmpty ? safeApp : token
        }()
        let channel = packType.fileSlug

        let stem: String
        switch self {
        case .appVersionChannel:
            stem = "\(safeApp)_\(safeVer)_\(channel)"
        case .branchChannel:
            stem = "\(safeBranch)_\(channel)"
        case .appVersionBuild:
            stem = "\(safeApp)_\(safeVer)_b\(safeBuild)"
        }
        return "\(stem).ipa"
    }
}

nonisolated enum BuildStage: Int, CaseIterable, Identifiable, Codable, Sendable {
    case prepare = 0
    case archive = 1
    case exportIPA = 2
    case distribute = 3
    case notify = 4

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .prepare: return "环境检查"
        case .archive: return "编译归档"
        case .exportIPA: return "封装 IPA"
        case .distribute: return "云端分发"
        case .notify: return "消息通知"
        }
    }

    var iconName: String {
        switch self {
        case .prepare: return "checkmark.shield"
        case .archive: return "hammer"
        case .exportIPA: return "shippingbox"
        case .distribute: return "icloud.and.arrow.up"
        case .notify: return "bell.and.waves.left.and.right"
        }
    }
}

nonisolated enum BuildLogLevel: String, Codable, Sendable {
    case info
    case command
    case success
    case warning
    case error
}

nonisolated struct BuildLogLine: Identifiable, Codable, Sendable, Hashable {
    var id: UUID = UUID()
    var timestamp: Date = Date()
    var level: BuildLogLevel
    var text: String
}

nonisolated enum BuildStatus: String, Codable, Sendable, Hashable {
    case idle
    case running
    case succeeded
    case failed
    case cancelled

    var title: String {
        switch self {
        case .idle: return "就绪"
        case .running: return "打包中"
        case .succeeded: return "打包成功"
        case .failed: return "打包失败"
        case .cancelled: return "已取消"
        }
    }
}

// MARK: - v1.0.7 分阶段耗时与结构化编译诊断模型

nonisolated struct BuildStageTiming: Identifiable, Codable, Sendable, Hashable {
    var id: Int { stage.rawValue }
    var stage: BuildStage
    var durationSeconds: Double
    var succeeded: Bool

    var formattedDuration: String {
        let secs = max(0, durationSeconds)
        if secs < 1.0 {
            return "<1s"
        }
        let total = Int(secs.rounded())
        let mins = total / 60
        let rem = total % 60
        return mins > 0 ? "\(mins)m\(rem)s" : "\(total)s"
    }
}

nonisolated enum BuildDiagnosticCategory: String, Codable, Sendable, Hashable {
    case signing
    case sandbox
    case compiler
    case linker
    case dependency
    case distribution
    case environment
    case general

    var title: String {
        switch self {
        case .signing: return "证书与签名"
        case .sandbox: return "脚本沙盒"
        case .compiler: return "源码编译"
        case .linker: return "链接与架构"
        case .dependency: return "依赖环境"
        case .distribution: return "上传分发"
        case .environment: return "系统环境"
        case .general: return "构建异常"
        }
    }

    var iconName: String {
        switch self {
        case .signing: return "checkmark.seal.fill"
        case .sandbox: return "lock.shield.fill"
        case .compiler: return "chevron.left.forwardslash.chevron.right"
        case .linker: return "link"
        case .dependency: return "shippingbox.fill"
        case .distribution: return "icloud.slash.fill"
        case .environment: return "wrench.and.screwdriver.fill"
        case .general: return "exclamationmark.triangle.fill"
        }
    }
}

nonisolated struct BuildDiagnosticItem: Identifiable, Codable, Sendable, Hashable {
    var id: UUID = UUID()
    var category: BuildDiagnosticCategory
    var title: String
    var suggestion: String
    var rawDetail: String = ""
    var sourceFilePath: String? = nil
    var sourceLine: Int? = nil
    var quickAction: ReadinessQuickAction? = nil
    var suggestCleanRetry: Bool = false
    var suggestIncrementBuildRetry: Bool = false
    var suggestOpenSigningAssets: Bool = false
    /// 自愈式修复：临时注入 ENABLE_USER_SCRIPT_SANDBOXING=NO 重试（零源码修改）
    var suggestDisableUserScriptSandboxingRetry: Bool = false
    /// 自愈式修复：启用隔离 SwiftPM 包缓存并重试
    var suggestIsolatedSPMRetry: Bool = false
    /// 自愈式修复：打开 macOS 钥匙串访问解锁登录钥匙串
    var suggestUnlockKeychain: Bool = false
    /// R3.3 就地自愈：清理本工程专属隔离缓存并重试（绝不触碰 Xcode 共享 DerivedData）
    var suggestCleanIsolatedCacheRetry: Bool = false
    /// R3.3 就地自愈：一键复制 `xcode-select` 修复命令
    var suggestCopyXcodeSelectFix: Bool = false

    enum CodingKeys: String, CodingKey {
        case id, category, title, suggestion, rawDetail, sourceFilePath, sourceLine
        case quickAction, suggestCleanRetry, suggestIncrementBuildRetry, suggestOpenSigningAssets
        case suggestDisableUserScriptSandboxingRetry, suggestIsolatedSPMRetry, suggestUnlockKeychain
        case suggestCleanIsolatedCacheRetry, suggestCopyXcodeSelectFix
    }

    init(
        id: UUID = UUID(),
        category: BuildDiagnosticCategory,
        title: String,
        suggestion: String,
        rawDetail: String = "",
        sourceFilePath: String? = nil,
        sourceLine: Int? = nil,
        quickAction: ReadinessQuickAction? = nil,
        suggestCleanRetry: Bool = false,
        suggestIncrementBuildRetry: Bool = false,
        suggestOpenSigningAssets: Bool = false,
        suggestDisableUserScriptSandboxingRetry: Bool = false,
        suggestIsolatedSPMRetry: Bool = false,
        suggestUnlockKeychain: Bool = false,
        suggestCleanIsolatedCacheRetry: Bool = false,
        suggestCopyXcodeSelectFix: Bool = false
    ) {
        self.id = id
        self.category = category
        self.title = title
        self.suggestion = suggestion
        self.rawDetail = rawDetail
        self.sourceFilePath = sourceFilePath
        self.sourceLine = sourceLine
        self.quickAction = quickAction
        self.suggestCleanRetry = suggestCleanRetry
        self.suggestIncrementBuildRetry = suggestIncrementBuildRetry
        self.suggestOpenSigningAssets = suggestOpenSigningAssets
        self.suggestDisableUserScriptSandboxingRetry = suggestDisableUserScriptSandboxingRetry
        self.suggestIsolatedSPMRetry = suggestIsolatedSPMRetry
        self.suggestUnlockKeychain = suggestUnlockKeychain
        self.suggestCleanIsolatedCacheRetry = suggestCleanIsolatedCacheRetry
        self.suggestCopyXcodeSelectFix = suggestCopyXcodeSelectFix
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        category = try c.decodeIfPresent(BuildDiagnosticCategory.self, forKey: .category) ?? .general
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        suggestion = try c.decodeIfPresent(String.self, forKey: .suggestion) ?? ""
        rawDetail = try c.decodeIfPresent(String.self, forKey: .rawDetail) ?? ""
        sourceFilePath = try c.decodeIfPresent(String.self, forKey: .sourceFilePath)
        sourceLine = try c.decodeIfPresent(Int.self, forKey: .sourceLine)
        quickAction = try c.decodeIfPresent(ReadinessQuickAction.self, forKey: .quickAction)
        suggestCleanRetry = try c.decodeIfPresent(Bool.self, forKey: .suggestCleanRetry) ?? false
        suggestIncrementBuildRetry = try c.decodeIfPresent(Bool.self, forKey: .suggestIncrementBuildRetry) ?? false
        suggestOpenSigningAssets = try c.decodeIfPresent(Bool.self, forKey: .suggestOpenSigningAssets) ?? false
        suggestDisableUserScriptSandboxingRetry = try c.decodeIfPresent(Bool.self, forKey: .suggestDisableUserScriptSandboxingRetry) ?? false
        suggestIsolatedSPMRetry = try c.decodeIfPresent(Bool.self, forKey: .suggestIsolatedSPMRetry) ?? false
        suggestUnlockKeychain = try c.decodeIfPresent(Bool.self, forKey: .suggestUnlockKeychain) ?? false
        suggestCleanIsolatedCacheRetry = try c.decodeIfPresent(Bool.self, forKey: .suggestCleanIsolatedCacheRetry) ?? false
        suggestCopyXcodeSelectFix = try c.decodeIfPresent(Bool.self, forKey: .suggestCopyXcodeSelectFix) ?? false
    }

    var sourceLocationLabel: String? {
        guard let path = sourceFilePath, !path.isEmpty else { return nil }
        let file = URL(fileURLWithPath: path).lastPathComponent
        if let line = sourceLine, line > 0 {
            return "\(file):\(line)"
        }
        return file
    }
}

nonisolated struct BuildRequest: Sendable {
    var approvedInputs: String? = nil
    var approvedToolchain: DeliveryToolchain? = nil
    var signingFingerprint: String?
    var requiredCapabilities: EntitlementSummary?
    var extensionRequiredCapabilities: [String: EntitlementSummary] = [:]
    var parentRecordID: UUID? = nil
    var parentEvidence: ArchiveEvidence? = nil
    var projectID: UUID
    var projectRootPath: String
    var iosProjectDirectory: String
    var techStack: ProjectTechStack
    var workspacePath: String?
    var xcodeprojPath: String?
    var appDisplayName: String
    var projectName: String
    var bundleIdentifier: String
    var scheme: String
    var configuration: String
    var packagingType: PackagingType

    // 签名配置（支持自动 & 手动证书/描述文件）
    var signingMode: SigningMode
    var projectDefaultSignStyle: String = ""
    var developmentTeam: String
    var manualSigningIdentityName: String
    var manualProfile: ProvisioningProfileInfo?
    var extensionManualProfiles: [String: ProvisioningProfileInfo] = [:]
    var hasExtensionTargets: Bool = false
    var expectedExtensionIDs: Set<String> = []
    var infoPlistPath: String = ""

    var fastPackForDev: Bool
    var cleanBeforeBuild: Bool
    var autoIncrementBuild: Bool
    var allowProvisioningUpdates: Bool
    var includeSymbols: Bool
    var extraXcodebuildArgs: String
    var preBuildScript: String = ""
    var postBuildScript: String = ""

    /// 统一写入软件专属沙盒存储目录
    var managedVaultDirectory: String
    var namingRule: IPANamingRule
    var marketingVersion: String
    var buildNumber: String
    var gitBranch: String
    var changelog: String
    var distributions: [DistributionProfile]
    var bots: [BotConfig]
    var emails: [EmailNotificationConfig] = []
    var dsymUploadConfigs: [DSYMUploadConfig] = []
    var discoveredGoogleServicePlistPath: String? = nil
    var discoveredFirebaseUploadSymbolsPath: String? = nil
    var forceDwarfWithDSYM: Bool = false

    // v1.2.0 增强构建参数（多版本 Xcode、零脏 Git Build 注入、图标角标、混编与单测门禁）
    var customDeveloperDir: String = ""
    var buildIncrementStrategy: BuildIncrementStrategy = .none
    var environmentTag: ReleaseEnvironmentTag = .none
    var iconBadge: BuildIconBadgeConfig = BuildIconBadgeConfig()
    var flutterFlavor: String = ""
    var flutterDartDefineFile: String = ""
    var flutterObfuscate: Bool = false
    var runUnitTestsBeforeBuild: Bool = false
    var useIsolatedSPMCache: Bool = false
    var derivedDataPolicy: BuildDerivedDataPolicy = .persistentIsolated
    var cacheRootOverride: URL? = nil

    // 极速再导出与自愈式构建参数
    var retainLatestXCArchive: Bool = false
    var existingArchivePath: String? = nil
    var reusesWrittenBuild: Bool = false
    var injectDisableUserScriptSandboxing: Bool = false
}

nonisolated struct BuildRecord: Identifiable, Codable, Sendable, Hashable {
    var id: UUID = UUID()
    var projectID: UUID
    var projectName: String
    var bundleIdentifier: String
    var scheme: String
    var configuration: String
    var packagingType: PackagingType
    var version: String
    var buildNumber: String
    var gitBranch: String
    var changelog: String
    var startedAt: Date
    var finishedAt: Date
    var status: BuildStatus
    var ipaPath: String?
    var ipaSizeBytes: Int64?
    var dsymZipPath: String? = nil
    var dsymSizeBytes: Int64? = nil
    var errorSummary: String?
    var distributionOutcomes: [DistributionOutcome] = []
    var botOutcomes: [BotNotificationOutcome] = []
    var emailOutcomes: [EmailNotificationOutcome] = []
    var logSnippet: String = ""
    var stageTimings: [BuildStageTiming] = []
    var diagnostics: [BuildDiagnosticItem] = []
    var dsymUUIDs: [String] = []
    var dsymUploadOutcomes: [DSYMUploadOutcome] = []
    // v1.2.0 新增追踪与归档元数据（全部向下兼容 decodeIfPresent）
    var ascProcessingState: ASCBuildProcessingState = .unknown
    var ascBuildID: String? = nil
    var buildTimingTopTasks: [BuildTimingTaskEntry] = []
    var sizeDeltaFromPreviousBytes: Int64? = nil
    var dartSymbolsPath: String? = nil
    var jsSourceMapPath: String? = nil
    var environmentTag: ReleaseEnvironmentTag = .none
    var iconBadged: Bool = false
    /// 可选保留的 .xcarchive 路径，支持 15 秒免编译换渠道极速再导出
    var retainedArchivePath: String? = nil
    /// 完整日志是否已按需外置归档至同根 BuildLogs/<id>.log（旧版 state.json 缺省解码为 false）
    var hasExternalLogFile: Bool = false
    /// R3.3 编译耗时同比元数据（严格向后兼容，旧记录解码为 nil 并标「暂无可比基线」，绝不按 0 估算或从 retainedArchivePath 推断）
    var usedCleanBuild: Bool? = nil
    var developerDirUsed: String? = nil
    var isArchiveReexport: Bool? = nil
    var didWriteBuild: Bool? = nil
    var deliveryReport: BuildDeliveryReport? = nil
    var evidence: ArchiveEvidence? = nil
    var embeddedIdentifiers: Set<String>? = nil

    enum CodingKeys: String, CodingKey {
        case id, projectID, projectName, bundleIdentifier, scheme, configuration
        case packagingType, version, buildNumber, gitBranch, changelog
        case startedAt, finishedAt, status, ipaPath, ipaSizeBytes
        case dsymZipPath, dsymSizeBytes, errorSummary
        case distributionOutcomes, botOutcomes, emailOutcomes, logSnippet
        case stageTimings, diagnostics, dsymUUIDs, dsymUploadOutcomes
        case ascProcessingState, ascBuildID, buildTimingTopTasks, sizeDeltaFromPreviousBytes
        case dartSymbolsPath, jsSourceMapPath, environmentTag, iconBadged, retainedArchivePath
        case hasExternalLogFile, usedCleanBuild, developerDirUsed, isArchiveReexport, didWriteBuild, deliveryReport, embeddedIdentifiers, evidence
    }

    init(
        id: UUID = UUID(),
        projectID: UUID,
        projectName: String,
        bundleIdentifier: String,
        scheme: String,
        configuration: String,
        packagingType: PackagingType,
        version: String,
        buildNumber: String,
        gitBranch: String,
        changelog: String,
        startedAt: Date,
        finishedAt: Date,
        status: BuildStatus,
        ipaPath: String? = nil,
        ipaSizeBytes: Int64? = nil,
        dsymZipPath: String? = nil,
        dsymSizeBytes: Int64? = nil,
        errorSummary: String? = nil,
        distributionOutcomes: [DistributionOutcome] = [],
        botOutcomes: [BotNotificationOutcome] = [],
        emailOutcomes: [EmailNotificationOutcome] = [],
        logSnippet: String = "",
        stageTimings: [BuildStageTiming] = [],
        diagnostics: [BuildDiagnosticItem] = [],
        dsymUUIDs: [String] = [],
        dsymUploadOutcomes: [DSYMUploadOutcome] = [],
        ascProcessingState: ASCBuildProcessingState = .unknown,
        ascBuildID: String? = nil,
        buildTimingTopTasks: [BuildTimingTaskEntry] = [],
        sizeDeltaFromPreviousBytes: Int64? = nil,
        dartSymbolsPath: String? = nil,
        jsSourceMapPath: String? = nil,
        environmentTag: ReleaseEnvironmentTag = .none,
        iconBadged: Bool = false,
        retainedArchivePath: String? = nil,
        hasExternalLogFile: Bool = false,
        usedCleanBuild: Bool? = nil,
        developerDirUsed: String? = nil,
        isArchiveReexport: Bool? = nil
    ) {
        self.id = id
        self.projectID = projectID
        self.projectName = projectName
        self.bundleIdentifier = bundleIdentifier
        self.scheme = scheme
        self.configuration = configuration
        self.packagingType = packagingType
        self.version = version
        self.buildNumber = buildNumber
        self.gitBranch = gitBranch
        self.changelog = changelog
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.status = status
        self.ipaPath = ipaPath
        self.ipaSizeBytes = ipaSizeBytes
        self.dsymZipPath = dsymZipPath
        self.dsymSizeBytes = dsymSizeBytes
        self.errorSummary = errorSummary
        self.distributionOutcomes = distributionOutcomes
        self.botOutcomes = botOutcomes
        self.emailOutcomes = emailOutcomes
        self.logSnippet = logSnippet
        self.stageTimings = stageTimings
        self.diagnostics = diagnostics
        self.dsymUUIDs = dsymUUIDs
        self.dsymUploadOutcomes = dsymUploadOutcomes
        self.ascProcessingState = ascProcessingState
        self.ascBuildID = ascBuildID
        self.buildTimingTopTasks = buildTimingTopTasks
        self.sizeDeltaFromPreviousBytes = sizeDeltaFromPreviousBytes
        self.dartSymbolsPath = dartSymbolsPath
        self.jsSourceMapPath = jsSourceMapPath
        self.environmentTag = environmentTag
        self.iconBadged = iconBadged
        self.retainedArchivePath = retainedArchivePath
        self.hasExternalLogFile = hasExternalLogFile
        self.usedCleanBuild = usedCleanBuild
        self.developerDirUsed = developerDirUsed
        self.isArchiveReexport = isArchiveReexport
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        projectID = try c.decode(UUID.self, forKey: .projectID)
        projectName = try c.decode(String.self, forKey: .projectName)
        bundleIdentifier = try c.decodeIfPresent(String.self, forKey: .bundleIdentifier) ?? ""
        scheme = try c.decodeIfPresent(String.self, forKey: .scheme) ?? ""
        configuration = try c.decodeIfPresent(String.self, forKey: .configuration) ?? ""
        packagingType = try c.decodeIfPresent(PackagingType.self, forKey: .packagingType) ?? .development
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? ""
        buildNumber = try c.decodeIfPresent(String.self, forKey: .buildNumber) ?? ""
        gitBranch = try c.decodeIfPresent(String.self, forKey: .gitBranch) ?? ""
        changelog = try c.decodeIfPresent(String.self, forKey: .changelog) ?? ""
        startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt) ?? Date()
        finishedAt = try c.decodeIfPresent(Date.self, forKey: .finishedAt) ?? startedAt
        status = try c.decodeIfPresent(BuildStatus.self, forKey: .status) ?? .succeeded
        ipaPath = try c.decodeIfPresent(String.self, forKey: .ipaPath)
        ipaSizeBytes = try c.decodeIfPresent(Int64.self, forKey: .ipaSizeBytes)
        dsymZipPath = try c.decodeIfPresent(String.self, forKey: .dsymZipPath)
        dsymSizeBytes = try c.decodeIfPresent(Int64.self, forKey: .dsymSizeBytes)
        errorSummary = try c.decodeIfPresent(String.self, forKey: .errorSummary)
        distributionOutcomes = try c.decodeIfPresent([DistributionOutcome].self, forKey: .distributionOutcomes) ?? []
        botOutcomes = try c.decodeIfPresent([BotNotificationOutcome].self, forKey: .botOutcomes) ?? []
        emailOutcomes = try c.decodeIfPresent([EmailNotificationOutcome].self, forKey: .emailOutcomes) ?? []
        logSnippet = try c.decodeIfPresent(String.self, forKey: .logSnippet) ?? ""
        stageTimings = try c.decodeIfPresent([BuildStageTiming].self, forKey: .stageTimings) ?? []
        diagnostics = try c.decodeIfPresent([BuildDiagnosticItem].self, forKey: .diagnostics) ?? []
        dsymUUIDs = try c.decodeIfPresent([String].self, forKey: .dsymUUIDs) ?? []
        dsymUploadOutcomes = try c.decodeIfPresent([DSYMUploadOutcome].self, forKey: .dsymUploadOutcomes) ?? []
        ascProcessingState = try c.decodeIfPresent(ASCBuildProcessingState.self, forKey: .ascProcessingState) ?? .unknown
        ascBuildID = try c.decodeIfPresent(String.self, forKey: .ascBuildID)
        buildTimingTopTasks = try c.decodeIfPresent([BuildTimingTaskEntry].self, forKey: .buildTimingTopTasks) ?? []
        sizeDeltaFromPreviousBytes = try c.decodeIfPresent(Int64.self, forKey: .sizeDeltaFromPreviousBytes)
        dartSymbolsPath = try c.decodeIfPresent(String.self, forKey: .dartSymbolsPath)
        jsSourceMapPath = try c.decodeIfPresent(String.self, forKey: .jsSourceMapPath)
        environmentTag = try c.decodeIfPresent(ReleaseEnvironmentTag.self, forKey: .environmentTag) ?? .none
        iconBadged = try c.decodeIfPresent(Bool.self, forKey: .iconBadged) ?? false
        retainedArchivePath = try c.decodeIfPresent(String.self, forKey: .retainedArchivePath)
        hasExternalLogFile = try c.decodeIfPresent(Bool.self, forKey: .hasExternalLogFile) ?? false
        usedCleanBuild = try c.decodeIfPresent(Bool.self, forKey: .usedCleanBuild)
        developerDirUsed = try c.decodeIfPresent(String.self, forKey: .developerDirUsed)
        deliveryReport = try c.decodeIfPresent(BuildDeliveryReport.self, forKey: .deliveryReport)
        evidence = try c.decodeIfPresent(ArchiveEvidence.self, forKey: .evidence)
        embeddedIdentifiers = try c.decodeIfPresent(Set<String>.self, forKey: .embeddedIdentifiers)
        didWriteBuild = try c.decodeIfPresent(Bool.self, forKey: .didWriteBuild)
        isArchiveReexport = try c.decodeIfPresent(Bool.self, forKey: .isArchiveReexport)
    }

    var formattedDSYMSize: String {
        guard let bytes = dsymSizeBytes, bytes > 0 else { return "" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    var durationSeconds: TimeInterval {
        max(0, finishedAt.timeIntervalSince(startedAt))
    }

    var formattedDuration: String {
        let total = Int(durationSeconds)
        let mins = total / 60
        let secs = total % 60
        return mins > 0 ? "\(mins)分\(secs)秒" : "\(secs)秒"
    }

    var formattedFileSize: String {
        guard let bytes = ipaSizeBytes, bytes > 0 else { return "--" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    var ipaFileName: String {
        guard let ipaPath else { return "--" }
        return URL(fileURLWithPath: ipaPath).lastPathComponent
    }

    var canNotifyDelivery: Bool {
        distributionOutcomes.contains(where: \.supportsNotification)
    }

    var primaryDownloadURL: String? {
        distributionOutcomes.lazy.compactMap(\.installationLink).first
    }
}

// MARK: - v1.0.6 多任务批量打包队列模型

nonisolated enum BuildQueueItemStatus: String, Codable, Sendable, Hashable {
    case queued
    case running
    case succeeded
    case failed
    case cancelled

    var title: String {
        switch self {
        case .queued: return "排队中"
        case .running: return "构建中"
        case .succeeded: return "已完成"
        case .failed: return "失败"
        case .cancelled: return "已取消"
        }
    }
}

nonisolated struct BuildQueueItem: Identifiable, Sendable, Hashable, Codable {
    var inputDigest: String? = nil
    var toolchain: DeliveryToolchain? = nil
    var id: UUID = UUID()
    var projectID: UUID
    var projectName: String
    var packagingType: PackagingType
    var scheme: String
    var configuration: String
    var presetID: UUID? = nil
    var presetName: String? = nil
    var queuedPreset: BuildPreset? = nil
    var sourceBranch: String = ""
    var status: BuildQueueItemStatus = .queued
    var enqueuedAt: Date = Date()
    var note: String = ""
}


/// 工具链绑定实际路径、版本与可执行文件内容，避免同路径切换 Xcode 后沿用旧批准。
nonisolated struct DeliveryToolchain: Codable, Sendable, Hashable {
    let developer: String
    let sdk: String
    let version: String
    let binary: String
    let settings: String

    /// - Parameter selection: 工程指定的 Developer 目录，空值按系统选择解析。
    /// - Returns: 当前可用的设备 SDK 和 Xcode 身份。
    /// - Throws: 实际开发目录、SDK 或工具不可验证。
    @concurrent static func capture(_ selection: String) async throws -> Self {
        #if DEBUG
        RepositorySession.recordExecutionThread("toolchainCapture")
        #endif
        let path = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        let environment = path.isEmpty ? [:] : ["DEVELOPER_DIR": path]
        let result = await ShellRunner.inspect(executable: "/usr/bin/xcrun", arguments: ["--sdk", "iphoneos", "--show-sdk-path"],
                                               extraEnv: environment, timeout: .seconds(12))
        let sdk = URL(fileURLWithPath: result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)).resolvingSymlinksInPath()
        guard result.succeeded, sdk.pathExtension == "sdk",
              let boundary = sdk.path.range(of: "/Platforms/iPhoneOS.platform/Developer/SDKs/") else {
            throw RepositoryIssue("所选工具链没有可验证的 iOS 设备 SDK")
        }
        let developer = String(sdk.path[..<boundary.lowerBound])
        let tool = developer + "/usr/bin/xcodebuild"
        guard FileManager.default.isExecutableFile(atPath: tool) else { throw RepositoryIssue("编译工具不可执行") }
        let banner = await ShellRunner.inspect(executable: tool, arguments: ["-version"], extraEnv: ["DEVELOPER_DIR": developer], timeout: .seconds(12))
        guard banner.succeeded, banner.stdout.hasPrefix("Xcode ") else { throw RepositoryIssue("无法确认工具链版本") }
        return try Self(developer: developer, sdk: sdk.path, version: banner.stdout.trimmingCharacters(in: .whitespacesAndNewlines),
                        binary: RepositorySession.digest(tool, excludeGit: false),
                        settings: RepositorySession.digest(sdk.appendingPathComponent("SDKSettings.plist").path, excludeGit: false))
    }
}


extension DeliveryToolchain {
    /// 旧版与新版 SwiftPM 锁文件的字段位置不同，不能仅以文件存在判定可复现。
    private nonisolated struct LockFile: Decodable {
        /// 实际固定的提交。
        struct Pin: Decodable {
            /// 不依赖会移动的标签或分支名。
            struct State: Decodable { let revision: String }
            let state: State
        }
        /// 第一版锁文件将固定项放在内部对象。
        struct Legacy: Decodable { let pins: [Pin] }
        let object: Legacy?
        let pins: [Pin]?
    }

    nonisolated static func packageLock(_ candidates: [URL]) throws -> String {
        let paths = Set(candidates.map { $0.standardizedFileURL }).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard paths.count == 1, let file = paths.first,
              try FileManager.default.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType == .typeRegular else {
            throw RepositoryIssue("依赖锁缺失、重复或为链接")
        }
        let contents = try Data(contentsOf: file)
        let lock = try JSONDecoder().decode(LockFile.self, from: contents)
        guard let pins = lock.pins ?? lock.object?.pins, !pins.isEmpty,
              pins.allSatisfy({ $0.state.revision.range(of: #"^([a-f0-9]{40}|[a-f0-9]{64})$"#, options: .regularExpression) != nil }) else {
            throw RepositoryIssue("依赖没有固定到明确提交")
        }
        return try DeliveryState.fingerprint(contents)
    }

    /// 扫描期与构建前共用同一套 Package.resolved 候选位置集合（同时覆盖 workspace 与 xcodeproj，避免 CocoaPods+SPM 混编失配）。
    nonisolated static func spmLockCandidateURLs(
        projectRoot: String,
        iosProjectDirectory: String,
        workspacePath: String?,
        xcodeprojPath: String?
    ) -> [URL] {
        var files: [URL] = [
            URL(fileURLWithPath: iosProjectDirectory).appendingPathComponent("Package.resolved"),
            URL(fileURLWithPath: projectRoot).appendingPathComponent("Package.resolved")
        ]
        if let workspace = workspacePath, !workspace.isEmpty {
            files.append(URL(fileURLWithPath: workspace).appendingPathComponent("xcshareddata/swiftpm/Package.resolved"))
        }
        if let project = xcodeprojPath, !project.isEmpty {
            files.append(URL(fileURLWithPath: project).appendingPathComponent("project.xcworkspace/xcshareddata/swiftpm/Package.resolved"))
        }
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: iosProjectDirectory) {
            let iosURL = URL(fileURLWithPath: iosProjectDirectory)
            for entry in entries where entry.hasSuffix(".xcworkspace") || entry.hasSuffix(".xcodeproj") {
                files.append(iosURL.appendingPathComponent(entry).appendingPathComponent("xcshareddata/swiftpm/Package.resolved"))
                files.append(iosURL.appendingPathComponent(entry).appendingPathComponent("project.xcworkspace/xcshareddata/swiftpm/Package.resolved"))
            }
        }
        return files
    }

    nonisolated static func packageLock(_ scan: ProjectScanResult) throws -> String {
        return try packageLock(spmLockCandidateURLs(
            projectRoot: scan.projectRootPath,
            iosProjectDirectory: scan.iosProjectDirectory,
            workspacePath: scan.workspacePath,
            xcodeprojPath: scan.xcodeprojPath
        ))
    }
}
