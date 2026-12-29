import XCTest
import SwiftUI
import os
@testable import IPABuilder

@MainActor
final class DeliverySafetyTests: XCTestCase {
    func testDuplicateAndForgedApprovals() throws {
        for suffix in ["project=a&Project=b", "project=a&approved=true", "preset=a&token=b", "project=%00"] {
            let url = try XCTUnwrap(URL(string: "ipabuilder://build?" + suffix))
            XCTAssertNil(CLIBridgeService.parseURL(url))
        }
    }

    func testUnknownSurvivesRestartAndSuccessCannotRepeat() throws {
        var state = DeliveryState()
        let record = UUID()
        _ = try state.reserve(recordID: record, target: "a", action: "分发", body: "内容")
        let data = try JSONEncoder().encode(state)
        var loaded = try JSONDecoder().decode(DeliveryState.self, from: data)
        XCTAssertThrowsError(try loaded.reserve(recordID: UUID(), target: "a", action: "分发", body: "修改"))
        loaded.attempts[0].confirmed = true
        XCTAssertThrowsError(try loaded.reserve(recordID: record, target: "a", action: "分发", body: "修改"))
        _ = try loaded.reserve(recordID: record, target: "b", action: "分发", body: "内容")
        XCTAssertEqual(loaded.attempts.map(\.sequence), [1, 2])
    }

    func testTargetScopeSurvivesRotationButNotAccountChange() throws {
        var profile = DistributionProfile(name: "fixture", platform: .pgyer)
        XCTAssertFalse(profile.identifiedDestination)
        profile.deliveryAccount = "team"
        profile.deliveryApplication = "app"
        XCTAssertTrue(profile.identifiedDestination)
        let original = profile.destinationIdentity
        profile.name = "renamed"
        profile.pgyerAPIKey = UUID().uuidString
        XCTAssertEqual(profile.destinationIdentity, original)
        profile.deliveryAccount = "other"
        XCTAssertNotEqual(profile.destinationIdentity, original)
        let decoded = try JSONDecoder().decode(DistributionProfile.self, from: JSONEncoder().encode(profile))
        XCTAssertEqual(decoded.destinationIdentity, profile.destinationIdentity)
    }

