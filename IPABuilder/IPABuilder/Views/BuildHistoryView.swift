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
    @State private var selectedRedistEmailIDs: Set<UUID> = []
    @State private var redistChangelog: String = ""
    @State private var reuploadingDSYMRecord: BuildRecord?
    @State private var selectedReuploadDSYMIDs: Set<UUID> = []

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

                AppGlassSearchField(placeholder: "搜索文件名、版本或分支...", text: $searchText)
                    .frame(minWidth: 180, maxWidth: 250)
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
                        .font(AppFont.sectionTitle)
                    Text("打包完成的 IPA 与 dSYM 将自动归档于此，支持导出、真机安装与补传分发。")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        BuildTrendChartsCard(
                            records: records,
                            accent: store.accentPalette.color,
                            secondaryAccent: store.accentPalette.secondaryGradientColor
                        )

                        ForEach(records) { record in
                            historyRowCard(record: record)
                        }
                    }
                    .padding(18)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            store.refreshHistoryFileAvailability()
        }
        .sheet(item: $inspectingLogRecord) { rec in
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("构建日志 · \(rec.ipaFileName)")
                        .font(AppFont.display(15, weight: .bold))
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
                        .font(AppFont.code(11.5))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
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
        }
        .sheet(isPresented: Binding(
            get: { qrPreviewURL != nil },
            set: { if !$0 { qrPreviewURL = nil } }
        )) {
            if let link = qrPreviewURL {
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
        .sheet(item: $reuploadingDSYMRecord) { rec in
            reuploadDSYMSheet(record: rec)
        }
        .sheet(isPresented: $showPruneSheet) {
            VaultPruneSheet(store: store)
        }
        .onAppear {
            store.refreshManagedVaultSize()
        }
        .confirmationDialog(
            scopeAllProjects || project == nil ? "选择清空全部工程构建历史的方式" : "选择清空当前工程构建历史的方式",
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            let scopeTargets = (scopeAllProjects || project == nil) ? store.buildHistory : store.historyForSelectedProject()
            let reclaimBytes = store.computeReclaimableBytes(for: scopeTargets)

            if reclaimBytes > 0 {
                Button("清空记录并彻底删除 IPA / dSYM（释放 \(FormatHelper.bytes(reclaimBytes))）", role: .destructive) {
                    if scopeAllProjects || project == nil {
                        store.clearAllHistory(deleteFiles: true)
                    } else {
                        store.clearHistoryForSelectedProject(deleteFiles: true)
                    }
                }
            }

            Button("仅清空历史记录（保留沙盒 IPA 文件）", role: reclaimBytes > 0 ? nil : .destructive) {
                if scopeAllProjects || project == nil {
                    store.clearAllHistory(deleteFiles: false)
                } else {
                    store.clearHistoryForSelectedProject(deleteFiles: false)
                }
            }

            Button("取消", role: .cancel) {}
        } message: {
            let scopeTargets = (scopeAllProjects || project == nil) ? store.buildHistory : store.historyForSelectedProject()
            let reclaimBytes = store.computeReclaimableBytes(for: scopeTargets)
            if reclaimBytes > 0 {
                Text("当前范围内共有 \(scopeTargets.count) 条记录，对应沙盒 IPA / dSYM 共占用 \(FormatHelper.bytes(reclaimBytes))。可选择彻底删除文件释放磁盘空间，或仅清除列表并保留沙盒产物。")
            } else {
                Text("当前范围内共有 \(scopeTargets.count) 条历史记录（无残留本地 IPA 文件），确认后将立即清空列表。")
            }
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
        let fileExists = store.fileAvailability.exists(atPath: record.ipaPath)

        return SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    StatusPill(text: record.status.title, tint: statusTint)
                    Text(record.ipaPath != nil ? record.ipaFileName : "\(record.projectName) v\(record.version)")
                        .font(AppFont.code(13, weight: .semibold))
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
                        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                }

                if !record.stageTimings.isEmpty {
                    BuildStageTimelineBar(timings: record.stageTimings, compact: true)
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

                            if let dsym = record.dsymZipPath, store.fileAvailability.exists(atPath: dsym) {
                                Button {
                                    store.exportDSYM(at: dsym)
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
                            .help("带入 IPA 深度重签工作台，5 秒更换证书与描述文件免重编")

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

                        let hasCloudDist = record.primaryDownloadURL != nil
                            || record.distributionOutcomes.contains(where: { $0.platform == .testFlight && $0.succeeded })
                        Button {
                            Task { await store.resendBotNotifications(for: record) }
                        } label: {
                            Label("重发通知", systemImage: "paperplane")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!hasCloudDist)
                        .help(hasCloudDist ? "重新推送带在线安装链接的群机器人卡片与发版邮件" : "该历史产物仅本地归档、暂无在线安装链接，请先点击「补传分发」")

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

    private func prepareRedistribution(for record: BuildRecord) {
        redistChangelog = record.changelog
        let compatible = store.distributionProfiles.filter {
            $0.isEnabled && $0.isConfigured && $0.platform.compatibility(with: record.packagingType).compatible
        }
        selectedRedistID = compatible.first?.id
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

            if !configuredBots.isEmpty && !compatibleDists.isEmpty {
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
                    Text("上传成功后同时发送发版邮件（可选）")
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
                TextEditor(text: $redistChangelog)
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
                    Label(store.isRedistributing ? "正在上传..." : "立即上传分发", systemImage: "icloud.and.arrow.up.fill")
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
                    Text("正在上传 dSYM 符号表，请稍候...")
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
                    Label(store.isReuploadingDSYM ? "正在上传..." : "立即补传 dSYM", systemImage: "arrow.up.doc.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedReuploadDSYMIDs.isEmpty || store.isReuploadingDSYM)
            }
        }
        .padding(22)
        .frame(width: 480)
    }
}
