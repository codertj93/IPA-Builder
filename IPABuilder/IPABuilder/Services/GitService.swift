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

        let currentBranch = (await branchTask).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawStatus = (await statusTask).stdout
        let rawGitDir = (await gitDirTask).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let upstreamRes = await upstreamTask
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
            try? await Task.sleep(for: .seconds(timeoutSeconds))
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

        let res = await ShellRunner.run(
            executable: "/usr/bin/git",
            arguments: ["-C", repoPath, "pull", "--ff-only"],
            extraEnv: nonInteractiveEnv
        )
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

    private static func cleanGitError(_ raw: String) -> String {
        let lines = raw.split(separator: "\n")
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.suffix(2).joined(separator: " | ")
    }
}
