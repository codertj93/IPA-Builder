import Foundation
import SwiftUI

// MARK: - 全局活动中心（Global Activity Center）

nonisolated enum ActivityEventCategory: String, Codable, Sendable, Hashable, CaseIterable {
    case build
    case distribution
    case dsym
    case device
    case signing
    case network
    case inspection

    var title: String {
        switch self {
        case .build: return "构建打包"
        case .distribution: return "云端分发"
        case .dsym: return "符号表"
        case .device: return "真机操作"
        case .signing: return "签名授权"
        case .network: return "网络抓包"
        case .inspection: return "体检质检"
        }
    }

    var iconName: String {
        switch self {
        case .build: return "shippingbox.fill"
        case .distribution: return "paperplane.fill"
        case .dsym: return "ladybug.fill"
        case .device: return "iphone"
        case .signing: return "checkmark.seal.fill"
        case .network: return "waveform.path.ecg"
        case .inspection: return "magnifyingglass.circle.fill"
        }
    }
}

nonisolated enum ActivityEventStatus: String, Codable, Sendable, Hashable {
    case running
    case succeeded
    case warning
    case failed
    case info

    var tint: Color {
        switch self {
        case .running: return .blue
        case .succeeded: return .green
        case .warning: return .orange
        case .failed: return .red
        case .info: return .secondary
        }
    }

    var iconName: String {
        switch self {
        case .running: return "arrow.triangle.2.circlepath"
        case .succeeded: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .failed: return "xmark.octagon.fill"
        case .info: return "info.circle.fill"
        }
    }
}

nonisolated struct ActivityEvent: Identifiable, Sendable, Hashable {
    var id: UUID = UUID()
    var timestamp: Date = Date()
    var category: ActivityEventCategory
    var status: ActivityEventStatus
    var title: String
    var detail: String = ""
    var projectID: UUID? = nil
    var isRead: Bool = false
    /// 若支持一键重试，标识重试动作键（如 "rescan:<uuid>" / "build:<uuid>"）
    var retryActionKey: String? = nil
}

// MARK: - Git 智能分众发版日志聚合产物

nonisolated struct GeneratedReleaseNotesBundle: Sendable, Equatable {
    var commitCount: Int
    var filteredNoiseCount: Int
    var rangeLabel: String
    var engineeringText: String
    var teamQAText: String
    var appStoreReviewText: String

    func text(for audience: ReleaseNotesAudience) -> String {
        switch audience {
        case .engineering: return engineeringText
        case .teamQA: return teamQAText
        case .appStoreReview: return appStoreReviewText
        }
    }
}

// MARK: - App Store Connect 发布驾驶舱与真机授权模型

nonisolated struct ASCBuildSummaryItem: Identifiable, Sendable, Hashable {
    var id: String
    var version: String
    var buildNumber: String
    var uploadedDate: Date?
    var processingState: ASCBuildProcessingState
    var usesNonExemptEncryption: Bool?
    var betaReviewState: String?
    var whatsNew: String?
    var assignedBetaGroups: [String] = []
}

nonisolated struct ASCProfileCandidate: Identifiable, Sendable, Hashable {
    var id: String
    var name: String
    var uuid: String
    var profileType: String
    var bundleIDResourceID: String
    var certificateIDs: [String]
    var deviceIDs: [String]
    var expirationDate: Date?
}

nonisolated enum ASCProfileUpdateStrategy: String, CaseIterable, Identifiable, Sendable {
    case createNewSafe
    case replaceAfterVerify

    var id: String { rawValue }

    var title: String {
        switch self {
        case .createNewSafe: return "新增已授权描述文件（推荐 · 零风险）"
        case .replaceAfterVerify: return "更新并替换同名旧描述文件（先建后清）"
        }
    }

    var detail: String {
        switch self {
        case .createNewSafe:
            return "在 Apple 后台生成一份包含此新设备的新描述文件并同步至本机，绝不删除团队他人或 CI 正在引用的原件。"
        case .replaceAfterVerify:
            return "先创建新描述文件并验证下载解析成功后，再清理云端与本地旧件，网络异常时保留原件零损失。"
        }
    }
}

// MARK: - 真机截屏矢量标注模型

nonisolated enum ScreenshotAnnotationTool: String, CaseIterable, Identifiable, Sendable {
    case rectangle
    case arrow
    case mosaic

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rectangle: return "红框"
        case .arrow: return "箭头"
        case .mosaic: return "马赛克"
        }
    }

    var iconName: String {
        switch self {
        case .rectangle: return "rectangle"
        case .arrow: return "arrow.up.right"
        case .mosaic: return "checkerboard.rectangle"
        }
    }
}

nonisolated struct ScreenshotAnnotationStroke: Identifiable, Sendable, Hashable {
    var id: UUID = UUID()
    var tool: ScreenshotAnnotationTool
    /// 归一化坐标 (0...1)，与截屏实际像素尺寸解耦
    var startNormalizedX: Double
    var startNormalizedY: Double
    var endNormalizedX: Double
    var endNormalizedY: Double
}

// MARK: - 构建风险预警、双版本归因 Diff 与通用链接核验模型

nonisolated enum BuildRiskSeverity: String, Codable, Sendable, Hashable {
    case warning
    case critical
}

nonisolated struct BuildRiskAlert: Identifiable, Sendable, Hashable {
    var id: String
    var severity: BuildRiskSeverity
    var title: String
    var detail: String
    var category: String
}

nonisolated struct UniversalLinksCheckItem: Identifiable, Sendable, Hashable {
    var id: String { domain }
    var domain: String
    var checkedURL: String
    var httpStatus: Int?
    var redirected: Bool
    var jsonValid: Bool
    var appIDMatched: Bool
    var matchedPaths: [String]
    var summary: String
    var succeeded: Bool
}

nonisolated struct VersionCategoryDelta: Identifiable, Sendable, Hashable {
    var id: String { category }
    var category: String
    var oldBytes: Int64
    var newBytes: Int64
    var deltaBytes: Int64 { newBytes - oldBytes }
}

nonisolated struct VersionFileDelta: Identifiable, Sendable, Hashable {
    var id: String { path }
    var path: String
    var oldBytes: Int64
    var newBytes: Int64
    var deltaBytes: Int64 { newBytes - oldBytes }
}

nonisolated struct VersionDeltaAttributionReport: Sendable, Hashable {
    var oldLabel: String
    var newLabel: String
    var oldTotalBytes: Int64
    var newTotalBytes: Int64
    var totalDeltaBytes: Int64 { newTotalBytes - oldTotalBytes }
    var categoryDeltas: [VersionCategoryDelta]
    var topChangedFiles: [VersionFileDelta]
    var addedPermissions: [String]
    var removedPermissions: [String]
    var addedEntitlements: [String]
    var removedEntitlements: [String]
    var generatedAt: Date = Date()
}
