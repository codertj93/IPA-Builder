import XCTest
import SwiftUI
import CoreGraphics
import ImageIO
import AppKit
@testable import IPABuilder

final class V12BuildGovernanceTests: XCTestCase {
    func testBuildTimingSummaryParserExtractsAndSortsTopTasks() {
        let sampleLog = """
        Build Timing Summary
        CompileSwiftSources (14 tasks) | 18.420 seconds
        Ld (1 task) | 3.150 seconds
        CompileAssetCatalog (1 task) | 0.820 seconds
        CodeSign (4 tasks) | 4.500 seconds
        """
        let tasks = BuildGovernanceService.parseBuildTimingSummary(logText: sampleLog, limit: 3)
        XCTAssertEqual(tasks.count, 3)
        XCTAssertEqual(tasks[0].taskName, "CompileSwiftSources")
        XCTAssertEqual(tasks[0].invocationCount, 14)
        XCTAssertEqual(tasks[1].taskName, "CodeSign")
        XCTAssertEqual(tasks[2].taskName, "Ld")
    }

    func testIconBadgeHardBlocksTestFlightAndStampsDevArchiveIconOnly() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("badge-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let iconURL = tmpDir.appendingPathComponent("AppIcon60x60@3x.png")
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: 180,
            height: 180,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            XCTFail("Failed to create test bitmap context")
            return
        }
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: 180, height: 180))
        let img = try XCTUnwrap(ctx.makeImage())
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(iconURL as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let badgeCfg = BuildIconBadgeConfig(enabled: true, customText: "QA 204", ribbonTint: "green")

        // TestFlight MUST ALWAYS BE BLOCKED
        let blockedTF = BuildGovernanceService.stampIconBadgeIfAllowed(
            inArchiveAppURL: tmpDir,
            packagingType: .testFlight,
            badgeConfig: badgeCfg,
            envTag: .production,
            buildNumber: "204"
        )
        XCTAssertFalse(blockedTF)

        // Ad-Hoc MUST SUCCEED
        let stampedAdHoc = BuildGovernanceService.stampIconBadgeIfAllowed(
            inArchiveAppURL: tmpDir,
            packagingType: .adHoc,
            badgeConfig: badgeCfg,
            envTag: .testing,
            buildNumber: "204"
        )
        XCTAssertTrue(stampedAdHoc)
    }

    func testMultiAudienceReleaseNotesAIRedactionAndSizeRegression() {
        let raw = """
        - feat: 新增深色模式一键切换 (a1b2c3d)
        - fix: 修复启动偶发白屏
        - Merge branch 'develop' into main
        """
        let qa = BuildGovernanceService.formatReleaseNotes(rawChangelog: raw, audience: .teamQA, appName: "DemoApp", version: "1.2.0", buildNumber: "120")
        XCTAssertTrue(qa.contains("测试验收说明"))
        XCTAssertFalse(qa.contains("(a1b2c3d)"))

        let storeText = BuildGovernanceService.formatReleaseNotes(rawChangelog: raw, audience: .appStoreReview, appName: "DemoApp", version: "1.2.0", buildNumber: "120")
        XCTAssertFalse(storeText.contains("Merge branch"))

        let aiBundle = BuildGovernanceService.buildAIDiagnosticBundle(
            projectName: "DemoApp",
            techStack: .flutter,
            stage: .archive,
            errorSummary: "Failed at /Users/developer/Repo/App.swift with AKIAIOSFODNN7EXAMPLE",
            diagnostics: [],
            logTail: ["error: /Users/developer/Repo/Foo.swift:12"]
        )
        XCTAssertFalse(aiBundle.contains("/Users/developer/"))
        XCTAssertFalse(aiBundle.contains("AKIAIOSFODNN7EXAMPLE"))
        XCTAssertTrue(aiBundle.contains("~/Repo/"))
        XCTAssertTrue(aiBundle.contains("[REDACTED]"))

        let regression = BuildGovernanceService.evaluateSizeRegression(currentBytes: 60_000_000, previousBytes: 50_000_000)
        XCTAssertEqual(regression?.isRegression, true)
        let normal = BuildGovernanceService.evaluateSizeRegression(currentBytes: 51_000_000, previousBytes: 50_000_000)
        XCTAssertEqual(normal?.isRegression, false)
    }

    func testRepoTeamTemplateRoundTripAndDeliveryBundleExport() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("repo-tpl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        var proj = IOSProjectRecord(rootPath: tmp.path)
        proj.presets = [BuildPreset(
            name: "QA AdHoc",
            packagingType: .adHoc,
            scheme: "Demo",
            configuration: "Release",
            signingMode: .automatic,
            fastPackForDev: false,
            cleanBeforeBuild: false,
            autoIncrementBuild: false,
            namingRule: .appVersionChannel,
            selectedDistributionID: nil,
            selectedBotIDs: [],
            environmentTag: .testing
        )]
        proj.deepLinkTemplates = [ProjectDeepLinkTemplate(title: "Home", urlTemplate: "demo://home/{id}")]

        let tpl = BuildGovernanceService.buildRepoTemplate(from: proj)
        _ = try BuildGovernanceService.saveRepoTemplate(tpl, toProjectRoot: tmp.path)
        let loaded = try XCTUnwrap(BuildGovernanceService.loadRepoTemplate(atProjectRoot: tmp.path))
        XCTAssertEqual(loaded.lanes.count, 1)
        XCTAssertEqual(loaded.deepLinks.count, 1)

        // Delivery bundle export test
        let fakeIPA = tmp.appendingPathComponent("Demo.ipa")
        try Data("fake-ipa".utf8).write(to: fakeIPA)
        let rec = BuildRecord(
            projectID: proj.id,
            projectName: "DemoApp",
            bundleIdentifier: "com.demo.app",
            scheme: "Demo",
            configuration: "Release",
            packagingType: .adHoc,
            version: "1.2.0",
            buildNumber: "120",
            gitBranch: "main",
            changelog: "- 新增功能",
            startedAt: Date(),
            finishedAt: Date(),
            status: .succeeded,
            ipaPath: fakeIPA.path,
            ipaSizeBytes: 8
        )
        let zipOut = tmp.appendingPathComponent("Delivery.zip")
        let res = await BuildGovernanceService.exportDeliveryBundle(record: rec, destinationZipURL: zipOut)
        XCTAssertTrue(res.0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: zipOut.path))
    }

    @MainActor
    func testWizardAndGovernanceViewsRenderCleanly() {
        let store = AppStore(inMemoryOnly: true)
        let proj = IOSProjectRecord(rootPath: "/tmp/Demo")
        let readiness = BuildReadinessReport(items: [])
        let wizard = BuildWizardView(store: store, project: proj, readiness: readiness, availabilities: [])
        let gov = BuildGovernancePanelView(store: store, project: proj)

        for v in [AnyView(wizard), AnyView(gov)] {
            let host = NSHostingView(rootView: v)
            host.frame = NSRect(x: 0, y: 0, width: 460, height: 620)
            host.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(host.fittingSize.width, 0)
        }
    }
}
