import Foundation

/// 识别到的工程技术栈（支持原生 iOS 与常见跨端混编项目）
nonisolated enum ProjectTechStack: String, Codable, Sendable, Hashable {
    case nativeIOS
    case flutter
    case reactNative
    case hybridOther

    var title: String {
        switch self {
        case .nativeIOS: return "原生 iOS"
        case .flutter: return "Flutter 混编"
        case .reactNative: return "React Native 混编"
        case .hybridOther: return "跨端混编 iOS"
        }
    }

    var iconName: String {
        switch self {
        case .nativeIOS: return "apple.logo"
        case .flutter: return "wind"
        case .reactNative: return "atom"
        case .hybridOther: return "square.stack.3d.up.fill"
        }
    }
}

/// 签名方式：支持自动托管签名，也完整支持无 Apple 账号登录的手动证书 + 描述文件签名
nonisolated enum SigningMode: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case projectDefault
    case automatic
    case manual

    var id: String { rawValue }

    var title: String {
        switch self {
        case .projectDefault: return "跟随工程默认"
        case .automatic: return "自动签名 (Automatic)"
        case .manual: return "手动证书与描述文件"
        }
    }

    var shortTitle: String {
        switch self {
        case .projectDefault: return "默认"
        case .automatic: return "自动签名"
        case .manual: return "手动签名"
        }
    }
}

/// 打包前就绪度检查项
nonisolated enum ReadinessSeverity: String, Codable, Sendable, Hashable {
    case passed
    case warning
    case blocker
}

nonisolated enum ReadinessQuickAction: String, Codable, Sendable, Hashable {
    case podInstall
    case flutterPubGet
    case nodeInstall
    case switchToManualSigning
    case switchToSupportedPackagingType
    case importProvisioningProfile
    case rescan
}

nonisolated struct BuildReadinessItem: Identifiable, Codable, Sendable, Hashable {
    var id: String
    var title: String
    var detail: String
    var severity: ReadinessSeverity
    var suggestion: String? = nil
    var quickAction: ReadinessQuickAction? = nil
}

nonisolated enum BuildReadinessStatus: String, Codable, Sendable, Hashable {
    case ready
    case readyWithWarnings
    case blocked

    var title: String {
        switch self {
        case .ready: return "具备打包能力"
        case .readyWithWarnings: return "可打包（含提示）"
        case .blocked: return "暂不具备打包条件"
        }
    }
}

nonisolated struct BuildReadinessReport: Codable, Sendable, Hashable {
    var status: BuildReadinessStatus = .ready
    var items: [BuildReadinessItem] = []

    var blockers: [BuildReadinessItem] {
        items.filter { $0.severity == .blocker }
    }

    var warnings: [BuildReadinessItem] {
        items.filter { $0.severity == .warning }
    }

    var canBuild: Bool {
        status != .blocked
    }
}

/// 打包导出类型（结合项目实际 Configuration + Export Method）
nonisolated enum PackagingType: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case development
    case adHoc
    case testFlight
    case enterprise

    var id: String { rawValue }

    var title: String {
        switch self {
        case .development: return "Development"
        case .adHoc: return "Ad-Hoc"
        case .testFlight: return "TestFlight"
        case .enterprise: return "Enterprise"
        }
    }

    var shortTitle: String {
        switch self {
        case .development: return "Dev"
        case .adHoc: return "AdHoc"
        case .testFlight: return "TF"
        case .enterprise: return "Ent"
        }
    }

    var fileSlug: String {
        switch self {
        case .development: return "dev"
        case .adHoc: return "adhoc"
        case .testFlight: return "tf"
        case .enterprise: return "ent"
        }
    }

    var subtitle: String {
        switch self {
        case .development: return "开发调试，支持极速封装"
        case .adHoc: return "内测设备分发（蒲公英/fir）"
        case .testFlight: return "App Store / TestFlight 发布"
        case .enterprise: return "企业证书内部分发"
        }
    }

    var iconName: String {
        switch self {
        case .development: return "hammer.fill"
        case .adHoc: return "iphone.and.arrow.forward"
        case .testFlight: return "paperplane.fill"
        case .enterprise: return "building.2.fill"
        }
    }

    var exportMethod: String {
        switch self {
        case .development: return "development"
        case .adHoc: return "ad-hoc"
        case .testFlight: return "app-store-connect"
        case .enterprise: return "enterprise"
        }
    }

    var preferredConfigurationKeywords: [String] {
        switch self {
        case .development: return ["debug", "dev", "develop"]
        case .adHoc: return ["release", "adhoc", "ad-hoc", "beta", "staging", "test"]
        case .testFlight: return ["release", "prod", "production", "appstore"]
        case .enterprise: return ["release", "enterprise", "inhouse"]
        }
    }

    var matchingProfileType: ProvisioningProfileType {
        switch self {
        case .development: return .development
        case .adHoc: return .adHoc
        case .testFlight: return .appStore
        case .enterprise: return .enterprise
        }
    }
}

