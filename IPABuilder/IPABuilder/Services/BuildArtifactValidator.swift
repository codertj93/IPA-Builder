import Foundation

/// 产物身份来自包内清单，不能由文件名或当前工程反推。
nonisolated struct BuildArtifactIdentity: Decodable, Equatable, Sendable {
    let identifier: String
    let version: String
    let build: String

    enum CodingKeys: String, CodingKey {
        case identifier = "CFBundleIdentifier"
        case version = "CFBundleShortVersionString"
        case build = "CFBundleVersion"
    }
}

/// 校验失败时保留可诊断的原因，不允许继续交付。
nonisolated enum ArtifactValidationError: LocalizedError {
    case malformed, ambiguous, mismatch(BuildArtifactIdentity, BuildArtifactIdentity), extensions, timedOut
    var errorDescription: String? {
        switch self {
        case .malformed: "安装包损坏、文件缺失或无法读取主应用信息。"
        case .ambiguous: "导出目录必须包含一个可识别的 IPA，请检查导出配置。"
        case .mismatch(let expected, let actual):
            "预期 \(expected.identifier) \(expected.version) (\(expected.build))，实际 \(actual.identifier) \(actual.version) (\(actual.build))。已停止交付。"
        case .extensions: "嵌入扩展与预期配置不一致，请重新扫描并检查扩展签名。"
        case .timedOut: "校验安装包超时，请检查磁盘和文件状态。"
        }
    }
}

