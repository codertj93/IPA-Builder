import XCTest
import SwiftUI
import AppKit
@testable import IPABuilder

final class IPABuilderTests: XCTestCase {

    func testConciseStandardIPANaming() {
        let appVerChannel = IPANamingRule.appVersionChannel.resolveFileName(
            appName: "DemoApp",
            version: "1.0.14",
            build: "42",
            branch: "feature/very-long-branch-name-for-qa-testing-v2",
            packType: .development
        )
        XCTAssertEqual(appVerChannel, "DemoApp_1.0.14_dev.ipa")

        let branchChannel = IPANamingRule.branchChannel.resolveFileName(
            appName: "DemoApp",
            version: "1.0.14",
            build: "42",
            branch: "feature/very-long-branch-name-for-qa-testing-v2",
            packType: .testFlight
        )
        XCTAssertTrue(branchChannel.hasSuffix("_tf.ipa"))
        XCTAssertLessThanOrEqual(branchChannel.count, 32)

        let appVerBuild = IPANamingRule.appVersionBuild.resolveFileName(
            appName: "DemoApp",
            version: "2.1.0",
            build: "18",
            branch: "main",
            packType: .adHoc
        )
        XCTAssertEqual(appVerBuild, "DemoApp_2.1.0_b18.ipa")
    }

    func testProvisioningProfileWildcardMatching() {
        let exact = ProvisioningProfileInfo(
            uuid: "1",
            name: "Exact",
            teamID: "TEAM123",
            teamName: "Team",
            appIDPattern: "TEAM123.com.example.app",
            creationDate: nil,
            expirationDate: Date().addingTimeInterval(86400 * 30),
            profileType: .development,
            provisionedDeviceCount: 5,
            filePath: ""
        )
        XCTAssertTrue(exact.matches(bundleIdentifier: "com.example.app"))
        XCTAssertFalse(exact.matches(bundleIdentifier: "com.example.other"))

        let wildcard = ProvisioningProfileInfo(
            uuid: "2",
            name: "Wildcard",
            teamID: "TEAM123",
            teamName: "Team",
            appIDPattern: "TEAM123.com.example.*",
            creationDate: nil,
            expirationDate: Date().addingTimeInterval(86400 * 30),
            profileType: .adHoc,
            provisionedDeviceCount: 10,
            filePath: ""
        )
        XCTAssertTrue(wildcard.matches(bundleIdentifier: "com.example.app"))
        XCTAssertTrue(wildcard.matches(bundleIdentifier: "com.example.beta"))
        XCTAssertFalse(wildcard.matches(bundleIdentifier: "com.other.app"))
    }

    func testReadinessEvaluationForHybridAndManualSigning() {
        let validProfile = ProvisioningProfileInfo(
            uuid: "prof-uuid-1",
            name: "MyApp Dev Profile",
            teamID: "TEAM999",
            teamName: "My Team",
            appIDPattern: "TEAM999.com.demo.app",
            creationDate: nil,
            expirationDate: Date().addingTimeInterval(86400 * 60),
            profileType: .development,
            provisionedDeviceCount: 12,
            filePath: "/tmp/test.mobileprovision"
        )
        let cert = SigningIdentityInfo(sha1: "AABBCC", name: "Apple Development: Dev (ABC123)")

        // Flutter 缺少 Generated.xcconfig 应被阻断
        var flutterDep = DependencyStatus()
        flutterDep.techStack = .flutter
        flutterDep.flutterGeneratedReady = false

        let blockedScan = ProjectScanResult(
            projectRootPath: "/tmp/demo",
            iosProjectDirectory: "/tmp/demo/ios",
            workspacePath: "/tmp/demo/ios/Runner.xcworkspace",
            xcodeprojPath: "/tmp/demo/ios/Runner.xcodeproj",
            projectName: "Runner",
            displayName: "DemoFlutter",
            bundleIdentifier: "com.demo.app",
            marketingVersion: "1.0.0",
            buildNumber: "1",
            deploymentTarget: "14.0",
            swiftVersion: "5.0",
            developmentTeam: "",
            codeSignStyle: "Manual",
            codeSignIdentity: "",
            provisioningProfileSpecifier: "",
            primarySchemes: ["Runner"],
            allSchemes: ["Runner"],
            configurations: ["Debug", "Release"],
            targets: ["Runner"],
            appIconPath: nil,
            dependencyStatus: flutterDep,
            gitInfo: GitRepositoryInfo(),
            infoPlist: InfoPlistSummary(),
            entitlements: EntitlementSummary(),
            matchedProfiles: [validProfile],
            allLocalProfiles: [validProfile],
            signingIdentities: [cert],
            discoveredP8Paths: [],
            availablePackagingTypes: [],
            readinessReport: BuildReadinessReport(),
            diagnostics: []
        )

        let blockedReport = ProjectScanner.evaluateReadiness(
            scan: blockedScan,
            signingMode: .manual,
            manualIdentity: "",
            manualProfileUUID: "",
            hasXcodebuild: true
        )
        XCTAssertEqual(blockedReport.status, .blocked)
        XCTAssertGreaterThanOrEqual(blockedReport.blockers.count, 2) // Flutter blocker + missing manual signing

        // 修复 Flutter 状态并配置手动证书与描述文件后，应判定为具备打包能力
        var readyScan = blockedScan
        readyScan.dependencyStatus.flutterGeneratedReady = true
        let readyReport = ProjectScanner.evaluateReadiness(
            scan: readyScan,
            signingMode: .manual,
            manualIdentity: cert.name,
            manualProfileUUID: validProfile.uuid,
            hasXcodebuild: true
        )
        XCTAssertEqual(readyReport.status, .ready)
        XCTAssertTrue(readyReport.canBuild)
    }

    func testBotTemplateRendering() {
        let ctx = BotMessageContext.sample()
        let rendered = ctx.render("App: {appName} v{version} ({build}) on {branch} -> {downloadUrl}")
        XCTAssertTrue(rendered.contains("v2.4.0"))
        XCTAssertTrue(rendered.contains("(108)"))
        XCTAssertTrue(rendered.contains("release/2.4.0"))
        XCTAssertTrue(rendered.contains("https://www.pgyer.com/demo"))
    }

