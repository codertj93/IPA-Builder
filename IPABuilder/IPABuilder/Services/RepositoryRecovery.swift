import Foundation

extension RepositorySession {
    /// 仅允许普通文件的文本块，使用完整原始上下文，不能无损编码时回到整项操作。
    /// - Parameters:
    ///   - file: 仓库相对路径。
    ///   - index: 从一开始的块号。
    ///   - reverse: 是否撤回索引中的块。
    /// - Returns: 临时补丁的路径和预览内容。
    /// - Throws: 二进制、模式或路径变化、上下文不足时拒绝。
    nonisolated func patch(file: String, index: Int, reverse: Bool) async throws -> (URL, String) {
        let raw = try await git(["diff", "--no-ext-diff", "--no-textconv", "--no-color", "--no-renames", "--unified=3"]
            + (reverse ? ["--cached"] : []) + ["--", file])
        let parts = raw.components(separatedBy: "\n@@ ")
        guard index > 0, index < parts.count, parts[0].components(separatedBy: "\n").count == 4,
              !raw.contains("\ndiff --git "), !raw.contains("\r"), !raw.contains("\n\\ "),
              !parts[0].contains("/dev/null"), !raw.contains("Subproject commit") else {
            throw RepositoryIssue("块号无效或无法安全拆分，请使用整项操作")
        }
        let text = parts[0] + "\n@@ " + parts[index] + "\n"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        guard FileManager.default.createFile(atPath: url.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw RepositoryIssue("无法创建受限临时补丁")
        }
        return (url, text)
    }

    /// 备份工作树字节并检查权限与内容，撤销只从索引读取。
    /// - Parameter file: 已核准的单个跟踪文件。
    /// - Returns: 仓库外的受限恢复路径。
    /// - Throws: 目录跳转、符号链接、权限或内容变化均阻断。
    nonisolated func backup(_ file: String, base: URL) throws -> URL {
        let fm = FileManager.default
        let source = URL(fileURLWithPath: root).appendingPathComponent(file)
        guard source.resolvingSymlinksInPath().path == source.path,
              source.path.hasPrefix(root + "/"),
              try fm.attributesOfItem(atPath: source.path)[.type] as? FileAttributeType == .typeRegular else {
            throw RepositoryIssue("只允许备份工作树内的普通文件")
        }
        let directory = base.appendingPathComponent("Recovery").appendingPathComponent(UUID().uuidString)
        guard !directory.resolvingSymlinksInPath().path.hasPrefix(root + "/") else { throw RepositoryIssue("备份目录位于工作树内") }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let destination = directory.appendingPathComponent(source.lastPathComponent)
        try fm.copyItem(at: source, to: destination)
        guard try Self.digest(source.path) == Self.digest(destination.path) else { throw RepositoryIssue("恢复副本校验失败") }
        return destination
    }

    /// 只拒绝与将写入路径相交的忽略项，按文件系统可能的等价拼写比较。
    /// - Parameter target: 已冻结的目标提交。
    /// - Throws: 检测到目录、文件或链接碰撞时停止。
    nonisolated func checkCollisions(_ target: String) async throws {
        let raw = try await git(["ls-files", "-z", "--others", "--ignored", "--exclude-standard"])
        if raw.isEmpty { return }
        func normalized(_ path: Substring) -> String {
            String(path).precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        }
        let ignored = Set(raw.split(separator: "\0").map(normalized))
        var parents = Set<String>()
        func ancestors(_ path: String) -> [String] {
            path.indices.filter { path[$0] == "/" }.map { String(path[..<$0]) }
        }
        for name in ignored { parents.formUnion(ancestors(name)) }
        let changes = try await git(["diff", "--no-ext-diff", "--no-textconv", "--name-only", "-z", "--no-renames", "HEAD", target])
        for name in changes.split(separator: "\0").map(normalized) {
            if ignored.contains(name) || parents.contains(name) || ancestors(name).contains(where: ignored.contains) {
                throw RepositoryIssue("忽略文件可能被覆盖，请先移走冲突路径 \(name)")
            }
        }
    }
}
