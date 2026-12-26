import Foundation

// MARK: - 会话快照与批量接口 Diff 引擎（纯内存 ≤ 5 份 / ≤ 32 MiB，HAR 严格仅元数据对比）

nonisolated enum NetworkSnapshotSource: String, Sendable, Equatable {
    case liveMemory
    case importedHAR

    var badgeText: String {
        switch self {
        case .liveMemory: return "内存快照"
        case .importedHAR: return "HAR（仅元数据）"
        }
    }
}

nonisolated struct NetworkSessionSnapshot: Identifiable, Sendable {
    var id: UUID = UUID()
    var name: String
    var createdAt: Date = Date()
    var source: NetworkSnapshotSource
    var estimatedBytes: Int
    var entries: [NetworkCaptureEntry]
    var trimmedBodyCount: Int = 0
}

/// 纯内存会话快照管理器：最多保存 5 份命名快照，总字节预算独立上限 32 MiB，绝不落盘。
nonisolated struct NetworkSessionSnapshotVault: Sendable {
    static let maxSnapshots = 5
    static let maxTotalBytes = 32 * 1024 * 1024 // 32 MiB

    private(set) var snapshots: [NetworkSessionSnapshot] = []

    var totalEstimatedBytes: Int {
        snapshots.reduce(0) { $0 + $1.estimatedBytes }
    }

    /// 将当前内存抓包条目冻结为命名快照，严格执行单份与总量 32 MiB 预算和 5 份上限。
    mutating func saveLiveSnapshot(
        name: String,
        entries: [NetworkCaptureEntry],
        createdAt: Date = Date()
    ) -> (snapshot: NetworkSessionSnapshot, evictedNames: [String]) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmedName.isEmpty ? "会话快照 \(snapshots.count + 1)" : trimmedName

        // 仅保留非 marker 流量；对来自 HAR 导入的条目严格剥离正文（保证 HAR 仅做元数据对比）
        var filtered: [NetworkCaptureEntry] = entries.filter { !$0.isMarker }.map { item in
            guard item.clientIP == "HAR 导入" else { return item }
            var copy = item
            copy.requestBodyData = Data()
            copy.responseBodyData = Data()
            copy.requestBodyTruncated = true
            copy.responseBodyTruncated = true
            return copy
        }
        let allFromHAR = !filtered.isEmpty && filtered.allSatisfy { $0.clientIP == "HAR 导入" }
        var trimmedCount = 0
        var estimated = Self.estimateBytes(for: filtered)
        if estimated > Self.maxTotalBytes {
            for idx in filtered.indices {
                if estimated <= Self.maxTotalBytes { break }
                let reqLen = filtered[idx].requestBodyData.count
                let respLen = filtered[idx].responseBodyData.count
                if reqLen > 0 || respLen > 0 {
                    filtered[idx].requestBodyData = Data()
                    filtered[idx].responseBodyData = Data()
                    filtered[idx].requestBodyTruncated = filtered[idx].requestBodyTruncated || reqLen > 0
                    filtered[idx].responseBodyTruncated = filtered[idx].responseBodyTruncated || respLen > 0
                    estimated -= (reqLen + respLen)
                    trimmedCount += 1
                }
            }
            estimated = Self.estimateBytes(for: filtered)
        }

        let snap = NetworkSessionSnapshot(
            name: finalName,
            createdAt: createdAt,
            source: allFromHAR ? .importedHAR : .liveMemory,
            estimatedBytes: estimated,
            entries: filtered,
            trimmedBodyCount: trimmedCount
        )
        return insertWithBudget(snap)
    }

    /// 导入脱敏 HAR 作为只读元数据快照（严格清空任意正文，仅参与接口/状态/耗时元数据对比）。
    mutating func importHARSnapshot(
        name: String,
        harData: Data,
        createdAt: Date = Date()
    ) -> (snapshot: NetworkSessionSnapshot, evictedNames: [String])? {
        let parsed = NetworkCaptureStore.decodeHAR(harData)
        guard !parsed.isEmpty else { return nil }
        let metadataOnly: [NetworkCaptureEntry] = parsed.map { item in
            var copy = item
            copy.requestBodyData = Data()
            copy.responseBodyData = Data()
            copy.requestBodyTruncated = true
            copy.responseBodyTruncated = true
            return copy
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmedName.isEmpty ? "HAR 快照 \(snapshots.count + 1)" : trimmedName
        let snap = NetworkSessionSnapshot(
            name: finalName,
            createdAt: createdAt,
            source: .importedHAR,
            estimatedBytes: Self.estimateBytes(for: metadataOnly),
            entries: metadataOnly,
            trimmedBodyCount: 0
        )
        return insertWithBudget(snap)
    }

    mutating func removeSnapshot(id: UUID) {
        snapshots.removeAll { $0.id == id }
    }

    mutating func clearAll() {
        snapshots.removeAll()
    }

    private mutating func insertWithBudget(
        _ snap: NetworkSessionSnapshot
    ) -> (snapshot: NetworkSessionSnapshot, evictedNames: [String]) {
        var evicted: [String] = []
        snapshots.insert(snap, at: 0)
        while snapshots.count > Self.maxSnapshots {
            if let removed = snapshots.popLast() {
                evicted.append(removed.name)
            }
        }
        while snapshots.count > 1 && totalEstimatedBytes > Self.maxTotalBytes {
            if let removed = snapshots.popLast() {
                evicted.append(removed.name)
            }
        }
        return (snap, evicted)
    }

    static func estimateBytes(for entries: [NetworkCaptureEntry]) -> Int {
        entries.reduce(0) { acc, e in
            acc + 512 + e.requestBodyData.count + e.responseBodyData.count + e.host.utf8.count + e.path.utf8.count
        }
    }
}