    func testThemeModes() {
        XCTAssertNil(AppThemeMode.system.preferredColorScheme)
        XCTAssertEqual(AppThemeMode.light.preferredColorScheme, .light)
        XCTAssertEqual(AppThemeMode.dark.preferredColorScheme, .dark)
    }

    @MainActor
    func testNavigationBackAndForwardStack() {
        let store = AppStore(inMemoryOnly: true)
        store.backStack.removeAll()
        store.forwardStack.removeAll()
        store.selectedTab = .overview

        store.navigate(to: .build)
        XCTAssertEqual(store.selectedTab, .build)
        XCTAssertTrue(store.canGoBack)
        XCTAssertFalse(store.canGoForward)

        store.navigate(to: .distribute)
        XCTAssertEqual(store.selectedTab, .distribute)
        XCTAssertEqual(store.backStack.count, 2)

        store.goBack()
        XCTAssertEqual(store.selectedTab, .build)
        XCTAssertTrue(store.canGoForward)

        store.goBack()
        XCTAssertEqual(store.selectedTab, .overview)
        XCTAssertFalse(store.canGoBack)

        store.goForward()
        XCTAssertEqual(store.selectedTab, .build)
    }

    func testDistributionPlatformCompatibilityRules() {
        XCTAssertTrue(DistributionPlatform.pgyer.compatibility(with: .development).compatible)
        XCTAssertTrue(DistributionPlatform.pgyer.compatibility(with: .adHoc).compatible)
        XCTAssertFalse(DistributionPlatform.pgyer.compatibility(with: .testFlight).compatible)

        XCTAssertTrue(DistributionPlatform.firIm.compatibility(with: .adHoc).compatible)
        XCTAssertFalse(DistributionPlatform.firIm.compatibility(with: .testFlight).compatible)

        XCTAssertTrue(DistributionPlatform.testFlight.compatibility(with: .testFlight).compatible)
        XCTAssertFalse(DistributionPlatform.testFlight.compatibility(with: .development).compatible)
        XCTAssertFalse(DistributionPlatform.testFlight.compatibility(with: .adHoc).compatible)
    }

    func testPackagingTypeProactiveBlockingWithoutDistributionCert() {
        let devCert = SigningIdentityInfo(sha1: "DEV1", name: "Apple Development: Dev (ABC)")
        let devProfile = ProvisioningProfileInfo(
            uuid: "dev-p1",
            name: "Demo Dev",
            teamID: "TEAM1",
            teamName: "Team",
            appIDPattern: "TEAM1.com.demo.app",
            creationDate: nil,
            expirationDate: Date().addingTimeInterval(86400 * 30),
            profileType: .development,
            provisionedDeviceCount: 5,
            filePath: ""
        )
        let scan = ProjectScanResult(
            projectRootPath: "/tmp/demo",
            iosProjectDirectory: "/tmp/demo",
            workspacePath: nil,
            xcodeprojPath: "/tmp/demo/Demo.xcodeproj",
            projectName: "Demo",
            displayName: "Demo",
            bundleIdentifier: "com.demo.app",
            marketingVersion: "1.0",
            buildNumber: "1",
            deploymentTarget: "15.0",
            swiftVersion: "5.0",
            developmentTeam: "TEAM1",
            codeSignStyle: "Automatic",
            codeSignIdentity: "Apple Development",
            provisioningProfileSpecifier: "",
            primarySchemes: ["Demo"],
            allSchemes: ["Demo"],
            configurations: ["Debug", "Release"],
            targets: ["Demo"],
            appIconPath: nil,
            dependencyStatus: DependencyStatus(),
            gitInfo: GitRepositoryInfo(),
            infoPlist: InfoPlistSummary(),
            entitlements: EntitlementSummary(),
            matchedProfiles: [devProfile],
            allLocalProfiles: [devProfile],
            signingIdentities: [devCert],
            discoveredP8Paths: [],
            availablePackagingTypes: [],
            readinessReport: BuildReadinessReport(),
            diagnostics: []
        )

        let evals = ProjectScanner.evaluatePackagingTypes(
            scan: scan,
            signingMode: .projectDefault,
            manualIdentity: "",
            manualProfileUUID: ""
        )
        XCTAssertTrue(evals.first(where: { $0.type == .development })?.canPackage == true)
        XCTAssertTrue(evals.first(where: { $0.type == .adHoc })?.canPackage == false)
        XCTAssertTrue(evals.first(where: { $0.type == .testFlight })?.canPackage == false)
        XCTAssertTrue(evals.first(where: { $0.type == .enterprise })?.canPackage == false)

        let tfReadiness = ProjectScanner.evaluateReadiness(
            scan: scan,
            packagingType: .testFlight,
            signingMode: .projectDefault,
            manualIdentity: "",
            manualProfileUUID: "",
            hasXcodebuild: true
        )
        XCTAssertFalse(tfReadiness.canBuild)
    }

    func testBuildErrorAdvisorDiagnostics() {
        let noAcc = BuildErrorAdvisor.diagnose(errorText: "error: No Accounts: Add a new account in Accounts settings.")
        XCTAssertNotNil(noAcc)
        XCTAssertTrue(noAcc!.suggestion.contains("手动签名"))

        let sandbox = BuildErrorAdvisor.diagnose(errorText: "error: Sandbox: rsync.samba(1234) deny(1) file-read-data")
        XCTAssertNotNil(sandbox)
        XCTAssertTrue(sandbox!.suggestion.contains("ENABLE_USER_SCRIPT_SANDBOXING"))
    }

    @MainActor
    func testBuildPresetsLifecycle() {
        let store = AppStore(inMemoryOnly: true)
        let record = IOSProjectRecord(rootPath: "/tmp/preset-demo")
        store.projects.insert(record, at: 0)
        store.updateProject(record.id) { p in
            p.selectedPackagingType = .development
            p.selectedConfiguration = "Debug"
            p.cleanBeforeBuild = true
        }
        store.saveCurrentConfigAsPreset(name: "日常测试包", for: record.id)
        let saved = store.projects.first(where: { $0.id == record.id })?.presets.first
        XCTAssertEqual(saved?.name, "日常测试包")
        XCTAssertEqual(saved?.cleanBeforeBuild, true)

        store.updateProject(record.id) { $0.cleanBeforeBuild = false }
        if let preset = saved {
            store.applyPreset(preset, for: record.id)
        }
        XCTAssertEqual(store.projects.first(where: { $0.id == record.id })?.cleanBeforeBuild, true)

        if let preset = saved {
            store.deletePreset(id: preset.id, for: record.id)
        }
        XCTAssertTrue(store.projects.first(where: { $0.id == record.id })?.presets.isEmpty ?? false)
        store.removeProject(id: record.id)
    }