nonisolated enum ProvisioningProfileType: String, Codable, Sendable, Hashable {
    case development = "Development"
    case adHoc = "Ad-Hoc"
    case appStore = "App Store"
    case enterprise = "Enterprise"
    case unknown = "Unknown"
}

nonisolated struct ProvisioningProfileInfo: Identifiable, Codable, Sendable, Hashable {
    var id: String { uuid }
    var uuid: String
    var name: String
    var teamID: String
    var teamName: String
    var appIDPattern: String
    var creationDate: Date?
    var expirationDate: Date?
    var profileType: ProvisioningProfileType
    var provisionedDeviceCount: Int
    var filePath: String

    var isExpired: Bool {
        guard let exp = expirationDate else { return false }
        return exp < Date()
    }

    var daysUntilExpiration: Int? {
        guard let exp = expirationDate else { return nil }
        return Calendar.current.dateComponents([.day], from: Date(), to: exp).day
    }

    func matches(bundleIdentifier: String) -> Bool {
        guard !bundleIdentifier.isEmpty else { return false }
        let stripped: String
        if let firstDot = appIDPattern.firstIndex(of: ".") {
            stripped = String(appIDPattern[appIDPattern.index(after: firstDot)...])
        } else {
            stripped = appIDPattern
        }
        if stripped == "*" { return true }
        if stripped.hasSuffix(".*") {
            let prefix = String(stripped.dropLast(1))
            return bundleIdentifier.hasPrefix(prefix)
        }
        return stripped == bundleIdentifier
    }
}

nonisolated struct SigningIdentityInfo: Identifiable, Codable, Sendable, Hashable {
    var id: String { sha1 }
    var sha1: String
    var name: String
    var isDistribution: Bool {
        name.contains("Distribution") || name.contains("iPhone Distribution")
    }
}

/// Xcode 已登录的 Apple 开发者团队信息（读取自本机 Xcode 偏好设置）
nonisolated struct XcodeDeveloperTeamInfo: Identifiable, Codable, Sendable, Hashable {
    var id: String { teamID }
    var teamID: String
    var teamName: String
    var teamType: String // Company / Individual / Personal Team / In-House
    var isFreeProvisioningTeam: Bool

    var isPaidDeveloperAccount: Bool { !isFreeProvisioningTeam }
    var isEnterpriseTeam: Bool {
        let lower = teamType.lowercased()
        return lower.contains("in-house") || lower.contains("enterprise")
    }
}

nonisolated enum DependencyHealth: String, Codable, Sendable, Hashable {
    case healthy = "完整"
    case needsRepair = "需要修复"
    case notUsed = "未使用"
}

nonisolated struct DependencyStatus: Codable, Sendable, Hashable {
    var usesCocoaPods: Bool = false
    var cocoaPodsHealth: DependencyHealth = .notUsed
    var cocoaPodsIssueSummary: String? = nil
    var podCount: Int = 0
    var usesSPM: Bool = false
    var spmPackageNames: [String] = []
    var usesCarthage: Bool = false
    var usesFastlane: Bool = false
    var fastlaneLanes: [String] = []
    var localFrameworks: [String] = []

    // 跨端混编状态
    var techStack: ProjectTechStack = .nativeIOS
    var flutterVersionHint: String? = nil
    var flutterGeneratedReady: Bool = true
    var reactNativeVersion: String? = nil
    var reactNativePackageManager: String? = nil // npm / yarn / pnpm
    var nodeModulesReady: Bool = true
    var hybridIssueSummary: String? = nil

    var hasAnyEcosystemIntegration: Bool {
        usesCocoaPods || usesSPM || usesCarthage || usesFastlane || !localFrameworks.isEmpty || techStack != .nativeIOS
    }
}

