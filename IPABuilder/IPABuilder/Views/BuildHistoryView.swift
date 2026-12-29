import SwiftUI
import AppKit

/// 产物与历史列表分组模式（默认按日期分组，支持一键切换按版本号分组）
enum BuildHistoryGroupingMode: String, CaseIterable, Identifiable, Sendable {
    case byDate
    case byVersion

    var id: String { rawValue }

    var title: String {
        switch self {
        case .byDate: return "按日期"
        case .byVersion: return "按版本"
        }
    }

    var iconName: String {
        switch self {
        case .byDate: return "calendar"
        case .byVersion: return "tag"
        }
    }
}

struct BuildHistorySection: Identifiable, Sendable {
    let id: String
    let title: String
    let subtitle: String?
    let iconName: String
    let records: [BuildRecord]
    let succeededCount: Int
    let totalIPABytes: Int64
}

/// 纯函数构建历史分组与排序引擎（便于单元测试验证今天/昨天/历史日期、语义化版本号降序与多工程隔离）
enum BuildHistoryGrouper {
    private static let zhLocale = Locale(identifier: "zh_CN")
    private static let formatterLock = NSLock()
    private static var cachedFormatters: [String: DateFormatter] = [:]

    private static func format(_ date: Date, format: String, calendar: Calendar) -> String {
        let key = "\(format)|\(calendar.identifier)|\(calendar.timeZone.identifier)"
        formatterLock.lock()
        defer { formatterLock.unlock() }
        if let existing = cachedFormatters[key] {
            return existing.string(from: date)
        }
        let df = DateFormatter()
        df.locale = zhLocale
        df.calendar = calendar
        df.timeZone = calendar.timeZone
        df.dateFormat = format
        cachedFormatters[key] = df
        return df.string(from: date)
    }

