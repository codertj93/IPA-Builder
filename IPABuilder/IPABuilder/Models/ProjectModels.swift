import Foundation
import CryptoKit

/// 通用领域错误类型（向用户展示明确、可操作的中文提示）
nonisolated struct WorkbenchError: LocalizedError, Sendable, Equatable {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}

/// SwiftPM `Package.resolved` 定位与摘要工具
nonisolated enum SwiftPMLockInspector {
    private struct LockFile: Decodable {
        struct Pin: Decodable {
            struct State: Decodable { let revision: String }
            let state: State
        }
        struct Legacy: Decodable { let pins: [Pin] }
        let object: Legacy?
        let pins: [Pin]?
    }

    static func candidateURLs(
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

    static func lockDigest(for candidates: [URL]) throws -> String {
        let paths = Set(candidates.map { $0.standardizedFileURL }).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard paths.count == 1, let file = paths.first,
              try FileManager.default.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType == .typeRegular else {
            throw WorkbenchError("依赖锁缺失、重复或为符号链接")
        }
        let contents = try Data(contentsOf: file)
        let lock = try JSONDecoder().decode(LockFile.self, from: contents)
        guard let pins = lock.pins ?? lock.object?.pins, !pins.isEmpty,
              pins.allSatisfy({ $0.state.revision.range(of: #"^([a-f0-9]{40}|[a-f0-9]{64})$"#, options: .regularExpression) != nil }) else {
            throw WorkbenchError("依赖没有固定到明确提交")
        }
        return Data(SHA256.hash(data: contents)).base64EncodedString()
    }
}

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
    case openInXcode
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
    var provisionedDeviceUDIDs: [String] = []
    var filePath: String

    enum CodingKeys: String, CodingKey {
        case uuid, name, teamID, teamName, appIDPattern, creationDate, expirationDate, profileType, provisionedDeviceCount, provisionedDeviceUDIDs, filePath
    }

    init(
        uuid: String,
        name: String,
        teamID: String,
        teamName: String,
        appIDPattern: String,
        creationDate: Date?,
        expirationDate: Date?,
        profileType: ProvisioningProfileType,
        provisionedDeviceCount: Int,
        provisionedDeviceUDIDs: [String] = [],
        filePath: String
    ) {
        self.uuid = uuid
        self.name = name
        self.teamID = teamID
        self.teamName = teamName
        self.appIDPattern = appIDPattern
        self.creationDate = creationDate
        self.expirationDate = expirationDate
        self.profileType = profileType
        self.provisionedDeviceCount = provisionedDeviceCount
        self.provisionedDeviceUDIDs = provisionedDeviceUDIDs
        self.filePath = filePath
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uuid = try c.decode(String.self, forKey: .uuid)
        name = try c.decode(String.self, forKey: .name)
        teamID = try c.decode(String.self, forKey: .teamID)
        teamName = try c.decode(String.self, forKey: .teamName)
        appIDPattern = try c.decode(String.self, forKey: .appIDPattern)
        creationDate = try c.decodeIfPresent(Date.self, forKey: .creationDate)
        expirationDate = try c.decodeIfPresent(Date.self, forKey: .expirationDate)
        profileType = try c.decode(ProvisioningProfileType.self, forKey: .profileType)
        provisionedDeviceCount = try c.decode(Int.self, forKey: .provisionedDeviceCount)
        provisionedDeviceUDIDs = try c.decodeIfPresent([String].self, forKey: .provisionedDeviceUDIDs) ?? []
        filePath = try c.decode(String.self, forKey: .filePath)
    }

    func containsDeviceUDID(_ udid: String) -> Bool {
        let target = udid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !target.isEmpty else { return false }
        return provisionedDeviceUDIDs.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == target }
    }

    var isExpired: Bool {
        guard let exp = expirationDate else { return true }
        return exp < Date()
    }

    /// 持久化用的轻量摘要副本：移除大体积 UDID 白名单数组（保留设备总数与全部元数据），运行时由全局本地描述文件自动回填完整 UDID。
    var withoutUDIDs: ProvisioningProfileInfo {
        var copy = self
        copy.provisionedDeviceUDIDs = []
        return copy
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
    var spmLockValidated: Bool = false
    var spmLockDigest: String? = nil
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

    enum CodingKeys: String, CodingKey {
        case usesCocoaPods, cocoaPodsHealth, cocoaPodsIssueSummary, podCount
        case usesSPM, spmPackageNames, spmLockValidated, spmLockDigest
        case usesCarthage, usesFastlane, fastlaneLanes, localFrameworks
        case techStack, flutterVersionHint, flutterGeneratedReady
        case reactNativeVersion, reactNativePackageManager, nodeModulesReady, hybridIssueSummary
    }

    init(
        usesCocoaPods: Bool = false,
        cocoaPodsHealth: DependencyHealth = .notUsed,
        cocoaPodsIssueSummary: String? = nil,
        podCount: Int = 0,
        usesSPM: Bool = false,
        spmPackageNames: [String] = [],
        spmLockValidated: Bool = false,
        spmLockDigest: String? = nil,
        usesCarthage: Bool = false,
        usesFastlane: Bool = false,
        fastlaneLanes: [String] = [],
        localFrameworks: [String] = [],
        techStack: ProjectTechStack = .nativeIOS,
        flutterVersionHint: String? = nil,
        flutterGeneratedReady: Bool = true,
        reactNativeVersion: String? = nil,
        reactNativePackageManager: String? = nil,
        nodeModulesReady: Bool = true,
        hybridIssueSummary: String? = nil
    ) {
        self.usesCocoaPods = usesCocoaPods
        self.cocoaPodsHealth = cocoaPodsHealth
        self.cocoaPodsIssueSummary = cocoaPodsIssueSummary
        self.podCount = podCount
        self.usesSPM = usesSPM
        self.spmPackageNames = spmPackageNames
        self.spmLockValidated = spmLockValidated
        self.spmLockDigest = spmLockDigest
        self.usesCarthage = usesCarthage
        self.usesFastlane = usesFastlane
        self.fastlaneLanes = fastlaneLanes
        self.localFrameworks = localFrameworks
        self.techStack = techStack
        self.flutterVersionHint = flutterVersionHint
        self.flutterGeneratedReady = flutterGeneratedReady
        self.reactNativeVersion = reactNativeVersion
        self.reactNativePackageManager = reactNativePackageManager
        self.nodeModulesReady = nodeModulesReady
        self.hybridIssueSummary = hybridIssueSummary
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        usesCocoaPods = try c.decodeIfPresent(Bool.self, forKey: .usesCocoaPods) ?? false
        cocoaPodsHealth = try c.decodeIfPresent(DependencyHealth.self, forKey: .cocoaPodsHealth) ?? .notUsed
        cocoaPodsIssueSummary = try c.decodeIfPresent(String.self, forKey: .cocoaPodsIssueSummary)
        podCount = try c.decodeIfPresent(Int.self, forKey: .podCount) ?? 0
        usesSPM = try c.decodeIfPresent(Bool.self, forKey: .usesSPM) ?? false
        spmPackageNames = try c.decodeIfPresent([String].self, forKey: .spmPackageNames) ?? []
        spmLockValidated = try c.decodeIfPresent(Bool.self, forKey: .spmLockValidated) ?? false
        spmLockDigest = try c.decodeIfPresent(String.self, forKey: .spmLockDigest)
        usesCarthage = try c.decodeIfPresent(Bool.self, forKey: .usesCarthage) ?? false
        usesFastlane = try c.decodeIfPresent(Bool.self, forKey: .usesFastlane) ?? false
        fastlaneLanes = try c.decodeIfPresent([String].self, forKey: .fastlaneLanes) ?? []
        localFrameworks = try c.decodeIfPresent([String].self, forKey: .localFrameworks) ?? []
        techStack = try c.decodeIfPresent(ProjectTechStack.self, forKey: .techStack) ?? .nativeIOS
        flutterVersionHint = try c.decodeIfPresent(String.self, forKey: .flutterVersionHint)
        flutterGeneratedReady = try c.decodeIfPresent(Bool.self, forKey: .flutterGeneratedReady) ?? true
        reactNativeVersion = try c.decodeIfPresent(String.self, forKey: .reactNativeVersion)
        reactNativePackageManager = try c.decodeIfPresent(String.self, forKey: .reactNativePackageManager)
        nodeModulesReady = try c.decodeIfPresent(Bool.self, forKey: .nodeModulesReady) ?? true
        hybridIssueSummary = try c.decodeIfPresent(String.self, forKey: .hybridIssueSummary)
    }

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
        remoteURL = Self.sanitizeRemoteURL(try c.decodeIfPresent(String.self, forKey: .remoteURL) ?? "")
        latestTag = try c.decodeIfPresent(String.self, forKey: .latestTag) ?? ""
        recentCommits = try c.decodeIfPresent([String].self, forKey: .recentCommits) ?? []
        commitHistory = try c.decodeIfPresent([GitCommitItem].self, forKey: .commitHistory) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(isGitRepo, forKey: .isGitRepo)
        try c.encode(currentBranch, forKey: .currentBranch)
        try c.encode(shortCommitHash, forKey: .shortCommitHash)
        try c.encode(latestCommitMessage, forKey: .latestCommitMessage)
        try c.encode(latestCommitAuthor, forKey: .latestCommitAuthor)
        try c.encode(latestCommitDate, forKey: .latestCommitDate)
        try c.encode(hasUncommittedChanges, forKey: .hasUncommittedChanges)
        try c.encode(modifiedFileCount, forKey: .modifiedFileCount)
        try c.encode(stagedOrModifiedCount, forKey: .stagedOrModifiedCount)
        try c.encode(untrackedCount, forKey: .untrackedCount)
        try c.encode(changedFiles, forKey: .changedFiles)
        try c.encode(upstreamBranch, forKey: .upstreamBranch)
        try c.encode(behindCount, forKey: .behindCount)
        try c.encode(aheadCount, forKey: .aheadCount)
        try c.encode(hasOngoingGitOperation, forKey: .hasOngoingGitOperation)
        try c.encode(Self.sanitizeRemoteURL(remoteURL), forKey: .remoteURL)
        try c.encode(latestTag, forKey: .latestTag)
        try c.encode(recentCommits, forKey: .recentCommits)
        try c.encode(commitHistory, forKey: .commitHistory)
    }

    /// 剥离 Git 远端地址中的 userinfo（账号/密码/令牌）、查询串与片段，确保凭据永不落入 state.json。
    static func sanitizeRemoteURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if var comps = URLComponents(string: trimmed), let scheme = comps.scheme, !scheme.isEmpty,
           trimmed.contains("://") {
            comps.user = nil
            comps.password = nil
            comps.query = nil
            comps.fragment = nil
            if let cleaned = comps.string {
                return cleaned
            }
        }
        var value = trimmed
        if let qIdx = value.firstIndex(of: "?") {
            value = String(value[..<qIdx])
        }
        if let fIdx = value.firstIndex(of: "#") {
            value = String(value[..<fIdx])
        }
        if let schemeRange = value.range(of: "://") {
            let afterScheme = value[schemeRange.upperBound...]
            let pathStart = afterScheme.firstIndex(of: "/") ?? afterScheme.endIndex
            let authority = afterScheme[..<pathStart]
            if let atIdx = authority.lastIndex(of: "@") {
                let hostPart = authority[authority.index(after: atIdx)...]
                let rest = afterScheme[pathStart...]
                return String(value[..<schemeRange.upperBound]) + hostPart + rest
            }
            return value
        }
        // SCP 风格地址（如 user:pass@host:org/repo.git）：移除 userinfo（保留安全 host:path）
        if let colonIdx = value.firstIndex(of: ":"), let atIdx = value[..<colonIdx].lastIndex(of: "@") {
            let userInfo = value[..<atIdx]
            if userInfo.contains(":") {
                return String(value[value.index(after: atIdx)...])
            }
        }
        return value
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

nonisolated struct AppExtensionTargetInfo: Identifiable, Codable, Sendable, Hashable {
    var id: String { "\(name)::\(bundleIdentifier)" }
    var name: String
    var bundleIdentifier: String
    var productType: String
    var developmentTeam: String = ""
    var codeSignStyle: String = ""
    var entitlementsPath: String = ""
    var entitlements: EntitlementSummary? = nil

    enum CodingKeys: String, CodingKey {
        case name, bundleIdentifier, productType, developmentTeam, codeSignStyle, entitlementsPath, entitlements
    }

    init(
        name: String,
        bundleIdentifier: String,
        productType: String,
        developmentTeam: String = "",
        codeSignStyle: String = "",
        entitlementsPath: String = "",
        entitlements: EntitlementSummary? = nil
    ) {
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.productType = productType
        self.developmentTeam = developmentTeam
        self.codeSignStyle = codeSignStyle
        self.entitlementsPath = entitlementsPath
        self.entitlements = entitlements
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        bundleIdentifier = try c.decode(String.self, forKey: .bundleIdentifier)
        productType = try c.decode(String.self, forKey: .productType)
        developmentTeam = try c.decodeIfPresent(String.self, forKey: .developmentTeam) ?? ""
        codeSignStyle = try c.decodeIfPresent(String.self, forKey: .codeSignStyle) ?? ""
        entitlementsPath = try c.decodeIfPresent(String.self, forKey: .entitlementsPath) ?? ""
        entitlements = try c.decodeIfPresent(EntitlementSummary.self, forKey: .entitlements)
    }

    var kindLabel: String {
        let lowerName = name.lowercased()
        let lowerType = productType.lowercased()
        let lowerBundle = bundleIdentifier.lowercased()
        if lowerName.contains("widget") || lowerType.contains("widget") || lowerBundle.contains("widget") { return "Widget" }
        if lowerName.contains("notification") || lowerName.contains("push") || lowerBundle.contains("notification") { return "推送扩展" }
        if lowerName.contains("share") || lowerBundle.contains("share") { return "分享扩展" }
        if lowerType.contains("watch") || lowerName.contains("watch") { return "Watch" }
        if lowerType.contains("app-clip") || lowerType.contains("on-demand-install-capable") || lowerName.contains("clip") { return "App Clip" }
        if lowerName.contains("liveactivity") || lowerName.contains("activity") { return "灵动岛/实时活动" }
        return "App Extension"
    }
}

nonisolated struct ProjectContainerCandidate: Identifiable, Codable, Sendable, Hashable {
    var id: String { path }
    var path: String
    var name: String
    var isWorkspace: Bool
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

    // v1.0.4: 精准多 Target / 多环境 / 多容器 / 现代工程格式感知字段
    var activeScheme: String = ""
    var activeConfiguration: String = ""
    var appTargetName: String = ""
    var extensionTargets: [AppExtensionTargetInfo] = []
    var availableContainers: [ProjectContainerCandidate] = []
    var usesGeneratedInfoPlist: Bool = false
    var versionStorageSource: String = ""
    var projectGeneratorKind: String? = nil
    var supportedPlatforms: String = ""
    var sdkRoot: String = ""
    // v1.0.7: 自动识别已接入的崩溃监控 SDK 与 dSYM 配置上下文
    var detectedCrashSDKs: [DSYMUploadPlatform] = []
    var discoveredGoogleServicePlistPath: String? = nil
    var discoveredFirebaseUploadSymbolsPath: String? = nil
    var debugInformationFormat: String = ""

    /// 判断当前 Scheme 所指向的目标是否明确为非 iOS 平台（例如误拖入了 macOS / tvOS 工程）
    var isNonIOSTarget: Bool {
        let sdk = sdkRoot.lowercased()
        let platforms = supportedPlatforms.lowercased()
        if platforms.contains("iphoneos") || sdk.contains("iphone") {
            return false
        }
        return sdk.contains("macosx") || sdk.contains("appletv") || sdk.contains("watchos")
            || (!platforms.isEmpty && !platforms.contains("iphoneos"))
    }

    enum CodingKeys: String, CodingKey {
        case scannedAt, projectRootPath, iosProjectDirectory, workspacePath, xcodeprojPath
        case projectName, displayName, bundleIdentifier, marketingVersion, buildNumber
        case deploymentTarget, swiftVersion, developmentTeam, codeSignStyle
        case codeSignIdentity, provisioningProfileSpecifier
        case primarySchemes, allSchemes, configurations, targets, appIconPath
        case dependencyStatus, gitInfo, infoPlist, entitlements
        case matchedProfiles, allLocalProfiles, signingIdentities
        case matchedXcodeTeam, xcodeDeveloperTeams
        case discoveredP8Paths, availablePackagingTypes, readinessReport, diagnostics
        case activeScheme, activeConfiguration, appTargetName, extensionTargets
        case availableContainers, usesGeneratedInfoPlist, versionStorageSource, projectGeneratorKind
        case supportedPlatforms, sdkRoot
        case detectedCrashSDKs, discoveredGoogleServicePlistPath, discoveredFirebaseUploadSymbolsPath, debugInformationFormat
    }

    init(
        scannedAt: Date = Date(),
        projectRootPath: String,
        iosProjectDirectory: String,
        workspacePath: String? = nil,
        xcodeprojPath: String? = nil,
        projectName: String,
        displayName: String,
        bundleIdentifier: String,
        marketingVersion: String,
        buildNumber: String,
        deploymentTarget: String = "",
        swiftVersion: String = "",
        developmentTeam: String = "",
        codeSignStyle: String = "Automatic",
        codeSignIdentity: String = "",
        provisioningProfileSpecifier: String = "",
        primarySchemes: [String] = [],
        allSchemes: [String] = [],
        configurations: [String] = [],
        targets: [String] = [],
        appIconPath: String? = nil,
        dependencyStatus: DependencyStatus = DependencyStatus(),
        gitInfo: GitRepositoryInfo = GitRepositoryInfo(),
        infoPlist: InfoPlistSummary = InfoPlistSummary(),
        entitlements: EntitlementSummary = EntitlementSummary(),
        matchedProfiles: [ProvisioningProfileInfo] = [],
        allLocalProfiles: [ProvisioningProfileInfo] = [],
        signingIdentities: [SigningIdentityInfo] = [],
        matchedXcodeTeam: XcodeDeveloperTeamInfo? = nil,
        xcodeDeveloperTeams: [XcodeDeveloperTeamInfo] = [],
        discoveredP8Paths: [String] = [],
        availablePackagingTypes: [PackagingTypeAvailability] = [],
        readinessReport: BuildReadinessReport = BuildReadinessReport(),
        diagnostics: [String] = [],
        activeScheme: String = "",
        activeConfiguration: String = "",
        appTargetName: String = "",
        extensionTargets: [AppExtensionTargetInfo] = [],
        availableContainers: [ProjectContainerCandidate] = [],
        usesGeneratedInfoPlist: Bool = false,
        versionStorageSource: String = "",
        projectGeneratorKind: String? = nil,
        supportedPlatforms: String = "",
        sdkRoot: String = "",
        detectedCrashSDKs: [DSYMUploadPlatform] = [],
        discoveredGoogleServicePlistPath: String? = nil,
        discoveredFirebaseUploadSymbolsPath: String? = nil,
        debugInformationFormat: String = ""
    ) {
        self.scannedAt = scannedAt
        self.projectRootPath = projectRootPath
        self.iosProjectDirectory = iosProjectDirectory
        self.workspacePath = workspacePath
        self.xcodeprojPath = xcodeprojPath
        self.projectName = projectName
        self.displayName = displayName
        self.bundleIdentifier = bundleIdentifier
        self.marketingVersion = marketingVersion
        self.buildNumber = buildNumber
        self.deploymentTarget = deploymentTarget
        self.swiftVersion = swiftVersion
        self.developmentTeam = developmentTeam
        self.codeSignStyle = codeSignStyle
        self.codeSignIdentity = codeSignIdentity
        self.provisioningProfileSpecifier = provisioningProfileSpecifier
        self.primarySchemes = primarySchemes
        self.allSchemes = allSchemes
        self.configurations = configurations
        self.targets = targets
        self.appIconPath = appIconPath
        self.dependencyStatus = dependencyStatus
        self.gitInfo = gitInfo
        self.infoPlist = infoPlist
        self.entitlements = entitlements
        self.matchedProfiles = matchedProfiles
        self.allLocalProfiles = allLocalProfiles
        self.signingIdentities = signingIdentities
        self.matchedXcodeTeam = matchedXcodeTeam
        self.xcodeDeveloperTeams = xcodeDeveloperTeams
        self.discoveredP8Paths = discoveredP8Paths
        self.availablePackagingTypes = availablePackagingTypes
        self.readinessReport = readinessReport
        self.diagnostics = diagnostics
        self.activeScheme = activeScheme
        self.activeConfiguration = activeConfiguration
        self.appTargetName = appTargetName
        self.extensionTargets = extensionTargets
        self.availableContainers = availableContainers
        self.usesGeneratedInfoPlist = usesGeneratedInfoPlist
        self.versionStorageSource = versionStorageSource
        self.projectGeneratorKind = projectGeneratorKind
        self.supportedPlatforms = supportedPlatforms
        self.sdkRoot = sdkRoot
        self.detectedCrashSDKs = detectedCrashSDKs
        self.discoveredGoogleServicePlistPath = discoveredGoogleServicePlistPath
        self.discoveredFirebaseUploadSymbolsPath = discoveredFirebaseUploadSymbolsPath
        self.debugInformationFormat = debugInformationFormat
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        scannedAt = try c.decodeIfPresent(Date.self, forKey: .scannedAt) ?? Date()
        projectRootPath = try c.decode(String.self, forKey: .projectRootPath)
        iosProjectDirectory = try c.decodeIfPresent(String.self, forKey: .iosProjectDirectory) ?? projectRootPath
        workspacePath = try c.decodeIfPresent(String.self, forKey: .workspacePath)
        xcodeprojPath = try c.decodeIfPresent(String.self, forKey: .xcodeprojPath)
        projectName = try c.decodeIfPresent(String.self, forKey: .projectName) ?? ""
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        bundleIdentifier = try c.decodeIfPresent(String.self, forKey: .bundleIdentifier) ?? ""
        marketingVersion = try c.decodeIfPresent(String.self, forKey: .marketingVersion) ?? ""
        buildNumber = try c.decodeIfPresent(String.self, forKey: .buildNumber) ?? ""
        deploymentTarget = try c.decodeIfPresent(String.self, forKey: .deploymentTarget) ?? ""
        swiftVersion = try c.decodeIfPresent(String.self, forKey: .swiftVersion) ?? ""
        developmentTeam = try c.decodeIfPresent(String.self, forKey: .developmentTeam) ?? ""
        codeSignStyle = try c.decodeIfPresent(String.self, forKey: .codeSignStyle) ?? "Automatic"
        codeSignIdentity = try c.decodeIfPresent(String.self, forKey: .codeSignIdentity) ?? ""
        provisioningProfileSpecifier = try c.decodeIfPresent(String.self, forKey: .provisioningProfileSpecifier) ?? ""
        primarySchemes = try c.decodeIfPresent([String].self, forKey: .primarySchemes) ?? []
        allSchemes = try c.decodeIfPresent([String].self, forKey: .allSchemes) ?? []
        configurations = try c.decodeIfPresent([String].self, forKey: .configurations) ?? []
        targets = try c.decodeIfPresent([String].self, forKey: .targets) ?? []
        appIconPath = try c.decodeIfPresent(String.self, forKey: .appIconPath)
        dependencyStatus = try c.decodeIfPresent(DependencyStatus.self, forKey: .dependencyStatus) ?? DependencyStatus()
        gitInfo = try c.decodeIfPresent(GitRepositoryInfo.self, forKey: .gitInfo) ?? GitRepositoryInfo()
        infoPlist = try c.decodeIfPresent(InfoPlistSummary.self, forKey: .infoPlist) ?? InfoPlistSummary()
        entitlements = try c.decodeIfPresent(EntitlementSummary.self, forKey: .entitlements) ?? EntitlementSummary()
        matchedProfiles = try c.decodeIfPresent([ProvisioningProfileInfo].self, forKey: .matchedProfiles) ?? []
        allLocalProfiles = try c.decodeIfPresent([ProvisioningProfileInfo].self, forKey: .allLocalProfiles) ?? []
        signingIdentities = try c.decodeIfPresent([SigningIdentityInfo].self, forKey: .signingIdentities) ?? []
        matchedXcodeTeam = try c.decodeIfPresent(XcodeDeveloperTeamInfo.self, forKey: .matchedXcodeTeam)
        xcodeDeveloperTeams = try c.decodeIfPresent([XcodeDeveloperTeamInfo].self, forKey: .xcodeDeveloperTeams) ?? []
        discoveredP8Paths = try c.decodeIfPresent([String].self, forKey: .discoveredP8Paths) ?? []
        availablePackagingTypes = try c.decodeIfPresent([PackagingTypeAvailability].self, forKey: .availablePackagingTypes) ?? []
        readinessReport = try c.decodeIfPresent(BuildReadinessReport.self, forKey: .readinessReport) ?? BuildReadinessReport()
        diagnostics = try c.decodeIfPresent([String].self, forKey: .diagnostics) ?? []
        activeScheme = try c.decodeIfPresent(String.self, forKey: .activeScheme) ?? ""
        activeConfiguration = try c.decodeIfPresent(String.self, forKey: .activeConfiguration) ?? ""
        appTargetName = try c.decodeIfPresent(String.self, forKey: .appTargetName) ?? ""
        extensionTargets = try c.decodeIfPresent([AppExtensionTargetInfo].self, forKey: .extensionTargets) ?? []
        availableContainers = try c.decodeIfPresent([ProjectContainerCandidate].self, forKey: .availableContainers) ?? []
        usesGeneratedInfoPlist = try c.decodeIfPresent(Bool.self, forKey: .usesGeneratedInfoPlist) ?? false
        versionStorageSource = try c.decodeIfPresent(String.self, forKey: .versionStorageSource) ?? ""
        projectGeneratorKind = try c.decodeIfPresent(String.self, forKey: .projectGeneratorKind)
        supportedPlatforms = try c.decodeIfPresent(String.self, forKey: .supportedPlatforms) ?? ""
        sdkRoot = try c.decodeIfPresent(String.self, forKey: .sdkRoot) ?? ""
        detectedCrashSDKs = try c.decodeIfPresent([DSYMUploadPlatform].self, forKey: .detectedCrashSDKs) ?? []
        discoveredGoogleServicePlistPath = try c.decodeIfPresent(String.self, forKey: .discoveredGoogleServicePlistPath)
        discoveredFirebaseUploadSymbolsPath = try c.decodeIfPresent(String.self, forKey: .discoveredFirebaseUploadSymbolsPath)
        debugInformationFormat = try c.decodeIfPresent(String.self, forKey: .debugInformationFormat) ?? ""
    }

    /// 持久化编码时剔除全机共享的描述文件、证书与团队全量副本，避免多工程在 state.json 中重复膨胀；
    /// 运行时由 AppStore 统一按代次从全局签名资产快照原子回填，init(from:) 保持对旧版字段 100% 兼容。
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(scannedAt, forKey: .scannedAt)
        try c.encode(projectRootPath, forKey: .projectRootPath)
        try c.encode(iosProjectDirectory, forKey: .iosProjectDirectory)
        try c.encodeIfPresent(workspacePath, forKey: .workspacePath)
        try c.encodeIfPresent(xcodeprojPath, forKey: .xcodeprojPath)
        try c.encode(projectName, forKey: .projectName)
        try c.encode(displayName, forKey: .displayName)
        try c.encode(bundleIdentifier, forKey: .bundleIdentifier)
        try c.encode(marketingVersion, forKey: .marketingVersion)
        try c.encode(buildNumber, forKey: .buildNumber)
        try c.encode(deploymentTarget, forKey: .deploymentTarget)
        try c.encode(swiftVersion, forKey: .swiftVersion)
        try c.encode(developmentTeam, forKey: .developmentTeam)
        try c.encode(codeSignStyle, forKey: .codeSignStyle)
        try c.encode(codeSignIdentity, forKey: .codeSignIdentity)
        try c.encode(provisioningProfileSpecifier, forKey: .provisioningProfileSpecifier)
        try c.encode(primarySchemes, forKey: .primarySchemes)
        try c.encode(allSchemes, forKey: .allSchemes)
        try c.encode(configurations, forKey: .configurations)
        try c.encode(targets, forKey: .targets)
        try c.encodeIfPresent(appIconPath, forKey: .appIconPath)
        try c.encode(dependencyStatus, forKey: .dependencyStatus)
        try c.encode(gitInfo, forKey: .gitInfo)
        try c.encode(infoPlist, forKey: .infoPlist)
        try c.encode(entitlements, forKey: .entitlements)
        try c.encode(matchedProfiles.map(\.withoutUDIDs), forKey: .matchedProfiles)
        try c.encodeIfPresent(matchedXcodeTeam, forKey: .matchedXcodeTeam)
        try c.encode(discoveredP8Paths, forKey: .discoveredP8Paths)
        try c.encode(availablePackagingTypes, forKey: .availablePackagingTypes)
        try c.encode(readinessReport, forKey: .readinessReport)
        try c.encode(diagnostics, forKey: .diagnostics)
        try c.encode(activeScheme, forKey: .activeScheme)
        try c.encode(activeConfiguration, forKey: .activeConfiguration)
        try c.encode(appTargetName, forKey: .appTargetName)
        try c.encode(extensionTargets, forKey: .extensionTargets)
        try c.encode(availableContainers, forKey: .availableContainers)
        try c.encode(usesGeneratedInfoPlist, forKey: .usesGeneratedInfoPlist)
        try c.encode(versionStorageSource, forKey: .versionStorageSource)
        try c.encodeIfPresent(projectGeneratorKind, forKey: .projectGeneratorKind)
        try c.encode(supportedPlatforms, forKey: .supportedPlatforms)
        try c.encode(sdkRoot, forKey: .sdkRoot)
        try c.encode(detectedCrashSDKs, forKey: .detectedCrashSDKs)
        try c.encodeIfPresent(discoveredGoogleServicePlistPath, forKey: .discoveredGoogleServicePlistPath)
        try c.encodeIfPresent(discoveredFirebaseUploadSymbolsPath, forKey: .discoveredFirebaseUploadSymbolsPath)
        try c.encode(debugInformationFormat, forKey: .debugInformationFormat)
    }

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

// MARK: - 数据源级签名资产三态加载与聚合状态模型

/// 单个本地签名数据源的确定性加载结果：严格区分「正常未配置空集」、「部分解析失败」与「读取/命令/全部解析失败」。
nonisolated enum SigningAssetLoadOutcome<Item: Sendable>: Sendable {
    case loaded(items: [Item], partialFailures: Int)
    case sourceMissing
    case failed(reason: String)

    /// 规范化构造：当候选文件全部解析失败（items 为空且 partialFailures > 0）时强制归为 `.failed`，严禁视作合法空集。
    static func normalized(items: [Item], partialFailures: Int, allFailedReason: String) -> Self {
        if items.isEmpty && partialFailures > 0 {
            return .failed(reason: allFailedReason)
        }
        return .loaded(items: items, partialFailures: max(0, partialFailures))
    }

    var items: [Item] {
        switch self {
        case .loaded(let items, _): return items
        case .sourceMissing, .failed: return []
        }
    }

    var partialFailures: Int {
        switch self {
        case .loaded(_, let count): return count
        case .sourceMissing, .failed: return 0
        }
    }

    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }

    var hasPartialFailures: Bool {
        partialFailures > 0
    }

    /// 任一失败或存在部分解析失败均视为降级态（禁止据此自动替换或清空已有显式手动签名配置）。
    var isDegraded: Bool {
        isFailed || hasPartialFailures
    }

    var failureReason: String? {
        switch self {
        case .failed(let reason):
            return reason
        case .loaded(_, let count) where count > 0:
            return "存在 \(count) 项签名资产解析失败"
        default:
            return nil
        }
    }
}

/// 全局签名资产的聚合加载状态（与单源 `SigningAssetLoadOutcome` 分离建模）。
nonisolated enum SigningAssetsLoadState: Equatable, Sendable {
    case unloaded
    case loading
    case ready
    case degraded(String)

    var isPending: Bool {
        self == .unloaded || self == .loading
    }

    var isDegraded: Bool {
        if case .degraded = self { return true }
        return false
    }
}

/// 一次全局签名资产刷新拉取到的三源原子快照。
nonisolated struct SigningAssetLoadSnapshot: Sendable {
    var profiles: SigningAssetLoadOutcome<ProvisioningProfileInfo>
    var identities: SigningAssetLoadOutcome<SigningIdentityInfo>
    var teams: SigningAssetLoadOutcome<XcodeDeveloperTeamInfo>

    static let emptyMissing = SigningAssetLoadSnapshot(
        profiles: .sourceMissing,
        identities: .sourceMissing,
        teams: .sourceMissing
    )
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
    var selectedEmailIDs: [UUID] = []
    var selectedDSYMUploadIDs: [UUID] = []
    // v1.2.0 升级为「发版配方（Release Lane）」增强属性
    var environmentTag: ReleaseEnvironmentTag = .none
    var buildIncrementStrategy: BuildIncrementStrategy = .none
    var customXcodeDeveloperDir: String = ""
    var extraXcodebuildArgs: String = ""
    var flutterFlavor: String = ""
    var flutterDartDefineFile: String = ""
    var flutterObfuscate: Bool = false
    var iconBadge: BuildIconBadgeConfig = BuildIconBadgeConfig()
    var derivedDataPolicy: BuildDerivedDataPolicy?
    var runUnitTestsBeforeBuild: Bool = false

    enum CodingKeys: String, CodingKey {
        case id, name, packagingType, scheme, configuration, signingMode, derivedDataPolicy
        case fastPackForDev, cleanBeforeBuild, autoIncrementBuild, namingRule
        case selectedDistributionID, selectedBotIDs, selectedEmailIDs, selectedDSYMUploadIDs
        case environmentTag, buildIncrementStrategy, customXcodeDeveloperDir, extraXcodebuildArgs
        case flutterFlavor, flutterDartDefineFile, flutterObfuscate, iconBadge, runUnitTestsBeforeBuild
    }

    init(
        id: UUID = UUID(),
        name: String,
        packagingType: PackagingType,
        scheme: String,
        configuration: String,
        signingMode: SigningMode,
        fastPackForDev: Bool,
        cleanBeforeBuild: Bool,
        autoIncrementBuild: Bool,
        namingRule: IPANamingRule,
        selectedDistributionID: UUID?,
        selectedBotIDs: [UUID],
        selectedEmailIDs: [UUID] = [],
        selectedDSYMUploadIDs: [UUID] = [],
        environmentTag: ReleaseEnvironmentTag = .none,
        buildIncrementStrategy: BuildIncrementStrategy? = nil,
        customXcodeDeveloperDir: String = "",
        extraXcodebuildArgs: String = "",
        flutterFlavor: String = "",
        flutterDartDefineFile: String = "",
        flutterObfuscate: Bool = false,
        iconBadge: BuildIconBadgeConfig = BuildIconBadgeConfig(),
        derivedDataPolicy: BuildDerivedDataPolicy? = nil,
        runUnitTestsBeforeBuild: Bool = false
    ) {
        self.id = id
        self.name = name
        self.packagingType = packagingType
        self.scheme = scheme
        self.configuration = configuration
        self.signingMode = signingMode
        self.fastPackForDev = fastPackForDev
        self.cleanBeforeBuild = cleanBeforeBuild
        self.autoIncrementBuild = autoIncrementBuild
        self.namingRule = namingRule
        self.selectedDistributionID = selectedDistributionID
        self.selectedBotIDs = selectedBotIDs
        self.selectedEmailIDs = selectedEmailIDs
        self.selectedDSYMUploadIDs = selectedDSYMUploadIDs
        self.environmentTag = environmentTag
        self.buildIncrementStrategy = buildIncrementStrategy ?? (autoIncrementBuild ? .injectOnly : .none)
        self.customXcodeDeveloperDir = customXcodeDeveloperDir
        self.extraXcodebuildArgs = extraXcodebuildArgs
        self.flutterFlavor = flutterFlavor
        self.flutterDartDefineFile = flutterDartDefineFile
        self.flutterObfuscate = flutterObfuscate
        self.iconBadge = iconBadge
        self.derivedDataPolicy = derivedDataPolicy
        self.runUnitTestsBeforeBuild = runUnitTestsBeforeBuild
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        packagingType = try c.decode(PackagingType.self, forKey: .packagingType)
        scheme = try c.decode(String.self, forKey: .scheme)
        configuration = try c.decode(String.self, forKey: .configuration)
        signingMode = try c.decode(SigningMode.self, forKey: .signingMode)
        fastPackForDev = try c.decode(Bool.self, forKey: .fastPackForDev)
        cleanBeforeBuild = try c.decode(Bool.self, forKey: .cleanBeforeBuild)
        autoIncrementBuild = try c.decode(Bool.self, forKey: .autoIncrementBuild)
        namingRule = try c.decode(IPANamingRule.self, forKey: .namingRule)
        selectedDistributionID = try c.decodeIfPresent(UUID.self, forKey: .selectedDistributionID)
        selectedBotIDs = try c.decodeIfPresent([UUID].self, forKey: .selectedBotIDs) ?? []
        selectedEmailIDs = try c.decodeIfPresent([UUID].self, forKey: .selectedEmailIDs) ?? []
        selectedDSYMUploadIDs = try c.decodeIfPresent([UUID].self, forKey: .selectedDSYMUploadIDs) ?? []
        environmentTag = try c.decodeIfPresent(ReleaseEnvironmentTag.self, forKey: .environmentTag) ?? .none
        if let decodedStrategy = try c.decodeIfPresent(BuildIncrementStrategy.self, forKey: .buildIncrementStrategy) {
            buildIncrementStrategy = decodedStrategy
        } else {
            buildIncrementStrategy = autoIncrementBuild ? .writeToSource : .none
        }
        customXcodeDeveloperDir = try c.decodeIfPresent(String.self, forKey: .customXcodeDeveloperDir) ?? ""
        extraXcodebuildArgs = try c.decodeIfPresent(String.self, forKey: .extraXcodebuildArgs) ?? ""
        flutterFlavor = try c.decodeIfPresent(String.self, forKey: .flutterFlavor) ?? ""
        flutterDartDefineFile = try c.decodeIfPresent(String.self, forKey: .flutterDartDefineFile) ?? ""
        flutterObfuscate = try c.decodeIfPresent(Bool.self, forKey: .flutterObfuscate) ?? false
        iconBadge = try c.decodeIfPresent(BuildIconBadgeConfig.self, forKey: .iconBadge) ?? BuildIconBadgeConfig()
        derivedDataPolicy = try c.decodeIfPresent(BuildDerivedDataPolicy.self, forKey: .derivedDataPolicy)
        runUnitTestsBeforeBuild = try c.decodeIfPresent(Bool.self, forKey: .runUnitTestsBeforeBuild) ?? false
    }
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
    /// 多工程容器仓库中用户指定的主构建容器（.xcworkspace 或 .xcodeproj 路径，空字符串表示自动识别）
    var preferredContainerPath: String = ""
    /// 手动签名模式下各 App Extension（Widget / 推送扩展等）对应的描述文件映射：[extensionBundleID: profileUUID]
    var extensionManualProfileUUIDs: [String: String] = [:]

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
    // 邮件通知支持多选（可同时发给内部测试邮箱组与外部验收邮箱组）
    var selectedEmailIDs: [UUID] = []
    // dSYM 符号表上传渠道支持多选（与 IPA 云端分发完全解耦，仅本地打包时亦可上传）
    var selectedDSYMUploadIDs: [UUID] = []
    // 快捷打包方案列表
    var presets: [BuildPreset] = []
    /// 侧边栏置顶常用工程
    var isPinned: Bool = false
    /// 上次成功打包时的 Git Commit 短哈希（用于智能生成增量更新说明）
    var lastBuiltCommitHash: String = ""

    // v1.2.0 工程级增强字段（全量向下兼容 decodeIfPresent）
    var workbenchMode: BuildWorkbenchMode = .expert
    var environmentTag: ReleaseEnvironmentTag = .none
    var buildIncrementStrategy: BuildIncrementStrategy = .none
    var preferredXcodeDeveloperDir: String = ""
    var iconBadge: BuildIconBadgeConfig = BuildIconBadgeConfig()
    var flutterFlavor: String = ""
    var flutterDartDefineFile: String = ""
    var flutterObfuscate: Bool = false
    var runUnitTestsBeforeBuild: Bool = false
    var useIsolatedSPMCache: Bool = false
    var derivedDataPolicy: BuildDerivedDataPolicy = .persistentIsolated
    var deepLinkTemplates: [ProjectDeepLinkTemplate] = []
    var preSubmissionChecklistIDs: [String] = []

    // 工程级归档与调试扩展字段（全量向下兼容 decodeIfPresent）
    /// 保留最近 1 份 .xcarchive 供 15 秒换渠道极速再导出（默认关闭防占盘）
    var retainLatestXCArchive: Bool = false
    /// 自愈引擎记住的工程级非破坏脚本沙盒覆写偏好（仅编译命令行传参，不修改源码）
    var injectDisableUserScriptSandboxing: Bool = false
    /// 抓包联调工作台「仅当前工程」自定义关注域名列表
    var customCaptureDomains: [String] = []
    /// R3.1 编完即装 + 聚焦抓包（默认关闭，仅由用户按工程显式勾选；TestFlight 永远禁用）
    var postBuildAutoInstallEnabled: Bool = false
    var postBuildAutoInstallDeviceID: String = ""
    var postBuildFocusNetworkCapture: Bool = false

    var displayTitle: String {
        lastScan?.effectiveDisplayName ?? URL(fileURLWithPath: rootPath).lastPathComponent
    }

    enum CodingKeys: String, CodingKey {
        case id, rootPath, addedAt, lastScan
        case selectedScheme, selectedConfiguration, selectedPackagingType
        case signingMode, manualSigningIdentityName, manualProfileUUID, manualTeamID
        case preferredContainerPath, extensionManualProfileUUIDs
        case fastPackForDev, cleanBeforeBuild, autoIncrementBuild, namingRule
        case extraXcodebuildArgs, preBuildScript, postBuildScript, allowProvisioningUpdates, exportIncludeSymbols
        case selectedDistributionID, selectedDistributionIDs, selectedBotIDs, selectedEmailIDs, selectedDSYMUploadIDs, presets
        case isPinned, lastBuiltCommitHash
        case workbenchMode, environmentTag, buildIncrementStrategy, preferredXcodeDeveloperDir, iconBadge
        case flutterFlavor, flutterDartDefineFile, flutterObfuscate, runUnitTestsBeforeBuild, useIsolatedSPMCache, derivedDataPolicy
        case deepLinkTemplates, preSubmissionChecklistIDs
        case retainLatestXCArchive, injectDisableUserScriptSandboxing, customCaptureDomains
        case postBuildAutoInstallEnabled, postBuildAutoInstallDeviceID, postBuildFocusNetworkCapture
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
        preferredContainerPath = try c.decodeIfPresent(String.self, forKey: .preferredContainerPath) ?? ""
        extensionManualProfileUUIDs = try c.decodeIfPresent([String: String].self, forKey: .extensionManualProfileUUIDs) ?? [:]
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
        selectedEmailIDs = try c.decodeIfPresent([UUID].self, forKey: .selectedEmailIDs) ?? []
        selectedDSYMUploadIDs = try c.decodeIfPresent([UUID].self, forKey: .selectedDSYMUploadIDs) ?? []
        presets = try c.decodeIfPresent([BuildPreset].self, forKey: .presets) ?? []
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        lastBuiltCommitHash = try c.decodeIfPresent(String.self, forKey: .lastBuiltCommitHash) ?? ""
        workbenchMode = try c.decodeIfPresent(BuildWorkbenchMode.self, forKey: .workbenchMode) ?? .expert
        environmentTag = try c.decodeIfPresent(ReleaseEnvironmentTag.self, forKey: .environmentTag) ?? .none
        if let decodedStrategy = try c.decodeIfPresent(BuildIncrementStrategy.self, forKey: .buildIncrementStrategy) {
            buildIncrementStrategy = decodedStrategy
        } else {
            buildIncrementStrategy = autoIncrementBuild ? .writeToSource : .none
        }
        preferredXcodeDeveloperDir = try c.decodeIfPresent(String.self, forKey: .preferredXcodeDeveloperDir) ?? ""
        iconBadge = try c.decodeIfPresent(BuildIconBadgeConfig.self, forKey: .iconBadge) ?? BuildIconBadgeConfig()
        flutterFlavor = try c.decodeIfPresent(String.self, forKey: .flutterFlavor) ?? ""
        flutterDartDefineFile = try c.decodeIfPresent(String.self, forKey: .flutterDartDefineFile) ?? ""
        flutterObfuscate = try c.decodeIfPresent(Bool.self, forKey: .flutterObfuscate) ?? false
        runUnitTestsBeforeBuild = try c.decodeIfPresent(Bool.self, forKey: .runUnitTestsBeforeBuild) ?? false
        useIsolatedSPMCache = try c.decodeIfPresent(Bool.self, forKey: .useIsolatedSPMCache) ?? false
        derivedDataPolicy = try c.decodeIfPresent(BuildDerivedDataPolicy.self, forKey: .derivedDataPolicy) ?? .legacyUnset
        deepLinkTemplates = try c.decodeIfPresent([ProjectDeepLinkTemplate].self, forKey: .deepLinkTemplates) ?? []
        preSubmissionChecklistIDs = try c.decodeIfPresent([String].self, forKey: .preSubmissionChecklistIDs) ?? []
        retainLatestXCArchive = try c.decodeIfPresent(Bool.self, forKey: .retainLatestXCArchive) ?? false
        injectDisableUserScriptSandboxing = try c.decodeIfPresent(Bool.self, forKey: .injectDisableUserScriptSandboxing) ?? false
        customCaptureDomains = try c.decodeIfPresent([String].self, forKey: .customCaptureDomains) ?? []
        postBuildAutoInstallEnabled = try c.decodeIfPresent(Bool.self, forKey: .postBuildAutoInstallEnabled) ?? false
        postBuildAutoInstallDeviceID = try c.decodeIfPresent(String.self, forKey: .postBuildAutoInstallDeviceID) ?? ""
        postBuildFocusNetworkCapture = try c.decodeIfPresent(Bool.self, forKey: .postBuildFocusNetworkCapture) ?? false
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
        try c.encode(preferredContainerPath, forKey: .preferredContainerPath)
        try c.encode(extensionManualProfileUUIDs, forKey: .extensionManualProfileUUIDs)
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
        try c.encode(selectedEmailIDs, forKey: .selectedEmailIDs)
        try c.encode(selectedDSYMUploadIDs, forKey: .selectedDSYMUploadIDs)
        try c.encode(presets, forKey: .presets)
        try c.encode(isPinned, forKey: .isPinned)
        try c.encode(lastBuiltCommitHash, forKey: .lastBuiltCommitHash)
        try c.encode(workbenchMode, forKey: .workbenchMode)
        try c.encode(environmentTag, forKey: .environmentTag)
        try c.encode(buildIncrementStrategy, forKey: .buildIncrementStrategy)
        try c.encode(preferredXcodeDeveloperDir, forKey: .preferredXcodeDeveloperDir)
        try c.encode(iconBadge, forKey: .iconBadge)
        try c.encode(flutterFlavor, forKey: .flutterFlavor)
        try c.encode(flutterDartDefineFile, forKey: .flutterDartDefineFile)
        try c.encode(flutterObfuscate, forKey: .flutterObfuscate)
        try c.encode(runUnitTestsBeforeBuild, forKey: .runUnitTestsBeforeBuild)
        try c.encode(useIsolatedSPMCache, forKey: .useIsolatedSPMCache)
        try c.encode(derivedDataPolicy, forKey: .derivedDataPolicy)
        try c.encode(deepLinkTemplates, forKey: .deepLinkTemplates)
        try c.encode(preSubmissionChecklistIDs, forKey: .preSubmissionChecklistIDs)
        try c.encode(retainLatestXCArchive, forKey: .retainLatestXCArchive)
        try c.encode(injectDisableUserScriptSandboxing, forKey: .injectDisableUserScriptSandboxing)
        try c.encode(customCaptureDomains, forKey: .customCaptureDomains)
        try c.encode(postBuildAutoInstallEnabled, forKey: .postBuildAutoInstallEnabled)
        try c.encode(postBuildAutoInstallDeviceID, forKey: .postBuildAutoInstallDeviceID)
        try c.encode(postBuildFocusNetworkCapture, forKey: .postBuildFocusNetworkCapture)
    }
}

/// 工程级 DerivedData 隔离策略（三态全量向下兼容）：
/// - `persistentIsolated`：新导入工程默认值，使用受管 `~/Library/Caches/IPABuilder/` 分区与独立 `SourcePackages` 租约，零 Xcode IDE 锁冲突；
/// - `legacyUnset`：旧版升级默认沿用 Xcode 默认路径（避免老工程升级后首次冷编占盘），确认占锁重试成功后自动记忆为持久化隔离；
/// - `explicitlyDisabled`：用户显式关闭，任何场景均尊重用户选择不自动转持久化。
nonisolated enum BuildDerivedDataPolicy: String, Codable, CaseIterable, Identifiable, Sendable {
    case persistentIsolated = "persistentIsolated"
    case legacyUnset = "legacyUnset"
    case explicitlyDisabled = "explicitlyDisabled"

    var id: String { rawValue }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? Self.persistentIsolated.rawValue
        self = BuildDerivedDataPolicy(rawValue: raw) ?? .persistentIsolated
    }

    var title: String {
        switch self {
        case .persistentIsolated: return "持久化隔离缓存（推荐）"
        case .legacyUnset: return "沿用 Xcode 默认路径"
        case .explicitlyDisabled: return "显式关闭隔离缓存"
        }
    }

    var shortSubtitle: String {
        switch self {
        case .persistentIsolated: return "工程专属 DerivedData 分区与独立 SwiftPM 缓存，与 Xcode IDE 零占锁冲突"
        case .legacyUnset: return "沿用旧版默认路径；确认与 Xcode 撞锁重试成功后自动切为持久化隔离"
        case .explicitlyDisabled: return "尊重显式关闭设置，遇锁仅做一次性临时兜底且绝不自动改写策略"
        }
    }
}

nonisolated struct ToolchainEnvironmentInfo: Codable, Sendable, Hashable {
    var xcodeVersion: String = "检测中..."
    var xcodePath: String = ""
    var installedXcodes: [InstalledXcodeInfo] = []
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
