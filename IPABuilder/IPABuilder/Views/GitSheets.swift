import SwiftUI

/// 工程 Git 分支切换弹窗（严格遵循 Git 工作区安全原理：有未提交代码时强制禁止直接切换，并展示具体变更文件）
struct GitBranchSwitcherSheet: View {
    @Bindable var store: AppStore
    let project: IOSProjectRecord
    @Environment(\.dismiss) private var dismiss

    @State private var status = GitWorkingTreeStatus()
    @State private var branches: [GitBranchItem] = []
    @State private var selectedBranchID: String?
    @State private var searchText = ""
    @State private var isLoading = true
    @State private var isFetchingRemote = false
    @State private var isSwitching = false
    @State private var errorMessage: String?
    @State private var showStashConfirm = false

    private var isProjectBuilding: Bool {
        store.isBuilding && store.activeBuildProjectID == project.id
    }

    private var selectedBranch: GitBranchItem? {
        guard let id = selectedBranchID else { return nil }
        return branches.first(where: { $0.id == id })
    }

    private var filteredLocalBranches: [GitBranchItem] {
        branches.filter { !$0.isRemote && matchesSearch($0) }
    }

    private var filteredRemoteBranches: [GitBranchItem] {
        branches.filter { $0.isRemote && matchesSearch($0) }
    }

    /// 严格禁止直接切换分支的前置条件
    private var isDirectSwitchBlocked: Bool {
        isProjectBuilding || status.hasOngoingGitOperation || status.hasUncommittedChanges
    }

    private var canExecuteDirectSwitch: Bool {
        guard let target = selectedBranch, !target.isCurrent else { return false }
        return !isDirectSwitchBlocked && !isSwitching && !isLoading
    }

    private var canExecuteStashAndSwitch: Bool {
        guard let target = selectedBranch, !target.isCurrent else { return false }
        return status.hasUncommittedChanges && !status.hasOngoingGitOperation && !isProjectBuilding && !isSwitching && !isLoading
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 顶部标题与当前分支
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("切换 Git 分支 · \(project.displayTitle)")
                        .font(AppFont.pageTitle)
                    HStack(spacing: 8) {
                        if !status.currentBranch.isEmpty {
                            StatusPill(text: "当前：\(status.currentBranch)", icon: "arrow.triangle.branch", tint: .accentColor)
                        }
                        if status.behindCount > 0 {
                            StatusPill(text: "落后远端 \(status.behindCount) 提交", icon: "arrow.down.circle", tint: .orange)
                        }
                        if status.aheadCount > 0 {
                            StatusPill(text: "领先 \(status.aheadCount) 提交", icon: "arrow.up.circle", tint: .teal)
                        }
                    }
                }

                Spacer()

