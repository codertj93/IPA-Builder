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
    private static let nonInteractiveEnv: [String: String] = [
        "GIT_TERMINAL_PROMPT": "0",
        "GIT_ASKPASS": "/usr/bin/true"
    ]

    /// 检测工作区实时状态（已修改/暂存、未跟踪文件、Merge/Rebase 中间态、相对上游分支的落后/领先提交数）
    static func inspectWorkingTree(at repoPath: String) async -> GitWorkingTreeStatus {
        let check = await ShellRunner.run(
            executable: "/usr/bin/git",
            arguments: ["-C", repoPath, "rev-parse", "--is-inside-work-tree"],
            extraEnv: nonInteractiveEnv
        )
        guard check.succeeded, check.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "true" else {
            return GitWorkingTreeStatus(isGitRepo: false)
        }

        async let branchTask = ShellRunner.run(
            executable: "/usr/bin/git",
            arguments: ["-C", repoPath, "rev-parse", "--abbrev-ref", "HEAD"],
            extraEnv: nonInteractiveEnv
        )
        async let statusTask = ShellRunner.run(
            executable: "/usr/bin/git",
            arguments: ["-C", repoPath, "status", "--porcelain"],
            extraEnv: nonInteractiveEnv
        )
        async let gitDirTask = ShellRunner.run(
            executable: "/usr/bin/git",
            arguments: ["-C", repoPath, "rev-parse", "--git-dir"],
            extraEnv: nonInteractiveEnv
        )
        async let upstreamTask = ShellRunner.run(
            executable: "/usr/bin/git",
            arguments: ["-C", repoPath, "rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"],
            extraEnv: nonInteractiveEnv
        )

        let (branch, status, directory, upstreamRes) = await (branchTask, statusTask, gitDirTask, upstreamTask)
        // 状态读取失败不能被当作干净工作区，否则可能在未确认的情况下切换分支。
        guard status.succeeded, directory.succeeded, !Task.isCancelled else {
            return GitWorkingTreeStatus(isGitRepo: false)
        }
        let currentBranch = branch.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawStatus = status.stdout
        let rawGitDir = directory.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let upstreamBranch = upstreamRes.succeeded
            ? upstreamRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            : ""

        var stagedOrModified = 0
        var untracked = 0
        var files: [String] = []
        for rawLine in rawStatus.split(separator: "\n") {
            let line = String(rawLine)
            guard line.count >= 3 else { continue }
            let code = String(line.prefix(2))
            let path = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            if code == "??" {
                untracked += 1
                if files.count < 30 { files.append("[未跟踪] \(path)") }
            } else {
                stagedOrModified += 1
                if files.count < 30 { files.append("[\(code.trimmingCharacters(in: .whitespaces))] \(path)") }
            }
        }

        // 检查是否正处于 Merge / Rebase / Cherry-Pick / Revert 中间状态
        let ongoingOp: Bool = {
            guard !rawGitDir.isEmpty else { return false }
            let resolvedGitDir = rawGitDir.hasPrefix("/")
                ? rawGitDir
                : URL(fileURLWithPath: repoPath).appendingPathComponent(rawGitDir).path
            let fm = FileManager.default
            let markers = ["MERGE_HEAD", "rebase-merge", "rebase-apply", "CHERRY_PICK_HEAD", "REVERT_HEAD"]
            return markers.contains { fm.fileExists(atPath: URL(fileURLWithPath: resolvedGitDir).appendingPathComponent($0).path) }
        }()

        // 检查相对上游分支的落后（未拉取）与领先（未推送）提交数
        var behind = 0
        var ahead = 0
        if !upstreamBranch.isEmpty {
            let countRes = await ShellRunner.run(
                executable: "/usr/bin/git",
                arguments: ["-C", repoPath, "rev-list", "--left-right", "--count", "\(upstreamBranch)...HEAD"],
                extraEnv: nonInteractiveEnv
            )
            if countRes.succeeded {
                let parts = countRes.stdout
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .split(whereSeparator: { $0.isWhitespace })
                    .compactMap { Int($0) }
                if parts.count >= 2 {
                    behind = parts[0]
                    ahead = parts[1]
                }
            }
        }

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
    static func fetchRemote(at repoPath: String, timeoutSeconds: TimeInterval = 5.0) async -> Bool {
        // 先确认确实配置了远端仓库，避免无远端仓库白等
        let remotes = await ShellRunner.run(
            executable: "/usr/bin/git",
            arguments: ["-C", repoPath, "remote"],
            extraEnv: nonInteractiveEnv
        )
        guard remotes.succeeded, !remotes.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }

        let box = ProcessCancellationBox()
        let timeoutTask = Task {
            do { try await Task.sleep(for: .seconds(timeoutSeconds)) } catch { return }
            box.cancel()
        }
        let res = await ShellRunner.stream(
            executable: "/usr/bin/git",
            arguments: ["-C", repoPath, "fetch", "--prune", "--quiet"],
            extraEnv: nonInteractiveEnv,
            cancellationBox: box
        ) { _, _ in }
        timeoutTask.cancel()
        return res.succeeded && !box.isCancelled
    }

    /// 打包前实时代码卫士：快速拉取远端引用索引 + 实时扫描未提交与未拉取提交
    static func preBuildCheck(at repoPath: String, fetchTimeout: TimeInterval = 4.5) async -> GitWorkingTreeStatus {
        let fetched = await fetchRemote(at: repoPath, timeoutSeconds: fetchTimeout)
        var status = await inspectWorkingTree(at: repoPath)
        status.fetchAttempted = true
        status.fetchSucceeded = fetched
        return status
    }

    /// 列出全部本地分支与尚未在本地检出的远程分支（按最近提交时间倒序）
    static func listBranches(at repoPath: String) async -> [GitBranchItem] {
        let fmt = "%(refname:short)\u{1F}%(HEAD)\u{1F}%(objectname:short)\u{1F}%(subject)\u{1F}%(committerdate:relative)"

        async let localTask = ShellRunner.run(
            executable: "/usr/bin/git",
            arguments: ["-C", repoPath, "for-each-ref", "--sort=-committerdate", "--format=\(fmt)", "refs/heads"],
            extraEnv: nonInteractiveEnv
        )
        async let remoteTask = ShellRunner.run(
            executable: "/usr/bin/git",
            arguments: ["-C", repoPath, "for-each-ref", "--sort=-committerdate", "--format=\(fmt)", "refs/remotes"],
            extraEnv: nonInteractiveEnv
        )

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
        stashFirst: Bool = false
    ) async -> (succeeded: Bool, message: String) {
        let status = await inspectWorkingTree(at: repoPath)
        guard status.isGitRepo else {
            return (false, "当前目录不是有效的 Git 仓库")
        }
        if status.hasOngoingGitOperation {
            return (false, "仓库正处于 Merge / Rebase / Cherry-Pick 中间状态，请先在终端完成或中止当前操作后再切换分支。")
        }
        if status.hasUncommittedChanges {
            guard stashFirst else {
                return (false, "检测到工作区存在 \(status.totalDirtyCount) 处未提交修改，Git 不允许直接切换分支。请先提交代码，或选择「暂存修改 (git stash) 并切换」。")
            }
            let stashMsg = "IPABuilder auto-stash before switching to \(target.localTrackingName)"
            let stashRes = await ShellRunner.run(
                executable: "/usr/bin/git",
                arguments: ["-C", repoPath, "stash", "push", "-u", "-m", stashMsg],
                extraEnv: nonInteractiveEnv
            )
            guard stashRes.succeeded else {
                return (false, "暂存本地修改失败：\(cleanGitError(stashRes.combinedOutput))")
            }
            let recheck = await inspectWorkingTree(at: repoPath)
            guard recheck.isGitRepo, !recheck.hasOngoingGitOperation else {
                return (false, "修改已暂存，但无法确认当前工作区状态，已停止切换。")
            }
            if recheck.hasUncommittedChanges {
                return (false, "暂存后工作区仍有未清理变更，已中止切换以保护代码安全。")
            }
        }

        let args: [String]
        if target.isRemote {
            args = ["-C", repoPath, "checkout", "--track", target.name]
        } else {
            args = ["-C", repoPath, "checkout", target.name]
        }

        let res = await ShellRunner.run(
            executable: "/usr/bin/git",
            arguments: args,
            extraEnv: nonInteractiveEnv
        )
        if res.succeeded {
            let suffix = stashFirst ? "（原本地修改已安全暂存至 git stash）" : ""
            return (true, "已切换至分支「\(target.localTrackingName)」\(suffix)")
        } else {
            return (false, "切换分支失败：\(cleanGitError(res.combinedOutput))")
        }
    }

    /// 安全拉取当前分支最新代码（严格采用 --ff-only 并在未提交修改时拒绝，杜绝意外冲突与脏合并）
    static func pullLatest(at repoPath: String) async -> (succeeded: Bool, message: String) {
        let status = await inspectWorkingTree(at: repoPath)
        guard status.isGitRepo else {
            return (false, "当前目录不是有效的 Git 仓库")
        }
        if status.hasOngoingGitOperation {
            return (false, "仓库正处于 Merge / Rebase 中间状态，无法自动拉取代码。")
        }
        if status.hasUncommittedChanges {
            return (false, "工作区存在 \(status.totalDirtyCount) 处未提交修改，请先提交或暂存本地修改后再拉取最新代码。")
        }

        let box = ProcessCancellationBox()
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            box.cancel()
        }
        defer { timeout.cancel() }
        let res = await ShellRunner.stream(
            executable: "/usr/bin/git",
            arguments: ["-C", repoPath, "pull", "--ff-only"],
            extraEnv: nonInteractiveEnv,
            cancellationBox: box
        ) { _, _ in }
        if box.isCancelled && !res.succeeded {
            return (false, "拉取超时，请检查网络和工作区状态后重试。")
        }
        if res.succeeded {
            return (true, "已拉取「\(status.currentBranch)」最新代码")
        } else {
            let raw = cleanGitError(res.combinedOutput)
            let lower = raw.lowercased()
            if lower.contains("not possible to fast-forward") || lower.contains("divergent") {
                return (false, "本地分支与远端存在分叉提交，无法自动快进拉取，请在终端执行 git pull --rebase 或手动合并。")
            }
            if lower.contains("no tracking information") {
                return (false, "当前分支未关联远程上游分支，请先在终端设置上游跟踪分支。")
            }
            return (false, "拉取失败：\(raw)")
        }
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
        var rawLog = ""
        var scopeLabel = "最近核心变更"

        // 1. 优先：自上次成功打包以来的严格增量提交
        if let hash = sinceCommitHash?.trimmingCharacters(in: .whitespacesAndNewlines), !hash.isEmpty {
            let verify = await ShellRunner.run(
                executable: "/usr/bin/git",
                arguments: ["-C", repoPath, "cat-file", "-e", "\(hash)^{commit}"],
                extraEnv: nonInteractiveEnv
            )
            if verify.succeeded {
                let res = await ShellRunner.run(
                    executable: "/usr/bin/git",
                    arguments: ["-C", repoPath, "log", "--no-merges", "-n", "20", formatArg, "\(hash)..HEAD"],
                    extraEnv: nonInteractiveEnv
                )
                let trimmed = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                if res.succeeded && !trimmed.isEmpty {
                    rawLog = trimmed
                    scopeLabel = "自上次打包以来的增量变更"
                } else {
                    // 距上次打包无任何新提交：仅返回最新 1 条，绝不把陈年历史全量倒出
                    let latest = await ShellRunner.run(
                        executable: "/usr/bin/git",
                        arguments: ["-C", repoPath, "log", "--no-merges", "-n", "1", formatArg],
                        extraEnv: nonInteractiveEnv
                    )
                    return formatSmartChangelogDetailed(
                        fromTimestampedLog: latest.stdout,
                        maxItems: 1,
                        restrictToRecentWindow: false,
                        scopeLabel: "距上次打包暂无新提交（已附最新提交）"
                    )
                }
            }
        }

        // 2. 其次：自最近 Tag 以来的增量提交（仅当数量合理 <= 15 时采用，避免半年前老 Tag 倒出几十条）
        if rawLog.isEmpty {
            let tagRes = await ShellRunner.run(
                executable: "/usr/bin/git",
                arguments: ["-C", repoPath, "describe", "--tags", "--abbrev=0"],
                extraEnv: nonInteractiveEnv
            )
            let latestTag = tagRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if tagRes.succeeded && !latestTag.isEmpty {
                let res = await ShellRunner.run(
                    executable: "/usr/bin/git",
                    arguments: ["-C", repoPath, "log", "--no-merges", "-n", "16", formatArg, "\(latestTag)..HEAD"],
                    extraEnv: nonInteractiveEnv
                )
                let lines = res.stdout.split(separator: "\n")
                if res.succeeded && !lines.isEmpty && lines.count <= 15 {
                    rawLog = res.stdout
                    scopeLabel = "自 \(latestTag) 以来的新增变更"
                }
            }
        }

        // 3. 回退：未打过包且无近期 Tag 时，仅取最近一次活跃开发窗口（最近 48 小时内，最多 6 条），绝不倾倒全量历史
        let useWindow = rawLog.isEmpty
        if rawLog.isEmpty {
            let res = await ShellRunner.run(
                executable: "/usr/bin/git",
                arguments: ["-C", repoPath, "log", "--no-merges", "-n", "15", formatArg],
                extraEnv: nonInteractiveEnv
            )
            rawLog = res.stdout
            scopeLabel = "最近活跃开发变更"
        }

        return formatSmartChangelogDetailed(
            fromTimestampedLog: rawLog,
            maxItems: maxItems,
            restrictToRecentWindow: useWindow,
            scopeLabel: scopeLabel
        )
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
        let res = await ShellRunner.run(
            executable: "/usr/bin/git",
            arguments: ["-C", repoPath, "rev-parse", "--short", "HEAD"],
            extraEnv: nonInteractiveEnv
        )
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
