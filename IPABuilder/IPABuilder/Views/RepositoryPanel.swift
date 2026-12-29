import SwiftUI
import Combine
import Darwin
import os

/// 命令输出保留在当前工程的短生命周期视图模型中。
@MainActor final class RepositoryPanelModel: ObservableObject {
    @Published var action = RepositoryAction.status {
        didSet {
            guard oldValue != action else { return }
            value = ""
            block = 1
            output = ""
        }
    }
    @Published var changes = RepositoryChanges()
    @Published var showingFiles = true
    @Published var selection: String?
    @Published var stagedSelection: String?
    @Published var filter = ""
    @Published var failure = false
    @Published var block = 1
    @Published var value = ""
    @Published var output = "" {
        didSet {
            // 剥离单个尾随换行，避免 2 行非空输出误计为 3 行
            let trimmed: Substring = output.hasSuffix("\n") ? output.dropLast() : output[...]
            lines = trimmed.isEmpty ? [] : trimmed.split(separator: "\n", omittingEmptySubsequences: false)
        }
    }
    @Published var activeLeaseOwner: String?
    var lastActionOrigin: (staged: Bool, path: String, index: Int)? = nil
    private(set) var lines: [Substring] = []
    @Published var busy = false
    private var running: Task<Void, Never>?

    func cancel() { running?.cancel() }

    func preview(_ path: String, action: RepositoryAction, staged: Bool = false, index: Int = 0, store: AppStore, project: IOSProjectRecord) {
        guard !busy else { return }
        lastActionOrigin = (staged, path, index)
        self.action = action
        value = path
        execute(store, project: project)
    }

    func execute(_ store: AppStore, project: IOSProjectRecord) {
        guard !busy else { return }
        busy = true
        failure = false
        running = Task { [weak self, weak store, action, value, block] in
            guard let self, let store else { return }
            defer { busy = false }
            do {
                let session = try await RepositorySession.open(project.rootPath)
                activeLeaseOwner = RepositoryLease.activeOperation(for: session.common)
                let related = action.changesRepository ? await store.relatedProjects(project) : [project]
                let names = related.map(\.displayTitle).joined(separator: "、")
                defer {
                    // Git 进程异常退出也可能写入索引或留下冲突，关闭窗口不得取消刷新。
                    if action.changesRepository {
                        Task { [weak store] in await store?.refreshRelated(related) }
                    }
                    activeLeaseOwner = RepositoryLease.activeOperation(for: session.common)
                }
                output = try await session.perform(action, value: value, block: block, recovery: store.storageDirectoryURL, ownerLabel: project.displayTitle) { details in
                    AppStore.review(action.rawValue, names + "\n" + details)
                }
                if action.changesRepository || action == .status {
                    changes = try await RepositoryChanges.read(session)
                    if let origin = lastActionOrigin {
                        let list = origin.staged ? changes.staged : changes.working
                        let restored: String?
                        if list.contains(origin.path) {
                            restored = origin.path
                        } else if !list.isEmpty {
                            restored = list[min(origin.index, list.count - 1)]
                        } else {
                            restored = nil
                        }
                        if origin.staged {
                            stagedSelection = restored
                            selection = nil
                        } else {
                            selection = restored
                            stagedSelection = nil
                        }
                    } else {
                        selection = nil
                        stagedSelection = nil
                    }
                }
                if output.isEmpty { output = "没有匹配的项目" }
            } catch {
                failure = true
                if let session = try? await RepositorySession.open(project.rootPath) {
                    activeLeaseOwner = RepositoryLease.activeOperation(for: session.common)
                }
                output = error.localizedDescription + "。请重新读取状态核对结果。"
                if action.changesRepository { changes = RepositoryChanges() }
            }
        }
    }
}

/// 保留 Git 的零终止路径，索引中已有改动的文件也可继续有未暂存修改。
nonisolated struct RepositoryChanges: Sendable {
    var working: [String] = []
    var staged: [String] = []

    static func read(_ repository: RepositorySession) async throws -> Self {
        let args = ["diff", "--no-ext-diff", "--no-textconv", "--name-only", "--no-renames", "-z"]
        async let staged = repository.git(args + ["--cached", "--"])
        async let unstaged = repository.git(args + ["--"])
        async let others = repository.git(["ls-files", "-z", "--others", "--exclude-standard"])
        func paths(_ raw: String) -> [String] { raw.split(separator: "\0").map(String.init) }
        let (index, files, new) = try await (staged, unstaged, others)
        return Self(working: Array(Set(paths(files) + paths(new))).sorted(), staged: Array(Set(paths(index))).sorted())
    }
}

/// 路径保留原值用于 Git 参数，界面将换行和制表符显示为可见字符。
struct RepositoryFileColumn: View {
    let title: String
    let paths: [String]
    let staged: Bool
    @Binding var selected: String?
    let perform: (String, RepositoryAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(title) · \(paths.count)").font(.headline)
                Spacer()
                Button("差异") { if let selected { perform(selected, staged ? .staged : .diff) } }
                    .accessibilityLabel(title + "差异")
                    .disabled(selected == nil)
                Button(staged ? "撤暂存" : "暂存") { if let selected { perform(selected, staged ? .unstage : .add) } }
                    .disabled(selected == nil)
            }
            List(paths, id: \.self, selection: $selected) { path in
                Text(verbatim: path.replacingOccurrences(of: "\n", with: "↵").replacingOccurrences(of: "\t", with: "⇥"))
                    .lineLimit(1).truncationMode(.middle).help(path).tag(path)
                    .accessibilityLabel(title + "文件 " + path)
            }.listStyle(.bordered).accessibilityLabel(title + "文件列表")
        }
    }
}

