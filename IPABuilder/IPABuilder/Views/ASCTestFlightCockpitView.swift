import SwiftUI

/// TestFlight 云端发布驾驶舱（直连 App Store Connect API，无需打开网页）
struct ASCTestFlightCockpitView: View {
    @Bindable var store: AppStore
    let credentials: ASCCredentials
    let defaultBundleID: String
    let defaultBetaGroupsText: String

    @State private var bundleIDInput: String = ""
    @State private var isLoading = false
    @State private var appID: String? = nil
    @State private var builds: [ASCBuildSummaryItem] = []
    @State private var betaGroups: [String] = []
    @State private var statusBanner: String? = nil
    @State private var isErrorBanner = false
    @State private var workingBuildID: String? = nil
    @State private var editingWhatsNewBuild: ASCBuildSummaryItem? = nil
    @State private var whatsNewDraft: String = ""
    @State private var dispatchTargetBuild: ASCBuildSummaryItem? = nil
    @State private var dispatchGroupsDraft: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                QuietGlyphBadge(icon: "airplane.departure", tint: .blue, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("TestFlight 云端发布驾驶舱")
                        .font(AppFont.sectionTitle)
                    Text("直连 App Store Connect，查看最近 10 个云端构建并一键完成出口合规、测试说明、测试组分发与外测提审")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button {
                    Task { await reloadBuilds() }
                } label: {
                    if isLoading {
                        ProgressView().controlSize(.mini)
                    } else {
                        Label("拉取云端构建", systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isLoading || !credentials.isValid || bundleIDInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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

            if builds.isEmpty && !isLoading {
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
                    ForEach(builds) { item in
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
            HStack(spacing: 8) {
                Text(item.version.isEmpty ? "Build \(item.buildNumber)" : "v\(item.version) (\(item.buildNumber))")
                    .font(AppFont.bodySemibold)
                    .monospacedDigit()
                StatusPill(text: item.processingState.title, tint: stateColor)
                if let review = item.betaReviewState, !review.isEmpty {
                    StatusPill(text: localizedBetaState(review), tint: review.uppercased().contains("READY") ? .teal : .indigo)
                }
                if item.usesNonExemptEncryption == false {
                    StatusPill(text: "免出口合规", tint: .green)
                } else if item.usesNonExemptEncryption == nil {
                    StatusPill(text: "待填出口合规", tint: .orange)
                }
                Spacer(minLength: 4)
                if let date = item.uploadedDate {
                    Text(date, style: .relative)
                        .font(AppFont.micro)
                        .foregroundStyle(.tertiary)
                }
            }

            if !item.assignedBetaGroups.isEmpty {
                HStack(spacing: 5) {
                    Text("已分发测试组：")
                        .font(AppFont.micro)
                        .foregroundStyle(.secondary)
                    ForEach(item.assignedBetaGroups, id: \.self) { grp in
                        StatusPill(text: grp, tint: .secondary)
                    }
                }
            }

            if let whatsNew = item.whatsNew, !whatsNew.isEmpty {
                Text("测试说明：\(whatsNew)")
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            HStack(spacing: 6) {
                if item.usesNonExemptEncryption != false {
                    Button {
                        Task {
                            workingBuildID = item.id
                            let (ok, msg) = await store.cockpitSetExportCompliance(buildID: item.id, credentials: credentials)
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
                    .disabled(workingBuildID == item.id)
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
                .disabled(workingBuildID == item.id)

                if appID != nil {
                    Button {
                        if dispatchGroupsDraft.isEmpty {
                            dispatchGroupsDraft = betaGroups.first ?? defaultBetaGroupsText
                        }
                        dispatchTargetBuild = item
                    } label: {
                        Label("分发测试组", systemImage: "person.2")
                            .font(AppFont.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(workingBuildID == item.id)
                }

                if item.processingState == .valid {
                    Button {
                        Task {
                            workingBuildID = item.id
                            let (ok, msg) = await store.cockpitSubmitExternalReview(buildID: item.id, credentials: credentials)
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
                    .disabled(workingBuildID == item.id)
                }

                if workingBuildID == item.id {
                    ProgressView().controlSize(.mini)
                }
                Spacer(minLength: 0)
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
            TextEditor(text: $whatsNewDraft)
                .font(AppFont.body)
                .frame(minHeight: 120)
                .padding(6)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
            HStack {
                Spacer()
                Button("取消") { editingWhatsNewBuild = nil }
                    .buttonStyle(.bordered)
                Button("提交到 TestFlight") {
                    let text = whatsNewDraft
                    editingWhatsNewBuild = nil
                    Task {
                        workingBuildID = target.id
                        let (ok, msg) = await store.cockpitSyncWhatsNew(buildID: target.id, whatsNew: text, credentials: credentials)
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
    }

    private func betaGroupDispatchSheet(target: ASCBuildSummaryItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("分发至 TestFlight 测试组（Build \(target.buildNumber)）")
                .font(AppFont.sectionTitle)
            if !betaGroups.isEmpty {
                AppFlowLayout(spacing: 6) {
                    ForEach(betaGroups, id: \.self) { grp in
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
                Button("立即分发") {
                    guard let aid = appID else { return }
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
                .disabled(dispatchGroupsDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 440)
    }

    private func reloadBuilds() async {
        let bid = bundleIDInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bid.isEmpty else { return }
        isLoading = true
        let res = await store.loadTestFlightCockpitBuilds(bundleID: bid, credentials: credentials)
        isLoading = false
        appID = res.appID
        builds = res.builds
        betaGroups = res.betaGroups
        statusBanner = res.message
        isErrorBanner = !res.succeeded
    }

    private func localizedBetaState(_ raw: String) -> String {
        switch raw.uppercased() {
        case "READY_FOR_BETA_TESTING": return "外测就绪"
        case "WAITING_FOR_BETA_REVIEW": return "等待外测审核"
        case "IN_BETA_REVIEW": return "外测审核中"
        case "READY_FOR_BETA_SUBMISSION": return "待提交外测"
        case "BETA_REJECTED": return "外测被拒"
        case "EXPIRED": return "已过期"
        case "MISSING_EXPORT_COMPLIANCE": return "缺出口合规"
        default: return raw
        }
    }
}
