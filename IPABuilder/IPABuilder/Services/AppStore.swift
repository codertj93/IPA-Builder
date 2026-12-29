import Foundation
import SwiftUI
import Observation
import AppKit
import UniformTypeIdentifiers
import OSLog

/// 仅在用户确认期间持有发送目标，不把凭据复制到历史记录或界面文案。
struct NotificationResendPlan: Identifiable, Equatable {
    let record: BuildRecord
    let delivery: DistributionOutcome
    let bots: [BotConfig]
    let emails: [EmailNotificationConfig]
    var id: UUID { record.id }
    var summary: String {
        let groups = bots.map { "群机器人 · " + $0.name }
        let lists = emails.map { "邮件 · \($0.name)（收件 \($0.parsedRecipients.count)，抄送 \($0.parsedCCRecipients.count)）" }
        return (["交付 \(delivery.profileName) · \(delivery.id)"] + groups + lists).joined(separator: "\n")
    }
}

enum WorkspaceTab: String, CaseIterable, Identifiable {
    case overview
    case build
    case history
    case ipaInspector
    case devices
    case networkDebugger
    case signingAssets
    case distribute
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "工程概览"
        case .build: return "打包与日志"
        case .history: return "产物与历史"
        case .ipaInspector: return "IPA 体检仪"
        case .devices: return "真机工作台"
        case .networkDebugger: return "网络抓包"
        case .signingAssets: return "证书与描述文件"
        case .distribute: return "分发与通知"
        case .settings: return "环境与设置"
        }
    }

    var iconName: String {
        switch self {
        case .overview: return "doc.text.magnifyingglass"
        case .build: return "shippingbox.fill"
        case .history: return "archivebox.fill"
        case .ipaInspector: return "magnifyingglass.circle.fill"
        case .devices: return "iphone"
        case .networkDebugger: return "antenna.radiowaves.left.and.right"
        case .signingAssets: return "checkmark.seal.fill"
        case .distribute: return "paperplane.fill"
        case .settings: return "gearshape.fill"
        }
    }

    static var projectTabs: [WorkspaceTab] { [.overview, .build, .history] }
    static var toolTabs: [WorkspaceTab] { [.ipaInspector, .devices, .networkDebugger] }
    static var configTabs: [WorkspaceTab] { [.signingAssets, .distribute, .settings] }
    static var globalTabs: [WorkspaceTab] { toolTabs + configTabs }
}

nonisolated struct NavigationRoute: Equatable, Hashable, Sendable {
    var tab: WorkspaceTab
    var projectID: UUID?
}

nonisolated struct PersistedState: Codable, Sendable {
    var projects: [IOSProjectRecord] = []
    var distributionProfiles: [DistributionProfile] = []
    var botConfigs: [BotConfig] = []
    var emailConfigs: [EmailNotificationConfig] = []
    var dsymUploadConfigs: [DSYMUploadConfig] = []
    var deliveryState = DeliveryState()
    var buildHistory: [BuildRecord] = []
    var themeMode: AppThemeMode = .system
    var accentPalette: AppAccentPalette = .oceanBlue
    var backdropStyle: AppBackdropStyle = .studioObsidian
    var glassIntensity: AppGlassIntensity = .airy
    var customBackdropPath: String? = nil
    var animateBackdrop: Bool = true
    var showMenuBarExtra: Bool = true
    var networkMockRules: [NetworkMockRule] = []
    var networkMapRemoteRules: [NetworkMapRemoteRule] = []
    var networkBreakpointRules: [NetworkBreakpointRule] = []
    var networkBypassDomains: [String] = []
    var networkPinnedDomains: [String] = []
    var networkMutedDomains: [String] = []
    /// 用户主动在侧边栏隐藏的辅助工具页签 rawValue（仅允许隐藏 toolTabs，绝不禁用快捷键/⌘K 直达）
    var hiddenSidebarTabRawValues: [String] = []
    /// 显式标记本状态是否预期存在加密保险箱（`false` 表示已清空全部凭据，即使旧保险箱文件清理失败也不得误恢复；`nil` 为旧版兼容）
    var expectsSecretsVault: Bool? = nil
    /// 状态文件与加密保险箱的不可变配对版本号，用于跨代中断恢复时校验版本一致性
    var secretsVaultRevision: String? = nil

    enum CodingKeys: String, CodingKey, CaseIterable {
        case deliveryState, projects, distributionProfiles, botConfigs, emailConfigs, dsymUploadConfigs, buildHistory, themeMode, accentPalette
        case backdropStyle, glassIntensity, customBackdropPath, animateBackdrop, showMenuBarExtra
        case networkMockRules, networkMapRemoteRules, networkBreakpointRules, networkBypassDomains, networkPinnedDomains, networkMutedDomains
        case hiddenSidebarTabRawValues
        case expectsSecretsVault, secretsVaultRevision
    }

    private struct DynamicCodingKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(
        projects: [IOSProjectRecord] = [],
        distributionProfiles: [DistributionProfile] = [],
        botConfigs: [BotConfig] = [],
        emailConfigs: [EmailNotificationConfig] = [],
        dsymUploadConfigs: [DSYMUploadConfig] = [],
        deliveryState: DeliveryState = DeliveryState(),
        buildHistory: [BuildRecord] = [],
        themeMode: AppThemeMode = .system,
        accentPalette: AppAccentPalette = .oceanBlue,
        backdropStyle: AppBackdropStyle = .studioObsidian,
        glassIntensity: AppGlassIntensity = .airy,
        customBackdropPath: String? = nil,
        animateBackdrop: Bool = true,
        showMenuBarExtra: Bool = true,
        networkMockRules: [NetworkMockRule] = [],
        networkMapRemoteRules: [NetworkMapRemoteRule] = [],
        networkBreakpointRules: [NetworkBreakpointRule] = [],
        networkBypassDomains: [String] = [],
        networkPinnedDomains: [String] = [],
        networkMutedDomains: [String] = [],
        hiddenSidebarTabRawValues: [String] = [],
        expectsSecretsVault: Bool? = nil,
        secretsVaultRevision: String? = nil
    ) {
        self.projects = projects
        self.distributionProfiles = distributionProfiles
        self.botConfigs = botConfigs
        self.emailConfigs = emailConfigs
        self.dsymUploadConfigs = dsymUploadConfigs
        self.deliveryState = deliveryState
        self.buildHistory = buildHistory
        self.themeMode = themeMode
        self.accentPalette = accentPalette
        self.backdropStyle = backdropStyle
        self.glassIntensity = glassIntensity
        self.customBackdropPath = customBackdropPath
        self.animateBackdrop = animateBackdrop
        self.showMenuBarExtra = showMenuBarExtra
        self.networkMockRules = networkMockRules
        self.networkMapRemoteRules = networkMapRemoteRules
        self.networkBreakpointRules = networkBreakpointRules
        self.networkBypassDomains = networkBypassDomains
        self.networkPinnedDomains = networkPinnedDomains
        self.networkMutedDomains = networkMutedDomains
        self.hiddenSidebarTabRawValues = hiddenSidebarTabRawValues
        self.expectsSecretsVault = expectsSecretsVault
        self.secretsVaultRevision = secretsVaultRevision
    }

    init(from decoder: Decoder) throws {
        // 严格校验顶层未知键与未来高版本 schema：绝不将不认识的未来配置静默当作空旧配置或写回丢弃未知扩展字段。
        let rawContainer = try decoder.container(keyedBy: DynamicCodingKey.self)
        let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))
        let unknownKeys = Set(rawContainer.allKeys.map(\.stringValue)).subtracting(knownKeys)
        guard unknownKeys.isEmpty else {
            throw RepositoryIssue("配置包含未知字段或来自更新版本（\(unknownKeys.sorted().joined(separator: ", "))），已进入只读保护")
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        projects = try c.decodeIfPresent([IOSProjectRecord].self, forKey: .projects) ?? []
        distributionProfiles = try c.decodeIfPresent([DistributionProfile].self, forKey: .distributionProfiles) ?? []
        botConfigs = try c.decodeIfPresent([BotConfig].self, forKey: .botConfigs) ?? []
        emailConfigs = try c.decodeIfPresent([EmailNotificationConfig].self, forKey: .emailConfigs) ?? []
        dsymUploadConfigs = try c.decodeIfPresent([DSYMUploadConfig].self, forKey: .dsymUploadConfigs) ?? []
        deliveryState = try c.decodeIfPresent(DeliveryState.self, forKey: .deliveryState) ?? DeliveryState()
        guard deliveryState.schema == 1 else { throw RepositoryIssue("配置来自更新版本") }
        buildHistory = try c.decodeIfPresent([BuildRecord].self, forKey: .buildHistory) ?? []
        themeMode = try c.decodeIfPresent(AppThemeMode.self, forKey: .themeMode) ?? .system
        accentPalette = try c.decodeIfPresent(AppAccentPalette.self, forKey: .accentPalette) ?? .oceanBlue
        backdropStyle = try c.decodeIfPresent(AppBackdropStyle.self, forKey: .backdropStyle) ?? .studioObsidian
        glassIntensity = try c.decodeIfPresent(AppGlassIntensity.self, forKey: .glassIntensity) ?? .airy
        customBackdropPath = try c.decodeIfPresent(String.self, forKey: .customBackdropPath)
        animateBackdrop = try c.decodeIfPresent(Bool.self, forKey: .animateBackdrop) ?? true
        showMenuBarExtra = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarExtra) ?? true
        networkMockRules = try c.decodeIfPresent([NetworkMockRule].self, forKey: .networkMockRules) ?? []
        networkMapRemoteRules = try c.decodeIfPresent([NetworkMapRemoteRule].self, forKey: .networkMapRemoteRules) ?? []
        networkBreakpointRules = try c.decodeIfPresent([NetworkBreakpointRule].self, forKey: .networkBreakpointRules) ?? []
        networkBypassDomains = try c.decodeIfPresent([String].self, forKey: .networkBypassDomains) ?? []
        networkPinnedDomains = try c.decodeIfPresent([String].self, forKey: .networkPinnedDomains) ?? []
        networkMutedDomains = try c.decodeIfPresent([String].self, forKey: .networkMutedDomains) ?? []
        hiddenSidebarTabRawValues = try c.decodeIfPresent([String].self, forKey: .hiddenSidebarTabRawValues) ?? []
        expectsSecretsVault = try c.decodeIfPresent(Bool.self, forKey: .expectsSecretsVault)
        secretsVaultRevision = try c.decodeIfPresent(String.self, forKey: .secretsVaultRevision)
    }
}

nonisolated struct PendingReexportRequest: Equatable, Sendable {
    var parentRecordID: UUID?
    var evidence: ArchiveEvidence?
    let projectID: UUID
    let archivePath: String
    let targetPackagingType: PackagingType
}

/// 一次历史快照对应的清理范围，确认时复核，避免删除预览后新增的产物。
nonisolated struct VaultPrunePreview: Sendable, Equatable {
    let recordsToRemove: [BuildRecord]
    let orphanFilesToRemove: [String]
    let fileSizes: [String: Int64]
    private let identities: [String: FileIdentity]

    /// 仅比较路径和大小会误删预览后同名、等长的新文件。
    private struct FileIdentity: Equatable, Sendable {
        let volume: UInt64
        let inode: UInt64
        let modified: Date
    }

    init(recordsToRemove: [BuildRecord], orphanFilesToRemove: [String], fileSizes: [String: Int64]) {
        self.recordsToRemove = recordsToRemove
        self.orphanFilesToRemove = orphanFilesToRemove
        self.fileSizes = fileSizes
        var snapshot: [String: FileIdentity] = [:]
        for path in fileSizes.keys {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                  let volume = attrs[.systemNumber] as? NSNumber,
                  let inode = attrs[.systemFileNumber] as? NSNumber,
                  let modified = attrs[.modificationDate] as? Date else { continue }
            snapshot[path] = FileIdentity(volume: volume.uint64Value, inode: inode.uint64Value, modified: modified)
        }
        identities = snapshot
    }

    var isComplete: Bool { identities.count == fileSizes.count }
    var reclaimableBytes: Int64 { fileSizes.values.reduce(0, +) }
    var count: Int { recordsToRemove.count + orphanFilesToRemove.count }
}

nonisolated enum VaultPrunePolicy: Hashable, Sendable {
    case keepLatestPerProject(Int)
    case failedAndCancelledOnly
    case orphanedSandboxFilesOnly

    var title: String {
        switch self {
        case .keepLatestPerProject(let n):
            return n == 1 ? "每个工程仅保留最新 1 次成功产物" : "每个工程保留最近 \(n) 次成功产物"
        case .failedAndCancelledOnly:
            return "仅清理失败与取消的记录"
        case .orphanedSandboxFilesOnly:
            return "清理未关联记录的孤立沙盒文件"
        }
    }
}

nonisolated struct PreBuildGitAlertContext: Identifiable, Sendable, Hashable {
    var id = UUID()
    var originalProject: IOSProjectRecord? = nil
    var projectID: UUID
    var projectName: String
    var rootPath: String
    var status: GitWorkingTreeStatus
    var retry: BuildRetryOption? = nil
}

@Observable
final class AppStore {
    var projects: [IOSProjectRecord] = []
    var selectedProjectID: UUID?
    var selectedTab: WorkspaceTab = .overview

    // 导航历史栈：支持「返回上一级 / 上一步」与「前进」交互 (⌘[ / ⌘])
    var backStack: [NavigationRoute] = []
    var forwardStack: [NavigationRoute] = []

    var distributionProfiles: [DistributionProfile] = []
    var botConfigs: [BotConfig] = []
    var emailConfigs: [EmailNotificationConfig] = []
    var dsymUploadConfigs: [DSYMUploadConfig] = []
    var deliveryState = DeliveryState()
    var buildHistory: [BuildRecord] = []

    var themeMode: AppThemeMode = .system {
        didSet {
            syncResolvedColorScheme()
            themeMode.applyToApplication()
            persist()
        }
    }

    /// v1.2.0 确定性实时解析外观（永不为 nil）：由 themeMode + 系统级外观 KVO 实时同步，彻底根治 macOS 嵌套视图与状态栏主题残留
    var resolvedColorScheme: ColorScheme = AppThemeMode.detectSystemColorScheme()

    /// v1.2.0 可选「演示 / 录屏隐私模式」（默认关闭，仅投屏/录屏时按需一键遮蔽设备名与路径，绝不牺牲日常便利性）
    var presentationPrivacyMode: Bool = false

    /// v1.2.0 隔离式领域子 Store（严格与主侧边栏/背景层渲染隔离，保 120Hz 流畅度）
    let deviceHub = DeviceHubStore()
    let ascTracker = ASCTrackerStore()
    /// 全局活动中心（200 条有界异步事件追踪）
    let activityCenter = ActivityCenterStore()

    /// 网络抓包 Mock/环境映射规则与用户自定义直连绕过域名（仅存规则元数据，绝不落盘抓包流量）
    var networkMockRules: [NetworkMockRule] = []
    var networkMapRemoteRules: [NetworkMapRemoteRule] = []
    var networkBreakpointRules: [NetworkBreakpointRule] = []
    var networkBypassDomains: [String] = []
    /// 置顶关注的抓包域名（跨会话持久化，按域名快速聚焦）
    var networkPinnedDomains: [String] = []
    /// 静音隐藏的抓包噪音域名（跨会话持久化，不影响实际联网）
    var networkMutedDomains: [String] = []
    /// 侧边栏常驻隐藏的辅助工具页签集合（仅限 `WorkspaceTab.toolTabs`；当经快捷键/⌘K/前进后退激活时临时展示并高亮，离开后恢复隐藏）
    var hiddenSidebarTabs: Set<WorkspaceTab> = []

    func isSidebarTabVisible(_ tab: WorkspaceTab) -> Bool {
        if !WorkspaceTab.toolTabs.contains(tab) { return true }
        return !hiddenSidebarTabs.contains(tab) || selectedTab == tab
    }

    func setSidebarTabHidden(_ tab: WorkspaceTab, hidden: Bool) {
        guard WorkspaceTab.toolTabs.contains(tab) else { return }
        if hidden {
            hiddenSidebarTabs.insert(tab)
        } else {
            hiddenSidebarTabs.remove(tab)
        }
        persist()
    }

    func restoreAllHiddenSidebarTabs() {
        guard !hiddenSidebarTabs.isEmpty else { return }
        hiddenSidebarTabs.removeAll()
        persist()
    }
    /// 绑定工程、归档路径与目标打包类型的免编译再导出预占请求（防等待期并发重导串用）
    var pendingReexportRequest: PendingReexportRequest? = nil
    var pendingArchiveReexportPath: String? { pendingReexportRequest?.archivePath }

    /// 统一构建发起互斥态：凡正在编译、检查 Git、等待签名门禁或已预占重导请求期间，一律禁止并发启动或改写重导配置
    var repositoryImport: Task<Void, Never>?

    var isBuildLaunchBusy: Bool {
        isBuilding
            || isFinalizingBuild
            || isCheckingPreBuildGit
            || isResolvingBuildConflict
            || isPreparingPreset
            || pendingASCBuildConflictAlert != nil
            || pendingPreBuildGitAlert != nil
            || isWaitingSigningGateForQueue
            || isWaitingSigningGateForBuild
            || isWaitingSigningGateForStartBuild
            || pendingReexportRequest != nil
    }

    @ObservationIgnored private var systemAppearanceObservation: NSKeyValueObservation?
    @ObservationIgnored private nonisolated(unsafe) var appActiveObserver: NSObjectProtocol?

    var accentPalette: AppAccentPalette = .oceanBlue {
        didSet {
            persist()
        }
    }

    var backdropStyle: AppBackdropStyle = .studioObsidian {
        didSet {
            persist()
        }
    }

    var glassIntensity: AppGlassIntensity = .airy {
        didSet {
            persist()
        }
    }

    var customBackdropPath: String? = nil {
        didSet {
            persist()
        }
    }

    var animateBackdrop: Bool = true {
        didSet {
            persist()
        }
    }

    var showMenuBarExtra: Bool = true {
        didSet {
            persist()
        }
    }

    // v1.0.7: IPA 工具箱分段切换（0 体检与审计 / 1 双版本 Diff / 2 深度重签）与 dSYM 崩溃符号化/上传弹窗
    var ipaToolboxSection: Int = 0
    var pendingResignIPAPath: String? = nil
    /// 每次打开都生成独立身份，避免后续手动打开沿用上次拖入的日志。
    struct CrashInput: Identifiable {
        let id = UUID()
        let dsymPath: String?
        let rawText: String?
    }
    var crashInput: CrashInput?
    var pendingDSYMFocusID: UUID? = nil
    var isReuploadingDSYM: Bool = false

    // v1.0.6: 多任务批量打包队列 + 签名与证书资产管家
    var buildQueue: [BuildQueueItem] = [] {
        didSet {
            guard !isLoadingPersistedState else { return }
            deliveryState.queue = buildQueue
            persist()
        }
    }
    @ObservationIgnored var supersededArchives: Set<URL> = []
    @ObservationIgnored private var pendingQueueInputCaptures: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var pendingQueuedRestore: (itemID: UUID, restore: () -> Void)? = nil
    private var isFinalizingBuild = false
    var isQueueSessionActive = false
    var activeQueueItemID: UUID? = nil
    var showBuildQueueSheet: Bool = false

    func isCapturingQueueInput(for itemID: UUID) -> Bool {
        pendingQueueInputCaptures[itemID] != nil
    }

    typealias SigningAssetsLoader = @Sendable () async -> SigningAssetLoadSnapshot

    var localSigningIdentities: [SigningIdentityInfo] = []
    var localProvisioningProfiles: [ProvisioningProfileInfo] = []
    var localXcodeDeveloperTeams: [XcodeDeveloperTeamInfo] = []
    var isLoadingSigningAssets: Bool = false
    var signingAssetsLoadState: SigningAssetsLoadState = .unloaded
    var lastProfilesOutcome: SigningAssetLoadOutcome<ProvisioningProfileInfo> = .sourceMissing
    var lastIdentitiesOutcome: SigningAssetLoadOutcome<SigningIdentityInfo> = .sourceMissing
    var lastTeamsOutcome: SigningAssetLoadOutcome<XcodeDeveloperTeamInfo> = .sourceMissing
    var hasCompletedSigningAssetsLoad: Bool = false
    @ObservationIgnored var signingAssetsLoader: SigningAssetsLoader = { .emptyMissing }
    @ObservationIgnored var hasCustomSigningAssetsLoader: Bool = false
    @ObservationIgnored var signingRefreshGeneration: UInt64 = 0
    @ObservationIgnored var activeSigningRefreshTask: Task<Void, Never>? = nil
    @ObservationIgnored var pendingSigningRefreshRequested: Bool = false
    @ObservationIgnored var isWaitingSigningGateForBuild: Bool = false
    @ObservationIgnored var isWaitingSigningGateForStartBuild: Bool = false
    @ObservationIgnored var isWaitingSigningGateForQueue: Bool = false
    /// 会话期内曾冻结过的外发凭据（仅驻留内存，绝不落盘），防止请求在途轮换或删除配置后后续落盘漏脱敏。
    @ObservationIgnored var retiredRedactionSecrets: Set<String> = []
    @ObservationIgnored var retiredCustomHeaderNames: Set<String> = []

    // 实时任务状态
    var scanningProjectIDs: Set<UUID> = []
    var repairingProjectIDs: Set<UUID> = []
    private var buildContextRequests: [UUID: UUID] = [:]
    var isRefreshingBuildContext: Bool { !buildContextRequests.isEmpty }
    var toolchainInfo = ToolchainEnvironmentInfo()
    var isRefreshingToolchain = false

    // 构建进度与日志状态（日志独立托管在 BuildLogStore，80ms 合帧且隔离 SwiftUI 视图重绘）
    let logStore = BuildLogStore()
    let fileAvailability = FileAvailabilityCache()
    let networkCapture: NetworkCaptureStore
    var activeBuildProjectID: UUID?
    var lastBuildProjectID: UUID?
    var currentBuildStage: BuildStage = .prepare
    var currentStageSubtitle: String = ""
    var currentStageTimings: [BuildStageTiming] = []
    var activeStageStartedAt: Date? = nil
    var buildProgress: Double = 0
    var buildStartedAt: Date?
    var buildStatus: BuildStatus = .idle
    var liveLogs: [BuildLogLine] {
        get { logStore.lines }
        set { logStore.replaceAll(newValue) }
    }
    var latestBuildError: String?
    var latestBuildDiagnostics: [BuildDiagnosticItem] = []
    var latestBuildRecord: BuildRecord?

    // 记忆化缓存：避免 SidebarView / ProjectOverviewView / BuildWorkbenchView 在 body 渲染期重复执行就绪度与打包能力推导
    @ObservationIgnored private var packagingAvailCache: [UUID: (key: PackagingEvalCacheKey, value: [PackagingTypeAvailability])] = [:]
    @ObservationIgnored private var readinessCache: [UUID: (key: ReadinessEvalCacheKey, value: BuildReadinessReport)] = [:]

    private struct PackagingEvalCacheKey: Equatable {
        let scanDate: Date
        let bundleID: String
        let signingMode: SigningMode
        let manualIdentity: String
        let manualProfileUUID: String
        let profileCount: Int
        let identityCount: Int
        let teamCount: Int
        let signingLoadState: SigningAssetsLoadState
    }

    private struct ReadinessEvalCacheKey: Equatable {
        let scanDate: Date
        let bundleID: String
        let packagingType: PackagingType
        let signingMode: SigningMode
        let manualIdentity: String
        let manualProfileUUID: String
        let extensionProfiles: [String: String]
        let hasXcodebuild: Bool
        let hasAltool: Bool
        let activeDistID: UUID?
        let activeDistName: String
        let activeDistPlatform: DistributionPlatform?
        let inMemoryOnly: Bool
        let signingLoadState: SigningAssetsLoadState
        let profilesDegraded: Bool
        let identitiesDegraded: Bool
        let teamsDegraded: Bool
    }

    func invalidateSigningEvaluationCaches() {
        packagingAvailCache.removeAll()
        readinessCache.removeAll()
    }

    func makeCurrentPersistedState() -> PersistedState {
        PersistedState(
            projects: projects,
            distributionProfiles: distributionProfiles,
            botConfigs: botConfigs,
            emailConfigs: emailConfigs,
            dsymUploadConfigs: dsymUploadConfigs,
            deliveryState: deliveryState,
            buildHistory: buildHistory,
            themeMode: themeMode,
            accentPalette: accentPalette,
            backdropStyle: backdropStyle,
            glassIntensity: glassIntensity,
            customBackdropPath: customBackdropPath,
            animateBackdrop: animateBackdrop,
            showMenuBarExtra: showMenuBarExtra,
            networkMockRules: networkMockRules,
            networkMapRemoteRules: networkMapRemoteRules,
            networkBreakpointRules: networkBreakpointRules,
            networkBypassDomains: networkBypassDomains,
            networkPinnedDomains: networkPinnedDomains,
            networkMutedDomains: networkMutedDomains,
            hiddenSidebarTabRawValues: hiddenSidebarTabs
                .filter { WorkspaceTab.toolTabs.contains($0) }
                .map(\.rawValue)
                .sorted()
        )
    }
    var changelogDraft: String = "" {
        didSet {
            if !isSwitchingProjectDraft, let pid = selectedProjectID {
                changelogDraftsByProject[pid] = changelogDraft
            }
        }
    }
    private var changelogDraftsByProject: [UUID: String] = [:]
    private var isSwitchingProjectDraft: Bool = false
    private var activeCancellationBox: ProcessCancellationBox?
    @ObservationIgnored private var activeBuildTask: Task<Void, Never>?

    // 打包前就绪度拦截弹窗 & 打包前 Git 状态提醒弹窗
    var showReadinessBlockerSheet: Bool = false
    private var verifiedBuildInputs: String?
    private var reviewedSource: String?
    private var verifiedToolchain: DeliveryToolchain?
    var isCheckingPreBuildGit: Bool = false
    var isResolvingBuildConflict = false
    private var isPreparingPreset = false
    var pendingPreBuildGitAlert: PreBuildGitAlertContext? = nil
    var pendingASCBuildConflictAlert: ASCBuildConflictAlertContext? = nil
    var isOperatingGit: Bool = false

    // IPA 静态体检与双版本对比状态
    var ipaInspection: IPAInspectionResult?
    var isInspectingIPA: Bool = false
    var ipaInspectionError: String?
    var ipaDiffReport: IPADiffReport?
    var isComparingIPA: Bool = false

    // v1.0.1 / v1.2.0: 统一托管至独立隔离子 Store `deviceHub`，避免设备状态变更牵连主窗口无关子树重绘
    var connectedDevices: [ConnectedIOSDevice] {
        get { deviceHub.devices }
        set { deviceHub.devices = newValue }
    }
    var isScanningDevices: Bool {
        get { deviceHub.isScanning }
        set { deviceHub.isScanning = newValue }
    }
    var isInstallingToDevice: Bool = false
    private var redistributionID: UUID?
    var isRedistributing: Bool { redistributionID != nil }
    var redistributionProgressMessage: String = ""

    // UI 反馈
    var toastMessage: String?
    var toastIsError: Bool = false
    var pendingDistributionFocusID: UUID? = nil
    var pendingDistributeSection: Int? = nil

    // v1.0.5: 软件更新检查、快捷命令面板 (⌘K) 与智能变更说明生成
    var latestAvailableRelease: AppReleaseInfo? = nil
    var isCheckingUpdate: Bool = false
    var presentedRelease: AppReleaseInfo?
    var showCommandPalette: Bool = false
    var isGeneratingChangelog: Bool = false

