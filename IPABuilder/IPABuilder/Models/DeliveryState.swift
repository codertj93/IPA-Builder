import Foundation
import CryptoKit

/// 模板仅持有稳定引用与配置指纹，运行时从工程展开。
nonisolated struct BuildTemplate: Identifiable, Codable, Sendable, Equatable {
    /// 单行标识允许同一方案在模板内重复出现。
    struct Row: Identifiable, Codable, Sendable, Equatable {
        var id = UUID()
        let projectID: UUID
        let presetID: UUID
        let revision: String
        private var settings: [String: String]?

        private static func settings(_ preset: BuildPreset) throws -> [String: String] {
            [
                "方案": preset.name, "类型": preset.packagingType.title, "Scheme": preset.scheme, "配置": preset.configuration,
                "签名": preset.signingMode.rawValue, "Xcode": preset.customXcodeDeveloperDir, "Build": preset.buildIncrementStrategy.title,
                "清理": preset.cleanBeforeBuild ? "是" : "否", "单测": preset.runUnitTestsBeforeBuild ? "是" : "否",
                "输入与缓存": preset.derivedDataPolicy?.title ?? "沿用工程",
                "编译参数摘要": try DeliveryState.fingerprint(preset.extraXcodebuildArgs),
                "分发与通知偏好摘要": try DeliveryState.fingerprint(([preset.selectedDistributionID].compactMap { $0 })
                    + preset.selectedBotIDs + preset.selectedEmailIDs + preset.selectedDSYMUploadIDs)
            ]
        }

        func changes(_ projects: [IOSProjectRecord]) -> String {
            guard let current = projects.first(where: { $0.id == projectID })?.presets.first(where: { $0.id == presetID }) else {
                return "原工程或方案已移除"
            }
            guard let settings, let updated = try? Self.settings(current) else { return "原配置不可比较，请重新绑定" }
            let changes = updated.keys.sorted().compactMap { key -> String? in
                guard updated[key] != settings[key] else { return nil }
                if key.hasSuffix("摘要") { return key + "已变化" }
                return key + " " + (settings[key] ?? "") + " → " + (updated[key] ?? "")
            }
            return changes.isEmpty ? "其他配置已变化，请重新绑定" : changes.joined(separator: " · ")
        }

        init(projectID: UUID, preset: BuildPreset) throws {
            self.projectID = projectID
            presetID = preset.id
            revision = try DeliveryState.fingerprint(preset)
            settings = try Self.settings(preset)
        }

        func resolve(_ projects: [IOSProjectRecord]) -> BuildPreset? {
            guard let preset = projects.first(where: { $0.id == projectID })?.presets.first(where: { $0.id == presetID }),
                  (try? DeliveryState.fingerprint(preset)) == revision else { return nil }
            return preset
        }
    }
    var id = UUID()
    var name: String
    var revision = 0
    var rows: [Row] = []
}