/// 校验只从 ZIP 标准输出读取清单，不将不可信的内部路径解压到磁盘。
nonisolated enum BuildArtifactValidator {
    /// - Parameter directory: Xcode 导出目录。
    /// - Returns: 唯一的普通 IPA 文件。
    /// - Throws: 多候选、符号链接或目录不可读。
    static func uniqueIPA(in directory: URL) throws -> URL {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "ipa" }
        guard files.count == 1, let file = files.first else { throw ArtifactValidationError.ambiguous }
        _ = try size(of: file)
        return file
    }

    static func size(of file: URL) throws -> Int64 {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0 else { throw ArtifactValidationError.malformed }
        return Int64(size)
    }

    static func identity(in app: URL) throws -> BuildArtifactIdentity {
        let file = app.appendingPathComponent("Info.plist")
        guard try size(of: file) <= 4_194_304 else { throw ArtifactValidationError.malformed }
        return try PropertyListDecoder().decode(BuildArtifactIdentity.self, from: Data(contentsOf: file))
    }

    /// - Parameters:
    ///   - file: 待交付的本地文件。
    ///   - expected: 已核对的归档标识及版本。
    ///   - expectedExtensions: 归档中的扩展标识，旧记录缺失时只核对归属。
    ///   - cancellation: 当前构建的取消令牌。
    /// - Returns: 验证通过后的文件大小。
    /// - Throws: 清单、压缩数据、文件身份或执行状态异常。
    static func validate(_ file: URL, expected: BuildArtifactIdentity, expectedExtensions: Set<String>? = nil, cancellation: ProcessCancellationBox) async throws -> Int64 {
        let bytes = try size(of: file)
        let listing = try await extract(["-Z1", file.path], cancellation: cancellation, limit: 16_777_216)
        let entries = String(decoding: listing, as: UTF8.self).split(separator: "\n")
        var apps = Set<Substring>()
        var extensionRoots = Set<Substring>()
        for entry in entries {
            let parts = entry.split(separator: "/")
            guard !entry.hasPrefix("/"), !parts.contains(".."), !parts.contains("."), !entry.contains("\\") else {
                throw ArtifactValidationError.malformed
            }
            guard parts.count >= 2, parts[0] == "Payload", parts[1].hasSuffix(".app") else { continue }
            apps.insert(parts[1])
            if parts.count >= 4, parts[2] == "PlugIns", parts[3].hasSuffix(".appex") {
                extensionRoots.insert(parts[3])
            }
        }
        guard apps.count == 1 else { throw ArtifactValidationError.malformed }
        let manifests = entries.filter {
            $0.hasPrefix("Payload/") && $0.hasSuffix(".app/Info.plist") && $0.split(separator: "/").count == 3
        }
        guard manifests.count == 1, let manifest = manifests.first,
              !manifest.contains(where: { "*?[]\\".contains($0) }) else { throw ArtifactValidationError.malformed }
        let data = try await extract(["-p", file.path, String(manifest)], cancellation: cancellation, limit: 4_194_304)
        let actual = try PropertyListDecoder().decode(BuildArtifactIdentity.self, from: data)
        guard !actual.identifier.isEmpty, !actual.build.isEmpty, !actual.version.isEmpty else { throw ArtifactValidationError.malformed }
        guard actual == expected else { throw ArtifactValidationError.mismatch(expected, actual) }
        let root = String(manifest.dropLast("Info.plist".count))
        let executable = try PropertyListDecoder().decode(Executable.self, from: data).CFBundleExecutable
        guard !executable.isEmpty, !executable.contains("/"), executable != ".", executable != "..",
              entries.filter({ $0 == root + executable }).count == 1 else { throw ArtifactValidationError.malformed }
        let plugins = entries.filter {
            $0.hasPrefix(root + "PlugIns/") && $0.hasSuffix(".appex/Info.plist") && $0.split(separator: "/").count == 5
        }
        guard plugins.count == extensionRoots.count else { throw ArtifactValidationError.extensions }
        if let expectedExtensions, plugins.count != expectedExtensions.count { throw ArtifactValidationError.extensions }
        var identifiers = Set<String>()
        for path in plugins {
            guard !path.contains(where: { "*?[]\\".contains($0) }) else { throw ArtifactValidationError.malformed }
            let plist = try await extract(["-p", file.path, String(path)], cancellation: cancellation, limit: 4_194_304)
            let plugin = try PropertyListDecoder().decode(BuildArtifactIdentity.self, from: plist)
            guard plugin.identifier.hasPrefix(expected.identifier + "."), identifiers.insert(plugin.identifier).inserted else {
                throw ArtifactValidationError.extensions
            }
        }
        if let expectedExtensions, identifiers != expectedExtensions { throw ArtifactValidationError.extensions }
        _ = try await extract(["-tqq", file.path], cancellation: cancellation, limit: 65_536)
        return bytes
    }

    /// 可执行文件名只用于核对 ZIP 条目，禁止作为本地路径执行。
    private struct Executable: Decodable {
        let CFBundleExecutable: String
    }

    /// 二进制 plist 不能经过 UTF-8 转码。使用受限临时文件，避免管道写满阻塞子进程。
    /// - Parameters:
    ///   - arguments: 仅由本服务生成的解压参数。
    ///   - cancellation: 构建取消令牌。
    ///   - limit: 最大允许输出字节数。
    /// - Returns: 原始标准输出。
    /// - Throws: 取消、超时、超限或进程失败。
    private static func extract(_ arguments: [String], cancellation: ProcessCancellationBox, limit: Int) async throws -> Data {
        guard !cancellation.isCancelled else { throw CancellationError() }
        guard let file = tmpfile() else { throw ArtifactValidationError.malformed }
        defer { fclose(file) }
        let output = FileHandle(fileDescriptor: fileno(file), closeOnDealloc: false)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardOutput = output
        try process.run()
        cancellation.attach(process)
        defer {
            cancellation.detach()
            if process.isRunning { ProcessCancellationBox.stop(process) }
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(120))
        while process.isRunning {
            guard !cancellation.isCancelled else { throw CancellationError() }
            guard ContinuousClock.now < deadline else { throw ArtifactValidationError.timedOut }
            guard try output.offset() <= UInt64(limit) else { throw ArtifactValidationError.malformed }
            try await Task.sleep(for: .milliseconds(15))
        }
        guard !cancellation.isCancelled else { throw CancellationError() }
        guard process.terminationStatus == 0 else { throw ArtifactValidationError.malformed }
        try output.seek(toOffset: 0)
        let data = try output.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw ArtifactValidationError.malformed }
        return data
    }
}

