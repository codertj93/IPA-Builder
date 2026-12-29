import Foundation

/// 视图只能选择此集合，用户输入不解释为命令。
nonisolated enum RepositoryAction: String, CaseIterable, Sendable {
    case status = "状态与冲突阶段", history = "历史", compare = "比较提交", staged = "已暂存差异", diff = "未暂存差异"
    case stageBlock = "暂存块", reverseBlock = "撤暂存块", discard = "备份并丢弃未暂存修改"
    case addAll = "暂存全部变更", unstageAll = "撤销全部暂存", firstPush = "首次推送同名分支"
    case fetchOnly = "抓取上游", createAt = "从提交建分支", stashUntracked = "贮藏含未跟踪文件"
    case localName = "设置本仓姓名", localEmail = "设置本仓邮箱", remotes = "远端列表"
    case editRemote = "修改远端读地址", removeRemote = "移除远端", staleRemote = "预览失效引用"
    case historyByAuthor = "按作者查询", historyByDate = "按日期查询", historyByBranch = "按分支查询"
    case compareParent = "比较第一父提交", compareWorktree = "与工作树比较", quit = "仅退出序列保留修改"
    case addRemote = "添加远端", testRemote = "测试远端", track = "设置跟踪分支"
    case stages = "查看三方内容", deleteTag = "删除本地标签", annotatedTag = "创建附注标签"
    case inspectCommit = "复核异常提交"
    case add = "暂存文件", unstage = "撤暂存", commit = "提交索引"
    case branch = "创建分支", rename = "重命名当前分支", delete = "删除已合并分支", merge = "合并到当前分支"
    case tag = "创建标签", tags = "标签列表", stash = "贮藏跟踪文件", list = "贮藏列表", apply = "恢复贮藏和索引"
    case dropStash = "删除单条贮藏"
    case revert = "反向应用提交", push = "推送当前分支", pushTag = "推送新标签", reconcile = "核对写端", settlePush = "人工结案待核对推送", abort = "备份并中止冲突"

    var changesRepository: Bool {
        switch self {
        case .status, .history, .compare, .staged, .diff, .remotes, .testRemote, .staleRemote, .historyByAuthor, .historyByDate, .historyByBranch, .compareParent, .compareWorktree, .stages, .tags, .list, .reconcile: false
        default: true
        }
    }

    var prompt: String {
        switch self {
        case .add, .unstage, .discard, .stageBlock, .reverseBlock: "单个仓库相对路径"
        case .commit: "提交说明"
        case .localName: "提交姓名"
        case .localEmail: "提交邮箱"
        case .addRemote, .editRemote: "名称 地址"
        case .removeRemote, .staleRemote: "远端名称"
        case .historyByAuthor: "作者姓名或邮箱"
        case .historyByDate: "起始日期 YYYY-MM-DD"
        case .historyByBranch: "本地分支名称"
        case .compareParent, .compareWorktree: "完整提交对象号"
        case .testRemote, .firstPush: "远端名称"
        case .createAt: "分支名 完整提交号"
        case .stash, .stashUntracked: "可选贮藏名称"
        case .track: "远端名/分支名"
        case .stages: "冲突文件相对路径"
        case .deleteTag: "本地标签名"
        case .annotatedTag: "标签名 附注"
        case .branch, .rename, .delete: "本地分支名称"
        case .tag, .pushTag: "标签名称"
        case .compare, .merge, .apply, .revert, .dropStash: "完整提交对象号"
        case .history, .diff, .staged: "可选相对路径"
        default: ""
        }
    }
}

/// 异常提交仅允许在原工作树、原分支和实际提交下复核。
nonisolated struct PendingCommitReview: Codable {
    let directory: String
    let branch: String
    let plan: String
    var observed: String?
    var unborn: Bool? = nil
}