/// 分支面板内共用的 Git 检查、变更预览和执行入口。
struct RepositoryPanel: View {
    let store: AppStore
    let project: IOSProjectRecord
    @StateObject private var model = RepositoryPanelModel()
    private enum Control: Hashable { case action, input, preview, search, workingColumn, stagedColumn }
    @FocusState private var focus: Control?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Git 管理 · " + project.displayTitle)
                    .font(.title2)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help("Git 管理 · " + project.displayTitle)
                Spacer()
                Button("刷新") { model.action = .status; model.execute(store, project: project) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .keyboardShortcut("r")
                    .disabled(model.busy)
                Button("关闭") { dismiss() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.busy)
            }
            Text(project.rootPath).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            if let owner = model.activeLeaseOwner {
                HStack(spacing: 8) {
                    Image(systemName: "lock.fill").foregroundStyle(.orange)
                    Text("仓库占用中：\(owner)（同仓写入与构建串行，请等待结束或取消当前任务）")
                        .font(.caption).foregroundStyle(.orange)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .accessibilityLabel("仓库占用中，\(owner)")
            }
            DisclosureGroup("工作区与索引", isExpanded: $model.showingFiles) {
                VStack {
                    TextField("筛选文件", text: $model.filter).textFieldStyle(.roundedBorder).focused($focus, equals: .search)
                        .onChange(of: model.filter) { model.selection = nil; model.stagedSelection = nil }
                    HStack(spacing: 12) {
                        column(false)
                        column(true)
                    }.frame(minHeight: 115, idealHeight: 180, maxHeight: 280)
                }.disabled(model.busy)
            }
            HStack(spacing: 8) {
                Picker("操作", selection: $model.action) {
                    ForEach(RepositoryAction.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.frame(minWidth: 170, idealWidth: 205, maxWidth: 220).disabled(model.busy).focused($focus, equals: .action)
                if !model.action.prompt.isEmpty {
                    TextField(model.action.prompt, text: $model.value)
                        .textFieldStyle(.roundedBorder)
                        .layoutPriority(1)
                        .disabled(model.busy).focused($focus, equals: .input)
                }
                if model.action == .revert {
                    Stepper("主线父提交 \(model.block)", value: $model.block, in: 1...999)
                        .fixedSize()
                        .disabled(model.busy)
                        .help("普通提交选 1，合并提交请按父提交顺序选择保留的主线")
                }
                if model.action == .stageBlock || model.action == .reverseBlock {
                    Stepper("块 \(model.block)", value: $model.block, in: 1...9999)
                        .fixedSize()
                        .disabled(model.busy)
                }
                if model.busy {
                    ProgressView().controlSize(.small)
                    Button("取消") { model.cancel() }.keyboardShortcut(.cancelAction).fixedSize()
                } else {
                    Button("检查与预览") { model.execute(store, project: project) }.focused($focus, equals: .preview).fixedSize()
                }
            }
            Text(model.busy ? "正在处理，请等待或取消" : (model.failure ? "操作未完成，请复核" : "结果共 \(model.lines.count) 行"))
                .font(.caption).foregroundStyle(model.failure ? Color.orange : Color.secondary)
                .accessibilityIdentifier("repository.status")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(model.lines.indices, id: \.self) { index in
                        Text(verbatim: String(model.lines[index])).textSelection(.enabled)
                    }
                }
                .font(.system(.body, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading).padding()
                .accessibilityLabel(model.busy ? "正在检查仓库" : "检查结果，共 \(model.lines.count) 行")
            }.background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        }.padding().frame(minWidth: 600, idealWidth: 780, minHeight: 480, idealHeight: 640)
        .environment(\.colorScheme, store.resolvedColorScheme)
        .preferredColorScheme(store.resolvedColorScheme)
        .onChange(of: model.action) { focus = model.action.prompt.isEmpty ? .action : .input }
        .onChange(of: model.busy) {
            if !model.busy {
                if let origin = model.lastActionOrigin {
                    let hasRows = origin.staged ? !model.changes.staged.isEmpty : !model.changes.working.isEmpty
                    focus = hasRows ? (origin.staged ? .stagedColumn : .workingColumn) : .preview
                    model.lastActionOrigin = nil
                } else {
                    focus = .preview
                }
            }
        }
        .onDisappear { model.cancel() }
        .task { model.execute(store, project: project) }
    }

    private func column(_ staged: Bool) -> some View {
        let all = staged ? model.changes.staged : model.changes.working
        let paths = model.filter.isEmpty ? all : all.filter { $0.localizedCaseInsensitiveContains(model.filter) }
        return RepositoryFileColumn(title: staged ? "暂存区" : "工作区", paths: paths, staged: staged,
                                    selected: staged ? $model.stagedSelection : $model.selection) { path, action in
            let rowIndex = paths.firstIndex(of: path) ?? 0
            model.preview(path, action: action, staged: staged, index: rowIndex, store: store, project: project)
        }
        .focused($focus, equals: staged ? .stagedColumn : .workingColumn)
    }
}

