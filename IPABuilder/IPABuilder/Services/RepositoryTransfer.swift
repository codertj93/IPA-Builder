import Foundation
import Darwin
import CryptoKit

/// 未收到写端明确回执前只允许查询，查询不能更改尝试结论。
nonisolated struct RepositoryTransfer: Codable, Sendable {
    let id: UUID
    let endpoint: String
    let destination: String
    let expected: String?
    let source: String
    var latestCheck: Check?

    /// 对账只能记录查询时的状态，不能据此确认本次写入。
    struct Check: Codable, Sendable {
        let checkedAt: Date
        let readable: Bool
        let value: String?
    }

    var description: String {
        "\(endpoint)\n\(destination)\n\(expected ?? "新建，必须不存在") → \(source)"
    }

    /// 接收进程独立禁止非快进，精确租约令接收端引用事务比较批准的旧值。
    var arguments: [String] {
        ["-c", "push.followTags=false", "-c", "push.recurseSubmodules=no",
         "push", "--porcelain", "--atomic", "--no-follow-tags", "--no-recurse-submodules",
         "--receive-pack=git -c receive.denyNonFastForwards=true -c receive.denyDeletes=true receive-pack",
         "--force-with-lease=\(destination):\(expected ?? "")", "--", endpoint, "\(source):\(destination)"]
    }
}