    func testBackwardCompatibleV100Decoding() throws {
        // 1. 模拟 v1.0.0 的 BuildRecord JSON（不含 v1.0.1 新增的 dsymZipPath / dsymSizeBytes 字段）
        let projectID = UUID()
        let recordID = UUID()
        let v100RecordJSON = """
        {
          "id": "\(recordID.uuidString)",
          "projectID": "\(projectID.uuidString)",
          "projectName": "LegacyApp",
          "bundleIdentifier": "com.example.legacy",
          "scheme": "LegacyApp",
          "configuration": "Release",
          "packagingType": "adHoc",
          "version": "1.0.0",
          "buildNumber": "12",
          "gitBranch": "main",
          "changelog": "Initial release",
          "startedAt": 750000000,
          "finishedAt": 750000060,
          "status": "succeeded",
          "ipaPath": "/tmp/LegacyApp_1.0.0_adhoc.ipa",
          "ipaSizeBytes": 24000000,
          "distributionOutcomes": [],
          "botOutcomes": []
        }
        """
        let decodedRecord = try JSONDecoder().decode(BuildRecord.self, from: Data(v100RecordJSON.utf8))
        XCTAssertEqual(decodedRecord.id, recordID)
        XCTAssertEqual(decodedRecord.projectName, "LegacyApp")
        XCTAssertEqual(decodedRecord.ipaSizeBytes, 24_000_000)
        XCTAssertNil(decodedRecord.dsymZipPath)
        XCTAssertNil(decodedRecord.dsymSizeBytes)

        // 2. 模拟早期数组格式 selectedDistributionIDs -> 单选 selectedDistributionID 无损迁移
        let distID = UUID()
        let projID = UUID()
        let v100ProjectJSON = """
        {
          "id": "\(projID.uuidString)",
          "rootPath": "/tmp/legacy-ios",
          "selectedDistributionIDs": ["\(distID.uuidString)"]
        }
        """
        let decodedProject = try JSONDecoder().decode(IOSProjectRecord.self, from: Data(v100ProjectJSON.utf8))
        XCTAssertEqual(decodedProject.id, projID)
        XCTAssertEqual(decodedProject.selectedDistributionID, distID)
    }

    func testKeychainSecretRedactionAndHydration() {
        let pgy = DistributionProfile(
            name: "蒲公英测试",
            platform: .pgyer,
            pgyerAPIKey: "secret-pgy-api-key",
            pgyerPassword: "secret-install-pwd"
        )
        let fir = DistributionProfile(
            name: "fir 内测",
            platform: .firIm,
            firAPIToken: "secret-fir-token"
        )
        let tf = DistributionProfile(
            name: "TestFlight 审核",
            platform: .testFlight,
            ascKeyID: "KEY12345",
            ascIssuerID: "ISSUER-UUID",
            ascP8FilePath: "/tmp/private/AuthKey_KEY12345.p8"
        )
        let custom = DistributionProfile(
            name: "内网分发表",
            platform: .customHTTP,
            customUploadURL: "https://internal.example.com/upload",
            customAuthHeaderName: "Authorization",
            customAuthHeaderValue: "Bearer super-secret"
        )
        let bot = BotConfig(
            name: "发版群",
            platform: .dingTalk,
            webhookURL: "https://oapi.dingtalk.com/robot/send?access_token=demo",
            signingSecret: "SEC-secret-sign"
        )

        // 提取并脱敏
        let (cleanDists, cleanBots, secrets) = KeychainService.extractAndRedact(
            distributions: [pgy, fir, tf, custom],
            bots: [bot]
        )
        XCTAssertEqual(cleanDists[0].pgyerAPIKey, "")
        XCTAssertEqual(cleanDists[0].pgyerPassword, "")
        XCTAssertEqual(cleanDists[1].firAPIToken, "")
        XCTAssertEqual(cleanDists[3].customAuthHeaderValue, "")
        XCTAssertEqual(cleanBots[0].signingSecret, "")
        XCTAssertEqual(secrets.count, 5)

        // 还原回填
        let restored = KeychainService.hydrate(distributions: cleanDists, bots: cleanBots, secrets: secrets)
        XCTAssertEqual(restored.dists[0].pgyerAPIKey, "secret-pgy-api-key")
        XCTAssertEqual(restored.dists[0].pgyerPassword, "secret-install-pwd")
        XCTAssertEqual(restored.dists[1].firAPIToken, "secret-fir-token")
        XCTAssertEqual(restored.dists[3].customAuthHeaderValue, "Bearer super-secret")
        XCTAssertEqual(restored.bots[0].signingSecret, "SEC-secret-sign")

        // 团队共享配置包默认脱敏（同时脱敏 .p8 私钥路径）
        let redactedBundle = KeychainService.makeTeamConfigBundle(
            distributions: [pgy, tf],
            bots: [bot],
            redactSecrets: true
        )
        XCTAssertTrue(redactedBundle.redactedSecrets)
        XCTAssertEqual(redactedBundle.distributionProfiles[0].pgyerAPIKey, "")
        XCTAssertEqual(redactedBundle.distributionProfiles[1].ascKeyID, "KEY12345")
        XCTAssertEqual(redactedBundle.distributionProfiles[1].ascP8FilePath, "")
        XCTAssertEqual(redactedBundle.botConfigs[0].signingSecret, "")

        let fullBundle = KeychainService.makeTeamConfigBundle(
            distributions: [pgy, tf],
            bots: [bot],
            redactSecrets: false
        )
        XCTAssertFalse(fullBundle.redactedSecrets)
        XCTAssertEqual(fullBundle.distributionProfiles[0].pgyerAPIKey, "secret-pgy-api-key")
        XCTAssertEqual(fullBundle.distributionProfiles[1].ascP8FilePath, "/tmp/private/AuthKey_KEY12345.p8")
    }