    /// 归一化版本号文本（去除前导 v/V 与首尾空白；空值返回空串）
    static func normalizedVersionKey(_ rawVersion: String) -> String {
        var trimmed = rawVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        return trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 语义化版本号降序比较（保证 2.10.0 > 2.4.0 > 1.9.1，而非字典序误排）
    static func isHigherSemanticVersion(_ lhs: String, than rhs: String) -> Bool {
        if lhs == rhs { return false }
        if lhs.isEmpty { return false }
        if rhs.isEmpty { return true }

        let lhsParts = numericSegments(lhs)
        let rhsParts = numericSegments(rhs)
        let maxCount = max(lhsParts.count, rhsParts.count)
        for idx in 0..<maxCount {
            let l = idx < lhsParts.count ? lhsParts[idx] : 0
            let r = idx < rhsParts.count ? rhsParts[idx] : 0
            if l != r {
                return l > r
            }
        }
        return lhs.localizedStandardCompare(rhs) == .orderedDescending
    }

    private static func numericSegments(_ version: String) -> [Int] {
        let core = version.split(whereSeparator: { $0 == "-" || $0 == "+" || $0 == " " }).first.map(String.init) ?? version
        return core.split(separator: ".").map { segment in
            let digits = segment.prefix(while: { $0.isNumber })
            return Int(digits) ?? 0
        }
    }

    static func group(
        records: [BuildRecord],
        mode: BuildHistoryGroupingMode,
        isMultiProjectScope: Bool = false,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> [BuildHistorySection] {
        guard !records.isEmpty else { return [] }
        // 所有分组内均严格按开始时间倒序（最新构建排在最前）
        let sorted = records.sorted { lhs, rhs in
            if lhs.startedAt != rhs.startedAt {
                return lhs.startedAt > rhs.startedAt
            }
            return lhs.id.uuidString > rhs.id.uuidString
        }

        switch mode {
        case .byDate:
            let refDay = calendar.startOfDay(for: referenceDate)
            let refYear = calendar.component(.year, from: refDay)
            let yesterday = calendar.date(byAdding: .day, value: -1, to: refDay)

            var buckets: [Date: [BuildRecord]] = [:]
            for rec in sorted {
                let day = calendar.startOfDay(for: rec.startedAt)
                buckets[day, default: []].append(rec)
            }

            return buckets.keys.sorted(by: >).map { day in
                let items = buckets[day] ?? []
                let title: String
                let subtitle: String
                if day == refDay {
                    title = "今天"
                    subtitle = format(day, format: "yyyy年M月d日 · EEEE", calendar: calendar)
                } else if let yesterday, day == yesterday {
                    title = "昨天"
                    subtitle = format(day, format: "yyyy年M月d日 · EEEE", calendar: calendar)
                } else if calendar.component(.year, from: day) == refYear {
                    title = format(day, format: "M月d日 · EEEE", calendar: calendar)
                    subtitle = format(day, format: "yyyy-MM-dd", calendar: calendar)
                } else {
                    title = format(day, format: "yyyy年M月d日", calendar: calendar)
                    subtitle = format(day, format: "EEEE", calendar: calendar)
                }

                let succeeded = items.filter { $0.status == .succeeded }.count
                let totalBytes = items.reduce(Int64(0)) { $0 + ($1.ipaSizeBytes ?? 0) }
                return BuildHistorySection(
                    id: "date:\(format(day, format: "yyyy-MM-dd", calendar: calendar))",
                    title: title,
                    subtitle: subtitle,
                    iconName: "calendar",
                    records: items,
                    succeededCount: succeeded,
                    totalIPABytes: totalBytes
                )
            }

        case .byVersion:
            let firstProject = sorted.first?.projectID
            let separateByProject = isMultiProjectScope && sorted.contains { $0.projectID != firstProject }

            struct VersionBucket {
                let id: String
                let projectName: String
                let normalizedVersion: String
                var records: [BuildRecord]
            }

            var bucketsByKey: [String: VersionBucket] = [:]
            for rec in sorted {
                let normVer = normalizedVersionKey(rec.version)
                let key = separateByProject
                    ? "ver:\(rec.projectID.uuidString)::\(normVer)"
                    : "ver:\(normVer)"
                // 下标原地修改，避免同一版本反复构建时逐条复制整个历史数组。
                bucketsByKey[key, default: VersionBucket(
                    id: key, projectName: rec.projectName, normalizedVersion: normVer, records: []
                )].records.append(rec)
            }

            let orderedBuckets = bucketsByKey.values.sorted { lhs, rhs in
                let lhsLatest = lhs.records.first?.startedAt ?? .distantPast
                let rhsLatest = rhs.records.first?.startedAt ?? .distantPast
                if separateByProject {
                    // 多工程混合视图：按各工程版本组最新构建时间降序，避免不同 App 的版本号跨项目错排
                    if lhsLatest != rhsLatest { return lhsLatest > rhsLatest }
                    if lhs.normalizedVersion != rhs.normalizedVersion {
                        return isHigherSemanticVersion(lhs.normalizedVersion, than: rhs.normalizedVersion)
                    }
                    return lhs.projectName < rhs.projectName
                } else {
                    // 单工程视图：严格按语义化版本号降序（2.10.0 > 2.4.0 > 1.9.0），未标注版本排在末尾
                    if lhs.normalizedVersion != rhs.normalizedVersion {
                        return isHigherSemanticVersion(lhs.normalizedVersion, than: rhs.normalizedVersion)
                    }
                    return lhsLatest > rhsLatest
                }
            }

            return orderedBuckets.map { bucket in
                let displayVer = bucket.normalizedVersion.isEmpty ? "未标注版本" : "v\(bucket.normalizedVersion)"
                let latestTime = bucket.records.first.map { format($0.startedAt, format: "MM-dd HH:mm", calendar: calendar) }
                let subtitle: String?
                if separateByProject {
                    subtitle = latestTime.map { "\(bucket.projectName) · 最新 \($0)" } ?? bucket.projectName
                } else {
                    subtitle = latestTime.map { "最新构建于 \($0)" }
                }
                let succeeded = bucket.records.filter { $0.status == .succeeded }.count
                let totalBytes = bucket.records.reduce(Int64(0)) { $0 + ($1.ipaSizeBytes ?? 0) }
                return BuildHistorySection(
                    id: bucket.id,
                    title: displayVer,
                    subtitle: subtitle,
                    iconName: "tag.fill",
                    records: bucket.records,
                    succeededCount: succeeded,
                    totalIPABytes: totalBytes
                )
            }
        }
    }
}

struct BuildHistoryView: View {
    @Bindable var store: AppStore
    let project: IOSProjectRecord?
    @Environment(\.colorScheme) private var colorScheme

    @State private var searchText = ""
    @State private var debouncedSearchText = ""
    @State private var scopeAllProjects = false
    @State private var statusFilter: String = "all" // all / succeeded / failed
    @State private var packTypeFilter: PackagingType? = nil
    @State private var showTrends = false
    @State private var groupingMode: BuildHistoryGroupingMode = .byDate
    @State private var collapsedSectionIDs: Set<String> = []
    @State private var showPruneSheet = false
    @State private var showClearConfirm = false
    @State private var pendingClearCount = 0
    @State private var pendingClearReclaimBytes: Int64 = 0
    @State private var inspectingLogRecord: BuildRecord?
    @State private var qrPreviewURL: SheetDraft<String>?
    @State private var installTarget: DeviceInstallTarget?
    @State private var resendPlan: NotificationResendPlan?
    @State private var redistributingRecord: BuildRecord?
    @State private var selectedRedistID: UUID?
    @State private var selectedRedistBotIDs: Set<UUID> = []
    @State private var selectedRedistEmailIDs: Set<UUID> = []
    @State private var redistChangelog: String = ""
    @State private var reuploadingDSYMRecord: BuildRecord?
    @State private var selectedReuploadDSYMIDs: Set<UUID> = []

    private var records: [BuildRecord] {
        let base = (project != nil && !scopeAllProjects) ? store.historyForSelectedProject() : store.buildHistory
        let query = debouncedSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if statusFilter == "all", packTypeFilter == nil, query.isEmpty { return base }
        return base.filter { rec in
            if statusFilter == "succeeded" && rec.status != .succeeded { return false }
            if statusFilter == "failed" && rec.status != .failed && rec.status != .cancelled { return false }
            if let packTypeFilter, rec.packagingType != packTypeFilter { return false }
            if query.isEmpty { return true }
            return rec.projectName.localizedCaseInsensitiveContains(query) ||
                rec.ipaFileName.localizedCaseInsensitiveContains(query) ||
                rec.version.localizedCaseInsensitiveContains(query) ||
                rec.gitBranch.localizedCaseInsensitiveContains(query) ||
                rec.changelog.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        let records = self.records
        VStack(spacing: 0) {
            // 软件沙盒 IPA 产物库顶部概览条（第一行：标题与产物库操作）
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("IPA 产物库与构建历史 (\(records.count))")
                        .font(AppFont.pageTitle)
                    let vaultSize = FormatHelper.bytes(store.toolchainInfo.managedVaultSizeBytes)
                    Text("统一归档于沙盒目录 · 当前占用 \(vaultSize)")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 10)

                HStack(spacing: 8) {
                    Button {
                        store.openCrashSymbolicator()
                    } label: {
                        Label("崩溃符号化", systemImage: "ladybug")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("拖入 .ips / .crash 日志自动匹配沙盒 .dSYM.zip 并还原源码行号")

                    Button {
                        showPruneSheet = true
                    } label: {
                        Label("智能清理", systemImage: "sparkles.rectangle.stack")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.buildHistory.isEmpty && store.toolchainInfo.managedVaultSizeBytes == 0)

                    Button {
                        store.openManagedVaultFolder()
                    } label: {
                        Label("产物目录", systemImage: "folder")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if !records.isEmpty {
                        Button("清空记录", role: .destructive) {
                            let scopeTargets = (scopeAllProjects || project == nil) ? store.buildHistory : store.historyForSelectedProject()
                            pendingClearCount = scopeTargets.count
                            pendingClearReclaimBytes = store.computeReclaimableBytes(for: scopeTargets)
                            showClearConfirm = true
                        }
                        .controlSize(.small)
                    }
                }
                .fixedSize()
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 10)

            HStack(alignment: .top, spacing: 10) {
                AppFlowLayout(spacing: 8) {
                    if project != nil && store.projects.count > 1 {
                        Picker("", selection: $scopeAllProjects) {
                            Text("当前工程").tag(false)
                            Text("全部工程").tag(true)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }

                    Picker("", selection: $groupingMode) {
                        ForEach(BuildHistoryGroupingMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .help("切换构建历史分组方式：按日期（默认）或按版本号分组")

                    Picker("", selection: $statusFilter) {
                        Text("全部").tag("all")
                        Text("成功").tag("succeeded")
                        Text("异常").tag("failed")
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()

                    Menu {
                        Button("全部打包类型") { packTypeFilter = nil }
                        Divider()
                        ForEach(PackagingType.allCases) { t in
                            Button(t.title) { packTypeFilter = t }
                        }
                    } label: {
                        Label(packTypeFilter?.title ?? "全部类型", systemImage: "line.3.horizontal.decrease.circle")
                            .font(AppFont.caption)
                    }
                    .menuStyle(.borderedButton)
                    .controlSize(.small)
                    .fixedSize()
                }
                HStack(spacing: 8) {
                    if statusFilter != "all" || packTypeFilter != nil || !searchText.isEmpty {
                        Button("重置") {
                            statusFilter = "all"
                            packTypeFilter = nil
                            searchText = ""
                        }
                        .buttonStyle(.link)
                        .font(AppFont.caption)
                        .fixedSize()
                    }
                    AppGlassSearchField(placeholder: "文件名、版本或分支", text: $searchText)
                        .frame(width: 188)
                }
                .fixedSize()
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)

            Divider()

            if records.isEmpty {
                VStack(spacing: 14) {
                    Spacer()
                    ArchiveVaultHeroArtwork()
                    Text("暂无归档的 IPA 产物")
                        .font(AppFont.sectionTitle)
                    Text("打包完成的 IPA 与 dSYM 将自动归档于此，支持导出、真机安装与补传分发。")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if records.lazy.filter({ $0.status == .succeeded }).prefix(2).count == 2,
                           Set(records.lazy.filter { $0.status == .succeeded }.map(\.projectID)).count == 1 {
                            DisclosureGroup("构建耗时与包体趋势", isExpanded: $showTrends) {
                                BuildTrendChartsCard(
                                    records: records,
                                    accent: store.accentPalette.color,
                                    secondaryAccent: store.accentPalette.secondaryGradientColor
                                )
                            }
                        }

                        ForEach(BuildHistoryGrouper.group(
                            records: records, mode: groupingMode,
                            isMultiProjectScope: scopeAllProjects || project == nil
                        )) { section in
                            let isCollapsed = collapsedSectionIDs.contains(section.id)
                            Section {
                                if !isCollapsed {
                                    ForEach(section.records) { record in
                                        historyRowCard(record: record)
                                    }
                                }
                            } header: {
                                historySectionHeader(section: section, isCollapsed: isCollapsed)
                                    .padding(.top, 4)
                            }
                        }
                    }
                    .padding(18)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            store.refreshHistoryFileAvailability()
            store.refreshManagedVaultSize()
        }
        .task(id: searchText) {
            if searchText.isEmpty {
                debouncedSearchText = ""
                return
            }
            try? await Task.sleep(for: .milliseconds(60))
            if !Task.isCancelled {
                debouncedSearchText = searchText
            }
        }
        .sheet(item: $inspectingLogRecord) { rec in
            BuildLogInspectionSheet(store: store, record: rec) {
                inspectingLogRecord = nil
            }
        }
        .sheet(item: $qrPreviewURL) { draft in
            let link = draft.value
            VStack(spacing: 14) {
                Text("扫码安装测试包")
                    .font(AppFont.display(16, weight: .bold))
                QRCodeImageView(content: link, size: 190)
                Text(link)
                    .font(AppFont.code(11.5))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                HStack {
                    Button("复制链接") {
                        ClipboardHelper.copy(link)
                        store.showToast("已复制下载链接")
                    }
                    Button("浏览器打开") {
                        if let u = URL(string: link) { NSWorkspace.shared.open(u) }
                    }
                    Button("关闭") { qrPreviewURL = nil }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.cancelAction)
                }
            }
            .padding(24)
            .frame(width: 340)
            .environment(\.colorScheme, store.resolvedColorScheme)
            .preferredColorScheme(store.resolvedColorScheme)
        }
        .sheet(item: $installTarget) { target in
            DeviceInstallSheet(store: store, target: target)
        }
        .onChange(of: resendPlan) { _, plan in
            guard let plan else { return }
            resendPlan = nil
            let detail = "将发送给该工程当前勾选的对象，可能与上次不同（随后逐目标审批）。\n\n" + plan.summary
            guard AppStore.review("重发 \(plan.record.projectName) \(plan.record.version) (\(plan.record.buildNumber)) 的通知", detail) else { return }
            Task { await store.resendBotNotifications(confirmed: plan) }
        }
        .sheet(item: $redistributingRecord) { rec in
            redistributeSheet(record: rec)
                .environment(\.colorScheme, store.resolvedColorScheme)
                .preferredColorScheme(store.resolvedColorScheme)
        }
        .sheet(item: $reuploadingDSYMRecord) { rec in
            reuploadDSYMSheet(record: rec)
                .environment(\.colorScheme, store.resolvedColorScheme)
                .preferredColorScheme(store.resolvedColorScheme)
        }
        .sheet(isPresented: $showPruneSheet) {
            VaultPruneSheet(store: store)
        }
        .confirmationDialog(
            scopeAllProjects || project == nil ? "选择清空全部工程构建历史的方式" : "选择清空当前工程构建历史的方式",
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            if pendingClearReclaimBytes > 0 {
                Button("清空记录并彻底删除 IPA / dSYM（释放 \(FormatHelper.bytes(pendingClearReclaimBytes))）", role: .destructive) {
                    if scopeAllProjects || project == nil {
                        store.clearAllHistory(deleteFiles: true)
                    } else {
                        store.clearHistoryForSelectedProject(deleteFiles: true)
                    }
                }
            }

            Button("仅清空历史记录（保留沙盒 IPA 文件）", role: pendingClearReclaimBytes > 0 ? nil : .destructive) {
                if scopeAllProjects || project == nil {
                    store.clearAllHistory(deleteFiles: false)
                } else {
                    store.clearHistoryForSelectedProject(deleteFiles: false)
                }
            }

            Button("取消", role: .cancel) {}
        } message: {
            if pendingClearReclaimBytes > 0 {
                Text("当前范围内共有 \(pendingClearCount) 条记录，对应沙盒 IPA / dSYM 共占用 \(FormatHelper.bytes(pendingClearReclaimBytes))。可选择彻底删除文件释放磁盘空间，或仅清除列表并保留沙盒产物。")
            } else {
                Text("当前范围内共有 \(pendingClearCount) 条历史记录（无残留本地 IPA 文件），确认后将立即清空列表。")
            }
        }
    }

    private func historySectionHeader(section: BuildHistorySection, isCollapsed: Bool) -> some View {
        let accentFg = store.accentPalette.readableForeground(for: colorScheme)
        return Button {
            withAnimation(.snappy(duration: 0.18, extraBounce: 0)) {
                if collapsedSectionIDs.contains(section.id) {
                    collapsedSectionIDs.remove(section.id)
                } else {
                    collapsedSectionIDs.insert(section.id)
                }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 12)

                Image(systemName: section.iconName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accentFg)

                Text(section.title)
                    .font(AppFont.sectionTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if let subtitle = section.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Rectangle()
                    .fill(colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.08))
                    .frame(height: 0.75)
                    .padding(.horizontal, 4)

                HStack(spacing: 6) {
                    Text("\(section.records.count) 次构建")
                        .font(AppFont.code(11, weight: .semibold))
                        .foregroundStyle(accentFg)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(accentFg.opacity(colorScheme == .dark ? 0.14 : 0.10), in: Capsule())

                    if section.totalIPABytes > 0 {
                        Text(FormatHelper.bytes(section.totalIPABytes))
                            .font(AppFont.code(11))
                            .foregroundStyle(.secondary)
                    }
                }
                .fixedSize()
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isCollapsed ? "点击展开「\(section.title)」分组" : "点击折叠「\(section.title)」分组")
    }

    private func historyRowCard(record: BuildRecord) -> some View {
        let statusTint: Color = {
            switch record.status {
            case .succeeded: return .green
            case .failed: return .red
            case .cancelled: return .orange
            default: return .secondary
            }
        }()
        let fileExists = store.fileAvailability.exists(atPath: record.ipaPath)

        return ListRowSurface(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    StatusPill(text: record.status.title, tint: statusTint)
                    Text(record.ipaPath != nil ? record.ipaFileName : "\(record.projectName) v\(record.version)")
                        .font(AppFont.code(13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(record.ipaPath ?? record.projectName)
                    StatusPill(text: "v\(record.version) (\(record.buildNumber))", tint: .secondary)
                    StatusPill(text: record.packagingType.shortTitle, tint: .accentColor)
                    if !record.gitBranch.isEmpty {
                        StatusPill(text: record.gitBranch, icon: "arrow.triangle.branch", tint: .teal)
                    }
                    Spacer(minLength: 8)
                    Text(AppDateFormat.formatDateTime(record.finishedAt))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }

                if let evidence = record.evidence {
                    Text(evidence.summary).foregroundStyle(.orange).textSelection(.enabled)
                    DisclosureGroup("核对来源与产物摘要") {
                        Text(evidence.details).font(.caption.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let count = evidence.monitoredPaths {
                        Text("归档监测 \(count) 项 · \(evidence.monitorComplete == true ? "工作树已枚举" : "覆盖不完整")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let digest = evidence.ipaDigest { Text("IPA · " + digest).font(.caption).textSelection(.enabled) }
                }
                let recordAttempts = store.deliveryState.attempts.filter { $0.recordID == record.id }
                let uniqueBaselineKeys: [String] = {
                    var seen = Set<String>()
                    return recordAttempts.compactMap { attempt in
                        guard let baseline = store.deliveryState.baselines?[attempt.key],
                              baseline.latestRecord == record.id,
                              seen.insert(attempt.key).inserted else { return nil }
                        return attempt.key
                    }
                }()
                ForEach(uniqueBaselineKeys, id: \.self) { targetKey in
                    if let baseline = store.deliveryState.baselines?[targetKey] {
                        HStack(spacing: 8) {
                            Text("当前目标最近成功 #\(baseline.latestSequence) · \(baseline.requiresReview ? "比较起点待复核（修订 #\(baseline.revision)）" : "已核准起点")")
                                .font(.caption).foregroundStyle(baseline.requiresReview ? Color.orange : Color.secondary)
                            if baseline.requiresReview {
                                Button("核对比较起点") {
                                    store.reviewDeliveryBaseline(
                                        targetKey: targetKey,
                                        recordID: record.id,
                                        expectedRevision: baseline.revision,
                                        trusted: false
                                    )
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }
                    }
                }
                ForEach(recordAttempts) { attempt in
                    if let deliveryID = attempt.deliveryID {
                        Text("交付 " + deliveryID.uuidString).font(.caption.monospaced()).textSelection(.enabled)
                    }
                    Text("\(attempt.action) #\(attempt.sequence) · \(attempt.confirmed ? "已确认" : (attempt.rejected == true ? "已拒绝，可重新审批" : "待核对，禁止重发"))")
                        .font(.caption).foregroundStyle(attempt.confirmed ? Color.green : Color.orange)
                }
                HStack(spacing: 16) {
                    Label("体积：\(record.formattedFileSize)", systemImage: "internaldrive")
                    Label("耗时：\(record.formattedDuration)", systemImage: "timer")
                    if record.status == .succeeded {
                        let cmp = BuildTimingComparisonService.compare(current: record, against: store.buildHistory)
                        let tint: Color = cmp.isRegression ? .orange : (cmp.isImprovement ? .green : .secondary)
                        Text(cmp.compactBadgeText)
                            .font(AppFont.micro)
                            .foregroundStyle(tint)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(tint.opacity(0.10), in: Capsule())
                    }
                    Label("配置：\(record.scheme) / \(record.configuration)", systemImage: "hammer")
                    Spacer()
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

                if let path = record.ipaPath, !fileExists {
                    Label(store.fileAvailability.statuses[path] == nil ? "正在检查文件…" : "本地 IPA 已移动或删除",
                          systemImage: "doc.badge.ellipsis")
                        .font(AppFont.caption).foregroundStyle(.secondary)
                }

                if !record.changelog.isEmpty {
                    Text(record.changelog)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                }

                if let report = record.deliveryReport {
                    Text(report.summary)
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !record.stageTimings.isEmpty {
                    BuildStageTimelineBar(timings: record.stageTimings, compact: true)
                }

                let riskAlerts = VersionDeltaReportService.evaluateBuildRiskAlerts(
                    record: record,
                    previousRecord: store.previousSucceededMetadataRecord(before: record)
                )
                if !riskAlerts.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(riskAlerts) { alert in
                            let tint: Color = alert.severity == .critical ? .red : .orange
                            HStack(alignment: .top, spacing: 7) {
                                Image(systemName: alert.severity == .critical ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(tint)
                                    .padding(.top, 1.5)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(alert.title)
                                        .font(AppFont.caption)
                                        .foregroundStyle(tint)
                                    Text(alert.detail)
                                        .font(AppFont.micro)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                        }
                    }
                }

                if !record.diagnostics.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(record.diagnostics.prefix(2)) { diag in
                            HStack(spacing: 6) {
                                StatusPill(text: diag.category.title, icon: diag.category.iconName, tint: .red)
                                Text(diag.title)
                                    .font(AppFont.caption)
                                    .foregroundStyle(.red)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                if let path = diag.sourceFilePath, !path.isEmpty {
                                    Button(diag.sourceLocationLabel ?? "定位源码") {
                                        store.openSourceFileInXcode(path: path, line: diag.sourceLine)
                                    }
                                    .buttonStyle(.link)
                                    .font(AppFont.code(10.5, weight: .medium))
                                }
                            }
                        }
                    }
                } else if let err = record.errorSummary, !err.isEmpty {
                    Text(err)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.red)
                        .lineLimit(3)
                }

                if !record.distributionOutcomes.isEmpty || !record.botOutcomes.isEmpty || !record.emailOutcomes.isEmpty || !record.dsymUploadOutcomes.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        if !record.distributionOutcomes.isEmpty {
                            HStack(spacing: 8) {
                                ForEach(record.distributionOutcomes) { out in
                                    HStack(spacing: 4) {
                                        Image(systemName: out.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                                            .foregroundStyle(out.succeeded ? .green : .red)
                                        Text(out.profileName)
                                        if let link = out.installationLink {
                                            Button("复制链接") {
                                                ClipboardHelper.copy(link)
                                                store.showToast("已复制分发链接")
                                            }
                                            .buttonStyle(.link)
                                            Button {
                                                qrPreviewURL = SheetDraft(link)
                                            } label: {
                                                Image(systemName: "qrcode")
                                            }
                                            .buttonStyle(.borderless)
                                            .help("查看二维码")
                                        }
                                    }
                                    .font(.system(size: 11.5))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: AppStroke.hairline)
                                    )
                                }
                            }
                        }

                        if !record.botOutcomes.isEmpty || !record.emailOutcomes.isEmpty {
                            FlowLayout(spacing: 6) {
                                ForEach(record.botOutcomes) { botOut in
                                    HStack(spacing: 4) {
                                        Image(systemName: botOut.succeeded ? "bell.badge.fill" : "exclamationmark.triangle.fill")
                                            .foregroundStyle(botOut.succeeded ? .green : .orange)
                                        Text(botOut.succeeded ? "\(botOut.botName)：已推送" : "\(botOut.botName)：\(botOut.message)")
                                            .lineLimit(2)
                                    }
                                    .font(.system(size: 11))
                                    .foregroundStyle(botOut.succeeded ? Color.secondary : Color.orange)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background((botOut.succeeded ? Color.primary : Color.orange).opacity(0.07), in: RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous))
                                }
                                ForEach(record.emailOutcomes) { emailOut in
                                    HStack(spacing: 4) {
                                        Image(systemName: emailOut.succeeded ? "envelope.badge.fill" : "exclamationmark.triangle.fill")
                                            .foregroundStyle(emailOut.succeeded ? .blue : .orange)
                                        Text("\(emailOut.configName)：\(emailOut.message)")
                                            .lineLimit(2)
                                    }
                                    .font(.system(size: 11))
                                    .foregroundStyle(emailOut.succeeded ? Color.secondary : Color.orange)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background((emailOut.succeeded ? Color.blue : Color.orange).opacity(0.07), in: RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous))
                                }
                            }
                        }

                        if !record.dsymUploadOutcomes.isEmpty {
                            FlowLayout(spacing: 6) {
                                ForEach(record.dsymUploadOutcomes) { dsymOut in
                                    HStack(spacing: 4) {
                                        Image(systemName: dsymOut.succeeded ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                                            .foregroundStyle(dsymOut.succeeded ? .teal : .orange)
                                        Text(dsymOut.succeeded
                                             ? "dSYM · \(dsymOut.configName) 已上传 (\(String(format: "%.1fs", dsymOut.durationSeconds)))"
                                             : "dSYM · \(dsymOut.configName)：\(dsymOut.message)")
                                            .lineLimit(2)
                                    }
                                    .font(.system(size: 11))
                                    .foregroundStyle(dsymOut.succeeded ? Color.secondary : Color.orange)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background((dsymOut.succeeded ? Color.teal : Color.orange).opacity(0.08), in: RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous))
                                }
                            }
                        }
                    }
                }

                Divider()

                HStack(alignment: .center, spacing: 8) {
                    FlowLayout(spacing: 7) {
                        if let archivePath = record.retainedArchivePath,
                           store.fileAvailability.exists(atPath: archivePath) {
                            archiveReexportMenu(for: record, archivePath: archivePath)
                        }

                        if let ipa = record.ipaPath, fileExists {
                            Button {
                                store.exportIPA(at: ipa, record: record)
                            } label: {
                                Label("导出 IPA", systemImage: "square.and.arrow.up")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)

                            Button {
                                store.exportDeliveryBundle(for: record)
                            } label: {
                                Label("交付包 .zip", systemImage: "shippingbox.and.arrow.backward")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("打包 5 件套（IPA + dSYM + 更新日志 + 构建清单 + 安装指南）")

                            Button {
                                installTarget = DeviceInstallTarget(
                                    ipaPath: ipa,
                                    displayName: record.ipaFileName,
                                    isAppStoreBuild: record.packagingType == .testFlight
                                )
                            } label: {
                                Label("安装真机", systemImage: "iphone.and.arrow.forward")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button {
                                prepareRedistribution(for: record)
                            } label: {
                                Label("补传分发", systemImage: "icloud.and.arrow.up")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            NativeSharePickerButton(
                                title: "隔空投送",
                                items: [URL(fileURLWithPath: ipa)]
                            )
                            .fixedSize()
                            .help("通过系统隔空投送（AirDrop）或共享面板发送 IPA")

                            if let dsym = record.dsymZipPath, store.fileAvailability.exists(atPath: dsym) {
                                Button {
                                    store.exportDSYM(at: dsym, record: record)
                                } label: {
                                    Label("导出 dSYM", systemImage: "doc.zipper")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button {
                                    store.openCrashSymbolicator(preferredDSYMPath: dsym)
                                } label: {
                                    Label("符号化", systemImage: "ladybug")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .help(record.dsymUUIDs.first.map { "使用本构建 dSYM (UUID: \($0)) 还原崩溃堆栈" } ?? "使用本构建 dSYM 还原崩溃堆栈")

                                Button {
                                    prepareReuploadDSYM(for: record)
                                } label: {
                                    Label("补传 dSYM", systemImage: "arrow.up.doc")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .help("将本次归档的 .dSYM.zip 一键补传至 Bugly / Firebase / Sentry / 友盟等崩溃分析平台")
                            }

                            Button {
                                store.inspectIPA(at: ipa)
                            } label: {
                                Label("体检", systemImage: "magnifyingglass.circle")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button {
                                store.openResignWorkbench(forIPAPath: ipa)
                            } label: {
                                Label("重签", systemImage: "signature")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("带入 IPA 重签名工作台，无需重新编译即可更换证书与描述文件")

                            if store.previousSucceededRecord(before: record) != nil {
                                Button {
                                    store.compareHistoryRecordWithPrevious(record)
                                } label: {
                                    Label("与上次对比", systemImage: "arrow.left.arrow.right")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .help("在 IPA 体检仪中对比该包与上一次成功构建的体积、权限与签名差异")
                            }

                            Button {
                                ClipboardHelper.copy(ipa)
                                store.showToast("已复制 IPA 路径")
                            } label: {
                                Label("复制路径", systemImage: "doc.on.doc")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: ipa)])
                            } label: {
                                Label("Finder", systemImage: "folder")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        if store.projects.contains(where: { $0.id == record.projectID }) {
                            Button {
                                store.applyBuildRecordConfig(record)
                            } label: {
                                Label("复用配置", systemImage: "arrow.uturn.backward.circle")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("恢复该次构建的 Scheme、配置环境与打包类型，并跳转至打包页")
                        }

                        let hasCloudDist = record.canNotifyDelivery
                        Button {
                            if let plan = store.notificationResendPlan(for: record) {
                                resendPlan = plan
                            } else {
                                store.showToast("没有可用的通知对象，请在原工程的打包设置中勾选群机器人或邮件方案", isError: true)
                            }
                        } label: {
                            Label(store.resendingNotificationRecordIDs.contains(record.id) ? "发送中…" : "重发通知", systemImage: "paperplane")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!hasCloudDist || store.isRedistributing || store.resendingNotificationRecordIDs.contains(record.id))
                        .help(hasCloudDist ? "重发安装链接或 TestFlight 提交通知" : "该历史产物仅本地归档、暂无在线安装链接，请先点击「补传分发」")

                        Button {
                            inspectingLogRecord = record
                        } label: {
                            Label("日志", systemImage: "doc.plaintext")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    Spacer(minLength: 6)

                    let dsymExists = store.fileAvailability.exists(atPath: record.dsymZipPath)
                    Menu {
                        Button("仅移除历史记录（保留沙盒文件）") {
                            store.deleteHistoryRecord(id: record.id, deleteFile: false)
                        }
                        if fileExists || dsymExists {
                            Button("删除记录并彻底删除 IPA / dSYM", role: .destructive) {
                                store.deleteHistoryRecord(id: record.id, deleteFile: true)
                            }
                        }
                    } label: {
                        Image(systemName: "trash")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }
        }
    }

    @ViewBuilder
    private func archiveReexportMenu(for record: BuildRecord, archivePath: String) -> some View {
        Menu {
            ForEach(PackagingType.allCases) { targetType in
                Button {
                    store.reexportFromArchive(
                        archivePath: archivePath,
                        for: record.projectID,
                        targetPackagingType: targetType,
                        parentRecordID: record.id
                    )
                } label: {
                    let suffix = targetType == record.packagingType ? "（同渠道）" : ""
                    Label("导出为 \(targetType.rawValue)\(suffix)", systemImage: targetType.iconName)
                }
            }
        } label: {
            Label("换渠道重导（免编译）", systemImage: "bolt.horizontal.circle")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.24), lineWidth: AppStroke.hairline)
        )
        .help("直接复用已保留的 .xcarchive 仅重新签名导出 IPA，跳过完整编译")
    }

    private func draftKey(_ record: BuildRecord, _ id: UUID) -> String? {
        guard let profile = store.distributionProfiles.first(where: { $0.id == id }),
              let target = try? DeliveryState.destination(record, profile) else { return nil }
        return record.id.uuidString + target
    }

    private func prepareRedistribution(for record: BuildRecord) {
        redistChangelog = record.changelog
        let compatible = store.distributionProfiles.filter {
            $0.isEnabled && $0.isConfigured && $0.platform.compatibility(with: record.packagingType).compatible
        }
        selectedRedistID = compatible.first?.id
        if let profile = compatible.first, let key = draftKey(record, profile.id) { redistChangelog = store.deliveryState.drafts[key] ?? record.changelog }
        if let proj = store.projects.first(where: { $0.id == record.projectID }) {
            selectedRedistBotIDs = Set(proj.selectedBotIDs)
            selectedRedistEmailIDs = Set(proj.selectedEmailIDs)
        } else {
            selectedRedistBotIDs = []
            selectedRedistEmailIDs = []
        }
        redistributingRecord = record
    }

    private func redistributeSheet(record: BuildRecord) -> some View {
        let compatibleDists = store.distributionProfiles.filter {
            $0.isEnabled && $0.isConfigured && $0.platform.compatibility(with: record.packagingType).compatible
        }
        let configuredBots = store.botConfigs.filter { $0.isEnabled && $0.isConfigured }
        let configuredEmails = store.emailConfigs.filter { $0.isEnabled && $0.isConfigured }

        return VStack(alignment: .leading, spacing: 15) {
            VStack(alignment: .leading, spacing: 3) {
                Text("补传历史 IPA")
                    .font(AppFont.pageTitle)
                Text("直接上传已有产物 \(record.ipaFileName) (\(record.formattedFileSize))，无需重新编译。")
                    .font(AppFont.secondary)
                    .foregroundStyle(.secondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("选择兼容的分发渠道（单选）")
                    .font(AppFont.bodySemibold)
                if compatibleDists.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.orange)
                        Text("暂无与「\(record.packagingType.title)」兼容且已配置的分发渠道，请先前往「分发与通知」添加并保存。")
                            .font(AppFont.secondary)
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                            .strokeBorder(Color.orange.opacity(0.22), lineWidth: AppStroke.hairline)
                    )
                } else {
                    FlowLayout(spacing: 8) {
                        ForEach(compatibleDists) { dist in
                            let selected = selectedRedistID == dist.id
                            Button {
                                selectedRedistID = dist.id
                                if let key = draftKey(record, dist.id) { redistChangelog = store.deliveryState.drafts[key] ?? record.changelog }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                                    Image(systemName: dist.platform.iconName)
                                    Text(dist.name)
                                }
                                .font(AppFont.bodyMedium)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                                        .fill(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05))
                                )
                                .interactiveGlassBorder(isSelected: selected, cornerRadius: AppRadius.control)
                                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if let profile = compatibleDists.first(where: { $0.id == selectedRedistID }) {
                Text(store.deliverySummary(record, profile: profile)).font(.caption).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !configuredBots.isEmpty && !compatibleDists.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("上传成功后逐个审批群机器人通知（可选）")
                        .font(AppFont.bodySemibold)
                    FlowLayout(spacing: 8) {
                        ForEach(configuredBots) { bot in
                            let selected = selectedRedistBotIDs.contains(bot.id)
                            Button {
                                if selected {
                                    selectedRedistBotIDs.remove(bot.id)
                                } else {
                                    selectedRedistBotIDs.insert(bot.id)
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: selected ? "checkmark.square.fill" : "square")
                                    Text(bot.name)
                                }
                                .font(AppFont.bodyMedium)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                                        .fill(selected ? Color.green.opacity(0.15) : Color.primary.opacity(0.05))
                                )
                                .interactiveGlassBorder(isSelected: selected, cornerRadius: AppRadius.control, accent: .green)
                                .foregroundStyle(selected ? Color.green : Color.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if !configuredEmails.isEmpty && !compatibleDists.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("上传成功后单独审批发版邮件（可选）")
                        .font(AppFont.bodySemibold)
                    FlowLayout(spacing: 8) {
                        ForEach(configuredEmails) { email in
                            let selected = selectedRedistEmailIDs.contains(email.id)
                            Button {
                                if selected {
                                    selectedRedistEmailIDs.remove(email.id)
                                } else {
                                    selectedRedistEmailIDs.insert(email.id)
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: selected ? "checkmark.square.fill" : "square")
                                    Image(systemName: "envelope.fill")
                                        .font(.system(size: 11))
                                    Text(email.name)
                                }
                                .font(AppFont.bodyMedium)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                                        .fill(selected ? Color.blue.opacity(0.15) : Color.primary.opacity(0.05))
                                )
                                .interactiveGlassBorder(isSelected: selected, cornerRadius: AppRadius.control, accent: .blue)
                                .foregroundStyle(selected ? Color.blue : Color.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("本次分发更新说明")
                    .font(AppFont.bodySemibold)
                if let project = store.projects.first(where: { $0.id == record.projectID }),
                   let id = selectedRedistID, let key = draftKey(record, id) {
                    RangeDraftEditor(root: project.rootPath, key: key, store: store, text: $redistChangelog).id(key)
                }
                TextEditor(text: $redistChangelog)
                    .onChange(of: redistChangelog) { _, value in
                        if let id = selectedRedistID, let key = draftKey(record, id) {
                            store.deliveryState.drafts[key] = value
                            store.persist()
                        }
                    }
                    .font(AppFont.body)
                    .frame(height: 76)
                    .padding(5)
                    .scrollContentBackground(.hidden)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.09), lineWidth: AppStroke.hairline)
                    )
            }

            if store.isRedistributing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(store.redistributionProgressMessage)
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Divider()

            HStack {
                Spacer()
                Button("取消") { redistributingRecord = nil }
                    .keyboardShortcut(.cancelAction)
                    .disabled(store.isRedistributing)
                Button {
                    guard let distID = selectedRedistID else { return }
                    Task {
                        let outcome = await store.redistributeExistingRecord(
                            recordID: record.id,
                            distributionID: distID,
                            botIDs: Array(selectedRedistBotIDs),
                            emailIDs: Array(selectedRedistEmailIDs),
                            changelog: redistChangelog
                        )
                        if outcome.succeeded {
                            redistributingRecord = nil
                        }
                    }
                } label: {
                    Label(store.isRedistributing ? "正在上传…" : "立即上传分发", systemImage: "icloud.and.arrow.up.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedRedistID == nil || store.isRedistributing)
            }
        }
        .padding(22)
        .frame(width: 500)
    }

    // MARK: - 历史构建一键补传 dSYM Sheet（严格按历史记录 Bundle ID 过滤，杜绝跨应用误传）

    private func prepareReuploadDSYM(for record: BuildRecord) {
        let readyConfigs = store.compatibleDSYMUploadConfigs(for: record.bundleIdentifier).filter(\.isConfigured)
        let alreadySucceeded = Set(record.dsymUploadOutcomes.filter(\.succeeded).map(\.configName))
        let notYetUploaded = readyConfigs.filter { !alreadySucceeded.contains($0.name) }

        if let proj = store.projects.first(where: { $0.id == record.projectID }) {
            let projPending = proj.selectedDSYMUploadIDs.filter { id in
                notYetUploaded.contains(where: { $0.id == id })
            }
            if !projPending.isEmpty {
                selectedReuploadDSYMIDs = Set(projPending)
            } else if let firstPending = notYetUploaded.first {
                selectedReuploadDSYMIDs = [firstPending.id]
            } else {
                // 若全部平台均已成功上传，默认不预勾选，避免无意重复上传（用户仍可手动勾选强制重传）
                selectedReuploadDSYMIDs = []
            }
        } else {
            selectedReuploadDSYMIDs = notYetUploaded.first.map { [$0.id] } ?? []
        }
        reuploadingDSYMRecord = record
    }

    private func reuploadDSYMSheet(record: BuildRecord) -> some View {
        let readyConfigs = store.compatibleDSYMUploadConfigs(for: record.bundleIdentifier).filter(\.isConfigured)
        let isolatedOtherCount = store.dsymUploadConfigs.filter {
            $0.isEnabled && $0.isConfigured && !$0.matches(bundleID: record.bundleIdentifier)
        }.count

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.up.doc.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(.teal)
                VStack(alignment: .leading, spacing: 2) {
                    Text("补传 dSYM 符号表")
                        .font(AppFont.sectionTitle)
                    Text("\(record.projectName) · \(record.bundleIdentifier) · v\(record.version) (\(record.buildNumber))")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
            }

            if let dsymPath = record.dsymZipPath {
                VStack(alignment: .leading, spacing: 4) {
                    Text(URL(fileURLWithPath: dsymPath).lastPathComponent)
                        .font(AppFont.monoSmall)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !record.dsymUUIDs.isEmpty {
                        Text("DWARF UUID：\(record.dsymUUIDs.joined(separator: ", "))")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
            }

            if readyConfigs.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(
                        isolatedOtherCount > 0
                            ? "未找到绑定于 \(record.bundleIdentifier) 的符号表平台（已自动屏蔽其他应用的 \(isolatedOtherCount) 项配置以防错传）。"
                            : "尚未配置绑定于 \(record.bundleIdentifier) 的 dSYM 符号表上传平台。"
                    )
                    .font(AppFont.body)
                    .foregroundStyle(.secondary)
                    Button("为 \(record.bundleIdentifier) 新建符号表配置 →") {
                        reuploadingDSYMRecord = nil
                        store.navigateToConfigureDSYMUpload(
                            platform: .bugly,
                            projectID: record.projectID,
                            bundleID: record.bundleIdentifier,
                            appDisplayName: record.projectName
                        )
                    }
                    .buttonStyle(.link)
                }
                .padding(.vertical, 8)
            } else {
                let alreadySucceededNames = Set(record.dsymUploadOutcomes.filter(\.succeeded).map(\.configName))
                VStack(alignment: .leading, spacing: 8) {
                    Text("选择目标崩溃分析平台（仅展示匹配 \(record.bundleIdentifier) 的配置，可多选）")
                        .font(AppFont.bodySemibold)
                    FlowLayout(spacing: 8) {
                        ForEach(readyConfigs) { cfg in
                            let selected = selectedReuploadDSYMIDs.contains(cfg.id)
                            let alreadyDone = alreadySucceededNames.contains(cfg.name)
                            Button {
                                if selected {
                                    selectedReuploadDSYMIDs.remove(cfg.id)
                                } else {
                                    selectedReuploadDSYMIDs.insert(cfg.id)
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: selected ? "checkmark.square.fill" : "square")
                                        .font(.system(size: 12))
                                    DSYMPlatformBadge(platform: cfg.platform, size: 18)
                                    Text(cfg.name)
                                        .font(AppFont.bodyMedium)
                                    if alreadyDone {
                                        Text("已上传")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(.green)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1.5)
                                            .background(Color.green.opacity(0.14), in: Capsule(style: .continuous))
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(selected ? Color.teal.opacity(0.16) : Color.primary.opacity(0.05))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(selected ? Color.teal.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: AppStroke.hairline)
                                )
                                .foregroundStyle(selected ? Color.teal : Color.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if store.isReuploadingDSYM {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在上传 dSYM 符号表，请稍候…")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            HStack {
                Spacer()
                Button("取消") { reuploadingDSYMRecord = nil }
                    .keyboardShortcut(.cancelAction)
                    .disabled(store.isReuploadingDSYM)
                Button {
                    let ids = Array(selectedReuploadDSYMIDs)
                    Task {
                        let outcomes = await store.reuploadDSYM(for: record, configIDs: ids)
                        if !outcomes.isEmpty && outcomes.allSatisfy(\.succeeded) {
                            reuploadingDSYMRecord = nil
                        }
                    }
                } label: {
                    Label(store.isReuploadingDSYM ? "正在上传…" : "立即补传 dSYM", systemImage: "arrow.up.doc.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedReuploadDSYMIDs.isEmpty || store.isReuploadingDSYM)
            }
        }
        .padding(22)
        .frame(width: 480)
    }
}

/// 历史构建日志查看与复制弹窗：统一走按需外置读取，缺失外置文件时优雅降级展示内联摘要并提示。
private struct BuildLogInspectionSheet: View {
    @Bindable var store: AppStore
    let record: BuildRecord
    let onClose: () -> Void

    @State private var loadedText: String = ""
    @State private var isLoading: Bool = true
    @State private var missingExternalFile: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("构建日志 · \(record.ipaFileName)")
                    .font(AppFont.display(15, weight: .bold))
                Spacer()
                Button("复制日志") {
                    let toCopy = loadedText.isEmpty ? store.sanitizeLogTextForDisplay(record.logSnippet) : loadedText
                    ClipboardHelper.copy(toCopy)
                    store.showToast(missingExternalFile ? "外置日志已缺失，已复制保留摘要" : "已复制构建日志")
                }
                .disabled(isLoading)
                Button("关闭", action: onClose)
                    .keyboardShortcut(.cancelAction)
            }
            if missingExternalFile {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("外置完整日志文件已缺失或被清理，当前展示保留的脱敏摘要。")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous))
            }
            Divider()
            ScrollView {
                if isLoading {
                    ProgressView("正在读取构建日志…")
                        .frame(maxWidth: .infinity, minHeight: 160)
                } else {
                    Text(loadedText.isEmpty ? "无日志内容" : loadedText)
                        .font(AppFont.code(11.5))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(10)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.09), lineWidth: AppStroke.hairline)
            )
        }
        .padding(20)
        .frame(width: 720, height: 500)
        .environment(\.colorScheme, store.resolvedColorScheme)
        .preferredColorScheme(store.resolvedColorScheme)
        .task(id: record.id) {
            isLoading = true
            let result = await store.loadBuildLogText(for: record)
            guard !Task.isCancelled else { return }
            loadedText = result.text
            missingExternalFile = result.missingExternalFile
            isLoading = false
        }
    }
}
