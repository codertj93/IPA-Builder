import SwiftUI
import AppKit

struct BuildWorkbenchView: View {
    @Bindable var store: AppStore
    let project: IOSProjectRecord
    @Environment(\.colorScheme) private var colorScheme

    @State private var logFilterOnlyIssues = false
    @State private var logAutoScroll = true
    @State private var logSearchQuery = ""
    @State private var showAllSchemesInPicker = false
    @State private var showAdvancedOptions = false
    @State private var showSavePresetSheet = false
    @State private var newPresetName = ""
    @State private var installTarget: DeviceInstallTarget? = nil
    @State private var qrPreviewURL: String? = nil
    @State private var showBranchSwitcher = false
    @State private var highlightedErrorIndex: Int = -1
    @State private var scrollTargetLogID: UUID? = nil

    private var scan: ProjectScanResult? { project.lastScan }
    private var readiness: BuildReadinessReport { store.readinessReport(for: project) }
    private var availabilities: [PackagingTypeAvailability] { store.packagingAvailabilities(for: project) }
    private var currentTypeAvailability: PackagingTypeAvailability? {
        availabilities.first(where: { $0.type == project.selectedPackagingType })
    }

    private var nonTypeBlockers: [BuildReadinessItem] {
        readiness.blockers.filter { !$0.id.hasPrefix("packaging-type-") }
    }

    /// 严格按当前工程隔离右侧构建进度、结果卡片与实时日志，防止多工程切换时把工程 A 的产物/报错错显在工程 B 下
    private var isBuildContextForCurrentProject: Bool {
        if store.isBuilding {
            return store.activeBuildProjectID == project.id
        }
        if let lastID = store.lastBuildProjectID {
            return lastID == project.id
        }
        if let recID = store.latestBuildRecord?.projectID {
            return recID == project.id
        }
        return true
    }

    private var scopedBuildStatus: BuildStatus {
        isBuildContextForCurrentProject ? store.buildStatus : .idle
    }

    private var isOtherProjectBuilding: Bool {
        store.isBuilding && store.activeBuildProjectID != nil && store.activeBuildProjectID != project.id
    }