/// 起止摘要仅用于发现变化，不能证明编译器实际读取的完整输入。
nonisolated struct ArchiveEvidence: Codable, Hashable, Sendable {
    var id = UUID()
    let head: String?
    let branch: String?
    let inputs: String?
    var toolchain: DeliveryToolchain?
    var buildSettingsDigest: String?
    var approvedInputs: String?
    var effectiveInputs: String?
    var sourceStatusDigest: String?
    var repositoryIdentity: String?
    var frozenInputs: String?
    var buildReceipts: [String: String]?
    var hasGenerators: Bool?
    var frozenMonitorComplete: Bool?
    var monitoredPaths: Int?
    var monitorComplete: Bool?
    var drifted = false
    var archiveDigest: String?
    var ipaDigest: String?
    var symbolsDigest: String?
    var parentID: UUID?
    var parentRecordID: UUID?

    /// 子记录只能继承父归档摘要，导出结束时原路径可能已指向别的包。
    /// - Parameters:
    ///   - path: 当前校验的原件或私有副本。
    ///   - recordID: 发起重导的父记录。
    /// - Returns: 清除旧产物绑定后的独立来源记录。
    /// - Throws: 文件已替换或父证据缺失。
    func reexport(path: String, recordID: UUID?) throws -> Self {
        guard let archiveDigest, try RepositorySession.digest(path, excludeGit: false) == archiveDigest else {
            throw RepositoryIssue("缺少原归档证据或摘要已变化")
        }
        var child = self
        child.parentID = id
        child.parentRecordID = recordID
        child.id = UUID()
        child.ipaDigest = nil
        child.symbolsDigest = nil
        return child
    }

    static func capture(_ path: String) async -> Self {
        let session = try? await RepositorySession.open(path)
        let oid = try? await session?.git(["rev-parse", "--verify", "HEAD"])
        let branch = try? await session?.git(["symbolic-ref", "--short", "HEAD"])
        var evidence = Self(head: oid, branch: branch, inputs: try? RepositorySession.digest(session?.root ?? path))
        if let session {
            evidence.repositoryIdentity = try? DeliveryState.fingerprint(session.identities)
            if let status = try? await session.git(["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all"]) {
                evidence.sourceStatusDigest = try? DeliveryState.fingerprint(status)
            }
        }
        return evidence
    }

    /// 结束时只核对最初生成的产物，不允许脚本或用户同路径替换后重新登记。
    mutating func checkProducts(ipa: String?, symbols: String?, archive: String?) {
        for (file, expected) in [(ipa, ipaDigest), (symbols, symbolsDigest), (archive, archiveDigest)] {
            guard let file else { continue }
            guard let expected, (try? RepositorySession.digest(file, excludeGit: false)) == expected else {
                drifted = true
                continue
            }
        }
    }

    var details: String {
        var rows = ["来源 " + id.uuidString]
        if let parentRecordID { rows.append("原始记录 " + parentRecordID.uuidString) }
        if let toolchain { rows.append(toolchain.version + "\n" + toolchain.sdk) }
        if let frozenInputs {
            rows.append("本轮独立生成目录与全新 DerivedData · 只读文件副本 " + frozenInputs)
            rows.append(frozenMonitorComplete == true ? "已注册副本监测，不能证明实际读取范围" : "副本监测不完整，请检查文件数量与访问权限")
            rows.append(hasGenerators == true ? "检测到脚本或包依赖，请核对未声明输入及插件生成物" : "未取得脚本和插件实际读取清单")
            for key in ["编译依赖", "链接清单", "生成资源"] {
                rows.append(key + " · " + (buildReceipts?[key] ?? "缺少证据"))
            }
            rows.append("以上仅代表采集到的文件，需逐项核对工具链、实际输入及归档资源后再交付。")
        } else {
            rows.append("未使用冻结副本。增量缓存可能复用过期生成物，请在构建治理中选择交付核验并重新构建。")
        }
        if let inputs { rows.append("源码 " + inputs) }
        if let approvedInputs { rows.append("批准输入 " + approvedInputs) }
        if let effectiveInputs { rows.append("实际输入 " + effectiveInputs) }
        if let buildSettingsDigest { rows.append("配置与脚本 " + buildSettingsDigest) }
        if let archiveDigest { rows.append("归档 " + archiveDigest) }
        if let ipaDigest { rows.append("IPA " + ipaDigest) }
        if let symbolsDigest { rows.append("符号 " + symbolsDigest) }
        rows.append("监测 \(monitoredPaths ?? 0) 项，" + (monitorComplete == true ? "已注册目录内监测" : "范围不完整"))
        return rows.joined(separator: "\n")
    }

    var summary: String {
        let reason = drifted ? "输入、工具链或产物变化，请复核后重新构建" : (frozenInputs == nil ? "未核验隔离输入，请使用交付核验" : "缺少全程读取证明，请核对下方证据")
        return "\(branch ?? "无分支") · \(head ?? "无提交证据")\n\(reason)，仅本地保留，暂停交付"
    }
}