                Button("打开代码仓库") {
                    dismiss()
                    store.navigate(to: .gitRepository, projectID: project.id)
                }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                Button("拉取") { Task {
                    _ = await store.pullLatestGit(for: project.id)
                    await reload(fetchRemote: false)
                } }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .disabled(store.isOperatingGit || isSwitching)
                Button {
                    Task { await reload(fetchRemote: true) }
                } label: {
                    if isFetchingRemote {
                        ProgressView().controlSize(.mini)
                    } else {
                        Label("刷新远程分支", systemImage: "arrow.triangle.2.circlepath")
                            .font(AppFont.caption)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .disabled(isFetchingRemote || isSwitching)
            }

            // 强制拦截警告条（未提交代码 / Merge-Rebase 中间态 / 正在打包）
            if isProjectBuilding {
                blockingBanner(
                    title: "当前工程正在打包，已锁定分支切换",
                    detail: "编译期间切换分支会导致源码变动并破坏正在生成的 IPA 产物，请待打包结束或中止后再切换。",
                    tint: .red,
                    showFiles: false
                )
            } else if status.hasOngoingGitOperation {
                blockingBanner(
                    title: "Git 正处于 \(status.ongoingOperationLabel.isEmpty ? "Merge / Rebase 中间状态" : status.ongoingOperationLabel)，禁止切换分支",
                    detail: "请前往「代码仓库」解决冲突或中止当前操作后再切换分支。",
                    tint: .red,
                    showFiles: false
                )
            } else if status.hasUncommittedChanges {
                blockingBanner(
                    title: "存在 \(status.totalDirtyCount) 处未提交修改（\(status.stagedOrModifiedCount) 处已修改、\(status.untrackedCount) 个未跟踪），禁止直接切换分支",
                    detail: "根据 Git 原理，工作区存在未提交变更时直接切换分支可能导致文件覆盖冲突或代码污染。请前往「代码仓库」提交变更，或选择下方「暂存修改 (Stash) 并切换」。",
                    tint: .orange,
                    showFiles: true
                )
            }

            // 搜索框
            HStack(spacing: 8) {
                TextField("搜索本地或远程分支名...", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                if !searchText.isEmpty {
                    Button("清除") { searchText = "" }
                        .buttonStyle(.link)
                        .font(AppFont.caption)
                }
            }

            // 分支列表
            if isLoading {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在读取 Git 分支与工作区状态...")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 200)
            } else if filteredLocalBranches.isEmpty && filteredRemoteBranches.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text("未找到匹配的分支")
                        .font(AppFont.bodyMedium)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 180)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if !filteredLocalBranches.isEmpty {
                            branchSection(title: "本地分支 (\(filteredLocalBranches.count))", items: filteredLocalBranches)
                        }
                        if !filteredRemoteBranches.isEmpty {
                            branchSection(title: "远程分支 · 切换时自动创建本地跟踪分支 (\(filteredRemoteBranches.count))", items: filteredRemoteBranches)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(minHeight: 180, maxHeight: 260)
            }

            if let err = errorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                    Text(err)
                        .font(AppFont.secondary)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.09), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                        .strokeBorder(Color.red.opacity(0.22), lineWidth: AppStroke.hairline)
                )
            }

            Divider()

            HStack(spacing: 10) {
                Button {
                    store.openInTerminal(path: project.rootPath)
                } label: {
                    Label("打开终端", systemImage: "terminal")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSwitching)

                if status.hasUncommittedChanges && !status.hasOngoingGitOperation && !isProjectBuilding {
                    Button {
                        showStashConfirm = true
                    } label: {
                        Label("暂存修改并切换", systemImage: "tray.and.arrow.down")
                    }
                    .buttonStyle(.bordered)
                    .disabled(!canExecuteStashAndSwitch)
                    .help("先执行 git stash push -u 安全暂存全部未提交修改，再切换到所选分支")
                }

                Button {
                    Task { await performSwitch(stashFirst: false) }
                } label: {
                    if isSwitching {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini)
                            Text("切换中...")
                        }
                    } else {
                        Label("切换分支", systemImage: "arrow.triangle.branch")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canExecuteDirectSwitch)
                .help(isDirectSwitchBlocked ? "工作区有未提交修改，禁止直接切换分支" : "切换到所选分支并自动重新扫描工程")
            }
        }
        .padding(22)
        .frame(width: 580)
        .environment(\.colorScheme, store.resolvedColorScheme)
        .preferredColorScheme(store.resolvedColorScheme)
        .task {
            await reload(fetchRemote: false)
        }
        .confirmationDialog(
            "确认将当前未提交修改暂存到 git stash 并切换分支？",
            isPresented: $showStashConfirm,
            titleVisibility: .visible
        ) {
            Button("确认暂存并切换至「\(selectedBranch?.localTrackingName ?? "")」") {
                Task { await performSwitch(stashFirst: true) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将执行 git stash push -u 保护全部已修改及未跟踪文件，随后安全切换分支；后续可在「代码仓库 → 贮藏与标签」中一键恢复。")
        }
    }

    private func blockingBanner(title: String, detail: String, tint: Color, showFiles: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(tint)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(AppFont.bodySemibold)
                        .foregroundStyle(tint)
                    Text(detail)
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            if showFiles && !status.changedFiles.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(status.changedFiles.prefix(5)), id: \.self) { file in
                        Text(file)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if status.changedFiles.count > 5 {
                        Text("... 共 \(status.totalDirtyCount) 处变更")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous))
            }
        }
        .padding(11)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder(tint.opacity(0.22), lineWidth: AppStroke.hairline)
        )
    }

    private func branchSection(title: String, items: [GitBranchItem]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(AppFont.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            ForEach(items) { item in
                let isSelected = selectedBranchID == item.id
                Button {
                    selectedBranchID = item.id
                    errorMessage = nil
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.isCurrent ? "checkmark.circle.fill" : (item.isRemote ? "cloud" : "arrow.triangle.branch"))
                            .font(.system(size: 13))
                            .foregroundStyle(item.isCurrent ? .green : (isSelected ? Color.accentColor : .secondary))
                            .frame(width: 18)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(item.name)
                                    .font(AppFont.bodyMedium)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if item.isCurrent {
                                    StatusPill(text: "当前分支", tint: .green)
                                }
                            }
                            if !item.subject.isEmpty {
                                Text("\(item.shortHash) · \(item.subject)")
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        }

                        Spacer(minLength: 8)

                        Text(item.relativeDate)
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .fixedSize()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                            .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.03))
                    )
                    .interactiveGlassBorder(isSelected: isSelected, cornerRadius: AppRadius.input)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func matchesSearch(_ item: GitBranchItem) -> Bool {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return true }
        return item.name.localizedCaseInsensitiveContains(q) || item.subject.localizedCaseInsensitiveContains(q)
    }

    private func reload(fetchRemote: Bool) async {
        if fetchRemote {
            isFetchingRemote = true
            _ = await store.refreshGitStatus(for: project.id, fetchRemote: true)
            isFetchingRemote = false
        } else {
            isLoading = true
        }
        async let wtTask = GitService.inspectWorkingTree(at: project.rootPath)
        async let listTask = GitService.listBranches(at: project.rootPath)
        status = await wtTask
        branches = await listTask
        if selectedBranchID == nil {
            selectedBranchID = branches.first(where: { !$0.isCurrent })?.id
        }
        isLoading = false
    }

    private func performSwitch(stashFirst: Bool) async {
        guard let target = selectedBranch, !target.isCurrent else { return }
        isSwitching = true
        errorMessage = nil
        let res = await store.switchGitBranch(for: project.id, to: target, stashFirst: stashFirst)
        isSwitching = false
        if res.0 {
            dismiss()
        } else {
            errorMessage = res.1
            await reload(fetchRemote: false)
        }
    }
}