extension AppStore {
    /// 对空目标单独授权，仅下载选中分支，保留失败现场供检查。
    func prepareRepository(clone: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url?.resolvingSymlinksInPath() else { return }
        let alert = NSAlert()
        alert.messageText = clone ? "克隆到空目录" : "初始化本地仓库"
        alert.informativeText = destination.path
        let address = NSTextField()
        address.placeholderString = "HTTPS、ssh:// 或 git@host:org/repo.git 地址"
        let branch = NSTextField(string: "main")
        let stack = NSStackView(views: clone ? [address, branch] : [branch])
        stack.orientation = .vertical
        stack.frame = NSRect(x: 0, y: 0, width: 380, height: 64)
        alert.accessoryView = stack
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "确认")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        guard repositoryImport == nil else { return }
        repositoryImport = Task { [weak self, name = branch.stringValue, url = address.stringValue] in
            guard let self else { return }
            defer { repositoryImport = nil }
            let tracker = RepositoryImportTracker()
            do {
                try await RepositorySession.initialize(destination, name: name, remote: clone ? url : nil, tracker: tracker)
                let choices = try await ProjectScanner.importCandidates(in: destination)
                guard !choices.isEmpty else {
                    showToast("仓库已准备，暂无工程容器，可添加文件后再导入")
                    return
                }
                let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 420, height: 28))
                picker.addItems(withTitles: choices.map { String($0.path.dropFirst(destination.path.count + 1)) })
                let selection = NSAlert()
                selection.messageText = "选择要导入的工程"
                selection.informativeText = destination.path + "\n确认后将扫描工程和依赖。取消将保留仓库。"
                selection.accessoryView = picker
                selection.addButton(withTitle: "取消")
                selection.addButton(withTitle: "导入并扫描")
                guard selection.runModal() == .alertSecondButtonReturn, choices.indices.contains(picker.indexOfSelectedItem) else { return }
                let choice = choices[picker.indexOfSelectedItem]
                guard try await ProjectScanner.importCandidates(in: destination).contains(choice) else {
                    throw RepositoryIssue("工程容器已变化，请重新选择")
                }
                try Task.checkCancellation()
                await addProjects(at: [destination.path], autoScan: false)
                let root = ProjectScanner.normalizeProjectRoot(from: destination.path)
                guard let record = projects.first(where: { $0.rootPath == root }) else { throw RepositoryIssue("未能定位已导入工程") }
                await selectContainer(for: record.id, containerPath: choice.path)
            } catch {
                let wasCancelled = Task.isCancelled
                showToast(wasCancelled ? "导入已取消，保留现场供检查" : error.localizedDescription, isError: true)
                // 取消导入时当前任务处于 isCancelled == true，必须在独立未取消任务中仅按本次明确归属记录触发受限清理提示。
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let removed = await Self.offerRestrictedImportCleanup(
                        tracker: tracker,
                        confirm: { details in AppStore.review("受限清理导入残留（取消则保留现场）", details) }
                    )
                    if !removed.isEmpty {
                        self.showToast("已按确认清理 \(removed.count) 项未改动临时内容")
                    }
                }
            }
        }
    }

    /// 独立于父导入任务取消状态执行受限清理：仅核对本次导入明确记录且受身份与摘要锚定的条目，绝不扫描目录差集。
    @concurrent nonisolated static func offerRestrictedImportCleanup(
        tracker: RepositoryImportTracker,
        confirm: @MainActor @Sendable (String) -> Bool
    ) async -> [String] {
        #if DEBUG
        RepositorySession.recordExecutionThread("offerRestrictedImportCleanup")
        #endif
        let recorded = tracker.entries
        guard !recorded.isEmpty else { return [] }
        return (try? await RepositorySession.cleanupUntouchedImport(
            entries: recorded,
            confirm: confirm
        )) ?? []
    }
}

    /// 精确记录一次仓库初始化或克隆操作中由本工具明确创建、且受文件身份（dev/ino）与创建时摘要锚定的受限清理目标。
/// 严禁靠目录前后文件名差集推断归属；任何来源、目录身份、符号链接或摘要不匹配时必须按 fail-closed 保留现场。
nonisolated struct RepositoryImportCleanupEntry: Sendable, Equatable {
    enum Scope: Sendable, Equatable {
        /// 经 `renameatx_np(..., RENAME_EXCL)` 原子发布至已锁定目录内的 `.git` 目录（仅当本次操作明确完成原子发布后才记录）
        case initializedGitDirectory(parentPath: String, parentDev: UInt64, parentIno: UInt64)
        /// 本次初始化或克隆独占创建的私有 `0700` 暂存目录（从未暴露给目标目录；若中途已迁入部分条目，绝不将已暴露条目移回或清理）
        case exclusiveCloneStagingDirectory
    }

    let scope: Scope
    let targetPath: String
    let displayName: String
    let targetDev: UInt64
    let targetIno: UInt64
    let createdDigest: String
    /// 非空克隆若中途遇冲突，记录此前已原子迁入目标目录并原地完整保留的条目名（绝不移回、绝不清理）。
    let publishedToDestination: [String]

    init(
        scope: Scope,
        targetPath: String,
        displayName: String,
        targetDev: UInt64,
        targetIno: UInt64,
        createdDigest: String,
        publishedToDestination: [String] = []
    ) {
        self.scope = scope
        self.targetPath = targetPath
        self.displayName = displayName
        self.targetDev = targetDev
        self.targetIno = targetIno
        self.createdDigest = createdDigest
        self.publishedToDestination = publishedToDestination
    }
}

