import Foundation

// MARK: - R3.3 编译耗时同比洞察（严格同条件基线对比，绝不拿重导或缺失元数据凑数）

nonisolated struct StageTimingDelta: Identifiable, Sendable, Equatable {
    let id: String
    let stageTitle: String
    let currentSeconds: TimeInterval
    let baselineSeconds: TimeInterval
    var deltaSeconds: TimeInterval { currentSeconds - baselineSeconds }
}

nonisolated enum BuildTimingComparisonResult: Sendable, Equatable {
    case unavailable(reason: String)
    case compared(
        baselineRecordID: UUID,
        baselineFinishedAt: Date,
        currentTotalSeconds: TimeInterval,
        baselineTotalSeconds: TimeInterval,
        deltaSeconds: TimeInterval,
        deltaPercent: Double,
        stageDeltas: [StageTimingDelta]
    )

    var compactBadgeText: String {
        switch self {
        case .unavailable:
            return "暂无可比基线"
        case .compared(_, _, _, _, let delta, _, _):
            if abs(delta) < 0.5 {
                return "耗时持平"
            } else if delta < 0 {
                return String(format: "比上次快 %.1fs", abs(delta))
            } else {
                return String(format: "比上次慢 %.1fs", delta)
            }
        }
    }

    var isRegression: Bool {
        if case .compared(_, _, _, _, let delta, let pct, _) = self {
            return delta >= 5.0 && pct >= 0.15
        }
        return false
    }

    var isImprovement: Bool {
        if case .compared(_, _, _, _, let delta, _, _) = self {
            return delta <= -2.0
        }
        return false
    }
}

nonisolated enum BuildTimingComparisonService {
    /// 查找同工程、同 Scheme、同 Configuration、同编译类型（排除 `.xcarchive` 重导）、同 Clean 状态、同工具链的最近一次成功构建作同比基线。
    /// 旧记录缺少可比元数据或无 `stageTimings` 时一律标「暂无可比基线」，绝不按 0 估算。
    static func compare(current: BuildRecord, against history: [BuildRecord]) -> BuildTimingComparisonResult {
        guard current.status == .succeeded else {
            return .unavailable(reason: "仅对成功构建计算编译耗时同比")
        }
        if current.isArchiveReexport == true {
            return .unavailable(reason: "免编译再导出不参与编译耗时同比")
        }
        guard let currentClean = current.usedCleanBuild,
              let currentDevDir = current.developerDirUsed,
              current.isArchiveReexport == false else {
            return .unavailable(reason: "旧记录缺少 Clean/工具链/重导元数据，暂无可比基线")
        }
        guard !current.stageTimings.isEmpty else {
            return .unavailable(reason: "本次构建未采集分阶段耗时，暂无可比基线")
        }

        let currentTotal = current.stageTimings.reduce(0.0) { $0 + max(0, $1.durationSeconds) }
        guard currentTotal > 0 else {
            return .unavailable(reason: "本次构建耗时为 0，暂无可比基线")
        }

        let baseline = history
            .filter { candidate in
                candidate.id != current.id
                    && candidate.status == .succeeded
                    && candidate.projectID == current.projectID
                    && candidate.scheme == current.scheme
                    && candidate.configuration == current.configuration
                    && candidate.isArchiveReexport == false
                    && candidate.usedCleanBuild == currentClean
                    && candidate.developerDirUsed == currentDevDir
                    && !candidate.stageTimings.isEmpty
                    && candidate.startedAt <= current.startedAt
            }
            .max(by: { $0.startedAt < $1.startedAt })

        guard let baseline else {
            return .unavailable(reason: "暂无同 Scheme/配置/Clean/工具链的历史成功基线")
        }

        let baselineTotal = baseline.stageTimings.reduce(0.0) { $0 + max(0, $1.durationSeconds) }
        guard baselineTotal > 0 else {
            return .unavailable(reason: "基线分阶段耗时为 0，暂无可比基线")
        }

        let baselineByStage = Dictionary(
            baseline.stageTimings.map { ($0.stage, $0.durationSeconds) },
            uniquingKeysWith: { _, latest in latest }
        )
        var stageDeltas: [StageTimingDelta] = []
        for timing in current.stageTimings {
            if let baseSec = baselineByStage[timing.stage] {
                stageDeltas.append(StageTimingDelta(
                    id: String(timing.stage.rawValue),
                    stageTitle: timing.stage.title,
                    currentSeconds: timing.durationSeconds,
                    baselineSeconds: baseSec
                ))
            }
        }

        let delta = currentTotal - baselineTotal
        let pct = delta / baselineTotal
        return .compared(
            baselineRecordID: baseline.id,
            baselineFinishedAt: baseline.finishedAt,
            currentTotalSeconds: currentTotal,
            baselineTotalSeconds: baselineTotal,
            deltaSeconds: delta,
            deltaPercent: pct,
            stageDeltas: stageDeltas
        )
    }
}

// MARK: - R3.1 「编完即装 + 聚焦抓包」执行绑定与领域约束

nonisolated struct PostBuildWorkflowBinding: Sendable, Equatable {
    let projectID: UUID
    let autoInstallDeviceID: String?
    let focusNetworkCapture: Bool

    var isActive: Bool {
        autoInstallDeviceID != nil || focusNetworkCapture
    }

    /// 领域硬不变量：
    /// - `TestFlight` / App Store 签名包硬性禁用编完即装（App Store 包禁止侧载）；
    /// - 批量队列与 `.xcarchive` 重导默认关闭编完即装；
    /// - 默认关闭，仅当用户为当前工程显式勾选并绑定了目标真机 ID 时生效。
    static func resolveForBuildLaunch(
        project: IOSProjectRecord,
        isQueuedBuild: Bool,
        isArchiveReexport: Bool
    ) -> PostBuildWorkflowBinding {
        let canAutoInstall = project.postBuildAutoInstallEnabled
            && project.selectedPackagingType != .testFlight
            && !isQueuedBuild
            && !isArchiveReexport
            && !project.postBuildAutoInstallDeviceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        let boundDevice = canAutoInstall
            ? project.postBuildAutoInstallDeviceID.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil

        let shouldFocusNetwork = project.postBuildFocusNetworkCapture
            && !isQueuedBuild
            && !isArchiveReexport

        return PostBuildWorkflowBinding(
            projectID: project.id,
            autoInstallDeviceID: boundDevice,
            focusNetworkCapture: shouldFocusNetwork
        )
    }
}