/// 写入前先保存待核对状态，进程中断不会使请求再次可执行。
nonisolated struct DeliveryState: Codable, Sendable {
    /// 尝试只记录目标与载荷摘要，不持久化认证信息。
    struct Attempt: Identifiable, Codable, Sendable, Equatable {
        var id = UUID()
        let recordID: UUID?
        let key: String
        let action: String
        let payload: String
        let sequence: Int
        var consumedAt: Date?
        var expiresAt: Date?
        var deliveryID: UUID?
        var resultRecordID: UUID?
        var rejected: Bool?
        var confirmed = false
    }
    var groupQueries: [String: UUID]?
    var groupRelations: [String: GroupObservation]?

    /// 只记录平台事实，不能将现状归因到此前断线的请求。
    struct GroupObservation: Codable, Sendable {
        let checkedAt: Date
        let member: Bool?
        let available: Bool
        let detail: String
    }

    var groupObservations: [String: [String]]?
    var baselines: [String: DeliveryBaseline]?
    var schema = 1
    var queue: [BuildQueueItem]? = nil
    var templates: [BuildTemplate] = []
    var attempts: [Attempt] = []
    var drafts: [String: String] = [:]
    var rangeDrafts: [String: DraftRevision]?

    mutating func saveTemplate(_ template: BuildTemplate) throws -> BuildTemplate {
        let normalized = template.name.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !normalized.isEmpty else { throw RepositoryIssue("模板名称不能为空") }
        guard !template.rows.isEmpty else { throw RepositoryIssue("模板至少需要包含一个工程方案步骤") }
        guard !templates.contains(where: {
            let existing = $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return $0.id != template.id && existing.caseInsensitiveCompare(normalized) == .orderedSame
        }) else {
            throw RepositoryIssue("已存在同名模板「\(normalized)」，请修改名称（同名不替换）")
        }
        var updated = template
        updated.name = normalized
        updated.revision += 1
        if let index = templates.firstIndex(where: { $0.id == updated.id }) {
            templates[index] = updated
        } else {
            templates.append(updated)
        }
        return updated
    }

    /// 清理已删除历史记录关联的孤立草稿与手选范围修订（未确认尝试记录继续受原有门禁保护不删除）。
    mutating func pruneOrphanedRecords(removedRecordIDs: Set<UUID>) {
        guard !removedRecordIDs.isEmpty else { return }
        let prefixes = removedRecordIDs.map(\.uuidString)
        drafts = drafts.filter { key, _ in
            !prefixes.contains(where: { key.hasPrefix($0) })
        }
        if var ranges = rangeDrafts {
            ranges = ranges.filter { key, _ in
                !prefixes.contains(where: { key.hasPrefix($0) })
            }
            rangeDrafts = ranges.isEmpty ? nil : ranges
        }
        capGroupObservations()
    }

    /// 限制 TestFlight 观测字典容量，避免长期运行导致 state.json 无界增长。
    mutating func capGroupObservations(maxCount: Int = 100) {
        let limit = max(1, maxCount)
        if var relations = groupRelations, relations.count > limit {
            let keepKeys = Set(
                relations.sorted { $0.value.checkedAt > $1.value.checkedAt }
                    .prefix(limit)
                    .map(\.key)
            )
            relations = relations.filter { keepKeys.contains($0.key) }
            groupRelations = relations
        }
        if var observations = groupObservations, observations.count > limit {
            let activePrefixes: Set<String> = Set(
                (groupRelations ?? [:]).keys.compactMap { fullKey in
                    guard let slash = fullKey.lastIndex(of: "/") else { return nil }
                    return String(fullKey[..<slash])
                }
            )
            let sortedKeys = observations.keys.sorted { a, b in
                let aActive = activePrefixes.contains(a)
                let bActive = activePrefixes.contains(b)
                if aActive != bActive { return aActive }
                return a > b
            }
            let keep = Set(sortedKeys.prefix(limit))
            observations = observations.filter { keep.contains($0.key) }
            groupObservations = observations
        }
        if var queries = groupQueries, queries.count > limit {
            let obsKeys = Set(groupObservations?.keys.map { $0 } ?? [])
            let sortedKeys = queries.keys.sorted { a, b in
                let aObs = obsKeys.contains(a)
                let bObs = obsKeys.contains(b)
                if aObs != bObs { return aObs }
                return a > b
            }
            let keep = Set(sortedKeys.prefix(limit))
            queries = queries.filter { keep.contains($0.key) }
            groupQueries = queries
        }
    }

    /// 本地生成依据与人工正文分开，不能靠修改文案解除渠道来源锁。
    struct DraftRevision: Codable, Sendable, Equatable {
        let start: String
        let end: String
        let rule: Int
        let revision: Int
        let generated: String
        let previous: String
    }

    /// - Parameters:
    ///   - key: 产物和渠道身份。
    ///   - expected: 比较前的生成记录。
    ///   - original: 用户查看的旧稿。
    ///   - result: 确认后的手选范围内容。
    /// - Throws: 比较期间同目标正文或范围变化。
    mutating func saveRange(key: String, expected: DraftRevision?, original: String, result: ReviewedRange) throws {
        guard rangeDrafts?[key] == expected, (drafts[key] ?? original) == original,
              !result.notes.isEmpty else { throw RepositoryIssue("草稿或依据已变化，请重新比较") }
        let next = DraftRevision(start: result.start, end: result.end, rule: ReviewedRange.rule,
                                 revision: (expected?.revision ?? 0) + 1, generated: result.notes, previous: original)
        if rangeDrafts == nil { rangeDrafts = [:] }
        rangeDrafts?[key] = next
        drafts[key] = result.notes
    }

    static func destination(_ record: BuildRecord, _ profile: DistributionProfile) throws -> String {
        let scope = [record.projectID.uuidString, record.bundleIdentifier, record.packagingType.rawValue, profile.id.uuidString]
        return try fingerprint(scope + profile.destinationIdentity)
    }

    static func fingerprint<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return Data(SHA256.hash(data: try encoder.encode(value))).base64EncodedString()
    }

    /// 只有请求本身收到明确拒绝才允许重新审批。断线、限流和服务器错误均需核对。
    mutating func recordGroupResponse(id: UUID, code: Int?, membership: Bool) {
        guard let index = attempts.firstIndex(where: { $0.id == id && !$0.confirmed && $0.rejected != true }) else { return }
        if let code, [400, 401, 403, 422].contains(code) {
            attempts[index].rejected = true
        } else if let code, (200...299).contains(code), membership {
            attempts[index].confirmed = true
        }
    }

    mutating func reserve(recordID: UUID?, target: String, action: String, deliveryID: UUID? = nil, body: String) throws -> UUID {
        let key = try Self.fingerprint([action, target])
        let payload = try Self.fingerprint(body)
        // 老记录缺少交付编号，不能因升级绕过其待核对状态。
        let related = attempts.filter {
            $0.key == key && $0.rejected != true && ($0.deliveryID == nil || deliveryID == nil || $0.deliveryID == deliveryID)
        }
        let duplicate = action == "同步测试说明"
            ? related.last?.payload == payload
            : related.contains { $0.recordID == recordID }
        guard !duplicate, !related.contains(where: { !$0.confirmed }) else {
            throw RepositoryIssue("目标已成功或结果待核对，禁止重复发送")
        }
        let attempt = Attempt(recordID: recordID, key: key, action: action, payload: payload, sequence: attempts.count + 1, deliveryID: deliveryID)
        attempts.append(attempt)
        return attempt.id
    }
}

