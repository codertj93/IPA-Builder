import Foundation
import CryptoKit
import Darwin

/// 单个构建缓存分区的跨进程文件租约锁（基于 `flock(LOCK_EX | LOCK_NB)`，释放或析构时自动关闭描述符）。
nonisolated final class BuildCacheLease: @unchecked Sendable {
    let lockFileURL: URL
    let directoryURL: URL
    private let lock = NSLock()
    private var fd: Int32

    fileprivate init(lockFileURL: URL, directoryURL: URL, fd: Int32) {
        self.lockFileURL = lockFileURL
        self.directoryURL = directoryURL
        self.fd = fd
    }

    func release() {
        let toClose: Int32 = lock.withLock {
            let current = fd
            fd = -1
            return current
        }
        if toClose >= 0 {
            // 关闭经由 O_EXLOCK 打开的文件描述符会自动释放对应的 BSD 跨进程/跨句柄独占租约锁
            _ = Darwin.close(toClose)
        }
    }

    deinit {
        release()
    }
}

nonisolated struct ManagedCachePartitionSummary: Identifiable, Sendable, Equatable {
    let id: String
    let projectID: UUID?
    let kind: String // "DerivedData" or "SourcePackages"
    let path: String
    let sizeBytes: Int64
    let lastUsedAt: Date
    let isInUse: Bool
}

nonisolated struct ManagedBuildCacheOverview: Sendable, Equatable {
    let cacheRootPath: String
    let totalBytes: Int64
    let availableDiskBytes: Int64?
    let isLowDiskSpace: Bool
    let partitions: [ManagedCachePartitionSummary]
}