nonisolated struct GitCommitItem: Identifiable, Codable, Sendable, Hashable {
    var id: String { hash }
    var hash: String
    var message: String
    var author: String
    var relativeDate: String
    var isoDate: String
}

nonisolated struct GitRepositoryInfo: Codable, Sendable, Hashable {
    var isGitRepo: Bool = false
    var currentBranch: String = ""
    var shortCommitHash: String = ""
    var latestCommitMessage: String = ""
    var latestCommitAuthor: String = ""
    var latestCommitDate: String = ""
    var hasUncommittedChanges: Bool = false
    var modifiedFileCount: Int = 0
    var stagedOrModifiedCount: Int = 0
    var untrackedCount: Int = 0
    var changedFiles: [String] = []
    var upstreamBranch: String = ""
    var behindCount: Int = 0
    var aheadCount: Int = 0
    var hasOngoingGitOperation: Bool = false
    var remoteURL: String = ""
    var latestTag: String = ""
    var recentCommits: [String] = []
    var commitHistory: [GitCommitItem] = []

    enum CodingKeys: String, CodingKey {
        case isGitRepo, currentBranch, shortCommitHash, latestCommitMessage, latestCommitAuthor, latestCommitDate
        case hasUncommittedChanges, modifiedFileCount, stagedOrModifiedCount, untrackedCount, changedFiles
        case upstreamBranch, behindCount, aheadCount, hasOngoingGitOperation
        case remoteURL, latestTag, recentCommits, commitHistory
    }

    init(
        isGitRepo: Bool = false,
        currentBranch: String = "",
        shortCommitHash: String = "",
        latestCommitMessage: String = "",
        latestCommitAuthor: String = "",
        latestCommitDate: String = "",
        hasUncommittedChanges: Bool = false,
        modifiedFileCount: Int = 0,
        stagedOrModifiedCount: Int = 0,
        untrackedCount: Int = 0,
        changedFiles: [String] = [],
        upstreamBranch: String = "",
        behindCount: Int = 0,
        aheadCount: Int = 0,
        hasOngoingGitOperation: Bool = false,
        remoteURL: String = "",
        latestTag: String = "",
        recentCommits: [String] = [],
        commitHistory: [GitCommitItem] = []
    ) {
        self.isGitRepo = isGitRepo
        self.currentBranch = currentBranch
        self.shortCommitHash = shortCommitHash
        self.latestCommitMessage = latestCommitMessage
        self.latestCommitAuthor = latestCommitAuthor
        self.latestCommitDate = latestCommitDate
        self.hasUncommittedChanges = hasUncommittedChanges
        self.modifiedFileCount = modifiedFileCount
        self.stagedOrModifiedCount = stagedOrModifiedCount
        self.untrackedCount = untrackedCount
        self.changedFiles = changedFiles
        self.upstreamBranch = upstreamBranch
        self.behindCount = behindCount
        self.aheadCount = aheadCount
        self.hasOngoingGitOperation = hasOngoingGitOperation
        self.remoteURL = remoteURL
        self.latestTag = latestTag
        self.recentCommits = recentCommits
        self.commitHistory = commitHistory
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isGitRepo = try c.decodeIfPresent(Bool.self, forKey: .isGitRepo) ?? false
        currentBranch = try c.decodeIfPresent(String.self, forKey: .currentBranch) ?? ""
        shortCommitHash = try c.decodeIfPresent(String.self, forKey: .shortCommitHash) ?? ""
        latestCommitMessage = try c.decodeIfPresent(String.self, forKey: .latestCommitMessage) ?? ""
        latestCommitAuthor = try c.decodeIfPresent(String.self, forKey: .latestCommitAuthor) ?? ""
        latestCommitDate = try c.decodeIfPresent(String.self, forKey: .latestCommitDate) ?? ""
        hasUncommittedChanges = try c.decodeIfPresent(Bool.self, forKey: .hasUncommittedChanges) ?? false
        modifiedFileCount = try c.decodeIfPresent(Int.self, forKey: .modifiedFileCount) ?? 0
        stagedOrModifiedCount = try c.decodeIfPresent(Int.self, forKey: .stagedOrModifiedCount) ?? modifiedFileCount
        untrackedCount = try c.decodeIfPresent(Int.self, forKey: .untrackedCount) ?? 0
        changedFiles = try c.decodeIfPresent([String].self, forKey: .changedFiles) ?? []
        upstreamBranch = try c.decodeIfPresent(String.self, forKey: .upstreamBranch) ?? ""
        behindCount = try c.decodeIfPresent(Int.self, forKey: .behindCount) ?? 0
        aheadCount = try c.decodeIfPresent(Int.self, forKey: .aheadCount) ?? 0
        hasOngoingGitOperation = try c.decodeIfPresent(Bool.self, forKey: .hasOngoingGitOperation) ?? false
        remoteURL = try c.decodeIfPresent(String.self, forKey: .remoteURL) ?? ""
        latestTag = try c.decodeIfPresent(String.self, forKey: .latestTag) ?? ""
        recentCommits = try c.decodeIfPresent([String].self, forKey: .recentCommits) ?? []
        commitHistory = try c.decodeIfPresent([GitCommitItem].self, forKey: .commitHistory) ?? []
    }
}