    @MainActor
    func testTeamConfigMergeDeduplication() {
        let store = AppStore(inMemoryOnly: true)
        let existingDist = DistributionProfile(name: "蒲公英", platform: .pgyer, pgyerAPIKey: "my-local-key")
        let existingBot = BotConfig(name: "研发飞书群", platform: .feishu, webhookURL: "https://example.com/hook1")
        store.distributionProfiles = [existingDist]
        store.botConfigs = [existingBot]

        let incoming = TeamConfigBundle(
            schemaVersion: 1,
            exportedAt: Date(),
            redactedSecrets: true,
            distributionProfiles: [
                DistributionProfile(name: "蒲公英", platform: .pgyer, pgyerAPIKey: ""), // 重复项应跳过且不覆盖本地密钥
                DistributionProfile(name: "TestFlight 团队通道", platform: .testFlight, ascKeyID: "K999")
            ],
            botConfigs: [
                BotConfig(name: "研发飞书群", platform: .feishu, webhookURL: "https://example.com/other"),
                BotConfig(name: "测试钉钉群", platform: .dingTalk, webhookURL: "https://example.com/ding")
            ]
        )

        let stats = store.mergeTeamConfig(incoming)
        XCTAssertEqual(stats.addedDists, 1)
        XCTAssertEqual(stats.addedBots, 1)
        XCTAssertEqual(store.distributionProfiles.count, 2)
        XCTAssertEqual(store.botConfigs.count, 2)
        // 验证原有本地密钥未被覆盖
        XCTAssertEqual(store.distributionProfiles.first(where: { $0.name == "蒲公英" })?.pgyerAPIKey, "my-local-key")
    }

    func testIPADiffComparison() {
        let base = IPAInspectionResult(
            ipaPath: "/tmp/App_1.0.0.ipa",
            fileName: "App_1.0.0.ipa",
            ipaFileSizeBytes: 20_000_000,
            uncompressedAppBytes: 50_000_000,
            appName: "DemoApp",
            bundleIdentifier: "com.demo.app",
            version: "1.0.0",
            buildNumber: "10",
            minimumOSVersion: "14.0",
            executableName: "DemoApp",
            architectures: ["arm64"],
            extractedIconData: nil,
            signingAuthority: "Apple Distribution",
            profileName: "Demo AdHoc",
            profileUUID: "u1",
            profileType: .adHoc,
            teamName: "Demo",
            teamID: "T1",
            profileCreationDate: nil,
            profileExpirationDate: nil,
            provisionedUDIDs: [],
            entitlements: ["Push Notifications (production)"],
            urlSchemes: ["demo"],
            privacyPermissions: ["相机"],
            topSizeSegments: [
                IPASizeSegment(name: "DemoApp", category: "主程序二进制", bytes: 20_000_000, ratio: 0.4),
                IPASizeSegment(name: "Assets.car", category: "图片资源包", bytes: 10_000_000, ratio: 0.2),
                IPASizeSegment(name: "OldSDK.framework", category: "Framework", bytes: 5_000_000, ratio: 0.1)
            ]
        )

        let current = IPAInspectionResult(
            ipaPath: "/tmp/App_1.1.0.ipa",
            fileName: "App_1.1.0.ipa",
            ipaFileSizeBytes: 24_000_000,
            uncompressedAppBytes: 58_000_000,
            appName: "DemoApp",
            bundleIdentifier: "com.demo.app",
            version: "1.1.0",
            buildNumber: "15",
            minimumOSVersion: "15.0",
            executableName: "DemoApp",
            architectures: ["arm64"],
            extractedIconData: nil,
            signingAuthority: "Apple Distribution",
            profileName: "Demo AdHoc",
            profileUUID: "u1",
            profileType: .adHoc,
            teamName: "Demo",
            teamID: "T1",
            profileCreationDate: nil,
            profileExpirationDate: nil,
            provisionedUDIDs: [],
            entitlements: ["Push Notifications (production)", "Sign in with Apple"],
            urlSchemes: ["demo", "demo-pay"],
            privacyPermissions: ["相机", "相册读取"],
            topSizeSegments: [
                IPASizeSegment(name: "DemoApp", category: "主程序二进制", bytes: 22_000_000, ratio: 0.38),
                IPASizeSegment(name: "Assets.car", category: "图片资源包", bytes: 10_000_200, ratio: 0.17), // <1KB 噪点应被过滤
                IPASizeSegment(name: "NewVideoSDK.framework", category: "Framework", bytes: 11_000_000, ratio: 0.19)
            ]
        )

        let diff = IPAInspectorService.diff(baseline: base, current: current)
        XCTAssertEqual(diff.ipaSizeDeltaBytes, 4_000_000)
        XCTAssertEqual(diff.ipaSizeDeltaPercent, 20.0, accuracy: 0.01)
        XCTAssertEqual(diff.uncompressedDeltaBytes, 8_000_000)
        // NewVideoSDK (+11MB) 最大变化排第一，OldSDK (-5MB) 排第二，DemoApp (+2MB) 排第三，Assets.car (+200B) 被过滤
        XCTAssertEqual(diff.segmentDiffs.count, 3)
        XCTAssertEqual(diff.segmentDiffs[0].name, "NewVideoSDK.framework")
        XCTAssertTrue(diff.segmentDiffs[0].isAdded)
        XCTAssertEqual(diff.segmentDiffs[1].name, "OldSDK.framework")
        XCTAssertTrue(diff.segmentDiffs[1].isRemoved)
        XCTAssertEqual(diff.addedEntitlements, ["Sign in with Apple"])
        XCTAssertEqual(diff.addedPermissions, ["相册读取"])
        XCTAssertEqual(diff.addedURLSchemes, ["demo-pay"])
        XCTAssertTrue(diff.metadataNotes.contains(where: { $0.contains("1.0.0") && $0.contains("1.1.0") }))
        XCTAssertTrue(diff.metadataNotes.contains(where: { $0.contains("iOS 14.0") && $0.contains("iOS 15.0") }))
    }

