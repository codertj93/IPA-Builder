import Foundation

nonisolated struct GitBranchItem: Identifiable, Sendable, Hashable {
    var id: String { "\(isRemote ? "remote" : "local")::\(name)" }
    var name: String          // 本地分支如 "main"，远程分支如 "origin/release/1.0"
    var isRemote: Bool
    var isCurrent: Bool
    var shortHash: String
    var subject: String
    var relativeDate: String

    /// 去除 origin/ 等远端前缀后的目标本地分支名
    var localTrackingName: String {
        guard isRemote, let slash = name.firstIndex(of: "/") else { return name }
        return String(name[name.index(after: slash)...])
    }
}

nonisolated struct GitWorkingTreeStatus: Sendable, Hashable {
    var isGitRepo: Bool = false
    var currentBranch: String = ""
    var upstreamBranch: String = ""
    var hasUncommittedChanges: Bool = false
    var stagedOrModifiedCount: Int = 0
    var untrackedCount: Int = 0
    var changedFiles: [String] = []
    var behindCount: Int = 0
    var aheadCount: Int = 0
    var hasOngoingGitOperation: Bool = false
    var fetchAttempted: Bool = false
    var fetchSucceeded: Bool = false

    var totalDirtyCount: Int { stagedOrModifiedCount + untrackedCount }

    /// 打包前是否需要弹窗提醒用户确认（存在未提交代码、未拉取的远程新提交或 Git 中间态）
    var needsPreBuildAttention: Bool {
        isGitRepo && (hasUncommittedChanges || behindCount > 0 || hasOngoingGitOperation)
    }
}