nonisolated struct InfoPlistSummary: Codable, Sendable, Hashable {
    var path: String = ""
    var displayName: String = ""
    var developmentRegion: String? = nil
    var urlSchemes: [String] = []
    var applicationQueriesSchemes: [String] = []
    var privacyPermissions: [String] = []
    var backgroundModes: [String] = []
    var allowsArbitraryLoads: Bool? = nil
    var supportedOrientations: [String] = []
    var requiredDeviceCapabilities: [String] = []
    var userInterfaceStyle: String? = nil
    var usesNonExemptEncryption: Bool? = nil
    var supportsSceneManifest: Bool = false
    var minimumOSVersion: String = ""

    var hasAnyDiscoverableConfig: Bool {
        !urlSchemes.isEmpty ||
        !applicationQueriesSchemes.isEmpty ||
        !privacyPermissions.isEmpty ||
        !backgroundModes.isEmpty ||
        allowsArbitraryLoads != nil ||
        !supportedOrientations.isEmpty ||
        !requiredDeviceCapabilities.isEmpty ||
        userInterfaceStyle != nil ||
        usesNonExemptEncryption != nil ||
        supportsSceneManifest ||
        developmentRegion != nil
    }
}

nonisolated struct EntitlementSummary: Codable, Sendable, Hashable {
    var path: String = ""
    var capabilities: [String] = []
    var associatedDomains: [String] = []
    var appGroups: [String] = []
    var keychainAccessGroups: [String] = []
    var apsEnvironment: String? = nil

    var hasAnyDiscoverableConfig: Bool {
        !capabilities.isEmpty || !associatedDomains.isEmpty || !appGroups.isEmpty || !keychainAccessGroups.isEmpty || apsEnvironment != nil
    }
}

nonisolated struct PackagingTypeAvailability: Identifiable, Codable, Sendable, Hashable {
    var id: String { type.rawValue }
    var type: PackagingType
    var recommendedConfiguration: String
    var canPackage: Bool
    var isRecommended: Bool
    var hasMatchingProfile: Bool
    var statusHint: String
    var blockingReason: String? = nil
}

nonisolated struct ProjectScanResult: Codable, Sendable, Hashable {
    var scannedAt: Date = Date()
    /// 仓库根目录（混编项目中含 pubspec.yaml / package.json / .git）
    var projectRootPath: String
    /// 实际 iOS 工程所在目录（原生工程与 root 相同，Flutter/RN 通常为 root/ios）
    var iosProjectDirectory: String
    var workspacePath: String?
    var xcodeprojPath: String?
    var projectName: String
    var displayName: String
    var bundleIdentifier: String
    var marketingVersion: String
    var buildNumber: String
    var deploymentTarget: String
    var swiftVersion: String
    var developmentTeam: String
    var codeSignStyle: String
    var codeSignIdentity: String
    var provisioningProfileSpecifier: String

    var primarySchemes: [String]
    var allSchemes: [String]
    var configurations: [String]
    var targets: [String]

    var appIconPath: String?

    var dependencyStatus: DependencyStatus
    var gitInfo: GitRepositoryInfo
    var infoPlist: InfoPlistSummary
    var entitlements: EntitlementSummary
    var matchedProfiles: [ProvisioningProfileInfo]
    var allLocalProfiles: [ProvisioningProfileInfo]
    var signingIdentities: [SigningIdentityInfo]
    var matchedXcodeTeam: XcodeDeveloperTeamInfo? = nil
    var xcodeDeveloperTeams: [XcodeDeveloperTeamInfo] = []

    var discoveredP8Paths: [String]
    var availablePackagingTypes: [PackagingTypeAvailability]
    var readinessReport: BuildReadinessReport
    var diagnostics: [String]

    var effectiveDisplayName: String {
        if !displayName.isEmpty { return displayName }
        if !infoPlist.displayName.isEmpty { return infoPlist.displayName }
        return projectName
    }

    var buildContainerDescription: String {
        if let ws = workspacePath {
            return URL(fileURLWithPath: ws).lastPathComponent
        }
        if let proj = xcodeprojPath {
            return URL(fileURLWithPath: proj).lastPathComponent
        }
        return "未找到工程文件"
    }
}