    @MainActor
    func testVaultSmartPrunePolicies() throws {
        let store = AppStore(inMemoryOnly: true)
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("IPABuilderPruneTest-\(UUID().uuidString)")
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        func makeTempFile(_ name: String, size: Int) throws -> String {
            let url = tempDir.appendingPathComponent(name)
            try Data(repeating: 0x41, count: size).write(to: url)
            return url.path
        }

        let projA = UUID()
        let projB = UUID()

        let ipaA1 = try makeTempFile("A1.ipa", size: 4096)
        let dsymA1 = try makeTempFile("A1.dSYM.zip", size: 2048)
        let ipaA2 = try makeTempFile("A2.ipa", size: 4096)
        let ipaA3 = try makeTempFile("A3.ipa", size: 8192)
        let ipaB1 = try makeTempFile("B1.ipa", size: 4096)

        func makeRec(proj: UUID, status: BuildStatus, ipa: String?, dsym: String? = nil) -> BuildRecord {
            BuildRecord(
                projectID: proj,
                projectName: "App",
                bundleIdentifier: "com.demo",
                scheme: "App",
                configuration: "Release",
                packagingType: .development,
                version: "1.0",
                buildNumber: "1",
                gitBranch: "main",
                changelog: "",
                startedAt: Date(),
                finishedAt: Date(),
                status: status,
                ipaPath: ipa,
                ipaSizeBytes: ipa != nil ? 4096 : nil,
                dsymZipPath: dsym,
                dsymSizeBytes: dsym != nil ? 2048 : nil
            )
        }

        // buildHistory 按时间倒序排列：索引越小越新
        store.buildHistory = [
            makeRec(proj: projA, status: .succeeded, ipa: ipaA3),            // A 最新第1个（保留）
            makeRec(proj: projA, status: .succeeded, ipa: ipaA2),            // A 第2个（保留）
            makeRec(proj: projA, status: .failed, ipa: nil),                 // 失败记录（清理）
            makeRec(proj: projA, status: .succeeded, ipa: ipaA1, dsym: dsymA1), // A 第3个（超出2，应清理 + 删文件）
            makeRec(proj: projB, status: .succeeded, ipa: ipaB1)             // B 第1个（保留）
        ]

        // 策略1：仅清理失败记录
        let failPreview = store.previewVaultPrune(policy: .failedAndCancelledOnly)
        XCTAssertEqual(failPreview.recordsToRemove.count, 1)

        // 策略2：每个工程保留最近 2 个成功产物（应清理 1 条失败 + 1 条旧成功，释放 A1.ipa + A1.dSYM.zip = 6144 bytes）
        let keepPreview = store.previewVaultPrune(policy: .keepLatestPerProject(2))
        XCTAssertEqual(keepPreview.recordsToRemove.count, 2)
        XCTAssertEqual(keepPreview.reclaimableBytes, 6144)

        let result = store.pruneVault(policy: .keepLatestPerProject(2), deleteFiles: true)
        XCTAssertEqual(result.removedCount, 2)
        XCTAssertEqual(result.freedBytes, 6144)
        XCTAssertEqual(store.buildHistory.count, 3)
        XCTAssertFalse(fm.fileExists(atPath: ipaA1))
        XCTAssertFalse(fm.fileExists(atPath: dsymA1))
        XCTAssertTrue(fm.fileExists(atPath: ipaA2))
        XCTAssertTrue(fm.fileExists(atPath: ipaA3))
        XCTAssertTrue(fm.fileExists(atPath: ipaB1))
    }

    func testBackwardCompatibleV101BuildHooksDecoding() throws {
        // 验证 v1.0.1 的 IOSProjectRecord（不含 preBuildScript / postBuildScript）可无损解码
        let legacyJSON = """
        {
          "id": "\(UUID().uuidString)",
          "rootPath": "/tmp/v101-ios",
          "selectedScheme": "Demo",
          "selectedConfiguration": "Release"
        }
        """
        var decoded = try JSONDecoder().decode(IOSProjectRecord.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.preBuildScript, "")
        XCTAssertEqual(decoded.postBuildScript, "")

        // 配置脚本后编码再解码可无损往返
        decoded.preBuildScript = "echo pre"
        decoded.postBuildScript = "echo $IPA_BUILDER_DSYM_PATH"
        let roundTrip = try JSONDecoder().decode(IOSProjectRecord.self, from: try JSONEncoder().encode(decoded))
        XCTAssertEqual(roundTrip.preBuildScript, "echo pre")
        XCTAssertEqual(roundTrip.postBuildScript, "echo $IPA_BUILDER_DSYM_PATH")
    }

    @MainActor
    func testAllViewsRenderWithoutCrashing() {
        let store = makeDemoShowcaseStore()
        if let curr = store.ipaInspection {
            var base = curr
            base.version = "2.3.0"
            base.ipaFileSizeBytes = 34_000_000
            base.uncompressedAppBytes = 79_000_000
            store.ipaDiffReport = IPAInspectorService.diff(baseline: base, current: curr)
        }
        if let rec = store.latestBuildRecord {
            store.buildHistory = [rec]
        }

        let size = NSSize(width: 1180, height: 760)
        func renderCheck<V: View>(_ view: V) {
            let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
            host.frame = NSRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(host.fittingSize.width, 0)
        }

        renderCheck(MainWorkbenchView(store: store))
        store.selectedTab = .build
        renderCheck(MainWorkbenchView(store: store))
        store.selectedTab = .history
        renderCheck(MainWorkbenchView(store: store))
        store.selectedTab = .ipaInspector
        renderCheck(MainWorkbenchView(store: store))
        store.selectedTab = .distribute
        renderCheck(MainWorkbenchView(store: store))
        store.selectedTab = .settings
        renderCheck(MainWorkbenchView(store: store))
        renderCheck(VaultPruneSheet(store: store))
        renderCheck(DeviceInstallSheet(
            store: store,
            target: DeviceInstallTarget(ipaPath: "/tmp/demo.ipa", displayName: "Demo.ipa", isAppStoreBuild: false)
        ))
    }

    private static func repoRootPath() -> String {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // IPABuilderTests
            .deletingLastPathComponent() // IPABuilder
            .deletingLastPathComponent() // IPA-Builder
            .path
    }