/// 安全的 Git 分支管理、远端更新检查与打包前代码卫士服务
nonisolated enum GitService {
    /// 扫描、预检与可见历史必须使用同一个对象图，缺失对象不隐式联网。
    static func read(_ arguments: [String]) async -> ShellResult {
        await ShellRunner.inspect(executable: "/usr/bin/git",
            arguments: ["--no-lazy-fetch", "--no-replace-objects", "-c", "core.fsmonitor=false", "-c", "submodule.recurse=false"] + arguments,
            extraEnv: ["GIT_ASKPASS": "/usr/bin/false", "GIT_OPTIONAL_LOCKS": "0", "GIT_GRAFT_FILE": "/dev/null"],
            timeout: .seconds(15))
    }

    /// 检测工作区实时状态（已修改/暂存、未跟踪文件、Merge/Rebase 中间态、相对上游分支的落后/领先提交数）
    static func inspectWorkingTree(at repoPath: String) async -> GitWorkingTreeStatus {
        // 同一份机器可读状态同时包含分支、上游和领先落后数，避免跨进程读取不同代次。
        async let statusTask = read(["-C", repoPath, "status", "--porcelain=v2", "-z", "--branch", "--ahead-behind"])
        async let directoryTask = read(["-C", repoPath, "rev-parse", "--absolute-git-dir"])
        let (status, directory) = await (statusTask, directoryTask)
        guard status.succeeded, directory.succeeded, !Task.isCancelled else {
            return GitWorkingTreeStatus(isGitRepo: false)
        }
        let rawGitDir = directory.stdout.hasSuffix("\n") ? String(directory.stdout.dropLast()) : directory.stdout
        var currentBranch = ""
        var upstreamBranch = ""
        var ahead = 0, behind = 0
        var stagedOrModified = 0, untracked = 0
        var files = [String]()
        var lines = status.stdout.split(separator: "\0").makeIterator()
        while let line = lines.next() {
            if line.hasPrefix("# branch.head ") {
                currentBranch = String(line.dropFirst("# branch.head ".count))
                if currentBranch == "(detached)" { currentBranch = "HEAD" }
            } else if line.hasPrefix("# branch.upstream ") {
                upstreamBranch = String(line.dropFirst("# branch.upstream ".count))
            } else if line.hasPrefix("# branch.ab ") {
                let parts = line.split(separator: " ")
                guard parts.count == 4, let local = Int(parts[2]), let remote = Int(parts[3]), local >= 0, remote <= 0,
                      remote > Int.min else { return GitWorkingTreeStatus(isGitRepo: false) }
                ahead = local
                behind = -remote
            } else if line.hasPrefix("? ") {
                untracked += 1
                if files.count < 30 { files.append("[未跟踪] " + line.dropFirst(2)) }
            } else if let kind = line.first, "12u".contains(kind) {
                let count = kind == "1" ? 8 : (kind == "2" ? 9 : 10)
                let parts = line.split(separator: " ", maxSplits: count, omittingEmptySubsequences: false)
                guard parts.count == count + 1 else { return GitWorkingTreeStatus(isGitRepo: false) }
                let origin = kind == "2" ? lines.next() : nil
                guard kind != "2" || origin != nil else { return GitWorkingTreeStatus(isGitRepo: false) }
                stagedOrModified += 1
                if files.count < 30 {
                    let name = (origin.map { String($0) + " → " } ?? "") + String(parts[count])
                    files.append("[\(parts[1].filter { $0 != "." })] \(name)")
                }
            } else if !line.hasPrefix("# ") { return GitWorkingTreeStatus(isGitRepo: false) }
        }

        // 检查是否正处于 Merge / Rebase / Cherry-Pick / Revert 中间状态
        let ongoingOp: Bool = {
            guard !rawGitDir.isEmpty else { return false }
            let resolvedGitDir = rawGitDir.hasPrefix("/")
                ? rawGitDir
                : URL(fileURLWithPath: repoPath).appendingPathComponent(rawGitDir).path
            let fm = FileManager.default
            let markers = ["MERGE_HEAD", "rebase-merge", "rebase-apply", "CHERRY_PICK_HEAD", "REVERT_HEAD", "sequencer", "MERGE_AUTOSTASH", "BISECT_START"]
            return markers.contains { fm.fileExists(atPath: URL(fileURLWithPath: resolvedGitDir).appendingPathComponent($0).path) }
        }()

        return GitWorkingTreeStatus(
            isGitRepo: true,
            currentBranch: currentBranch,
            upstreamBranch: upstreamBranch,
            hasUncommittedChanges: (stagedOrModified + untracked) > 0,
            stagedOrModifiedCount: stagedOrModified,
            untrackedCount: untracked,
            changedFiles: files,
            behindCount: behind,
            aheadCount: ahead,
            hasOngoingGitOperation: ongoingOp
        )
    }

    /// 带超时保护的非交互式 git fetch（离线或无权访问远端时自动优雅超时，绝不卡死界面）
    static func fetchRemote(at repoPath: String, timeoutSeconds: TimeInterval = 5.0, approved: RepositorySession.Upstream? = nil) async -> Bool {
        do {
            let repo = try await RepositorySession.open(repoPath)
            let lease = try RepositoryLease(directory: repo.common, operation: "抓取上游")
            defer { withExtendedLifetime(lease) {} }
            let current = try await repo.upstream()
            guard approved == nil || current == approved else { return false }
            _ = try await repo.fetch(current, timeout: timeoutSeconds)
            return true
        } catch { return false }
    }

    /// 打包前实时代码卫士：快速拉取远端引用索引 + 实时扫描未提交与未拉取提交
    static func preBuildCheck(at repoPath: String, fetchTimeout: TimeInterval = 4.5, approved: RepositorySession.Upstream? = nil) async -> GitWorkingTreeStatus {
        let fetched = await fetchRemote(at: repoPath, timeoutSeconds: fetchTimeout, approved: approved)
        var status = await inspectWorkingTree(at: repoPath)
        status.fetchAttempted = true
        status.fetchSucceeded = fetched
        return status
    }

    /// 列出全部本地分支与尚未在本地检出的远程分支（按最近提交时间倒序）
    static func listBranches(at repoPath: String) async -> [GitBranchItem] {
        let fmt = "%(refname:short)\u{1F}%(HEAD)\u{1F}%(objectname:short)\u{1F}%(subject)\u{1F}%(committerdate:relative)"

        async let localTask = read(["-C", repoPath, "for-each-ref", "--sort=-committerdate", "--format=\(fmt)", "refs/heads"])
        async let remoteTask = read(["-C", repoPath, "for-each-ref", "--sort=-committerdate", "--format=\(fmt)", "refs/remotes"])

        var locals: [GitBranchItem] = []
        var localNames: Set<String> = []
        for rawLine in (await localTask).stdout.split(separator: "\n") {
            let parts = String(rawLine).split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 5, !parts[0].isEmpty else { continue }
            localNames.insert(parts[0])
            locals.append(GitBranchItem(
                name: parts[0],
                isRemote: false,
                isCurrent: parts[1].trimmingCharacters(in: .whitespaces) == "*",
                shortHash: parts[2],
                subject: parts[3],
                relativeDate: parts[4]
            ))
        }

        var remotes: [GitBranchItem] = []
        for rawLine in (await remoteTask).stdout.split(separator: "\n") {
            let parts = String(rawLine).split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 5, !parts[0].isEmpty else { continue }
            let refName = parts[0]
            // 过滤 origin/HEAD 符号指针以及同名本地分支已存在的远程跟踪分支
            if refName.hasSuffix("/HEAD") || !refName.contains("/") { continue }
            let item = GitBranchItem(
                name: refName,
                isRemote: true,
                isCurrent: false,
                shortHash: parts[2],
                subject: parts[3],
                relativeDate: parts[4]
            )
            if !localNames.contains(item.localTrackingName) {
                remotes.append(item)
            }
        }

        return locals + remotes
    }

    /// 安全切换 Git 分支：服务端二次强校验工作区干净，默认严格禁止在存在未提交修改时切换；
    /// 仅当用户显式确认 stashFirst = true 时才先执行 git stash push -u 再切换，绝不丢失代码。
    static func switchBranch(
        at repoPath: String,
        target: GitBranchItem,
        stashFirst: Bool = false,
        confirm: @MainActor @Sendable (String) -> Bool = { _ in false }
    ) async -> (succeeded: Bool, message: String) {
        let repo: RepositorySession
        let lease: RepositoryLease
        do {
            repo = try await RepositorySession.open(repoPath)
            lease = try RepositoryLease(directory: repo.common, operation: "切换分支")
        } catch { return (false, error.localizedDescription) }
        defer { withExtendedLifetime(lease) {} }
        let ref = target.isRemote ? "refs/remotes/" + target.name : "refs/heads/" + target.name
        guard !target.name.hasPrefix("-"), !target.name.contains("\n"),
              let oid = try? await repo.git(["show-ref", "--verify", "--hash", ref]),
              !target.shortHash.isEmpty, oid.hasPrefix(target.shortHash) else { return (false, "目标分支已变化") }
        if !target.isRemote,
           let holder = try? await repo.git(["for-each-ref", "--format=%(worktreepath)", ref]),
           !holder.isEmpty, URL(fileURLWithPath: holder).resolvingSymlinksInPath().path != repo.root {
            return (false, "该分支正被其他工作树占用，不可切换，可在 Git 管理中按完整提交号合并到当前分支")
        }
        let status = await inspectWorkingTree(at: repoPath)
        guard status.isGitRepo else {
            return (false, "当前目录不是有效的 Git 仓库")
        }
        if status.hasOngoingGitOperation {
            return (false, "仓库正处于 Merge / Rebase / Cherry-Pick 中间状态，请先在终端完成或中止当前操作后再切换分支。")
        }
        guard !status.hasUncommittedChanges || stashFirst else { return (false, "工作树有未提交修改") }
        do {
            let snapshot = try await repo.snapshot()
            let files = try await repo.git(["diff", "--no-ext-diff", "--no-textconv", "--name-status", "HEAD", oid])
            let dirty = try await repo.git(["status", "--short", "--untracked-files=all"])
            try await repo.checkCollisions(oid)
            guard await confirm("\(repo.root)\n\(status.currentBranch) → \(ref) · \(oid)\n\(files)\n\(stashFirst ? "贮藏含未跟踪文件" : "")\n\(dirty)"),
                  try await repo.snapshot() == snapshot else { return (false, "切换已取消或输入已变化") }
        } catch { return (false, error.localizedDescription) }
        if status.hasUncommittedChanges {
            guard stashFirst else {
                return (false, "检测到工作区存在 \(status.totalDirtyCount) 处未提交修改，Git 不允许直接切换分支。请先提交代码，或选择「暂存修改 (git stash) 并切换」。")
            }
            let stashMsg = "IPABuilder auto-stash before switching to \(target.localTrackingName)"
            do { _ = try await repo.git(["stash", "push", "-u", "-m", stashMsg]) }
            catch { return (false, "贮藏结果待核对，请检查索引和工作树") }
            let recheck = await inspectWorkingTree(at: repoPath)
            guard recheck.isGitRepo, !recheck.hasOngoingGitOperation else {
                return (false, "修改已暂存，但无法确认当前工作区状态，已停止切换。")
            }
            if recheck.hasUncommittedChanges {
                return (false, "暂存后工作区仍有未清理变更，已中止切换以保护代码安全。")
            }
        }

        do {
            try await repo.requireClean(ignoringUnrelated: true)
            try await repo.checkCollisions(oid)
        } catch { return (false, error.localizedDescription) }
        guard (try? await repo.git(["show-ref", "--verify", "--hash", ref])) == oid else { return (false, "目标已变化") }
        do {
            let args = ["checkout", "--no-overwrite-ignore", "--no-recurse-submodules"] + (target.isRemote ? ["--track"] : []) + [target.name, "--"]
            _ = try await repo.git(args)
            guard try await repo.git(["rev-parse", "HEAD"]) == oid,
                  try await repo.git(["symbolic-ref", "HEAD"]) == "refs/heads/" + target.localTrackingName else { return (false, "实际分支或提交不符，请复核现场") }
            return (true, "已切换至 \(target.localTrackingName)")
        } catch { return (false, "切换未确认，请核对分支、贮藏及工作树") }
    }

    /// 安全拉取当前分支最新代码（严格采用 --ff-only 并在未提交修改时拒绝，杜绝意外冲突与脏合并）
    static func pullLatest(at repoPath: String, approved: RepositorySession.Upstream? = nil, confirm: @MainActor @Sendable (String) -> Bool = { _ in false }) async -> (succeeded: Bool, message: String) {
        do {
            let repo = try await RepositorySession.open(repoPath)
            return (true, try await repo.pull(approved: approved, confirm: confirm))
        } catch { return (false, error.localizedDescription) }
    }

    struct SmartChangelogResult: Sendable, Equatable {
        var text: String
        var includedCount: Int
        var filteredCount: Int
        var scopeLabel: String
    }

    /// 智能增量生成更新说明（简洁高信噪比）：
    /// 1) 优先仅提取「自上次成功打包 Commit」以来的增量变更；
    /// 2) 其次提取「自最近 Tag」以来的变更（若超过 15 条说明 Tag 过旧，自动收敛到最近一次开发窗口）；
    /// 3) 自动过滤 Merge / chore / docs / style / wip / 重复提交等噪音，去除 Commit 哈希与英文前缀，提炼最多 6 条最核心变更。
    static func generateSmartChangelog(
        at repoPath: String,
        sinceCommitHash: String? = nil,
        maxItems: Int = 6
    ) async -> String {
        let res = await generateSmartChangelogDetailed(
            at: repoPath,
            sinceCommitHash: sinceCommitHash,
            maxItems: maxItems
        )
        return res.text
    }

    static func generateSmartChangelogDetailed(
        at repoPath: String,
        sinceCommitHash: String? = nil,
        maxItems: Int = 6
    ) async -> SmartChangelogResult {
        let formatArg = "--pretty=format:%ct\u{1F}%h\u{1F}%s"
        do {
            let range = try await RepositorySession.draftRange(repoPath, since: sinceCommitHash ?? "")
            let log = try await range.repo.git(["log", "--no-merges", "-n", "20", formatArg, range.expression, "--"])
            return formatSmartChangelogDetailed(fromTimestampedLog: log, maxItems: maxItems, restrictToRecentWindow: false,
                                                scopeLabel: log.isEmpty ? "暂无新提交" : range.expression)
        } catch {
            return formatSmartChangelogDetailed(fromTimestampedLog: "", maxItems: maxItems,
                                                restrictToRecentWindow: false, scopeLabel: error.localizedDescription)
        }
    }

    /// 纯函数：将 `hash<US>subject` 格式提交日志智能去噪、去重、精简并分组
    static func formatSmartChangelog(fromRawLog raw: String, maxItems: Int = 6) -> String {
        let converted = raw.split(separator: "\n").map { "0\u{1F}\($0)" }.joined(separator: "\n")
        return formatSmartChangelogDetailed(
            fromTimestampedLog: converted,
            maxItems: maxItems,
            restrictToRecentWindow: false,
            scopeLabel: "最近变更"
        ).text
    }

    static func formatSmartChangelogDetailed(
        fromTimestampedLog raw: String,
        maxItems: Int = 6,
        restrictToRecentWindow: Bool = false,
        scopeLabel: String = "最近变更"
    ) -> SmartChangelogResult {
        struct RawCommit {
            let timestamp: TimeInterval
            let subject: String
        }

        var rawCommits: [RawCommit] = []
        for line in raw.split(separator: "\n") {
            let parts = String(line).split(separator: "\u{1F}", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3 else { continue }
            let ts = TimeInterval(parts[0].trimmingCharacters(in: .whitespaces)) ?? 0
            let subject = parts[2].trimmingCharacters(in: .whitespaces)
            guard !subject.isEmpty else { continue }
            rawCommits.append(RawCommit(timestamp: ts, subject: subject))
        }

        guard !rawCommits.isEmpty else {
            return SmartChangelogResult(text: "", includedCount: 0, filteredCount: 0, scopeLabel: scopeLabel)
        }

        // 若无上次打包基线，按最近一次提交时间向前收敛 48 小时活跃开发窗口（至少保留最新 3 条兜底）
        let scopedCommits: [RawCommit]
        if restrictToRecentWindow, let newestTS = rawCommits.first?.timestamp, newestTS > 0 {
            let cutoff = newestTS - 48 * 3600
            let inWindow = rawCommits.filter { $0.timestamp >= cutoff }
            scopedCommits = inWindow.count >= 2 ? inWindow : Array(rawCommits.prefix(4))
        } else {
            scopedCommits = rawCommits
        }

        let noisePrefixes = [
            "merge branch ", "merge pull request ", "merge remote-tracking ", "merge tag ",
            "revert ", "chore:", "chore(", "ci:", "ci(", "docs:", "docs(",
            "style:", "style(", "test:", "test(", "build:", "build(",
            "wip", "tmp", "temp", "format", "lint", "bump ", "update pod", "pod update",
            "podfile.lock", "update readme", "更新版本", "测试提交", "提交代码", "代码提交", "合并代码", "解决冲突"
        ]

        let prefixStripRegex = try? NSRegularExpression(
            pattern: #"^(?:(?:feat|fix|perf|refactor|improve|opt|update)(?:\([^)]+\))?\s*[:：]\s*|\[[^\]]+\]\s*|【[^】]+】\s*)"#,
            options: [.caseInsensitive]
        )

        var feats: [String] = []
        var fixes: [String] = []
        var others: [String] = []
        var seenNormalized: Set<String> = []
        var filteredCount = 0

        for commit in scopedCommits {
            let subject = commit.subject
            let lower = subject.lowercased()

            let isJunkShort = subject.count <= 2 || subject.allSatisfy({ $0.isNumber || $0.isPunctuation || $0.isWhitespace })
            let isNoise = isJunkShort || noisePrefixes.contains(where: { lower.hasPrefix($0) || lower == $0 })
            if isNoise {
                filteredCount += 1
                continue
            }

            // 去除 Conventional Commit 英文前缀，让测试与产品经理可读
            var cleaned = subject
            if let regex = prefixStripRegex {
                let range = NSRange(cleaned.startIndex..., in: cleaned)
                let stripped = regex.stringByReplacingMatches(in: cleaned, options: [], range: range, withTemplate: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !stripped.isEmpty { cleaned = stripped }
            }

            // 归一化去重（忽略大小写、空格和末尾标点）
            let normKey = cleaned
                .lowercased()
                .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
            if normKey.isEmpty || seenNormalized.contains(normKey) {
                filteredCount += 1
                continue
            }
            seenNormalized.insert(normKey)

            if lower.hasPrefix("feat") || subject.contains("新增") || subject.contains("支持") || subject.contains("上线") {
                feats.append(cleaned)
            } else if lower.hasPrefix("fix") || subject.contains("修复") || subject.contains("解决") || subject.contains("兼容") {
                fixes.append(cleaned)
            } else {
                others.append(cleaned)
            }
        }

        // 兜底：若全部提交恰好都是 chore/杂项导致被滤空，保留最新 2 条精简展示
        if feats.isEmpty && fixes.isEmpty && others.isEmpty {
            let fallbackItems = scopedCommits.prefix(min(2, maxItems)).map(\.subject)
            let body = fallbackItems.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
            return SmartChangelogResult(
                text: body,
                includedCount: fallbackItems.count,
                filteredCount: max(0, scopedCommits.count - fallbackItems.count),
                scopeLabel: scopeLabel
            )
        }

        // 智能配额裁剪：优先保留「新增」与「修复」，总数严格控制在 maxItems 以内（默认 6 条），告别冗长流水账
        var remaining = max(1, maxItems)
        let keptFeats = Array(feats.prefix(remaining))
        remaining -= keptFeats.count
        let keptFixes = Array(fixes.prefix(remaining))
        remaining -= keptFixes.count
        let keptOthers = Array(others.prefix(remaining))
        let totalIncluded = keptFeats.count + keptFixes.count + keptOthers.count
        let droppedByCap = (feats.count - keptFeats.count) + (fixes.count - keptFixes.count) + (others.count - keptOthers.count)

        let nonEmptyGroupCount = [keptFeats, keptFixes, keptOthers].filter { !$0.isEmpty }.count
        var sections: [String] = []

        func numbered(_ items: [String]) -> String {
            items.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        }

        if nonEmptyGroupCount == 1 {
            // 仅单一类别时省去多余分类标题，极致精炼
            let single = !keptFeats.isEmpty ? keptFeats : (!keptFixes.isEmpty ? keptFixes : keptOthers)
            sections.append(numbered(single))
        } else {
            if !keptFeats.isEmpty { sections.append("新增：\n" + numbered(keptFeats)) }
            if !keptFixes.isEmpty { sections.append("修复：\n" + numbered(keptFixes)) }
            if !keptOthers.isEmpty { sections.append("优化：\n" + numbered(keptOthers)) }
        }

        return SmartChangelogResult(
            text: sections.joined(separator: "\n\n"),
            includedCount: totalIncluded,
            filteredCount: filteredCount + droppedByCap,
            scopeLabel: scopeLabel
        )
    }

    /// 获取仓库当前实时 HEAD 短哈希（用于打包成功后精准记录增量变更基线，无需依赖历史扫描缓存）
    static func currentHeadShortHash(at repoPath: String) async -> String? {
        let res = await read(["-C", repoPath, "rev-parse", "--short", "HEAD"])
        guard res.succeeded else { return nil }
        let hash = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return hash.isEmpty ? nil : hash
    }

    private static func cleanGitError(_ raw: String) -> String {
        let lines = raw.split(separator: "\n")
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.suffix(2).joined(separator: " | ")
    }
}
