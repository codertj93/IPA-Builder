import Foundation
import CryptoKit
import os

/// 只显示可操作的原因，避免将凭据助手输出写入日志。
nonisolated struct RepositoryIssue: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
}

/// 使用公共目录文件身份跨进程排他，链接工作树各自保留独立索引。
nonisolated final class RepositoryLease: Sendable {
    private static let owners = OSAllocatedUnfairLock(initialState: [String: String]())
    private let descriptor: Int32
    private let identity: String

    /// - Parameters:
    ///   - directory: 工作树共用的实际 Git 目录，或尚未初始化的目标目录。
    ///   - operation: 本进程内展示的占用原因，不把工程路径写入文件。
    /// - Throws: 目录变动、访问受限或已存在互斥操作。
    init(directory: String, operation: String = "仓库操作") throws {
        let fd = open(directory, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        var info = stat()
        guard fd >= 0, fstat(fd, &info) == 0 else {
            if fd >= 0 { close(fd) }
            throw RepositoryIssue("仓库目录不可访问，请检查权限并刷新")
        }
        let key = "\(info.st_dev)-\(info.st_ino)"
        let occupied = Self.owners.withLock { entries -> String? in
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return entries[key] ?? "其他进程或文件锁" }
            entries[key] = operation
            return nil
        }
        if let occupied {
            close(fd)
            throw RepositoryIssue("同仓工程正在执行「\(occupied)」，请等待结束后刷新")
        }
        descriptor = fd
        identity = key
    }

    /// 只读查询本进程内占用同一公共仓库目录的工程与操作名称。
    static func activeOperation(for directory: String) -> String? {
        var info = stat()
        guard stat(directory, &info) == 0 else { return nil }
        let key = "\(info.st_dev)-\(info.st_ino)"
        return Self.owners.withLock { $0[key] }
    }

    deinit {
        Self.owners.withLock { entries in
            entries.removeValue(forKey: identity)
            close(descriptor)
        }
    }
}