/// 同卷暂存可保证磁盘不足或复制失败时不破坏用户已有的文件。
nonisolated enum ManagedArtifactExport {
    /// 目标卷离线时，系统复制错误可能把源文件误报为缺失。
    enum ExportError: LocalizedError {
        case destinationUnavailable

        var errorDescription: String? {
            "保存目录不可用，请重新连接磁盘或选择其他目录后重试。"
        }
    }

    /// 在目标卷使用排他重命名，避免检查文件与提交之间有其他任务抢占同一路径。
    /// - Parameters:
    ///   - staged: 校验通过的暂存文件。
    ///   - directory: 工程独占的产物目录。
    ///   - name: 命名模板生成的单个文件名。
    /// - Returns: 已提交的实际路径。
    /// - Throws: 路径不合法、目标不可写或无法分配唯一文件名。
    static func commit(_ staged: URL, in directory: URL, name: String) throws -> URL {
        guard !name.contains("/"), !name.utf8.contains(0), name.lowercased().hasSuffix(".ipa") else {
            throw ArtifactValidationError.malformed
        }
        let stem = name.dropLast(4)
        for index in 1...1000 {
            let suffix = index == 1 ? "" : "_\(index == 1000 ? UUID().uuidString : String(index))"
            let destination = directory.appendingPathComponent("\(stem)\(suffix).ipa")
            if FileManager.default.fileExists(atPath: directory.appendingPathComponent("\(stem)\(suffix).dSYM.zip").path) { continue }
            if renamex_np(staged.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return destination }
            let code = errno
            if code != EEXIST { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        }
        throw POSIXError(.EEXIST)
    }


    /// - Parameters:
    ///   - source: 应用保存的原件。
    ///   - destination: 已由保存面板确认的路径。
    /// - Throws: 原件无效、目标是目录或复制与原子替换失败。
    static func copy(from source: URL, to destination: URL, expected: String? = nil) throws {
        let fm = FileManager.default
        let size = try BuildArtifactValidator.size(of: source)
        guard source.resolvingSymlinksInPath() != destination.resolvingSymlinksInPath() else { return }
        let directory = destination.deletingLastPathComponent()
        do {
            try copyAndReplace(source, size: size, destination: destination, directory: directory, expected: expected)
        } catch {
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw ExportError.destinationUnavailable
            }
            throw error
        }
    }

    /// 在同一卷内完成替换，避免跨卷复制中断时破坏已有文件。
    /// - Parameters:
    ///   - source: 已检查的原件。
    ///   - size: 原件字节数。
    ///   - destination: 用户选定的保存路径。
    ///   - directory: 保存路径的父目录。
    /// - Throws: 暂存、校验或替换失败时的错误。
    private static func copyAndReplace(_ source: URL, size: Int64, destination: URL, directory: URL, expected: String?) throws {
        let fm = FileManager.default
        let temporary = directory.appendingPathComponent(".\(UUID().uuidString).partial")
        defer { try? fm.removeItem(at: temporary) }
        try fm.copyItem(at: source, to: temporary)
        guard try BuildArtifactValidator.size(of: temporary) == size else { throw ArtifactValidationError.malformed }
        if let expected, try RepositorySession.digest(temporary.path, excludeGit: false) != expected {
            throw RepositoryIssue("产物已替换，目标文件未改动")
        }
        if fm.fileExists(atPath: destination.path) {
            let attributes = try destination.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else { throw ArtifactValidationError.malformed }
            _ = try fm.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try fm.moveItem(at: temporary, to: destination)
        }
    }
}


/// 上传使用私有只读副本，校验原件摘要时保留其原始权限，之后单独绑定副本摘要。
nonisolated struct FrozenDeliveryFile: Sendable {
    let url: URL
    let digest: String

    /// - Parameters:
    ///   - source: 历史记录所指文件。
    ///   - destination: 本次尝试独占的副本路径。
    ///   - expected: 产物生成时的摘要，旧记录没有该字段。
    /// - Throws: 来源失配、链接或目录已存在时停止。
    init(source: String, destination: URL, expected: String?) throws {
        let fm = FileManager.default
        let original = URL(fileURLWithPath: source)
        guard try fm.attributesOfItem(atPath: source)[.type] as? FileAttributeType == .typeRegular else {
            throw RepositoryIssue("产物类型无效")
        }
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try fm.copyItem(at: original, to: destination)
        guard try fm.attributesOfItem(atPath: destination.path)[.type] as? FileAttributeType == .typeRegular else { throw RepositoryIssue("副本不是普通文件") }
        let captured = try RepositorySession.digest(destination.path, excludeGit: false)
        guard expected == nil || expected == captured, try RepositorySession.digest(source, excludeGit: false) == captured else {
            throw RepositoryIssue("原件已替换或复制期间发生变化")
        }
        try fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: destination.path)
        url = destination
        digest = try RepositorySession.digest(destination.path, excludeGit: false)
    }

    func unchanged() async -> Bool {
        await Task.detached(priority: .utility) { (try? RepositorySession.digest(url.path, excludeGit: false)) == digest }.value
    }
}