    @MainActor
    func testGenerateDocsScreenshotsWhenRequested() throws {
        let env = ProcessInfo.processInfo.environment
        let shouldRender = env["GENERATE_DOCS_SCREENSHOTS"] == "1"
            || FileManager.default.fileExists(atPath: "/tmp/ipabuilder_render_docs")
        guard shouldRender else {
            return
        }

        let assetsDir = URL(fileURLWithPath: Self.repoRootPath()).appendingPathComponent("docs/assets").path
        try FileManager.default.createDirectory(atPath: assetsDir, withIntermediateDirectories: true)

        let demoStore = makeDemoShowcaseStore()

        // 1. 工程概览（白天模式）
        demoStore.selectedTab = .overview
        demoStore.themeMode = .light
        try renderShowcaseScreenshot(
            view: ShowcaseWindowFrame(store: demoStore, colorScheme: .light),
            appearance: NSAppearance(named: .aqua)!,
            outputPath: "\(assetsDir)/screenshot_overview_light.png"
        )

        // 2. 打包与日志工作台（夜间模式）
        demoStore.selectedTab = .build
        demoStore.themeMode = .dark
        try renderShowcaseScreenshot(
            view: ShowcaseWindowFrame(store: demoStore, colorScheme: .dark),
            appearance: NSAppearance(named: .darkAqua)!,
            outputPath: "\(assetsDir)/screenshot_build_dark.png"
        )

        // 3. IPA 静态体检仪（白天模式）
        demoStore.selectedTab = .ipaInspector
        demoStore.themeMode = .light
        try renderShowcaseScreenshot(
            view: ShowcaseWindowFrame(store: demoStore, colorScheme: .light),
            appearance: NSAppearance(named: .aqua)!,
            outputPath: "\(assetsDir)/screenshot_inspector_light.png"
        )
    }

