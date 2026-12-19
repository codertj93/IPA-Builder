import XCTest
import SwiftUI
@testable import IPABuilder

@MainActor
final class FoundationCompatibilityTests: XCTestCase {
    func testSystemAppearanceNotificationDoesNotRewriteWindowOverrides() async throws {
        let app = try XCTUnwrap(NSApp)
        let store = AppStore(inMemoryOnly: true)
        let expected = AppThemeMode.detectSystemColorScheme()
        store.syncResolvedColorScheme(systemOverride: expected == .dark ? .light : .dark)
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: .darkAqua)
        store.observeSystemAppearance(of: app)
        // 模拟系统重复通知，避免测试更改用户的系统外观。
        func notifyAppearanceChange() {
            app.willChangeValue(forKey: "effectiveAppearance")
            app.didChangeValue(forKey: "effectiveAppearance")
        }
        for _ in 0..<10 { notifyAppearanceChange() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while store.resolvedColorScheme != expected && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(store.resolvedColorScheme, expected)
        XCTAssertEqual(window.appearance?.name, .darkAqua)
    }

    func testThemeAtomicSyncResolvesDeterministicColorSchemeAcrossModes() {
        let store = AppStore(inMemoryOnly: true)

        store.themeMode = .dark
        XCTAssertEqual(store.resolvedColorScheme, .dark)

        store.themeMode = .light
        XCTAssertEqual(store.resolvedColorScheme, .light)

        store.themeMode = .system
        store.syncResolvedColorScheme(systemOverride: .dark)
        XCTAssertEqual(store.resolvedColorScheme, .dark)

        store.syncResolvedColorScheme(systemOverride: .light)
        XCTAssertEqual(store.resolvedColorScheme, .light)

        // WindowBackdropView Equatable 必须感知明暗外观切换，防止 .equatable() 跳过重绘
        let darkBackdrop = WindowBackdropView(
            style: .studioObsidian,
            intensity: .airy,
            accentPalette: .oceanBlue,
            customImagePath: nil,
            isFlowAnimated: true,
            resolvedColorScheme: .dark
        )
        let lightBackdrop = WindowBackdropView(
            style: .studioObsidian,
            intensity: .airy,
            accentPalette: .oceanBlue,
            customImagePath: nil,
            isFlowAnimated: true,
            resolvedColorScheme: .light
        )
        XCTAssertNotEqual(darkBackdrop, lightBackdrop)
    }

    func testV110LegacyJSONDecodesLosslesslyIntoV12Models() throws {
        // 旧版 v1.1.0 IOSProjectRecord（不含任何 v1.2 新增字段，且开启旧版 autoIncrementBuild）
        let legacyProjectJSON = """
        {
          "rootPath": "/tmp/DemoLegacyProject",
          "selectedScheme": "DemoApp",
          "selectedConfiguration": "Release",
          "selectedPackagingType": "adHoc",
          "autoIncrementBuild": true,
          "presets": [
            {
              "name": "旧内测方案",
              "packagingType": "adHoc",
              "scheme": "DemoApp",
              "configuration": "Release",
              "signingMode": "projectDefault",
              "fastPackForDev": false,
              "cleanBeforeBuild": false,
              "autoIncrementBuild": true,
              "namingRule": "appVersionChannel",
              "selectedBotIDs": []
            }
          ]
        }
        """
        let proj = try JSONDecoder().decode(IOSProjectRecord.self, from: Data(legacyProjectJSON.utf8))
        XCTAssertEqual(proj.workbenchMode, .expert)
        XCTAssertEqual(proj.environmentTag, .none)
        XCTAssertEqual(proj.buildIncrementStrategy, .writeToSource)
        XCTAssertEqual(proj.presets.first?.buildIncrementStrategy, .writeToSource)
        XCTAssertFalse(proj.iconBadge.enabled)
        XCTAssertTrue(proj.deepLinkTemplates.isEmpty)

        // 旧版 DistributionProfile（不含 S3 与 ASC 自动化字段）
        let legacyDistJSON = """
        {
          "name": "老蒲公英",
          "platform": "pgyer",
          "isEnabled": true,
          "pgyerAPIKey": "demo-key"
        }
        """
        let dist = try JSONDecoder().decode(DistributionProfile.self, from: Data(legacyDistJSON.utf8))
        XCTAssertEqual(dist.platform, .pgyer)
        XCTAssertEqual(dist.pgyerAPIKey, "demo-key")
        XCTAssertTrue(dist.ascTrackProcessing)
        XCTAssertTrue(dist.ascDelayBotUntilProcessed)

        // 旧版 BuildRecord（不含 v1.2 新增字段）
        let legacyRecordJSON = """
        {
          "projectID": "11111111-1111-1111-1111-111111111111",
          "projectName": "DemoApp",
          "status": "succeeded"
        }
        """
        let rec = try JSONDecoder().decode(BuildRecord.self, from: Data(legacyRecordJSON.utf8))
        XCTAssertEqual(rec.ascProcessingState, .unknown)
        XCTAssertTrue(rec.buildTimingTopTasks.isEmpty)
        XCTAssertFalse(rec.iconBadged)
    }

