import Foundation
import Observation

/// 独立领域子 Store：App Store Connect TestFlight 云端处理状态实时追踪器（指数退避轮询，与主窗口渲染隔离）
@Observable
final class ASCTrackerStore {
    struct TrackedBuild: Identifiable, Sendable, Hashable {
        var id: UUID // BuildRecord.id
        var appName: String
        var bundleID: String
        var version: String
        var buildNumber: String
        var state: ASCBuildProcessingState
        var ascBuildID: String?
        var lastCheckedAt: Date
        var note: String
    }

    var trackedBuilds: [UUID: TrackedBuild] = [:]

    @ObservationIgnored private var activeTasks: [UUID: Task<Void, Never>] = [:]

    var activeProcessingCount: Int {
        trackedBuilds.values.filter { !$0.state.isTerminal }.count
    }

    var primaryActiveBuild: TrackedBuild? {
        trackedBuilds.values
            .filter { !$0.state.isTerminal }
            .sorted { $0.lastCheckedAt > $1.lastCheckedAt }
            .first
    }

    func updateState(
        recordID: UUID,
        appName: String,
        bundleID: String,
        version: String,
        buildNumber: String,
        state: ASCBuildProcessingState,
        ascBuildID: String? = nil,
        note: String = ""
    ) {
        trackedBuilds[recordID] = TrackedBuild(
            id: recordID,
            appName: appName,
            bundleID: bundleID,
            version: version,
            buildNumber: buildNumber,
            state: state,
            ascBuildID: ascBuildID,
            lastCheckedAt: Date(),
            note: note
        )
    }

    func registerTask(_ task: Task<Void, Never>, for recordID: UUID) {
        activeTasks[recordID]?.cancel()
        activeTasks[recordID] = task
    }

    func stopTracking(recordID: UUID) {
        activeTasks[recordID]?.cancel()
        activeTasks[recordID] = nil
    }

    func stopAll() {
        for task in activeTasks.values {
            task.cancel()
        }
        activeTasks.removeAll()
    }
}
