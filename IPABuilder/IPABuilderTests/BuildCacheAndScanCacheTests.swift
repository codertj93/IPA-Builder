import XCTest
@testable import IPABuilder

/// M2b 三态持久化隔离构建缓存（跨进程租约、严格锁冲突判定、SourcePackages 独立治理、LRU 淘汰）与双层内容摘要热扫描缓存测试与 `-O` 基准套件。
@MainActor
final class BuildCacheAndScanCacheTests: XCTestCase {

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. BuildDerivedDataPolicy 三态向后兼容与新工程默认值

    func testDerivedDataPolicyDefaultsForNewProjectsAndLegacyDecodeCompatibility() throws {
        // 新导入工程默认 `.persistentIsolated`
        let newProject = IOSProjectRecord(rootPath: "/tmp/new-app")
        XCTAssertEqual(newProject.derivedDataPolicy, .persistentIsolated)

        // 旧版 JSON（缺少 derivedDataPolicy 键）必须解码为 `.legacyUnset`，且独立保留旧版 `useIsolatedSPMCache`
        let legacyJSON = """
        {
          "id": "11111111-2222-3333-4444-555555555555",
          "rootPath": "/tmp/legacy-app",
          "useIsolatedSPMCache": true
        }
        """
        let decodedLegacy = try JSONDecoder().decode(IOSProjectRecord.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decodedLegacy.derivedDataPolicy, .legacyUnset)
        XCTAssertTrue(decodedLegacy.useIsolatedSPMCache)

        // 显式关闭态往返编码保真
        var disabledProj = IOSProjectRecord(rootPath: "/tmp/disabled-app")
        disabledProj.derivedDataPolicy = .explicitlyDisabled
        let encoded = try JSONEncoder().encode(disabledProj)
        let roundTripped = try JSONDecoder().decode(IOSProjectRecord.self, from: encoded)
        XCTAssertEqual(roundTripped.derivedDataPolicy, .explicitlyDisabled)
    }

    // MARK: - 2. 严格 DerivedData 锁冲突判定（拒绝宽泛单子串误判）

    func testStrictDerivedDataLockConflictDetectionRejectsFalsePositives() {
        // 真实锁冲突（锁错误 + 构建数据库上下文）
        XCTAssertTrue(BuildCacheManager.isConfirmedDerivedDataLockConflict(
            output: "error: accessing build database \"/Users/dev/Library/Developer/Xcode/DerivedData/App/Build/Intermediates.noindex/XCBuildData/build.db\": database is locked Possibly there are two concurrent builds running in the same filesystem location."
        ))
        XCTAssertTrue(BuildCacheManager.isConfirmedDerivedDataLockConflict(
            output: "xcodebuild: error: unable to attach DB: error: accessing build database build.db"
        ))
        XCTAssertTrue(BuildCacheManager.isConfirmedDerivedDataLockConflict(
            output: "error: invalid reuse after initialization failure while opening XCBuildData/build.db"
        ))

        // 假阳性必须全部拒绝（绝不可因孤立子串触发重试或永久改写老工程策略！）
        XCTAssertFalse(BuildCacheManager.isConfirmedDerivedDataLockConflict(
            output: "Swift Compiler Error: MyApp/Storage/build.db helper file not found"
        ))
        XCTAssertFalse(BuildCacheManager.isConfirmedDerivedDataLockConflict(
            output: "Runtime warning: invalid reuse after initialization failure in custom SQLite wrapper"
        ))
        XCTAssertFalse(BuildCacheManager.isConfirmedDerivedDataLockConflict(
            output: "error: database is locked in unit test fixture foo.sqlite"
        ))
        XCTAssertFalse(BuildCacheManager.isConfirmedDerivedDataLockConflict(
            output: "Command PhaseScriptExecution failed with a nonzero exit code"
        ))
    }

    // MARK: - 3. 跨进程租约锁保护、Clean 保留 SourcePackages、离线包解析校验与 LRU 淘汰