// MARK: - 批量接口 Diff 模型与算法

nonisolated struct LogicalEndpointKey: Hashable, Sendable {
    var method: String
    var host: String
    var normalizedPath: String

    var displayLabel: String {
        "\(method) \(host)\(normalizedPath)"
    }
}

nonisolated enum EndpointDiffPresence: String, Sendable, Equatable {
    case both
    case onlyInBaseline
    case onlyInComparison

    var badgeText: String {
        switch self {
        case .both: return "共同"
        case .onlyInBaseline: return "已消失"
        case .onlyInComparison: return "新增"
        }
    }
}

nonisolated enum EndpointTimingDiffStatus: Sendable, Equatable {
    case compared(baselineMedianMs: Int, comparisonMedianMs: Int, deltaMs: Int)
    case unknown(reason: String)

    var summaryText: String {
        switch self {
        case .compared(let base, let curr, let delta):
            let sign = delta > 0 ? "+\(delta)" : "\(delta)"
            return "\(base)ms → \(curr)ms (\(sign)ms)"
        case .unknown(let reason):
            return "未知（\(reason)）"
        }
    }
}

nonisolated enum EndpointSchemaDiffStatus: Sendable, Equatable {
    case metadataOnlyHAR
    case unknown(reason: String)
    case identical
    case changed(addedKeys: [String], removedKeys: [String], typeChanges: [String])

    var summaryText: String {
        switch self {
        case .metadataOnlyHAR:
            return "仅元数据（HAR 不含正文）"
        case .unknown(let reason):
            return "未知（\(reason)）"
        case .identical:
            return "一致"
        case .changed(let added, let removed, let types):
            var parts: [String] = []
            if !added.isEmpty { parts.append("+\(added.count) 字段") }
            if !removed.isEmpty { parts.append("-\(removed.count) 字段") }
            if !types.isEmpty { parts.append("~\(types.count) 类型变更") }
            return parts.joined(separator: " · ")
        }
    }
}

nonisolated struct EndpointDiffRow: Identifiable, Sendable, Equatable {
    var id: String { key.displayLabel }
    var key: LogicalEndpointKey
    var presence: EndpointDiffPresence
    var baselineCount: Int
    var comparisonCount: Int
    var baselineStatusSummary: String
    var comparisonStatusSummary: String
    var statusRegressed: Bool
    var timingDiff: EndpointTimingDiffStatus
    var schemaDiff: EndpointSchemaDiffStatus
}

nonisolated struct NetworkSessionDiffReport: Sendable, Equatable {
    var baselineName: String
    var comparisonName: String
    var isMetadataOnly: Bool
    var rows: [EndpointDiffRow]

    var addedCount: Int { rows.filter { $0.presence == .onlyInComparison }.count }
    var removedCount: Int { rows.filter { $0.presence == .onlyInBaseline }.count }
    var statusRegressionCount: Int { rows.filter(\.statusRegressed).count }
    var schemaChangedCount: Int {
        rows.filter {
            if case .changed = $0.schemaDiff { return true }
            return false
        }.count
    }
}

