import Foundation
import CryptoKit

/// 对封闭的单编译单元建立输入证据。结果仅对本次对象文件有效，不能当作整个归档的证明。
nonisolated struct FrozenCompileInputs {
    let root: URL
    let output: URL
    let cache: URL
    let manifest: [String: String]
    let monitor: ArchiveInputMonitor

    /// 工作目录必须独立于源目录。生成输入须在冻结前完成，不接受链接、脚本及未声明文件。
    /// - Parameters:
    ///   - source: 受控的预处理完成目录。
    ///   - destination: 本次编译独占的空目录。
    ///   - approved: 用户审核的相对文件清单。
    ///   - limit: 内核监测上限。
    /// - Throws: 覆盖或隔离不足时拒绝签发证据。
    init(source: URL, destination: URL, approved: Set<String>, limit: Int = 1024) throws {
        let fm = FileManager.default
        let origin = source.resolvingSymlinksInPath()
        let workspace = destination.resolvingSymlinksInPath()
        guard !workspace.path.hasPrefix(origin.path + "/"), workspace != origin,
              !fm.fileExists(atPath: workspace.path), !approved.isEmpty,
              try Set(fm.contentsOfDirectory(atPath: origin.path)) == approved else { throw RepositoryIssue("输入范围或输出位置未获批准") }
        root = workspace.appendingPathComponent("frozen")
        output = workspace.appendingPathComponent("output")
        cache = workspace.appendingPathComponent("cache")
        try fm.createDirectory(at: workspace, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var initialized = false
        defer {
            if !initialized {
                DeliveryWorkspace.removeReadOnlyTree(at: workspace)
            }
        }
        for directory in [root, output, cache] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        let sourceMonitor = ArchiveInputMonitor(root: origin.path, limit: limit)
        var hashes = [String: String]()
        for name in approved.sorted() {
            let file = origin.appendingPathComponent(name)
            guard name.range(of: #"^[a-zA-Z0-9_][a-zA-Z0-9_.-]*\.(c|h)$"#, options: .regularExpression) != nil,
                  try fm.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType == .typeRegular else {
                throw RepositoryIssue("未授权的输入类型或链接")
            }
            let bytes = try Data(contentsOf: file)
            let copy = root.appendingPathComponent(name)
            try bytes.write(to: copy, options: .withoutOverwriting)
            try fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: copy.path)
            hashes[name] = Data(SHA256.hash(data: bytes)).base64EncodedString()
        }
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        manifest = hashes
        monitor = ArchiveInputMonitor(root: root.path, limit: limit)
        guard sourceMonitor.complete, !sourceMonitor.changed(), try Set(fm.contentsOfDirectory(atPath: origin.path)) == approved else {
            throw RepositoryIssue("冻结期间输入已变化或监测不完整")
        }
        try validate()
        initialized = true
    }

    func cleanup() {
        DeliveryWorkspace.removeReadOnlyTree(at: root.deletingLastPathComponent())
    }

    func validate() throws {
        guard monitor.complete, !monitor.changed(), monitor.complete,
              try Set(FileManager.default.contentsOfDirectory(atPath: root.path)) == Set(manifest.keys) else {
            throw RepositoryIssue("冻结目录已变化或事件采集不完整")
        }
        for (name, digest) in manifest {
            let data = try Data(contentsOf: root.appendingPathComponent(name))
            guard Data(SHA256.hash(data: data)).base64EncodedString() == digest else { throw RepositoryIssue("输入内容不匹配") }
        }
    }

    /// 依赖清单来自本次全新编译，不从历史缓存或源码扫描推断。
    /// - Parameter file: 本轮生成的 Make 依赖清单。
    /// - Returns: 经过比对的读取文件集合。
    /// - Throws: 缺项、外部读取、未知转义或输入漂移时不认可。
    func verify(_ file: URL) throws -> Set<String> {
        guard file.deletingLastPathComponent().standardizedFileURL.path == output.standardizedFileURL.path else {
            throw RepositoryIssue("依赖清单未由本轮输出目录提供")
        }
        let data = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "\\\n", with: " ")
        let parts = data.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, parts[0] == "unit.o" else { throw RepositoryIssue("编译目标不匹配") }
        let paths = Set(parts[1].split(whereSeparator: \.isWhitespace).map(String.init))
        guard paths == Set(manifest.keys), FileManager.default.fileExists(atPath: output.appendingPathComponent("unit.o").path) else {
            throw RepositoryIssue("读取清单与冻结清单不一致")
        }
        try validate()
        return paths
    }
}