    let storageURL: URL
    let vaultURL: URL
    let isCustomStorageDirectory: Bool
    let inMemoryOnly: Bool
    var allowsAutomaticDeviceDiscovery: Bool { !inMemoryOnly }
    var isLoadingPersistedState: Bool = false
    @ObservationIgnored static let persistQueue = DispatchQueue(label: "com.ipabuilder.mac.persist", qos: .utility)
    @ObservationIgnored var persistGeneration: UInt64 = 0
    @ObservationIgnored var storageReadFailed = false
    @ObservationIgnored var pendingPersistWorkItem: DispatchWorkItem?
    @ObservationIgnored var pendingPersistState: PersistedState?
    @ObservationIgnored var pendingPersistStagedLogs: [UUID: String] = [:]
    @ObservationIgnored var pendingNewExternalLogs: [UUID: String] = [:]
    @ObservationIgnored var loadedExternalLogCache: [UUID: String] = [:]
    @ObservationIgnored var loadedExternalLogCacheOrder: [UUID] = []
    @ObservationIgnored var loadedExternalLogCacheBytes: Int = 0
    @ObservationIgnored let persistCommitTracker = PersistenceCommitTracker()
    @ObservationIgnored var useDebouncedPersistenceInCustomDirectory: Bool = false
    @ObservationIgnored var persistDebounceSeconds: TimeInterval = 0.18
    @ObservationIgnored var persistBeforeWriteHook: (@Sendable (UInt64) -> Void)? = nil
    @ObservationIgnored var persistCompletionObserver: ((UInt64, Bool, Bool) -> Void)? = nil
    @ObservationIgnored var persistStateWriteOverride: PersistFileWriteHandler? = nil
    @ObservationIgnored var persistVaultRollbackWriteOverride: PersistFileWriteHandler? = nil
    @ObservationIgnored var projectScanLoader: (@Sendable (String, String?, String?, String?) async throws -> (ProjectScanResult, SigningAssetLoadSnapshot))? = nil
    @ObservationIgnored var buildContextRefreshLoader: (@Sendable (ProjectScanResult, String, String) async -> ProjectScanResult?)? = nil
    @ObservationIgnored var buildRequestInterceptor: ((BuildRequest) -> Bool)? = nil
    @ObservationIgnored var postBuildInstallerOverride: ((String, ConnectedIOSDevice) async -> (succeeded: Bool, message: String))? = nil
    @ObservationIgnored private nonisolated(unsafe) var willTerminateObserver: NSObjectProtocol?