extension AppStore {
    func authorize(
        _ action: String,
        recordID: UUID?,
        target: String,
        deliveryID: UUID? = nil,
        body: String,
        confirm: ((String, String) -> Bool)? = nil
    ) -> UUID? {
        do {
            var next = deliveryState
            let id = try next.reserve(recordID: recordID, target: target, action: action, deliveryID: deliveryID, body: body)
            let expires = Date().addingTimeInterval(300)
            let expected = deliveryState.attempts
            let reviewer = confirm ?? { Self.review($0, $1) }
            guard !inMemoryOnly, !storageReadFailed, reviewer(action, body), expires > Date(),
                  !storageReadFailed, expected == deliveryState.attempts, !Task.isCancelled else { return nil }
            next.attempts[expected.count].consumedAt = Date()
            next.attempts[expected.count].expiresAt = expires
            deliveryState.attempts = next.attempts
            persist(immediately: true)
            let tracker = persistCommitTracker
            guard Self.persistQueue.sync(execute: { tracker.committedGeneration }) == persistGeneration else {
                // 落盘失败时必须回滚内存中的待核对记录，避免该目标在当前会话内永久锁死。
                deliveryState.attempts = expected
                throw RepositoryIssue("审批无法落盘，已阻止发送")
            }
            return id
        } catch { showToast(error.localizedDescription, isError: true); return nil }
    }

    func completeAttempt(_ id: UUID, success: Bool) {
        guard let index = deliveryState.attempts.firstIndex(where: { $0.id == id }) else { return }
        if success {
            deliveryState.attempts[index].confirmed = true
            persist(immediately: true)
        } else { showToast("缺少成功回执，请到目标平台核对，禁止重发", isError: true) }
    }

