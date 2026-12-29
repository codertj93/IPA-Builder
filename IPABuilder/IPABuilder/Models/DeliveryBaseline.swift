import Foundation

/// 交付事实与可用于比较的起点分离，回退或未知结果不会被之后的成功清除。
nonisolated struct DeliveryBaseline: Codable, Sendable {
    var latestSequence = 0
    var revision = 0
    var latestRecord: UUID?
    var comparisonRecord: UUID?
    var requiresReview = false

    mutating func accept(record: UUID, sequence: Int, forward: Bool?, trusted: Bool) {
        guard sequence > latestSequence else { return }
        if !trusted || (latestRecord != nil && forward != true) { requiresReview = true }
        latestRecord = record
        latestSequence = sequence
        if !requiresReview { comparisonRecord = record }
        revision += 1
    }

    mutating func review(record: UUID, expectedRevision: Int, trusted: Bool) throws {
        guard trusted, revision == expectedRevision, latestRecord == record else {
            throw RepositoryIssue("来源不可核验或目标回执已变化")
        }
        comparisonRecord = record
        requiresReview = false
        revision += 1
    }
}

extension DeliveryState {
    mutating func confirmDelivery(_ attemptID: UUID, forward: Bool?, trusted: Bool) {
        guard let index = attempts.firstIndex(where: { $0.id == attemptID }),
              let record = attempts[index].recordID else { return }
        let attempt = attempts[index]
        var state = baselines?[attempt.key] ?? DeliveryBaseline()
        state.accept(record: record, sequence: attempt.sequence, forward: forward, trusted: trusted)
        attempts[index].confirmed = true
        if baselines == nil { baselines = [:] }
        baselines?[attempt.key] = state
    }
}

extension AppStore {
    /// 人工核对渠道比较起点（回退或未知来源锁定后必须按当前修订号与可信来源显式复核解锁）。
    @discardableResult
    func reviewDeliveryBaseline(
        targetKey: String,
        recordID: UUID,
        expectedRevision: Int,
        trusted: Bool,
        confirm: @MainActor (String) -> Bool = { AppStore.review("核对渠道比较起点", $0) }
    ) -> Bool {
        guard var baseline = deliveryState.baselines?[targetKey],
              baseline.requiresReview,
              baseline.revision == expectedRevision,
              baseline.latestRecord == recordID else {
            showToast("比较起点已变化或无需复核", isError: true)
            return false
        }
        let record = buildHistory.first(where: { $0.id == recordID })
        let previous = buildHistory.first(where: { $0.id == baseline.comparisonRecord })
        let summary = """
        目标标识：\(targetKey)
        当前生效记录：\(record.map { "\($0.projectName) v\($0.version) (\($0.buildNumber)) · \($0.id)" } ?? recordID.uuidString)
        原比较起点：\(previous.map { "v\($0.version) (\($0.buildNumber)) · \($0.id)" } ?? "无")
        当前修订号：\(baseline.revision)（最近成功序号 #\(baseline.latestSequence)）
        来源可信状态：\(trusted ? "已核验完整来源证据" : "缺少全程读取证明，不允许解除比较锁")
        """
        guard confirm(summary) else { return false }
        guard deliveryState.baselines?[targetKey]?.revision == expectedRevision else {
            showToast("核对期间目标回执已变化，请重新核对", isError: true)
            return false
        }
        do {
            try baseline.review(record: recordID, expectedRevision: expectedRevision, trusted: trusted)
            deliveryState.baselines?[targetKey] = baseline
            persist(immediately: true)
            showToast("已按修订号 #\(baseline.revision) 更新该渠道比较起点")
            return true
        } catch {
            showToast(error.localizedDescription, isError: true)
            return false
        }
    }
}