/// 打包前实时 Git 代码卫士弹窗：检测到「未拉取远端新提交」或「本地未提交修改」时提醒用户确认或先一键拉取
struct PreBuildGitAlertSheet: View {
    @Bindable var store: AppStore
    let context: PreBuildGitAlertContext
    @Environment(\.dismiss) private var dismiss

    @State private var currentStatus: GitWorkingTreeStatus
    @State private var isPulling = false
    @State private var actionFeedback: String?
    @State private var actionFeedbackIsError = false

    init(store: AppStore, context: PreBuildGitAlertContext) {
        self.store = store
        self.context = context
        self._currentStatus = State(initialValue: context.status)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 12) {
                Image(systemName: currentStatus.needsPreBuildAttention ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(currentStatus.needsPreBuildAttention ? .orange : .green)
                VStack(alignment: .leading, spacing: 3) {
                    Text(currentStatus.needsPreBuildAttention ? "打包前 Git 代码状态提醒" : "代码已同步就绪")
                        .font(AppFont.pageTitle)
                    Text("\(context.projectName) · 当前分支 \(currentStatus.currentBranch)")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                if currentStatus.hasOngoingGitOperation {
                    alertCard(
                        icon: "xmark.octagon.fill",
                        tint: .red,
                        title: "检测到未完成的 \(currentStatus.ongoingOperationLabel.isEmpty ? "Merge / Rebase 操作" : currentStatus.ongoingOperationLabel)",
                        detail: "当前仓库正处于合并或变基中间态，代码可能包含未解决的冲突标记，强烈建议前往「代码仓库」解决或中止后再打包。"
                    ) {
                        Button {
                            store.pendingPreBuildGitAlert = nil
                            dismiss()
                            store.navigate(to: .gitRepository, projectID: context.projectID)
                        } label: {
                            Label("前往代码仓库", systemImage: "arrow.triangle.branch")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                if currentStatus.behindCount > 0 {
                    let upstream = currentStatus.upstreamBranch.isEmpty ? "远端分支" : currentStatus.upstreamBranch
                    alertCard(
                        icon: "arrow.down.circle.fill",
                        tint: .orange,
                        title: "有 \(currentStatus.behindCount) 个远端提交尚未拉取",
                        detail: "当前分支落后 \(upstream) 共 \(currentStatus.behindCount) 个提交。继续打包将不包含队友最新提交的代码。"
                    ) {
                        Button {
                            Task { await runPullLatest() }
                        } label: {
                            if isPulling {
                                HStack(spacing: 4) {
                                    ProgressView().controlSize(.mini)
                                    Text("拉取中...")
                                }
                                .font(AppFont.caption)
                            } else {
                                Label("拉取最新代码", systemImage: "arrow.down.to.line")
                                    .font(AppFont.caption)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(isPulling || currentStatus.hasUncommittedChanges || currentStatus.hasOngoingGitOperation)
                        .help(currentStatus.hasUncommittedChanges ? "存在本地未提交修改，请先提交或暂存后再拉取" : "执行安全快进拉取 (git pull --ff-only)")
                    }
                }

                if currentStatus.hasUncommittedChanges {
                    VStack(alignment: .leading, spacing: 8) {
                        alertCard(
                            icon: "pencil.circle.fill",
                            tint: .orange,
                            title: "本地存在 \(currentStatus.totalDirtyCount) 处未提交代码（\(currentStatus.stagedOrModifiedCount) 处已修改、\(currentStatus.untrackedCount) 个未跟踪）",
                            detail: "打包将会把当前本地未提交的改动一并编入 IPA；若属于临时调试代码，建议先在「代码仓库」查看 Diff 并清理或提交后再打发版包。"
                        ) {
                            Button {
                                store.pendingPreBuildGitAlert = nil
                                dismiss()
                                store.navigate(to: .gitRepository, projectID: context.projectID)
                            } label: {
                                Label("查看差异 / 提交", systemImage: "arrow.triangle.branch")
                                    .font(AppFont.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        if !currentStatus.changedFiles.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(Array(currentStatus.changedFiles.prefix(6)), id: \.self) { f in
                                    Text(f)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                if currentStatus.changedFiles.count > 6 {
                                    Text("... 共 \(currentStatus.totalDirtyCount) 处本地变更")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(9)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                        }
                    }
                }

                if !currentStatus.needsPreBuildAttention {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                        Text("工作区干净且已与远端同步，可开始构建。")
                            .font(AppFont.bodyMedium)
                            .foregroundStyle(.green)
                    }
                    .padding(11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                            .strokeBorder(Color.green.opacity(0.22), lineWidth: AppStroke.hairline)
                    )
                }
            }

            if let feedback = actionFeedback {
                HStack(spacing: 7) {
                    Image(systemName: actionFeedbackIsError ? "xmark.circle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(actionFeedbackIsError ? .red : .green)
                    Text(feedback)
                        .font(AppFont.captionRegular)
                        .foregroundStyle(actionFeedbackIsError ? .red : .green)
                }
            }

            Divider()

            HStack(spacing: 10) {
                Button("取消，先处理代码") {
                    store.pendingPreBuildGitAlert = nil
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isPulling)

                Spacer()

                Button {
                    store.confirmGitBuild(context, reviewed: currentStatus)
                    dismiss()
                } label: {
                    Label(
                        currentStatus.needsPreBuildAttention ? "仍按当前本地代码继续打包" : "立即开始打包",
                        systemImage: "play.fill"
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(currentStatus.needsPreBuildAttention ? .orange : .accentColor)
                .disabled(isPulling)
            }
        }
        .padding(22)
        .frame(width: 540)
        .environment(\.colorScheme, store.resolvedColorScheme)
        .preferredColorScheme(store.resolvedColorScheme)
    }

    private func alertCard<Action: View>(
        icon: String,
        tint: Color,
        title: String,
        detail: String,
        @ViewBuilder action: () -> Action
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 15))
                .foregroundStyle(tint)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(AppFont.bodySemibold)
                Text(detail)
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            action()
                .fixedSize()
        }
        .padding(11)
        .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                .strokeBorder(tint.opacity(0.20), lineWidth: AppStroke.hairline)
        )
    }

    private func runPullLatest() async {
        isPulling = true
        actionFeedback = nil
        let res = await store.pullLatestGit(for: context.projectID)
        isPulling = false
        actionFeedbackIsError = !res.0
        actionFeedback = res.1
        currentStatus = await GitService.inspectWorkingTree(at: context.rootPath)
    }
}
