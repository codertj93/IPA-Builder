import SwiftUI
import AppKit

struct BuildHistoryView: View {
    @Bindable var store: AppStore
    let project: IOSProjectRecord?

    @State private var searchText = ""
    @State private var scopeAllProjects = false
    @State private var statusFilter: String = "all" // all / succeeded / failed
    @State private var packTypeFilter: PackagingType? = nil
    @State private var showPruneSheet = false
    @State private var showClearConfirm = false
    @State private var inspectingLogRecord: BuildRecord?
    @State private var qrPreviewURL: String?
    @State private var installTarget: DeviceInstallTarget?
    @State private var redistributingRecord: BuildRecord?
    @State private var selectedRedistID: UUID?
    @State private var selectedRedistBotIDs: Set<UUID> = []
    @State private var redistChangelog: String = ""

    private var records: [BuildRecord] {
        let base = (project != nil && !scopeAllProjects) ? store.historyForSelectedProject() : store.buildHistory
        return base.filter { rec in
            if statusFilter == "succeeded" && rec.status != .succeeded { return false }
            if statusFilter == "failed" && rec.status != .failed && rec.status != .cancelled { return false }
            if let packTypeFilter, rec.packagingType != packTypeFilter { return false }
            if searchText.isEmpty { return true }
            return rec.projectName.localizedCaseInsensitiveContains(searchText) ||
                rec.ipaFileName.localizedCaseInsensitiveContains(searchText) ||
                rec.version.localizedCaseInsensitiveContains(searchText) ||
                rec.gitBranch.localizedCaseInsensitiveContains(searchText) ||
                rec.changelog.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // 软件沙盒 IPA 产物库顶部概览条（第一行：标题与产物库操作）
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("IPA 产物库与构建历史 (\(records.count))")
                        .font(AppFont.pageTitle)
                    let vaultSize = FormatHelper.bytes(store.toolchainInfo.managedVaultSizeBytes)
                    Text("软件沙盒目录统一归档 · 当前占用 \(vaultSize) · 支持导出、直装与补传")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 10)

                HStack(spacing: 8) {
                    Button {
                        showPruneSheet = true
                    } label: {
                        Label("智能清理", systemImage: "sparkles.rectangle.stack")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.buildHistory.isEmpty)

                    Button {
                        store.openManagedVaultFolder()
                    } label: {
                        Label("产物目录", systemImage: "folder")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if !records.isEmpty {
                        Button("清空记录", role: .destructive) {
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

            // 第二行：多维筛选 + 搜索框（宽窄窗口均不拥挤）
            HStack(spacing: 10) {
                if project != nil && store.projects.count > 1 {
                    Picker("", selection: $scopeAllProjects) {
                        Text("当前工程").tag(false)
                        Text("全部工程").tag(true)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }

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

                Spacer(minLength: 8)

                TextField("搜索文件名、版本或分支...", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .frame(minWidth: 160, maxWidth: 230)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)

            Divider()

            if records.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "archivebox")
                        .font(.system(size: 34))
                        .foregroundStyle(.tertiary)
                    Text("暂无归档的 IPA 产物")
                        .font(.system(size: 15, weight: .semibold))
                    Text("打包完成后，规范命名的 IPA 会自动归档至软件专属沙盒目录，支持随时导出、查看日志或扫码分发。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(records) { record in
                            historyRowCard(record: record)
                        }
                    }
                    .padding(18)
                }
            }
        }
        .sheet(item: $inspectingLogRecord) { rec in
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("构建日志 · \(rec.ipaFileName)")
                        .font(.system(size: 15, weight: .bold))
                    Spacer()
                    Button("复制日志") {
                        ClipboardHelper.copy(rec.logSnippet)
                        store.showToast("已复制日志片段")
                    }
                    Button("关闭") { inspectingLogRecord = nil }
                        .keyboardShortcut(.cancelAction)
                }
                Divider()
                ScrollView {
                    Text(rec.logSnippet.isEmpty ? "无日志内容" : rec.logSnippet)
                        .font(.system(size: 11.5, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(10)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            }
            .padding(20)
            .frame(width: 720, height: 500)
        }
        .sheet(isPresented: Binding(
            get: { qrPreviewURL != nil },
            set: { if !$0 { qrPreviewURL = nil } }
        )) {
            if let link = qrPreviewURL {
                VStack(spacing: 14) {
                    Text("扫码安装测试包")
                        .font(.system(size: 16, weight: .bold))
                    QRCodeImageView(content: link, size: 190)
                    Text(link)
                        .font(.system(size: 11.5, design: .monospaced))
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
                    }
                }
                .padding(24)
                .frame(width: 340)
            }
        }
        .sheet(item: $installTarget) { target in
            DeviceInstallSheet(store: store, target: target)
        }
        .sheet(item: $redistributingRecord) { rec in
            redistributeSheet(record: rec)
        }
        .sheet(isPresented: $showPruneSheet) {
            VaultPruneSheet(store: store)
        }
        .confirmationDialog(
            scopeAllProjects || project == nil ? "确认清空全部工程的构建历史记录？" : "确认清空当前工程的构建历史记录？",
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button("确认清空记录（保留沙盒 IPA 文件）", role: .destructive) {
                if scopeAllProjects || project == nil {
                    store.clearAllHistory()
                } else {
                    store.clearHistoryForSelectedProject()
                }
                store.showToast("已清空历史记录列表")
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("该操作仅清空历史记录列表，不会删除已归档的 IPA 与 dSYM 文件；如需释放磁盘空间请使用「智能清理」。")
        }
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
        let fileExists = record.ipaPath.map { FileManager.default.fileExists(atPath: $0) } ?? false

        return SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    StatusPill(text: record.status.title, tint: statusTint)
                    Text(record.ipaPath != nil ? record.ipaFileName : "\(record.projectName) v\(record.version)")
                        .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    StatusPill(text: "v\(record.version) (\(record.buildNumber))", tint: .secondary)
                    StatusPill(text: record.packagingType.shortTitle, tint: .accentColor)
                    if !record.gitBranch.isEmpty {
                        StatusPill(text: record.gitBranch, icon: "arrow.triangle.branch", tint: .teal)
                    }
                    Spacer(minLength: 8)
                    Text(record.finishedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }

                HStack(spacing: 16) {
                    Label("体积：\(record.formattedFileSize)", systemImage: "internaldrive")
                    Label("耗时：\(record.formattedDuration)", systemImage: "timer")
                    Label("配置：\(record.scheme) / \(record.configuration)", systemImage: "hammer")
                    Spacer()
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

                if !record.changelog.isEmpty {
                    Text(record.changelog)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 7))
                }

                if let err = record.errorSummary, !err.isEmpty {
                    Text(err)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.red)
                        .lineLimit(3)
                }

                if !record.distributionOutcomes.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(record.distributionOutcomes) { out in
                            HStack(spacing: 4) {
                                Image(systemName: out.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(out.succeeded ? .green : .red)
                                Text(out.profileName)
                                if let link = out.downloadURL, !link.isEmpty {
                                    Button("复制链接") {
                                        ClipboardHelper.copy(link)
                                        store.showToast("已复制分发链接")
                                    }
                                    .buttonStyle(.link)
                                    Button {
                                        qrPreviewURL = link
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
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                }

                Divider()

                HStack(alignment: .center, spacing: 8) {
                    FlowLayout(spacing: 7) {
                        if let ipa = record.ipaPath, fileExists {
                            Button {
                                store.exportIPA(at: ipa)
                            } label: {
                                Label("导出 IPA", systemImage: "square.and.arrow.up")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)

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

                            if let dsym = record.dsymZipPath, FileManager.default.fileExists(atPath: dsym) {
                                Button {
                                    store.exportDSYM(at: dsym)
                                } label: {
                                    Label("导出 dSYM", systemImage: "doc.zipper")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }

                            Button {
                                store.inspectIPA(at: ipa)
                            } label: {
                                Label("体检", systemImage: "magnifyingglass.circle")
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

                        let hasCloudDist = record.primaryDownloadURL != nil
                            || record.distributionOutcomes.contains(where: { $0.platform == .testFlight && $0.succeeded })
                        Button {
                            Task { await store.resendBotNotifications(for: record) }
                        } label: {
                            Label("群通知", systemImage: "paperplane")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!hasCloudDist)
                        .help(hasCloudDist ? "重新推送带在线安装链接的群机器人卡片" : "该历史产物仅本地归档、暂无在线安装链接，请先点击「补传分发」")

                        Button {
                            inspectingLogRecord = record
                        } label: {
                            Label("日志", systemImage: "doc.plaintext")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    Spacer(minLength: 6)

                    Menu {
                        Button("仅移除历史记录") {
                            store.deleteHistoryRecord(id: record.id, deleteFile: false)
                        }
                        if fileExists {
                            Button("删除记录并清理 IPA / dSYM", role: .destructive) {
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

    private func prepareRedistribution(for record: BuildRecord) {
        redistChangelog = record.changelog
        let compatible = store.distributionProfiles.filter {
            $0.isEnabled && $0.isConfigured && $0.platform.compatibility(with: record.packagingType).compatible
        }
        selectedRedistID = compatible.first?.id
        if let proj = store.projects.first(where: { $0.id == record.projectID }) {
            selectedRedistBotIDs = Set(proj.selectedBotIDs)
        } else {
            selectedRedistBotIDs = []
        }
        redistributingRecord = record
    }

    private func redistributeSheet(record: BuildRecord) -> some View {
        let compatibleDists = store.distributionProfiles.filter {
            $0.isEnabled && $0.isConfigured && $0.platform.compatibility(with: record.packagingType).compatible
        }
        let configuredBots = store.botConfigs.filter { $0.isEnabled && $0.isConfigured }

        return VStack(alignment: .leading, spacing: 15) {
            VStack(alignment: .leading, spacing: 3) {
                Text("历史 IPA 一键补传分发")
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
                        Text("暂无与「\(record.packagingType.title)」兼容且已配置的分发渠道，请先前往「分发与机器人」添加并保存。")
                            .font(AppFont.secondary)
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                } else {
                    FlowLayout(spacing: 8) {
                        ForEach(compatibleDists) { dist in
                            let selected = selectedRedistID == dist.id
                            Button {
                                selectedRedistID = dist.id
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
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05))
                                )
                                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if !configuredBots.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("上传成功后同时通知群机器人（可选）")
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
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(selected ? Color.green.opacity(0.15) : Color.primary.opacity(0.05))
                                )
                                .foregroundStyle(selected ? Color.green : Color.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("本次分发更新说明")
                    .font(AppFont.bodySemibold)
                TextEditor(text: $redistChangelog)
                    .font(AppFont.body)
                    .frame(height: 76)
                    .padding(5)
                    .scrollContentBackground(.hidden)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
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
                            changelog: redistChangelog
                        )
                        if outcome.succeeded {
                            redistributingRecord = nil
                        }
                    }
                } label: {
                    Label(store.isRedistributing ? "正在上传..." : "立即上传分发", systemImage: "icloud.and.arrow.up.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedRedistID == nil || store.isRedistributing)
            }
        }
        .padding(22)
        .frame(width: 500)
    }
}
