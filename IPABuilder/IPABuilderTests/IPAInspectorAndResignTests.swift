import XCTest
import SwiftUI
import AppKit
@testable import IPABuilder

final class IPAInspectorAndResignTests: XCTestCase {
    func testDeepAnalyzerCryptIDLinkedLibsAssetUtilAndDuplicates() throws {
        let encOut = """
        Load command 12
                  cmd LC_ENCRYPTION_INFO_64
              cmdsize 24
             cryptoff 16384
            cryptsize 1048576
              cryptid 1
        """
        XCTAssertEqual(IPAInspectorDeepAnalyzer.parseOtoolCryptID(stdout: encOut), .fairPlayEncrypted)
        XCTAssertFalse(IPACryptStatus.fairPlayEncrypted.isResignable)

        let decOut = "    cryptid 0\n"
        XCTAssertEqual(IPAInspectorDeepAnalyzer.parseOtoolCryptID(stdout: decOut), .decrypted)
        XCTAssertTrue(IPACryptStatus.decrypted.isResignable)

        let otoolL = """
        DemoApp:
        \t/System/Library/Frameworks/UIKit.framework/UIKit (compatibility version 1.0.0)
        \t/usr/lib/libobjc.A.dylib (compatibility version 1.0.0)
        \t@rpath/Alamofire.framework/Alamofire (compatibility version 1.0.0)
        \t@rpath/Kingfisher.framework/Kingfisher (compatibility version 1.0.0)
        """
        let libs = IPAInspectorDeepAnalyzer.parseOtoolLinkedLibraries(stdout: otoolL)
        XCTAssertEqual(libs.systemCount, 2)
        XCTAssertEqual(libs.thirdParty.count, 2)

        let assetJSON = """
        [
          {"Name":"HeroBanner","AssetType":"Image","Idiom":"universal","Scale":3,"SizeOnDisk":524288},
          {"Name":"SmallIcon","AssetType":"Image","Idiom":"phone","Scale":2,"SizeOnDisk":8192}
        ]
        """.data(using: .utf8)!
        let parsedAssets = IPAInspectorDeepAnalyzer.parseAssetUtilJSON(assetJSON)
        XCTAssertEqual(parsedAssets.totalCount, 2)
        XCTAssertEqual(parsedAssets.items.first?.name, "HeroBanner")

        // Real temp directory SHA-256 duplicate asset test
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dup-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let payload = Data(repeating: 0xAB, count: 8192)
        try payload.write(to: tmp.appendingPathComponent("banner_a.png"))
        try payload.write(to: tmp.appendingPathComponent("banner_b.png"))
        try Data(repeating: 0xCD, count: 8192).write(to: tmp.appendingPathComponent("unique.png"))

        let dups = IPAInspectorDeepAnalyzer.findDuplicateAssets(in: tmp, minimumBytes: 4096)
        XCTAssertEqual(dups.count, 1)
        XCTAssertEqual(dups.first?.relativePaths.count, 2)
        XCTAssertEqual(dups.first?.wastedBytes, 8192)

        // Streaming file SHA-256 + PlugIns/*.appex extension audit test
        let sha = IPAInspectorService.computeFileSHA256(atPath: tmp.appendingPathComponent("unique.png").path)
        XCTAssertEqual(sha.count, 64)

        let pluginsDir = tmp.appendingPathComponent("PlugIns/Widget.appex")
        try FileManager.default.createDirectory(at: pluginsDir, withIntermediateDirectories: true)
        let extPlist: [String: Any] = [
            "CFBundleDisplayName": "DemoWidget",
            "CFBundleIdentifier": "com.other.widget",
            "CFBundleShortVersionString": "1.0.0",
            "CFBundleVersion": "10",
            "MinimumOSVersion": "16.0",
            "NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"]
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: extPlist, format: .xml, options: 0)
        try plistData.write(to: pluginsDir.appendingPathComponent("Info.plist"))
        let exts = IPAInspectorDeepAnalyzer.scanEmbeddedExtensions(
            in: tmp,
            mainBundleID: "com.demo.app",
            mainVersion: "2.0.0",
            mainBuild: "20"
        )
        XCTAssertEqual(exts.count, 1)
        XCTAssertEqual(exts.first?.kindLabel, "Widget 小组件")
        XCTAssertEqual(exts.first?.versionMatchesMain, false)
        XCTAssertEqual(exts.first?.bundlePrefixMatchesMain, false)
    }

    func testSecretLeakScannerMasksSensitiveTokensAndReportsIntranetURLs() {
        var hits: [(IPAAuditSeverity, String, String, String)] = []
        let sample = """
        endpoint = http://192.168.1.50:8080/api
        aws = AKIAIOSFODNN7EXAMPLE
        """
        IPAInspectorDeepAnalyzer.scanTextForLeaks(sample, filePath: "config.json") { sev, cat, file, raw, _ in
            hits.append((sev, cat, file, IPAInspectorDeepAnalyzer.maskSecret(raw)))
        }
        XCTAssertTrue(hits.contains { $0.0 == .blocker && $0.1.contains("AWS") && $0.3.contains("••••") })
        XCTAssertTrue(hits.contains { $0.0 == .warning && $0.1.contains("内网") })
        // Ensure raw AWS key is never echoed unmasked
        XCTAssertFalse(hits.contains { $0.3 == "AKIAIOSFODNN7EXAMPLE" })
    }

    func testResign20FairPlayBlockWildcardEntitlementsAndIdentitySHA1() async {
        let encryptedSummary = IPAResignBundleSummary(
            sourceIPAPath: "/tmp/store.ipa",
            fileName: "store.ipa",
            fileSizeBytes: 1024,
            appName: "StoreApp",
            bundleIdentifier: "com.demo.store",
            version: "1.0",
            buildNumber: "1",
            extensions: [],
            frameworkCount: 0,
            dylibCount: 0,
            cryptStatus: .fairPlayEncrypted
        )
        let preflight = await IPAResignService.preflightCheck(
            summary: encryptedSummary,
            signingIdentity: nil,
            mainProfile: nil,
            overrideBundleID: nil,
            extensionProfiles: [:],
            usingExternalP12: true
        )
        XCTAssertFalse(preflight.canResign)
        XCTAssertTrue(preflight.blockingReason?.contains("FairPlay") == true)

        let rawEnt: [String: Any] = [
            "application-identifier": "TEAM123456.*",
            "keychain-access-groups": ["TEAM123456.*"],
            "aps-environment": "development"
        ]
        let expanded = IPAResignService.expandWildcardEntitlements(rawEnt, teamPrefix: "TEAM123456", bundleID: "com.demo.resigned")
        XCTAssertEqual(expanded["application-identifier"] as? String, "TEAM123456.com.demo.resigned")
        XCTAssertEqual((expanded["keychain-access-groups"] as? [String])?.first, "TEAM123456.com.demo.resigned")

        let sha1 = IPAResignService.extractFirstIdentitySHA1(from: "  1) AABBCCDDEEFF00112233445566778899AABBCCDD \"Apple Development: Demo\"\n")
        XCTAssertEqual(sha1, "AABBCCDDEEFF00112233445566778899AABBCCDD")
    }

    @MainActor
    func testInspector20DeepViewsAndReportExportersWorkCleanly() {
        var deep = IPADeepAnalysisReport()
        deep.healthScore = 92
        deep.binaryAudit.cryptStatus = .decrypted
        deep.entitlementGlosses = IPAInspectorDeepAnalyzer.glossEntitlements([
            "aps-environment": "production",
            "get-task-allow": false
        ])
        deep.sdkInventory = [
            IPASDKInventoryItem(name: "DemoKit", bundleID: "com.demo.kit", version: "2.0", sizeBytes: 2_048_000, hasPrivacyManifest: true, architectures: ["arm64"])
        ]

        let inspection = IPAInspectionResult(
            ipaPath: "/tmp/Demo.ipa",
            fileName: "Demo.ipa",
            ipaFileSizeBytes: 12_000_000,
            uncompressedAppBytes: 24_000_000,
            appName: "DemoApp",
            bundleIdentifier: "com.demo.app",
            version: "1.2.0",
            buildNumber: "120",
            minimumOSVersion: "16.0",
            executableName: "DemoApp",
            architectures: ["arm64"],
            extractedIconData: nil,
            signingAuthority: "Apple Distribution: Demo",
            profileName: "Demo AdHoc",
            profileUUID: "UUID-1",
            profileType: .adHoc,
            teamName: "Demo Team",
            teamID: "TEAM123456",
            profileCreationDate: Date(),
            profileExpirationDate: Date().addingTimeInterval(86400 * 90),
            provisionedUDIDs: ["00008130-001122334455667E"],
            entitlements: ["Push Notifications (production)"],
            urlSchemes: ["demoapp"],
            privacyPermissions: ["相机"],
            topSizeSegments: [
                IPASizeSegment(name: "DemoApp", category: "主程序二进制", bytes: 14_000_000, ratio: 0.58),
                IPASizeSegment(name: "Assets.car", category: "图片资源包", bytes: 6_000_000, ratio: 0.25),
                IPASizeSegment(name: "DemoKit.framework", category: "Framework", bytes: 4_000_000, ratio: 0.17)
            ],
            allSizeSegments: [
                IPASizeSegment(name: "DemoApp", category: "主程序二进制", bytes: 14_000_000, ratio: 0.58),
                IPASizeSegment(name: "Assets.car", category: "图片资源包", bytes: 6_000_000, ratio: 0.25),
                IPASizeSegment(name: "DemoKit.framework", category: "Framework", bytes: 4_000_000, ratio: 0.17)
            ],
            auditFindings: [],
            deepAnalysis: deep
        )

        let md = IPAInspectorDeepAnalyzer.exportMarkdownReport(result: inspection)
        let html = IPAInspectorDeepAnalyzer.exportHTMLReport(result: inspection)
        let slimmingMD = IPAInspectorDeepAnalyzer.exportSlimmingChecklistMarkdown(for: inspection)
        XCTAssertTrue(md.contains("92 / 100"))
        XCTAssertTrue(html.contains("<!doctype html>"))
        XCTAssertTrue(slimmingMD.contains("包体瘦身排查清单"))

        let views: [AnyView] = [
            AnyView(IPAInspectorTreemapView(result: inspection)),
            AnyView(IPAInspectorSecurityTab(result: inspection)),
            AnyView(IPAInspectorSigningSDKTab(result: inspection)),
            AnyView(IPAInspectorBundleExplorerTab(result: inspection))
        ]
        for v in views {
            let host = NSHostingView(rootView: v)
            host.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
            host.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(host.fittingSize.width, 0)
        }
    }
}