extension RepositorySession {
    /// 固定并校验操作账本私有目录描述符：逐级拒绝符号链接、校验属主并强制收紧 0700，确认不位于工作树内。
    nonisolated func openVerifiedOperationsDir(_ base: URL) throws -> Int32 {
        let baseFD = Darwin.open(base.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard baseFD >= 0 else {
            let err = errno
            if err == ELOOP || err == ENOTDIR {
                throw RepositoryIssue("操作账本父目录不能为符号链接")
            }
            throw RepositoryIssue("无法访问操作账本父目录：\(String(cString: strerror(err)))")
        }
        defer { Darwin.close(baseFD) }

        var baseStat = stat()
        guard Darwin.fstat(baseFD, &baseStat) == 0,
              (baseStat.st_mode & S_IFMT) == S_IFDIR,
              baseStat.st_uid == Darwin.geteuid() else {
            throw RepositoryIssue("操作账本父目录归属异常")
        }

        let dirName = "RepositoryOperations"
        var opsFD = Darwin.openat(baseFD, dirName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if opsFD < 0 {
            let err = errno
            if err == ENOENT {
                guard Darwin.mkdirat(baseFD, dirName, 0o700) == 0 || errno == EEXIST else {
                    throw RepositoryIssue("无法创建操作账本目录：\(String(cString: strerror(errno)))")
                }
                opsFD = Darwin.openat(baseFD, dirName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            if opsFD < 0 {
                let finalErr = errno
                if finalErr == ELOOP || finalErr == ENOTDIR {
                    throw RepositoryIssue("操作账本目录不能为符号链接或非目录")
                }
                throw RepositoryIssue("无法打开操作账本目录：\(String(cString: strerror(finalErr)))")
            }
        }

        var opsStat = stat()
        guard Darwin.fstat(opsFD, &opsStat) == 0,
              (opsStat.st_mode & S_IFMT) == S_IFDIR,
              opsStat.st_uid == Darwin.geteuid() else {
            Darwin.close(opsFD)
            throw RepositoryIssue("操作账本目录归属或类型异常")
        }
        let opsPerm = opsStat.st_mode & 0o777
        if (opsPerm & 0o077) != 0 {
            guard Darwin.fchmod(opsFD, opsPerm & 0o700) == 0 else {
                Darwin.close(opsFD)
                throw RepositoryIssue("无法收紧操作账本目录 0700 权限")
            }
        }

        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        if Darwin.fcntl(opsFD, F_GETPATH, &pathBuf) == 0 {
            let realOpsPath = String(cString: pathBuf)
            let realRoot = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
            if realOpsPath == realRoot || realOpsPath.hasPrefix(realRoot + "/") {
                Darwin.close(opsFD)
                throw RepositoryIssue("操作记录必须保存在工作树外")
            }
        }
        return opsFD
    }

    /// 在固定账本目录描述符内独占创建或原子替换 0600 私有文件，绝不跟随符号链接。
    nonisolated func writeJournalData(_ data: Data, fileName: String, inBase base: URL, allowOverwrite: Bool) throws {
        guard !fileName.isEmpty, !fileName.contains("/"), fileName != ".", fileName != ".." else {
            throw RepositoryIssue("非法账本文件名")
        }
        let opsFD = try openVerifiedOperationsDir(base)
        defer { Darwin.close(opsFD) }

        if !allowOverwrite {
            var fd = Darwin.openat(opsFD, fileName, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else {
                throw RepositoryIssue("账本文件已存在或无法独占创建：\(String(cString: strerror(errno)))")
            }
            var cleanupOnError = true
            defer {
                if fd >= 0 { _ = Darwin.close(fd); fd = -1 }
                if cleanupOnError { _ = Darwin.unlinkat(opsFD, fileName, 0) }
            }
            guard Darwin.fchmod(fd, 0o600) == 0 else {
                throw RepositoryIssue("无法设置账本文件 0600 权限")
            }
            try Self.writeAllBytes(data, toFD: fd)
            guard Darwin.fsync(fd) == 0 else {
                throw RepositoryIssue("账本文件刷盘失败")
            }
            let closeRC = Darwin.close(fd)
            fd = -1
            guard closeRC == 0 else { throw RepositoryIssue("关闭账本文件失败") }
            cleanupOnError = false
            return
        }

        var existing = stat()
        if Darwin.fstatat(opsFD, fileName, &existing, AT_SYMLINK_NOFOLLOW) == 0 {
            guard (existing.st_mode & S_IFMT) == S_IFREG, existing.st_uid == Darwin.geteuid() else {
                throw RepositoryIssue("账本目标不能为符号链接或他人文件")
            }
        } else if errno != ENOENT {
            throw RepositoryIssue("无法检查账本目标：\(String(cString: strerror(errno)))")
        }

        let tmpName = ".\(fileName).\(UUID().uuidString).tmp"
        var tmpFD = Darwin.openat(opsFD, tmpName, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard tmpFD >= 0 else {
            throw RepositoryIssue("无法独占创建账本临时文件：\(String(cString: strerror(errno)))")
        }
        var cleanupTmp = true
        defer {
            if tmpFD >= 0 { _ = Darwin.close(tmpFD); tmpFD = -1 }
            if cleanupTmp { _ = Darwin.unlinkat(opsFD, tmpName, 0) }
        }
        guard Darwin.fchmod(tmpFD, 0o600) == 0 else {
            throw RepositoryIssue("无法设置账本临时文件 0600 权限")
        }
        try Self.writeAllBytes(data, toFD: tmpFD)
        guard Darwin.fsync(tmpFD) == 0 else {
            throw RepositoryIssue("账本临时文件刷盘失败")
        }
        let closeRC = Darwin.close(tmpFD)
        tmpFD = -1
        guard closeRC == 0 else { throw RepositoryIssue("关闭账本临时文件失败") }
        guard Darwin.renameat(opsFD, tmpName, opsFD, fileName) == 0 else {
            throw RepositoryIssue("原子更新账本失败：\(String(cString: strerror(errno)))")
        }
        cleanupTmp = false
    }

    nonisolated func renameJournalFile(from oldName: String, to newName: String, inBase base: URL) throws {
        let opsFD = try openVerifiedOperationsDir(base)
        defer { Darwin.close(opsFD) }
        var st = stat()
        guard Darwin.fstatat(opsFD, oldName, &st, AT_SYMLINK_NOFOLLOW) == 0,
              (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == Darwin.geteuid() else {
            throw RepositoryIssue("待归档账本文件类型或归属异常")
        }
        guard Darwin.renameat(opsFD, oldName, opsFD, newName) == 0 else {
            throw RepositoryIssue("归档账本失败：\(String(cString: strerror(errno)))")
        }
    }

    private nonisolated static func writeAllBytes(_ data: Data, toFD fd: Int32) throws {
        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var written = 0
            while written < data.count {
                let n = Darwin.write(fd, base.advanced(by: written), data.count - written)
                if n > 0 {
                    written += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    throw RepositoryIssue("写入账本失败：\(String(cString: strerror(errno)))")
                }
            }
        }
    }

    nonisolated func journal(_ base: URL, category: String) throws -> URL {
        let opsFD = try openVerifiedOperationsDir(base)
        defer { Darwin.close(opsFD) }
        let location = base.appendingPathComponent("RepositoryOperations")
        let key = SHA256.hash(data: Data((category + common).utf8)).map { String(format: "%02x", $0) }.joined()
        return location.appendingPathComponent(key + ".json")
    }

    nonisolated func remoteValue(_ address: String, _ ref: String) async throws -> String? {
        guard Self.allowed(address), ref.hasPrefix("refs/heads/") || ref.hasPrefix("refs/tags/") else { throw RepositoryIssue("写端或引用非法") }
        _ = try await git(["check-ref-format", ref])
        let output = try await IsolatedGitTransport.run(endpoint: address, arguments: ["ls-remote", "--refs", "--", address, ref])
        if output.isEmpty { return nil }
        let parts = output.components(separatedBy: "\t")
        guard parts.count == 2, parts[1] == ref, parts[0].range(of: #"^([0-9a-f]{40}|[0-9a-f]{64})$"#, options: .regularExpression) != nil else {
            throw RepositoryIssue("写端返回的引用不唯一")
        }
        return parts[0]
    }

    nonisolated func reconcilePush(_ base: URL) async throws -> String {
        let file = try journal(base, category: "push")
        guard FileManager.default.fileExists(atPath: file.path) else { return "没有待核对的推送" }
        let initial = try Data(contentsOf: file)
        var attempt = try JSONDecoder().decode(RepositoryTransfer.self, from: initial)
        let check: RepositoryTransfer.Check
        do {
            let current = try await remoteValue(attempt.endpoint, attempt.destination)
            check = .init(checkedAt: Date(), readable: true, value: current)
        } catch {
            check = .init(checkedAt: Date(), readable: false, value: nil)
        }
        guard try Data(contentsOf: file) == initial else { throw RepositoryIssue("待核对记录已变化，请刷新") }
        attempt.latestCheck = check
        try writeJournalData(try JSONEncoder().encode(attempt), fileName: file.lastPathComponent, inBase: base, allowOverwrite: true)
        let result = !check.readable ? "无法读取" : (check.value == attempt.source ? "目标已达" : (check.value ?? "目标不存在"))
        return "\(attempt.description)\n写端现状：\(result)。本次结果待核对，未重发。若已人工核对远端状态，请使用「人工结案待核对推送」解除锁定。"
    }

    /// 人工核对远端现状后结案待核对推送：仅归档账本解锁后续操作，绝不自动重发、不补记成功、不设置上游。
    nonisolated func settlePush(_ base: URL, confirm: @MainActor @Sendable (String) -> Bool) async throws -> String {
        let file = try journal(base, category: "push")
        guard FileManager.default.fileExists(atPath: file.path) else { return "没有待核对的推送" }
        let initial = try Data(contentsOf: file)
        let attempt = try JSONDecoder().decode(RepositoryTransfer.self, from: initial)
        guard let check = attempt.latestCheck else {
            throw RepositoryIssue("请先执行「核对写端」读取远端现状，再进行人工结案")
        }
        let statusText = !check.readable ? "无法读取" : (check.value == attempt.source ? "目标已达（不补记本次成功）" : (check.value ?? "目标不存在"))
        let summary = """
        \(attempt.description)
        最近核对时间：\(check.checkedAt.formatted())
        写端现状：\(statusText)
        结案仅归档本次待核对记录并解除推送锁定，不会自动重发、不会将现状补记为成功、也不会自动设置上游。
        """
        guard await confirm("人工结案待核对推送（第 1/2 步确认）\n" + summary),
              try Data(contentsOf: file) == initial else { throw RepositoryIssue("已取消结案或待核对记录已变化") }
        guard await confirm("再次确认归档待核对推送（第 2/2 步确认）\n归档后如需推送请重新发起完整预览与审批。\n" + summary),
              try Data(contentsOf: file) == initial else { throw RepositoryIssue("已取消结案或待核对记录已变化") }
        try renameJournalFile(from: file.lastPathComponent, to: attempt.id.uuidString + ".reconciled", inBase: base)
        return "已人工结案待核对推送（\(attempt.id.uuidString)），未重发且未改记成功。"
    }

    /// 识别 git push --porcelain 明确返回的服务端原子拒绝（未进入未知态）。
    nonisolated static func isExplicitRemoteRejection(_ result: ShellResult, ref: String) -> Bool {
        guard !result.succeeded, result.exitCode != 124, result.exitCode != 130, result.isValidUTF8 else { return false }
        let lines = result.stdout.split(separator: "\n")
        let hasMutatedLine = lines.contains { line in
            line.hasPrefix(" \t") || line.hasPrefix("*\t") || line.hasPrefix("+\t") || line.hasPrefix("-\t")
        }
        guard !hasMutatedLine else { return false }
        return lines.contains { line in
            line.hasPrefix("!\t") && line.contains(":\(ref)\t") &&
                (line.contains("[rejected]") || line.contains("[remote rejected]"))
        }
    }

    /// 仅允许可指定接收进程的托管 SSH 写端。测试使用临时文件协议。
    /// - Parameters:
    ///   - base: 隔离的本机账本位置。
    ///   - initial: 确认前仓库摘要。
    ///   - tag: 指定标签名，空值表示当前分支。
    ///   - confirm: 桌面单次审批。
    /// - Returns: 收到接收端更新回执后的结果。
    /// - Throws: 源、目标、地址或批准旧值漂移时拒绝。
    nonisolated func transfer(_ base: URL, initial: String, tag: String?, firstRemote: String? = nil,
                              confirm: @MainActor @Sendable (String) -> Bool) async throws -> String {
        let file = try journal(base, category: "push")
        if FileManager.default.fileExists(atPath: file.path) { return try await reconcilePush(base) }
        let commitMarker = try journal(base, category: "commit")
        guard !FileManager.default.fileExists(atPath: commitMarker.path) else { throw RepositoryIssue("存在未核对提交，请先选择「复核异常提交」") }
        let mapping: Upstream
        if let remote = firstRemote {
            let branch = try await git(["symbolic-ref", "HEAD"])
            guard remote.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9_.-]*$"#, options: .regularExpression) != nil,
                  branch.hasPrefix("refs/heads/"), try await git(["for-each-ref", "--format=%(upstream)", branch]).isEmpty else {
                throw RepositoryIssue("请选择无上游的本地分支与唯一远端")
            }
            let url = try await git(["remote", "get-url", "--all", remote])
            guard Self.allowed(url), try await git(["config", "--get-all", "remote." + remote + ".url"]) == url else {
                throw RepositoryIssue("远端地址不唯一或已重写")
            }
            mapping = Upstream(branch: branch, remote: remote, source: branch,
                               tracking: "refs/remotes/" + remote + "/" + branch.dropFirst(11), address: url)
        } else { mapping = try await upstream() }
        let address = try await git(["remote", "get-url", "--push", "--all", mapping.remote])
        let pushURLs = try await gitConfigAll("remote.\(mapping.remote).pushurl")
        let mirror = try await git(["config", "--type=bool", "--default=false", "remote.\(mapping.remote).mirror"])
        let pushRefspecs = try await gitConfigAll("remote.\(mapping.remote).push")
        guard Self.allowed(address), address.hasPrefix("ssh://") || address.hasPrefix("/") || Self.isSCPSSHAddress(address),
              pushURLs.count <= 1,
              mirror == "false", pushRefspecs.isEmpty,
              pushURLs.isEmpty ? address == mapping.address : pushURLs.first == address else {
            throw RepositoryIssue("需要支持指定接收进程的唯一托管 SSH 写端，禁止镜像与隐式映射")
        }
        let ref = tag.map { "refs/tags/" + $0 } ?? mapping.source
        let local = tag == nil ? mapping.branch : ref
        _ = try await git(["check-ref-format", local])
        let source = try await git(["show-ref", "--verify", "--hash", local])
        guard await confirm("只读查询实际写端，尚未批准推送\n\(address)\n\(ref)\n\(local) · \(source)") else { return "取消查询" }
        let old = try await remoteValue(address, ref)
        if firstRemote != nil && old != nil { throw RepositoryIssue("写端已存在同名分支，请抓取后比较并设置跟踪") }
        if old == source { return "目标已达，无需写入" }
        if let old {
            guard tag == nil, try await git(["rev-parse", "--is-shallow-repository"]) == "false" else {
                throw RepositoryIssue("不能覆盖标签或使用浅历史推送")
            }
            _ = try await git(["merge-base", "--is-ancestor", old, source])
        }
        let attempt = RepositoryTransfer(id: UUID(), endpoint: address, destination: ref, expected: old, source: source)
        guard await confirm("\(root)\n\(local)\n\(attempt.description)\n仅适用于允许指定 git receive-pack 的受控 SSH 主机。") else { return "取消推送" }
        guard try await remoteValue(address, ref) == old,
              try await git(["remote", "get-url", "--push", "--all", mapping.remote]) == address,
              try await snapshot() == initial, !Task.isCancelled else { throw RepositoryIssue("批准后输入或写端已变化") }
        try writeJournalData(try JSONEncoder().encode(attempt), fileName: file.lastPathComponent, inBase: base, allowOverwrite: false)
        let responseResult: ShellResult
        do {
            responseResult = try await IsolatedGitTransport.runDetailed(endpoint: address, arguments: attempt.arguments, source: self)
        } catch {
            throw RepositoryIssue("推送结果待核对，请使用「核对写端」，禁止重发")
        }
        if responseResult.succeeded, responseResult.isValidUTF8, !Task.isCancelled,
           responseResult.stdout.split(separator: "\n").contains(where: {
               ($0.hasPrefix(" \t") || $0.hasPrefix("*\t")) && $0.contains(":\(ref)\t")
           }) {
            try renameJournalFile(from: file.lastPathComponent, to: attempt.id.uuidString + ".confirmed", inBase: base)
            return "写端已确认\n" + attempt.description
        }
        if !Task.isCancelled, Self.isExplicitRemoteRejection(responseResult, ref: ref) {
            try? renameJournalFile(from: file.lastPathComponent, to: attempt.id.uuidString + ".rejected", inBase: base)
            throw RepositoryIssue("写端明确拒绝本次推送（旧值已变化或非快进），本地提交已保留，请刷新后重新预览")
        }
        throw RepositoryIssue("推送结果待核对，请使用「核对写端」，禁止重发")
    }
}
