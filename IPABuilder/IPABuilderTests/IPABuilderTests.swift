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
        XCTAssertFalse(DistributionPlatform.testFlight.compatibility(with: .enterprise).compatible)
        XCTAssertFalse(DistributionPlatform.customHTTP.compatibility(with: .testFlight).compatible)
        XCTAssertTrue(DistributionPlatform.customHTTP.compatibility(with: .adHoc).compatible)
    }

    @MainActor
    func testStrictPackagingToDistributionFilteringAndLinkage() throws {
        let store = AppStore(inMemoryOnly: true)
        let tempP8 = FileManager.default.temporaryDirectory.appendingPathComponent("AuthKey_TEST_\(UUID().uuidString).p8")
        try Data("FAKE_P8".utf8).write(to: tempP8)
        defer { try? FileManager.default.removeItem(at: tempP8) }

        let pgy = DistributionProfile(name: "蒲公英内测", platform: .pgyer, isEnabled: true, pgyerAPIKey: "key-123")
        let fir = DistributionProfile(name: "fir内测", platform: .firIm, isEnabled: true, firAPIToken: "tok-123")
        let custom = DistributionProfile(name: "内网上传", platform: .customHTTP, isEnabled: true, customUploadURL: "https://upload.example.com/ipa")
        let tf = DistributionProfile(name: "TestFlight通道", platform: .testFlight, isEnabled: true, ascKeyID: "K1", ascIssuerID: "I1", ascP8FilePath: tempP8.path)

        store.distributionProfiles = [pgy, fir, custom, tf]

        // 1. 严格按打包类型过滤分发列表
        let tfDists = store.compatibleDistributions(for: .testFlight)
        XCTAssertEqual(tfDists.map(\.id), [tf.id])

        let adHocDists = store.compatibleDistributions(for: .adHoc)
        XCTAssertEqual(Set(adHocDists.map(\.id)), Set([pgy.id, fir.id, custom.id]))
        XCTAssertFalse(adHocDists.contains(where: { $0.platform == .testFlight }))

        // 2. 切换打包类型时自动联动分发模式
        var proj = IOSProjectRecord(rootPath: "/tmp/linkage-demo")
        proj.selectedPackagingType = .adHoc
        proj.selectedDistributionID = pgy.id
        store.projects = [proj]

        // 在 Ad-Hoc 下尝试强制选择 TestFlight 必须被拦截
        store.selectDistribution(tf.id, for: proj.id)
        XCTAssertEqual(store.projects[0].selectedDistributionID, pgy.id)

        // 切换至 TestFlight 时，原蒲公英不适用应安全回退为「仅本地打包（nil）」，绝不擅自替用户勾选上传 TestFlight
        store.updatePackagingType(for: proj.id, to: .testFlight)
        XCTAssertNil(store.projects[0].selectedDistributionID)

        // 用户在 TestFlight 模式下主动勾选已配置好的 TestFlight 通道应成功
        store.selectDistribution(tf.id, for: proj.id)
        XCTAssertEqual(store.projects[0].selectedDistributionID, tf.id)

        // 再切回 Ad-Hoc 时，自动清除不适用的 TestFlight 通道回到「仅本地打包」
        store.updatePackagingType(for: proj.id, to: .adHoc)
        XCTAssertNil(store.projects[0].selectedDistributionID)

        // 用户主动选择「仅本地打包」后切换回 TestFlight，应继续保持「仅本地打包」不强制上传
        store.updatePackagingType(for: proj.id, to: .testFlight)
        XCTAssertNil(store.projects[0].selectedDistributionID)

        // 再切回 Ad-Hoc 并选中蒲公英后，切到 Development（同属内测兼容体系）应保留蒲公英
        store.updatePackagingType(for: proj.id, to: .adHoc)
        store.selectDistribution(pgy.id, for: proj.id)
        store.updatePackagingType(for: proj.id, to: .development)
        XCTAssertEqual(store.projects[0].selectedDistributionID, pgy.id)

        // 3. 停用已关联的分发渠道必须自动从工程解绑，避免幽灵选中状态
        var disabledPgy = pgy
        disabledPgy.isEnabled = false
        store.updateDistributionProfile(disabledPgy)
        XCTAssertNil(store.projects[0].selectedDistributionID)
        XCTAssertNil(store.effectiveSelectedDistribution(for: store.projects[0]))

        // 4. 配置参数精细化校验（密码安装缺密码 / .p8 文件不存在）
        let badPwdPgy = DistributionProfile(name: "密码蒲公英", platform: .pgyer, pgyerAPIKey: "k", pgyerInstallType: .passwordInstall, pgyerPassword: "")
        XCTAssertFalse(badPwdPgy.isConfigured)
        XCTAssertNotNil(badPwdPgy.configurationWarning)

        let missingP8TF = DistributionProfile(name: "失效TF", platform: .testFlight, ascKeyID: "K1", ascIssuerID: "I1", ascP8FilePath: "/tmp/nonexistent_\(UUID().uuidString).p8")
        XCTAssertFalse(missingP8TF.isConfigured)
        XCTAssertTrue(missingP8TF.configurationWarning?.contains(".p8") == true)
    }

    @MainActor
    func testBotRequiresActiveCloudDistributionChannel() {
        let store = AppStore(inMemoryOnly: true)
        let pgy = DistributionProfile(name: "蒲公英", platform: .pgyer, isEnabled: true, pgyerAPIKey: "api-key")
        let bot = BotConfig(name: "飞书研发群", platform: .feishu, webhookURL: "https://open.feishu.cn/open-apis/bot/v2/hook/demo", isEnabled: true)
        store.distributionProfiles = [pgy]
        store.botConfigs = [bot]

        var proj = IOSProjectRecord(rootPath: "/tmp/bot-dep-demo")
        proj.selectedPackagingType = .adHoc
        proj.selectedDistributionID = nil // 仅本地打包
        proj.selectedBotIDs = [bot.id]
        store.projects = [proj]

        // 1. 仅本地打包时，无在线安装链接，effectiveSelectedBots 必须为空
        XCTAssertTrue(store.hasAnyConfiguredDistribution)
        XCTAssertTrue(store.effectiveSelectedBots(for: store.projects[0]).isEmpty)

        // 2. 选择云端分发渠道（蒲公英）后，机器人立即生效
        store.selectDistribution(pgy.id, for: proj.id)
        XCTAssertEqual(store.effectiveSelectedBots(for: store.projects[0]).map(\.id), [bot.id])

        // 3. 停用或删除分发渠道后，hasAnyConfiguredDistribution 为 false，机器人自动失效
        store.deleteDistributionProfile(id: pgy.id)
        XCTAssertFalse(store.hasAnyConfiguredDistribution)
        XCTAssertTrue(store.effectiveSelectedBots(for: store.projects[0]).isEmpty)
    }

    @MainActor
    func testManualSigningAutoMatchesCertAndProfileOnPackagingSwitch() {
        let store = AppStore(inMemoryOnly: true)
        let devCert = SigningIdentityInfo(sha1: "D1", name: "Apple Development: Dev (T1)")
        let distCert = SigningIdentityInfo(sha1: "P1", name: "Apple Distribution: Corp (T1)")
        let devProf = ProvisioningProfileInfo(uuid: "u-dev", name: "App Dev", teamID: "T1", teamName: "Corp", appIDPattern: "T1.com.demo.app", creationDate: nil, expirationDate: Date().addingTimeInterval(86400 * 30), profileType: .development, provisionedDeviceCount: 5, filePath: "")
        let adHocProf = ProvisioningProfileInfo(uuid: "u-adhoc", name: "App AdHoc", teamID: "T1", teamName: "Corp", appIDPattern: "T1.com.demo.app", creationDate: nil, expirationDate: Date().addingTimeInterval(86400 * 30), profileType: .adHoc, provisionedDeviceCount: 20, filePath: "")
        let tfProf = ProvisioningProfileInfo(uuid: "u-tf", name: "App AppStore", teamID: "T1", teamName: "Corp", appIDPattern: "T1.com.demo.app", creationDate: nil, expirationDate: Date().addingTimeInterval(86400 * 30), profileType: .appStore, provisionedDeviceCount: 0, filePath: "")

        let scan = ProjectScanResult(
            projectRootPath: "/tmp/manual-match",
            iosProjectDirectory: "/tmp/manual-match",
            workspacePath: nil,
            xcodeprojPath: "/tmp/manual-match/Demo.xcodeproj",
            projectName: "Demo",
            displayName: "Demo",
            bundleIdentifier: "com.demo.app",
            marketingVersion: "1.0",
            buildNumber: "1",
            deploymentTarget: "15.0",
            swiftVersion: "5.0",
            developmentTeam: "T1",
            codeSignStyle: "Manual",
            codeSignIdentity: "",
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
            matchedProfiles: [devProf, adHocProf, tfProf],
            allLocalProfiles: [devProf, adHocProf, tfProf],
            signingIdentities: [devCert, distCert],
            discoveredP8Paths: [],
            availablePackagingTypes: [],
            readinessReport: BuildReadinessReport(),
            diagnostics: []
        )

        let proj = IOSProjectRecord(rootPath: "/tmp/manual-match", lastScan: scan)
        store.projects = [proj]

        // 切换手动签名（默认 Development）-> 自动匹配开发证书与开发描述文件
        store.updateSigningMode(for: proj.id, to: .manual)
        XCTAssertEqual(store.projects[0].manualSigningIdentityName, devCert.name)
        XCTAssertEqual(store.projects[0].manualProfileUUID, devProf.uuid)

        // 切换 Ad-Hoc -> 自动切换为发布证书与 Ad-Hoc 描述文件
        store.updatePackagingType(for: proj.id, to: .adHoc)
        XCTAssertEqual(store.projects[0].manualSigningIdentityName, distCert.name)
        XCTAssertEqual(store.projects[0].manualProfileUUID, adHocProf.uuid)

        // 切换 TestFlight -> 自动保持发布证书并切换为 App Store 描述文件
        store.updatePackagingType(for: proj.id, to: .testFlight)
        XCTAssertEqual(store.projects[0].manualSigningIdentityName, distCert.name)
        XCTAssertEqual(store.projects[0].manualProfileUUID, tfProf.uuid)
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

        if !store.projects.isEmpty {
            store.projects[0].lastScan?.extensionTargets = [
                AppExtensionTargetInfo(name: "CloudNotesWidget", bundleIdentifier: "com.cloudnotes.ios.widget", productType: "com.apple.product-type.app-extension", developmentTeam: "TEAM8899AA", codeSignStyle: "Automatic"),
                AppExtensionTargetInfo(name: "PushServiceExt", bundleIdentifier: "com.cloudnotes.ios.notification-service", productType: "com.apple.product-type.app-extension", developmentTeam: "TEAM8899AA", codeSignStyle: "Automatic")
            ]
            store.projects[0].lastScan?.availableContainers = [
                ProjectContainerCandidate(path: "/Users/dev/Workspace/CloudNotes-iOS/CloudNotes.xcworkspace", name: "CloudNotes.xcworkspace", isWorkspace: true),
                ProjectContainerCandidate(path: "/Users/dev/Workspace/CloudNotes-iOS/CloudNotes.xcodeproj", name: "CloudNotes.xcodeproj", isWorkspace: false)
            ]
            store.projects[0].lastScan?.usesGeneratedInfoPlist = true
            store.projects[0].lastScan?.versionStorageSource = "project.pbxproj"
        }

        let auditDir = "/tmp/ipabuilder_ui_audit"
        let shouldDumpAudit = FileManager.default.fileExists(atPath: auditDir)

        func renderCheck<V: View>(_ view: V, size: NSSize = NSSize(width: 1180, height: 760), auditName: String? = nil) {
            let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
            host.frame = NSRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(host.fittingSize.width, 0)

            if shouldDumpAudit, let auditName {
                let win = NSWindow(
                    contentRect: NSRect(origin: .zero, size: size),
                    styleMask: [.borderless],
                    backing: .buffered,
                    defer: false
                )
                win.isReleasedWhenClosed = false
                win.contentView = host
                host.layoutSubtreeIfNeeded()
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    if let png = rep.representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: auditDir).appendingPathComponent("\(auditName).png"))
                    }
                }
                win.contentView = nil
                win.orderOut(nil)
            }
        }

        renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1060, height: 740), auditName: "overview_1060")
        store.selectedTab = .build
        if !store.projects.isEmpty {
            store.projects[0].signingMode = .manual
        }
        renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1060, height: 740), auditName: "build_manual_1060")
        store.selectedTab = .history
        renderCheck(MainWorkbenchView(store: store))
        store.selectedTab = .ipaInspector
        renderCheck(MainWorkbenchView(store: store))
        store.selectedTab = .distribute
        renderCheck(MainWorkbenchView(store: store))
        store.selectedTab = .settings
        renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1060, height: 740), auditName: "settings_1060")
        renderCheck(VaultPruneSheet(store: store))
        renderCheck(DeviceInstallSheet(
            store: store,
            target: DeviceInstallTarget(ipaPath: "/tmp/demo.ipa", displayName: "Demo.ipa", isAppStoreBuild: false)
        ))
        if let proj = store.selectedProject {
            renderCheck(GitBranchSwitcherSheet(store: store, project: proj))
            renderCheck(PreBuildGitAlertSheet(
                store: store,
                context: PreBuildGitAlertContext(
                    projectID: proj.id,
                    projectName: proj.displayTitle,
                    rootPath: proj.rootPath,
                    status: GitWorkingTreeStatus(
                        isGitRepo: true,
                        currentBranch: "release/2.4.0",
                        upstreamBranch: "origin/release/2.4.0",
                        hasUncommittedChanges: true,
                        stagedOrModifiedCount: 2,
                        untrackedCount: 1,
                        changedFiles: ["[M] AppDelegate.swift", "[未跟踪] Temp.swift"],
                        behindCount: 3,
                        aheadCount: 1,
                        hasOngoingGitOperation: false
                    )
                )
            ))
        }
    }

    func testGitBranchSwitchDirtyGuardAndSafeStash() async throws {
        let fm = FileManager.default
        let repo = fm.temporaryDirectory.appendingPathComponent("IPABuilderGitTest-\(UUID().uuidString)")
        try fm.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repo) }

        func git(_ args: [String]) async {
            let res = await ShellRunner.run(executable: "/usr/bin/git", arguments: ["-C", repo.path] + args)
            XCTAssertTrue(res.succeeded, "git \(args.joined(separator: " ")) failed: \(res.combinedOutput)")
        }

        await git(["init", "-b", "main"])
        await git(["config", "user.email", "test@example.com"])
        await git(["config", "user.name", "Tester"])
        try Data("v1".utf8).write(to: repo.appendingPathComponent("README.md"))
        await git(["add", "."])
        await git(["commit", "-m", "initial commit"])
        await git(["checkout", "-b", "feature/pay"])
        await git(["checkout", "main"])

        // 制造未提交修改（1 个已修改 + 1 个未跟踪）
        try Data("v1-modified".utf8).write(to: repo.appendingPathComponent("README.md"))
        try Data("new".utf8).write(to: repo.appendingPathComponent("Untracked.swift"))

        let dirtyStatus = await GitService.inspectWorkingTree(at: repo.path)
        XCTAssertTrue(dirtyStatus.isGitRepo)
        XCTAssertEqual(dirtyStatus.currentBranch, "main")
        XCTAssertTrue(dirtyStatus.hasUncommittedChanges)
        XCTAssertEqual(dirtyStatus.stagedOrModifiedCount, 1)
        XCTAssertEqual(dirtyStatus.untrackedCount, 1)
        XCTAssertEqual(dirtyStatus.changedFiles.count, 2)

        let branches = await GitService.listBranches(at: repo.path)
        let featureBranch = try XCTUnwrap(branches.first(where: { $0.name == "feature/pay" }))

        // 1. 存在未提交代码时，直接切换分支必须被强制拒绝，且保留在原分支 main
        let blocked = await GitService.switchBranch(at: repo.path, target: featureBranch, stashFirst: false)
        XCTAssertFalse(blocked.succeeded)
        let stillMain = await GitService.inspectWorkingTree(at: repo.path)
        XCTAssertEqual(stillMain.currentBranch, "main")

        // 2. 用户显式选择「暂存修改并切换 (stashFirst: true)」时，应安全暂存并成功切换至 feature/pay
        let stashedSwitch = await GitService.switchBranch(at: repo.path, target: featureBranch, stashFirst: true)
        XCTAssertTrue(stashedSwitch.succeeded, stashedSwitch.message)
        let afterSwitch = await GitService.inspectWorkingTree(at: repo.path)
        XCTAssertEqual(afterSwitch.currentBranch, "feature/pay")
        XCTAssertFalse(afterSwitch.hasUncommittedChanges)

        // 3. 工作区干净时，可直接切回 main
        let mainBranch = try XCTUnwrap(branches.first(where: { $0.name == "main" }))
        let cleanSwitch = await GitService.switchBranch(at: repo.path, target: mainBranch, stashFirst: false)
        XCTAssertTrue(cleanSwitch.succeeded, cleanSwitch.message)
        let backMain = await GitService.inspectWorkingTree(at: repo.path)
        XCTAssertEqual(backMain.currentBranch, "main")
    }

    func testGitPreBuildBehindRemoteDetectionAndSafePull() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("IPABuilderGitSync-\(UUID().uuidString)")
        let bare = root.appendingPathComponent("remote.git")
        let cloneA = root.appendingPathComponent("cloneA")
        let cloneB = root.appendingPathComponent("cloneB")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        func git(at dir: URL, _ args: [String]) async {
            let res = await ShellRunner.run(executable: "/usr/bin/git", arguments: ["-C", dir.path] + args)
            XCTAssertTrue(res.succeeded, "git \(args.joined(separator: " ")) failed: \(res.combinedOutput)")
        }

        // 初始化裸仓库并从 cloneA 推送初始提交
        let initBare = await ShellRunner.run(executable: "/usr/bin/git", arguments: ["init", "--bare", bare.path])
        XCTAssertTrue(initBare.succeeded)
        let c1 = await ShellRunner.run(executable: "/usr/bin/git", arguments: ["clone", bare.path, cloneA.path])
        XCTAssertTrue(c1.succeeded)
        await git(at: cloneA, ["config", "user.email", "a@example.com"])
        await git(at: cloneA, ["config", "user.name", "DevA"])
        await git(at: cloneA, ["checkout", "-b", "main"])
        try Data("hello".utf8).write(to: cloneA.appendingPathComponent("App.swift"))
        await git(at: cloneA, ["add", "."])
        await git(at: cloneA, ["commit", "-m", "init"])
        await git(at: cloneA, ["push", "-u", "origin", "main"])

        // cloneB 克隆并推送一个新提交，使 cloneA 落后远端 1 个提交
        let c2 = await ShellRunner.run(executable: "/usr/bin/git", arguments: ["clone", "-b", "main", bare.path, cloneB.path])
        XCTAssertTrue(c2.succeeded)
        await git(at: cloneB, ["config", "user.email", "b@example.com"])
        await git(at: cloneB, ["config", "user.name", "DevB"])
        try Data("hello v2".utf8).write(to: cloneB.appendingPathComponent("App.swift"))
        await git(at: cloneB, ["add", "."])
        await git(at: cloneB, ["commit", "-m", "remote update"])
        await git(at: cloneB, ["push", "origin", "main"])

        // 1. 打包前检查应精准检测到 cloneA 落后远端 1 个未拉取提交
        let preCheck = await GitService.preBuildCheck(at: cloneA.path, fetchTimeout: 5.0)
        XCTAssertTrue(preCheck.fetchSucceeded)
        XCTAssertEqual(preCheck.behindCount, 1)
        XCTAssertTrue(preCheck.needsPreBuildAttention)

        // 2. 当 cloneA 存在未提交修改时，安全拉取必须被拒绝
        try Data("local dirty".utf8).write(to: cloneA.appendingPathComponent("App.swift"))
        let dirtyPull = await GitService.pullLatest(at: cloneA.path)
        XCTAssertFalse(dirtyPull.succeeded)

        // 3. 清理本地修改后，安全拉取应成功且 behindCount 归零
        await git(at: cloneA, ["checkout", "--", "App.swift"])
        let cleanPull = await GitService.pullLatest(at: cloneA.path)
        XCTAssertTrue(cleanPull.succeeded, cleanPull.message)
        let synced = await GitService.inspectWorkingTree(at: cloneA.path)
        XCTAssertEqual(synced.behindCount, 0)
        XCTAssertFalse(synced.needsPreBuildAttention)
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

    func testTargetBlockBuildSettingsParserSeparatesAppAndExtensions() {
        let sampleOutput = """
        Command line invocation:
            /Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild -showBuildSettings

        Build settings for action build and target AFNetworking:
            PRODUCT_TYPE = com.apple.product-type.framework
            WRAPPER_EXTENSION = framework
            PRODUCT_BUNDLE_IDENTIFIER = org.cocoapods.AFNetworking
            MARKETING_VERSION = 4.0.1
            CURRENT_PROJECT_VERSION = 1

        Build settings for action build and target CloudNotes:
            PRODUCT_TYPE = com.apple.product-type.application
            WRAPPER_EXTENSION = app
            PRODUCT_NAME = CloudNotes
            PRODUCT_BUNDLE_IDENTIFIER = com.cloudnotes.ios
            MARKETING_VERSION = 3.1.0
            CURRENT_PROJECT_VERSION = 88
            DEVELOPMENT_TEAM = TEAM888888
            CODE_SIGN_STYLE = Automatic

        Build settings for action build and target CloudNotesWidget:
            PRODUCT_TYPE = com.apple.product-type.app-extension
            WRAPPER_EXTENSION = appex
            PRODUCT_NAME = CloudNotesWidget
            PRODUCT_BUNDLE_IDENTIFIER = com.cloudnotes.ios.widget
            DEVELOPMENT_TEAM = TEAM888888
            CODE_SIGN_STYLE = Automatic

        Build settings for action build and target PushServiceExt:
            PRODUCT_TYPE = com.apple.product-type.app-extension
            WRAPPER_EXTENSION = appex
            PRODUCT_NAME = PushServiceExt
            PRODUCT_BUNDLE_IDENTIFIER = com.cloudnotes.ios.notification-service
            DEVELOPMENT_TEAM = TEAM888888
            CODE_SIGN_STYLE = Manual
        """

        let parsed = ProjectScanner.parseBuildSettingsOutput(sampleOutput, preferredTargetName: "CloudNotes")
        XCTAssertEqual(parsed.appTargetName, "CloudNotes")
        XCTAssertEqual(parsed.appSettings["PRODUCT_BUNDLE_IDENTIFIER"], "com.cloudnotes.ios")
        XCTAssertEqual(parsed.appSettings["MARKETING_VERSION"], "3.1.0")
        XCTAssertEqual(parsed.appSettings["CURRENT_PROJECT_VERSION"], "88")
        XCTAssertEqual(parsed.extensionTargets.count, 2)
        XCTAssertEqual(parsed.extensionTargets[0].bundleIdentifier, "com.cloudnotes.ios.widget")
        XCTAssertEqual(parsed.extensionTargets[0].kindLabel, "Widget")
        XCTAssertEqual(parsed.extensionTargets[1].bundleIdentifier, "com.cloudnotes.ios.notification-service")
        XCTAssertEqual(parsed.extensionTargets[1].kindLabel, "推送扩展")
    }

    func testModernGeneratedInfoPlistParsing() {
        let settings: [String: String] = [
            "GENERATE_INFOPLIST_FILE": "YES",
            "INFOPLIST_KEY_CFBundleDisplayName": "Modern SwiftUI App",
            "INFOPLIST_KEY_NSCameraUsageDescription": "用于扫码登录",
            "INFOPLIST_KEY_NSLocationWhenInUseUsageDescription": "用于附近门店定位",
            "INFOPLIST_KEY_UISupportedInterfaceOrientations": "UIInterfaceOrientationPortrait UIInterfaceOrientationLandscapeLeft",
            "INFOPLIST_KEY_ITSAppUsesNonExemptEncryption": "NO",
            "INFOPLIST_KEY_UIApplicationSceneManifest_Generation": "YES",
            "INFOPLIST_KEY_UIUserInterfaceStyle": "Automatic"
        ]

        let summary = ProjectScanner.parseInfoPlist(
            iosDir: "/tmp/nonexistent-modern-app",
            relativePath: "",
            fallbackProductName: "FallbackApp",
            buildSettings: settings
        )

        XCTAssertEqual(summary.displayName, "Modern SwiftUI App")
        XCTAssertTrue(summary.privacyPermissions.contains("相机"))
        XCTAssertTrue(summary.privacyPermissions.contains("使用期间定位"))
        XCTAssertEqual(summary.supportedOrientations, ["竖屏", "左横屏"])
        XCTAssertEqual(summary.usesNonExemptEncryption, false)
        XCTAssertTrue(summary.supportsSceneManifest)
        XCTAssertEqual(summary.userInterfaceStyle, "Automatic")
        XCTAssertTrue(summary.hasAnyDiscoverableConfig)
    }

    func testUniversalVersionAndBuildUpdating() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("IPABuilderVerTest-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // 1. 经典 project.pbxproj
        let classicProj = root.appendingPathComponent("Classic.xcodeproj")
        try fm.createDirectory(at: classicProj, withIntermediateDirectories: true)
        let pbxPath = classicProj.appendingPathComponent("project.pbxproj")
        try "MARKETING_VERSION = 1.0.0;\nCURRENT_PROJECT_VERSION = 1;\n".write(to: pbxPath, atomically: true, encoding: .utf8)
        let res1 = await ProjectScanner.updateVersionAndBuildDetailed(
            projectRoot: root.path,
            xcodeprojPath: classicProj.path,
            infoPlistPath: nil,
            newVersion: "2.3.0",
            newBuild: "45"
        )
        XCTAssertTrue(res1.succeeded, res1.message)
        XCTAssertEqual(res1.storageSource, "project.pbxproj")
        let pbxAfter = try String(contentsOf: pbxPath, encoding: .utf8)
        XCTAssertTrue(pbxAfter.contains("MARKETING_VERSION = 2.3.0;"))
        XCTAssertTrue(pbxAfter.contains("CURRENT_PROJECT_VERSION = 45;"))

        // 2. Xcode 27 project.xcproj (JSON)
        let modernProj = root.appendingPathComponent("Modern.xcodeproj")
        try fm.createDirectory(at: modernProj, withIntermediateDirectories: true)
        let xcprojPath = modernProj.appendingPathComponent("project.xcproj")
        try "{\n  \"MARKETING_VERSION\" : \"1.0.0\",\n  \"CURRENT_PROJECT_VERSION\" : \"2\"\n}\n".write(to: xcprojPath, atomically: true, encoding: .utf8)
        let res2 = await ProjectScanner.updateVersionAndBuildDetailed(
            projectRoot: root.path,
            xcodeprojPath: modernProj.path,
            infoPlistPath: nil,
            newVersion: "3.0.1",
            newBuild: "99"
        )
        XCTAssertTrue(res2.succeeded, res2.message)
        XCTAssertEqual(res2.storageSource, "project.xcproj")
        let xcprojAfter = try String(contentsOf: xcprojPath, encoding: .utf8)
        XCTAssertTrue(xcprojAfter.contains("\"MARKETING_VERSION\" : \"3.0.1\""))
        XCTAssertTrue(xcprojAfter.contains("\"CURRENT_PROJECT_VERSION\" : \"99\""))

        // 3. 物理 Info.plist 字面量回退
        let literalPlistPath = root.appendingPathComponent("LegacyInfo.plist")
        let literalDict: [String: Any] = [
            "CFBundleShortVersionString": "1.2.0",
            "CFBundleVersion": "10"
        ]
        try PropertyListSerialization.data(fromPropertyList: literalDict, format: .xml, options: 0).write(to: literalPlistPath)
        let res3 = await ProjectScanner.updateVersionAndBuildDetailed(
            projectRoot: root.path,
            xcodeprojPath: nil,
            infoPlistPath: literalPlistPath.path,
            newVersion: "1.5.0",
            newBuild: "22"
        )
        XCTAssertTrue(res3.succeeded, res3.message)
        XCTAssertEqual(res3.storageSource, "Info.plist")
        let plistDataAfter = try Data(contentsOf: literalPlistPath)
        let plistAfter = try XCTUnwrap(PropertyListSerialization.propertyList(from: plistDataAfter, format: nil) as? [String: Any])
        XCTAssertEqual(plistAfter["CFBundleShortVersionString"] as? String, "1.5.0")
        XCTAssertEqual(plistAfter["CFBundleVersion"] as? String, "22")

        // 4. Info.plist 使用 $(MARKETING_VERSION) 变量引用时禁止破坏原宏引用
        let macroPlistPath = root.appendingPathComponent("MacroInfo.plist")
        let macroDict: [String: Any] = [
            "CFBundleShortVersionString": "$(MARKETING_VERSION)",
            "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)"
        ]
        try PropertyListSerialization.data(fromPropertyList: macroDict, format: .xml, options: 0).write(to: macroPlistPath)
        let res4 = await ProjectScanner.updateVersionAndBuildDetailed(
            projectRoot: root.path,
            xcodeprojPath: nil,
            infoPlistPath: macroPlistPath.path,
            newVersion: "9.9.9",
            newBuild: "999"
        )
        XCTAssertFalse(res4.succeeded)
        let macroDataAfter = try Data(contentsOf: macroPlistPath)
        let macroAfter = try XCTUnwrap(PropertyListSerialization.propertyList(from: macroDataAfter, format: nil) as? [String: Any])
        XCTAssertEqual(macroAfter["CFBundleShortVersionString"] as? String, "$(MARKETING_VERSION)")
    }

    func testPureNativeRepoWithToolingPackageJsonNotMisclassifiedAsHybrid() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("IPABuilderHybridTest-\(UUID().uuidString)")
        let nativeRepo = root.appendingPathComponent("NativeWithHusky")
        let nativeIOS = nativeRepo.appendingPathComponent("ios")
        let rnRepo = root.appendingPathComponent("RealRNApp")
        let rnIOS = rnRepo.appendingPathComponent("ios")
        try fm.createDirectory(at: nativeIOS, withIntermediateDirectories: true)
        try fm.createDirectory(at: rnIOS, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // 纯原生仓库根目录放了 commitlint / husky 的 package.json
        let toolingPkg = """
        {
          "name": "native-ios-repo-tooling",
          "devDependencies": {
            "husky": "^9.0.0",
            "@commitlint/cli": "^19.0.0"
          }
        }
        """
        try toolingPkg.write(to: nativeRepo.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        XCTAssertFalse(ProjectScanner.isHybridManifestDirectory(nativeRepo))
        let nativeDep = await ProjectScanner.inspectDependencies(repoRoot: nativeRepo.path, iosDir: nativeIOS.path)
        XCTAssertEqual(nativeDep.techStack, .nativeIOS)

        // 真实 React Native 混编仓库
        let rnPkg = """
        {
          "name": "real-rn-app",
          "dependencies": {
            "react": "18.2.0",
            "react-native": "0.74.3"
          }
        }
        """
        try rnPkg.write(to: rnRepo.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        XCTAssertTrue(ProjectScanner.isHybridManifestDirectory(rnRepo))
        let rnDep = await ProjectScanner.inspectDependencies(repoRoot: rnRepo.path, iosDir: rnIOS.path)
        XCTAssertEqual(rnDep.techStack, .reactNative)
        XCTAssertEqual(rnDep.reactNativeVersion, "0.74.3")
    }

    func testMultiTargetExtensionProfileAutoMatchAndExportOptions() {
        let store = AppStore(inMemoryOnly: true)
        let future = Date().addingTimeInterval(86400 * 120)

        let mainProf = ProvisioningProfileInfo(
            uuid: "uuid-main-adhoc",
            name: "CloudNotes AdHoc",
            teamID: "TEAM888888",
            teamName: "CloudNotes Inc",
            appIDPattern: "TEAM888888.com.cloudnotes.ios",
            creationDate: Date(),
            expirationDate: future,
            profileType: .adHoc,
            provisionedDeviceCount: 12,
            filePath: "/tmp/main.mobileprovision"
        )
        let widgetProf = ProvisioningProfileInfo(
            uuid: "uuid-widget-adhoc",
            name: "CloudNotesWidget AdHoc",
            teamID: "TEAM888888",
            teamName: "CloudNotes Inc",
            appIDPattern: "TEAM888888.com.cloudnotes.ios.widget",
            creationDate: Date(),
            expirationDate: future,
            profileType: .adHoc,
            provisionedDeviceCount: 12,
            filePath: "/tmp/widget.mobileprovision"
        )
        let pushProf = ProvisioningProfileInfo(
            uuid: "uuid-push-adhoc",
            name: "PushService AdHoc",
            teamID: "TEAM888888",
            teamName: "CloudNotes Inc",
            appIDPattern: "TEAM888888.com.cloudnotes.ios.push",
            creationDate: Date(),
            expirationDate: future,
            profileType: .adHoc,
            provisionedDeviceCount: 12,
            filePath: "/tmp/push.mobileprovision"
        )

        let extensions = [
            AppExtensionTargetInfo(name: "CloudNotesWidget", bundleIdentifier: "com.cloudnotes.ios.widget", productType: "com.apple.product-type.app-extension", developmentTeam: "TEAM888888", codeSignStyle: "Manual"),
            AppExtensionTargetInfo(name: "PushService", bundleIdentifier: "com.cloudnotes.ios.push", productType: "com.apple.product-type.app-extension", developmentTeam: "TEAM888888", codeSignStyle: "Manual")
        ]

        let scan = ProjectScanResult(
            projectRootPath: "/tmp/CloudNotes",
            iosProjectDirectory: "/tmp/CloudNotes",
            xcodeprojPath: "/tmp/CloudNotes/CloudNotes.xcodeproj",
            projectName: "CloudNotes",
            displayName: "CloudNotes",
            bundleIdentifier: "com.cloudnotes.ios",
            marketingVersion: "3.1.0",
            buildNumber: "88",
            developmentTeam: "TEAM888888",
            codeSignStyle: "Manual",
            primarySchemes: ["CloudNotes"],
            allSchemes: ["CloudNotes"],
            configurations: ["Debug", "Release"],
            matchedProfiles: [mainProf],
            allLocalProfiles: [mainProf, widgetProf, pushProf],
            signingIdentities: [SigningIdentityInfo(sha1: "AAA", name: "Apple Distribution: CloudNotes Inc (TEAM888888)")],
            extensionTargets: extensions
        )

        var record = IOSProjectRecord(rootPath: "/tmp/CloudNotes")
        record.lastScan = scan
        record.selectedPackagingType = .adHoc
        record.signingMode = .manual
        store.autoMatchExtensionProfiles(for: &record)

        XCTAssertEqual(record.extensionManualProfileUUIDs["com.cloudnotes.ios.widget"], "uuid-widget-adhoc")
        XCTAssertEqual(record.extensionManualProfileUUIDs["com.cloudnotes.ios.push"], "uuid-push-adhoc")

        let request = BuildRequest(
            projectID: record.id,
            projectRootPath: "/tmp/CloudNotes",
            iosProjectDirectory: "/tmp/CloudNotes",
            techStack: .nativeIOS,
            workspacePath: nil,
            xcodeprojPath: "/tmp/CloudNotes/CloudNotes.xcodeproj",
            appDisplayName: "CloudNotes",
            projectName: "CloudNotes",
            bundleIdentifier: "com.cloudnotes.ios",
            scheme: "CloudNotes",
            configuration: "Release",
            packagingType: .adHoc,
            signingMode: .manual,
            projectDefaultSignStyle: "Manual",
            developmentTeam: "TEAM888888",
            manualSigningIdentityName: "Apple Distribution: CloudNotes Inc (TEAM888888)",
            manualProfile: mainProf,
            extensionManualProfiles: [
                "com.cloudnotes.ios.widget": widgetProf,
                "com.cloudnotes.ios.push": pushProf
            ],
            hasExtensionTargets: true,
            fastPackForDev: false,
            cleanBeforeBuild: false,
            autoIncrementBuild: false,
            allowProvisioningUpdates: false,
            includeSymbols: true,
            extraXcodebuildArgs: "",
            preBuildScript: "",
            postBuildScript: "",
            managedVaultDirectory: "/tmp/vault",
            namingRule: .appVersionChannel,
            marketingVersion: "3.1.0",
            buildNumber: "88",
            gitBranch: "main",
            changelog: "",
            distributions: [],
            bots: []
        )

        let exportDict = BuildEngine.buildExportOptionsDictionary(for: request)
        let profilesMap = exportDict["provisioningProfiles"] as? [String: String]
        XCTAssertEqual(profilesMap?["com.cloudnotes.ios"], "CloudNotes AdHoc")
        XCTAssertEqual(profilesMap?["com.cloudnotes.ios.widget"], "CloudNotesWidget AdHoc")
        XCTAssertEqual(profilesMap?["com.cloudnotes.ios.push"], "PushService AdHoc")
    }

    func testBackwardCompatibleV103ProjectScanAndRecordDecoding() throws {
        // 模拟 v1.0.3 持久化 JSON（完全不包含 v1.0.4 新增字段）
        let legacyRecordJSON = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "rootPath": "/tmp/LegacyIOSApp",
          "addedAt": 0,
          "selectedScheme": "LegacyApp",
          "selectedConfiguration": "Release",
          "selectedPackagingType": "adHoc",
          "signingMode": "projectDefault",
          "manualSigningIdentityName": "",
          "manualProfileUUID": "",
          "manualTeamID": "",
          "fastPackForDev": true,
          "cleanBeforeBuild": false,
          "autoIncrementBuild": false,
          "allowProvisioningUpdates": true,
          "exportIncludeSymbols": true,
          "extraXcodebuildArgs": "",
          "namingRule": "appVersionChannel",
          "selectedBotIDs": [],
          "presets": [],
          "lastScan": {
            "scannedAt": 0,
            "projectRootPath": "/tmp/LegacyIOSApp",
            "iosProjectDirectory": "/tmp/LegacyIOSApp",
            "projectName": "LegacyApp",
            "displayName": "LegacyApp",
            "bundleIdentifier": "com.example.legacy",
            "marketingVersion": "1.0.0",
            "buildNumber": "1",
            "deploymentTarget": "15.0",
            "swiftVersion": "5.0",
            "developmentTeam": "TEAM123",
            "codeSignStyle": "Automatic",
            "codeSignIdentity": "",
            "provisioningProfileSpecifier": "",
            "primarySchemes": ["LegacyApp"],
            "allSchemes": ["LegacyApp"],
            "configurations": ["Debug", "Release"],
            "targets": ["LegacyApp"],
            "dependencyStatus": {
              "techStack": "nativeIOS",
              "flutterGeneratedReady": true,
              "nodeModulesReady": true,
              "usesCocoaPods": false,
              "cocoaPodsHealth": "未使用",
              "podCount": 0,
              "usesSPM": false,
              "spmPackageNames": [],
              "usesCarthage": false,
              "usesFastlane": false,
              "fastlaneLanes": [],
              "localFrameworks": []
            },
            "gitInfo": {
              "isGitRepo": false,
              "currentBranch": "",
              "shortCommitHash": "",
              "latestCommitMessage": "",
              "latestCommitAuthor": "",
              "latestCommitDate": "",
              "hasUncommittedChanges": false,
              "modifiedFileCount": 0,
              "remoteURL": "",
              "latestTag": "",
              "recentCommits": [],
              "commitHistory": []
            },
            "infoPlist": {
              "path": "",
              "displayName": "LegacyApp",
              "developmentRegion": "",
              "urlSchemes": [],
              "applicationQueriesSchemes": [],
              "privacyPermissions": [],
              "backgroundModes": [],
              "supportedOrientations": [],
              "requiredDeviceCapabilities": [],
              "supportsSceneManifest": false,
              "minimumOSVersion": ""
            },
            "entitlements": {
              "path": "",
              "associatedDomains": [],
              "appGroups": [],
              "keychainAccessGroups": [],
              "capabilities": []
            },
            "matchedProfiles": [],
            "allLocalProfiles": [],
            "signingIdentities": [],
            "xcodeDeveloperTeams": [],
            "discoveredP8Paths": [],
            "availablePackagingTypes": [],
            "readinessReport": { "status": "ready", "items": [] },
            "diagnostics": []
          }
        }
        """

        let decoded = try JSONDecoder().decode(IOSProjectRecord.self, from: Data(legacyRecordJSON.utf8))
        XCTAssertEqual(decoded.rootPath, "/tmp/LegacyIOSApp")
        XCTAssertEqual(decoded.preferredContainerPath, "")
        XCTAssertTrue(decoded.extensionManualProfileUUIDs.isEmpty)
        XCTAssertEqual(decoded.lastScan?.bundleIdentifier, "com.example.legacy")
        XCTAssertTrue(decoded.lastScan?.extensionTargets.isEmpty == true)
        XCTAssertTrue(decoded.lastScan?.availableContainers.isEmpty == true)
        XCTAssertEqual(decoded.lastScan?.usesGeneratedInfoPlist, false)
        XCTAssertNil(decoded.lastScan?.projectGeneratorKind)
    }

    func testCloudManagedAutomaticSigningDoesNotFalselyBlockFreshMac() {
        let paidTeam = XcodeDeveloperTeamInfo(
            teamID: "PAIDTEAM99",
            teamName: "Acme Corp",
            teamType: "Company/Organization",
            isFreeProvisioningTeam: false
        )
        let freshMacScan = ProjectScanResult(
            projectRootPath: "/tmp/FreshMacApp",
            iosProjectDirectory: "/tmp/FreshMacApp",
            xcodeprojPath: "/tmp/FreshMacApp/FreshMacApp.xcodeproj",
            projectName: "FreshMacApp",
            displayName: "FreshMacApp",
            bundleIdentifier: "com.acme.freshapp",
            marketingVersion: "1.0.0",
            buildNumber: "1",
            developmentTeam: "PAIDTEAM99",
            codeSignStyle: "Automatic",
            primarySchemes: ["FreshMacApp"],
            allSchemes: ["FreshMacApp"],
            configurations: ["Debug", "Release"],
            matchedProfiles: [],
            allLocalProfiles: [],
            signingIdentities: [], // 全新 Mac 钥匙串尚未缓存任何本地证书
            matchedXcodeTeam: paidTeam,
            xcodeDeveloperTeams: [paidTeam],
            supportedPlatforms: "iphoneos iphonesimulator",
            sdkRoot: "iphoneos"
        )

        let report = ProjectScanner.evaluateReadiness(
            scan: freshMacScan,
            packagingType: .adHoc,
            signingMode: .projectDefault,
            manualIdentity: "",
            manualProfileUUID: "",
            hasXcodebuild: true
        )
        XCTAssertTrue(report.canBuild, "已登录 Xcode 付费团队的 Automatic 工程不应被误拦截：\(report.blockers)")
        XCTAssertTrue(report.warnings.contains(where: { $0.id == "signing" }))
    }

    func testNonIOSPlatformAndRealWorldErrorAdvisorGuidance() {
        let macScan = ProjectScanResult(
            projectRootPath: "/tmp/MacOnlyApp",
            iosProjectDirectory: "/tmp/MacOnlyApp",
            xcodeprojPath: "/tmp/MacOnlyApp/MacOnlyApp.xcodeproj",
            projectName: "MacOnlyApp",
            displayName: "MacOnlyApp",
            bundleIdentifier: "com.acme.macapp",
            marketingVersion: "1.0.0",
            buildNumber: "1",
            developmentTeam: "TEAM123",
            codeSignStyle: "Automatic",
            primarySchemes: ["MacOnlyApp"],
            allSchemes: ["MacOnlyApp"],
            configurations: ["Debug", "Release"],
            signingIdentities: [SigningIdentityInfo(sha1: "111", name: "Apple Development: Dev")],
            supportedPlatforms: "macosx",
            sdkRoot: "macosx"
        )
        XCTAssertTrue(macScan.isNonIOSTarget)
        let report = ProjectScanner.evaluateReadiness(
            scan: macScan,
            packagingType: .development,
            signingMode: .projectDefault,
            manualIdentity: "",
            manualProfileUUID: "",
            hasXcodebuild: true
        )
        XCTAssertFalse(report.canBuild)
        let platformBlocker = report.blockers.first(where: { $0.id == "platform" })
        XCTAssertNotNil(platformBlocker)
        XCTAssertEqual(platformBlocker?.quickAction, .openInXcode)

        // 覆盖各类真实开发机高频报错的中文引导诊断
        XCTAssertNotNil(BuildErrorAdvisor.diagnose(errorText: "xcode-select: error: tool 'xcodebuild' requires Xcode, but active developer directory '/Library/Developer/CommandLineTools'"))
        XCTAssertNotNil(BuildErrorAdvisor.diagnose(errorText: "Agreeing to the Xcode/iOS license requires admin privileges"))
        XCTAssertNotNil(BuildErrorAdvisor.diagnose(errorText: "error: Signing for \"MyApp\" requires a development team."))
        XCTAssertNotNil(BuildErrorAdvisor.diagnose(errorText: "errSecInteractionNotAllowed: User interaction is not allowed."))
        XCTAssertNotNil(BuildErrorAdvisor.diagnose(errorText: "error: Could not resolve package dependencies: repository not found"))
        XCTAssertNotNil(BuildErrorAdvisor.diagnose(errorText: "error: database is locked (build.db)"))
        XCTAssertNotNil(BuildErrorAdvisor.diagnose(errorText: "line 5: node: command not found"))
        XCTAssertNotNil(BuildErrorAdvisor.diagnose(errorText: "Embedded binary's bundle identifier is not prefixed with the parent app's bundle identifier"))
    }

    func testLegacyXcodeExportMethodFallbackOverride() {
        let req = BuildRequest(
            projectID: UUID(),
            projectRootPath: "/tmp/App",
            iosProjectDirectory: "/tmp/App",
            techStack: .nativeIOS,
            workspacePath: nil,
            xcodeprojPath: "/tmp/App/App.xcodeproj",
            appDisplayName: "App",
            projectName: "App",
            bundleIdentifier: "com.demo.app",
            scheme: "App",
            configuration: "Release",
            packagingType: .testFlight,
            signingMode: .automatic,
            projectDefaultSignStyle: "Automatic",
            developmentTeam: "TEAM123",
            manualSigningIdentityName: "",
            manualProfile: nil,
            fastPackForDev: false,
            cleanBeforeBuild: false,
            autoIncrementBuild: false,
            allowProvisioningUpdates: true,
            includeSymbols: true,
            extraXcodebuildArgs: "",
            preBuildScript: "",
            postBuildScript: "",
            managedVaultDirectory: "/tmp/vault",
            namingRule: .appVersionChannel,
            marketingVersion: "1.0.0",
            buildNumber: "1",
            gitBranch: "main",
            changelog: "",
            distributions: [],
            bots: []
        )

        let modern = BuildEngine.buildExportOptionsDictionary(for: req)
        XCTAssertEqual(modern["method"] as? String, "app-store-connect")

        let legacy = BuildEngine.buildExportOptionsDictionary(for: req, exportMethodOverride: "app-store")
        XCTAssertEqual(legacy["method"] as? String, "app-store")
    }

    func testRealScanDetectsSelfMacOSProjectAsNonIOSWithGeneratedInfoPlist() async throws {
        // 真实端到端扫描验证：调用真实 xcodebuild -list 与 -showBuildSettings 扫描当前仓库工程
        let repoPath = Self.repoRootPath()
        let scan = try await ProjectScanner.scanProject(at: repoPath)
        XCTAssertEqual(scan.projectName, "IPABuilder")
        XCTAssertEqual(scan.bundleIdentifier, "com.ipabuilder.mac.IPABuilder")
        XCTAssertEqual(scan.displayName, "IPA Builder")
        XCTAssertTrue(scan.usesGeneratedInfoPlist)
        XCTAssertEqual(scan.versionStorageSource, "project.xcproj")
        XCTAssertTrue(scan.isNonIOSTarget, "应精准识别非 iOS 平台目标并给出阻断引导")
        XCTAssertTrue(scan.readinessReport.blockers.contains(where: { $0.id == "platform" && $0.quickAction == .openInXcode }))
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