/// 固定子进程参数边界，禁止隐式取对象、替换历史和交互认证。
nonisolated struct RepositorySession: Sendable, Equatable {
    let root: String
    let directory: String
    let common: String
    let identities: [UInt64]

    static func run(_ path: String, _ arguments: [String], timeout: Double = 15) async throws -> String {
        // 贮藏内部使用自己的路径表达式，继承字面模式会导致部分未跟踪文件仍留在磁盘。
        let literal = arguments.first == "stash" ? [] : ["--literal-pathspecs"]
        let result = await ShellRunner.inspect(executable: "/usr/bin/git",
            arguments: ["--no-lazy-fetch", "--no-replace-objects"] + literal + [
                        "-c", "core.quotepath=false", "-c", "core.fsmonitor=false", "-c", "submodule.recurse=false",
                        "-c", "http.followRedirects=false", "-c", "merge.autoStash=false",
                        "-c", "maintenance.auto=false", "-C", path] + arguments,
            extraEnv: ["GIT_OPTIONAL_LOCKS": "0", "GIT_ASKPASS": "/usr/bin/false",
                       "GIT_SSH_COMMAND": "/usr/bin/ssh -oBatchMode=yes -oStrictHostKeyChecking=yes",
                       "GIT_GRAFT_FILE": "/dev/null"], timeout: .seconds(timeout))
        try Task.checkCancellation()
        guard result.succeeded, result.isValidUTF8 else {
            throw RepositoryIssue(result.exitCode == 124 ? "操作超时，请先复核现场" : "Git 操作失败，请检查引用、对象、认证或文件锁并刷新现场")
        }
        return result.stdout.hasSuffix("\n") ? String(result.stdout.dropLast()) : result.stdout
    }

    /// 精确读取全部配置值：仅在 Git 明确返回退出码 1（键不存在）时返回空数组，超时/取消/损坏配置直接抛出。
    func gitConfigAll(_ key: String, timeout: Double = 15) async throws -> [String] {
        let result = await ShellRunner.inspect(executable: "/usr/bin/git",
            arguments: ["--no-lazy-fetch", "--no-replace-objects", "--literal-pathspecs",
                        "-c", "core.quotepath=false", "-c", "core.fsmonitor=false", "-c", "submodule.recurse=false",
                        "-c", "http.followRedirects=false", "-c", "merge.autoStash=false",
                        "-c", "maintenance.auto=false", "-C", root, "config", "--get-all", key],
            extraEnv: ["GIT_OPTIONAL_LOCKS": "0", "GIT_ASKPASS": "/usr/bin/false",
                       "GIT_SSH_COMMAND": "/usr/bin/ssh -oBatchMode=yes -oStrictHostKeyChecking=yes",
                       "GIT_GRAFT_FILE": "/dev/null"], timeout: .seconds(timeout))
        try Task.checkCancellation()
        if result.exitCode == 1 { return [] }
        guard result.succeeded, result.isValidUTF8 else {
            throw RepositoryIssue("无法读取仓库配置「\(key)」，已阻止操作")
        }
        let trimmed = result.stdout.hasSuffix("\n") ? String(result.stdout.dropLast()) : result.stdout
        return trimmed.isEmpty ? [] : trimmed.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    static func open(_ path: String) async throws -> Self {
        let output = try await run(path, ["rev-parse", "--path-format=absolute", "--show-toplevel", "--git-dir", "--git-common-dir"])
        let paths = output.components(separatedBy: "\n").map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        guard paths.count == 3 else { throw RepositoryIssue("无法确定工作树") }
        let ids = try paths.flatMap { path -> [UInt64] in
            var metadata = stat()
            guard stat(path, &metadata) == 0 else { throw RepositoryIssue("目录已变化") }
            return [UInt64(bitPattern: Int64(metadata.st_dev)), metadata.st_ino]
        }
        return Self(root: paths[0], directory: paths[1], common: paths[2], identities: ids)
    }

    func git(_ arguments: [String]) async throws -> String { try await Self.run(root, arguments) }

    /// 快照覆盖忽略项和空目录，避免仅比较状态码漏掉等长修改。
    /// - Parameter path: 工作树或归档根目录。
    /// - Parameter checkCancellation: 在取消收尾阶段快照已生成暂存树时可传 `false`，确保在释放租约前完成归属摘要采集。
    /// - Returns: 排序清单和流式内容的摘要。
    /// - Throws: 无法完整枚举时停止。
    static func digest(_ path: String, excludeGit: Bool = true, replacing: VersionReplacement? = nil, checkCancellation: Bool = true) throws -> String {
        var matched = false
        var hash = SHA256()
        func field(_ text: String) { hash.update(data: Data((text + "\0").utf8)) }
        func visit(_ url: URL) throws {
            if checkCancellation { try Task.checkCancellation() }
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard let type = attributes[.type] as? FileAttributeType, let mode = attributes[.posixPermissions] as? NSNumber else {
                throw RepositoryIssue("无法读取文件属性")
            }
            if excludeGit || url.path != path { field(url.lastPathComponent) }
            field(type.rawValue)
            field(mode.stringValue)
            switch type {
            case .typeDirectory:
                for name in try FileManager.default.contentsOfDirectory(atPath: url.path).sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
                    if excludeGit && name == ".git" { continue }
                    try visit(url.appendingPathComponent(name))
                }
                field("")
            case .typeSymbolicLink:
                field(try FileManager.default.destinationOfSymbolicLink(atPath: url.path))
            case .typeRegular:
                if let replacing, url.path == replacing.path {
                    hash.update(data: Data(SHA256.hash(data: replacing.content)))
                    matched = true
                    return
                }
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                var content = SHA256()
                while let bytes = try file.read(upToCount: 262144), !bytes.isEmpty {
                    if checkCancellation { try Task.checkCancellation() }
                    content.update(data: bytes)
                }
                hash.update(data: Data(content.finalize()))
            default: throw RepositoryIssue("特殊文件无法安全预览")
            }
        }
        try visit(URL(fileURLWithPath: path))
        guard replacing == nil || matched else { throw RepositoryIssue("版本文件不在批准的输入树内") }
        return Data(hash.finalize()).base64EncodedString()
    }

    /// 工作台草稿不代表某个渠道的上次交付；两端均先解析为真实、完整的提交。
    /// - Parameters:
    ///   - path: 工程目录。
    ///   - since: 旧版本可能只保存短对象号，必须可唯一解析。
    /// - Returns: 固定的提交范围。
    /// - Throws: 缺证、浅历史、非祖先或对象不明确。
    static func draftRange(_ path: String, since: String) async throws -> (repo: Self, expression: String) {
        let repo = try await open(path)
        let start = since.trimmingCharacters(in: .whitespacesAndNewlines)
        guard start.range(of: #"^[0-9a-f]{7,64}$"#, options: .regularExpression) != nil,
              try await repo.git(["rev-parse", "--is-shallow-repository"]) == "false" else {
            throw RepositoryIssue("缺少明确的起点，请手选区间或手写")
        }
        let matches = try await repo.git(["rev-parse", "--disambiguate=" + start]).split(separator: "\n")
        guard matches.count == 1, let first = matches.first,
              try await repo.git(["cat-file", "-t", String(first)]) == "commit" else { throw RepositoryIssue("起点无法唯一确认") }
        let end = try await repo.git(["rev-parse", "--verify", "HEAD^{commit}"])
        _ = try await repo.git(["merge-base", "--is-ancestor", String(first), end])
        return (repo, String(first) + ".." + end)
    }

    /// 只对批准写回的那个文件替换内容，权限、索引、其它文件和配置照常计入。
    struct VersionReplacement: Sendable {
        let path: String
        let content: Data
    }

    #if DEBUG
    /// 仅限调试与单测验证异步重 I/O 入口是否已离开主线程（Release 零开销）。
    nonisolated(unsafe) static var executionThreadProbe: (@Sendable (String, Bool) -> Void)?

    nonisolated static func recordExecutionThread(_ label: String) {
        executionThreadProbe?(label, Thread.isMainThread)
    }
    #endif

    @concurrent static func buildInputs(_ path: String, replacing: VersionReplacement? = nil) async throws -> String {
        #if DEBUG
        recordExecutionThread("buildInputs")
        #endif
        if let repo = try? await open(path) {
            return try await repo.snapshot(replacing: replacing)
        }
        var parent = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        while true {
            if try FileManager.default.contentsOfDirectory(atPath: parent.path).contains(".git") {
                throw RepositoryIssue("存在 Git 元数据但无法打开仓库，请先检查工作树")
            }
            if parent.path == "/" { break }
            parent.deleteLastPathComponent()
        }
        return try digest(path, replacing: replacing)
    }

    private func headIdentity() async throws -> String {
        if let branch = try? await git(["symbolic-ref", "HEAD"]) { return branch }
        return try await "分离状态 " + git(["rev-parse", "--verify", "HEAD^{commit}"])
    }

    @concurrent func snapshot(replacing: VersionReplacement? = nil) async throws -> String {
        #if DEBUG
        Self.recordExecutionThread("snapshot")
        #endif
        guard try await Self.open(root) == self else { throw RepositoryIssue("工作树身份已变化") }
        async let refs = git(["for-each-ref", "--format=%(refname) %(objectname) %(symref)"])
        async let index = git(["ls-files", "--stage", "-z"])
        async let head = headIdentity()
        async let config = git(["config", "--null", "--list"])
        let tree = try Self.digest(root, replacing: replacing)
        var markers = [String]()
        for name in ["MERGE_HEAD", "REVERT_HEAD", "CHERRY_PICK_HEAD", "MERGE_AUTOSTASH", "BISECT_START", "rebase-apply", "rebase-merge", "sequencer"] {
            let path = directory + "/" + name
            if FileManager.default.fileExists(atPath: path) { markers.append(try Self.digest(path, excludeGit: false)) }
        }
        let data = try await [refs, index, head, config, tree] + markers
        return Data(SHA256.hash(data: try JSONEncoder().encode(data))).base64EncodedString()
    }

    /// 上游配置由 Git 解析后再校验命名空间，避免宽泛映射。
    struct Upstream: Equatable, Sendable {
        let branch: String
        let remote: String
        let source: String
        let tracking: String
        let address: String
    }

    func upstream() async throws -> Upstream {
        let branch = try await git(["symbolic-ref", "HEAD"])
        let fields = try await git(["for-each-ref", "--format=%(upstream:remotename)%09%(upstream:remoteref)%09%(upstream)", branch]).components(separatedBy: "\t")
        guard fields.count == 3, fields[0].range(of: #"^[a-zA-Z0-9][a-zA-Z0-9_.-]*$"#, options: .regularExpression) != nil,
              fields[1].hasPrefix("refs/heads/"), fields[2] == "refs/remotes/\(fields[0])/\(fields[1].dropFirst(11))" else {
            throw RepositoryIssue("无可用上游，请设置唯一分支跟踪关系")
        }
        let address = try await git(["remote", "get-url", "--all", fields[0]])
        let raw = try await git(["config", "--get-all", "remote.\(fields[0]).url"])
        guard address == raw, Self.allowed(address) else { throw RepositoryIssue("需唯一且未重写的 HTTPS 或 SSH 读端") }
        return Upstream(branch: branch, remote: fields[0], source: fields[1], tracking: fields[2], address: address)
    }

    /// 受控识别标准 SCP 风格 SSH 远端（如 git@host:org/repo.git），严禁空白、控制字符、内嵌凭据、选项注入与路径穿越。
    static func isSCPSSHAddress(_ address: String) -> Bool {
        guard !address.isEmpty, !address.hasPrefix("-"), !address.contains("://"),
              !address.contains(where: \.isWhitespace),
              address.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        let atParts = address.split(separator: "@", omittingEmptySubsequences: false)
        guard atParts.count == 2 else { return false }
        let user = String(atParts[0])
        let rest = String(atParts[1])
        guard user.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil,
              !user.hasPrefix("-") else { return false }
        let colonParts = rest.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard colonParts.count == 2 else { return false }
        let host = String(colonParts[0])
        let path = String(colonParts[1])
        guard !host.isEmpty, !host.hasPrefix("-"), !host.hasPrefix("."), !host.hasSuffix("."), !host.hasSuffix("-"),
              host.range(of: #"^[A-Za-z0-9.-]+$"#, options: .regularExpression) != nil,
              !path.isEmpty, !path.hasPrefix("-"), !path.contains("?"), !path.contains("#"),
              !path.split(separator: "/").contains(".."),
              path.range(of: #"^[A-Za-z0-9._/@~-]+$"#, options: .regularExpression) != nil else { return false }
        return true
    }

    static func allowed(_ address: String) -> Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil,
           URL(fileURLWithPath: address).resolvingSymlinksInPath().path.hasPrefix(FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path + "/") { return true }
        #endif
        guard !address.contains(where: \.isWhitespace),
              address.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        if isSCPSSHAddress(address) { return true }
        guard let url = URLComponents(string: address),
              let host = url.host, !host.isEmpty, url.password == nil, url.query == nil, url.fragment == nil else { return false }
        return (url.scheme == "https" && url.user == nil) || (url.scheme == "ssh" && (url.user == nil || url.user == "git"))
    }

    static func fetchArguments(_ upstream: Upstream) -> [String] {
        ["-c", "fetch.pruneTags=false", "-c", "remote.\(upstream.remote).pruneTags=false",
            "fetch", "--no-prune", "--no-prune-tags", "--no-tags", "--no-recurse-submodules", "--no-auto-maintenance",
            "--no-write-fetch-head", "--no-write-commit-graph", "--refmap=", upstream.remote, "\(upstream.source):\(upstream.tracking)"]
    }

    func fetch(_ upstream: Upstream, timeout: Double) async throws -> String {
        guard try await self.upstream() == upstream else { throw RepositoryIssue("上游已变化") }
        _ = try await Self.run(root, Self.fetchArguments(upstream), timeout: timeout)
        let target = try await git(["rev-parse", "--verify", upstream.tracking])
        try await verify(upstream, target)
        return target
    }

    func verify(_ upstream: Upstream, _ target: String) async throws {
        guard try await self.upstream() == upstream,
              try await git(["ls-remote", "--refs", "--exit-code", upstream.address, upstream.source]) == "\(target)\t\(upstream.source)" else {
            throw RepositoryIssue("上游不存在或已移动，禁止使用缓存")
        }
    }

    func requireClean(ignoringUnrelated: Bool = false) async throws {
        let status = await GitService.inspectWorkingTree(at: root)
        guard status.isGitRepo else { throw RepositoryIssue("无法读取工作树") }
        guard !status.hasOngoingGitOperation else { throw RepositoryIssue("请先处理未完成的 Git 操作") }
        let options = ignoringUnrelated ? [] : ["--ignored=matching"]
        guard try await git(["status", "--porcelain", "-z", "--untracked-files=all", "--ignore-submodules=none"] + options).isEmpty else {
            throw RepositoryIssue("存在修改、未跟踪或忽略文件，无法保证检出安全")
        }
    }

    func pull(approved: Upstream?, confirm: @MainActor @Sendable (String) -> Bool) async throws -> String {
        let lock = try RepositoryLease(directory: common, operation: "核对上游和快进")
        defer { withExtendedLifetime(lock) {} }
        try await requireClean(ignoringUnrelated: true)
        let mapping = try await upstream()
        guard approved == nil || mapping == approved else { throw RepositoryIssue("上游配置已变化") }
        let old = try await git(["rev-parse", "HEAD"])
        let new = try await fetch(mapping, timeout: 30)
        if old == new { return "已与上游同步" }
        if (try? await git(["merge-base", "--is-ancestor", new, old])) != nil { return "本地领先，未推送" }
        guard try await git(["rev-parse", "--is-shallow-repository"]) == "false",
              (try? await git(["merge-base", "--is-ancestor", old, new])) != nil else { throw RepositoryIssue("分叉或历史不完整，无法快进") }
        try await checkCollisions(new)
        let files = try await git(["diff", "--no-ext-diff", "--no-textconv", "--name-status", "-M", old, new])
        let before = try await snapshot()
        guard await confirm("\(root)\n\(directory)\n\(mapping.branch) ← \(mapping.address) \(mapping.source)\n\(old) → \(new)\n\(files)\n取消将保留已下载对象及跟踪引用。") else {
            throw RepositoryIssue("取消快进，保留已抓取引用")
        }
        try await verify(mapping, new)
        try await requireClean(ignoringUnrelated: true)
        try await checkCollisions(new)
        guard try await git(["rev-parse", "HEAD"]) == old, try await snapshot() == before else { throw RepositoryIssue("预览已变化，请重新核对") }
        _ = try await git(["merge", "--ff-only", "--no-autostash", "--no-overwrite-ignore", "--no-edit", new])
        guard try await git(["rev-parse", "HEAD"]) == new else { throw RepositoryIssue("快进结果需核对") }
        return "已快进至 \(new.prefix(12))"
    }
}