    func testS3OTASigV4ManifestAndDomainInvariants() throws {
        // 领域不变量：私有云 S3 OTA 仅允许内测/企业，严禁出现在 TestFlight 下
        XCTAssertFalse(DistributionPlatform.s3OTA.compatibility(with: .testFlight).compatible)
        XCTAssertTrue(DistributionPlatform.s3OTA.compatibility(with: .adHoc).compatible)
        XCTAssertTrue(DistributionPlatform.s3OTA.compatibility(with: .enterprise).compatible)
        XCTAssertTrue(DistributionPlatform.supportedPlatforms(for: .adHoc).contains(.s3OTA))
        XCTAssertFalse(DistributionPlatform.supportedPlatforms(for: .testFlight).contains(.s3OTA))

        let profile = DistributionProfile(
            name: "企业私有 OSS",
            platform: .s3OTA,
            s3Provider: .aliyunOSS,
            s3Endpoint: "https://oss-cn-hangzhou.aliyuncs.com",
            s3Region: "oss-cn-hangzhou",
            s3Bucket: "acme-ota",
            s3AccessKeyID: "AKID_DEMO_123",
            s3SecretAccessKey: "SECRET_DEMO_456",
            s3PublicBaseURL: "https://ota.acme.example.com",
            s3PathPrefix: "ios"
        )
        XCTAssertNil(profile.configurationWarning)

        // KeychainService 必须脱敏 S3 凭据并可完整回填
        let (redacted, _, _, _, secrets) = KeychainService.extractAndRedact(distributions: [profile], bots: [])
        XCTAssertEqual(redacted.first?.s3AccessKeyID, "")
        XCTAssertEqual(redacted.first?.s3SecretAccessKey, "")
        XCTAssertEqual(secrets.count, 2)

        let hydrated = KeychainService.hydrate(distributions: redacted, bots: [], secrets: secrets)
        XCTAssertEqual(hydrated.dists.first?.s3AccessKeyID, "AKID_DEMO_123")
        XCTAssertEqual(hydrated.dists.first?.s3SecretAccessKey, "SECRET_DEMO_456")

        // Manifest & HTML & AWS SigV4 纯函数校验
        let manifest = S3OTADistributionService.generateManifestPlist(
            ipaHTTPSURL: "https://ota.acme.example.com/ios/App.ipa",
            bundleID: "com.acme.app",
            version: "1.2.0",
            appName: "AcmeApp"
        )
        XCTAssertTrue(manifest.contains("<string>com.acme.app</string>"))
        XCTAssertTrue(manifest.contains("https://ota.acme.example.com/ios/App.ipa"))

        let html = S3OTADistributionService.generateInstallLandingHTML(
            appName: "AcmeApp",
            bundleID: "com.acme.app",
            version: "1.2.0",
            buildNumber: "10",
            changelog: "修复若干问题",
            manifestHTTPSURL: "https://ota.acme.example.com/ios/manifest.plist",
            ipaSizeText: "42.5 MB"
        )
        XCTAssertTrue(html.contains("itms-services://?action=download-manifest&url="))

        let url = try XCTUnwrap(URL(string: "https://acme-ota.oss-cn-hangzhou.aliyuncs.com/ios/App.ipa"))
        let headers = S3OTADistributionService.signV4Headers(
            method: "PUT",
            url: url,
            region: "oss-cn-hangzhou",
            accessKeyID: "AKID_DEMO_123",
            secretAccessKey: "SECRET_DEMO_456",
            contentType: "application/octet-stream"
        )
        let auth = headers["Authorization"] ?? ""
        XCTAssertTrue(auth.hasPrefix("AWS4-HMAC-SHA256 Credential=AKID_DEMO_123/"))
        XCTAssertTrue(auth.contains("Signature="))
    }

    func testDeepLinkTemplateAndIconBadgeHelpers() {
        let tpl = ProjectDeepLinkTemplate(title: "订单详情", urlTemplate: "demoapp://order/{orderId}?tab={tab}")
        XCTAssertEqual(tpl.placeholderKeys, ["orderId", "tab"])
        XCTAssertEqual(tpl.materialize(with: ["orderId": "8899", "tab": "detail"]), "demoapp://order/8899?tab=detail")

        let badge = BuildIconBadgeConfig(enabled: true, customText: "")
        XCTAssertEqual(badge.resolvedLabel(packagingType: .adHoc, envTag: .testing, buildNumber: "904"), "TEST 904")
        XCTAssertEqual(badge.resolvedLabel(packagingType: .development, envTag: .none, buildNumber: "12"), "DEV 12")
    }
}
