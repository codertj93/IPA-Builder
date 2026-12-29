import SwiftUI

/// 将 TestFlight 驾驶舱拉取结果严格绑定到 (账号, Bundle ID, 请求代次)，切换目标即刻失效并丢弃迟到响应。
nonisolated struct ASCCockpitTargetKey: Equatable, Sendable {
    let accountKey: String
    let bundleID: String

    init(credentials: ASCCredentials, bundleID: String) {
        self.accountKey = "\(credentials.keyID.trimmingCharacters(in: .whitespacesAndNewlines))|\(credentials.issuerID.trimmingCharacters(in: .whitespacesAndNewlines))"
        self.bundleID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// 可测试的驾驶舱代次状态机：保障目标切换立刻清空旧结果，迟到异步响应按目标与代次双重校验后丢弃。
nonisolated struct ASCCockpitSessionState: Sendable {
    private(set) var activeTarget: ASCCockpitTargetKey? = nil
    private(set) var loadedTarget: ASCCockpitTargetKey? = nil
    private(set) var generation: UInt64 = 0
    private(set) var appID: String? = nil
    private(set) var builds: [ASCBuildSummaryItem] = []
    private(set) var betaGroups: [String] = []
    private(set) var isLoading: Bool = false

    var canOperateLoadedBuilds: Bool {
        !isLoading && loadedTarget != nil && loadedTarget == activeTarget
    }

    mutating func syncTarget(_ target: ASCCockpitTargetKey) -> Bool {
        guard activeTarget != target else { return false }
        activeTarget = target
        loadedTarget = nil
        generation &+= 1
        appID = nil
        builds = []
        betaGroups = []
        isLoading = false
        return true
    }

    mutating func beginLoad(for target: ASCCockpitTargetKey) -> UInt64 {
        activeTarget = target
        generation &+= 1
        isLoading = true
        return generation
    }

    /// 仅当响应目标与代次均匹配当前最新状态时才采纳；迟到响应静默丢弃。
    @discardableResult
    mutating func applyLoadResult(
        target: ASCCockpitTargetKey,
        generation requestGen: UInt64,
        appID: String?,
        builds: [ASCBuildSummaryItem],
        betaGroups: [String]
    ) -> Bool {
        guard self.generation == requestGen, self.activeTarget == target else {
            return false
        }
        self.isLoading = false
        self.loadedTarget = target
        self.appID = appID
        self.builds = builds
        self.betaGroups = betaGroups
        return true
    }
}

/// TestFlight 云端发布驾驶舱（直连 App Store Connect API，无需打开网页）
struct ASCTestFlightCockpitView: View {
    @Bindable var store: AppStore
    let credentials: ASCCredentials
    let defaultBundleID: String
    let defaultBetaGroupsText: String

    @State private var bundleIDInput: String
    @State private var session: ASCCockpitSessionState
    @State private var statusBanner: String? = nil
    @State private var isErrorBanner = false
    @State private var workingBuildID: String? = nil
    @State private var editingLocale = "zh-Hans"
    @State private var editingWhatsNewBuild: ASCBuildSummaryItem? = nil
    @State private var whatsNewDraft: String = ""
    @State private var dispatchTargetBuild: ASCBuildSummaryItem? = nil
    @State private var dispatchGroupsDraft: String = ""

    init(
        store: AppStore,
        credentials: ASCCredentials,
        defaultBundleID: String,
        defaultBetaGroupsText: String,
        initialSession: ASCCockpitSessionState? = nil
    ) {
        self.store = store
        self.credentials = credentials
        self.defaultBundleID = defaultBundleID
        self.defaultBetaGroupsText = defaultBetaGroupsText
        self._bundleIDInput = State(initialValue: initialSession?.activeTarget?.bundleID ?? "")
        self._session = State(initialValue: initialSession ?? ASCCockpitSessionState())
    }

    private var currentTarget: ASCCockpitTargetKey {
        ASCCockpitTargetKey(credentials: credentials, bundleID: bundleIDInput)
    }

    private var currentAppDisplayName: String {
        let bid = currentTarget.bundleID
        if let matched = store.projects.first(where: { $0.lastScan?.bundleIdentifier == bid }) {
            return matched.displayTitle
        }
        return bid
    }

    private var actionsDisabled: Bool {
        workingBuildID != nil || !session.canOperateLoadedBuilds
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                QuietGlyphBadge(icon: "airplane.departure", tint: .blue, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("TestFlight 云端发布驾驶舱")
                        .font(AppFont.sectionTitle)
                    Text("直连 App Store Connect，查看最近 10 个云端构建并逐项审批出口合规、测试说明、测试组关联、可用性核对与外测提审")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button {
                    Task { await reloadBuilds() }
                } label: {
                    if session.isLoading {
                        ProgressView().controlSize(.mini)
                    } else {
                        Label("拉取云端构建", systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(session.isLoading || !credentials.isValid || bundleIDInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .fixedSize()
            }

            HStack(spacing: 8) {
                Text("目标 Bundle ID")
                    .font(AppFont.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                TextField("例如：com.company.app", text: $bundleIDInput)
                    .textFieldStyle(.roundedBorder)
                    .font(AppFont.monoSmall)
            }

            if let banner = statusBanner {
                HStack(spacing: 7) {
                    Image(systemName: isErrorBanner ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(isErrorBanner ? .orange : .green)
                    Text(banner)
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background((isErrorBanner ? Color.orange : Color.green).opacity(0.08), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
            }

            if session.builds.isEmpty && !session.isLoading {
                HStack(spacing: 8) {
                    Image(systemName: "cloud")
                        .foregroundStyle(.tertiary)
                    Text("点击「拉取云端构建」即可在本地管理 TestFlight 构建状态，无需反复打开网页后台。")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            } else {
                VStack(spacing: 8) {
                    ForEach(session.builds) { item in
                        buildRow(item)
                    }
                }
            }
        }
        .padding(14)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: AppStroke.hairline)
        )
        .onAppear {
            if bundleIDInput.isEmpty {
                bundleIDInput = defaultBundleID
            }
            if dispatchGroupsDraft.isEmpty {
                dispatchGroupsDraft = defaultBetaGroupsText
            }
            _ = session.syncTarget(currentTarget)
        }
        .onChange(of: currentTarget) { _, nextTarget in
            if session.syncTarget(nextTarget) {
                editingWhatsNewBuild = nil
                dispatchTargetBuild = nil
                workingBuildID = nil
                statusBanner = "目标账号或 Bundle ID 已切换，旧列表已清空，请重新拉取云端构建"
                isErrorBanner = false
            }
        }
        .sheet(item: $editingWhatsNewBuild) { target in
            whatsNewEditorSheet(target: target)
        }
        .sheet(item: $dispatchTargetBuild) { target in
            betaGroupDispatchSheet(target: target)
        }
    }

    private func buildRow(_ item: ASCBuildSummaryItem) -> some View {
        let stateColor: Color = {
            switch item.processingState {
            case .valid: return .green
            case .processing, .uploaded: return .blue
            case .failed, .invalid: return .red
            case .unknown: return .secondary
            }
        }()

        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(item.version.isEmpty ? "Build \(item.buildNumber)" : "v\(item.version) (\(item.buildNumber))")
                        .font(AppFont.bodySemibold)
                        .monospacedDigit()
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if let date = item.uploadedDate {
                        Text(date, style: .relative)
                            .font(AppFont.micro)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                AppFlowLayout(spacing: 5) {
                    StatusPill(text: item.processingState.title, tint: stateColor)
                    if let review = item.betaReviewState, !review.isEmpty {
                        StatusPill(text: Self.localizedBetaState(review), tint: review.uppercased().contains("READY") ? .teal : .indigo)
                            .help("原始状态码：\(review)")
                    }
                    if item.usesNonExemptEncryption == false {
                        StatusPill(text: "免出口合规", tint: .green)
                    } else if item.usesNonExemptEncryption == nil {
                        StatusPill(text: "待填出口合规", tint: .orange)
                    }
                }
            }

            if let appID = session.appID {
                Button {
                    Task {
                        workingBuildID = item.id
                        await store.reconcileGroups(buildID: item.id, appID: appID, credentials: credentials)
                        workingBuildID = nil
                    }
                } label: {
                    Label("只读核对各组可用性", systemImage: "checkmark.circle")
                        .font(AppFont.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .disabled(actionsDisabled)
                let key = [credentials.issuerID, appID, item.id].joined(separator: "/")
                if let rows = store.deliveryState.groupObservations?[key] {
                    Text(rows.joined(separator: "\n"))
                        .font(.caption)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("各组可用性观测，\(rows.joined(separator: "，"))")
                }
            }
            if !item.assignedBetaGroups.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("已关联测试组")
                        .font(AppFont.micro)
                        .foregroundStyle(.secondary)
                    AppFlowLayout(spacing: 5) {
                        ForEach(item.assignedBetaGroups, id: \.self) { grp in
                            StatusPill(text: grp, tint: .secondary)
                        }
                    }
                }
            }

            if let whatsNew = item.whatsNew, !whatsNew.isEmpty {
                Text("测试说明：\(whatsNew)")
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            AppFlowLayout(spacing: 6) {
                if item.usesNonExemptEncryption != false {
                    Button {
                        Task {
                            workingBuildID = item.id
                            let (ok, msg) = await store.cockpitSetExportCompliance(
                                buildID: item.id,
                                appLabel: currentAppDisplayName,
                                bundleID: currentTarget.bundleID,
                                version: item.version,
                                buildNumber: item.buildNumber,
                                credentials: credentials
                            )
                            statusBanner = msg
                            isErrorBanner = !ok
                            workingBuildID = nil
                            if ok { await reloadBuilds() }
                        }
                    } label: {
                        Label("声明免出口合规", systemImage: "checkmark.shield")
                            .font(AppFont.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(actionsDisabled)
                }

                Button {
                    whatsNewDraft = item.whatsNew ?? store.changelogDraft
                    editingWhatsNewBuild = item
                } label: {
                    Label("写测试说明", systemImage: "text.bubble")
                        .font(AppFont.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .disabled(actionsDisabled)

                if session.appID != nil {
                    Button {
                        if dispatchGroupsDraft.isEmpty {
                            dispatchGroupsDraft = session.betaGroups.first ?? defaultBetaGroupsText
                        }
                        dispatchTargetBuild = item
                    } label: {
                        Label("关联测试组", systemImage: "person.2")
                            .font(AppFont.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(actionsDisabled)
                }

                if item.processingState == .valid {
                    Button {
                        Task {
                            workingBuildID = item.id
                            let (ok, msg) = await store.cockpitSubmitExternalReview(
                                buildID: item.id,
                                appLabel: currentAppDisplayName,
                                bundleID: currentTarget.bundleID,
                                version: item.version,
                                buildNumber: item.buildNumber,
                                credentials: credentials
                            )
                            statusBanner = msg
                            isErrorBanner = !ok
                            workingBuildID = nil
                            if ok { await reloadBuilds() }
                        }
                    } label: {
                        Label("提交外测审核", systemImage: "paperplane")
                            .font(AppFont.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(actionsDisabled)
                }

                if workingBuildID == item.id {
                    ProgressView().controlSize(.mini)
                }
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.028), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: AppStroke.hairline)
        )
    }

    private func whatsNewEditorSheet(target: ASCBuildSummaryItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("同步 TestFlight 测试说明（Build \(target.buildNumber)）")
                .font(AppFont.sectionTitle)
            TextField("语言代码，如 zh-Hans、en-US", text: $editingLocale)
                .textFieldStyle(.roundedBorder)
            TextEditor(text: $whatsNewDraft)
                .font(AppFont.body)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 120)
                .padding(8)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: AppStroke.hairline)
                )
            HStack {
                Spacer()
                Button("取消") { editingWhatsNewBuild = nil }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("提交到 TestFlight") {
                    let text = whatsNewDraft
                    let locale = editingLocale
                    editingWhatsNewBuild = nil
                    Task {
                        workingBuildID = target.id
                        let (ok, msg) = await store.cockpitSyncWhatsNew(buildID: target.id, whatsNew: text, locale: locale, credentials: credentials)
                        statusBanner = msg
                        isErrorBanner = !ok
                        workingBuildID = nil
                        if ok { await reloadBuilds() }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(whatsNewDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 440)
        .environment(\.colorScheme, store.resolvedColorScheme)
        .preferredColorScheme(store.resolvedColorScheme)
    }

    private func betaGroupDispatchSheet(target: ASCBuildSummaryItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("分发至 TestFlight 测试组（Build \(target.buildNumber)）")
                .font(AppFont.sectionTitle)
            if !session.betaGroups.isEmpty {
                AppFlowLayout(spacing: 6) {
                    ForEach(session.betaGroups, id: \.self) { grp in
                        Button(grp) {
                            let existing = dispatchGroupsDraft.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                            if !existing.contains(grp) {
                                dispatchGroupsDraft = (existing + [grp]).filter { !$0.isEmpty }.joined(separator: ", ")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
            TextField("多个测试组用英文逗号分隔，如 QA, Internal", text: $dispatchGroupsDraft)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { dispatchTargetBuild = nil }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("逐组审批关联") {
                    guard let aid = session.appID, session.canOperateLoadedBuilds else { return }
                    let names = dispatchGroupsDraft
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    dispatchTargetBuild = nil
                    Task {
                        workingBuildID = target.id
                        let (ok, msg) = await store.cockpitDispatchBetaGroups(
                            buildID: target.id,
                            appID: aid,
                            groupNames: names,
                            credentials: credentials
                        )
                        statusBanner = msg
                        isErrorBanner = !ok
                        workingBuildID = nil
                        if ok { await reloadBuilds() }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(dispatchGroupsDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !session.canOperateLoadedBuilds)
            }
        }
        .padding(18)
        .frame(width: 440)
        .environment(\.colorScheme, store.resolvedColorScheme)
        .preferredColorScheme(store.resolvedColorScheme)
    }

    private func reloadBuilds() async {
        let target = currentTarget
        guard !target.bundleID.isEmpty else { return }
        let reqGen = session.beginLoad(for: target)
        let res = await store.loadTestFlightCockpitBuilds(bundleID: target.bundleID, credentials: credentials)
        guard session.applyLoadResult(
            target: target,
            generation: reqGen,
            appID: res.appID,
            builds: res.builds,
            betaGroups: res.betaGroups
        ) else {
            return
        }
        statusBanner = res.message
        isErrorBanner = !res.succeeded
    }

    static func localizedBetaState(_ raw: String) -> String {
        switch raw.uppercased() {
        case "IN_BETA_TESTING": return "测试进行中"
        case "READY_FOR_BETA_TESTING": return "外测就绪"
        case "WAITING_FOR_BETA_REVIEW": return "等待外测审核"
        case "IN_BETA_REVIEW": return "外测审核中"
        case "READY_FOR_BETA_SUBMISSION": return "待提交外测"
        case "BETA_APPROVED": return "外测已通过"
        case "BETA_REJECTED": return "外测被拒"
        case "EXPIRED": return "已过期"
        case "MISSING_EXPORT_COMPLIANCE": return "缺出口合规"
        case "PROCESSING": return "云端处理中"
        default: return "状态待核对"
        }
    }
}
