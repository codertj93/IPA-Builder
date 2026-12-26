import XCTest
@testable import IPABuilder

/// 编完即装 + 聚焦抓包工作流、编译耗时同条件同比洞察与就地自愈诊断回归测试套件。
@MainActor
final class WorkflowAndBuildInsightsTests: XCTestCase {

    // MARK: - 1. R3.1 编完即装 + 聚焦抓包领域约束、防改投他机与域名聚焦

    func testPostBuildWorkflowEnforcesTestFlightQueueReexportDisableAndNeverReroutesOnUnplug() async {
        let store = AppStore(inMemoryOnly: true)
        var proj = IOSProjectRecord(rootPath: "/tmp/workflow-app")
        proj.selectedPackagingType = .development
        proj.postBuildAutoInstallEnabled = true
        proj.postBuildAutoInstallDeviceID = "DEV-A"
        proj.postBuildFocusNetworkCapture = true
        proj.customCaptureDomains = ["api.workflow.example.com"]
        store.projects = [proj]

        // 1. TestFlight 硬性禁用编完即装；队列与重导默认关闭
        var tfProj = proj
        tfProj.selectedPackagingType = .testFlight
        let tfBinding = PostBuildWorkflowBinding.resolveForBuildLaunch(project: tfProj, isQueuedBuild: false, isArchiveReexport: false)
        XCTAssertNil(tfBinding.autoInstallDeviceID, "TestFlight must hard-disable post-build auto-install")

        let queueBinding = PostBuildWorkflowBinding.resolveForBuildLaunch(project: proj, isQueuedBuild: true, isArchiveReexport: false)
        XCTAssertNil(queueBinding.autoInstallDeviceID)
        XCTAssertFalse(queueBinding.focusNetworkCapture)

        let reexportBinding = PostBuildWorkflowBinding.resolveForBuildLaunch(project: proj, isQueuedBuild: false, isArchiveReexport: true)
        XCTAssertNil(reexportBinding.autoInstallDeviceID)
        XCTAssertFalse(reexportBinding.focusNetworkCapture)

        // 2. 正常单次开发包：原绑定设备 DEV-A 处于离线态（isAvailableNow == false），即使仍在已配对列表且 DEV-B 在线，也绝不安装或改投！
        let devAOffline = ConnectedIOSDevice(identifier: "DEV-A", udid: "UDID-A", name: "iPhone A", model: "iPhone", osVersion: "26.0", transport: "wired", isAvailableNow: false, connectionState: .offline)
        let devA = ConnectedIOSDevice(identifier: "DEV-A", udid: "UDID-A", name: "iPhone A", model: "iPhone", osVersion: "26.0", transport: "wired", isAvailableNow: true, connectionState: .coreDeviceReady)
        let devB = ConnectedIOSDevice(identifier: "DEV-B", udid: "UDID-B", name: "iPhone B", model: "iPhone", osVersion: "26.0", transport: "wired", isAvailableNow: true, connectionState: .coreDeviceReady)
        store.deviceHub.devices = [devAOffline, devB] // DEV-A 离线，仅 DEV-B 在线

        var installedTargets: [(String, String)] = []
        store.postBuildInstallerOverride = { ipa, device in
            installedTargets.append((ipa, device.identifier))
            return (true, "installed")
        }

        let binding = PostBuildWorkflowBinding.resolveForBuildLaunch(project: proj, isQueuedBuild: false, isArchiveReexport: false)
        XCTAssertEqual(binding.autoInstallDeviceID, "DEV-A")

        let record = BuildRecord(
            projectID: proj.id, projectName: "WorkflowApp", bundleIdentifier: "com.demo.wf",
            scheme: "WorkflowApp", configuration: "Debug", packagingType: .development,
            version: "1.0.0", buildNumber: "10", gitBranch: "main", changelog: "",
            startedAt: Date().addingTimeInterval(-30), finishedAt: Date(), status: .succeeded,
            ipaPath: "/tmp/workflow-app.ipa"
        )
        await store.executePostBuildWorkflow(binding: binding, record: record)
        XCTAssertTrue(installedTargets.isEmpty, "Must NEVER reroute install to DEV-B when bound DEV-A is unplugged")

        // 3. 原绑定设备 DEV-A 在线：精确安装至 DEV-A 并自动切换聚焦到本次构建工程的网络抓包页
        store.deviceHub.devices = [devB, devA]
        let otherProj = IOSProjectRecord(rootPath: "/tmp/other-app")
        store.projects.append(otherProj)
        store.selectedProjectID = otherProj.id // 模拟构建期间用户切去了别的工程

        await store.executePostBuildWorkflow(binding: binding, record: record)
        XCTAssertEqual(installedTargets.count, 1)
        XCTAssertEqual(installedTargets.first?.0, "/tmp/workflow-app.ipa")
        XCTAssertEqual(installedTargets.first?.1, "DEV-A")
        XCTAssertEqual(store.selectedTab, .networkDebugger)
        XCTAssertEqual(store.selectedProjectID, proj.id, "Must focus the built project's capture domains, not the unrelated switched project")
        XCTAssertEqual(store.networkCapture.focusFilter, .projectOnly)
    }

