import Foundation

nonisolated struct GitBranchItem: Identifiable, Sendable, Hashable {
    var id: String { "\(isRemote ? "remote" : "local")::\(name)" }
    var name: String          // 本地分支如 "main"，远程分支如 "origin/release/1.0"
    var isRemote: Bool
    var isCurrent: Bool
    var shortHash: String
    var subject: String
    var relativeDate: String
    var upstream: String = ""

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
    var ongoingOperationLabel: String = ""
    var fetchAttempted: Bool = false
    var fetchSucceeded: Bool = false

    var totalDirtyCount: Int { stagedOrModifiedCount + untrackedCount }

    /// 打包前是否需要弹窗提醒用户确认（存在未提交代码、未拉取的远程新提交或 Git 中间态）
    var needsPreBuildAttention: Bool {
        isGitRepo && (hasUncommittedChanges || behindCount > 0 || hasOngoingGitOperation)
    }
}

/// 完整的原生 Git 仓库服务：
/// - 覆盖工作区变更、暂存/撤暂存（含 Hunk 块级）、Diff 解析、提交/修正、分支管理、远端 HTTPS/SSH 同步、提交历史、Stash 贮藏与 Tag 标签；
/// - 全部远端命令均注入 `GIT_TERMINAL_PROMPT=0` 与超时控制，避免离线或无权限时阻塞界面。
nonisolated enum GitService {
    private static let nonInteractiveEnv: [String: String] = [
        "GIT_TERMINAL_PROMPT": "0",
        "LC_ALL": "C"
    ]

    /// 本地快速只读命令（不联网、不触发自动 fetch）
    static func read(_ arguments: [String]) async -> ShellResult {
        await ShellRunner.inspect(
            executable: "/usr/bin/git",
            arguments: ["--no-lazy-fetch", "--no-replace-objects", "-c", "core.fsmonitor=false", "-c", "submodule.recurse=false"] + arguments,
            extraEnv: ["GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0"],
            timeout: .seconds(15)
        )
    }

    /// 本地读写命令（自动带 GIT_TERMINAL_PROMPT=0 与超时保护）
    private static func runGit(
        at repoPath: String,
        arguments: [String],
        timeout: Duration = .seconds(20),
        extraEnv: [String: String] = [:]
    ) async -> ShellResult {
        var env = nonInteractiveEnv
        for (k, v) in extraEnv { env[k] = v }
        return await ShellRunner.inspect(
            executable: "/usr/bin/git",
            arguments: ["-C", repoPath] + arguments,
            extraEnv: env,
            timeout: timeout
        )
    }

    /// 通过 stdin 向 git 传入补丁（供块级暂存/撤暂存）
    private static func runGitWithStdin(
        at repoPath: String,
        arguments: [String],
        stdinText: String
    ) async -> ShellResult {
        await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", repoPath] + arguments
            process.environment = ShellRunner.enrichedEnvironment(extra: nonInteractiveEnv)

            let inPipe = Pipe()
            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardInput = inPipe
            process.standardOutput = outPipe
            process.standardError = errPipe

            do {
                try process.run()
            } catch {
                try? inPipe.fileHandleForWriting.close()
                try? inPipe.fileHandleForReading.close()
                try? outPipe.fileHandleForReading.close()
                try? outPipe.fileHandleForWriting.close()
                try? errPipe.fileHandleForReading.close()
                try? errPipe.fileHandleForWriting.close()
                return ShellResult(exitCode: -1, stdout: "", stderr: error.localizedDescription)
            }

            if let data = stdinText.data(using: .utf8) {
                try? inPipe.fileHandleForWriting.write(contentsOf: data)
            }
            try? inPipe.fileHandleForWriting.close()

            let outData = (try? outPipe.fileHandleForReading.readToEnd()) ?? Data()
            let errData = (try? errPipe.fileHandleForReading.readToEnd()) ?? Data()
            process.waitUntilExit()

            try? inPipe.fileHandleForReading.close()
            try? outPipe.fileHandleForReading.close()
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForWriting.close()

            return ShellResult(
                exitCode: process.terminationStatus,
                stdout: String(data: outData, encoding: .utf8) ?? "",
                stderr: String(data: errData, encoding: .utf8) ?? ""
            )
        }.value
    }

    // MARK: - 工作区状态与仓库全量快照

    /// 检测工作区实时状态（已修改/暂存、未跟踪文件、Merge/Rebase 中间态、相对上游分支的落后/领先提交数）
    static func inspectWorkingTree(at repoPath: String) async -> GitWorkingTreeStatus {
        async let statusTask = read(["-C", repoPath, "status", "--porcelain=v2", "-z", "--branch", "--ahead-behind"])
        async let directoryTask = read(["-C", repoPath, "rev-parse", "--absolute-git-dir"])
        let (status, directory) = await (statusTask, directoryTask)
        guard status.succeeded, directory.succeeded, !Task.isCancelled else {
            return GitWorkingTreeStatus(isGitRepo: false)
        }
        let rawGitDir = directory.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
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
                if parts.count == 4, let local = Int(parts[2]), let remote = Int(parts[3]), local >= 0, remote <= 0, remote > Int.min {
                    ahead = local
                    behind = -remote
                }
            } else if line.hasPrefix("? ") {
                untracked += 1
                if files.count < 30 { files.append("[未跟踪] " + line.dropFirst(2)) }
            } else if let kind = line.first, "12u".contains(kind) {
                let count = kind == "1" ? 8 : (kind == "2" ? 9 : 10)
                let parts = line.split(separator: " ", maxSplits: count, omittingEmptySubsequences: false)
                guard parts.count == count + 1 else { continue }
                let origin = kind == "2" ? lines.next() : nil
                stagedOrModified += 1
                if files.count < 30 {
                    let name = (origin.map { String($0) + " → " } ?? "") + String(parts[count])
                    files.append("[\(parts[1].filter { $0 != "." })] \(name)")
                }
            }
        }

        let ongoingLabel: String = {
            guard !rawGitDir.isEmpty else { return "" }
            let resolvedGitDir = rawGitDir.hasPrefix("/")
                ? rawGitDir
                : URL(fileURLWithPath: repoPath).appendingPathComponent(rawGitDir).path
            let fm = FileManager.default
            let markers: [(String, String)] = [
                ("MERGE_HEAD", "合并中 (Merge)"),
                ("rebase-merge", "变基中 (Rebase)"),
                ("rebase-apply", "变基中 (Rebase)"),
                ("CHERRY_PICK_HEAD", "拣选中 (Cherry-Pick)"),
                ("REVERT_HEAD", "回退中 (Revert)"),
                ("BISECT_START", "二分排查中 (Bisect)")
            ]
            for (file, label) in markers {
                if fm.fileExists(atPath: URL(fileURLWithPath: resolvedGitDir).appendingPathComponent(file).path) {
                    return label
                }
            }
            return ""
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
            hasOngoingGitOperation: !ongoingLabel.isEmpty,
            ongoingOperationLabel: ongoingLabel
        )
    }

    /// 一次性并行采集代码仓库工作台所需的全部核心状态
    static func loadWorkbenchSnapshot(at repoPath: String) async -> GitWorkbenchSnapshot {
        let status = await inspectWorkingTree(at: repoPath)
        guard status.isGitRepo else {
            return GitWorkbenchSnapshot(status: status)
        }
        async let changesTask = inspectChanges(at: repoPath)
        async let branchesTask = listBranches(at: repoPath)
        async let remotesTask = listRemotes(at: repoPath)
        async let stashesTask = listStashes(at: repoPath)
        async let tagsTask = listTags(at: repoPath)
        async let hasHeadTask = read(["-C", repoPath, "rev-parse", "--verify", "HEAD"])
        return await GitWorkbenchSnapshot(
            status: status,
            changes: changesTask,
            branches: branchesTask,
            remotes: remotesTask,
            stashes: stashesTask,
            tags: tagsTask,
            hasCommits: hasHeadTask.succeeded
        )
    }

    /// 解析工作区全部文件变更（区分已暂存、未暂存/未跟踪、合并冲突）
    static func inspectChanges(at repoPath: String) async -> GitChangesSnapshot {
        let res = await read(["-C", repoPath, "status", "--porcelain=v1", "-z", "--untracked-files=all"])
        guard res.succeeded else { return GitChangesSnapshot() }
        return parsePorcelainV1Changes(res.stdout)
    }

    /// 纯函数解析 `git status --porcelain=v1 -z` 输出（100% 可单测）
    static func parsePorcelainV1Changes(_ raw: String) -> GitChangesSnapshot {
        var staged: [GitFileChangeItem] = []
        var unstaged: [GitFileChangeItem] = []
        var conflicts: [GitFileChangeItem] = []

        let tokens = raw.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        var idx = 0
        while idx < tokens.count {
            let entry = tokens[idx]
            idx += 1
            guard entry.count >= 4 else { continue }
            let chars = Array(entry)
            let x = chars[0]
            let y = chars[1]
            let path = String(chars[3...])
            var oldPath: String? = nil

            if x == "R" || x == "C" || y == "R" || y == "C" {
                if idx < tokens.count {
                    oldPath = tokens[idx]
                    idx += 1
                }
            }

            // 合并冲突组合：DD / AU / UD / UA / DU / AA / UU
            let isUnmerged = (x == "U" || y == "U") || (x == "A" && y == "A") || (x == "D" && y == "D")
            if isUnmerged {
                conflicts.append(GitFileChangeItem(path: path, oldPath: oldPath, kind: .unmerged, isStaged: false))
                continue
            }

            if x == "?" && y == "?" {
                unstaged.append(GitFileChangeItem(path: path, kind: .untracked, isStaged: false))
                continue
            }
            if x == "!" && y == "!" { continue }

            if x != " " {
                staged.append(GitFileChangeItem(path: path, oldPath: oldPath, kind: GitChangeKind.from(code: x), isStaged: true))
            }
            if y != " " {
                unstaged.append(GitFileChangeItem(path: path, oldPath: oldPath, kind: GitChangeKind.from(code: y), isStaged: false))
            }
        }

        staged.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        unstaged.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        conflicts.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return GitChangesSnapshot(staged: staged, unstaged: unstaged, conflicts: conflicts)
    }

    // MARK: - 暂存、撤回、丢弃与块级操作

    static func stageFile(at repoPath: String, path: String) async -> GitOperationResult {
        let res = await runGit(at: repoPath, arguments: ["add", "--", path])
        return res.succeeded ? .ok("已暂存 \(URL(fileURLWithPath: path).lastPathComponent)") : .fail(humanizeGitError(res.stderr, fallback: "暂存文件失败"))
    }

    static func unstageFile(at repoPath: String, path: String) async -> GitOperationResult {
        let hasHead = await read(["-C", repoPath, "rev-parse", "--verify", "HEAD"]).succeeded
        let args = hasHead ? ["reset", "HEAD", "--", path] : ["rm", "--cached", "-f", "--", path]
        let res = await runGit(at: repoPath, arguments: args)
        return res.succeeded ? .ok("已撤回暂存 \(URL(fileURLWithPath: path).lastPathComponent)") : .fail(humanizeGitError(res.stderr, fallback: "撤回暂存失败"))
    }

    static func stageAll(at repoPath: String) async -> GitOperationResult {
        let res = await runGit(at: repoPath, arguments: ["add", "-A"])
        return res.succeeded ? .ok("已暂存全部变更") : .fail(humanizeGitError(res.stderr, fallback: "暂存全部变更失败"))
    }

    static func unstageAll(at repoPath: String) async -> GitOperationResult {
        let hasHead = await read(["-C", repoPath, "rev-parse", "--verify", "HEAD"]).succeeded
        let args = hasHead ? ["reset", "HEAD"] : ["rm", "-r", "--cached", "-f", "."]
        let res = await runGit(at: repoPath, arguments: args)
        return res.succeeded ? .ok("已撤回全部暂存") : .fail(humanizeGitError(res.stderr, fallback: "撤回全部暂存失败"))
    }

    /// 丢弃单个文件的未暂存改动（未跟踪文件删除，已跟踪文件还原至索引态）
    static func discardFile(at repoPath: String, item: GitFileChangeItem) async -> GitOperationResult {
        if item.kind == .untracked {
            let rootURL = URL(fileURLWithPath: repoPath).resolvingSymlinksInPath()
            let targetURL = rootURL.appendingPathComponent(item.path).resolvingSymlinksInPath()
            guard targetURL.path.hasPrefix(rootURL.path + "/") else {
                return .fail("目标路径超出仓库范围，已拒绝删除")
            }
            do {
                try FileManager.default.removeItem(at: targetURL)
                return .ok("已删除未跟踪文件 \(item.fileName)")
            } catch {
                return .fail("删除未跟踪文件失败：\(error.localizedDescription)")
            }
        }
        let res = await runGit(at: repoPath, arguments: ["checkout", "--", item.path])
        return res.succeeded ? .ok("已丢弃 \(item.fileName) 的本地修改") : .fail(humanizeGitError(res.stderr, fallback: "丢弃改动失败"))
    }

    /// 冲突文件快速裁决：采用当前分支版本 (Ours) 或传入分支版本 (Theirs)，并自动暂存标记已解决
    static func resolveConflict(
        at repoPath: String,
        path: String,
        strategy: GitConflictResolutionStrategy
    ) async -> GitOperationResult {
        let flag = strategy == .ours ? "--ours" : "--theirs"
        let checkoutRes = await runGit(at: repoPath, arguments: ["checkout", flag, "--", path])
        guard checkoutRes.succeeded else {
            return .fail(humanizeGitError(checkoutRes.stderr, fallback: "应用\(strategy.title)失败"))
        }
        let addRes = await runGit(at: repoPath, arguments: ["add", "--", path])
        if addRes.succeeded {
            return .ok("已采用\(strategy.title)并标记 \(URL(fileURLWithPath: path).lastPathComponent) 为已解决")
        }
        return .fail(humanizeGitError(addRes.stderr, fallback: "标记冲突已解决失败"))
    }

    /// 读取最近一次提交的标题与正文（用于勾选 Amend 时自动回填）
    static func lastCommitMessage(at repoPath: String) async -> (summary: String, body: String)? {
        let res = await read(["-C", repoPath, "log", "-1", "--pretty=format:%s\u{1F}%b"])
        guard res.succeeded else { return nil }
        let parts = res.stdout.split(separator: "\u{1F}", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let first = parts.first else { return nil }
        let summary = first.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty else { return nil }
        let body = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return (summary, body)
    }

    /// 块级暂存或撤回暂存单个 Diff Hunk
    static func applyHunkPatch(at repoPath: String, patch: String, reverse: Bool) async -> GitOperationResult {
        var args = ["apply", "--cached", "--whitespace=nowarn"]
        if reverse { args.append("--reverse") }
        args.append("-")
        let res = await runGitWithStdin(at: repoPath, arguments: args, stdinText: patch)
        if res.succeeded {
            return .ok(reverse ? "已撤回该代码块暂存" : "已暂存该代码块")
        }
        return .fail(humanizeGitError(res.stderr, fallback: reverse ? "撤回代码块失败" : "暂存代码块失败"))
    }

    // MARK: - 结构化 Diff 读取与解析

    /// 读取单个文件的结构化 Diff（兼容未跟踪文本文件预览与二进制文件识别）
    static func loadFileDiff(at repoPath: String, item: GitFileChangeItem) async -> GitDiffDocument {
        if item.kind == .untracked && !item.isStaged {
            return loadUntrackedFilePreview(at: repoPath, path: item.path)
        }
        var args = ["-C", repoPath, "diff", "--no-color", "--no-ext-diff", "--unified=3"]
        if item.isStaged { args.append("--cached") }
        args += ["--", item.path]
        let res = await read(args)
        return parseUnifiedDiff(res.stdout, filePath: item.path, isStaged: item.isStaged)
    }

    private static func loadUntrackedFilePreview(at repoPath: String, path: String) -> GitDiffDocument {
        let fullURL = URL(fileURLWithPath: repoPath).appendingPathComponent(path)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fullURL.path),
              let fileType = attrs[.type] as? FileAttributeType, fileType == .typeRegular else {
            return GitDiffDocument(filePath: path, isStaged: false, isBinary: false, isUntrackedPreview: true, rawText: "")
        }
        let maxPreviewBytes = 512 * 1024
        if let size = attrs[.size] as? Int, size > maxPreviewBytes {
            return GitDiffDocument(filePath: path, isStaged: false, isBinary: true, isUntrackedPreview: true, rawText: "文件超过 512 KB，暂不预览文本差异")
        }
        guard let data = try? Data(contentsOf: fullURL) else {
            return GitDiffDocument(filePath: path, isStaged: false, isUntrackedPreview: true)
        }
        if data.prefix(8192).contains(0) {
            return GitDiffDocument(filePath: path, isStaged: false, isBinary: true, isUntrackedPreview: true, rawText: "二进制文件")
        }
        let text = String(data: data, encoding: .utf8) ?? ""
        let rawLines = text.components(separatedBy: "\n")
        var diffLines: [GitDiffLine] = []
        diffLines.reserveCapacity(rawLines.count)
        for (i, line) in rawLines.enumerated() {
            diffLines.append(GitDiffLine(id: i, kind: .addition, oldLineNumber: nil, newLineNumber: i + 1, text: line))
        }
        let hunk = GitDiffHunk(
            id: 0,
            header: "@@ -0,0 +1,\(rawLines.count) @@ 新文件预览",
            oldStart: 0,
            oldCount: 0,
            newStart: 1,
            newCount: rawLines.count,
            lines: diffLines,
            rawLines: []
        )
        return GitDiffDocument(
            filePath: path,
            isStaged: false,
            isBinary: false,
            isUntrackedPreview: true,
            hunks: [hunk],
            rawText: text
        )
    }

    /// 纯函数：将标准 unified diff 解析为结构化 Hunks 与带行号的 Diff Lines（100% 可单测）
    static func parseUnifiedDiff(_ raw: String, filePath: String, isStaged: Bool) -> GitDiffDocument {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        if normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return GitDiffDocument(filePath: filePath, isStaged: isStaged, rawText: normalized)
        }

        let lines = normalized.components(separatedBy: "\n")
        var headerLines: [String] = []
        var hunks: [GitDiffHunk] = []
        var isBinary = false

        var currentHunkHeader: String?
        var currentOldStart = 0
        var currentOldCount = 0
        var currentNewStart = 0
        var currentNewCount = 0
        var oldLine = 0
        var newLine = 0
        var currentLines: [GitDiffLine] = []
        var currentRawLines: [String] = []
        var lineID = 0

        let hunkRegex = try? NSRegularExpression(pattern: #"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@"#)

        func flushHunk() {
            guard let header = currentHunkHeader else { return }
            hunks.append(GitDiffHunk(
                id: hunks.count,
                header: header,
                oldStart: currentOldStart,
                oldCount: currentOldCount,
                newStart: currentNewStart,
                newCount: currentNewCount,
                lines: currentLines,
                rawLines: currentRawLines
            ))
            currentHunkHeader = nil
            currentLines = []
            currentRawLines = []
        }

        for (index, line) in lines.enumerated() {
            // 忽略文件末尾 split 产生的最后一个空尾行
            if index == lines.count - 1 && line.isEmpty { continue }

            if line.hasPrefix("Binary files ") || line == "GIT binary patch" {
                isBinary = true
            }

            if line.hasPrefix("@@ "), let regex = hunkRegex,
               let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) {
                flushHunk()
                let ns = line as NSString
                currentOldStart = Int(ns.substring(with: match.range(at: 1))) ?? 1
                currentOldCount = match.range(at: 2).location != NSNotFound ? (Int(ns.substring(with: match.range(at: 2))) ?? 1) : 1
                currentNewStart = Int(ns.substring(with: match.range(at: 3))) ?? 1
                currentNewCount = match.range(at: 4).location != NSNotFound ? (Int(ns.substring(with: match.range(at: 4))) ?? 1) : 1
                oldLine = currentOldStart
                newLine = currentNewStart
                currentHunkHeader = line
                currentRawLines = [line]
                continue
            }

            if currentHunkHeader == nil {
                if line.hasPrefix("diff --git ")
                    || line.hasPrefix("index ")
                    || line.hasPrefix("--- ")
                    || line.hasPrefix("+++ ")
                    || line.hasPrefix("new file mode")
                    || line.hasPrefix("deleted file mode")
                    || line.hasPrefix("old mode")
                    || line.hasPrefix("new mode")
                    || line.hasPrefix("rename from")
                    || line.hasPrefix("rename to")
                    || line.hasPrefix("similarity index") {
                    headerLines.append(line)
                }
                continue
            }

            if line.hasPrefix("diff --git ") {
                flushHunk()
                // 多文件 Diff 预览中作为分隔 meta 行保留
                headerLines = [line]
                continue
            }

            currentRawLines.append(line)
            if line.hasPrefix("+") {
                currentLines.append(GitDiffLine(id: lineID, kind: .addition, oldLineNumber: nil, newLineNumber: newLine, text: String(line.dropFirst())))
                newLine += 1
            } else if line.hasPrefix("-") {
                currentLines.append(GitDiffLine(id: lineID, kind: .deletion, oldLineNumber: oldLine, newLineNumber: nil, text: String(line.dropFirst())))
                oldLine += 1
            } else if line.hasPrefix("\\ No newline") {
                currentLines.append(GitDiffLine(id: lineID, kind: .meta, oldLineNumber: nil, newLineNumber: nil, text: line))
            } else {
                let text = line.hasPrefix(" ") ? String(line.dropFirst()) : line
                currentLines.append(GitDiffLine(id: lineID, kind: .context, oldLineNumber: oldLine, newLineNumber: newLine, text: text))
                oldLine += 1
                newLine += 1
            }
            lineID += 1
        }
        flushHunk()

        return GitDiffDocument(
            filePath: filePath,
            isStaged: isStaged,
            isBinary: isBinary,
            fileHeaderLines: headerLines,
            hunks: hunks,
            rawText: normalized
        )
    }

    // MARK: - 提交、抓取、拉取与推送（完整支持 HTTPS 与 SSH）

    static func commit(at repoPath: String, summary: String, body: String = "", amend: Bool = false) async -> GitOperationResult {
        let cleanSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSummary.isEmpty else {
            return .fail("提交说明不能为空")
        }
        let cleanBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let fullMessage = cleanBody.isEmpty ? cleanSummary : "\(cleanSummary)\n\n\(cleanBody)"

        var args = ["commit", "-m", fullMessage]
        if amend { args.insert("--amend", at: 1) }

        let res = await runGit(at: repoPath, arguments: args)
        if res.succeeded {
            return .ok(amend ? "已修正上一次提交" : "提交成功")
        }
        return .fail(humanizeGitError(res.stderr.isEmpty ? res.stdout : res.stderr, fallback: "提交失败"))
    }

    /// 带超时保护的非交互式 git fetch（同时支持 HTTPS 与 SSH，离线优雅超时不卡界面）
    static func fetchRemote(at repoPath: String, timeoutSeconds: TimeInterval = 12.0) async -> Bool {
        let res = await runGit(
            at: repoPath,
            arguments: ["fetch", "--all", "--prune", "--tags"],
            timeout: .seconds(max(3, Int(timeoutSeconds)))
        )
        return res.succeeded
    }

    /// 打包前实时代码卫士：快速拉取远端引用索引 + 实时扫描未提交与未拉取提交
    static func preBuildCheck(at repoPath: String, fetchTimeout: TimeInterval = 4.5) async -> GitWorkingTreeStatus {
        let fetched = await fetchRemote(at: repoPath, timeoutSeconds: fetchTimeout)
        var status = await inspectWorkingTree(at: repoPath)
        status.fetchAttempted = true
        status.fetchSucceeded = fetched
        return status
    }

    /// 安全拉取当前分支最新代码（严格采用 `--ff-only` 并在脏工作区时拒绝，杜绝意外冲突与脏合并）
    static func pullLatest(at repoPath: String) async -> (succeeded: Bool, message: String) {
        let status = await inspectWorkingTree(at: repoPath)
        guard status.isGitRepo else { return (false, "当前目录不是有效的 Git 仓库") }
        if status.hasOngoingGitOperation {
            return (false, "仓库正处于 \(status.ongoingOperationLabel)，请先处理完冲突后再拉取")
        }
        if status.hasUncommittedChanges {
            return (false, "工作区存在 \(status.totalDirtyCount) 处未提交修改，请先提交或贮藏后再拉取")
        }
        let res = await runGit(at: repoPath, arguments: ["pull", "--ff-only"], timeout: .seconds(30))
        if res.succeeded {
            let out = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if out.localizedCaseInsensitiveContains("already up to date") || out.localizedCaseInsensitiveContains("already up-to-date") {
                return (true, "当前分支已是最新，无需更新")
            }
            return (true, "已安全快进拉取远端最新代码")
        }
        return (false, humanizeGitError(res.stderr.isEmpty ? res.stdout : res.stderr, fallback: "拉取代码失败"))
    }

    /// 推送当前分支至远端（原生同时支持 HTTPS 与 SSH；无上游跟踪分支时自动 `-u origin <branch>`）
    static func pushCurrentBranch(
        at repoPath: String,
        remote: String = "origin",
        forceWithLease: Bool = false
    ) async -> GitOperationResult {
        let status = await inspectWorkingTree(at: repoPath)
        guard status.isGitRepo else { return .fail("当前目录不是有效的 Git 仓库") }
        guard !status.currentBranch.isEmpty, status.currentBranch != "HEAD" else {
            return .fail("当前处于游离 HEAD 状态，请先切换到具体分支后再推送")
        }

        var args = ["push"]
        if forceWithLease {
            args.append("--force-with-lease")
        }
        if status.upstreamBranch.isEmpty {
            let remotes = await listRemotes(at: repoPath)
            let targetRemote = remotes.first(where: { $0.name == remote })?.name ?? remotes.first?.name
            guard let targetRemote else {
                return .fail("当前仓库尚未配置任何远程仓库（Remote），请先在「分支与远端」中添加远端地址")
            }
            args += ["-u", targetRemote, status.currentBranch]
        }

        let res = await runGit(at: repoPath, arguments: args, timeout: .seconds(45))
        if res.succeeded {
            let combined = (res.stdout + "\n" + res.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
            if combined.localizedCaseInsensitiveContains("everything up-to-date") {
                return .ok("远端已是最新，无需推送")
            }
            return .ok("已推送分支 \(status.currentBranch) 至远端")
        }
        return .fail(humanizeGitError(res.stderr.isEmpty ? res.stdout : res.stderr, fallback: "推送失败"))
    }

    // MARK: - 分支管理

    /// 列出全部本地分支与尚未在本地检出的远程分支（按最近提交时间倒序）
    static func listBranches(at repoPath: String) async -> [GitBranchItem] {
        let fmt = "%(refname:short)\u{1F}%(HEAD)\u{1F}%(objectname:short)\u{1F}%(subject)\u{1F}%(committerdate:relative)\u{1F}%(upstream:short)"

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
                relativeDate: parts[4],
                upstream: parts.count >= 6 ? parts[5] : ""
            ))
        }

        var remotes: [GitBranchItem] = []
        for rawLine in (await remoteTask).stdout.split(separator: "\n") {
            let parts = String(rawLine).split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 5, !parts[0].isEmpty else { continue }
            let refName = parts[0]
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

    /// 安全切换 Git 分支：服务端强校验工作区干净，有未提交修改时拒绝直接切换；
    /// 仅当用户显式确认 `stashFirst = true` 时才先 `git stash push -u` 再切换，绝不静默丢弃代码。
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
            return (false, "仓库正处于 \(status.ongoingOperationLabel)，请先完成或中止当前操作后再切换分支。")
        }
        if status.hasUncommittedChanges {
            guard stashFirst else {
                return (false, "检测到工作区存在 \(status.totalDirtyCount) 处未提交修改，Git 不允许直接切换分支。请先提交代码，或选择「暂存修改 (git stash) 并切换」。")
            }
            let stashMsg = "IPABuilder auto-stash before switching to \(target.localTrackingName)"
            let stashRes = await runGit(at: repoPath, arguments: ["stash", "push", "-u", "-m", stashMsg])
            guard stashRes.succeeded else {
                return (false, humanizeGitError(stashRes.stderr, fallback: "自动贮藏未提交修改失败"))
            }
            let recheck = await inspectWorkingTree(at: repoPath)
            guard recheck.isGitRepo, !recheck.hasUncommittedChanges else {
                return (false, "暂存后工作区仍有未清理变更，已中止切换以保护代码安全。")
            }
        }

        let args: [String] = target.isRemote
            ? ["checkout", "--track", target.name]
            : ["checkout", target.name]
        let res = await runGit(at: repoPath, arguments: args)
        if res.succeeded {
            return (true, "已切换至分支 \(target.localTrackingName)")
        }
        return (false, humanizeGitError(res.stderr, fallback: "切换分支失败"))
    }

    static func createBranch(at repoPath: String, name: String, fromStartPoint startPoint: String? = nil, checkout: Bool = true) async -> GitOperationResult {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !cleanName.hasPrefix("-") else {
            return .fail("分支名称无效")
        }
        let checkRef = await read(["-C", repoPath, "check-ref-format", "--branch", cleanName])
        guard checkRef.succeeded else {
            return .fail("分支名称「\(cleanName)」不符合 Git 命名规范")
        }
        var args = checkout ? ["checkout", "-b", cleanName] : ["branch", cleanName]
        if let startPoint, !startPoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args.append(startPoint.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let res = await runGit(at: repoPath, arguments: args)
        if res.succeeded {
            return .ok(checkout ? "已创建并切换至分支 \(cleanName)" : "已创建分支 \(cleanName)")
        }
        return .fail(humanizeGitError(res.stderr, fallback: "创建分支失败"))
    }

    static func renameCurrentBranch(at repoPath: String, to newName: String) async -> GitOperationResult {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !clean.hasPrefix("-") else { return .fail("新分支名称无效") }
        let checkRef = await read(["-C", repoPath, "check-ref-format", "--branch", clean])
        guard checkRef.succeeded else {
            return .fail("分支名称「\(clean)」不符合 Git 命名规范")
        }
        let res = await runGit(at: repoPath, arguments: ["branch", "-m", clean])
        return res.succeeded ? .ok("当前分支已重命名为 \(clean)") : .fail(humanizeGitError(res.stderr, fallback: "重命名分支失败"))
    }

    static func deleteLocalBranch(at repoPath: String, name: String, force: Bool = false) async -> GitOperationResult {
        let flag = force ? "-D" : "-d"
        let res = await runGit(at: repoPath, arguments: ["branch", flag, name])
        if res.succeeded {
            return .ok("已删除本地分支 \(name)")
        }
        return .fail(humanizeGitError(res.stderr, fallback: "删除分支失败"))
    }

    static func mergeBranch(at repoPath: String, sourceBranch: String) async -> GitOperationResult {
        let status = await inspectWorkingTree(at: repoPath)
        if status.hasUncommittedChanges {
            return .fail("工作区有未提交修改，请先提交或贮藏后再合并分支")
        }
        let res = await runGit(at: repoPath, arguments: ["merge", "--no-edit", sourceBranch])
        if res.succeeded {
            return .ok("已将 \(sourceBranch) 合并到当前分支")
        }
        let combined = res.stdout + "\n" + res.stderr
        if combined.localizedCaseInsensitiveContains("conflict") {
            return .fail("合并产生冲突，请在「变更与提交」中查看冲突文件并解决，或点击中止合并")
        }
        return .fail(humanizeGitError(combined, fallback: "合并分支失败"))
    }

    static func abortOngoingOperation(at repoPath: String) async -> GitOperationResult {
        let status = await inspectWorkingTree(at: repoPath)
        guard status.hasOngoingGitOperation else { return .ok("当前没有进行中的冲突操作") }
        let label = status.ongoingOperationLabel
        let subcommand: [String]
        if label.contains("Merge") {
            subcommand = ["merge", "--abort"]
        } else if label.contains("Rebase") {
            subcommand = ["rebase", "--abort"]
        } else if label.contains("Cherry-Pick") {
            subcommand = ["cherry-pick", "--abort"]
        } else if label.contains("Revert") {
            subcommand = ["revert", "--abort"]
        } else {
            subcommand = ["merge", "--abort"]
        }
        let res = await runGit(at: repoPath, arguments: subcommand)
        return res.succeeded ? .ok("已安全中止 \(label)") : .fail(humanizeGitError(res.stderr, fallback: "中止操作失败"))
    }

    // MARK: - 远程仓库管理

    static func listRemotes(at repoPath: String) async -> [GitRemoteItem] {
        let res = await read(["-C", repoPath, "remote", "-v"])
        guard res.succeeded else { return [] }
        var map: [String: (fetch: String, push: String)] = [:]
        var order: [String] = []
        for rawLine in res.stdout.split(separator: "\n") {
            let parts = rawLine.split(maxSplits: 1, whereSeparator: { $0 == "\t" || $0 == " " })
            guard parts.count == 2 else { continue }
            let name = String(parts[0])
            let rest = String(parts[1]).trimmingCharacters(in: .whitespaces)
            let isPush = rest.hasSuffix("(push)")
            let rawURL = rest
                .replacingOccurrences(of: "(fetch)", with: "")
                .replacingOccurrences(of: "(push)", with: "")
                .trimmingCharacters(in: .whitespaces)
            let sanitized = GitRepositoryInfo.sanitizeRemoteURL(rawURL)
            if map[name] == nil { order.append(name) }
            var current = map[name] ?? (sanitized, sanitized)
            if isPush { current.push = sanitized } else { current.fetch = sanitized }
            map[name] = current
        }
        return order.compactMap { name in
            guard let pair = map[name] else { return nil }
            return GitRemoteItem(name: name, fetchURL: pair.fetch, pushURL: pair.push)
        }
    }

    static func addRemote(at repoPath: String, name: String, url: String) async -> GitOperationResult {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !cleanURL.isEmpty, !cleanName.hasPrefix("-"), !cleanURL.hasPrefix("-") else {
            return .fail("远端名称与地址不能为空")
        }
        let res = await runGit(at: repoPath, arguments: ["remote", "add", cleanName, cleanURL])
        return res.succeeded ? .ok("已添加远端 \(cleanName)") : .fail(humanizeGitError(res.stderr, fallback: "添加远端失败"))
    }

    static func setRemoteURL(at repoPath: String, name: String, url: String) async -> GitOperationResult {
        let cleanURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanURL.isEmpty, !cleanURL.hasPrefix("-") else { return .fail("远端地址不能为空") }
        let res = await runGit(at: repoPath, arguments: ["remote", "set-url", name, cleanURL])
        return res.succeeded ? .ok("已更新远端 \(name) 地址") : .fail(humanizeGitError(res.stderr, fallback: "更新远端地址失败"))
    }

    static func removeRemote(at repoPath: String, name: String) async -> GitOperationResult {
        let res = await runGit(at: repoPath, arguments: ["remote", "remove", name])
        return res.succeeded ? .ok("已移除远端 \(name)") : .fail(humanizeGitError(res.stderr, fallback: "移除远端失败"))
    }

    // MARK: - 提交历史与提交详情

    static func listCommits(
        at repoPath: String,
        limit: Int = 100,
        search: String = "",
        branch: String? = nil
    ) async -> [GitCommitRecord] {
        let sep = "\u{1F}"
        let recSep = "\u{1E}"
        let fmt = "%H\(sep)%h\(sep)%an\(sep)%ae\(sep)%cr\(sep)%cs\(sep)%D\(sep)%s\(sep)%b\(recSep)"
        var args = ["-C", repoPath, "log", "-n", "\(max(1, min(limit, 300)))", "--pretty=format:\(fmt)"]
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            args += ["--regexp-ignore-case", "--fixed-strings", "--grep=\(q)"]
        }
        if let branch, !branch.isEmpty {
            args.append(branch)
        }
        let res = await read(args)
        guard res.succeeded else { return [] }
        return parseCommitLogOutput(res.stdout)
    }

    static func parseCommitLogOutput(_ raw: String) -> [GitCommitRecord] {
        var list: [GitCommitRecord] = []
        for chunk in raw.split(separator: "\u{1E}") {
            let trimmed = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let fields = String(trimmed).split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 8 else { continue }
            let rawDecor = fields[6].trimmingCharacters(in: .whitespacesAndNewlines)
            let decorations: [String] = rawDecor.isEmpty
                ? []
                : rawDecor.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            list.append(GitCommitRecord(
                hash: fields[0],
                shortHash: fields[1],
                authorName: fields[2],
                authorEmail: fields[3],
                relativeDate: fields[4],
                isoDate: fields[5],
                subject: fields[7],
                body: fields.count >= 9 ? fields[8].trimmingCharacters(in: .whitespacesAndNewlines) : "",
                decorations: decorations
            ))
        }
        return list
    }

    static func loadCommitDetail(at repoPath: String, commit: GitCommitRecord) async -> GitCommitDetail {
        async let nameStatusTask = read(["-C", repoPath, "show", "--no-color", "--format=", "--name-status", commit.hash])
        async let numstatTask = read(["-C", repoPath, "show", "--no-color", "--format=", "--numstat", commit.hash])
        async let diffTask = read(["-C", repoPath, "show", "--no-color", "--format=", "--unified=3", commit.hash])

        let (nameStatusRes, numstatRes, diffRes) = await (nameStatusTask, numstatTask, diffTask)

        var statsMap: [String: (Int?, Int?)] = [:]
        for line in numstatRes.stdout.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 2).map(String.init)
            guard parts.count == 3 else { continue }
            statsMap[parts[2]] = (Int(parts[0]), Int(parts[1]))
        }

        var files: [GitCommitFileStat] = []
        for line in nameStatusRes.stdout.split(separator: "\n") {
            let parts = line.split(separator: "\t").map(String.init)
            guard parts.count >= 2, let code = parts[0].first else { continue }
            let path = parts.count >= 3 ? parts[2] : parts[1]
            let counts = statsMap[path]
            files.append(GitCommitFileStat(
                status: GitChangeKind.from(code: code),
                path: path,
                additions: counts?.0,
                deletions: counts?.1
            ))
        }

        let limitedDiff: String
        if diffRes.stdout.utf8.count > 400_000 {
            limitedDiff = String(diffRes.stdout.prefix(200_000)) + "\n\n...（差异内容过大，已截断预览）"
        } else {
            limitedDiff = diffRes.stdout
        }

        return GitCommitDetail(
            commit: commit,
            files: files,
            diffText: limitedDiff,
            diffDocument: parseUnifiedDiff(limitedDiff, filePath: commit.shortHash, isStaged: false)
        )
    }

    static func loadCommitFileDiff(at repoPath: String, commitHash: String, filePath: String) async -> GitDiffDocument {
        let res = await read(["-C", repoPath, "show", "--no-color", "--format=", "--unified=3", commitHash, "--", filePath])
        let limitedDiff: String
        if res.stdout.utf8.count > 400_000 {
            limitedDiff = String(res.stdout.prefix(200_000)) + "\n\n...（差异内容过大，已截断预览）"
        } else {
            limitedDiff = res.stdout
        }
        return parseUnifiedDiff(limitedDiff, filePath: filePath, isStaged: false)
    }

    static func revertCommit(at repoPath: String, hash: String) async -> GitOperationResult {
        let status = await inspectWorkingTree(at: repoPath)
        if status.hasUncommittedChanges {
            return .fail("工作区有未提交修改，请先提交或贮藏后再执行 Revert")
        }
        let res = await runGit(at: repoPath, arguments: ["revert", "--no-edit", hash])
        if res.succeeded {
            return .ok("已反向回退提交 \(hash.prefix(7))")
        }
        if (res.stdout + res.stderr).localizedCaseInsensitiveContains("conflict") {
            return .fail("Revert 产生冲突，请在「变更与提交」中解决冲突或中止操作")
        }
        return .fail(humanizeGitError(res.stderr, fallback: "Revert 提交失败"))
    }

    // MARK: - 贮藏（Stash）管理

    static func listStashes(at repoPath: String) async -> [GitStashItem] {
        let res = await read(["-C", repoPath, "stash", "list", "--pretty=format:%gd\u{1F}%gs\u{1F}%cr"])
        guard res.succeeded else { return [] }
        var items: [GitStashItem] = []
        for (idx, rawLine) in res.stdout.split(separator: "\n").enumerated() {
            let parts = String(rawLine).split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 3 else { continue }
            let ref = parts[0]
            let rawMsg = parts[1]
            let relDate = parts[2]
            var branch = ""
            var message = rawMsg
            if let colonRange = rawMsg.range(of: ": ") {
                let prefix = String(rawMsg[..<colonRange.lowerBound])
                message = String(rawMsg[colonRange.upperBound...])
                if let onRange = prefix.range(of: " on ") {
                    branch = String(prefix[onRange.upperBound...])
                } else if let wipRange = prefix.range(of: "WIP on ") {
                    branch = String(prefix[wipRange.upperBound...])
                }
            }
            items.append(GitStashItem(index: idx, ref: ref, branch: branch, message: message, relativeDate: relDate))
        }
        return items
    }

    static func createStash(at repoPath: String, message: String, includeUntracked: Bool = true) async -> GitOperationResult {
        var args = ["stash", "push"]
        if includeUntracked { args.append("-u") }
        let clean = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty {
            args += ["-m", clean]
        }
        let res = await runGit(at: repoPath, arguments: args)
        if res.succeeded {
            if res.stdout.localizedCaseInsensitiveContains("no local changes") {
                return .fail("当前工作区没有需要贮藏的本地修改")
            }
            return .ok("已创建贮藏")
        }
        return .fail(humanizeGitError(res.stderr, fallback: "创建贮藏失败"))
    }

    static func loadStashDiff(at repoPath: String, ref: String) async -> GitDiffDocument {
        let res = await read(["-C", repoPath, "stash", "show", "-p", "--include-untracked", "--no-color", ref])
        return parseUnifiedDiff(res.stdout, filePath: ref, isStaged: false)
    }

    static func applyStash(at repoPath: String, ref: String, pop: Bool) async -> GitOperationResult {
        let args = ["stash", pop ? "pop" : "apply", "--index", ref]
        let res = await runGit(at: repoPath, arguments: args)
        if res.succeeded {
            return .ok(pop ? "已弹出并恢复 \(ref)" : "已应用 \(ref)（原贮藏仍保留）")
        }
        // 回退尝试不带 --index，兼容部分索引冲突场景
        let fallback = await runGit(at: repoPath, arguments: ["stash", pop ? "pop" : "apply", ref])
        if fallback.succeeded {
            return .ok(pop ? "已弹出并恢复 \(ref)" : "已应用 \(ref)")
        }
        return .fail(humanizeGitError(fallback.stderr.isEmpty ? fallback.stdout : fallback.stderr, fallback: "恢复贮藏失败"))
    }

    static func dropStash(at repoPath: String, ref: String) async -> GitOperationResult {
        let res = await runGit(at: repoPath, arguments: ["stash", "drop", ref])
        return res.succeeded ? .ok("已删除贮藏 \(ref)") : .fail(humanizeGitError(res.stderr, fallback: "删除贮藏失败"))
    }

    // MARK: - 标签（Tag）管理

    static func listTags(at repoPath: String) async -> [GitTagItem] {
        let fmt = "%(refname:short)\u{1F}%(objectname:short)\u{1F}%(objecttype)\u{1F}%(contents:subject)\u{1F}%(creatordate:relative)"
        let res = await read(["-C", repoPath, "for-each-ref", "--sort=-creatordate", "--format=\(fmt)", "refs/tags"])
        guard res.succeeded else { return [] }
        return res.stdout.split(separator: "\n").compactMap { rawLine -> GitTagItem? in
            let parts = String(rawLine).split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 5, !parts[0].isEmpty else { return nil }
            return GitTagItem(
                name: parts[0],
                shortHash: parts[1],
                subject: parts[3],
                relativeDate: parts[4],
                isAnnotated: parts[2] == "tag"
            )
        }
    }

    static func createTag(at repoPath: String, name: String, message: String = "", targetCommit: String? = nil) async -> GitOperationResult {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !cleanName.hasPrefix("-") else { return .fail("标签名称无效") }
        var args = ["tag"]
        let cleanMsg = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanMsg.isEmpty {
            args += ["-a", cleanName, "-m", cleanMsg]
        } else {
            args.append(cleanName)
        }
        if let targetCommit, !targetCommit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args.append(targetCommit.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let res = await runGit(at: repoPath, arguments: args)
        return res.succeeded ? .ok("已创建标签 \(cleanName)") : .fail(humanizeGitError(res.stderr, fallback: "创建标签失败"))
    }

    static func pushTag(at repoPath: String, name: String, remote: String = "origin") async -> GitOperationResult {
        let res = await runGit(at: repoPath, arguments: ["push", remote, "refs/tags/\(name)"], timeout: .seconds(30))
        return res.succeeded ? .ok("已推送标签 \(name) 至 \(remote)") : .fail(humanizeGitError(res.stderr, fallback: "推送标签失败"))
    }

    static func deleteTag(at repoPath: String, name: String) async -> GitOperationResult {
        let res = await runGit(at: repoPath, arguments: ["tag", "-d", name])
        return res.succeeded ? .ok("已删除本地标签 \(name)") : .fail(humanizeGitError(res.stderr, fallback: "删除标签失败"))
    }

    // MARK: - 初始化本地仓库

    static func initRepository(at repoPath: String, defaultBranch: String = "main") async -> GitOperationResult {
        let cleanBranch = defaultBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        let branch = cleanBranch.isEmpty ? "main" : cleanBranch
        let res = await runGit(at: repoPath, arguments: ["init", "-b", branch])
        if res.succeeded {
            return .ok("已初始化 Git 仓库（默认分支 \(branch)）")
        }
        // 兼容较旧版本 git 不支持 -b 的情况
        let fallback = await runGit(at: repoPath, arguments: ["init"])
        return fallback.succeeded ? .ok("已初始化 Git 仓库") : .fail(humanizeGitError(fallback.stderr, fallback: "初始化仓库失败"))
    }

    // MARK: - 友好错误翻译

    static func humanizeGitError(_ raw: String, fallback: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.contains("not possible to fast-forward") || lower.contains("divergent branches") {
            return "本地与远端分支存在分叉，无法安全快进拉取（建议先合并或在终端变基）"
        }
        if lower.contains("non-fast-forward") || lower.contains("fetch first") || lower.contains("rejected") {
            return "远端已有新提交，推送被拒绝——请先点击「拉取」同步后再推送"
        }
        if lower.contains("authentication failed") || lower.contains("could not read username") || lower.contains("permission denied (publickey)") {
            return "远端鉴权失败：请检查本机 SSH 密钥或 HTTPS 凭据配置（macOS 钥匙串）"
        }
        if lower.contains("could not resolve host") || lower.contains("failed to connect") || lower.contains("operation timed out") {
            return "无法连接远程仓库，请检查网络或代理设置"
        }
        if lower.contains("nothing to commit") {
            return "暂存区没有待提交的改动，请先暂存文件后再提交"
        }
        if lower.contains("please tell me who you are") || lower.contains("author identity unknown") {
            return "尚未配置 Git 用户姓名和邮箱，请在终端执行 git config user.name / user.email"
        }
        if lower.contains("is not fully merged") {
            return "该分支尚有未合并提交，如需强制删除请选择强制删除"
        }
        if lower.contains("already exists") {
            return "目标名称已存在，请更换名称重试"
        }
        if trimmed.isEmpty { return fallback }
        let firstLine = trimmed.split(separator: "\n").first.map(String.init) ?? trimmed
        return "\(fallback)：\(firstLine)"
    }

    // MARK: - 智能增量生成更新说明

    struct SmartChangelogResult: Sendable, Equatable {
        var text: String
        var includedCount: Int
        var filteredCount: Int
        var scopeLabel: String
    }

    /// 获取当前 HEAD 的短哈希（空仓库或非 Git 目录返回空字符串）
    static func currentHeadShortHash(at repoPath: String) async -> String {
        let res = await read(["-C", repoPath, "rev-parse", "--short", "HEAD"])
        return res.succeeded ? res.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }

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
        var rangeExpr = ""
        var scopeLabel = "最近变更"
        var restrictWindow = true

        var explicitSinceValid = false
        if let since = sinceCommitHash?.trimmingCharacters(in: .whitespacesAndNewlines), !since.isEmpty {
            let valid = await read(["-C", repoPath, "cat-file", "-e", "\(since)^{commit}"]).succeeded
            if valid {
                explicitSinceValid = true
                rangeExpr = "\(since)..HEAD"
                scopeLabel = "自 \(since.prefix(7)) 以来"
                restrictWindow = false
            }
        }

        if rangeExpr.isEmpty {
            let tagRes = await read(["-C", repoPath, "describe", "--tags", "--abbrev=0"])
            let tag = tagRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if tagRes.succeeded, !tag.isEmpty {
                rangeExpr = "\(tag)..HEAD"
                scopeLabel = "自 \(tag) 以来"
                restrictWindow = false
            }
        }

        var args = ["-C", repoPath, "log", "--no-merges", "-n", "25", formatArg]
        if !rangeExpr.isEmpty { args.append(rangeExpr) }
        var logRes = await read(args)
        var rawLog = logRes.succeeded ? logRes.stdout : ""

        if rawLog.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !rangeExpr.isEmpty {
            if explicitSinceValid {
                return SmartChangelogResult(text: "", includedCount: 0, filteredCount: 0, scopeLabel: "暂无新提交（\(scopeLabel)）")
            }
            logRes = await read(["-C", repoPath, "log", "--no-merges", "-n", "12", formatArg])
            rawLog = logRes.succeeded ? logRes.stdout : ""
            scopeLabel = "最近提交"
            restrictWindow = true
        }

        return formatSmartChangelogDetailed(
            fromTimestampedLog: rawLog,
            maxItems: maxItems,
            restrictToRecentWindow: restrictWindow,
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

            var cleaned = subject
            if let regex = prefixStripRegex {
                let range = NSRange(cleaned.startIndex..., in: cleaned)
                let stripped = regex.stringByReplacingMatches(in: cleaned, options: [], range: range, withTemplate: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !stripped.isEmpty { cleaned = stripped }
            }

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
            filteredCount: filteredCount + max(0, droppedByCap),
            scopeLabel: scopeLabel
        )
    }
}