/// 线程安全的导入过程归属记录器：即使 `initialize` 失败或被取消，调用方仍只拿到由本次操作明确创建且完成摘要锚定的目标。
nonisolated final class RepositoryImportTracker: Sendable {
    private let state = OSAllocatedUnfairLock<[RepositoryImportCleanupEntry]>(initialState: [])

    init() {}

    func record(_ entry: RepositoryImportCleanupEntry) {
        state.withLock { entries in
            if !entries.contains(where: { $0.targetPath == entry.targetPath }) {
                entries.append(entry)
            }
        }
    }

    func replace(with entries: [RepositoryImportCleanupEntry]) {
        state.withLock { $0 = entries }
    }

    func clear() {
        state.withLock { $0.removeAll() }
    }

    var entries: [RepositoryImportCleanupEntry] {
        state.withLock { $0 }
    }
}

extension RepositorySession {
    #if DEBUG
    /// 仅限调试与确定性并发反例单测：在独占暂存目录完成准备后、执行 `renameatx_np(..., RENAME_EXCL)` 原子发布前触发（Release 零开销）。
    nonisolated(unsafe) static var beforeAtomicPublishHook: (@Sendable (URL) async -> Void)?
    /// 仅限调试与确定性并发反例单测：在非空克隆每项通过 `renameatx_np(..., RENAME_EXCL)` 迁入目标目录后立即触发（Release 零开销）。
    nonisolated(unsafe) static var afterEachCloneItemPublishedHook: (@Sendable (URL, String) async -> Void)?
    #endif

