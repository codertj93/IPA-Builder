import Foundation
import Observation

/// 全局活动中心（独立领域 Store）：
/// 有界留存本次会话最近 200 条关键异步任务事件（构建 / 分发 / dSYM / 真机装机 / ASC 状态 / 抓包异常），
/// 彻底解决 3 秒 Toast 消失漏看问题，并严格与主窗口/侧边栏渲染隔离。
@Observable
final class ActivityCenterStore {
    static let maxEvents = 200

    var events: [ActivityEvent] = []
    var isPresented: Bool = false

    @ObservationIgnored private var retryHandlers: [String: @MainActor () -> Void] = [:]

    var unreadCount: Int {
        events.reduce(0) { $0 + ($1.isRead ? 0 : 1) }
    }

    var unreadFailureCount: Int {
        events.reduce(0) { $0 + (!$1.isRead && $1.status == .failed ? 1 : 0) }
    }

    var activeRunningCount: Int {
        events.reduce(0) { $0 + ($1.status == .running ? 1 : 0) }
    }

    @discardableResult
    func record(
        category: ActivityEventCategory,
        status: ActivityEventStatus,
        title: String,
        detail: String = "",
        projectID: UUID? = nil,
        retryActionKey: String? = nil,
        retryHandler: (@MainActor () -> Void)? = nil
    ) -> UUID {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return UUID() }
        let event = ActivityEvent(
            category: category,
            status: status,
            title: trimmedTitle,
            detail: detail.trimmingCharacters(in: .whitespacesAndNewlines),
            projectID: projectID,
            isRead: isPresented,
            retryActionKey: retryActionKey
        )
        if let key = retryActionKey, let handler = retryHandler {
            retryHandlers[key] = handler
        }
        events.insert(event, at: 0)
        if events.count > Self.maxEvents {
            let dropped = events.suffix(from: Self.maxEvents)
            for item in dropped {
                if let key = item.retryActionKey, !events.prefix(Self.maxEvents).contains(where: { $0.retryActionKey == key }) {
                    retryHandlers.removeValue(forKey: key)
                }
            }
            events.removeLast(events.count - Self.maxEvents)
        }
        return event.id
    }

    func update(
        id: UUID,
        status: ActivityEventStatus,
        title: String? = nil,
        detail: String? = nil
    ) {
        guard let idx = events.firstIndex(where: { $0.id == id }) else { return }
        events[idx].status = status
        if let title { events[idx].title = title }
        if let detail { events[idx].detail = detail }
        if !isPresented {
            events[idx].isRead = false
        }
    }

    func markAllRead() {
        for idx in events.indices {
            if !events[idx].isRead {
                events[idx].isRead = true
            }
        }
    }

    func clearCompleted() {
        events.removeAll { $0.status != .running }
        let remainingKeys = Set(events.compactMap(\.retryActionKey))
        retryHandlers = retryHandlers.filter { remainingKeys.contains($0.key) }
    }

    func canRetry(_ event: ActivityEvent) -> Bool {
        guard let key = event.retryActionKey else { return false }
        return retryHandlers[key] != nil
    }

    func triggerRetry(for event: ActivityEvent) {
        guard let key = event.retryActionKey, let handler = retryHandlers[key] else { return }
        isPresented = false
        handler()
    }
}