/// 工程级快捷打包方案快照（一键切换日常测试包 / TestFlight 提审包等组合）
nonisolated struct BuildPreset: Identifiable, Codable, Sendable, Hashable {
    var id: UUID = UUID()
    var name: String
    var packagingType: PackagingType
    var scheme: String
    var configuration: String
    var signingMode: SigningMode
    var fastPackForDev: Bool
    var cleanBeforeBuild: Bool
    var autoIncrementBuild: Bool
    var namingRule: IPANamingRule
    var selectedDistributionID: UUID?
    var selectedBotIDs: [UUID]
}

/// 持久化保存的已添加 iOS 工程记录（含向后兼容解码，升级版本不丢历史配置）
nonisolated struct IOSProjectRecord: Identifiable, Codable, Sendable, Hashable {
    var id: UUID = UUID()
    var rootPath: String
    var addedAt: Date = Date()
    var lastScan: ProjectScanResult?

    // 打包偏好
    var selectedScheme: String = ""
    var selectedConfiguration: String = ""
    var selectedPackagingType: PackagingType = .development
    var signingMode: SigningMode = .projectDefault
    var manualSigningIdentityName: String = ""
    var manualProfileUUID: String = ""
    var manualTeamID: String = ""

    var fastPackForDev: Bool = true
    var cleanBeforeBuild: Bool = false
    var autoIncrementBuild: Bool = false
    var namingRule: IPANamingRule = .appVersionChannel
    var extraXcodebuildArgs: String = ""
    var preBuildScript: String = ""
    var postBuildScript: String = ""
    var allowProvisioningUpdates: Bool = true
    var exportIncludeSymbols: Bool = true

    // 单选分发渠道（同一份 IPA 签名类型只能匹配单一目标分发通道，nil 表示仅本地导出）
    var selectedDistributionID: UUID? = nil
    // 群机器人支持多选（可同时通知研发群与测试群）
    var selectedBotIDs: [UUID] = []
    // 快捷打包方案列表
    var presets: [BuildPreset] = []

    var displayTitle: String {
        lastScan?.effectiveDisplayName ?? URL(fileURLWithPath: rootPath).lastPathComponent
    }

    enum CodingKeys: String, CodingKey {
        case id, rootPath, addedAt, lastScan
        case selectedScheme, selectedConfiguration, selectedPackagingType
        case signingMode, manualSigningIdentityName, manualProfileUUID, manualTeamID
        case fastPackForDev, cleanBeforeBuild, autoIncrementBuild, namingRule
        case extraXcodebuildArgs, preBuildScript, postBuildScript, allowProvisioningUpdates, exportIncludeSymbols
        case selectedDistributionID, selectedDistributionIDs, selectedBotIDs, presets
    }

    init(id: UUID = UUID(), rootPath: String, addedAt: Date = Date(), lastScan: ProjectScanResult? = nil) {
        self.id = id
        self.rootPath = rootPath
        self.addedAt = addedAt
        self.lastScan = lastScan
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        rootPath = try c.decode(String.self, forKey: .rootPath)
        addedAt = try c.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
        lastScan = try c.decodeIfPresent(ProjectScanResult.self, forKey: .lastScan)
        selectedScheme = try c.decodeIfPresent(String.self, forKey: .selectedScheme) ?? ""
        selectedConfiguration = try c.decodeIfPresent(String.self, forKey: .selectedConfiguration) ?? ""
        selectedPackagingType = try c.decodeIfPresent(PackagingType.self, forKey: .selectedPackagingType) ?? .development
        signingMode = try c.decodeIfPresent(SigningMode.self, forKey: .signingMode) ?? .projectDefault
        manualSigningIdentityName = try c.decodeIfPresent(String.self, forKey: .manualSigningIdentityName) ?? ""
        manualProfileUUID = try c.decodeIfPresent(String.self, forKey: .manualProfileUUID) ?? ""
        manualTeamID = try c.decodeIfPresent(String.self, forKey: .manualTeamID) ?? ""
        fastPackForDev = try c.decodeIfPresent(Bool.self, forKey: .fastPackForDev) ?? true
        cleanBeforeBuild = try c.decodeIfPresent(Bool.self, forKey: .cleanBeforeBuild) ?? false
        autoIncrementBuild = try c.decodeIfPresent(Bool.self, forKey: .autoIncrementBuild) ?? false
        namingRule = try c.decodeIfPresent(IPANamingRule.self, forKey: .namingRule) ?? .appVersionChannel
        extraXcodebuildArgs = try c.decodeIfPresent(String.self, forKey: .extraXcodebuildArgs) ?? ""
        preBuildScript = try c.decodeIfPresent(String.self, forKey: .preBuildScript) ?? ""
        postBuildScript = try c.decodeIfPresent(String.self, forKey: .postBuildScript) ?? ""
        allowProvisioningUpdates = try c.decodeIfPresent(Bool.self, forKey: .allowProvisioningUpdates) ?? true
        exportIncludeSymbols = try c.decodeIfPresent(Bool.self, forKey: .exportIncludeSymbols) ?? true
        if let single = try c.decodeIfPresent(UUID.self, forKey: .selectedDistributionID) {
            selectedDistributionID = single
        } else if let legacyList = try c.decodeIfPresent([UUID].self, forKey: .selectedDistributionIDs) {
            selectedDistributionID = legacyList.first
        } else {
            selectedDistributionID = nil
        }
        selectedBotIDs = try c.decodeIfPresent([UUID].self, forKey: .selectedBotIDs) ?? []
        presets = try c.decodeIfPresent([BuildPreset].self, forKey: .presets) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(rootPath, forKey: .rootPath)
        try c.encode(addedAt, forKey: .addedAt)
        try c.encodeIfPresent(lastScan, forKey: .lastScan)
        try c.encode(selectedScheme, forKey: .selectedScheme)
        try c.encode(selectedConfiguration, forKey: .selectedConfiguration)
        try c.encode(selectedPackagingType, forKey: .selectedPackagingType)
        try c.encode(signingMode, forKey: .signingMode)
        try c.encode(manualSigningIdentityName, forKey: .manualSigningIdentityName)
        try c.encode(manualProfileUUID, forKey: .manualProfileUUID)
        try c.encode(manualTeamID, forKey: .manualTeamID)
        try c.encode(fastPackForDev, forKey: .fastPackForDev)
        try c.encode(cleanBeforeBuild, forKey: .cleanBeforeBuild)
        try c.encode(autoIncrementBuild, forKey: .autoIncrementBuild)
        try c.encode(namingRule, forKey: .namingRule)
        try c.encode(extraXcodebuildArgs, forKey: .extraXcodebuildArgs)
        try c.encode(preBuildScript, forKey: .preBuildScript)
        try c.encode(postBuildScript, forKey: .postBuildScript)
        try c.encode(allowProvisioningUpdates, forKey: .allowProvisioningUpdates)
        try c.encode(exportIncludeSymbols, forKey: .exportIncludeSymbols)
        try c.encodeIfPresent(selectedDistributionID, forKey: .selectedDistributionID)
        try c.encode(selectedBotIDs, forKey: .selectedBotIDs)
        try c.encode(presets, forKey: .presets)
    }
}

nonisolated struct ToolchainEnvironmentInfo: Codable, Sendable, Hashable {
    var xcodeVersion: String = "检测中..."
    var xcodePath: String = ""
    var hasXcodebuild: Bool = false
    var hasAltool: Bool = false
    var hasGit: Bool = false
    var hasCocoaPods: Bool = false
    var cocoaPodsVersion: String = ""
    var hasFlutter: Bool = false
    var flutterVersion: String = ""
    var hasNode: Bool = false
    var nodeVersion: String = ""
    var signingIdentityCount: Int = 0
    var provisioningProfileCount: Int = 0
    var managedVaultPath: String = ""
    var managedVaultSizeBytes: Int64 = 0
}