    /// 校验路径为非符号链接的普通目录并返回 `(dev, ino)` 身份。
    private nonisolated static func verifyRealDirectoryIdentity(_ path: String) throws -> (dev: UInt64, ino: UInt64, uid: uid_t) {
        let fd = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else {
            throw RepositoryIssue("目标目录不可访问或已被替换为符号链接，已保留现场")
        }
        defer { Darwin.close(fd) }
        var info = stat()
        guard Darwin.fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            throw RepositoryIssue("无法核验目标目录身份，已保留现场")
        }
        return (UInt64(bitPattern: Int64(info.st_dev)), info.st_ino, info.st_uid)
    }

    /// 在与目标目录相同的文件系统上创建本次独占 `0700` 暂存目录并返回其 URL、固定描述符与 `(dev, ino)` 身份。
    /// 优先使用同卷临时目录（不污染用户父目录）；若目标位于外置卷则自动落到同卷父目录或同卷替换根；均不可行时 fail-closed 拒绝。
    private nonisolated static func createExclusiveSameFilesystemStaging(
        for destination: URL,
        expectedDev: UInt64
    ) throws -> (url: URL, fd: Int32, dev: UInt64, ino: UInt64) {
        let fm = FileManager.default
        var candidateRoots: [URL] = []
        let tempRoot = fm.temporaryDirectory.resolvingSymlinksInPath()
        candidateRoots.append(tempRoot)
        let parentDir = destination.deletingLastPathComponent().resolvingSymlinksInPath()
        if parentDir.path != tempRoot.path {
            candidateRoots.append(parentDir)
        }
        if let replacementRoot = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true) {
            let resolvedReplacement = replacementRoot.resolvingSymlinksInPath()
            if !candidateRoots.contains(resolvedReplacement) {
                candidateRoots.append(resolvedReplacement)
            }
        }

        let uid = Darwin.getuid()
        for root in candidateRoots {
            var rootStat = stat()
            guard stat(root.path, &rootStat) == 0,
                  (rootStat.st_mode & S_IFMT) == S_IFDIR,
                  UInt64(bitPattern: Int64(rootStat.st_dev)) == expectedDev else {
                continue
            }
            let stagingName = ".ipabuilder-stage-\(UUID().uuidString)"
            let stagingURL = root.appendingPathComponent(stagingName, isDirectory: true)
            guard Darwin.mkdir(stagingURL.path, 0o700) == 0 else {
                continue
            }
            let fd = Darwin.open(stagingURL.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            var st = stat()
            guard fd >= 0,
                  Darwin.fchmod(fd, 0o700) == 0,
                  Darwin.fstat(fd, &st) == 0,
                  (st.st_mode & S_IFMT) == S_IFDIR,
                  st.st_uid == uid,
                  UInt64(bitPattern: Int64(st.st_dev)) == expectedDev else {
                if fd >= 0 { Darwin.close(fd) }
                DeliveryWorkspace.removeReadOnlyTree(at: stagingURL)
                continue
            }
            return (stagingURL, fd, UInt64(bitPattern: Int64(st.st_dev)), st.st_ino)
        }
        throw RepositoryIssue("无法在目标所在文件系统创建独占 0700 暂存目录，已停止并保留现场")
    }

    /// 校验清理条目当前仍与创建时记录的目录身份、条目身份（无符号链接替换）及内容摘要完全一致。
    private nonisolated static func verifyCleanupEntryUnchanged(_ entry: RepositoryImportCleanupEntry) -> Bool {
        var targetStat = stat()
        guard Darwin.lstat(entry.targetPath, &targetStat) == 0,
              (targetStat.st_mode & S_IFMT) == S_IFDIR,
              UInt64(bitPattern: Int64(targetStat.st_dev)) == entry.targetDev,
              targetStat.st_ino == entry.targetIno else {
            return false
        }
        switch entry.scope {
        case .initializedGitDirectory(let parentPath, let parentDev, let parentIno):
            guard entry.displayName == ".git",
                  entry.targetPath == URL(fileURLWithPath: parentPath).appendingPathComponent(".git").path,
                  let currentParent = try? verifyRealDirectoryIdentity(parentPath),
                  currentParent.dev == parentDev,
                  currentParent.ino == parentIno else {
                return false
            }
        case .exclusiveCloneStagingDirectory:
            let baseName = URL(fileURLWithPath: entry.targetPath).lastPathComponent
            guard baseName.hasPrefix(".ipabuilder-stage-"),
                  targetStat.st_uid == Darwin.getuid() else {
                return false
            }
        }
        guard (try? digest(entry.targetPath, excludeGit: false)) == entry.createdDigest else {
            return false
        }
        return true
    }

    /// 仅清理本次失败或取消的导入所明确创建且在身份与内容上均未被改动的条目；绝不扫描或触碰用户目标目录中的其他文件。
    @concurrent nonisolated static func cleanupUntouchedImport(
        entries: [RepositoryImportCleanupEntry],
        confirm: @MainActor @Sendable (String) -> Bool
    ) async throws -> [String] {
        var eligible: [RepositoryImportCleanupEntry] = []
        for entry in entries {
            if verifyCleanupEntryUnchanged(entry) {
                eligible.append(entry)
            }
        }
        guard !eligible.isEmpty else { return [] }
        let listing = eligible.map { entry -> String in
            switch entry.scope {
            case .initializedGitDirectory(let parentPath, _, _):
                return "\(parentPath)/\(entry.displayName)（本次原子发布的 .git，未改动）"
            case .exclusiveCloneStagingDirectory:
                if entry.publishedToDestination.isEmpty {
                    return "\(entry.targetPath)（本次独占暂存目录，目标目录未改动）"
                } else {
                    let preview = entry.publishedToDestination.prefix(5).joined(separator: "、")
                    let countText = entry.publishedToDestination.count > 5
                        ? " 等共 \(entry.publishedToDestination.count) 项"
                        : "（共 \(entry.publishedToDestination.count) 项）"
                    return "\(entry.targetPath)（仅清理尚未迁出的剩余暂存目录；此前已迁入目标目录的 \(preview)\(countText) 已完整保留在原位未改动，不会清理）"
                }
            }
        }.joined(separator: "\n")
        guard await confirm("仅清理本次明确创建且未被改动的临时内容（取消则保留现场）：\n" + listing) else {
            return []
        }

        let fm = FileManager.default
        var removed: [String] = []
        for entry in eligible {
            switch entry.scope {
            case .initializedGitDirectory(let parentPath, _, _):
                let lease = try RepositoryLease(directory: parentPath, operation: "受限清理导入残留")
                defer { withExtendedLifetime(lease) {} }
                guard verifyCleanupEntryUnchanged(entry) else {
                    throw RepositoryIssue("残留内容或目录身份已被修改，停止清理并保留现场")
                }
                try fm.removeItem(at: URL(fileURLWithPath: entry.targetPath))
                removed.append(entry.displayName)
            case .exclusiveCloneStagingDirectory:
                let lease = try RepositoryLease(directory: entry.targetPath, operation: "受限清理导入暂存目录")
                defer { withExtendedLifetime(lease) {} }
                guard verifyCleanupEntryUnchanged(entry) else {
                    throw RepositoryIssue("暂存内容或目录身份已被修改，停止清理并保留现场")
                }
                DeliveryWorkspace.removeReadOnlyTree(at: URL(fileURLWithPath: entry.targetPath))
                guard !fm.fileExists(atPath: entry.targetPath) else {
                    throw RepositoryIssue("无法完整移除导入暂存目录，已保留现场供手动检查")
                }
                removed.append(entry.displayName)
            }
        }
        return removed
    }

    @concurrent nonisolated static func initialize(
        _ directory: URL,
        name: String,
        remote: String?,
        capacity: Int? = nil,
        tracker: RepositoryImportTracker? = nil,
        confirm: @MainActor @Sendable (String) -> Bool = { AppStore.review("信任并检出", $0) }
    ) async throws {
        let path = directory.path
        // 固定目标父目录描述符（O_NOFOLLOW | O_DIRECTORY），贯穿前置核验与原子 renameatx_np(..., RENAME_EXCL) 发布
        let targetFD = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard targetFD >= 0 else {
            throw RepositoryIssue("目标目录不可访问或已被替换为符号链接，已保留现场")
        }
        defer { Darwin.close(targetFD) }
        var targetStat = stat()
        guard Darwin.fstat(targetFD, &targetStat) == 0, (targetStat.st_mode & S_IFMT) == S_IFDIR else {
            throw RepositoryIssue("无法核验目标目录身份，已保留现场")
        }
        let destIdentity = (dev: UInt64(bitPattern: Int64(targetStat.st_dev)), ino: targetStat.st_ino, uid: targetStat.st_uid)

        let lease = try RepositoryLease(directory: path, operation: remote == nil ? "初始化仓库" : "导入仓库")
        defer { withExtendedLifetime(lease) {} }
        let fm = FileManager.default
        let volume = try directory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        let minimumSpace: Int64 = remote == nil ? 4 * 1024 * 1024 : 64 * 1024 * 1024
        guard let free = capacity.map(Int64.init) ?? volume.volumeAvailableCapacity.map(Int64.init), free >= minimumSpace else {
            throw RepositoryIssue("目标磁盘可用空间不足，已停止初始化或克隆")
        }

        // 前置严格核验当前（基于 targetFD）及全部祖先目录不存在 .git；任何非 ENOENT 错误均 fail-closed 停止
        let destGitPath = directory.appendingPathComponent(".git").path
        var probeStat = stat()
        if Darwin.fstatat(targetFD, ".git", &probeStat, AT_SYMLINK_NOFOLLOW) == 0 {
            throw RepositoryIssue("当前或父目录已有仓库")
        }
        guard errno == ENOENT else {
            throw RepositoryIssue("无法核验目标目录状态，已停止初始化或克隆并保留现场")
        }
        var parent = directory
        while parent.path != "/" {
            parent.deleteLastPathComponent()
            var parentGitStat = stat()
            let candidate = parent.appendingPathComponent(".git").path
            if Darwin.lstat(candidate, &parentGitStat) == 0 {
                throw RepositoryIssue("当前或父目录已有仓库")
            }
            guard errno == ENOENT else {
                throw RepositoryIssue("无法核验父目录仓库状态，已停止初始化或克隆并保留现场")
            }
        }

        guard !name.hasPrefix("-"), (try? await run(path, ["rev-parse", "--git-dir"])) == nil else {
            throw RepositoryIssue("分支名或目标目录不可用")
        }
        _ = try await run(path, ["check-ref-format", "refs/heads/" + name])

        if let remote {
            guard allowed(remote) else { throw RepositoryIssue("地址不受信任或目标非空") }
            let existingEntries: [String]
            do {
                existingEntries = try fm.contentsOfDirectory(atPath: path)
            } catch {
                throw RepositoryIssue("无法读取目标目录内容，已停止克隆并保留现场")
            }
            guard existingEntries.isEmpty else { throw RepositoryIssue("地址不受信任或目标非空") }
        }

        // 无论本地初始化还是克隆，均在与目标同文件系统的独占 0700 暂存目录内执行 git init / fetch / checkout，
        // 严禁在用户目标目录内直接运行 git init，防止并发插入 .git 或 .git 符号链接导致越界写入或误删外部目录。
        let staging = try createExclusiveSameFilesystemStaging(for: directory, expectedDev: destIdentity.dev)
        let stagingURL = staging.url
        let stageFD = staging.fd
        let stagingDev = staging.dev
        let stagingIno = staging.ino
        let stagingPath = stagingURL.path
        defer { Darwin.close(stageFD) }

        var committedToDestination = false
        var publishedToDestinationItems: [String] = []
        var expectedRemainingItemDigests: [String: (dev: UInt64, ino: UInt64, digest: String)]? = nil
        defer {
            if !committedToDestination {
                if let tracker {
                    var currentStat = stat()
                    if Darwin.lstat(stagingPath, &currentStat) == 0,
                       (currentStat.st_mode & S_IFMT) == S_IFDIR,
                       UInt64(bitPattern: Int64(currentStat.st_dev)) == stagingDev,
                       currentStat.st_ino == stagingIno {
                        // 若已进入逐项发布阶段，必须核对暂存区中仅剩未迁出条目且其 (dev, ino) 与首次迁入前摘要完全一致，任何不确定性一律保留现场
                        var stagingProvenClean = true
                        if let expectedMap = expectedRemainingItemDigests {
                            let actualRemaining = (try? fm.contentsOfDirectory(atPath: stagingPath)) ?? []
                            let expectedRemainingKeys = Set(expectedMap.keys).subtracting(publishedToDestinationItems)
                            if Set(actualRemaining) != expectedRemainingKeys {
                                stagingProvenClean = false
                            } else {
                                for name in actualRemaining {
                                    guard let snap = expectedMap[name] else {
                                        stagingProvenClean = false
                                        break
                                    }
                                    var st = stat()
                                    let itemPath = stagingURL.appendingPathComponent(name).path
                                    guard Darwin.fstatat(stageFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0,
                                          UInt64(bitPattern: Int64(st.st_dev)) == snap.dev,
                                          st.st_ino == snap.ino,
                                          (try? digest(itemPath, excludeGit: false, checkCancellation: false)) == snap.digest else {
                                        stagingProvenClean = false
                                        break
                                    }
                                }
                            }
                        }
                        if stagingProvenClean,
                           let stagingDigest = try? digest(stagingPath, excludeGit: false, checkCancellation: false) {
                            tracker.replace(with: [
                                RepositoryImportCleanupEntry(
                                    scope: .exclusiveCloneStagingDirectory,
                                    targetPath: stagingPath,
                                    displayName: stagingURL.lastPathComponent,
                                    targetDev: stagingDev,
                                    targetIno: stagingIno,
                                    createdDigest: stagingDigest,
                                    publishedToDestination: publishedToDestinationItems
                                )
                            ])
                        }
                    }
                } else {
                    DeliveryWorkspace.removeReadOnlyTree(at: stagingURL)
                }
            }
        }

        // 辅助函数：通过已固定的 stageFD 与 targetFD 原子发布 .git（RENAME_EXCL 遇任何已存在目录/文件/符号链接必返回 EEXIST）
        func atomicPublishGitDirectory() async throws {
            var stagedGitStat = stat()
            guard Darwin.fstatat(stageFD, ".git", &stagedGitStat, AT_SYMLINK_NOFOLLOW) == 0,
                  (stagedGitStat.st_mode & S_IFMT) == S_IFDIR else {
                throw RepositoryIssue("暂存仓库元数据缺失或无效，已停止发布并保留现场")
            }
            let stagedGitDev = UInt64(bitPattern: Int64(stagedGitStat.st_dev))
            let stagedGitIno = stagedGitStat.st_ino
            let stagedGitDigest = try digest(stagingURL.appendingPathComponent(".git").path, excludeGit: false, checkCancellation: false)

            #if DEBUG
            if let hook = Self.beforeAtomicPublishHook {
                await hook(directory)
            }
            #endif

            let currentDest = try verifyRealDirectoryIdentity(path)
            let currentStage = try verifyRealDirectoryIdentity(stagingPath)
            guard currentDest.dev == destIdentity.dev, currentDest.ino == destIdentity.ino,
                  currentStage.dev == stagingDev, currentStage.ino == stagingIno else {
                throw RepositoryIssue("发布前目标或暂存目录身份发生变化，已停止并保留现场")
            }
            if remote != nil {
                guard (try fm.contentsOfDirectory(atPath: path)).isEmpty else {
                    throw RepositoryIssue("目标目录已非空，已拒绝迁入并保留现场")
                }
            }

            guard Darwin.renameatx_np(stageFD, ".git", targetFD, ".git", UInt32(RENAME_EXCL)) == 0 else {
                let err = errno
                if err == EEXIST {
                    throw RepositoryIssue("目标目录已存在 .git（或符号链接），已原子拒绝覆盖并保留现场")
                }
                throw RepositoryIssue("原子发布 .git 失败（errno \(err)），已保留现场")
            }

            committedToDestination = true
            DeliveryWorkspace.removeReadOnlyTree(at: stagingURL)

            // 仅在本次 renameatx_np(..., RENAME_EXCL) 原子发布成功后，才用已知 inode 与摘要登记 .git 归属
            var publishedStat = stat()
            if Darwin.fstatat(targetFD, ".git", &publishedStat, AT_SYMLINK_NOFOLLOW) == 0,
               (publishedStat.st_mode & S_IFMT) == S_IFDIR,
               UInt64(bitPattern: Int64(publishedStat.st_dev)) == stagedGitDev,
               publishedStat.st_ino == stagedGitIno {
                tracker?.replace(with: [
                    RepositoryImportCleanupEntry(
                        scope: .initializedGitDirectory(
                            parentPath: path,
                            parentDev: destIdentity.dev,
                            parentIno: destIdentity.ino
                        ),
                        targetPath: destGitPath,
                        displayName: ".git",
                        targetDev: stagedGitDev,
                        targetIno: stagedGitIno,
                        createdDigest: stagedGitDigest
                    )
                ])
            }
        }

        // 路径 A：本地初始化（git init）—— 在独占暂存目录内运行 git init，再经 RENAME_EXCL 原子发布 .git
        _ = try await run(stagingPath, ["init", "--template=", "-b", name])
        guard let remote else {
            try await atomicPublishGitDirectory()
            return
        }

        // 路径 B：受控克隆
        let stagingRepo = try await open(stagingPath)
        _ = try await stagingRepo.git(["remote", "add", "origin", remote])
        _ = try await stagingRepo.git(["config", "branch.\(name).remote", "origin"])
        _ = try await stagingRepo.git(["config", "branch.\(name).merge", "refs/heads/" + name])
        let mapping = Upstream(branch: "refs/heads/" + name, remote: "origin", source: "refs/heads/" + name, tracking: "refs/remotes/origin/" + name, address: remote)
        guard try await stagingRepo.git(["remote", "get-url", "--all", "origin"]) == remote else {
            throw RepositoryIssue("读端被配置重写，未下载")
        }
        let heads = try await IsolatedGitTransport.run(endpoint: remote, arguments: ["ls-remote", "--heads", "--", remote])
        if heads.isEmpty {
            try await atomicPublishGitDirectory()
            return
        }
        guard heads.split(separator: "\n").contains(where: { $0.hasSuffix("\t" + mapping.source) }) else {
            throw RepositoryIssue("目标分支不存在，已保留暂存仓库")
        }
        _ = try await run(stagingPath, fetchArguments(mapping), timeout: 120)
        let oid = try await stagingRepo.git(["rev-parse", mapping.tracking])
        guard heads.split(separator: "\n").contains(Substring(oid + "\t" + mapping.source)) else {
            throw RepositoryIssue("下载期间目标分支已移动，请重新核对")
        }
        let initial = try await stagingRepo.snapshot()
        guard await confirm("\(remote)\n\(path)\n\(name) · \(oid)"),
              try await stagingRepo.snapshot() == initial,
              try fm.contentsOfDirectory(atPath: stagingPath) == [".git"] else {
            throw RepositoryIssue("未检出，已保留暂存下载内容")
        }
        // 信任确认后再次核验目标目录身份与空状态；若期间用户向目标目录写入了文件，绝不覆盖且仅保留暂存目录供处理
        let verifiedDest = try verifyRealDirectoryIdentity(path)
        guard verifiedDest.dev == destIdentity.dev, verifiedDest.ino == destIdentity.ino,
              (try fm.contentsOfDirectory(atPath: path)).isEmpty else {
            throw RepositoryIssue("目标目录在信任确认期间已发生变化，未检出，已保留暂存内容")
        }
        _ = try await stagingRepo.git(["merge", "--ff-only", "--no-overwrite-ignore", oid])

        #if DEBUG
        if let hook = Self.beforeAtomicPublishHook {
            await hook(directory)
        }
        #endif

        let finalDest = try verifyRealDirectoryIdentity(path)
        let finalStage = try verifyRealDirectoryIdentity(stagingPath)
        guard finalDest.dev == destIdentity.dev, finalDest.ino == destIdentity.ino,
              finalStage.dev == stagingDev, finalStage.ino == stagingIno,
              (try fm.contentsOfDirectory(atPath: path)).isEmpty else {
            throw RepositoryIssue("迁入前目标或暂存目录身份发生变化，已保留现场")
        }
        // 非空克隆逐项通过固定 FD 的 renameatx_np(..., RENAME_EXCL) 迁入；
        // 任何条目一旦迁入目标目录对用户可见，若后续发生冲突或失败，严禁将其移回暂存区或纳入清理清单，必须原地完整保留。
        let stagedItems = try fm.contentsOfDirectory(atPath: stagingPath).sorted { lhs, rhs in
            if lhs == ".git" { return false }
            if rhs == ".git" { return true }
            return lhs < rhs
        }
        // 在首次迁入前记录全部暂存条目的 (dev, ino) 与内容摘要，供中途冲突时校验未暴露的剩余暂存目录归属
        var prePublishSnapshots: [String: (dev: UInt64, ino: UInt64, digest: String)] = [:]
        for item in stagedItems {
            guard !item.isEmpty, item != ".", item != "..", !item.contains("/") else {
                throw RepositoryIssue("暂存条目名无效，已停止迁入并保留现场")
            }
            var itemStat = stat()
            guard Darwin.fstatat(stageFD, item, &itemStat, AT_SYMLINK_NOFOLLOW) == 0 else {
                throw RepositoryIssue("无法读取暂存条目身份，已停止迁入并保留现场")
            }
            let itemDigest = try digest(stagingURL.appendingPathComponent(item).path, excludeGit: false, checkCancellation: false)
            prePublishSnapshots[item] = (
                dev: UInt64(bitPattern: Int64(itemStat.st_dev)),
                ino: itemStat.st_ino,
                digest: itemDigest
            )
        }
        expectedRemainingItemDigests = prePublishSnapshots

        for item in stagedItems {
            let rc = Darwin.renameatx_np(stageFD, item, targetFD, item, UInt32(RENAME_EXCL))
            guard rc == 0 else {
                let err = errno
                if publishedToDestinationItems.isEmpty {
                    if err == EEXIST {
                        throw RepositoryIssue("目标目录已存在同名冲突项「\(item)」，已原子拒绝覆盖，目标目录未改动")
                    }
                    throw RepositoryIssue("原子迁入克隆条目失败（errno \(err)），目标目录未改动，已保留现场")
                } else {
                    let preview = publishedToDestinationItems.prefix(5).joined(separator: "、")
                    let countText = publishedToDestinationItems.count > 5
                        ? " 等共 \(publishedToDestinationItems.count) 项"
                        : "（共 \(publishedToDestinationItems.count) 项）"
                    throw RepositoryIssue("迁入「\(item)」时目标目录出现冲突（errno \(err)），已停止继续迁入；此前已迁入目标目录的 \(preview)\(countText) 已完整保留在原位未改动，不会回滚或清理")
                }
            }
            publishedToDestinationItems.append(item)
            #if DEBUG
            if let afterItemHook = Self.afterEachCloneItemPublishedHook {
                await afterItemHook(directory, item)
            }
            #endif
        }
        committedToDestination = true
        tracker?.clear()
        DeliveryWorkspace.removeReadOnlyTree(at: stagingURL)
    }
}