    // MARK: - 2. R3.3 BuildRecord 同比元数据兼容、严格同条件基线对比与就地自愈诊断

    func testBuildTimingComparisonStrictBaselineMatchingAndLegacyRecordCompatibility() throws {
        let projectID = UUID()
        let t0 = Date(timeIntervalSince1970: 1_750_000_000)

        func makeRec(
            offsetSec: TimeInterval,
            scheme: String = "App",
            config: String = "Release",
            archiveSec: Double = 60,
            usedClean: Bool? = false,
            devDir: String? = "",
            isReexport: Bool? = false,
            retainedArchivePath: String? = nil
        ) -> BuildRecord {
            BuildRecord(
                projectID: projectID, projectName: "App", bundleIdentifier: "com.demo.app",
                scheme: scheme, configuration: config, packagingType: .adHoc,
                version: "1.0.0", buildNumber: "1", gitBranch: "main", changelog: "",
                startedAt: t0.addingTimeInterval(offsetSec),
                finishedAt: t0.addingTimeInterval(offsetSec + archiveSec + 10),
                status: .succeeded,
                stageTimings: [
                    BuildStageTiming(stage: .prepare, durationSeconds: 5, succeeded: true),
                    BuildStageTiming(stage: .archive, durationSeconds: archiveSec, succeeded: true),
                    BuildStageTiming(stage: .exportIPA, durationSeconds: 5, succeeded: true)
                ],
                retainedArchivePath: retainedArchivePath,
                usedCleanBuild: usedClean,
                developerDirUsed: devDir,
                isArchiveReexport: isReexport
            )
        }

        // 1. 旧记录缺少元数据（usedCleanBuild == nil / isArchiveReexport == nil）必须标「暂无可比基线」，绝不按 0 估算
        let legacyJSON = """
        {
          "id": "22222222-3333-4444-5555-666666666666",
          "projectID": "\(projectID.uuidString)",
          "projectName": "App",
          "scheme": "App",
          "configuration": "Release",
          "status": "succeeded"
        }
        """
        let decodedLegacy = try JSONDecoder().decode(BuildRecord.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(decodedLegacy.usedCleanBuild)
        XCTAssertNil(decodedLegacy.developerDirUsed)
        XCTAssertNil(decodedLegacy.isArchiveReexport)
        if case .unavailable = BuildTimingComparisonService.compare(current: decodedLegacy, against: []) {
        } else {
            XCTFail("Legacy record without comparability metadata must report unavailable")
        }

        // 2. 带有 retainedArchivePath 的普通全量编译（isArchiveReexport == false）可正常参与对比，绝不从 retainedArchivePath 误判为重导！
        let baseNormal = makeRec(offsetSec: 0, archiveSec: 80, usedClean: false, devDir: "", isReexport: false, retainedArchivePath: "/tmp/Latest.xcarchive")
        let cleanRun = makeRec(offsetSec: 300, archiveSec: 120, usedClean: true, devDir: "", isReexport: false)
        let otherXcode = makeRec(offsetSec: 600, archiveSec: 50, usedClean: false, devDir: "/Applications/Xcode27.app/Contents/Developer", isReexport: false)
        let reexportRun = makeRec(offsetSec: 900, archiveSec: 8, usedClean: false, devDir: "", isReexport: true)
        let currentNormal = makeRec(offsetSec: 1200, archiveSec: 65, usedClean: false, devDir: "", isReexport: false, retainedArchivePath: "/tmp/Latest.xcarchive")

        let history = [currentNormal, reexportRun, otherXcode, cleanRun, baseNormal]

        // 重导记录必须排除
        if case .unavailable = BuildTimingComparisonService.compare(current: reexportRun, against: history) {
        } else {
            XCTFail("Archive reexport must be excluded from build timing comparison")
        }

        // currentNormal 必须跳过 reexportRun、otherXcode、cleanRun，精准命中同条件的 baseNormal（80s -> 65s，快 15.0s）
        let cmp = BuildTimingComparisonService.compare(current: currentNormal, against: history)
        switch cmp {
        case .compared(let baselineID, _, let currTotal, let baseTotal, let delta, _, let stages):
            XCTAssertEqual(baselineID, baseNormal.id)
            XCTAssertEqual(currTotal, 75, accuracy: 0.01)
            XCTAssertEqual(baseTotal, 90, accuracy: 0.01)
            XCTAssertEqual(delta, -15, accuracy: 0.01)
            XCTAssertTrue(cmp.isImprovement)
            XCTAssertEqual(cmp.compactBadgeText, "比上次快 15.0s")
            XCTAssertEqual(stages.first(where: { $0.id == String(BuildStage.archive.rawValue) })?.deltaSeconds ?? 0, -15, accuracy: 0.01)
        case .unavailable(let reason):
            XCTFail("Expected comparable baseline, got unavailable: \(reason)")
        }

        // 3. R3.3 就地自愈诊断规则：占锁建议清理隔离缓存重试，CommandLineTools 建议复制 xcode-select 命令
        let lockDiags = BuildDiagnosticService.analyze(
            errorSummary: "database is locked",
            logText: "error: accessing build database build.db: database is locked",
            failedStage: .archive
        )
        XCTAssertTrue(lockDiags.contains(where: { $0.suggestCleanIsolatedCacheRetry }))

        let cltDiags = BuildDiagnosticService.analyze(
            errorSummary: "xcodebuild failed",
            logText: "xcode-select: error: tool 'xcodebuild' requires Xcode, but active developer directory '/Library/Developer/CommandLineTools' is a command line tools instance",
            failedStage: .prepare
        )
        XCTAssertTrue(cltDiags.contains(where: { $0.suggestCopyXcodeSelectFix }))
    }

    // MARK: - 3. 会话快照预算（≤5 份 / ≤32 MiB）、HAR 仅元数据、逻辑路径聚合、空数组/截断标「未知」与剔除断点/限速耗时

    func testSessionSnapshotVaultBudgetHARMetadataOnlySchemaDiffAndTimingExclusions() {
        var vault = NetworkSessionSnapshotVault()
        func makeEntry(
            path: String,
            status: Int = 200,
            durationMs: Int = 100,
            jsonBody: String = #"{"id":1,"name":"demo"}"#,
            truncated: Bool = false,
            hitBP: Bool = false,
            throttled: Bool = false
        ) -> NetworkCaptureEntry {
            NetworkCaptureEntry(
                method: "GET",
                scheme: "https",
                host: "api.example.com",
                port: 443,
                path: path,
                statusCode: status,
                durationMs: durationMs,
                responseHeaders: [("Content-Type", "application/json")],
                responseBodyData: Data(jsonBody.utf8),
                responseBodyTruncated: truncated,
                totalResponseBytes: Int64(jsonBody.utf8.count),
                kind: .httpsDecrypted,
                mappedTargetURL: "https://staging-internal.example.com\(path)",
                wasBreakpointIntercepted: hitBP,
                wasThrottled: throttled
            )
        }

        // 1. 超过 5 份上限自动淘汰最旧快照
        for i in 1...7 {
            _ = vault.saveLiveSnapshot(name: "snap-\(i)", entries: [makeEntry(path: "/v1/items/\(i)")])
        }
        XCTAssertEqual(vault.snapshots.count, NetworkSessionSnapshotVault.maxSnapshots)
        XCTAssertLessThanOrEqual(vault.totalEstimatedBytes, NetworkSessionSnapshotVault.maxTotalBytes)

        // 2. 路径归一化按映射前原始 host/path 聚合，排除断点与限速样本，检测 JSON Schema 变更与空数组「未知」
        let baseEntries = [
            makeEntry(path: "/v1/orders/101", durationMs: 120, jsonBody: #"{"orderId":1,"amount":10,"legacy":true}"#),
            makeEntry(path: "/v1/orders/102", durationMs: 140, jsonBody: #"{"orderId":2,"amount":20,"legacy":true}"#),
            makeEntry(path: "/v1/orders/103", durationMs: 9000, jsonBody: #"{"orderId":3,"amount":30,"legacy":true}"#, hitBP: true),
            makeEntry(path: "/v1/empty", durationMs: 50, jsonBody: "[]"),
            makeEntry(path: "/v1/empty", durationMs: 60, jsonBody: "[]")
        ]
        let compEntries = [
            makeEntry(path: "/v1/orders/201", durationMs: 150, jsonBody: #"{"orderId":1,"amount":"10.00","currency":"CNY"}"#),
            makeEntry(path: "/v1/orders/202", durationMs: 170, jsonBody: #"{"orderId":2,"amount":"20.00","currency":"CNY"}"#),
            makeEntry(path: "/v1/orders/203", durationMs: 8000, jsonBody: #"{"orderId":3,"amount":"30.00","currency":"CNY"}"#, throttled: true),
            makeEntry(path: "/v1/empty", durationMs: 55, jsonBody: "[]"),
            makeEntry(path: "/v1/empty", durationMs: 65, jsonBody: "[]")
        ]
        let s1 = NetworkSessionSnapshot(name: "Before", source: .liveMemory, estimatedBytes: 2048, entries: baseEntries)
        let s2 = NetworkSessionSnapshot(name: "After", source: .liveMemory, estimatedBytes: 2048, entries: compEntries)
        let report = NetworkSessionDiffEngine.compare(baseline: s1, comparison: s2)
        XCTAssertFalse(report.isMetadataOnly)

        guard let ordersRow = report.rows.first(where: { $0.key.normalizedPath == "/v1/orders/:id" }) else {
            return XCTFail("Expected normalized /v1/orders/:id row")
        }
        XCTAssertEqual(ordersRow.key.host, "api.example.com", "Must aggregate by pre-Map-Remote original host")
        // 断点(9000ms)与限速(8000ms)必须从耗时统计剔除：120/140 中位 140 -> 150/170 中位 170 (+30ms)
        if case .compared(let baseMed, let compMed, let delta) = ordersRow.timingDiff {
            XCTAssertEqual(baseMed, 140)
            XCTAssertEqual(compMed, 170)
            XCTAssertEqual(delta, 30)
        } else {
            XCTFail("Expected compared timing diff excluding breakpoint/throttled samples")
        }
        if case .changed(let added, let removed, let types) = ordersRow.schemaDiff {
            XCTAssertTrue(added.contains("$.currency"))
            XCTAssertTrue(removed.contains("$.legacy"))
            XCTAssertTrue(types.contains(where: { $0.contains("$.amount") }))
        } else {
            XCTFail("Expected JSON schema diff changes")
        }

        // 空数组必须诚实标「未知」，绝不谎报一致
        guard let emptyRow = report.rows.first(where: { $0.key.normalizedPath == "/v1/empty" }) else {
            return XCTFail("Expected /v1/empty row")
        }
        if case .unknown = emptyRow.schemaDiff {
        } else {
            XCTFail("Empty JSON array must report unknown schema, not identical")
        }

        // 嵌套空数组与顶层空数组均必须诚实标「未知」，绝不谎报一致或误报类型变更
        let nestedEmptySnap1 = NetworkSessionSnapshot(name: "N1", source: .liveMemory, estimatedBytes: 512, entries: [
            makeEntry(path: "/v1/nested-empty", jsonBody: #"{"code":0,"items":[]}"#)
        ])
        let nestedEmptySnap2 = NetworkSessionSnapshot(name: "N2", source: .liveMemory, estimatedBytes: 512, entries: [
            makeEntry(path: "/v1/nested-empty", jsonBody: #"{"code":0,"items":[]}"#)
        ])
        let nestedEmptyReport = NetworkSessionDiffEngine.compare(baseline: nestedEmptySnap1, comparison: nestedEmptySnap2)
        if let row = nestedEmptyReport.rows.first, case .unknown = row.schemaDiff {
        } else {
            XCTFail("Nested empty JSON array must report unknown schema, not identical")
        }

        // 3. HAR 快照强制仅元数据对比
        let harSnapshot = NetworkSessionSnapshot(name: "HAR", source: .importedHAR, estimatedBytes: 1024, entries: baseEntries)
        let harReport = NetworkSessionDiffEngine.compare(baseline: harSnapshot, comparison: s2)
        XCTAssertTrue(harReport.isMetadataOnly)
        XCTAssertTrue(harReport.rows.allSatisfy { $0.schemaDiff == .metadataOnlyHAR })
    }

    // MARK: - 4. 抓包异常严格白名单直推模板：绝不泄露正文/凭据/Query/原始错误/本地路径，且强制转义群提及

    func testNetworkAnomalyAllowlistStripsSecretsAndEscapesMentions() {
        let entry = NetworkCaptureEntry(
            method: "POST",
            scheme: "https",
            host: "user:topsecret@api.example.com",
            port: 443,
            path: "/v2/users/550e8400-e29b-41d4-a716-446655440000/phone/13800138000/token/shortTok9/ZXlKaGJHY2%3D%3D/@all/<at id=all>/<!channel>?access_token=SECRET_TOKEN_999",
            query: "access_token=SECRET_TOKEN_999&session=COOKIE_XYZ",
            statusCode: 503,
            durationMs: 2480,
            requestHeaders: [("Authorization", "Bearer ULTRA_SECRET_JWT"), ("Cookie", "sid=MY_SECRET_COOKIE")],
            requestBodyData: Data(#"{"password":"MyPassword123"}"#.utf8),
            responseBodyData: Data(#"{"internalStack":"/tmp/private/source.swift:99"}"#.utf8),
            kind: .httpsDecrypted,
            errorMessage: "NSURLErrorDomain raw localizedDescription /var/folders/secret/path"
        )

        let report = NetworkAnomalyReport.from(entry: entry)
        XCTAssertEqual(report.errorCategory, .http5xx)
        XCTAssertEqual(report.method, "POST")
        XCTAssertEqual(report.statusCode, 503)

        let rendered = report.renderOutgoingMessage()
        let fullText = rendered.title + "\n" + rendered.markdownBody

        // 严禁透传任何敏感数据与原始错误/路径
        for forbidden in [
            "topsecret", "SECRET_TOKEN_999", "COOKIE_XYZ", "ULTRA_SECRET_JWT",
            "MY_SECRET_COOKIE", "MyPassword123", "/tmp/private/source.swift",
            "NSURLErrorDomain", "/var/folders/secret", "550e8400-e29b-41d4-a716-446655440000",
            "13800138000", "shortTok9", "ZXlKaGJHY2"
        ] {
            XCTAssertFalse(fullText.contains(forbidden), "Allowlist report must NEVER leak: \(forbidden)")
        }

        // 严禁保留未转义的群提及语法
        XCTAssertFalse(fullText.contains("<at"), "Must escape Feishu <at mention syntax")
        XCTAssertFalse(fullText.contains("<!channel>"), "Must escape Slack <!channel> mention syntax")
        XCTAssertFalse(fullText.contains("@all"), "Must neutralize raw @all mention syntax")
    }

    // MARK: - 5. 侧边栏辅助工具精简（隐藏仅影响常驻显示，经快捷键/⌘K 进入时临时高亮，离开即恢复隐藏）

    func testSidebarToolHidingTemporarilyShowsActiveHiddenTabAndPersistsSafely() {
        let store = AppStore(inMemoryOnly: true)
        store.selectedTab = .overview
        XCTAssertTrue(store.isSidebarTabVisible(.networkDebugger))

        // 隐藏核心工程页签必须被忽略（保护核心导航不可丢失）
        store.setSidebarTabHidden(.build, hidden: true)
        XCTAssertTrue(store.isSidebarTabVisible(.build))

        // 隐藏辅助工具页签后：在概览页时侧边栏不可见；导航至该页签时临时高亮显示；离开后再次隐藏
        store.setSidebarTabHidden(.networkDebugger, hidden: true)
        XCTAssertFalse(store.isSidebarTabVisible(.networkDebugger))

        store.navigate(to: .networkDebugger)
        XCTAssertEqual(store.selectedTab, .networkDebugger)
        XCTAssertTrue(store.isSidebarTabVisible(.networkDebugger), "Active hidden tool tab must temporarily appear in sidebar")

        store.navigate(to: .overview)
        XCTAssertFalse(store.isSidebarTabVisible(.networkDebugger), "Leaving hidden tool tab must restore hidden state")

        // 持久化往返兼容
        let persisted = store.makeCurrentPersistedState()
        XCTAssertEqual(persisted.hiddenSidebarTabRawValues, [WorkspaceTab.networkDebugger.rawValue])

        store.restoreAllHiddenSidebarTabs()
        XCTAssertTrue(store.isSidebarTabVisible(.networkDebugger))
    }
}