/// 持久化隔离构建缓存治理引擎：
/// - 全部受管缓存严格收敛在 `~/Library/Caches/IPABuilder/`（或测试注入根目录），**绝不触碰或清理用户 Xcode 共享 `~/Library/Developer/Xcode/DerivedData`**；
/// - DerivedData 按 `projectUUID / containerHash_toolchainHash_platform` 分区，SwiftPM `SourcePackages` 按 `projectUUID` 独立目录 + 独立跨进程租约锁；
/// - Clean 仅清编译产物不删 `SourcePackages`；使用中（持锁）分区绝不允许删除；支持容量预览、低磁盘提醒、LRU 淘汰与移除工程回收。
nonisolated enum BuildCacheManager {
    static let defaultLowDiskThresholdBytes: Int64 = 5 * 1024 * 1024 * 1024 // 5 GiB
    static let defaultMaxCacheBytes: Int64 = 15 * 1024 * 1024 * 1024        // 15 GiB
    private static let derivedDataDirName = "DerivedData"
    private static let sourcePackagesDirName = "SourcePackages"
    private static let ddLockFileName = ".ipabuilder-dd.lock"
    private static let spmLockFileName = ".ipabuilder-spm.lock"
    private static let lastUsedFileName = ".ipabuilder-last-used"
    private static let resolutionMarkerFileName = ".ipabuilder-spm-resolved.sha256"

    static func defaultCacheRootDirectory() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("IPABuilder", isDirectory: true)
    }

    static func shortSHA256(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// 计算工程稳定的隔离 DerivedData 分区目录路径（按工程 UUID + 容器哈希 + 工具链哈希 + 平台分区）。
    static func derivedDataPartitionURL(
        projectID: UUID,
        containerPath: String,
        toolchainIdentifier: String,
        platform: String = "iphoneos",
        cacheRoot: URL? = nil
    ) -> URL {
        let root = (cacheRoot ?? defaultCacheRootDirectory()).standardizedFileURL
        let containerHash = shortSHA256(URL(fileURLWithPath: containerPath).standardizedFileURL.path)
        let toolchainHash = shortSHA256(toolchainIdentifier.isEmpty ? "default-xcode" : toolchainIdentifier)
        let safePlatform = platform
            .lowercased()
            .replacingOccurrences(of: "[^a-z0-9_-]", with: "_", options: .regularExpression)
        let partitionName = "\(containerHash)_\(toolchainHash)_\(safePlatform.isEmpty ? "ios" : safePlatform)"
        return root
            .appendingPathComponent(derivedDataDirName, isDirectory: true)
            .appendingPathComponent(projectID.uuidString, isDirectory: true)
            .appendingPathComponent(partitionName, isDirectory: true)
    }

    /// 计算工程独立的持久化 SwiftPM `SourcePackages` 目录路径（与 DerivedData 物理分离，Clean 不删除）。
    static func sourcePackagesDirectoryURL(
        projectID: UUID,
        cacheRoot: URL? = nil
    ) -> URL {
        let root = (cacheRoot ?? defaultCacheRootDirectory()).standardizedFileURL
        return root
            .appendingPathComponent(sourcePackagesDirName, isDirectory: true)
            .appendingPathComponent(projectID.uuidString, isDirectory: true)
    }

    /// 尝试获取非阻塞跨进程租约锁；若已被另一构建进程占用则返回 `nil`（严禁强删缓存）。
    static func acquireDerivedDataLease(at partitionURL: URL) -> BuildCacheLease? {
        acquireLease(in: partitionURL, lockFileName: ddLockFileName)
    }

    static func acquireSourcePackagesLease(at spmURL: URL) -> BuildCacheLease? {
        acquireLease(in: spmURL, lockFileName: spmLockFileName)
    }

    private static func acquireLease(in directoryURL: URL, lockFileName: String) -> BuildCacheLease? {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        let lockURL = directoryURL.appendingPathComponent(lockFileName)
        // macOS 原生原子独占租约：O_EXLOCK | O_NONBLOCK 单系统调用同时打开并加跨进程/跨 FD 排他锁，消除 open→flock 窗口
        let fd = Darwin.open(lockURL.path, O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        let stampURL = directoryURL.appendingPathComponent(lastUsedFileName)
        let ts = String(Date().timeIntervalSince1970)
        try? Data(ts.utf8).write(to: stampURL, options: .atomic)
        return BuildCacheLease(lockFileURL: lockURL, directoryURL: directoryURL, fd: fd)
    }

    /// 非阻塞探测指定目录当前是否持有活跃租约锁。
    static func isDirectoryLocked(_ directoryURL: URL, lockFileName: String) -> Bool {
        let lockURL = directoryURL.appendingPathComponent(lockFileName)
        guard FileManager.default.fileExists(atPath: lockURL.path) else { return false }
        let fd = Darwin.open(lockURL.path, O_RDWR | O_EXLOCK | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            return errno == EWOULDBLOCK || errno == EAGAIN
        }
        _ = Darwin.close(fd)
        return false
    }

    /// 严格 DerivedData 占锁冲突判定：
    /// 必须同时具备「明确的数据库/锁争用错误信号」与「构建数据库/DerivedData 上下文」，
    /// 绝不凭孤立子串（如源码编译日志里碰巧出现 `build.db` 或 `invalid reuse`）误判并永久改写老工程配置。
    static func isConfirmedDerivedDataLockConflict(
        output: String,
        expectedDBPath: String? = nil
    ) -> Bool {
        let lower = output.lowercased()
        let hasLockSignal =
            lower.contains("database is locked")
            || lower.contains("unable to attach db")
            || lower.contains("sqlite_busy")
            || lower.contains("locked by another process")
            || lower.contains("invalid reuse after initialization failure")
            || lower.contains("could not open build database")

        guard hasLockSignal else { return false }

        var hasBuildDBContext =
            lower.contains("build.db")
            || lower.contains("deriveddata")
            || lower.contains("xcbuilddata")
            || lower.contains("build description")
            || lower.contains("accessing build database")

        if let expected = expectedDBPath?.lowercased(), !expected.isEmpty, lower.contains(expected) {
            hasBuildDBContext = true
        }

        // 若是 `invalid reuse after initialization failure`，必须额外出现数据库/DerivedData 路径词才算确认锁冲突
        if lower.contains("invalid reuse after initialization failure") && !lower.contains("database is locked") {
            return lower.contains("build.db") || lower.contains("deriveddata") || lower.contains("xcbuilddata")
        }

        return hasBuildDBContext
    }

    /// 安全判定是否可对 `xcodebuild` 附加 `-disableAutomaticPackageResolution`：
    /// 仅当锁文件完备、持久化 `SourcePackages/checkouts` 存在且与上次成功解析的锁文件指纹一致时返回 `true`；
    /// 任何缺失或变更均返回 `false` 允许正常解析，绝不静默改写源码锁文件。
    static func canUseOfflinePackageResolution(
        iosDirectory: String,
        xcodeprojPath: String?,
        workspacePath: String?,
        sourcePackagesDir: URL
    ) -> Bool {
        guard let lockDigest = computeSwiftPMResolvedDigest(
            iosDirectory: iosDirectory,
            xcodeprojPath: xcodeprojPath,
            workspacePath: workspacePath
        ) else {
            return false
        }
        let fm = FileManager.default
        let checkoutsDir = sourcePackagesDir.appendingPathComponent("checkouts", isDirectory: true)
        let artifactsDir = sourcePackagesDir.appendingPathComponent("artifacts", isDirectory: true)
        let hasCheckouts = (try? fm.contentsOfDirectory(atPath: checkoutsDir.path))?.isEmpty == false
        let hasArtifacts = (try? fm.contentsOfDirectory(atPath: artifactsDir.path))?.isEmpty == false
        guard hasCheckouts || hasArtifacts else { return false }

        let markerURL = sourcePackagesDir.appendingPathComponent(resolutionMarkerFileName)
        guard let savedDigest = try? String(contentsOf: markerURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
              savedDigest == lockDigest else {
            return false
        }
        return true
    }

    static func recordSuccessfulPackageResolution(
        iosDirectory: String,
        xcodeprojPath: String?,
        workspacePath: String?,
        sourcePackagesDir: URL
    ) {
        guard let lockDigest = computeSwiftPMResolvedDigest(
            iosDirectory: iosDirectory,
            xcodeprojPath: xcodeprojPath,
            workspacePath: workspacePath
        ) else { return }
        let markerURL = sourcePackagesDir.appendingPathComponent(resolutionMarkerFileName)
        try? Data(lockDigest.utf8).write(to: markerURL, options: .atomic)
    }

    static func computeSwiftPMResolvedDigest(
        iosDirectory: String,
        xcodeprojPath: String?,
        workspacePath: String?
    ) -> String? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let ws = workspacePath, !ws.isEmpty {
            candidates.append(URL(fileURLWithPath: ws).appendingPathComponent("xcshareddata/swiftpm/Package.resolved").path)
        }
        if let proj = xcodeprojPath, !proj.isEmpty {
            candidates.append(URL(fileURLWithPath: proj).appendingPathComponent("project.xcworkspace/xcshareddata/swiftpm/Package.resolved").path)
        }
        candidates.append(URL(fileURLWithPath: iosDirectory).appendingPathComponent("Package.resolved").path)

        var hasher = SHA256()
        var foundAny = false
        for path in candidates.sorted() {
            guard fm.fileExists(atPath: path),
                  let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { continue }
            hasher.update(data: Data(path.utf8))
            hasher.update(data: data)
            foundAny = true
        }
        guard foundAny else { return nil }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Capacity Preview, Safe Cleanup & LRU Eviction

    static func inspectCacheOverview(
        cacheRoot: URL? = nil,
        lowDiskThresholdBytes: Int64 = defaultLowDiskThresholdBytes
    ) -> ManagedBuildCacheOverview {
        let root = (cacheRoot ?? defaultCacheRootDirectory()).standardizedFileURL
        let fm = FileManager.default
        var partitions: [ManagedCachePartitionSummary] = []
        var totalBytes: Int64 = 0

        let ddRoot = root.appendingPathComponent(derivedDataDirName, isDirectory: true)
        if let projectDirs = try? fm.contentsOfDirectory(at: ddRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for projDir in projectDirs {
                let projID = UUID(uuidString: projDir.lastPathComponent)
                guard let partDirs = try? fm.contentsOfDirectory(at: projDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { continue }
                for partDir in partDirs {
                    let size = directorySizeBytes(partDir)
                    let lastUsed = readLastUsedDate(in: partDir)
                    let locked = isDirectoryLocked(partDir, lockFileName: ddLockFileName)
                    totalBytes += size
                    partitions.append(ManagedCachePartitionSummary(
                        id: "dd:\(projDir.lastPathComponent)/\(partDir.lastPathComponent)",
                        projectID: projID,
                        kind: derivedDataDirName,
                        path: partDir.path,
                        sizeBytes: size,
                        lastUsedAt: lastUsed,
                        isInUse: locked
                    ))
                }
            }
        }

        let spmRoot = root.appendingPathComponent(sourcePackagesDirName, isDirectory: true)
        if let spmDirs = try? fm.contentsOfDirectory(at: spmRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for spmDir in spmDirs {
                let projID = UUID(uuidString: spmDir.lastPathComponent)
                let size = directorySizeBytes(spmDir)
                let lastUsed = readLastUsedDate(in: spmDir)
                let locked = isDirectoryLocked(spmDir, lockFileName: spmLockFileName)
                totalBytes += size
                partitions.append(ManagedCachePartitionSummary(
                    id: "spm:\(spmDir.lastPathComponent)",
                    projectID: projID,
                    kind: sourcePackagesDirName,
                    path: spmDir.path,
                    sizeBytes: size,
                    lastUsedAt: lastUsed,
                    isInUse: locked
                ))
            }
        }

        partitions.sort { $0.sizeBytes > $1.sizeBytes }
        let availDisk: Int64? = {
            let probe = fm.fileExists(atPath: root.path) ? root : root.deletingLastPathComponent()
            let vals = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
            if let important = vals?.volumeAvailableCapacityForImportantUsage { return important }
            if let standard = vals?.volumeAvailableCapacity { return Int64(standard) }
            return nil
        }()
        let lowDisk = availDisk.map { $0 < lowDiskThresholdBytes } ?? false

        return ManagedBuildCacheOverview(
            cacheRootPath: root.path,
            totalBytes: totalBytes,
            availableDiskBytes: availDisk,
            isLowDiskSpace: lowDisk,
            partitions: partitions
        )
    }

    /// 安全清理指定工程的受管隔离缓存（仅清理闲置分区，持锁使用中的分区一律跳过；绝不触碰 Xcode 共享 DerivedData）。
    @discardableResult
    static func cleanProjectCache(
        projectID: UUID,
        includeSourcePackages: Bool = false,
        cacheRoot: URL? = nil
    ) -> (removedCount: Int, skippedInUseCount: Int, reclaimedBytes: Int64) {
        let root = (cacheRoot ?? defaultCacheRootDirectory()).resolvingSymlinksInPath()
        let fm = FileManager.default
        var removed = 0
        var skipped = 0
        var freed: Int64 = 0

        let ddProjDir = root
            .appendingPathComponent(derivedDataDirName, isDirectory: true)
            .appendingPathComponent(projectID.uuidString, isDirectory: true)
        if let partDirs = try? fm.contentsOfDirectory(at: ddProjDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for partDir in partDirs {
                if isDirectoryLocked(partDir, lockFileName: ddLockFileName) {
                    skipped += 1
                    continue
                }
                let size = directorySizeBytes(partDir)
                if removeManagedSubdirectory(partDir, insideRoot: root) {
                    removed += 1
                    freed += size
                }
            }
            if skipped == 0 {
                _ = removeManagedSubdirectory(ddProjDir, insideRoot: root)
            }
        }

        if includeSourcePackages {
            let spmDir = root
                .appendingPathComponent(sourcePackagesDirName, isDirectory: true)
                .appendingPathComponent(projectID.uuidString, isDirectory: true)
            if fm.fileExists(atPath: spmDir.path) {
                if isDirectoryLocked(spmDir, lockFileName: spmLockFileName) {
                    skipped += 1
                } else {
                    let size = directorySizeBytes(spmDir)
                    if removeManagedSubdirectory(spmDir, insideRoot: root) {
                        removed += 1
                        freed += size
                    }
                }
            }
        }

        return (removed, skipped, freed)
    }

    /// 清理全部受管闲置隔离缓存（自动跳过所有持锁活跃分区）。
    @discardableResult
    static func cleanAllIdleCaches(
        includeSourcePackages: Bool = true,
        cacheRoot: URL? = nil
    ) -> (removedCount: Int, skippedInUseCount: Int, reclaimedBytes: Int64) {
        let overview = inspectCacheOverview(cacheRoot: cacheRoot)
        let root = (cacheRoot ?? defaultCacheRootDirectory()).resolvingSymlinksInPath()
        var removed = 0
        var skipped = 0
        var freed: Int64 = 0

        for part in overview.partitions {
            if !includeSourcePackages && part.kind == sourcePackagesDirName { continue }
            if part.isInUse {
                skipped += 1
                continue
            }
            let url = URL(fileURLWithPath: part.path)
            if removeManagedSubdirectory(url, insideRoot: root) {
                removed += 1
                freed += part.sizeBytes
            }
        }
        return (removed, skipped, freed)
    }

    /// LRU 淘汰：当受管缓存总大小超过 `maxBytes` 时，按最近使用时间从旧到新清理闲置分区（永不删除使用中分区）。
    @discardableResult
    static func evictLRUIfExceeding(
        maxBytes: Int64 = defaultMaxCacheBytes,
        cacheRoot: URL? = nil
    ) -> (removedCount: Int, reclaimedBytes: Int64) {
        let overview = inspectCacheOverview(cacheRoot: cacheRoot)
        guard overview.totalBytes > maxBytes else { return (0, 0) }
        let root = (cacheRoot ?? defaultCacheRootDirectory()).resolvingSymlinksInPath()

        var remaining = overview.totalBytes
        var removed = 0
        var freed: Int64 = 0

        let candidates = overview.partitions
            .filter { !$0.isInUse }
            .sorted { $0.lastUsedAt < $1.lastUsedAt }

        for part in candidates where remaining > maxBytes {
            let url = URL(fileURLWithPath: part.path)
            if removeManagedSubdirectory(url, insideRoot: root) {
                removed += 1
                freed += part.sizeBytes
                remaining = max(0, remaining - part.sizeBytes)
            }
        }
        return (removed, freed)
    }

    private static func removeManagedSubdirectory(_ target: URL, insideRoot root: URL) -> Bool {
        let resolvedTarget = target.resolvingSymlinksInPath()
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard resolvedTarget.path.hasPrefix(rootPrefix) else { return false }
        // 额外硬防线：绝不触碰用户 Xcode 共享 DerivedData 目录
        guard !resolvedTarget.path.contains("/Library/Developer/Xcode/DerivedData") else { return false }
        do {
            try FileManager.default.removeItem(at: resolvedTarget)
            return true
        } catch {
            return false
        }
    }

    private static func readLastUsedDate(in directory: URL) -> Date {
        let stampURL = directory.appendingPathComponent(lastUsedFileName)
        if let str = try? String(contentsOf: stampURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           let ts = TimeInterval(str) {
            return Date(timeIntervalSince1970: ts)
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: directory.path),
           let mdate = attrs[.modificationDate] as? Date {
            return mdate
        }
        return Date.distantPast
    }

    private static func directorySizeBytes(_ url: URL) -> Int64 {
        let fm = FileManager.default
        // 绝不传 .skipsPackageDescendants，否则 .app / .framework / .dSYM / .bundle 内部文件将被计为 0 字节导致 LRU 失效
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileAllocatedSizeKey, .fileSizeKey],
            options: []
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileAllocatedSizeKey, .fileSizeKey]),
               vals.isRegularFile == true {
                total += Int64(vals.fileAllocatedSize ?? vals.fileSize ?? 0)
            }
        }
        return total
    }
}