    var body: some View {
        HSplitView {
            // Left: 四步有序配置工作流 + 独立不穿透吸底毛玻璃发版控制坞
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        // v1.2.0 双模式工作台切换栏（新手 3 步向导 ↔ 专家全参数配方）
                        HStack(spacing: 10) {
                            Picker("", selection: Binding(
                                get: { project.workbenchMode },
                                set: { mode in store.updateProject(project.id) { $0.workbenchMode = mode } }
                            )) {
                                ForEach(BuildWorkbenchMode.allCases) { mode in
                                    Label(mode.title, systemImage: mode.iconName).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .fixedSize()

                            Spacer(minLength: 4)

                            if project.environmentTag != .none {
                                StatusPill(text: project.environmentTag.shortBadge, tint: project.environmentTag.swiftUIColor)
                            }
                        }

                        if project.workbenchMode == .wizard {
                            BuildWizardView(
                                store: store,
                                project: project,
                                readiness: readiness,
                                availabilities: availabilities
                            )
                        } else {
                            compactGitAndPresetsCard

                            if !nonTypeBlockers.isEmpty {
                                readinessBlockedBanner
                            }

                            packagingTypeSelectorCard
                            coreBuildAndSigningCard
                            distributionAndBotCard
                            changelogAndAdvancedCard
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .clipped()

                leftLaunchDock
            }
            .frame(minWidth: 400, idealWidth: 452)

            // Right: 构建流水线遥测 + 专业实时日志控制台
            VStack(spacing: 14) {
                pipelineProgressCard
                logConsoleCard
            }
            .padding(16)
            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(isPresented: $store.showReadinessBlockerSheet) {
            readinessBlockerSheet
        }
        .sheet(isPresented: $showSavePresetSheet) {
            savePresetSheet
        }
        .sheet(item: $installTarget) { target in
            DeviceInstallSheet(store: store, target: target)
        }
        .sheet(isPresented: $showBranchSwitcher) {
            GitBranchSwitcherSheet(store: store, project: project)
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
    }

    // MARK: - Compact Git Branch & Quick Presets Control Strip

    private var compactGitAndPresetsCard: some View {
        SurfaceCard(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                if let git = scan?.gitInfo, git.isGitRepo {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.triangle.branch")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                            Text(git.currentBranch.isEmpty ? "Git 仓库" : git.currentBranch)
                                .font(AppFont.bodySemibold)
                                .lineLimit(1)
                                .truncationMode(.middle)

                            if !git.hasOngoingGitOperation && git.behindCount == 0 && !git.hasUncommittedChanges {
                                StatusPill(text: "干净", icon: "checkmark.circle.fill", tint: .green)
                            }
                            Spacer(minLength: 4)

                            HStack(spacing: 5) {
                                Button {
                                    showBranchSwitcher = true
                                } label: {
                                    Label("切换分支", systemImage: "arrow.left.arrow.right")
                                        .font(AppFont.caption)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(store.isBuilding && store.activeBuildProjectID == project.id)

                                Button {
                                    Task { _ = await store.refreshGitStatus(for: project.id, fetchRemote: true) }
                                } label: {
                                    if store.isOperatingGit {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Image(systemName: "arrow.triangle.2.circlepath")
                                            .font(.system(size: 11.5))
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(store.isOperatingGit)
                                .help("检查远程最新提交 (git fetch)")
                            }
                            .fixedSize()
                        }

                        if git.hasOngoingGitOperation || git.behindCount > 0 || git.hasUncommittedChanges || git.aheadCount > 0 {
                            FlowLayout(spacing: 6) {
                                if git.hasOngoingGitOperation {
                                    StatusPill(text: "Merge / Rebase 中间态", icon: "exclamationmark.octagon.fill", tint: .red)
                                }
                                if git.behindCount > 0 {
                                    StatusPill(text: "远端有 \(git.behindCount) 个未拉取提交", icon: "arrow.down.circle.fill", tint: .red)
                                }
                                if git.hasUncommittedChanges {
                                    StatusPill(text: "\(git.modifiedFileCount) 处未提交代码", icon: "pencil.circle.fill", tint: .orange)
                                }
                                if git.aheadCount > 0 {
                                    StatusPill(text: "领先 \(git.aheadCount) 提交", icon: "arrow.up.circle", tint: .teal)
                                }
                            }
                        }

                        if git.behindCount > 0 {
                            HStack(spacing: 8) {
                                Text(git.hasUncommittedChanges
                                     ? "存在本地未提交修改，请先提交或暂存后再拉取远端最新代码。"
                                     : "建议先拉取远端最新代码后再开始打包。")
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if !git.hasUncommittedChanges && !git.hasOngoingGitOperation {
                                    Button {
                                        Task { _ = await store.pullLatestGit(for: project.id) }
                                    } label: {
                                        Label("拉取最新", systemImage: "arrow.down.to.line")
                                            .font(AppFont.caption)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                    .disabled(store.isOperatingGit || store.isBuilding)
                                }
                            }
                        }
                    }

                    Divider()
                }

                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Label("快捷方案", systemImage: "bookmark.fill")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            newPresetName = "\(project.selectedPackagingType.shortTitle) · \(project.selectedConfiguration)"
                            showSavePresetSheet = true
                        } label: {
                            Label("存为方案", systemImage: "plus")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if project.presets.isEmpty {
                        Text("可将当前「类型 + 签名 + 分发」存为一键方案，下次直接切换。")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.tertiary)
                    } else {
                        FlowLayout(spacing: 6) {
                            ForEach(project.presets) { preset in
                                HStack(spacing: 5) {
                                    Button {
                                        store.applyPreset(preset, for: project.id)
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: preset.packagingType.iconName)
                                                .font(.system(size: 10.5))
                                            Text(preset.name)
                                                .font(AppFont.caption)
                                        }
                                        .foregroundStyle(Color.accentColor)
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        store.deletePreset(id: preset.id, for: project.id)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help("删除此方案")
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.accentColor.opacity(0.11), in: Capsule())
                            }
                        }
                    }
                }
            }
        }
    }

    private var savePresetSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("保存当前配置为快捷方案")
                .font(AppFont.pageTitle)
            Text("保存当前「\(project.selectedPackagingType.title) · \(project.selectedConfiguration)」的签名、分发与通知配置，下次一键切换。")
                .font(AppFont.secondary)
                .foregroundStyle(.secondary)

            TextField("例如：日常测试包 / TestFlight 提审包", text: $newPresetName)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button("取消") { showSavePresetSheet = false }
                    .keyboardShortcut(.cancelAction)
                Button("保存方案") {
                    store.saveCurrentConfigAsPreset(name: newPresetName, for: project.id)
                    showSavePresetSheet = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 400)
    }

    // MARK: - Pre-Flight Blocked Banner

    private var readinessBlockedBanner: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.shield.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.red)
                    Text("暂不可打包（\(nonTypeBlockers.count) 项阻断）")
                        .font(AppFont.bodySemibold)
                        .foregroundStyle(.red)
                        .lineLimit(1)
                    Spacer()
                    Button("查看详情") {
                        store.showReadinessBlockerSheet = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                ForEach(nonTypeBlockers) { item in
                    HStack(alignment: .top, spacing: 8) {
                        Text("• \(item.title)：\(item.detail)")
                            .font(AppFont.secondary)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 6)
                        if let action = item.quickAction {
                            Button(quickActionTitle(action)) {
                                store.performQuickAction(action, for: project.id)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(store.repairingProjectIDs.contains(project.id))
                        }
                    }
                }
            }
        }
    }

    /// 统一四步编号标题头（1 -> 2 -> 3 -> 4 清晰视觉引导，杜绝跳号与层次扁平）
    private func stepSectionHeader<Trailing: View>(
        step: Int,
        title: String,
        subtitle: String,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) -> some View {
        HStack(alignment: .center, spacing: 11) {
            OriginalVectorBadge(
                gradientColors: [store.accentPalette.color, store.accentPalette.secondaryGradientColor],
                size: 26
            ) {
                Text("\(step)")
                    .font(AppFont.display(13, weight: .bold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(AppFont.sectionTitle)
                Text(subtitle)
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            trailing()
        }
    }

    /// 左侧吸底发版控制坞：始终停靠在配置区底部，实时预览产物名并提供「批量队列 / 查看阻断 / 开始打包」统一主入口
    private var leftLaunchDock: some View {
        let canLaunchBuild = scan != nil && readiness.canBuild && (currentTypeAvailability?.canPackage ?? false)
        let activeDist = store.effectiveSelectedDistribution(for: project)
        let distLabel = activeDist?.name ?? "仅本地打包"

        return VStack(alignment: .leading, spacing: 9) {
            if let scan {
                let previewName = project.namingRule.resolveFileName(
                    appName: scan.projectName,
                    version: scan.marketingVersion,
                    build: scan.buildNumber,
                    branch: scan.gitInfo.currentBranch,
                    packType: project.selectedPackagingType
                )
                HStack(spacing: 6) {
                    Image(systemName: "shippingbox")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(store.accentPalette.color)
                    Text(previewName)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 6)
                    Text("\(project.selectedConfiguration) · \(distLabel)")
                        .font(AppFont.ui(11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            HStack(spacing: 8) {
                Button {
                    if store.isBuilding {
                        store.enqueueBuild(projectID: project.id, autoStart: false)
                    } else {
                        store.showBuildQueueSheet = true
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: store.isBuilding ? "text.badge.plus" : "square.stack.3d.down.right")
                            .font(.system(size: 12, weight: .medium))
                        Text(store.isBuilding ? "排入队列" : (store.pendingQueueCount > 0 ? "队列 (\(store.pendingQueueCount))" : "批量队列"))
                            .font(AppFont.caption)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(store.isBuilding && !canLaunchBuild)
                .fixedSize()
                .help(store.isBuilding ? "将当前配置排入后台等待队列" : "打开多任务批量打包队列编排 (⌘⇧Q)")

                if !canLaunchBuild && !store.isBuilding && !readiness.blockers.isEmpty {
                    Button {
                        store.showReadinessBlockerSheet = true
                    } label: {
                        Label("阻断 (\(readiness.blockers.count))", systemImage: "exclamationmark.triangle.fill")
                            .font(AppFont.caption)
                    }
                    .buttonStyle(.bordered)
                    .tint(.orange)
                    .controlSize(.large)
                    .fixedSize()
                    .help("查看当前阻止打包的原因与一键修复建议")
                }

                Spacer(minLength: 4)

                if store.isBuilding {
                    Button(role: .destructive) {
                        store.cancelActiveBuild()
                    } label: {
                        Label("中止打包", systemImage: "stop.circle.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                            .padding(.horizontal, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.large)
                    .fixedSize()
                } else {
                    Button {
                        store.requestStartBuild(for: project.id)
                    } label: {
                        if store.isCheckingPreBuildGit {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.mini)
                                Text("检查代码状态...")
                                    .font(.system(size: 13.5, weight: .semibold))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                        } else {
                            Label(canLaunchBuild ? "开始打包" : "暂不可打包", systemImage: canLaunchBuild ? "play.fill" : "exclamationmark.shield")
                                .font(.system(size: 13.5, weight: .semibold))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                        }
                    }
                    .buttonStyle(TactilePrimaryButtonStyle(accent: store.accentPalette.color))
                    .fixedSize()
                    .disabled(!canLaunchBuild || store.isCheckingPreBuildGit)
                    .help(canLaunchBuild ? "开始编译打包（自动检查未提交与未拉取代码 · ⌘B）" : (readiness.blockers.first?.detail ?? "请先解决上方阻断项"))
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background {
            if store.backdropStyle.usesGlassSurface {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial)
                    if colorScheme == .dark {
                        Rectangle().fill(Color(nsColor: .controlBackgroundColor).opacity(0.32))
                    } else {
                        Rectangle().fill(Color.white.opacity(0.58))
                    }
                }
            } else {
                Rectangle().fill(.bar)
            }
        }
        .overlay(alignment: .top) {
            Divider()
        }
    }

    // MARK: - Step 1: Packaging Type Selector（提前校验可用性，不支持类型明确标识与拦截提示）

    private var packagingTypeSelectorCard: some View {
        SurfaceCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                stepSectionHeader(
                    step: 1,
                    title: "选择打包类型",
                    subtitle: "按本机签名能力实时校验，联动过滤可用分发渠道"
                )

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(availabilities) { item in
                        packagingTypeCard(item: item)
                    }
                }

                // 若当前选中的打包类型不支持，直接在卡片下方展示清晰原因与一键切回/修复操作（同时右侧打包按钮已严格禁用）
                if let current = currentTypeAvailability, !current.canPackage {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("当前无法执行「\(current.type.title)」打包")
                                    .font(AppFont.bodySemibold)
                                    .foregroundStyle(.orange)
                                Text(current.blockingReason ?? current.statusHint)
                                    .font(AppFont.secondary)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                        }

                        FlowLayout(spacing: 8) {
                            if let fallback = availabilities.first(where: \.canPackage) {
                                Button {
                                    store.updatePackagingType(for: project.id, to: fallback.type)
                                } label: {
                                    Label("切回可用的 \(fallback.type.title)", systemImage: "arrow.uturn.backward.circle.fill")
                                        .font(AppFont.caption)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }

                            Button {
                                store.importProvisioningProfile(for: project.id)
                            } label: {
                                Label("导入 .mobileprovision", systemImage: "square.and.arrow.down")
                                    .font(AppFont.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            if project.signingMode != .manual {
                                Button {
                                    store.updateSigningMode(for: project.id, to: .manual)
                                } label: {
                                    Label("切换为手动签名", systemImage: "checkmark.seal")
                                        .font(AppFont.caption)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                    .padding(12)
                    .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                            .strokeBorder(Color.orange.opacity(0.24), lineWidth: AppStroke.hairline)
                    )
                }
            }
        }
    }

    // MARK: - Core Build & Signing Settings

    private func packagingTypeCard(item: PackagingTypeAvailability) -> some View {
        // 严格单选：界面中永远只有唯一一张被选中的打包类型卡片，绝不出现双框冲突
        let isSelected = project.selectedPackagingType == item.type
        let isSupported = item.canPackage
        let cardAccent: Color = isSupported ? store.accentPalette.color : .orange

        return Button {
            store.updatePackagingType(for: project.id, to: item.type)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    StudioPackagingBadge(
                        type: item.type,
                        size: 28,
                        isSelected: isSelected,
                        isAvailable: isSupported
                    )
                    .fixedSize()
                    Spacer(minLength: 4)
                    if isSupported {
                        Text(item.hasMatchingProfile ? "已匹配" : "自动托管")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.green)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.14), in: Capsule())
                    } else {
                        HStack(spacing: 3) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 9, weight: .semibold))
                            Text("不可用")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                    }
                }

                Text(item.type.title)
                    .font(AppFont.display(13.5, weight: .semibold))
                    .foregroundStyle(isSupported || isSelected ? .primary : .secondary)
                    .lineLimit(1)

                Text(item.statusHint)
                    .font(AppFont.captionRegular)
                    .foregroundStyle(isSupported ? Color.secondary : Color.orange.opacity(0.9))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(11)
            .frame(maxWidth: .infinity, minHeight: 86, alignment: .topLeading)
            .background(
                ElevatedInnerWellBackground(
                    cornerRadius: AppRadius.innerCard,
                    isSelected: isSelected,
                    accent: cardAccent
                )
            )
            .interactiveGlassBorder(
                isSelected: isSelected,
                cornerRadius: AppRadius.innerCard,
                accent: cardAccent,
                secondaryAccent: isSupported ? store.accentPalette.secondaryGradientColor : .orange.opacity(0.65)
            )
            .opacity(isSupported || isSelected ? 1.0 : 0.65)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var coreBuildAndSigningCard: some View {
        let schemes = showAllSchemesInPicker ? (scan?.allSchemes ?? []) : (scan?.primarySchemes ?? [])
        let effectiveSchemes = schemes.isEmpty ? [project.selectedScheme] : schemes
        let hasExtraPodSchemes = (scan?.allSchemes.count ?? 0) > (scan?.primarySchemes.count ?? 0)
        let configs = scan?.configurations ?? ["Debug", "Release"]
        let accentFg = store.accentPalette.readableForeground(for: colorScheme)

        return SurfaceCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                stepSectionHeader(
                    step: 2,
                    title: "编译与签名配置",
                    subtitle: "选择目标 Scheme、构建配置与签名方式"
                ) {
                    if hasExtraPodSchemes {
                        Button {
                            withAnimation(.snappy(duration: 0.16, extraBounce: 0)) {
                                showAllSchemesInPicker.toggle()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: showAllSchemesInPicker ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("含 Pods")
                                    .font(AppFont.ui(11.5, weight: .medium))
                            }
                            .foregroundStyle(showAllSchemesInPicker ? accentFg : Color.secondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(showAllSchemesInPicker
                                          ? accentFg.opacity(colorScheme == .dark ? 0.16 : 0.12)
                                          : Color.primary.opacity(0.05))
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(
                                        showAllSchemesInPicker ? accentFg.opacity(0.38) : Color.primary.opacity(0.10),
                                        lineWidth: AppStroke.hairline
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                        .help("展开或隐藏 CocoaPods 依赖库生成的 Scheme（通常仅需主工程 Scheme）")
                    }
                }

                Divider()

                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 11) {
                    GridRow {
                        Text("Scheme")
                            .font(AppFont.body)
                            .foregroundStyle(.secondary)
                            .frame(width: 72, alignment: .leading)
                        GlassMenuPicker(
                            items: effectiveSchemes,
                            selection: Binding(
                                get: { project.selectedScheme },
                                set: { newVal in store.updateScheme(for: project.id, to: newVal) }
                            ),
                            title: { $0 },
                            placeholder: "选择目标 Scheme"
                        )
                    }

                    GridRow {
                        Text("配置环境")
                            .font(AppFont.body)
                            .foregroundStyle(.secondary)
                            .frame(width: 72, alignment: .leading)
                        if configs.count <= 3 {
                            GlassSegmentedControl(
                                items: configs,
                                selection: Binding(
                                    get: { project.selectedConfiguration },
                                    set: { newVal in store.updateConfiguration(for: project.id, to: newVal) }
                                ),
                                title: { $0 }
                            )
                        } else {
                            GlassMenuPicker(
                                items: configs,
                                selection: Binding(
                                    get: { project.selectedConfiguration },
                                    set: { newVal in store.updateConfiguration(for: project.id, to: newVal) }
                                ),
                                title: { $0 },
                                placeholder: "选择配置环境"
                            )
                        }
                    }

                    GridRow {
                        Text("签名方式")
                            .font(AppFont.body)
                            .foregroundStyle(.secondary)
                            .frame(width: 72, alignment: .leading)
                        GlassSegmentedControl(
                            items: SigningMode.allCases,
                            selection: Binding(
                                get: { project.signingMode },
                                set: { newVal in store.updateSigningMode(for: project.id, to: newVal) }
                            ),
                            title: { $0.shortTitle }
                        )
                    }
                }

                if let scan {
                    HStack(spacing: 6) {
                        if store.isRefreshingBuildContext {
                            ProgressView().controlSize(.mini)
                            Text("正在同步当前 Scheme/配置下的 Bundle ID 与签名上下文...")
                                .font(AppFont.captionRegular)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else {
                            Image(systemName: "scope")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            let extNote = scan.extensionTargets.isEmpty ? "" : " · 含 \(scan.extensionTargets.count) 个扩展"
                            let idText = scan.bundleIdentifier.isEmpty ? "未读取 Bundle ID" : scan.bundleIdentifier
                            Text("当前生效：\(idText) · v\(scan.marketingVersion) (\(scan.buildNumber))\(extNote)")
                                .font(AppFont.monoSmall)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6.5)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.07), lineWidth: AppStroke.hairline)
                    )
                }

                if project.signingMode == .manual {
                    VStack(alignment: .leading, spacing: 10) {
                        let needsDistCert = project.selectedPackagingType != .development
                        let certs = (scan?.signingIdentities ?? []).sorted { lhs, rhs in
                            let lMatch = lhs.isDistribution == needsDistCert
                            let rMatch = rhs.isDistribution == needsDistCert
                            if lMatch != rMatch { return lMatch }
                            return lhs.name < rhs.name
                        }
                        HStack {
                            Text("签名证书")
                                .font(AppFont.secondary)
                                .foregroundStyle(.secondary)
                                .frame(width: 88, alignment: .leading)
                            if certs.isEmpty {
                                Text("本机钥匙串未检测到有效证书（请先导入 .p12）")
                                    .font(AppFont.secondary)
                                    .foregroundStyle(.red)
                            } else {
                                Picker("", selection: Binding(
                                    get: { project.manualSigningIdentityName },
                                    set: { val in store.updateProject(project.id) { $0.manualSigningIdentityName = val } }
                                )) {
                                    Text("请选择本地签名证书...").tag("")
                                    ForEach(certs) { cert in
                                        let prefix = (cert.isDistribution == needsDistCert) ? "✓ " : "[类型不匹配] "
                                        Text("\(prefix)\(cert.name)").tag(cert.name)
                                    }
                                }
                                .labelsHidden()
                            }
                        }

                        let targetProfType = project.selectedPackagingType.matchingProfileType
                        let profiles = (scan?.allLocalProfiles ?? []).sorted { lhs, rhs in
                            let lScore = (!lhs.isExpired && lhs.profileType == targetProfType ? 2 : 0)
                                + (lhs.matches(bundleIdentifier: scan?.bundleIdentifier ?? "") ? 1 : 0)
                            let rScore = (!rhs.isExpired && rhs.profileType == targetProfType ? 2 : 0)
                                + (rhs.matches(bundleIdentifier: scan?.bundleIdentifier ?? "") ? 1 : 0)
                            if lScore != rScore { return lScore > rScore }
                            return lhs.name < rhs.name
                        }
                        HStack {
                            Text("描述文件")
                                .font(AppFont.secondary)
                                .foregroundStyle(.secondary)
                                .frame(width: 88, alignment: .leading)
                            Picker("", selection: Binding(
                                get: { project.manualProfileUUID },
                                set: { val in store.updateProject(project.id) { $0.manualProfileUUID = val } }
                            )) {
                                Text("请选择 \(targetProfType.rawValue) 描述文件...").tag("")
                                ForEach(profiles) { prof in
                                    let tag: String = {
                                        if prof.isExpired { return "[已过期] " }
                                        if prof.profileType != targetProfType { return "[\(prof.profileType.rawValue)·不匹配] " }
                                        if prof.matches(bundleIdentifier: scan?.bundleIdentifier ?? "") { return "✓ " }
                                        return "[其他AppID] "
                                    }()
                                    Text("\(tag)\(prof.name) (\(prof.profileType.rawValue))").tag(prof.uuid)
                                }
                            }
                            .labelsHidden()

                            Button {
                                store.importProvisioningProfile(for: project.id)
                            } label: {
                                Label("导入", systemImage: "square.and.arrow.down")
                                    .font(AppFont.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        if let selectedProf = profiles.first(where: { $0.uuid == project.manualProfileUUID }) {
                            FlowLayout(spacing: 6) {
                                StatusPill(text: selectedProf.profileType.rawValue, tint: .accentColor)
                                StatusPill(text: "Team: \(selectedProf.teamID)", tint: .secondary)
                                if let days = selectedProf.daysUntilExpiration {
                                    StatusPill(
                                        text: selectedProf.isExpired ? "已过期" : "剩 \(days) 天",
                                        tint: selectedProf.isExpired ? .red : (days <= 14 ? .orange : .green)
                                    )
                                }
                            }
                            .padding(.leading, 92)
                        }

                        if let scan, !scan.extensionTargets.isEmpty {
                            extensionManualSigningSection(
                                extensions: scan.extensionTargets,
                                allProfiles: scan.allLocalProfiles,
                                targetProfType: targetProfType
                            )
                        }
                    }
                    .padding(11)
                    .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.18), lineWidth: AppStroke.hairline)
                    )
                }
            }
        }
    }

    private func extensionManualSigningSection(
        extensions: [AppExtensionTargetInfo],
        allProfiles: [ProvisioningProfileInfo],
        targetProfType: ProvisioningProfileType
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider().padding(.vertical, 2)
            HStack(spacing: 6) {
                Image(systemName: "puzzlepiece.extension.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.blue)
                Text("扩展 Target 描述文件 (\(extensions.count))")
                    .font(AppFont.caption)
                    .foregroundStyle(.secondary)
            }

            ForEach(extensions) { ext in
                let sortedExtProfiles = allProfiles.sorted { lhs, rhs in
                    let lScore = (!lhs.isExpired && lhs.profileType == targetProfType ? 2 : 0)
                        + (lhs.matches(bundleIdentifier: ext.bundleIdentifier) ? 2 : 0)
                    let rScore = (!rhs.isExpired && rhs.profileType == targetProfType ? 2 : 0)
                        + (rhs.matches(bundleIdentifier: ext.bundleIdentifier) ? 2 : 0)
                    if lScore != rScore { return lScore > rScore }
                    return lhs.name < rhs.name
                }
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(ext.name)
                            .font(AppFont.caption)
                            .lineLimit(1)
                        Text(ext.bundleIdentifier)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .frame(width: 120, alignment: .leading)

                    Picker("", selection: Binding(
                        get: { project.extensionManualProfileUUIDs[ext.bundleIdentifier] ?? "" },
                        set: { val in
                            store.updateProject(project.id) { p in
                                if val.isEmpty {
                                    p.extensionManualProfileUUIDs.removeValue(forKey: ext.bundleIdentifier)
                                } else {
                                    p.extensionManualProfileUUIDs[ext.bundleIdentifier] = val
                                }
                            }
                        }
                    )) {
                        Text("未指定扩展描述文件...").tag("")
                        ForEach(sortedExtProfiles) { prof in
                            let prefix: String = {
                                if prof.isExpired { return "[已过期] " }
                                if prof.profileType != targetProfType { return "[\(prof.profileType.rawValue)] " }
                                if prof.matches(bundleIdentifier: ext.bundleIdentifier) { return "✓ " }
                                return "[其他AppID] "
                            }()
                            Text("\(prefix)\(prof.name)").tag(prof.uuid)
                        }
                    }
                    .labelsHidden()
                }
            }
        }
    }

    // MARK: - Single-Select Distribution (Strictly Filtered by Packaging Type) & Multi-Select Group Bots

    private var distributionAndBotCard: some View {
        let packType = project.selectedPackagingType
        let typeAvailable = currentTypeAvailability?.canPackage ?? false
        let compatibleProfiles = store.compatibleDistributions(for: packType)
        let configuredCompatibleProfiles = compatibleProfiles.filter(\.isConfigured)
        let activeDist = store.effectiveSelectedDistribution(for: project)
        let isLocalOnly = activeDist == nil

        let sectionTitle = "分发与通知（可选）"
        let sectionSubtitle = "默认仅本地打包，按需单选云端上传并联动群机器人或邮件通知"

        return SurfaceCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                stepSectionHeader(
                    step: 3,
                    title: sectionTitle,
                    subtitle: sectionSubtitle
                ) {
                    Button("管理配置") {
                        store.navigate(to: .distribute)
                    }
                    .buttonStyle(.link)
                    .font(AppFont.caption)
                }

                Divider()

                if !typeAvailable {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(.orange)
                        Text("「\(packType.title)」当前不可用，请先在上方切换打包类型或完善签名。")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.secondary)
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                            .strokeBorder(Color.orange.opacity(0.22), lineWidth: AppStroke.hairline)
                    )
                }

                // 单选分发目标（始终提供「仅本地打包（不上传）」，云端分发完全取决于是否配置了与当前打包类型兼容的分发项）
                VStack(alignment: .leading, spacing: 8) {
                    Text(packType == .testFlight ? "上传通道（单选）" : "分发方式（单选）")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)

                    FlowLayout(spacing: 8) {
                        // 选项 0：始终可选的「仅本地打包（不上传）」
                        Button {
                            store.selectDistribution(nil, for: project.id)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: isLocalOnly ? "largecircle.fill.circle" : "circle")
                                    .font(.system(size: 12.5))
                                Text("仅本地打包（不上传）")
                                    .font(AppFont.bodyMedium)
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(
                                ElevatedInnerWellBackground(
                                    cornerRadius: AppRadius.control,
                                    isSelected: isLocalOnly,
                                    accent: store.accentPalette.color
                                )
                            )
                            .interactiveGlassBorder(
                                isSelected: isLocalOnly,
                                cornerRadius: AppRadius.control,
                                accent: store.accentPalette.color,
                                secondaryAccent: store.accentPalette.secondaryGradientColor
                            )
                            .foregroundStyle(isLocalOnly ? Color.accentColor : Color.primary)
                        }
                        .buttonStyle(.plain)

                        // 仅渲染与当前打包类型严格兼容且已添加的分发渠道
                        ForEach(compatibleProfiles) { profile in
                            let isSelected = activeDist?.id == profile.id
                            let selectable = profile.isConfigured

                            Button {
                                store.selectDistribution(profile.id, for: project.id)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: !selectable ? "exclamationmark.circle" : (isSelected ? "largecircle.fill.circle" : "circle"))
                                        .font(.system(size: 12.5))
                                    DistributionPlatformBadge(platform: profile.platform, size: 18)
                                    Text(profile.name)
                                        .font(AppFont.bodyMedium)
                                    if !selectable {
                                        Text("待完善")
                                            .font(.system(size: 11))
                                            .foregroundStyle(.orange)
                                    }
                                }
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(
                                    ElevatedInnerWellBackground(
                                        cornerRadius: AppRadius.control,
                                        isSelected: isSelected,
                                        accent: store.accentPalette.color
                                    )
                                )
                                .interactiveGlassBorder(
                                    isSelected: isSelected,
                                    cornerRadius: AppRadius.control,
                                    accent: store.accentPalette.color,
                                    secondaryAccent: store.accentPalette.secondaryGradientColor
                                )
                                .foregroundStyle(isSelected ? Color.accentColor : (selectable ? Color.primary : Color.secondary))
                            }
                            .buttonStyle(.plain)
                            .opacity(selectable ? 1.0 : 0.72)
                            .help(profile.configurationWarning ?? "打包完成后自动上传至 \(profile.name)")
                        }
                    }

                    // 未配置任何可用的兼容云端分发项时，明确说明本次仅支持本地打包，并提供非阻断的一键配置入口
                    if configuredCompatibleProfiles.isEmpty {
                        HStack(spacing: 8) {
                            Text(compatibleProfiles.isEmpty
                                 ? (packType == .testFlight
                                    ? "未配置 TestFlight 上传通道，无法自动上传（不影响本地打 App Store 包）。"
                                    : "未配置蒲公英 / fir.im 等分发项，无法自动上传（不影响本地打 \(packType.shortTitle) 包）。")
                                 : "已添加的兼容分发项参数尚未完善，完善保存后即可启用自动上传。")
                                .font(AppFont.captionRegular)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                store.navigateToConfigureDistribution(for: packType)
                            } label: {
                                Text(packType == .testFlight ? "去配置 TestFlight →" : "去配置分发项 →")
                                    .font(AppFont.caption)
                            }
                            .buttonStyle(.link)
                            .fixedSize()
                        }
                        .padding(.top, 2)
                    } else if packType == .development && activeDist != nil {
                        Text("提示：Development 签名包仅允许描述文件白名单内的开发设备安装，面向多位测试同学分发建议使用 Ad-Hoc。")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.secondary)
                    }
                }
                .opacity(typeAvailable ? 1.0 : 0.6)

                // 群机器人与邮件通知（强依赖云端分发渠道：推送的是在线安装链接而非 .ipa 文件）
                if !store.botConfigs.isEmpty || !store.emailConfigs.isEmpty {
                    Divider()
                    let notifyAvailable = activeDist != nil
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Text(notifyAvailable
                                 ? "发版通知触达（将附带「\(activeDist?.name ?? "")」在线安装链接，可多选）"
                                 : "发版通知触达（需先选择上方云端分发渠道）")
                                .font(AppFont.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if !notifyAvailable {
                                StatusPill(text: "仅本地打包时不通知", icon: "lock.fill", tint: .secondary)
                            }
                        }

                        if !notifyAvailable {
                            Text("选择上方云端分发渠道后，可多选发送带安装链接与二维码的群消息或邮件。")
                                .font(AppFont.captionRegular)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        if !store.botConfigs.filter(\.isEnabled).isEmpty {
                            FlowLayout(spacing: 8) {
                                ForEach(store.botConfigs.filter(\.isEnabled)) { bot in
                                    let selected = project.selectedBotIDs.contains(bot.id)
                                    let interactive = notifyAvailable && bot.isConfigured
                                    Button {
                                        store.updateProject(project.id) { proj in
                                            if selected {
                                                proj.selectedBotIDs.removeAll { $0 == bot.id }
                                            } else {
                                                proj.selectedBotIDs.append(bot.id)
                                            }
                                        }
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: !notifyAvailable ? "lock" : (selected ? "checkmark.square.fill" : "square"))
                                                .font(.system(size: 12))
                                            BotPlatformBadge(platform: bot.platform, size: 17)
                                            Text(bot.name)
                                                .font(AppFont.bodyMedium)
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .fill(interactive && selected ? Color.green.opacity(0.15) : Color.primary.opacity(0.05))
                                        )
                                        .foregroundStyle(interactive && selected ? Color.green : (interactive ? Color.primary : Color.secondary))
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(!interactive)
                                    .opacity(interactive ? 1.0 : 0.5)
                                    .help(notifyAvailable ? (bot.isConfigured ? "上传完成后自动通知「\(bot.name)」" : "请先完善该机器人 Webhook URL") : "请先在上方选择云端分发渠道后再启用群机器人通知")
                                }
                            }
                        }

                        if !store.emailConfigs.filter(\.isEnabled).isEmpty {
                            FlowLayout(spacing: 8) {
                                ForEach(store.emailConfigs.filter(\.isEnabled)) { email in
                                    let selected = project.selectedEmailIDs.contains(email.id)
                                    let interactive = notifyAvailable && email.isConfigured
                                    Button {
                                        store.updateProject(project.id) { proj in
                                            if selected {
                                                proj.selectedEmailIDs.removeAll { $0 == email.id }
                                            } else {
                                                proj.selectedEmailIDs.append(email.id)
                                            }
                                        }
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: !notifyAvailable ? "lock" : (selected ? "checkmark.square.fill" : "square"))
                                                .font(.system(size: 12))
                                            EmailProviderBadge(provider: email.provider, size: 17)
                                            Text(email.name)
                                                .font(AppFont.bodyMedium)
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .fill(interactive && selected ? Color.blue.opacity(0.15) : Color.primary.opacity(0.05))
                                        )
                                        .foregroundStyle(interactive && selected ? Color.blue : (interactive ? Color.primary : Color.secondary))
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(!interactive)
                                    .opacity(interactive ? 1.0 : 0.5)
                                    .help(notifyAvailable ? (email.isConfigured ? "上传完成后发送发版邮件至 \(email.parsedRecipients.count) 位收件人" : (email.configurationWarning ?? "请先完善邮件通知配置")) : "请先在上方选择云端分发渠道后再启用邮件通知")
                                }
                            }
                        }
                    }
                }

                // dSYM 符号表自动上传（与云端 IPA 分发解耦，但严格按当前工程 Bundle ID 隔离，杜绝跨应用错传）
                Divider()
                let currentBundleID = scan?.bundleIdentifier ?? ""
                let compatibleDSYMs = store.compatibleDSYMUploadConfigs(for: currentBundleID)
                let otherAppDSYMCount = store.dsymUploadConfigs.filter { $0.isEnabled && !$0.matches(bundleID: currentBundleID) }.count
                let activeDSYMs = store.effectiveSelectedDSYMUploads(for: project)
                let detectedSDKs = scan?.detectedCrashSDKs ?? []
                let unconfiguredDetectedSDKs = detectedSDKs.filter { sdk in
                    !store.dsymUploadConfigs.contains(where: {
                        $0.platform == sdk && $0.isEnabled && $0.isConfigured && $0.matches(bundleID: currentBundleID)
                    })
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text("dSYM 符号表上传（仅显示匹配当前 Bundle ID 的配置，可多选）")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if !activeDSYMs.isEmpty {
                            StatusPill(text: "已选 \(activeDSYMs.count) 项 · 自动生成 dSYM", icon: "cpu.fill", tint: .teal)
                        } else {
                            Button("配置平台 →") {
                                store.pendingDistributeSection = 3
                                store.navigate(to: .distribute)
                            }
                            .buttonStyle(.link)
                            .font(AppFont.caption)
                        }
                    }

                    if !unconfiguredDetectedSDKs.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 12))
                                .foregroundStyle(.teal)
                            let names = unconfiguredDetectedSDKs.map(\.shortTitle).joined(separator: "、")
                            Text("检测到当前工程接入了 \(names)，可为 \(currentBundleID.isEmpty ? "当前应用" : currentBundleID) 一键创建专属 dSYM 上传配置。")
                                .font(AppFont.captionRegular)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                            Spacer(minLength: 6)
                            if let firstSDK = unconfiguredDetectedSDKs.first {
                                Button("为当前应用配置 \(firstSDK.shortTitle) →") {
                                    store.navigateToConfigureDSYMUpload(
                                        platform: firstSDK,
                                        projectID: project.id,
                                        bundleID: currentBundleID,
                                        appDisplayName: project.displayTitle
                                    )
                                }
                                .buttonStyle(.link)
                                .font(AppFont.caption)
                                .fixedSize()
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.teal.opacity(0.08), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                .strokeBorder(Color.teal.opacity(0.22), lineWidth: AppStroke.hairline)
                        )
                    }

                    if !compatibleDSYMs.isEmpty {
                        FlowLayout(spacing: 8) {
                            ForEach(compatibleDSYMs) { cfg in
                                let selected = project.selectedDSYMUploadIDs.contains(cfg.id)
                                let interactive = cfg.isConfigured
                                Button {
                                    store.updateProject(project.id) { proj in
                                        if selected {
                                            proj.selectedDSYMUploadIDs.removeAll { $0 == cfg.id }
                                        } else {
                                            proj.selectedDSYMUploadIDs.append(cfg.id)
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: !interactive ? "exclamationmark.circle" : (selected ? "checkmark.square.fill" : "square"))
                                            .font(.system(size: 12))
                                        DSYMPlatformBadge(platform: cfg.platform, size: 17)
                                        Text(cfg.name)
                                            .font(AppFont.bodyMedium)
                                        if !interactive {
                                            Text("待完善")
                                                .font(.system(size: 11))
                                                .foregroundStyle(.orange)
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(interactive && selected ? Color.teal.opacity(0.16) : Color.primary.opacity(0.05))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(interactive && selected ? Color.teal.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: AppStroke.hairline)
                                    )
                                    .foregroundStyle(interactive && selected ? Color.teal : (interactive ? Color.primary : Color.secondary))
                                }
                                .buttonStyle(.plain)
                                .disabled(!interactive)
                                .opacity(interactive ? 1.0 : 0.65)
                                .help(cfg.configurationWarning ?? "打包完成后自动上传 .dSYM 至「\(cfg.name)」(\(cfg.scopeSummary))")
                            }
                        }
                    } else if otherAppDSYMCount > 0 {
                        HStack(spacing: 8) {
                            Image(systemName: "shield.lefthalf.filled")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            Text("已自动隔离其他应用的 \(otherAppDSYMCount) 项符号表配置（防错传）；当前应用 \(currentBundleID.isEmpty ? "" : "(\(currentBundleID)) ")暂无专属配置。")
                                .font(AppFont.captionRegular)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                            Spacer(minLength: 6)
                            Button("为当前应用新增 →") {
                                store.navigateToConfigureDSYMUpload(
                                    platform: detectedSDKs.first ?? .bugly,
                                    projectID: project.id,
                                    bundleID: currentBundleID,
                                    appDisplayName: project.displayTitle
                                )
                            }
                            .buttonStyle(.link)
                            .font(AppFont.caption)
                            .fixedSize()
                        }
                    } else if unconfiguredDetectedSDKs.isEmpty {
                        Text("尚未配置 Bugly / Firebase / Sentry / 友盟 U-APM 符号表通道；按 Bundle ID 独立配置后，打包完成即可安全上传。")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: - Step 4: Changelog & Integrated Advanced Options

    private var activeAdvancedBadges: [String] {
        var tags: [String] = []
        if project.cleanBeforeBuild { tags.append("Clean") }
        if project.autoIncrementBuild { tags.append("自增Build") }
        if project.selectedPackagingType == .development && project.fastPackForDev { tags.append("极速封装") }
        if !project.preBuildScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !project.postBuildScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            tags.append("脚本钩子")
        }
        return tags
    }

    private var changelogAndAdvancedCard: some View {
        SurfaceCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                stepSectionHeader(
                    step: 4,
                    title: "更新说明与高级选项",
                    subtitle: "填写更新说明，按需展开命名规范、Clean 与脚本配置"
                ) {
                    HStack(spacing: 8) {
                        if !store.changelogDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button("清空") {
                                store.changelogDraft = ""
                            }
                            .buttonStyle(.link)
                            .font(AppFont.caption)
                        }
                        if scan?.gitInfo.isGitRepo == true {
                            Button {
                                Task { await store.generateSmartChangelog(for: project.id) }
                            } label: {
                                if store.isGeneratingChangelog {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Label("智能生成", systemImage: "sparkles")
                                        .font(AppFont.caption)
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(store.isGeneratingChangelog)
                            .fixedSize()
                            .help("自动提取自上次打包/最近 Tag 以来的新增提交并按功能与修复分组")
                        }
                    }
                }

                ZStack(alignment: .topLeading) {
                    if store.changelogDraft.isEmpty {
                        Text("填写本次发版更新内容，或点击右上角从 Git 提交记录智能提取...")
                            .font(AppFont.secondary)
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 9)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $store.changelogDraft)
                        .font(AppFont.body)
                        .frame(minHeight: 68, maxHeight: 100)
                        .padding(5)
                        .scrollContentBackground(.hidden)
                }
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.09), lineWidth: AppStroke.hairline)
                )

                Divider()

                DisclosureGroup(isExpanded: $showAdvancedOptions) {
                    VStack(alignment: .leading, spacing: 11) {
                        HStack {
                            Text("IPA 命名规范")
                                .font(AppFont.body)
                                .frame(width: 88, alignment: .leading)
                            Picker("", selection: Binding(
                                get: { project.namingRule },
                                set: { v in store.updateProject(project.id) { $0.namingRule = v } }
                            )) {
                                ForEach(IPANamingRule.allCases) { rule in
                                    Text("\(rule.title) · \(rule.example)").tag(rule)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.top, 8)

                        BuildGovernancePanelView(store: store, project: project)
                        Divider()

                        VStack(spacing: 0) {
                            if project.selectedPackagingType == .development {
                                SettingsToggleRow(
                                    icon: "bolt.fill",
                                    title: "Dev 包极速封装",
                                    subtitle: "校验签名后直接封装 Payload，跳过冗长 exportArchive",
                                    isOn: Binding(
                                        get: { project.fastPackForDev },
                                        set: { v in store.updateProject(project.id) { $0.fastPackForDev = v } }
                                    ),
                                    compact: true
                                )
                                Divider().padding(.horizontal, 10)
                            }

                            SettingsToggleRow(
                                icon: "sparkles",
                                title: "编译前 Clean",
                                subtitle: "清除旧构建缓存后再归档，排查缓存污染时建议开启",
                                isOn: Binding(
                                    get: { project.cleanBeforeBuild },
                                    set: { v in store.updateProject(project.id) { $0.cleanBeforeBuild = v } }
                                ),
                                compact: true
                            )
                            Divider().padding(.horizontal, 10)

                            SettingsToggleRow(
                                icon: "plus.circle",
                                title: "自动自增 Build 号",
                                subtitle: "每次成功打包前自动递增 CFBundleVersion，避免 TestFlight 重复上传",
                                isOn: Binding(
                                    get: { project.autoIncrementBuild },
                                    set: { v in store.updateProject(project.id) { $0.autoIncrementBuild = v } }
                                ),
                                compact: true
                            )

                            if project.signingMode != .manual {
                                Divider().padding(.horizontal, 10)
                                SettingsToggleRow(
                                    icon: "arrow.triangle.2.circlepath",
                                    title: "自动更新签名",
                                    subtitle: "允许 xcodebuild 自动从 Apple Developer 拉取并更新描述文件",
                                    isOn: Binding(
                                        get: { project.allowProvisioningUpdates },
                                        set: { v in store.updateProject(project.id) { $0.allowProvisioningUpdates = v } }
                                    ),
                                    compact: true
                                )
                            }
                        }
                        .background(
                            ElevatedInnerWellBackground(
                                cornerRadius: AppRadius.innerCard,
                                isSelected: false,
                                accent: store.accentPalette.color
                            )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                                .strokeBorder(
                                    colorScheme == .light
                                        ? Color(red: 0.08, green: 0.15, blue: 0.30).opacity(0.10)
                                        : Color.white.opacity(0.10),
                                    lineWidth: AppStroke.hairline
                                )
                        )

                        HStack {
                            Text("额外编译参数")
                                .font(AppFont.body)
                                .frame(width: 88, alignment: .leading)
                            TextField("可选，如 -quiet", text: Binding(
                                get: { project.extraXcodebuildArgs },
                                set: { v in store.updateProject(project.id) { $0.extraXcodebuildArgs = v } }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .font(AppFont.monoSmall)
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 6) {
                            Text("打包前自定义脚本（Pre-Build Hook，可选）")
                                .font(AppFont.caption)
                                .foregroundStyle(.secondary)
                            TextField("如：echo \"Building $IPA_BUILDER_VERSION\"", text: Binding(
                                get: { project.preBuildScript },
                                set: { v in store.updateProject(project.id) { $0.preBuildScript = v } }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .font(AppFont.monoSmall)

                            Text("打包后自定义脚本（Post-Build Hook，如自动上传 dSYM 到 Bugly / Sentry）")
                                .font(AppFont.caption)
                                .foregroundStyle(.secondary)
                                .padding(.top, 2)
                            TextField("可用变量：$IPA_BUILDER_IPA_PATH / $IPA_BUILDER_DSYM_PATH / $IPA_BUILDER_VERSION", text: Binding(
                                get: { project.postBuildScript },
                                set: { v in store.updateProject(project.id) { $0.postBuildScript = v } }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .font(AppFont.monoSmall)
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text("高级选项（命名 / Clean / 脚本钩子）")
                            .font(AppFont.bodyMedium)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 6)
                        if !activeAdvancedBadges.isEmpty {
                            Text(activeAdvancedBadges.joined(separator: " · "))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(store.accentPalette.color)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Right Panel: Live Pipeline Telemetry & Result Card

    private var pipelineProgressCard: some View {
        SurfaceCard(padding: 16) {
            VStack(alignment: .leading, spacing: 13) {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text("构建流水线")
                                .font(AppFont.pageTitle)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            statusBadge
                                .fixedSize(horizontal: true, vertical: false)
                            if store.isBuilding && isBuildContextForCurrentProject, let started = store.buildStartedAt {
                                let estimated = store.estimatedBuildDuration(for: project)
                                TimelineView(.periodic(from: started, by: 1.0)) { context in
                                    let sec = max(0, Int(context.date.timeIntervalSince(started)))
                                    let elapsedStr = String(format: "%02d:%02d", sec / 60, sec % 60)
                                    let etaSuffix: String = {
                                        guard let est = estimated else { return "" }
                                        let rem = Int(est) - sec
                                        if rem > 3 {
                                            return String(format: " · 约剩 %02d:%02d", rem / 60, rem % 60)
                                        }
                                        return " · 即将完成"
                                    }()
                                    Text(elapsedStr + etaSuffix)
                                        .font(AppFont.monoSmall)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }

                        if scopedBuildStatus != .idle {
                            Text(store.isBuilding && isBuildContextForCurrentProject ? store.currentStageSubtitle : statusSummaryLine)
                                .font(AppFont.captionRegular)
                                .foregroundStyle(scopedBuildStatus == .failed ? .red : .secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        } else if let scan {
                            let idLabel = scan.bundleIdentifier.isEmpty ? "—" : scan.bundleIdentifier
                            Text("就绪：\(project.selectedScheme) · \(project.selectedPackagingType.title) · \(idLabel)")
                                .font(AppFont.captionRegular)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }

                    Spacer(minLength: 6)

                    if scopedBuildStatus != .idle {
                        Text("\(Int(store.buildProgress * 100))%")
                            .font(AppFont.display(20, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(progressTint)
                            .fixedSize()
                    }
                }

                if scopedBuildStatus != .idle {
                    ShimmerProgressBar(
                        progress: store.buildProgress,
                        accent: scopedBuildStatus == .running ? store.accentPalette.color : progressTint,
                        secondaryAccent: scopedBuildStatus == .running ? store.accentPalette.secondaryGradientColor : progressTint.opacity(0.72),
                        isAnimating: store.isBuilding && isBuildContextForCurrentProject
                    )
                    .frame(height: 7)
                }

                if isOtherProjectBuilding,
                   let otherID = store.activeBuildProjectID,
                   let otherProj = store.projects.first(where: { $0.id == otherID }) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.mini)
                        Text("正在后台打包「\(otherProj.displayTitle)」(\(Int(store.buildProgress * 100))%)")
                            .font(AppFont.secondary)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("查看进度") {
                            store.navigate(to: .build, projectID: otherID)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(10)
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.20), lineWidth: AppStroke.hairline)
                    )
                }

                // V2 旗舰：圆形精工玻璃金属阶段徽章 + 翡翠绿/钴蓝动态流光连接轨
                pipelineConnectedRailView

                if scopedBuildStatus == .succeeded, let rec = store.latestBuildRecord, let ipaPath = rec.ipaPath {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .center, spacing: 10) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 20))
                                .foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rec.ipaFileName)
                                    .font(AppFont.bodySemibold)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text("\(rec.formattedFileSize) · 耗时 \(rec.formattedDuration) · 已存入软件沙盒")
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 6)
                            if let link = rec.primaryDownloadURL {
                                Button {
                                    qrPreviewURL = link
                                } label: {
                                    QRCodeImageView(content: link, size: 54)
                                }
                                .buttonStyle(.plain)
                                .help("手机扫码直接安装（点击放大二维码）")
                            }
                        }

                        let ipaExists = store.fileAvailability.exists(atPath: ipaPath)
                        FlowLayout(spacing: 7) {
                            if let link = rec.primaryDownloadURL {
                                Button {
                                    ClipboardHelper.copy(link)
                                    store.showToast("已复制分发下载链接")
                                } label: {
                                    Label("复制分发链接", systemImage: "link")
                                        .font(AppFont.caption)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)

                                Button {
                                    qrPreviewURL = link
                                } label: {
                                    Label("扫码安装", systemImage: "qrcode")
                                        .font(AppFont.caption)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }

                            if rec.distributionOutcomes.contains(where: { $0.platform == .testFlight && $0.succeeded }) {
                                StatusPill(text: "已提交至 TestFlight", icon: "airplane.departure", tint: .green)
                            }

                            if !ipaExists {
                                StatusPill(text: "本地 IPA 文件已被清理", icon: "trash", tint: .secondary)
                            } else {
                                if rec.packagingType != .testFlight {
                                    Button {
                                        installTarget = DeviceInstallTarget(
                                            ipaPath: ipaPath,
                                            displayName: rec.ipaFileName,
                                            isAppStoreBuild: false
                                        )
                                    } label: {
                                        Label("安装真机", systemImage: "iphone.and.arrow.forward")
                                            .font(AppFont.caption)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }

                                Button {
                                    store.exportIPA(at: ipaPath)
                                } label: {
                                    Label("导出 IPA", systemImage: "square.and.arrow.up")
                                        .font(AppFont.caption)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                if let dsym = rec.dsymZipPath, store.fileAvailability.exists(atPath: dsym) {
                                    Button {
                                        store.exportDSYM(at: dsym)
                                    } label: {
                                        Label("导出 dSYM", systemImage: "doc.zipper")
                                            .font(AppFont.caption)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }

                                Button {
                                    store.inspectIPA(at: ipaPath)
                                } label: {
                                    Label("静态体检", systemImage: "magnifyingglass.circle")
                                        .font(AppFont.caption)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: ipaPath)])
                                } label: {
                                    Label("Finder", systemImage: "folder")
                                        .font(AppFont.caption)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }

                        if let failedDist = rec.distributionOutcomes.first(where: { !$0.succeeded }) {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                Text("IPA 已生成，但上传「\(failedDist.profileName)」失败：\(failedDist.message)")
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                Spacer()
                                Button("去历史页补传") {
                                    store.navigate(to: .history)
                                }
                                .buttonStyle(.link)
                                .font(AppFont.caption)
                            }
                        }
                        if let failedBot = rec.botOutcomes.first(where: { !$0.succeeded }) {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "bell.slash.fill")
                                    .foregroundStyle(.orange)
                                    .padding(.top, 1)
                                Text("群机器人「\(failedBot.botName)」推送失败：\(failedBot.message)")
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer()
                                Button("检查机器人") {
                                    store.pendingDistributeSection = 1
                                    store.navigate(to: .distribute)
                                }
                                .buttonStyle(.link)
                                .font(AppFont.caption)
                                .fixedSize()
                            }
                        }

                        if let failedEmail = rec.emailOutcomes.first(where: { !$0.succeeded }) {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "envelope.badge.shield.half.filled")
                                    .foregroundStyle(.orange)
                                    .padding(.top, 1)
                                Text("邮件「\(failedEmail.configName)」发送失败：\(failedEmail.message)")
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer()
                                Button("检查邮箱") {
                                    store.pendingDistributeSection = 2
                                    store.navigate(to: .distribute)
                                }
                                .buttonStyle(.link)
                                .font(AppFont.caption)
                                .fixedSize()
                            }
                        }
                    }
                    .padding(12)
                    .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                            .strokeBorder(Color.green.opacity(0.24), lineWidth: AppStroke.hairline)
                    )
                }

                if isBuildContextForCurrentProject,
                   scopedBuildStatus != .idle,
                   scopedBuildStatus != .running,
                   !store.currentStageTimings.isEmpty {
                    BuildStageTimelineBar(timings: store.currentStageTimings, compact: true)
                }

                if isBuildContextForCurrentProject,
                   let rec = store.latestBuildRecord,
                   rec.status == .succeeded,
                   !rec.buildTimingTopTasks.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("编译耗时剖析 Top \(min(5, rec.buildTimingTopTasks.count))（-showBuildTimingSummary）")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                        FlowLayout(spacing: 6) {
                            ForEach(rec.buildTimingTopTasks.prefix(5)) { item in
                                StatusPill(text: "\(item.taskName) · \(item.formattedDuration)", tint: .indigo)
                            }
                        }
                    }
                }

                if let err = store.latestBuildError, scopedBuildStatus == .failed {
                    let structured = store.latestBuildDiagnostics.isEmpty
                        ? BuildDiagnosticService.analyze(
                            errorSummary: err,
                            logText: store.logStore.joinedPlainText(),
                            failedStage: store.currentBuildStage
                        )
                        : store.latestBuildDiagnostics
                    VStack(alignment: .leading, spacing: 8) {
                        BuildDiagnosticsPanel(
                            diagnostics: structured,
                            fallbackErrorText: err,
                            project: project,
                            store: store,
                            quickActionTitle: quickActionTitle
                        )
                        HStack {
                            Button {
                                let bundle = BuildGovernanceService.buildAIDiagnosticBundle(
                                    projectName: project.displayTitle,
                                    techStack: scan?.dependencyStatus.techStack ?? .nativeIOS,
                                    stage: store.currentBuildStage,
                                    errorSummary: err,
                                    diagnostics: structured,
                                    logTail: store.logStore.lines.suffix(60).map(\.text)
                                )
                                ClipboardHelper.copy(bundle)
                                store.showToast("已复制脱敏 AI 排障上下文，可直接粘贴给 AI 助手定位")
                            } label: {
                                Label("一键复制 AI 脱敏排障包", systemImage: "sparkles.rectangle.stack")
                                    .font(AppFont.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            Spacer()
                        }
                    }
                }
            }
        }
    }

    private var statusSummaryLine: String {
        switch scopedBuildStatus {
        case .succeeded: return "IPA 打包与分发流程已全部完成"
        case .failed: return "构建中断，请查看下方错误诊断与日志"
        case .cancelled: return "本次打包任务已被用户手动中止"
        default: return ""
        }
    }

    private var progressTint: Color {
        switch scopedBuildStatus {
        case .succeeded: return .green
        case .failed: return .red
        case .cancelled: return .orange
        default: return .accentColor
        }
    }

    private var statusBadge: some View {
        let color: Color = {
            switch scopedBuildStatus {
            case .idle: return .secondary
            case .running: return .blue
            case .succeeded: return .green
            case .failed: return .red
            case .cancelled: return .orange
            }
        }()
        return StatusPill(text: scopedBuildStatus.title, tint: color)
    }

    private var pipelineConnectedRailView: some View {
        let stages = BuildStage.allCases
        let completedRatio: CGFloat = {
            if scopedBuildStatus == .idle { return 0 }
            if scopedBuildStatus == .succeeded { return 1 }
            let idx = CGFloat(store.currentBuildStage.rawValue)
            return min(1, max(0, idx / CGFloat(max(1, stages.count - 1))))
        }()

        return ZStack(alignment: .top) {
            // 贯穿 5 枚圆形徽章中心的水平流光轨道（自动对齐圆形徽章垂直中心 y = 22）
            GeometryReader { geo in
                let sideInset = geo.size.width / CGFloat(stages.count * 2)
                let trackWidth = max(0, geo.size.width - sideInset * 2)
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08))
                        .frame(width: trackWidth, height: 2.5)

                    if completedRatio > 0 {
                        Capsule(style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: scopedBuildStatus == .failed
                                        ? [Color(red: 0.16, green: 0.78, blue: 0.54), Color.red]
                                        : [Color(red: 0.16, green: 0.78, blue: 0.54), store.accentPalette.color],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: trackWidth * completedRatio, height: 2.5)
                            .shadow(color: store.accentPalette.color.opacity(0.45), radius: 4, x: 0, y: 0)
                            .animation(.spring(response: 0.36, dampingFraction: 0.84), value: completedRatio)
                    }
                }
                .offset(x: sideInset, y: 21)
            }
            .frame(height: 44)
            .allowsHitTesting(false)

            HStack(alignment: .top, spacing: 4) {
                ForEach(stages) { stage in
                    stagePill(stage: stage)
                }
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        .background(
            ElevatedInnerWellBackground(
                cornerRadius: AppRadius.innerCard,
                isSelected: false,
                accent: store.accentPalette.color
            )
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder(
                    colorScheme == .light
                        ? Color(red: 0.08, green: 0.14, blue: 0.26).opacity(0.08)
                        : Color.white.opacity(0.07),
                    lineWidth: AppStroke.hairline
                )
        )
    }

    private func stagePill(stage: BuildStage) -> some View {
        let nodeState: StudioPipelineNodeState = {
            if scopedBuildStatus == .idle { return .pending }
            if scopedBuildStatus == .succeeded { return .completed }
            if stage.rawValue < store.currentBuildStage.rawValue { return .completed }
            if stage == store.currentBuildStage {
                return scopedBuildStatus == .failed ? .failed : .active
            }
            return .pending
        }()

        let tint: Color = {
            switch nodeState {
            case .active: return store.accentPalette.readableForeground(for: colorScheme)
            case .completed: return Color(red: 0.16, green: 0.78, blue: 0.54)
            case .failed: return .red
            case .pending: return .secondary
            }
        }()

        let stageLabel: String = {
            if stage == .distribute {
                if let active = store.effectiveSelectedDistribution(for: project) {
                    return active.platform == .testFlight ? "上传 TF" : "云端分发"
                }
                return "本地归档"
            }
            if stage == .notify {
                let hasBots = !store.effectiveSelectedBots(for: project).isEmpty
                let hasEmails = !store.effectiveSelectedEmails(for: project).isEmpty
                if hasBots && hasEmails { return "群+邮件" }
                if hasBots { return "群通知" }
                if hasEmails { return "邮件通知" }
                return "无通知"
            }
            return stage.title
        }()

        return VStack(spacing: 4) {
            StudioPipelineMedallion(
                stage: stage,
                state: nodeState,
                accent: store.accentPalette.color,
                size: 34
            )

            Text(stageLabel)
                .font(AppFont.ui(11.5, weight: nodeState == .active ? .semibold : .medium))
                .foregroundStyle(nodeState == .pending ? .secondary : .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.82)

            if nodeState == .active, let activeStart = store.activeStageStartedAt {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let secs = max(0, Int(ctx.date.timeIntervalSince(activeStart)))
                    Text(String(format: "%02d:%02d", secs / 60, secs % 60))
                        .font(AppFont.code(10, weight: .semibold))
                        .foregroundStyle(tint)
                        .monospacedDigit()
                        .lineLimit(1)
                }
            } else if isBuildContextForCurrentProject,
                      let timing = store.currentStageTimings.first(where: { $0.stage == stage }) {
                Text(timing.formattedDuration)
                    .font(AppFont.code(10, weight: .medium))
                    .foregroundStyle(timing.succeeded ? tint : Color.red)
                    .monospacedDigit()
                    .lineLimit(1)
            } else {
                Text("--:--")
                    .font(AppFont.code(10, weight: .regular))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Live Terminal Log Console

    private var logConsoleCard: some View {
        SurfaceCard(padding: 0) {
            VStack(spacing: 0) {
                // 专业 IDE 级两行自适应日志控制台头部
                VStack(spacing: 9) {
                    HStack(spacing: 8) {
                        StudioSectionBadge(icon: "terminal.fill", size: 22)
                        Text("实时构建日志")
                            .font(AppFont.bodySemibold)
                            .fixedSize()
                        Text("\(filteredLogs.count) 行")
                            .font(AppFont.code(11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                            .fixedSize()

                        let errorIDs = filteredLogs.filter { $0.level == .error }.map(\.id)
                        if !errorIDs.isEmpty {
                            HStack(spacing: 3) {
                                Button {
                                    logAutoScroll = false
                                    let prev = highlightedErrorIndex <= 0 ? (errorIDs.count - 1) : (highlightedErrorIndex - 1)
                                    highlightedErrorIndex = prev
                                    scrollTargetLogID = errorIDs[prev]
                                } label: {
                                    Image(systemName: "chevron.up")
                                        .font(.system(size: 10, weight: .semibold))
                                }
                                .buttonStyle(.borderless)
                                .help("跳转到上一条错误")

                                Text(highlightedErrorIndex >= 0 && highlightedErrorIndex < errorIDs.count
                                     ? "错误 \(highlightedErrorIndex + 1)/\(errorIDs.count)"
                                     : "\(errorIDs.count) 处错误")
                                    .font(AppFont.ui(11, weight: .semibold))
                                    .foregroundStyle(.red)
                                    .monospacedDigit()

                                Button {
                                    logAutoScroll = false
                                    let next = (highlightedErrorIndex + 1) % errorIDs.count
                                    highlightedErrorIndex = next
                                    scrollTargetLogID = errorIDs[next]
                                } label: {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 10, weight: .semibold))
                                }
                                .buttonStyle(.borderless)
                                .help("跳转到下一条错误")
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Color.red.opacity(0.11), in: Capsule())
                            .fixedSize()
                        }

                        Spacer(minLength: 6)

                        HStack(spacing: 6) {
                            Button {
                                ClipboardHelper.copy(store.logStore.joinedPlainText())
                                store.showToast("已复制完整构建日志")
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 11.5))
                                    .frame(width: 22, height: 18)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(store.logStore.lines.isEmpty)
                            .help("复制完整构建日志")

                            Button {
                                let name = "\(project.selectedScheme.isEmpty ? "IPABuilder" : project.selectedScheme)_build.log"
                                store.exportBuildLogs(defaultName: name, content: store.logStore.joinedPlainText())
                            } label: {
                                Image(systemName: "square.and.arrow.down")
                                    .font(.system(size: 11.5))
                                    .frame(width: 22, height: 18)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(store.logStore.lines.isEmpty)
                            .help("导出构建日志为文件")

                            Button {
                                store.logStore.clear()
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 11.5))
                                    .frame(width: 22, height: 18)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(store.logStore.lines.isEmpty)
                            .help("清空控制台日志")
                        }
                        .fixedSize()
                    }

                    HStack(spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                            TextField("搜索日志关键字...", text: $logSearchQuery)
                                .textFieldStyle(.plain)
                                .font(AppFont.captionRegular)
                            if !logSearchQuery.isEmpty {
                                Button {
                                    logSearchQuery = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            colorScheme == .light ? Color.white.opacity(0.68) : Color.primary.opacity(0.05),
                            in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                .strokeBorder(
                                    colorScheme == .light ? Color(red: 0.08, green: 0.15, blue: 0.30).opacity(0.13) : Color.primary.opacity(0.09),
                                    lineWidth: AppStroke.hairline
                                )
                        )
                        .frame(maxWidth: .infinity)

                        Picker("", selection: $logFilterOnlyIssues) {
                            Text("全部").tag(false)
                            Text("仅异常").tag(true)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .controlSize(.small)
                        .fixedSize()

                        Toggle("自动滚底", isOn: $logAutoScroll)
                            .toggleStyle(.checkbox)
                            .font(AppFont.captionRegular)
                            .fixedSize()
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)

                Divider()

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            if filteredLogs.isEmpty {
                                if isBuildContextForCurrentProject && !store.logStore.lines.isEmpty {
                                    VStack(spacing: 8) {
                                        Image(systemName: "line.3.horizontal.decrease.circle")
                                            .font(.system(size: 24))
                                            .foregroundStyle(.tertiary)
                                        Text("当前筛选条件下无匹配日志（共 \(store.logStore.lines.count) 行构建日志）")
                                            .font(AppFont.secondary)
                                            .foregroundStyle(.secondary)
                                        Button("重置筛选") {
                                            logSearchQuery = ""
                                            logFilterOnlyIssues = false
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 54)
                                } else {
                                    VStack(spacing: 8) {
                                        Image(systemName: "terminal")
                                            .font(.system(size: 26))
                                            .foregroundStyle(.tertiary)
                                        Text("点击「开始打包」后，此处将实时输出编译、签名、分发与通知日志")
                                            .font(AppFont.secondary)
                                            .foregroundStyle(.secondary)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 64)
                                }
                            } else {
                                ForEach(filteredLogs) { line in
                                    let isTargeted = (line.id == scrollTargetLogID)
                                    let accentBar: Color? = {
                                        switch line.level {
                                        case .error: return .red
                                        case .warning: return .orange
                                        case .command: return store.accentPalette.color
                                        default: return nil
                                        }
                                    }()
                                    HStack(alignment: .top, spacing: 6) {
                                        if let bar = accentBar {
                                            Capsule(style: .continuous)
                                                .fill(bar)
                                                .frame(width: 2.5)
                                                .padding(.vertical, 2)
                                        }
                                        Text(line.text)
                                            .font(AppFont.monoSmall)
                                            .foregroundStyle(colorForLog(line.level))
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .padding(.horizontal, isTargeted ? 5 : (accentBar != nil ? 3 : 0))
                                    .padding(.vertical, isTargeted ? 2 : 0.5)
                                    .background(
                                        isTargeted
                                            ? Color.red.opacity(0.18)
                                            : (line.level == .error ? Color.red.opacity(0.06) : Color.clear),
                                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    )
                                    .id(line.id)
                                }
                            }
                        }
                        .padding(12)
                    }
                    .background(
                        colorScheme == .light
                            ? Color.white.opacity(store.backdropStyle.usesGlassSurface ? 0.66 : 0.88)
                            : Color(nsColor: .textBackgroundColor).opacity(store.backdropStyle.usesGlassSurface ? 0.48 : 0.68)
                    )
                    .onChange(of: store.logStore.revision) { _, _ in
                        if store.logStore.lines.isEmpty {
                            highlightedErrorIndex = -1
                            scrollTargetLogID = nil
                            return
                        }
                        guard logAutoScroll, let lastID = filteredLogs.last?.id else { return }
                        proxy.scrollTo(lastID, anchor: .bottom)
                    }
                    .onChange(of: scrollTargetLogID) { _, newID in
                        guard let newID else { return }
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: - Pre-Flight Readiness Blocker Sheet

    private var readinessBlockerSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 3) {
                    Text("当前配置暂不具备打包能力")
                        .font(AppFont.pageTitle)
                    Text("请先解决以下阻断项，确保打包流程可靠执行。")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(readiness.blockers) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Image(systemName: "xmark.octagon.fill")
                                    .foregroundStyle(.red)
                                Text(item.title)
                                    .font(AppFont.bodySemibold)
                                Spacer()
                                if let action = item.quickAction {
                                    Button(quickActionTitle(action)) {
                                        store.performQuickAction(action, for: project.id)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                }
                            }
                            Text(item.detail)
                                .font(AppFont.secondary)
                                .foregroundStyle(.secondary)
                            if let suggestion = item.suggestion {
                                Text("建议方案：\(suggestion)")
                                    .font(AppFont.caption)
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(12)
                        .background(Color.red.opacity(0.07), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                                .strokeBorder(Color.red.opacity(0.20), lineWidth: AppStroke.hairline)
                        )
                    }
                }
            }
            .frame(maxHeight: 300)

            Divider()

            HStack {
                Button {
                    store.importProvisioningProfile(for: project.id)
                    store.showReadinessBlockerSheet = false
                } label: {
                    Label("导入 .mobileprovision", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.bordered)

                Spacer()

                Button("我知道了") {
                    store.showReadinessBlockerSheet = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 540)
    }

    private var filteredLogs: [BuildLogLine] {
        guard isBuildContextForCurrentProject else { return [] }
        return store.logStore.filteredLines(
            onlyErrorsAndWarnings: logFilterOnlyIssues,
            searchText: logSearchQuery
        )
    }

    private func colorForLog(_ level: BuildLogLevel) -> Color {
        if colorScheme == .light {
            switch level {
            case .info: return Color(red: 0.12, green: 0.15, blue: 0.22)
            case .command: return store.accentPalette.color
            case .success: return Color(red: 0.06, green: 0.52, blue: 0.24)
            case .warning: return Color(red: 0.76, green: 0.40, blue: 0.02)
            case .error: return Color(red: 0.78, green: 0.12, blue: 0.16)
            }
        }
        switch level {
        case .info: return .primary.opacity(0.88)
        case .command: return .accentColor
        case .success: return .green
        case .warning: return .orange
        case .error: return .red
        }
    }

    private func quickActionTitle(_ action: ReadinessQuickAction) -> String {
        switch action {
        case .podInstall: return "一键 pod install"
        case .flutterPubGet: return "运行 flutter pub get"
        case .nodeInstall: return "安装 JS 依赖"
        case .switchToManualSigning: return "切换手动签名"
        case .switchToSupportedPackagingType: return "切回可用类型"
        case .importProvisioningProfile: return "导入描述文件"
        case .openInXcode: return "打开 Xcode"
        case .rescan: return "重新扫描"
        }
    }
}