    func testPartitionLeasesProtectInUseCachesCleanPreservesSPMAndLRUEvictsOldestIdleOnly() throws {
        let cacheRoot = try makeTempDir("build-cache-governance")
        defer { try? FileManager.default.removeItem(at: cacheRoot) }

        let projA = UUID()
        let projB = UUID()
        let ddA = BuildCacheManager.derivedDataPartitionURL(
            projectID: projA,
            containerPath: "/tmp/AppA/AppA.xcworkspace",
            toolchainIdentifier: "/Applications/Xcode.app/Contents/Developer",
            platform: "iphoneos",
            cacheRoot: cacheRoot
        )
        let ddB = BuildCacheManager.derivedDataPartitionURL(
            projectID: projB,
            containerPath: "/tmp/AppB/AppB.xcodeproj",
            toolchainIdentifier: "/Applications/Xcode.app/Contents/Developer",
            platform: "iphoneos",
            cacheRoot: cacheRoot
        )
        let spmA = BuildCacheManager.sourcePackagesDirectoryURL(projectID: projA, cacheRoot: cacheRoot)

        // 1. 持锁期间禁止重入拿锁，且清理工程/全局/LRU 均必须跳过持锁分区
        let leaseA = try XCTUnwrap(BuildCacheManager.acquireDerivedDataLease(at: ddA))
        XCTAssertNil(BuildCacheManager.acquireDerivedDataLease(at: ddA), "Concurrent lease on same partition must fail non-blockingly")
        try Data(repeating: 0xAA, count: 64 * 1024).write(to: ddA.appendingPathComponent("artifact.bin"))

        let spmLeaseA = try XCTUnwrap(BuildCacheManager.acquireSourcePackagesLease(at: spmA))
        XCTAssertNil(BuildCacheManager.acquireSourcePackagesLease(at: spmA), "SourcePackages must hold independent lease")
        let checkoutsDir = spmA.appendingPathComponent("checkouts/DemoPkg", isDirectory: true)
        try FileManager.default.createDirectory(at: checkoutsDir, withIntermediateDirectories: true)
        try Data(repeating: 0xBB, count: 32 * 1024).write(to: checkoutsDir.appendingPathComponent("lib.swift"))

        let lockedClean = BuildCacheManager.cleanProjectCache(projectID: projA, includeSourcePackages: true, cacheRoot: cacheRoot)
        XCTAssertEqual(lockedClean.removedCount, 0)
        XCTAssertEqual(lockedClean.skippedInUseCount, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: ddA.appendingPathComponent("artifact.bin").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: checkoutsDir.appendingPathComponent("lib.swift").path))

        // 2. 释放 ddA 与 spmA 后，只清 DD 时必须完整保留 SourcePackages
        leaseA.release()
        spmLeaseA.release()