extension RepositorySession {
    /// 在同一租约中完成预览和执行。冲突时不清理现场或重置索引。
    /// - Parameters:
    ///   - action: 用户选定的仓库操作。
    ///   - value: 单一字面参数。
    ///   - confirm: 桌面确认入口。
    /// - Returns: 本地结果或只读预览。
    /// - Throws: 证据不足或执行失败时要求复核。
    @concurrent nonisolated func perform(_ action: RepositoryAction, value: String, block: Int = 1, recovery: URL? = nil, ownerLabel: String? = nil, confirm: @MainActor @Sendable (String) -> Bool) async throws -> String {
        let path = value.isEmpty ? [] : [value]
        let diff = ["diff", "--no-ext-diff", "--no-textconv"]
        let complete = value.range(of: #"^([0-9a-f]{40}|[0-9a-f]{64})$"#, options: .regularExpression) != nil
        guard !value.contains("\0"), value.utf8.count < 8192 else { throw RepositoryIssue("参数无效") }
        switch action {
        case .remotes: return try await git(["remote"])
        case .compareParent, .compareWorktree:
            guard complete else { throw RepositoryIssue("请输入完整提交号") }
            _ = try await git(["rev-parse", "--verify", value + "^{commit}"])
            return try await git(diff + (action == .compareParent ? [value + "^1", value] : [value]) + ["--"])
        case .historyByAuthor, .historyByDate, .historyByBranch:
            guard !value.isEmpty, !value.contains(where: \.isNewline) else { throw RepositoryIssue("查询条件不能为空") }
            var terms = ["log", "-150", "--format=%H %as %an %s"]
            if action == .historyByAuthor { terms += ["--fixed-strings", "--author=" + value] }
            else if action == .historyByDate {
                guard value.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil else {
                    throw RepositoryIssue("请按 YYYY-MM-DD 输入日期")
                }
                terms.append("--since=" + value + " 00:00:00")
            } else {
                let ref = "refs/heads/" + value
                _ = try await git(["check-ref-format", ref])
                terms.append(try await git(["show-ref", "--verify", "--hash", ref]))
            }
            return try await git(terms + ["--"])
        case .testRemote, .staleRemote:
            guard value.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil else { throw RepositoryIssue("远端名称无效") }
            let url = try await git(["remote", "get-url", "--all", value])
            guard Self.allowed(url), try await git(["config", "--get-all", "remote." + value + ".url"]) == url,
                  await confirm("只读测试远端\n" + url) else { throw RepositoryIssue("地址重写、无效或未批准") }
            let heads = try await IsolatedGitTransport.run(endpoint: url, arguments: ["ls-remote", "--heads", "--", url])
            if action == .testRemote { return heads }
            let remote = Set(heads.split(separator: "\n").compactMap { $0.split(separator: "\t").last.map(String.init) })
            let prefix = "refs/remotes/" + value + "/"
            let local = try await git(["for-each-ref", "--format=%(refname)", prefix])
            let missing = local.split(separator: "\n").filter {
                $0.hasPrefix(prefix) && $0 != prefix + "HEAD" && !remote.contains("refs/heads/" + $0.dropFirst(prefix.count))
            }
            return "仅供核对，没有清理引用\n" + missing.joined(separator: "\n")
        case .stages:
            guard !value.isEmpty, !value.hasPrefix("/"), !value.split(separator: "/").contains("..") else { throw RepositoryIssue("请选择仓库内冲突文件") }
            let before = try await git(["ls-files", "-u", "-z", "--", value])
            guard !before.isEmpty else { throw RepositoryIssue("没有冲突阶段") }
            var rows = [String]()
            for line in before.split(separator: "\0") {
                let parts = line.split(separator: "\t", maxSplits: 1)
                let info = parts[0].split(separator: " ")
                guard parts.count == 2, parts[1] == value, info.count == 3 else { throw RepositoryIssue("只允许单文件") }
                let oid = String(info[1])
                let size = try await git(["cat-file", "-s", oid])
                guard let count = Int(size), count <= 524288 else { throw RepositoryIssue("冲突文件过大，请由外部编辑器打开") }
                let text = try await git(["cat-file", "blob", oid])
                guard !text.contains("\0") else { throw RepositoryIssue("二进制内容不适用文本预览") }
                let label = ["1": "共同基线", "2": "当前侧", "3": "传入侧"][String(info[2])] ?? "未知侧"
                rows.append("阶段 \(info[2]) · \(label) · \(oid)\n\(text)")
            }
            return rows.joined(separator: "\n\n")
        case .status:
            let status = try await git(["status", "--short", "--branch", "--untracked-files=all"])
            return try await status + "\n" + git(["ls-files", "--unmerged"])
        case .diff, .staged: return try await git(diff + (action == .staged ? ["--cached"] : []) + ["--"] + path)
        case .history: return try await git(["log", "-150", "--format=%H %as %an %s", "--"] + path)
        case .list: return try await git(["stash", "list", "--format=%H %gs"])
        case .tags: return try await git(["for-each-ref", "--format=%(objectname) %(refname)", "refs/tags"])
        case .compare, .merge, .apply, .revert, .dropStash:
            guard complete else { throw RepositoryIssue("请输入完整对象号") }
            if action == .compare { return try await git(diff + [value, "HEAD", "--"]) }
        default: break
        }
        let leaseOperation = ownerLabel.map { "\($0) · \(action.rawValue)" } ?? action.rawValue
        let lease = try RepositoryLease(directory: common, operation: leaseOperation)
        defer { withExtendedLifetime(lease) {} }
        if action == .reconcile || action == .settlePush || action == .abort {
            guard let recovery else { throw RepositoryIssue("缺少恢复目录") }
            if action == .abort { return try await abortConflict(recovery, confirm: confirm) }
            if action == .settlePush { return try await settlePush(recovery, confirm: confirm) }
            return try await reconcilePush(recovery)
        }
        if action == .inspectCommit {
            guard let recovery else { throw RepositoryIssue("缺少操作账本") }
            let marker = try journal(recovery, category: "commit")
            guard FileManager.default.fileExists(atPath: marker.path) else { return "没有待复核提交" }
            let bytes = try Data(contentsOf: marker)
            let pending = try JSONDecoder().decode(PendingCommitReview.self, from: bytes)
            func checkOrigin() async throws -> String? {
                guard pending.directory == directory, try await git(["symbolic-ref", "HEAD"]) == pending.branch,
                      try Data(contentsOf: marker) == bytes else {
                    throw RepositoryIssue("请在原工作树和原提交复核，当前证据不匹配")
                }
                let currentHead = try? await git(["rev-parse", "--verify", "HEAD^{commit}"])
                if let expectedHead = pending.observed {
                    guard currentHead == expectedHead else {
                        throw RepositoryIssue("请在原工作树和原提交复核，当前证据不匹配")
                    }
                    return expectedHead
                }
                guard currentHead == nil else {
                    throw RepositoryIssue("当前分支已产生新提交，与待复核未出生记录不匹配")
                }
                return nil
            }
            let verifiedHead = try await checkOrigin()
            let actualSummary: String
            if verifiedHead != nil {
                actualSummary = try await git(["log", "-1", "--format=%H%n%T%n%P%n%an <%ae>%n%cn <%ce>%n%B"])
            } else {
                actualSummary = "当前分支仍为未出生分支（尚无提交对象）\n" + (try await git(["status", "--short", "--branch"]))
            }
            guard await confirm("原计划\n\(pending.plan)\n实际状态\n\(actualSummary)\n请核对钩子、身份和提交树，确认后解除推送限制。") else {
                throw RepositoryIssue("未完成复核")
            }
            let recheckedHead = try await checkOrigin()
            if recheckedHead != nil {
                guard try await git(["log", "-1", "--format=%H%n%T%n%P%n%an <%ae>%n%cn <%ce>%n%B"]) == actualSummary else {
                    throw RepositoryIssue("复核期间提交已变化")
                }
            }
            try FileManager.default.removeItem(at: marker)
            return "已人工复核，推送仍需单独批准"
        }
        let initial = try await snapshot()
        let branch = try await git(["symbolic-ref", "HEAD"])
        let head = try? await git(["rev-parse", "--verify", "HEAD"])
        let status = await GitService.inspectWorkingTree(at: root)
        if status.hasOngoingGitOperation, action == .add || action == .commit || action == .quit {
            guard let recovery else { throw RepositoryIssue("无法确认序列来源") }
            let marker = try journal(recovery, category: "sequence" + directory)
            guard FileManager.default.fileExists(atPath: marker.path),
                  let markerBytes = try? Data(contentsOf: marker),
                  let origin = try? JSONDecoder().decode(ConflictOrigin.self, from: markerBytes),
                  origin.directory == directory, origin.branch == branch, origin.head == head, try origin.currentGeneration() == origin.generation,
                  try await git(["rev-parse", "--verify", origin.merge ? "MERGE_HEAD" : "REVERT_HEAD"]) == origin.target,
                  !["rebase-apply", "rebase-merge", "sequencer", "CHERRY_PICK_HEAD", "MERGE_AUTOSTASH", "BISECT_START"].contains(where: {
                      FileManager.default.fileExists(atPath: directory + "/" + $0)
                  }) else { throw RepositoryIssue("无法确认序列来源，保留现场") }
        }
        guard status.isGitRepo, !status.hasOngoingGitOperation || action == .add || action == .commit || action == .quit else {
            throw RepositoryIssue("序列未完成，请先核对冲突阶段")
        }
        var details = "\(root)\n\(branch) \(head ?? "无首提交")\n\(action.rawValue) · \(value)\n"
        let args: [String]
        var patchFile: URL?
        defer { if let patchFile { try? FileManager.default.removeItem(at: patchFile) } }
        var expectedCommit: String?
        var stashPlan: (entries: [String], index: Int)?
        var signingFingerprint: String?
        switch action {
        case .add, .unstage, .discard, .stageBlock, .reverseBlock:
            guard !value.isEmpty, !value.hasPrefix("/"), !value.split(separator: "/").contains(".."),
                  value != ".", !value.hasSuffix("/") else { throw RepositoryIssue("请选择单个文件") }
            let names = try await git(["ls-files", "--cached", "--others", "--exclude-standard", "-z", "--", value])
            let changed = try await git(["diff", "--cached", "--name-only", "-z", "--", value])
            guard names == value + "\0" || changed == value + "\0" || names.split(separator: "\0").allSatisfy({ $0 == value }) && !names.isEmpty else {
                throw RepositoryIssue("路径未匹配单一文件")
            }
            if action == .stageBlock || action == .reverseBlock {
                let reverse = action == .reverseBlock
                let (url, text) = try await patch(file: value, index: block, reverse: reverse)
                patchFile = url
                details += text
                let operation = ["apply", "--cached", "--whitespace=nowarn"] + (reverse ? ["--reverse"] : [])
                _ = try await git(operation + ["--check", url.path])
                args = operation + [url.path]
                break
            }
            if action == .discard {
                guard let recovery, try await git(["ls-files", "-u", "--", value]).isEmpty,
                      try await git(["ls-files", "--error-unmatch", "-z", "--", value]) == value + "\0" else {
                    throw RepositoryIssue("请选择无冲突且已跟踪的文件")
                }
                details += try await git(diff + ["--", value])
                guard await confirm(details), try await snapshot() == initial else { throw RepositoryIssue("取消或预览已过期") }
                let copy = try backup(value, base: recovery)
                details += "\n已备份至 \(copy.path)，仅从索引恢复工作树。"
                args = ["restore", "--worktree", "--", value]
                break
            }
            details += try await git(diff + (action == .unstage ? ["--cached"] : []) + ["--", value])
            args = action == .add ? ["add", "--", value] : (head == nil ? ["rm", "--cached", "--", value] : ["restore", "--staged", "--source=HEAD", "--", value])
        case .commit:
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  try await git(["ls-files", "-u"]).isEmpty,
                  !(try await git(diff + ["--cached", "--name-only"])).isEmpty else { throw RepositoryIssue("请填写说明、解决冲突并暂存变更") }
            let expected = try await git(["write-tree"])
            let author: String
            let committer: String
            do {
                author = try await git(["var", "GIT_AUTHOR_IDENT"])
                committer = try await git(["var", "GIT_COMMITTER_IDENT"])
            } catch {
                throw RepositoryIssue("未配置提交身份，请先选择「设置本仓姓名」和「设置本仓邮箱」")
            }
            let mergePath = directory + "/MERGE_HEAD"
            var parents = [head].compactMap { $0 }
            if FileManager.default.fileExists(atPath: mergePath) {
                let merges = try String(contentsOfFile: mergePath, encoding: .utf8).split(separator: "\n").map(String.init)
                parents.append(contentsOf: merges)
            } else if status.hasOngoingGitOperation && !FileManager.default.fileExists(atPath: directory + "/REVERT_HEAD") {
                throw RepositoryIssue("不支持直接提交当前序列，请先核对并交由 Git 完成")
            }
            let signature = try await git(["config", "--type=bool", "--default=false", "commit.gpgSign"])
            func stripIdentTimestamp(_ ident: String) -> String {
                let parts = ident.split(separator: " ", omittingEmptySubsequences: false)
                guard parts.count >= 3 else { return ident }
                return parts.dropLast(2).joined(separator: " ")
            }
            let authorIdentity = stripIdentTimestamp(author)
            let committerIdentity = stripIdentTimestamp(committer)
            let identity = [expected, parents.joined(separator: " "), authorIdentity, committerIdentity].joined(separator: "\n")
            expectedCommit = identity + "\n" + (value.hasSuffix("\n") ? value : value + "\n")
            details += identity + "\n要求签名 \(signature)\n"
            if signature == "true" {
                let key = try await git(["config", "--get", "user.signingKey"])
                guard key.range(of: #"^([a-fA-F0-9]{40}|[a-fA-F0-9]{64})$"#, options: .regularExpression) != nil else {
                    throw RepositoryIssue("请为本仓设置可核验的完整签名指纹")
                }
                signingFingerprint = key.uppercased()
                details += "签名指纹 " + key + "\n"
            }
            details += try await git(diff + ["--cached"])
            args = ["commit", "--cleanup=verbatim"] + (signingFingerprint.map { ["-S" + $0] } ?? ["--no-gpg-sign"]) + ["-m", value]
        case .addAll, .unstageAll:
            guard try await git(["ls-files", "-u"]).isEmpty else { throw RepositoryIssue("请逐文件解决冲突") }
            details += try await git(["status", "--short", "--untracked-files=all"])
            details += "\n" + (try await git(diff + (action == .addAll ? [] : ["--cached"])))
            if action == .addAll { args = ["add", "-A", "--", "."] }
            else if let head { args = ["restore", "--staged", "--source=" + head, "--", "."] }
            else { args = ["rm", "-r", "--cached", "--", "."] }
        case .createAt:
            let fields = value.split(separator: " ", maxSplits: 1).map(String.init)
            guard fields.count == 2, !fields[0].hasPrefix("-"),
                  fields[1].range(of: #"^([0-9a-f]{40}|[0-9a-f]{64})$"#, options: .regularExpression) != nil,
                  try await git(["cat-file", "-t", fields[1]]) == "commit" else { throw RepositoryIssue("分支名或提交无效") }
            let ref = "refs/heads/" + fields[0]
            _ = try await git(["check-ref-format", ref])
            args = ["update-ref", "--no-deref", ref, fields[1], String(repeating: "0", count: fields[1].count)]
        case .fetchOnly:
            let mapping = try await upstream()
            guard await confirm(details + mapping.address + "\n" + mapping.source + " → " + mapping.tracking),
                  try await snapshot() == initial else { throw RepositoryIssue("抓取取消或配置已变化") }
            return try await fetch(mapping, timeout: 60)
        case .localName, .localEmail:
            guard !value.isEmpty, !value.contains(where: { $0.isNewline || "<>".contains($0) }),
                  action != .localEmail || value.split(separator: "@").count == 2 && !value.contains(where: \.isWhitespace) else {
                throw RepositoryIssue("身份字段无效")
            }
            args = ["config", "--local", action == .localName ? "user.name" : "user.email", value]
        case .quit:
            guard status.hasOngoingGitOperation else { throw RepositoryIssue("当前没有可退出的序列") }
            details += "仅结束序列，不恢复起点，保留索引和文件。\n" + (try await git(["status", "--short"]))
            args = [FileManager.default.fileExists(atPath: directory + "/MERGE_HEAD") ? "merge" : "revert", "--quit"]
        case .removeRemote:
            guard value.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil,
                  try await git(["config", "--get-all", "remote." + value + ".fetch"]) == "+refs/heads/*:refs/remotes/" + value + "/*" else {
                throw RepositoryIssue("仅支持标准的远端跟踪映射")
            }
            let current = try await git(["remote", "get-url", "--all", value])
            guard Self.allowed(current) else { throw RepositoryIssue("远端配置不明确") }
            details += current + "\n仅移除本地配置及下列跟踪引用，远端不会被修改。\n"
            details += try await git(["for-each-ref", "--format=%(refname) %(objectname)", "refs/remotes/" + value + "/"])
            details += "\n" + (try await git(["for-each-ref", "--format=%(refname) → %(upstream)", "refs/heads"]))
            args = ["remote", "remove", value]
        case .addRemote, .editRemote:
            let fields = value.split(separator: " ", maxSplits: 1).map(String.init)
            guard fields.count == 2, fields[0].range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil,
                  Self.allowed(fields[1]), try await git(["ls-remote", "--get-url", fields[1]]) == fields[1] else { throw RepositoryIssue("远端名称或地址无效，禁止重写") }
            if action == .editRemote {
                let current = try await git(["remote", "get-url", "--all", fields[0]])
                guard Self.allowed(current), try await git(["config", "--get-all", "remote." + fields[0] + ".url"]) == current else {
                    throw RepositoryIssue("读端不唯一或存在地址重写")
                }
                details += current + " → " + fields[1] + "\n若未单配写端，后续推送也会使用新地址。"
                args = ["remote", "set-url", "--", fields[0], fields[1]]
            } else { args = ["remote", "add", "--", fields[0], fields[1]] }
        case .track:
            guard !value.hasPrefix("-"), value.contains("/") else { throw RepositoryIssue("请输入远端名和分支名") }
            _ = try await git(["check-ref-format", "refs/remotes/" + value])
            details += try await git(["show-ref", "--verify", "--hash", "refs/remotes/" + value])
            args = ["branch", "--set-upstream-to=refs/remotes/" + value]
        case .deleteTag:
            let ref = "refs/tags/" + value
            _ = try await git(["check-ref-format", ref])
            let oid = try await git(["show-ref", "--verify", "--hash", ref])
            details += oid
            args = ["update-ref", "--no-deref", "-d", ref, oid]
        case .annotatedTag:
            let fields = value.split(separator: " ", maxSplits: 1).map(String.init)
            guard let head, fields.count == 2, !fields[0].hasPrefix("-") else { throw RepositoryIssue("请输入名称和附注") }
            _ = try await git(["check-ref-format", "refs/tags/" + fields[0]])
            args = ["tag", "-a", "-m", fields[1], "--", fields[0], head]
        case .branch, .rename, .delete, .tag:
            guard !value.hasPrefix("-"), !value.isEmpty else { throw RepositoryIssue("名称无效") }
            let ref = (action == .tag ? "refs/tags/" : "refs/heads/") + value
            _ = try await git(["check-ref-format", ref])
            guard let head else { throw RepositoryIssue("请先完成首次提交") }
            if action == .delete {
                let oid = try await git(["show-ref", "--verify", "--hash", ref])
                guard branch != ref, try await git(["for-each-ref", "--format=%(worktreepath)", ref]).isEmpty else { throw RepositoryIssue("分支正被工作树占用") }
                _ = try await git(["merge-base", "--is-ancestor", oid, head])
                details += oid
                args = ["branch", "-d", "--", value]
            } else if action == .rename { args = ["branch", "-m", value] }
            else { args = ["update-ref", ref, head, String(repeating: "0", count: head.count)] }
        case .dropStash:
            let entries = try await git(["stash", "list", "--format=%H"]).components(separatedBy: "\n")
            let indices = entries.indices.filter { entries[$0] == value }
            guard indices.count == 1, let index = indices.first else { throw RepositoryIssue("贮藏不存在或对象号重复，无法唯一定位") }
            details += "仅删除 stash@{\(index)}，不会恢复文件。\n"
            details += try await git(["stash", "show", "--include-untracked", "--stat", "stash@{\(index)}"])
            stashPlan = (entries, index)
            args = ["stash", "drop", "stash@{\(index)}"]
        case .merge, .revert, .apply:
            try await requireClean(ignoringUnrelated: true)
            try await checkCollisions(value)
            var mainline = [String]()
            if action == .revert {
                let parents = try await git(["show", "-s", "--format=%P", value]).split(separator: " ").map(String.init)
                guard block > 0, block <= parents.count else { throw RepositoryIssue("请选择有效主线，本次有 \(parents.count) 个父提交") }
                let parent = parents[block - 1]
                try await checkCollisions(parent)
                if parents.count > 1 { mainline = ["-m", String(block)] }
                details += "以第 \(block) 个父提交 \(parent) 为主线，反向应用以下差异\n"
                details += try await git(diff + ["--name-status", value, parent])
            }
            if action == .apply {
                let parents = try await git(["show", "-s", "--format=%P", value]).split(separator: " ")
                guard parents.count == 2 || parents.count == 3 else { throw RepositoryIssue("贮藏结构无法识别") }
                if parents.count == 3 {
                    try await checkCollisions(String(parents[2]))
                }
                try await checkCollisions(String(parents[1]))
            }
            if action != .revert { details += try await git(diff + ["--name-status", "HEAD", value]) }
            if action == .apply {
                guard try await git(["stash", "list", "--format=%H"]).split(separator: "\n").contains(Substring(value)) else { throw RepositoryIssue("贮藏对象不可用") }
                args = ["stash", "apply", "--index", value]
            } else if action == .merge {
                args = ["merge", "--no-overwrite-ignore", "--no-ff", "--no-commit", "--no-autostash", value]
            } else { args = ["revert", "--no-commit"] + mainline + [value] }
        case .stash, .stashUntracked:
            details += try await git(["status", "--short", "--untracked-files=all"])
            args = ["stash", "push"] + (action == .stashUntracked ? ["--include-untracked"] : []) + ["-m", value.isEmpty ? "IPA Builder" : value]
        case .push, .pushTag, .firstPush:
            guard let recovery else { throw RepositoryIssue("缺少推送账本") }
            return try await transfer(recovery, initial: initial, tag: action == .pushTag ? value : nil, firstRemote: action == .firstPush ? value : nil, confirm: confirm)
        default: throw RepositoryIssue("操作不可用")
        }
        guard await confirm(details) else { return "已取消" }
        guard try await snapshot() == initial else { throw RepositoryIssue("引用、配置、索引或文件已改变，重新预览") }
        var sequence: (ConflictOrigin, URL, URL)?
        if action == .merge || action == .revert {
            guard let recovery else { throw RepositoryIssue("缺少恢复目录") }
            let marker = try journal(recovery, category: "sequence" + directory)
            let origin = try await conflictOrigin(target: value, merge: action == .merge)
            sequence = (origin, marker, recovery)
            try writeJournalData(try JSONEncoder().encode(origin), fileName: marker.lastPathComponent, inBase: recovery, allowOverwrite: true)
            guard try await snapshot() == initial else { throw RepositoryIssue("操作开始前现场已变化") }
        }
        var commitMarker: URL?
        if let expectedCommit, let recovery {
            let marker = try journal(recovery, category: "commit")
            let plan = "\(branch)\n\(expectedCommit)"
            try writeJournalData(
                try JSONEncoder().encode(PendingCommitReview(directory: directory, branch: branch, plan: plan)),
                fileName: marker.lastPathComponent,
                inBase: recovery,
                allowOverwrite: false
            )
            commitMarker = marker
        }
        func bindSequence() throws {
            guard let (origin, marker, base) = sequence, let generation = try? origin.currentGeneration() else { return }
            var bound = origin
            bound.generation = generation
            try writeJournalData(try JSONEncoder().encode(bound), fileName: marker.lastPathComponent, inBase: base, allowOverwrite: true)
        }
        let result: String
        if let stashPlan {
            guard try await git(["stash", "list", "--format=%H"]).components(separatedBy: "\n") == stashPlan.entries else {
                throw RepositoryIssue("贮藏顺序已变化，请刷新后重选")
            }
        }
        do { result = try await git(args) }
        catch {
            try bindSequence()
            if let commitMarker {
                // 若提交失败且 HEAD 与分支均未变化（含未出生分支仍无首提交），未生成新对象，清理标记以保留草稿供重试。
                let currentBranch = try? await git(["symbolic-ref", "HEAD"])
                let currentHead = try? await git(["rev-parse", "--verify", "HEAD^{commit}"])
                if currentBranch == branch && currentHead == head {
                    try? FileManager.default.removeItem(at: commitMarker)
                } else if let recovery {
                    try? await bindReview(commitMarker, inBase: recovery)
                }
            }
            throw error
        }
        try bindSequence()
        if var plan = stashPlan {
            plan.entries.remove(at: plan.index)
            guard try await git(["stash", "list", "--format=%H"]) == plan.entries.joined(separator: "\n") else {
                throw RepositoryIssue("贮藏清单有并发变化，请人工核对，勿重复删除")
            }
        }
        if action == .apply {
            let unmerged = try await git(["ls-files", "-u"])
            let remaining = try await git(["stash", "list", "--format=%H"]).split(separator: "\n")
            guard unmerged.isEmpty, remaining.contains(Substring(value)) else {
                throw RepositoryIssue("贮藏恢复存在冲突或列表异常，已保留现场请核对")
            }
        }
        if let expectedCommit {
            if let commitMarker, let recovery { try await bindReview(commitMarker, inBase: recovery) }
            let actual = try await git(["log", "-1", "--format=%T%n%P%n%an <%ae>%n%cn <%ce>%n%B"])
            if let signingFingerprint {
                let verification = try await git(["log", "-1", "--format=%G?%n%GF%n%GP"]).components(separatedBy: "\n")
                guard verification.count == 3, verification.first == "G", verification.dropFirst().contains(signingFingerprint) else {
                    throw RepositoryIssue("签名状态或签名身份不符，禁止推送")
                }
            }
            guard actual == expectedCommit, try await git(["symbolic-ref", "HEAD"]) == branch else {
                throw RepositoryIssue("提交树、父列表、身份、分支或说明不符，保留现场，禁止推送")
            }
            if let commitMarker { try FileManager.default.removeItem(at: commitMarker) }
        }
        return try await result + "\n" + git(["status", "--short", "--branch"])
    }

    private nonisolated func bindReview(_ url: URL, inBase base: URL) async throws {
        var pending = try JSONDecoder().decode(PendingCommitReview.self, from: Data(contentsOf: url))
        if let headOID = try? await git(["rev-parse", "--verify", "HEAD^{commit}"]) {
            pending.observed = headOID
            pending.unborn = false
        } else {
            pending.observed = nil
            pending.unborn = true
        }
        try writeJournalData(try JSONEncoder().encode(pending), fileName: url.lastPathComponent, inBase: base, allowOverwrite: true)
    }
}
