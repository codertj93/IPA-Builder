import Foundation

/// 传输不继承仓库、系统或用户的 URL 重写。私有裸仓只通过只读对象目录访问已批准提交。
nonisolated enum IsolatedGitTransport {
    static func runDetailed(endpoint: String, arguments: [String], source: RepositorySession? = nil) async throws -> ShellResult {
        guard RepositorySession.allowed(endpoint), !endpoint.contains(where: \.isWhitespace),
              !endpoint.contains("\0") else { throw RepositoryIssue("传输地址无效") }
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: base) }
        let isolated = base.appendingPathComponent("transport.git")
        let env = ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_SYSTEM": "/dev/null",
                   "GIT_CEILING_DIRECTORIES": base.path, "GIT_NO_REPLACE_OBJECTS": "1", "GIT_NO_LAZY_FETCH": "1",
                   "GIT_ASKPASS": "/usr/bin/false", "GIT_SSH_COMMAND": "/usr/bin/ssh -oBatchMode=yes -oStrictHostKeyChecking=yes"]
        let format = try await source?.git(["rev-parse", "--show-object-format"]) ?? "sha1"
        guard ["sha1", "sha256"].contains(format) else { throw RepositoryIssue("未知对象格式") }
        let setup = await ShellRunner.inspect(executable: "/usr/bin/git", arguments: ["-C", base.path, "init", "--bare", "--template=", "--object-format=" + format, isolated.path], extraEnv: env, timeout: .seconds(10))
        guard setup.succeeded else { throw RepositoryIssue("无法隔离传输配置") }
        if let source {
            let hooks = try await source.git(["rev-parse", "--path-format=absolute", "--git-path", "hooks/pre-push"])
            guard !fm.isExecutableFile(atPath: hooks) else { throw RepositoryIssue("存在推送钩子，不能在隔离环境跳过团队检查") }
            let objects = try await source.git(["rev-parse", "--path-format=absolute", "--git-path", "objects"])
            guard objects.hasPrefix("/"), !objects.contains("\n") else { throw RepositoryIssue("对象目录不明确") }
            let info = isolated.appendingPathComponent("objects/info")
            try fm.createDirectory(at: info, withIntermediateDirectories: true)
            try Data((objects + "\n").utf8).write(to: info.appendingPathComponent("alternates"), options: .withoutOverwriting)
        }
        try Task.checkCancellation()
        return await ShellRunner.inspect(executable: "/usr/bin/git", arguments: ["-C", isolated.path, "-c", "http.followRedirects=false"] + arguments, extraEnv: env, timeout: .seconds(source == nil ? 15 : 90))
    }

    static func run(endpoint: String, arguments: [String], source: RepositorySession? = nil) async throws -> String {
        let result = try await runDetailed(endpoint: endpoint, arguments: arguments, source: source)
        guard result.succeeded, result.isValidUTF8, !Task.isCancelled else { throw RepositoryIssue("写端请求未确认") }
        return result.stdout.hasSuffix("\n") ? String(result.stdout.dropLast()) : result.stdout
    }
}
