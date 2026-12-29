import Foundation

/// 只有本机从干净起点启动的序列才允许中止。
nonisolated struct ConflictOrigin: Codable {
    let directory: String
    let branch: String
    let head: String
    let target: String
    let merge: Bool
    let initialTree: String
    let initialIndex: String
    var generation: String?

    /// 同一提交可重复合并，必须确认仍是本次 Git 新建的序列文件。
    func currentGeneration() throws -> String {
        let path = directory + (merge ? "/MERGE_HEAD" : "/REVERT_HEAD")
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw RepositoryIssue("没有可确认的序列文件")
        }
        return "\(info.st_dev)/\(info.st_ino)/\(info.st_birthtimespec.tv_sec)/\(info.st_birthtimespec.tv_nsec)"
    }
}

extension RepositorySession {
    nonisolated func conflictOrigin(target: String, merge: Bool) async throws -> ConflictOrigin {
        let tree = try Self.digest(root)
        return try await ConflictOrigin(directory: directory, branch: git(["symbolic-ref", "HEAD"]),
            head: git(["rev-parse", "HEAD"]), target: target, merge: merge, initialTree: tree,
            initialIndex: git(["write-tree"]))
    }

    /// 中止前保留用户新增的编辑、冲突阶段、未跟踪和忽略项。任何备份或复验失败均保留原状。
    /// - Parameters:
    ///   - base: 应用私有恢复目录。
    ///   - confirm: 分别确认创建副本与中止序列。
    /// - Returns: 不自动删除的恢复目录。
    /// - Throws: 未知起点、并发修改或恢复不完整时停止。
    nonisolated func abortConflict(_ base: URL, confirm: @MainActor @Sendable (String) -> Bool) async throws -> String {
        let marker = try journal(base, category: "sequence" + directory)
        let origin = try JSONDecoder().decode(ConflictOrigin.self, from: Data(contentsOf: marker))
        let operation = origin.merge ? "MERGE_HEAD" : "REVERT_HEAD"
        func verify() async throws {
            guard origin.directory == directory, try origin.currentGeneration() == origin.generation, try await git(["symbolic-ref", "HEAD"]) == origin.branch,
                  try await git(["rev-parse", "HEAD"]) == origin.head,
                  try await git(["rev-parse", "--verify", operation]) == origin.target,
                  !FileManager.default.fileExists(atPath: directory + "/MERGE_AUTOSTASH") else {
                throw RepositoryIssue("序列起点或目标不符，保留现场")
            }
        }
        try await verify()
        let before = try await snapshot()
        let status = try await git(["status", "--short", "--ignored", "--untracked-files=all"])
        let stages = try await git(["ls-files", "-u"])
        let summary = "\(root)\n\(operation) → \(origin.head)\n\(status)\n\(stages)"
        guard await confirm(summary + "\n先备份全部现场，包括忽略项和索引。") else { return "保留现场" }
        let fm = FileManager.default
        let copy = marker.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        let source = URL(fileURLWithPath: root)
        let work = copy.appendingPathComponent(source.lastPathComponent)
        try fm.createDirectory(at: copy, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let attributes = try fm.attributesOfItem(atPath: source.path)
        guard let mode = attributes[.posixPermissions] as? NSNumber else { throw RepositoryIssue("无法读取起点权限") }
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: mode])
        for entry in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) where entry.lastPathComponent != ".git" {
            try fm.copyItem(at: entry, to: work.appendingPathComponent(entry.lastPathComponent))
        }
        let metadata = copy.appendingPathComponent("Git-" + UUID().uuidString)
        try fm.createDirectory(at: metadata, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let shared = try await git(["rev-parse", "--shared-index-path"])
        var files = ["index", operation, "MERGE_MSG", "MERGE_MODE", "ORIG_HEAD"]
        if !shared.isEmpty {
            let path = URL(fileURLWithPath: shared, relativeTo: URL(fileURLWithPath: root, isDirectory: true)).standardizedFileURL
            guard path.deletingLastPathComponent().path == directory, path.lastPathComponent.hasPrefix("sharedindex."),
                  fm.fileExists(atPath: path.path) else { throw RepositoryIssue("共享索引位置异常，保留现场") }
            files.append(path.lastPathComponent)
        }
        for name in files {
            let file = URL(fileURLWithPath: directory).appendingPathComponent(name)
            if !fm.fileExists(atPath: file.path), name != "index", name != operation, !name.hasPrefix("sharedindex.") { continue }
            let saved = metadata.appendingPathComponent(name)
            try fm.copyItem(at: file, to: saved)
            guard fm.contentsEqual(atPath: file.path, andPath: saved.path) else { throw RepositoryIssue("索引或序列备份失败") }
        }
        guard try Self.digest(work.path) == Self.digest(root), try await snapshot() == before else { throw RepositoryIssue("备份期间发生修改，保留现场") }
        guard await confirm(summary + "\n已校验副本 \(copy.path)\n确认中止并保留副本？") else { return "已保留副本 \(copy.path)" }
        try await verify()
        guard try await snapshot() == before else { throw RepositoryIssue("备份后输入变化，已拒绝中止") }
        _ = try await git([origin.merge ? "merge" : "revert", "--abort"])
        guard try await git(["rev-parse", "HEAD"]) == origin.head,
              try await git(["symbolic-ref", "HEAD"]) == origin.branch,
              try await git(["write-tree"]) == origin.initialIndex,
              try await git(["diff", "--name-only", "--no-ext-diff", "--no-textconv"]).isEmpty else {
            throw RepositoryIssue("中止结果需人工核对，现场副本 \(copy.path)")
        }
        guard try Self.digest(root) == origin.initialTree else {
            throw RepositoryIssue("已中止，工作树含起点以外的变化，请保留并核对副本：\(copy.path)")
        }
        try fm.removeItem(at: marker)
        return "已核对起点及索引，新增内容请从副本恢复：\(copy.path)"
    }
}
