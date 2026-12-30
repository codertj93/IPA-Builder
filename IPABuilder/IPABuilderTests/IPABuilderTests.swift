import XCTest
import SwiftUI
import AppKit
import OSLog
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

        // 钉钉 Markdown 单换行会被客户端折叠为空格，必须自动补齐「两空格 + 换行」硬换行符
        let dingFormatted = BotNotifierService.formatDingTalkMarkdown("**应用版本**：v1.0.14\n**打包类型**：Dev\n\n**更新说明**：\n1. 修复问题\n2. 优化体验")
        XCTAssertEqual(dingFormatted, "**应用版本**：v1.0.14  \n**打包类型**：Dev  \n\n**更新说明**：  \n1. 修复问题  \n2. 优化体验")

        // 1. 飞书：Interactive 卡片 + <at id=all></at> + HMAC-SHA256 签名
        let feishuBot = BotConfig(name: "飞书群", platform: .feishu, webhookURL: "https://open.feishu.cn/open-apis/bot/v2/hook/demo", signingSecret: "feishu-sec", mentionAll: true)
        let feishuPayload = BotNotifierService.buildFeishuPayload(bot: feishuBot, context: ctx, timestamp: "1700000000")
        XCTAssertEqual(feishuPayload["msg_type"] as? String, "interactive")
        XCTAssertEqual(feishuPayload["timestamp"] as? String, "1700000000")
        XCTAssertFalse((feishuPayload["sign"] as? String ?? "").isEmpty)
        let feishuCard = feishuPayload["card"] as? [String: Any]
        let feishuElements = feishuCard?["elements"] as? [[String: Any]] ?? []
        let feishuMd = ((feishuElements.first?["text"] as? [String: Any])?["content"] as? String) ?? ""
        XCTAssertTrue(feishuMd.contains("<at id=all></at>"))
        XCTAssertEqual(feishuElements.count, 3, "应包含正文、分割线与下载按钮")

        // 2. 钉钉：签名 URL 百分号转义 + ActionCard（无@）与 Markdown（含@手机号正文显式 @mobile）
        let signedURL = BotNotifierService.buildDingTalkSignedURL(
            webhook: "https://oapi.dingtalk.com/robot/send?access_token=abc",
            secret: "SECdemo123",
            timestampMs: "1700000000000"
        )
        XCTAssertTrue(signedURL.contains("&timestamp=1700000000000&sign="))
        XCTAssertFalse(signedURL.components(separatedBy: "sign=").last?.contains("+") ?? false)
        XCTAssertFalse(signedURL.components(separatedBy: "sign=").last?.contains("/") ?? false)

        let dingCardBot = BotConfig(name: "钉钉卡片", platform: .dingTalk, webhookURL: "https://oapi.dingtalk.com/robot/send?access_token=abc", mentionAll: false)
        let dingCardPayload = BotNotifierService.buildDingTalkPayload(bot: dingCardBot, context: ctx)
        XCTAssertEqual(dingCardPayload["msgtype"] as? String, "actionCard")

        let dingMobileBot = BotConfig(name: "钉钉@人", platform: .dingTalk, webhookURL: "https://oapi.dingtalk.com/robot/send?access_token=abc", mentionAll: false, mentionMobiles: "13800138000，13900139000")
        let dingMobilePayload = BotNotifierService.buildDingTalkPayload(bot: dingMobileBot, context: ctx)
        XCTAssertEqual(dingMobilePayload["msgtype"] as? String, "markdown")
        let dingText = (dingMobilePayload["markdown"] as? [String: Any])?["text"] as? String ?? ""
        XCTAssertTrue(dingText.contains("@13800138000 @13900139000"), "钉钉 markdown 正文必须显式包含 @手机号")

        // 3. 企业微信：Markdown 4096 字节安全截断 + 保留下载链接 + @所有人配套 text 提醒
        var longCtx = ctx
        longCtx.changelog = String(repeating: "修复长文本换行与稳定性问题；", count: 300)
        let wecomBot = BotConfig(name: "企微群", platform: .weCom, webhookURL: "https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=demo", mentionAll: true)
        let (wecomMd, wecomPing) = BotNotifierService.buildWeComPayloads(bot: wecomBot, context: longCtx)
        let wecomContent = (wecomMd["markdown"] as? [String: Any])?["content"] as? String ?? ""
        XCTAssertLessThanOrEqual(wecomContent.utf8.count, 4096, "企业微信 markdown 内容严禁超过 4096 UTF-8 字节")
        XCTAssertTrue(wecomContent.contains("https://www.pgyer.com/demo"), "截断超长日志后仍须完整保留下载链接")
        let pingMentions = (wecomPing?["text"] as? [String: Any])?["mentioned_list"] as? [String] ?? []
        XCTAssertEqual(pingMentions, ["@all"])

        // 4. Slack：mrkdwn 粗体转换 + <!channel> + 标准链接语法
        let slackBot = BotConfig(name: "Slack", platform: .slack, webhookURL: "https://hooks.slack.com/services/T00/B00/XXX", mentionAll: true)
        let slackPayload = BotNotifierService.buildSlackPayload(bot: slackBot, context: ctx)
        let slackText = slackPayload["text"] as? String ?? ""
        XCTAssertTrue(slackText.hasPrefix("<!channel>\n"))
        XCTAssertFalse(slackText.contains("**"))
        XCTAssertTrue(slackText.contains("<https://www.pgyer.com/demo|"))

        // 5. 自定义 Webhook：完整 JSON 字段含 mentionAll / errorSummary / timestamp
        let customBot = BotConfig(name: "Custom", platform: .customWebhook, webhookURL: "https://example.com/hook", mentionAll: true)
        let customPayload = BotNotifierService.buildGenericWebhookPayload(bot: customBot, context: ctx)
        XCTAssertEqual(customPayload["mentionAll"] as? Bool, true)
        XCTAssertEqual(customPayload["downloadUrl"] as? String, "https://www.pgyer.com/demo")
        XCTAssertFalse((customPayload["timestamp"] as? String ?? "").isEmpty)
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

        let email = EmailNotificationConfig(
            name: "外部客户验收邮件组",
            provider: .qq,
            smtpHost: "smtp.qq.com",
            smtpPort: 465,
            securityMode: .sslTLS,
            senderAddress: "release@example.com",
            smtpPassword: "secret-smtp-auth-code",
            recipients: "qa@example.com, pm@example.com"
        )

        // 提取并脱敏
        let (cleanDists, cleanBots, cleanEmails, cleanDSYMs, secrets) = KeychainService.extractAndRedact(
            distributions: [pgy, fir, tf, custom],
            bots: [bot],
            emails: [email]
        )
        XCTAssertTrue(cleanDSYMs.isEmpty)
        XCTAssertEqual(cleanDists[0].pgyerAPIKey, "")
        XCTAssertEqual(cleanDists[0].pgyerPassword, "")
        XCTAssertEqual(cleanDists[1].firAPIToken, "")
        XCTAssertEqual(cleanDists[2].ascIssuerID, "")
        XCTAssertEqual(cleanDists[3].customAuthHeaderValue, "")
        XCTAssertEqual(cleanBots[0].webhookURL, "")
        XCTAssertEqual(cleanBots[0].signingSecret, "")
        XCTAssertEqual(cleanEmails[0].smtpPassword, "")
        XCTAssertEqual(secrets.count, 8)

        // 还原回填
        let restored = KeychainService.hydrate(distributions: cleanDists, bots: cleanBots, emails: cleanEmails, dsymConfigs: cleanDSYMs, secrets: secrets)
        XCTAssertEqual(restored.dists[0].pgyerAPIKey, "secret-pgy-api-key")
        XCTAssertEqual(restored.dists[0].pgyerPassword, "secret-install-pwd")
        XCTAssertEqual(restored.dists[1].firAPIToken, "secret-fir-token")
        XCTAssertEqual(restored.dists[2].ascIssuerID, "ISSUER-UUID")
        XCTAssertEqual(restored.dists[3].customAuthHeaderValue, "Bearer super-secret")
        XCTAssertEqual(restored.bots[0].webhookURL, "https://oapi.dingtalk.com/robot/send?access_token=demo")
        XCTAssertEqual(restored.bots[0].signingSecret, "SEC-secret-sign")
        XCTAssertEqual(restored.emails[0].smtpPassword, "secret-smtp-auth-code")

        // 团队共享配置包默认脱敏（同时脱敏 Webhook 全址、ASC Issuer ID、.p8 私钥路径与 SMTP 授权码）
        let redactedBundle = KeychainService.makeTeamConfigBundle(
            distributions: [pgy, tf],
            bots: [bot],
            emails: [email],
            redactSecrets: true
        )
        XCTAssertTrue(redactedBundle.redactedSecrets)
        XCTAssertEqual(redactedBundle.distributionProfiles[0].pgyerAPIKey, "")
        XCTAssertEqual(redactedBundle.distributionProfiles[1].ascKeyID, "KEY12345")
        XCTAssertEqual(redactedBundle.distributionProfiles[1].ascIssuerID, "")
        XCTAssertEqual(redactedBundle.distributionProfiles[1].ascP8FilePath, "")
        XCTAssertEqual(redactedBundle.botConfigs[0].webhookURL, "")
        XCTAssertNil(redactedBundle.botConfigs[0].webhookDisplayHost)
        XCTAssertEqual(redactedBundle.botConfigs[0].requiresWebhookReconfiguration, true)
        XCTAssertEqual(redactedBundle.botConfigs[0].signingSecret, "")
        XCTAssertEqual(redactedBundle.emailConfigs[0].smtpPassword, "")

        let fullBundle = KeychainService.makeTeamConfigBundle(
            distributions: [pgy, tf],
            bots: [bot],
            emails: [email],
            redactSecrets: false
        )
        XCTAssertFalse(fullBundle.redactedSecrets)
        XCTAssertEqual(fullBundle.distributionProfiles[0].pgyerAPIKey, "secret-pgy-api-key")
        XCTAssertEqual(fullBundle.distributionProfiles[1].ascP8FilePath, "/tmp/private/AuthKey_KEY12345.p8")
        XCTAssertEqual(fullBundle.emailConfigs[0].smtpPassword, "secret-smtp-auth-code")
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

        // 策略3：孤立沙盒文件清理（仅删除未关联历史记录的残留 .ipa，绝不误删仍在历史中的文件）
        let orphanIPA = try makeTempFile("Orphaned.ipa", size: 3072)
        let orphanPreview = store.previewVaultPrune(policy: .orphanedSandboxFilesOnly, customVaultRoot: tempDir.path)
        XCTAssertEqual(orphanPreview.orphanFilesToRemove.count, 1)
        XCTAssertEqual(orphanPreview.reclaimableBytes, 3072)
        XCTAssertEqual(store.previewVaultPrune(policy: .orphanedSandboxFilesOnly).count, 0)
        let retained = store.pruneVault(policy: .orphanedSandboxFilesOnly, deleteFiles: false, customVaultRoot: tempDir.path)
        XCTAssertEqual(retained.removedCount, 0)
        XCTAssertTrue(fm.fileExists(atPath: orphanIPA))
        let orphanRes = store.pruneVault(policy: .orphanedSandboxFilesOnly, deleteFiles: true, customVaultRoot: tempDir.path)
        XCTAssertEqual(orphanRes.removedCount, 1)
        XCTAssertFalse(fm.fileExists(atPath: orphanIPA))
        XCTAssertTrue(fm.fileExists(atPath: ipaA2), "孤立文件清理绝不能误删仍被历史记录引用的 IPA")

        // 同路径的旧记录与保留记录共享文件，移除旧记录不应影响可安装产物。
        store.buildHistory.append(makeRec(proj: projA, status: .failed, ipa: ipaB1))
        let shared = store.previewVaultPrune(policy: .failedAndCancelledOnly)
        XCTAssertEqual(shared.reclaimableBytes, 0)
        XCTAssertEqual(store.pruneVault(policy: .failedAndCancelledOnly, confirmed: shared).removedCount, 1)
        XCTAssertTrue(fm.fileExists(atPath: ipaB1))

        // 预览后新增的文件不在确认范围内，即使同样符合清理策略也不能删除。
        let stale = store.previewVaultPrune(policy: .orphanedSandboxFilesOnly, customVaultRoot: tempDir.path)
        let added = try makeTempFile("New.ipa", size: 32)
        let changed = store.pruneVault(policy: .orphanedSandboxFilesOnly, customVaultRoot: tempDir.path, confirmed: stale)
        XCTAssertEqual(changed.removedCount, 0)
        XCTAssertTrue(fm.fileExists(atPath: added))
        let equalSize = store.previewVaultPrune(policy: .orphanedSandboxFilesOnly, customVaultRoot: tempDir.path)
        try Data(repeating: 0x42, count: 32).write(to: URL(fileURLWithPath: added), options: .atomic)
        XCTAssertEqual(store.pruneVault(policy: .orphanedSandboxFilesOnly, customVaultRoot: tempDir.path, confirmed: equalSize).removedCount, 0)
        XCTAssertTrue(fm.fileExists(atPath: added))
        var cancelled = makeRec(proj: projA, status: .cancelled, ipa: added)
        cancelled.deliveryReport = BuildDeliveryReport(archive: .succeeded, package: .succeeded)
        var recoverable = makeRec(proj: projB, status: .failed, ipa: nil)
        recoverable.retainedArchivePath = tempDir.appendingPathComponent("Saved.xcarchive").path
        store.buildHistory.append(contentsOf: [cancelled, recoverable])
        XCTAssertTrue(store.previewVaultPrune(policy: .failedAndCancelledOnly).recordsToRemove.isEmpty)
        store.buildHistory.removeLast(2)
        let folder = tempDir.appendingPathComponent("Folder.ipa")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let files = store.previewVaultPrune(policy: .orphanedSandboxFilesOnly, customVaultRoot: tempDir.path)
        XCTAssertEqual(files.orphanFilesToRemove, [added])
    }

    @MainActor
    func testClearHistoryOptionsKeepOrDeleteSandboxFilesAndRefreshState() throws {
        let fm = FileManager.default
        let tmpDir = fm.temporaryDirectory.appendingPathComponent("ipabuilder-clear-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }

        let ipaKeep = tmpDir.appendingPathComponent("Keep.ipa")
        let ipaDelete = tmpDir.appendingPathComponent("Delete.ipa")
        let dsymDelete = tmpDir.appendingPathComponent("Delete.dSYM.zip")
        try Data(repeating: 0x41, count: 2048).write(to: ipaKeep)
        try Data(repeating: 0x42, count: 4096).write(to: ipaDelete)
        try Data(repeating: 0x43, count: 1024).write(to: dsymDelete)

        let store = AppStore(inMemoryOnly: true)
        let projA = IOSProjectRecord(rootPath: "/tmp/ProjA")
        let projB = IOSProjectRecord(rootPath: "/tmp/ProjB")
        store.projects = [projA, projB]
        store.selectedProjectID = projA.id

        let recKeep = BuildRecord(
            projectID: projA.id, projectName: "ProjA", bundleIdentifier: "com.demo.a",
            scheme: "ProjA", configuration: "Debug", packagingType: .development,
            version: "1.0.0", buildNumber: "1", gitBranch: "main", changelog: "",
            startedAt: Date(), finishedAt: Date(), status: .succeeded,
            ipaPath: ipaKeep.path, ipaSizeBytes: 2048
        )
        let recDelete = BuildRecord(
            projectID: projB.id, projectName: "ProjB", bundleIdentifier: "com.demo.b",
            scheme: "ProjB", configuration: "Release", packagingType: .adHoc,
            version: "2.0.0", buildNumber: "2", gitBranch: "main", changelog: "",
            startedAt: Date(), finishedAt: Date(), status: .succeeded,
            ipaPath: ipaDelete.path, ipaSizeBytes: 4096,
            dsymZipPath: dsymDelete.path, dsymSizeBytes: 1024
        )
        store.buildHistory = [recKeep, recDelete]
        store.latestBuildRecord = recDelete
        store.buildStatus = .succeeded

        // 1. 仅清空当前工程记录（保留沙盒文件）：ProjA 记录清空，Keep.ipa 保留在磁盘，ProjB 记录不受影响
        store.clearHistoryForSelectedProject(deleteFiles: false)
        XCTAssertEqual(store.buildHistory.count, 1)
        XCTAssertEqual(store.buildHistory.first?.id, recDelete.id)
        XCTAssertTrue(fm.fileExists(atPath: ipaKeep.path), "保留模式不应删除沙盒 IPA 文件")

        // 2. 清空全部记录并彻底删除文件：记录清空、Delete.ipa 与 dSYM 同步移除、latestBuildRecord 同步重置
        store.clearAllHistory(deleteFiles: true)
        XCTAssertTrue(store.buildHistory.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: ipaDelete.path), "彻底删除模式必须移除沙盒 IPA")
        XCTAssertFalse(fm.fileExists(atPath: dsymDelete.path), "彻底删除模式必须移除沙盒 dSYM")
        XCTAssertNil(store.latestBuildRecord)
        XCTAssertEqual(store.buildStatus, .idle)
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
            var older1 = rec
            older1.id = UUID()
            older1.version = "2.3.8"
            older1.buildNumber = "198"
            older1.ipaSizeBytes = 34_200_000
            older1.startedAt = rec.startedAt.addingTimeInterval(-7200)
            older1.finishedAt = older1.startedAt.addingTimeInterval(68)
            var older2 = rec
            older2.id = UUID()
            older2.version = "2.3.9"
            older2.buildNumber = "200"
            older2.ipaSizeBytes = 35_800_000
            older2.startedAt = rec.startedAt.addingTimeInterval(-3600)
            older2.finishedAt = older2.startedAt.addingTimeInterval(54)
            store.buildHistory = [rec, older2, older1]
        }

        // 注入签名资产样例用于测试证书与描述文件管家视图
        store.localSigningIdentities = [
            SigningIdentityInfo(sha1: "A1B2C3D4E5F600112233445566778899AABBCCDD", name: "Apple Development: OpenSource Dev (TEAM8899AA)"),
            SigningIdentityInfo(sha1: "FF11223344556677889900AABBCCDDEEFF112233", name: "Apple Distribution: CloudNotes Inc. (TEAM8899AA)")
        ]
        store.localProvisioningProfiles = [
            ProvisioningProfileInfo(
                uuid: "11111111-2222-3333-4444-555555555555",
                name: "CloudNotes AdHoc Profile",
                teamID: "TEAM8899AA",
                teamName: "CloudNotes Inc.",
                appIDPattern: "TEAM8899AA.com.cloudnotes.ios",
                creationDate: Date().addingTimeInterval(-86400 * 60),
                expirationDate: Date().addingTimeInterval(86400 * 180),
                profileType: .adHoc,
                provisionedDeviceCount: 12,
                filePath: ""
            ),
            ProvisioningProfileInfo(
                uuid: "22222222-3333-4444-5555-666666666666",
                name: "CloudNotes Dev Soon Expiring",
                teamID: "TEAM8899AA",
                teamName: "CloudNotes Inc.",
                appIDPattern: "TEAM8899AA.com.cloudnotes.ios",
                creationDate: Date().addingTimeInterval(-86400 * 355),
                expirationDate: Date().addingTimeInterval(86400 * 7),
                profileType: .development,
                provisionedDeviceCount: 6,
                filePath: ""
            ),
            ProvisioningProfileInfo(
                uuid: "33333333-4444-5555-6666-777777777777",
                name: "Legacy Expired Profile",
                teamID: "TEAM8899AA",
                teamName: "CloudNotes Inc.",
                appIDPattern: "TEAM8899AA.com.cloudnotes.legacy",
                creationDate: Date().addingTimeInterval(-86400 * 400),
                expirationDate: Date().addingTimeInterval(-86400 * 15),
                profileType: .adHoc,
                provisionedDeviceCount: 4,
                filePath: ""
            )
        ]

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

        let legacy = ConnectedIOSDevice(identifier: "demo", udid: "fixture", name: "测试机", model: "iPhone X",
            osVersion: "", transport: "wired", isAvailableNow: true, connectionState: .legacyUSBConnected)
        let legacyStore = AppStore(inMemoryOnly: true)
        legacyStore.deviceHub.devices = [legacy]
        legacyStore.deviceHub.hasCompletedInitialScan = true
        for dark in [false, true] {
            for section in [DeviceWorkbenchView.WorkbenchSection.overview, .apps, .captureDiagnostics] {
                let workbench = DeviceWorkbenchView(store: legacyStore, initialSection: section, disableAutoRefreshOnAppear: true)
                    .environment(legacyStore)
                    .environment(\.colorScheme, dark ? .dark : .light)
                    .background(dark ? Color.black : Color.white)
                renderCheck(workbench, size: NSSize(width: dark ? 1440 : 1060, height: 1020), auditName: "legacy_\(section)_\(dark)")
            }
            let guide = DeviceControlGuide(reason: legacy.controlBlockReason)
                .environment(\.colorScheme, dark ? .dark : .light)
                .background(dark ? Color.black : Color.white)
            renderCheck(guide, size: NSSize(width: 340, height: 430), auditName: "control_help_\(dark)")
        }
        for update in [false, true] {
            for dark in [false, true] {
                let guide = DeviceHelperGuide(deviceName: "测试用 iPhone", updating: update, cancel: {}, approve: {})
                    .environment(\.colorScheme, dark ? .dark : .light)
                    .background(dark ? Color.black : Color.white)
                renderCheck(guide, size: NSSize(width: 340, height: 304), auditName: "control_guide_\(update)_\(dark)")
            }
        }
        renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1060, height: 740), auditName: "overview_1060")
        // 整页高度快照：工程概览的下降卡片（工程结构、依赖生态、Info.plist）只有在长图里才可见，
        // 用于检查固定标签折行这类排版问题。
        renderCheck(
            MainWorkbenchView(store: store),
            size: NSSize(width: 1440, height: 1700),
            auditName: "overview_tall"
        )
        // 最小窗口宽度下的长图：双列标签最容易在这里被挤到折行。
        renderCheck(
            MainWorkbenchView(store: store),
            size: NSSize(width: 1060, height: 1700),
            auditName: "overview_tall_1060"
        )
        store.selectedTab = .build
        store.themeMode = .dark
        renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1280, height: 820), auditName: "build_redesign_dark_1280")
        // 宽窗口左右分栏：日志台必须吃满右栏剩余高度，不能被滚动容器挖出大块空白。
        renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1600, height: 1000), auditName: "build_split_1600")
        store.themeMode = .light
        renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1280, height: 820), auditName: "build_redesign_light_1280")
        // 白天模式下的宽窗口分栏：日志内容区是浅色直角背景，最容易在圆角卡片四角露出毛边。
        renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1600, height: 1000), auditName: "build_split_1600_light")
        store.themeMode = .dark
        if !store.projects.isEmpty {
            store.projects[0].signingMode = .manual
        }
        renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1060, height: 740), auditName: "build_manual_1060")
        store.themeMode = .system
        store.selectedTab = .history
        renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1060, height: 740), auditName: "history_1060")
        store.selectedTab = .ipaInspector
        renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1060, height: 740), auditName: "inspector_1060")
        let savedInspection = store.ipaInspection
        let savedDiff = store.ipaDiffReport
        store.clearIPAInspection()
        XCTAssertNil(store.ipaInspection)
        XCTAssertNil(store.ipaDiffReport)
        store.toastMessage = nil
        renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1060, height: 740), auditName: "inspector_empty_1060")
        store.ipaInspection = savedInspection
        store.ipaDiffReport = savedDiff

        // v1.0.6: 证书与描述文件资产管家 + 底部悬浮迷你构建条 + 多任务批量队列弹窗
        store.selectedTab = .signingAssets
        renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1060, height: 740), auditName: "signing_1060")
        if let firstProj = store.projects.first {
            store.buildStatus = .running
            store.activeBuildProjectID = firstProj.id
            store.buildProgress = 0.64
            store.currentStageSubtitle = "正在编译 CloudNotes (arm64)..."
            store.buildQueue = [
                BuildQueueItem(projectID: firstProj.id, projectName: firstProj.displayTitle, packagingType: .development, scheme: "CloudNotes", configuration: "Debug", status: .running),
                BuildQueueItem(projectID: firstProj.id, projectName: firstProj.displayTitle, packagingType: .adHoc, scheme: "CloudNotes", configuration: "Release", presetName: "测试内测包", status: .queued)
            ]
            renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1280, height: 820), auditName: "signing_minibar_1280")
            renderCheck(BuildQueueSheet(store: store), size: NSSize(width: 640, height: 500), auditName: "queue_sheet")
            store.buildStatus = .idle
            store.activeBuildProjectID = nil
            store.buildQueue = []
        }

        store.selectedTab = .distribute
        renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1060, height: 740), auditName: "distribute_1060")
        // 专项回归测试：空机器人 + 空邮件通知页绝不撑爆 NavigationSplitView 窗口高度
        let emptyDistStore = AppStore(inMemoryOnly: true)
        emptyDistStore.selectedTab = .distribute
        renderCheck(DistributionAndBotsView(store: emptyDistStore, project: nil, initialSection: 1), size: NSSize(width: 1060, height: 740), auditName: "bots_empty_1060")
        renderCheck(DistributionAndBotsView(store: emptyDistStore, project: nil, initialSection: 2), size: NSSize(width: 1060, height: 740), auditName: "emails_empty_1060")
        let emailDemo = EmailNotificationConfig(
            name: "甲方客户验收邮件组",
            provider: .qq,
            smtpHost: "smtp.qq.com",
            smtpPort: 465,
            securityMode: .sslTLS,
            senderAddress: "release@cloudnotes.app",
            smtpPassword: "demo-auth-code",
            recipients: "qa@cloudnotes.app, pm@cloudnotes.app"
        )
        store.emailConfigs = [emailDemo]
        renderCheck(DistributionAndBotsView(store: store, project: store.selectedProject, initialSection: 2), size: NSSize(width: 1060, height: 740), auditName: "emails_1060")
        store.selectedTab = .settings
        store.themeMode = .dark
        renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1120, height: 760), auditName: "settings_glass_dark")
        store.themeMode = .light
        renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1120, height: 760), auditName: "settings_glass_light")
        store.selectedTab = .overview
        renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1280, height: 820), auditName: "overview_glass_light")
        store.themeMode = .dark
        renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1280, height: 820), auditName: "overview_glass_dark")
        store.themeMode = .system
        renderCheck(VaultPruneSheet(store: store))
        renderCheck(DeviceInstallSheet(
            store: store,
            target: DeviceInstallTarget(ipaPath: "/tmp/demo.ipa", displayName: "Demo.ipa", isAppStoreBuild: false)
        ))
        renderCheck(CommandPaletteSheet(store: store))
        store.themeMode = .light
        renderCheck(CrashSymbolicatorSheet(store: store), size: NSSize(width: 860, height: 640), auditName: "v107_crash_symbolicator")
        renderCheck(MenuBarConsoleView(store: store), size: NSSize(width: 344, height: 420), auditName: "v107_menubar_idle")
        store.themeMode = .dark
        store.backdropStyle = .oceanSilk
        store.accentPalette = .oceanBlue
        renderCheck(MenuBarConsoleView(store: store), size: NSSize(width: 344, height: 420), auditName: "v107_menubar_dark_ocean")
        store.selectedTab = .distribute
        renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1220, height: 760), auditName: "v107_distribute_dark_ocean")
        store.themeMode = .light
        store.backdropStyle = .auroraGlass
        store.buildStatus = .running
        store.currentBuildStage = .archive
        store.buildProgress = 0.64
        store.currentStageSubtitle = "正在编译源码..."
        renderCheck(MenuBarConsoleView(store: store), size: NSSize(width: 344, height: 380), auditName: "v107_menubar_building")
        store.buildStatus = .idle

        // 注入 v1.0.7 提审合规审计结果 & 深度重签工作台视觉验收渲染
        if var curr = store.ipaInspection {
            curr.auditFindings = IPAInspectorService.evaluateAppStoreAudit(
                infoPlist: [
                    "NSCameraUsageDescription": "用于扫码登录与拍摄单据",
                    "ITSAppUsesNonExemptEncryption": false
                ],
                architectures: ["arm64"],
                hasPrivacyManifest: false,
                profileExpirationDate: Date().addingTimeInterval(86400 * 10),
                iconHasAlphaChannel: false,
                allSizeSegments: curr.allSizeSegments
            )
            store.ipaInspection = curr
        }
        store.selectedTab = .ipaInspector
        store.ipaToolboxSection = 0
        store.themeMode = .light
        renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1180, height: 760), auditName: "v107_inspector_audit_light")
        store.ipaToolboxSection = 2
        store.themeMode = .dark
        renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1180, height: 760), auditName: "v107_resign_workbench_dark")
        store.ipaToolboxSection = 0

        // 网络抓包新面板、断点规则中心、连通性实证诊断、会话快照 Diff、异常群直推及设置页窄/标准双模式视觉验收
        let sampleErrorEntry = NetworkCaptureEntry(
            method: "POST",
            scheme: "https",
            host: "api.cloudnotes.app",
            port: 443,
            path: "/v2/orders/9821",
            statusCode: 503,
            durationMs: 1480,
            responseHeaders: [("Content-Type", "application/json")],
            responseBodyData: Data(#"{"code":503,"message":"service unavailable"}"#.utf8),
            kind: .httpsDecrypted
        )
        store.networkBreakpointRules = [
            NetworkBreakpointRule(
                name: "断点(双向) · /v2/orders/9821",
                isEnabled: true,
                method: "POST",
                hostPattern: "api.cloudnotes.app",
                pathPattern: "/v2/orders/*",
                interceptRequest: true,
                interceptResponse: true
            )
        ]
        store.networkCapture.entries = [sampleErrorEntry]
        store.networkCapture.totalCapturedCount = 1
        _ = store.networkCapture.sessionSnapshots.saveLiveSnapshot(name: "改前基线", entries: [sampleErrorEntry])
        _ = store.networkCapture.sessionSnapshots.saveLiveSnapshot(name: "回归对比", entries: [sampleErrorEntry])

        store.selectedTab = .networkDebugger
        store.themeMode = .light
        renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1060, height: 740), auditName: "network_debugger_light_1060")
        store.themeMode = .dark
        renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1280, height: 820), auditName: "network_debugger_dark_1280")

        store.selectedTab = .settings
        store.themeMode = .light
        renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1060, height: 740), auditName: "settings_1060_light")
        store.themeMode = .dark
        renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1280, height: 820), auditName: "settings_1280_dark")

        renderCheck(
            NetworkRulesCenterSheet(store: store, initialTab: .breakpoint, onEditMock: { _ in }, onEditMapRemote: { _ in }, onClose: {})
                .background(Color(red: 0.11, green: 0.12, blue: 0.14))
                .environment(\.colorScheme, .dark),
            size: NSSize(width: 660, height: 500),
            auditName: "rules_breakpoint_dark"
        )
        renderCheck(
            NetworkConnectivityDiagnosticsSheet(capture: store.networkCapture)
                .background(Color.white)
                .environment(\.colorScheme, .light),
            size: NSSize(width: 620, height: 500),
            auditName: "connectivity_diag_light"
        )
        renderCheck(
            NetworkSessionDiffSheet(store: store, capture: store.networkCapture, onClose: {})
                .background(Color(red: 0.11, green: 0.12, blue: 0.14))
                .environment(\.colorScheme, .dark),
            size: NSSize(width: 780, height: 560),
            auditName: "session_diff_dark"
        )
        renderCheck(
            NetworkAnomalyPushSheet(store: store, entry: sampleErrorEntry, onClose: {})
                .background(Color.white)
                .environment(\.colorScheme, .light),
            size: NSSize(width: 580, height: 420),
            auditName: "anomaly_push_light"
        )

        // 注入 v1.0.7 结构化失败诊断与 5 阶段耗时瀑布条视觉验收
        if let proj = store.selectedProject {
            store.selectedTab = .build
            store.lastBuildProjectID = proj.id
            store.buildStatus = .failed
            store.currentBuildStage = .archive
            store.currentStageTimings = [
                BuildStageTiming(stage: .prepare, durationSeconds: 4.2, succeeded: true),
                BuildStageTiming(stage: .archive, durationSeconds: 38.6, succeeded: false)
            ]
            store.latestBuildError = "/Users/dev/Workspace/CloudNotes-iOS/Sources/SyncEngine.swift:128:19: error: cannot find 'legacyToken' in scope"
            store.latestBuildDiagnostics = BuildDiagnosticService.analyze(
                errorSummary: store.latestBuildError,
                logText: "Sandbox: rsync.samba(1234) deny(1) file-read-data\n" + (store.latestBuildError ?? ""),
                failedStage: .archive
            )
            store.themeMode = .light
            renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1060, height: 740), auditName: "v107_build_diag_1060_light")
            store.themeMode = .dark
            renderCheck(MainWorkbenchView(store: store), size: NSSize(width: 1280, height: 820), auditName: "v107_build_diag_dark")
            store.buildStatus = .idle
            store.latestBuildError = nil
            store.latestBuildDiagnostics = []
        }
        store.themeMode = .system

        renderCheck(UpdateAvailableSheet(release: AppReleaseInfo(
            tagName: "v1.0.5",
            version: "1.0.5",
            title: "IPA Builder v1.0.5",
            releaseNotes: "## 新增\n- 快捷命令面板 (⌘K)\n- 软件内检查更新",
            htmlURL: "https://github.com/codertj93/IPA-Builder/releases/tag/v1.0.5",
            dmgDownloadURL: "https://github.com/codertj93/IPA-Builder/releases/download/v1.0.5/IPABuilder-v1.0.5-macOS.dmg",
            publishedAt: "2026-12-02T12:00:00Z"
        )))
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
    func testGenerateDocsScreenshotsWhenRequested() async throws {
        let env = ProcessInfo.processInfo.environment
        let shouldRender = env["GENERATE_DOCS_SCREENSHOTS"] == "1"
            || FileManager.default.fileExists(atPath: "/tmp/ipabuilder_render_docs")
        guard shouldRender else {
            return
        }

        let customOutDir = "/tmp/ipabuilder_render_docs_out"
        let assetsDir = FileManager.default.fileExists(atPath: customOutDir)
            ? customOutDir
            : URL(fileURLWithPath: Self.repoRootPath()).appendingPathComponent("docs/assets").path
        try FileManager.default.createDirectory(atPath: assetsDir, withIntermediateDirectories: true)

        let demoStore = makeDemoShowcaseStore()
        // 为文档截图创建临时占位 IPA 路径，使成功卡片真实呈现全部动作按钮与内联二维码
        let demoIPA = FileManager.default.temporaryDirectory.appendingPathComponent("CloudNotes_2.4.0_dev.ipa")
        try? Data(repeating: 0x50, count: 1024).write(to: demoIPA)
        defer { try? FileManager.default.removeItem(at: demoIPA) }
        demoStore.latestBuildRecord?.ipaPath = demoIPA.path
        demoStore.fileAvailability.setKnown(true, forPath: demoIPA.path)
        demoStore.backdropStyle = .studioObsidian
        demoStore.accentPalette = .oceanBlue
        demoStore.toastMessage = nil
        demoStore.toolchainInfo.managedVaultPath = "/Users/dev/Library/Application Support/IPABuilder/Archives"
        demoStore.toolchainInfo.managedVaultSizeBytes = 38_400_000

        // 注入纯合成演示数据，确保产物趋势图、资产管家与设置页 100% 脱离本机真实磁盘数据（零隐私泄露）
        demoStore.localSigningIdentities = [
            SigningIdentityInfo(sha1: "A1B2C3D4E5F60718293A", name: "Apple Development: OpenSource Dev (TEAM8899AA)"),
            SigningIdentityInfo(sha1: "9F8E7D6C5B4A3210FEDC", name: "Apple Distribution: CloudNotes Inc. (TEAM8899AA)")
        ]
        demoStore.localProvisioningProfiles = [
            ProvisioningProfileInfo(
                uuid: "11111111-2222-3333-4444-555555555555",
                name: "CloudNotes AdHoc Profile",
                teamID: "TEAM8899AA",
                teamName: "CloudNotes Inc.",
                appIDPattern: "TEAM8899AA.com.cloudnotes.ios",
                creationDate: Date().addingTimeInterval(-86400 * 120),
                expirationDate: Date().addingTimeInterval(86400 * 180),
                profileType: .adHoc,
                provisionedDeviceCount: 12,
                filePath: "/Users/dev/Library/Developer/Xcode/UserData/Provisioning Profiles/adhoc.mobileprovision"
            ),
            ProvisioningProfileInfo(
                uuid: "22222222-3333-4444-5555-666666666666",
                name: "CloudNotes Dev Soon Expiring",
                teamID: "TEAM8899AA",
                teamName: "CloudNotes Inc.",
                appIDPattern: "TEAM8899AA.com.cloudnotes.ios",
                creationDate: Date().addingTimeInterval(-86400 * 355),
                expirationDate: Date().addingTimeInterval(86400 * 6),
                profileType: .development,
                provisionedDeviceCount: 6,
                filePath: "/Users/dev/Library/Developer/Xcode/UserData/Provisioning Profiles/dev.mobileprovision"
            ),
            ProvisioningProfileInfo(
                uuid: "33333333-4444-5555-6666-777777777777",
                name: "Legacy Expired Profile",
                teamID: "TEAM8899AA",
                teamName: "CloudNotes Inc.",
                appIDPattern: "TEAM8899AA.com.cloudnotes.legacy",
                creationDate: Date().addingTimeInterval(-86400 * 400),
                expirationDate: Date().addingTimeInterval(-86400 * 15),
                profileType: .adHoc,
                provisionedDeviceCount: 4,
                filePath: "/Users/dev/Library/Developer/Xcode/UserData/Provisioning Profiles/expired.mobileprovision"
            )
        ]
        demoStore.backdropStyle = .studioObsidian
        if var latest = demoStore.latestBuildRecord {
            latest.usedCleanBuild = false
            latest.developerDirUsed = ""
            latest.isArchiveReexport = false
            latest.stageTimings = [
                BuildStageTiming(stage: .prepare, durationSeconds: 4, succeeded: true),
                BuildStageTiming(stage: .archive, durationSeconds: 48, succeeded: true),
                BuildStageTiming(stage: .exportIPA, durationSeconds: 12, succeeded: true)
            ]
            demoStore.latestBuildRecord = latest

            var r2 = latest
            r2.id = UUID()
            r2.version = "2.3.9"
            r2.buildNumber = "200"
            r2.ipaPath = "/Users/dev/Library/Application Support/IPABuilder/Archives/CloudNotes/CloudNotes_2.3.9_dev.ipa"
            r2.ipaSizeBytes = 35_800_000
            r2.finishedAt = Date().addingTimeInterval(-86400)
            r2.startedAt = r2.finishedAt.addingTimeInterval(-76)
            r2.stageTimings = [
                BuildStageTiming(stage: .prepare, durationSeconds: 4, succeeded: true),
                BuildStageTiming(stage: .archive, durationSeconds: 60, succeeded: true),
                BuildStageTiming(stage: .exportIPA, durationSeconds: 12, succeeded: true)
            ]
            var r3 = latest
            r3.id = UUID()
            r3.version = "2.3.8"
            r3.buildNumber = "198"
            r3.ipaPath = "/Users/dev/Library/Application Support/IPABuilder/Archives/CloudNotes/CloudNotes_2.3.8_dev.ipa"
            r3.ipaSizeBytes = 34_100_000
            r3.finishedAt = Date().addingTimeInterval(-86400 * 3)
            r3.startedAt = r3.finishedAt.addingTimeInterval(-68)
            r3.stageTimings = [
                BuildStageTiming(stage: .prepare, durationSeconds: 4, succeeded: true),
                BuildStageTiming(stage: .archive, durationSeconds: 52, succeeded: true),
                BuildStageTiming(stage: .exportIPA, durationSeconds: 12, succeeded: true)
            ]
            demoStore.buildHistory = [latest, r2, r3]
        }

        // 注入纯合成物理真机与 IPA 体检仪 2.0 演示数据（100% 脱离本机磁盘与真实设备隐私）
        let showcaseDevice = ConnectedIOSDevice(
            identifier: "SHOWCASE-DEV-001",
            udid: "00008140-001A2B3C4D5E6F70",
            name: "QA iPhone 16 Pro",
            model: "iPhone 16 Pro",
            osVersion: "18.5",
            transport: "wired",
            isAvailableNow: true,
            productType: "iPhone17,1",
            osBuildVersion: "22F76",
            cpuArchitecture: "arm64e",
            storageCapacityBytes: 256_000_000_000,
            ecid: "0x001A2B3C4D5E6F",
            serialNumber: "C39DEMO12345",
            biometrics: "Face ID",
            pairingState: "paired",
            ddiServicesAvailable: true
        )
        demoStore.deviceHub.devices = [showcaseDevice]
        demoStore.deviceHub.selectedDeviceID = showcaseDevice.id
        demoStore.deviceHub.hasCompletedInitialScan = true
        demoStore.deviceHub.isDeviceLocked = false
        demoStore.deviceHub.installedApps = [
            DeviceInstalledApp(bundleIdentifier: "com.cloudnotes.ios", name: "CloudNotes", version: "2.4.0", buildNumber: "108", isDeveloperApp: true, isRemovable: true)
        ]
        demoStore.deviceHub.installedProfiles = [
            DeviceProvisioningProfileItem(uuid: "11111111-2222-3333-4444-555555555555", name: "CloudNotes Development", teamName: "CloudNotes Inc.", expirationDate: Date().addingTimeInterval(86400 * 319))
        ]
        if var insp = demoStore.ipaInspection {
            var deep = IPADeepAnalysisReport()
            deep.healthScore = 96
            deep.binaryAudit = IPABinaryAuditInfo(cryptStatus: .decrypted, linkedSystemDylibCount: 28, linkedThirdPartyDylibs: ["Alamofire.framework", "Kingfisher.framework"])
            deep.privacyManifest = IPAPrivacyManifestReport(hasMainManifest: true, declaredTracking: false, trackingDomains: [], accessedAPITypes: ["偏好存储 (UserDefaults) [CA92.1]", "文件时间戳 (FileTimestamp) [C617.1]"], collectedDataTypes: [], sdkManifestNames: ["Alamofire", "Kingfisher"])
            deep.preSubmissionChecklist = [
                IPAPreSubmissionCheckItem(key: "arch", title: "真机二进制架构纯净（arm64）", guidelineRef: "ITMS-90087", passed: true, detail: "未发现模拟器切片残留"),
                IPAPreSubmissionCheckItem(key: "privacy", title: "PrivacyInfo.xcprivacy 隐私清单就绪", guidelineRef: "ITMS-91053", passed: true, detail: "已声明 2 项受限 API 原因"),
                IPAPreSubmissionCheckItem(key: "secrets", title: "客户端零明文高危密钥", guidelineRef: "Security Guard", passed: true, detail: "未扫描到明文私钥或 AccessKey")
            ]
            insp.deepAnalysis = deep
            if !insp.provisionedUDIDs.contains(showcaseDevice.udid) {
                insp.provisionedUDIDs.insert(showcaseDevice.udid, at: 0)
            }
            demoStore.ipaInspection = insp
        }

        // 1. 工程概览（白天 · 霜白毛玻璃）
        demoStore.selectedTab = .overview
        demoStore.themeMode = .light
        try renderShowcaseScreenshot(
            view: ShowcaseWindowFrame(store: demoStore, colorScheme: .light),
            appearance: NSAppearance(named: .aqua)!,
            outputPath: "\(assetsDir)/screenshot_overview_light.png"
        )

        // 2. 打包与实时日志工作台（夜间 · 极光毛玻璃）
        demoStore.selectedTab = .build
        demoStore.themeMode = .dark
        try renderShowcaseScreenshot(
            view: ShowcaseWindowFrame(store: demoStore, colorScheme: .dark),
            appearance: NSAppearance(named: .darkAqua)!,
            outputPath: "\(assetsDir)/screenshot_build_dark.png"
        )

        // 3. 产物库与构建趋势图表（夜间）
        demoStore.selectedTab = .history
        demoStore.themeMode = .dark
        try renderShowcaseScreenshot(
            view: ShowcaseWindowFrame(store: demoStore, colorScheme: .dark),
            appearance: NSAppearance(named: .darkAqua)!,
            outputPath: "\(assetsDir)/screenshot_history_dark.png"
        )

        // 4. 证书与描述文件资产管家 + 悬浮迷你构建条（夜间）
        demoStore.selectedTab = .signingAssets
        demoStore.themeMode = .dark
        if let firstProj = demoStore.projects.first {
            demoStore.buildStatus = .running
            demoStore.activeBuildProjectID = firstProj.id
            demoStore.buildProgress = 0.64
            demoStore.currentStageSubtitle = "正在编译 CloudNotes (arm64)..."
            demoStore.buildQueue = [
                BuildQueueItem(projectID: firstProj.id, projectName: firstProj.displayTitle, packagingType: .development, scheme: "CloudNotes", configuration: "Debug", status: .running),
                BuildQueueItem(projectID: firstProj.id, projectName: firstProj.displayTitle, packagingType: .adHoc, scheme: "CloudNotes", configuration: "Release", status: .queued)
            ]
        }
        try renderShowcaseScreenshot(
            view: ShowcaseWindowFrame(store: demoStore, colorScheme: .dark),
            appearance: NSAppearance(named: .darkAqua)!,
            outputPath: "\(assetsDir)/screenshot_signing_dark.png"
        )
        demoStore.buildStatus = .idle
        demoStore.activeBuildProjectID = nil
        demoStore.buildQueue = []

        // 5. IPA 静态体检仪 2.0（白天）
        demoStore.selectedTab = .ipaInspector
        demoStore.themeMode = .light
        try renderShowcaseScreenshot(
            view: ShowcaseWindowFrame(store: demoStore, colorScheme: .light),
            appearance: NSAppearance(named: .aqua)!,
            outputPath: "\(assetsDir)/screenshot_inspector_light.png"
        )

        // 6. 真机工作台（夜间）
        demoStore.selectedTab = .devices
        demoStore.themeMode = .dark
        try renderShowcaseScreenshot(
            view: ShowcaseWindowFrame(store: demoStore, colorScheme: .dark),
            appearance: NSAppearance(named: .darkAqua)!,
            outputPath: "\(assetsDir)/screenshot_devices_dark.png"
        )

        // 7. 小白 3 步打包向导（白天）
        if let pid = demoStore.selectedProjectID {
            demoStore.updateProject(pid) { $0.workbenchMode = .wizard }
        }
        demoStore.selectedTab = .build
        demoStore.themeMode = .light
        try renderShowcaseScreenshot(
            view: ShowcaseWindowFrame(store: demoStore, colorScheme: .light),
            appearance: NSAppearance(named: .aqua)!,
            outputPath: "\(assetsDir)/screenshot_wizard_light.png"
        )
        if let pid = demoStore.selectedProjectID {
            demoStore.updateProject(pid) { $0.workbenchMode = .expert }
        }

        // 8. 外观主题与流光壁纸设置（白天）
        demoStore.selectedTab = .settings
        demoStore.themeMode = .light
        demoStore.toolchainInfo.managedVaultPath = "/Users/dev/Library/Application Support/IPABuilder/Archives"
        demoStore.toolchainInfo.managedVaultSizeBytes = 38_400_000
        try renderShowcaseScreenshot(
            view: ShowcaseWindowFrame(store: demoStore, colorScheme: .light),
            appearance: NSAppearance(named: .aqua)!,
            outputPath: "\(assetsDir)/screenshot_settings_light.png"
        )

        // 9. 网络抓包工作台（夜间 · HTTPS 明文 + Mock + 详情检查器）
        demoStore.networkCapture.isRunning = true
        demoStore.networkCapture.listenPort = 8888
        demoStore.networkCapture.availableInterfaces = [
            LANInterfaceOption(name: "en0", displayName: "Wi-Fi / 主网卡 (en0)", ipAddress: "192.168.1.105", isPrimaryWiFi: true)
        ]
        demoStore.networkCapture.selectedInterfaceID = "en0:192.168.1.105"
        demoStore.networkMockRules = [
            NetworkMockRule(name: "订单列表空态演练", isEnabled: true, hostPattern: "api.cloudnotes.dev", pathPattern: "/api/v2/orders*", method: "GET", statusCode: 200, delayMs: 120, responseBody: "{\"code\":0,\"data\":[]}")
        ]
        demoStore.networkBreakpointRules = [
            NetworkBreakpointRule(name: "断点(双向) · /api/v2/checkout/verify", isEnabled: true, method: "POST", hostPattern: "api.cloudnotes.dev", pathPattern: "/api/v2/checkout/*", interceptRequest: true, interceptResponse: true)
        ]
        demoStore.networkCapture.breakpointQueue.isEnabled = true
        let sampleJSONText = """
        {
          "code": 0,
          "message": "success",
          "user_profile": {
            "user_id": 10086,
            "nickname": "CloudNotes Dev",
            "is_vip": true,
            "balance": 199.5
          },
          "items": [
            {
              "item_id": 202612,
              "title": "IPA Builder 网络抓包与多语言模型生成",
              "price": 0,
              "tags": ["iOS", "macOS", "SwiftUI"]
            },
            {
              "item_id": 202613,
              "title": "零依赖纯原生代理引擎 · 支持 Mock 与 Map Remote",
              "price": 12.5,
              "extra_badge": "Featured"
            }
          ]
        }
        """
        let netEntry1 = NetworkCaptureEntry(
            method: "POST",
            scheme: "https",
            host: "api.cloudnotes.dev",
            port: 443,
            path: "/api/v2/feed/list",
            query: "page=1&size=20",
            statusCode: 200,
            statusReason: "OK",
            durationMs: 64,
            requestHeaders: [("Host", "api.cloudnotes.dev"), ("Authorization", "Bearer demo-showcase-token-123456"), ("Content-Type", "application/json")],
            requestBodyData: Data("{\"page\":1,\"size\":20}".utf8),
            responseHeaders: [("Content-Type", "application/json; charset=utf-8"), ("Cache-Control", "no-cache")],
            responseBodyData: Data(sampleJSONText.utf8),
            totalResponseBytes: Int64(sampleJSONText.utf8.count),
            kind: .httpsDecrypted,
            clientIP: "192.168.1.118"
        )
        let netEntry2 = NetworkCaptureEntry(
            method: "GET",
            scheme: "https",
            host: "api.cloudnotes.dev",
            port: 443,
            path: "/api/v2/orders/summary",
            statusCode: 200,
            statusReason: "OK",
            durationMs: 124,
            responseHeaders: [("Content-Type", "application/json")],
            responseBodyData: Data("{\"code\":0,\"data\":[]}".utf8),
            totalResponseBytes: 20,
            kind: .mocked,
            clientIP: "192.168.1.118",
            matchedMockRuleName: "订单列表空态演练"
        )
        let netEntry3 = NetworkCaptureEntry(
            method: "POST",
            scheme: "https",
            host: "api.cloudnotes.dev",
            port: 443,
            path: "/api/v2/checkout/verify",
            statusCode: 500,
            statusReason: "Internal Server Error",
            durationMs: 386,
            responseHeaders: [("Content-Type", "application/json")],
            responseBodyData: Data("{\"code\":5001,\"error\":\"upstream timeout\"}".utf8),
            totalResponseBytes: 41,
            kind: .httpsDecrypted,
            clientIP: "192.168.1.118"
        )
        demoStore.networkCapture.appendEntryImmediately(netEntry1)
        demoStore.networkCapture.appendEntryImmediately(netEntry2)
        demoStore.networkCapture.appendEntryImmediately(netEntry3)
        demoStore.networkCapture.selectedEntryID = netEntry1.id
        demoStore.selectedTab = .networkDebugger
        demoStore.themeMode = .dark
        try renderShowcaseScreenshot(
            view: ShowcaseWindowFrame(store: demoStore, colorScheme: .dark),
            appearance: NSAppearance(named: .darkAqua)!,
            outputPath: "\(assetsDir)/screenshot_network_dark.png"
        )

        // 10. 多语言 JSON 模型生成器（夜间 · 17 种语言 · 40 种框架与协议）
        let prevLang = UserDefaults.standard.object(forKey: "modelGenLanguage")
        let prevFw = UserDefaults.standard.object(forKey: "modelGenFramework")
        let prevFont = UserDefaults.standard.object(forKey: "modelGenCodeFontSize")
        UserDefaults.standard.set(ModelTargetLanguage.swift.rawValue, forKey: "modelGenLanguage")
        UserDefaults.standard.set(ModelSerializationStyle.swiftCodableStruct.rawValue, forKey: "modelGenFramework")
        UserDefaults.standard.set(14.5, forKey: "modelGenCodeFontSize")
        defer {
            if let prevLang { UserDefaults.standard.set(prevLang, forKey: "modelGenLanguage") } else { UserDefaults.standard.removeObject(forKey: "modelGenLanguage") }
            if let prevFw { UserDefaults.standard.set(prevFw, forKey: "modelGenFramework") } else { UserDefaults.standard.removeObject(forKey: "modelGenFramework") }
            if let prevFont { UserDefaults.standard.set(prevFont, forKey: "modelGenCodeFontSize") } else { UserDefaults.standard.removeObject(forKey: "modelGenCodeFontSize") }
        }
        try renderShowcaseScreenshot(
            view: JSONModelGeneratorSheet(
                jsonText: sampleJSONText,
                suggestedRootName: "FeedListResponse",
                onCopyToast: { _ in },
                onClose: {}
            )
            .frame(width: 1260, height: 780)
            .background(Color(red: 0.09, green: 0.10, blue: 0.13))
            .environment(\.colorScheme, .dark)
            .preferredColorScheme(.dark),
            appearance: NSAppearance(named: .darkAqua)!,
            outputPath: "\(assetsDir)/screenshot_model_generator_dark.png"
        )

        // 11 & 12. 原生「代码仓库（Git）」工作台（夜间变更与红绿 Diff + 白天提交历史与区间日志）
        let showcaseRepoURL = URL(fileURLWithPath: "/tmp/CloudNotes")
        try? FileManager.default.removeItem(at: showcaseRepoURL)
        try FileManager.default.createDirectory(at: showcaseRepoURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: showcaseRepoURL) }

        _ = await GitService.initRepository(at: showcaseRepoURL.path, defaultBranch: "main")
        _ = await ShellRunner.run(executable: "/usr/bin/git", arguments: ["config", "user.name", "CloudNotes Dev"], workingDirectory: showcaseRepoURL.path)
        _ = await ShellRunner.run(executable: "/usr/bin/git", arguments: ["config", "user.email", "dev@cloudnotes.dev"], workingDirectory: showcaseRepoURL.path)
        _ = await GitService.addRemote(at: showcaseRepoURL.path, name: "origin", url: "https://github.com/cloudnotes/cloudnotes-ios.git")
        try Data("import SwiftUI\n\nstruct NoteEditorView: View {\n    var body: some View {\n        Text(\"CloudNotes Editor\")\n    }\n}\n".utf8)
            .write(to: showcaseRepoURL.appendingPathComponent("NoteEditorView.swift"))
        _ = await GitService.stageAll(at: showcaseRepoURL.path)
        _ = await GitService.commit(at: showcaseRepoURL.path, summary: "feat: 初始化编辑器与同步模块")
        try Data("import Foundation\n\nstruct SyncEngine {\n    let timeout: TimeInterval = 15\n}\n".utf8)
            .write(to: showcaseRepoURL.appendingPathComponent("SyncEngine.swift"))
        _ = await GitService.stageAll(at: showcaseRepoURL.path)
        _ = await GitService.commit(at: showcaseRepoURL.path, summary: "perf: 优化离线笔记增量同步耗时")
        _ = await GitService.createBranch(at: showcaseRepoURL.path, name: "release/2.4", checkout: false)
        _ = await GitService.createTag(at: showcaseRepoURL.path, name: "v2.4.0", message: "Release v2.4.0")

        // 构造暂存、未暂存与未跟踪文件以呈现丰富 Diff
        try Data("import SwiftUI\n\nstruct NoteEditorView: View {\n    @State private var isPinned = true\n    var body: some View {\n        VStack(spacing: 12) {\n            Text(\"CloudNotes v2.4.0\")\n            Text(\"支持离线同步与实时协作\")\n        }\n    }\n}\n".utf8)
            .write(to: showcaseRepoURL.appendingPathComponent("NoteEditorView.swift"))
        try Data("let buildChannel = \"Ad-Hoc\"\n".utf8)
            .write(to: showcaseRepoURL.appendingPathComponent("ReleaseConfig.swift"))
        _ = await GitService.stageFile(at: showcaseRepoURL.path, path: "ReleaseConfig.swift")
        try Data("struct SyncHelper {}\n".utf8)
            .write(to: showcaseRepoURL.appendingPathComponent("SyncHelper.swift"))

        if !demoStore.projects.isEmpty {
            demoStore.projects[0].rootPath = showcaseRepoURL.path
            demoStore.projects[0].lastScan?.projectRootPath = showcaseRepoURL.path
            var gitInfo = GitRepositoryInfo(isGitRepo: true, currentBranch: "main")
            gitInfo.hasUncommittedChanges = true
            gitInfo.modifiedFileCount = 3
            gitInfo.aheadCount = 2
            gitInfo.remoteURL = "https://github.com/cloudnotes/cloudnotes-ios.git"
            demoStore.projects[0].lastScan?.gitInfo = gitInfo
            demoStore.selectedProjectID = demoStore.projects[0].id
        }

        demoStore.selectedTab = .gitRepository
        demoStore.themeMode = .dark
        try await renderShowcaseScreenshotAsync(
            view: ShowcaseWindowFrame(store: demoStore, colorScheme: .dark),
            appearance: NSAppearance(named: .darkAqua)!,
            outputPath: "\(assetsDir)/screenshot_git_dark.png"
        )

        if let proj = demoStore.projects.first {
            demoStore.themeMode = .light
            try await renderShowcaseScreenshotAsync(
                view: ZStack {
                    WindowBackdropView(
                        style: demoStore.backdropStyle,
                        intensity: demoStore.glassIntensity,
                        accentPalette: demoStore.accentPalette,
                        customImagePath: demoStore.customBackdropPath,
                        isFlowAnimated: false,
                        resolvedColorScheme: .light
                    )
                    GitWorkbenchView(store: demoStore, project: proj, initialSubTab: .history)
                }
                .environment(\.colorScheme, .light)
                .preferredColorScheme(.light),
                appearance: NSAppearance(named: .aqua)!,
                outputPath: "\(assetsDir)/screenshot_git_history_light.png"
            )
        }
    }

    @MainActor
    private func renderShowcaseScreenshotAsync<V: View>(
        view: V,
        appearance: NSAppearance,
        outputPath: String,
        retinaScale: CGFloat = 2.0
    ) async throws {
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
        try await Task.sleep(for: .milliseconds(750))
        hosting.layoutSubtreeIfNeeded()

        let rep: NSBitmapImageRep
        if retinaScale > 1.0,
           let hiDPI = NSBitmapImageRep(
               bitmapDataPlanes: nil,
               pixelsWide: Int(round(size.width * retinaScale)),
               pixelsHigh: Int(round(size.height * retinaScale)),
               bitsPerSample: 8,
               samplesPerPixel: 4,
               hasAlpha: true,
               isPlanar: false,
               colorSpaceName: .deviceRGB,
               bytesPerRow: 0,
               bitsPerPixel: 0
           ) {
            hiDPI.size = size
            rep = hiDPI
        } else if let fallback = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
            rep = fallback
        } else {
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
    private func renderShowcaseScreenshot<V: View>(
        view: V,
        appearance: NSAppearance,
        outputPath: String,
        retinaScale: CGFloat = 2.0
    ) throws {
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

        let rep: NSBitmapImageRep
        if retinaScale > 1.0,
           let hiDPI = NSBitmapImageRep(
               bitmapDataPlanes: nil,
               pixelsWide: Int(round(size.width * retinaScale)),
               pixelsHigh: Int(round(size.height * retinaScale)),
               bitsPerSample: 8,
               samplesPerPixel: 4,
               hasAlpha: true,
               isPlanar: false,
               colorSpaceName: .deviceRGB,
               bytesPerRow: 0,
               bitsPerPixel: 0
           ) {
            hiDPI.size = size
            rep = hiDPI
        } else if let fallback = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
            rep = fallback
        } else {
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

    private static func makeSyntheticPNGData() -> Data? {
        let size = 128
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: size,
            pixelsHigh: size,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            let rect = NSRect(x: 0, y: 0, width: size, height: size)
            let path = NSBezierPath(roundedRect: rect, xRadius: 28, yRadius: 28)
            path.addClip()
            let grad = NSGradient(
                starting: NSColor(calibratedRed: 0.14, green: 0.56, blue: 0.98, alpha: 1.0),
                ending: NSColor(calibratedRed: 0.24, green: 0.36, blue: 0.92, alpha: 1.0)
            )
            grad?.draw(in: rect, angle: -45)

            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 72, weight: .bold),
                .foregroundColor: NSColor.white
            ]
            let label = NSAttributedString(string: "C", attributes: attrs)
            let textSize = label.size()
            let textOrigin = NSPoint(
                x: (CGFloat(size) - textSize.width) / 2,
                y: (CGFloat(size) - textSize.height) / 2 - 2
            )
            label.draw(at: textOrigin)
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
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
            appIconPath: nil,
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
        let qaEmail = EmailNotificationConfig(
            name: "外部客户验收邮件组",
            provider: .qq,
            smtpHost: "smtp.qq.com",
            smtpPort: 465,
            securityMode: .sslTLS,
            senderAddress: "release@cloudnotes.app",
            senderDisplayName: "CloudNotes 发版助手",
            smtpPassword: "demo-smtp-auth-code",
            recipients: "qa@cloudnotes.app, pm@cloudnotes.app",
            ccRecipients: "lead@cloudnotes.app"
        )
        let dailyEmail = EmailNotificationConfig(
            name: "内部 QA 发版日报",
            provider: .exmailQQ,
            smtpHost: "smtp.exmail.qq.com",
            smtpPort: 465,
            securityMode: .sslTLS,
            senderAddress: "ci@cloudnotes.app",
            senderDisplayName: "IPA Builder",
            smtpPassword: "demo-exmail-code",
            recipients: "ios-qa@cloudnotes.app"
        )

        store.distributionProfiles = [pgyDist, tfDist]
        store.botConfigs = [feishuBot, dingBot]
        store.emailConfigs = [qaEmail, dailyEmail]

        var proj = IOSProjectRecord(rootPath: scan.projectRootPath, lastScan: scan)
        proj.isPinned = true
        proj.selectedScheme = "CloudNotes"
        proj.selectedConfiguration = "Debug"
        proj.selectedPackagingType = .development
        proj.selectedDistributionID = pgyDist.id
        proj.selectedBotIDs = [feishuBot.id]
        proj.selectedEmailIDs = [qaEmail.id]
        proj.presets = [
            BuildPreset(name: "日常测试包 · 蒲公英", packagingType: .development, scheme: "CloudNotes", configuration: "Debug", signingMode: .projectDefault, fastPackForDev: true, cleanBeforeBuild: false, autoIncrementBuild: false, namingRule: .appVersionChannel, selectedDistributionID: pgyDist.id, selectedBotIDs: [feishuBot.id], selectedEmailIDs: [qaEmail.id]),
            BuildPreset(name: "TestFlight 提审包", packagingType: .testFlight, scheme: "CloudNotes", configuration: "Release", signingMode: .projectDefault, fastPackForDev: false, cleanBeforeBuild: true, autoIncrementBuild: true, namingRule: .appVersionChannel, selectedDistributionID: tfDist.id, selectedBotIDs: [feishuBot.id, dingBot.id], selectedEmailIDs: [dailyEmail.id])
        ]

        store.projects = [proj]
        store.selectedProjectID = proj.id
        store.lastBuildProjectID = proj.id
        store.changelogDraft = "新增：\n1. 支持 Markdown 实时预览与 iCloud 同步\n\n修复：\n1. 修复夜间模式下编辑器工具栏对比度问题"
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
            ipaSizeBytes: 38_420_000,
            distributionOutcomes: [
                DistributionOutcome(profileName: "蒲公英内测", platform: .pgyer, succeeded: true, downloadURL: "https://www.pgyer.com/cloudnotes", qrCodeURL: nil, message: "上传成功")
            ],
            botOutcomes: [
                BotNotificationOutcome(botName: "研发测试飞书群", platform: .feishu, succeeded: true, message: "飞书消息发送成功")
            ],
            emailOutcomes: [
                EmailNotificationOutcome(configName: "外部客户验收邮件组", recipientCount: 2, succeeded: true, message: "邮件已发送至 2 位收件人")
            ]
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
            extractedIconData: Self.makeSyntheticPNGData(),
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

    func testDeviceInstallFiltersOutXcode27SimulatorsAndTranslatesCoreDeviceErrors() {
        let sampleJSON = """
        {
          "result": {
            "devices": [
              {
                "identifier": "sim-uuid-1",
                "visibilityClass": "simulators",
                "properties": {
                  "hardware": { "reality": "simulated", "deviceType": "iPhone", "platform": "iOS", "marketingName": "iPhone Duo" },
                  "device": { "name": "iPhone Duo", "osVersionNumber": "27.2" },
                  "connection": { "transportType": "sameMachine", "pairingState": "paired" }
                }
              },
              {
                "identifier": "real-offline-1",
                "visibilityClass": "default",
                "properties": {
                  "hardware": { "deviceType": "iPhone", "platform": "iOS", "productType": "iPhone18,3", "udid": "00008150-OFFLINE" },
                  "device": { "name": "Dev_iPhone_Offline", "osVersionNumber": "26.5.2" },
                  "connection": { "pairingState": "paired" }
                }
              },
              {
                "identifier": "real-wired-1",
                "visibilityClass": "default",
                "properties": {
                  "hardware": { "reality": "physical", "deviceType": "iPhone", "platform": "iOS", "marketingName": "iPhone 17 Pro", "udid": "00008150-WIRED" },
                  "device": { "name": "Dev_iPhone_USB", "osVersionNumber": "26.5.2" },
                  "connection": { "transportType": "wired", "tunnelState": "connected", "pairingState": "paired" }
                }
              }
            ]
          }
        }
        """

        let devices = DeviceInstallService.parseDevicesJSON(Data(sampleJSON.utf8))
        XCTAssertEqual(devices.count, 2, "必须过滤掉 Xcode 27 返回的 Simulator 设备")
        XCTAssertEqual(devices[0].name, "Dev_iPhone_USB")
        XCTAssertTrue(devices[0].isAvailableNow)
        XCTAssertEqual(devices[0].handheldFamily, .iphone)
        XCTAssertTrue(devices[0].displaySubtitle.contains("USB 有线"))
        XCTAssertEqual(devices[1].name, "Dev_iPhone_Offline")
        XCTAssertFalse(devices[1].isAvailableNow)
        XCTAssertFalse(devices[1].displaySubtitle.contains("Wi-Fi"), "离线未知传输类型不应误标为 Wi-Fi 无线")

        let coreDevErr = DeviceInstallService.friendlyInstallError(
            rawOutput: "ERROR: Unable to connect\n\"com.apple.coredevice.remoteServiceDiscoveryTrustedConnectivityAvailable\",\n\"com.apple.coredevice.powerAssertionTaken\"\n)",
            exitCode: 1,
            device: devices[1]
        )
        XCTAssertTrue(coreDevErr.contains("受信任调试连接"))

        let devModeErr = DeviceInstallService.friendlyInstallError(
            rawOutput: "ERROR: Developer Mode is disabled on this device",
            exitCode: 1,
            device: devices[0]
        )
        XCTAssertTrue(devModeErr.contains("开发者模式"))

        // 6 维真机安装准入前置门禁测试
        let devPolicy = IPAInstallPolicy(
            isAppStoreBuild: false,
            isEnterpriseAllDevices: false,
            isProfileExpired: false,
            hasEmbeddedProfile: true,
            provisionedUDIDs: ["00008150-WIRED"],
            minimumOSVersion: "16.0",
            profileName: "Demo Dev Profile"
        )
        // 1) 在线物理真机 + UDID 命中白名单 + 系统版本达标 -> 允许安装
        let okRes = DeviceInstallService.evaluateEligibility(device: devices[0], policy: devPolicy, fallbackIsAppStore: false)
        XCTAssertTrue(okRes.canInstall)
        XCTAssertEqual(okRes.badgeText, "可安装")

        // 2) UDID 不在白名单 -> 禁止安装并允许复制 UDID
        var unauthorizedDev = devices[0]
        unauthorizedDev.udid = "00008150-NOT-IN-LIST"
        let unauthRes = DeviceInstallService.evaluateEligibility(device: unauthorizedDev, policy: devPolicy, fallbackIsAppStore: false)
        XCTAssertFalse(unauthRes.canInstall)
        XCTAssertEqual(unauthRes.badgeText, "UDID 未授权")
        XCTAssertTrue(unauthRes.allowCopyUDID)

        // 3) 设备系统低于 MinimumOSVersion -> 禁止安装
        var lowOSDev = devices[0]
        lowOSDev.osVersion = "15.8"
        let lowOSRes = DeviceInstallService.evaluateEligibility(device: lowOSDev, policy: devPolicy, fallbackIsAppStore: false)
        XCTAssertFalse(lowOSRes.canInstall)
        XCTAssertEqual(lowOSRes.badgeText, "系统版本过低")

        // 4) 未开启开发者模式 -> 禁止安装
        var devModeOff = devices[0]
        devModeOff.developerModeDisabled = true
        let devModeRes = DeviceInstallService.evaluateEligibility(device: devModeOff, policy: devPolicy, fallbackIsAppStore: false)
        XCTAssertFalse(devModeRes.canInstall)
        XCTAssertEqual(devModeRes.badgeText, "未开开发者模式")

        // 5) 描述文件过期 -> 禁止安装
        var expiredPolicy = devPolicy
        expiredPolicy.isProfileExpired = true
        let expiredRes = DeviceInstallService.evaluateEligibility(device: devices[0], policy: expiredPolicy, fallbackIsAppStore: false)
        XCTAssertFalse(expiredRes.canInstall)
        XCTAssertEqual(expiredRes.badgeText, "签名已过期")

        // 6) 企业全设备签名 -> 任意在线真机允许安装
        let entPolicy = IPAInstallPolicy(
            isAppStoreBuild: false,
            isEnterpriseAllDevices: true,
            isProfileExpired: false,
            hasEmbeddedProfile: true,
            provisionedUDIDs: [],
            minimumOSVersion: "15.0",
            profileName: "InHouse"
        )
        let entRes = DeviceInstallService.evaluateEligibility(device: unauthorizedDev, policy: entPolicy, fallbackIsAppStore: false)
        XCTAssertTrue(entRes.canInstall)
    }

    func testUpdateCheckServiceSemanticVersionAndJSONParsing() throws {
        XCTAssertTrue(UpdateCheckService.isNewerVersion("v1.0.5", than: "1.0.4"))
        XCTAssertTrue(UpdateCheckService.isNewerVersion("1.1.0", than: "1.0.9"))
        XCTAssertTrue(UpdateCheckService.isNewerVersion("2.0.0", than: "1.9.9"))
        XCTAssertFalse(UpdateCheckService.isNewerVersion("v1.0.4", than: "1.0.4"))
        XCTAssertFalse(UpdateCheckService.isNewerVersion("1.0.3", than: "1.0.4"))

        let releaseJSON = """
        {
          "tag_name": "v1.0.5",
          "name": "IPA Builder v1.0.5",
          "body": "新增快捷命令面板与检查更新",
          "html_url": "https://github.com/codertj93/IPA-Builder/releases/tag/v1.0.5",
          "published_at": "2026-12-02T12:00:00Z",
          "assets": [
            { "name": "IPABuilder-v1.0.5-macOS.zip", "browser_download_url": "https://example.com/app.zip" },
            { "name": "IPABuilder-v1.0.5-macOS.dmg", "browser_download_url": "https://example.com/app.dmg" }
          ]
        }
        """
        let parsed = try XCTUnwrap(UpdateCheckService.parseLatestReleaseJSON(Data(releaseJSON.utf8)))
        XCTAssertEqual(parsed.version, "1.0.5")
        XCTAssertEqual(parsed.dmgDownloadURL, "https://example.com/app.dmg")
    }

    func testSmartChangelogFormattingAndIncrementalGitRange() async throws {
        // 1. 去噪、去重、去前缀与去哈希测试
        let raw = [
            "a1b2c3d\u{1F}Merge branch 'main' into feature/pay",
            "b2c3d4e\u{1F}feat(ui): 支持快捷命令面板",
            "b2c3d4f\u{1F}feat: 支持快捷命令面板。",
            "c3d4e5f\u{1F}fix: 修复真机安装列表出现模拟器的问题",
            "d4e5f6a\u{1F}chore: 更新依赖",
            "e5f6a7b\u{1F}docs: 补充说明文档",
            "f6a7b8c\u{1F}wip",
            "g7h8i9j\u{1F}12",
            "h8i9j0k\u{1F}perf: 优化冷启动速度 20%"
        ].joined(separator: "\n")

        let formatted = GitService.formatSmartChangelog(fromRawLog: raw)
        XCTAssertFalse(formatted.contains("Merge branch"), "应过滤 Merge 提交")
        XCTAssertFalse(formatted.contains("chore:"), "应过滤 chore 噪音")
        XCTAssertFalse(formatted.contains("docs:"), "应过滤 docs 噪音")
        XCTAssertFalse(formatted.contains("wip"), "应过滤 wip 噪音")
        XCTAssertFalse(formatted.contains("b2c3d4e"), "不应包含原始 Commit 哈希")
        XCTAssertFalse(formatted.contains("feat(ui):"), "应剥离 Conventional Commit 英文前缀")
        XCTAssertTrue(formatted.contains("新增：\n1. 支持快捷命令面板"))
        XCTAssertTrue(formatted.contains("修复：\n1. 修复真机安装列表出现模拟器的问题"))
        XCTAssertTrue(formatted.contains("优化：\n1. 优化冷启动速度 20%"))
        // 重复的「支持快捷命令面板」只能出现一次
        XCTAssertEqual(formatted.components(separatedBy: "支持快捷命令面板").count - 1, 1)

        // 2. 单一分类省略多余标题 + 严格上限（最多 6 条，绝不倾倒流水账）
        let floodLines = (1...12).map { "h\($0)\u{1F}feat: 新增核心能力 \($0)" }.joined(separator: "\n")
        let floodRes = GitService.formatSmartChangelogDetailed(
            fromTimestampedLog: floodLines.split(separator: "\n").map { "1700000000\u{1F}\($0)" }.joined(separator: "\n"),
            maxItems: 6
        )
        XCTAssertEqual(floodRes.includedCount, 6)
        XCTAssertEqual(floodRes.filteredCount, 6)
        XCTAssertFalse(floodRes.text.contains("新增："), "单一分类应省去多余分组标题")
        XCTAssertTrue(floodRes.text.contains("6. 新增核心能力 6"))
        XCTAssertFalse(floodRes.text.contains("新增核心能力 7"))

        // 3. 真实 Git 仓库增量提取 + 无新提交防倾倒测试
        let fm = FileManager.default
        let repo = fm.temporaryDirectory.appendingPathComponent("IPABuilderChangelog-\(UUID().uuidString)")
        try fm.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repo) }

        func git(_ args: [String]) async -> String {
            let res = await ShellRunner.run(executable: "/usr/bin/git", arguments: ["-C", repo.path] + args)
            XCTAssertTrue(res.succeeded, res.combinedOutput)
            return res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        _ = await git(["init", "-b", "main"])
        _ = await git(["config", "user.email", "test@example.com"])
        _ = await git(["config", "user.name", "Tester"])
        try "1".write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        _ = await git(["add", "."])
        _ = await git(["commit", "-m", "feat: old baseline commit"])
        let baseHash = await git(["rev-parse", "--short", "HEAD"])

        try "2".write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        _ = await git(["add", "."])
        _ = await git(["commit", "-m", "fix: resolve crash on launch"])
        let headHash = await git(["rev-parse", "--short", "HEAD"])

        let liveHead = await GitService.currentHeadShortHash(at: repo.path)
        XCTAssertEqual(liveHead, headHash)

        let incremental = await GitService.generateSmartChangelogDetailed(at: repo.path, sinceCommitHash: baseHash)
        XCTAssertEqual(incremental.includedCount, 1)
        XCTAssertTrue(incremental.text.contains("resolve crash on launch"))
        XCTAssertFalse(incremental.text.contains("old baseline commit"))

        // 相同提交时不重复列出上次已经交付的变更
        let noNewCommits = await GitService.generateSmartChangelogDetailed(at: repo.path, sinceCommitHash: headHash)
        XCTAssertEqual(noNewCommits.includedCount, 0)
        XCTAssertTrue(noNewCommits.text.isEmpty)
        XCTAssertTrue(noNewCommits.scopeLabel.contains("暂无新提交"))
        XCTAssertFalse(noNewCommits.text.contains("old baseline commit"))
    }

    @MainActor
    func testProjectPinningBuildETAAndHistoryConfigReuse() {
        let store = AppStore(inMemoryOnly: true)
        let p1 = IOSProjectRecord(rootPath: "/tmp/AppA")
        let p2 = IOSProjectRecord(rootPath: "/tmp/AppB")
        store.projects = [p1, p2]
        store.selectedProjectID = p1.id

        store.togglePinProject(id: p2.id)
        XCTAssertEqual(store.sortedProjects.first?.id, p2.id)

        let now = Date()
        let r1 = BuildRecord(
            projectID: p1.id, projectName: "AppA", bundleIdentifier: "com.demo.a",
            scheme: "AppA", configuration: "Release", packagingType: .adHoc,
            version: "1.0.0", buildNumber: "1", gitBranch: "main", changelog: "",
            startedAt: now.addingTimeInterval(-90), finishedAt: now.addingTimeInterval(-30),
            status: .succeeded
        )
        let r2 = BuildRecord(
            projectID: p1.id, projectName: "AppA", bundleIdentifier: "com.demo.a",
            scheme: "AppA", configuration: "Release", packagingType: .adHoc,
            version: "1.0.1", buildNumber: "2", gitBranch: "main", changelog: "",
            startedAt: now.addingTimeInterval(-120), finishedAt: now,
            status: .succeeded
        )
        store.buildHistory = [r2, r1]

        store.applyBuildRecordConfig(r2)
        XCTAssertEqual(store.selectedTab, .build)
        XCTAssertEqual(store.selectedProject?.selectedPackagingType, .adHoc)
        XCTAssertEqual(store.selectedProject?.selectedConfiguration, "Release")

        if let updatedP1 = store.projects.first(where: { $0.id == p1.id }) {
            let eta = store.estimatedBuildDuration(for: updatedP1)
            XCTAssertNotNil(eta)
            XCTAssertEqual(Int(eta ?? 0), 90)
        }

        // 多工程更新说明草稿严格隔离，且不切工程直接编辑也能实时生效（绝不丢失）
        store.navigate(to: .build, projectID: p1.id)
        store.changelogDraft = "工程 A 的专属发版说明"
        XCTAssertEqual(store.effectiveChangelog(for: p1.id), "工程 A 的专属发版说明", "未切换工程直接编辑时打包读取必须立即生效")
        store.navigate(to: .build, projectID: p2.id)
        XCTAssertEqual(store.changelogDraft, "", "切到工程 B 后不应残留工程 A 的更新说明")
        XCTAssertEqual(store.effectiveChangelog(for: p1.id), "工程 A 的专属发版说明", "切换工程后后台工程 A 的草稿仍应保留")
        store.changelogDraft = "工程 B 的修复记录"
        XCTAssertEqual(store.effectiveChangelog(for: p2.id), "工程 B 的修复记录")
        store.navigate(to: .build, projectID: p1.id)
        XCTAssertEqual(store.changelogDraft, "工程 A 的专属发版说明", "切回工程 A 后应恢复工程 A 自己的草稿")
    }

    func testEncryptedLocalVaultStoresCiphertextWithoutKeychainPrompt() throws {
        let tmpVault = FileManager.default.temporaryDirectory
            .appendingPathComponent("ipabuilder-vault-test-\(UUID().uuidString).vault")
        defer { try? FileManager.default.removeItem(at: tmpVault) }

        let secrets = [
            "dist.1.pgyerAPIKey": "secret-pgyer-token-998877",
            "bot.1.signingSecret": "SEC-feishu-sign-xyz"
        ]
        XCTAssertTrue(KeychainService.saveSecretsMap(secrets, vaultURL: tmpVault))

        // 验证磁盘上落盘的是 AES-256-GCM 密文而非明文
        let rawBytes = try Data(contentsOf: tmpVault)
        let rawText = String(data: rawBytes, encoding: .utf8) ?? ""
        XCTAssertFalse(rawText.contains("secret-pgyer-token-998877"))
        XCTAssertFalse(rawText.contains("SEC-feishu-sign-xyz"))

        // 验证无损解密读回
        let loaded = KeychainService.loadSecretsMap(vaultURL: tmpVault, allowLegacyKeychainMigration: false)
        XCTAssertEqual(loaded?["dist.1.pgyerAPIKey"], "secret-pgyer-token-998877")
        XCTAssertEqual(loaded?["bot.1.signingSecret"], "SEC-feishu-sign-xyz")

        // 验证清空后同步移除保险箱文件，不留残留
        KeychainService.clearVaultIfPresent(vaultURL: tmpVault)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmpVault.path))
    }

    @MainActor
    func testFailedVaultWriteKeepsStateRedactedAndRetryable() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppStore(storageDirectory: directory)
        var profile = store.addDistributionProfile(platform: .pgyer)
        let state = directory.appendingPathComponent("state.json")
        let vault = directory.appendingPathComponent(".secrets.vault")
        let original = try Data(contentsOf: state)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: false)
        profile.pgyerAPIKey = UUID().uuidString
        store.updateDistributionProfile(profile)
        XCTAssertEqual(try Data(contentsOf: state), original)
        try FileManager.default.removeItem(at: vault)
        store.flushPendingPersist()
        XCTAssertNil(try Data(contentsOf: state).range(of: Data(profile.pgyerAPIKey.utf8)))
        XCTAssertEqual(AppStore(storageDirectory: directory).distributionProfiles.first?.pgyerAPIKey, profile.pgyerAPIKey)
    }

    /// 模拟从 v1.3.0 隔离副本无损升级至 v1.4.0：验证脱敏 state.json 与 AES-256-GCM 保险箱字段完整恢复且重新保存无破坏。
    @MainActor
    func testUpgradeFromV13PersistedStateAndVaultIsLossless() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("ipabuilder-v13-upgrade-\(UUID().uuidString)")
        defer { try? files.removeItem(at: directory) }
        try files.createDirectory(at: directory, withIntermediateDirectories: true)

        let projectID = UUID()
        let distID = UUID()
        let botID = UUID()
        let dsymID = UUID()
        let historyID = UUID()
        let stateURL = directory.appendingPathComponent("state.json")
        let vaultURL = directory.appendingPathComponent(".secrets.vault")

        let legacyV13StateJSON = """
        {
          "projects": [
            {
              "id": "\(projectID.uuidString)",
              "name": "UpgradeDemoApp",
              "rootPath": "/tmp/ipabuilder-demo-upgrade",
              "selectedScheme": "UpgradeDemoApp",
              "selectedConfiguration": "Release",
              "selectedPackagingType": "adHoc",
              "signingMode": "automatic"
            }
          ],
          "distributionProfiles": [
            {
              "id": "\(distID.uuidString)",
              "name": "Pgyer Internal",
              "platform": "pgyer",
              "isEnabled": true,
              "pgyerAPIKey": ""
            }
          ],
          "botConfigs": [
            {
              "id": "\(botID.uuidString)",
              "name": "QA Feishu",
              "platform": "feishu",
              "isEnabled": true,
              "webhookURL": "https://example.invalid/hook/v13",
              "signingSecret": ""
            }
          ],
          "emailConfigs": [],
          "dsymUploadConfigs": [
            {
              "id": "\(dsymID.uuidString)",
              "name": "Bugly Demo",
              "platform": "bugly",
              "isEnabled": true,
              "boundProjectID": "\(projectID.uuidString)",
              "boundBundleID": "com.example.upgradedemo",
              "buglyAppID": "900012345",
              "buglyAppKey": ""
            }
          ],
          "buildHistory": [
            {
              "id": "\(historyID.uuidString)",
              "projectID": "\(projectID.uuidString)",
              "projectName": "UpgradeDemoApp",
              "bundleIdentifier": "com.example.upgradedemo",
              "version": "1.3.0",
              "buildNumber": "11",
              "packagingType": "adHoc",
              "scheme": "UpgradeDemoApp",
              "configuration": "Release",
              "gitBranch": "main",
              "changelog": "v1.3.0 baseline",
              "startedAt": 755740800,
              "finishedAt": 755740860,
              "status": "succeeded",
              "ipaSizeBytes": 24576000
            }
          ],
          "themeMode": "dark",
          "accentPalette": "oceanBlue",
          "backdropStyle": "studioObsidian",
          "glassIntensity": "airy",
          "animateBackdrop": false,
          "showMenuBarExtra": true
        }
        """
        try Data(legacyV13StateJSON.utf8).write(to: stateURL, options: .atomic)
        let savedVault = KeychainService.saveSecretsMap([
            "dist.\(distID.uuidString).pgyerAPIKey": "v13-pgyer-token",
            "bot.\(botID.uuidString).signingSecret": "v13-bot-secret",
            "dsym.\(dsymID.uuidString).buglyAppKey": "v13-bugly-key"
        ], vaultURL: vaultURL)
        XCTAssertTrue(savedVault)

        let upgraded = AppStore(storageDirectory: directory)
        XCTAssertEqual(upgraded.projects.count, 1)
        XCTAssertEqual(upgraded.projects.first?.id, projectID)
        XCTAssertEqual(upgraded.buildHistory.count, 1)
        XCTAssertEqual(upgraded.buildHistory.first?.version, "1.3.0")
        XCTAssertEqual(upgraded.distributionProfiles.first?.pgyerAPIKey, "v13-pgyer-token")
        XCTAssertEqual(upgraded.botConfigs.first?.webhookURL, "https://example.invalid/hook/v13")
        XCTAssertEqual(upgraded.botConfigs.first?.signingSecret, "v13-bot-secret")
        XCTAssertEqual(upgraded.dsymUploadConfigs.first?.buglyAppKey, "v13-bugly-key")
        XCTAssertEqual(upgraded.themeMode, .dark)
        XCTAssertFalse(upgraded.animateBackdrop)

        // 升级后执行一次写入，确认密文仍不落入明文 state.json 且二次重启后完整保留
        upgraded.persist(immediately: true)
        let rewrittenState = try Data(contentsOf: stateURL)
        XCTAssertNil(rewrittenState.range(of: Data("v13-pgyer-token".utf8)))
        XCTAssertNil(rewrittenState.range(of: Data("v13-bot-secret".utf8)))
        XCTAssertNil(rewrittenState.range(of: Data("v13-bugly-key".utf8)))
        let relaunched = AppStore(storageDirectory: directory)
        XCTAssertEqual(relaunched.distributionProfiles.first?.pgyerAPIKey, "v13-pgyer-token")
        XCTAssertEqual(relaunched.botConfigs.first?.signingSecret, "v13-bot-secret")
        XCTAssertEqual(relaunched.dsymUploadConfigs.first?.buglyAppKey, "v13-bugly-key")
        XCTAssertEqual(relaunched.buildHistory.first?.id, historyID)
    }

    /// 移除当前选中工程时必须隔离更新说明草稿，防止工程 A 的变更日志串入工程 B。
    @MainActor
    func testRemoveSelectedProjectIsolatesChangelogDraftFromNextProject() {
        let store = AppStore(inMemoryOnly: true)
        let projectA = IOSProjectRecord(rootPath: "/tmp/ipabuilder-draft-a")
        let projectB = IOSProjectRecord(rootPath: "/tmp/ipabuilder-draft-b")
        store.projects = [projectA, projectB]
        store.selectedProjectID = projectB.id
        store.changelogDraft = "B 工程专属更新说明"

        store.navigate(to: .build, projectID: projectA.id)
        store.changelogDraft = "A 工程敏感热修说明"
        XCTAssertEqual(store.effectiveChangelog(for: projectA.id), "A 工程敏感热修说明")
        XCTAssertEqual(store.effectiveChangelog(for: projectB.id), "B 工程专属更新说明")

        store.removeProject(id: projectA.id)
        XCTAssertEqual(store.selectedProjectID, projectB.id)
        XCTAssertEqual(store.changelogDraft, "B 工程专属更新说明")
        XCTAssertEqual(store.effectiveChangelog(for: projectB.id), "B 工程专属更新说明")

        store.removeProject(id: projectB.id)
        XCTAssertNil(store.selectedProjectID)
        XCTAssertEqual(store.changelogDraft, "")
    }

    /// `ShellRunner.stream` 必须挂载空输入并及时关闭父进程写端，确保读 stdin 的子进程立即 EOF 退出而不挂死。
    func testShellRunnerStreamHandlesNonInteractiveSubprocessAndClosesPipes() async {
        let result = await ShellRunner.stream(
            executable: "/bin/cat",
            arguments: []
        ) { _, _ in }
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertTrue(result.stdout.isEmpty)
    }

    @MainActor
    func testFailedStateWriteRestoresPreviousVaultAndAllowsRetry() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: directory) }
        let store = AppStore(storageDirectory: directory)
        var profile = store.addDistributionProfile(platform: .pgyer)
        profile.pgyerAPIKey = UUID().uuidString
        store.updateDistributionProfile(profile)
        let state = directory.appendingPathComponent("state.json")
        let vault = directory.appendingPathComponent(".secrets.vault")
        let original = try Data(contentsOf: vault)

        // 仅阻断第二次原子写入，以验证已经替换的保险箱能恢复到上一版本。
        try files.removeItem(at: state)
        try files.createDirectory(at: state, withIntermediateDirectories: false)
        profile.pgyerAPIKey = UUID().uuidString
        store.updateDistributionProfile(profile)
        XCTAssertEqual(try Data(contentsOf: vault), original)
        let attributes = try files.attributesOfItem(atPath: vault.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
        try files.removeItem(at: state)
        store.flushPendingPersist()
        XCTAssertNil(try Data(contentsOf: state).range(of: Data(profile.pgyerAPIKey.utf8)))
        XCTAssertEqual(AppStore(storageDirectory: directory).distributionProfiles.first?.pgyerAPIKey, profile.pgyerAPIKey)
    }

    @MainActor
    func testInvalidStateOrVaultIsPreservedUntilRecovery() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppStore(storageDirectory: directory)
        store.persist(immediately: true)
        let state = directory.appendingPathComponent("state.json")
        let vault = directory.appendingPathComponent(".secrets.vault")
        let invalid = Data("invalid".utf8)
        try invalid.write(to: vault)
        AppStore(storageDirectory: directory).persist(immediately: true)
        XCTAssertEqual(try Data(contentsOf: vault), invalid)
        try invalid.write(to: state)
        AppStore(storageDirectory: directory).persist(immediately: true)
        XCTAssertEqual(try Data(contentsOf: state), invalid)
    }

    @MainActor
    func testPersistenceSurvivesMultipleRestartsWithSecretsAndTheme() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ipabuilder-restart-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // 1. 首次启动：添加并保存蒲公英（含 API Key & 密码）、TestFlight、飞书机器人（含加签密钥），并切换夜间主题
        do {
            let store1 = AppStore(inMemoryOnly: false, storageDirectory: tmpDir)
            var pgy = store1.addDistributionProfile(platform: .pgyer)
            pgy.pgyerAPIKey = "pgyer-live-key-abc123"
            pgy.pgyerInstallType = .passwordInstall
            pgy.pgyerPassword = "install-pass-888"
            store1.updateDistributionProfile(pgy)

            var tf = store1.addDistributionProfile(platform: .testFlight)
            tf.ascKeyID = "KEYID9988"
            tf.ascIssuerID = "00000000-1111-2222-3333-444444444444"
            tf.ascP8FilePath = "/tmp/AuthKey_KEYID9988.p8"
            store1.updateDistributionProfile(tf)

            var bot = store1.addBotConfig(platform: .feishu)
            bot.webhookURL = "https://open.feishu.cn/open-apis/bot/v2/hook/test-123"
            bot.signingSecret = "feishu-secret-xyz"
            store1.updateBotConfig(bot)

            store1.themeMode = .dark
        }

        // 验证 state.json 上绝不明文落盘 API Key 与 Secret
        let stateRaw = try String(contentsOf: tmpDir.appendingPathComponent("state.json"), encoding: .utf8)
        XCTAssertFalse(stateRaw.contains("pgyer-live-key-abc123"))
        XCTAssertFalse(stateRaw.contains("install-pass-888"))
        XCTAssertFalse(stateRaw.contains("feishu-secret-xyz"))

        // 2. 模拟第 1 次重启（不做任何编辑直接退出，确保 loadPersistedState 不会因 themeMode.didSet 反向清空磁盘）
        do {
            let store2 = AppStore(inMemoryOnly: false, storageDirectory: tmpDir)
            XCTAssertEqual(store2.themeMode, .dark)
            XCTAssertEqual(store2.distributionProfiles.count, 2)
            XCTAssertEqual(store2.botConfigs.count, 1)
            let pgy = try XCTUnwrap(store2.distributionProfiles.first(where: { $0.platform == .pgyer }))
            XCTAssertEqual(pgy.pgyerAPIKey, "pgyer-live-key-abc123")
            XCTAssertEqual(pgy.pgyerPassword, "install-pass-888")
            XCTAssertTrue(pgy.isConfigured)
            let tf = try XCTUnwrap(store2.distributionProfiles.first(where: { $0.platform == .testFlight }))
            XCTAssertEqual(tf.ascKeyID, "KEYID9988")
            let bot = try XCTUnwrap(store2.botConfigs.first)
            XCTAssertEqual(bot.webhookURL, "https://open.feishu.cn/open-apis/bot/v2/hook/test-123")
            XCTAssertEqual(bot.signingSecret, "feishu-secret-xyz")
        }

        // 3. 模拟第 2 次重启（验证第 1 次空闲启动没有破坏任何配置或加密库）
        do {
            let store3 = AppStore(inMemoryOnly: false, storageDirectory: tmpDir)
            XCTAssertEqual(store3.themeMode, .dark)
            XCTAssertEqual(store3.distributionProfiles.count, 2)
            XCTAssertEqual(store3.botConfigs.count, 1)
            let pgy = try XCTUnwrap(store3.distributionProfiles.first(where: { $0.platform == .pgyer }))
            XCTAssertEqual(pgy.pgyerAPIKey, "pgyer-live-key-abc123")
            let bot = try XCTUnwrap(store3.botConfigs.first)
            XCTAssertEqual(bot.signingSecret, "feishu-secret-xyz")
        }
    }

    @MainActor
    func testEmailNotificationConfigValidationMIMEQRPersistenceAndCloudGating() throws {
        // 1. 多分隔符收件人解析与邮箱合法性校验
        let parsed = EmailNotificationConfig.parseEmailAddresses("qa@demo.com, pm@demo.com；lead@demo.com\nops@demo.com")
        XCTAssertEqual(parsed, ["qa@demo.com", "pm@demo.com", "lead@demo.com", "ops@demo.com"])
        XCTAssertTrue(EmailNotificationConfig.isValidEmail("dev@company.co.uk"))
        XCTAssertFalse(EmailNotificationConfig.isValidEmail("not-an-email"))
        XCTAssertFalse(EmailNotificationConfig.isValidEmail("bad@localhost"))

        // 2. 配置校验与 SMTP URL 构建
        var cfg = EmailNotificationConfig(
            name: "测试发版邮件",
            provider: .outlook,
            smtpHost: EmailProviderPreset.outlook.defaultHost,
            smtpPort: EmailProviderPreset.outlook.defaultPort,
            securityMode: EmailProviderPreset.outlook.defaultSecurity,
            senderAddress: "ci@demo.com",
            smtpPassword: "app-password-123",
            recipients: "qa@demo.com, pm@demo.com",
            ccRecipients: "boss@demo.com"
        )
        XCTAssertTrue(cfg.isConfigured, cfg.configurationWarning ?? "")
        XCTAssertEqual(EmailNotifierService.buildSMTPURL(for: cfg), "smtp://smtp.office365.com:587")

        cfg.securityMode = .sslTLS
        cfg.smtpHost = "smtp.qq.com"
        cfg.smtpPort = 465
        XCTAssertEqual(EmailNotifierService.buildSMTPURL(for: cfg), "smtps://smtp.qq.com:465")

        var badCfg = cfg
        badCfg.recipients = "qa@demo.com, invalid_addr"
        XCTAssertFalse(badCfg.isConfigured)
        XCTAssertTrue(badCfg.configurationWarning?.contains("invalid_addr") ?? false)

        // 3. HTML 邮件卡片 + XSS 转义 + 内嵌二维码 CID + MIME multipart/related 构建
        var ctx = BotMessageContext.sample()
        ctx.changelog = "1. 修复 <script>alert(1)</script> 异常\n2. 优化登录速度"
        let qrPNG = try XCTUnwrap(EmailNotifierService.generateQRCodePNG(for: "https://www.pgyer.com/demo"))
        XCTAssertGreaterThan(qrPNG.count, 100)

        let html = EmailNotifierService.buildHTMLBody(config: cfg, context: ctx, hasInlineQR: true)
        XCTAssertFalse(html.contains("<script>"), "HTML 邮件必须对用户输入做严格转义")
        XCTAssertTrue(html.contains("&lt;script&gt;"))
        XCTAssertTrue(html.contains("cid:install-qr@ipabuilder"))
        XCTAssertTrue(html.contains("https://www.pgyer.com/demo"))

        let mimeData = EmailNotifierService.buildMIMEMessage(config: cfg, context: ctx, qrPNGData: qrPNG)
        let mimeStr = String(decoding: mimeData, as: UTF8.self)
        XCTAssertTrue(mimeStr.contains("Content-Type: multipart/related;"))
        XCTAssertTrue(mimeStr.contains("Content-ID: <install-qr@ipabuilder>"))
        XCTAssertTrue(mimeStr.contains("Subject: =?UTF-8?B?"))
        XCTAssertTrue(mimeStr.contains("Cc: boss@demo.com"))

        // TestFlight 无下载链接时应自动切换为 TestFlight 查收文案
        var tfCtx = ctx
        tfCtx.downloadURL = nil
        let tfHTML = EmailNotifierService.buildHTMLBody(config: cfg, context: tfCtx, hasInlineQR: false)
        XCTAssertTrue(tfHTML.contains("TestFlight"))
        XCTAssertFalse(tfHTML.contains("立即下载 / 安装测试包"))

        // 4. 常见 SMTP 报错中文诊断翻译
        XCTAssertTrue(EmailNotifierService.friendlySMTPError(rawOutput: "535 Login fail", exitCode: 67).contains("授权码"))
        XCTAssertTrue(EmailNotifierService.friendlySMTPError(rawOutput: "SSL connect error", exitCode: 35).contains("465"))
        XCTAssertTrue(EmailNotifierService.friendlySMTPError(rawOutput: "550 Invalid recipient", exitCode: 55).contains("拒收"))

        // 5. 多邮箱复制 + 强依赖云端分发门禁 + 真实磁盘重启加密持久化
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ipabuilder-email-restart-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        do {
            let store1 = AppStore(inMemoryOnly: false, storageDirectory: tmpDir)
            var pgy = store1.addDistributionProfile(platform: .pgyer)
            pgy.pgyerAPIKey = "pgy-key-xyz"
            store1.updateDistributionProfile(pgy)

            var mail1 = store1.addEmailConfig(provider: .qq)
            mail1.senderAddress = "release@demo.com"
            mail1.smtpPassword = "qq-auth-secret-999"
            mail1.recipients = "qa@demo.com"
            store1.updateEmailConfig(mail1)

            let mail2 = store1.duplicateEmailConfig(mail1)
            XCTAssertNotEqual(mail1.id, mail2.id)
            XCTAssertEqual(mail2.smtpPassword, "qq-auth-secret-999")

            var proj = IOSProjectRecord(rootPath: "/tmp/EmailGateApp")
            proj.selectedPackagingType = .development
            proj.selectedDistributionID = nil
            proj.selectedEmailIDs = [mail1.id, mail2.id]
            store1.projects = [proj]
            // 仅本地打包时，邮件通知必须被严格门禁拦截（返回空）
            XCTAssertTrue(store1.effectiveSelectedEmails(for: proj).isEmpty)
            // 绑定云端分发渠道后，两个已配置邮箱均生效
            proj.selectedDistributionID = pgy.id
            XCTAssertEqual(store1.effectiveSelectedEmails(for: proj).count, 2)
        }

        // 验证 state.json 中绝无明文 SMTP 授权码，重启后仍无损解密还原
        let stateRaw = try String(contentsOf: tmpDir.appendingPathComponent("state.json"), encoding: .utf8)
        XCTAssertFalse(stateRaw.contains("qq-auth-secret-999"))

        let store2 = AppStore(inMemoryOnly: false, storageDirectory: tmpDir)
        XCTAssertEqual(store2.emailConfigs.count, 2)
        XCTAssertTrue(store2.emailConfigs.allSatisfy { $0.smtpPassword == "qq-auth-secret-999" && $0.isConfigured })
    }

    @MainActor
    func testBuildLogStoreBatchingCapAndMemoizedFiltering() async {
        let logStore = BuildLogStore()
        for i in 0..<250 {
            let lvl: BuildLogLevel = (i % 50 == 0) ? .error : (i % 25 == 0 ? .warning : .info)
            logStore.enqueueFromBackground(level: lvl, text: "xcodebuild line \(i)")
        }
        // 构建结束强制 flush，确保 0 丢行
        logStore.flushBufferedLines()
        XCTAssertEqual(logStore.lines.count, 250)

        let onlyIssues = logStore.filteredLines(onlyErrorsAndWarnings: true, searchText: "")
        XCTAssertEqual(onlyIssues.count, 10)
        // 再次调用应命中记忆化缓存且结果一致
        let cachedIssues = logStore.filteredLines(onlyErrorsAndWarnings: true, searchText: "")
        XCTAssertEqual(cachedIssues.count, 10)

        let searched = logStore.filteredLines(onlyErrorsAndWarnings: false, searchText: "line 125")
        XCTAssertEqual(searched.count, 1)

        // 超过 4000 行上限自动裁剪保护内存
        for i in 0..<4200 {
            logStore.enqueueFromBackground(level: .info, text: "burst \(i)")
        }
        logStore.flushBufferedLines()
        XCTAssertLessThanOrEqual(logStore.lines.count, BuildLogStore.maxRetainedLines)
    }

    @MainActor
    func testMediaCacheQRAndFileAvailabilityCache() throws {
        let qr1 = MediaCacheService.shared.qrCodeImage(for: "https://example.com/install/v106")
        let qr2 = MediaCacheService.shared.qrCodeImage(for: "https://example.com/install/v106")
        XCTAssertNotNil(qr1)
        XCTAssertTrue(qr1 === qr2, "相同链接的二维码应命中 NSCache 内存缓存，避免重复重建 GPU CIContext")

        let cache = FileAvailabilityCache()
        cache.setKnown(true, forPath: "/tmp/demo_cached.ipa")
        XCTAssertTrue(cache.exists(atPath: "/tmp/demo_cached.ipa"))
        cache.setKnown(false, forPath: "/tmp/demo_cached.ipa")
        XCTAssertFalse(cache.exists(atPath: "/tmp/demo_cached.ipa"))
    }

    @MainActor
    func testAccentPalettePersistenceAndLegacyBackwardCompatibility() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ipabuilder-accent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // 1. 模拟旧版 state.json（无 accentPalette 字段）平滑无损加载，默认深海蓝
        let legacyJSON = #"{"projects":[],"distributionProfiles":[],"botConfigs":[],"emailConfigs":[],"buildHistory":[],"themeMode":"dark"}"#
        try legacyJSON.write(to: tmpDir.appendingPathComponent("state.json"), atomically: true, encoding: .utf8)

        let storeLegacy = AppStore(inMemoryOnly: false, storageDirectory: tmpDir)
        XCTAssertEqual(storeLegacy.themeMode, .dark)
        XCTAssertEqual(storeLegacy.accentPalette, .oceanBlue)

        // 2. 切换强调色并重启验证持久化
        storeLegacy.accentPalette = .auroraPurple
        let storeReloaded = AppStore(inMemoryOnly: false, storageDirectory: tmpDir)
        XCTAssertEqual(storeReloaded.accentPalette, .auroraPurple)
        XCTAssertEqual(storeReloaded.themeMode, .dark)
    }

    @MainActor
    func testSkippingGitWarningCannotBypassBuildBlockers() throws {
        let store = AppStore(inMemoryOnly: true)
        let project = IOSProjectRecord(rootPath: "/tmp/ipabuilder-unscanned")
        store.projects = [project]
        store.requestStartBuild(for: project.id, bypassWarnings: true)
        XCTAssertTrue(store.showReadinessBlockerSheet)
        XCTAssertFalse(store.isBuilding)
    }

    @MainActor
    func testBuildQueueLifecycleAndSigningAssetsCleanup() throws {
        let store = makeDemoShowcaseStore()
        guard let proj = store.projects.first else {
            XCTFail("缺少演示工程")
            return
        }

        // 1. 多任务批量队列入队、移除与清空
        let q1 = store.enqueueBuild(projectID: proj.id, packagingType: .development, autoStart: false)
        let q2 = store.enqueueBuild(projectID: proj.id, packagingType: .adHoc, autoStart: false)
        XCTAssertNotNil(q1)
        XCTAssertNotNil(q2)
        XCTAssertEqual(store.pendingQueueCount, 2)
        if let q1 {
            store.removeQueueItem(id: q1.id)
        }
        XCTAssertEqual(store.pendingQueueCount, 1)
        store.clearPendingQueue()
        XCTAssertEqual(store.pendingQueueCount, 0)

        // 2. 签名与描述文件资产管家：临期/过期分类 + 真实临时文件一键清理（使用隔离 storageDirectory 实测磁盘清理，同时保持 inMemoryOnly 零磁盘语义）
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ipabuilder-profiles-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let expiredFile = tmpDir.appendingPathComponent("expired.mobileprovision").path
        let validFile = tmpDir.appendingPathComponent("valid.mobileprovision").path
        FileManager.default.createFile(atPath: expiredFile, contents: Data("dummy".utf8))
        FileManager.default.createFile(atPath: validFile, contents: Data("dummy".utf8))

        let diskStore = AppStore(storageDirectory: tmpDir)
        diskStore.projects = [proj]
        diskStore.localProvisioningProfiles = [
            ProvisioningProfileInfo(
                uuid: "EXP-1",
                name: "Expired Profile",
                teamID: "TEAM1",
                teamName: "Team 1",
                appIDPattern: "TEAM1.com.demo.app",
                creationDate: Date().addingTimeInterval(-86400 * 400),
                expirationDate: Date().addingTimeInterval(-86400 * 5),
                profileType: .adHoc,
                provisionedDeviceCount: 2,
                filePath: expiredFile
            ),
            ProvisioningProfileInfo(
                uuid: "SOON-1",
                name: "Expiring Soon Profile",
                teamID: "TEAM1",
                teamName: "Team 1",
                appIDPattern: "TEAM1.com.demo.app",
                creationDate: Date().addingTimeInterval(-86400 * 355),
                expirationDate: Date().addingTimeInterval(86400 * 6),
                profileType: .development,
                provisionedDeviceCount: 3,
                filePath: validFile
            )
        ]

        diskStore.projects[0].manualProfileUUID = "EXP-1"
        XCTAssertEqual(diskStore.expiredProvisioningProfiles.count, 1)
        XCTAssertEqual(diskStore.expiringSoonProvisioningProfiles.count, 1)

        let cleaned = diskStore.cleanupExpiredProvisioningProfiles()
        XCTAssertEqual(cleaned, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: expiredFile), "已过期描述文件必须从磁盘移除")
        XCTAssertTrue(FileManager.default.fileExists(atPath: validFile), "有效/临期描述文件绝不能被误删")
        XCTAssertEqual(diskStore.localProvisioningProfiles.count, 1)
        XCTAssertEqual(diskStore.projects[0].manualProfileUUID, "", "清理已过期描述文件后，关联工程中失效的 manualProfileUUID 必须同步清空")
    }

    @MainActor
    func testBackdropStylesCustomImagePersistenceAndOriginalRendering() throws {
        // 1. 验证 4 套内置工作室壁纸在白天/夜间模式均可加载内置 2K 艺术资产或高精度离屏渲染并命中缓存
        for style in [AppBackdropStyle.studioObsidian, .auroraGlass, .oceanSilk, .sunsetMist] {
            for isDark in [false, true] {
                if let assetName = style.bundledAssetName(isDark: isDark) {
                    XCTAssertNotNil(
                        MediaCacheService.shared.bundledStudioImage(named: assetName),
                        "内置 2K 工作室壁纸 \(assetName) 必须完整打包并成功加载"
                    )
                }
                let img1 = OriginalBackdropRenderer.image(style: style, isDark: isDark, accent: .oceanBlue, size: CGSize(width: 320, height: 200))
                let img2 = OriginalBackdropRenderer.image(style: style, isDark: isDark, accent: .oceanBlue, size: CGSize(width: 320, height: 200))
                XCTAssertNotNil(img1, "内置原创背景 \(style.rawValue) 必须渲染成功")
                XCTAssertTrue(img1 === img2, "相同参数的内置背景应命中 NSCache 缓存实现 0% 实时着色开销")
                let sprites = OriginalBackdropRenderer.flowSprites(style: style, isDark: isDark, accent: .oceanBlue)
                XCTAssertNotNil(sprites.primaryOrb)
                XCTAssertNotNil(sprites.secondaryOrb)
                XCTAssertNotNil(sprites.silkWave)
            }
        }
        // 验证内置 3D 光学玻璃主视觉插画资产完整打包
        XCTAssertNotNil(MediaCacheService.shared.bundledStudioImage(named: "HeroStudioCube"), "HeroStudioCube 3D 主视觉必须打包进 Assets.xcassets")
        XCTAssertNotNil(MediaCacheService.shared.bundledStudioImage(named: "HeroIPAPrism"), "HeroIPAPrism 3D 主视觉必须打包进 Assets.xcassets")

        // 2. 验证旧版 state.json 向后兼容（默认启用「曜石暖瓷」+「通透轻纱」默认毛玻璃）及自定义背景图拷贝持久化与恢复默认
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ipabuilder-backdrop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let legacyJSON = #"{"projects":[],"distributionProfiles":[],"botConfigs":[],"emailConfigs":[],"buildHistory":[],"themeMode":"system"}"#
        try legacyJSON.write(to: tmpDir.appendingPathComponent("state.json"), atomically: true, encoding: .utf8)

        let store1 = AppStore(inMemoryOnly: false, storageDirectory: tmpDir)
        XCTAssertEqual(store1.backdropStyle, .studioObsidian)
        XCTAssertEqual(store1.glassIntensity, .airy)
        XCTAssertNil(store1.customBackdropPath)

        // 生成一张真实 PNG 测试图并设置为自定义背景
        let samplePNG = tmpDir.appendingPathComponent("user_wall.png")
        if let art = OriginalBackdropRenderer.image(style: .sunsetMist, isDark: true, accent: .amberGold, size: CGSize(width: 160, height: 100)),
           let tiff = art.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let pngData = rep.representation(using: .png, properties: [:]) {
            try pngData.write(to: samplePNG)
        }
        XCTAssertTrue(store1.setCustomBackdrop(from: samplePNG.path))
        store1.glassIntensity = .airy
        XCTAssertEqual(store1.backdropStyle, .customImage)
        XCTAssertNotNil(store1.customBackdropPath)
        XCTAssertNotEqual(store1.customBackdropPath, samplePNG.path, "应拷贝至软件专属存储目录防止原图被删失效")

        // 删除原始临时图后重启，软件专属副本仍完整可用
        try? FileManager.default.removeItem(at: samplePNG)
        let store2 = AppStore(inMemoryOnly: false, storageDirectory: tmpDir)
        XCTAssertEqual(store2.backdropStyle, .customImage)
        XCTAssertEqual(store2.glassIntensity, .airy)
        XCTAssertNotNil(store2.customBackdropPath.flatMap { MediaCacheService.shared.customBackdropImage(atPath: $0) })

        // 验证「恢复默认」原子重置全部外观字段并持久化
        store2.themeMode = .dark
        store2.accentPalette = .crimsonRose
        store2.backdropStyle = .sunsetMist
        store2.glassIntensity = .frosted
        store2.animateBackdrop = false
        XCTAssertTrue(store2.hasCustomAppearanceSettings)

        store2.resetAppearanceToDefault()
        XCTAssertFalse(store2.hasCustomAppearanceSettings)
        XCTAssertEqual(store2.themeMode, .system)
        XCTAssertEqual(store2.accentPalette, .oceanBlue)
        XCTAssertEqual(store2.backdropStyle, .studioObsidian)
        XCTAssertEqual(store2.glassIntensity, .airy)
        XCTAssertTrue(store2.animateBackdrop)
        XCTAssertNil(store2.customBackdropPath)

        let store3 = AppStore(inMemoryOnly: false, storageDirectory: tmpDir)
        XCTAssertEqual(store3.themeMode, .system)
        XCTAssertEqual(store3.accentPalette, .oceanBlue)
        XCTAssertEqual(store3.backdropStyle, .studioObsidian)
        XCTAssertTrue(store3.animateBackdrop)
        XCTAssertNil(store3.customBackdropPath)
    }

    @MainActor
    func testSettingsCustomBackdropPortraitImageDoesNotBlockActionButtons() throws {
        // 真实复现并回归验证：导入 600×1200 竖屏大图作为自定义背景后：
        // 1) BackdropThumbnailView 严格受限于 52pt 高度且完全不参与命中测试，绝不向上溢出遮挡「移除图片 / 更换背景图」按钮；
        // 2) 更换第二张背景图与移除图片均可原子生效并正确持久化。
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ipabuilder-hit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        func writeSolidPNG(to url: URL, width: Int, height: Int, color: NSColor) throws {
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: width,
                pixelsHigh: height,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
            XCTAssertNotNil(rep)
            if let rep, let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = ctx
                color.setFill()
                NSRect(x: 0, y: 0, width: width, height: height).fill()
                NSGraphicsContext.restoreGraphicsState()
                if let png = rep.representation(using: .png, properties: [:]) {
                    try png.write(to: url)
                }
            }
        }

        let portraitURL1 = tmpDir.appendingPathComponent("portrait_wall_1.png")
        let portraitURL2 = tmpDir.appendingPathComponent("portrait_wall_2.png")
        try writeSolidPNG(to: portraitURL1, width: 600, height: 1200, color: .systemIndigo)
        try writeSolidPNG(to: portraitURL2, width: 600, height: 1200, color: .systemTeal)

        let store = AppStore(inMemoryOnly: false, storageDirectory: tmpDir)
        XCTAssertTrue(store.setCustomBackdrop(from: portraitURL1.path))
        XCTAssertEqual(store.backdropStyle, .customImage)
        let firstStoredPath = try XCTUnwrap(store.customBackdropPath)

        // 验证 1：竖图缩略图在 180×52 卡片内绝不被 1:2 比例撑高到 360pt，且不会在上方区域劫持命中
        var measuredThumbSize: CGSize = .zero
        let probeView = VStack(spacing: 0) {
            Color.clear.frame(width: 180, height: 40)
            BackdropThumbnailView(
                style: .customImage,
                accentPalette: .oceanBlue,
                customImagePath: firstStoredPath
            )
            .frame(width: 180, height: 52)
            .background(
                GeometryReader { geo in
                    Color.clear.onAppear { measuredThumbSize = geo.size }
                }
            )
        }
        let thumbHost = NSHostingView(rootView: probeView)
        thumbHost.frame = NSRect(x: 0, y: 0, width: 180, height: 92)
        thumbHost.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.06))
        XCTAssertEqual(measuredThumbSize.height, 52, accuracy: 1.0, "竖图缩略图布局高度必须严格锁定在 52pt，绝不可向上下溢出")
        XCTAssertEqual(measuredThumbSize.width, 180, accuracy: 1.0)

        // 验证 2：在完整 SettingsView 中渲染含竖图自定义壁纸界面不崩溃且不撑爆高度
        let settingsHost = NSHostingView(rootView: SettingsView(store: store))
        settingsHost.frame = NSRect(x: 0, y: 0, width: 1080, height: 820)
        settingsHost.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(settingsHost.bounds.width, 1000)

        // 验证 3：「更换背景图」能够无缝替换为新图片并清理旧副本
        XCTAssertTrue(store.setCustomBackdrop(from: portraitURL2.path))
        let secondStoredPath = try XCTUnwrap(store.customBackdropPath)
        XCTAssertNotEqual(secondStoredPath, firstStoredPath)
        XCTAssertFalse(FileManager.default.fileExists(atPath: firstStoredPath), "更换背景图后应自动清理旧壁纸副本")
        XCTAssertTrue(FileManager.default.fileExists(atPath: secondStoredPath))
        XCTAssertEqual(store.backdropStyle, .customImage)

        // 验证 4：「移除图片」能够彻底删除沙盒壁纸副本并恢复默认「曜石暖瓷」
        store.clearCustomBackdrop()
        XCTAssertNil(store.customBackdropPath)
        XCTAssertEqual(store.backdropStyle, .studioObsidian)
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondStoredPath))
    }

    @MainActor
    func testV110StudioCraftIconsAndSkeletonsRenderWithoutCrashing() {
        let showcase = VStack(spacing: 12) {
            HStack(spacing: 8) {
                ForEach(WorkspaceTab.allCases) { tab in
                    StudioModuleIcon(tab: tab, size: 24, isSelected: tab == .build)
                }
            }
            HStack(spacing: 8) {
                ForEach(PackagingType.allCases) { type in
                    StudioPackagingBadge(type: type, size: 30, isSelected: type == .development, isAvailable: type != .enterprise)
                }
            }
            HStack(spacing: 8) {
                ForEach(BuildStage.allCases) { stage in
                    StudioPipelineMedallion(stage: stage, state: stage == .prepare ? .completed : (stage == .archive ? .active : .pending))
                }
            }
            HStack(spacing: 12) {
                WelcomeHeroArtwork()
                IPADropZoneArtwork(isTargeted: true)
                SigningAssetHeroArtwork()
                ArchiveVaultHeroArtwork()
            }
            ProjectScanSkeletonView(projectPath: "/Users/dev/DemoApp")
            IPAInspectSkeletonView()
        }
        .padding()

        let host = NSHostingView(rootView: showcase)
        host.frame = NSRect(x: 0, y: 0, width: 960, height: 820)
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(host.bounds.width, 900)
    }

    @MainActor
    func testBundledGoogleFontsRegistrationAndCascadeTypography() {
        // 验证 3 套 SIL OFL 1.1 Google Variable Fonts 均打包入主 Bundle 并成功通过 CoreText 注册生效
        let registeredCount = AppTypography.registerBundledFonts()
        XCTAssertEqual(registeredCount, 3, "Plus Jakarta Sans / Inter / JetBrains Mono 三套可变字体必须全部注册成功")

        let displayFont = AppTypography.nsFont(role: .display, size: 22, weight: .bold)
        let uiFont = AppTypography.nsFont(role: .ui, size: 13, weight: .medium)
        let monoFont = AppTypography.nsFont(role: .mono, size: 12, weight: .regular)

        XCTAssertEqual(displayFont.familyName, "Plus Jakarta Sans")
        XCTAssertEqual(uiFont.familyName, "Inter")
        XCTAssertEqual(monoFont.familyName, "JetBrains Mono")

        // 验证同参数二次调用命中 O(1) 缓存且保留 PingFang SC 中文级联列表
        let uiFontCached = AppTypography.nsFont(role: .ui, size: 13, weight: .medium)
        XCTAssertTrue(uiFont === uiFontCached)
        let cascade = uiFont.fontDescriptor.object(forKey: .cascadeList) as? [NSFontDescriptor]
        XCTAssertEqual(cascade?.first?.postscriptName, "PingFangSC-Medium")

        // SIL OFL 1.1 第 2 条合规性强制门禁：验证随 .app 二进制产物一并分发完整版权声明与 OFL 1.1 全文
        let licenseURL = Bundle.main.url(forResource: "OFL-LICENSES", withExtension: "txt")
            ?? Bundle.main.url(forResource: "OFL-LICENSES", withExtension: "txt", subdirectory: "Fonts")
        XCTAssertNotNil(licenseURL, "App Bundle 内必须随字体文件一并包含 OFL-LICENSES.txt（满足 SIL OFL 1.1 Condition 2）")
        if let licenseURL, let text = try? String(contentsOf: licenseURL, encoding: .utf8) {
            XCTAssertTrue(text.contains("SIL OPEN FONT LICENSE Version 1.1"))
            XCTAssertTrue(text.contains("The Plus Jakarta Sans Project Authors"))
            XCTAssertTrue(text.contains("The Inter Project Authors"))
            XCTAssertTrue(text.contains("The JetBrains Mono Project Authors"))
        }
    }

    @MainActor
    func testURLBuildRejectsAmbiguousProjectsAndUnknownPresets() throws {
        let store = makeDemoShowcaseStore()
        let original = try XCTUnwrap(store.projects.first)
        var copy = original
        copy.id = UUID()
        store.projects.append(copy)
        var launches = 0
        store.buildRequestInterceptor = { _ in launches += 1; return true }
        store.handleIncomingURL(try XCTUnwrap(URL(string: "ipabuilder://build?project=CloudNotes")))
        store.handleIncomingURL(try XCTUnwrap(URL(string: "ipabuilder://build?project=\(original.id.uuidString)&preset=missing")))
        XCTAssertEqual(launches, 0)
        XCTAssertFalse(store.isBuildLaunchBusy)
    }

    @MainActor
    func testQueuedToolchainChangeRequiresSuccessfulRefreshEvenWithSameScheme() async throws {
        let store = makeDemoShowcaseStore()
        var project = try XCTUnwrap(store.projects.first)
        project.lastScan?.activeScheme = project.selectedScheme
        project.lastScan?.activeConfiguration = project.selectedConfiguration
        project.lastScan?.gitInfo.isGitRepo = false
        project.presets[0].customXcodeDeveloperDir = "/tmp/test-toolchain"
        store.projects = [project]
        store.buildContextRefreshLoader = { _, _, _ in nil }
        var launches = 0
        store.buildRequestInterceptor = { _ in launches += 1; return true }
        XCTAssertNotNil(store.enqueuePreset(project.presets[0], for: project.id))
        store.dequeueAndStartNextBuildIfNeeded()
        for _ in 0..<100 where store.isBuildLaunchBusy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.buildQueue.first?.status, .failed)
        XCTAssertTrue(store.buildQueue.first?.note.contains("工具链") == true)
        XCTAssertEqual(store.projects.first, project)
        XCTAssertEqual(launches, 0)
    }

    @MainActor
    func testPresetLaunchWaitsForFailedContextAndNeverUsesOldSigning() async throws {
        let store = makeDemoShowcaseStore()
        var preset = try XCTUnwrap(store.projects[0].presets.first)
        preset.scheme = "NewScheme"
        store.projects[0].presets = [preset]
        store.buildContextRefreshLoader = { _, _, _ in nil }
        var launches = 0
        store.buildRequestInterceptor = { _ in launches += 1; return true }
        store.applyPreset(preset, for: store.projects[0].id, startAfterRefresh: true)
        XCTAssertTrue(store.isBuildLaunchBusy)
        for _ in 0..<100 where store.isBuildLaunchBusy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(store.isBuildLaunchBusy)
        XCTAssertEqual(launches, 0)
        XCTAssertEqual(store.projects[0].selectedScheme, store.projects[0].lastScan?.activeScheme)
    }

    @MainActor
    func testGitConfirmationRejectsChangedDeliveryAndStaleDialogs() throws {
        let store = makeDemoShowcaseStore()
        let project = try XCTUnwrap(store.projects.first)
        let status = GitWorkingTreeStatus(isGitRepo: true, currentBranch: "main", hasUncommittedChanges: true)
        let context = PreBuildGitAlertContext(originalProject: project, projectID: project.id,
                                              projectName: project.displayTitle, rootPath: project.rootPath, status: status)
        var newer = context
        newer.id = UUID()
        store.pendingPreBuildGitAlert = newer
        XCTAssertFalse(store.startSilentBuildIfGreenLight(for: project.id))
        store.confirmGitBuild(context, reviewed: status)
        XCTAssertEqual(store.pendingPreBuildGitAlert, newer)
        store.projects[0].selectedDistributionID = nil
        store.confirmGitBuild(newer, reviewed: status)
        XCTAssertNil(store.pendingPreBuildGitAlert)
        XCTAssertFalse(store.isBuildLaunchBusy)
    }

    @MainActor
    func testConflictConfirmationRejectsChangedSelectionAndPreservesRetry() throws {
        let store = makeDemoShowcaseStore()
        let project = try XCTUnwrap(store.projects.first)
        let scan = try XCTUnwrap(project.lastScan)
        let context = ASCBuildConflictAlertContext(
            projectID: project.id, projectName: project.displayTitle, bundleID: scan.bundleIdentifier,
            localVersion: scan.marketingVersion, localBuildNumber: 108, remoteLatestBuildNumber: 109,
            retry: .clean, originalProject: project
        )
        var launches: [BuildRequest] = []
        store.buildRequestInterceptor = { launches.append($0); return true }
        store.pendingASCBuildConflictAlert = context
        store.projects[0].postBuildScript = "exit 1"
        XCTAssertFalse(store.projects[0].matchesBuildSelection(project))
        store.resolveASCBuildConflictAndStart(context, increment: false)
        XCTAssertTrue(launches.isEmpty)
        store.projects = [project]
        store.pendingASCBuildConflictAlert = context
        store.resolveASCBuildConflictAndStart(context, increment: false)
        store.resolveASCBuildConflictAndStart(context, increment: false)
        XCTAssertEqual(launches.count, 1)
        XCTAssertEqual(launches.first?.cleanBeforeBuild, true)
        XCTAssertEqual(store.projects.first?.cleanBeforeBuild, project.cleanBeforeBuild)
    }

    @MainActor
    func testEnqueueWhileIdleRequiresExplicitStart() throws {
        let store = makeDemoShowcaseStore()
        let project = try XCTUnwrap(store.projects.first)
        var launches = 0
        store.buildRequestInterceptor = { _ in launches += 1; return true }
        let item = try XCTUnwrap(store.enqueueBuild(projectID: project.id))
        XCTAssertEqual(store.buildQueue.first?.id, item.id)
        XCTAssertEqual(store.buildQueue.first?.status, .queued)
        XCTAssertEqual(launches, 0)
    }

    @MainActor
    func testRetryReusesWrittenBuildOnlyForMatchingSource() throws {
        let store = makeDemoShowcaseStore()
        var project = try XCTUnwrap(store.projects.first)
        let scan = try XCTUnwrap(project.lastScan)
        project.buildIncrementStrategy = .writeToSource
        var record = try XCTUnwrap(store.latestBuildRecord)
        record.version = scan.marketingVersion
        record.buildNumber = scan.buildNumber
        record.gitBranch = scan.gitInfo.currentBranch
        record.didWriteBuild = true
        record.status = .failed
        record.ipaPath = nil
        store.buildHistory = [record]
        XCTAssertEqual(store.effectiveIncrement(for: project), .none)
        store.buildHistory[0].gitBranch = "another-branch"
        XCTAssertEqual(store.effectiveIncrement(for: project), .writeToSource)
        store.buildHistory = [record]
        store.buildHistory[0].didWriteBuild = nil
        XCTAssertEqual(store.effectiveIncrement(for: project), .writeToSource)
    }

    @MainActor
    func testTestFlightSubmissionCanNotifyWithoutOfferingInstallation() throws {
        let store = makeDemoShowcaseStore()
        var record = try XCTUnwrap(store.latestBuildRecord)
        record.packagingType = .testFlight
        var outcome = DistributionOutcome(profileName: "测试", platform: .testFlight, succeeded: true, message: "已提交")
        for link in [nil, "https://appstoreconnect.apple.com"] {
            outcome.downloadURL = link
            record.distributionOutcomes = [outcome]
            store.buildHistory = [record]
            XCTAssertNil(record.primaryDownloadURL)
            XCTAssertNotNil(store.notificationResendPlan(for: record))
        }
        var message = BotMessageContext.sample()
        message.packType = PackagingType.testFlight.title
        message.downloadURL = nil
        XCTAssertTrue(message.render("{downloadUrl}").contains("已提交至 TestFlight"))
        outcome.succeeded = false
        record.distributionOutcomes = [outcome]
        store.buildHistory = [record]
        XCTAssertNil(store.notificationResendPlan(for: record))
        outcome.platform = .customHTTP
        outcome.succeeded = true
        outcome.downloadURL = nil
        XCTAssertFalse(outcome.supportsNotification)
    }

    @MainActor
    func testResendNeverExpandsToUnselectedDestinations() throws {
        let store = makeDemoShowcaseStore()
        let record = try XCTUnwrap(store.latestBuildRecord)
        store.buildHistory = [record]
        let plan = try XCTUnwrap(store.notificationResendPlan(for: record))
        XCTAssertEqual(plan.bots.map(\.id), store.projects[0].selectedBotIDs)
        XCTAssertFalse(plan.summary.contains("https://"))
        let bot = try XCTUnwrap(plan.bots.first)
        let index = try XCTUnwrap(store.botConfigs.firstIndex(where: { $0.id == bot.id }))
        store.botConfigs[index].isEnabled = false
        XCTAssertNotEqual(store.notificationResendPlan(for: record), plan)
        store.botConfigs[index] = bot
        store.projects[0].selectedBotIDs = []
        store.projects[0].selectedEmailIDs = []
        XCTAssertNil(store.notificationResendPlan(for: record))
        store.projects = []
        XCTAssertNil(store.notificationResendPlan(for: record))
    }

    @MainActor
    func testQueuedPresetsRejectReplacementAndDeletionWithoutChangingProject() throws {
        let store = makeDemoShowcaseStore()
        let project = try XCTUnwrap(store.projects.first)
        let preset = try XCTUnwrap(project.presets.first)
        XCTAssertNotNil(store.enqueuePreset(preset, for: project.id, autoStart: false))
        store.projects[0].presets[0].scheme = "Changed"
        XCTAssertNil(store.enqueuePreset(preset, for: project.id, autoStart: false))
        store.dequeueAndStartNextBuildIfNeeded()
        XCTAssertEqual(store.buildQueue.first?.status, .failed)
        XCTAssertEqual(store.projects[0].selectedScheme, project.selectedScheme)
        store.projects[0].presets = project.presets
        XCTAssertNotNil(store.enqueuePreset(preset, for: project.id, autoStart: false))
        store.deletePreset(id: preset.id, for: project.id)
        store.dequeueAndStartNextBuildIfNeeded()
        XCTAssertEqual(store.buildQueue.last?.status, .failed)
        XCTAssertNil(store.activeQueueItemID)
        XCTAssertFalse(store.isBuilding)
    }

    @MainActor
    func testRound1QueuePresetFidelityProjectRemovalCleanupAndBackdropDownscaling() throws {
        let store = makeDemoShowcaseStore()
        let proj = try XCTUnwrap(store.projects.first)
        let preset = try XCTUnwrap(proj.presets.first)

        // 1. 验证快捷方案入队完整携带 presetID 与 presetName
        let queued = store.enqueuePreset(preset, for: proj.id, autoStart: false)
        XCTAssertEqual(queued?.presetID, preset.id)
        XCTAssertEqual(queued?.presetName, preset.name)
        XCTAssertEqual(store.pendingQueueCount, 1)

        // 2. 验证移除工程时自动清理其排队中的构建任务，绝不残留孤立队列项
        store.removeProject(id: proj.id)
        XCTAssertEqual(store.pendingQueueCount, 0)
        XCTAssertTrue(store.buildQueue.isEmpty)

        // 3. 验证超大自定义壁纸（2400×3600）经线程安全 NSBitmapImageRep 精准降采样至 <= 1920px
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ipabuilder-r1-img-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let bigURL = tmpDir.appendingPathComponent("huge_4k.png")
        if let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2400, pixelsHigh: 3600,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            NSColor.systemBlue.setFill()
            NSRect(x: 0, y: 0, width: 2400, height: 3600).fill()
            NSGraphicsContext.restoreGraphicsState()
            if let png = rep.representation(using: .png, properties: [:]) {
                try png.write(to: bigURL)
            }
        }
        let downscaled = MediaCacheService.shared.customBackdropImage(atPath: bigURL.path, maxDimension: 1920)
        XCTAssertNotNil(downscaled)
        if let downscaled {
            XCTAssertLessThanOrEqual(max(downscaled.size.width, downscaled.size.height), 1920.5)
            XCTAssertEqual(downscaled.size.width, 1280, accuracy: 2.0)
            XCTAssertEqual(downscaled.size.height, 1920, accuracy: 2.0)
        }
        MediaCacheService.shared.invalidateCustomBackdrop(atPath: bigURL.path)
    }

    // MARK: - v1.0.7 核心能力单元测试（编译诊断/耗时、IPA 深度重签、dSYM 崩溃符号化、App Store 提审审计）

    func testBuildDiagnosticServiceStructuredRulesAndSourceLineExtraction() {
        let logText = """
        /Users/dev/App/Sources/OrderViewController.swift:142:21: error: value of type 'Order' has no member 'legacyID'
        Sandbox: rsync.samba(9912) deny(1) file-read-data /Users/dev/App/Pods/Manifest.lock
        ITMS-90189: Redundant Binary Upload. You've already uploaded a build with build number '42' for version number '2.4.0'.
        """
        let items = BuildDiagnosticService.analyze(
            errorSummary: "xcodebuild archive failed",
            logText: logText,
            failedStage: .archive
        )

        XCTAssertGreaterThanOrEqual(items.count, 3)
        let compiler = items.first(where: { $0.category == .compiler })
        XCTAssertEqual(compiler?.sourceFilePath, "/Users/dev/App/Sources/OrderViewController.swift")
        XCTAssertEqual(compiler?.sourceLine, 142)
        XCTAssertEqual(compiler?.sourceLocationLabel, "OrderViewController.swift:142")

        XCTAssertTrue(items.contains(where: { $0.category == .sandbox }))
        let dist = items.first(where: { $0.category == .distribution })
        XCTAssertEqual(dist?.suggestIncrementBuildRetry, true)

        let parsedUUIDs = BuildDiagnosticService.parseDwarfdumpUUIDs(from: """
        UUID: A1B2C3D4-E5F6-4789-ABCD-0123456789AB (arm64) /tmp/Demo.app.dSYM/Contents/Resources/DWARF/Demo
        """)
        XCTAssertEqual(parsedUUIDs, ["A1B2C3D4-E5F6-4789-ABCD-0123456789AB"])
    }

    func testBuildRecordBackwardCompatibilityWithV107Fields() throws {
        let legacyJSON = """
        {
          "projectID": "11111111-2222-3333-4444-555555555555",
          "projectName": "LegacyApp",
          "version": "1.0.0",
          "buildNumber": "5",
          "status": "succeeded"
        }
        """
        let decoded = try JSONDecoder().decode(BuildRecord.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.projectName, "LegacyApp")
        XCTAssertTrue(decoded.stageTimings.isEmpty)
        XCTAssertTrue(decoded.diagnostics.isEmpty)
        XCTAssertTrue(decoded.dsymUUIDs.isEmpty)
    }

    func testIPAResignServiceCertificateSHA1MatchingAndBundleIDPattern() {
        let fakeCertDER = Data([0x30, 0x82, 0x01, 0x0A, 0x02, 0x82, 0x01, 0x01])
        let plist: [String: Any] = [
            "DeveloperCertificates": [fakeCertDER]
        ]
        let sha1s = IPAResignService.extractCertificateSHA1s(from: plist)
        XCTAssertEqual(sha1s.count, 1)
        XCTAssertEqual(sha1s.first?.count, 40)

        XCTAssertEqual(IPAResignService.extractExactBundleID(fromAppIDPattern: "TEAM123456.com.demo.app"), "com.demo.app")
        XCTAssertNil(IPAResignService.extractExactBundleID(fromAppIDPattern: "TEAM123456.*"))
        XCTAssertNil(IPAResignService.extractExactBundleID(fromAppIDPattern: "TEAM123456.com.demo.*"))
    }

    func testCrashSymbolicatorParsesIPSJSONLegacyCrashAndManualAddresses() async {
        // 1. iOS 15+ .ips JSON 格式解析
        let ipsSample = """
        {"app_name":"CloudNotes","app_version":"2.4.0","bundleID":"com.cloudnotes.ios","os_version":"iPhone OS 18.2"}
        {
          "procName": "CloudNotes",
          "osVersion": { "train": "iOS 18.2" },
          "exception": { "type": "EXC_BAD_ACCESS", "signal": "SIGSEGV" },
          "faultingThread": 0,
          "usedImages": [
            { "name": "CloudNotes", "uuid": "a1b2c3d4e5f64789abcd0123456789ab", "arch": "arm64", "base": 4294967296, "source": "P" },
            { "name": "UIKitCore", "uuid": "11112222333344445555666677778888", "arch": "arm64", "base": 6442450944, "source": "S" }
          ],
          "threads": [
            {
              "frames": [
                { "imageIndex": 0, "imageOffset": 4096 },
                { "imageIndex": 1, "imageOffset": 8192, "symbol": "-[UIApplication sendAction:to:from:forEvent:]" }
              ]
            }
          ]
        }
        """
        let ips = CrashSymbolicatorService.parseCrashLog(ipsSample)
        XCTAssertNotNil(ips)
        XCTAssertEqual(ips?.format, .ipsJSON)
        XCTAssertEqual(ips?.processName, "CloudNotes")
        XCTAssertEqual(ips?.mainImage?.uuid, "A1B2C3D4-E5F6-4789-ABCD-0123456789AB")
        XCTAssertEqual(ips?.frames.count, 2)
        XCTAssertEqual(ips?.frames.first?.isAppFrame, true)
        XCTAssertEqual(ips?.frames.first?.address, "0x100001000")

        // 2. 传统 .crash 文本格式解析
        let legacySample = """
        Process:             CloudNotes [8821]
        Identifier:          com.cloudnotes.ios
        Version:             2.4.0 (205)
        Code Type:           ARM-64 (Native)
        OS Version:          iOS 17.6
        Exception Type:      EXC_CRASH (SIGABRT)

        Thread 0 Crashed:
        0   CloudNotes           0x0000000100004120 0x100000000 + 16672
        1   libsystem_c.dylib    0x0000000190001000 0x190000000 + 4096

        Binary Images:
        0x100000000 - 0x100400000 CloudNotes arm64 <a1b2c3d4e5f64789abcd0123456789ab> /var/containers/CloudNotes.app/CloudNotes
        """
        let legacy = CrashSymbolicatorService.parseCrashLog(legacySample)
        XCTAssertNotNil(legacy)
        XCTAssertEqual(legacy?.format, .legacyCrash)
        XCTAssertEqual(legacy?.mainImage?.uuid, "A1B2C3D4-E5F6-4789-ABCD-0123456789AB")
        XCTAssertEqual(legacy?.frames.first?.isAppFrame, true)

        // 3. 手动堆栈地址构造
        let manual = CrashSymbolicatorService.makeManualCrashLog(
            addressesText: "0x100004120\n0x100004880",
            loadAddress: "0x100000000",
            arch: "arm64"
        )
        XCTAssertEqual(manual?.frames.count, 2)
        XCTAssertEqual(manual?.frames[0].offset, 0x4120)

        // 4. 产物库 UUID 自动匹配测试
        let tmpDSYM = FileManager.default.temporaryDirectory.appendingPathComponent("test-\(UUID().uuidString).dSYM.zip")
        FileManager.default.createFile(atPath: tmpDSYM.path, contents: Data("zip".utf8))
        defer { try? FileManager.default.removeItem(at: tmpDSYM) }

        let rec = BuildRecord(
            projectID: UUID(),
            projectName: "CloudNotes",
            bundleIdentifier: "com.cloudnotes.ios",
            scheme: "CloudNotes",
            configuration: "Release",
            packagingType: .adHoc,
            version: "2.4.0",
            buildNumber: "205",
            gitBranch: "main",
            changelog: "",
            startedAt: Date(),
            finishedAt: Date(),
            status: .succeeded,
            dsymZipPath: tmpDSYM.path,
            dsymUUIDs: ["A1B2C3D4-E5F6-4789-ABCD-0123456789AB"]
        )
        let match = await CrashSymbolicatorService.findMatchingDSYM(
            for: "a1b2c3d4e5f64789abcd0123456789ab",
            in: [rec]
        )
        XCTAssertEqual(match?.recordID, rec.id)
        XCTAssertEqual(match?.dsymPath, tmpDSYM.path)
    }

    func testIPAInspectorAppStoreAuditRulesDetectBlockersWarningsAndPasses() {
        let findings = IPAInspectorService.evaluateAppStoreAudit(
            infoPlist: [
                "NSCameraUsageDescription": "ok", // 过短 -> blocker
                "NSAppTransportSecurity": ["NSAllowsArbitraryLoads": true] // warning
            ],
            architectures: ["arm64", "x86_64"], // 模拟器切片 -> blocker
            hasPrivacyManifest: false, // warning
            profileExpirationDate: Date().addingTimeInterval(-3600), // 过期 -> blocker
            iconHasAlphaChannel: true, // ITMS-90717 -> blocker
            allSizeSegments: [
                IPASizeSegment(name: "intro_video.mp4", category: "媒体资源", bytes: 20 * 1024 * 1024, ratio: 0.4)
            ]
        )

        let keys = Set(findings.map(\.ruleKey))
        XCTAssertTrue(keys.contains("arch-sim"))
        XCTAssertTrue(keys.contains("privacy-manifest"))
        XCTAssertTrue(keys.contains("export-compliance"))
        XCTAssertTrue(keys.contains("usage-desc"))
        XCTAssertTrue(keys.contains("ats-arbitrary"))
        XCTAssertTrue(keys.contains("icon-alpha"))
        XCTAssertTrue(keys.contains("profile-exp"))
        XCTAssertTrue(keys.contains("huge-asset"))
        XCTAssertEqual(findings.first?.severity, .blocker, "阻断项应排在最前面")
    }

    func testZeroSubprocessMobileProvisionExtractionAndDynamicAccentContrast() {
        // 1. 验证纯 Swift 零子进程 CMS XML 切片提取
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>UUID</key>
            <string>AABBCCDD-1122-3344-5566-77889900AABB</string>
            <key>Name</key>
            <string>FastParse AdHoc</string>
            <key>TeamIdentifier</key>
            <array><string>TEAM998877</string></array>
        </dict>
        </plist>
        """
        var cmsEnvelope = Data([0x30, 0x82, 0x05, 0x01, 0x06, 0x09, 0x2A, 0x86])
        cmsEnvelope.append(Data(xml.utf8))
        cmsEnvelope.append(Data([0xA0, 0x82, 0x01, 0xFF, 0x00, 0xDE, 0xAD]))

        let dict = ProjectScanner.extractEmbeddedPlistDictionary(fromMobileProvisionData: cmsEnvelope)
        XCTAssertEqual(dict?["UUID"] as? String, "AABBCCDD-1122-3344-5566-77889900AABB")
        XCTAssertEqual(dict?["Name"] as? String, "FastParse AdHoc")

        // 2. 验证 5 套动态强调色双态明度分离（夜间前景高光亮度必须显著高于白天，杜绝深海/暗色玻璃融色看不清）
        for palette in AppAccentPalette.allCases {
            let lightL = AppAccentPalette.relativeLuminance(
                r: palette.lightComponents.r,
                g: palette.lightComponents.g,
                b: palette.lightComponents.b
            )
            let darkFgL = AppAccentPalette.relativeLuminance(
                r: palette.darkForegroundComponents.r,
                g: palette.darkForegroundComponents.g,
                b: palette.darkForegroundComponents.b
            )
            XCTAssertLessThan(lightL, 0.30, "\(palette.title) 白天强调色应足够沉稳以保证浅色背景高对比")
            XCTAssertGreaterThan(darkFgL, 0.35, "\(palette.title) 夜间前景高光色应足够通透明亮，避免与暗色毛玻璃重叠")
            XCTAssertGreaterThan(darkFgL - lightL, 0.18, "\(palette.title) 明暗双态应具备明显光学亮度分离")
        }
    }

    // MARK: - v1.0.7 多平台 dSYM 符号表上传系统测试

    @MainActor
    func testDSYMUploadConfigValidationKeychainAndDecoupledSelection() async throws {
        // 1. Bugly OpenAPI 与 JAR 双模式校验（必须绑定目标 Bundle ID）
        var bugly = DSYMUploadConfig(name: "Bugly · AppA", platform: .bugly)
        XCTAssertFalse(bugly.isConfigured)
        bugly.buglyAppID = "900012345"
        bugly.buglyAppKey = "secret-bugly-key"
        // 未绑定 Bundle ID 时必须阻止就绪，杜绝跨应用误传
        XCTAssertFalse(bugly.isConfigured)
        XCTAssertNotNil(bugly.configurationWarning)
        bugly.boundBundleID = "com.example.appa"
        XCTAssertTrue(bugly.isConfigured)
        bugly.buglyUploadMode = .officialJar
        XCTAssertNotNil(bugly.configurationWarning)
        let tempJar = FileManager.default.temporaryDirectory.appendingPathComponent("test-bugly-\(UUID().uuidString).jar")
        try Data([0x50, 0x4B]).write(to: tempJar)
        defer { try? FileManager.default.removeItem(at: tempJar) }
        bugly.buglyJarPath = tempJar.path
        XCTAssertTrue(bugly.isConfigured)

        // 2. Firebase 支持零路径自动探测（留空表示随当前工程自动探测），自定义 HTTP 默认支持全局通用
        let firebase = DSYMUploadConfig(name: "Firebase Crashlytics", platform: .firebase)
        XCTAssertTrue(firebase.isConfigured)
        XCTAssertTrue(firebase.matches(bundleID: "com.example.appa"))
        XCTAssertTrue(firebase.matches(bundleID: "com.example.appb"))

        // 3. Sentry / Umeng / Custom HTTP 校验
        var sentry = DSYMUploadConfig(name: "Sentry · AppA", platform: .sentry, boundBundleID: "com.example.appa")
        XCTAssertFalse(sentry.isConfigured)
        sentry.sentryAuthToken = "sntrys_super_secret_token"
        sentry.sentryOrgSlug = "acme-org"
        sentry.sentryProjectSlug = "ios-client"
        sentry.sentryServerURL = "https://sentry.acme.internal"
        sentry.sentryIncludeSources = true
        sentry.sentryWait = true
        XCTAssertTrue(sentry.isConfigured)

        var umeng = DSYMUploadConfig(name: "友盟 · AppB", platform: .umeng, boundBundleID: "com.example.appb")
        XCTAssertFalse(umeng.isConfigured)
        umeng.umengAppKey = "66aa11bb22cc"
        umeng.umengOpenAPIKey = "umeng-api-key"
        umeng.umengOpenAPISecret = "umeng-api-secret"
        XCTAssertTrue(umeng.isConfigured)

        var custom = DSYMUploadConfig(name: "企业自研 APM", platform: .customHTTP)
        XCTAssertFalse(custom.isConfigured)
        custom.customUploadURL = "https://apm.example.com/dsym"
        custom.customAuthHeaderName = "Authorization"
        custom.customAuthHeaderValue = "Bearer secret-apm-token"
        XCTAssertTrue(custom.isConfigured)

        // 4. Keychain AES-256 保险箱脱敏与还原
        let (_, _, _, cleanDSYMs, secrets) = KeychainService.extractAndRedact(
            distributions: [],
            bots: [],
            emails: [],
            dsymConfigs: [bugly, firebase, sentry, umeng, custom]
        )
        XCTAssertEqual(cleanDSYMs[0].buglyAppKey, "")
        XCTAssertEqual(cleanDSYMs[0].boundBundleID, "com.example.appa") // Bundle ID 路由信息保留
        XCTAssertEqual(cleanDSYMs[2].sentryAuthToken, "")
        XCTAssertEqual(cleanDSYMs[3].umengOpenAPISecret, "")
        XCTAssertEqual(cleanDSYMs[4].customAuthHeaderValue, "")
        XCTAssertEqual(secrets.count, 4)

        let hydrated = KeychainService.hydrate(
            distributions: [],
            bots: [],
            emails: [],
            dsymConfigs: cleanDSYMs,
            secrets: secrets
        )
        XCTAssertEqual(hydrated.dsymConfigs[0].buglyAppKey, "secret-bugly-key")
        XCTAssertEqual(hydrated.dsymConfigs[2].sentryAuthToken, "sntrys_super_secret_token")
        XCTAssertEqual(hydrated.dsymConfigs[3].umengOpenAPISecret, "umeng-api-secret")
        XCTAssertEqual(hydrated.dsymConfigs[4].customAuthHeaderValue, "Bearer secret-apm-token")

        // 5. 团队配置脱敏导出（同时剥离本地文件路径但保留 boundBundleID）与去重合并
        let bundle = KeychainService.makeTeamConfigBundle(
            distributions: [],
            bots: [],
            emails: [],
            dsymConfigs: [bugly, sentry],
            redactSecrets: true
        )
        XCTAssertEqual(bundle.schemaVersion, 3)
        XCTAssertEqual(bundle.dsymUploadConfigs[0].buglyAppKey, "")
        XCTAssertEqual(bundle.dsymUploadConfigs[0].buglyJarPath, "")
        XCTAssertEqual(bundle.dsymUploadConfigs[0].boundBundleID, "com.example.appa")
        XCTAssertEqual(bundle.dsymUploadConfigs[1].sentryAuthToken, "")

        let store = AppStore(inMemoryOnly: true)
        store.dsymUploadConfigs = [bugly]
        let mergeStats = store.mergeTeamConfig(bundle)
        XCTAssertEqual(mergeStats.addedDSYMs, 1)
        XCTAssertEqual(store.dsymUploadConfigs.count, 2)
        XCTAssertEqual(store.dsymUploadConfigs[0].buglyAppKey, "secret-bugly-key")

        // 6. 验证严格按 Bundle ID 应用级隔离 + 与云端 IPA 分发解耦
        store.dsymUploadConfigs = [bugly, sentry, umeng, custom]
        let appACompatible = store.compatibleDSYMUploadConfigs(for: "com.example.appa")
        XCTAssertEqual(Set(appACompatible.map(\.id)), Set([bugly.id, sentry.id, custom.id]))
        XCTAssertFalse(appACompatible.contains(where: { $0.id == umeng.id }))

        let appBCompatible = store.compatibleDSYMUploadConfigs(for: "com.example.appb")
        XCTAssertEqual(Set(appBCompatible.map(\.id)), Set([umeng.id, custom.id]))
        XCTAssertFalse(appBCompatible.contains(where: { $0.id == bugly.id || $0.id == sentry.id }))

        // 仅本地打包（selectedDistributionID == nil）时，匹配当前 Bundle ID 的 dSYM 仍生效，错绑其他应用的会被静默剔除
        var projA = IOSProjectRecord(rootPath: "/tmp/DecoupledAppA")
        projA.lastScan = ProjectScanResult(
            projectRootPath: "/tmp/DecoupledAppA",
            iosProjectDirectory: "/tmp/DecoupledAppA",
            projectName: "AppA",
            displayName: "AppA",
            bundleIdentifier: "com.example.appa",
            marketingVersion: "1.0.0",
            buildNumber: "1"
        )
        projA.selectedDistributionID = nil
        projA.selectedDSYMUploadIDs = [bugly.id, sentry.id, umeng.id] // 故意混入 AppB 的友盟配置
        let activeDSYMs = store.effectiveSelectedDSYMUploads(for: projA)
        XCTAssertEqual(Set(activeDSYMs.map(\.id)), Set([bugly.id, sentry.id]))
        XCTAssertTrue(store.effectiveSelectedBots(for: projA).isEmpty)

        // 7. 上传引擎纵深安全门禁：强行拿 AppA 的 Bugly 配置去传 AppB 的 .dSYM.zip 必须硬性拦截
        let fakeZip = FileManager.default.temporaryDirectory.appendingPathComponent("AppB-\(UUID().uuidString).dSYM.zip")
        try Data([0x50, 0x4B, 0x05, 0x06]).write(to: fakeZip)
        defer { try? FileManager.default.removeItem(at: fakeZip) }

        let blockedOutcome = await DSYMUploadService.upload(
            config: bugly,
            context: DSYMUploadContext(
                dsymZipPath: fakeZip.path,
                bundleID: "com.example.appb",
                version: "2.0.0",
                buildNumber: "20"
            )
        ) { _, _ in }
        XCTAssertFalse(blockedOutcome.succeeded)
        XCTAssertTrue(blockedOutcome.message.contains("安全拦截"))

        // 8. Firebase GoogleService-Info.plist 内部 BUNDLE_ID 冲突拦截测试
        let fakePlist = FileManager.default.temporaryDirectory.appendingPathComponent("GoogleService-Info-\(UUID().uuidString).plist")
        let plistData = try PropertyListSerialization.data(
            fromPropertyList: ["BUNDLE_ID": "com.example.appa", "GOOGLE_APP_ID": "1:123:ios:abc"],
            format: .xml,
            options: 0
        )
        try plistData.write(to: fakePlist)
        defer { try? FileManager.default.removeItem(at: fakePlist) }
        XCTAssertEqual(DSYMUploadConfig.extractBundleID(fromGoogleServicePlistPath: fakePlist.path), "com.example.appa")

        let firebaseBlocked = await DSYMUploadService.upload(
            config: firebase,
            context: DSYMUploadContext(
                dsymZipPath: fakeZip.path,
                bundleID: "com.example.appb",
                version: "2.0.0",
                buildNumber: "20",
                discoveredGoogleServicePlistPath: fakePlist.path,
                discoveredFirebaseUploadSymbolsPath: "/usr/bin/true"
            )
        ) { _, _ in }
        XCTAssertFalse(firebaseBlocked.succeeded)
        XCTAssertTrue(firebaseBlocked.message.contains("安全拦截"))

        // 9. 同工程同平台严格唯一性约束：同一工程下 Bugly 只能配置 1 份；不同工程可各自配置 1 份；修改关联工程时若冲突必须拦截
        let uniqueStore = AppStore(inMemoryOnly: true)
        var pA = IOSProjectRecord(rootPath: "/tmp/ProjA")
        pA.lastScan = ProjectScanResult(
            projectRootPath: "/tmp/ProjA",
            iosProjectDirectory: "/tmp/ProjA",
            projectName: "AppA",
            displayName: "AppA",
            bundleIdentifier: "com.example.appa",
            marketingVersion: "1.0.0",
            buildNumber: "1"
        )
        var pB = IOSProjectRecord(rootPath: "/tmp/ProjB")
        pB.lastScan = ProjectScanResult(
            projectRootPath: "/tmp/ProjB",
            iosProjectDirectory: "/tmp/ProjB",
            projectName: "AppB",
            displayName: "AppB",
            bundleIdentifier: "com.example.appb",
            marketingVersion: "1.0.0",
            buildNumber: "1"
        )
        uniqueStore.projects = [pA, pB]

        let firstBuglyA = uniqueStore.addDSYMUploadConfig(platform: .bugly, projectID: pA.id, boundBundleID: "com.example.appa", appDisplayName: "AppA")
        let duplicateBuglyA = uniqueStore.addDSYMUploadConfig(platform: .bugly, projectID: pA.id, boundBundleID: "com.example.appa", appDisplayName: "AppA")
        XCTAssertEqual(firstBuglyA.id, duplicateBuglyA.id, "同一工程下重复添加 Bugly 必须返回既有配置而非重复创建")
        XCTAssertEqual(uniqueStore.dsymUploadConfigs.count, 1)

        // 同一工程允许不同平台（如 Sentry）
        let sentryA = uniqueStore.addDSYMUploadConfig(platform: .sentry, projectID: pA.id, boundBundleID: "com.example.appa", appDisplayName: "AppA")
        XCTAssertNotEqual(sentryA.id, firstBuglyA.id)
        XCTAssertEqual(uniqueStore.dsymUploadConfigs.count, 2)

        // 不同工程允许各自拥有 1 份 Bugly
        var buglyB = uniqueStore.addDSYMUploadConfig(platform: .bugly, projectID: pB.id, boundBundleID: "com.example.appb", appDisplayName: "AppB")
        XCTAssertEqual(uniqueStore.dsymUploadConfigs.count, 3)

        // 试图把 AppB 的 Bugly 改绑到已有 Bugly 的 AppA 必须被 updateDSYMUploadConfig 拦截
        buglyB.boundProjectID = pA.id
        buglyB.boundBundleID = "com.example.appa"
        XCTAssertFalse(uniqueStore.updateDSYMUploadConfig(buglyB))

        // 移除工程时保留 boundBundleID 仅清空 boundProjectID
        uniqueStore.removeProject(id: pA.id)
        XCTAssertNil(uniqueStore.dsymUploadConfigs.first(where: { $0.id == firstBuglyA.id })?.boundProjectID)
        XCTAssertEqual(uniqueStore.dsymUploadConfigs.first(where: { $0.id == firstBuglyA.id })?.boundBundleID, "com.example.appa")
    }

    func testCrashSDKAutoDetectionAndDSYMUploadBuilders() {
        // 1. 崩溃 SDK 自动探测（CocoaPods + SwiftPM + 本地 Framework）
        let detected = ProjectScanner.detectCrashSDKs(
            podNames: ["Bugly", "AFNetworking", "UMAPM"],
            spmNames: ["firebase-ios-sdk", "Alamofire"],
            frameworkNames: ["SentryCocoa"]
        )
        XCTAssertEqual(Set(detected), Set([.bugly, .firebase, .sentry, .umeng]))

        let cleanDetected = ProjectScanner.detectCrashSDKs(
            podNames: ["SnapKit", "Kingfisher"],
            spmNames: ["swift-collections"],
            frameworkNames: []
        )
        XCTAssertTrue(cleanDetected.isEmpty)

        // 2. 友盟 AOP HMAC-SHA1 签名稳定性与格式（40 位大写十六进制）
        let sig1 = DSYMUploadService.umengAOPSignature(
            urlPath: "param2/1/com.umeng.uapm/umeng.uapm.getSymUploadParam/123456",
            params: ["dataSourceId": "app1", "appVersion": "1.0.7", "fileName": "App.dSYM.zip", "fileType": "3"],
            apiSecurity: "secretKey"
        )
        let sig2 = DSYMUploadService.umengAOPSignature(
            urlPath: "param2/1/com.umeng.uapm/umeng.uapm.getSymUploadParam/123456",
            params: ["fileType": "3", "fileName": "App.dSYM.zip", "appVersion": "1.0.7", "dataSourceId": "app1"],
            apiSecurity: "secretKey"
        )
        XCTAssertEqual(sig1, sig2)
        XCTAssertEqual(sig1.count, 40)
        XCTAssertEqual(sig1, sig1.uppercased())

        // 3. Sentry CLI 参数绝不包含明文 Auth Token（只通过 SENTRY_AUTH_TOKEN 环境变量传递）
        var sentry = DSYMUploadConfig(name: "Sentry", platform: .sentry)
        sentry.sentryAuthToken = "sntrys_must_not_appear_in_args"
        sentry.sentryOrgSlug = "my-org"
        sentry.sentryProjectSlug = "my-ios"
        sentry.sentryServerURL = "https://sentry.internal"
        sentry.sentryIncludeSources = true
        sentry.sentryWait = true
        let sentryArgs = DSYMUploadService.buildSentryCLIArguments(config: sentry, dsymsDir: "/tmp/dSYMs")
        XCTAssertFalse(sentryArgs.joined(separator: " ").contains("sntrys_must_not_appear_in_args"))
        XCTAssertTrue(sentryArgs.contains("--url"))
        XCTAssertTrue(sentryArgs.contains("--include-sources"))
        XCTAssertTrue(sentryArgs.contains("--wait"))
        XCTAssertEqual(sentryArgs.last, "/tmp/dSYMs")

        // 4. Firebase 与 Bugly JAR 参数构造
        let fbArgs = DSYMUploadService.buildFirebaseArguments(gspPath: "/tmp/GoogleService-Info.plist", dsymsDir: "/tmp/dSYMs")
        XCTAssertEqual(fbArgs, ["-gsp", "/tmp/GoogleService-Info.plist", "-p", "ios", "/tmp/dSYMs"])

        let buglyArgs = DSYMUploadService.buildBuglyJARArguments(
            jarPath: "/tmp/bugly.jar",
            appID: "id123",
            appKey: "key456",
            bundleID: "com.demo.app",
            version: "1.0.7",
            channel: "AppStore",
            dsymDir: "/tmp/dSYMs"
        )
        XCTAssertTrue(buglyArgs.contains("-platform"))
        XCTAssertTrue(buglyArgs.contains("IOS"))
        XCTAssertTrue(buglyArgs.contains("-channel"))
    }

    @MainActor
    func testRenderDSYMUploadVisualAuditSnapshots() throws {
        let auditDir: String
        if let envDir = ProcessInfo.processInfo.environment["IPABUILDER_DSYM_AUDIT_DIR"], !envDir.isEmpty {
            auditDir = envDir
        } else if FileManager.default.fileExists(atPath: "/tmp/ipabuilder_dsym_audit_trigger") {
            auditDir = "/tmp/ipabuilder_dsym_audit"
        } else {
            return
        }
        try FileManager.default.createDirectory(atPath: auditDir, withIntermediateDirectories: true)

        let demoStore = makeDemoShowcaseStore()
        let demoIPA = FileManager.default.temporaryDirectory.appendingPathComponent("CloudNotes_2.4.0_dsym_audit.ipa")
        let demoDSYM = FileManager.default.temporaryDirectory.appendingPathComponent("CloudNotes_2.4.0_dsym_audit.dSYM.zip")
        try? Data(repeating: 0x50, count: 1024).write(to: demoIPA)
        try? Data(repeating: 0x50, count: 1024).write(to: demoDSYM)
        defer {
            try? FileManager.default.removeItem(at: demoIPA)
            try? FileManager.default.removeItem(at: demoDSYM)
        }
        demoStore.fileAvailability.setKnown(true, forPath: demoIPA.path)
        demoStore.fileAvailability.setKnown(true, forPath: demoDSYM.path)
        demoStore.backdropStyle = .studioObsidian
        demoStore.accentPalette = .oceanBlue
        demoStore.toastMessage = nil

        var bugly = DSYMUploadConfig(name: "Bugly · CloudNotes", platform: .bugly, boundBundleID: "com.cloudnotes.ios")
        bugly.buglyAppID = "900054321"
        bugly.buglyAppKey = "bugly-demo-key-2026"
        bugly.buglyChannel = "AppStore"

        var sentry = DSYMUploadConfig(name: "Sentry · CloudNotes", platform: .sentry, boundBundleID: "com.cloudnotes.ios")
        sentry.sentryAuthToken = "sntrys_demo_token_2026"
        sentry.sentryOrgSlug = "cloudnotes-team"
        sentry.sentryProjectSlug = "cloudnotes-ios"
        sentry.sentryServerURL = "https://sentry.cloudnotes.dev"
        sentry.sentryIncludeSources = true

        let firebase = DSYMUploadConfig(name: "Firebase Crashlytics", platform: .firebase)
        demoStore.dsymUploadConfigs = [bugly, sentry, firebase]

        if !demoStore.projects.isEmpty {
            demoStore.projects[0].lastScan?.allSchemes = ["CloudNotes", "Pods-CloudNotes", "Pods-Alamofire"]
            demoStore.projects[0].lastScan?.detectedCrashSDKs = [.bugly, .umeng]
            demoStore.projects[0].lastScan?.discoveredGoogleServicePlistPath = "/Users/dev/CloudNotes/ios/GoogleService-Info.plist"
            demoStore.projects[0].lastScan?.discoveredFirebaseUploadSymbolsPath = "/Users/dev/CloudNotes/ios/Pods/FirebaseCrashlytics/upload-symbols"
            demoStore.projects[0].selectedDSYMUploadIDs = [bugly.id, sentry.id]
        }

        if var latest = demoStore.latestBuildRecord {
            latest.ipaPath = demoIPA.path
            latest.dsymZipPath = demoDSYM.path
            latest.dsymUUIDs = ["A1B2C3D4-E5F6-4789-ABCD-1234567890EF"]
            latest.dsymUploadOutcomes = [
                DSYMUploadOutcome(configName: "生产环境 Bugly", platform: .bugly, succeeded: true, message: "Bugly OpenAPI 符号表上传成功", uploadedUUIDs: ["A1B2C3D4-E5F6-4789-ABCD-1234567890EF"], durationSeconds: 3.4),
                DSYMUploadOutcome(configName: "私有化 Sentry", platform: .sentry, succeeded: true, message: "Sentry debug-files 上传成功", uploadedUUIDs: ["A1B2C3D4-E5F6-4789-ABCD-1234567890EF"], durationSeconds: 4.8)
            ]
            var yesterdayRec = latest
            yesterdayRec.id = UUID()
            yesterdayRec.version = "2.3.9"
            yesterdayRec.buildNumber = "200"
            yesterdayRec.ipaSizeBytes = 35_800_000
            yesterdayRec.finishedAt = Date().addingTimeInterval(-86400)
            yesterdayRec.startedAt = yesterdayRec.finishedAt.addingTimeInterval(-54)
            var earlierRec = latest
            earlierRec.id = UUID()
            earlierRec.version = "2.3.8"
            earlierRec.buildNumber = "198"
            earlierRec.ipaSizeBytes = 34_100_000
            earlierRec.finishedAt = Date().addingTimeInterval(-86400 * 3)
            earlierRec.startedAt = earlierRec.finishedAt.addingTimeInterval(-68)
            demoStore.latestBuildRecord = latest
            demoStore.buildHistory = [latest, yesterdayRec, earlierRec]
        }

        // 以 2× Retina (2520×1560) 真实像素导出全套宣传片与走查截图，杜绝 1080p 缩放发糊
        let hiScale: CGFloat = 2.0

        // 1. 分发与通知 -> 符号表上传（夜间 + 白天）
        demoStore.selectedTab = .distribute
        demoStore.themeMode = .dark
        try renderShowcaseScreenshot(
            view: ShowcaseWindowFrame(store: demoStore, colorScheme: .dark, distributeSection: 3),
            appearance: NSAppearance(named: .darkAqua)!,
            outputPath: "\(auditDir)/dsym_tab_dark.png",
            retinaScale: hiScale
        )
        demoStore.themeMode = .light
        try renderShowcaseScreenshot(
            view: ShowcaseWindowFrame(store: demoStore, colorScheme: .light, distributeSection: 3),
            appearance: NSAppearance(named: .aqua)!,
            outputPath: "\(auditDir)/dsym_tab_light.png",
            retinaScale: hiScale
        )

        // 2. 打包工作台 Step 3（夜间 + 白天，展示独立 dSYM 芯片与自动识别 SDK 引导条）
        demoStore.selectedTab = .build
        demoStore.themeMode = .dark
        try renderShowcaseScreenshot(
            view: ShowcaseWindowFrame(store: demoStore, colorScheme: .dark),
            appearance: NSAppearance(named: .darkAqua)!,
            outputPath: "\(auditDir)/build_dsym_dark.png",
            retinaScale: hiScale
        )

        // 3. 产物与历史（夜间，展示按日期/版本号分组、趋势图表与 dSYM 上传结果徽章）
        demoStore.selectedTab = .history
        demoStore.themeMode = .dark
        try renderShowcaseScreenshot(
            view: ShowcaseWindowFrame(store: demoStore, colorScheme: .dark),
            appearance: NSAppearance(named: .darkAqua)!,
            outputPath: "\(auditDir)/history_dsym_dark.png",
            retinaScale: hiScale
        )

        // 4. 旗舰视觉走查：工程概览（浅色温润瓷境 + 暗夜曜石）、打包工作台（浅色 + 暗夜）、外观设置画廊（暗夜 + 浅色）、IPA 拖放舱（暗夜）
        demoStore.selectedTab = .overview
        demoStore.themeMode = .light
        try renderShowcaseScreenshot(
            view: ShowcaseWindowFrame(store: demoStore, colorScheme: .light),
            appearance: NSAppearance(named: .aqua)!,
            outputPath: "\(auditDir)/v110_overview_light.png",
            retinaScale: hiScale
        )
        demoStore.themeMode = .dark
        try renderShowcaseScreenshot(
            view: ShowcaseWindowFrame(store: demoStore, colorScheme: .dark),
            appearance: NSAppearance(named: .darkAqua)!,
            outputPath: "\(auditDir)/v110_overview_dark.png",
            retinaScale: hiScale
        )

        demoStore.selectedTab = .build
        demoStore.themeMode = .light
        try renderShowcaseScreenshot(
            view: ShowcaseWindowFrame(store: demoStore, colorScheme: .light),
            appearance: NSAppearance(named: .aqua)!,
            outputPath: "\(auditDir)/v110_build_light.png",
            retinaScale: hiScale
        )
        demoStore.themeMode = .dark
        try renderShowcaseScreenshot(
            view: ShowcaseWindowFrame(store: demoStore, colorScheme: .dark),
            appearance: NSAppearance(named: .darkAqua)!,
            outputPath: "\(auditDir)/v110_build_dark.png",
            retinaScale: hiScale
        )

        demoStore.selectedTab = .settings
        demoStore.themeMode = .dark
        try renderShowcaseScreenshot(
            view: ShowcaseWindowFrame(store: demoStore, colorScheme: .dark),
            appearance: NSAppearance(named: .darkAqua)!,
            outputPath: "\(auditDir)/v110_settings_dark.png",
            retinaScale: hiScale
        )
        demoStore.themeMode = .light
        try renderShowcaseScreenshot(
            view: ShowcaseWindowFrame(store: demoStore, colorScheme: .light),
            appearance: NSAppearance(named: .aqua)!,
            outputPath: "\(auditDir)/v110_settings_light.png",
            retinaScale: hiScale
        )

        demoStore.selectedTab = .ipaInspector
        demoStore.ipaInspection = nil
        demoStore.themeMode = .dark
        try renderShowcaseScreenshot(
            view: ShowcaseWindowFrame(store: demoStore, colorScheme: .dark),
            appearance: NSAppearance(named: .darkAqua)!,
            outputPath: "\(auditDir)/v110_ipa_empty_dark.png",
            retinaScale: hiScale
        )

        demoStore.selectedTab = .signingAssets
        demoStore.themeMode = .dark
        demoStore.localSigningIdentities = [
            SigningIdentityInfo(sha1: "A1B2C3D4E5F600112233445566778899AABBCCDD", name: "Apple Development: OpenSource Dev (TEAM8899AA)"),
            SigningIdentityInfo(sha1: "FF11223344556677889900AABBCCDDEEFF112233", name: "Apple Distribution: CloudNotes Inc. (TEAM8899AA)")
        ]
        demoStore.localProvisioningProfiles = [
            ProvisioningProfileInfo(
                uuid: "11111111-2222-3333-4444-555555555555",
                name: "CloudNotes AdHoc Profile",
                teamID: "TEAM8899AA",
                teamName: "CloudNotes Inc.",
                appIDPattern: "TEAM8899AA.com.cloudnotes.ios",
                creationDate: Date().addingTimeInterval(-86400 * 60),
                expirationDate: Date().addingTimeInterval(86400 * 180),
                profileType: .adHoc,
                provisionedDeviceCount: 12,
                filePath: "/Users/dev/Library/Developer/Xcode/UserData/Provisioning Profiles/adhoc.mobileprovision"
            ),
            ProvisioningProfileInfo(
                uuid: "22222222-3333-4444-5555-666666666666",
                name: "CloudNotes Dev Soon Expiring",
                teamID: "TEAM8899AA",
                teamName: "CloudNotes Inc.",
                appIDPattern: "TEAM8899AA.com.cloudnotes.ios",
                creationDate: Date().addingTimeInterval(-86400 * 355),
                expirationDate: Date().addingTimeInterval(86400 * 6),
                profileType: .development,
                provisionedDeviceCount: 6,
                filePath: "/Users/dev/Library/Developer/Xcode/UserData/Provisioning Profiles/dev.mobileprovision"
            ),
            ProvisioningProfileInfo(
                uuid: "33333333-4444-5555-6666-777777777777",
                name: "Legacy Expired Profile",
                teamID: "TEAM8899AA",
                teamName: "CloudNotes Inc.",
                appIDPattern: "TEAM8899AA.com.cloudnotes.legacy",
                creationDate: Date().addingTimeInterval(-86400 * 400),
                expirationDate: Date().addingTimeInterval(-86400 * 15),
                profileType: .adHoc,
                provisionedDeviceCount: 4,
                filePath: "/Users/dev/Library/Developer/Xcode/UserData/Provisioning Profiles/expired.mobileprovision"
            )
        ]
        try renderShowcaseScreenshot(
            view: ShowcaseWindowFrame(store: demoStore, colorScheme: .dark),
            appearance: NSAppearance(named: .darkAqua)!,
            outputPath: "\(auditDir)/v110_signing_dark.png",
            retinaScale: hiScale
        )
    }

    @MainActor
    func testTabSwitchPerformanceBenchmark() {
        let store = makeDemoShowcaseStore()
        store.backdropStyle = .studioObsidian
        store.themeMode = .dark

        let size = NSSize(width: 1280, height: 820)
        let host = NSHostingView(rootView: MainWorkbenchView(store: store).frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.appearance = NSAppearance(named: .darkAqua)
        win.contentView = host
        win.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        win.displayIfNeeded()

        let tabs: [WorkspaceTab] = [.overview, .build, .history, .ipaInspector, .signingAssets, .distribute, .settings, .overview, .build, .history]
        for tab in tabs {
            store.navigate(to: tab)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.002))
            host.layoutSubtreeIfNeeded()
            win.displayIfNeeded()
        }
        XCTAssertEqual(store.selectedTab, .history)
        XCTAssertTrue(store.canGoBack)

        if FileManager.default.fileExists(atPath: "/tmp/ipabuilder_verify_host_flag") {
            for targetTab in [WorkspaceTab.overview, .build, .settings] {
                store.navigate(to: targetTab)
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
                host.layoutSubtreeIfNeeded()
                win.displayIfNeeded()
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    if let png = rep.representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: "/tmp/ipabuilder_host_\(targetTab.rawValue).png"))
                    }
                }
            }
        }
        win.orderOut(nil)
    }

    func testBuildHistoryDateAndVersionGrouping() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600) ?? .current
        let refDate = cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 20, minute: 0)) ?? Date()
        let todayEarlier = cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 10, minute: 30)) ?? refDate
        let todayLater = cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 18, minute: 15)) ?? refDate
        let yesterday = cal.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 15, minute: 0)) ?? refDate
        let lastYear = cal.date(from: DateComponents(year: 2025, month: 11, day: 18, hour: 9, minute: 0)) ?? refDate

        let projA = UUID()
        let projB = UUID()

        func makeRec(projectID: UUID, name: String, version: String, started: Date, bytes: Int64, status: BuildStatus = .succeeded) -> BuildRecord {
            BuildRecord(
                projectID: projectID,
                projectName: name,
                bundleIdentifier: "com.demo.\(name.lowercased())",
                scheme: name,
                configuration: "Release",
                packagingType: .adHoc,
                version: version,
                buildNumber: "1",
                gitBranch: "main",
                changelog: "",
                startedAt: started,
                finishedAt: started.addingTimeInterval(60),
                status: status,
                ipaPath: nil,
                ipaSizeBytes: bytes
            )
        }

        let recs = [
            makeRec(projectID: projA, name: "Alpha", version: "2.4.0", started: todayEarlier, bytes: 10_000_000),
            makeRec(projectID: projA, name: "Alpha", version: "v2.10.0", started: yesterday, bytes: 20_000_000),
            makeRec(projectID: projA, name: "Alpha", version: "V2.4.0", started: todayLater, bytes: 12_000_000, status: .failed),
            makeRec(projectID: projA, name: "Alpha", version: "", started: lastYear, bytes: 5_000_000)
        ]

        // 1. 按日期分组（默认）：今天 -> 昨天 -> 2025年11月18日，组内按时间降序
        let dateSections = BuildHistoryGrouper.group(
            records: recs,
            mode: .byDate,
            isMultiProjectScope: false,
            referenceDate: refDate,
            calendar: cal
        )
        XCTAssertEqual(dateSections.count, 3)
        XCTAssertEqual(dateSections[0].title, "今天")
        XCTAssertEqual(dateSections[0].records.count, 2)
        XCTAssertEqual(dateSections[0].records[0].startedAt, todayLater)
        XCTAssertEqual(dateSections[0].succeededCount, 1)
        XCTAssertEqual(dateSections[0].totalIPABytes, 22_000_000)
        XCTAssertEqual(dateSections[1].title, "昨天")
        XCTAssertEqual(dateSections[2].title, "2025年11月18日")

        // 2. 按版本号分组（单工程）：语义化版本号降序 2.10.0 > 2.4.0 > 未标注版本，且 v2.4.0 / V2.4.0 归一合并
        let verSections = BuildHistoryGrouper.group(
            records: recs,
            mode: .byVersion,
            isMultiProjectScope: false,
            referenceDate: refDate,
            calendar: cal
        )
        XCTAssertEqual(verSections.map(\.title), ["v2.10.0", "v2.4.0", "未标注版本"])
        XCTAssertEqual(verSections[1].records.count, 2)
        XCTAssertEqual(verSections[1].records[0].startedAt, todayLater)

        // 3. 多工程全局视图按版本分组：不同工程的相同版本号 v1.0.0 严格隔离不混排
        let multiRecs = [
            makeRec(projectID: projA, name: "Alpha", version: "1.0.0", started: todayLater, bytes: 10_000_000),
            makeRec(projectID: projB, name: "Beta", version: "1.0.0", started: yesterday, bytes: 15_000_000)
        ]
        let multiVerSections = BuildHistoryGrouper.group(
            records: multiRecs,
            mode: .byVersion,
            isMultiProjectScope: true,
            referenceDate: refDate,
            calendar: cal
        )
        XCTAssertEqual(multiVerSections.count, 2)
        XCTAssertTrue(multiVerSections[0].subtitle?.contains("Alpha") == true)
        XCTAssertTrue(multiVerSections[1].subtitle?.contains("Beta") == true)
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
    var distributeSection: Int = 0

    var body: some View {
        ZStack {
            WindowBackdropView(
                style: store.backdropStyle,
                intensity: store.glassIntensity,
                accentPalette: store.accentPalette,
                customImagePath: store.customBackdropPath,
                isFlowAnimated: false,
                resolvedColorScheme: colorScheme
            )

            HStack(spacing: 0) {
                SidebarView(store: store)
                    .frame(width: 264)
                    .background {
                        ZStack {
                            Rectangle().fill(.ultraThinMaterial)
                            Rectangle().fill(colorScheme == .dark ? Color(red: 0.06, green: 0.075, blue: 0.105).opacity(0.62) : Color(red: 0.99, green: 0.988, blue: 0.98).opacity(0.68))
                        }
                    }
                Divider()
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Image(systemName: "chevron.left").foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(WorkspaceTab.globalTabs.contains(store.selectedTab) ? store.selectedTab.title : (store.selectedProject?.displayTitle ?? "IPA Builder"))
                                .font(AppFont.ui(14, weight: .semibold))
                            Text(WorkspaceTab.globalTabs.contains(store.selectedTab) ? "IPA Builder" : (store.selectedTab.title + " · com.cloudnotes.ios"))
                                .font(AppFont.ui(11.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Text("快速命令或切换工程...")
                                .font(AppFont.ui(11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 10)
                            Text("⌘K")
                                .font(AppFont.code(10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4.5)
                        .frame(width: 220)
                        .background(.ultraThinMaterial, in: Capsule(style: .continuous))
                        .overlay(Capsule(style: .continuous).strokeBorder(Color.primary.opacity(0.11), lineWidth: AppStroke.hairline))
                        Spacer()
                        Image(systemName: "square.stack.3d.down.right").foregroundStyle(.secondary)
                        if WorkspaceTab.projectTabs.contains(store.selectedTab) {
                            Image(systemName: "hammer").foregroundStyle(.secondary)
                            Image(systemName: "arrow.clockwise").foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background {
                        ZStack {
                            Rectangle().fill(.ultraThinMaterial)
                            Rectangle().fill(colorScheme == .dark ? Color.black.opacity(0.16) : Color.white.opacity(0.42))
                        }
                    }
                    Divider()

                    Group {
                        switch store.selectedTab {
                        case .overview:
                            if let proj = store.selectedProject {
                                ProjectOverviewView(store: store, project: proj)
                            }
                        case .gitRepository:
                            if let proj = store.selectedProject {
                                GitWorkbenchView(store: store, project: proj)
                            }
                        case .build:
                            if let proj = store.selectedProject {
                                BuildWorkbenchView(store: store, project: proj)
                            }
                        case .history:
                            BuildHistoryView(store: store, project: store.selectedProject)
                        case .signingAssets:
                            SigningAssetsView(store: store)
                        case .ipaInspector:
                            IPAInspectorView(store: store)
                        case .devices:
                            DeviceWorkbenchView(store: store)
                        case .networkDebugger:
                            NetworkDebuggerView(store: store)
                        case .distribute:
                            DistributionAndBotsView(store: store, project: store.selectedProject, initialSection: distributeSection)
                        case .settings:
                            SettingsView(store: store)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .bottom) {
                        if store.isBuilding {
                            FloatingMiniBuildBar(store: store) {}
                                .padding(.horizontal, 18)
                                .padding(.bottom, 12)
                        }
                    }
                }
            }
        }
        .environment(\.isGlassBackdropEnabled, store.backdropStyle.usesGlassSurface)
        .environment(\.appGlassIntensity, store.glassIntensity)
        .environment(\.appAccentPalette, store.accentPalette)
        .font(AppFont.body)
        .accentColor(store.accentPalette.color)
        .preferredColorScheme(colorScheme)
    }
}

@MainActor
final class DeviceInteractionRegressionTests: XCTestCase {
    private final class InputRecorder: DeviceInputChannel {
        var ready = true
        var events: [DeviceInputEvent] = []
        func acceptsInput(for identity: String) -> Bool { ready && identity == "phone" }
        func receive(_ event: DeviceInputEvent) { events.append(event) }
    }

    func testPreviewInputTracksContinuousMotion() {
        let channel = InputRecorder()
        let input = DeviceInputService(channel: channel)
        let size = CGSize(width: 200, height: 400)
        input.pointer(.press, at: CGPoint(x: 100, y: 100), size: size, for: "phone")
        input.pointer(.move, at: CGPoint(x: 50, y: 200), size: size, for: "phone")
        input.pointer(.release, at: CGPoint(x: -1, y: 410), size: size, for: "phone")
        XCTAssertEqual(channel.events, [.press(CGPoint(x: 0.5, y: 0.25), size),
                                        .move(CGPoint(x: 0.25, y: 0.5)),
                                        .release(CGPoint(x: 0, y: 1))])
    }

    func testPreviewInputCancelsStaleContactsAndRejectsPartialGestures() {
        let channel = InputRecorder()
        let input = DeviceInputService(channel: channel)
        let size = CGSize(width: 200, height: 400)
        channel.ready = false
        input.pointer(.press, at: .zero, size: size, for: "phone")
        channel.ready = true
        input.pointer(.move, at: .zero, size: size, for: "phone")
        input.pointer(.release, at: .zero, size: size, for: "phone")
        input.pointer(.press, at: CGPoint(x: CGFloat.nan, y: 0), size: size, for: "phone")
        input.pointer(.press, at: CGPoint(x: -1, y: 0), size: size, for: "phone")
        XCTAssertTrue(channel.events.isEmpty)
        input.pointer(.press, at: .zero, size: size, for: "phone")
        input.pointer(.release, at: .zero, size: size, for: "other")
        input.pointer(.press, at: .zero, size: size, for: "phone")
        input.pointer(.move, at: .zero, size: CGSize(width: 400, height: 200), for: "phone")
        input.pointer(.release, at: .zero, size: size, for: "phone")
        XCTAssertEqual(channel.events, [.press(.zero, size), .cancel, .press(.zero, size), .cancel])
    }

    func testLivePreviewDoesNotStartSigningOnPresentation() async throws {
        let phone = makeDevice(identifier: "preview-fixture", name: "测试机", isAvailableNow: true)
        let frames = DeviceLiveFrames.makeStream()
        let preview = DeviceLivePreviewStore(liveFrameProvider: { _ in frames.stream })
        preview.start(for: phone)
        defer { preview.stop(); frames.continuation.finish() }
        let context = try XCTUnwrap(CGContext(data: nil, width: 120, height: 260, bitsPerComponent: 8,
                                               bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                               bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.1, green: 0.2, blue: 0.35, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 120, height: 260))
        frames.continuation.yield(try XCTUnwrap(context.makeImage()))
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !preview.isLive && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(preview.isLive)
        let app = AppStore(inMemoryOnly: true)
        for width in [1060, 1280] {
            for dark in [false, true] {
                let root = HStack(spacing: 0) {
                    DeviceLiveMirrorCard(device: phone, displayName: phone.name, previewStore: preview,
                        latestScreenshot: nil,
                        onOpenScreenshot: { _ in }, onOpenFullscreen: {}).frame(width: 300)
                    DeviceLiveMirrorFullscreenSheet(device: phone, displayName: phone.name,
                                                    privacyMode: false, previewStore: preview)
                }
                .frame(width: CGFloat(width), height: 820)
                .background(dark ? Color.black : Color.white)
                .environment(app)
                .environment(\.colorScheme, dark ? .dark : .light)
                let host = NSHostingView(rootView: root)
                host.frame = CGRect(x: 0, y: 0, width: CGFloat(width), height: 820)
                let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = host
                defer { window.contentView = nil; window.orderOut(nil) }
                try await Task.sleep(for: .milliseconds(75))
                host.layoutSubtreeIfNeeded()
                XCTAssertEqual(preview.wiredControl.phase, .idle)
                XCTAssertNil(preview.wiredControl.targetID)
                let directory = URL(fileURLWithPath: "/tmp/ipabuilder-preview-check", isDirectory: true)
                if FileManager.default.fileExists(atPath: directory.path) {
                    let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                        .write(to: directory.appendingPathComponent("preview-\(width)-\(dark).png"))
                }
            }
        }
    }

    /// 用临时应答进程模拟手机，检查操控态不会降低画面亮度，且关闭输入后视频继续刷新。
    func testControlKeepsPreviewBrightnessAndReturnsToViewingAfterIdle() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let script = directory.appendingPathComponent("fixture.py")
        let fixture = """
        import sys, pathlib
        print('{"state":"ready","message":""}',flush=True)
        for line in sys.stdin:
            print('{"state":"ack","message":""}',flush=True)
        pathlib.Path(__file__).with_suffix(".closed").touch()
        """
        try fixture.write(to: script, atomically: true, encoding: .utf8)
        let session = DeviceWiredControl(idleTimeout: .seconds(1), bridgeURL: script)
        let phone = makeDevice(identifier: "control-fixture", name: "测试机", isAvailableNow: true)
        let frames = DeviceLiveFrames.makeStream()
        let preview = DeviceLivePreviewStore(liveFrameProvider: { _ in frames.stream }, wiredControl: session)
        let app = AppStore(inMemoryOnly: true)
        preview.start(for: phone)
        defer { preview.stop(); frames.continuation.finish() }
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: 120, height: 260, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        bitmap.setFillColor(red: 0.8, green: 0.7, blue: 0.4, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: 120, height: 260))
        let first = try XCTUnwrap(bitmap.makeImage())
        frames.continuation.yield(first)
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while !preview.isLive && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let root = DeviceLiveMirrorCard(device: phone, displayName: phone.name, previewStore: preview,
            latestScreenshot: nil,
            onOpenScreenshot: { _ in }, onOpenFullscreen: {}).frame(width: 300, height: 740).environment(app)
        let host = NSHostingView(rootView: root)
        host.frame = CGRect(x: 0, y: 0, width: 300, height: 740)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.orderOut(nil) }
        func centerColor(_ state: String) throws -> NSColor {
            host.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let folder = URL(fileURLWithPath: "/tmp/ipabuilder-preview-check", isDirectory: true)
            if FileManager.default.fileExists(atPath: folder.path) {
                try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                    .write(to: folder.appendingPathComponent("brightness-\(state).png"))
            }
            return try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        }
        try await Task.sleep(for: .milliseconds(75))
        let before = try centerColor("before")
        XCTAssertGreaterThan(before.redComponent, 0.7)
        preview.startControl(for: phone, team: "AAAAAAAAAA", apps: [])
        while session.phase == .starting && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(preview.isControlling)
        try await Task.sleep(for: .milliseconds(100))
        let during = try centerColor("during")
        XCTAssertEqual(before.redComponent, during.redComponent, accuracy: 0.005)
        XCTAssertEqual(before.greenComponent, during.greenComponent, accuracy: 0.005)
        XCTAssertEqual(before.blueComponent, during.blueComponent, accuracy: 0.005)
        try await Task.sleep(for: .milliseconds(450))
        frames.continuation.yield(first)
        preview.sendScroll(at: CGPoint(x: 60, y: 130), deltaX: 0, deltaY: -80, size: CGSize(width: 120, height: 260), device: phone)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(preview.isControlling, "真实操作应重置空闲时间")
        let marker = directory.appendingPathComponent("fixture.closed")
        while !FileManager.default.fileExists(atPath: marker.path) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertEqual(session.phase, .idle)
        XCTAssertTrue(preview.isLive)
        XCTAssertEqual(preview.requestedDeviceID, phone.id)
        let layoutChange = expectation(description: "同尺寸视频帧不应改变外层布局")
        layoutChange.isInverted = true
        withObservationTracking {
            XCTAssertEqual(preview.frameSize, CGSize(width: 120, height: 260))
        } onChange: { layoutChange.fulfill() }
        let next = try XCTUnwrap(bitmap.makeImage())
        frames.continuation.yield(next)
        while preview.frame !== next && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(preview.frame === next)
        await fulfillment(of: [layoutChange], timeout: 0.05)
        preview.stop()
        XCTAssertNil(preview.frameSize)
    }

    /// 现代 USB 真机处于「状态待确认」或「已锁屏」但实况已出帧时，保存当前画面应直接落盘成功。
    func testLiveFrameCaptureSucceedsForUnverifiedAndLockedUSBDevices() async throws {
        let bitmap = try XCTUnwrap(CGContext(
            data: nil, width: 80, height: 160, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        bitmap.setFillColor(red: 0.25, green: 0.55, blue: 0.85, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: 80, height: 160))
        let frame = try XCTUnwrap(bitmap.makeImage())

        for state in [DeviceConnectionState.usbUnverified, DeviceConnectionState.usbLocked] {
            var phone = makeDevice(identifier: "live-save-\(state.rawValue)", name: "测试真机", isAvailableNow: true)
            phone.connectionState = state
            phone.transport = "wired"
            phone.pairingState = "paired"
            XCTAssertFalse(phone.supportsCoreDeviceCommands)
            XCTAssertTrue(phone.supportsLiveStream)

            let frames = DeviceLiveFrames.makeStream()
            let hub = DeviceHubStore(deviceDiscovery: { [phone] })
            hub.livePreview = DeviceLivePreviewStore(liveFrameProvider: { _ in frames.stream })
            await hub.refreshDevices(force: true)
            hub.livePreview.start(for: phone)
            defer {
                hub.livePreview.stop()
                frames.continuation.finish()
            }
            frames.continuation.yield(frame)
            let deadline = ContinuousClock.now.advanced(by: .seconds(4))
            while !hub.livePreview.isLive && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertTrue(hub.livePreview.isLive)

            let (ok, message) = await hub.captureScreenshot(for: phone)
            XCTAssertTrue(ok, "state=\(state.rawValue) 保存实况画面失败：\(message)")
            let saved = try XCTUnwrap(hub.latestScreenshot(forDeviceID: phone.id))
            XCTAssertTrue(FileManager.default.fileExists(atPath: saved.filePath))
            try? FileManager.default.removeItem(atPath: saved.filePath)
        }
    }

    /// 任务在进入 `CaptureSessionGate.acquire()` 前已被取消时，必须立即返回 false 且不占用排队名额。
    func testCaptureSessionGatePreCancelledTaskDoesNotStealOwnership() async {
        let gate = CaptureSessionGate()
        let firstAcquired = await gate.acquire()
        XCTAssertTrue(firstAcquired)

        let cancelledTask = Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            return await gate.acquire()
        }
        let cancelledAcquired = await cancelledTask.value
        XCTAssertFalse(cancelledAcquired)

        gate.release()
        let nextAcquired = await gate.acquire()
        XCTAssertTrue(nextAcquired)
        gate.release()
    }

    /// 前一条指令完成时，尚未松手的滑动应保留起点，已经结束的输入不得重放。
    func testOverlappingGesturesOnlySubmitLiveDrags() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let script = directory.appendingPathComponent("fixture.py")
        let fixture = """
        import sys, json, pathlib, time
        print('{"state":"ready","message":""}', flush=True)
        for line in sys.stdin:
            with pathlib.Path(__file__).with_suffix(".log").open("a") as output:
                print(json.loads(line)["action"], file=output)
            time.sleep(0.05)
            print('{"state":"ack","message":""}', flush=True)
        """
        try fixture.write(to: script, atomically: true, encoding: .utf8)
        let session = DeviceWiredControl(bridgeURL: script)
        let phone = makeDevice(identifier: "gesture-fixture", name: "测试机", isAvailableNow: true)
        session.start(device: phone, team: "AAAAAAAAAA", apps: [])
        defer { session.stop() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        func waitUntilReady() async throws {
            while (session.phase == .starting || session.busy) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(session.phase, .active)
            XCTAssertFalse(session.busy)
        }
        try await waitUntilReady()
        let input = DeviceInputService(channel: session)
        func pointer(_ phase: DeviceInputService.Phase, _ x: CGFloat) {
            input.pointer(phase, at: CGPoint(x: x, y: 100), size: CGSize(width: 200, height: 400),
                          for: phone.physicalIdentityKey)
        }
        pointer(.press, 150)
        pointer(.release, 50)
        XCTAssertTrue(session.busy)
        pointer(.press, 150)
        pointer(.release, 50)
        pointer(.press, 150)
        try await waitUntilReady()
        pointer(.release, 50)
        XCTAssertTrue(session.busy)
        pointer(.press, 100)
        try await waitUntilReady()
        pointer(.release, 100)
        XCTAssertFalse(session.busy)
        let log = try String(contentsOf: directory.appendingPathComponent("fixture.log"), encoding: .utf8)
        XCTAssertEqual(log.split(separator: "\n"), ["drag", "drag"])
    }

    func testControlPrioritizesRunningAppsWithoutDroppingOtherCandidates() {
        let inactive = DeviceInstalledApp(bundleIdentifier: "sample.idle", name: "未运行", version: "1", buildNumber: "1",
                                          isDeveloperApp: false, isRemovable: true)
        var active = inactive
        active.bundleIdentifier = "sample.active"
        active.appURL = "file:///private/var/mobile/Example.app/"
        let processes = [DeviceRunningProcess(pid: 1, executablePath: "/var/mobile/Example.app/Example")]
        XCTAssertEqual(DeviceWiredControl.orderedApps([inactive, active], processes: processes),
                       ["sample.active", "sample.idle"])
    }

    func testWiredControlPrefersDeviceRunnerOverBusinessProject() {
        func profile(_ team: String, _ pattern: String) -> ProvisioningProfileInfo {
            ProvisioningProfileInfo(uuid: UUID().uuidString, name: "测试", teamID: team, teamName: team,
                                    appIDPattern: team + "." + pattern, creationDate: nil,
                                    expirationDate: .distantFuture, profileType: .development,
                                    provisionedDeviceCount: 1, provisionedDeviceUDIDs: ["00000001-ABCDEF0123456789"],
                                    filePath: "")
        }
        let runner = profile("BBBBBBBBBB", "com.ipabuilder.devicecontrol.tbbbbbbbbbb.xctrunner")
        let business = profile("AAAAAAAAAA", "com.example.business")
        var expired = profile("CCCCCCCCCC", "*")
        expired.expirationDate = .distantPast
        var distribution = profile("DDDDDDDDDD", "*")
        distribution.profileType = .adHoc
        let profiles = [business, expired, distribution, runner, runner]
        let options = DeviceWiredControl.localRunnerTeams(udid: "00000001abcdef0123456789",
                                                          profiles: profiles + [profile("CCCCCCCCCC", "*")])
        XCTAssertEqual(options, ["BBBBBBBBBB"])
        XCTAssertTrue(DeviceWiredControl.localRunnerTeams(udid: "other", profiles: profiles).isEmpty)
        var outdated = runner
        outdated.expirationDate = .distantPast
        var wrongType = runner
        wrongType.profileType = .adHoc
        XCTAssertTrue(DeviceWiredControl.localRunnerTeams(udid: "00000001-ABCDEF0123456789",
                                                          profiles: [business, outdated, wrongType]).isEmpty)
    }

    /// 复现 Xcode 27 的独立测试宿主配置，确保启动阶段不会再次安装测试包。
    func testWiredControlUsesInstalledRunnerAndPreservesUnderlyingErrors() async throws {
        let resource = try XCTUnwrap(Bundle.main.url(forResource: "USBControl", withExtension: "bundle"))
        let script = """
        import sys, tempfile, plistlib
        from pathlib import Path
        sys.path.insert(0, sys.argv[1])
        import bridge
        identifier = "com.ipabuilder.devicecontrol.tabcdefghij.xctrunner"
        appInfo = dict(bundleIdentifier=identifier, version="1.0", bundleVersion=bridge.HELPER_BUILD, builtByDeveloper=True)
        assert bridge.compatible_runner([appInfo], identifier)
        assert not bridge.compatible_runner([], identifier)
        assert not bridge.compatible_runner([appInfo], "another")
        assert not bridge.compatible_runner([dict(appInfo, bundleVersion="1")], identifier)
        assert not bridge.compatible_runner([dict(appInfo, builtByDeveloper=False)], identifier)
        import threading, json, subprocess
        from unittest.mock import patch
        with tempfile.TemporaryDirectory(prefix="ipabuilder-consent-") as tmp:
            for build in ["1", "2", "3", "4", "5", bridge.HELPER_BUILD, "999"]:
                data = json.dumps({"result":{"apps":[dict(appInfo, bundleVersion=build)]}})
                result = subprocess.CompletedProcess([], 0, stdout=data)
                with patch.object(bridge.subprocess, "run", return_value=result):
                    try:
                        path, updating = bridge.existing_test(Path(tmp), "fixture", "ABCDEFGHIJ", {})
                    except ValueError:
                        assert build == "999"
                    else:
                        assert build != "999"
                        if build == bridge.HELPER_BUILD:
                            assert not updating and path.is_file()
                            assert plistlib.loads(path.read_bytes())["DeviceControlProbe"]["SystemAttachmentLifetime"] == "keepNever"
                        else:
                            assert updating and path is None
            project = bridge.prepare(Path(tmp))
            for updating in [True, False]:
                with patch.object(bridge, "existing_test", return_value=(None, updating)), patch.object(bridge, "run_stage") as stage, patch.object(bridge, "emit") as emit:
                    bridge.control(project, "platform=iOS,id=fixture", "", 1, None, "ABCDEFGHIJ", [], threading.Event(), 1)
                    stage.assert_not_called()
                    emit.assert_called_once_with("needsInstall", "update" if updating else "install")
        with tempfile.TemporaryDirectory(prefix="ipabuilder-runner-test-") as directory:
            products = Path(directory)
            app = products / "Debug-iphoneos/DeviceControlProbe-Runner.app"
            (app / "PlugIns/DeviceControlProbe.xctest").mkdir(parents=True)
            bundle = "com.ipabuilder.devicecontrol.tabcdefghij.xctrunner"
            (app / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": bundle}))
            manifest = products / "Control.xctestrun"
            target = dict(TestHostPath="host", TestBundlePath="bundle", DependentProductPaths=["host"],
                          TestHostBundleIdentifier=bundle)
            manifest.write_bytes(plistlib.dumps(dict(TestConfigurations=[dict(TestTargets=[target])])))
            try:
                bridge.prepare_installed_test(products, "AAAAAAAAAA", {})
            except ValueError:
                pass
            else:
                raise AssertionError("不应启动其他团队的运行器")
            assert bridge.prepare_installed_test(products, "ABCDEFGHIJ", {"IPA_CONTROL_PORT":"51000"}) == (app, manifest)
            target = plistlib.loads(manifest.read_bytes())["TestConfigurations"][0]["TestTargets"][0]
            assert target["UseDestinationArtifacts"]
            assert target["SystemAttachmentLifetime"] == "keepNever"
            assert target["TestBundleDestinationRelativePath"] == "__TESTHOST__/PlugIns/DeviceControlProbe.xctest"
            assert not {"TestHostPath", "TestBundlePath", "DependentProductPaths"}.intersection(target)
            assert target["EnvironmentVariables"]["IPA_CONTROL_PORT"] == "51000"
            wrapper = "Failed to install or launch the test runner. "
            assert "安装方式" in bridge.build_failure(wrapper + "Root install style is not supported on this device")
            assert "信任" in bridge.build_failure(wrapper + "Developer App Certificate is not trusted")
            assert "解锁" in bridge.build_failure(wrapper + "The device is locked")
        """
        let result = await ShellRunner.run(executable: "/usr/bin/xcrun",
                                           arguments: ["python3", "-I", "-B", "-c", script, resource.path])
        XCTAssertTrue(result.succeeded, result.stderr)
    }

    func testWiredControlShipsRunnerAndRejectsMissingHardwareIdentity() async throws {
        let resource = try XCTUnwrap(Bundle.main.url(forResource: "USBControl", withExtension: "bundle"))
        for name in ["bridge.py", "Runner.swift", "Runner.pbxproj", "Helper60@2x.png", "Helper60@3x.png", "Helper76@2x.png", "Helper83.5@2x.png"] {
            XCTAssertTrue(FileManager.default.isReadableFile(atPath: resource.appendingPathComponent(name).path))
        }
        var target = makeDevice(identifier: "fixture", name: "测试设备", isAvailableNow: true)
        target.udid = ""
        let session = DeviceWiredControl()
        session.start(device: target, team: "", apps: [])
        defer { session.stop() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while session.phase == .starting, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(session.phase, .failed("当前设备缺少有效的硬件 UDID"))
        XCTAssertNil(session.targetID)
    }

    func testDeviceActionScopeStillResolvesOriginalDeviceAfterSelectionChanges() {
        let original = makeDevice(identifier: "device-a", name: "iPhone A", isAvailableNow: true)
        let replacement = makeDevice(identifier: "device-b", name: "iPhone B", isAvailableNow: true)
        let scope = DeviceActionScope(device: original)

        XCTAssertEqual(scope.resolve(in: [replacement, original])?.id, original.id)
        XCTAssertNil(scope.resolve(in: [replacement]))
    }

    func testProfileRemovalSummaryOnlyReportsSuccessWhenEveryRequestedProfileWasRemoved() {
        let partial = DeviceProfileRemovalSummary(requestedCount: 2, removedCount: 1)
        let complete = DeviceProfileRemovalSummary(requestedCount: 2, removedCount: 2)

        XCTAssertFalse(partial.succeeded)
        XCTAssertEqual(partial.failedCount, 1)
        XCTAssertTrue(complete.succeeded)
        XCTAssertEqual(complete.failedCount, 0)
    }

    func testSandboxDirectoryLoadGuardRejectsResultsFromSupersededDirectory() {
        var guardState = DeviceSandboxDirectoryLoadGuard()
        let documentsRequest = guardState.begin(directory: "Documents")
        let libraryRequest = guardState.begin(directory: "Library")

        XCTAssertFalse(guardState.shouldApply(documentsRequest))
        XCTAssertTrue(guardState.shouldApply(libraryRequest))
    }

    func testSandboxPreviewFilesCleanupRemovesTrackedTemporaryDirectory() throws {
        var previewFiles = DeviceSandboxPreviewFiles()
        let directory = previewFiles.createDirectory()
        let sample = directory.appendingPathComponent("preview.txt")
        try Data("preview".utf8).write(to: sample)

        XCTAssertTrue(FileManager.default.fileExists(atPath: sample.path))
        previewFiles.cleanup()
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testBuildWorkbenchUsesStackedLayoutForMinimumWindowWidth() {
        XCTAssertEqual(BuildWorkbenchLayoutMode.resolve(availableWidth: 780), .stacked)
        XCTAssertEqual(BuildWorkbenchLayoutMode.resolve(availableWidth: 800), .split)
        XCTAssertEqual(BuildWorkbenchLayoutMode.resolve(availableWidth: 1_200), .split)
    }

    func testToastTextNormalizerStripsLeadingEmojiOnly() {
        XCTAssertEqual(ToastTextNormalizer.normalized("⚠️ 真机已断开连接：QA_iPhoneX"), "真机已断开连接：QA_iPhoneX")
        XCTAssertEqual(ToastTextNormalizer.normalized("✅ 重签成功"), "重签成功")
        XCTAssertEqual(ToastTextNormalizer.normalized("  ❌  推送失败"), "推送失败")
        // 正文中的数字、书名号、普通中文不能被误删。
        XCTAssertEqual(ToastTextNormalizer.normalized("3 台真机安装成功"), "3 台真机安装成功")
        XCTAssertEqual(ToastTextNormalizer.normalized("「COOLFLY」打包成功"), "「COOLFLY」打包成功")
        XCTAssertEqual(ToastTextNormalizer.normalized(""), "")
    }

    /// 采集会话闸门必须严格串行：新会话要等旧会话彻底释放。
    func testCaptureSessionGateSerializesSessions() async {
        let gate = CaptureSessionGate()
        let first = await gate.acquire()
        XCTAssertTrue(first)

        let grantedBeforeRelease = expectation(description: "释放前不应获得闸门")
        grantedBeforeRelease.isInverted = true
        let second = Task { () -> Bool in
            let granted = await gate.acquire()
            if granted { grantedBeforeRelease.fulfill() }
            return granted
        }

        await fulfillment(of: [grantedBeforeRelease], timeout: 0.4)
        gate.release()

        let granted = await second.value
        XCTAssertTrue(granted, "旧会话释放后，新会话应获得闸门")
        gate.release()
    }

    func testLiveOverviewOnConnectedDeviceWhenRequested() async throws {
        guard let identifier = ProcessInfo.processInfo.environment["IPABUILDER_TEST_PREVIEW_DEVICE"],
              !identifier.isEmpty else {
            throw XCTSkip("设置目标真机后运行连续取帧验证。")
        }
        let store = DeviceLivePreviewStore()
        let devices = await DeviceInstallService.listConnectedDevices()
        let device = try XCTUnwrap(devices.first { device in
            device.isAvailableNow && [device.identifier, device.udid, device.name].contains(identifier)
        })
        store.start(for: device)
        defer { store.stop() }
        let startupDeadline = ContinuousClock.now.advanced(by: .seconds(15))
        while store.hasIntent, store.frame == nil, ContinuousClock.now < startupDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        var previous = try XCTUnwrap(store.frame, "当前实况状态为 \(store.phase)")
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        var updates = 0
        while ContinuousClock.now < deadline {
            if let frame = store.frame, frame !== previous {
                previous = frame
                updates += 1
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        Logger(subsystem: "IPABuilderTests", category: "LivePreview").notice("工作台实况两秒更新帧数 \(updates)")
        XCTAssertGreaterThanOrEqual(updates, 24, "请在真机播放动态画面后执行连续取帧验证。")
    }

    /// 实测 macOS 27 + iPhone X：CoreMediaIO 的 localizedName 是设备真实名 "QA_iPhoneX"，
    /// 而列表里老机型只能用型号名 "iPhone X" 兜底，两者必须互为子串才能匹配上。
    func testScreenSourceNameKeyMatchesRenamedDeviceAndModelFallback() {
        let renamed = DeviceNativeScreenStream.nameKey("QA_iPhoneX")
        let modelFallback = DeviceNativeScreenStream.nameKey("iPhone X")
        XCTAssertTrue(renamed.contains(modelFallback))
        XCTAssertTrue(
            DeviceNativeScreenStream.nameKey("QA_iPhone17")
                .contains(DeviceNativeScreenStream.nameKey("iPhone 17"))
        )
        XCTAssertFalse(modelFallback.contains(DeviceNativeScreenStream.nameKey("iPhone 17")))
    }

    /// ECID 需要同时支持十六进制与十进制两种 uniqueID 形态。
    func testEcidIdentifiersCoverHexAndDecimalForms() {
        let keys = DeviceNativeScreenStream.ecidIdentifiers("0x123456789ABCD")
        XCTAssertEqual(keys, ["123456789abcd", "320255973501901"])
        XCTAssertTrue(DeviceNativeScreenStream.ecidIdentifiers("").isEmpty)
        XCTAssertTrue(DeviceNativeScreenStream.ecidIdentifiers("not-an-ecid").isEmpty)
    }

    /// 实测 iPhone X（iOS 16）对 devicectl process 一律返回 1014：能力缺失，不能提示用户重试。
    func testLegacyDeviceProcessControlErrorExplainsMissingCapability() {
        let device = makeDevice(identifier: "legacy", name: "iPhone X", isAvailableNow: true)
        let message = DeviceHubService.friendlyProcessControlError(
            rawOutput: "ERROR: This device does not support acquiring a usage assertion. (com.apple.dt.CoreDeviceError error 1014 (0x3F6))",
            exitCode: 1,
            device: device
        )
        XCTAssertTrue(message.contains("iOS 17"), "应说明能力下限，实际：\(message)")
        XCTAssertFalse(message.lowercased().contains("retry"), "能力缺失不应提示重试")
    }

    /// iOS 17+ 锁屏返回 4016：这是可恢复状态，提示解锁即可。
    func testLockedCoreDeviceProcessErrorAsksUserToUnlock() {
        let device = makeDevice(identifier: "modern", name: "iPhone 17", isAvailableNow: true)
        let message = DeviceHubService.friendlyProcessControlError(
            rawOutput: "ERROR: The device is not able to fulfill the requested usage assertion requirements. (com.apple.dt.CoreDeviceError error 4016 (0xFB0))",
            exitCode: 1,
            device: device
        )
        XCTAssertTrue(message.contains("解锁"), "应提示解锁，实际：\(message)")
    }

    @MainActor
    func testIdlePairedTunnelRequiresExplicitLockEvidence() async throws {
        let serial = "000081500000000000000123"
        let usb = USBConnectedIOSHardware(rawSerialNumber: serial, normalizedUDID: "00008150-0000000000000123",
                                         productName: "iPhone", productID: 1, bcdDevice: 0)
        let json = """
        {"result":{"devices":[{"identifier":"QA-CORE","hardwareProperties":{"udid":"00008150-0000000000000123",
        "reality":"physical","platform":"iOS","deviceType":"iPhone","marketingName":"iPhone 17"},
        "deviceProperties":{"name":"QA Phone","bootState":"booted","osVersionNumber":"27.2.1"},
        "connectionProperties":{"transportType":"wired","tunnelState":"disconnected","pairingState":"paired"}}]}}
        """
        let data = Data(json.utf8)
        let initial = DeviceInstallService.parseDevicesJSON(data, attachedUSBDevices: [usb])
        XCTAssertEqual(initial.first?.connectionState, .usbUnverified)
        XCTAssertTrue(initial.first?.supportsLiveStream == true)
        let unlocked = await DeviceInstallService.resolvePairedUSBDevices(initial) { _ in false }
        XCTAssertEqual(unlocked.first?.connectionState, .coreDeviceReady)
        XCTAssertNil(unlocked.first?.controlBlockReason)
        let locked = await DeviceInstallService.resolvePairedUSBDevices(unlocked) { _ in true }
        XCTAssertEqual(locked.first?.connectionState, .usbLocked)
        let timeout = await DeviceInstallService.resolvePairedUSBDevices(initial) { _ in nil }
        XCTAssertEqual(timeout.first?.connectionState, .usbUnverified)
        XCTAssertFalse(try XCTUnwrap(timeout.first).supportsCoreDeviceCommands)
        let offline = DeviceInstallService.parseDevicesJSON(data)
        let untouched = await DeviceInstallService.resolvePairedUSBDevices(offline) { _ in
            XCTFail("离线记录不允许触发设备探测")
            return false
        }
        XCTAssertEqual(untouched.first?.connectionState, .offline)
    }

    func testControlChecksConnectionBeforeSigningOrLaunchingBridge() throws {
        var phone = makeDevice(identifier: "legacy", name: "旧手机", isAvailableNow: true)
        XCTAssertNil(phone.controlBlockReason)
        phone.osVersion = "16.7"
        XCTAssertNotNil(phone.controlBlockReason)
        phone.osVersion = ""
        phone.connectionState = .legacyUSBConnected
        let reason = try XCTUnwrap(phone.controlBlockReason)
        XCTAssertTrue(reason.contains("传统 USB"))
        let session = DeviceWiredControl(bridgeURL: nil)
        session.start(device: phone, team: "ABCDEFGHIJ", apps: [], install: true)
        XCTAssertEqual(session.phase, .failed(reason))
        phone.connectionState = .usbNeedsTrust
        XCTAssertTrue(phone.controlBlockReason?.contains("信任") == true)
        phone.connectionState = .usbLocked
        XCTAssertTrue(phone.controlBlockReason?.contains("解锁") == true)
        phone.connectionState = .coreDeviceReady
        phone.developerModeDisabled = true
        XCTAssertTrue(phone.controlBlockReason?.contains("开发者模式") == true)
        phone.developerModeDisabled = false
        phone.transport = "localNetwork"
        XCTAssertNotNil(phone.controlBlockReason)
    }

    func testLegacyScreenshotUsesOnlyCurrentDeviceLiveFrame() async throws {
        var phone = makeDevice(identifier: "legacy", name: "测试机", isAvailableNow: true)
        phone.connectionState = .legacyUSBConnected
        phone.udid = String(repeating: "1", count: 40)
        let hub = DeviceHubStore()
        hub.devices = [phone]
        let frames = DeviceLiveFrames.makeStream()
        let preview = DeviceLivePreviewStore(transientPreviewProvider: { _ in
            XCTFail("传统 USB 不应调用系统截屏")
            return DeviceTransientPreviewResult(succeeded: false, data: nil, message: "不支持")
        }, liveFrameProvider: { _ in frames.stream })
        hub.livePreview = preview
        await preview.loadIdlePreviewIfNeeded(for: phone, force: true)
        XCTAssertFalse(preview.isRefreshingIdlePreview)
        preview.start(for: phone)
        defer {
            preview.stop()
            frames.continuation.finish()
            hub.clearScreenshots(forDeviceID: phone.id)
        }
        let context = try XCTUnwrap(CGContext(data: nil, width: 12, height: 24, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        frames.continuation.yield(try XCTUnwrap(context.makeImage()))
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !preview.isLive && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        var other = phone
        other.udid = String(repeating: "2", count: 40)
        XCTAssertNil(preview.currentFrame(for: other))
        let mismatch = await hub.captureScreenshot(for: other)
        XCTAssertFalse(mismatch.0)
        let result = await hub.captureScreenshot(for: phone)
        XCTAssertTrue(result.0, result.1)
        let shot = try XCTUnwrap(hub.latestScreenshot(forDeviceID: phone.id))
        XCTAssertEqual(NSImage(contentsOfFile: shot.filePath)?.size, CGSize(width: 12, height: 24))
        preview.stop()
        let stopped = await hub.captureScreenshot(for: phone)
        XCTAssertFalse(stopped.0)
        XCTAssertEqual(hub.capturedScreenshots.count, 1)
    }

    /// 老机型必须被 UI 判定为不支持远程进程控制。
    func testLegacyDeviceDoesNotAdvertiseRemoteProcessControl() {
        var legacy = makeDevice(identifier: "usb:legacy", name: "iPhone X", isAvailableNow: true)
        legacy.transport = "wired"
        legacy.connectionState = .legacyUSBConnected
        XCTAssertFalse(legacy.supportsRemoteProcessControl)

        let modern = makeDevice(identifier: "modern", name: "iPhone 17", isAvailableNow: true)
        XCTAssertTrue(modern.supportsRemoteProcessControl)
    }

    func testInspectionBoundsSlowProcessesAndKeepsSuccessfulOutput() async {
        let normal = await ShellRunner.inspect(executable: "/usr/bin/printf", arguments: ["配置完成"], timeout: .seconds(3))
        XCTAssertTrue(normal.succeeded)
        XCTAssertEqual(normal.stdout, "配置完成")
        let start = ContinuousClock.now
        let slow = await ShellRunner.inspect(executable: "/bin/sleep", arguments: ["10"], timeout: .milliseconds(120))
        XCTAssertEqual(slow.exitCode, 124)
        XCTAssertLessThan(start.duration(to: .now), .seconds(3))
        let work = Task { await ShellRunner.inspect(executable: "/bin/sleep", arguments: ["10"], timeout: .seconds(20)) }
        work.cancel()
        let result = await work.value
        XCTAssertEqual(result.exitCode, 130)
    }

    func testConflictingDeviceHandlesAndOverlappingInstallsAreRejected() async throws {
        let hub = DeviceHubStore()
        var first = makeDevice(identifier: "collision", name: "测试一", isAvailableNow: true)
        first.udid = "11111111-1111111111111111"
        var other = first
        other.udid = "22222222-2222222222222222"
        let rejected = await hub.batchInstall(ipaPath: "", to: [first, other])
        XCTAssertEqual(rejected.count, 2)
        XCTAssertTrue(rejected.allSatisfy { !$0.succeeded && $0.message.contains("标识冲突") })
        hub.isBatchInstalling = true
        let duplicate = await hub.batchInstall(ipaPath: "", to: [first, first])
        XCTAssertEqual(duplicate.count, 1)
        XCTAssertTrue(try XCTUnwrap(duplicate.first).message.contains("等待完成"))
        XCTAssertTrue(hub.isBatchInstalling)
        XCTAssertTrue(hub.batchInstallStatuses.isEmpty)
    }

    func testSourceSelectionRejectsAmbiguousAndUnrelatedScreens() throws {
        let sources = [("random", "Test Phone"), ("target", "Test_Phone")]
        XCTAssertThrowsError(try DeviceNativeScreenStream.matchingSource(
            in: sources, udid: "unknown", ecidKeys: [], name: "testphone"))
        XCTAssertEqual(try DeviceNativeScreenStream.matchingSource(
            in: sources, udid: "target", ecidKeys: [], name: "testphone"), 1)
        XCTAssertNil(try DeviceNativeScreenStream.matchingSource(
            in: [("random", "Phone 17 Pro")], udid: "unknown", ecidKeys: [], name: "phone17"))
        XCTAssertEqual(try DeviceNativeScreenStream.matchingSource(
            in: [("random", "Test Phone")], udid: "unknown", ecidKeys: [], name: "testphone"), 0)
    }

    func testPreviewRequiresAvailableUSBDeviceAndAcceptsOlderSnapshots() {
        var phone = makeDevice(identifier: "old", name: "测试机", isAvailableNow: true)
        phone.connectionState = .offline
        XCTAssertTrue(phone.supportsLiveStream)
        phone.transport = "localNetwork"
        XCTAssertFalse(phone.supportsLiveStream)
        phone.transport = "wired"
        phone.connectionState = .coreDeviceReady
        phone.isAvailableNow = false
        XCTAssertFalse(phone.supportsLiveStream)
    }

    func testLivePreviewAudioIsOptIn() {
        XCTAssertFalse(DeviceLivePreviewStore().isAudioEnabled)
        let control = LivePreviewAudioControl()
        XCTAssertFalse(control.isEnabled)
        control.setEnabled(false)
        XCTAssertFalse(control.isEnabled)
        control.setEnabled(true)
        XCTAssertTrue(control.isEnabled)
    }

    /// 模拟连续换机启停，验证采集任务全部退出且旧画面不会被展示。
    func testThirtyPreviewSessionsReleaseEveryStream() async throws {
        let finished = expectation(description: "全部视频流收到结束通知")
        finished.expectedFulfillmentCount = 30
        let frame = try XCTUnwrap(CGContext(data: nil, width: 12, height: 24, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage())
        let store = DeviceLivePreviewStore(liveFrameProvider: { _ in
            DeviceLiveFrames(bufferingPolicy: .bufferingNewest(1)) { continuation in
                continuation.onTermination = { _ in finished.fulfill() }
                continuation.yield(frame)
            }
        })
        for index in 0..<30 {
            let device = makeDevice(identifier: "qa-\(index)", name: "测试机", isAvailableNow: true)
            store.start(for: device)
            let deadline = ContinuousClock.now.advanced(by: .seconds(1))
            while !store.isLive && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(3)) }
            XCTAssertTrue(store.isLive)
            XCTAssertEqual(store.requestedDeviceID, device.id)
            store.stop()
            XCTAssertNil(store.frame)
            XCTAssertFalse(store.isAudioEnabled)
        }
        await fulfillment(of: [finished], timeout: 3)
    }

    func testLiveOverviewRefreshesFramesFromSelectedDeviceUntilStopped() async throws {
        let device = makeDevice(identifier: "screen-device", name: "测试设备", isAvailableNow: true)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 12, pixelsHigh: 24, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        let frame = try XCTUnwrap(bitmap.cgImage)
        let frames = DeviceLiveFrames.makeStream(bufferingPolicy: .bufferingNewest(1))
        let started = expectation(description: "仅打开一次选中设备的视频流")
        started.assertForOverFulfill = true
        let store = DeviceLivePreviewStore(transientPreviewProvider: { _ in
            XCTFail("打开实况时不应调用静帧接口")
            return DeviceTransientPreviewResult(succeeded: false, data: nil, message: "")
        }, liveFrameProvider: { target in
            XCTAssertEqual(target.id, device.id)
            started.fulfill()
            return frames.stream
        })
        store.start(for: device)
        store.start(for: device)
        await fulfillment(of: [started], timeout: 3)
        frames.continuation.yield(frame)
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !store.isLive, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(store.phase, .live(width: 12, height: 24))
        store.stop()
        frames.continuation.yield(frame)
        frames.continuation.finish()
        await Task.yield()
        XCTAssertEqual(store.phase, .idle)
        XCTAssertNil(store.frame)
        XCTAssertFalse(store.hasIntent)
    }

    /// 设备短暂掉线（拔线/休眠）只是暂停，用户意图保留；同硬件重新出现即自动续流。
    func testLiveOverviewPausesAndResumesWhenSameHardwareReconnects() async throws {
        let hardwareUDID = "00008150-00123456789ABCDE"
        let device = ConnectedIOSDevice(
            identifier: "device-a",
            udid: hardwareUDID,
            name: "设备 A",
            model: "iPhone 17",
            osVersion: "27.2",
            transport: "wired",
            isAvailableNow: true,
            connectionState: .coreDeviceReady
        )
        let resumed = expectation(description: "同硬件重插后自动续流")
        let first = DeviceLiveFrames.makeStream()
        let second = DeviceLiveFrames.makeStream()
        let store = DeviceLivePreviewStore(liveFrameProvider: { target in
            if target.id == device.id {
                resumed.fulfill()
                return first.stream
            }
            return second.stream
        })
        store.start(for: device)
        await fulfillment(of: [resumed], timeout: 3)

        let image = try XCTUnwrap(CGContext(data: nil, width: 12, height: 24, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage())
        first.continuation.yield(image)
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !store.isLive && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(store.frame)
        store.switchDeviceIfRequested(to: nil, available: [])
        XCTAssertNil(store.frame)
        XCTAssertNil(store.frameSize)
        XCTAssertTrue(store.hasIntent, "掉线不应清空用户意图")
        guard case .unavailable = store.phase else {
            return XCTFail("掉线后应暂停并提示，实际为 \(store.phase)")
        }

        // 同一物理硬件（UDID 不变）以新的 CoreDevice 句柄重新出现。
        var reconnected = device
        reconnected.identifier = "device-a-new-handle"
        reconnected.udid = device.udid
        XCTAssertEqual(reconnected.physicalIdentityKey, device.physicalIdentityKey)
        store.switchDeviceIfRequested(to: reconnected, available: [reconnected])
        XCTAssertEqual(store.requestedDeviceID, reconnected.id)
        XCTAssertTrue(store.hasIntent)
    }

    /// 自动刷新发现的另一台设备不得悄悄劫持正在进行的实况。
    func testLiveOverviewDoesNotMigrateOnBackgroundRefreshForOtherDevice() async throws {
        let target = makeDevice(identifier: "device-live", name: "实况机", isAvailableNow: true)
        let other = makeDevice(identifier: "device-other", name: "另一台", isAvailableNow: true)
        let started = expectation(description: "目标设备已开流")
        let store = DeviceLivePreviewStore(liveFrameProvider: { _ in
            started.fulfill()
            return DeviceLiveFrames.makeStream().stream
        })
        store.start(for: target)
        await fulfillment(of: [started], timeout: 3)

        store.switchDeviceIfRequested(to: other, available: [target, other])
        XCTAssertEqual(store.requestedDeviceID, target.id, "后台刷新不应切换实况目标")
    }

    func testLiveOverviewDiscardsLateFailureAfterDeviceSwitch() async throws {
        let previous = makeDevice(identifier: "first", name: "设备一", isAvailableNow: true)
        let current = makeDevice(identifier: "second", name: "设备二", isAvailableNow: true)
        let started = expectation(description: "首台设备已打开视频流")
        let first = DeviceLiveFrames.makeStream()
        let second = DeviceLiveFrames.makeStream()
        let store = DeviceLivePreviewStore(liveFrameProvider: { device in
            if device.id == previous.id {
                started.fulfill()
                return first.stream
            }
            return second.stream
        })
        store.start(for: previous)
        await fulfillment(of: [started], timeout: 3)
        store.switchDeviceIfRequested(to: current, available: [current], userInitiated: true)
        first.continuation.finish(throwing: NSError(domain: "PreviewTest", code: 1))
        second.continuation.finish(throwing: NSError(
            domain: "PreviewTest", code: 2, userInfo: [NSLocalizedDescriptionKey: current.name]
        ))
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while store.hasIntent, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(store.phase, .unavailable(current.name))
        XCTAssertNil(store.frame)
        XCTAssertFalse(store.hasIntent)
    }

    func testDeviceOverviewStacksMirrorAboveHardwareForNarrowDetailWidth() {
        XCTAssertEqual(DeviceOverviewLayoutMode.resolve(availableWidth: 840), .stacked)
        XCTAssertEqual(DeviceOverviewLayoutMode.resolve(availableWidth: 936), .sideBySide)
        XCTAssertEqual(DeviceOverviewLayoutMode.resolve(availableWidth: 1_120), .sideBySide)
    }

    func testDeviceMirrorMetricsPreserveIPadAspectRatioWithoutVerticalLetterboxing() {
        let metrics = DeviceMirrorMetrics.resolve(
            frameSize: CGSize(width: 2_048, height: 2_732),
            model: "iPad Pro"
        )

        XCTAssertEqual(metrics.displaySize.width, 250, accuracy: 0.01)
        XCTAssertEqual(metrics.displaySize.height, 333.5, accuracy: 0.5)
        XCTAssertEqual(metrics.outerSize.width, 270, accuracy: 0.01)
        XCTAssertEqual(metrics.outerSize.height, 353.5, accuracy: 0.5)
    }

    func testDeviceMirrorMetricsMatchPhoneScreenRatioWithoutSideBars() {
        let metrics = DeviceMirrorMetrics.resolve(
            frameSize: CGSize(width: 1_206, height: 2_622),
            model: "iPhone 17"
        )

        XCTAssertEqual(
            metrics.displaySize.width / metrics.displaySize.height,
            1_206.0 / 2_622.0,
            accuracy: 0.0001
        )
    }

    func testIdlePreviewUsesTransientSnapshotWithoutStartingLiveSession() async throws {
        let representation = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: 120,
                pixelsHigh: 262,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        let pngData = try XCTUnwrap(representation.representation(using: .png, properties: [:]))
        let device = makeDevice(
            identifier: "device-preview",
            name: "Preview iPhone",
            isAvailableNow: true
        )
        let store = DeviceLivePreviewStore(
            transientPreviewProvider: { _ in
                DeviceTransientPreviewResult(
                    succeeded: true,
                    data: pngData,
                    message: "已读取当前设备画面。"
                )
            }
        )

        await store.loadIdlePreviewIfNeeded(for: device)

        XCTAssertNotNil(store.idleImage)
        XCTAssertEqual(store.idlePreviewDeviceID, device.id)
        XCTAssertNil(store.idlePreviewMessage)
        XCTAssertFalse(store.isRefreshingIdlePreview)
        XCTAssertFalse(store.isLive)
        XCTAssertFalse(store.hasIntent)
    }

    func testIdlePreviewFailureKeepsLiveSessionIdleAndExposesReason() async {
        let device = makeDevice(
            identifier: "device-preview-failure",
            name: "Offline Preview iPhone",
            isAvailableNow: true
        )
        let store = DeviceLivePreviewStore(
            transientPreviewProvider: { _ in
                DeviceTransientPreviewResult(
                    succeeded: false,
                    data: nil,
                    message: "设备当前不可读取"
                )
            }
        )

        await store.loadIdlePreviewIfNeeded(for: device)

        XCTAssertNil(store.idleImage)
        XCTAssertEqual(store.idlePreviewMessage, "设备当前不可读取")
        XCTAssertFalse(store.isRefreshingIdlePreview)
        XCTAssertFalse(store.isLive)
        XCTAssertFalse(store.hasIntent)
    }

    func testHandheldDeviceFamilyResolutionKeepsPhoneTabletAndIPodDistinct() {
        XCTAssertEqual(
            AppleHandheldDeviceFamily.resolve(
                deviceType: "iPhone",
                productType: "iPhone18,3",
                marketingName: "iPhone 17"
            ),
            .iphone
        )
        XCTAssertEqual(
            AppleHandheldDeviceFamily.resolve(
                deviceType: "iPad",
                productType: "iPad16,4",
                marketingName: "iPad Pro"
            ),
            .ipad
        )
        XCTAssertEqual(
            AppleHandheldDeviceFamily.resolve(
                deviceType: "iPod touch",
                productType: "iPod9,1",
                marketingName: "iPod touch"
            ),
            .ipodTouch
        )
        XCTAssertEqual(AppleHandheldDeviceFamily.iphone.installFamilyCode, 1)
        XCTAssertEqual(AppleHandheldDeviceFamily.ipodTouch.installFamilyCode, 1)
        XCTAssertEqual(AppleHandheldDeviceFamily.ipad.installFamilyCode, 2)
    }

    func testIPADeviceFamilyMismatchBlocksInstallBeforeCLIExecution() {
        var iPad = makeDevice(identifier: "ipad-family", name: "QA iPad", isAvailableNow: true)
        iPad.handheldFamily = .ipad
        iPad.model = "iPad Pro"
        let policy = IPAInstallPolicy(
            isEnterpriseAllDevices: true,
            hasEmbeddedProfile: true,
            minimumOSVersion: "15.0",
            supportedDeviceFamilies: [1]
        )

        let eligibility = DeviceInstallService.evaluateEligibility(
            device: iPad,
            policy: policy,
            fallbackIsAppStore: false
        )

        XCTAssertFalse(eligibility.canInstall)
        XCTAssertEqual(eligibility.badgeText, "设备类型不匹配")
        XCTAssertTrue(eligibility.blockingReason?.contains("iPhone / iPod touch") == true)
    }

    func testUniversalDeviceFamilyAllowsIPhoneAndIPadInstallation() {
        var iPhone = makeDevice(identifier: "iphone-family", name: "QA iPhone", isAvailableNow: true)
        iPhone.handheldFamily = .iphone
        var iPad = makeDevice(identifier: "ipad-family-universal", name: "QA iPad", isAvailableNow: true)
        iPad.handheldFamily = .ipad
        let policy = IPAInstallPolicy(
            isEnterpriseAllDevices: true,
            hasEmbeddedProfile: true,
            minimumOSVersion: "15.0",
            supportedDeviceFamilies: [1, 2]
        )

        XCTAssertTrue(
            DeviceInstallService.evaluateEligibility(
                device: iPhone,
                policy: policy,
                fallbackIsAppStore: false
            ).canInstall
        )
        XCTAssertTrue(
            DeviceInstallService.evaluateEligibility(
                device: iPad,
                policy: policy,
                fallbackIsAppStore: false
            ).canInstall
        )
    }

    func testPhoneOnlyDeviceFamilyAllowsIPhoneButBlocksIPad() {
        var iPhone = makeDevice(identifier: "iphone-only", name: "QA iPhone", isAvailableNow: true)
        iPhone.handheldFamily = .iphone
        var iPad = makeDevice(identifier: "ipad-phone-only", name: "QA iPad", isAvailableNow: true)
        iPad.handheldFamily = .ipad
        let policy = IPAInstallPolicy(
            isEnterpriseAllDevices: true,
            hasEmbeddedProfile: true,
            minimumOSVersion: "15.0",
            supportedDeviceFamilies: [1]
        )

        XCTAssertTrue(
            DeviceInstallService.evaluateEligibility(
                device: iPhone,
                policy: policy,
                fallbackIsAppStore: false
            ).canInstall
        )
        XCTAssertFalse(
            DeviceInstallService.evaluateEligibility(
                device: iPad,
                policy: policy,
                fallbackIsAppStore: false
            ).canInstall
        )
    }

    func testTabletOnlyDeviceFamilyBlocksIPhone() {
        var iPhone = makeDevice(identifier: "iphone-tablet-only", name: "QA iPhone", isAvailableNow: true)
        iPhone.handheldFamily = .iphone
        let policy = IPAInstallPolicy(
            isEnterpriseAllDevices: true,
            hasEmbeddedProfile: true,
            minimumOSVersion: "15.0",
            supportedDeviceFamilies: [2]
        )

        let eligibility = DeviceInstallService.evaluateEligibility(
            device: iPhone,
            policy: policy,
            fallbackIsAppStore: false
        )

        XCTAssertFalse(eligibility.canInstall)
        XCTAssertEqual(eligibility.badgeText, "设备类型不匹配")
        XCTAssertTrue(eligibility.blockingReason?.contains("iPad") == true)
    }

    func testReadInstallPolicyExtractsUIDeviceFamilyFromPackagedIPA() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("ipabuilder-family-fixture-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        let payload = root.appendingPathComponent("Payload", isDirectory: true)
        let appBundle = payload.appendingPathComponent("FamilyFixture.app", isDirectory: true)
        try fileManager.createDirectory(at: appBundle, withIntermediateDirectories: true)
        let infoPlist: [String: Any] = [
            "CFBundleIdentifier": "com.example.familyfixture",
            "MinimumOSVersion": "16.0",
            "UIDeviceFamily": [1, 2]
        ]
        let infoData = try PropertyListSerialization.data(
            fromPropertyList: infoPlist,
            format: .binary,
            options: 0
        )
        try infoData.write(to: appBundle.appendingPathComponent("Info.plist"))

        let ipaURL = root.appendingPathComponent("FamilyFixture.ipa")
        let archiveResult = await ShellRunner.run(
            executable: "/usr/bin/ditto",
            arguments: [
                "-c",
                "-k",
                "--sequesterRsrc",
                "--keepParent",
                payload.path,
                ipaURL.path
            ]
        )
        XCTAssertTrue(archiveResult.succeeded, archiveResult.combinedOutput)

        let policy = await DeviceInstallService.readInstallPolicy(forIPAAt: ipaURL.path)
        XCTAssertEqual(policy?.minimumOSVersion, "16.0")
        XCTAssertEqual(policy?.supportedDeviceFamilies, Set([1, 2]))
    }

    func testDeviceInputServiceValidatesScroll() {
        let channel = InputRecorder()
        let input = DeviceInputService(channel: channel)
        let size = CGSize(width: 240, height: 520)

        input.scroll(at: CGPoint(x: 120, y: 260), deltaX: 2, deltaY: 3, size: size, for: "phone")
        XCTAssertTrue(channel.events.isEmpty)

        input.scroll(at: CGPoint(x: 120, y: 260), deltaX: 0, deltaY: -120, size: size, for: "phone")

        XCTAssertEqual(channel.events.count, 1)
        if case let .scroll(start, end, recordedSize, duration) = channel.events.first {
            XCTAssertEqual(recordedSize, size)
            XCTAssertEqual(start.x, 0.5, accuracy: 0.01)
            XCTAssertLessThan(end.y, start.y)
            XCTAssertGreaterThanOrEqual(duration, 0.14)
        } else {
            XCTFail("应生成滚动事件")
        }

        input.pointer(.press, at: CGPoint(x: 60, y: 60), size: size, for: "phone")
        let countBefore = channel.events.count
        input.scroll(at: CGPoint(x: 120, y: 260), deltaX: 0, deltaY: -80, size: size, for: "phone")
        XCTAssertEqual(channel.events.count, countBefore)
        input.cancel()
    }

    func testWiredControlCapturesStderrAndExitsWithoutStoppingPreview() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let crashScript = directory.appendingPathComponent("crash.py")
        try "import sys\nprint('mock fatal stderr', file=sys.stderr, flush=True)\nsys.exit(1)\n"
            .write(to: crashScript, atomically: true, encoding: .utf8)
        let phone = makeDevice(identifier: "stderr-fixture", name: "测试机", isAvailableNow: true)
        let crashSession = DeviceWiredControl(bridgeURL: crashScript)
        crashSession.start(device: phone, team: "AAAAAAAAAA", apps: [])
        defer { crashSession.stop() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while crashSession.phase == .starting && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        if case let .failed(message) = crashSession.phase {
            XCTAssertTrue(message.contains("mock fatal stderr"), "应保留桥接 stderr 诊断，实际：\(message)")
        } else {
            XCTFail("期望失败态，实际：\(crashSession.phase)")
        }

        let okScript = directory.appendingPathComponent("ok.py")
        let fixture = """
        import sys, json, pathlib
        print('{"state":"ready","message":""}', flush=True)
        for line in sys.stdin:
            data = json.loads(line)
            with pathlib.Path(__file__).with_suffix(".log").open("a") as out:
                print(data["action"], file=out)
            print('{"state":"ack","message":""}', flush=True)
        """
        try fixture.write(to: okScript, atomically: true, encoding: .utf8)
        let session = DeviceWiredControl(bridgeURL: okScript)
        let frames = DeviceLiveFrames.makeStream()
        let preview = DeviceLivePreviewStore(liveFrameProvider: { _ in frames.stream }, wiredControl: session)
        preview.start(for: phone)
        defer { preview.stop(); frames.continuation.finish() }
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 120, height: 260, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        frames.continuation.yield(try XCTUnwrap(ctx.makeImage()))
        while !preview.isLive && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }

        preview.startControl(for: phone, team: "AAAAAAAAAA", apps: [])
        while session.phase == .starting && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(preview.isControlling)

        preview.cancelActiveGesture()
        XCTAssertTrue(preview.isControlling, "失焦仅取消在途手势，不应断开操控会话")

        preview.sendScroll(at: CGPoint(x: 60, y: 130), deltaX: 0, deltaY: -80, size: CGSize(width: 120, height: 260), device: phone)
        while session.busy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }

        let log = try String(contentsOf: directory.appendingPathComponent("ok.log"), encoding: .utf8)
        XCTAssertEqual(log.split(separator: "\n"), ["drag"])
        preview.stopControl()
        XCTAssertEqual(session.phase, .idle)
        XCTAssertFalse(preview.isControlling)
        XCTAssertTrue(preview.isLive)
        XCTAssertNotNil(preview.frame)

        LiveAudioOutput.shared.suspend()
    }

    func testBridgePersistentClientReusesSocketReconnectsAndCleansStaleWorkdirs() async throws {
        let resource = try XCTUnwrap(Bundle.main.url(forResource: "USBControl", withExtension: "bundle"))
        let script = """
        import os, sys, json, time, socket, threading, tempfile
        from pathlib import Path
        sys.path.insert(0, sys.argv[1])
        import bridge

        # 1. PersistentClient 应在同一条 TCP 连接上连续发送多条命令，并在服务端断开后自动重连一次。
        server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        server.bind(("127.0.0.1", 0))
        port = server.getsockname()[1]
        server.listen(4)
        accepts = []

        def serve():
            # 第 1 条连接处理 2 条请求后主动关闭，验证连接复用与自动重连。
            conn, _ = server.accept()
            accepts.append(1)
            with conn:
                buf = b""
                handled = 0
                while handled < 2:
                    data = conn.recv(4096)
                    if not data:
                        break
                    buf += data
                    while b"\\n" in buf:
                        line, buf = buf.split(b"\\n", 1)
                        req = json.loads(line)
                        assert req["token"] == "tok"
                        conn.sendall(b"OK\\n")
                        handled += 1
            # 第 2 条连接处理重连后的第 3 条请求。
            conn2, _ = server.accept()
            accepts.append(2)
            with conn2:
                data = conn2.recv(4096)
                assert json.loads(data.strip())["action"] == "ping"
                conn2.sendall(b"OK\\n")

        t = threading.Thread(target=serve, daemon=True)
        t.start()
        def connect():
            s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            s.connect(("127.0.0.1", port))
            return s

        client = bridge.PersistentClient(connect, "tok")
        try:
            assert client.send({"action": "ping"}) == "OK"
            assert client.send({"action": "drag"}) == "OK"
            assert len(accepts) == 1
            time.sleep(0.05)
            try:
                client.send({"action": "tap"})
                raise AssertionError("丢失回执的输入不得重发")
            except ConnectionError as error:
                assert "回执中断" in str(error)
            client.stop_if_connected()
            assert len(accepts) == 1
            assert client.send({"action": "ping"}) == "OK"
            assert len(accepts) == 2
        finally:
            client.close()
            server.close()
        t.join(timeout=2)

        # 2. cleanup_stale_workdirs 只清理过期的 ipabuilder-wired-* 目录，不碰活跃目录。
        with tempfile.TemporaryDirectory(prefix="ipabuilder-cleanup-test-") as root:
            root_path = Path(root)
            stale = root_path / "ipabuilder-wired-stale"
            fresh = root_path / "ipabuilder-wired-fresh"
            other = root_path / "other-dir"
            for d in (stale, fresh, other):
                d.mkdir()
            old_ts = time.time() - 10800
            os.utime(stale, (old_ts, old_ts))
            bridge.cleanup_stale_workdirs(root=root_path, max_age_seconds=7200)
            assert not stale.exists()
            assert fresh.exists()
            assert other.exists()
        """
        let result = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: ["python3", "-I", "-B", "-c", script, resource.path]
        )
        XCTAssertTrue(result.succeeded, result.stderr)
    }

    private func makeDevice(
        identifier: String,
        name: String,
        isAvailableNow: Bool
    ) -> ConnectedIOSDevice {
        ConnectedIOSDevice(
            identifier: identifier,
            udid: "00008150-\(identifier.uppercased())",
            name: name,
            model: "iPhone 17",
            osVersion: "27.2",
            transport: "wired",
            isAvailableNow: isAvailableNow,
            connectionState: isAvailableNow ? .coreDeviceReady : .offline
        )
    }
}

extension IPABuilderTests {
    @MainActor
    func testHARFileKeepsLiveDiagnosticsSeparateAndHandlesExtremeDuration() async throws {
        let capture = NetworkCaptureStore(inMemoryOnly: true)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".har")
        defer { try? FileManager.default.removeItem(at: url) }
        let source = #"{"log":{"entries":[{"time":1e40,"request":{"url":"https://example.org/a"}},{"time":2.6,"request":{"url":"http://example.org/b"}},{"request":{"url":"https://example.org:99999/c"}}]}}"#
        try Data(source.utf8).write(to: url)
        let count = try await capture.importHARFile(url)
        XCTAssertEqual(count, 2)
        XCTAssertEqual(capture.entries.map(\.durationMs), [0, 3])
        XCTAssertFalse(capture.hasReceivedFirstTraffic)
        XCTAssertFalse(capture.hasDecryptedAnyHTTPS)
        XCTAssertEqual(capture.selectedEntryID, capture.entries.first?.id)
    }

    @MainActor
    func testClearDomainIncludesPendingEventsAndDropsStaleStars() {
        let capture = NetworkCaptureStore(inMemoryOnly: true)
        let entry = NetworkCaptureEntry(method: "GET", scheme: "https", host: "example.org", port: 443, path: "/")
        capture.appendEntryImmediately(entry)
        capture.starredIDs.insert(entry.id)
        capture.enqueueCapturedEntry(NetworkCaptureEntry(method: "GET", scheme: "https", host: "example.org", port: 443, path: "/queued"))
        capture.enqueueCapturedEntry(NetworkCaptureEntry(method: "GET", scheme: "https", host: "other.example.org", port: 443, path: "/keep"))
        capture.clearEntries(forHost: "EXAMPLE.ORG")
        capture.flushPendingBatch()
        XCTAssertEqual(capture.entries.map(\.path), ["/keep"])
        XCTAssertTrue(capture.starredIDs.isEmpty)
        XCTAssertEqual(capture.totalCapturedCount, 1)
    }

    func testHARConfinesMetadataAndRetainsRecentEntries() throws {
        let row = #"{"request":{"url":"https://example.org/data"},"response":{"content":{"mimeType":"application/json; boundary=private-boundary"}}}"#
        let rows = Array(repeating: row, count: NetworkCaptureStore.maxEntries).joined(separator: ",")
        let data = Data(#"{"log":{"entries":[{"request":{"url":"https://example.org/old"}},\#(rows)]}}"#.utf8)
        let entries = NetworkCaptureStore.decodeHAR(data)
        XCTAssertEqual(entries.count, NetworkCaptureStore.maxEntries)
        let first = try XCTUnwrap(entries.first)
        XCTAssertEqual(first.path, "/data")
        let exported = try XCTUnwrap(NetworkCaptureStore.exportRedactedHAR(entries: [first]))
        XCTAssertFalse(String(decoding: exported, as: UTF8.self).contains("private-boundary"))
    }

    @MainActor
    func testRequestOnlyEvictionKeepsEmptyResponseComplete() throws {
        let capture = NetworkCaptureStore(inMemoryOnly: true)
        let bytes = Data(repeating: 0, count: NetworkProxyServer.maxCaptureBodyBytes)
        for _ in 0...(NetworkCaptureStore.maxTotalPayloadBytes / bytes.count) {
            capture.appendEntryImmediately(NetworkCaptureEntry(method: "POST", scheme: "https", host: "example.org", port: 443, path: "/", requestBodyData: bytes))
        }
        let first = try XCTUnwrap(capture.entries.first)
        XCTAssertTrue(first.requestBodyTruncated)
        XCTAssertFalse(first.responseBodyTruncated)
    }

    func testModelArrayCombinesPagesAfterEmptyFirstResult() throws {
        let sample = #"[{"items":[]},{"items":[{"title":"One","amount":1}]},{"items":[{"amount":1.5}]}]"#
        let options = JSONModelGenerator.Options(language: .swift, framework: .swiftCodableStruct, rootName: "Page", allOptional: false)
        let result = try XCTUnwrap(JSONModelGenerator.generate(fromJSONText: sample, options: options))
        XCTAssertTrue(result.primaryCode.contains("let title: String?"))
        XCTAssertTrue(result.primaryCode.contains("let amount: Double"))
    }
}

extension IPABuilderTests {
    @MainActor
    func testProxyTransitionRejectsStopAndPortChangeDuringSetup() async {
        let capture = NetworkCaptureStore(inMemoryOnly: true)
        capture.isRunning = true
        capture.isTogglingSystemProxy = true
        await capture.stopProxy()
        let switched = await capture.switchPort(to: 9123, mockRules: [], bypassDomains: [])
        XCTAssertFalse(switched)
        XCTAssertTrue(capture.isRunning)
        XCTAssertEqual(capture.preferredPort, 8888)
        capture.isTogglingSystemProxy = false
        let enabled = await capture.setSystemProxy(enabled: true)
        XCTAssertTrue(enabled.succeeded)
        await capture.stopProxy()
        XCTAssertFalse(capture.isRunning)
        XCTAssertFalse(capture.systemProxyEnabled)
        XCTAssertFalse(capture.proxyBusy)
    }

    func testUnreadableProxyBackupIsPreserved() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("invalid".utf8).write(to: url)
        let manager = SystemProxyManager(backupURL: url)
        let restored = await manager.restoreSystemProxy()
        let pending = await manager.needsRestoration
        XCTAssertFalse(restored)
        XCTAssertTrue(pending)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }
}

extension IPABuilderTests {
    @MainActor
    func testHARRejectsOversizedFileWithoutClearingVisibleSession() async throws {
        let capture = NetworkCaptureStore(inMemoryOnly: true)
        capture.addTimelineMarker(label: "保留")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data().write(to: url)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.truncate(atOffset: UInt64(NetworkCaptureStore.maxTotalPayloadBytes + 1))
        do {
            _ = try await capture.importHARFile(url)
            XCTFail("超出内存预算的文件不应进入解析")
        } catch {
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadTooLarge)
        }
        XCTAssertTrue(capture.entries.first?.markerLabel?.hasPrefix("保留") == true)
    }
}

extension IPABuilderTests {
    @MainActor
    func testFlowKeepsActionGroupTrailingAndCentersDifferentControlHeights() {
        let layout = AppFlowLayout(spacing: 6, trailingLast: true)
        let controls = [CGSize(width: 76, height: 24), CGSize(width: 80, height: 14), CGSize(width: 108, height: 22)]
        let wide = layout.arrangement(controls, width: 400)
        XCTAssertEqual(wide.frames.map(\.midY), [12, 12, 12])
        XCTAssertEqual(wide.frames.last?.maxX, 400)
        let exact = layout.arrangement(controls, width: 276)
        XCTAssertEqual(exact.size.height, 24)
        let narrow = layout.arrangement(controls, width: 275.5)
        XCTAssertEqual(narrow.frames.last?.minY, 30)
        XCTAssertEqual(narrow.frames.last?.maxX, 275.5)
        XCTAssertEqual(narrow.size.height, 52)
    }

    @MainActor
    func testResponseModesMatchDecodedContent() {
        typealias Mode = NetworkDebuggerView.ResponseViewMode
        XCTAssertEqual(Mode.available(for: .empty, isJSON: false), [])
        XCTAssertEqual(Mode.available(for: .image, isJSON: false), [.image, .hex])
        XCTAssertEqual(Mode.available(for: .binary, isJSON: false), [.hex])
        XCTAssertEqual(Mode.available(for: .json, isJSON: true), [.pretty, .tree, .raw, .hex])
        XCTAssertEqual(Mode.available(for: .xml, isJSON: false), [.pretty, .raw, .hex])
    }

    @MainActor
    func testHexPreviewBoundary() {
        let bytes = Data([0, 1, 2])
        XCTAssertFalse(NetworkCaptureStore.formatHexDump(bytes, maxBytes: 3).contains("未展开"))
        XCTAssertTrue(NetworkCaptureStore.formatHexDump(bytes, maxBytes: 2).contains("未展开"))
        XCTAssertTrue(NetworkCaptureStore.formatHexDump(bytes, maxBytes: -1).contains("未展开"))
    }

    @MainActor
    func testFlowNaturalWidthAndEmptyContent() {
        let layout = AppFlowLayout(spacing: 8)
        XCTAssertEqual(layout.arrangement([], width: nil).size, .zero)
        let sizes = [CGSize(width: 300, height: 20), CGSize(width: 320, height: 24)]
        XCTAssertEqual(layout.arrangement(sizes, width: .infinity).size, CGSize(width: 628, height: 24))
        let wrapped = layout.arrangement(sizes, width: 320)
        XCTAssertEqual(wrapped.frames.map(\.minX), [0, 0])
        XCTAssertEqual(wrapped.size.height, 52)
    }
}
