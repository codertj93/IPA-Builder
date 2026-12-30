import SwiftUI
import AppKit

/// 原生 macOS 代码仓库（Git）工作台：
/// 提供「变更与提交」「分支与远端」「提交历史」「贮藏与标签」4 大直观可视化视图，
/// 支持文件级与 Hunk 块级暂存、红绿高亮 Diff、HTTPS/SSH 同步、可视化生成发版日志与一键版本打 Tag。
struct GitWorkbenchView: View {
    @Bindable var store: AppStore
    let project: IOSProjectRecord
    @Environment(\.colorScheme) private var colorScheme

    enum SubTab: String, CaseIterable, Identifiable {
        case changes = "变更与提交"
        case branches = "分支与远端"
        case history = "提交历史"
        case stashAndTags = "贮藏与标签"
        var id: String { rawValue }
    }

    @State private var activeSubTab: SubTab
    @State private var snapshot = GitWorkbenchSnapshot()
    @State private var loadedProjectID: UUID? = nil
    @State private var isLoading = true
    @State private var isRefreshing = false
    @State private var isOperating = false

    init(store: AppStore, project: IOSProjectRecord, initialSubTab: SubTab = .changes) {
        self.store = store
        self.project = project
        self._activeSubTab = State(initialValue: initialSubTab)
    }

    // 变更与提交状态
    @State private var changeFilter = ""
    @State private var selectedChange: GitFileChangeItem?
    @State private var currentDiff = GitDiffDocument(filePath: "", isStaged: false)
    @State private var isLoadingDiff = false
    @State private var commitSummary = ""
    @State private var commitBody = ""
    @State private var amendLastCommit = false
    @State private var pendingDiscardItem: GitFileChangeItem?

    // 分支与远端状态
    @State private var branchFilter = ""
    @State private var newBranchName = ""
    @State private var newBranchStartPoint: String? = nil
    @State private var showCreateBranchSheet = false
    @State private var showRenameBranchSheet = false
    @State private var renameBranchTargetName = ""
    @State private var pendingSwitchWithStashBranch: GitBranchItem?
    @State private var pendingDeleteBranch: GitBranchItem?
    @State private var pendingForceDeleteBranch: GitBranchItem?
    @State private var newRemoteName = "origin"
    @State private var newRemoteURL = ""
    @State private var showAddRemoteSheet = false
    @State private var editingRemote: GitRemoteItem?
    @State private var pendingRemoveRemote: GitRemoteItem?
    @State private var showAbortConflictConfirm = false

    // 提交历史状态
    @State private var commits: [GitCommitRecord] = []
    @State private var commitSearch = ""
    @State private var isLoadingCommits = false
    @State private var selectedCommit: GitCommitRecord?
    @State private var selectedCommitDetail: GitCommitDetail?
    @State private var selectedCommitFilePath: String? = nil
    @State private var selectedCommitFileDiff: GitDiffDocument? = nil
    @State private var rangeBaselineCommit: GitCommitRecord? = nil
    @State private var isLoadingCommitDetail = false
    @State private var pendingRevertCommit: GitCommitRecord?

    // 贮藏与标签状态
    @State private var stashMessage = ""
    @State private var stashIncludeUntracked = true
    @State private var selectedStash: GitStashItem?
    @State private var selectedStashDiff = GitDiffDocument(filePath: "", isStaged: false)
    @State private var pendingDropStash: GitStashItem?
    @State private var newTagName = ""
    @State private var newTagMessage = ""
    @State private var newTagTargetCommit: String? = nil
    @State private var pendingDeleteTag: GitTagItem?

    private var isProjectBuilding: Bool {
        store.isBuilding && store.activeBuildProjectID == project.id
    }