    /// 以工程副本预检，避免预览改写工作台当前方案或污染共享 readinessCache。
    func templatePreview(_ row: BuildTemplate.Row) -> (summary: String, ready: Bool) {
        guard var project = projects.first(where: { $0.id == row.projectID }),
              let preset = row.resolve(projects) else { return (row.changes(projects), false) }
        guard let scan = project.lastScan else { return ("请先扫描工程", false) }
        project.restoreBuildOptions(preset)
        project.selectedPackagingType = preset.packagingType
        project.selectedScheme = preset.scheme
        project.selectedConfiguration = preset.configuration
        let report = evaluateReadinessUncached(for: project)
        let issues = report.blockers.map(\.title)
        let crossContext = (preset.scheme != scan.activeScheme || preset.configuration != scan.activeConfiguration) ? ["跨 Scheme/Configuration 需启动前复验"] : []
        let details = [project.displayTitle, preset.name, preset.scheme, preset.configuration, preset.packagingType.title,
                       project.preferredXcodeDeveloperDir, project.signingMode.rawValue, project.derivedDataPolicy.title, project.extraXcodebuildArgs]
        return ((details + crossContext + (issues.isEmpty ? ["启动前复验"] : issues)).filter { !$0.isEmpty }.joined(separator: " · "), issues.isEmpty)
    }

    func deliverySummary(_ record: BuildRecord, profile: DistributionProfile) -> String {
        guard let target = try? DeliveryState.destination(record, profile),
              let key = try? DeliveryState.fingerprint(["分发旧产物", target]) else { return "无法核对目标" }
        let status = deliveryState.attempts.last(where: { $0.key == key })
        let previous = deliveryState.baselines?[key]
        let item = buildHistory.first { $0.id == previous?.latestRecord }
        var lines = [profile.deliveryDestinationLabel, "账号与应用 " + profile.destinationIdentity.dropFirst().prefix(2).joined(separator: " / ")]
        if let item { lines.append("上次成功 \(item.version) (\(item.buildNumber)) · \(item.id)") }
        else { lines.append(previous == nil ? "暂无成功回执" : "成功回执对应的历史记录已移除") }
        if previous?.requiresReview == true { lines.append("比较起点待核对，请手写或手选区间") }
        if let status {
            let message = status.confirmed ? "已确认" : (status.rejected == true ? "已拒绝" : "结果未知，请查平台回执，禁止重放")
            lines.append("请求 \(status.id) · \(message)")
        }
        if !profile.identifiedDestination { lines.append("请先在分发设置补全平台账号与目标应用标识") }
        if let source = record.evidence { lines.append(source.summary) }
        return lines.joined(separator: "\n")
    }

    func enqueueTemplate(_ template: BuildTemplate) {
        let rows = template.rows.map(templatePreview)
        guard !rows.isEmpty, rows.allSatisfy(\.ready) else { showToast("模板含阻断项，请逐行处理", isError: true); return }
        guard Self.review("按序入队，不自动启动", rows.map(\.summary).joined(separator: "\n")),
              template.rows.map(templatePreview).map(\.summary) == rows.map(\.summary) else { return }
        for row in template.rows { enqueueTemplateRow(row) }
    }

    func enqueueTemplateRow(_ row: BuildTemplate.Row) {
        guard let preset = row.resolve(projects) else { showToast("方案已变化，请重新绑定", isError: true); return }
        _ = enqueuePreset(preset, for: row.projectID, autoStart: false)
    }
}


extension DistributionProfile {
    nonisolated var destinationIdentity: [String] {
        let account = platform == .testFlight ? ascIssuerID : deliveryAccount
        let target = [platform.rawValue, account.trimmingCharacters(in: .whitespacesAndNewlines),
                      deliveryApplication.trimmingCharacters(in: .whitespacesAndNewlines)]
        switch platform {
        case .s3OTA: return target + [s3Endpoint, s3Region, s3Bucket, s3PathPrefix]
        case .customHTTP: return target + [customUploadURL]
        default: return target
        }
    }

    nonisolated var identifiedDestination: Bool {
        destinationIdentity.prefix(3).allSatisfy {
            $0.range(of: #"^[A-Za-z0-9][A-Za-z0-9._@-]{0,127}$"#, options: .regularExpression) != nil
        }
    }

    /// 目标摘要只展示非机密身份，避免泄露带查询凭据的完整地址。
    nonisolated var deliveryDestinationLabel: String {
        switch platform {
        case .pgyer: return "蒲公英 · www.pgyer.com · " + name
        case .firIm: return "fir.im · api.fir.im · " + name
        case .testFlight: return "App Store Connect · " + ascIssuerID
        case .s3OTA: return [URLComponents(string: s3Endpoint)?.host ?? "未识别主机", s3Bucket, s3PathPrefix].joined(separator: " / ")
        case .customHTTP: return URLComponents(string: customUploadURL)?.host ?? "未识别主机"
        }
    }
}