    @MainActor
    private func renderShowcaseScreenshot<V: View>(view: V, appearance: NSAppearance, outputPath: String) throws {
        let size = NSSize(width: 1260, height: 780)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = appearance
        let hosting = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        hosting.appearance = appearance
        hosting.frame = NSRect(origin: .zero, size: size)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        hosting.layoutSubtreeIfNeeded()

        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            XCTFail("Failed to allocate bitmapImageRep")
            return
        }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            XCTFail("Failed to encode PNG")
            return
        }
        try pngData.write(to: URL(fileURLWithPath: outputPath))
    }

    @MainActor
    private func makeDemoShowcaseStore() -> AppStore {
        let store = AppStore(inMemoryOnly: true)
        store.toolchainInfo.hasXcodebuild = true
        store.toolchainInfo.hasAltool = true
        store.toolchainInfo.hasGit = true
        store.toolchainInfo.hasCocoaPods = true
        let devCert = SigningIdentityInfo(sha1: "A1B2C3D4", name: "Apple Development: OpenSource Dev (TEAM88)")
        let distCert = SigningIdentityInfo(sha1: "E5F6G7H8", name: "Apple Distribution: CloudNotes Inc. (TEAM88)")

        let devProfile = ProvisioningProfileInfo(
            uuid: "1111-2222-3333",
            name: "CloudNotes Development",
            teamID: "TEAM8899AA",
            teamName: "CloudNotes Inc.",
            appIDPattern: "TEAM8899AA.com.cloudnotes.ios",
            creationDate: Date().addingTimeInterval(-86400 * 40),
            expirationDate: Date().addingTimeInterval(86400 * 320),
            profileType: .development,
            provisionedDeviceCount: 18,
            filePath: "~/Library/Developer/Xcode/UserData/Provisioning Profiles/dev.mobileprovision"
        )
        let tfProfile = ProvisioningProfileInfo(
            uuid: "4444-5555-6666",
            name: "CloudNotes AppStore Distribution",
            teamID: "TEAM8899AA",
            teamName: "CloudNotes Inc.",
            appIDPattern: "TEAM8899AA.com.cloudnotes.ios",
            creationDate: Date().addingTimeInterval(-86400 * 20),
            expirationDate: Date().addingTimeInterval(86400 * 340),
            profileType: .appStore,
            provisionedDeviceCount: 0,
            filePath: "~/Library/Developer/Xcode/UserData/Provisioning Profiles/appstore.mobileprovision"
        )

        var dep = DependencyStatus()
        dep.techStack = .nativeIOS
        dep.usesCocoaPods = true
        dep.cocoaPodsHealth = .healthy
        dep.podCount = 34
        dep.usesSPM = true
        dep.spmPackageNames = ["Alamofire", "Kingfisher", "SnapKit", "Lottie"]
        dep.localFrameworks = ["CloudSyncKit", "MediaEngine", "AnalyticsCore"]

        let git = GitRepositoryInfo(
            isGitRepo: true,
            currentBranch: "release/2.4.0",
            shortCommitHash: "a8f31c2",
            latestCommitMessage: "feat: support Markdown live preview and iCloud sync optimization",
            latestCommitAuthor: "Jett",
            latestCommitDate: "18 minutes ago",
            hasUncommittedChanges: false,
            modifiedFileCount: 0,
            remoteURL: "https://github.com/example/CloudNotes-iOS.git",
            latestTag: "v2.3.9",
            recentCommits: [
                "- feat: support Markdown live preview and iCloud sync optimization (a8f31c2)",
                "- perf: reduce cold launch latency by 28% on iOS 18 (9c41d0e)",
                "- fix: resolve dark mode contrast issue in note editor toolbar (5b22e91)"
            ],
            commitHistory: [
                GitCommitItem(hash: "a8f31c2", message: "feat: support Markdown live preview and iCloud sync optimization", author: "Jett", relativeDate: "18 分钟前", isoDate: "2026-12-01"),
                GitCommitItem(hash: "9c41d0e", message: "perf: reduce cold launch latency by 28% on iOS 18", author: "Alex", relativeDate: "3 小时前", isoDate: "2026-12-01"),
                GitCommitItem(hash: "5b22e91", message: "fix: resolve dark mode contrast issue in note editor toolbar", author: "Mia", relativeDate: "昨天", isoDate: "2026-11-30"),
                GitCommitItem(hash: "3e109af", message: "chore: bump Alamofire & Kingfisher dependencies", author: "Jett", relativeDate: "2 天前", isoDate: "2026-11-29")
            ]
        )

        let plist = InfoPlistSummary(
            path: "/Users/dev/Workspace/CloudNotes/Info.plist",
            displayName: "CloudNotes",
            developmentRegion: "zh_CN",
            urlSchemes: ["cloudnotes", "cn-oauth"],
            applicationQueriesSchemes: ["weixin", "wechat", "alipay", "mqq", "lark"],
            privacyPermissions: ["相机", "相册读取", "相册写入", "Face ID", "本地网络"],
            backgroundModes: ["静默推送", "后台任务处理"],
            allowsArbitraryLoads: false,
            supportedOrientations: ["竖屏", "左横屏", "右横屏"],
            requiredDeviceCapabilities: ["arm64"],
            userInterfaceStyle: nil,
            usesNonExemptEncryption: false,
            supportsSceneManifest: true
        )

        let ent = EntitlementSummary(
            path: "/Users/dev/Workspace/CloudNotes/CloudNotes.entitlements",
            capabilities: ["Push Notifications (production)", "Associated Domains (1)", "App Groups (1)", "Sign in with Apple", "iCloud Container"],
            associatedDomains: ["applinks:share.cloudnotes.app"],
            appGroups: ["group.com.cloudnotes.shared"],
            apsEnvironment: "production"
        )

        let scan = ProjectScanResult(
            projectRootPath: "/Users/dev/Workspace/CloudNotes-iOS",
            iosProjectDirectory: "/Users/dev/Workspace/CloudNotes-iOS",
            workspacePath: "/Users/dev/Workspace/CloudNotes-iOS/CloudNotes.xcworkspace",
            xcodeprojPath: "/Users/dev/Workspace/CloudNotes-iOS/CloudNotes.xcodeproj",
            projectName: "CloudNotes",
            displayName: "CloudNotes",
            bundleIdentifier: "com.cloudnotes.ios",
            marketingVersion: "2.4.0",
            buildNumber: "108",
            deploymentTarget: "15.0",
            swiftVersion: "5.9",
            developmentTeam: "TEAM8899AA",
            codeSignStyle: "Automatic",
            codeSignIdentity: "Apple Development",
            provisioningProfileSpecifier: "",
            primarySchemes: ["CloudNotes", "CloudNotesWidget"],
            allSchemes: ["CloudNotes", "CloudNotesWidget"],
            configurations: ["Debug", "Staging", "Release"],
            targets: ["CloudNotes", "CloudNotesWidget"],
            appIconPath: URL(fileURLWithPath: Self.repoRootPath()).appendingPathComponent("docs/assets/logo.png").path,
            dependencyStatus: dep,
            gitInfo: git,
            infoPlist: plist,
            entitlements: ent,
            matchedProfiles: [devProfile, tfProfile],
            allLocalProfiles: [devProfile, tfProfile],
            signingIdentities: [devCert, distCert],
            discoveredP8Paths: [],
            availablePackagingTypes: [],
            readinessReport: BuildReadinessReport(),
            diagnostics: []
        )

        let pgyDist = DistributionProfile(name: "蒲公英内测", platform: .pgyer, isEnabled: true, pgyerAPIKey: "demo-key")
        let tfDist = DistributionProfile(name: "TestFlight 审核", platform: .testFlight, isEnabled: true, ascKeyID: "K123", ascIssuerID: "UUID", ascP8FilePath: "/tmp/key.p8")
        let feishuBot = BotConfig(name: "研发测试飞书群", platform: .feishu, webhookURL: "https://open.feishu.cn/open-apis/bot/v2/hook/demo")
        let dingBot = BotConfig(name: "发布播报钉钉群", platform: .dingTalk, webhookURL: "https://oapi.dingtalk.com/robot/send?access_token=demo")

        store.distributionProfiles = [pgyDist, tfDist]
        store.botConfigs = [feishuBot, dingBot]

        var proj = IOSProjectRecord(rootPath: scan.projectRootPath, lastScan: scan)
        proj.selectedScheme = "CloudNotes"
        proj.selectedConfiguration = "Debug"
        proj.selectedPackagingType = .development
        proj.selectedDistributionID = pgyDist.id
        proj.selectedBotIDs = [feishuBot.id]
        proj.presets = [
            BuildPreset(name: "日常测试包 · 蒲公英", packagingType: .development, scheme: "CloudNotes", configuration: "Debug", signingMode: .projectDefault, fastPackForDev: true, cleanBeforeBuild: false, autoIncrementBuild: false, namingRule: .appVersionChannel, selectedDistributionID: pgyDist.id, selectedBotIDs: [feishuBot.id]),
            BuildPreset(name: "TestFlight 提审包", packagingType: .testFlight, scheme: "CloudNotes", configuration: "Release", signingMode: .projectDefault, fastPackForDev: false, cleanBeforeBuild: true, autoIncrementBuild: true, namingRule: .appVersionChannel, selectedDistributionID: tfDist.id, selectedBotIDs: [feishuBot.id, dingBot.id])
        ]

        store.projects = [proj]
        store.selectedProjectID = proj.id
        store.changelogDraft = "- 支持 Markdown 实时预览与 iCloud 同步性能优化\n- 冷启动耗时降低 28%\n- 修复夜间模式下编辑器工具栏对比度问题"
        store.buildStatus = .succeeded
        store.buildProgress = 1.0
        store.currentBuildStage = .notify
        store.latestBuildRecord = BuildRecord(
            projectID: proj.id,
            projectName: "CloudNotes",
            bundleIdentifier: "com.cloudnotes.ios",
            scheme: "CloudNotes",
            configuration: "Debug",
            packagingType: .development,
            version: "2.4.0",
            buildNumber: "108",
            gitBranch: "release/2.4.0",
            changelog: store.changelogDraft,
            startedAt: Date().addingTimeInterval(-64),
            finishedAt: Date(),
            status: .succeeded,
            ipaPath: "/Users/dev/Library/Application Support/IPABuilder/Archives/CloudNotes/CloudNotes_2.4.0_dev.ipa",
            ipaSizeBytes: 38_420_000
        )
        store.liveLogs = [
            BuildLogLine(level: .info, text: "🚀 开始打包：CloudNotes [Development / Debug] · 技术栈：原生 iOS"),
            BuildLogLine(level: .success, text: "✅ CocoaPods 依赖完整性校验通过 (34 Pods)"),
            BuildLogLine(level: .command, text: "$ xcodebuild -workspace CloudNotes.xcworkspace -scheme CloudNotes -configuration Debug -destination generic/platform=iOS archive"),
            BuildLogLine(level: .info, text: "CompileSwift normal arm64 NoteEditorViewController.swift"),
            BuildLogLine(level: .info, text: "Ld build/CloudNotes.app/CloudNotes normal arm64"),
            BuildLogLine(level: .info, text: "CodeSign CloudNotes.app (Apple Development: OpenSource Dev)"),
            BuildLogLine(level: .success, text: "✅ Archive 编译归档成功"),
            BuildLogLine(level: .info, text: "⚡ 签名与描述文件校验通过，启用极速 IPA 封装模式..."),
            BuildLogLine(level: .success, text: "🎉 IPA 已归档至软件沙盒目录：CloudNotes_2.4.0_dev.ipa (38.4 MB)"),
            BuildLogLine(level: .info, text: "☁️ [蒲公英] 正在上传 IPA 至对象存储..."),
            BuildLogLine(level: .success, text: "✅ [蒲公英] 发布成功：https://www.pgyer.com/cloudnotes"),
            BuildLogLine(level: .success, text: "✅ 飞书消息发送成功 (研发测试飞书群)"),
            BuildLogLine(level: .success, text: "✨ 全部打包与分发流程已顺利完成！")
        ]

        store.ipaInspection = IPAInspectionResult(
            ipaPath: "/Users/dev/Library/Application Support/IPABuilder/Archives/CloudNotes/CloudNotes_2.4.0_dev.ipa",
            fileName: "CloudNotes_2.4.0_dev.ipa",
            ipaFileSizeBytes: 38_420_000,
            uncompressedAppBytes: 86_200_000,
            appName: "CloudNotes",
            bundleIdentifier: "com.cloudnotes.ios",
            version: "2.4.0",
            buildNumber: "108",
            minimumOSVersion: "15.0",
            executableName: "CloudNotes",
            architectures: ["arm64"],
            extractedIconData: try? Data(contentsOf: URL(fileURLWithPath: Self.repoRootPath()).appendingPathComponent("docs/assets/logo.png")),
            signingAuthority: "Apple Development: OpenSource Dev (TEAM88)",
            profileName: "CloudNotes Development",
            profileUUID: "1111-2222-3333-4444-555566667777",
            profileType: .development,
            teamName: "CloudNotes Inc.",
            teamID: "TEAM8899AA",
            profileCreationDate: Date().addingTimeInterval(-86400 * 40),
            profileExpirationDate: Date().addingTimeInterval(86400 * 320),
            provisionedUDIDs: [
                "00008130-001A2C4E1122001E",
                "00008120-000C4D923A80002E",
                "00008110-001658110E90801E",
                "00008101-0009348C3C02001E",
                "00008030-001E55421102802E",
                "00008140-001122334455001E"
            ],
            entitlements: ["Push Notifications (production)", "Associated Domains (1)", "App Groups (1)", "Sign in with Apple"],
            urlSchemes: ["cloudnotes", "cn-oauth"],
            privacyPermissions: ["相机", "相册读取", "相册写入", "Face ID", "本地网络"],
            topSizeSegments: [
                IPASizeSegment(name: "CloudNotes", category: "主程序二进制", bytes: 32_500_000, ratio: 0.38),
                IPASizeSegment(name: "MediaEngine.framework", category: "Framework", bytes: 21_400_000, ratio: 0.25),
                IPASizeSegment(name: "Assets.car", category: "图片资源包", bytes: 14_800_000, ratio: 0.17),
                IPASizeSegment(name: "CloudSyncKit.framework", category: "Framework", bytes: 9_600_000, ratio: 0.11),
                IPASizeSegment(name: "AnalyticsCore.framework", category: "Framework", bytes: 4_800_000, ratio: 0.06),
                IPASizeSegment(name: "CloudNotesWidget.appex", category: "App Extensions", bytes: 3_100_000, ratio: 0.03)
            ]
        )

        return store
    }

    func testRealIOSProjectScanIfAvailable() async throws {
        guard let samplePath = ProcessInfo.processInfo.environment["IPABUILDER_SAMPLE_IOS_PROJECT"],
              !samplePath.isEmpty,
              FileManager.default.fileExists(atPath: samplePath) else {
            throw XCTSkip("Set IPABUILDER_SAMPLE_IOS_PROJECT env var to run real iOS project integration scan test")
        }

        let scan = try await ProjectScanner.scanProject(at: samplePath)
        XCTAssertFalse(scan.projectName.isEmpty)
        XCTAssertFalse(scan.primarySchemes.isEmpty)
        XCTAssertFalse(scan.configurations.isEmpty)
        XCTAssertFalse(scan.availablePackagingTypes.isEmpty)
    }
}

private struct ShowcaseWindowFrame: View {
    @Bindable var store: AppStore
    let colorScheme: ColorScheme

    var body: some View {
        HStack(spacing: 0) {
            SidebarView(store: store)
                .frame(width: 266)
                .background(Color(nsColor: .underPageBackgroundColor))
            Divider()
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.left").foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(store.selectedTab == .ipaInspector ? "IPA 体检仪" : (store.selectedProject?.displayTitle ?? "IPA Builder"))
                            .font(.system(size: 14, weight: .semibold))
                        Text(store.selectedTab.title + " · com.cloudnotes.ios")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "hammer").foregroundStyle(.secondary)
                    Image(systemName: "arrow.clockwise").foregroundStyle(.secondary)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 11)
                .background(.bar)
                Divider()

                Group {
                    switch store.selectedTab {
                    case .overview:
                        if let proj = store.selectedProject {
                            ProjectOverviewView(store: store, project: proj)
                        }
                    case .build:
                        if let proj = store.selectedProject {
                            BuildWorkbenchView(store: store, project: proj)
                        }
                    case .ipaInspector:
                        IPAInspectorView(store: store)
                    default:
                        EmptyView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
            }
        }
        .preferredColorScheme(colorScheme)
    }
}