    var body: some View {
        VStack(spacing: 0) {
            if !isLoading && !snapshot.status.isGitRepo {
                nonGitRepositoryEmptyState
            } else {
                workbenchHeader
                    .padding(.horizontal, AppSpacing.pagePadding)
                    .padding(.top, 16)
                    .padding(.bottom, 12)

                if snapshot.status.hasOngoingGitOperation {
                    conflictAlertBanner
                        .padding(.horizontal, AppSpacing.pagePadding)
                        .padding(.bottom, 10)
                }

                Divider()

                Group {
                    switch activeSubTab {
                    case .changes:
                        changesAndCommitView
                    case .branches:
                        branchesAndRemotesView
                    case .history:
                        commitHistoryView
                    case .stashAndTags:
                        stashAndTagsView
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: project.id) {
            if loadedProjectID != project.id {
                resetProjectScopedState()
                loadedProjectID = project.id
            }
            await reloadAll(fetchRemote: false)
            if newTagName.isEmpty, let ver = project.lastScan?.marketingVersion, !ver.isEmpty {
                newTagName = "v\(ver)"
            }
        }
        .onAppear {
            // AppKitDetachedTabHost 会复用视图实例：切回「代码仓库」Tab 时自动静默同步最新仓库状态
            guard loadedProjectID == project.id, !isOperating, !isRefreshing else { return }
            Task { await reloadAll(fetchRemote: false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard store.selectedTab == .gitRepository,
                  store.selectedProjectID == project.id,
                  !isOperating, !isLoading, !isRefreshing else { return }
            Task { await reloadAll(fetchRemote: false) }
        }
        .confirmationDialog(
            "丢弃「\(pendingDiscardItem?.fileName ?? "")」的本地修改？",
            isPresented: Binding(get: { pendingDiscardItem != nil }, set: { if !$0 { pendingDiscardItem = nil } }),
            titleVisibility: .visible
        ) {
            if let item = pendingDiscardItem {
                Button(item.kind == .untracked ? "永久删除未跟踪文件" : "丢弃修改并还原", role: .destructive) {
                    Task { await performDiscard(item) }
                }
            }
            Button("取消", role: .cancel) { pendingDiscardItem = nil }
        } message: {
            Text(pendingDiscardItem?.kind == .untracked
                 ? "该文件尚未纳入 Git 版本控制，删除后无法通过 Git 恢复。"
                 : "未暂存的修改将被永久还原为暂存区 / HEAD 版本，不可撤销。")
        }
        .confirmationDialog(
            "工作区有未提交修改，暂存并切换至「\(pendingSwitchWithStashBranch?.localTrackingName ?? "")」？",
            isPresented: Binding(get: { pendingSwitchWithStashBranch != nil }, set: { if !$0 { pendingSwitchWithStashBranch = nil } }),
            titleVisibility: .visible
        ) {
            if let target = pendingSwitchWithStashBranch {
                Button("自动贮藏 (git stash -u) 并切换") {
                    Task { await performSwitchBranch(target, stashFirst: true) }
                }
            }
            Button("取消", role: .cancel) { pendingSwitchWithStashBranch = nil }
        } message: {
            Text("将自动保护全部已修改和未跟踪文件至贮藏列表，切换完成后可随时在「贮藏与标签」一键恢复。")
        }
        .confirmationDialog(
            "删除本地分支「\(pendingDeleteBranch?.name ?? "")」？",
            isPresented: Binding(get: { pendingDeleteBranch != nil }, set: { if !$0 { pendingDeleteBranch = nil } }),
            titleVisibility: .visible
        ) {
            if let branch = pendingDeleteBranch {
                Button("安全删除（仅限已合并）", role: .destructive) {
                    Task { await performDeleteBranch(branch, force: false) }
                }
                Button("强制删除 (-D)", role: .destructive) {
                    Task { await performDeleteBranch(branch, force: true) }
                }
            }
            Button("取消", role: .cancel) { pendingDeleteBranch = nil }
        } message: {
            Text("仅删除本地分支，不会影响远程仓库。")
        }
        .confirmationDialog(
            "确定中止当前 \(snapshot.status.ongoingOperationLabel)？",
            isPresented: $showAbortConflictConfirm,
            titleVisibility: .visible
        ) {
            Button("中止并恢复冲突前状态", role: .destructive) {
                Task { await performAbortOngoingOperation() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("未解决的冲突合并结果将被放弃，仓库会安全回到操作前状态。")
        }
        .confirmationDialog(
            "确定反向回退提交 \(pendingRevertCommit?.shortHash ?? "")？",
            isPresented: Binding(get: { pendingRevertCommit != nil }, set: { if !$0 { pendingRevertCommit = nil } }),
            titleVisibility: .visible
        ) {
            if let commit = pendingRevertCommit {
                Button("生成 Revert 反向提交") {
                    Task { await performRevert(commit) }
                }
            }
            Button("取消", role: .cancel) { pendingRevertCommit = nil }
        } message: {
            Text("将在当前分支新增一条反向提交（git revert），不会改写已有历史。")
        }
        .confirmationDialog(
            "删除贮藏「\(pendingDropStash?.ref ?? "")」？",
            isPresented: Binding(get: { pendingDropStash != nil }, set: { if !$0 { pendingDropStash = nil } }),
            titleVisibility: .visible
        ) {
            if let stash = pendingDropStash {
                Button("永久删除贮藏", role: .destructive) {
                    Task { await performDropStash(stash) }
                }
            }
            Button("取消", role: .cancel) { pendingDropStash = nil }
        }
        .confirmationDialog(
            "删除本地标签「\(pendingDeleteTag?.name ?? "")」？",
            isPresented: Binding(get: { pendingDeleteTag != nil }, set: { if !$0 { pendingDeleteTag = nil } }),
            titleVisibility: .visible
        ) {
            if let tag = pendingDeleteTag {
                Button("删除本地标签", role: .destructive) {
                    Task { await performDeleteTag(tag) }
                }
            }
            Button("取消", role: .cancel) { pendingDeleteTag = nil }
        }
        .confirmationDialog(
            "移除远程仓库「\(pendingRemoveRemote?.name ?? "")」？",
            isPresented: Binding(get: { pendingRemoveRemote != nil }, set: { if !$0 { pendingRemoveRemote = nil } }),
            titleVisibility: .visible
        ) {
            if let remote = pendingRemoveRemote {
                Button("移除远端配置", role: .destructive) {
                    Task { await performRemoveRemote(remote) }
                }
            }
            Button("取消", role: .cancel) { pendingRemoveRemote = nil }
        }
        .sheet(isPresented: $showCreateBranchSheet) {
            createBranchSheet
        }
        .sheet(isPresented: $showRenameBranchSheet) {
            renameBranchSheet
        }
        .sheet(isPresented: $showAddRemoteSheet) {
            remoteEditorSheet(isEditing: editingRemote != nil)
        }
    }

    // MARK: - 顶部仓库状态与同步头栏

    private var workbenchHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                StudioSectionBadge(
                    icon: "arrow.triangle.branch",
                    customColors: [Color(red: 0.96, green: 0.46, blue: 0.20), Color(red: 0.78, green: 0.26, blue: 0.10)],
                    size: 34
                )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(project.displayTitle)
                            .font(AppFont.pageTitle)
                            .lineLimit(1)
                        if !snapshot.status.currentBranch.isEmpty {
                            Button {
                                ClipboardHelper.copy(snapshot.status.currentBranch)
                                store.showToast("已复制当前分支名：\(snapshot.status.currentBranch)")
                            } label: {
                                StatusPill(
                                    text: snapshot.status.currentBranch,
                                    icon: "arrow.triangle.branch",
                                    tint: store.accentPalette.color
                                )
                            }
                            .buttonStyle(.plain)
                            .help("点击复制当前分支名")
                        }
                        if snapshot.status.behindCount > 0 {
                            StatusPill(text: "↓ \(snapshot.status.behindCount) 待拉取", tint: .orange)
                        }
                        if snapshot.status.aheadCount > 0 {
                            StatusPill(text: "↑ \(snapshot.status.aheadCount) 待推送", tint: .teal)
                        }
                        if snapshot.changes.totalCount > 0 {
                            StatusPill(text: "\(snapshot.changes.totalCount) 项变更", tint: .indigo)
                        } else if !isLoading {
                            StatusPill(text: "工作区干净", tint: .green)
                        }
                    }

                    Text(snapshot.status.upstreamBranch.isEmpty
                         ? "尚未绑定远端上游分支 · \(project.rootPath)"
                         : "跟踪远端 \(snapshot.status.upstreamBranch) · \(project.rootPath)")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 8)

                if isOperating || isLoading {
                    ProgressView().controlSize(.small)
                }
            }

            HStack(spacing: 10) {
                Picker("视图", selection: $activeSubTab) {
                    ForEach(SubTab.allCases) { tab in
                        Text(subTabTitle(tab)).tag(tab)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                .onChange(of: activeSubTab) { _, tab in
                    if tab == .history && commits.isEmpty {
                        Task { await loadCommits() }
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 7) {
                    Button {
                        Task { await performFetch() }
                    } label: {
                        Label("同步", systemImage: "arrow.triangle.2.circlepath")
                            .font(AppFont.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(isOperating || snapshot.remotes.isEmpty)
                    .help(snapshot.remotes.isEmpty ? "尚未配置远程仓库，请先在「分支与远端」中添加" : "抓取远端分支与标签更新 (git fetch --all --prune)")

                    Button {
                        Task { await performPull() }
                    } label: {
                        Label(
                            snapshot.status.behindCount > 0 ? "拉取 (\(snapshot.status.behindCount))" : "拉取",
                            systemImage: "arrow.down.circle"
                        )
                        .font(AppFont.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(isOperating || isProjectBuilding || snapshot.remotes.isEmpty || snapshot.status.hasUncommittedChanges)
                    .help(snapshot.remotes.isEmpty
                          ? "尚未配置远程仓库，请先在「分支与远端」中添加"
                          : (snapshot.status.hasUncommittedChanges ? "存在未提交修改，请先提交或贮藏后再拉取" : "安全快进拉取 (git pull --ff-only)"))

                    Button {
                        if snapshot.remotes.isEmpty {
                            activeSubTab = .branches
                            editingRemote = nil
                            newRemoteName = "origin"
                            newRemoteURL = ""
                            showAddRemoteSheet = true
                            store.showToast("当前仓库尚未配置远端地址，请先添加远程仓库")
                        } else {
                            Task { await performPush() }
                        }
                    } label: {
                        Label(
                            snapshot.status.aheadCount > 0 ? "推送 (\(snapshot.status.aheadCount))" : "推送",
                            systemImage: "arrow.up.circle.fill"
                        )
                        .font(AppFont.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(TactilePrimaryButtonStyle(accent: store.accentPalette.color, cornerRadius: AppRadius.input))
                    .fixedSize()
                    .disabled(isOperating || !snapshot.hasCommits)
                    .help(!snapshot.hasCommits
                          ? "仓库尚无任何提交，请先完成首次提交后再推送"
                          : (snapshot.remotes.isEmpty ? "尚未配置远程仓库，点击立即添加远端地址" : "推送当前分支到远端（支持 HTTPS 与 SSH，无上游时自动绑定）"))

                    Button {
                        store.openInTerminal(path: project.rootPath)
                    } label: {
                        Image(systemName: "terminal")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .help("在终端中打开此仓库目录")
                }
            }
        }
    }

    private func subTabTitle(_ tab: SubTab) -> String {
        switch tab {
        case .changes:
            return snapshot.changes.totalCount > 0 ? "变更 (\(snapshot.changes.totalCount))" : "变更与提交"
        case .branches:
            return "分支与远端"
        case .history:
            return "提交历史"
        case .stashAndTags:
            let total = snapshot.stashes.count + snapshot.tags.count
            return total > 0 ? "贮藏与标签 (\(total))" : "贮藏与标签"
        }
    }

    private var conflictAlertBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("仓库处于 \(snapshot.status.ongoingOperationLabel)")
                    .font(AppFont.bodySemibold)
                Text(snapshot.changes.conflicts.isEmpty
                     ? "请完成当前操作或点击右侧中止以恢复干净状态。"
                     : "检测到 \(snapshot.changes.conflicts.count) 个冲突文件，解决后暂存即可继续提交，或直接中止操作。")
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("中止操作", role: .destructive) {
                showAbortConflictConfirm = true
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isOperating)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.orange.opacity(colorScheme == .dark ? 0.16 : 0.10), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.35), lineWidth: AppStroke.hairline)
        )
    }

    // MARK: - SubTab 1: 变更与提交（左右双栏 + 结构化彩色 Diff + 底部提交区）

    private var filteredStaged: [GitFileChangeItem] {
        filterChanges(snapshot.changes.staged)
    }

    private var filteredUnstaged: [GitFileChangeItem] {
        filterChanges(snapshot.changes.unstaged)
    }

    private var filteredConflicts: [GitFileChangeItem] {
        filterChanges(snapshot.changes.conflicts)
    }

    private func filterChanges(_ items: [GitFileChangeItem]) -> [GitFileChangeItem] {
        let q = changeFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return items }
        return items.filter { $0.path.localizedCaseInsensitiveContains(q) }
    }

    private var changesAndCommitView: some View {
        HSplitView {
            // 左侧：文件变更列表 + 提交区
            VStack(spacing: 0) {
                // 搜索筛选栏
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    TextField("筛选变更文件...", text: $changeFilter)
                        .textFieldStyle(.plain)
                        .font(AppFont.secondary)
                    if !changeFilter.isEmpty {
                        SearchClearButton(text: $changeFilter)
                    }
                    Button {
                        Task { await reloadAll(fetchRemote: false) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("刷新工作区状态")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                        .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                )
                .padding(12)

                if snapshot.changes.isClean {
                    VStack(spacing: 10) {
                        Spacer()
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(.green.opacity(0.85))
                        Text("工作区非常干净")
                            .font(AppFont.sectionTitle)
                        Text("当前没有待提交的文件修改，随时可以切分支或打包发布。")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 20)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            if !filteredConflicts.isEmpty {
                                changeSectionHeader(
                                    title: "合并冲突",
                                    count: filteredConflicts.count,
                                    tint: .red,
                                    actionTitle: nil,
                                    action: {}
                                )
                                ForEach(filteredConflicts) { item in
                                    changeFileRow(item)
                                }
                            }

                            changeSectionHeader(
                                title: "已暂存变更",
                                count: filteredStaged.count,
                                tint: .green,
                                actionTitle: snapshot.changes.staged.isEmpty ? nil : "全部撤回",
                                action: { Task { await performUnstageAll() } }
                            )
                            if filteredStaged.isEmpty {
                                Text("暂未暂存任何文件（点击下方「+」或「全部暂存」）")
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                            } else {
                                ForEach(filteredStaged) { item in
                                    changeFileRow(item)
                                }
                            }

                            changeSectionHeader(
                                title: "未暂存变更",
                                count: filteredUnstaged.count,
                                tint: .orange,
                                actionTitle: snapshot.changes.unstaged.isEmpty ? nil : "全部暂存",
                                action: { Task { await performStageAll() } }
                            )
                            if filteredUnstaged.isEmpty {
                                Text("没有未暂存的修改")
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                            } else {
                                ForEach(filteredUnstaged) { item in
                                    changeFileRow(item)
                                }
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                    }
                }

                Divider()

                commitComposerPanel
                    .padding(12)
            }
            .frame(minWidth: 280, idealWidth: 326, maxWidth: 420)

            // 右侧：结构化 Diff 预览器
            diffViewerPane
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func changeSectionHeader(
        title: String,
        count: Int,
        tint: Color,
        actionTitle: String?,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(tint)
                .frame(width: 7, height: 7)
            Text("\(title) (\(count))")
                .font(AppFont.caption)
                .foregroundStyle(.secondary)
            Spacer()
            if let actionTitle {
                Button(actionTitle, action: action)
                    .buttonStyle(.link)
                    .font(AppFont.caption)
                    .disabled(isOperating)
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }

    private func changeFileRow(_ item: GitFileChangeItem) -> some View {
        let isSelected = selectedChange?.id == item.id
        let badgeTint = changeBadgeColor(item.kind)

        return HStack(spacing: 8) {
            Button {
                selectChangeItem(item)
            } label: {
                HStack(spacing: 8) {
                    Text(item.kind.badge)
                        .font(AppFont.code(10.5, weight: .bold))
                        .foregroundStyle(badgeTint)
                        .frame(width: 18, height: 18)
                        .background(badgeTint.opacity(0.14), in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(item.fileName)
                            .font(isSelected ? AppFont.bodySemibold : AppFont.bodyMedium)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if !item.directoryPath.isEmpty {
                            Text(item.directoryPath)
                                .font(AppFont.micro)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if item.kind != .unmerged {
                Button {
                    Task {
                        if item.isStaged {
                            await performUnstage(item)
                        } else {
                            await performStage(item)
                        }
                    }
                } label: {
                    Image(systemName: item.isStaged ? "minus.circle" : "plus.circle")
                        .font(.system(size: 13.5))
                        .foregroundStyle(item.isStaged ? .orange : .green)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isOperating)
                .help(item.isStaged ? "撤回暂存" : "暂存此文件")
            } else {
                Button("标记已解决") {
                    Task { await performStage(item) }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(isOperating)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            isSelected ? store.accentPalette.color.opacity(colorScheme == .dark ? 0.20 : 0.12) : Color.primary.opacity(0.025),
            in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                .strokeBorder(isSelected ? store.accentPalette.color.opacity(0.42) : AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
        )
        .contextMenu {
            if item.kind == .unmerged {
                Button("采用当前分支版本 (Ours)") {
                    Task { await performResolveConflict(item, strategy: .ours) }
                }
                Button("采用传入分支版本 (Theirs)") {
                    Task { await performResolveConflict(item, strategy: .theirs) }
                }
                Button("标记已手动解决（暂存）") {
                    Task { await performStage(item) }
                }
            } else if item.isStaged {
                Button("撤回暂存") { Task { await performUnstage(item) } }
            } else {
                Button("暂存文件") { Task { await performStage(item) } }
            }
            Divider()
            Button("使用默认应用打开") { openRepoFile(relativePath: item.path) }
            Button("在 Finder 中显示") { revealRepoFile(relativePath: item.path) }
            Button("复制相对路径") {
                ClipboardHelper.copy(item.path)
                store.showToast("已复制路径：\(item.path)")
            }
            if !item.isStaged && item.kind != .unmerged {
                Divider()
                Button(item.kind == .untracked ? "删除未跟踪文件..." : "丢弃本地修改...", role: .destructive) {
                    pendingDiscardItem = item
                }
            }
        }
    }

    private var commitComposerPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 常用提交前缀胶囊
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(["feat: ", "fix: ", "perf: ", "refactor: ", "chore: "], id: \.self) { prefix in
                        Button(prefix.trimmingCharacters(in: .whitespaces)) {
                            if !commitSummary.hasPrefix(prefix) {
                                commitSummary = prefix + commitSummary
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
            }

            TextField("提交标题（必填，建议 40 字以内）", text: $commitSummary)
                .textFieldStyle(.roundedBorder)
                .font(AppFont.body)

            TextEditor(text: $commitBody)
                .font(AppFont.captionRegular)
                .frame(height: 52)
                .padding(4)
                .scrollContentBackground(.hidden)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                        .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                )
                .overlay(alignment: .topLeading) {
                    if commitBody.isEmpty {
                        Text("详细说明（可选）")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 7)
                            .allowsHitTesting(false)
                    }
                }

            HStack(spacing: 8) {
                if snapshot.hasCommits {
                    Toggle("修正上次提交 (Amend)", isOn: $amendLastCommit)
                        .toggleStyle(.checkbox)
                        .font(AppFont.captionRegular)
                        .onChange(of: amendLastCommit) { _, enabled in
                            guard enabled, commitSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                            Task {
                                if let last = await GitService.lastCommitMessage(at: project.rootPath), amendLastCommit {
                                    commitSummary = last.summary
                                    if commitBody.isEmpty { commitBody = last.body }
                                }
                            }
                        }
                } else {
                    Text("首次提交（Initial Commit）")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("⌘↩")
                    .font(AppFont.code(10.5))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Button {
                    Task { await performCommit(andPush: false) }
                } label: {
                    Text(commitButtonTitle(push: false))
                        .font(AppFont.bodySemibold)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(TactilePrimaryButtonStyle(accent: store.accentPalette.color, cornerRadius: AppRadius.input))
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canSubmitCommit)
                .help("提交已暂存的变更 (⌘↩)")

                Button {
                    Task { await performCommit(andPush: true) }
                } label: {
                    Text("提交并推送")
                        .font(AppFont.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .fixedSize()
                .disabled(!canSubmitCommit || snapshot.remotes.isEmpty)
                .help(snapshot.remotes.isEmpty ? "尚未配置远程仓库，请先添加远端后再使用提交并推送" : "提交后立即推送到远端")
            }
        }
    }

    private var canSubmitCommit: Bool {
        let hasText = !commitSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasStagedOrAmend = !snapshot.changes.staged.isEmpty || amendLastCommit
        return hasText && hasStagedOrAmend && !isOperating
    }

    private func commitButtonTitle(push: Bool) -> String {
        if amendLastCommit { return push ? "修正并推送" : "修正提交" }
        let count = snapshot.changes.staged.count
        return count > 0 ? "提交 (\(count) 文件)" : "提交"
    }

    // MARK: - 右侧结构化 Diff 阅读器

    private var diffViewerPane: some View {
        VStack(spacing: 0) {
            if let item = selectedChange {
                HStack(spacing: 10) {
                    Text(item.kind.badge)
                        .font(AppFont.code(11, weight: .bold))
                        .foregroundStyle(changeBadgeColor(item.kind))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(changeBadgeColor(item.kind).opacity(0.14), in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))

                    Text(item.displayPath)
                        .font(AppFont.code(12.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)

                    StatusPill(text: item.isStaged ? "暂存区" : "工作区", tint: item.isStaged ? .green : .orange)

                    if currentDiff.additionsCount > 0 || currentDiff.deletionsCount > 0 {
                        HStack(spacing: 5) {
                            Text("+\(currentDiff.additionsCount)")
                                .foregroundStyle(.green)
                            Text("-\(currentDiff.deletionsCount)")
                                .foregroundStyle(.red)
                        }
                        .font(AppFont.code(11.5, weight: .semibold))
                        .fixedSize()
                    }

                    Spacer()

                    Button {
                        openRepoFile(relativePath: item.path)
                    } label: {
                        Image(systemName: "arrow.up.forward.square")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("用默认编辑器打开该文件")

                    if item.kind == .unmerged {
                        Menu("解决冲突") {
                            Button("采用当前分支版本 (Ours)") {
                                Task { await performResolveConflict(item, strategy: .ours) }
                            }
                            Button("采用传入分支版本 (Theirs)") {
                                Task { await performResolveConflict(item, strategy: .theirs) }
                            }
                            Divider()
                            Button("标记为已手动解决") {
                                Task { await performStage(item) }
                            }
                        }
                        .menuStyle(.borderedButton)
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(isOperating)
                    } else {
                        if !item.isStaged {
                            Button(role: .destructive) {
                                pendingDiscardItem = item
                            } label: {
                                Image(systemName: "arrow.uturn.backward")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isOperating)
                            .help(item.kind == .untracked ? "删除未跟踪文件..." : "丢弃此文件的本地修改...")
                        }

                        Button(item.isStaged ? "撤回暂存" : "暂存文件") {
                            Task {
                                if item.isStaged { await performUnstage(item) }
                                else { await performStage(item) }
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(isOperating)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(colorScheme == .dark ? Color.black.opacity(0.18) : Color.white.opacity(0.55))

                Divider()

                if isLoadingDiff {
                    VStack {
                        Spacer()
                        ProgressView("正在加载文件差异...")
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    GitStructuredDiffView(
                        document: currentDiff,
                        allowHunkActions: !currentDiff.isUntrackedPreview && item.kind != .unmerged && !isOperating,
                        onHunkAction: { hunkIndex in
                            Task { await performHunkAction(hunkIndex: hunkIndex, reverse: item.isStaged) }
                        }
                    )
                }
            } else {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary.opacity(0.65))
                    Text("选择左侧文件查看差异")
                        .font(AppFont.sectionTitle)
                        .foregroundStyle(.secondary)
                    Text("支持逐行红绿高亮、Hunk 块级暂存/撤回，以及右键快捷打开或丢弃更改。")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - SubTab 2: 分支与远端

    private var branchesAndRemotesView: some View {
        let locals = snapshot.branches.filter {
            !$0.isRemote && (branchFilter.isEmpty || $0.name.localizedCaseInsensitiveContains(branchFilter))
        }
        let remotes = snapshot.branches.filter {
            $0.isRemote && (branchFilter.isEmpty || $0.name.localizedCaseInsensitiveContains(branchFilter))
        }

        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // 顶部搜索 + 新建分支栏
                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("搜索本地或远程分支...", text: $branchFilter)
                            .textFieldStyle(.plain)
                            .font(AppFont.body)
                        if !branchFilter.isEmpty {
                            SearchClearButton(text: $branchFilter)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                            .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                    )

                    Button {
                        newBranchName = ""
                        newBranchStartPoint = nil
                        showCreateBranchSheet = true
                    } label: {
                        Label("新建分支", systemImage: "plus")
                            .font(AppFont.caption)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(TactilePrimaryButtonStyle(accent: store.accentPalette.color, cornerRadius: AppRadius.input))
                    .fixedSize()
                    .disabled(isOperating)
                }

                // 本地分支卡片
                SurfaceCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeaderRow(
                            title: "本地分支（\(locals.count)）",
                            subtitle: "安全切分支受脏工作区保护，切换后自动重扫 Xcode 工程配置",
                            icon: "arrow.triangle.branch"
                        ) {}

                        if locals.isEmpty {
                            Text("没有匹配的本地分支")
                                .font(AppFont.captionRegular)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 8)
                        } else {
                            VStack(spacing: 6) {
                                ForEach(locals) { branch in
                                    branchRow(branch)
                                }
                            }
                        }
                    }
                }

                // 远程分支卡片
                if !remotes.isEmpty {
                    SurfaceCard(padding: 16) {
                        VStack(alignment: .leading, spacing: 10) {
                            SectionHeaderRow(
                                title: "尚未检出的远程分支（\(remotes.count)）",
                                subtitle: "点击「检出」将在本地创建同名跟踪分支并自动切换",
                                icon: "icloud.and.arrow.down"
                            ) {
                                Button {
                                    Task { await performFetch() }
                                } label: {
                                    Label("同步远程分支", systemImage: "arrow.triangle.2.circlepath")
                                        .font(AppFont.caption)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(isOperating || snapshot.remotes.isEmpty)
                            }

                            VStack(spacing: 6) {
                                ForEach(remotes) { branch in
                                    branchRow(branch)
                                }
                            }
                        }
                    }
                }

                // 远程仓库管理卡片
                SurfaceCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeaderRow(
                            title: "远程仓库配置（\(snapshot.remotes.count)）",
                            subtitle: "原生支持 HTTPS（钥匙串凭据）与 SSH 读写同步",
                            icon: "network"
                        ) {
                            Button {
                                editingRemote = nil
                                newRemoteName = snapshot.remotes.isEmpty ? "origin" : ""
                                newRemoteURL = ""
                                showAddRemoteSheet = true
                            } label: {
                                Label("添加远端", systemImage: "plus")
                                    .font(AppFont.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        if snapshot.remotes.isEmpty {
                            Text("当前仓库尚未配置任何远程仓库，点击右上角「添加远端」绑定 GitHub / GitLab / Gitee 地址。")
                                .font(AppFont.captionRegular)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 6)
                        } else {
                            VStack(spacing: 8) {
                                ForEach(snapshot.remotes) { remote in
                                    HStack(spacing: 10) {
                                        StatusPill(text: remote.name, tint: store.accentPalette.color)
                                        StatusPill(text: remote.protocolLabel, tint: remote.protocolLabel == "SSH" ? .purple : .blue)
                                        Text(remote.fetchURL)
                                            .font(AppFont.code(12))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                            .textSelection(.enabled)
                                        Spacer()
                                        Button {
                                            ClipboardHelper.copy(remote.fetchURL)
                                            store.showToast("已复制远端地址")
                                        } label: {
                                            Image(systemName: "doc.on.doc")
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                        .help("复制远端仓库地址")
                                        Button("修改") {
                                            editingRemote = remote
                                            newRemoteName = remote.name
                                            newRemoteURL = remote.fetchURL
                                            showAddRemoteSheet = true
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                        Button("移除", role: .destructive) {
                                            pendingRemoveRemote = remote
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                                }
                            }
                        }
                    }
                }
            }
            .padding(AppSpacing.pagePadding)
        }
    }

    private func branchRow(_ branch: GitBranchItem) -> some View {
        HStack(spacing: 10) {
            Image(systemName: branch.isCurrent ? "checkmark.circle.fill" : (branch.isRemote ? "cloud" : "arrow.triangle.branch"))
                .foregroundStyle(branch.isCurrent ? .green : (branch.isRemote ? .teal : .secondary))
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(branch.name)
                        .font(branch.isCurrent ? AppFont.bodySemibold : AppFont.bodyMedium)
                        .lineLimit(1)
                    if branch.isCurrent {
                        StatusPill(text: "当前", tint: .green)
                    }
                    if !branch.upstream.isEmpty {
                        Text("→ \(branch.upstream)")
                            .font(AppFont.micro)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                HStack(spacing: 6) {
                    Text(branch.shortHash)
                        .font(AppFont.code(11))
                        .foregroundStyle(.secondary)
                    Text(branch.subject)
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text("· \(branch.relativeDate)")
                        .font(AppFont.micro)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }

            Spacer(minLength: 8)

            if branch.isCurrent {
                if !branch.name.isEmpty && branch.name != "HEAD" {
                    Button("重命名") {
                        renameBranchTargetName = branch.name
                        showRenameBranchSheet = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(isOperating || isProjectBuilding)
                }
            } else {
                Button(branch.isRemote ? "检出" : "切换") {
                    if snapshot.status.hasUncommittedChanges {
                        pendingSwitchWithStashBranch = branch
                    } else {
                        Task { await performSwitchBranch(branch, stashFirst: false) }
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .disabled(isOperating || isProjectBuilding)

                if !branch.isRemote {
                    Button("合并到当前") {
                        Task { await performMergeBranch(branch) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(isOperating || isProjectBuilding || snapshot.status.hasUncommittedChanges)

                    Button(role: .destructive) {
                        pendingDeleteBranch = branch
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isOperating)
                    .help("删除本地分支")
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            branch.isCurrent ? Color.green.opacity(colorScheme == .dark ? 0.12 : 0.08) : Color.primary.opacity(0.025),
            in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                .strokeBorder(branch.isCurrent ? Color.green.opacity(0.32) : AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
        )
    }

    // MARK: - SubTab 3: 提交历史与发版日志联动

    private var commitHistoryView: some View {
        HSplitView {
            // 左侧提交列表
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜索提交说明...", text: $commitSearch)
                        .textFieldStyle(.plain)
                        .font(AppFont.secondary)
                        .onSubmit { Task { await loadCommits() } }
                    if !commitSearch.isEmpty {
                        SearchClearButton(text: $commitSearch)
                            .onChange(of: commitSearch) { _, val in
                                if val.isEmpty { Task { await loadCommits() } }
                            }
                    }
                    Button("搜索") { Task { await loadCommits() } }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    Button {
                        Task { await loadCommits() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("刷新提交历史")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                        .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                )
                .padding(12)

                if isLoadingCommits && commits.isEmpty {
                    VStack {
                        Spacer()
                        ProgressView("正在加载提交历史...")
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if commits.isEmpty {
                    VStack(spacing: 8) {
                        Spacer()
                        Text("暂无匹配的提交记录")
                            .font(AppFont.bodyMedium)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 5) {
                            ForEach(commits) { commit in
                                commitListRow(commit)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                    }
                }
            }
            .frame(minWidth: 300, idealWidth: 360, maxWidth: 460)

            // 右侧提交详情
            commitDetailPane
                .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            if commits.isEmpty {
                Task { await loadCommits() }
            }
        }
    }

    private func commitListRow(_ commit: GitCommitRecord) -> some View {
        let isSelected = selectedCommit?.id == commit.id
        let isRangeBaseline = rangeBaselineCommit?.hash == commit.hash
        return Button {
            selectCommit(commit)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(commit.subject)
                    .font(isSelected ? AppFont.bodySemibold : AppFont.bodyMedium)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if !commit.decorations.isEmpty || isRangeBaseline {
                    FlowLayout(spacing: 4) {
                        if isRangeBaseline {
                            StatusPill(text: "区间起点", icon: "flag.fill", tint: .orange)
                        }
                        ForEach(commit.decorations.prefix(4), id: \.self) { ref in
                            StatusPill(
                                text: ref,
                                tint: ref.contains("tag:") ? .orange : (ref.contains("HEAD") ? .green : store.accentPalette.color)
                            )
                        }
                    }
                }

                HStack(spacing: 6) {
                    Text(commit.shortHash)
                        .font(AppFont.code(11, weight: .semibold))
                        .foregroundStyle(store.accentPalette.readableForeground(for: colorScheme))
                    Text(commit.authorName)
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Text(commit.relativeDate)
                        .font(AppFont.micro)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                isSelected ? store.accentPalette.color.opacity(colorScheme == .dark ? 0.20 : 0.12) : Color.primary.opacity(0.025),
                in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                    .strokeBorder(isSelected ? store.accentPalette.color.opacity(0.42) : AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var commitDetailPane: some View {
        VStack(spacing: 0) {
            if let commit = selectedCommit {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(commit.subject)
                                .font(AppFont.sectionTitle)
                                .textSelection(.enabled)
                            if !commit.body.isEmpty {
                                Text(commit.body)
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                            HStack(spacing: 10) {
                                Text("\(commit.authorName) <\(commit.authorEmail)>")
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.secondary)
                                Text("· \(commit.isoDate) (\(commit.relativeDate))")
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button {
                            ClipboardHelper.copy(commit.hash)
                            store.showToast("已复制完整 Commit Hash：\(commit.shortHash)")
                        } label: {
                            Label(commit.shortHash, systemImage: "doc.on.doc")
                                .font(AppFont.code(11.5, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                    }

                    FlowLayout(spacing: 7) {
                        Button {
                            Task { await generateChangelogFromCommit(commit, untilCommit: "HEAD") }
                        } label: {
                            Label("从此提交至今生成打包日志 →", systemImage: "sparkles")
                                .font(AppFont.caption)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                        }
                        .buttonStyle(TactilePrimaryButtonStyle(accent: store.accentPalette.color, cornerRadius: AppRadius.input))

                        if let base = rangeBaselineCommit, base.hash != commit.hash {
                            Button {
                                Task { await generateChangelogFromCommit(base, untilCommit: commit.hash) }
                            } label: {
                                Label("生成区间日志 (\(base.shortHash)..\(commit.shortHash)) →", systemImage: "text.badge.checkmark")
                                    .font(AppFont.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button("清除起点") {
                                rangeBaselineCommit = nil
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        } else {
                            Button {
                                rangeBaselineCommit = commit
                                store.showToast("已将 \(commit.shortHash) 设为区间起点，选择更晚提交即可生成区间日志")
                            } label: {
                                Label(rangeBaselineCommit?.hash == commit.hash ? "已设为区间起点" : "设为区间起点", systemImage: "flag")
                                    .font(AppFont.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        Button {
                            newBranchName = ""
                            newBranchStartPoint = commit.hash
                            showCreateBranchSheet = true
                        } label: {
                            Label("从此提交建分支", systemImage: "arrow.triangle.branch")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            newTagTargetCommit = commit.hash
                            activeSubTab = .stashAndTags
                        } label: {
                            Label("打标签", systemImage: "tag")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            pendingRevertCommit = commit
                        } label: {
                            Label("安全 Revert", systemImage: "arrow.uturn.backward")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isOperating || snapshot.status.hasUncommittedChanges)
                    }
                }
                .padding(14)
                .background(colorScheme == .dark ? Color.black.opacity(0.18) : Color.white.opacity(0.55))

                Divider()

                if isLoadingCommitDetail {
                    VStack {
                        Spacer()
                        ProgressView("正在加载提交变更...")
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let detail = selectedCommitDetail {
                    VStack(spacing: 0) {
                        if !detail.files.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    Button {
                                        selectedCommitFilePath = nil
                                        selectedCommitFileDiff = nil
                                    } label: {
                                        Text("全部 (\(detail.files.count))")
                                            .font(AppFont.caption)
                                            .foregroundStyle(selectedCommitFilePath == nil ? store.accentPalette.readableForeground(for: colorScheme) : .secondary)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(
                                                selectedCommitFilePath == nil ? store.accentPalette.color.opacity(0.16) : Color.primary.opacity(0.04),
                                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            )
                                    }
                                    .buttonStyle(.plain)

                                    ForEach(detail.files.prefix(30)) { file in
                                        let isFocused = selectedCommitFilePath == file.path
                                        Button {
                                            if isFocused {
                                                selectedCommitFilePath = nil
                                                selectedCommitFileDiff = nil
                                            } else {
                                                selectedCommitFilePath = file.path
                                                let hash = detail.commit.hash
                                                let path = file.path
                                                Task {
                                                    let doc = await GitService.loadCommitFileDiff(at: project.rootPath, commitHash: hash, filePath: path)
                                                    if selectedCommit?.hash == hash && selectedCommitFilePath == path {
                                                        selectedCommitFileDiff = doc
                                                    }
                                                }
                                            }
                                        } label: {
                                            HStack(spacing: 4) {
                                                Text(file.status.badge)
                                                    .font(AppFont.code(10, weight: .bold))
                                                    .foregroundStyle(changeBadgeColor(file.status))
                                                Text(URL(fileURLWithPath: file.path).lastPathComponent)
                                                    .font(AppFont.code(11))
                                                    .lineLimit(1)
                                                if let add = file.additions, add > 0 {
                                                    Text("+\(add)").font(AppFont.code(10)).foregroundStyle(.green)
                                                }
                                                if let del = file.deletions, del > 0 {
                                                    Text("-\(del)").font(AppFont.code(10)).foregroundStyle(.red)
                                                }
                                            }
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(
                                                isFocused ? store.accentPalette.color.opacity(0.18) : Color.primary.opacity(0.04),
                                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                    .strokeBorder(isFocused ? store.accentPalette.color.opacity(0.45) : Color.clear, lineWidth: AppStroke.hairline)
                                            )
                                        }
                                        .buttonStyle(.plain)
                                        .help("点击仅查看 \(file.path) 的变更差异")
                                    }
                                    if detail.files.count > 30 {
                                        Text("共 \(detail.files.count) 个文件")
                                            .font(AppFont.captionRegular)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                            }
                            .background(colorScheme == .dark ? Color.black.opacity(0.14) : Color.white.opacity(0.42))
                            Divider()
                        }

                        GitStructuredDiffView(
                            document: selectedCommitFileDiff ?? detail.diffDocument,
                            allowHunkActions: false,
                            onHunkAction: { _ in }
                        )
                    }
                }
            } else {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary.opacity(0.65))
                    Text("选择左侧提交查看改动与 Diff")
                        .font(AppFont.sectionTitle)
                        .foregroundStyle(.secondary)
                    Text("选中任意历史提交后，可一键提取该提交至今的变更日志并自动填入打包工作台。")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - SubTab 4: 贮藏与标签

    private var stashAndTagsView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // 贮藏管理卡片
                SurfaceCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeaderRow(
                            title: "工作区贮藏（Stash · \(snapshot.stashes.count)）",
                            subtitle: "临时保存未提交改动，切分支或修复紧急 Bug 后一键恢复",
                            icon: "tray.full.fill"
                        ) {}

                        HStack(spacing: 8) {
                            TextField("贮藏备注（可选，例如：登录页重构草稿）", text: $stashMessage)
                                .textFieldStyle(.roundedBorder)
                            Toggle("含未跟踪文件", isOn: $stashIncludeUntracked)
                                .toggleStyle(.checkbox)
                                .fixedSize()
                            Button {
                                Task { await performCreateStash() }
                            } label: {
                                Text("创建贮藏")
                                    .font(AppFont.caption)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                            }
                            .buttonStyle(TactilePrimaryButtonStyle(accent: store.accentPalette.color, cornerRadius: AppRadius.input))
                            .fixedSize()
                            .disabled(isOperating || snapshot.changes.isClean)
                        }

                        if snapshot.stashes.isEmpty {
                            Text("当前暂无贮藏记录")
                                .font(AppFont.captionRegular)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 6)
                        } else {
                            VStack(spacing: 7) {
                                ForEach(snapshot.stashes) { stash in
                                    VStack(alignment: .leading, spacing: 8) {
                                        HStack(spacing: 10) {
                                            StatusPill(text: stash.ref, tint: .purple)
                                            if !stash.branch.isEmpty {
                                                StatusPill(text: stash.branch, tint: .teal)
                                            }
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(stash.message)
                                                    .font(AppFont.bodyMedium)
                                                    .lineLimit(1)
                                                Text(stash.relativeDate)
                                                    .font(AppFont.micro)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            Button(selectedStash?.id == stash.id ? "收起差异" : "预览") {
                                                if selectedStash?.id == stash.id {
                                                    selectedStash = nil
                                                } else {
                                                    selectedStash = stash
                                                    Task { selectedStashDiff = await GitService.loadStashDiff(at: project.rootPath, ref: stash.ref) }
                                                }
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)

                                            Button("应用") {
                                                Task { await performApplyStash(stash, pop: false) }
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                            .disabled(isOperating)

                                            Button("弹出") {
                                                Task { await performApplyStash(stash, pop: true) }
                                            }
                                            .buttonStyle(.borderedProminent)
                                            .tint(store.accentPalette.color)
                                            .controlSize(.small)
                                            .disabled(isOperating)

                                            Button(role: .destructive) {
                                                pendingDropStash = stash
                                            } label: {
                                                Image(systemName: "trash")
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                            .disabled(isOperating)
                                        }

                                        if selectedStash?.id == stash.id {
                                            GitStructuredDiffView(
                                                document: selectedStashDiff,
                                                allowHunkActions: false,
                                                onHunkAction: { _ in }
                                            )
                                            .frame(height: 220)
                                            .clipShape(RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                                    .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                                            )
                                        }
                                    }
                                    .padding(10)
                                    .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                            .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                                    )
                                }
                            }
                        }
                    }
                }

                // 标签管理卡片
                SurfaceCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeaderRow(
                            title: "版本标签（Tags · \(snapshot.tags.count)）",
                            subtitle: "快速按当前工程版本号创建发版标签并推送到远端",
                            icon: "tag.fill"
                        ) {
                            if let ver = project.lastScan?.marketingVersion, !ver.isEmpty {
                                Button("填入当前版本 v\(ver)") {
                                    newTagName = "v\(ver)"
                                    newTagMessage = "Release v\(ver)"
                                    newTagTargetCommit = nil
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }

                        HStack(spacing: 8) {
                            TextField("标签名（如 v1.9.0）", text: $newTagName)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 170)
                            TextField("附注说明（可选，填写即创建附注标签）", text: $newTagMessage)
                                .textFieldStyle(.roundedBorder)
                            if let target = newTagTargetCommit {
                                StatusPill(text: "指向 \(target.prefix(7))", tint: .orange)
                                Button {
                                    newTagTargetCommit = nil
                                } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            Button {
                                Task { await performCreateTag() }
                            } label: {
                                Text("创建标签")
                                    .font(AppFont.caption)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                            }
                            .buttonStyle(TactilePrimaryButtonStyle(accent: store.accentPalette.color, cornerRadius: AppRadius.input))
                            .fixedSize()
                            .disabled(isOperating || newTagName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        if snapshot.tags.isEmpty {
                            Text("当前仓库暂无标签")
                                .font(AppFont.captionRegular)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 6)
                        } else {
                            VStack(spacing: 6) {
                                ForEach(snapshot.tags.prefix(50)) { tag in
                                    HStack(spacing: 10) {
                                        StatusPill(text: tag.name, icon: "tag.fill", tint: .orange)
                                        if tag.isAnnotated {
                                            StatusPill(text: "附注", tint: .indigo)
                                        }
                                        Text(tag.shortHash)
                                            .font(AppFont.code(11.5))
                                            .foregroundStyle(.secondary)
                                        Text(tag.subject)
                                            .font(AppFont.captionRegular)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(tag.relativeDate)
                                            .font(AppFont.micro)
                                            .foregroundStyle(.secondary)
                                            .fixedSize()
                                        Button("推送") {
                                            Task { await performPushTag(tag) }
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                        .disabled(isOperating || snapshot.remotes.isEmpty)
                                        Button(role: .destructive) {
                                            pendingDeleteTag = tag
                                        } label: {
                                            Image(systemName: "trash")
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                        .disabled(isOperating)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                                }
                            }
                        }
                    }
                }
            }
            .padding(AppSpacing.pagePadding)
        }
    }

    // MARK: - 非 Git 仓库引导空态

    private var nonGitRepositoryEmptyState: some View {
        VStack(spacing: 16) {
            Spacer()
            StudioSectionBadge(
                icon: "arrow.triangle.branch",
                customColors: [Color(red: 0.96, green: 0.46, blue: 0.20), Color(red: 0.78, green: 0.26, blue: 0.10)],
                size: 54
            )
            Text("「\(project.displayTitle)」尚未初始化 Git 仓库")
                .font(AppFont.pageTitle)
            Text("初始化本地 Git 仓库后，即可在此进行文件暂存、彩色 Diff 审阅、分支切换、远端同步与自动提取发版更新说明。")
                .font(AppFont.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            HStack(spacing: 10) {
                Button {
                    Task { await performInitRepo() }
                } label: {
                    Label("初始化 Git 仓库 (main)", systemImage: "plus.circle.fill")
                        .font(AppFont.bodySemibold)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }
                .buttonStyle(TactilePrimaryButtonStyle(accent: store.accentPalette.color, cornerRadius: AppRadius.input))
                .disabled(isOperating)

                Button("在终端中打开") {
                    store.openInTerminal(path: project.rootPath)
                }
                .buttonStyle(.bordered)
            }
            Spacer()
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 弹窗（新建分支 / 远端配置）

    private var createBranchSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("新建本地分支")
                .font(AppFont.pageTitle)
            Text(newBranchStartPoint.map { "基于提交 \($0.prefix(7)) 创建并自动切换" } ?? "基于当前分支 \(snapshot.status.currentBranch) 创建并自动切换")
                .font(AppFont.secondary)
                .foregroundStyle(.secondary)
            TextField("分支名称，例如 feature/login-v2 或 release/1.9.0", text: $newBranchName)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { showCreateBranchSheet = false }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("创建并切换") {
                    let name = newBranchName
                    let start = newBranchStartPoint
                    showCreateBranchSheet = false
                    Task { await performCreateBranch(name: name, startPoint: start) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(newBranchName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
        .environment(\.colorScheme, store.resolvedColorScheme)
        .preferredColorScheme(store.resolvedColorScheme)
    }

    private var renameBranchSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("重命名当前分支")
                .font(AppFont.pageTitle)
            Text("当前分支：\(snapshot.status.currentBranch)")
                .font(AppFont.secondary)
                .foregroundStyle(.secondary)
            TextField("新的分支名称", text: $renameBranchTargetName)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { showRenameBranchSheet = false }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("确认重命名") {
                    let target = renameBranchTargetName
                    showRenameBranchSheet = false
                    Task { await performRenameCurrentBranch(to: target) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(renameBranchTargetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || renameBranchTargetName.trimmingCharacters(in: .whitespacesAndNewlines) == snapshot.status.currentBranch)
            }
        }
        .padding(20)
        .frame(width: 420)
        .environment(\.colorScheme, store.resolvedColorScheme)
        .preferredColorScheme(store.resolvedColorScheme)
    }

    private func remoteEditorSheet(isEditing: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isEditing ? "修改远程仓库地址" : "添加远程仓库")
                .font(AppFont.pageTitle)
            TextField("远端名称（如 origin）", text: $newRemoteName)
                .textFieldStyle(.roundedBorder)
                .disabled(isEditing)
            TextField("HTTPS 或 SSH 地址（如 https://github.com/org/repo.git）", text: $newRemoteURL)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { showAddRemoteSheet = false }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    let name = newRemoteName
                    let url = newRemoteURL
                    let editing = isEditing
                    showAddRemoteSheet = false
                    Task { await performSaveRemote(name: name, url: url, isEditing: editing) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(newRemoteName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || newRemoteURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
        .environment(\.colorScheme, store.resolvedColorScheme)
        .preferredColorScheme(store.resolvedColorScheme)
    }

    // MARK: - 交互动作实现

    private func changeBadgeColor(_ kind: GitChangeKind) -> Color {
        switch kind {
        case .added: return .green
        case .modified: return .orange
        case .deleted: return .red
        case .renamed, .copied: return .blue
        case .untracked: return .teal
        case .unmerged: return .pink
        }
    }

    private func resetProjectScopedState() {
        snapshot = GitWorkbenchSnapshot()
        isLoading = true
        changeFilter = ""
        selectedChange = nil
        currentDiff = GitDiffDocument(filePath: "", isStaged: false)
        commitSummary = ""
        commitBody = ""
        amendLastCommit = false
        branchFilter = ""
        commits = []
        commitSearch = ""
        selectedCommit = nil
        selectedCommitDetail = nil
        selectedCommitFilePath = nil
        selectedCommitFileDiff = nil
        rangeBaselineCommit = nil
        selectedStash = nil
        selectedStashDiff = GitDiffDocument(filePath: "", isStaged: false)
        newTagName = ""
        newTagMessage = ""
        newTagTargetCommit = nil
        newBranchStartPoint = nil
    }

    private func reloadAll(fetchRemote: Bool) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        isLoading = snapshot.branches.isEmpty && !snapshot.status.isGitRepo
        if fetchRemote {
            _ = await GitService.fetchRemote(at: project.rootPath)
        }
        let loaded = await GitService.loadWorkbenchSnapshot(at: project.rootPath)
        snapshot = loaded
        isLoading = false
        if !loaded.hasCommits && amendLastCommit {
            amendLastCommit = false
        }
        syncProjectStatusBadge(with: loaded.status)

        // 保持或自动选中第一个可见变更文件
        let allItems = loaded.changes.conflicts + loaded.changes.unstaged + loaded.changes.staged
        if let current = selectedChange, let matched = allItems.first(where: { $0.id == current.id }) {
            selectedChange = matched
            await loadDiff(for: matched)
        } else if let first = allItems.first {
            selectedChange = first
            await loadDiff(for: first)
        } else {
            selectedChange = nil
            currentDiff = GitDiffDocument(filePath: "", isStaged: false)
        }

        if activeSubTab == .history {
            await loadCommits()
        }
    }

    private func syncProjectStatusBadge(with status: GitWorkingTreeStatus) {
        guard let idx = store.projects.firstIndex(where: { $0.id == project.id }),
              var scan = store.projects[idx].lastScan else { return }
        scan.gitInfo.isGitRepo = status.isGitRepo
        if !status.currentBranch.isEmpty { scan.gitInfo.currentBranch = status.currentBranch }
        scan.gitInfo.upstreamBranch = status.upstreamBranch
        scan.gitInfo.hasUncommittedChanges = status.hasUncommittedChanges
        scan.gitInfo.modifiedFileCount = status.totalDirtyCount
        scan.gitInfo.stagedOrModifiedCount = status.stagedOrModifiedCount
        scan.gitInfo.untrackedCount = status.untrackedCount
        scan.gitInfo.changedFiles = status.changedFiles
        scan.gitInfo.behindCount = status.behindCount
        scan.gitInfo.aheadCount = status.aheadCount
        scan.gitInfo.hasOngoingGitOperation = status.hasOngoingGitOperation
        store.projects[idx].lastScan = scan
    }

    private func selectChangeItem(_ item: GitFileChangeItem) {
        selectedChange = item
        Task { await loadDiff(for: item) }
    }

    private func loadDiff(for item: GitFileChangeItem) async {
        isLoadingDiff = true
        let doc = await GitService.loadFileDiff(at: project.rootPath, item: item)
        if selectedChange?.id == item.id {
            currentDiff = doc
        }
        isLoadingDiff = false
    }

    private func performStage(_ item: GitFileChangeItem) async {
        isOperating = true
        defer { isOperating = false }
        let res = await GitService.stageFile(at: project.rootPath, path: item.path)
        if !res.succeeded { store.showToast(res.message, isError: true) }
        await reloadAll(fetchRemote: false)
    }

    private func performUnstage(_ item: GitFileChangeItem) async {
        isOperating = true
        defer { isOperating = false }
        let res = await GitService.unstageFile(at: project.rootPath, path: item.path)
        if !res.succeeded { store.showToast(res.message, isError: true) }
        await reloadAll(fetchRemote: false)
    }

    private func performStageAll() async {
        isOperating = true
        defer { isOperating = false }
        let res = await GitService.stageAll(at: project.rootPath)
        store.showToast(res.message, isError: !res.succeeded)
        await reloadAll(fetchRemote: false)
    }

    private func performUnstageAll() async {
        isOperating = true
        defer { isOperating = false }
        let res = await GitService.unstageAll(at: project.rootPath)
        store.showToast(res.message, isError: !res.succeeded)
        await reloadAll(fetchRemote: false)
    }

    private func performDiscard(_ item: GitFileChangeItem) async {
        pendingDiscardItem = nil
        isOperating = true
        defer { isOperating = false }
        let res = await GitService.discardFile(at: project.rootPath, item: item)
        store.showToast(res.message, isError: !res.succeeded)
        await reloadAll(fetchRemote: false)
    }

    private func performResolveConflict(_ item: GitFileChangeItem, strategy: GitConflictResolutionStrategy) async {
        isOperating = true
        defer { isOperating = false }
        let res = await GitService.resolveConflict(at: project.rootPath, path: item.path, strategy: strategy)
        store.showToast(res.message, isError: !res.succeeded)
        await reloadAll(fetchRemote: false)
    }

    private func performHunkAction(hunkIndex: Int, reverse: Bool) async {
        guard let patch = currentDiff.makePatch(forHunkIndex: hunkIndex) else {
            store.showToast("无法构造该代码块的补丁", isError: true)
            return
        }
        isOperating = true
        defer { isOperating = false }
        let res = await GitService.applyHunkPatch(at: project.rootPath, patch: patch, reverse: reverse)
        store.showToast(res.message, isError: !res.succeeded)
        await reloadAll(fetchRemote: false)
    }

    private func performCommit(andPush: Bool) async {
        isOperating = true
        defer { isOperating = false }
        let res = await GitService.commit(
            at: project.rootPath,
            summary: commitSummary,
            body: commitBody,
            amend: amendLastCommit
        )
        guard res.succeeded else {
            store.showToast(res.message, isError: true)
            return
        }
        commitSummary = ""
        commitBody = ""
        amendLastCommit = false
        if andPush {
            let pushRes = await GitService.pushCurrentBranch(at: project.rootPath)
            store.showToast(pushRes.succeeded ? "提交并推送成功" : "已提交到本地，但推送失败：\(pushRes.message)", isError: !pushRes.succeeded)
        } else {
            store.showToast(res.message)
        }
        await reloadAll(fetchRemote: false)
        if !commits.isEmpty { await loadCommits() }
    }

    private func performFetch() async {
        isOperating = true
        defer { isOperating = false }
        let ok = await GitService.fetchRemote(at: project.rootPath)
        store.showToast(ok ? "已同步远程仓库最新状态" : "无法连接远程仓库，请检查网络或凭据", isError: !ok)
        await reloadAll(fetchRemote: false)
    }

    private func performPull() async {
        isOperating = true
        defer { isOperating = false }
        _ = await store.pullLatestGit(for: project.id)
        await reloadAll(fetchRemote: false)
    }

    private func performPush() async {
        isOperating = true
        defer { isOperating = false }
        let res = await GitService.pushCurrentBranch(at: project.rootPath)
        store.showToast(res.message, isError: !res.succeeded)
        await reloadAll(fetchRemote: false)
    }

    private func performSwitchBranch(_ branch: GitBranchItem, stashFirst: Bool) async {
        pendingSwitchWithStashBranch = nil
        isOperating = true
        defer { isOperating = false }
        let res = await store.switchGitBranch(for: project.id, to: branch, stashFirst: stashFirst)
        if res.0 {
            store.showToast(res.1)
        }
        await reloadAll(fetchRemote: false)
    }

    private func performCreateBranch(name: String, startPoint: String?) async {
        isOperating = true
        defer { isOperating = false }
        let res = await GitService.createBranch(at: project.rootPath, name: name, fromStartPoint: startPoint, checkout: true)
        store.showToast(res.message, isError: !res.succeeded)
        if res.succeeded {
            await store.rescanProject(id: project.id, afterBranchChange: true)
        }
        await reloadAll(fetchRemote: false)
    }

    private func performRenameCurrentBranch(to newName: String) async {
        isOperating = true
        defer { isOperating = false }
        let res = await GitService.renameCurrentBranch(at: project.rootPath, to: newName)
        store.showToast(res.message, isError: !res.succeeded)
        await reloadAll(fetchRemote: false)
    }

    private func performMergeBranch(_ branch: GitBranchItem) async {
        isOperating = true
        defer { isOperating = false }
        let res = await GitService.mergeBranch(at: project.rootPath, sourceBranch: branch.name)
        store.showToast(res.message, isError: !res.succeeded)
        if res.succeeded {
            await store.rescanProject(id: project.id, afterBranchChange: true)
        }
        await reloadAll(fetchRemote: false)
    }

    private func performDeleteBranch(_ branch: GitBranchItem, force: Bool) async {
        pendingDeleteBranch = nil
        isOperating = true
        defer { isOperating = false }
        let res = await GitService.deleteLocalBranch(at: project.rootPath, name: branch.name, force: force)
        store.showToast(res.message, isError: !res.succeeded)
        await reloadAll(fetchRemote: false)
    }

    private func performAbortOngoingOperation() async {
        isOperating = true
        defer { isOperating = false }
        let res = await GitService.abortOngoingOperation(at: project.rootPath)
        store.showToast(res.message, isError: !res.succeeded)
        await reloadAll(fetchRemote: false)
    }

    private func performSaveRemote(name: String, url: String, isEditing: Bool) async {
        isOperating = true
        defer { isOperating = false }
        let res = isEditing
            ? await GitService.setRemoteURL(at: project.rootPath, name: name, url: url)
            : await GitService.addRemote(at: project.rootPath, name: name, url: url)
        store.showToast(res.message, isError: !res.succeeded)
        await reloadAll(fetchRemote: false)
    }

    private func performRemoveRemote(_ remote: GitRemoteItem) async {
        pendingRemoveRemote = nil
        isOperating = true
        defer { isOperating = false }
        let res = await GitService.removeRemote(at: project.rootPath, name: remote.name)
        store.showToast(res.message, isError: !res.succeeded)
        await reloadAll(fetchRemote: false)
    }

    private func loadCommits() async {
        isLoadingCommits = true
        let list = await GitService.listCommits(at: project.rootPath, limit: 120, search: commitSearch)
        commits = list
        isLoadingCommits = false
        if selectedCommit == nil, let first = list.first {
            selectCommit(first)
        }
    }

    private func selectCommit(_ commit: GitCommitRecord) {
        selectedCommit = commit
        selectedCommitFilePath = nil
        selectedCommitFileDiff = nil
        isLoadingCommitDetail = true
        Task {
            let detail = await GitService.loadCommitDetail(at: project.rootPath, commit: commit)
            if selectedCommit?.id == commit.id {
                selectedCommitDetail = detail
            }
            isLoadingCommitDetail = false
        }
    }

    private func generateChangelogFromCommit(_ commit: GitCommitRecord, untilCommit: String = "HEAD") async {
        let ver = project.lastScan?.marketingVersion ?? "1.0.0"
        let bld = project.lastScan?.buildNumber ?? "1"
        let bundle = await ReleaseNotesGeneratorService.generateFromGitRange(
            repoPath: project.rootPath,
            sinceCommit: commit.hash,
            untilCommit: untilCommit,
            appName: project.displayTitle,
            version: ver,
            buildNumber: bld
        )
        let text = bundle.teamQAText.isEmpty ? bundle.engineeringText : bundle.teamQAText
        if text.isEmpty {
            store.showToast("所选提交区间内没有新增的非杂项提交", isError: true)
            return
        }
        store.setChangelogDraft(text, for: project.id)
        store.navigate(to: .build, projectID: project.id)
        let rangeDesc = untilCommit == "HEAD" ? "自 \(commit.shortHash) 以来" : "\(commit.shortHash)..\(untilCommit.prefix(7))"
        store.showToast("已提取 \(rangeDesc) 的 \(bundle.commitCount) 条更新说明并填入打包页")
    }

    private func performRevert(_ commit: GitCommitRecord) async {
        pendingRevertCommit = nil
        isOperating = true
        defer { isOperating = false }
        let res = await GitService.revertCommit(at: project.rootPath, hash: commit.hash)
        store.showToast(res.message, isError: !res.succeeded)
        await reloadAll(fetchRemote: false)
        await loadCommits()
    }

    private func performCreateStash() async {
        isOperating = true
        defer { isOperating = false }
        let res = await GitService.createStash(at: project.rootPath, message: stashMessage, includeUntracked: stashIncludeUntracked)
        store.showToast(res.message, isError: !res.succeeded)
        if res.succeeded { stashMessage = "" }
        await reloadAll(fetchRemote: false)
    }

    private func performApplyStash(_ stash: GitStashItem, pop: Bool) async {
        isOperating = true
        defer { isOperating = false }
        let res = await GitService.applyStash(at: project.rootPath, ref: stash.ref, pop: pop)
        store.showToast(res.message, isError: !res.succeeded)
        if res.succeeded && pop && selectedStash?.id == stash.id {
            selectedStash = nil
        }
        await reloadAll(fetchRemote: false)
    }

    private func performDropStash(_ stash: GitStashItem) async {
        pendingDropStash = nil
        isOperating = true
        defer { isOperating = false }
        let res = await GitService.dropStash(at: project.rootPath, ref: stash.ref)
        store.showToast(res.message, isError: !res.succeeded)
        if selectedStash?.id == stash.id { selectedStash = nil }
        await reloadAll(fetchRemote: false)
    }

    private func performCreateTag() async {
        isOperating = true
        defer { isOperating = false }
        let res = await GitService.createTag(
            at: project.rootPath,
            name: newTagName,
            message: newTagMessage,
            targetCommit: newTagTargetCommit
        )
        store.showToast(res.message, isError: !res.succeeded)
        if res.succeeded {
            newTagName = ""
            newTagMessage = ""
            newTagTargetCommit = nil
        }
        await reloadAll(fetchRemote: false)
    }

    private func performPushTag(_ tag: GitTagItem) async {
        isOperating = true
        defer { isOperating = false }
        let remote = snapshot.remotes.first?.name ?? "origin"
        let res = await GitService.pushTag(at: project.rootPath, name: tag.name, remote: remote)
        store.showToast(res.message, isError: !res.succeeded)
    }

    private func performDeleteTag(_ tag: GitTagItem) async {
        pendingDeleteTag = nil
        isOperating = true
        defer { isOperating = false }
        let res = await GitService.deleteTag(at: project.rootPath, name: tag.name)
        store.showToast(res.message, isError: !res.succeeded)
        await reloadAll(fetchRemote: false)
    }

    private func performInitRepo() async {
        isOperating = true
        defer { isOperating = false }
        let res = await GitService.initRepository(at: project.rootPath)
        store.showToast(res.message, isError: !res.succeeded)
        if res.succeeded {
            await store.rescanProject(id: project.id, afterBranchChange: true)
            await reloadAll(fetchRemote: false)
        }
    }

    private func openRepoFile(relativePath: String) {
        let url = URL(fileURLWithPath: project.rootPath).appendingPathComponent(relativePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            store.showToast("文件在磁盘上不存在（可能已删除）", isError: true)
            return
        }
        NSWorkspace.shared.open(url)
    }

    private func revealRepoFile(relativePath: String) {
        let url = URL(fileURLWithPath: project.rootPath).appendingPathComponent(relativePath)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

// MARK: - 结构化红绿高亮 Diff 渲染视图

struct GitStructuredDiffView: View {
    let document: GitDiffDocument
    let allowHunkActions: Bool
    let onHunkAction: (Int) -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if document.isBinary {
            VStack(spacing: 8) {
                Spacer()
                Image(systemName: "doc.zipper")
                    .font(.system(size: 28))
                    .foregroundStyle(.secondary)
                Text("二进制文件或超大文件，暂不支持行级文本差异预览")
                    .font(AppFont.secondary)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if document.isEmpty {
            VStack(spacing: 8) {
                Spacer()
                Text("无文本内容差异（可能仅变更了文件权限或为空文件）")
                    .font(AppFont.secondary)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            GeometryReader { geo in
                let contentMinWidth = max(geo.size.width, 360)
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(document.hunks.enumerated()), id: \.element.id) { index, hunk in
                            // Hunk 头栏（按钮始终在可视区右侧清晰可见，支持块级暂存/撤回）
                            HStack(spacing: 10) {
                                if allowHunkActions {
                                    Button(document.isStaged ? "撤回此块" : "暂存此块") {
                                        onHunkAction(index)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                    .fixedSize()
                                }
                                Text(hunk.header)
                                    .font(AppFont.code(11.5, weight: .medium))
                                    .foregroundStyle(colorScheme == .dark ? Color(red: 0.56, green: 0.78, blue: 1.0) : Color(red: 0.10, green: 0.36, blue: 0.76))
                                    .textSelection(.enabled)
                                    .lineLimit(1)
                                Spacer(minLength: 12)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .frame(minWidth: contentMinWidth, alignment: .leading)
                            .background(
                                colorScheme == .dark
                                    ? Color(red: 0.14, green: 0.22, blue: 0.36).opacity(0.55)
                                    : Color(red: 0.88, green: 0.93, blue: 1.0).opacity(0.82)
                            )

                            ForEach(hunk.lines) { line in
                                diffLineRow(line)
                                    .frame(minWidth: contentMinWidth, alignment: .leading)
                            }
                        }
                    }
                    .frame(minWidth: contentMinWidth, alignment: .leading)
                    .padding(.bottom, 16)
                }
            }
            .background(colorScheme == .dark ? Color.black.opacity(0.22) : Color.white.opacity(0.45))
        }
    }

    private func diffLineRow(_ line: GitDiffLine) -> some View {
        let rowBG: Color = {
            switch line.kind {
            case .addition:
                return colorScheme == .dark
                    ? Color(red: 0.10, green: 0.42, blue: 0.20).opacity(0.32)
                    : Color(red: 0.84, green: 0.97, blue: 0.87).opacity(0.75)
            case .deletion:
                return colorScheme == .dark
                    ? Color(red: 0.52, green: 0.14, blue: 0.16).opacity(0.34)
                    : Color(red: 0.99, green: 0.87, blue: 0.87).opacity(0.78)
            default:
                return .clear
            }
        }()

        let marker: String = {
            switch line.kind {
            case .addition: return "+"
            case .deletion: return "-"
            case .meta: return "\\"
            default: return " "
            }
        }()

        let markerColor: Color = {
            switch line.kind {
            case .addition: return .green
            case .deletion: return .red
            default: return .secondary
            }
        }()

        return HStack(spacing: 0) {
            Text(line.oldLineNumber.map(String.init) ?? "")
                .frame(width: 44, alignment: .trailing)
                .padding(.trailing, 6)
                .foregroundStyle(.secondary.opacity(0.75))

            Text(line.newLineNumber.map(String.init) ?? "")
                .frame(width: 44, alignment: .trailing)
                .padding(.trailing, 8)
                .foregroundStyle(.secondary.opacity(0.75))

            Text(marker)
                .frame(width: 14, alignment: .center)
                .foregroundStyle(markerColor)

            Text(verbatim: line.text)
                .foregroundStyle(line.kind == .meta ? .secondary : .primary)
                .textSelection(.enabled)
                .padding(.trailing, 16)

            Spacer(minLength: 0)
        }
        .font(AppFont.code(12))
        .padding(.vertical, 1.5)
        .background(rowBG)
    }
}
