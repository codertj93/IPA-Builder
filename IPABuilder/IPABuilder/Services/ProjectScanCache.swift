import Foundation
import CryptoKit

/// 双层内容摘要工程热扫描缓存：
/// - 将 `xcodebuild -list` 与 `xcodebuild -showBuildSettings` 分开缓存；
/// - 关键输入采用真实文件内容 SHA-256 摘要（绝不单靠 `mtime+size`），覆盖工程文件、工作区、共享 `.xcscheme`、递归 `.xcconfig` 链、Flutter/RN/Pods、全部 `Package.resolved`、生效 `DEVELOPER_DIR` 与 `xcodebuild -version`；
/// - `settings` 缓存键显式包含当前 `scheme` 与 `configuration`；
/// - 失败或超时结果严禁入缓存；切分支、拉取代码与深度重扫强制绕过；即使缓存命中，调用方仍会实时重读 `Info.plist` / `.entitlements` 等动态文件。
nonisolated final class ProjectScanCache: @unchecked Sendable {
    static let shared = ProjectScanCache()

    struct CachedXcodeListEntry: Sendable {
        let name: String?
        let schemes: [String]
        let configurations: [String]
        let targets: [String]
    }

    struct CachedBuildSettingsEntry: Sendable {
        let appTargetName: String
        let appSettings: [String: String]
        let extensionTargets: [AppExtensionTargetInfo]
    }

    private static let maxEntriesPerLayer = 64
    private static let maxSingleFileHashBytes = 16 * 1024 * 1024

    private let lock = NSLock()
    private var listCache: [String: CachedXcodeListEntry] = [:]
    private var listOrder: [String] = []
    private var settingsCache: [String: CachedBuildSettingsEntry] = [:]
    private var settingsOrder: [String] = []

    func clearAll() {
        lock.withLock {
            listCache.removeAll()
            listOrder.removeAll()
            settingsCache.removeAll()
            settingsOrder.removeAll()
        }
    }

    func cachedList(forDigest key: String) -> CachedXcodeListEntry? {
        lock.withLock {
            guard let hit = listCache[key] else { return nil }
            listOrder.removeAll { $0 == key }
            listOrder.append(key)
            return hit
        }
    }

    func storeList(_ entry: CachedXcodeListEntry, forDigest key: String) {
        // 严禁缓存空/失败结果
        guard !entry.schemes.isEmpty || !entry.targets.isEmpty || !entry.configurations.isEmpty else { return }
        lock.withLock {
            listCache[key] = entry
            listOrder.removeAll { $0 == key }
            listOrder.append(key)
            while listOrder.count > Self.maxEntriesPerLayer {
                let evicted = listOrder.removeFirst()
                listCache.removeValue(forKey: evicted)
            }
        }
    }

    func cachedSettings(forDigest key: String) -> CachedBuildSettingsEntry? {
        lock.withLock {
            guard let hit = settingsCache[key] else { return nil }
            settingsOrder.removeAll { $0 == key }
            settingsOrder.append(key)
            return hit
        }
    }

    func storeSettings(_ entry: CachedBuildSettingsEntry, forDigest key: String) {
        // 严禁缓存空/失败结果
        guard !entry.appSettings.isEmpty else { return }
        lock.withLock {
            settingsCache[key] = entry
            settingsOrder.removeAll { $0 == key }
            settingsOrder.append(key)
            while settingsOrder.count > Self.maxEntriesPerLayer {
                let evicted = settingsOrder.removeFirst()
                settingsCache.removeValue(forKey: evicted)
            }
        }
    }

    // MARK: - Content SHA-256 Digest Computation

    static func computeListDigest(
        projectPath: String?,
        workspacePath: String?,
        developerDir: String,
        xcodeVersionBanner: String
    ) -> String {
        var hasher = SHA256()
        updateString(&hasher, "layer:list")
        updateString(&hasher, "devdir:\(developerDir)")
        updateString(&hasher, "xcode:\(xcodeVersionBanner)")
        updateString(&hasher, "proj:\(projectPath ?? "")")
        updateString(&hasher, "ws:\(workspacePath ?? "")")

        var files: Set<String> = []
        if let proj = projectPath, !proj.isEmpty {
            let projURL = URL(fileURLWithPath: proj).standardizedFileURL
            files.insert(projURL.appendingPathComponent("project.pbxproj").path)
            files.insert(projURL.appendingPathComponent("project.xcproj").path)
            collectAllSchemes(inContainer: projURL, into: &files)
        }
        if let ws = workspacePath, !ws.isEmpty {
            let wsURL = URL(fileURLWithPath: ws).standardizedFileURL
            let wsDataURL = wsURL.appendingPathComponent("contents.xcworkspacedata")
            files.insert(wsDataURL.path)
            collectAllSchemes(inContainer: wsURL, into: &files)
            // Workspace 的 scheme 通常存放在其引用的 .xcodeproj（如 App.xcodeproj / Pods.xcodeproj）下，必须一并纳入指纹
            for referencedProj in discoverWorkspaceReferencedProjects(workspaceURL: wsURL) {
                files.insert(referencedProj.appendingPathComponent("project.pbxproj").path)
                files.insert(referencedProj.appendingPathComponent("project.xcproj").path)
                collectAllSchemes(inContainer: referencedProj, into: &files)
            }
        }

        hashFiles(sortedPaths: files.sorted(), into: &hasher)
        return hexDigest(hasher.finalize())
    }

    static func computeBuildSettingsDigest(
        repoRootPath: String,
        iosDirectory: String,
        projectPath: String?,
        workspacePath: String?,
        scheme: String,
        configuration: String,
        developerDir: String,
        xcodeVersionBanner: String
    ) -> String {
        var hasher = SHA256()
        updateString(&hasher, "layer:settings")
        updateString(&hasher, "scheme:\(scheme)")
        updateString(&hasher, "config:\(configuration)")
        updateString(&hasher, "devdir:\(developerDir)")
        updateString(&hasher, "xcode:\(xcodeVersionBanner)")
        updateString(&hasher, "proj:\(projectPath ?? "")")
        updateString(&hasher, "ws:\(workspacePath ?? "")")

        let fm = FileManager.default
        var files: Set<String> = []
        let repoURL = URL(fileURLWithPath: repoRootPath).standardizedFileURL
        let iosURL = URL(fileURLWithPath: iosDirectory).standardizedFileURL

        if let proj = projectPath, !proj.isEmpty {
            let projURL = URL(fileURLWithPath: proj).standardizedFileURL
            files.insert(projURL.appendingPathComponent("project.pbxproj").path)
            files.insert(projURL.appendingPathComponent("project.xcproj").path)
            collectAllSchemes(inContainer: projURL, into: &files)
            files.insert(projURL.appendingPathComponent("project.xcworkspace/xcshareddata/swiftpm/Package.resolved").path)
        }
        if let ws = workspacePath, !ws.isEmpty {
            let wsURL = URL(fileURLWithPath: ws).standardizedFileURL
            files.insert(wsURL.appendingPathComponent("contents.xcworkspacedata").path)
            collectAllSchemes(inContainer: wsURL, into: &files)
            files.insert(wsURL.appendingPathComponent("xcshareddata/swiftpm/Package.resolved").path)
            for referencedProj in discoverWorkspaceReferencedProjects(workspaceURL: wsURL) {
                files.insert(referencedProj.appendingPathComponent("project.pbxproj").path)
                files.insert(referencedProj.appendingPathComponent("project.xcproj").path)
                collectAllSchemes(inContainer: referencedProj, into: &files)
            }
        }

        // 混编 / CocoaPods / SwiftPM 关键依赖配置
        let fixedCandidates = [
            iosURL.appendingPathComponent("Podfile").path,
            iosURL.appendingPathComponent("Podfile.lock").path,
            iosURL.appendingPathComponent("Pods/Manifest.lock").path,
            iosURL.appendingPathComponent("Package.resolved").path,
            iosURL.appendingPathComponent("Flutter/Generated.xcconfig").path,
            iosURL.appendingPathComponent("Flutter/Debug.xcconfig").path,
            iosURL.appendingPathComponent("Flutter/Release.xcconfig").path,
            repoURL.appendingPathComponent("pubspec.yaml").path,
            repoURL.appendingPathComponent("pubspec.lock").path,
            repoURL.appendingPathComponent("package.json").path,
            repoURL.appendingPathComponent("Package.resolved").path
        ]
        for path in fixedCandidates where fm.fileExists(atPath: path) {
            files.insert(path)
        }

        // 收集工程目录及最多 3 层子目录下的 .xcconfig 并递归追踪 #include / #include? 链（带环路保护）
        var xcconfigSeeds: [String] = []
        collectXCConfigs(in: iosURL, maxDepth: 3, into: &xcconfigSeeds)
        var visitedXCConfigs = Set<String>()
        for seed in xcconfigSeeds {
            collectXCConfigIncludeChain(from: seed, visited: &visitedXCConfigs, into: &files)
        }

        hashFiles(sortedPaths: files.sorted(), into: &hasher)
        return hexDigest(hasher.finalize())
    }

    // MARK: - Private File Discovery & Hashing

    private static func collectAllSchemes(inContainer containerURL: URL, into files: inout Set<String>) {
        collectSharedSchemes(in: containerURL.appendingPathComponent("xcshareddata/xcschemes"), into: &files)
        let userDataURL = containerURL.appendingPathComponent("xcuserdata")
        guard let userDirs = try? FileManager.default.contentsOfDirectory(
            at: userDataURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        for userDir in userDirs where userDir.pathExtension.lowercased() == "xcuserdatad" {
            collectSharedSchemes(in: userDir.appendingPathComponent("xcschemes"), into: &files)
        }
    }

    private static let workspaceFileRefRegex = try? NSRegularExpression(
        pattern: #"location\s*=\s*"(?:group|container|self):([^"]+\.xcodeproj)""#,
        options: [.caseInsensitive]
    )

    private static func discoverWorkspaceReferencedProjects(workspaceURL: URL) -> [URL] {
        let wsDataURL = workspaceURL.appendingPathComponent("contents.xcworkspacedata")
        guard let xml = try? String(contentsOf: wsDataURL, encoding: .utf8),
              let regex = workspaceFileRefRegex else { return [] }
        let baseDir = workspaceURL.deletingLastPathComponent()
        let nsXML = xml as NSString
        let matches = regex.matches(in: xml, range: NSRange(location: 0, length: nsXML.length))
        var seen = Set<String>()
        var result: [URL] = []
        for m in matches where m.numberOfRanges >= 2 {
            let rel = nsXML.substring(with: m.range(at: 1))
            let candidate = baseDir.appendingPathComponent(rel).standardizedFileURL
            if seen.insert(candidate.path).inserted, FileManager.default.fileExists(atPath: candidate.path) {
                result.append(candidate)
            }
        }
        return result
    }

    private static func collectSharedSchemes(in dirURL: URL, into files: inout Set<String>) {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }
        for item in items where item.pathExtension.lowercased() == "xcscheme" {
            files.insert(item.path)
        }
    }

    private static func collectXCConfigs(in dirURL: URL, maxDepth: Int, into results: inout [String]) {
        guard maxDepth >= 0 else { return }
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        for item in items {
            let name = item.lastPathComponent
            if name == "DerivedData" || name == ".git" || name == "node_modules" || name == "build" || name == ".build" {
                continue
            }
            let vals = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if vals?.isSymbolicLink == true { continue }
            if vals?.isDirectory == true {
                if !name.hasSuffix(".xcodeproj") && !name.hasSuffix(".xcworkspace") && !name.hasSuffix(".xcassets") {
                    collectXCConfigs(in: item, maxDepth: maxDepth - 1, into: &results)
                }
            } else if item.pathExtension.lowercased() == "xcconfig" {
                results.append(item.path)
            }
        }
    }

    private static let xcconfigIncludeRegex = try? NSRegularExpression(
        pattern: #"(?m)^\s*#include\??\s+"([^"\r\n]+)"\s*$"#
    )

    private static func collectXCConfigIncludeChain(
        from path: String,
        visited: inout Set<String>,
        into files: inout Set<String>,
        depth: Int = 0
    ) {
        guard depth <= 16 else { return }
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        guard visited.insert(standardized).inserted else { return }
        guard FileManager.default.fileExists(atPath: standardized) else { return }
        files.insert(standardized)

        guard let text = try? String(contentsOfFile: standardized, encoding: .utf8),
              let regex = xcconfigIncludeRegex else { return }
        let parentDir = URL(fileURLWithPath: standardized).deletingLastPathComponent()
        let range = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: range) where match.numberOfRanges > 1 {
            guard let swiftRange = Range(match.range(at: 1), in: text) else { continue }
            let rawInclude = String(text[swiftRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawInclude.isEmpty, !rawInclude.contains("$(") else { continue }
            let resolvedURL: URL = rawInclude.hasPrefix("/")
                ? URL(fileURLWithPath: rawInclude)
                : parentDir.appendingPathComponent(rawInclude)
            collectXCConfigIncludeChain(
                from: resolvedURL.standardizedFileURL.path,
                visited: &visited,
                into: &files,
                depth: depth + 1
            )
        }
    }

    private static func hashFiles(sortedPaths: [String], into hasher: inout SHA256) {
        let fm = FileManager.default
        for path in sortedPaths {
            updateString(&hasher, "file:\(path)")
            guard fm.fileExists(atPath: path),
                  let attrs = try? fm.attributesOfItem(atPath: path),
                  let size = (attrs[.size] as? NSNumber)?.intValue,
                  size <= maxSingleFileHashBytes,
                  let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
                updateString(&hasher, "missing")
                continue
            }
            hasher.update(data: data)
            updateString(&hasher, "|")
        }
    }

    private static func updateString(_ hasher: inout SHA256, _ text: String) {
        hasher.update(data: Data(text.utf8))
        hasher.update(data: Data([0x00]))
    }

    private static func hexDigest(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
