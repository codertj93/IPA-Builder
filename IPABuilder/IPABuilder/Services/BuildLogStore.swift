import Foundation
import Observation

/// 线程安全的后台日志合帧缓冲器：
/// 在 xcodebuild 高频输出（数百行/秒）时，先在后台线程无阻塞汇总，再每 ~80ms 合并为一帧派发到 MainActor，
/// 彻底避免每行日志都创建主线程 Task 引起的 SwiftUI 重绘风暴与界面卡顿。
nonisolated final class BuildLogBatchBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [BuildLogLine] = []
    private var flushScheduled = false

    func append(level: BuildLogLevel, text: String) -> Bool {
        lock.lock()
        // 主线程繁忙期间按块裁剪，避免短时突发日志耗尽内存。
        if pending.count >= 8_000 { pending.removeFirst(4_000) }
        pending.append(BuildLogLine(level: level, text: text))
        let shouldSchedule = !flushScheduled
        if shouldSchedule {
            flushScheduled = true
        }
        lock.unlock()
        return shouldSchedule
    }

    func drain(resetSchedule: Bool = true) -> [BuildLogLine] {
        lock.lock()
        let batch = pending
        pending.removeAll(keepingCapacity: true)
        if resetSchedule {
            flushScheduled = false
        }
        lock.unlock()
        return batch
    }

    func clear() {
        lock.lock()
        pending.removeAll(keepingCapacity: false)
        flushScheduled = false
        lock.unlock()
    }
}

/// 独立的实时构建日志状态容器：
/// 与 AppStore 主体状态解耦，确保编译日志高频更新只刷新日志控制台视图，不连带触发侧边栏与左侧配置表单重绘。
@Observable
final class BuildLogStore {
    static let maxRetainedLines = 4000
    static let trimChunkSize = 500
    static let flushIntervalNanoseconds: UInt64 = 80_000_000 // 80ms 合帧窗口

    private(set) var lines: [BuildLogLine] = []
    private(set) var revision: UInt64 = 0

    @ObservationIgnored private let buffer = BuildLogBatchBuffer()
    @ObservationIgnored private var cachedFilterKey: FilterCacheKey?
    @ObservationIgnored private var cachedFilteredLines: [BuildLogLine] = []

    private struct FilterCacheKey: Equatable {
        let revision: UInt64
        let onlyErrorsAndWarnings: Bool
        let searchQuery: String
    }

    /// 供后台 BuildEngine 回调调用的高性能入队入口（线程安全、80ms 合帧）
    nonisolated func enqueueFromBackground(level: BuildLogLevel, text: String) {
        let shouldSchedule = buffer.append(level: level, text: text)
        guard shouldSchedule else { return }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: BuildLogStore.flushIntervalNanoseconds)
            await self?.flushBufferedLines()
        }
    }

    /// 立即将缓冲区内尚未刷新的日志合入主视图（构建结束、取消或导出前调用，确保零丢行）
    func flushBufferedLines() {
        let batch = buffer.drain(resetSchedule: true)
        guard !batch.isEmpty else { return }
        if batch.count >= Self.maxRetainedLines {
            lines = Array(batch.suffix(Self.maxRetainedLines))
            revision &+= 1
            return
        }
        lines.append(contentsOf: batch)
        if lines.count > Self.maxRetainedLines {
            let overflow = lines.count - Self.maxRetainedLines
            let removeCount = max(Self.trimChunkSize, overflow)
            lines.removeFirst(min(removeCount, lines.count))
        }
        revision &+= 1
    }

    /// 同步追加单条日志（主要用于单元测试或少量手动注入）
    func appendImmediate(level: BuildLogLevel, text: String) {
        lines.append(BuildLogLine(level: level, text: text))
        if lines.count > Self.maxRetainedLines {
            lines.removeFirst(Self.trimChunkSize)
        }
        revision &+= 1
    }

    func replaceAll(_ newLines: [BuildLogLine]) {
        buffer.clear()
        lines = newLines
        revision &+= 1
    }

    func clear() {
        buffer.clear()
        lines.removeAll(keepingCapacity: false)
        cachedFilterKey = nil
        cachedFilteredLines = []
        revision &+= 1
    }

    /// 带记忆化缓存的日志筛选，避免视图滚动或悬浮交互时重复遍历 4000 行日志
    func filteredLines(onlyErrorsAndWarnings: Bool, searchText: String) -> [BuildLogLine] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let key = FilterCacheKey(
            revision: revision,
            onlyErrorsAndWarnings: onlyErrorsAndWarnings,
            searchQuery: query
        )
        if let cachedFilterKey, cachedFilterKey == key {
            return cachedFilteredLines
        }
        let result: [BuildLogLine]
        if !onlyErrorsAndWarnings && query.isEmpty {
            result = lines
        } else {
            result = lines.filter { line in
                if onlyErrorsAndWarnings && !(line.level == .error || line.level == .warning) {
                    return false
                }
                if !query.isEmpty && !line.text.lowercased().contains(query) {
                    return false
                }
                return true
            }
        }
        cachedFilterKey = key
        cachedFilteredLines = result
        return result
    }

    func joinedPlainText() -> String {
        flushBufferedLines()
        return lines.map(\.text).joined(separator: "\n")
    }
}