    func testMigrationBackupRejectsLowSpaceAndDrift() throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: directory) }
        let state = directory.appendingPathComponent("state")
        let companion = directory.appendingPathComponent("fixture")
        let backup = directory.appendingPathComponent("copy")
        let bytes = Data("{}".utf8)
        try bytes.write(to: state)
        try Data("fixture".utf8).write(to: companion)
        XCTAssertThrowsError(try DeliveryMigrationBackup.capture(state: state, bytes: bytes, companions: [companion], destination: backup, capacity: 1))
        XCTAssertThrowsError(try DeliveryMigrationBackup.capture(state: state, bytes: Data(), companions: [companion], destination: backup))
        XCTAssertFalse(fm.fileExists(atPath: backup.path))
        try DeliveryMigrationBackup.capture(state: state, bytes: bytes, companions: [companion], destination: backup)
        XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent("state")), bytes)
        XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent("fixture")), try Data(contentsOf: companion))
    }

    func testLegacyAndFutureState() throws {
        let state = try JSONDecoder().decode(PersistedState.self, from: Data("{}".utf8))
        XCTAssertTrue(state.deliveryState.templates.isEmpty)
        var future = state
        future.deliveryState.schema += 1
        XCTAssertThrowsError(try JSONDecoder().decode(PersistedState.self, from: JSONEncoder().encode(future)))
    }

    func testLeaseAndContentDrift() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        XCTAssertNil(RepositoryLease.activeOperation(for: root.path))
        do {
            let lease = try RepositoryLease(directory: root.path, operation: "示例工程 · 本地构建")
            try withExtendedLifetime(lease) {
                XCTAssertEqual(RepositoryLease.activeOperation(for: root.path), "示例工程 · 本地构建")
                XCTAssertThrowsError(try RepositoryLease(directory: root.path)) { error in
                    XCTAssertTrue(error.localizedDescription.contains("示例工程 · 本地构建"))
                }
            }
        }
        XCTAssertNil(RepositoryLease.activeOperation(for: root.path))
        let path = root.appendingPathComponent(".ignored")
        try Data("abc".utf8).write(to: path)
        let first = try RepositorySession.digest(root.path)
        try Data("xyz".utf8).write(to: path)
        XCTAssertNotEqual(first, try RepositorySession.digest(root.path))
    }

    func testChildProcessTreeTerminatedOnCancel() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let pidFile = dir.appendingPathComponent("child.pid")
        let box = ProcessCancellationBox()
        let runner = Task {
            await ShellRunner.run(
                executable: "/bin/sh",
                arguments: ["-c", "sleep 30 & echo $! > \"$1\"; wait", "fixture", pidFile.path],
                cancellationBox: box
            )
        }
        for _ in 0..<100 where !fm.fileExists(atPath: pidFile.path) {
            try await Task.sleep(for: .milliseconds(25))
        }
        let childPIDString = try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let childPID = try XCTUnwrap(pid_t(childPIDString))
        XCTAssertEqual(kill(childPID, 0), 0)
        box.cancel()
        _ = await runner.value
        for _ in 0..<60 where kill(childPID, 0) == 0 {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertNotEqual(kill(childPID, 0), 0, "取消任务后子进程树不得残留运行")
    }

    func testTrappedGrandchildKilledAndPipesDoNotHangOnCancel() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let pidFile = dir.appendingPathComponent("grandchild.pid")
        let box = ProcessCancellationBox()
        let startedAt = ContinuousClock.now
        let runner = Task {
            await ShellRunner.run(
                executable: "/bin/sh",
                arguments: ["-c", "/bin/sh -c 'trap \"\" TERM; echo $$ > \"$1\"; sleep 30' inner \"$1\" & wait", "fixture", pidFile.path],
                cancellationBox: box
            )
        }
        for _ in 0..<100 where !fm.fileExists(atPath: pidFile.path) {
            try await Task.sleep(for: .milliseconds(25))
        }
        let grandPIDString = try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let grandPID = try XCTUnwrap(pid_t(grandPIDString))
        XCTAssertEqual(kill(grandPID, 0), 0)
        box.cancel()
        _ = await runner.value
        let elapsed = ContinuousClock.now - startedAt
        XCTAssertLessThan(elapsed, .seconds(6), "取消捕获 SIGTERM 的孙进程后管道不得永久挂起")
        for _ in 0..<60 where kill(grandPID, 0) == 0 {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertNotEqual(kill(grandPID, 0), 0, "捕获 SIGTERM 且父进程先退出的孙进程必须被 SIGKILL 回收")
    }

    func testBaselineReviewActionAndSPMLockCachedReadiness() throws {
        let store = AppStore(inMemoryOnly: true)
        let recordID = UUID()
        let projectID = UUID()
        let record = BuildRecord(
            id: recordID,
            projectID: projectID,
            projectName: "Demo",
            bundleIdentifier: "com.example.demo",
            scheme: "Demo",
            configuration: "Release",
            packagingType: .adHoc,
            version: "1.2.0",
            buildNumber: "12",
            gitBranch: "main",
            changelog: "",
            startedAt: Date(),
            finishedAt: Date(),
            status: .succeeded
        )
        store.buildHistory = [record]
        var baseline = DeliveryBaseline()
        baseline.accept(record: UUID(), sequence: 1, forward: nil, trusted: true)
        baseline.accept(record: recordID, sequence: 2, forward: false, trusted: true)
        let targetKey = "target-key-rollback"
        store.deliveryState.baselines = [targetKey: baseline]
        XCTAssertTrue(store.deliveryState.baselines?[targetKey]?.requiresReview == true)

        // 1. 来源不可信时必须拒绝解除比较锁
        XCTAssertFalse(store.reviewDeliveryBaseline(targetKey: targetKey, recordID: recordID, expectedRevision: baseline.revision, trusted: false) { _ in true })
        XCTAssertTrue(store.deliveryState.baselines?[targetKey]?.requiresReview == true)
        // 2. 陈旧修订号必须拒绝
        XCTAssertFalse(store.reviewDeliveryBaseline(targetKey: targetKey, recordID: recordID, expectedRevision: baseline.revision - 1, trusted: true) { _ in true })
        // 3. 可信来源且修订号匹配并人工确认后成功解锁并递增修订号
        XCTAssertTrue(store.reviewDeliveryBaseline(targetKey: targetKey, recordID: recordID, expectedRevision: baseline.revision, trusted: true) { $0.contains("1.2.0") })
        XCTAssertEqual(store.deliveryState.baselines?[targetKey]?.requiresReview, false)
        XCTAssertEqual(store.deliveryState.baselines?[targetKey]?.comparisonRecord, recordID)
        XCTAssertEqual(store.deliveryState.baselines?[targetKey]?.revision, baseline.revision + 1)

        // m-1: DependencyStatus 旧版 JSON 兼容解码 + readinessReport 仅消费缓存的 SPM 锁状态，不同步读盘
        let legacyDep = try JSONDecoder().decode(DependencyStatus.self, from: Data("{\"usesSPM\":true}".utf8))
        XCTAssertTrue(legacyDep.usesSPM)
        XCTAssertFalse(legacyDep.spmLockValidated)
        XCTAssertNil(legacyDep.spmLockDigest)
        var scan = ProjectScanResult(
            projectRootPath: "/nonexistent/cached-spm",
            iosProjectDirectory: "/nonexistent/cached-spm",
            xcodeprojPath: "/nonexistent/cached-spm/Demo.xcodeproj",
            projectName: "Demo",
            displayName: "Demo",
            bundleIdentifier: "com.example.demo",
            marketingVersion: "1.0.0",
            buildNumber: "1",
            primarySchemes: ["Demo"],
            allSchemes: ["Demo"],
            configurations: ["Debug"],
            dependencyStatus: DependencyStatus(usesSPM: true, spmLockValidated: true, spmLockDigest: nil),
            activeScheme: "Demo",
            activeConfiguration: "Debug"
        )
        scan.gitInfo = GitRepositoryInfo(isGitRepo: false)
        let project = IOSProjectRecord(rootPath: "/nonexistent/cached-spm", lastScan: scan)
        let report = store.readinessReport(for: project)
        XCTAssertTrue(report.blockers.contains(where: { $0.id == "spm-lock" }))
    }

    func testImmediateEnqueueThenDequeueWaitsForInputCapture() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("queue-race-\(UUID().uuidString)")
        let repoDir = dir.appendingPathComponent("proj")
        try fm.createDirectory(at: repoDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        try Data("sample".utf8).write(to: repoDir.appendingPathComponent("App.swift"))
        let store = AppStore(storageDirectory: dir) {
            SigningAssetLoadSnapshot(
                profiles: .loaded(items: [], partialFailures: 0),
                identities: .loaded(items: [], partialFailures: 0),
                teams: .loaded(items: [], partialFailures: 0)
            )
        }
        store.toolchainInfo.hasXcodebuild = true
        var scan = ProjectScanResult(
            projectRootPath: repoDir.path,
            iosProjectDirectory: repoDir.path,
            xcodeprojPath: repoDir.appendingPathComponent("Demo.xcodeproj").path,
            projectName: "Demo",
            displayName: "Demo",
            bundleIdentifier: "com.example.demo",
            marketingVersion: "1.0.0",
            buildNumber: "1",
            primarySchemes: ["Demo"],
            allSchemes: ["Demo"],
            configurations: ["Debug"],
            activeScheme: "Demo",
            activeConfiguration: "Debug"
        )
        scan.gitInfo = GitRepositoryInfo(isGitRepo: false)
        var project = IOSProjectRecord(rootPath: repoDir.path, lastScan: scan)
        project.selectedScheme = "Demo"
        project.selectedConfiguration = "Debug"
        project.selectedPackagingType = .development
        store.projects = [project]

        // 非内存模式立即入队并紧接调用出队：不能静默将 isQueueSessionActive 置 false 卡死在 .queued
        let item = try XCTUnwrap(store.enqueueBuild(projectID: project.id, packagingType: .development, autoStart: false))
        store.dequeueAndStartNextBuildIfNeeded()
        for _ in 0..<200 where store.isCapturingQueueInput(for: item.id) || store.isWaitingSigningGateForQueue || store.isBuildLaunchBusy {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotEqual(store.buildQueue.first?.note, "尚未取得输入摘要，请稍后再试或重新入队")
    }

    func testTemplateDuplicateNameRejectionAndBuildInputRepair() throws {
        let projectID = UUID()
        let preset = BuildPreset(
            name: "测试方案",
            packagingType: .development,
            scheme: "Demo",
            configuration: "Debug",
            signingMode: .automatic,
            fastPackForDev: false,
            cleanBeforeBuild: false,
            autoIncrementBuild: false,
            namingRule: .appVersionBuild,
            selectedDistributionID: nil,
            selectedBotIDs: []
        )
        let row = try BuildTemplate.Row(projectID: projectID, preset: preset)
        var state = DeliveryState()
        let first = try state.saveTemplate(BuildTemplate(name: " 每日回归 ", rows: [row]))
        XCTAssertEqual(first.name, "每日回归")
        XCTAssertEqual(first.revision, 1)
        // 同 ID 允许更新并递增版本
        let updated = try state.saveTemplate(first)
        XCTAssertEqual(updated.revision, 2)
        // 不同 ID 同名（忽略大小写和前后空白）必须拒绝，不能覆盖替换
        XCTAssertThrowsError(try state.saveTemplate(BuildTemplate(name: "每日回归", rows: [row])))
        XCTAssertThrowsError(try state.saveTemplate(BuildTemplate(name: "   ", rows: [row])))
        XCTAssertThrowsError(try state.saveTemplate(BuildTemplate(name: "空模板", rows: [])))
        XCTAssertEqual(state.templates.count, 1)

        // ENV-03: 校验高级参数就地修复及陈旧工程代次拒绝
        let store = AppStore(inMemoryOnly: true)
        var scan = ProjectScanResult(
            projectRootPath: "/tmp/env03-fixture",
            iosProjectDirectory: "/tmp/env03-fixture",
            xcodeprojPath: "/tmp/env03-fixture/Demo.xcodeproj",
            projectName: "Demo",
            displayName: "Demo",
            bundleIdentifier: "com.example.demo",
            marketingVersion: "1.0.0",
            buildNumber: "10",
            primarySchemes: ["Demo"],
            allSchemes: ["Demo"],
            configurations: ["Debug", "Release"],
            activeScheme: "Demo",
            activeConfiguration: "Debug"
        )
        scan.gitInfo = GitRepositoryInfo(isGitRepo: false)
        let project = IOSProjectRecord(rootPath: "/tmp/env03-fixture", lastScan: scan)
        store.projects = [project]
        try store.repairBuildInput(project, arguments: "SWIFT_OPTIMIZATION_LEVEL=-Onone", increment: .injectOnly)
        XCTAssertEqual(store.projects.first?.extraXcodebuildArgs, "SWIFT_OPTIMIZATION_LEVEL=-Onone")
        XCTAssertEqual(store.projects.first?.buildIncrementStrategy, .injectOnly)
        // 旧快照 project 已过期，不能覆盖新配置
        XCTAssertThrowsError(try store.repairBuildInput(project, arguments: "", increment: .none))
        // 非法编译参数必须被拒绝
        let latest = try XCTUnwrap(store.projects.first)
        XCTAssertThrowsError(try store.repairBuildInput(latest, arguments: "-scheme Hijack", increment: .none))
    }

    func testRepositoryFocusAndLargeList() throws {
        let model = RepositoryPanelModel()
        model.action = .diff
        model.value = "file"
        model.action = .commit
        XCTAssertEqual(model.value, "")
        let rows = (0..<10_000).map { "Module/Source/\($0).swift" }
        let host = NSHostingView(rootView: RepositoryFileColumn(title: "工作区", paths: rows, staged: false,
                                                               selected: .constant(nil)) { _, _ in XCTFail("不应写入") })
        let size = CGSize(width: 360, height: 320)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        window.recalculateKeyViewLoop()
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }
        let table = try XCTUnwrap(descendants(host).compactMap { $0 as? NSTableView }.first)
        XCTAssertEqual(table.numberOfRows, rows.count)
        XCTAssertTrue(window.makeFirstResponder(table))
        XCTAssertTrue(window.firstResponder === table)
        XCTAssertFalse(table.accessibilityRows()?.isEmpty ?? true)
        let first = table.visibleRect.minY
        let begin = ProcessInfo.processInfo.systemUptime
        for target in stride(from: 100, through: 9900, by: 100) {
            table.scrollRowToVisible(target)
            table.layoutSubtreeIfNeeded()
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - begin
        XCTAssertGreaterThan(table.visibleRect.minY, first)
        XCTAssertLessThan(table.subviews.count, 500)
        if let path = ProcessInfo.processInfo.environment["DELIVERY_LAYOUT_DIRECTORY"], path.hasPrefix("/tmp/ipabuilder-review.") {
            let metrics = ["scrollSeconds": elapsed, "rows": Double(table.numberOfRows), "views": Double(table.subviews.count)]
            try JSONEncoder().encode(metrics).write(to: URL(fileURLWithPath: path).appendingPathComponent("large-list.json"))
        }
    }

    func testReviewedRangeOwnershipAndRevision() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = root.appendingPathComponent("App")
        let shared = root.appendingPathComponent("Shared")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: shared, withIntermediateDirectories: true)
        try await RepositorySession.initialize(root, name: "main", remote: nil)
        let repo = try await RepositorySession.open(root.path)
        func commit(_ path: URL, _ message: String) async throws -> String {
            try Data(message.utf8).write(to: path)
            _ = try await repo.git(["add", "--all"])
            _ = try await repo.git(["-c", "user.name=Fixture", "-c", "user.email=test@example.invalid", "commit", "-m", message])
            return try await repo.git(["rev-parse", "HEAD"])
        }
        let start = try await commit(app.appendingPathComponent("a"), "base")
        _ = try await commit(shared.appendingPathComponent("file"), "feat: shared")
        _ = try await commit(app.appendingPathComponent("Package.resolved"), "fix: improve navigation")
        let end = try await commit(app.appendingPathComponent("b"), "fix: improve navigation")
        let result = try await ReviewedRange.read(root: app.path, start: start, end: end)
        XCTAssertTrue(result.evidence.contains("共享模块候选"))
        XCTAssertTrue(result.evidence.contains("归属待核对"))
        XCTAssertTrue(result.evidence.contains("依赖锁"))
        XCTAssertTrue(result.evidence.contains("重复"))
        XCTAssertFalse(result.notes.contains("shared"))
        XCTAssertTrue(result.notes.contains("improve navigation"))
        var state = DeliveryState()
        state.drafts["B"] = "乙"
        try state.saveRange(key: "A", expected: nil, original: "甲", result: result)
        let restored = try JSONDecoder().decode(DeliveryState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(restored.rangeDrafts?["A"]?.previous, "甲")
        XCTAssertEqual(restored.drafts["B"], "乙")
        XCTAssertThrowsError(try state.saveRange(key: "A", expected: nil, original: "甲", result: result))
    }

    func testNotificationScopeKeepsLegacyUnknown() throws {
        var state = DeliveryState()
        let record = UUID()
        let first = UUID()
        _ = try state.reserve(recordID: record, target: "user", action: "邮件通知", deliveryID: first, body: "A")
        XCTAssertThrowsError(try state.reserve(recordID: record, target: "user", action: "邮件通知", deliveryID: first, body: "B"))
        _ = try state.reserve(recordID: record, target: "user", action: "邮件通知", deliveryID: UUID(), body: "B")
        _ = try state.reserve(recordID: record, target: "legacy", action: "邮件通知", body: "A")
        let decoded = try JSONDecoder().decode(DeliveryState.self, from: JSONEncoder().encode(state))
        var restored = decoded
        XCTAssertThrowsError(try restored.reserve(recordID: record, target: "legacy", action: "邮件通知", deliveryID: first, body: "A"))
    }

    func testNativePanels() async throws {
        let store = AppStore(inMemoryOnly: true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await RepositorySession.initialize(root, name: "main", remote: nil)
        try Data("example".utf8).write(to: root.appendingPathComponent("示例工程.swift"))
        var project = IOSProjectRecord(rootPath: root.path)
        let samplePreset = BuildPreset(
            name: "开发调试",
            packagingType: .development,
            scheme: "Example",
            configuration: "Debug",
            signingMode: .automatic,
            fastPackForDev: false,
            cleanBeforeBuild: false,
            autoIncrementBuild: false,
            namingRule: .appVersionBuild,
            selectedDistributionID: nil,
            selectedBotIDs: []
        )
        let releasePreset = BuildPreset(
            name: "灰度内测发布方案",
            packagingType: .adHoc,
            scheme: "ExampleRelease",
            configuration: "Release",
            signingMode: .automatic,
            fastPackForDev: false,
            cleanBeforeBuild: true,
            autoIncrementBuild: false,
            namingRule: .appVersionBuild,
            selectedDistributionID: nil,
            selectedBotIDs: []
        )
        project.presets = [samplePreset, releasePreset]
        let longRoot = root.appendingPathComponent("EnterpriseCommerceSuperAppWorkspaceLongTitleDemo")
        var longProject = IOSProjectRecord(rootPath: longRoot.path)
        longProject.presets = [releasePreset]
        store.projects = [project, longProject]
        var populatedTemplate = BuildTemplate(name: "多工程满态冒烟模板")
        if let row1 = try? BuildTemplate.Row(projectID: project.id, preset: samplePreset),
           let row2 = try? BuildTemplate.Row(projectID: longProject.id, preset: releasePreset) {
            populatedTemplate.rows = [row1, row2]
            if let saved = try? store.deliveryState.saveTemplate(populatedTemplate) {
                populatedTemplate = saved
            }
        }
        store.buildQueue = [
            BuildQueueItem(projectID: project.id, projectName: "示例工程", packagingType: .development, scheme: "Example", configuration: "Debug", presetName: "开发调试", status: .queued, note: "待核对输入后启动"),
            BuildQueueItem(projectID: project.id, projectName: "示例工程", packagingType: .adHoc, scheme: "Example", configuration: "Release", status: .failed, note: "工具链已变更，请重新预检")
        ]
        let cockpitCreds = ASCCredentials(keyID: "FIXTUREKEY", issuerID: "00000000-0000-0000-0000-000000000000", p8KeyPath: "")
        var populatedCockpitSession = ASCCockpitSessionState()
        let cockpitTarget = ASCCockpitTargetKey(credentials: cockpitCreds, bundleID: "com.example.demo")
        _ = populatedCockpitSession.syncTarget(cockpitTarget)
        let cockpitGen = populatedCockpitSession.beginLoad(for: cockpitTarget)
        _ = populatedCockpitSession.applyLoadResult(
            target: cockpitTarget,
            generation: cockpitGen,
            appID: "1234567890",
            builds: [
                ASCBuildSummaryItem(
                    id: "11111111-1111-1111-1111-111111111111",
                    version: "1.8.0",
                    buildNumber: "17",
                    uploadedDate: Date().addingTimeInterval(-3600),
                    processingState: .valid,
                    usesNonExemptEncryption: false,
                    betaReviewState: "READY_FOR_BETA_TESTING",
                    whatsNew: "优化原生 Git 源码安全流与 TestFlight 逐组对账体验",
                    assignedBetaGroups: ["QA 内部回归组", "产品体验组", "外部先锋测试组 Alpha", "合规抽检组"]
                ),
                ASCBuildSummaryItem(
                    id: "22222222-2222-2222-2222-222222222222",
                    version: "1.8.0",
                    buildNumber: "16",
                    uploadedDate: Date().addingTimeInterval(-86400),
                    processingState: .valid,
                    usesNonExemptEncryption: nil,
                    betaReviewState: "WAITING_FOR_BETA_REVIEW",
                    whatsNew: nil,
                    assignedBetaGroups: ["Internal"]
                )
            ],
            betaGroups: ["QA 内部回归组", "产品体验组", "外部先锋测试组 Alpha"]
        )
        let panels: [AnyView] = [
            AnyView(BuildTemplateSheet(store: store, initialDraft: populatedTemplate)),
            AnyView(RepositoryPanel(store: store, project: project)),
            AnyView(BuildQueueSheet(store: store)),
            AnyView(ASCTestFlightCockpitView(
                store: store,
                credentials: cockpitCreds,
                defaultBundleID: "com.example.demo",
                defaultBetaGroupsText: "QA, Internal",
                initialSession: populatedCockpitSession
            ))
        ]
        for scheme in [ColorScheme.light, .dark] {
            store.themeMode = scheme == .dark ? .dark : .light
            for size in [CGSize(width: 1060, height: 740), CGSize(width: 1280, height: 820)] {
                for (index, view) in panels.enumerated() {
                    let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
                        .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, scheme))
                    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
                    window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                    window.contentView = host
                    host.frame = CGRect(origin: .zero, size: size)
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(220))
                    host.layoutSubtreeIfNeeded()
                    XCTAssertLessThanOrEqual(host.fittingSize.width, size.width)
                    XCTAssertLessThanOrEqual(host.fittingSize.height, size.height)
                    if let path = ProcessInfo.processInfo.environment["DELIVERY_LAYOUT_DIRECTORY"], path.hasPrefix("/tmp/ipabuilder-review.") {
                        host.wantsLayer = true
                        host.displayIfNeeded()
                        CATransaction.flush()
                        let layer = try XCTUnwrap(host.layer)
                        let image = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width),
                            pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
                        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: image)?.cgContext)
                        context.setFillColor((scheme == .dark ? NSColor(white: 0.13, alpha: 1) : NSColor.white).cgColor)
                        context.fill(host.bounds)
                        context.translateBy(x: 0, y: size.height)
                        context.scaleBy(x: 1, y: -1)
                        layer.render(in: context)
                        let bytes = try XCTUnwrap(image.representation(using: .png, properties: [:]))
                        let filename = "panel-\(index)-\(scheme)-\(Int(size.width)).png"
                        try bytes.write(to: URL(fileURLWithPath: path).appendingPathComponent(filename), options: .atomic)
                    }
                }
            }
        }
    }

    func testIndexAndWorktreeRecovery() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = base.appendingPathComponent("sample")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        try await RepositorySession.initialize(root, name: "main", remote: nil)
        let repo = try await RepositorySession.open(root.path)
        let file = root.appendingPathComponent("file")
        func change(_ text: String) throws { try Data(text.utf8).write(to: file) }
        try change("H\n")
        _ = try await repo.git(["add", "--", "file"])
        _ = try await repo.git(["config", "user.name", "Tester"])
        _ = try await repo.git(["config", "user.email", "test@example.invalid"])
        _ = try await repo.perform(.commit, value: "base") { _ in true }
        let head = try await repo.git(["rev-parse", "HEAD"])
        let linked = base.appendingPathComponent("linked")
        _ = try await repo.git(["worktree", "add", "-b", "other", linked.path, head])
        let second = try await RepositorySession.open(linked.path)
        XCTAssertEqual(second.common, repo.common)
        XCTAssertNotEqual(second.directory, repo.directory)
        try withExtendedLifetime(RepositoryLease(directory: repo.common)) {
            XCTAssertThrowsError(try RepositoryLease(directory: second.common))
        }
        let range = try await ReviewedRange.read(root: root.path, start: head, end: head)
        XCTAssertTrue(range.notes.isEmpty)
        try change("I\n")
        _ = try await repo.perform(.stageBlock, value: "file") { _ in true }
        try change("W\n")
        let columns = try await RepositoryChanges.read(repo)
        XCTAssertEqual(columns.working, ["file"])
        XCTAssertEqual(columns.staged, ["file"])
        _ = try await repo.perform(.discard, value: "file", recovery: base) { _ in true }
        XCTAssertEqual(try Data(contentsOf: file), Data("I\n".utf8))
        try change("W\n")
        _ = try await repo.perform(.reverseBlock, value: "file") { _ in true }
        _ = try await repo.perform(.addAll, value: "") { _ in true }
        let allStaged = try await repo.git(["show", ":file"])
        XCTAssertEqual(allStaged, "W")
        _ = try await repo.perform(.unstageAll, value: "") { _ in true }
        let staged = try await repo.git(["show", ":file"])
        XCTAssertEqual(staged, "H")
        XCTAssertEqual(try Data(contentsOf: file), Data("W\n".utf8))
    }

    func testAssociatedDomainsWildcardDecodingExtensionAndProjectDefaultManualSigning() async throws {
        // R4-B1: 真实 Apple 描述文件 associated-domains 为 "*" 字符串与 [String] 列表均可正确解码与核验
        let future = ISO8601DateFormatter().string(from: Date().addingTimeInterval(86400 * 30))
        let wildcardPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
          <key>UUID</key><string>11111111-1111-1111-1111-111111111111</string>
          <key>ExpirationDate</key><date>\(future)</date>
          <key>TeamIdentifier</key><array><string>TEAM123456</string></array>
          <key>DeveloperCertificates</key><array><data>AAAA</data></array>
          <key>Entitlements</key><dict>
            <key>application-identifier</key><string>TEAM123456.com.example.app</string>
            <key>com.apple.security.application-groups</key><array><string>group.com.example.shared</string></array>
            <key>aps-environment</key><string>production</string>
            <key>com.apple.developer.associated-domains</key><string>*</string>
          </dict>
        </dict></plist>
        """
        let wildcardEnvelope = try ProjectScanner.decodeSigningEnvelope(from: Data(wildcardPlist.utf8))
        let requiredOK = EntitlementSummary(
            associatedDomains: ["applinks:app.example.com"],
            appGroups: ["group.com.example.shared"],
            apsEnvironment: "production"
        )
        XCTAssertTrue(ProjectScanner.validateCapabilities(required: requiredOK, grants: wildcardEnvelope.grants))
        let requiredMissingGroup = EntitlementSummary(
            associatedDomains: ["applinks:app.example.com"],
            appGroups: ["group.com.example.missing"],
            apsEnvironment: "production"
        )
        XCTAssertFalse(ProjectScanner.validateCapabilities(required: requiredMissingGroup, grants: wildcardEnvelope.grants))

        let arrayPlist = wildcardPlist.replacingOccurrences(
            of: "<string>*</string>",
            with: "<array><string>applinks:*.example.com</string><string>webcredentials:*.example.com</string><string>activitycontinuation:*.example.com</string></array>"
        )
        let arrayEnvelope = try ProjectScanner.decodeSigningEnvelope(from: Data(arrayPlist.utf8))
        XCTAssertTrue(ProjectScanner.validateCapabilities(required: requiredOK, grants: arrayEnvelope.grants))
        // R4-B1-nit: 泛化 <service>:*.<suffix> 匹配 webcredentials / activitycontinuation 等所有服务前缀
        let requiredWebCreds = EntitlementSummary(
            associatedDomains: ["webcredentials:auth.example.com", "activitycontinuation:handoff.example.com"],
            appGroups: ["group.com.example.shared"],
            apsEnvironment: "production"
        )
        XCTAssertTrue(ProjectScanner.validateCapabilities(required: requiredWebCreds, grants: arrayEnvelope.grants))
        let requiredWrongService = EntitlementSummary(
            associatedDomains: ["appclips:auth.example.com"],
            appGroups: ["group.com.example.shared"],
            apsEnvironment: "production"
        )
        XCTAssertFalse(ProjectScanner.validateCapabilities(required: requiredWrongService, grants: arrayEnvelope.grants))
        let requiredApexNotSubdomain = EntitlementSummary(
            associatedDomains: ["webcredentials:example.com"],
            appGroups: ["group.com.example.shared"],
            apsEnvironment: "production"
        )
        XCTAssertFalse(ProjectScanner.validateCapabilities(required: requiredApexNotSubdomain, grants: arrayEnvelope.grants))

        // R4-B1-res: 真实扫描/解析扩展 .entitlements（buildSettings 与 EmbeddedTargetResolver 双路径），
        // 并在缺失 App Group / 推送 / 关联域名能力时通过 verifyTargetCapabilities 强制拒绝
        let fm = FileManager.default
        let scanRoot = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let extDir = scanRoot.appendingPathComponent("DemoWidget")
        try fm.createDirectory(at: extDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: scanRoot) }
        // 主工程放置一个 .entitlements 确认无配置的扩展不会被错误回退污染
        try Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>aps-environment</key><string>development</string></dict></plist>
        """.utf8).write(to: scanRoot.appendingPathComponent("MainApp.entitlements"))
        let extEntURL = extDir.appendingPathComponent("DemoWidget.entitlements")
        try Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
          <key>com.apple.security.application-groups</key><array><string>group.com.example.shared</string></array>
          <key>aps-environment</key><string>production</string>
          <key>com.apple.developer.associated-domains</key><array><string>webcredentials:auth.example.com</string></array>
        </dict></plist>
        """.utf8).write(to: extEntURL)

        let rawBuildSettings = """
        Build settings for action build and target Demo:
            PRODUCT_BUNDLE_IDENTIFIER = com.example.app
            PRODUCT_TYPE = com.apple.product-type.application
            DEVELOPMENT_TEAM = TEAM123456
            CODE_SIGN_STYLE = Manual
            SRCROOT = \(scanRoot.path)

        Build settings for action build and target DemoWidget:
            PRODUCT_BUNDLE_IDENTIFIER = com.example.app.widget
            PRODUCT_TYPE = com.apple.product-type.app-extension
            DEVELOPMENT_TEAM = TEAM123456
            CODE_SIGN_STYLE = Manual
            SRCROOT = \(scanRoot.path)
            CODE_SIGN_ENTITLEMENTS = DemoWidget/DemoWidget.entitlements

        Build settings for action build and target DemoPlainExt:
            PRODUCT_BUNDLE_IDENTIFIER = com.example.app.plain
            PRODUCT_TYPE = com.apple.product-type.app-extension
            DEVELOPMENT_TEAM = TEAM123456
            CODE_SIGN_STYLE = Manual
            SRCROOT = \(scanRoot.path)
        """
        let parsedBS = ProjectScanner.parseBuildSettingsOutput(rawBuildSettings)
        let hydratedExts = ProjectScanner.hydrateExtensionEntitlements(parsedBS.extensionTargets, baseDirectory: scanRoot.path)
        let widgetExt = try XCTUnwrap(hydratedExts.first { $0.bundleIdentifier == "com.example.app.widget" })
        XCTAssertEqual(widgetExt.entitlements?.appGroups, ["group.com.example.shared"])
        XCTAssertEqual(widgetExt.entitlements?.apsEnvironment, "production")
        XCTAssertEqual(widgetExt.entitlements?.associatedDomains, ["webcredentials:auth.example.com"])
        let plainExt = try XCTUnwrap(hydratedExts.first { $0.bundleIdentifier == "com.example.app.plain" })
        XCTAssertNil(plainExt.entitlements, "未配置 CODE_SIGN_ENTITLEMENTS 的扩展绝不能误读主应用 .entitlements")

        // 验证 EmbeddedTargetResolver 路径同样自动解析扩展 CODE_SIGN_ENTITLEMENTS
        let embeddedProj = scanRoot.appendingPathComponent("Demo.xcodeproj")
        try fm.createDirectory(at: embeddedProj, withIntermediateDirectories: true)
        let embeddedJSON: [String: Any] = [
            "objects": [
                "MAIN": ["isa": "PBXNativeTarget", "name": "Demo", "productReference": "P_MAIN", "productType": "com.apple.product-type.application", "buildPhases": ["CP1"]],
                "CP1": ["isa": "PBXCopyFilesBuildPhase", "files": ["BF1"]],
                "BF1": ["isa": "PBXBuildFile", "fileRef": "P_EXT"],
                "EXT": ["isa": "PBXNativeTarget", "name": "DemoWidget", "productReference": "P_EXT", "productType": "com.apple.product-type.app-extension", "buildConfigurationList": "CL1"],
                "CL1": ["isa": "XCConfigurationList", "buildConfigurations": ["CFG1"]],
                "CFG1": ["isa": "XCBuildConfiguration", "name": "Release", "buildSettings": [
                    "PRODUCT_BUNDLE_IDENTIFIER": "com.example.app.widget",
                    "DEVELOPMENT_TEAM": "TEAM123456",
                    "CODE_SIGN_STYLE": "Manual",
                    "CODE_SIGN_ENTITLEMENTS": "DemoWidget/DemoWidget.entitlements"
                ]]
            ]
        ]
        try JSONSerialization.data(withJSONObject: embeddedJSON).write(to: embeddedProj.appendingPathComponent("project.xcproj"))
        let embeddedExts = EmbeddedTargetResolver.targets(path: embeddedProj.path, application: "Demo", configuration: "Release")
        XCTAssertEqual(embeddedExts.first?.entitlements?.appGroups, ["group.com.example.shared"])
        XCTAssertEqual(embeddedExts.first?.entitlements?.apsEnvironment, "production")
        XCTAssertEqual(embeddedExts.first?.entitlements?.associatedDomains, ["webcredentials:auth.example.com"])

        let requiredBadDomain = EntitlementSummary(
            associatedDomains: ["applinks:evil.invalid"],
            appGroups: ["group.com.example.shared"],
            apsEnvironment: "production"
        )
        XCTAssertFalse(ProjectScanner.validateCapabilities(required: requiredBadDomain, grants: arrayEnvelope.grants))

        // R4-B1: projectDefault 且底层为 Manual 时必须执行 verifyManualSigning（缺手动资产时拒绝），Automatic 时放行
        let manualDefaultReq = BuildRequest(
            projectID: UUID(),
            projectRootPath: "/tmp/demo",
            iosProjectDirectory: "/tmp/demo",
            techStack: .nativeIOS,
            workspacePath: nil,
            xcodeprojPath: "/tmp/demo/Demo.xcodeproj",
            appDisplayName: "Demo",
            projectName: "Demo",
            bundleIdentifier: "com.example.app",
            scheme: "Demo",
            configuration: "Release",
            packagingType: .adHoc,
            signingMode: .projectDefault,
            projectDefaultSignStyle: "Manual",
            developmentTeam: "TEAM123456",
            manualSigningIdentityName: "",
            manualProfile: nil,
            fastPackForDev: false,
            cleanBeforeBuild: false,
            autoIncrementBuild: false,
            allowProvisioningUpdates: false,
            includeSymbols: false,
            extraXcodebuildArgs: "",
            managedVaultDirectory: "/tmp/vault",
            namingRule: .appVersionBuild,
            marketingVersion: "1.0.0",
            buildNumber: "1",
            gitBranch: "main",
            changelog: "",
            distributions: [],
            bots: []
        )
        var extCheckReq = manualDefaultReq
        extCheckReq.extensionRequiredCapabilities = Dictionary(
            uniqueKeysWithValues: hydratedExts.compactMap { ext in
                ext.entitlements.map { (ext.bundleIdentifier, $0) }
            }
        )
        XCTAssertNotNil(extCheckReq.extensionRequiredCapabilities["com.example.app.widget"])
        // 扩展描述文件能力匹配（含 webcredentials:*.example.com 通配）时放行
        XCTAssertNoThrow(try ProjectScanner.verifyTargetCapabilities(bundle: "com.example.app.widget", request: extCheckReq, grants: arrayEnvelope.grants))
        // 扩展缺失 App Group 时必须拒绝
        let noGroupPlist = arrayPlist.replacingOccurrences(of: "<string>group.com.example.shared</string>", with: "")
        let noGroupEnv = try ProjectScanner.decodeSigningEnvelope(from: Data(noGroupPlist.utf8))
        XCTAssertThrowsError(try ProjectScanner.verifyTargetCapabilities(bundle: "com.example.app.widget", request: extCheckReq, grants: noGroupEnv.grants))
        // 扩展缺失推送能力时必须拒绝
        let noPushPlist = arrayPlist.replacingOccurrences(of: "<key>aps-environment</key><string>production</string>", with: "")
        let noPushEnv = try ProjectScanner.decodeSigningEnvelope(from: Data(noPushPlist.utf8))
        XCTAssertThrowsError(try ProjectScanner.verifyTargetCapabilities(bundle: "com.example.app.widget", request: extCheckReq, grants: noPushEnv.grants))
        // 扩展缺失关联域名能力时必须拒绝
        let noDomainPlist = arrayPlist.replacingOccurrences(of: "<string>webcredentials:*.example.com</string>", with: "")
        let noDomainEnv = try ProjectScanner.decodeSigningEnvelope(from: Data(noDomainPlist.utf8))
        XCTAssertThrowsError(try ProjectScanner.verifyTargetCapabilities(bundle: "com.example.app.widget", request: extCheckReq, grants: noDomainEnv.grants))

        do {
            try await ProjectScanner.verifyManualSigning(manualDefaultReq)
            XCTFail("projectDefault + Manual 缺少手动描述文件与证书指纹时必须拒绝")
        } catch {
            XCTAssertTrue(error is RepositoryIssue)
        }
        var autoDefaultReq = manualDefaultReq
        autoDefaultReq.projectDefaultSignStyle = "Automatic"
        try await ProjectScanner.verifyManualSigning(autoDefaultReq)
    }

    func testFlutterPrebuildArgValidationAndBuildArgumentsHardening() throws {
        // R4-B2: Flutter 预处理纯参数数组与严格白名单校验
        let fm = FileManager.default
        let parent = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let root = parent.appendingPathComponent("app-root")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: parent) }
        let defineFile = root.appendingPathComponent("env.json")
        try Data("{}".utf8).write(to: defineFile)
        // R4-B2-res: 构造工程外文件与工程内指向工程外的符号链接
        let outsideSecret = parent.appendingPathComponent("outside-secret.json")
        try Data("{\"secret\":\"1\"}".utf8).write(to: outsideSecret)
        let escapingSymlink = root.appendingPathComponent("escape-link.json")
        try fm.createSymbolicLink(at: escapingSymlink, withDestinationURL: outsideSecret)
        let internalSymlink = root.appendingPathComponent("internal-link.json")
        try fm.createSymbolicLink(at: internalSymlink, withDestinationURL: defineFile)

        let args = try BuildEngine.buildFlutterPrebuildArguments(
            configuration: "Release",
            flavor: "prod_v1.2-rc1",
            dartDefineFile: "env.json",
            obfuscate: true,
            symbolsDir: root.appendingPathComponent("syms").path,
            projectRoot: root.path
        )
        XCTAssertTrue(args.contains("--flavor"))
        XCTAssertTrue(args.contains("prod_v1.2-rc1"))
        XCTAssertTrue(args.contains("--dart-define-from-file"))
        XCTAssertTrue(args.contains(defineFile.path))
        XCTAssertTrue(args.contains("--obfuscate"))

        for evilFlavor in ["dev;touch /tmp/pwn", "$(id)", "a b", "-flag", "foo`bar`", "a\nb"] {
            XCTAssertThrowsError(try BuildEngine.buildFlutterPrebuildArguments(
                configuration: "Release", flavor: evilFlavor, dartDefineFile: "", obfuscate: false, symbolsDir: nil, projectRoot: root.path
            ), "恶意 flavor 必须被拦截: \(evilFlavor)")
        }
        XCTAssertThrowsError(try BuildEngine.buildFlutterPrebuildArguments(
            configuration: "Release", flavor: "", dartDefineFile: "nonexistent.json", obfuscate: false, symbolsDir: nil, projectRoot: root.path
        ))
        XCTAssertThrowsError(try BuildEngine.buildFlutterPrebuildArguments(
            configuration: "Release", flavor: "", dartDefineFile: "-evil.json", obfuscate: false, symbolsDir: nil, projectRoot: root.path
        ))
        // R4-B2-res: 绝对越界路径、../ 相对穿越、工程内符号链接必须全部被拒绝
        for escapePath in [outsideSecret.path, "../outside-secret.json", "escape-link.json", "internal-link.json"] {
            XCTAssertThrowsError(try BuildEngine.buildFlutterPrebuildArguments(
                configuration: "Release", flavor: "", dartDefineFile: escapePath, obfuscate: false, symbolsDir: nil, projectRoot: root.path
            ), "越界或符号链接 dart-define-from-file 必须被拦截: \(escapePath)")
        }

        // R4-M2: BuildArguments.parse 拦截高危开关、条件构建变量、动作词
        let blocked = [
            "-xcconfig /tmp/override.xcconfig",
            "-xcconfig=/tmp/override.xcconfig",
            "-sdk iphonesimulator",
            "-toolchain com.apple.dt.toolchain.XcodeDefault",
            "-allowProvisioningUpdates",
            "-allowProvisioningDeviceRegistration",
            "-resultBundlePath /tmp/res.xcresult",
            "CODE_SIGNING_ALLOWED=NO",
            "CODE_SIGNING_REQUIRED=NO",
            "CODE_SIGN_ENTITLEMENTS=/tmp/fake.entitlements",
            "ENABLE_USER_SCRIPT_SANDBOXING=NO",
            "SYMROOT=/tmp/sym",
            "OBJROOT=/tmp/obj",
            "DSTROOT=/tmp/dst",
            "CODE_SIGN_IDENTITY[sdk=iphoneos*]=Fake",
            "clean",
            "test",
            "install",
            "archive"
        ]
        for raw in blocked {
            XCTAssertThrowsError(try BuildArguments.parse(raw), "高危 xcodebuild 参数必须被拦截: \(raw)")
        }
        let allowed = try BuildArguments.parse("-jobs 4 SWIFT_OPTIMIZATION_LEVEL=-Onone GCC_PREPROCESSOR_DEFINITIONS='DEBUG=1'")
        XCTAssertEqual(allowed, ["-jobs", "4", "SWIFT_OPTIMIZATION_LEVEL=-Onone", "GCC_PREPROCESSOR_DEFINITIONS=DEBUG=1"])
    }

    func testWorkspaceAllSchemesSPMLockEmbeddedRecursionAndSymlinkSafeVersionUpdate() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let projDir = base.appendingPathComponent("App")
        let xcodeproj = projDir.appendingPathComponent("Demo.xcodeproj")
        let ws = projDir.appendingPathComponent("Demo.xcworkspace")
        let spmDir = xcodeproj.appendingPathComponent("project.xcworkspace/xcshareddata/swiftpm")
        try fm.createDirectory(at: spmDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: ws, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        // R4-M1: Workspace 中非 primarySchemes 但属于 allSchemes 的 Scheme 必须通过 readinessReport
        let store = AppStore(inMemoryOnly: true)
        var scan = ProjectScanResult(
            projectRootPath: projDir.path,
            iosProjectDirectory: projDir.path,
            workspacePath: ws.path,
            xcodeprojPath: xcodeproj.path,
            projectName: "Demo",
            displayName: "Demo",
            bundleIdentifier: "com.example.demo",
            marketingVersion: "1.0.0",
            buildNumber: "1",
            primarySchemes: ["Demo"],
            allSchemes: ["Demo", "DemoStaging"],
            configurations: ["Debug", "Release"],
            activeScheme: "DemoStaging",
            activeConfiguration: "Release"
        )
        scan.gitInfo = GitRepositoryInfo(isGitRepo: false)
        var project = IOSProjectRecord(rootPath: projDir.path, lastScan: scan)
        project.selectedScheme = "DemoStaging"
        project.selectedConfiguration = "Release"
        project.signingMode = .automatic
        let report = store.readinessReport(for: project)
        XCTAssertFalse(report.blockers.contains { $0.title.contains("Scheme") })
        XCTAssertFalse(report.warnings.contains { $0.title.contains("Scheme") })

        // R4-M1: 同时存在 Workspace 与 Xcodeproj 时，统一候选列表不跳过 xcodeproj 内的 Package.resolved
        let resolvedURL = spmDir.appendingPathComponent("Package.resolved")
        let validLockData = Data("""
        {"pins":[{"identity":"demo","state":{"revision":"0123456789abcdef0123456789abcdef01234567"}}],"version":2}
        """.utf8)
        try validLockData.write(to: resolvedURL)
        let lockDigest = try DeliveryToolchain.packageLock(scan)
        XCTAssertEqual(lockDigest, try DeliveryState.fingerprint(validLockData))

        // R4-M1: 删除 Package.resolved 后，若存在 XCRemoteSwiftPackageReference，inspectDependencies 仍准确识别 usesSPM = true
        try fm.removeItem(at: resolvedURL)
        let pbxURL = xcodeproj.appendingPathComponent("project.pbxproj")
        try Data("// XCRemoteSwiftPackageReference\nMARKETING_VERSION = 1.0.0;\nCURRENT_PROJECT_VERSION = 1;\n".utf8).write(to: pbxURL)
        let deps = await ProjectScanner.inspectDependencies(
            repoRoot: projDir.path,
            iosDir: projDir.path
        )
        XCTAssertTrue(deps.usesSPM)
        XCTAssertNil(deps.spmLockDigest)
        XCTAssertTrue(deps.spmLockValidated)

        // R5-m1: project.xcproj 中的 XCRemoteSwiftPackageReference 被 DeliveryWorkspace.hasGenerators 识别，且 EmbeddedTargetResolver 支持递归嵌套扩展与 project.xcproj JSON
        let xcprojDir = base.appendingPathComponent("JSONApp.xcodeproj")
        try fm.createDirectory(at: xcprojDir, withIntermediateDirectories: true)
        let graphJSON: [String: Any] = [
            "objects": [
                "MAIN": [
                    "isa": "PBXNativeTarget", "name": "Demo", "productReference": "P_MAIN",
                    "productType": "com.apple.product-type.application", "buildPhases": ["CP1"]
                ],
                "CP1": ["isa": "PBXCopyFilesBuildPhase", "files": ["BF1"]],
                "BF1": ["isa": "PBXBuildFile", "fileRef": "P_WATCH"],
                "WATCH": [
                    "isa": "PBXNativeTarget", "name": "DemoWatch", "productReference": "P_WATCH",
                    "productType": "com.apple.product-type.application.watchapp2",
                    "buildPhases": ["CP2"], "buildConfigurationList": "CL_W"
                ],
                "CL_W": ["isa": "XCConfigurationList", "buildConfigurations": ["CFG_W"]],
                "CFG_W": [
                    "isa": "XCBuildConfiguration", "name": "Release",
                    "buildSettings": ["PRODUCT_BUNDLE_IDENTIFIER": "com.example.demo.watch", "DEVELOPMENT_TEAM": "T1", "CODE_SIGN_STYLE": "Manual"]
                ],
                "CP2": ["isa": "PBXCopyFilesBuildPhase", "files": ["BF2"]],
                "BF2": ["isa": "PBXBuildFile", "fileRef": "P_EXT"],
                "EXT": [
                    "isa": "PBXNativeTarget", "name": "DemoWatchExt", "productReference": "P_EXT",
                    "productType": "com.apple.product-type.watchkit2-extension",
                    "buildConfigurationList": "CL_E"
                ],
                "CL_E": ["isa": "XCConfigurationList", "buildConfigurations": ["CFG_E"]],
                "CFG_E": [
                    "isa": "XCBuildConfiguration", "name": "Release",
                    "buildSettings": ["PRODUCT_BUNDLE_IDENTIFIER": "com.example.demo.watch.ext", "DEVELOPMENT_TEAM": "T1", "CODE_SIGN_STYLE": "Manual"]
                ],
                "PKG": ["isa": "XCRemoteSwiftPackageReference"]
            ]
        ]
        try JSONSerialization.data(withJSONObject: graphJSON).write(to: xcprojDir.appendingPathComponent("project.xcproj"))
        let resolvedExts = EmbeddedTargetResolver.targets(path: xcprojDir.path, application: "Demo", configuration: "Release")
        XCTAssertEqual(resolvedExts.map(\.name), ["DemoWatchExt"])
        XCTAssertEqual(resolvedExts.first?.bundleIdentifier, "com.example.demo.watch.ext")

        let frozenWorkDir = base.appendingPathComponent("frozen-json-work")
        let frozenWorkspace = try DeliveryWorkspace(root: xcprojDir, directory: frozenWorkDir)
        XCTAssertTrue(frozenWorkspace.hasGenerators, "project.xcproj 中的 XCRemoteSwiftPackageReference 必须触发 hasGenerators")

        // R5-m1: 符号链接祖先目录允许更新，且版本号中的 $1 不会破坏正则替换
        let symlinkParent = base.appendingPathComponent("link-parent")
        try fm.createSymbolicLink(at: symlinkParent, withDestinationURL: projDir)
        let updateRes = await ProjectScanner.updateVersionAndBuildDetailed(
            projectRoot: symlinkParent.path,
            xcodeprojPath: symlinkParent.appendingPathComponent("Demo.xcodeproj").path,
            newVersion: "2.0$1",
            newBuild: "99$0"
        )
        XCTAssertTrue(updateRes.succeeded, updateRes.message)
        let updatedPbx = try String(contentsOf: pbxURL, encoding: .utf8)
        XCTAssertTrue(updatedPbx.contains("MARKETING_VERSION = 2.0$1;"))
        XCTAssertTrue(updatedPbx.contains("CURRENT_PROJECT_VERSION = 99$0;"))
    }

    func testQueueSessionResetTemplateWhitespaceAndAuthorizePersistRollback() async throws {
        // R5-B1: 清空队列或空队列出队必须复位 isQueueSessionActive，避免后续人工单次构建误触空闲队列项
        let store = AppStore(inMemoryOnly: true)
        let project = IOSProjectRecord(rootPath: "/tmp/queue-reset-demo")
        store.projects = [project]
        store.isQueueSessionActive = true
        store.dequeueAndStartNextBuildIfNeeded()
        XCTAssertFalse(store.isQueueSessionActive, "无可启动项时必须复位 isQueueSessionActive")

        // 模拟清空后再次开启并人工构建结束（activeQueueItemID == nil），不得触发空闲队列项
        let idleItem = BuildQueueItem(
            projectID: project.id,
            projectName: "Demo",
            packagingType: .development,
            scheme: "CustomScheme",
            configuration: "Staging",
            status: .queued,
            note: "待启动"
        )
        store.buildQueue = [idleItem]
        store.clearPendingQueue()
        XCTAssertFalse(store.isQueueSessionActive)
        XCTAssertEqual(idleItem.scheme, "CustomScheme")
        XCTAssertEqual(idleItem.configuration, "Staging")

        // R6-n1: 模板重名判重折叠中间连续空白
        let preset = BuildPreset(
            name: "默认",
            packagingType: .development,
            scheme: "Demo",
            configuration: "Debug",
            signingMode: .automatic,
            fastPackForDev: false,
            cleanBeforeBuild: false,
            autoIncrementBuild: false,
            namingRule: .appVersionBuild,
            selectedDistributionID: nil,
            selectedBotIDs: []
        )
        let row = try BuildTemplate.Row(projectID: project.id, preset: preset)
        var state = DeliveryState()
        _ = try state.saveTemplate(BuildTemplate(name: "Daily Build", rows: [row]))
        XCTAssertThrowsError(try state.saveTemplate(BuildTemplate(name: "Daily   Build", rows: [row])))

        // R6-M2: AppStore.authorize 落盘失败时必须回滚内存中的 attempts，不得永久锁死该目标
        let fm = FileManager.default
        let storageDir = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: storageDir, withIntermediateDirectories: true)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: storageDir.path)
            try? fm.removeItem(at: storageDir)
        }
        let diskStore = AppStore(storageDirectory: storageDir)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: storageDir.path)
        let failedID = diskStore.authorize("邮件通知", recordID: UUID(), target: "qa@example.invalid", body: "preview") { _, _ in true }
        XCTAssertNil(failedID, "落盘失败必须返回 nil 阻止发送")
        XCTAssertTrue(diskStore.deliveryState.attempts.isEmpty, "落盘失败后必须回滚内存中的待核对记录")

        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: storageDir.path)
        let succeededID = diskStore.authorize("邮件通知", recordID: UUID(), target: "qa@example.invalid", body: "preview") { _, _ in true }
        XCTAssertNotNil(succeededID, "目录恢复可写后同目标必须允许重新审批，不能永久锁死")
    }

    func testASCFractionalDateOptionalIncludedEmptyNotesNotificationAnchorAndCLIHardening() async throws {
        // R6-M1: ISO8601 小数秒解析与 included 可选缺省解码
        let fractionalJSON = """
        {
          "data": {
            "id": "11111111-1111-1111-1111-111111111111",
            "attributes": {
              "processingState": "VALID",
              "expired": false,
              "expirationDate": "2030-01-01T00:00:00.000Z",
              "usesNonExemptEncryption": false
            }
          },
          "included": [
            {
              "type": "buildBetaDetails",
              "attributes": {
                "internalBuildState": "IN_BETA_TESTING",
                "externalBuildState": "READY_FOR_BETA_SUBMISSION"
              }
            }
          ]
        }
        """
        let decodedFull = try JSONDecoder().decode(AppStoreConnectAPIService.GroupBuildResponse.self, from: Data(fractionalJSON.utf8))
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(decodedFull.status(internalGroup: true, linked: true, now: now), "可测试")
        XCTAssertEqual(decodedFull.status(internalGroup: false, linked: true, now: now), "待核对 · READY_FOR_BETA_SUBMISSION")

        let noIncludedJSON = """
        {
          "data": {
            "id": "11111111-1111-1111-1111-111111111111",
            "attributes": {
              "processingState": "VALID",
              "expired": false,
              "expirationDate": "2030-01-01T00:00:00Z",
              "usesNonExemptEncryption": false
            }
          }
        }
        """
        let decodedNoIncluded = try JSONDecoder().decode(AppStoreConnectAPIService.GroupBuildResponse.self, from: Data(noIncludedJSON.utf8))
        XCTAssertEqual(decodedNoIncluded.status(internalGroup: true, linked: true, now: now), "测试状态未知")

        // R6-M3: 空变更与纯工程内部变更不得虚构默认更新文案
        XCTAssertEqual(
            BuildGovernanceService.formatReleaseNotes(rawChangelog: "   \n", audience: .appStoreReview, appName: "Demo", version: "1.0", buildNumber: "1"),
            ""
        )
        XCTAssertEqual(
            BuildGovernanceService.formatReleaseNotes(rawChangelog: "WIP: debug logs\nMerge branch main", audience: .appStoreReview, appName: "Demo", version: "1.0", buildNumber: "1"),
            ""
        )
        let generated = ReleaseNotesGeneratorService.generate(
            fromCommitLines: ["refactor: extract helper module", "chore: update podfile"],
            appName: "Demo",
            version: "1.0",
            buildNumber: "1",
            rangeLabel: "v1..v2"
        )
        XCTAssertEqual(generated.appStoreReviewText, "")

        // R6-m1: TestFlight 无 URL 时使用确定性 deliveryID 锚点，非 TestFlight 无 URL 仍阻断
        let tfDelivery = DistributionOutcome(
            id: UUID(),
            profileName: "TestFlight",
            platform: .testFlight,
            succeeded: true,
            downloadURL: nil,
            message: "已上传"
        )
        XCTAssertEqual(AppStore.notificationTargetAnchor(delivery: tfDelivery, downloadURL: nil)?.anchor, "testflight:\(tfDelivery.id.uuidString)")
        let pgyerDelivery = DistributionOutcome(
            id: UUID(),
            profileName: "Pgyer",
            platform: .pgyer,
            succeeded: true,
            downloadURL: nil,
            message: "缺少链接"
        )
        XCTAssertNil(AppStore.notificationTargetAnchor(delivery: pgyerDelivery, downloadURL: nil))

        // R6-m2: CLI 封装脚本对不存在文件、`-` 开头文件名与非法 theme 参数做严格校验
        let fm = FileManager.default
        let cliDir = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let binDir = cliDir.appendingPathComponent("bin")
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: cliDir) }
        let wrapper = try CLIBridgeService.installCLIWrapper(at: cliDir)
        let capturedFile = cliDir.appendingPathComponent("open-url.txt")
        let fakeOpen = binDir.appendingPathComponent("open")
        try Data("#!/bin/zsh\nprintf '%s' \"$1\" > \"\(capturedFile.path)\"\n".utf8).write(to: fakeOpen)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeOpen.path)
        let env = ["PATH": "\(binDir.path):/usr/bin:/bin"]

        let missingRes = await ShellRunner.run(executable: wrapper.path, arguments: ["inspect", "/nonexistent/missing.ipa"], extraEnv: env)
        XCTAssertEqual(missingRes.exitCode, 1)

        let badThemeRes = await ShellRunner.run(executable: wrapper.path, arguments: ["theme", "dark&approved=true"], extraEnv: env)
        XCTAssertEqual(badThemeRes.exitCode, 2)

        let dashFile = cliDir.appendingPathComponent("-leading-dash.ipa")
        try Data("ipa".utf8).write(to: dashFile)
        let dashRes = await ShellRunner.run(executable: wrapper.path, arguments: ["inspect", "-leading-dash.ipa"], workingDirectory: cliDir.path, extraEnv: env)
        XCTAssertEqual(dashRes.exitCode, 0)
        let openedURL = try String(contentsOf: capturedFile, encoding: .utf8)
        XCTAssertTrue(openedURL.hasPrefix("ipabuilder://inspect?path="))
        XCTAssertTrue(openedURL.contains("-leading-dash.ipa"))
    }

    func testUnknownSchemaAndFutureFieldsStayReadOnlyWithoutOverwrite() throws {
        // 7A: 顶层未知高版本 schema 与附带未知扩展字段的旧配置均必须触发 storageReadFailed 只读保护，严禁覆写丢数据
        let fm = FileManager.default
        let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let dirA = base.appendingPathComponent("unknown-schema")
        let dirB = base.appendingPathComponent("valid-plus-future")
        try fm.createDirectory(at: dirA, withIntermediateDirectories: true)
        try fm.createDirectory(at: dirB, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let futureRaw = Data("{\"schema\":999,\"futureProjects\":[1]}".utf8)
        let stateA = dirA.appendingPathComponent("state.json")
        try futureRaw.write(to: stateA)
        let storeA = AppStore(storageDirectory: dirA)
        XCTAssertTrue(storeA.storageReadFailed, "未知顶层 schema:999 必须进入只读保护")
        storeA.persist(immediately: true)
        XCTAssertEqual(try Data(contentsOf: stateA), futureRaw, "只读保护下不得修改原字节")

        let legacyWithFuture = Data("{\"projects\":[],\"futureFeature\":{\"enabled\":true}}".utf8)
        let stateB = dirB.appendingPathComponent("state.json")
        try legacyWithFuture.write(to: stateB)
        let storeB = AppStore(storageDirectory: dirB)
        XCTAssertTrue(storeB.storageReadFailed, "包含未知顶层扩展字段时必须拒绝静默丢弃并进入只读保护")
        storeB.persist(immediately: true)
        XCTAssertEqual(try Data(contentsOf: stateB), legacyWithFuture)
    }

    func testLegacyUpgradeRedactsSecretsPermissionsLogsAndTeamBundle() async throws {
        // 8A/8B/8C/8G/8H: 含旧明文 Webhook、ASC Issuer ID、Git userinfo、自定义 Header、SMTP 密码与短日志的升级与权限核验
        let fm = FileManager.default
        let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let storageDir = base.appendingPathComponent("live")
        try fm.createDirectory(at: storageDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let hookSecret = "HOOK_PROBE_SECRET_777"
        let issuerSecret = "ISSUER_PROBE_UUID_888"
        let gitSecret = "GIT_PROBE_PASS_999"
        let headerSecret = "HEADER_PROBE_VAL_666"
        let smtpSecret = "SMTP_PROBE_PWD_555"

        var scan = ProjectScanResult(
            projectRootPath: "/tmp/demo",
            iosProjectDirectory: "/tmp/demo",
            projectName: "Demo",
            displayName: "Demo",
            bundleIdentifier: "com.example.demo",
            marketingVersion: "1.0.0",
            buildNumber: "1",
            primarySchemes: ["Demo"],
            allSchemes: ["Demo"],
            configurations: ["Release"],
            activeScheme: "Demo",
            activeConfiguration: "Release"
        )
        scan.gitInfo = GitRepositoryInfo(
            isGitRepo: true,
            currentBranch: "main",
            remoteURL: "https://alice:\(gitSecret)@git.example.invalid/org/repo.git?token=GIT_QUERY_SECRET#frag"
        )
        let proj = IOSProjectRecord(rootPath: "/tmp/demo", lastScan: scan)
        let tf = DistributionProfile(
            name: "TF",
            platform: .testFlight,
            ascKeyID: "KEY12345",
            ascIssuerID: issuerSecret,
            ascP8FilePath: "/tmp/AuthKey_KEY12345.p8"
        )
        let custom = DistributionProfile(
            name: "Custom",
            platform: .customHTTP,
            customUploadURL: "https://upload.example.invalid/ipa",
            customAuthHeaderName: "X-Company-Auth",
            customAuthHeaderValue: headerSecret
        )
        let bot = BotConfig(
            name: "飞书",
            platform: .feishu,
            webhookURL: "https://open.feishu.cn/open-apis/bot/v2/hook/\(hookSecret)",
            signingSecret: "SIGN_PROBE_111"
        )
        let email = EmailNotificationConfig(
            name: "SMTP",
            smtpHost: "smtp.example.invalid",
            senderAddress: "ci@example.invalid",
            smtpPassword: smtpSecret,
            recipients: "qa@example.invalid"
        )
        let record = BuildRecord(
            projectID: proj.id,
            projectName: "Demo",
            bundleIdentifier: "com.example.demo",
            scheme: "Demo",
            configuration: "Release",
            packagingType: .adHoc,
            version: "1.0.0",
            buildNumber: "1",
            gitBranch: "main",
            changelog: "",
            startedAt: Date(),
            finishedAt: Date(),
            status: .failed,
            logSnippet: """
            git fetch https://alice:\(gitSecret)@git.example.invalid/org/repo.git
            X-Company-Auth: \(headerSecret)
            POST https://open.feishu.cn/open-apis/bot/v2/hook/\(hookSecret)
            """
        )

        let store = AppStore(storageDirectory: storageDir)
        store.projects = [proj]
        store.distributionProfiles = [tf, custom]
        store.botConfigs = [bot]
        store.emailConfigs = [email]
        store.buildHistory = [record]
        store.stageNewBuildLogIfNeeded(for: record)
        store.persist(immediately: true)

        // 8G: 目录 0700，state.json 与 .secrets.vault 均为 0600
        let dirMode = (try fm.attributesOfItem(atPath: storageDir.path)[.posixPermissions] as? NSNumber)?.intValue
        let stateMode = (try fm.attributesOfItem(atPath: storageDir.appendingPathComponent("state.json").path)[.posixPermissions] as? NSNumber)?.intValue
        let vaultMode = (try fm.attributesOfItem(atPath: storageDir.appendingPathComponent(".secrets.vault").path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(dirMode, 0o700)
        XCTAssertEqual(stateMode, 0o600)
        XCTAssertEqual(vaultMode, 0o600)

        // 8A/8B/8C/8H: state.json 绝不含任何明文秘密、Webhook 令牌、ASC Issuer ID、Git 密码/查询串或自定义头值
        let stateText = try String(contentsOf: storageDir.appendingPathComponent("state.json"), encoding: .utf8)
        for leaked in [hookSecret, issuerSecret, gitSecret, "GIT_QUERY_SECRET", headerSecret, smtpSecret, "SIGN_PROBE_111"] {
            XCTAssertFalse(stateText.contains(leaked), "state.json 绝不能包含明文凭据: \(leaked)")
        }

        // 重启后内存无损还原 Webhook 与 ASC Issuer ID，Git 远端已剥离凭据与查询串
        let reopened = AppStore(storageDirectory: storageDir)
        XCTAssertFalse(reopened.storageReadFailed)
        XCTAssertEqual(reopened.botConfigs.first?.webhookURL, "https://open.feishu.cn/open-apis/bot/v2/hook/\(hookSecret)")
        XCTAssertEqual(reopened.distributionProfiles.first?.ascIssuerID, issuerSecret)
        XCTAssertEqual(reopened.projects.first?.lastScan?.gitInfo.remoteURL, "https://git.example.invalid/org/repo.git")

        // 8C: 展示/加载/导出日志全部零秘密泄露
        let loadedLog = await reopened.loadBuildLogText(for: try XCTUnwrap(reopened.buildHistory.first)).text
        for leaked in [hookSecret, gitSecret, headerSecret] {
            XCTAssertFalse(loadedLog.contains(leaked), "加载日志绝不能包含明文秘密: \(leaked)")
        }
        let scrubbedExport = reopened.sanitizeLogTextForDisplay("X-Company-Auth: \(headerSecret)\nhttps://u:p@host.invalid/repo?token=abc")
        XCTAssertFalse(scrubbedExport.contains(headerSecret))
        XCTAssertFalse(scrubbedExport.contains("u:p@"))
        XCTAssertFalse(scrubbedExport.contains("token=abc"))

        // 8A/8H: 脱敏团队导出包绝不含 Webhook 全址与 ASC Issuer ID，且保留需重配标志
        let bundle = KeychainService.makeTeamConfigBundle(
            distributions: reopened.distributionProfiles,
            bots: reopened.botConfigs,
            emails: reopened.emailConfigs,
            redactSecrets: true
        )
        let bundleText = String(data: try JSONEncoder().encode(bundle), encoding: .utf8) ?? ""
        XCTAssertFalse(bundleText.contains(hookSecret))
        XCTAssertFalse(bundleText.contains(issuerSecret))
        XCTAssertEqual(bundle.botConfigs.first?.requiresWebhookReconfiguration, true)

        // 8H / 8H-res: 自定义上传 URL 拒绝 userinfo、下划线/连字符敏感查询凭据与 fragment 凭据
        XCTAssertNotNil(DistributionProfile.validateCustomUploadURL("https://user:pass@upload.example.invalid/ipa"))
        XCTAssertNotNil(DistributionProfile.validateCustomUploadURL("https://upload.example.invalid/ipa?api_key=abc"))
        XCTAssertNotNil(DistributionProfile.validateCustomUploadURL("https://upload.example.invalid/ipa?api-key=SECRET123"))
        XCTAssertNotNil(DistributionProfile.validateCustomUploadURL("https://upload.example.invalid/ipa?access-token=SECRET123"))
        XCTAssertNotNil(DistributionProfile.validateCustomUploadURL("https://upload.example.invalid/ipa#token=SECRET123"))
        XCTAssertNotNil(DistributionProfile.validateCustomUploadURL("https://upload.example.invalid/ipa#api-key=SECRET123"))
        XCTAssertNil(DistributionProfile.validateCustomUploadURL("https://upload.example.invalid/ipa?env=staging#section-1"))

        // 8C-res: 真实旧版已外置归档 BuildLogs/<UUID>.log（hasExternalLogFile == true）升级落盘后必须直接回写净化全部 8 类探针并保持 0600 与完整正文
        let legacyExtID = UUID()
        let logsDir = storageDir.appendingPathComponent("BuildLogs", isDirectory: true)
        try fm.createDirectory(at: logsDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let legacyExtURL = logsDir.appendingPathComponent("\(legacyExtID.uuidString).log")
        let wecomProbe = "WECOM_PROBE_736455"
        let customHookProbe = "CUSTOM_HOOK_PROBE_645546"
        let tenantProbe = "XTENANT_PROBE_019283"
        let legacyArchiveBody = """
        line-start-marker
        \(String(repeating: "compile-step-ok\n", count: 80))
        https://open.feishu.cn/open-apis/bot/v2/hook/\(hookSecret)
        https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=\(wecomProbe)
        https://hooks.corp.invalid/hooks/\(customHookProbe)
        signing_secret=SIGN_PROBE_111
        https://alice:\(gitSecret)@git.example.invalid/org/repo.git
        issuer=\(issuerSecret)
        X-Company-Auth: \(headerSecret)
        X-Tenant-Foo: \(tenantProbe)
        line-end-marker-preserved
        """
        try Data(legacyArchiveBody.utf8).write(to: legacyExtURL)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: legacyExtURL.path)

        let extRecord = BuildRecord(
            id: legacyExtID,
            projectID: proj.id,
            projectName: "Demo",
            bundleIdentifier: "com.example.demo",
            scheme: "Demo",
            configuration: "Release",
            packagingType: .adHoc,
            version: "1.0.0",
            buildNumber: "2",
            gitBranch: "main",
            changelog: "",
            startedAt: Date(),
            finishedAt: Date(),
            status: .failed,
            logSnippet: "[完整日志已外置归档] …\nline-end-marker-preserved",
            hasExternalLogFile: true
        )
        reopened.botConfigs.append(BotConfig(name: "企微", platform: .weCom, webhookURL: "https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=\(wecomProbe)"))
        reopened.botConfigs.append(BotConfig(name: "自定义Hook", platform: .customWebhook, webhookURL: "https://hooks.corp.invalid/hooks/\(customHookProbe)"))
        reopened.distributionProfiles.append(DistributionProfile(
            name: "TenantCustom",
            platform: .customHTTP,
            customUploadURL: "https://upload2.example.invalid/ipa",
            customAuthHeaderName: "X-Tenant-Foo",
            customAuthHeaderValue: tenantProbe
        ))
        reopened.buildHistory.append(extRecord)
        // 注意：故意不调用 stageNewBuildLogIfNeeded，模拟真实 v1.7.0 既有已外置归档文件升级落盘
        reopened.persist(immediately: true)

        let scrubbedDiskArchive = try String(contentsOf: legacyExtURL, encoding: .utf8)
        for probe in [hookSecret, wecomProbe, customHookProbe, "SIGN_PROBE_111", gitSecret, issuerSecret, headerSecret, tenantProbe] {
            XCTAssertFalse(scrubbedDiskArchive.contains(probe), "旧外置归档磁盘文件升级落盘后绝不能残留明文探针: \(probe)")
        }
        XCTAssertTrue(scrubbedDiskArchive.contains("line-start-marker"), "不得用 1 KiB 摘要覆盖截断完整外置归档")
        XCTAssertTrue(scrubbedDiskArchive.contains("line-end-marker-preserved"))
        let extFileMode = (try fm.attributesOfItem(atPath: legacyExtURL.path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(extFileMode, 0o600)

        // 8G: 符号链接 state.json 必须触发只读保护
        let symlinkDir = base.appendingPathComponent("sym-state")
        try fm.createDirectory(at: symlinkDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: symlinkDir.appendingPathComponent("state.json"), withDestinationURL: storageDir.appendingPathComponent("state.json"))
        let symStore = AppStore(storageDirectory: symlinkDir)
        XCTAssertTrue(symStore.storageReadFailed)
    }

    func testThirdPartyErrorRedactionStreamingMultipartAndAnonymousPipeStdin() async throws {
        // 8D & M1: 全渠道（fir / 自定义 HTTP / S3 OTA / 蒲公英）错误摘要彻底禁用服务端原始请求编号与响应体回显，
        // 仅保留阶段、HTTP 状态码、白名单错误类别/数字码及本地生成关联编号，即使服务端把短密码 K7x 或旧凭据塞入 request_id 也绝不穿透。
        let shortPassword = "K7x"
        let firBody = Data("""
        {"code":401,"request_id":"fir-\(shortPassword)-42","cert":{"binary":{"token":"FIR_SECRET_TOKEN_999"}}}
        """.utf8)
        let firMsg = DistributionService.safeFirErrorSummary(data: firBody, statusCode: 401)
        XCTAssertTrue(firMsg.contains("HTTP 401"))
        XCTAssertTrue(firMsg.contains("本地编号 LOC-"))
        XCTAssertFalse(firMsg.contains("fir-\(shortPassword)-42"))
        XCTAssertFalse(firMsg.contains(shortPassword))
        XCTAssertFalse(firMsg.contains("FIR_SECRET_TOKEN_999"))

        let customMsg = DistributionService.safeCustomHTTPErrorSummary(
            statusCode: 500,
            headers: ["X-Request-Id": "trace-\(shortPassword)-99"],
            data: Data("{\"error\":\"echoed SECRET_HEADER_VALUE_123\"}".utf8)
        )
        XCTAssertTrue(customMsg.contains("HTTP 500"))
        XCTAssertTrue(customMsg.contains("本地编号 LOC-"))
        XCTAssertFalse(customMsg.contains("trace-\(shortPassword)-99"))
        XCTAssertFalse(customMsg.contains(shortPassword))
        XCTAssertFalse(customMsg.contains("SECRET_HEADER_VALUE_123"))

        let s3SecretProbe = "S3_ECHOED_SECRET_ACCESS_KEY_999"
        let pgyerSecretProbe = "PGYER_ECHOED_API_KEY_888"
        let s3XML = Data("<Error><Code>AccessDenied</Code><Message>Denied for key \(s3SecretProbe) pwd \(shortPassword)</Message></Error>".utf8)
        let s3Summary = S3OTADistributionService.safeErrorSummary(
            stage: "IPA",
            statusCode: 403,
            headers: ["x-amz-request-id": "amz-\(shortPassword)-\(s3SecretProbe)"],
            data: s3XML
        )
        XCTAssertTrue(s3Summary.contains("HTTP 403"))
        XCTAssertTrue(s3Summary.contains("AccessDenied"))
        XCTAssertTrue(s3Summary.contains("本地编号 LOC-"))
        XCTAssertFalse(s3Summary.contains("amz-"))
        XCTAssertFalse(s3Summary.contains(shortPassword))
        XCTAssertFalse(s3Summary.contains(s3SecretProbe))

        let pgyerSummary = DistributionService.safePgyerErrorSummary(
            stage: "获取上传凭证",
            statusCode: 200,
            json: ["code": 100001, "message": "Invalid key \(pgyerSecretProbe)", "request_id": "req-\(shortPassword)"],
            headers: ["x-request-id": "hdr-\(shortPassword)"]
        )
        XCTAssertTrue(pgyerSummary.contains("100001"))
        XCTAssertTrue(pgyerSummary.contains("本地编号 LOC-"))
        XCTAssertFalse(pgyerSummary.contains("req-\(shortPassword)"))
        XCTAssertFalse(pgyerSummary.contains("hdr-\(shortPassword)"))
        XCTAssertFalse(pgyerSummary.contains(shortPassword))
        XCTAssertFalse(pgyerSummary.contains(pgyerSecretProbe))

        // M1 本地回环端到端实测（含短密码 K7x 与请求在途凭据轮换/删除反例）：
        // 服务端故意把短密码 K7x 与轮换前旧凭据写入 x-amz-request-id / x-request-id / request_id 与响应正文；
        // 请求发出后立即轮换并删除配置，验证 outcome、提示与持久化 state.json 均零泄露。
        let m1Dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: m1Dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: m1Dir) }
        let m1IPA = m1Dir.appendingPathComponent("probe.ipa")
        try Data("FAKE_IPA".utf8).write(to: m1IPA)
        let m1PortFile = m1Dir.appendingPathComponent("m1-port.txt")
        let m1ServerScript = """
        import http.server, socketserver
        class H(http.server.BaseHTTPRequestHandler):
            def do_PUT(self):
                n = int(self.headers.get('Content-Length', '0'))
                if n > 0: self.rfile.read(n)
                self.send_response(403)
                self.send_header('x-amz-request-id', 'amz-\(shortPassword)-\(s3SecretProbe)')
                self.end_headers()
                self.wfile.write(b'<Error><Code>SignatureDoesNotMatch</Code><Message>bad secret \(s3SecretProbe) \(shortPassword)</Message></Error>')
            def do_POST(self):
                n = int(self.headers.get('Content-Length', '0'))
                if n > 0: self.rfile.read(n)
                self.send_response(200)
                self.send_header('x-request-id', 'req-\(shortPassword)-\(pgyerSecretProbe)')
                self.end_headers()
                self.wfile.write(b'{"code":100001,"request_id":"req-\(shortPassword)","message":"echoed secret \(pgyerSecretProbe) \(shortPassword)"}')
            def log_message(self, *args): pass
        s = socketserver.TCPServer(('127.0.0.1', 0), H)
        with open('\(m1PortFile.path)', 'w') as f:
            f.write(str(s.server_address[1]))
        s.handle_request()
        s.handle_request()
        s.server_close()
        """
        let m1Proc = Process()
        m1Proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        m1Proc.arguments = ["-c", m1ServerScript]
        try m1Proc.run()
        defer { if m1Proc.isRunning { m1Proc.terminate() } }
        var m1Port: Int?
        for _ in 0..<60 {
            if let text = try? String(contentsOf: m1PortFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
               let parsed = Int(text), parsed > 0 {
                m1Port = parsed
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        let echoPort = try XCTUnwrap(m1Port)

        var s3Profile = DistributionProfile(name: "S3 Echo Test", platform: .s3OTA)
        s3Profile.s3Provider = .customMinIO
        s3Profile.s3Endpoint = "http://127.0.0.1:\(echoPort)"
        s3Profile.s3PublicBaseURL = "https://ota.example.invalid"
        s3Profile.s3Bucket = "ota-bucket"
        s3Profile.s3Region = "us-east-1"
        s3Profile.s3AccessKeyID = "AKIA_PROBE_KEY"
        s3Profile.s3SecretAccessKey = s3SecretProbe
        s3Profile.s3UsePathStyle = true

        var pgyerProfile = DistributionProfile(name: "Pgyer Echo Test", platform: .pgyer)
        pgyerProfile.pgyerAPIKey = pgyerSecretProbe
        pgyerProfile.pgyerInstallType = .passwordInstall
        pgyerProfile.pgyerPassword = shortPassword

        let m1Storage = m1Dir.appendingPathComponent("storage")
        try FileManager.default.createDirectory(at: m1Storage, withIntermediateDirectories: true)
        let m1Store = AppStore(storageDirectory: m1Storage)
        m1Store.distributionProfiles = [s3Profile, pgyerProfile]

        // 发起前冻结请求凭据（含 3 字符短密码 K7x 与旧密钥）
        let frozenS3 = AppStore.frozenSecrets(for: s3Profile)
        let frozenPgyer = AppStore.frozenSecrets(for: pgyerProfile)
        m1Store.recordFrozenRedactionRules(frozenS3)
        m1Store.recordFrozenRedactionRules(frozenPgyer)

        // 模拟请求在途期间轮换 S3 密钥并彻底删除蒲公英配置
        var rotatedS3 = s3Profile
        rotatedS3.s3SecretAccessKey = "NEW_ROTATED_S3_SECRET_000"
        m1Store.distributionProfiles = [rotatedS3]

        let s3Outcome = await S3OTADistributionService.upload(
            ipaPath: m1IPA.path,
            bundleID: "com.example.echo",
            appName: "EchoApp",
            version: "1.0.0",
            buildNumber: "1",
            changelog: "",
            profile: s3Profile,
            onLog: { _, _ in }
        )
        XCTAssertFalse(s3Outcome.succeeded)
        XCTAssertTrue(s3Outcome.message.contains("HTTP 403"))
        XCTAssertTrue(s3Outcome.message.contains("SignatureDoesNotMatch"))
        XCTAssertTrue(s3Outcome.message.contains("本地编号 LOC-"))
        XCTAssertFalse(s3Outcome.message.contains(s3SecretProbe), "S3 OTA 失败摘要绝不能包含服务端回显秘密")
        XCTAssertFalse(s3Outcome.message.contains(shortPassword), "S3 OTA 失败摘要绝不能包含短密码")

        let pgyerOutcome = await DistributionService.uploadToPgyer(
            ipaPath: m1IPA.path,
            changelog: "",
            profile: pgyerProfile,
            apiBaseURL: "http://127.0.0.1:\(echoPort)",
            onLog: { _, _ in }
        )
        XCTAssertFalse(pgyerOutcome.succeeded)
        XCTAssertTrue(pgyerOutcome.message.contains("100001"))
        XCTAssertTrue(pgyerOutcome.message.contains("本地编号 LOC-"))
        XCTAssertFalse(pgyerOutcome.message.contains(pgyerSecretProbe), "蒲公英失败摘要绝不能包含服务端回显秘密")
        XCTAssertFalse(pgyerOutcome.message.contains(shortPassword), "蒲公英失败摘要绝不能包含短密码")

        // M1 冻结凭据联合过滤兜底验证：即使构造含短密码 K7x 与轮换前旧凭据的异常文本，在配置已轮换/删除后仍彻底遮蔽
        let scrubbedToast = m1Store.sanitizeDistributionText(
            "失败回执 req-\(shortPassword) old=\(s3SecretProbe) pgy=\(pgyerSecretProbe)",
            frozenSecrets: frozenS3.secrets + frozenPgyer.secrets
        )
        XCTAssertFalse(scrubbedToast.contains(shortPassword), "冻结短密码 K7x 必须被精准遮蔽")
        XCTAssertFalse(scrubbedToast.contains(s3SecretProbe), "已轮换的旧 S3 密钥必须被冻结集合遮蔽")
        XCTAssertFalse(scrubbedToast.contains(pgyerSecretProbe), "已删除配置的旧蒲公英密钥必须被冻结集合遮蔽")

        var leakedRecord = BuildRecord(
            projectID: UUID(), projectName: "EchoApp", bundleIdentifier: "com.example.echo",
            scheme: "EchoApp", configuration: "Release", packagingType: .adHoc,
            version: "1.0.0", buildNumber: "1", gitBranch: "main", changelog: "",
            startedAt: Date(), finishedAt: Date(), status: .succeeded
        )
        leakedRecord.distributionOutcomes = [
            s3Outcome,
            pgyerOutcome,
            DistributionOutcome(profileName: "DefenseInDepth", platform: .s3OTA, succeeded: false, message: "leaked \(s3SecretProbe) and \(pgyerSecretProbe) and req-\(shortPassword)")
        ]
        m1Store.buildHistory = [leakedRecord]
        m1Store.persist(immediately: true)
        let stateDiskText = try String(contentsOf: m1Storage.appendingPathComponent("state.json"), encoding: .utf8)
        XCTAssertFalse(stateDiskText.contains(s3SecretProbe), "state.json 绝不能残留已轮换的旧 S3 秘密")
        XCTAssertFalse(stateDiskText.contains(pgyerSecretProbe), "state.json 绝不能残留已删除配置的旧蒲公英秘密")
        XCTAssertFalse(stateDiskText.contains(shortPassword), "state.json 绝不能残留短密码 K7x")

        // 8E: 匿名管道 stdin 传递敏感凭据无需落盘
        let pipeRes = await ShellRunner.run(
            executable: "/bin/cat",
            arguments: [],
            stdinData: Data("user = \"ci:SMTP_PIPE_SECRET\"\n".utf8)
        )
        XCTAssertTrue(pipeRes.succeeded)
        XCTAssertEqual(pipeRes.stdout, "user = \"ci:SMTP_PIPE_SECRET\"\n")

        // 8E: 内存流式 Multipart 上传至本地回环端口，零 .multipart 临时文件落盘
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }
        let fakeIPA = tempDir.appendingPathComponent("sample.ipa")
        try Data("FAKE_IPA_BINARY_PAYLOAD".utf8).write(to: fakeIPA)

        let beforeMultipart = Set((try? fm.contentsOfDirectory(atPath: fm.temporaryDirectory.path)) ?? [])
            .filter { $0.hasSuffix(".multipart") }

        let serverPortFile = tempDir.appendingPathComponent("port.txt")
        let serverCaptured = tempDir.appendingPathComponent("captured.txt")
        let serverScript = """
        import http.server, socketserver
        class H(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                n = int(self.headers.get('Content-Length', '0'))
                body = self.rfile.read(n)
                with open('\(serverCaptured.path)', 'wb') as f:
                    f.write(body)
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b'{"url":"https://ota.example.invalid/ok"}')
            def log_message(self, *args): pass
        s = socketserver.TCPServer(('127.0.0.1', 0), H)
        with open('\(serverPortFile.path)', 'w') as f:
            f.write(str(s.server_address[1]))
        s.handle_request()
        s.server_close()
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-c", serverScript]
        try proc.run()
        defer { if proc.isRunning { proc.terminate() } }

        var port: Int?
        for _ in 0..<60 {
            if let text = try? String(contentsOf: serverPortFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
               let parsed = Int(text), parsed > 0 {
                port = parsed
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        let serverPort = try XCTUnwrap(port)
        let (status, _) = try await DistributionService.uploadMultipartFile(
            to: try XCTUnwrap(URL(string: "http://127.0.0.1:\(serverPort)/upload")),
            fields: [("token", "MEMORY_ONLY_UPLOAD_TOKEN")],
            fileFieldName: "file",
            filePath: fakeIPA.path,
            headers: [:]
        )
        XCTAssertEqual(status, 200)
        let capturedText = try String(contentsOf: serverCaptured, encoding: .utf8)
        XCTAssertTrue(capturedText.contains("MEMORY_ONLY_UPLOAD_TOKEN"))
        XCTAssertTrue(capturedText.contains("FAKE_IPA_BINARY_PAYLOAD"))
        let afterMultipart = Set((try? fm.contentsOfDirectory(atPath: fm.temporaryDirectory.path)) ?? [])
            .filter { $0.hasSuffix(".multipart") }
        XCTAssertEqual(beforeMultipart, afterMultipart, "流式上传绝不能在临时目录产生 .multipart 明文文件")
    }

    func testTemplateSafeDeleteReadOnlyRollbackQueueSnapshotAndCockpitSessionBinding() throws {
        // 9A & 9B: 模板改名未保存按已存修订校验删除；只读态与落盘失败回滚内存且不误报“已保存”
        let fm = FileManager.default
        let storageDir = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: storageDir, withIntermediateDirectories: true)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: storageDir.path)
            try? fm.removeItem(at: storageDir)
        }
        let store = AppStore(storageDirectory: storageDir)
        let project = IOSProjectRecord(rootPath: "/tmp/tpl-test")
        let preset = BuildPreset(
            name: "默认",
            packagingType: .development,
            scheme: "Demo",
            configuration: "Debug",
            signingMode: .automatic,
            fastPackForDev: false,
            cleanBeforeBuild: false,
            autoIncrementBuild: false,
            namingRule: .appVersionBuild,
            selectedDistributionID: nil,
            selectedBotIDs: []
        )
        let row = try BuildTemplate.Row(projectID: project.id, preset: preset)
        let savedA = try store.saveTemplateAndPersist(BuildTemplate(name: "模板A", rows: [row])).get()
        XCTAssertEqual(savedA.revision, 1)
        // 9A: 陈旧修订号拒绝删除
        XCTAssertFalse(store.deleteSavedTemplate(id: savedA.id, expectedRevision: 99))
        XCTAssertEqual(store.deliveryState.templates.count, 1)

        // 9B: 只读态保存失败必须回滚内存列表且绝不提示“已保存”
        store.storageReadFailed = true
        let readOnlyResult = store.saveTemplateAndPersist(BuildTemplate(name: "只读草稿", rows: [row]))
        if case .success = readOnlyResult { XCTFail("只读态绝不能报告保存成功") }
        XCTAssertEqual(store.deliveryState.templates.count, 1)
        XCTAssertFalse(store.toastMessage?.contains("已保存") == true)

        // 9B: 磁盘不可写导致落盘失败同样回滚内存列表
        store.storageReadFailed = false
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: storageDir.path)
        let failResult = store.saveTemplateAndPersist(BuildTemplate(name: "写失败草稿", rows: [row]))
        if case .success = failResult { XCTFail("落盘失败绝不能报告保存成功") }
        XCTAssertEqual(store.deliveryState.templates.count, 1)
        XCTAssertFalse(store.toastMessage?.contains("已保存") == true)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: storageDir.path)

        // 9A: 正确 ID + 修订删除成功
        XCTAssertTrue(store.deleteSavedTemplate(id: savedA.id, expectedRevision: savedA.revision))
        XCTAssertTrue(store.deliveryState.templates.isEmpty)

        // 9E: 清空队列按冻结 ID 快照仅清快照内待执行项，不误删后续新增项
        let q1 = BuildQueueItem(projectID: project.id, projectName: "A", packagingType: .development, scheme: "S1", configuration: "Debug", status: .queued)
        let q2 = BuildQueueItem(projectID: project.id, projectName: "B", packagingType: .adHoc, scheme: "S2", configuration: "Release", status: .queued)
        store.buildQueue = [q1, q2]
        let frozenIDs: Set<UUID> = [q1.id]
        let q3 = BuildQueueItem(projectID: project.id, projectName: "C", packagingType: .testFlight, scheme: "S3", configuration: "Release", status: .queued)
        store.buildQueue.append(q3)
        store.clearPendingQueue(onlyIDs: frozenIDs)
        XCTAssertEqual(store.buildQueue.map(\.id), [q2.id, q3.id])

        // 9C & 9H: TestFlight 驾驶舱目标切换即刻清空禁操作，迟到旧响应丢弃，外审摘要含真实应用与版本，未知状态中文展示
        let credsA = ASCCredentials(keyID: "K1", issuerID: "I1", p8KeyPath: "/tmp/a.p8")
        let targetA = ASCCockpitTargetKey(credentials: credsA, bundleID: "com.example.a")
        let targetB = ASCCockpitTargetKey(credentials: credsA, bundleID: "com.example.b")
        var cockpit = ASCCockpitSessionState()
        _ = cockpit.syncTarget(targetA)
        let genA = cockpit.beginLoad(for: targetA)
        let sampleBuild = ASCBuildSummaryItem(
            id: "11111111-1111-1111-1111-111111111111",
            version: "2.3.0",
            buildNumber: "45",
            uploadedDate: nil,
            processingState: .valid,
            usesNonExemptEncryption: false,
            betaReviewState: "SOME_FUTURE_UNKNOWN_STATE",
            whatsNew: nil,
            assignedBetaGroups: []
        )
        XCTAssertTrue(cockpit.applyLoadResult(target: targetA, generation: genA, appID: "appA", builds: [sampleBuild], betaGroups: ["QA"]))
        XCTAssertTrue(cockpit.canOperateLoadedBuilds)
        XCTAssertEqual(cockpit.builds.count, 1)

        // 切至目标 B：立刻清空旧结果并禁用操作，且旧目标迟到响应被拒绝
        let genA2 = cockpit.beginLoad(for: targetA)
        XCTAssertTrue(cockpit.syncTarget(targetB))
        XCTAssertTrue(cockpit.builds.isEmpty)
        XCTAssertNil(cockpit.appID)
        XCTAssertFalse(cockpit.canOperateLoadedBuilds)
        XCTAssertFalse(cockpit.applyLoadResult(target: targetA, generation: genA2, appID: "appA", builds: [sampleBuild], betaGroups: ["QA"]))
        XCTAssertTrue(cockpit.builds.isEmpty)

        // 9C & 9H: 审批摘要展示真实应用/Bundle/版本且不裸露内部字段名，未映射状态显示中文
        let reviewBody = AppStore.formatCockpitApprovalSummary(
            appLabel: "示例应用",
            bundleID: "com.example.a",
            version: "2.3.0",
            buildNumber: "45",
            buildID: sampleBuild.id,
            detail: "确认提交该构建至 TestFlight 外部测试审核。"
        )
        XCTAssertTrue(reviewBody.contains("示例应用"))
        XCTAssertTrue(reviewBody.contains("com.example.a"))
        XCTAssertTrue(reviewBody.contains("v2.3.0 (Build 45)"))
        XCTAssertFalse(reviewBody.contains("usesNonExemptEncryption"))
        XCTAssertEqual(ASCTestFlightCockpitView.localizedBetaState("SOME_FUTURE_UNKNOWN_STATE"), "状态待核对")
    }

    func testHeavyAsyncOperationsLeaveMainThreadReadOnlyCleanupAndStatePruning() async throws {
        // R11-B1: 从 @MainActor Task 直接调用 5 个重磁盘/哈希/构建入口，必须全部离开主线程 (!Thread.isMainThread)
        let fm = FileManager.default
        let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let repoDir = base.appendingPathComponent("repo")
        let cleanupDir = base.appendingPathComponent("import-dir")
        try fm.createDirectory(at: repoDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cleanupDir, withIntermediateDirectories: true)
        defer { DeliveryWorkspace.removeReadOnlyTree(at: base) }
        try await RepositorySession.initialize(repoDir, name: "main", remote: nil)
        try Data("hello".utf8).write(to: repoDir.appendingPathComponent("a.swift"))
        let cleanupTracker = RepositoryImportTracker()
        try await RepositorySession.initialize(cleanupDir, name: "main", remote: nil, tracker: cleanupTracker)

        let observed = OSAllocatedUnfairLock<[String: Bool]>(initialState: [:])
        RepositorySession.executionThreadProbe = { label, isMain in
            observed.withLock { $0[label] = isMain }
        }
        defer { RepositorySession.executionThreadProbe = nil }

        XCTAssertTrue(Self.isCurrentlyOnMainThread(), "测试本身运行在 @MainActor 上，确保能捕获 SE-0461 滞留主线程缺陷")
        _ = try await RepositorySession.buildInputs(repoDir.path)
        let repo = try await RepositorySession.open(repoDir.path)
        _ = try await repo.snapshot()
        _ = try? await DeliveryToolchain.capture("/nonexistent/Xcode.app/Contents/Developer")
        _ = await AppStore.offerRestrictedImportCleanup(tracker: cleanupTracker, confirm: { _ in false })

        let dummyReq = BuildRequest(
            projectID: UUID(),
            projectRootPath: base.appendingPathComponent("missing-proj").path,
            iosProjectDirectory: base.appendingPathComponent("missing-proj").path,
            techStack: .nativeIOS,
            workspacePath: nil,
            xcodeprojPath: nil,
            appDisplayName: "Probe",
            projectName: "Probe",
            bundleIdentifier: "com.example.probe",
            scheme: "Probe",
            configuration: "Debug",
            packagingType: .development,
            signingMode: .automatic,
            developmentTeam: "",
            manualSigningIdentityName: "",
            manualProfile: nil,
            fastPackForDev: false,
            cleanBeforeBuild: false,
            autoIncrementBuild: false,
            allowProvisioningUpdates: false,
            includeSymbols: false,
            extraXcodebuildArgs: "",
            managedVaultDirectory: base.appendingPathComponent("vault").path,
            namingRule: .appVersionBuild,
            marketingVersion: "1.0.0",
            buildNumber: "1",
            gitBranch: "main",
            changelog: "",
            distributions: [],
            bots: []
        )
        let cancelBox = ProcessCancellationBox()
        cancelBox.cancel()
        _ = await BuildEngine.execute(
            request: dummyReq,
            cancellationBox: cancelBox,
            callbacks: BuildEngineCallbacks(
                onStageChange: { _, _ in },
                onProgress: { _ in },
                onLog: { _, _ in }
            )
        )

        let recorded = observed.withLock { $0 }
        for label in ["buildInputs", "snapshot", "toolchainCapture", "offerRestrictedImportCleanup", "buildExecute"] {
            XCTAssertEqual(recorded[label], false, "入口 \(label) 在 SE-0461 下必须离开主线程执行")
        }

        // R11-m1: 含 0555 只读子目录和 0444 只读文件的临时树必须可彻底清理，不静默残留
        let roTree = base.appendingPathComponent("readonly-tree")
        let roSub = roTree.appendingPathComponent("locked-sub")
        try fm.createDirectory(at: roSub, withIntermediateDirectories: true)
        let roFile = roSub.appendingPathComponent("dep.txt")
        try Data("immutable".utf8).write(to: roFile)
        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: roFile.path)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: roSub.path)
        DeliveryWorkspace.removeReadOnlyTree(at: roTree)
        XCTAssertFalse(fm.fileExists(atPath: roTree.path), "removeReadOnlyTree 必须彻底清理 0555 只读子树")

        // R11-m2: 删除历史记录同步清理孤立 drafts / rangeDrafts，并限制 groupObservations / groupQueries / groupRelations 上限
        let store = AppStore(inMemoryOnly: true)
        let projectID = UUID()
        let rec1 = BuildRecord(
            projectID: projectID, projectName: "Demo", bundleIdentifier: "com.example.demo",
            scheme: "Demo", configuration: "Release", packagingType: .adHoc,
            version: "1.0", buildNumber: "1", gitBranch: "main", changelog: "",
            startedAt: Date(), finishedAt: Date(), status: .succeeded
        )
        let rec2 = BuildRecord(
            projectID: projectID, projectName: "Demo", bundleIdentifier: "com.example.demo",
            scheme: "Demo", configuration: "Release", packagingType: .adHoc,
            version: "1.0", buildNumber: "2", gitBranch: "main", changelog: "",
            startedAt: Date(), finishedAt: Date(), status: .succeeded
        )
        store.buildHistory = [rec1, rec2]
        let key1 = rec1.id.uuidString + "TARGET_A"
        let key2 = rec2.id.uuidString + "TARGET_A"
        store.deliveryState.drafts[key1] = "draft1"
        store.deliveryState.drafts[key2] = "draft2"
        store.deliveryState.rangeDrafts = [
            key1: DeliveryState.DraftRevision(start: "a", end: "b", rule: 2, revision: 1, generated: "g1", previous: "p1"),
            key2: DeliveryState.DraftRevision(start: "c", end: "d", rule: 2, revision: 1, generated: "g2", previous: "p2")
        ]
        var obs: [String: [String]] = [:]
        var queries: [String: UUID] = [:]
        var rels: [String: DeliveryState.GroupObservation] = [:]
        for i in 0..<130 {
            let k = "issuer/app/build-\(String(format: "%03d", i))"
            obs[k] = ["row"]
            queries[k] = UUID()
            rels["\(k)/grp"] = DeliveryState.GroupObservation(
                checkedAt: Date(timeIntervalSince1970: Double(1_700_000_000 + i)),
                member: true,
                available: true,
                detail: "可测试"
            )
        }
        store.deliveryState.groupObservations = obs
        store.deliveryState.groupQueries = queries
        store.deliveryState.groupRelations = rels

        _ = store.removeHistoryRecords([rec1], deleteFiles: false)
        XCTAssertNil(store.deliveryState.drafts[key1], "已删除历史记录的孤立草稿应同步清理")
        XCTAssertEqual(store.deliveryState.drafts[key2], "draft2")
        XCTAssertNil(store.deliveryState.rangeDrafts?[key1])
        XCTAssertNotNil(store.deliveryState.rangeDrafts?[key2])
        XCTAssertLessThanOrEqual(store.deliveryState.groupObservations?.count ?? 0, 100)
        XCTAssertLessThanOrEqual(store.deliveryState.groupQueries?.count ?? 0, 100)
        XCTAssertLessThanOrEqual(store.deliveryState.groupRelations?.count ?? 0, 100)

        // R10-n1: RepositoryPanelModel 尾随单个换行不计入额外空行
        let panelModel = RepositoryPanelModel()
        panelModel.output = "## No commits yet on main\n?? 示例工程.swift\n"
        XCTAssertEqual(panelModel.lines.count, 2)
    }

    private nonisolated static func isCurrentlyOnMainThread() -> Bool {
        Thread.isMainThread
    }
}
