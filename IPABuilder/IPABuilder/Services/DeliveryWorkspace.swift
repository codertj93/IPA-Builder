import Foundation
import Darwin

/// 每轮单独复制工程。副本是防止复用旧产物的边界，不足以证明脚本没有访问宿主环境。
nonisolated struct DeliveryWorkspace {
    let source: URL
    let frozen: URL
    let generated: URL
    let derived: URL
    let packages: URL
    let originalDigest: String
    let frozenDigest: String
    let monitor: ArchiveInputMonitor
    let hasGenerators: Bool

    /// - Parameters:
    ///   - root: 本次审核覆盖的本地工程根目录。
    ///   - directory: 不得预先存在的本轮私有目录。
    /// - Throws: 拒绝外链、特殊文件、已有缓存、源副本不一致和输出回流。
    init(root: URL, directory: URL) throws {
        let fm = FileManager.default
        let origin = root.resolvingSymlinksInPath()
        let work = directory.resolvingSymlinksInPath()
        guard origin.path != "/", work.path != origin.path, !work.path.hasPrefix(origin.path + "/"),
              !fm.fileExists(atPath: work.path) else { throw RepositoryIssue("请将本轮输出放在工程之外的全新目录") }
        let digest = try RepositorySession.digest(origin.path)
        let copy = work.appendingPathComponent("input").appendingPathComponent(origin.lastPathComponent)
        let output = work.appendingPathComponent("generated")
        let dd = work.appendingPathComponent("DerivedData")
        let dependencies = work.appendingPathComponent("SourcePackages")
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var initialized = false
        defer {
            if !initialized {
                Self.removeReadOnlyTree(at: work)
            }
        }
        for folder in [copy.deletingLastPathComponent(), output, dd, dependencies] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        var generators = false
        var files = [(URL, mode_t)]()
        func duplicate(_ from: URL, _ to: URL) throws {
            try Task.checkCancellation()
            let attributes = try fm.attributesOfItem(atPath: from.path)
            guard let mode = attributes[.posixPermissions] as? NSNumber else { throw RepositoryIssue("无法验证源文件权限") }
            switch attributes[.type] as? FileAttributeType {
            case .typeDirectory:
                try fm.createDirectory(at: to, withIntermediateDirectories: false)
                for name in try fm.contentsOfDirectory(atPath: from.path) where name != ".git" {
                    try duplicate(from.appendingPathComponent(name), to.appendingPathComponent(name))
                }
                try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: to.path)
            case .typeRegular:
                try fm.copyItem(at: from, to: to)
                guard try fm.attributesOfItem(atPath: to.path)[.type] as? FileAttributeType == .typeRegular else {
                    throw RepositoryIssue("复制时文件类型变化，请重新预检")
                }
                files.append((to, mode.uint16Value & 0o555))
                if ["project.pbxproj", "project.xcproj", "Package.swift", "contents.xcworkspacedata"].contains(to.lastPathComponent) {
                    let text = try String(contentsOf: to, encoding: .utf8)
                    generators = generators || ["PBXShellScriptBuildPhase", "BuildToolPlugin", ".plugin(", "XCSwiftPackageProductDependency", "XCRemoteSwiftPackageReference"].contains(where: text.contains)
                }
            default: throw RepositoryIssue("冻结范围包含链接或特殊文件，请先将依赖实体化到工程内，再重新预检")
            }
        }
        try duplicate(origin, copy)
        guard try RepositorySession.digest(copy.path) == digest, try RepositorySession.digest(origin.path) == digest else {
            throw RepositoryIssue("复制期间来源变化，请重新预检")
        }
        for (file, mode) in files {
            let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard descriptor >= 0 else { throw RepositoryIssue("无法锁定输入副本") }
            defer { close(descriptor) }
            guard fchmod(descriptor, mode) == 0 else { throw RepositoryIssue("无法将输入副本设为只读") }
        }
        source = origin
        frozen = copy
        generated = output
        derived = dd
        packages = dependencies
        originalDigest = digest
        hasGenerators = generators
        monitor = ArchiveInputMonitor(root: copy.path)
        frozenDigest = try RepositorySession.digest(copy.path, excludeGit: false)
        initialized = true
    }

    /// 递归清理含只读目录/文件的隔离副本树：删除前仅对真实目录（拒跟随软链）恢复 0700 权限，避免 POSIX unlink 因 EACCES 静默残留临时副本。
    static func removeReadOnlyTree(at rootURL: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: rootURL.path) else { return }
        func makeWritableDirectories(_ url: URL) {
            guard let vals = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]),
                  vals.isSymbolicLink == false, vals.isDirectory == true else { return }
            _ = Darwin.chmod(url.path, 0o700)
            if let children = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey]) {
                for child in children {
                    makeWritableDirectories(child)
                }
            }
        }
        makeWritableDirectories(rootURL)
        try? fm.removeItem(at: rootURL)
    }

    /// - Parameter path: 原工程的容器或工作目录。
    /// - Returns: 位于副本中的对应路径。
    /// - Throws: 外部绝对位置、缺失输入不可回退到原目录。
    func mapped(_ path: String) throws -> String {
        let value = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard value == source.path || value.hasPrefix(source.path + "/") else { throw RepositoryIssue("工程容器位于冻结范围之外，请调整工程根目录") }
        let destination = frozen.path + value.dropFirst(source.path.count)
        guard FileManager.default.fileExists(atPath: destination) else { throw RepositoryIssue("输入副本缺少工程容器，请重新扫描") }
        return destination
    }

    var arguments: [String] {
        ["-derivedDataPath", derived.path, "-clonedSourcePackagesDirPath", packages.path,
         "-disableAutomaticPackageResolution", "-onlyUsePackageVersionsFromResolvedFile", "-disablePackageRepositoryCache",
         "ENABLE_USER_SCRIPT_SANDBOXING=YES", "LD_GENERATE_MAP_FILE=YES",
         "OBJROOT=" + generated.appendingPathComponent("Objects").path,
         "SYMROOT=" + generated.appendingPathComponent("Products").path,
         "SHARED_PRECOMPS_DIR=" + generated.appendingPathComponent("Precompiled").path,
         "CLANG_MODULE_CACHE_PATH=" + generated.appendingPathComponent("Modules").path,
         "SWIFT_MODULE_CACHE_PATH=" + generated.appendingPathComponent("SwiftModules").path]
    }

    func changed() throws -> Bool {
        let sourceDigest = try RepositorySession.digest(source.path)
        let snapshot = try RepositorySession.digest(frozen.path, excludeGit: false)
        return monitor.changed() || sourceDigest != originalDigest || snapshot != frozenDigest
    }

    /// 只登记实际存在的文件，不从命令成功推出读取范围完整。
    /// - Returns: 本轮编译、链接与资源处理的可审计清单摘要。
    /// - Throws: 不可读、链接或扫描失败时，保留未知。
    func receipts() throws -> [String: String] {
        var results = [String: [String]]()
        func visit(_ dir: URL) throws {
            for url in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                try Task.checkCancellation()
                let type = try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
                if type == .typeDirectory { try visit(url); continue }
                let category: String
                switch url.pathExtension {
                case "d", "swiftdeps": category = "编译依赖"
                case "LinkFileList", "map": category = "链接清单"
                case "car", "storyboardc", "nib", "strings", "mom", "png": category = "生成资源"
                default: continue
                }
                guard type == .typeRegular else { throw RepositoryIssue("构建证据为外部链接") }
                let digest = try RepositorySession.digest(url.path, excludeGit: false)
                results[category, default: []].append(String(url.path.dropFirst(generated.deletingLastPathComponent().path.count)) + "\0" + digest)
            }
        }
        try visit(generated)
        try visit(derived)
        return try results.mapValues { try DeliveryState.fingerprint($0.sorted()) }
    }
}