        let ddOnlyClean = BuildCacheManager.cleanProjectCache(projectID: projA, includeSourcePackages: false, cacheRoot: cacheRoot)
        XCTAssertEqual(ddOnlyClean.removedCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ddA.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: checkoutsDir.appendingPathComponent("lib.swift").path), "Cleaning DD must preserve SourcePackages")

        // 3. 安全 -disableAutomaticPackageResolution 条件校验（Package.resolved 内容变更立即失效）
        let fakeIOS = try makeTempDir("fake-spm-ios")
        defer { try? FileManager.default.removeItem(at: fakeIOS) }
        let resolvedURL = fakeIOS.appendingPathComponent("Package.resolved")
        try Data("{\"pins\":[{\"identity\":\"demo\",\"version\":\"1.0.0\"}]}".utf8).write(to: resolvedURL)
        XCTAssertFalse(BuildCacheManager.canUseOfflinePackageResolution(iosDirectory: fakeIOS.path, xcodeprojPath: nil, workspacePath: nil, sourcePackagesDir: spmA))
        BuildCacheManager.recordSuccessfulPackageResolution(iosDirectory: fakeIOS.path, xcodeprojPath: nil, workspacePath: nil, sourcePackagesDir: spmA)
        XCTAssertTrue(BuildCacheManager.canUseOfflinePackageResolution(iosDirectory: fakeIOS.path, xcodeprojPath: nil, workspacePath: nil, sourcePackagesDir: spmA))
        // 修改锁文件后必须立刻退回允许自动解析
        try Data("{\"pins\":[{\"identity\":\"demo\",\"version\":\"2.0.0\"}]}".utf8).write(to: resolvedURL)
        XCTAssertFalse(BuildCacheManager.canUseOfflinePackageResolution(iosDirectory: fakeIOS.path, xcodeprojPath: nil, workspacePath: nil, sourcePackagesDir: spmA))

        // 4. LRU 淘汰：projB 持锁不可删，projA 闲置且最旧应被淘汰
        let leaseB = try XCTUnwrap(BuildCacheManager.acquireDerivedDataLease(at: ddB))
        defer { leaseB.release() }
        try Data(repeating: 0xCC, count: 128 * 1024).write(to: ddB.appendingPathComponent("big.bin"))
        let evict = BuildCacheManager.evictLRUIfExceeding(maxBytes: 1024, cacheRoot: cacheRoot)
        XCTAssertGreaterThanOrEqual(evict.removedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: ddB.appendingPathComponent("big.bin").path), "LRU must never evict active locked partition")
        XCTAssertFalse(FileManager.default.fileExists(atPath: spmA.path), "Oldest idle partition should be evicted")
    }

    // MARK: - 4. 双层内容摘要热扫描缓存（递归 .xcconfig / Flutter / Pods / Package.resolved / Scheme / Xcode 指纹 + `-O` 基准）

    func testDualLayerScanCacheContentDigestInvalidationAndWarmHitBenchmark() throws {
        let root = try makeTempDir("scan-cache-fixture")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        let iosDir = root.appendingPathComponent("ios", isDirectory: true)
        let projDir = iosDir.appendingPathComponent("Demo.xcodeproj", isDirectory: true)
        let schemesDir = projDir.appendingPathComponent("xcshareddata/xcschemes", isDirectory: true)
        let spmDir = projDir.appendingPathComponent("project.xcworkspace/xcshareddata/swiftpm", isDirectory: true)
        let flutterDir = iosDir.appendingPathComponent("Flutter", isDirectory: true)
        let configDir = iosDir.appendingPathComponent("Configs", isDirectory: true)
        for d in [schemesDir, spmDir, flutterDir, configDir] {
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
        }

        let pbxURL = projDir.appendingPathComponent("project.pbxproj")
        let schemeURL = schemesDir.appendingPathComponent("Demo.xcscheme")
        let resolvedURL = spmDir.appendingPathComponent("Package.resolved")
        let flutterGenURL = flutterDir.appendingPathComponent("Generated.xcconfig")
        let podLockURL = iosDir.appendingPathComponent("Podfile.lock")
        let baseXCConfigURL = configDir.appendingPathComponent("Base.xcconfig")
        let childXCConfigURL = configDir.appendingPathComponent("SecretInclude.xcconfig")

        try Data("// pbxproj v1".utf8).write(to: pbxURL)
        try Data("<Scheme version=\"1.7\"/>".utf8).write(to: schemeURL)
        try Data("{\"pins\":[]}".utf8).write(to: resolvedURL)
        try Data("FLUTTER_BUILD_NAME=1.0.0\n".utf8).write(to: flutterGenURL)
        try Data("PODS:\n  - Alamofire (5.9.0)\n".utf8).write(to: podLockURL)
        try Data("#include \"SecretInclude.xcconfig\"\nAPP_ENV=prod\n".utf8).write(to: baseXCConfigURL)
        try Data("API_HOST=api.v1.example.com\n".utf8).write(to: childXCConfigURL)

        let cache = ProjectScanCache()
        let baseListDigest = ProjectScanCache.computeListDigest(
            projectPath: projDir.path,
            workspacePath: nil,
            developerDir: "/Applications/Xcode.app/Contents/Developer",
            xcodeVersionBanner: "Xcode 26.2\nBuild version 17C50"
        )
        let baseSettingsDigest = ProjectScanCache.computeBuildSettingsDigest(
            repoRootPath: root.path,
            iosDirectory: iosDir.path,
            projectPath: projDir.path,
            workspacePath: nil,
            scheme: "Demo",
            configuration: "Release",
            developerDir: "/Applications/Xcode.app/Contents/Developer",
            xcodeVersionBanner: "Xcode 26.2\nBuild version 17C50"
        )

        // 1. 失败/空结果绝不入缓存
        cache.storeList(.init(name: nil, schemes: [], configurations: [], targets: []), forDigest: baseListDigest)
        XCTAssertNil(cache.cachedList(forDigest: baseListDigest))
        cache.storeSettings(.init(appTargetName: "", appSettings: [:], extensionTargets: []), forDigest: baseSettingsDigest)
        XCTAssertNil(cache.cachedSettings(forDigest: baseSettingsDigest))

        // 2. 有效结果入缓存后命中
        cache.storeList(.init(name: "Demo", schemes: ["Demo"], configurations: ["Debug", "Release"], targets: ["Demo"]), forDigest: baseListDigest)
        cache.storeSettings(.init(appTargetName: "Demo", appSettings: ["PRODUCT_BUNDLE_IDENTIFIER": "com.demo.app"], extensionTargets: []), forDigest: baseSettingsDigest)
        XCTAssertEqual(cache.cachedList(forDigest: baseListDigest)?.schemes, ["Demo"])
        XCTAssertEqual(cache.cachedSettings(forDigest: baseSettingsDigest)?.appSettings["PRODUCT_BUNDLE_IDENTIFIER"], "com.demo.app")

        // 3. 切换 scheme / configuration / DEVELOPER_DIR / 递归 #include .xcconfig / Flutter Generated.xcconfig / Podfile.lock / Package.resolved 均必须立刻改变内容摘要！
        let diffSchemeDigest = ProjectScanCache.computeBuildSettingsDigest(
            repoRootPath: root.path, iosDirectory: iosDir.path, projectPath: projDir.path, workspacePath: nil,
            scheme: "DemoStaging", configuration: "Release",
            developerDir: "/Applications/Xcode.app/Contents/Developer", xcodeVersionBanner: "Xcode 26.2\nBuild version 17C50"
        )
        XCTAssertNotEqual(diffSchemeDigest, baseSettingsDigest)

        let diffConfigDigest = ProjectScanCache.computeBuildSettingsDigest(
            repoRootPath: root.path, iosDirectory: iosDir.path, projectPath: projDir.path, workspacePath: nil,
            scheme: "Demo", configuration: "Debug",
            developerDir: "/Applications/Xcode.app/Contents/Developer", xcodeVersionBanner: "Xcode 26.2\nBuild version 17C50"
        )
        XCTAssertNotEqual(diffConfigDigest, baseSettingsDigest)

        // 修改被 #include 的深层 .xcconfig（保持相同字节数以验证是真内容 SHA-256 而非 size+mtime！）
        try Data("API_HOST=api.v2.example.com\n".utf8).write(to: childXCConfigURL)
        let afterIncludeEdit = ProjectScanCache.computeBuildSettingsDigest(
            repoRootPath: root.path, iosDirectory: iosDir.path, projectPath: projDir.path, workspacePath: nil,
            scheme: "Demo", configuration: "Release",
            developerDir: "/Applications/Xcode.app/Contents/Developer", xcodeVersionBanner: "Xcode 26.2\nBuild version 17C50"
        )
        XCTAssertNotEqual(afterIncludeEdit, baseSettingsDigest, "Recursive #include .xcconfig content change must invalidate settings digest")

        // 修改 Flutter/Generated.xcconfig
        try Data("FLUTTER_BUILD_NAME=1.0.1\n".utf8).write(to: flutterGenURL)
        let afterFlutterEdit = ProjectScanCache.computeBuildSettingsDigest(
            repoRootPath: root.path, iosDirectory: iosDir.path, projectPath: projDir.path, workspacePath: nil,
            scheme: "Demo", configuration: "Release",
            developerDir: "/Applications/Xcode.app/Contents/Developer", xcodeVersionBanner: "Xcode 26.2\nBuild version 17C50"
        )
        XCTAssertNotEqual(afterFlutterEdit, afterIncludeEdit)

        // 4. `-O` 缓存命中微基准（3 轮预热 + 30 轮采样，PRD 红线 P95 ≤ 50 ms）
        cache.storeSettings(.init(appTargetName: "Demo", appSettings: ["PRODUCT_BUNDLE_IDENTIFIER": "com.demo.app"], extensionTargets: []), forDigest: afterFlutterEdit)
        for _ in 0..<3 {
            let k = ProjectScanCache.computeBuildSettingsDigest(
                repoRootPath: root.path, iosDirectory: iosDir.path, projectPath: projDir.path, workspacePath: nil,
                scheme: "Demo", configuration: "Release",
                developerDir: "/Applications/Xcode.app/Contents/Developer", xcodeVersionBanner: "Xcode 26.2\nBuild version 17C50"
            )
            _ = cache.cachedSettings(forDigest: k)
        }
        var hitSamplesMs: [Double] = []
        hitSamplesMs.reserveCapacity(30)
        for _ in 0..<30 {
            let t0 = ContinuousClock.now
            let lKey = ProjectScanCache.computeListDigest(
                projectPath: projDir.path, workspacePath: nil,
                developerDir: "/Applications/Xcode.app/Contents/Developer", xcodeVersionBanner: "Xcode 26.2\nBuild version 17C50"
            )
            let sKey = ProjectScanCache.computeBuildSettingsDigest(
                repoRootPath: root.path, iosDirectory: iosDir.path, projectPath: projDir.path, workspacePath: nil,
                scheme: "Demo", configuration: "Release",
                developerDir: "/Applications/Xcode.app/Contents/Developer", xcodeVersionBanner: "Xcode 26.2\nBuild version 17C50"
            )
            let lHit = cache.cachedList(forDigest: lKey)
            let sHit = cache.cachedSettings(forDigest: sKey)
            let dt = t0.duration(to: .now)
            hitSamplesMs.append(Double(dt.components.seconds) * 1000.0 + Double(dt.components.attoseconds) / 1e15)
            XCTAssertNotNil(lHit)
            XCTAssertNotNil(sHit)
        }
        hitSamplesMs.sort()
        let p95Idx = min(hitSamplesMs.count - 1, max(0, Int(ceil(0.95 * Double(hitSamplesMs.count))) - 1))
        let p95Ms = hitSamplesMs[p95Idx]
        let summary = String(format: "[M2B_SCAN_CACHE_BENCH] warm_hit_p95_ms=%.3f warm_hit_max_ms=%.3f", p95Ms, hitSamplesMs.last ?? 0)
        let att = XCTAttachment(string: summary)
        att.name = "ScanCacheWarmHitBenchmark"
        att.lifetime = .keepAlways

        // 5. 回归校验：Workspace 引用 .xcodeproj 下的 scheme 变更必须刷新 list 缓存键，且宽泛 xcodebuild 文本不得误判 DerivedData 锁冲突
        let wsDir = iosDir.appendingPathComponent("Demo.xcworkspace", isDirectory: true)
        try fm.createDirectory(at: wsDir, withIntermediateDirectories: true)
        try Data(#"<Workspace version="1.0"><FileRef location="group:Demo.xcodeproj"/></Workspace>"#.utf8)
            .write(to: wsDir.appendingPathComponent("contents.xcworkspacedata"))
        let wsDigestBefore = ProjectScanCache.computeListDigest(
            projectPath: nil, workspacePath: wsDir.path,
            developerDir: "/Applications/Xcode.app/Contents/Developer", xcodeVersionBanner: "Xcode 26.2"
        )
        try Data("<Scheme version=\"1.7\"><!-- updated --></Scheme>".utf8).write(to: schemeURL)
        let wsDigestAfter = ProjectScanCache.computeListDigest(
            projectPath: nil, workspacePath: wsDir.path,
            developerDir: "/Applications/Xcode.app/Contents/Developer", xcodeVersionBanner: "Xcode 26.2"
        )
        XCTAssertNotEqual(wsDigestBefore, wsDigestAfter, "Workspace list digest must include referenced .xcodeproj schemes")
        XCTAssertFalse(
            BuildCacheManager.isConfirmedDerivedDataLockConflict(output: "xcodebuild script log: user app sqlite database is locked"),
            "Generic xcodebuild mention without build-DB context must not trigger DerivedData lock conflict"
        )
        add(att)
        XCTAssertLessThanOrEqual(p95Ms, 50.0, "Hot scan cache hit P95 exceeded 50ms: \(summary)")
    }
}