nonisolated enum NetworkSessionDiffEngine {
    /// 路径参数归一化：将纯数字、UUID、长十六进制 ID 折叠为 `:id`，实现按逻辑接口聚合。
    static func normalizePath(_ rawPath: String) -> String {
        let base = rawPath.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawPath
        let segments = base.split(separator: "/", omittingEmptySubsequences: false)
        let normalized = segments.map { seg -> String in
            let s = String(seg)
            guard !s.isEmpty else { return "" }
            if s.allSatisfy(\.isNumber) {
                return ":id"
            }
            if UUID(uuidString: s) != nil {
                return ":uuid"
            }
            if s.count >= 16, s.allSatisfy({ $0.isHexDigit }) {
                return ":hex"
            }
            return s
        }
        let joined = normalized.joined(separator: "/")
        return joined.isEmpty ? "/" : (joined.hasPrefix("/") ? joined : "/\(joined)")
    }

    static func logicalKey(for entry: NetworkCaptureEntry) -> LogicalEndpointKey {
        // 严格使用映射前的原始 (Method, Host, NormalizedPath) 进行聚合
        LogicalEndpointKey(
            method: entry.method.uppercased(),
            host: entry.host.lowercased(),
            normalizedPath: normalizePath(entry.path)
        )
    }

    static func compare(
        baseline: NetworkSessionSnapshot,
        comparison: NetworkSessionSnapshot
    ) -> NetworkSessionDiffReport {
        let metadataOnly = (baseline.source == .importedHAR || comparison.source == .importedHAR)
        let baseGroups = Dictionary(grouping: baseline.entries.filter { !$0.isMarker }, by: logicalKey(for:))
        let compGroups = Dictionary(grouping: comparison.entries.filter { !$0.isMarker }, by: logicalKey(for:))

        let allKeys = Set(baseGroups.keys).union(compGroups.keys)
        var rows: [EndpointDiffRow] = []

        for key in allKeys {
            let baseList = baseGroups[key] ?? []
            let compList = compGroups[key] ?? []

            let presence: EndpointDiffPresence
            if !baseList.isEmpty && !compList.isEmpty {
                presence = .both
            } else if !baseList.isEmpty {
                presence = .onlyInBaseline
            } else {
                presence = .onlyInComparison
            }

            let baseStatusSummary = summarizeStatuses(baseList)
            let compStatusSummary = summarizeStatuses(compList)
            let baseHasError = baseList.contains(where: \.isError)
            let compHasError = compList.contains(where: \.isError)
            let statusRegressed = presence == .both && !baseHasError && compHasError

            let timingDiff: EndpointTimingDiffStatus
            if presence != .both {
                timingDiff = .unknown(reason: "仅单侧存在")
            } else {
                let eligibleBase = baseList.filter { !$0.wasBreakpointIntercepted && !$0.wasThrottled && $0.durationMs >= 0 }
                let eligibleComp = compList.filter { !$0.wasBreakpointIntercepted && !$0.wasThrottled && $0.durationMs >= 0 }
                if eligibleBase.count < 2 || eligibleComp.count < 2 {
                    timingDiff = .unknown(reason: "剔除断点/限速后有效样本不足")
                } else {
                    let bMed = medianMs(eligibleBase.map(\.durationMs))
                    let cMed = medianMs(eligibleComp.map(\.durationMs))
                    timingDiff = .compared(baselineMedianMs: bMed, comparisonMedianMs: cMed, deltaMs: cMed - bMed)
                }
            }

            let schemaDiff: EndpointSchemaDiffStatus
            if metadataOnly {
                schemaDiff = .metadataOnlyHAR
            } else if presence != .both {
                schemaDiff = .unknown(reason: "仅单侧存在")
            } else {
                schemaDiff = compareJSONSchemas(baselineEntries: baseList, comparisonEntries: compList)
            }

            rows.append(EndpointDiffRow(
                key: key,
                presence: presence,
                baselineCount: baseList.count,
                comparisonCount: compList.count,
                baselineStatusSummary: baseStatusSummary,
                comparisonStatusSummary: compStatusSummary,
                statusRegressed: statusRegressed,
                timingDiff: timingDiff,
                schemaDiff: schemaDiff
            ))
        }

        rows.sort { lhs, rhs in
            if lhs.statusRegressed != rhs.statusRegressed { return lhs.statusRegressed }
            if lhs.presence != rhs.presence { return lhs.presence.rawValue < rhs.presence.rawValue }
            return lhs.key.displayLabel < rhs.key.displayLabel
        }

        return NetworkSessionDiffReport(
            baselineName: baseline.name,
            comparisonName: comparison.name,
            isMetadataOnly: metadataOnly,
            rows: rows
        )
    }

    private static func summarizeStatuses(_ entries: [NetworkCaptureEntry]) -> String {
        guard !entries.isEmpty else { return "—" }
        let codes = Set(entries.compactMap(\.statusCode)).sorted()
        if codes.isEmpty {
            return entries.contains(where: \.isError) ? "异常" : "—"
        }
        return codes.map(String.init).joined(separator: "/")
    }

    private static func medianMs(_ values: [Int]) -> Int {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted[sorted.count / 2]
    }

    // MARK: - 内存快照 JSON Schema Diff（空数组/截断/无正文诚实标「未知」）

    private enum SchemaExtraction {
        case schema([String: String])
        case unknown(String)
    }

    private static func compareJSONSchemas(
        baselineEntries: [NetworkCaptureEntry],
        comparisonEntries: [NetworkCaptureEntry]
    ) -> EndpointSchemaDiffStatus {
        let baseSchema = extractSchema(from: baselineEntries)
        let compSchema = extractSchema(from: comparisonEntries)

        switch (baseSchema, compSchema) {
        case (.unknown(let r), _):
            return .unknown(reason: "基线\(r)")
        case (_, .unknown(let r)):
            return .unknown(reason: "对比侧\(r)")
        case (.schema(let lhs), .schema(let rhs)):
            let lhsKeys = Set(lhs.keys)
            let rhsKeys = Set(rhs.keys)
            let added = rhsKeys.subtracting(lhsKeys).sorted()
            let removed = lhsKeys.subtracting(rhsKeys).sorted()
            let common = lhsKeys.intersection(rhsKeys).sorted()
            var typeChanges: [String] = []
            for k in common {
                if let lt = lhs[k], let rt = rhs[k], lt != rt {
                    typeChanges.append("\(k): \(lt) → \(rt)")
                }
            }
            if added.isEmpty && removed.isEmpty && typeChanges.isEmpty {
                return .identical
            }
            return .changed(addedKeys: added, removedKeys: removed, typeChanges: typeChanges)
        }
    }

    private static func extractSchema(from entries: [NetworkCaptureEntry]) -> SchemaExtraction {
        guard let candidate = entries.last(where: { $0.isJSONResponse || !$0.responseBodyData.isEmpty }) else {
            return .unknown("无响应正文")
        }
        if candidate.responseBodyTruncated {
            return .unknown("响应体已截断")
        }
        guard !candidate.responseBodyData.isEmpty else {
            return .unknown("响应正文为空")
        }
        let decoded = NetworkCaptureStore.decodeBodyPayload(
            data: candidate.responseBodyData,
            contentType: candidate.responseContentType
        )
        guard !decoded.rawText.isEmpty, let data = decoded.rawText.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) else {
            return .unknown("非有效 JSON")
        }
        if let arr = json as? [Any], arr.isEmpty {
            return .unknown("顶层为空数组")
        }
        var map: [String: String] = [:]
        var sawEmptyArray = false
        flattenSchema(value: json, prefix: "$", depth: 0, out: &map, sawEmptyArray: &sawEmptyArray)
        if sawEmptyArray {
            return .unknown("包含空数组无法推导完整结构")
        }
        if map.isEmpty {
            return .unknown("无可比字段")
        }
        return .schema(map)
    }

    private static func flattenSchema(
        value: Any,
        prefix: String,
        depth: Int,
        out: inout [String: String],
        sawEmptyArray: inout Bool
    ) {
        guard depth <= 6 else { return }
        if let dict = value as? [String: Any] {
            for (k, v) in dict {
                let path = "\(prefix).\(k)"
                out[path] = jsonTypeName(v)
                flattenSchema(value: v, prefix: path, depth: depth + 1, out: &out, sawEmptyArray: &sawEmptyArray)
            }
        } else if let arr = value as? [Any] {
            if arr.isEmpty {
                sawEmptyArray = true
                out[prefix] = "array<unknown>"
            } else if let first = arr.first {
                out[prefix] = "array<\(jsonTypeName(first))>"
                flattenSchema(value: first, prefix: "\(prefix)[]", depth: depth + 1, out: &out, sawEmptyArray: &sawEmptyArray)
            }
        }
    }

    private static func jsonTypeName(_ value: Any) -> String {
        if value is NSNull { return "null" }
        if let num = value as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() { return "bool" }
            return "number"
        }
        if value is String { return "string" }
        if value is [String: Any] { return "object" }
        if value is [Any] { return "array" }
        return "unknown"
    }
}