    init(
        inMemoryOnly: Bool = false,
        storageDirectory: URL? = nil,
        interactiveStartup: Bool = false,
        signingAssetsLoader customSigningLoader: SigningAssetsLoader? = nil
    ) {
        self.inMemoryOnly = inMemoryOnly
        self.isCustomStorageDirectory = (storageDirectory != nil)
        self.hasCustomSigningAssetsLoader = (customSigningLoader != nil)
        if let customSigningLoader {
            self.signingAssetsLoader = customSigningLoader
            self.signingAssetsLoadState = .unloaded
        } else if inMemoryOnly || storageDirectory != nil {
            // 纯内存模式与未注入加载器的隔离目录严禁访问本机真实签名资产
            self.signingAssetsLoader = { .emptyMissing }
            self.signingAssetsLoadState = .ready
            self.hasCompletedSigningAssetsLoad = true
        } else {
            self.signingAssetsLoader = {
                async let profiles = ProjectScanner.loadAllProvisioningProfilesResult()
                async let identities = ProjectScanner.loadSigningIdentitiesResult()
                let teams = ProjectScanner.loadXcodeDeveloperTeamsResult()
                return await SigningAssetLoadSnapshot(
                    profiles: profiles,
                    identities: identities,
                    teams: teams
                )
            }
            self.signingAssetsLoadState = .unloaded
        }
        self.networkCapture = NetworkCaptureStore(inMemoryOnly: inMemoryOnly)
        let dir: URL
        if let storageDirectory {
            dir = storageDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            dir = appSupport.appendingPathComponent("IPABuilder", isDirectory: true)
        }
        if !inMemoryOnly {
            let fm = FileManager.default
            if !fm.fileExists(atPath: dir.path) {
                try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            } else if let attrs = try? dir.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]),
                      attrs.isSymbolicLink == false, attrs.isDirectory == true,
                      let perm = (try? fm.attributesOfItem(atPath: dir.path)[.posixPermissions] as? NSNumber)?.intValue,
                      (perm & 0o077) != 0 {
                try? fm.setAttributes([.posixPermissions: perm & 0o700], ofItemAtPath: dir.path)
            }
        }
        self.storageURL = dir.appendingPathComponent("state.json")
        self.vaultURL = dir.appendingPathComponent(".secrets.vault")

        if !inMemoryOnly && (!isCustomStorageDirectory || interactiveStartup) {
            // SwiftUI 会在场景求值时创建状态，弹窗和主题变更必须等本次主线程更新退出后再执行。
            isLoadingPersistedState = true
            Task { @MainActor [weak self] in self?.finishStartup(interactiveStartup: true) }
        } else {
            finishStartup(interactiveStartup: false)
        }
    }

    private(set) var startupComplete = false
    @ObservationIgnored private var pendingURLs: [URL] = []

    /// - Parameter url: 冷启动收到的请求须等工程列表和授权策略就绪后再解析。
    func openWhenReady(_ url: URL) {
        if startupComplete {
            handleIncomingURL(url)
        } else if pendingURLs.count < 32 {
            pendingURLs.append(url)
        }
    }

    private func finishStartup(interactiveStartup: Bool) {
        defer {
            startupComplete = true
            let urls = pendingURLs
            pendingURLs.removeAll()
            for url in urls { handleIncomingURL(url) }
        }
        if !inMemoryOnly {
            loadPersistedState(requireMigrationReview: interactiveStartup)
            if selectedProjectID == nil {
                selectedProjectID = projects.first?.id
            }
            syncResolvedColorScheme()
            themeMode.applyToApplication()
            if !isCustomStorageDirectory {
                NotificationService.requestAuthorizationIfNeeded()
                setupAppearanceAndLifecycleObservers()
                deviceHub.onDeviceConnectionEvent = { [weak self] event in
                    guard let self else { return }
                    switch event {
                    case .connected(let dev):
                        let name = DeviceHubService.displayName(for: dev, privacyMode: self.presentationPrivacyMode)
                        let mode = dev.transport == "wired" ? "USB" : "Wi-Fi"
                        self.showToast("真机已连接：\(name)（\(mode)）")
                    case .disconnected(let dev):
                        let name = DeviceHubService.displayName(for: dev, privacyMode: self.presentationPrivacyMode)
                        self.showToast("真机已断开连接：\(name)", isError: true)
                    }
                }
                deviceHub.startHotPlugMonitoring()

                Task(priority: .utility) {
                    // 首帧渲染优先：延迟 150ms 让主窗口瞬时完成首屏落盘，再并发探测环境/签名/真机
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    await withTaskGroup(of: Void.self) { group in
                        group.addTask { await self.refreshToolchain() }
                        group.addTask { await self.refreshSigningAssets() }
                        group.addTask { await self.deviceHub.refreshDevices(force: true, silent: true) }
                    }
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    await self.checkForUpdates(userInitiated: false)
                }
            }
        } else {
            syncResolvedColorScheme()
        }
    }

    deinit {
        if let observer = willTerminateObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = appActiveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// 同步计算确定性 ColorScheme（永不为 nil），供主窗口、缓存 Tab、工具栏与状态栏弹窗统一消费
    func syncResolvedColorScheme(systemOverride: ColorScheme? = nil) {
        let sys = systemOverride ?? AppThemeMode.detectSystemColorScheme()
        let next = themeMode.resolveColorScheme(systemScheme: sys)
        if resolvedColorScheme != next {
            resolvedColorScheme = next
        }
    }

    private func setupAppearanceAndLifecycleObservers() {
        willTerminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.deviceHub.livePreview.terminateForAppExit()
                self?.deviceHub.stopHotPlugMonitoring()
                self?.deviceHub.cleanupTempMediaFiles()
                self?.ascTracker.stopAll()
                let capture = self?.networkCapture
                Task { await capture?.stopProxy() }
                self?.flushPendingPersist()
            }
        }

        // 仅在窗口激活且距上次扫描超过 15 秒时轻检物理真机（USB 插拔已有 IOKit 实时监听），避免 Cmd+Tab 频繁拉起 devicectl
        appActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            let weakStore = self
            Task { @MainActor in
                await weakStore?.deviceHub.refreshDevices(force: false, silent: true, minInterval: 15.0)
            }
        }

        if let app = NSApp { observeSystemAppearance(of: app) }
    }

    /// 跟随系统时由 AppKit 继承外观。回写 appearance 会再次触发观察并持续重绘全部窗口。
    /// - Parameter app: 提供有效外观的应用实例。
    func observeSystemAppearance(of app: NSApplication) {
        systemAppearanceObservation = app.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.themeMode == .system else { return }
                self.syncResolvedColorScheme()
            }
        }
    }

    var selectedProject: IOSProjectRecord? {
        guard let id = selectedProjectID else { return nil }
        return projects.first(where: { $0.id == id })
    }

    /// 侧边栏展示列表：已置顶的常用工程始终排在最上方，其余保持原序
    var sortedProjects: [IOSProjectRecord] {
        let pinned = projects.filter(\.isPinned)
        let normal = projects.filter { !$0.isPinned }
        return pinned + normal
    }

    func togglePinProject(id: UUID) {
        updateProject(id) { p in
            p.isPinned.toggle()
        }
        if let proj = projects.first(where: { $0.id == id }) {
            showToast(proj.isPinned ? "已置顶「\(proj.displayTitle)」" : "已取消置顶「\(proj.displayTitle)」")
        }
    }

    /// 检查 GitHub Releases 最新版本（静默启动检测零打扰，手动触发给明确反馈）
    func checkForUpdates(userInitiated: Bool) async {
        guard !isCheckingUpdate else { return }
        isCheckingUpdate = true
        defer { isCheckingUpdate = false }

        let current = UpdateCheckService.currentAppVersion()
        guard let latest = await UpdateCheckService.fetchLatestRelease() else {
            if userInitiated {
                showToast("暂时无法连接 GitHub Releases，请检查网络后重试", isError: true)
            }
            return
        }

        if UpdateCheckService.isNewerVersion(latest.version, than: current) {
            latestAvailableRelease = latest
            if userInitiated {
                presentedRelease = latest
            }
        } else {
            latestAvailableRelease = nil
            if userInitiated {
                showToast("当前已是最新版本 (v\(current))")
            }
        }
    }

    /// 基于历史成功构建记录，计算当前工程对应打包类型的预估耗时（秒）
    func estimatedBuildDuration(for project: IOSProjectRecord) -> TimeInterval? {
        let exactMatches = buildHistory.filter {
            $0.projectID == project.id
                && $0.status == .succeeded
                && $0.scheme == project.selectedScheme
                && $0.packagingType == project.selectedPackagingType
                && $0.durationSeconds >= 5
        }
        let samples = exactMatches.isEmpty
            ? buildHistory.filter {
                $0.projectID == project.id
                    && $0.status == .succeeded
                    && $0.packagingType == project.selectedPackagingType
                    && $0.durationSeconds >= 5
            }
            : exactMatches
        let recent = Array(samples.prefix(5))
        guard !recent.isEmpty else { return nil }
        let total = recent.reduce(0.0) { $0 + $1.durationSeconds }
        return total / Double(recent.count)
    }

    /// 复用某条历史构建记录的打包配置并跳转至打包页
    func applyBuildRecordConfig(_ record: BuildRecord) {
        guard projects.contains(where: { $0.id == record.projectID }) else {
            showToast("该历史记录对应的工程已从工作台移除", isError: true)
            return
        }
        updateProject(record.projectID) { p in
            p.selectedPackagingType = record.packagingType
            if !record.scheme.isEmpty { p.selectedScheme = record.scheme }
            if !record.configuration.isEmpty { p.selectedConfiguration = record.configuration }
            if p.signingMode == .manual {
                autoMatchManualSigning(for: &p)
            }
            sanitizeDistributionSelection(for: &p)
        }
        navigate(to: .build, projectID: record.projectID)
        if !inMemoryOnly {
            Task { await refreshBuildContext(for: record.projectID) }
        }
        showToast("已恢复「\(record.scheme) · \(record.packagingType.title)」配置，可直接点击开始打包")
    }

    /// 一键打开 IPA 深度重签工作台（可选带入指定 .ipa 文件）
    func openResignWorkbench(forIPAPath ipaPath: String? = nil) {
        if let ipaPath, !ipaPath.isEmpty {
            pendingResignIPAPath = ipaPath
        }
        ipaToolboxSection = 2
        navigate(to: .ipaInspector)
    }

    /// 一键打开 dSYM 崩溃日志符号化工具弹窗（可选预绑定指定历史 .dSYM.zip 或真机拉取的原始崩溃日志）
    func openCrashSymbolicator(preferredDSYMPath dsymPath: String? = nil, rawCrashText: String? = nil) {
        crashInput = CrashInput(dsymPath: dsymPath, rawText: rawCrashText)
    }

    /// 直接切换至完整全屏「真机工作台」并刷新物理真机状态
    func openDeviceHub() {
        navigate(to: .devices)
        guard allowsAutomaticDeviceDiscovery else { return }
        Task { await deviceHub.refreshDevices(force: true) }
    }

    /// 查找指定构建记录之前最近一次同工程成功且 IPA 仍存在于磁盘的记录（用于一键对比 Diff）
    func previousSucceededRecord(before record: BuildRecord) -> BuildRecord? {
        guard let idx = buildHistory.firstIndex(where: { $0.id == record.id }) else { return nil }
        let olderSlice = buildHistory.dropFirst(idx + 1)
        return olderSlice.first {
            $0.projectID == record.projectID
                && $0.status == .succeeded
                && fileAvailability.exists(atPath: $0.ipaPath)
        }
    }

    /// 查找同工程上一次成功构建（纯内存元数据，不触盘，供历史卡片体积异动预警使用）
    func previousSucceededMetadataRecord(before record: BuildRecord) -> BuildRecord? {
        guard let idx = buildHistory.firstIndex(where: { $0.id == record.id }) else { return nil }
        let olderSlice = buildHistory.dropFirst(idx + 1)
        return olderSlice.first {
            $0.projectID == record.projectID
                && $0.status == .succeeded
                && ($0.ipaSizeBytes ?? 0) > 0
        }
    }

    /// 一键将指定历史记录与同工程上一次成功 IPA 在「IPA 体检仪」中进行双版本体积与权限对比
    func compareHistoryRecordWithPrevious(_ record: BuildRecord) {
        guard let currentPath = record.ipaPath, FileManager.default.fileExists(atPath: currentPath) else {
            showToast("当前记录的 IPA 文件已不存在", isError: true)
            return
        }
        guard let previous = previousSucceededRecord(before: record),
              let baselinePath = previous.ipaPath else {
            showToast("未找到该工程更早的可用 IPA 产物用于对比", isError: true)
            return
        }

        ipaToolboxSection = 1
        navigate(to: .ipaInspector)
        isInspectingIPA = true
        isComparingIPA = true
        ipaInspectionError = nil
        ipaDiffReport = nil
        Task {
            do {
                async let currentTask = IPAInspectorService.inspect(ipaPath: currentPath)
                async let baselineTask = IPAInspectorService.inspect(ipaPath: baselinePath)
                let currentRes = try await currentTask
                let baselineRes = try await baselineTask
                self.ipaInspection = currentRes
                self.ipaDiffReport = IPAInspectorService.diff(baseline: baselineRes, current: currentRes)
                self.isInspectingIPA = false
                self.isComparingIPA = false
                self.showToast("已完成与 v\(previous.version) (\(previous.buildNumber)) 的体积与配置对比")
            } catch {
                self.isInspectingIPA = false
                self.isComparingIPA = false
                self.ipaInspectionError = error.localizedDescription
                self.showToast("对比失败：\(error.localizedDescription)", isError: true)
            }
        }
    }

    /// 开启编译前 Clean 并立即重新发起打包（供构建失败诊断卡一键修复调用）
    func cleanAndRetryBuild(for projectID: UUID) {
        requestStartBuild(for: projectID, retry: .clean)
    }

    /// 递增 Build 号并重新发起打包（用于 TestFlight 重复上传 ITMS-90189 一键恢复）
    func incrementBuildAndRetry(for projectID: UUID) {
        requestStartBuild(for: projectID, retry: .increment)
    }

    /// 使用 Xcode CLI `xed` 直接打开报错源码文件并定位到指定行号
    func openSourceFileInXcode(path: String, line: Int?) {
        guard FileManager.default.fileExists(atPath: path) else {
            showToast("源文件不存在：\(URL(fileURLWithPath: path).lastPathComponent)", isError: true)
            return
        }
        Task {
            var args: [String] = []
            if let line, line > 0 {
                args.append(contentsOf: ["--line", "\(line)"])
            }
            args.append(path)
            let res = await ShellRunner.run(executable: "/usr/bin/xed", arguments: args)
            if !res.succeeded {
                NSWorkspace.shared.open(URL(fileURLWithPath: path))
            }
        }
    }

    /// 智能增量生成 Git 更新说明（优先按上次成功打包 Commit / 近期 Tag / 最近活跃窗口提炼，自动去重、过滤杂项并去噪）
    func generateSmartChangelog(for projectID: UUID) async {
        guard let proj = projects.first(where: { $0.id == projectID }) else { return }
        let previous = effectiveChangelog(for: projectID)
        isGeneratingChangelog = true
        defer { isGeneratingChangelog = false }

        let result = await GitService.generateSmartChangelogDetailed(
            at: proj.rootPath,
            sinceCommitHash: proj.lastBuiltCommitHash.isEmpty ? nil : proj.lastBuiltCommitHash,
            maxItems: 6
        )
        if !result.text.isEmpty {
            guard effectiveChangelog(for: projectID) == previous, projects.contains(proj),
                  Self.review("对比工作台草稿", result.scopeLabel + "\n原稿\n" + previous + "\n新稿\n" + result.text),
                  effectiveChangelog(for: projectID) == previous else { return }
            changelogDraftsByProject[projectID] = result.text
            if selectedProjectID == projectID {
                changelogDraft = result.text
            }
            let filterNote = result.filteredCount > 0 ? "，自动过滤 \(result.filteredCount) 条杂项/重复" : ""
            showToast("已智能提炼 \(result.includedCount) 条核心变更（\(result.scopeLabel)\(filterNote)）")
        } else {
            showToast("未检测到可用的 Git 提交记录", isError: true)
        }
    }

    var isBuilding: Bool {
        buildStatus == .running
    }

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    var backDestinationTitle: String? {
        guard let last = backStack.last else { return nil }
        return routeDisplayName(last)
    }

    var forwardDestinationTitle: String? {
        guard let last = forwardStack.last else { return nil }
        return routeDisplayName(last)
    }

    private func routeDisplayName(_ route: NavigationRoute) -> String {
        if let pid = route.projectID,
           let proj = projects.first(where: { $0.id == pid }),
           WorkspaceTab.projectTabs.contains(route.tab) {
            return "\(proj.displayTitle) · \(route.tab.title)"
        }
        return route.tab.title
    }

    /// 获取指定工程当前生效的更新说明（同时兼容当前正在编辑的草稿与后台工程独立草稿）
    func effectiveChangelog(for projectID: UUID) -> String {
        let raw = (projectID == selectedProjectID) ? changelogDraft : (changelogDraftsByProject[projectID] ?? "")
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 按工程隔离写入更新说明草稿，避免跨工程串稿。
    func setChangelogDraft(_ text: String, for projectID: UUID) {
        changelogDraftsByProject[projectID] = text
        if selectedProjectID == projectID {
            changelogDraft = text
        }
    }

    /// 切换选中工程时自动隔离并恢复各工程独立的更新说明草稿，防止工程 A 的变更说明串发到工程 B
    private func switchProjectDraftContext(from oldID: UUID?, to newID: UUID?) {
        guard oldID != newID else { return }
        isSwitchingProjectDraft = true
        defer { isSwitchingProjectDraft = false }
        if let oldID {
            changelogDraftsByProject[oldID] = changelogDraft
        }
        if let newID {
            changelogDraft = changelogDraftsByProject[newID] ?? ""
        } else {
            changelogDraft = ""
        }
    }

    /// 统一导航入口：记录访问历史栈，支持随时返回上一步或切换工程
    func navigate(to tab: WorkspaceTab? = nil, projectID: UUID? = nil, keepCurrentProjectIfNil: Bool = true) {
        let targetTab = tab ?? selectedTab
        let targetProjectID = keepCurrentProjectIfNil ? (projectID ?? selectedProjectID) : projectID
        let current = NavigationRoute(tab: selectedTab, projectID: selectedProjectID)
        let target = NavigationRoute(tab: targetTab, projectID: targetProjectID)
        guard current != target else { return }

        backStack.append(current)
        if backStack.count > 40 {
            backStack.removeFirst(backStack.count - 40)
        }
        forwardStack.removeAll()

        switchProjectDraftContext(from: selectedProjectID, to: targetProjectID)
        if selectedTab != targetTab { selectedTab = targetTab }
        if selectedProjectID != targetProjectID { selectedProjectID = targetProjectID }
    }

    func goBack() {
        guard let previous = backStack.popLast() else { return }
        let current = NavigationRoute(tab: selectedTab, projectID: selectedProjectID)
        forwardStack.append(current)
        selectedTab = previous.tab
        if let pid = previous.projectID, pid != selectedProjectID, projects.contains(where: { $0.id == pid }) {
            switchProjectDraftContext(from: selectedProjectID, to: pid)
            selectedProjectID = pid
        }
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        let current = NavigationRoute(tab: selectedTab, projectID: selectedProjectID)
        backStack.append(current)
        selectedTab = next.tab
        if let pid = next.projectID, pid != selectedProjectID, projects.contains(where: { $0.id == pid }) {
            switchProjectDraftContext(from: selectedProjectID, to: pid)
            selectedProjectID = pid
        }
    }

    // MARK: - Developer Quick Open Actions

    func openInXcode(project: IOSProjectRecord) {
        let targetPath = project.lastScan?.workspacePath ?? project.lastScan?.xcodeprojPath
        guard let path = targetPath else {
            showToast("未找到可打开的 .xcworkspace 或 .xcodeproj 文件", isError: true)
            return
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    func openInTerminal(path: String) {
        let url = URL(fileURLWithPath: path)
        if let terminalURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
            let config = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open([url], withApplicationAt: terminalURL, configuration: config)
        } else {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
        }
    }

    func historyForSelectedProject() -> [BuildRecord] {
        guard let id = selectedProjectID else { return buildHistory }
        return buildHistory.filter { $0.projectID == id }
    }

    /// 动态评估指定工程在当前签名模式下 4 种打包类型各自是否可执行（带指纹记忆化缓存）
    func packagingAvailabilities(for project: IOSProjectRecord) -> [PackagingTypeAvailability] {
        guard let scan = project.lastScan else {
            return PackagingType.allCases.map {
                PackagingTypeAvailability(
                    type: $0,
                    recommendedConfiguration: $0 == .development ? "Debug" : "Release",
                    canPackage: false,
                    isRecommended: false,
                    hasMatchingProfile: false,
                    statusHint: "等待工程扫描...",
                    blockingReason: "请等待工程扫描完成"
                )
            }
        }
        let key = PackagingEvalCacheKey(
            scanDate: scan.scannedAt,
            bundleID: scan.bundleIdentifier,
            signingMode: project.signingMode,
            manualIdentity: project.manualSigningIdentityName,
            manualProfileUUID: project.manualProfileUUID,
            profileCount: scan.allLocalProfiles.count,
            identityCount: scan.signingIdentities.count,
            teamCount: scan.xcodeDeveloperTeams.count,
            signingLoadState: signingAssetsLoadState
        )
        if let cached = packagingAvailCache[project.id], cached.key == key {
            return cached.value
        }
        let evaluated = ProjectScanner.evaluatePackagingTypes(
            scan: scan,
            signingMode: project.signingMode,
            manualIdentity: project.manualSigningIdentityName,
            manualProfileUUID: project.manualProfileUUID
        )
        packagingAvailCache[project.id] = (key, evaluated)
        return evaluated
    }

    /// 是否已配置并启用至少一个云端分发平台（群机器人推送依赖分发平台生成 iOS 在线安装链接）
    var hasAnyConfiguredDistribution: Bool {
        distributionProfiles.contains { $0.isEnabled && $0.isConfigured }
    }

    /// 返回当前工程实际生效的群机器人列表（强依赖云端分发通道：仅本地打包时不触发无安装链接的群推送）
    func effectiveSelectedBots(for project: IOSProjectRecord) -> [BotConfig] {
        guard effectiveSelectedDistribution(for: project) != nil else {
            return []
        }
        return botConfigs.filter { project.selectedBotIDs.contains($0.id) && $0.isEnabled && $0.isConfigured }
    }

    /// 返回当前工程实际生效的邮件通知方案列表（与群机器人同级：依赖云端分发生成在线安装链接或 TestFlight 提审结果）
    func effectiveSelectedEmails(for project: IOSProjectRecord) -> [EmailNotificationConfig] {
        guard effectiveSelectedDistribution(for: project) != nil else {
            return []
        }
        return emailConfigs.filter { project.selectedEmailIDs.contains($0.id) && $0.isEnabled && $0.isConfigured }
    }

    /// 返回与指定 Bundle ID 兼容的已启用 dSYM 符号表上传配置（严格按 Bundle ID 隔离，绝不展示其他应用的符号表配置）
    func compatibleDSYMUploadConfigs(for bundleID: String) -> [DSYMUploadConfig] {
        dsymUploadConfigs.filter { $0.isEnabled && $0.matches(bundleID: bundleID) }
    }

    /// 返回当前工程实际生效的 dSYM 符号表上传方案（与云端 IPA 分发解耦，但严格受当前 Scheme 生效的 Bundle ID 隔离保护）
    func effectiveSelectedDSYMUploads(for project: IOSProjectRecord) -> [DSYMUploadConfig] {
        let bundleID = project.lastScan?.bundleIdentifier ?? ""
        return dsymUploadConfigs.filter {
            project.selectedDSYMUploadIDs.contains($0.id)
                && $0.isEnabled
                && $0.isConfigured
                && $0.matches(bundleID: bundleID)
        }
    }

    /// 清理工程中不再匹配当前 Bundle ID 的 dSYM 符号表勾选（如切换分支 / 多 Flavor Scheme 导致 Bundle ID 变化时）
    private func sanitizeDSYMSelection(for project: inout IOSProjectRecord) {
        let bundleID = project.lastScan?.bundleIdentifier ?? ""
        project.selectedDSYMUploadIDs.removeAll { id in
            guard let cfg = dsymUploadConfigs.first(where: { $0.id == id }) else { return true }
            return !cfg.isEnabled || !cfg.matches(bundleID: bundleID)
        }
    }

    /// 查找同一工程（或同一 Bundle ID / 全局槽位）下是否已存在相同平台的符号表配置（同工程同平台唯一性约束）
    func existingDSYMUploadConfig(
        platform: DSYMUploadPlatform,
        projectID: UUID?,
        bundleID: String,
        excludingID: UUID? = nil
    ) -> DSYMUploadConfig? {
        let probe = DSYMUploadConfig(
            name: "",
            platform: platform,
            boundProjectID: projectID,
            boundBundleID: bundleID
        )
        return dsymUploadConfigs.first { cfg in
            cfg.id != excludingID && cfg.occupiesSamePlatformSlot(as: probe)
        }
    }

    func hasDuplicateDSYMUploadConfig(for config: DSYMUploadConfig) -> DSYMUploadConfig? {
        dsymUploadConfigs.first { cfg in
            cfg.id != config.id && cfg.occupiesSamePlatformSlot(as: config)
        }
    }

    /// 一键跳转到「分发与通知 -> 符号表上传」并聚焦或为当前应用新建绑定对应工程与 Bundle ID 的平台配置
    func navigateToConfigureDSYMUpload(
        platform: DSYMUploadPlatform,
        projectID: UUID? = nil,
        bundleID: String? = nil,
        appDisplayName: String? = nil
    ) {
        let resolvedProject = projectID.flatMap { pid in projects.first(where: { $0.id == pid }) } ?? selectedProject
        let targetProjectID = resolvedProject?.id
        let targetBundleID = (bundleID ?? resolvedProject?.lastScan?.bundleIdentifier ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let targetAppName = appDisplayName ?? resolvedProject?.displayTitle

        if let existing = existingDSYMUploadConfig(
            platform: platform,
            projectID: targetProjectID,
            bundleID: targetBundleID
        ) ?? dsymUploadConfigs.first(where: {
            $0.platform == platform && !targetBundleID.isEmpty && $0.matches(bundleID: targetBundleID)
        }) {
            pendingDSYMFocusID = existing.id
        } else {
            let created = addDSYMUploadConfig(
                platform: platform,
                projectID: targetProjectID,
                boundBundleID: targetBundleID,
                appDisplayName: targetAppName
            )
            pendingDSYMFocusID = created.id
        }
        navigate(to: .distribute)
    }

    /// 返回当前打包类型允许展示的分发渠道（严格按打包类型过滤：TestFlight 仅展示 TestFlight，内测/企业仅展示内测渠道）
    func compatibleDistributions(for packagingType: PackagingType) -> [DistributionProfile] {
        let allowed = Set(DistributionPlatform.supportedPlatforms(for: packagingType))
        return distributionProfiles.filter { $0.isEnabled && allowed.contains($0.platform) }
    }

    /// 返回当前工程实际生效的分发渠道（若原选渠道已被禁用、未完善或与当前打包类型不兼容，则返回 nil 即「仅本地导出」）
    func effectiveSelectedDistribution(for project: IOSProjectRecord) -> DistributionProfile? {
        guard let distID = project.selectedDistributionID,
              let profile = distributionProfiles.first(where: { $0.id == distID }),
              profile.isEnabled,
              profile.isConfigured,
              profile.platform.compatibility(with: project.selectedPackagingType).compatible else {
            return nil
        }
        return profile
    }

    /// 一键跳转到「分发与机器人」并聚焦/新建与当前打包类型匹配的分发渠道
    func navigateToConfigureDistribution(for packagingType: PackagingType) {
        let preferredPlatform: DistributionPlatform = (packagingType == .testFlight) ? .testFlight : .pgyer
        if let existing = distributionProfiles.first(where: { $0.platform == preferredPlatform }) {
            pendingDistributionFocusID = existing.id
        } else {
            let created = addDistributionProfile(platform: preferredPlatform)
            pendingDistributionFocusID = created.id
        }
        navigate(to: .distribute)
    }

    /// 清理单个工程中已失效或不兼容的分发渠道引用
    func sanitizeDistributionSelection(for project: inout IOSProjectRecord) {
        guard let distID = project.selectedDistributionID else { return }
        guard let profile = distributionProfiles.first(where: { $0.id == distID }),
              profile.isEnabled,
              profile.isConfigured,
              profile.platform.compatibility(with: project.selectedPackagingType).compatible else {
            project.selectedDistributionID = nil
            return
        }
    }

    /// 复验时使用打开编辑器时的工程代次，避免覆盖后台重扫或其他窗口的修改。
    func repairBuildInput(_ original: IOSProjectRecord, arguments: String, increment: BuildIncrementStrategy) throws {
        guard projects.contains(original), !scanningProjectIDs.contains(original.id), !isBuildLaunchBusy,
              let scan = original.lastScan else { throw RepositoryIssue("工程已变化，请返回问题清单重新检查") }
        _ = try BuildArguments.parse(arguments)
        _ = try increment.plannedBuild(scan.buildNumber)
        updateProject(original.id) {
            $0.extraXcodebuildArgs = arguments
            $0.buildIncrementStrategy = increment
            $0.autoIncrementBuild = (increment == .writeToSource)
        }
    }

    /// 动态计算指定工程在当前签名模式与当前所选打包类型下的实时就绪度（带指纹记忆化缓存）
    func readinessReport(for project: IOSProjectRecord) -> BuildReadinessReport {
        evaluateReadiness(for: project, useCache: true)
    }

    /// 以工程副本计算就绪度但不写入共享 `readinessCache`，供模板预览等离线检查使用。
    func evaluateReadinessUncached(for project: IOSProjectRecord) -> BuildReadinessReport {
        evaluateReadiness(for: project, useCache: false)
    }

    private func evaluateReadiness(for project: IOSProjectRecord, useCache: Bool) -> BuildReadinessReport {
        var report = signingReadiness(for: project, useCache: useCache)
        guard let scan = project.lastScan else { return report }
        let dependencies = scan.dependencyStatus
        func block(_ code: String, _ title: String, _ detail: String) {
            report.items.append(BuildReadinessItem(id: code, title: title, detail: detail, severity: .blocker, quickAction: .rescan))
            report.status = .blocked
        }
        if !project.selectedScheme.isEmpty, !scan.allSchemes.contains(project.selectedScheme) {
            block("scheme-removed", "方案不在工程清单", project.selectedScheme)
        }
        if project.derivedDataPolicy == .freshDelivery {
            if dependencies.techStack != .nativeIOS {
                block("frozen-stack", "需核对混编生成步骤", "当前交付核验覆盖原生工程。混编项目请使用日常增量，仅保留本地结果")
            }
            if project.injectDisableUserScriptSandboxing || !project.extraXcodebuildArgs.isEmpty ||
                !project.preBuildScript.isEmpty || !project.postBuildScript.isEmpty || effectiveIncrement(for: project) == .writeToSource {
                block("frozen-settings", "请调整交付核验设置", "请启用脚本沙盒，关闭额外参数和前后脚本，将版本改为保持不变或编译期注入")
            }
        }
        if dependencies.usesSPM && dependencies.spmLockValidated && dependencies.spmLockDigest == nil {
            block("spm-lock", "请核对 SwiftPM 依赖锁", "缺少唯一、可解析且已固定提交的 Package.resolved")
        }
        if dependencies.usesCocoaPods && dependencies.cocoaPodsHealth != .healthy {
            block("pods-lock", "请核对 Pods 锁文件", dependencies.cocoaPodsIssueSummary ?? scan.iosProjectDirectory)
        }
        if dependencies.techStack == .reactNative && !dependencies.nodeModulesReady {
            block("node-dependencies", "缺少 Node 依赖", project.rootPath)
        }
        if dependencies.techStack == .flutter && !dependencies.flutterGeneratedReady {
            block("flutter-inputs", "缺少 Flutter 生成配置", scan.iosProjectDirectory)
        }
        do {
            _ = try effectiveIncrement(for: project).plannedBuild(scan.buildNumber)
            _ = try BuildArguments.parse(project.extraXcodebuildArgs)
        } catch {
            report.items.append(BuildReadinessItem(id: "build-input", title: "请检查高级打包选项", detail: error.localizedDescription, severity: .blocker))
            report.status = .blocked
        }
        return report
    }

    /// 失败后若源码已写入本次 Build，重试必须复用已写入的值。
    /// - Parameter project: 已刷新扫描结果的工程。
    /// - Returns: 本次执行与预览共用的自增策略。
    func effectiveIncrement(for project: IOSProjectRecord) -> BuildIncrementStrategy {
        guard project.buildIncrementStrategy == .writeToSource, let scan = project.lastScan,
              let previous = buildHistory.first(where: { $0.projectID == project.id && $0.isArchiveReexport != true }),
              previous.status == .failed || previous.status == .cancelled,
              previous.ipaPath == nil, previous.didWriteBuild == true,
              previous.bundleIdentifier == scan.bundleIdentifier,
              previous.version == scan.marketingVersion, previous.buildNumber == scan.buildNumber,
              previous.scheme == project.selectedScheme, previous.configuration == project.selectedConfiguration,
              previous.gitBranch == scan.gitInfo.currentBranch else { return project.buildIncrementStrategy }
        return .none
    }

    private func signingReadiness(for project: IOSProjectRecord, useCache: Bool = true) -> BuildReadinessReport {
        guard let scan = project.lastScan else {
            return BuildReadinessReport(
                status: .blocked,
                items: [
                    BuildReadinessItem(
                        id: "unscanned",
                        title: "尚未完成工程扫描",
                        detail: "请等待工程扫描完成后再执行打包",
                        severity: .blocker,
                        quickAction: .rescan
                    )
                ]
            )
        }
        let activeDist = effectiveSelectedDistribution(for: project)
        let effectiveHasXcode = toolchainInfo.hasXcodebuild || scan.readinessReport.items.first(where: { $0.id == "xcode" })?.severity == .passed
        let key = ReadinessEvalCacheKey(
            scanDate: scan.scannedAt,
            bundleID: scan.bundleIdentifier,
            packagingType: project.selectedPackagingType,
            signingMode: project.signingMode,
            manualIdentity: project.manualSigningIdentityName,
            manualProfileUUID: project.manualProfileUUID,
            extensionProfiles: project.extensionManualProfileUUIDs,
            hasXcodebuild: effectiveHasXcode,
            hasAltool: toolchainInfo.hasAltool,
            activeDistID: activeDist?.id,
            activeDistName: activeDist?.name ?? "",
            activeDistPlatform: activeDist?.platform,
            inMemoryOnly: inMemoryOnly,
            signingLoadState: signingAssetsLoadState,
            profilesDegraded: lastProfilesOutcome.isDegraded,
            identitiesDegraded: lastIdentitiesOutcome.isDegraded,
            teamsDegraded: lastTeamsOutcome.isDegraded
        )
        if useCache, let cached = readinessCache[project.id], cached.key == key {
            return cached.value
        }

        var report = ProjectScanner.evaluateReadiness(
            scan: scan,
            packagingType: project.selectedPackagingType,
            signingMode: project.signingMode,
            manualIdentity: project.manualSigningIdentityName,
            manualProfileUUID: project.manualProfileUUID,
            extensionManualProfileUUIDs: project.extensionManualProfileUUIDs,
            hasXcodebuild: effectiveHasXcode
        )
        let degradationBlockers = signingAssetDegradationBlockers(for: project, scan: scan)
        if !degradationBlockers.isEmpty {
            report.items.append(contentsOf: degradationBlockers)
            report.status = .blocked
        }
        if useCache {
            readinessCache[project.id] = (key, report)
        }
        return report
    }

    // MARK: - Toast

    func showToast(_ message: String, isError: Bool = false) {
        toastMessage = message
        toastIsError = isError
        Task {
            try? await Task.sleep(for: .seconds(3.2))
            if self.toastMessage == message {
                withAnimation(.easeOut(duration: 0.25)) {
                    self.toastMessage = nil
                }
            }
        }
    }

    // MARK: - Project Management

    func presentAddProjectPanel() {
        let panel = NSOpenPanel()
        panel.title = "选择 iOS 工程目录（支持原生 / Flutter / React Native）"
        panel.message = "支持按住 ⌘ 一次多选多个仓库根目录、ios 目录、.xcworkspace 或 .xcodeproj"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "导入工程"
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            let paths = panel.urls.map(\.path)
            Task {
                await addProjects(at: paths)
            }
        }
    }

    func addProject(at rawPath: String) async {
        await addProjects(at: [rawPath])
    }

    /// 支持单工程或批量多工程导入：自动路径归一化、批内与库内去重、单次落盘，并按并发上限（3）受控扫描防止拉爆 CPU
    func addProjects(at rawPaths: [String], autoScan: Bool = true) async {
        guard !rawPaths.isEmpty else { return }

        var uniqueNormalized: [String] = []
        var seenInBatch = Set<String>()
        for raw in rawPaths {
            let normalized = ProjectScanner.normalizeProjectRoot(from: raw)
            guard !normalized.isEmpty, seenInBatch.insert(normalized).inserted else { continue }
            uniqueNormalized.append(normalized)
        }
        guard !uniqueNormalized.isEmpty else { return }

        // 单工程导入保留直观的去重定位与立即重扫体验
        if uniqueNormalized.count == 1, let singlePath = uniqueNormalized.first {
            if let existing = projects.first(where: { $0.rootPath == singlePath }) {
                navigate(to: .overview, projectID: existing.id)
                showToast("该工程已在列表中，正在刷新扫描...")
                if autoScan {
                    await rescanProject(id: existing.id)
                }
                return
            }
            let newRecord = IOSProjectRecord(rootPath: singlePath)
            projects.insert(newRecord, at: 0)
            navigate(to: .overview, projectID: newRecord.id)
            persist()
            if autoScan {
                await rescanProject(id: newRecord.id)
            }
            return
        }

        // 多工程批量导入：批内有序插入顶部、单次持久化、受控并发扫描
        let existingPathSet = Set(projects.map(\.rootPath))
        var newlyAdded: [IOSProjectRecord] = []
        var duplicateCount = 0
        for path in uniqueNormalized {
            if existingPathSet.contains(path) {
                duplicateCount += 1
            } else {
                newlyAdded.append(IOSProjectRecord(rootPath: path))
            }
        }

        guard !newlyAdded.isEmpty else {
            if let firstExisting = projects.first(where: { $0.rootPath == uniqueNormalized.first }) {
                navigate(to: .overview, projectID: firstExisting.id)
            }
            showToast("所选 \(duplicateCount) 个工程均已在列表中")
            return
        }

        projects.insert(contentsOf: newlyAdded, at: 0)
        navigate(to: .overview, projectID: newlyAdded[0].id)
        persist()

        let dupSuffix = duplicateCount > 0 ? "（跳过 \(duplicateCount) 个已存在）" : ""
        let summary = "已批量导入 \(newlyAdded.count) 个工程\(dupSuffix)" + (autoScan ? "，正在并发扫描..." : "")
        showToast(summary)
        activityCenter.record(
            category: .build,
            status: .info,
            title: "批量导入 \(newlyAdded.count) 个 iOS 工程",
            detail: newlyAdded.map(\.displayTitle).prefix(5).joined(separator: "、") + (newlyAdded.count > 5 ? " 等" : "")
        )

        guard autoScan else { return }
        // 限制同时并发扫描数 <= 3，避免一次导入 10-15 个工程时同时拉起过多 xcodebuild / git 子进程
        let maxConcurrentScans = 3
        let idsToScan = newlyAdded.map(\.id)
        var nextIndex = 0
        await withTaskGroup(of: Void.self) { group in
            while nextIndex < min(maxConcurrentScans, idsToScan.count) {
                let pid = idsToScan[nextIndex]
                nextIndex += 1
                group.addTask { await self.rescanProject(id: pid) }
            }
            while await group.next() != nil {
                if nextIndex < idsToScan.count {
                    let pid = idsToScan[nextIndex]
                    nextIndex += 1
                    group.addTask { await self.rescanProject(id: pid) }
                }
            }
        }
    }

    func removeProject(id: UUID) {
        if activeBuildProjectID == id && isBuilding {
            showToast("该工程正在打包中，请先中止打包后再移除", isError: true)
            return
        }
        projects.removeAll { $0.id == id }
        for i in dsymUploadConfigs.indices where dsymUploadConfigs[i].boundProjectID == id {
            dsymUploadConfigs[i].boundProjectID = nil
        }
        buildQueue.removeAll { $0.projectID == id && $0.status == .queued }
        packagingAvailCache.removeValue(forKey: id)
        readinessCache.removeValue(forKey: id)
        changelogDraftsByProject.removeValue(forKey: id)
        backStack.removeAll { $0.projectID == id }
        forwardStack.removeAll { $0.projectID == id }
        if pendingPreBuildGitAlert?.projectID == id { pendingPreBuildGitAlert = nil }
        if pendingASCBuildConflictAlert?.projectID == id {
            pendingASCBuildConflictAlert = nil
        }
        if pendingReexportRequest?.projectID == id {
            pendingReexportRequest = nil
        }
        if !inMemoryOnly {
            // 移除工程时异步安全回收该工程专属受管隔离缓存（自动跳过持锁分区，绝不触碰 Xcode 共享 DerivedData）
            Task.detached(priority: .utility) {
                _ = BuildCacheManager.cleanProjectCache(projectID: id, includeSourcePackages: true)
            }
        }
        if selectedProjectID == id {
            let nextID = projects.first?.id
            isSwitchingProjectDraft = true
            changelogDraft = nextID.flatMap { changelogDraftsByProject[$0] } ?? ""
            isSwitchingProjectDraft = false
            selectedProjectID = nextID
        }
        persist()
    }

    func rescanProject(id: UUID, afterBranchChange: Bool = false, bypassScanCache: Bool = false) async {
        guard !scanningProjectIDs.contains(id) else { return }
        guard let idx = projects.firstIndex(where: { $0.id == id }) else { return }
        let proj = projects[idx]
        scanningProjectIDs.insert(id)
        defer { scanningProjectIDs.remove(id) }

        do {
            // 为每次重扫分配独立单调代次，防止双工程并发重扫或常规刷新乱序完成时较早快照覆盖较新状态
            signingRefreshGeneration &+= 1
            let scanGeneration = signingRefreshGeneration
            let preferredScheme = afterBranchChange || proj.selectedScheme.isEmpty ? nil : proj.selectedScheme
            let preferredConfig = afterBranchChange || proj.selectedConfiguration.isEmpty ? nil : proj.selectedConfiguration
            let preferredContainer = proj.preferredContainerPath.isEmpty ? nil : proj.preferredContainerPath
            let shouldBypassCache = afterBranchChange || bypassScanCache
            let (rawResult, signingSnapshot): (ProjectScanResult, SigningAssetLoadSnapshot)
            if let customProjectScanner = projectScanLoader {
                (rawResult, signingSnapshot) = try await customProjectScanner(
                    proj.rootPath,
                    preferredScheme,
                    preferredConfig,
                    preferredContainer
                )
            } else {
                let useInjectedLoader = inMemoryOnly || isCustomStorageDirectory || hasCustomSigningAssetsLoader
                (rawResult, signingSnapshot) = try await ProjectScanner.scanProjectWithSigningSnapshot(
                    at: proj.rootPath,
                    preferredScheme: preferredScheme,
                    preferredConfiguration: preferredConfig,
                    preferredContainerPath: preferredContainer,
                    developerDir: proj.preferredXcodeDeveloperDir,
                    bypassScanCache: shouldBypassCache,
                    signingSnapshotLoader: useInjectedLoader ? signingAssetsLoader : nil
                )
            }

            // 必须先确认工程仍存活再更新全局签名状态，防止已删除工程的迟到扫描污染全局快照
            guard !Task.isCancelled, let current = projects.first(where: { $0.id == id }),
                  current.rootPath == proj.rootPath, current.selectedScheme == proj.selectedScheme,
                  current.selectedConfiguration == proj.selectedConfiguration,
                  current.preferredContainerPath == proj.preferredContainerPath,
                  current.preferredXcodeDeveloperDir == proj.preferredXcodeDeveloperDir else { return }
            if signingRefreshGeneration == scanGeneration {
                applySigningAssetSnapshot(signingSnapshot)
            }
            guard let activeIdx = projects.firstIndex(where: { $0.id == id }) else { return }
            let isFirstScan = projects[activeIdx].lastScan == nil
            var result = rawResult
            mergeCurrentSigningAssets(into: &result, for: projects[activeIdx])
            projects[activeIdx].rootPath = result.projectRootPath
            projects[activeIdx].lastScan = result

            // 1. 重算打包类型可用性：首次扫描或切换分支后若原打包类型在新分支下不可用，自动切为新分支支持的打包类型
            let liveAvailabilities = packagingAvailabilities(for: projects[activeIdx])
            let currentTypeStillSupported = liveAvailabilities.first(where: { $0.type == projects[activeIdx].selectedPackagingType })?.canPackage ?? false
            if (isFirstScan || (afterBranchChange && !currentTypeStillSupported)),
               let firstSupported = liveAvailabilities.first(where: \.canPackage) {
                projects[activeIdx].selectedPackagingType = firstSupported.type
            }

            // 2. 重校验 Scheme（若新分支移除了旧 Scheme，自动切换为新分支主 Scheme）
            if projects[activeIdx].selectedScheme.isEmpty || !result.allSchemes.contains(projects[activeIdx].selectedScheme) {
                projects[activeIdx].selectedScheme = result.primarySchemes.first ?? result.allSchemes.first ?? ""
            }

            // 3. 重校验 Build Configuration
            if projects[activeIdx].selectedConfiguration.isEmpty || !result.configurations.contains(projects[activeIdx].selectedConfiguration) {
                if let avail = liveAvailabilities.first(where: { $0.type == projects[activeIdx].selectedPackagingType }),
                   result.configurations.contains(avail.recommendedConfiguration) {
                    projects[activeIdx].selectedConfiguration = avail.recommendedConfiguration
                } else {
                    projects[activeIdx].selectedConfiguration = result.configurations.first ?? "Debug"
                }
            }

            // 4. 重校验手动签名证书与描述文件（仅手动模式受控匹配；非手动模式绝不篡改用户已保存的主目标或扩展手签绑定）
            if projects[activeIdx].signingMode == .manual {
                autoMatchManualSigning(for: &projects[activeIdx])
            }

            if var settledScan = projects[activeIdx].lastScan {
                recomputeDerivedSigningFields(in: &settledScan, for: projects[activeIdx])
                projects[activeIdx].lastScan = settledScan
            }
            invalidateSigningEvaluationCaches()

            // 5. 重校验分发渠道与 dSYM 符号表合法性（防止旧配置与新分支打包类型 / 新 Bundle ID 不匹配），并自动回填同 Bundle ID 的工程关联
            if !result.bundleIdentifier.isEmpty {
                for i in dsymUploadConfigs.indices where dsymUploadConfigs[i].boundProjectID == nil {
                    if dsymUploadConfigs[i].normalizedBoundBundleID.caseInsensitiveCompare(result.bundleIdentifier) == .orderedSame {
                        dsymUploadConfigs[i].boundProjectID = id
                    }
                }
            }
            sanitizeDistributionSelection(for: &projects[activeIdx])
            sanitizeDSYMSelection(for: &projects[activeIdx])

            // 6. 切换分支后清空旧分支遗留的更新说明草稿与历史报错横幅，避免错发旧分支变更说明
            if afterBranchChange && selectedProjectID == id {
                changelogDraft = ""
                if !isBuilding {
                    buildStatus = .idle
                    latestBuildError = nil
                }
            }

            persist()
            if afterBranchChange {
                let branchLabel = result.gitInfo.currentBranch.isEmpty ? "目标分支" : result.gitInfo.currentBranch
                showToast("已切换至「\(branchLabel)」并完成工程与配置全量重扫 (v\(result.marketingVersion))")
            } else {
                showToast("已完成「\(result.effectiveDisplayName)」全面扫描")
            }
        } catch {
            guard !Task.isCancelled else { return }
            showToast("「\(proj.displayTitle)」\(error.localizedDescription)", isError: true)
            if let freshIdx = projects.firstIndex(where: { $0.id == id }), projects[freshIdx].lastScan == nil {
                projects.remove(at: freshIdx)
                if selectedProjectID == id {
                    selectedProjectID = projects.first?.id
                }
                persist()
            }
        }
    }

    func updateProject(_ id: UUID, mutate: (inout IOSProjectRecord) -> Void) {
        guard let idx = projects.firstIndex(where: { $0.id == id }) else { return }
        mutate(&projects[idx])
        persist()
    }

    func updateSigningMode(for projectID: UUID, to newMode: SigningMode) {
        updateProject(projectID) { project in
            project.signingMode = newMode
            if newMode == .manual {
                autoMatchManualSigning(for: &project)
            }
        }
    }

    /// 切换 Scheme 时自动触发轻量 BuildSettings 热刷新（多环境/多 Flavor 工程实时同步 Bundle ID、版本号、Team、描述文件与扩展 Target）
    func updateScheme(for projectID: UUID, to newScheme: String) {
        guard let proj = projects.first(where: { $0.id == projectID }), proj.selectedScheme != newScheme else { return }
        updateProject(projectID) { $0.selectedScheme = newScheme }
        if !inMemoryOnly {
            Task { await refreshBuildContext(for: projectID) }
        }
    }

    /// 切换 Build Configuration（Debug/Staging/Release 等）时自动触发轻量热刷新
    func updateConfiguration(for projectID: UUID, to newConfig: String) {
        guard let proj = projects.first(where: { $0.id == projectID }), proj.selectedConfiguration != newConfig else { return }
        updateProject(projectID) { $0.selectedConfiguration = newConfig }
        if !inMemoryOnly {
            Task { await refreshBuildContext(for: projectID) }
        }
    }

    /// 轻量热刷新：仅针对当前选中的 Scheme 与 Configuration 拉取 BuildSettings 并同步扩展与签名匹配
    @discardableResult
    func refreshBuildContext(for projectID: UUID) async -> Bool {
        guard let proj = projects.first(where: { $0.id == projectID }),
              let scan = proj.lastScan else { return false }
        let scheme = proj.selectedScheme.isEmpty ? scan.activeScheme : proj.selectedScheme
        let config = proj.selectedConfiguration.isEmpty ? scan.activeConfiguration : proj.selectedConfiguration
        guard !scheme.isEmpty, !config.isEmpty else { return false }

        let request = UUID()
        buildContextRequests[projectID] = request
        defer {
            if buildContextRequests[projectID] == request { buildContextRequests.removeValue(forKey: projectID) }
        }

        let refreshed: ProjectScanResult?
        if let customRefresher = buildContextRefreshLoader {
            refreshed = await customRefresher(scan, scheme, config)
        } else {
            refreshed = await ProjectScanner.refreshBuildContext(
                for: scan,
                scheme: scheme,
                configuration: config,
                developerDir: proj.preferredXcodeDeveloperDir
            )
        }
        guard buildContextRequests[projectID] == request,
              let freshIdx = projects.firstIndex(where: { $0.id == projectID }),
              !Task.isCancelled, projects[freshIdx].preferredXcodeDeveloperDir == proj.preferredXcodeDeveloperDir,
              projects[freshIdx].lastScan?.scannedAt == scan.scannedAt else { return false }
        // 避免并发切换时旧结果覆盖新选择
        guard projects[freshIdx].selectedScheme == scheme || projects[freshIdx].selectedScheme.isEmpty,
              projects[freshIdx].selectedConfiguration == config || projects[freshIdx].selectedConfiguration.isEmpty else {
            return false
        }
        guard var refreshed else {
            updateProject(projectID) {
                $0.selectedScheme = scan.activeScheme
                $0.selectedConfiguration = scan.activeConfiguration
            }
            showToast("无法读取新配置，已恢复上次扫描的设置。请检查 Xcode 依赖后重试。", isError: true)
            return false
        }
        // 合并当前最新全局签名资产到热切换结果中，彻底防止在途切换把刚回填的签名资产重新写回为空/过期旧值
        mergeCurrentSigningAssets(into: &refreshed, for: projects[freshIdx])
        projects[freshIdx].lastScan = refreshed
        if projects[freshIdx].signingMode == .manual {
            autoMatchManualSigning(for: &projects[freshIdx])
        }
        if var settledScan = projects[freshIdx].lastScan {
            recomputeDerivedSigningFields(in: &settledScan, for: projects[freshIdx])
            projects[freshIdx].lastScan = settledScan
        }
        invalidateSigningEvaluationCaches()
        sanitizeDistributionSelection(for: &projects[freshIdx])
        sanitizeDSYMSelection(for: &projects[freshIdx])
        persist()
        return true
    }

    /// 切换同一仓库下的工程容器（多 .xcworkspace / .xcodeproj Monorepo 支持）
    func selectContainer(for projectID: UUID, containerPath: String) async {
        updateProject(projectID) { project in
            project.preferredContainerPath = containerPath
        }
        await rescanProject(id: projectID, afterBranchChange: true)
    }

    func updatePackagingType(for projectID: UUID, to newType: PackagingType) {
        var toastNote: String? = nil
        var configChanged = false
        updateProject(projectID) { project in
            let prevConfig = project.selectedConfiguration
            project.selectedPackagingType = newType
            if let scan = project.lastScan,
               let avail = scan.availablePackagingTypes.first(where: { $0.type == newType }),
               scan.configurations.contains(avail.recommendedConfiguration) {
                project.selectedConfiguration = avail.recommendedConfiguration
            }
            configChanged = (project.selectedConfiguration != prevConfig)

            // 手动签名模式下，切换打包类型后自动匹配对应类型的证书与描述文件
            if project.signingMode == .manual {
                autoMatchManualSigning(for: &project)
            }

            // 严格按「先选打包类型 -> 分发方式可选」规则处理：
            // 1. 若原选分发渠道与新打包类型不兼容（例如 TestFlight ↔ 蒲公英），安全回退为「仅本地打包（不上传）」
            //    绝不擅自替用户勾选云端上传，由用户按本次发版需求自主决定是否上传
            let currentDist = project.selectedDistributionID.flatMap { id in
                distributionProfiles.first(where: { $0.id == id && $0.isEnabled && $0.isConfigured })
            }
            let currentCompatible = currentDist?.platform.compatibility(with: newType).compatible ?? false

            if !currentCompatible && currentDist != nil {
                project.selectedDistributionID = nil
                let hasCompatibleReady = compatibleDistributions(for: newType).contains(where: \.isConfigured)
                if hasCompatibleReady {
                    toastNote = "已切换为 \(newType.title) 打包，原渠道不适用已重置为「仅本地打包」，如需上传可在下方按需选择"
                } else {
                    toastNote = "已切换为 \(newType.title) 打包，原渠道不适用，本次将「仅本地打包」"
                }
            } else if currentDist == nil {
                // 若此前原本就是「仅本地打包」，切换打包类型后继续尊重用户选择，保持「仅本地打包」
                project.selectedDistributionID = nil
            }
        }
        if configChanged && !inMemoryOnly {
            Task { await refreshBuildContext(for: projectID) }
        }
        if let toastNote {
            showToast(toastNote)
        }
    }

    func selectDistribution(_ distributionID: UUID?, for projectID: UUID) {
        guard let project = projects.first(where: { $0.id == projectID }) else { return }
        if let id = distributionID, let profile = distributionProfiles.first(where: { $0.id == id }) {
            guard profile.isEnabled else {
                showToast("「\(profile.name)」当前已停用，请先在「分发与通知」启用", isError: true)
                return
            }
            let compat = profile.platform.compatibility(with: project.selectedPackagingType)
            guard compat.compatible else {
                showToast(compat.reason ?? "该分发渠道与当前打包类型不兼容", isError: true)
                return
            }
            if let warn = profile.configurationWarning {
                showToast("无法选中「\(profile.name)」：\(warn)", isError: true)
                return
            }
        }
        updateProject(projectID) { $0.selectedDistributionID = distributionID }
    }

    // MARK: - Build Presets (快捷打包方案)

    func saveCurrentConfigAsPreset(name: String, for projectID: UUID) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let proj = projects.first(where: { $0.id == projectID }) else { return }

        let preset = makeBuildPreset(from: proj, name: trimmed)
        updateProject(projectID) { p in
            p.presets.removeAll { $0.name == trimmed }
            p.presets.insert(preset, at: 0)
        }
        showToast("已保存快捷打包方案「\(trimmed)」")
    }

    private func makeBuildPreset(from proj: IOSProjectRecord, name: String) -> BuildPreset {
        BuildPreset(
            name: name,
            packagingType: proj.selectedPackagingType,
            scheme: proj.selectedScheme,
            configuration: proj.selectedConfiguration,
            signingMode: proj.signingMode,
            fastPackForDev: proj.fastPackForDev,
            cleanBeforeBuild: proj.cleanBeforeBuild,
            autoIncrementBuild: proj.buildIncrementStrategy == .writeToSource,
            namingRule: proj.namingRule,
            selectedDistributionID: proj.selectedDistributionID,
            selectedBotIDs: proj.selectedBotIDs,
            selectedEmailIDs: proj.selectedEmailIDs,
            selectedDSYMUploadIDs: proj.selectedDSYMUploadIDs,
            environmentTag: proj.environmentTag,
            buildIncrementStrategy: proj.buildIncrementStrategy,
            customXcodeDeveloperDir: proj.preferredXcodeDeveloperDir,
            extraXcodebuildArgs: proj.extraXcodebuildArgs,
            flutterFlavor: proj.flutterFlavor,
            flutterDartDefineFile: proj.flutterDartDefineFile,
            flutterObfuscate: proj.flutterObfuscate,
            iconBadge: proj.iconBadge,
            derivedDataPolicy: proj.derivedDataPolicy,
            runUnitTestsBeforeBuild: proj.runUnitTestsBeforeBuild
        )
    }

    /// 一键启动时必须等新 Scheme 与工具链的扫描结果生效，避免沿用原工程签名。
    /// - Parameters:
    ///   - preset: 保存的打包配置。
    ///   - projectID: 方案所属工程。
    ///   - startAfterRefresh: 是否在配置复核成功后发起一次打包。
    func applyPreset(_ preset: BuildPreset, for projectID: UUID, startAfterRefresh: Bool = false) {
        if startAfterRefresh {
            guard !isBuildLaunchBusy, projects.first(where: { $0.id == projectID })?.presets.contains(preset) == true else {
                showToast("已有任务或方案已变化，未启动打包", isError: true)
                return
            }
            if let target = preset.selectedDistributionID,
               !distributionProfiles.contains(where: { $0.id == target && $0.isEnabled && $0.isConfigured && $0.platform.compatibility(with: preset.packagingType).compatible }) {
                showToast("方案的分发目标不可用，请重新确认", isError: true)
                return
            }
        }
        var contextChanged = false
        updateProject(projectID) { p in
            let prevScheme = p.selectedScheme
            let prevConfig = p.selectedConfiguration
            let previousToolchain = p.preferredXcodeDeveloperDir
            p.restoreBuildOptions(preset)
            contextChanged = p.selectedScheme != prevScheme || p.selectedConfiguration != prevConfig
                || p.preferredXcodeDeveloperDir != previousToolchain
            if p.signingMode == .manual { autoMatchManualSigning(for: &p) }
            if let distID = preset.selectedDistributionID,
               let dist = distributionProfiles.first(where: { $0.id == distID }),
               dist.isEnabled,
               dist.isConfigured,
               dist.platform.compatibility(with: preset.packagingType).compatible {
                p.selectedDistributionID = distID
            } else {
                p.selectedDistributionID = nil
            }
            p.selectedBotIDs = preset.selectedBotIDs.filter { id in
                botConfigs.contains(where: { $0.id == id })
            }
            p.selectedEmailIDs = preset.selectedEmailIDs.filter { id in
                emailConfigs.contains(where: { $0.id == id })
            }
            p.selectedDSYMUploadIDs = preset.selectedDSYMUploadIDs.filter { id in
                dsymUploadConfigs.contains(where: { $0.id == id })
            }
        }
        showToast("已应用打包方案「\(preset.name)」")
        guard contextChanged && (!inMemoryOnly || buildContextRefreshLoader != nil) else {
            if startAfterRefresh { requestStartBuild(for: projectID) }
            return
        }
        guard let pending = projects.first(where: { $0.id == projectID }) else { return }
        let expected = makeBuildPreset(from: pending, name: preset.name)
        if startAfterRefresh { isPreparingPreset = true }
        Task { [weak self] in
            guard let self else { return }
            let refreshed = await self.refreshBuildContext(for: projectID)
            guard startAfterRefresh else { return }
            self.isPreparingPreset = false
            guard refreshed, let current = self.projects.first(where: { $0.id == projectID }),
                  current.presets.contains(preset), self.queuedOptionsMatch(current, expected: expected),
                  current.lastScan?.activeScheme == current.selectedScheme,
                  current.lastScan?.activeConfiguration == current.selectedConfiguration,
                  self.effectiveSelectedDistribution(for: current)?.id == preset.selectedDistributionID else {
                self.showToast("方案或工程配置未能确认，已停止打包", isError: true)
                return
            }
            self.requestStartBuild(for: projectID)
        }
    }

    func deletePreset(id: UUID, for projectID: UUID) {
        updateProject(projectID) { p in
            p.presets.removeAll { $0.id == id }
        }
        showToast("已删除打包方案")
    }

    // MARK: - IPA Static Inspector

    func presentOpenIPAPanel() {
        let panel = NSOpenPanel()
        panel.title = "选择要分析体检的 .ipa 安装包"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.item]
        if panel.runModal() == .OK, let url = panel.url {
            inspectIPA(at: url.path)
        }
    }

    func inspectIPA(at path: String) {
        ipaToolboxSection = 0
        navigate(to: .ipaInspector)
        isInspectingIPA = true
        ipaInspectionError = nil
        ipaDiffReport = nil
        Task {
            do {
                let result = try await IPAInspectorService.inspect(ipaPath: path)
                self.ipaInspection = result
                self.isInspectingIPA = false
                self.showToast("已完成 \(result.fileName) 静态体检")
            } catch {
                self.ipaInspectionError = error.localizedDescription
                self.isInspectingIPA = false
                self.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func presentCompareIPAPanel() {
        let panel = NSOpenPanel()
        panel.title = "选择用于对比的基线 .ipa 安装包（旧版本）"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.item]
        if panel.runModal() == .OK, let url = panel.url {
            compareCurrentIPA(withBaselineAt: url.path)
        }
    }

    func compareCurrentIPA(withBaselineAt baselinePath: String) {
        guard let current = ipaInspection else {
            showToast("请先体检一份当前 IPA 文件", isError: true)
            return
        }
        guard baselinePath != current.ipaPath else {
            showToast("不能与同一个 IPA 文件进行对比", isError: true)
            return
        }
        isComparingIPA = true
        Task {
            do {
                let baseline = try await IPAInspectorService.inspect(ipaPath: baselinePath)
                let report = IPAInspectorService.diff(baseline: baseline, current: current)
                self.ipaDiffReport = report
                self.isComparingIPA = false
                self.showToast("已完成与 \(baseline.fileName) 的体积与配置对比")
            } catch {
                self.isComparingIPA = false
                self.showToast("对比失败：\(error.localizedDescription)", isError: true)
            }
        }
    }

    func clearIPADiff() {
        ipaDiffReport = nil
    }

    func clearIPAInspection() {
        ipaInspection = nil
        ipaDiffReport = nil
        ipaInspectionError = nil
        showToast("已清空当前 IPA 体检结果")
    }

    // MARK: - Quick Fix & Provisioning Profile Import

    func performQuickAction(_ action: ReadinessQuickAction, for projectID: UUID) {
        switch action {
        case .podInstall:
            Task { await runPodInstall(for: projectID) }
        case .flutterPubGet:
            Task { await runFlutterPubGet(for: projectID) }
        case .nodeInstall:
            Task { await runNodeInstall(for: projectID) }
        case .switchToManualSigning:
            updateSigningMode(for: projectID, to: .manual)
            navigate(to: .build, projectID: projectID)
            showReadinessBlockerSheet = false
            showToast("已切换为手动签名模式，已尝试自动匹配本地证书与描述文件")
        case .switchToSupportedPackagingType:
            if let proj = projects.first(where: { $0.id == projectID }),
               let supported = packagingAvailabilities(for: proj).first(where: \.canPackage) {
                updatePackagingType(for: projectID, to: supported.type)
                showReadinessBlockerSheet = false
                showToast("已切换为本机支持的「\(supported.type.title)」打包类型")
            }
        case .importProvisioningProfile:
            importProvisioningProfile(for: projectID)
            showReadinessBlockerSheet = false
        case .openInXcode:
            if let proj = projects.first(where: { $0.id == projectID }) {
                openInXcode(project: proj)
            }
            showReadinessBlockerSheet = false
        case .rescan:
            Task {
                await refreshSigningAssets(force: true)
                await rescanProject(id: projectID)
            }
        }
    }

    func importProvisioningProfile(for projectID: UUID) {
        let panel = NSOpenPanel()
        panel.title = "导入本地描述文件 (.mobileprovision)"
        panel.message = "导入后将自动安装至本机 Xcode 描述文件目录并关联到当前手动签名"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.item]
        if panel.runModal() == .OK, let url = panel.url {
            Task {
                if let profile = await ProjectScanner.importProvisioningProfile(from: url.path) {
                    updateProject(projectID) { proj in
                        proj.signingMode = .manual
                        proj.manualProfileUUID = profile.uuid
                        if !profile.teamID.isEmpty {
                            proj.manualTeamID = profile.teamID
                        }
                    }
                    await rescanProject(id: projectID)
                    await refreshSigningAssets()
                    showToast("已导入描述文件「\(profile.name)」(\(profile.profileType.rawValue))")
                } else {
                    showToast("无法解析所选描述文件，请确认是有效的 .mobileprovision 文件", isError: true)
                }
            }
        }
    }

    func runPodInstall(for projectID: UUID) async {
        guard let proj = projects.first(where: { $0.id == projectID }) else { return }
        let iosDir = proj.lastScan?.iosProjectDirectory ?? proj.rootPath
        repairingProjectIDs.insert(projectID)
        defer { repairingProjectIDs.remove(projectID) }

        showToast("正在执行 pod install...")
        let podCmd = "if command -v pod >/dev/null 2>&1; then env -u BUNDLE_GEMFILE -u RUBYOPT pod install; elif [ -f Gemfile ] || [ -f ../Gemfile ]; then bundle exec pod install; else pod install; fi"
        let res = await ShellRunner.runShell(podCmd, workingDirectory: iosDir)
        if res.succeeded {
            showToast("pod install 完成，正在重新体检")
            await rescanProject(id: projectID)
        } else {
            showToast("pod install 失败，请检查 Podfile 或网络环境", isError: true)
        }
    }

    func runFlutterPubGet(for projectID: UUID) async {
        guard let proj = projects.first(where: { $0.id == projectID }) else { return }
        repairingProjectIDs.insert(projectID)
        defer { repairingProjectIDs.remove(projectID) }

        showToast("正在执行 flutter pub get...")
        let res = await ShellRunner.runShell("flutter pub get", workingDirectory: proj.rootPath)
        if res.succeeded {
            showToast("flutter pub get 完成，正在重新体检")
            await rescanProject(id: projectID)
        } else {
            showToast("flutter pub get 失败，请确认本机已安装 Flutter SDK", isError: true)
        }
    }

    func runNodeInstall(for projectID: UUID) async {
        guard let proj = projects.first(where: { $0.id == projectID }) else { return }
        let pm = proj.lastScan?.dependencyStatus.reactNativePackageManager ?? "npm"
        repairingProjectIDs.insert(projectID)
        defer { repairingProjectIDs.remove(projectID) }

        showToast("正在执行 \(pm) install...")
        let res = await ShellRunner.runShell("\(pm) install", workingDirectory: proj.rootPath)
        if res.succeeded {
            showToast("\(pm) install 完成，正在重新体检")
            await rescanProject(id: projectID)
        } else {
            showToast("\(pm) install 失败，请确认 Node 环境", isError: true)
        }
    }

    func saveVersionAndBuild(for projectID: UUID, version: String, build: String) async {
        guard let proj = projects.first(where: { $0.id == projectID }),
              let scan = proj.lastScan else {
            showToast("请先完成工程扫描", isError: true)
            return
        }
        let outcome = await ProjectScanner.updateVersionAndBuildDetailed(
            projectRoot: proj.rootPath,
            xcodeprojPath: scan.xcodeprojPath,
            infoPlistPath: scan.infoPlist.path,
            newVersion: version,
            newBuild: build
        )
        if outcome.succeeded {
            showToast(outcome.message)
            await rescanProject(id: projectID)
        } else {
            showToast(outcome.message, isError: true)
        }
    }

    // MARK: - Git 分支切换、远端同步与安全拉取

    private func approveFetch(_ project: IOSProjectRecord) async -> RepositorySession.Upstream? {
        do {
            let repo = try await RepositorySession.open(project.rootPath)
            let upstream = try await repo.upstream()
            let description = "\(project.displayTitle)\n\(repo.root)\n\(upstream.address)\n\(upstream.source) → \(upstream.tracking)\n仅下载对象并更新该跟踪引用，不写 FETCH_HEAD。取消后不会回退已抓取的引用。"
            return Self.review("抓取上游", description) ? upstream : nil
        } catch {
            showToast(error.localizedDescription, isError: true)
            return nil
        }
    }

    func refreshGitStatus(for projectID: UUID, fetchRemote: Bool = false) async -> GitWorkingTreeStatus? {
        guard let proj = projects.first(where: { $0.id == projectID }) else { return nil }
        isOperatingGit = true
        defer { isOperatingGit = false }

        let status: GitWorkingTreeStatus
        if fetchRemote {
            guard let mapping = await approveFetch(proj) else { return nil }
            status = await GitService.preBuildCheck(at: proj.rootPath, fetchTimeout: 6.0, approved: mapping)
        } else {
            status = await GitService.inspectWorkingTree(at: proj.rootPath)
        }
        applyGitStatusToProject(projectID: projectID, status: status)

        if fetchRemote {
            if !status.fetchSucceeded {
                showToast("未能连接远端仓库，已刷新本地 Git 状态")
            } else if status.behindCount > 0 {
                showToast("检测到远端有 \(status.behindCount) 个新提交尚未拉取", isError: true)
            } else {
                showToast("已同步远端状态，当前分支无落后提交")
            }
        }
        return status
    }

    @discardableResult
    func pullLatestGit(for projectID: UUID) async -> (Bool, String) {
        if isBuilding && activeBuildProjectID == projectID {
            let msg = "当前工程正在打包中，禁止拉取代码"
            showToast(msg, isError: true)
            return (false, msg)
        }
        guard let proj = projects.first(where: { $0.id == projectID }) else {
            return (false, "未找到目标工程")
        }
        isOperatingGit = true
        defer { isOperatingGit = false }

        let related = await relatedProjects(proj)
        let names = related.map(\.displayTitle).joined(separator: "、")
        guard let mapping = await approveFetch(proj) else { return (false, "未抓取上游") }
        let res = await GitService.pullLatest(at: proj.rootPath, approved: mapping) { details in
            Self.review("快进本地分支", "\(names)\n\(details)")
        }
        showToast(res.message, isError: !res.succeeded)
        await refreshRelated(related)
        return res
    }

    @discardableResult
    func switchGitBranch(
        for projectID: UUID,
        to target: GitBranchItem,
        stashFirst: Bool = false
    ) async -> (Bool, String) {
        if isBuilding && activeBuildProjectID == projectID {
            let msg = "当前工程正在打包中，禁止切换 Git 分支"
            showToast(msg, isError: true)
            return (false, msg)
        }
        guard let proj = projects.first(where: { $0.id == projectID }) else {
            return (false, "未找到目标工程")
        }
        isOperatingGit = true
        defer { isOperatingGit = false }

        let res = await GitService.switchBranch(at: proj.rootPath, target: target, stashFirst: stashFirst) { Self.review("切换分支", $0) }
        if res.succeeded {
            // 切换分支成功后立即对新分支执行全量工程扫描与配置重校验
            await refreshRelated(relatedProjects(proj))
        } else {
            showToast("\(res.message)", isError: true)
        }
        return res
    }

    static func review(_ title: String, _ details: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 490, height: 235))
        let text = NSTextView(frame: scroll.bounds)
        text.isEditable = false
        text.string = details
        text.isVerticallyResizable = true
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        alert.accessoryView = scroll
        alert.addButton(withTitle: "取消").keyEquivalent = "\r"
        alert.addButton(withTitle: "确认" + title).keyEquivalent = ""
        return alert.runModal() == .alertSecondButtonReturn
    }

    func relatedProjects(_ project: IOSProjectRecord) async -> [IOSProjectRecord] {
        guard let repo = try? await RepositorySession.open(project.rootPath) else { return [project] }
        var result = [project]
        for item in projects where item.id != project.id {
            if let other = try? await RepositorySession.open(item.rootPath), other.common == repo.common { result.append(item) }
        }
        return result
    }

    func refreshRelated(_ related: [IOSProjectRecord]) async {
        for item in related {
            if pendingPreBuildGitAlert?.projectID == item.id { pendingPreBuildGitAlert = nil }
            await rescanProject(id: item.id, afterBranchChange: true, bypassScanCache: true)
        }
    }

    private func applyGitStatusToProject(projectID: UUID, status: GitWorkingTreeStatus) {
        guard let idx = projects.firstIndex(where: { $0.id == projectID }),
              var scan = projects[idx].lastScan else { return }
        scan.gitInfo.isGitRepo = status.isGitRepo
        if !status.currentBranch.isEmpty { scan.gitInfo.currentBranch = status.currentBranch }
        scan.gitInfo.upstreamBranch = status.upstreamBranch
        scan.gitInfo.hasUncommittedChanges = status.hasUncommittedChanges
        scan.gitInfo.modifiedFileCount = status.totalDirtyCount
        scan.gitInfo.stagedOrModifiedCount = status.stagedOrModifiedCount
        scan.gitInfo.untrackedCount = status.untrackedCount
        scan.gitInfo.changedFiles = status.changedFiles
        scan.gitInfo.behindCount = status.behindCount
        scan.gitInfo.aheadCount = status.aheadCount
        scan.gitInfo.hasOngoingGitOperation = status.hasOngoingGitOperation
        projects[idx].lastScan = scan
    }

    // MARK: - Build Execution with Readiness & Pre-Build Git Guard

    /// 带就绪度门禁与打包前 Git 代码卫士的打包触发入口：
    /// 1) 工程不具备打包能力时弹出阻断诊断；
    /// 2) Git 仓库打包前实时检查「未提交修改」与「未拉取远端提交」，有风险时弹窗提醒由用户确认或先拉取。
    func requestStartBuild(for projectID: UUID, bypassWarnings: Bool = false, retry: BuildRetryOption? = nil) {
        guard !isBuildLaunchBusy else {
            showToast("当前已有任务正在准备或运行", isError: true)
            return
        }
        guard projects.contains(where: { $0.id == projectID }) else { return }

        // 若全局签名资产尚未收敛或正在强制刷新中，先等待本轮刷新完成再做就绪度校验（等待期间不提前改动工程签名配置）
        if needsToWaitForSigningAssetsBeforeBuild {
            let initial = projects.first(where: { $0.id == projectID })
            isWaitingSigningGateForBuild = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.ensureSigningAssetsLoadedIfNeeded()
                self.isWaitingSigningGateForBuild = false
                guard let current = self.projects.first(where: { $0.id == projectID }),
                      let initial, current.matchesBuildSelection(initial) else {
                    self.showToast("等待期间打包配置已变化，请重新确认", isError: true)
                    return
                }
                self.requestStartBuild(for: projectID, bypassWarnings: bypassWarnings, retry: retry)
            }
            return
        }

        guard let proj = projects.first(where: { $0.id == projectID }) else { return }
        let report = readinessReport(for: proj)
        if !report.canBuild {
            showReadinessBlockerSheet = true
            return
        }

        if !bypassWarnings, proj.lastScan?.gitInfo.isGitRepo == true {
            isCheckingPreBuildGit = true
            let rootPath = proj.rootPath
            let displayName = proj.displayTitle
            Task {
                let liveStatus = await GitService.inspectWorkingTree(at: rootPath)
                self.isCheckingPreBuildGit = false
                guard self.projects.first(where: { $0.id == projectID }) == proj,
                      liveStatus.currentBranch == proj.lastScan?.gitInfo.currentBranch else {
                    self.showToast("工程或分支发生变化，请复核配置后重新打包", isError: true)
                    return
                }
                guard liveStatus.isGitRepo else {
                    self.showToast("无法确认 Git 工作区状态，请检查工程目录后重新扫描。", isError: true)
                    return
                }
                self.applyGitStatusToProject(projectID: projectID, status: liveStatus)

                if liveStatus.needsPreBuildAttention {
                    self.pendingPreBuildGitAlert = PreBuildGitAlertContext(
                        originalProject: proj,
                        projectID: projectID,
                        projectName: displayName,
                        rootPath: rootPath,
                        status: liveStatus, retry: retry
                    )
                } else {
                    self.startBuild(for: projectID, retry: retry)
                }
            }
            return
        }

        startBuild(for: projectID, retry: retry)
    }

    /// 拉取代码或切换工程配置后，旧弹窗的确认不能授权新的分支或分发目标。
    /// - Parameters:
    ///   - context: 用户打开弹窗时的工程选择。
    ///   - reviewed: 弹窗中最后一次展示的工作区状态。
    func confirmGitBuild(_ context: PreBuildGitAlertContext, reviewed: GitWorkingTreeStatus) {
        guard pendingPreBuildGitAlert?.id == context.id else { return }
        pendingPreBuildGitAlert = nil
        guard !isBuildLaunchBusy, let original = context.originalProject,
              let current = projects.first(where: { $0.id == context.projectID }),
              current.matchesBuildSelection(original), reviewed.currentBranch == context.status.currentBranch else {
            showToast("工程或分支已变化，请重新确认", isError: true)
            return
        }
        isCheckingPreBuildGit = true
        Task { [weak self] in
            let live = await GitService.inspectWorkingTree(at: context.rootPath)
            guard let self else { return }
            self.isCheckingPreBuildGit = false
            guard self.projects.first(where: { $0.id == context.projectID }) == current,
                  live.isGitRepo, live.currentBranch == reviewed.currentBranch,
                  live.changedFiles == reviewed.changedFiles,
                  live.hasOngoingGitOperation == reviewed.hasOngoingGitOperation,
                  live.behindCount == reviewed.behindCount else {
                self.showToast("工作区状态已变化，请重新检查后打包", isError: true)
                return
            }
            self.startBuild(for: context.projectID, retry: context.retry)
        }
    }

    func startBuild(for projectID: UUID, isQueuedBuild: Bool = false, retry: BuildRetryOption? = nil) {
        guard !isBuilding, !isFinalizingBuild, !isWaitingSigningGateForStartBuild,
              !isCheckingPreBuildGit, !isResolvingBuildConflict, !isWaitingSigningGateForBuild, !isPreparingPreset,
              pendingPreBuildGitAlert == nil, pendingASCBuildConflictAlert == nil,
              isQueuedBuild || !isWaitingSigningGateForQueue else { return }

        // 统一最终门禁：无论经由 requestStartBuild、自愈重试、重导归档还是外部快捷入口直达，
        // 若全局签名资产尚未收敛或正在强制刷新中，等待前绝不提前消费 pendingReexportRequest 或改动配置。
        if needsToWaitForSigningAssetsBeforeBuild {
            let initial = projects.first(where: { $0.id == projectID })
            isWaitingSigningGateForStartBuild = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.ensureSigningAssetsLoadedIfNeeded()
                self.isWaitingSigningGateForStartBuild = false
                guard let initial, let current = self.projects.first(where: { $0.id == projectID }),
                      current.matchesBuildSelection(initial) else {
                    self.pendingReexportRequest = nil
                    self.showToast("等待签名时工程配置已变化，请重新确认", isError: true)
                    if isQueuedBuild { self.finishActiveQueueItemIfNeeded(finalStatus: .failed, errorNote: "工程配置已变化") }
                    return
                }
                self.startBuild(for: projectID, isQueuedBuild: isQueuedBuild, retry: retry)
            }
            return
        }

        if !inMemoryOnly, pendingReexportRequest == nil, verifiedBuildInputs == nil,
           let original = projects.first(where: { $0.id == projectID }) {
            isCheckingPreBuildGit = true
            Task { [weak self] in
                guard let self else { return }
                await self.refreshSigningAssets(force: true)
                let toolchain = try? await DeliveryToolchain.capture(original.preferredXcodeDeveloperDir)
                let refreshed = await self.refreshBuildContext(for: projectID)
                let inputs = try? await RepositorySession.buildInputs(original.rootPath)
                let source: String?
                if let repository = try? await RepositorySession.open(original.rootPath) {
                    let status = try? await repository.git(["status", "--short", "--branch", "--untracked-files=all"])
                    let oid = try? await repository.git(["rev-parse", "--verify", "HEAD"])
                    source = status.map { (oid ?? "无提交，按本地来源核验") + "\n" + $0 }
                } else {
                    source = original.lastScan?.gitInfo.isGitRepo == true ? nil : "无 Git，确认当前本地目录为构建来源"
                }
                let currentInputs = try? await RepositorySession.buildInputs(original.rootPath)
                let spmLockOK: Bool = {
                    guard let liveScan = self.projects.first(where: { $0.id == projectID })?.lastScan,
                          liveScan.dependencyStatus.usesSPM else { return true }
                    return (try? DeliveryToolchain.packageLock(liveScan)) != nil
                }()
                self.isCheckingPreBuildGit = false
                guard refreshed, spmLockOK, let toolchain, let inputs, inputs == currentInputs, let source,
                      let current = self.projects.first(where: { $0.id == projectID }),
                      current.matchesBuildSelection(original), current.rootPath == original.rootPath,
                      !isQueuedBuild || self.buildQueue.contains(where: { $0.id == self.activeQueueItemID && $0.inputDigest == inputs && $0.toolchain == toolchain }) else {
                    self.showToast(spmLockOK ? "签名、工程输入或方案需要重新核对，请重新扫描" : "SwiftPM 依赖锁已缺失或变更，请先核对 Package.resolved", isError: true)
                    if isQueuedBuild { self.finishActiveQueueItemIfNeeded(finalStatus: .failed, errorNote: spmLockOK ? "预检输入已改变" : "SwiftPM 依赖锁校验失败") }
                    return
                }
                self.verifiedBuildInputs = inputs
                self.reviewedSource = source
                self.verifiedToolchain = toolchain
                defer { self.verifiedBuildInputs = nil; self.reviewedSource = nil; self.verifiedToolchain = nil }
                self.startBuild(for: projectID, isQueuedBuild: isQueuedBuild, retry: retry)
                if isQueuedBuild, !self.isBuilding, self.activeQueueItemID != nil {
                    self.finishActiveQueueItemIfNeeded(finalStatus: .failed, errorNote: "预检未通过")
                }
            }
            return
        }
        let reservedReexport = pendingReexportRequest
        pendingReexportRequest = nil
        if let reservedReexport, reservedReexport.projectID != projectID {
            showToast("归档重导请求与目标工程不匹配，已中止", isError: true)
            return
        }
        guard var proj = projects.first(where: { $0.id == projectID }),
              var scan = proj.lastScan else {
            showToast("请先完成工程扫描", isError: true)
            return
        }
        let originalProject = proj
        // 重导的目标和签名只对本次归档有效，不能改变下次源码打包的默认去向。
        if let reservedReexport {
            if let parent = buildHistory.first(where: { $0.id == reservedReexport.parentRecordID && $0.projectID == projectID }) {
                // 重导只复用本机签名资产，身份和扩展清单属于归档时的工程。
                scan.bundleIdentifier = parent.bundleIdentifier
                scan.marketingVersion = parent.version
                scan.buildNumber = parent.buildNumber
                scan.matchedProfiles = scan.allLocalProfiles.filter { $0.matches(bundleIdentifier: parent.bundleIdentifier) }
                scan.extensionTargets = (parent.embeddedIdentifiers ?? []).sorted().map {
                    AppExtensionTargetInfo(name: $0, bundleIdentifier: $0, productType: "com.apple.product-type.app-extension")
                }
                proj.lastScan = scan
                proj.selectedScheme = parent.scheme
                proj.selectedConfiguration = parent.configuration
            }
            proj.selectedPackagingType = reservedReexport.targetPackagingType
            sanitizeDistributionSelection(for: &proj)
            if proj.signingMode == .manual { autoMatchManualSigning(for: &proj) }
        }
        let requestedReexportArchivePath = reservedReexport?.archivePath
        let launchRoot = proj.rootPath

        // 队列及 Git 检查结束后也要复核，等待期间签名或分发条件可能已经改变。
        let report = reservedReexport == nil ? readinessReport(for: proj) : signingReadiness(for: proj)
        guard !scanningProjectIDs.contains(projectID), buildContextRequests[projectID] == nil else {
            showToast("正在读取工程配置，请稍后再试", isError: true)
            return
        }
        guard report.canBuild else {
            showToast(report.blockers.first?.detail ?? "请先解决打包阻断项", isError: true)
            return
        }

        let scheme = proj.selectedScheme.isEmpty ? (scan.primarySchemes.first ?? "") : proj.selectedScheme
        let config = proj.selectedConfiguration.isEmpty ? (scan.configurations.first ?? "Release") : proj.selectedConfiguration
        guard !scheme.isEmpty else {
            showToast("请选择有效的编译 Scheme", isError: true)
            return
        }

        let manualProfile: ProvisioningProfileInfo? = {
            if proj.signingMode == .manual {
                return scan.allLocalProfiles.first(where: { $0.uuid == proj.manualProfileUUID })
            }
            return scan.matchedProfiles.first {
                !$0.isExpired && $0.profileType == proj.selectedPackagingType.matchingProfileType
            }
        }()

        // 收集多 Target 工程的 App Extension 描述文件映射
        var resolvedExtensionProfiles: [String: ProvisioningProfileInfo] = [:]
        for ext in scan.extensionTargets {
            if let uuid = proj.extensionManualProfileUUIDs[ext.bundleIdentifier],
               let prof = scan.allLocalProfiles.first(where: {
                   $0.uuid == uuid && !$0.isExpired && $0.profileType == proj.selectedPackagingType.matchingProfileType
                       && $0.matches(bundleIdentifier: ext.bundleIdentifier) && !$0.teamID.isEmpty && $0.teamID == manualProfile?.teamID
               }) {
                resolvedExtensionProfiles[ext.bundleIdentifier] = prof
            } else if proj.signingMode != .manual {
                if let autoProf = scan.allLocalProfiles.first(where: {
                    !$0.isExpired
                        && $0.profileType == proj.selectedPackagingType.matchingProfileType
                        && $0.matches(bundleIdentifier: ext.bundleIdentifier)
                }) {
                    resolvedExtensionProfiles[ext.bundleIdentifier] = autoProf
                }
            }
        }

        // 构建批准只产生本地产物，外发必须从历史按步骤另审。
        let selectedDSYMs = effectiveSelectedDSYMUploads(for: proj)

        let managedVaultDir = ProjectScanner.managedProjectArchiveDirectory(projectName: scan.projectName, projectID: projectID)

        var preparedRequest = BuildRequest(
            projectID: proj.id,
            projectRootPath: proj.rootPath,
            iosProjectDirectory: scan.iosProjectDirectory,
            techStack: scan.dependencyStatus.techStack,
            workspacePath: scan.workspacePath,
            xcodeprojPath: scan.xcodeprojPath,
            appDisplayName: scan.effectiveDisplayName,
            projectName: scan.projectName,
            bundleIdentifier: scan.bundleIdentifier,
            scheme: scheme,
            configuration: config,
            packagingType: proj.selectedPackagingType,
            signingMode: proj.signingMode,
            projectDefaultSignStyle: scan.codeSignStyle,
            developmentTeam: proj.manualTeamID.isEmpty ? scan.developmentTeam : proj.manualTeamID,
            manualSigningIdentityName: proj.manualSigningIdentityName,
            manualProfile: manualProfile,
            extensionManualProfiles: resolvedExtensionProfiles,
            hasExtensionTargets: !scan.extensionTargets.isEmpty,
            expectedExtensionIDs: Set(scan.extensionTargets.filter { $0.productType.contains("app-extension") }.map(\.bundleIdentifier)),
            infoPlistPath: scan.infoPlist.path,
            fastPackForDev: proj.fastPackForDev,
            cleanBeforeBuild: proj.cleanBeforeBuild,
            autoIncrementBuild: proj.buildIncrementStrategy == .writeToSource,
            allowProvisioningUpdates: proj.allowProvisioningUpdates,
            includeSymbols: proj.exportIncludeSymbols,
            extraXcodebuildArgs: proj.extraXcodebuildArgs,
            preBuildScript: proj.preBuildScript,
            postBuildScript: proj.postBuildScript,
            managedVaultDirectory: managedVaultDir,
            namingRule: proj.namingRule,
            marketingVersion: scan.marketingVersion,
            buildNumber: scan.buildNumber,
            gitBranch: scan.gitInfo.currentBranch,
            changelog: effectiveChangelog(for: proj.id),
            distributions: [],
            bots: [],
            emails: [],
            dsymUploadConfigs: [],
            discoveredGoogleServicePlistPath: scan.discoveredGoogleServicePlistPath,
            discoveredFirebaseUploadSymbolsPath: scan.discoveredFirebaseUploadSymbolsPath,
            forceDwarfWithDSYM: !selectedDSYMs.isEmpty,
            customDeveloperDir: proj.preferredXcodeDeveloperDir,
            buildIncrementStrategy: proj.buildIncrementStrategy,
            environmentTag: proj.environmentTag,
            iconBadge: proj.iconBadge,
            flutterFlavor: proj.flutterFlavor,
            flutterDartDefineFile: proj.flutterDartDefineFile,
            flutterObfuscate: proj.flutterObfuscate,
            runUnitTestsBeforeBuild: proj.runUnitTestsBeforeBuild,
            useIsolatedSPMCache: proj.useIsolatedSPMCache,
            derivedDataPolicy: proj.derivedDataPolicy,
            retainLatestXCArchive: proj.retainLatestXCArchive,
            existingArchivePath: requestedReexportArchivePath,
            injectDisableUserScriptSandboxing: proj.injectDisableUserScriptSandboxing
        )

        if requestedReexportArchivePath != nil {
            preparedRequest.buildIncrementStrategy = .none
            preparedRequest.autoIncrementBuild = false
            preparedRequest.runUnitTestsBeforeBuild = false
            preparedRequest.preBuildScript = ""
            preparedRequest.cleanBeforeBuild = false
            preparedRequest.extraXcodebuildArgs = ""
            preparedRequest.gitBranch = ""
        } else {
            if proj.buildIncrementStrategy == .writeToSource && effectiveIncrement(for: proj) == .none {
                preparedRequest.buildIncrementStrategy = .none
                preparedRequest.autoIncrementBuild = false
                preparedRequest.reusesWrittenBuild = true
            }
            retry?.apply(to: &preparedRequest)
        }
        if let path = requestedReexportArchivePath {
            guard let reservedReexport, let parent = buildHistory.first(where: {
                $0.id == reservedReexport.parentRecordID && $0.projectID == projectID &&
                $0.retainedArchivePath == path && $0.evidence == reservedReexport.evidence
            }) else {
                showToast("历史归档记录已变化，请重新选择", isError: true)
                return
            }
            if parent.evidence == nil, !inMemoryOnly, !Self.review("核验旧归档", path + "\n没有原始摘要和来源，仅允许人工核验后本地重导。") { return }
            preparedRequest.parentEvidence = reservedReexport.evidence
            preparedRequest.parentRecordID = parent.id
            preparedRequest.postBuildScript = ""
        }
        let isProjectDefaultManual = proj.signingMode == .projectDefault && scan.codeSignStyle.lowercased() == "manual"
        if proj.signingMode == .manual || isProjectDefaultManual {
            let identities = scan.signingIdentities.filter { $0.name == proj.manualSigningIdentityName }
            if proj.signingMode == .manual {
                guard identities.count == 1, let identity = identities.first else {
                    showToast("手动签名身份不唯一，请重新选择证书", isError: true)
                    return
                }
                preparedRequest.signingFingerprint = identity.sha1
            } else if identities.count == 1, let identity = identities.first {
                preparedRequest.signingFingerprint = identity.sha1
            }
            if requestedReexportArchivePath == nil {
                preparedRequest.requiredCapabilities = scan.entitlements
                preparedRequest.extensionRequiredCapabilities = Dictionary(
                    uniqueKeysWithValues: scan.extensionTargets.compactMap { ext in
                        ext.entitlements.map { (ext.bundleIdentifier, $0) }
                    }
                )
            }
        }
        preparedRequest.projectDefaultSignStyle = scan.codeSignStyle
        preparedRequest.approvedInputs = verifiedBuildInputs
        preparedRequest.approvedToolchain = verifiedToolchain
        if let verifiedToolchain { preparedRequest.customDeveloperDir = verifiedToolchain.developer }
        let request = preparedRequest
        if let interceptor = buildRequestInterceptor, interceptor(request) {
            return
        }

        let reviewLines = [
            proj.displayTitle, launchRoot, scheme + " · " + config, request.packagingType.title,
            request.bundleIdentifier, request.developmentTeam, verifiedBuildInputs ?? "复用归档", requestedReexportArchivePath ?? "从源码归档",
            reviewedSource ?? request.parentEvidence?.summary ?? "旧归档未记录来源",
            requestedReexportArchivePath == nil ? request.derivedDataPolicy.title + " · " + request.derivedDataPolicy.shortSubtitle : "重导沿用原归档来源，不重新编译",
            verifiedToolchain?.version ?? "", verifiedToolchain?.sdk ?? "",
            request.manualSigningIdentityName, request.signingFingerprint ?? "", request.manualProfile?.uuid ?? "",
            request.extensionManualProfiles.map { $0.key + " · " + $0.value.uuid }.sorted().joined(separator: "\n"),
            "工具链 " + (request.customDeveloperDir.isEmpty ? "系统选择" : request.customDeveloperDir),
            "Build " + request.buildNumber + " → " + ((try? request.buildIncrementStrategy.plannedBuild(request.buildNumber)) ?? "待核对"),
            "版本策略 \(request.buildIncrementStrategy.rawValue) · 允许更新签名 \(request.allowProvisioningUpdates)",
            request.extraXcodebuildArgs, "脚本可能写文件或联网", request.preBuildScript, request.postBuildScript,
            report.warnings.map(\.detail).joined(separator: "\n"), "不含上传与通知。来源不确定时暂停交付。"
        ]
        let launchID = activeQueueItemID ?? UUID()
        guard let buildPermit = authorize("本地构建", recordID: nil, target: projectID.uuidString + "/" + launchID.uuidString,
                                          body: reviewLines.joined(separator: "\n")),
              projects.contains(originalProject), !isBuilding else {
            if isQueuedBuild {
                restorePendingQueuedProjectIfNeeded(for: activeQueueItemID)
                finishActiveQueueItemIfNeeded(finalStatus: .cancelled, errorNote: "未批准")
            }
            return
        }
        if isQueuedBuild { pendingQueuedRestore = nil }
        let postBuildBinding = PostBuildWorkflowBinding.resolveForBuildLaunch(
            project: proj,
            isQueuedBuild: isQueuedBuild,
            isArchiveReexport: requestedReexportArchivePath != nil
        )

        let cancelBox = ProcessCancellationBox()
        activeCancellationBox = cancelBox
        activeBuildProjectID = projectID
        lastBuildProjectID = projectID
        currentBuildStage = .prepare
        currentStageSubtitle = "正在初始化构建环境..."
        currentStageTimings = []
        activeStageStartedAt = Date()
        buildProgress = 0.03
        buildStartedAt = Date()
        buildStatus = .running
        logStore.clear()
        latestBuildError = nil
        latestBuildDiagnostics = []
        latestBuildRecord = nil

        let targetLogStore = logStore
        let liveRedactionRules = currentLogRedactionRules()
        let callbacks = BuildEngineCallbacks(
            onStageChange: { [weak self] stage, subtitle in
                let weakStore = self
                Task { @MainActor in
                    if weakStore?.currentBuildStage != stage {
                        weakStore?.activeStageStartedAt = Date()
                    }
                    weakStore?.currentBuildStage = stage
                    weakStore?.currentStageSubtitle = subtitle
                }
            },
            onProgress: { [weak self] progress in
                let weakStore = self
                Task { @MainActor in
                    weakStore?.buildProgress = max(weakStore?.buildProgress ?? 0, min(1.0, progress))
                }
            },
            onLog: { level, text in
                let scrubbed = BuildLogArchiveStore.sanitize(
                    text,
                    knownSecrets: liveRedactionRules.secrets,
                    customHeaderNames: liveRedactionRules.customHeaderNames
                )
                targetLogStore.enqueueFromBackground(level: level, text: scrubbed)
            },
            onStageTimings: { [weak self] timings in
                let weakStore = self
                Task { @MainActor in
                    weakStore?.currentStageTimings = timings
                }
            },
            onPromoteLegacyDerivedData: { [weak self] in
                let weakStore = self
                Task { @MainActor in
                    guard let weakStore else { return }
                    weakStore.updateProject(projectID) { proj in
                        if proj.derivedDataPolicy == .legacyUnset {
                            proj.derivedDataPolicy = .persistentIsolated
                        }
                    }
                    weakStore.showToast("检测到 Xcode 占锁并已通过隔离缓存编译成功，已为本工程记忆持久化隔离策略（可在打包设置随时改回）")
                }
            }
        )

        activeBuildTask = Task { [weak self] in
            var record = await BuildEngine.execute(
                request: request,
                cancellationBox: cancelBox,
                callbacks: callbacks
            )
            guard let self else { return }
            self.activeBuildTask = nil
            self.isFinalizingBuild = true
            // 计算与同工程上一次成功产物的体积增减（用于自动包体膨胀预警）
            var sizeAlert: SizeRegressionAlert? = nil
            if record.status == .succeeded, let currBytes = record.ipaSizeBytes {
                let prevBytes = self.buildHistory.first {
                    $0.projectID == projectID && $0.bundleIdentifier == record.bundleIdentifier && $0.packagingType == record.packagingType && $0.status == .succeeded && ($0.ipaSizeBytes ?? 0) > 0
                }?.ipaSizeBytes
                if let prevBytes {
                    record.sizeDeltaFromPreviousBytes = currBytes - prevBytes
                    sizeAlert = BuildGovernanceService.evaluateSizeRegression(currentBytes: currBytes, previousBytes: prevBytes)
                }
            }
            self.logStore.flushBufferedLines()
            self.activeCancellationBox = nil
            self.activeBuildProjectID = nil
            self.activeStageStartedAt = nil
            self.buildStatus = record.status
            self.latestBuildError = record.errorSummary
            self.latestBuildDiagnostics = record.diagnostics
            self.currentStageTimings = record.stageTimings
            self.latestBuildRecord = record
            self.buildProgress = record.status == .succeeded ? 1.0 : self.buildProgress
            if let ipa = record.ipaPath {
                self.fileAvailability.setKnown(true, forPath: ipa)
            }
            if let dsym = record.dsymZipPath {
                self.fileAvailability.setKnown(true, forPath: dsym)
            }
            if request.existingArchivePath == nil, let retained = record.retainedArchivePath {
                self.fileAvailability.setKnown(true, forPath: retained)
                if record.status == .succeeded {
                    self.retirePreviousArchives(for: projectID, keeping: retained, directory: request.managedVaultDirectory)
                }
            }
            self.stageNewBuildLogIfNeeded(for: record)
            if let index = self.deliveryState.attempts.firstIndex(where: { $0.id == buildPermit }) {
                self.deliveryState.attempts[index].resultRecordID = record.id
                self.deliveryState.attempts[index].confirmed = record.status == .succeeded
                self.deliveryState.attempts[index].rejected = record.status != .succeeded
            }
            self.buildHistory.insert(record, at: 0)
            // 仅限制无产物的诊断条目，避免第 101 次构建把仍存在的文件误标为孤立文件。
            var diagnostics = 0
            self.buildHistory.removeAll { item in
                guard item.ipaPath == nil, item.dsymZipPath == nil, item.retainedArchivePath == nil else { return false }
                diagnostics += 1
                return diagnostics > 100
            }
            self.persist()

            await self.refreshManagedVaultSize()
            NotificationService.notifyBuildFinished(record: record)

            // 同步写入全局活动中心，让构建成功/失败动态可追溯、可一键重试
            switch record.status {
            case .succeeded:
                let sizeLabel = record.formattedFileSize
                self.activityCenter.record(
                    category: .build,
                    status: .succeeded,
                    title: "\(record.projectName) v\(record.version) (\(record.buildNumber)) 打包完成",
                    detail: "\(record.packagingType.shortTitle) · \(sizeLabel)",
                    projectID: projectID
                )
            case .failed:
                weak let weakSelf = self
                self.activityCenter.record(
                    category: .build,
                    status: .failed,
                    title: "\(record.projectName) 打包失败",
                    detail: record.errorSummary ?? "请查看构建日志与诊断建议",
                    projectID: projectID,
                    retryActionKey: "rebuild-\(projectID.uuidString)",
                    retryHandler: {
                        weakSelf?.requestStartBuild(for: projectID)
                    }
                )
            case .cancelled:
                self.activityCenter.record(
                    category: .build,
                    status: .warning,
                    title: "\(record.projectName) 打包已中止",
                    projectID: projectID
                )
            default:
                break
            }

            switch record.status {
            case .succeeded:
                if let failedBot = record.botOutcomes.first(where: { !$0.succeeded }) {
                    self.showToast("打包成功，但「\(failedBot.botName)」推送失败：\(failedBot.message)", isError: true)
                } else if let failedEmail = record.emailOutcomes.first(where: { !$0.succeeded }) {
                    self.showToast("打包成功，但邮件「\(failedEmail.configName)」发送失败：\(failedEmail.message)", isError: true)
                } else if let message = record.errorSummary {
                    self.showToast(message, isError: true)
                } else if let alert = sizeAlert, alert.isRegression {
                    self.showToast(alert.summary, isError: true)
                } else {
                    self.showToast("\(record.ipaFileName) 打包成功 (\(record.formattedFileSize))")
                }
                self.startTrackingTestFlightBuildIfNeeded(record: record, request: request)
                if postBuildBinding.isActive, Self.review("执行后置操作", record.projectName + " · " + record.ipaFileName) {
                    await self.executePostBuildWorkflow(binding: postBuildBinding, record: record)
                }
            case .failed:
                self.showToast("打包失败，请查看关键错误诊断与实时日志", isError: true)
            case .cancelled:
                self.showToast("已中止当前打包任务")
            default:
                break
            }

            if request.existingArchivePath == nil, request.buildIncrementStrategy == .writeToSource,
               record.buildNumber != request.buildNumber {
                await self.rescanProject(id: projectID)
            }
            // 若本次任务来自批量打包队列，同步回写状态并在非手动中止时自动流转下一项
            self.isFinalizingBuild = false
            self.finishActiveQueueItemIfNeeded(finalStatus: record.status, errorNote: record.errorSummary)
        }
    }

    // MARK: - v1.0.6 多任务批量打包队列

    var pendingQueueCount: Int {
        buildQueue.filter { $0.status == .queued }.count
    }

    @discardableResult
    func enqueueBuild(
        projectID: UUID,
        packagingType: PackagingType? = nil,
        scheme: String? = nil,
        configuration: String? = nil,
        presetID: UUID? = nil,
        presetName: String? = nil,
        autoStart: Bool = false
    ) -> BuildQueueItem? {
        guard let proj = projects.first(where: { $0.id == projectID }) else { return nil }
        guard let scan = proj.lastScan else {
            showToast("「\(proj.displayTitle)」尚未完成工程扫描，暂无法加入队列", isError: true)
            return nil
        }

        let sourcePreset = presetID.flatMap { id in proj.presets.first { $0.id == id } }
        let targetType = packagingType ?? sourcePreset?.packagingType ?? proj.selectedPackagingType
        // 首轮签名资产尚未加载完成时不提前按空表误拒入队，交由出队前等待收敛后再校验
        if !(signingAssetsLoadState.isPending && shouldAutoLoadSigningAssetsBeforeBuild) {
            let availabilities = packagingAvailabilities(for: proj)
            if let avail = availabilities.first(where: { $0.type == targetType }), !avail.canPackage {
                showToast("无法加入队列：\(avail.blockingReason ?? "\(targetType.title) 当前不可打包")", isError: true)
                return nil
            }
        }

        let scheme = scheme ?? sourcePreset?.scheme
        let configuration = configuration ?? sourcePreset?.configuration
        let targetScheme = (scheme?.isEmpty == false ? scheme : nil)
            ?? (proj.selectedScheme.isEmpty ? scan.primarySchemes.first ?? scan.allSchemes.first ?? "" : proj.selectedScheme)
        let targetConfig = (configuration?.isEmpty == false ? configuration : nil)
            ?? (proj.selectedConfiguration.isEmpty ? (targetType == .development ? "Debug" : "Release") : proj.selectedConfiguration)

        var queued = sourcePreset
            ?? makeBuildPreset(from: proj, name: "本次配置")
        queued.packagingType = targetType
        queued.scheme = targetScheme
        queued.configuration = targetConfig
        if targetType != proj.selectedPackagingType && presetID == nil,
           let channel = distributionProfiles.first(where: { $0.id == queued.selectedDistributionID }),
           !channel.platform.compatibility(with: targetType).compatible {
            queued.selectedDistributionID = nil
            queued.selectedBotIDs = []
            queued.selectedEmailIDs = []
        }
        let item = BuildQueueItem(
            projectID: proj.id,
            projectName: proj.displayTitle,
            packagingType: targetType,
            scheme: targetScheme,
            configuration: targetConfig,
            presetID: presetID,
            presetName: presetName,
            queuedPreset: presetID == nil ? queued : sourcePreset,
            sourceBranch: scan.gitInfo.currentBranch,
            status: .queued
        )
        var pendingItem = item
        if !inMemoryOnly { pendingItem.note = "正在采集输入，完成前尚未入队" }
        buildQueue.append(pendingItem)
        if !inMemoryOnly {
            let captureTask = Task { [weak self, id = item.id, path = proj.rootPath] in
                defer { self?.pendingQueueInputCaptures.removeValue(forKey: id) }
                let initial = try? await RepositorySession.buildInputs(path)
                let toolchain = try? await DeliveryToolchain.capture(item.queuedPreset?.customXcodeDeveloperDir ?? proj.preferredXcodeDeveloperDir)
                let final = try? await RepositorySession.buildInputs(path)
                let digest = toolchain != nil && initial == final ? initial : nil
                guard let self, let index = self.buildQueue.firstIndex(where: { $0.id == id && $0.status == .queued }) else { return }
                self.buildQueue[index].toolchain = toolchain
                self.buildQueue[index].inputDigest = digest
                self.buildQueue[index].note = digest == nil ? "工具链不可用或输入有变，请复验后重新入队" : (toolchain?.sdk ?? "")
                if digest == nil { self.buildQueue[index].status = .failed }
            }
            pendingQueueInputCaptures[item.id] = captureTask
        }
        showToast("已加入打包队列：\(item.projectName) · \(item.packagingType.shortTitle)（待执行 \(pendingQueueCount) 项）")
        return item
    }

    @discardableResult
    func enqueuePreset(_ preset: BuildPreset, for projectID: UUID, autoStart: Bool = false) -> BuildQueueItem? {
        guard projects.first(where: { $0.id == projectID })?.presets.contains(preset) == true else {
            showToast("方案已变更或删除，请重新选择", isError: true)
            return nil
        }
        return enqueueBuild(
            projectID: projectID,
            packagingType: preset.packagingType,
            scheme: preset.scheme,
            configuration: preset.configuration,
            presetID: preset.id,
            presetName: preset.name,
            autoStart: autoStart
        )
    }

    func removeQueueItem(id: UUID) {
        guard let idx = buildQueue.firstIndex(where: { $0.id == id }) else { return }
        guard buildQueue[idx].status != .running else {
            showToast("正在执行中的任务请点击「中止」停止", isError: true)
            return
        }
        pendingQueueInputCaptures.removeValue(forKey: id)?.cancel()
        buildQueue.remove(at: idx)
    }

    /// 仅清理指定冻结快照内且仍处于待执行状态的队列项（未传快照时清理全部排队项）。
    func clearPendingQueue(onlyIDs: Set<UUID>? = nil) {
        for item in buildQueue where item.status == .queued {
            if let onlyIDs, !onlyIDs.contains(item.id) { continue }
            pendingQueueInputCaptures.removeValue(forKey: item.id)?.cancel()
        }
        buildQueue.removeAll { item in
            guard item.status == .queued else { return false }
            if let onlyIDs { return onlyIDs.contains(item.id) }
            return true
        }
        if activeQueueItemID == nil { isQueueSessionActive = false }
        showToast("已清空排队中的待构建任务")
    }

    /// 持久化保存模板：只读态或落盘失败时回滚内存列表并保留用户当前编辑草稿，绝不误报“已保存”。
    func saveTemplateAndPersist(_ template: BuildTemplate) -> Result<BuildTemplate, Error> {
        guard !storageReadFailed else {
            let err = RepositoryIssue("原配置读取失败，已进入只读保护，模板未保存")
            showToast(err.localizedDescription, isError: true)
            return .failure(err)
        }
        let previousTemplates = deliveryState.templates
        do {
            let saved = try deliveryState.saveTemplate(template)
            if !inMemoryOnly {
                persist(immediately: true)
                let tracker = persistCommitTracker
                let committed = Self.persistQueue.sync { tracker.committedGeneration } == persistGeneration
                guard committed else {
                    deliveryState.templates = previousTemplates
                    let err = RepositoryIssue("模板落盘保存失败，已恢复已存列表并保留当前编辑草稿")
                    showToast(err.localizedDescription, isError: true)
                    return .failure(err)
                }
            }
            showToast("已保存模板「\(saved.name)」")
            return .success(saved)
        } catch {
            deliveryState.templates = previousTemplates
            showToast(error.localizedDescription, isError: true)
            return .failure(error)
        }
    }

    /// 复核已保存模板 ID 与修订号后执行删除，只读态或落盘失败时回滚。
    @discardableResult
    func deleteSavedTemplate(id: UUID, expectedRevision: Int) -> Bool {
        guard !storageReadFailed else {
            showToast("原配置读取失败，已进入只读保护，无法删除模板", isError: true)
            return false
        }
        guard let existing = deliveryState.templates.first(where: { $0.id == id && $0.revision == expectedRevision }) else {
            showToast("模板已变更或不存在，请重新打开确认", isError: true)
            return false
        }
        let previousTemplates = deliveryState.templates
        deliveryState.templates.removeAll { $0.id == existing.id && $0.revision == existing.revision }
        if !inMemoryOnly {
            persist(immediately: true)
            let tracker = persistCommitTracker
            let committed = Self.persistQueue.sync { tracker.committedGeneration } == persistGeneration
            guard committed else {
                deliveryState.templates = previousTemplates
                showToast("删除模板落盘失败，已恢复原列表", isError: true)
                return false
            }
        }
        showToast("已删除模板「\(existing.name)」")
        return true
    }

    func clearCompletedQueueItems() {
        buildQueue.removeAll { $0.status == .succeeded || $0.status == .failed || $0.status == .cancelled }
    }

    private func restorePendingQueuedProjectIfNeeded(for itemID: UUID?) {
        guard let itemID, let pending = pendingQueuedRestore, pending.itemID == itemID else { return }
        pendingQueuedRestore = nil
        pending.restore()
    }

    func dequeueAndStartNextBuildIfNeeded() {
        guard !isBuildLaunchBusy, !isWaitingSigningGateForQueue else { return }
        guard buildQueue.contains(where: { $0.status == .queued }) else {
            isQueueSessionActive = false
            return
        }

        // 队列预设应用与标 running 前先确保签名资产刷新收敛，避免等待期提前改动签名或按旧资产打包
        if needsToWaitForSigningAssetsBeforeBuild {
            isWaitingSigningGateForQueue = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.ensureSigningAssetsLoadedIfNeeded()
                self.isWaitingSigningGateForQueue = false
                self.dequeueAndStartNextBuildIfNeeded()
            }
            return
        }

        isQueueSessionActive = true
        var cursor = buildQueue.startIndex
        while cursor < buildQueue.endIndex {
            let idx = cursor
            cursor += 1
            guard buildQueue[idx].status == .queued else { continue }
            let nextItem = buildQueue[idx]
            if !inMemoryOnly && nextItem.inputDigest == nil {
                if let captureTask = pendingQueueInputCaptures[nextItem.id] {
                    isWaitingSigningGateForQueue = true
                    Task { @MainActor [weak self] in
                        await captureTask.value
                        guard let self else { return }
                        self.isWaitingSigningGateForQueue = false
                        self.dequeueAndStartNextBuildIfNeeded()
                    }
                    return
                }
                buildQueue[idx].status = .failed
                buildQueue[idx].note = "缺少输入摘要，请重新入队"
                continue
            }
            guard let project = projects.first(where: { $0.id == nextItem.projectID }) else {
                buildQueue[idx].status = .failed
                buildQueue[idx].note = "工程已被移除"
                continue
            }
            // 删除或覆盖方案代表原意已经失效，沿用当前工程配置可能把包发给错误的团队。
            if let id = nextItem.presetID {
                guard let saved = nextItem.queuedPreset,
                      project.presets.first(where: { $0.id == id }) == saved else {
                    buildQueue[idx].status = .failed
                    buildQueue[idx].note = "方案已变更或删除，请重新入队"
                    continue
                }
            }
            if !inMemoryOnly {
                isWaitingSigningGateForQueue = true
                Task { [weak self] in
                    let live = try? await RepositorySession.buildInputs(project.rootPath)
                    guard let self else { return }
                    self.isWaitingSigningGateForQueue = false
                    guard let index = self.buildQueue.firstIndex(where: { $0.id == nextItem.id && $0.status == .queued }) else {
                        self.dequeueAndStartNextBuildIfNeeded()
                        return
                    }
                    guard live == nextItem.inputDigest, self.buildQueue[index] == nextItem,
                          self.projects.first(where: { $0.id == project.id }) == project else {
                        self.buildQueue[index].note = "出队前工程或输入已变化，未套用方案，请重新入队"
                        self.buildQueue[index].status = .failed
                        self.dequeueAndStartNextBuildIfNeeded()
                        return
                    }
                    self.startQueuedBuild(nextItem, at: index)
                    if !self.isBuildLaunchBusy && !self.isWaitingSigningGateForQueue { self.dequeueAndStartNextBuildIfNeeded() }
                }
                return
            }
            startQueuedBuild(nextItem, at: idx)
            if isBuilding || isCheckingPreBuildGit || isWaitingSigningGateForQueue { return }
        }
        // 循环结束未启动任何任务时必须复位会话标记，防止后续人工单次构建意外触发闲置队列。
        if !isBuilding && !isCheckingPreBuildGit && !isWaitingSigningGateForQueue && activeQueueItemID == nil {
            isQueueSessionActive = false
        }
    }

    private func startQueuedBuild(_ nextItem: BuildQueueItem, at idx: Int) {
        guard let before = projects.first(where: { $0.id == nextItem.projectID }) else { return }
        updateProject(nextItem.projectID) { proj in
            if let preset = nextItem.queuedPreset {
                proj.restoreBuildOptions(preset)
                proj.selectedDSYMUploadIDs = preset.selectedDSYMUploadIDs
                proj.selectedDistributionID = preset.selectedDistributionID
                proj.selectedBotIDs = preset.selectedBotIDs.filter { bid in
                    botConfigs.contains(where: { $0.id == bid })
                }
                proj.selectedEmailIDs = preset.selectedEmailIDs.filter { eid in
                    emailConfigs.contains(where: { $0.id == eid })
                }
            }
            proj.selectedPackagingType = nextItem.packagingType
            proj.selectedScheme = nextItem.scheme
            proj.selectedConfiguration = nextItem.configuration
            if proj.signingMode == .manual {
                autoMatchManualSigning(for: &proj)
            }
            sanitizeDistributionSelection(for: &proj)
            sanitizeDSYMSelection(for: &proj)
        }

        guard let pending = projects.first(where: { $0.id == nextItem.projectID }) else { return }
        let expectedOptions = makeBuildPreset(from: pending, name: "本次配置")
        // 刷新只能替换扫描结果。等待时发生人工编辑则保留新配置，不用旧快照覆盖。
        func restoreIfUnedited(_ store: AppStore) {
            guard let current = store.projects.first(where: { $0.id == pending.id }) else { return }
            var expected = pending
            expected.lastScan = current.lastScan
            guard current == expected else { return }
            store.updateProject(before.id) { $0 = before }
        }
        let changed = before.lastScan?.activeScheme != nextItem.scheme
            || before.lastScan?.activeConfiguration != nextItem.configuration
            || before.preferredXcodeDeveloperDir != nextItem.queuedPreset?.customXcodeDeveloperDir
        let checkGit = before.lastScan?.gitInfo.isGitRepo == true
        guard (changed && (!inMemoryOnly || buildContextRefreshLoader != nil)) || (checkGit && !inMemoryOnly) else {
            pendingQueuedRestore = (nextItem.id, { [weak self] in
                guard let self else { return }
                restoreIfUnedited(self)
            })
            launchQueuedItem(nextItem, at: idx)
            if buildQueue.first(where: { $0.id == nextItem.id })?.status == .failed {
                restorePendingQueuedProjectIfNeeded(for: nextItem.id)
            }
            return
        }
        isWaitingSigningGateForQueue = true
        Task { [weak self] in
            guard let self else { return }
            defer {
                if self.buildQueue.first(where: { $0.id == nextItem.id })?.status != .running {
                    restoreIfUnedited(self)
                }
                self.isWaitingSigningGateForQueue = false
                if !self.isBuilding && !self.isCheckingPreBuildGit { self.dequeueAndStartNextBuildIfNeeded() }
            }
            // 仅更换 Xcode 时 Scheme 名称可能完全相同，不能用名称相等推断刷新成功。
            if changed, !(await self.refreshBuildContext(for: nextItem.projectID)) {
                guard let index = self.buildQueue.firstIndex(where: { $0.id == nextItem.id && $0.status == .queued }) else { return }
                self.buildQueue[index].status = .failed
                self.buildQueue[index].note = "未能确认工程配置与工具链，已停止本项"
                return
            }
            let live = checkGit ? await GitService.inspectWorkingTree(at: before.rootPath) : nil
            guard let index = self.buildQueue.firstIndex(where: { $0.id == nextItem.id && $0.status == .queued }) else { return }
            guard let current = self.projects.first(where: { $0.id == nextItem.projectID }),
                  current.lastScan?.activeScheme == nextItem.scheme,
                  current.lastScan?.activeConfiguration == nextItem.configuration,
                  current.selectedScheme == nextItem.scheme, current.selectedConfiguration == nextItem.configuration,
                  self.queuedOptionsMatch(current, expected: expectedOptions),
                  nextItem.presetID == nil || current.presets.contains(where: { $0 == nextItem.queuedPreset }),
                  live == nil || (live?.isGitRepo == true && live?.currentBranch == nextItem.sourceBranch && live?.needsPreBuildAttention == false) else {
                self.buildQueue[index].status = .failed
                self.buildQueue[index].note = "工程配置或 Git 状态已变化，请检查后重新入队"
                return
            }
            self.pendingQueuedRestore = (nextItem.id, { [weak self] in
                guard let self else { return }
                restoreIfUnedited(self)
            })
            self.launchQueuedItem(nextItem, at: index)
        }
    }

    private func queuedOptionsMatch(_ project: IOSProjectRecord, expected: BuildPreset) -> Bool {
        var actual = makeBuildPreset(from: project, name: expected.name)
        actual.id = expected.id
        return actual == expected
    }

    private func launchQueuedItem(_ nextItem: BuildQueueItem, at idx: Int) {
        buildQueue[idx].status = .running
        activeQueueItemID = nextItem.id
        startBuild(for: nextItem.projectID, isQueuedBuild: true)
        // 若 startBuild 因就绪度门禁未能进入 running（且未在等待签名资产收敛门禁），及时标记失败并继续下一项
        if !isBuilding && !isCheckingPreBuildGit && !isWaitingSigningGateForStartBuild && activeQueueItemID == nextItem.id {
            if let freshIdx = buildQueue.firstIndex(where: { $0.id == nextItem.id }) {
                buildQueue[freshIdx].status = .failed
                buildQueue[freshIdx].note = "未通过打包前就绪度检查"
            }
            restorePendingQueuedProjectIfNeeded(for: nextItem.id)
            activeQueueItemID = nil
        }
    }

    private func finishActiveQueueItemIfNeeded(finalStatus: BuildStatus, errorNote: String?) {
        // 仅当本次完成的是队列任务时才流转队列；人工单次构建绝不触发闲置队列。
        guard let activeQID = activeQueueItemID else { return }
        if finalStatus != .succeeded {
            restorePendingQueuedProjectIfNeeded(for: activeQID)
        } else {
            pendingQueuedRestore = nil
        }
        if let idx = buildQueue.firstIndex(where: { $0.id == activeQID }) {
            switch finalStatus {
            case .succeeded:
                buildQueue[idx].status = .succeeded
            case .cancelled:
                buildQueue[idx].status = .cancelled
                buildQueue[idx].note = "用户中止"
            default:
                buildQueue[idx].status = .failed
                buildQueue[idx].note = errorNote ?? "构建失败"
            }
        }
        if pendingQueueCount == 0 || finalStatus == .cancelled { isQueueSessionActive = false }
        activeQueueItemID = nil

        // 用户主动中止当前构建时不自动续跑，保留队列供用户决定继续或清空
        if finalStatus != .cancelled && pendingQueueCount > 0 && isQueueSessionActive {
            dequeueAndStartNextBuildIfNeeded()
        }
    }

    func cancelActiveBuild() {
        currentStageSubtitle = "正在取消，请等待当前操作结束…"
        activeCancellationBox?.cancel()
        activeBuildTask?.cancel()
        showToast("正在终止打包进程...")
    }

    /// 仅回收当前工程独占、由构建 ID 命名的归档。旧版共享路径不参与自动回收。
    /// - Parameters:
    ///   - projectID: 当前工程标识。
    ///   - keeping: 已验证的新归档路径。
    ///   - directory: 当前工程的产物目录。
    private func retirePreviousArchives(for projectID: UUID, keeping: String, directory: String) {
        let root = URL(fileURLWithPath: directory).appendingPathComponent("RetainedArchives").standardizedFileURL
        let foreign = Set(buildHistory.filter { $0.projectID != projectID }.compactMap(\.retainedArchivePath))
        for index in buildHistory.indices where buildHistory[index].projectID == projectID {
            guard buildHistory[index].evidence == nil, let path = buildHistory[index].retainedArchivePath, path != keeping, !foreign.contains(path) else { continue }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard url.deletingLastPathComponent().path == root.path, url.pathExtension == "xcarchive",
                  UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil else { continue }
            supersededArchives.insert(url)
            buildHistory[index].retainedArchivePath = nil
        }
    }

    // MARK: - Managed IPA & dSYM Vault Access & Export

    func exportIPA(at sourcePath: String, record: BuildRecord? = nil) {
        exportManagedFile(at: sourcePath, panelTitle: "导出 IPA 安装包", evidence: record?.evidence, digest: record?.evidence?.ipaDigest)
    }

    func exportDSYM(at sourcePath: String, record: BuildRecord) {
        exportManagedFile(at: sourcePath, panelTitle: "导出 dSYM 符号表", evidence: record.evidence, digest: record.evidence?.symbolsDigest)
    }

    private func exportManagedFile(at sourcePath: String, panelTitle: String, evidence: ArchiveEvidence?, digest: String?) {
        guard evidence == nil || digest != nil else {
            showToast("缺少文件摘要，无法核对原件", isError: true)
            return
        }
        let sourceURL = URL(fileURLWithPath: sourcePath)
        guard FileManager.default.fileExists(atPath: sourcePath) else {
            showToast("目标文件不存在或已被移除", isError: true)
            return
        }
        let panel = NSSavePanel()
        panel.title = panelTitle
        panel.nameFieldStringValue = sourceURL.lastPathComponent
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let destURL = panel.url {
            Task { [weak self] in
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try ManagedArtifactExport.copy(from: sourceURL, to: destURL, expected: digest)
                    }.value
                    self?.showToast("已成功导出至：\(destURL.lastPathComponent)")
                    NSWorkspace.shared.activateFileViewerSelecting([destURL])
                } catch {
                    self?.showToast("导出失败：\(error.localizedDescription)", isError: true)
                }
            }
        }
    }

    func openManagedVaultFolder() {
        let path = ProjectScanner.managedArchivesRootDirectory()
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
    }

    func sanitizeLogTextForDisplay(_ raw: String) -> String {
        let rules = currentLogRedactionRules()
        return BuildLogArchiveStore.sanitize(raw, knownSecrets: rules.secrets, customHeaderNames: rules.customHeaderNames)
    }

    func exportBuildLogs(defaultName: String, content: String) {
        guard !content.isEmpty else {
            showToast("当前没有可导出的日志内容", isError: true)
            return
        }
        let sanitized = sanitizeLogTextForDisplay(content)
        let panel = NSSavePanel()
        panel.title = "导出构建日志"
        panel.nameFieldStringValue = defaultName.hasSuffix(".log") || defaultName.hasSuffix(".txt")
            ? defaultName
            : "\(defaultName).log"
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let dest = panel.url {
            do {
                try sanitized.write(to: dest, atomically: true, encoding: .utf8)
                showToast("已导出日志：\(dest.lastPathComponent)")
                NSWorkspace.shared.activateFileViewerSelecting([dest])
            } catch {
                showToast("导出日志失败：\(error.localizedDescription)", isError: true)
            }
        }
    }

    // MARK: - v1.0.2: 沙盒产物库智能清理（保留最近 N 个产物，精准计算释放空间）

    nonisolated private static func findOrphanedSandboxFiles(in vaultRoot: String, history buildHistory: [BuildRecord]) -> [(path: String, size: Int64)] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(atPath: vaultRoot) else { return [] }

        var referenced = Set<String>()
        for rec in buildHistory {
            if let ipa = rec.ipaPath {
                referenced.insert(URL(fileURLWithPath: ipa).standardizedFileURL.path)
            }
            if let dsym = rec.dsymZipPath {
                referenced.insert(URL(fileURLWithPath: dsym).standardizedFileURL.path)
            }
        }

        var orphans: [(path: String, size: Int64)] = []
        while let item = enumerator.nextObject() as? String {
            let lower = item.lowercased()
            if lower.hasSuffix(".partial") || lower.hasSuffix(".xcarchive") {
                enumerator.skipDescendants()
                continue
            }
            guard lower.hasSuffix(".ipa") || lower.hasSuffix(".dsym.zip") else { continue }
            let fullURL = URL(fileURLWithPath: vaultRoot).appendingPathComponent(item).standardizedFileURL
            if !referenced.contains(fullURL.path) {
                guard let size = regularFileSize(fullURL.path) else { continue }
                orphans.append((fullURL.path, size))
            }
        }
        return orphans
    }

    func previewVaultPrune(
        policy: VaultPrunePolicy,
        customVaultRoot: String? = nil
    ) -> VaultPrunePreview {
        Self.previewVaultPrune(policy: policy, history: buildHistory, customVaultRoot: customVaultRoot, inMemoryOnly: inMemoryOnly)
    }

    /// 以同一份历史数据计算所有策略，避免在视图重绘时访问磁盘。
    /// - Parameter policies: 面板显示的策略。
    /// - Returns: 以策略索引的预览。
    func vaultPreviews(for policies: [VaultPrunePolicy]) async -> [VaultPrunePolicy: VaultPrunePreview] {
        let history = buildHistory
        return await Task.detached(priority: .utility) { [inMemoryOnly] in
            var previews: [VaultPrunePolicy: VaultPrunePreview] = [:]
            for policy in policies {
                previews[policy] = Self.previewVaultPrune(policy: policy, history: history, customVaultRoot: nil, inMemoryOnly: inMemoryOnly)
            }
            return previews
        }.value
    }

    nonisolated private static func previewVaultPrune(
        policy: VaultPrunePolicy, history buildHistory: [BuildRecord], customVaultRoot: String?, inMemoryOnly: Bool
    ) -> VaultPrunePreview {
        var toRemove: [BuildRecord] = []

        switch policy {
        case .orphanedSandboxFilesOnly:
            // 隔离会话没有真实历史，不能把用户产物全部判为孤立文件。
            guard !inMemoryOnly || customVaultRoot != nil else {
                return VaultPrunePreview(recordsToRemove: [], orphanFilesToRemove: [], fileSizes: [:])
            }
            let root = customVaultRoot ?? ProjectScanner.managedArchivesRootDirectory()
            let orphans = findOrphanedSandboxFiles(in: root, history: buildHistory)
            let sizes = Dictionary(orphans.map { ($0.path, $0.size) }, uniquingKeysWith: max)
            return VaultPrunePreview(recordsToRemove: [], orphanFilesToRemove: sizes.keys.sorted(), fileSizes: sizes)
        case .failedAndCancelledOnly:
            toRemove = buildHistory.filter { $0.status == .failed || $0.status == .cancelled }
        case .keepLatestPerProject(let keepCount):
            let safeKeep = max(1, keepCount)
            var keptPerProject: [UUID: Int] = [:]
            for rec in buildHistory {
                if rec.status == .succeeded {
                    let seen = keptPerProject[rec.projectID, default: 0]
                    if seen < safeKeep {
                        keptPerProject[rec.projectID] = seen + 1
                    } else {
                        toRemove.append(rec)
                    }
                } else if rec.status == .failed || rec.status == .cancelled {
                    toRemove.append(rec)
                }
            }
        }

        // 用户可能在分发时取消，或仅导出失败；此时仍可取包或从归档重导。
        toRemove.removeAll { record in
            record.status != .succeeded && (record.retainedArchivePath != nil || record.deliveryReport?.package == .succeeded)
        }
        let sizes = removableArtifacts(for: toRemove, history: buildHistory)
        return VaultPrunePreview(recordsToRemove: toRemove, orphanFilesToRemove: [], fileSizes: sizes)
    }

    nonisolated private static func regularFileSize(_ path: String) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
        return attributes[.size] as? Int64
    }

    /// 预估和删除使用同一份路径去重规则，保留记录引用的文件始终优先。
    /// - Parameters:
    ///   - records: 请求移除的记录。
    ///   - history: 全部工程的历史快照。
    /// - Returns: 仅由待删除记录引用的普通产物文件与字节数。
    nonisolated private static func removableArtifacts(
        for records: [BuildRecord], history: [BuildRecord]
    ) -> [String: Int64] {
        let ids = Set(records.map(\.id))
        var candidates = Set<String>()
        var retained = Set<String>()
        for record in history {
            for path in [record.ipaPath, record.dsymZipPath].compactMap({ $0 }) where path.hasPrefix("/") {
                let key = URL(fileURLWithPath: path).standardizedFileURL.path
                guard key.lowercased().hasSuffix(".ipa") || key.lowercased().hasSuffix(".dsym.zip") else { continue }
                if ids.contains(record.id) { candidates.insert(key) } else { retained.insert(key) }
            }
        }
        var result: [String: Int64] = [:]
        for path in candidates.subtracting(retained) { result[path] = regularFileSize(path) }
        return result
    }

    func computeReclaimableBytes(for records: [BuildRecord]) -> Int64 {
        Self.removableArtifacts(for: records, history: buildHistory).values.reduce(0, +)
    }

    /// 异步重算沙盒产物库磁盘占用（始终在后台线程遍历目录，杜绝切入历史记录页或删除产物时阻塞主线程）
    func refreshManagedVaultSize() {
        Task { [weak self] in
            await self?.computeAndStoreManagedVaultSize()
        }
    }

    /// 后台批量预热构建历史与最近产物的磁盘存在性状态（避免 SwiftUI 列表渲染期同步调用 FileManager.fileExists）
    func refreshHistoryFileAvailability() {
        var paths: [String] = []
        paths.reserveCapacity(buildHistory.count * 3 + 3)
        for rec in buildHistory {
            if let ipa = rec.ipaPath { paths.append(ipa) }
            if let dsym = rec.dsymZipPath { paths.append(dsym) }
            if let archive = rec.retainedArchivePath { paths.append(archive) }
        }
        if let ipa = latestBuildRecord?.ipaPath { paths.append(ipa) }
        if let dsym = latestBuildRecord?.dsymZipPath { paths.append(dsym) }
        if let archive = latestBuildRecord?.retainedArchivePath { paths.append(archive) }
        fileAvailability.prime(paths: paths)
    }

    @discardableResult
    func removeHistoryRecords(_ targets: [BuildRecord], deleteFiles: Bool) -> (removedCount: Int, freedBytes: Int64) {
        let pending = Set(deliveryState.attempts.filter { !$0.confirmed }.compactMap(\.recordID))
        guard !isBuildLaunchBusy, !isReuploadingDSYM, !isRedistributing, resendingNotificationRecordIDs.isEmpty,
              !targets.contains(where: { pending.contains($0.id) }) else {
            showToast("产物在用或回执待核对，已保留记录", isError: true)
            return (0, 0)
        }
        let removeIDs = Set(targets.map(\.id))
        guard !removeIDs.isEmpty else { return (0, 0) }

        var freedBytes: Int64 = 0
        if deleteFiles {
            for (path, size) in Self.removableArtifacts(for: targets, history: buildHistory) {
                do {
                    try FileManager.default.removeItem(atPath: path)
                    freedBytes += size
                    fileAvailability.setKnown(false, forPath: path)
                } catch {
                    Logger(subsystem: "IPABuilder", category: "Vault").error("产物删除失败，错误码 \((error as NSError).code)")
                }
            }
        }

        buildHistory.removeAll { removeIDs.contains($0.id) }
        deliveryState.pruneOrphanedRecords(removedRecordIDs: removeIDs)
        if let latest = latestBuildRecord, removeIDs.contains(latest.id) {
            latestBuildRecord = nil
            if !isBuilding {
                buildStatus = .idle
            }
        }
        if deleteFiles {
            refreshManagedVaultSize()
        }
        persist()
        return (targets.count, freedBytes)
    }

    @discardableResult
    func pruneVault(
        policy: VaultPrunePolicy,
        deleteFiles: Bool = true,
        customVaultRoot: String? = nil,
        confirmed: VaultPrunePreview? = nil
    ) -> (removedCount: Int, freedBytes: Int64) {
        guard !isBuildLaunchBusy, !isRedistributing else {
            showToast("正在构建或上传，请完成后再清理", isError: true)
            return (0, 0)
        }
        let preview = previewVaultPrune(policy: policy, customVaultRoot: customVaultRoot)
        if !preview.isComplete || (confirmed != nil && confirmed != preview) {
            showToast("产物已变化，请重新打开清理面板核对。", isError: true)
            return (0, 0)
        }
        if policy == .orphanedSandboxFilesOnly {
            guard deleteFiles else { return (0, 0) }
            guard !preview.orphanFilesToRemove.isEmpty else {
                showToast("沙盒目录中暂无孤立的旧 IPA / dSYM 文件")
                return (0, 0)
            }
            var count = 0
            var freed: Int64 = 0
            for path in preview.orphanFilesToRemove {
                guard let size = Self.regularFileSize(path) else { continue }
                do {
                    try FileManager.default.removeItem(atPath: path)
                    count += 1
                    freed += size
                    fileAvailability.setKnown(false, forPath: path)
                } catch {
                    Logger(subsystem: "IPABuilder", category: "Vault").error("孤立文件删除失败，错误码 \((error as NSError).code)")
                }
            }
            refreshManagedVaultSize()
            showToast("已清理 \(count) 个孤立文件，释放 \(FormatHelper.bytes(freed)) 空间", isError: count != preview.count)
            return (count, freed)
        }

        guard !preview.recordsToRemove.isEmpty else {
            showToast("当前没有符合条件的旧产物需要清理")
            return (0, 0)
        }

        let res = removeHistoryRecords(preview.recordsToRemove, deleteFiles: deleteFiles)
        let freedStr = FormatHelper.bytes(res.freedBytes)
        if deleteFiles && res.freedBytes > 0 {
            showToast("已清理 \(res.removedCount) 条旧记录，释放空间 \(freedStr)")
        } else {
            showToast("已清理 \(res.removedCount) 条旧记录")
        }
        return res
    }

    // MARK: - v1.0.1 / v1.2.0: 已连接 iPhone 一键安装与多机并发装机

    func refreshConnectedDevices() async {
        await deviceHub.refreshDevices(force: true)
    }

    func installIPA(_ ipaPath: String, to device: ConnectedIOSDevice) async -> (Bool, String) {
        guard !isInstallingToDevice, !deviceHub.isBatchInstalling else {
            return (false, "已有安装任务，请等待完成")
        }
        isInstallingToDevice = true
        defer { isInstallingToDevice = false }
        let res = await DeviceInstallService.installIPA(ipaPath: ipaPath, to: device)
        showToast(res.message, isError: !res.succeeded)
        return res
    }

    func batchInstallIPA(_ ipaPath: String, to devices: [ConnectedIOSDevice]) async -> [BatchInstallDeviceOutcome] {
        guard !devices.isEmpty, !isInstallingToDevice, !deviceHub.isBatchInstalling else {
            showToast(devices.isEmpty ? "请先选择可安装的真机" : "已有安装任务，请等待完成", isError: true)
            return []
        }
        isInstallingToDevice = true
        defer { isInstallingToDevice = false }
        let outcomes = await deviceHub.batchInstall(ipaPath: ipaPath, to: devices)
        let okCount = outcomes.filter(\.succeeded).count
        let failCount = outcomes.count - okCount
        if failCount == 0 {
            showToast("已并发安装成功至全部 \(okCount) 台真机")
        } else {
            showToast("并发安装完成：\(okCount) 台成功，\(failCount) 台失败", isError: okCount == 0)
        }
        return outcomes
    }

    // MARK: - v1.0.1: 历史 IPA 一键补传分发（无需重新编译）

    func redistributeExistingRecord(
        recordID: UUID,
        distributionID: UUID,
        botIDs: [UUID],
        emailIDs: [UUID] = [],
        changelog: String
    ) async -> DistributionOutcome {
        guard let idx = buildHistory.firstIndex(where: { $0.id == recordID }),
              let ipaPath = buildHistory[idx].ipaPath,
              let profile = distributionProfiles.first(where: { $0.id == distributionID }) else {
            return DistributionOutcome(profileName: "未知", platform: .pgyer, succeeded: false, message: "未找到对应的 IPA 文件或分发渠道")
        }

        let rec = buildHistory[idx]
        guard profile.identifiedDestination else {
            return DistributionOutcome(profileName: profile.name, platform: profile.platform, succeeded: false,
                                       message: "请在分发配置中填写平台账号与目标应用的公开标识")
        }
        guard rec.evidence == nil, profile.platform != .testFlight else {
            return DistributionOutcome(profileName: profile.name, platform: profile.platform, succeeded: false,
                message: profile.platform == .testFlight ? "无法排除平台自动分组或通知，暂停上传" : "归档来源未证明全程一致，已暂停交付")
        }
        guard !isRedistributing, !resendingNotificationRecordIDs.contains(recordID) else {
            let message = "正在补传或发送通知，请等待当前任务结束"
            showToast(message, isError: true)
            return DistributionOutcome(profileName: profile.name, platform: profile.platform, succeeded: false, message: message)
        }
        let operationID = UUID()
        redistributionID = operationID
        let selectedBots = botConfigs.filter { botIDs.contains($0.id) && $0.isEnabled && $0.isConfigured }
        let selectedEmails = emailConfigs.filter { emailIDs.contains($0.id) && $0.isEnabled && $0.isConfigured }
        redistributionProgressMessage = "正在上传 \(rec.ipaFileName) 至 \(profile.name)..."
        defer {
            redistributionID = nil
            redistributionProgressMessage = ""
        }

        let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let copy = staging.appendingPathComponent("Delivery.ipa")
        defer { try? FileManager.default.removeItem(at: staging) }
        let frozen: FrozenDeliveryFile
        do {
            frozen = try await Task.detached(priority: .utility) {
                try FrozenDeliveryFile(source: ipaPath, destination: copy, expected: rec.evidence?.ipaDigest)
            }.value
            let expected = BuildArtifactIdentity(identifier: rec.bundleIdentifier, version: rec.version, build: rec.buildNumber)
            _ = try await BuildArtifactValidator.validate(copy, expected: expected, expectedExtensions: rec.embeddedIdentifiers, cancellation: ProcessCancellationBox())
            guard profile.isEnabled, profile.isConfigured, profile.platform.compatibility(with: rec.packagingType).compatible,
                  distributionProfiles.contains(profile), buildHistory.contains(where: { $0.id == recordID && $0.ipaPath == ipaPath }) else {
                return DistributionOutcome(profileName: profile.name, platform: profile.platform, succeeded: false, message: "产物或渠道已变化，请重新确认")
            }
        } catch {
            showToast(error.localizedDescription, isError: true)
            return DistributionOutcome(profileName: profile.name, platform: profile.platform, succeeded: false, message: error.localizedDescription)
        }
        guard let key = try? DeliveryState.destination(rec, profile),
              let permit = authorize("分发旧产物", recordID: recordID, target: key,
                                     body: "来源未知，请人工核验\n\(rec.bundleIdentifier) · \(rec.version) (\(rec.buildNumber))\n\(profile.name) · \(profile.id)\n\(profile.deliveryDestinationLabel)\n\(profile.destinationIdentity.prefix(3).joined(separator: " · "))\n\(frozen.digest)\n\(changelog)"),
              await frozen.unchanged(), distributionProfiles.contains(profile), buildHistory.contains(rec), !Task.isCancelled else {
            return DistributionOutcome(profileName: profile.name, platform: profile.platform, succeeded: false, message: "未获批准或结果待核对")
        }
        // 外发前冻结本次请求的全部敏感凭据（含可能短于 4 字符的安装密码），防止请求在途轮换或删除配置后漏脱敏
        let frozenRules = Self.frozenSecrets(for: profile, bots: selectedBots, emails: selectedEmails)
        recordFrozenRedactionRules(frozenRules)
        let rawOutcome = await DistributionService.distribute(
            ipaPath: copy.path,
            bundleID: rec.bundleIdentifier,
            appName: rec.projectName,
            version: rec.version,
            buildNumber: rec.buildNumber,
            changelog: changelog,
            profile: profile
        ) { [weak self] _, line in
            let weakStore = self
            Task { @MainActor in
                guard let weakStore, weakStore.redistributionID == operationID else { return }
                weakStore.redistributionProgressMessage = weakStore.sanitizeDistributionText(
                    line,
                    frozenSecrets: frozenRules.secrets,
                    frozenCustomHeaderNames: frozenRules.customHeaderNames
                )
            }
        }
        var outcome = rawOutcome
        outcome.message = sanitizeDistributionText(
            rawOutcome.message,
            frozenSecrets: frozenRules.secrets,
            frozenCustomHeaderNames: frozenRules.customHeaderNames
        )

        if outcome.succeeded {
            deliveryState.confirmDelivery(permit, forward: nil, trusted: false)
            persist(immediately: true)
        } else {
            completeAttempt(permit, success: false)
        }
        var botResults: [BotNotificationOutcome] = []
        var emailResults: [EmailNotificationOutcome] = []
        if outcome.supportsNotification, !Task.isCancelled {
            if !selectedBots.isEmpty || !selectedEmails.isEmpty {
                let ctx = BotMessageContext(
                    appName: rec.projectName,
                    bundleID: rec.bundleIdentifier,
                    version: rec.version,
                    buildNumber: rec.buildNumber,
                    branch: rec.gitBranch,
                    packType: rec.packagingType.title,
                    configuration: rec.configuration,
                    ipaSize: rec.formattedFileSize,
                    duration: rec.formattedDuration,
                    changelog: changelog,
                    downloadURL: outcome.installationLink,
                    succeeded: true,
                    errorSummary: nil
                )
                redistributionProgressMessage = "上传成功，正在发送通知…"
                let plan = NotificationResendPlan(record: rec, delivery: outcome, bots: selectedBots, emails: selectedEmails)
                (botResults, emailResults) = await sendHistoryNotifications(plan, context: ctx, requiresProjectSelection: false)
            }
        }

        if let freshIdx = buildHistory.firstIndex(where: { $0.id == recordID }) {
            let safeBotResults = botResults.map { item -> BotNotificationOutcome in
                var copy = item
                copy.message = sanitizeDistributionText(
                    item.message,
                    frozenSecrets: frozenRules.secrets,
                    frozenCustomHeaderNames: frozenRules.customHeaderNames
                )
                return copy
            }
            let safeEmailResults = emailResults.map { item -> EmailNotificationOutcome in
                var copy = item
                copy.message = sanitizeDistributionText(
                    item.message,
                    frozenSecrets: frozenRules.secrets,
                    frozenCustomHeaderNames: frozenRules.customHeaderNames
                )
                return copy
            }
            buildHistory[freshIdx].distributionOutcomes.insert(outcome, at: 0)
            if !safeBotResults.isEmpty {
                buildHistory[freshIdx].botOutcomes.append(contentsOf: safeBotResults)
            }
            if !safeEmailResults.isEmpty {
                buildHistory[freshIdx].emailOutcomes.append(contentsOf: safeEmailResults)
            }
            if !changelog.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                buildHistory[freshIdx].changelog = changelog
            }
            persist()
            botResults = safeBotResults
            emailResults = safeEmailResults
        }

        if !outcome.succeeded {
            showToast("补传失败：\(outcome.message)", isError: true)
        } else if let failedBot = botResults.first(where: { !$0.succeeded }) {
            showToast("已补传至「\(profile.name)」，但「\(failedBot.botName)」推送失败：\(failedBot.message)", isError: true)
        } else if let failedEmail = emailResults.first(where: { !$0.succeeded }) {
            showToast("已补传至「\(profile.name)」，但邮件「\(failedEmail.configName)」发送失败：\(failedEmail.message)", isError: true)
        } else {
            showToast("已补传至「\(profile.name)」")
        }
        return outcome
    }

    /// 冻结单次外发请求发起前涉及的全部敏感凭据（含可能短于 4 字符的安装密码），防止请求在途轮换或删除配置后回执漏脱敏。
    nonisolated static func frozenSecrets(
        for profile: DistributionProfile,
        bots: [BotConfig] = [],
        emails: [EmailNotificationConfig] = []
    ) -> (secrets: [String], customHeaderNames: [String]) {
        Self.collectLogRedactionRules(
            distributions: [profile],
            bots: bots,
            emails: emails,
            dsymConfigs: []
        )
    }

    /// 登记会话期内已冻结过的敏感凭据，供后续落盘统一联合脱敏（有界上限 128 项，绝不落盘）。
    func recordFrozenRedactionRules(_ rules: (secrets: [String], customHeaderNames: [String])) {
        for s in rules.secrets where !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if retiredRedactionSecrets.count >= 128, let first = retiredRedactionSecrets.first {
                retiredRedactionSecrets.remove(first)
            }
            retiredRedactionSecrets.insert(s)
        }
        for h in rules.customHeaderNames where !h.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if retiredCustomHeaderNames.count >= 64, let first = retiredCustomHeaderNames.first {
                retiredCustomHeaderNames.remove(first)
            }
            retiredCustomHeaderNames.insert(h)
        }
    }

    /// 使用「外发前冻结凭据 ∪ 当前最新配置凭据」联合过滤回执摘要与提示（对本次请求的冻结凭据不跳过短密码）。
    func sanitizeDistributionText(
        _ raw: String,
        frozenSecrets: [String],
        frozenCustomHeaderNames: [String] = []
    ) -> String {
        let current = currentLogRedactionRules()
        let unionExact = Array(Set(frozenSecrets).union(retiredRedactionSecrets))
        let unionHeaders = Array(Set(current.customHeaderNames).union(frozenCustomHeaderNames).union(retiredCustomHeaderNames))
        return BuildLogArchiveStore.sanitize(
            raw,
            knownSecrets: current.secrets,
            exactSecrets: unionExact,
            customHeaderNames: unionHeaders
        )
    }

    // MARK: - v1.0.1: 团队配置安全导出 / 导入

    func exportTeamConfig(redactSecrets: Bool) {
        let bundle = KeychainService.makeTeamConfigBundle(
            distributions: distributionProfiles,
            bots: botConfigs,
            emails: emailConfigs,
            dsymConfigs: dsymUploadConfigs,
            redactSecrets: redactSecrets
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(bundle) else {
            showToast("导出配置编码失败", isError: true)
            return
        }

        let panel = NSSavePanel()
        panel.title = "导出 IPA Builder 团队配置"
        panel.nameFieldStringValue = redactSecrets ? "IPABuilder-TeamConfig-Redacted.json" : "IPABuilder-TeamConfig.json"
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let dest = panel.url {
            do {
                try data.write(to: dest, options: .atomic)
                showToast("已导出团队配置（\(bundle.distributionProfiles.count) 渠道、\(bundle.botConfigs.count) 机器人、\(bundle.emailConfigs.count) 邮箱、\(bundle.dsymUploadConfigs.count) 符号表）")
                NSWorkspace.shared.activateFileViewerSelecting([dest])
            } catch {
                showToast("导出失败：\(error.localizedDescription)", isError: true)
            }
        }
    }

    func importTeamConfig() {
        let panel = NSOpenPanel()
        panel.title = "导入团队配置 JSON"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let data = try Data(contentsOf: url)
            let imported = try JSONDecoder().decode(TeamConfigBundle.self, from: data)
            let stats = mergeTeamConfig(imported)
            showToast("导入完成：新增 \(stats.addedDists) 渠道、\(stats.addedBots) 机器人、\(stats.addedEmails) 邮箱、\(stats.addedDSYMs) 符号表")
        } catch {
            showToast("导入失败，请确认是有效的 IPA Builder 配置 JSON：\(error.localizedDescription)", isError: true)
        }
    }

    @discardableResult
    func mergeTeamConfig(_ bundle: TeamConfigBundle) -> (addedDists: Int, addedBots: Int, addedEmails: Int, addedDSYMs: Int) {
        var addedDists = 0
        var addedBots = 0
        var addedEmails = 0
        var addedDSYMs = 0

        for dist in bundle.distributionProfiles {
            let duplicate = distributionProfiles.contains { $0.name == dist.name && $0.platform == dist.platform }
            if !duplicate {
                var copy = dist
                copy.id = UUID()
                distributionProfiles.append(copy)
                addedDists += 1
            }
        }
        for bot in bundle.botConfigs {
            let duplicate = botConfigs.contains { $0.name == bot.name && $0.platform == bot.platform }
            if !duplicate {
                var copy = bot
                copy.id = UUID()
                botConfigs.append(copy)
                addedBots += 1
            }
        }
        for email in bundle.emailConfigs {
            let duplicate = emailConfigs.contains { $0.name == email.name && $0.senderAddress == email.senderAddress }
            if !duplicate {
                var copy = email
                copy.id = UUID()
                emailConfigs.append(copy)
                addedEmails += 1
            }
        }
        for dsym in bundle.dsymUploadConfigs {
            var copy = dsym
            copy.id = UUID()
            // 按 Bundle ID 自动关联本机已导入工程（无对应本地工程时保持 nil，保留 boundBundleID 供未来导入后自动接管）
            if !copy.normalizedBoundBundleID.isEmpty,
               let matchedProject = projects.first(where: {
                   ($0.lastScan?.bundleIdentifier ?? "").caseInsensitiveCompare(copy.normalizedBoundBundleID) == .orderedSame
               }) {
                copy.boundProjectID = matchedProject.id
            } else {
                copy.boundProjectID = nil
            }
            // 同工程/同 Bundle ID 下同一种平台严格唯一，绝不重复导入
            let duplicate = dsymUploadConfigs.contains { $0.occupiesSamePlatformSlot(as: copy) }
            if !duplicate {
                dsymUploadConfigs.append(copy)
                addedDSYMs += 1
            }
        }
        if addedDists > 0 || addedBots > 0 || addedEmails > 0 || addedDSYMs > 0 {
            persist()
        }
        return (addedDists, addedBots, addedEmails, addedDSYMs)
    }

    // MARK: - Distribution & Bots CRUD

    func addDistributionProfile(platform: DistributionPlatform) -> DistributionProfile {
        let count = distributionProfiles.filter { $0.platform == platform }.count + 1
        let name = count == 1 ? platform.shortTitle : "\(platform.shortTitle) #\(count)"
        let profile = DistributionProfile(name: name, platform: platform)
        distributionProfiles.append(profile)
        persist()
        return profile
    }

    func updateDistributionProfile(_ profile: DistributionProfile) {
        if let idx = distributionProfiles.firstIndex(where: { $0.id == profile.id }) {
            distributionProfiles[idx] = profile
            // 若渠道被停用或配置不再完整，自动从关联工程中解绑，防止出现「界面无选中态」的幽灵状态
            for i in projects.indices where projects[i].selectedDistributionID == profile.id {
                if !profile.isEnabled || !profile.isConfigured || !profile.platform.compatibility(with: projects[i].selectedPackagingType).compatible {
                    projects[i].selectedDistributionID = nil
                }
            }
            persist()
        }
    }

    func deleteDistributionProfile(id: UUID) {
        distributionProfiles.removeAll { $0.id == id }
        for i in projects.indices {
            if projects[i].selectedDistributionID == id {
                projects[i].selectedDistributionID = nil
            }
        }
        persist()
    }

    func addBotConfig(platform: BotPlatform) -> BotConfig {
        let count = botConfigs.filter { $0.platform == platform }.count + 1
        let name = count == 1 ? "\(platform.shortTitle)通知群" : "\(platform.shortTitle)通知群 #\(count)"
        let bot = BotConfig(name: name, platform: platform)
        botConfigs.append(bot)
        persist()
        return bot
    }

    func updateBotConfig(_ bot: BotConfig) {
        if let idx = botConfigs.firstIndex(where: { $0.id == bot.id }) {
            botConfigs[idx] = bot
            persist()
        }
    }

    func deleteBotConfig(id: UUID) {
        botConfigs.removeAll { $0.id == id }
        for i in projects.indices {
            projects[i].selectedBotIDs.removeAll { $0 == id }
        }
        persist()
    }

    func sendTestBot(_ bot: BotConfig) async -> BotNotificationOutcome {
        let outcome = await BotNotifierService.sendTestMessage(bot: bot)
        showToast(outcome.succeeded ? "测试消息已发送至「\(bot.name)」" : "测试失败：\(outcome.message)", isError: !outcome.succeeded)
        return outcome
    }

    // MARK: - Email Notification CRUD

    func addEmailConfig(provider: EmailProviderPreset) -> EmailNotificationConfig {
        let count = emailConfigs.filter { $0.provider == provider }.count + 1
        let name = count == 1 ? "\(provider.shortTitle)发版通知" : "\(provider.shortTitle)发版通知 #\(count)"
        let config = EmailNotificationConfig(
            name: name,
            provider: provider,
            smtpHost: provider.defaultHost,
            smtpPort: provider.defaultPort,
            securityMode: provider.defaultSecurity
        )
        emailConfigs.append(config)
        persist()
        return config
    }

    func duplicateEmailConfig(_ source: EmailNotificationConfig) -> EmailNotificationConfig {
        var copy = source
        copy.id = UUID()
        copy.name = "\(source.name) 副本"
        emailConfigs.append(copy)
        persist()
        showToast("已复制发件箱配置「\(copy.name)」，修改收件人后即可使用")
        return copy
    }

    func updateEmailConfig(_ config: EmailNotificationConfig) {
        if let idx = emailConfigs.firstIndex(where: { $0.id == config.id }) {
            emailConfigs[idx] = config
            persist()
        }
    }

    func deleteEmailConfig(id: UUID) {
        emailConfigs.removeAll { $0.id == id }
        for i in projects.indices {
            projects[i].selectedEmailIDs.removeAll { $0 == id }
        }
        persist()
    }

    func sendTestEmail(_ config: EmailNotificationConfig) async -> EmailNotificationOutcome {
        let outcome = await EmailNotifierService.sendTestEmail(config: config)
        showToast(outcome.succeeded ? "\(outcome.message)（「\(config.name)」）" : "测试邮件失败：\(outcome.message)", isError: !outcome.succeeded)
        return outcome
    }

    // MARK: - dSYM 符号表上传配置 CRUD 与历史补传（同工程同平台严格唯一）

    @discardableResult
    func addDSYMUploadConfig(
        platform: DSYMUploadPlatform,
        projectID: UUID? = nil,
        boundBundleID: String? = nil,
        appDisplayName: String? = nil,
        forceGlobalScope: Bool = false
    ) -> DSYMUploadConfig {
        let resolvedProject: IOSProjectRecord? = {
            if forceGlobalScope { return nil }
            if let pid = projectID {
                return projects.first(where: { $0.id == pid })
            }
            if let bid = boundBundleID?.trimmingCharacters(in: .whitespacesAndNewlines), !bid.isEmpty {
                return projects.first(where: { ($0.lastScan?.bundleIdentifier ?? "").caseInsensitiveCompare(bid) == .orderedSame })
            }
            return selectedProject ?? projects.first
        }()

        // Firebase 与 Custom HTTP 允许全局作用域；单应用平台（Bugly / Sentry / 友盟）强制归属具体工程
        let effectiveProjectID: UUID?
        let effectiveBoundID: String
        if forceGlobalScope && (platform == .firebase || platform == .customHTTP) {
            effectiveProjectID = nil
            effectiveBoundID = ""
        } else if let explicitBid = boundBundleID {
            effectiveProjectID = resolvedProject?.id
            effectiveBoundID = explicitBid.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            switch platform {
            case .bugly, .sentry, .umeng:
                effectiveProjectID = resolvedProject?.id
                effectiveBoundID = resolvedProject?.lastScan?.bundleIdentifier ?? ""
            case .firebase, .customHTTP:
                if let pid = projectID, let proj = projects.first(where: { $0.id == pid }) {
                    effectiveProjectID = proj.id
                    effectiveBoundID = proj.lastScan?.bundleIdentifier ?? ""
                } else {
                    effectiveProjectID = nil
                    effectiveBoundID = ""
                }
            }
        }

        // 唯一性硬门禁：同一工程（或同一 Bundle ID / 全局槽位）下，同一平台严禁创建多份
        if let existing = existingDSYMUploadConfig(
            platform: platform,
            projectID: effectiveProjectID,
            bundleID: effectiveBoundID
        ) {
            let scopeLabel = resolvedProject?.displayTitle ?? (effectiveBoundID.isEmpty ? "全局" : effectiveBoundID)
            showToast("「\(scopeLabel)」已存在 \(platform.title) 配置（同工程同平台仅限 1 份），已自动定位")
            return existing
        }

        let appLabel = (appDisplayName ?? resolvedProject?.displayTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let name: String = (!effectiveBoundID.isEmpty && !appLabel.isEmpty)
            ? "\(platform.shortTitle) · \(appLabel)"
            : platform.title

        let config = DSYMUploadConfig(
            name: name,
            platform: platform,
            boundProjectID: effectiveProjectID,
            boundBundleID: effectiveBoundID
        )
        dsymUploadConfigs.append(config)
        persist()
        return config
    }

    @discardableResult
    func updateDSYMUploadConfig(_ config: DSYMUploadConfig) -> Bool {
        if let conflict = hasDuplicateDSYMUploadConfig(for: config) {
            showToast("保存失败：与现有配置「\(conflict.name)」重复（同一工程下 \(config.platform.title) 仅允许配置 1 份）", isError: true)
            return false
        }
        if let idx = dsymUploadConfigs.firstIndex(where: { $0.id == config.id }) {
            dsymUploadConfigs[idx] = config
            for i in projects.indices {
                sanitizeDSYMSelection(for: &projects[i])
            }
            persist()
            return true
        }
        return false
    }

    func deleteDSYMUploadConfig(id: UUID) {
        dsymUploadConfigs.removeAll { $0.id == id }
        for i in projects.indices {
            projects[i].selectedDSYMUploadIDs.removeAll { $0 == id }
        }
        persist()
    }

    /// 针对历史产物的一键「补传 dSYM」（严格校验 Bundle ID 匹配，绝不允许跨应用补传；补传结果按平台覆写更新不留残余旧错标）
    @discardableResult
    func reuploadDSYM(for record: BuildRecord, configIDs: [UUID]) async -> [DSYMUploadOutcome] {
        guard !isReuploadingDSYM else {
            showToast("已有符号表补传任务正在执行，请稍候", isError: true)
            return []
        }
        guard let dsymPath = record.dsymZipPath, FileManager.default.fileExists(atPath: dsymPath) else {
            showToast("该历史产物缺少本地 .dSYM.zip 文件，无法补传", isError: true)
            return []
        }
        let targets = dsymUploadConfigs.filter {
            configIDs.contains($0.id) && $0.isEnabled && $0.isConfigured && $0.matches(bundleID: record.bundleIdentifier)
        }
        guard !targets.isEmpty else {
            showToast("请至少选择一个绑定于 \(record.bundleIdentifier) 且配置就绪的符号表平台", isError: true)
            return []
        }

        isReuploadingDSYM = true
        defer { isReuploadingDSYM = false }

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let frozen: FrozenDeliveryFile
        do {
            frozen = try await Task.detached(priority: .utility) {
                try FrozenDeliveryFile(source: dsymPath, destination: directory.appendingPathComponent("Symbols.dSYM.zip"),
                                       expected: record.evidence?.symbolsDigest)
            }.value
        } catch { showToast(error.localizedDescription, isError: true); return [] }
        let projScan = projects.first(where: { $0.id == record.projectID })?.lastScan
        let context = DSYMUploadContext(
            dsymZipPath: frozen.url.path,
            unzippedDSYMsDir: nil,
            bundleID: record.bundleIdentifier,
            version: record.version,
            buildNumber: record.buildNumber,
            dsymUUIDs: record.dsymUUIDs,
            discoveredGoogleServicePlistPath: projScan?.discoveredGoogleServicePlistPath,
            discoveredFirebaseUploadSymbolsPath: projScan?.discoveredFirebaseUploadSymbolsPath
        )

        var outcomes: [DSYMUploadOutcome] = []
        for cfg in targets {
            guard record.evidence == nil, buildHistory.contains(record), dsymUploadConfigs.contains(cfg),
                  let permit = authorize("上传符号", recordID: record.id, target: cfg.id.uuidString,
                                         body: "\(record.bundleIdentifier) · \(record.version)\n\(cfg.name) · \(cfg.id)\n\(dsymPath)\n\(frozen.digest)"),
                  await frozen.unchanged(), !Task.isCancelled, buildHistory.contains(record), dsymUploadConfigs.contains(cfg) else { continue }
            let outcome = await DSYMUploadService.upload(config: cfg, context: context) { _, _ in }
            completeAttempt(permit, success: outcome.succeeded)
            outcomes.append(outcome)
        }

        if let freshIdx = buildHistory.firstIndex(where: { $0.id == record.id }) {
            for outcome in outcomes {
                if let existingIdx = buildHistory[freshIdx].dsymUploadOutcomes.firstIndex(where: {
                    $0.platform == outcome.platform && $0.configName == outcome.configName
                }) {
                    buildHistory[freshIdx].dsymUploadOutcomes[existingIdx] = outcome
                } else {
                    buildHistory[freshIdx].dsymUploadOutcomes.append(outcome)
                }
            }
            persist()
        }

        guard !outcomes.isEmpty else { showToast("未上传符号，请核对来源与审批状态", isError: true); return [] }
        let okCount = outcomes.filter(\.succeeded).count
        if okCount == outcomes.count {
            showToast("已成功补传 dSYM 至 \(okCount) 个平台")
        } else if let firstFail = outcomes.first(where: { !$0.succeeded }) {
            showToast("补传完成 (\(okCount)/\(outcomes.count))：\(firstFail.configName) \(firstFail.message)", isError: true)
        }
        return outcomes
    }

    private(set) var resendingNotificationRecordIDs: Set<UUID> = []

    /// 历史记录只保存发送结果，不能用同名配置猜测原收件人。
    /// - Parameter record: 用户在产物库中选中的记录。
    /// - Returns: 当前所属工程明确勾选且仍可用的通知方案，无法安全发送时返回空值。
    func notificationResendPlan(for record: BuildRecord) -> NotificationResendPlan? {
        guard buildHistory.contains(record),
              let delivery = record.distributionOutcomes.first(where: { $0.supportsNotification }),
              let project = projects.first(where: { $0.id == record.projectID }) else { return nil }
        let bots = botConfigs.filter { project.selectedBotIDs.contains($0.id) && $0.isEnabled && $0.isConfigured }
        let emails = emailConfigs.filter { project.selectedEmailIDs.contains($0.id) && $0.isEnabled && $0.isConfigured }
        guard !bots.isEmpty || !emails.isEmpty else { return nil }
        return NotificationResendPlan(record: record, delivery: delivery, bots: bots, emails: emails)
    }

    func resendBotNotifications(confirmed plan: NotificationResendPlan) async {
        let record = plan.record
        guard !isRedistributing, !resendingNotificationRecordIDs.contains(record.id) else {
            showToast("正在补传或重发通知，请稍候", isError: true)
            return
        }
        guard notificationResendPlan(for: record) == plan else {
            showToast("产物或通知对象已变化，请重新确认", isError: true)
            return
        }
        resendingNotificationRecordIDs.insert(record.id)
        defer { resendingNotificationRecordIDs.remove(record.id) }
        let targetBots = plan.bots
        let targetEmails = plan.emails
        let totalTargets = targetBots.count + targetEmails.count

        let context = BotMessageContext(
            appName: record.projectName,
            bundleID: record.bundleIdentifier,
            version: record.version,
            buildNumber: record.buildNumber,
            branch: record.gitBranch,
            packType: record.packagingType.title,
            configuration: record.configuration,
            ipaSize: record.formattedFileSize,
            duration: record.formattedDuration,
            changelog: record.changelog,
            downloadURL: plan.delivery.installationLink,
            succeeded: record.canNotifyDelivery,
            errorSummary: nil
        )

        let (bots, emails) = await sendHistoryNotifications(plan, context: context, requiresProjectSelection: true)
        if let index = buildHistory.firstIndex(where: { $0.id == record.id }) {
            buildHistory[index].botOutcomes.append(contentsOf: bots)
            buildHistory[index].emailOutcomes.append(contentsOf: emails)
            persist()
        }
        let okCount = bots.filter(\.succeeded).count + emails.filter(\.succeeded).count
        let attemptedCount = bots.count + emails.count
        let firstError = bots.first(where: { !$0.succeeded })?.message ?? emails.first(where: { !$0.succeeded })?.message
        if attemptedCount == 0 {
            showToast("未发送任何通知，请检查链接、渠道状态与审批结果", isError: true)
        } else if okCount == 0, let firstError {
            showToast("推送失败：\(firstError)", isError: true)
        } else {
            showToast("已重新发送通知：成功 \(okCount)/\(totalTargets)", isError: okCount < totalTargets)
        }
    }

    /// 供测试与发送路径统一确定通知锚点：常规渠道必须具合法安装链接，TestFlight 允许以唯一交付标识发送提交通知。
    nonisolated static func notificationTargetAnchor(delivery: DistributionOutcome, downloadURL: String?) -> (anchor: String, displayLink: String)? {
        if let link = downloadURL, !link.isEmpty {
            return (link, link)
        }
        if delivery.platform == .testFlight && delivery.succeeded {
            return ("testflight:\(delivery.id.uuidString)", "TestFlight 提交通知（无安装链接）")
        }
        return nil
    }

    /// 发送期间用户仍可编辑配置，每次异步返回后都要尊重已撤销的目标。
    /// - Parameters:
    ///   - plan: 操作开始时确定的目标快照。
    ///   - context: 当前产物的通知内容。
    ///   - requiresProjectSelection: 重发依赖原工程勾选，补传则使用弹窗中的独立选择。
    /// - Returns: 各目标的发送或跳过结果。
    private func sendHistoryNotifications(
        _ plan: NotificationResendPlan, context: BotMessageContext, requiresProjectSelection: Bool
    ) async -> ([BotNotificationOutcome], [EmailNotificationOutcome]) {
        var bots: [BotNotificationOutcome] = []
        var emails: [EmailNotificationOutcome] = []
        let reason = "产物或通知配置已变化，已跳过，请重新确认"
        func isCurrent() -> Bool {
            buildHistory.contains(plan.record) && !Task.isCancelled && plan.delivery.supportsNotification
                && plan.delivery.installationLink == context.downloadURL
                && (!requiresProjectSelection || plan.record.distributionOutcomes.contains(plan.delivery))
        }
        guard let targetInfo = Self.notificationTargetAnchor(delivery: plan.delivery, downloadURL: context.downloadURL) else {
            return ([], [])
        }
        for bot in plan.bots {
            let project = projects.first { $0.id == plan.record.projectID }
            guard isCurrent(), botConfigs.contains(bot),
                  !requiresProjectSelection || project?.selectedBotIDs.contains(bot.id) == true else {
                bots.append(.init(botName: bot.name, platform: bot.platform, succeeded: false, message: reason))
                continue
            }
            guard let permit = authorize("机器人通知", recordID: plan.record.id, target: bot.id.uuidString + "|" + targetInfo.anchor, deliveryID: plan.delivery.id,
                                         body: "交付 \(plan.delivery.id)\n\(bot.name) · \(bot.id)\n\(targetInfo.displayLink)\n\(context.render(bot.customTitleTemplate))\n\(context.render(bot.customBodyTemplate))"),
                  isCurrent(), botConfigs.contains(bot) else { continue }
            let result = await BotNotifierService.send(bot: bot, context: context)
            completeAttempt(permit, success: result.succeeded)
            bots.append(result)
        }
        for email in plan.emails {
            let project = projects.first { $0.id == plan.record.projectID }
            guard isCurrent(), emailConfigs.contains(email),
                  !requiresProjectSelection || project?.selectedEmailIDs.contains(email.id) == true else {
                emails.append(.init(configName: email.name, recipientCount: 0, succeeded: false, message: reason))
                continue
            }
            for recipient in Set(email.parsedRecipients + email.parsedCCRecipients).sorted() {
                let copyOnly = !email.parsedRecipients.contains(recipient)
                let role = copyOnly ? "抄送" : "收件人"
                guard isCurrent(), emailConfigs.contains(email),
                      let permit = authorize("邮件通知", recordID: plan.record.id, target: [email.id.uuidString, recipient, targetInfo.anchor].joined(separator: "|"), deliveryID: plan.delivery.id,
                                             body: "交付 \(plan.delivery.id)\n\(email.senderAddress) · \(email.smtpHost)\n\(role) \(recipient)\n\(targetInfo.displayLink)\n\(context.render(email.customSubjectTemplate))\n\(context.render(email.customBodyTemplate))"),
                      isCurrent(), emailConfigs.contains(email) else { continue }
                var single = email
                single.recipients = recipient
                single.ccRecipients = ""
                let result = await EmailNotifierService.send(config: single, context: context, copyOnly: copyOnly)
                completeAttempt(permit, success: result.succeeded)
                emails.append(result)
            }
        }
        return (bots, emails)
    }

    func deleteHistoryRecord(id: UUID, deleteFile: Bool = false) {
        guard let target = buildHistory.first(where: { $0.id == id }) else { return }
        let res = removeHistoryRecords([target], deleteFiles: deleteFile)
        if deleteFile && res.freedBytes > 0 {
            showToast("已删除记录（释放 \(FormatHelper.bytes(res.freedBytes))）")
        } else if deleteFile {
            showToast("已删除记录，未释放磁盘空间")
        } else {
            showToast("已移除该条历史记录（保留沙盒 IPA 文件）")
        }
    }

    func clearHistoryForSelectedProject(deleteFiles: Bool = false) {
        guard let id = selectedProjectID else { return }
        let targets = buildHistory.filter { $0.projectID == id }
        let res = removeHistoryRecords(targets, deleteFiles: deleteFiles)
        if deleteFiles && res.freedBytes > 0 {
            showToast("已清空 \(res.removedCount) 条记录并删除沙盒 IPA（释放 \(FormatHelper.bytes(res.freedBytes))）")
        } else if deleteFiles {
            showToast("已清空 \(res.removedCount) 条记录并清理相关文件")
        } else {
            showToast("已清空 \(res.removedCount) 条历史记录（保留沙盒 IPA 文件）")
        }
    }

    func clearAllHistory(deleteFiles: Bool = false) {
        let targets = buildHistory
        let res = removeHistoryRecords(targets, deleteFiles: deleteFiles)
        if deleteFiles && res.freedBytes > 0 {
            showToast("已清空全部 \(res.removedCount) 条记录并删除沙盒 IPA（释放 \(FormatHelper.bytes(res.freedBytes))）")
        } else if deleteFiles {
            showToast("已清空全部 \(res.removedCount) 条记录并清理相关文件")
        } else {
            showToast("已清空全部 \(res.removedCount) 条历史记录（保留沙盒 IPA 文件）")
        }
    }

    func refreshToolchain(forceRefresh: Bool = false) async {
        isRefreshingToolchain = true
        defer { isRefreshingToolchain = false }
        async let baseInfo = ProjectScanner.inspectToolchainEnvironment(forceRefresh: forceRefresh)
        async let xcodes = BuildGovernanceService.discoverInstalledXcodes()
        var info = await baseInfo
        info.installedXcodes = await xcodes
        toolchainInfo = info
    }

    // MARK: - v1.2.0 App Store Connect 原生自动化（TestFlight 处理追踪、免合规、What to Test、一键注册 UDID）

    var activeASCCredentials: ASCCredentials? {
        guard let prof = distributionProfiles.first(where: {
            $0.platform == .testFlight
                && !$0.ascKeyID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !$0.ascIssuerID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !$0.ascP8FilePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else { return nil }
        return ASCCredentials(keyID: prof.ascKeyID, issuerID: prof.ascIssuerID, p8KeyPath: prof.ascP8FilePath)
    }

    func startTrackingTestFlightBuildIfNeeded(record: BuildRecord, request: BuildRequest) {
        guard record.status == .succeeded,
              record.packagingType == .testFlight,
              let tfProfile = request.distributions.first(where: { $0.platform == .testFlight && $0.ascTrackProcessing }),
              record.distributionOutcomes.contains(where: { $0.platform == .testFlight && $0.succeeded }) else {
            return
        }
        let creds = ASCCredentials(keyID: tfProfile.ascKeyID, issuerID: tfProfile.ascIssuerID, p8KeyPath: tfProfile.ascP8FilePath)
        guard creds.isValid else { return }

        let recordID = record.id
        ascTracker.updateState(
            recordID: recordID,
            appName: record.projectName,
            bundleID: record.bundleIdentifier,
            version: record.version,
            buildNumber: record.buildNumber,
            state: .uploaded,
            note: "已上传至 App Store Connect，等待 Apple 处理中..."
        )

        let task = Task { [weak self] in
            guard let self else { return }
            let started = Date()
            var pollIndex = 0
            while !Task.isCancelled && Date().timeIntervalSince(started) < 45 * 60 {
                let waitSecs: UInt64 = pollIndex == 0 ? 30 : (pollIndex < 4 ? 60 : 120)
                try? await Task.sleep(nanoseconds: waitSecs * 1_000_000_000)
                if Task.isCancelled { break }
                pollIndex += 1

                guard let token = try? AppStoreConnectAPIService.makeAuthorizationToken(credentials: creds),
                      let appID = await AppStoreConnectAPIService.findAppID(bundleID: record.bundleIdentifier, token: token),
                      let lookup = await AppStoreConnectAPIService.fetchBuildState(appID: appID, buildNumber: record.buildNumber, token: token) else {
                    continue
                }

                await MainActor.run {
                    self.ascTracker.updateState(
                        recordID: recordID,
                        appName: record.projectName,
                        bundleID: record.bundleIdentifier,
                        version: record.version,
                        buildNumber: record.buildNumber,
                        state: lookup.processingState,
                        ascBuildID: lookup.buildID,
                        note: lookup.processingState.title
                    )
                    if let idx = self.buildHistory.firstIndex(where: { $0.id == recordID }) {
                        self.buildHistory[idx].ascProcessingState = lookup.processingState
                        self.buildHistory[idx].ascBuildID = lookup.buildID
                        self.persist()
                    }
                }

                if lookup.processingState == .valid {
                    let summaryNote = "处理完成，请逐项确认合规、测试说明和分组，尚未核对可测状态"
                    await MainActor.run {
                        self.ascTracker.updateState(
                            recordID: recordID,
                            appName: record.projectName,
                            bundleID: record.bundleIdentifier,
                            version: record.version,
                            buildNumber: record.buildNumber,
                            state: .valid,
                            ascBuildID: lookup.buildID,
                            note: summaryNote
                        )
                        self.showToast("\(record.projectName) v\(record.version) (\(record.buildNumber)) TestFlight：\(summaryNote)")
                    }
                    break
                } else if lookup.processingState.isTerminal {
                    await MainActor.run {
                        self.showToast("TestFlight 处理状态异常：\(lookup.processingState.title)", isError: true)
                    }
                    break
                }
            }
        }
        ascTracker.registerTask(task, for: recordID)
    }

    func registerDeviceUDIDToASC(device: ConnectedIOSDevice) async -> (Bool, String) {
        guard let creds = activeASCCredentials else {
            return (false, "请先在「分发与通知 → TestFlight」配置 App Store Connect API Key (.p8)")
        }
        let res = await AppStoreConnectAPIService.registerDeviceUDID(name: device.name, udid: device.udid, credentials: creds)
        showToast(res.message, isError: !res.succeeded)
        if res.succeeded {
            let syncRes = await AppStoreConnectAPIService.syncActiveProfilesToLocalXcode(credentials: creds)
            if syncRes.succeeded && syncRes.count > 0 {
                await refreshSigningAssets()
            }
        }
        return (res.succeeded, res.message)
    }

    func syncCloudProfilesFromASC() async {
        guard let creds = activeASCCredentials else {
            showToast("请先在「分发与通知 → TestFlight」配置 App Store Connect API Key (.p8)", isError: true)
            return
        }
        let res = await AppStoreConnectAPIService.syncActiveProfilesToLocalXcode(credentials: creds)
        showToast(res.message, isError: !res.succeeded)
        if res.succeeded {
            await refreshSigningAssets()
        }
    }

    // MARK: - v1.2.0 静默绿灯开打、URL Scheme 调度与定时构建引擎

    /// 供状态栏控制台使用：若当前工程完全绿灯且无 Git 脏工作区/落后提交，则在后台直接启动构建而不打断用户当前窗口
    func startSilentBuildIfGreenLight(for projectID: UUID) -> Bool {
        guard !isBuildLaunchBusy, let proj = projects.first(where: { $0.id == projectID }), let scan = proj.lastScan else {
            return false
        }
        let report = readinessReport(for: proj)
        guard report.blockers.isEmpty else { return false }
        if scan.gitInfo.isGitRepo && (scan.gitInfo.hasUncommittedChanges || scan.gitInfo.behindCount > 0 || scan.gitInfo.hasOngoingGitOperation) {
            return false
        }
        requestStartBuild(for: projectID)
        return true
    }

    func handleIncomingURL(_ url: URL) {
        guard let action = CLIBridgeService.parseURL(url) else { return }
        switch action {
        case .build(let projectQuery, let presetName):
            let targetProj: IOSProjectRecord? = {
                if let q = projectQuery?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
                    if let id = UUID(uuidString: q) { return projects.first { $0.id == id } }
                    let exact = projects.filter { $0.displayTitle.caseInsensitiveCompare(q) == .orderedSame }
                    let matches = exact
                    return matches.count == 1 ? matches.first : nil
                }
                return nil
            }()
            guard let proj = targetProj else {
                showToast("CLI 调度无法唯一确定工程，请使用工程 ID", isError: true)
                return
            }
            navigate(to: .build, projectID: proj.id)
            if let presetName {
                let exact = proj.presets.filter { $0.name.caseInsensitiveCompare(presetName) == .orderedSame }
                let matches = exact
                guard matches.count == 1, let preset = matches.first else {
                    showToast("CLI 调度无法唯一确定打包方案，已停止", isError: true)
                    return
                }
                guard Self.review("应用方案", proj.displayTitle + " · " + preset.name) else { return }
                applyPreset(preset, for: proj.id, startAfterRefresh: false)
            }
            showToast("CLI 请求待审。请核对参数后在工作台启动本地构建")

        case .inspect(let ipaPath):
            guard buildHistory.contains(where: { $0.ipaPath == ipaPath }), Self.review("检查历史产物", ipaPath) else { return }
            inspectIPA(at: ipaPath)

        case .resign(let ipaPath):
            guard buildHistory.contains(where: { $0.ipaPath == ipaPath }), Self.review("打开历史产物", ipaPath) else { return }
            openResignWorkbench(forIPAPath: ipaPath)

        case .openDeviceHub:
            openDeviceHub()

        case .setTheme(let mode):
            themeMode = mode
            showToast("已通过 CLI 切换外观为「\(mode.title)」")

        case .openTab(let tab):
            navigate(to: tab)
        }
    }

    /// 导出 5 件套标准交付压缩包（IPA + dSYM + RELEASE_NOTES + BUILD_MANIFEST + INSTALL_GUIDE）
    func exportDeliveryBundle(for record: BuildRecord) {
        let panel = NSSavePanel()
        panel.title = "导出 5 件套交付压缩包"
        panel.nameFieldStringValue = "\(record.projectName)-v\(record.version)-b\(record.buildNumber)-Delivery.zip"
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        Task {
            let res = await BuildGovernanceService.exportDeliveryBundle(record: record, destinationZipURL: dest)
            showToast(res.1, isError: !res.0)
            if res.0 {
                NSWorkspace.shared.activateFileViewerSelecting([dest])
            }
        }
    }

    /// 同步工程仓库级脱敏模板 (.ipabuilder.json)
    func exportRepoTeamTemplate(for projectID: UUID) {
        guard let proj = projects.first(where: { $0.id == projectID }) else { return }
        let tpl = BuildGovernanceService.buildRepoTemplate(from: proj)
        do {
            let url = try BuildGovernanceService.saveRepoTemplate(tpl, toProjectRoot: proj.rootPath)
            showToast("已生成脱敏团队模板 \(url.lastPathComponent)（可安全提交 Git）")
        } catch {
            showToast("写入 .ipabuilder.json 失败：\(error.localizedDescription)", isError: true)
        }
    }

    func importRepoTeamTemplate(for projectID: UUID) {
        guard let proj = projects.first(where: { $0.id == projectID }),
              let tpl = BuildGovernanceService.loadRepoTemplate(atProjectRoot: proj.rootPath) else {
            showToast("工程根目录未找到 .ipabuilder.json 团队模板", isError: true)
            return
        }
        updateProject(projectID) { p in
            for lane in tpl.lanes {
                if !p.presets.contains(where: { $0.name == lane.name }) {
                    p.presets.append(BuildPreset(
                        name: lane.name,
                        packagingType: lane.packagingType,
                        scheme: lane.scheme.isEmpty ? p.selectedScheme : lane.scheme,
                        configuration: lane.configuration,
                        signingMode: p.signingMode,
                        fastPackForDev: p.fastPackForDev,
                        cleanBeforeBuild: p.cleanBeforeBuild,
                        autoIncrementBuild: lane.buildIncrementStrategy == .writeToSource,
                        namingRule: p.namingRule,
                        selectedDistributionID: p.selectedDistributionID,
                        selectedBotIDs: p.selectedBotIDs,
                        environmentTag: lane.environmentTag,
                        buildIncrementStrategy: lane.buildIncrementStrategy,
                        extraXcodebuildArgs: lane.extraXcodebuildArgs,
                        flutterFlavor: lane.flutterFlavor,
                        flutterDartDefineFile: lane.flutterDartDefineFile,
                        flutterObfuscate: lane.flutterObfuscate,
                        iconBadge: lane.iconBadge,
                        runUnitTestsBeforeBuild: lane.runUnitTestsBeforeBuild
                    ))
                }
            }
            for dl in tpl.deepLinks where !p.deepLinkTemplates.contains(where: { $0.urlTemplate == dl.urlTemplate }) {
                p.deepLinkTemplates.append(dl)
            }
        }
        showToast("已导入团队模板：\(tpl.lanes.count) 条发版配方，\(tpl.deepLinks.count) 条 DeepLink")
    }

    /// 极速刷新沙盒产物库体积（仅 2ms，避免每次打包后重复拉起 Ruby/Flutter 进程检查工具链版本）
    func refreshManagedVaultSize() async {
        await computeAndStoreManagedVaultSize()
    }

    @ObservationIgnored private var vaultScanGeneration: UInt64 = 0

    private func computeAndStoreManagedVaultSize() async {
        guard !inMemoryOnly else { return }
        vaultScanGeneration &+= 1
        let generation = vaultScanGeneration
        let vaultPath = ProjectScanner.managedArchivesRootDirectory()
        let size: Int64 = await Task.detached(priority: .utility) {
            ProjectScanner.computeDirectorySize(atPath: vaultPath)
        }.value
        guard generation == vaultScanGeneration,
              toolchainInfo.managedVaultPath != vaultPath || toolchainInfo.managedVaultSizeBytes != size else { return }
        var updated = toolchainInfo
        updated.managedVaultPath = vaultPath
        updated.managedVaultSizeBytes = size
        toolchainInfo = updated
    }

    // MARK: - 自定义窗口背景图管理（安全拷贝至软件专属目录，防止原图被删失效）

    func presentChooseCustomBackdropPanel() {
        let panel = NSOpenPanel()
        panel.title = "选择自定义窗口背景图片"
        panel.prompt = "设为背景"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]

        if let window = NSApp?.mainWindow ?? NSApp?.keyWindow, window.attachedSheet == nil {
            panel.beginSheetModal(for: window) { [weak self] response in
                guard response == .OK, let url = panel.url else { return }
                Task { @MainActor [weak self] in
                    _ = self?.setCustomBackdrop(from: url.path)
                }
            }
        } else {
            guard panel.runModal() == .OK, let url = panel.url else { return }
            _ = setCustomBackdrop(from: url.path)
        }
    }

    @discardableResult
    func setCustomBackdrop(from sourcePath: String) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: sourcePath),
              NSImage(contentsOfFile: sourcePath) != nil else {
            showToast("所选文件不是有效的图片格式，请重新选择 PNG / JPG / HEIC 图片", isError: true)
            return false
        }

        if inMemoryOnly {
            customBackdropPath = sourcePath
            backdropStyle = .customImage
            showToast("已应用自定义窗口背景图")
            return true
        }

        let dir = storageURL.deletingLastPathComponent()
        let ext = URL(fileURLWithPath: sourcePath).pathExtension.lowercased()
        let safeExt = ext.isEmpty ? "png" : ext
        let destURL = dir.appendingPathComponent("custom_backdrop_\(UUID().uuidString.prefix(8)).\(safeExt)")

        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try fm.copyItem(at: URL(fileURLWithPath: sourcePath), to: destURL)
            // 清理旧的自定义壁纸文件并刷新内存缓存
            if let old = customBackdropPath, old != destURL.path {
                MediaCacheService.shared.invalidateCustomBackdrop(atPath: old)
                if old.hasPrefix(dir.path) {
                    try? fm.removeItem(atPath: old)
                }
            }
            customBackdropPath = destURL.path
            backdropStyle = .customImage
            showToast("已更换自定义窗口背景图")
            return true
        } catch {
            showToast("保存自定义背景图失败：\(error.localizedDescription)", isError: true)
            return false
        }
    }

    /// 是否处于非默认外观状态（供「恢复默认」按钮准确判定可用性）
    var hasCustomAppearanceSettings: Bool {
        themeMode != .system
            || accentPalette != .oceanBlue
            || backdropStyle != .studioObsidian
            || customBackdropPath != nil
            || !animateBackdrop
    }

    /// 一键恢复全部外观为默认配置（跟随系统 + 深海蓝 + 曜石暖瓷 + 通透毛玻璃 + 开启动态流光 + 清理自定义图片），
    /// 原子更新且单次持久化，彻底解决多次点击无效或只重置部分字段的缺陷。
    func resetAppearanceToDefault() {
        let dir = storageURL.deletingLastPathComponent()
        if let old = customBackdropPath {
            MediaCacheService.shared.invalidateCustomBackdrop(atPath: old)
            if !inMemoryOnly && old.hasPrefix(dir.path) {
                try? FileManager.default.removeItem(atPath: old)
            }
        }
        isLoadingPersistedState = true
        customBackdropPath = nil
        themeMode = .system
        accentPalette = .oceanBlue
        backdropStyle = .studioObsidian
        glassIntensity = .airy
        animateBackdrop = true
        isLoadingPersistedState = false

        themeMode.applyToApplication()
        persist()
        showToast("已恢复默认外观（跟随系统 · 深海蓝 · 曜石暖瓷）")
    }

    func clearCustomBackdrop() {
        let dir = storageURL.deletingLastPathComponent()
        if let old = customBackdropPath {
            MediaCacheService.shared.invalidateCustomBackdrop(atPath: old)
            if !inMemoryOnly && old.hasPrefix(dir.path) {
                try? FileManager.default.removeItem(atPath: old)
            }
        }
        isLoadingPersistedState = true
        customBackdropPath = nil
        backdropStyle = .studioObsidian
        isLoadingPersistedState = false
        persist()
        showToast("已恢复默认「曜石暖瓷」工作室壁纸")
    }
}
