import XCTest
import SwiftUI
import AppKit
@testable import IPABuilder

final class ReleaseAutomationTests: XCTestCase {
    func testCLIBridgeURLParserAndWrapperInstallation() throws {
        XCTAssertEqual(
            CLIBridgeService.parseURL(URL(string: "ipabuilder://build?project=DemoApp&preset=QA")!),
            .build(projectQuery: "DemoApp", presetName: "QA")
        )
        XCTAssertEqual(
            CLIBridgeService.parseURL(URL(string: "ipabuilder://inspect?path=%2Ftmp%2FDemo.ipa")!),
            .inspect(ipaPath: "/tmp/Demo.ipa")
        )
        XCTAssertEqual(
            CLIBridgeService.parseURL(URL(string: "ipabuilder://resign?path=%2Ftmp%2FDemo.ipa")!),
            .resign(ipaPath: "/tmp/Demo.ipa")
        )
        XCTAssertEqual(
            CLIBridgeService.parseURL(URL(string: "ipabuilder://device-hub")!),
            .openDeviceHub
        )
        XCTAssertEqual(
            CLIBridgeService.parseURL(URL(string: "ipabuilder://theme?mode=dark")!),
            .setTheme(.dark)
        )
        XCTAssertNil(CLIBridgeService.parseURL(URL(string: "https://example.com")!))

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("cli-bin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let scriptURL = try CLIBridgeService.installCLIWrapper(at: tmp)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: scriptURL.path))
        let body = try String(contentsOf: scriptURL, encoding: .utf8)
        XCTAssertTrue(body.contains("ipabuilder://build"))
    }

    @MainActor
    func testIncomingURLDispatchAndMenuBar20AndSchedulerViewsRenderCleanly() {
        let store = AppStore(inMemoryOnly: true)
        store.handleIncomingURL(URL(string: "ipabuilder://theme?mode=light")!)
        XCTAssertEqual(store.themeMode, .light)
        XCTAssertEqual(store.resolvedColorScheme, .light)

        store.handleIncomingURL(URL(string: "ipabuilder://tab?name=history")!)
        XCTAssertEqual(store.selectedTab, .history)

        store.deviceHub.devices = [
            ConnectedIOSDevice(
                identifier: "DEV-1",
                udid: "00008130-001122334455667E",
                name: "QA iPhone 16 Pro",
                model: "iPhone 16 Pro",
                osVersion: "18.5",
                transport: "wired",
                isAvailableNow: true
            )
        ]
        store.ascTracker.updateState(
            recordID: UUID(),
            appName: "DemoApp",
            bundleID: "com.demo.app",
            version: "1.2.0",
            buildNumber: "120",
            state: .processing,
            note: "Apple 云端处理中"
        )

        for mode in [AppThemeMode.light, AppThemeMode.dark] {
            store.themeMode = mode
            let mbHost = NSHostingView(rootView: MenuBarConsoleView(store: store))
            mbHost.frame = NSRect(x: 0, y: 0, width: 360, height: 520)
            mbHost.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(mbHost.fittingSize.width, 0)

            let cliHost = NSHostingView(rootView: CLIIntegrationSettingsCard(store: store))
            cliHost.frame = NSRect(x: 0, y: 0, width: 700, height: 300)
            cliHost.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(cliHost.fittingSize.width, 0)
        }
    }

    /// Stage 7 Round 2: 双主题 + 窄窗/标准窗 + 主题热切换完整 UI 走查截图渲染（仅在 /tmp/ipabuilder_v12_audit_trigger 存在时执行）
    @MainActor
    func testRenderVisualAuditSnapshots() throws {
        guard FileManager.default.fileExists(atPath: "/tmp/ipabuilder_v12_audit_trigger") else { return }
        let outDir = "/tmp/ipabuilder_ui_audit"
        try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

        let store = AppStore(inMemoryOnly: true)
        store.backdropStyle = .studioObsidian
        store.accentPalette = .oceanBlue

        // Seed realistic project, history, connected device, inspection, and schedule
        var proj = IOSProjectRecord(rootPath: "/tmp/CloudNotes")
        proj.selectedScheme = "CloudNotes"
        proj.selectedConfiguration = "Release"
        proj.selectedPackagingType = .adHoc
        proj.environmentTag = .testing
        proj.buildIncrementStrategy = .injectOnly
        proj.presets = [
            BuildPreset(
                name: "测试群 AdHoc",
                packagingType: .adHoc,
                scheme: "CloudNotes",
                configuration: "Release",
                signingMode: .automatic,
                fastPackForDev: false,
                cleanBeforeBuild: false,
                autoIncrementBuild: false,
                namingRule: .appVersionChannel,
                selectedDistributionID: nil,
                selectedBotIDs: [],
                environmentTag: .testing
            )
        ]
        proj.deepLinkTemplates = [
            ProjectDeepLinkTemplate(title: "笔记详情页", urlTemplate: "cloudnotes://note/{id}")
        ]
        let scan = ProjectScanResult(
            projectRootPath: "/tmp/CloudNotes",
            iosProjectDirectory: "/tmp/CloudNotes",
            projectName: "CloudNotes",
            displayName: "CloudNotes",
            bundleIdentifier: "com.cloudnotes.ios",
            marketingVersion: "2.5.0",
            buildNumber: "208",
            primarySchemes: ["CloudNotes"],
            allSchemes: ["CloudNotes"],
            configurations: ["Debug", "Release"],
            gitInfo: GitRepositoryInfo(isGitRepo: true, currentBranch: "release/2.5.0", shortCommitHash: "8f3c21a")
        )
        proj.lastScan = scan
        store.projects = [proj]
        store.selectedProjectID = proj.id

        store.deviceHub.devices = [
            ConnectedIOSDevice(
                identifier: "CORE-DEV-001",
                udid: "00008130-001122334455667E",
                name: "QA iPhone 16 Pro",
                model: "iPhone 16 Pro",
                osVersion: "18.5",
                transport: "wired",
                isAvailableNow: true
            )
        ]
        store.deviceHub.installedApps = [
            DeviceInstalledApp(bundleIdentifier: "com.cloudnotes.ios", name: "CloudNotes", version: "2.5.0", buildNumber: "208", isDeveloperApp: true, isRemovable: true)
        ]
        store.deviceHub.crashLogFiles = [
            DeviceCrashLogItem(fileName: "CloudNotes-2026-12-10-182000.ips", remotePath: "CloudNotes-2026-12-10-182000.ips", sizeBytes: 18420, modifiedAt: Date())
        ]

        var deep = IPADeepAnalysisReport()
        deep.healthScore = 94
        deep.binaryAudit = IPABinaryAuditInfo(cryptStatus: .decrypted, linkedSystemDylibCount: 28, linkedThirdPartyDylibs: ["Alamofire.framework", "Kingfisher.framework"])
        deep.privacyManifest = IPAPrivacyManifestReport(hasMainManifest: true, declaredTracking: false, trackingDomains: [], accessedAPITypes: ["偏好存储 (UserDefaults) [CA92.1]", "文件时间戳 (FileTimestamp) [C617.1]"], collectedDataTypes: [], sdkManifestNames: ["Alamofire", "Kingfisher"])
        deep.sdkInventory = [
            IPASDKInventoryItem(name: "Alamofire", bundleID: "org.alamofire.Alamofire", version: "5.9.1", sizeBytes: 1_820_000, hasPrivacyManifest: true, architectures: ["arm64"]),
            IPASDKInventoryItem(name: "Kingfisher", bundleID: "com.onevcat.Kingfisher", version: "8.1.0", sizeBytes: 1_340_000, hasPrivacyManifest: true, architectures: ["arm64"])
        ]
        deep.assetCatalogTotalItems = 128
        deep.assetCatalogTopItems = [
            IPAAssetCatalogItem(name: "OnboardingHero", assetType: "Image", idiom: "universal", scale: 3, sizeBytes: 842_000),
            IPAAssetCatalogItem(name: "StudioBackdrop", assetType: "Image", idiom: "universal", scale: 3, sizeBytes: 612_000)
        ]
        deep.entitlementGlosses = IPAInspectorDeepAnalyzer.glossEntitlements([
            "application-identifier": "TEAM889900.com.cloudnotes.ios",
            "aps-environment": "production",
            "com.apple.developer.associated-domains": ["applinks:cloudnotes.app"]
        ])
        deep.preSubmissionChecklist = [
            IPAPreSubmissionCheckItem(key: "arch", title: "二进制架构纯净（仅真机 arm64）", guidelineRef: "ITMS-90087", passed: true, detail: "未发现模拟器切片残留"),
            IPAPreSubmissionCheckItem(key: "privacy", title: "隐私清单 PrivacyInfo.xcprivacy 就绪", guidelineRef: "ITMS-91053", passed: true, detail: "已声明 2 项受限 API 原因"),
            IPAPreSubmissionCheckItem(key: "secrets", title: "客户端零明文私钥/高危密钥", guidelineRef: "Security Guard", passed: true, detail: "未扫描到明文私钥或高危 AccessKey")
        ]

        store.ipaInspection = IPAInspectionResult(
            ipaPath: "/tmp/CloudNotes_2.5.0.ipa",
            fileName: "CloudNotes_2.5.0_adhoc.ipa",
            ipaFileSizeBytes: 18_400_000,
            uncompressedAppBytes: 38_200_000,
            appName: "CloudNotes",
            bundleIdentifier: "com.cloudnotes.ios",
            version: "2.5.0",
            buildNumber: "208",
            minimumOSVersion: "16.0",
            executableName: "CloudNotes",
            architectures: ["arm64"],
            extractedIconData: nil,
            signingAuthority: "Apple Distribution: CloudNotes Studio (TEAM889900)",
            profileName: "CloudNotes AdHoc 2026",
            profileUUID: "AA11BB22-CC33-DD44-EE55-FF6677889900",
            profileType: .adHoc,
            teamName: "CloudNotes Studio",
            teamID: "TEAM889900",
            profileCreationDate: Date().addingTimeInterval(-86400 * 10),
            profileExpirationDate: Date().addingTimeInterval(86400 * 320),
            provisionedUDIDs: ["00008130-001122334455667E"],
            entitlements: ["Push Notifications (production)", "Associated Domains (1)"],
            urlSchemes: ["cloudnotes"],
            privacyPermissions: ["相机", "相册读取", "Face ID"],
            topSizeSegments: [
                IPASizeSegment(name: "CloudNotes", category: "主程序二进制", bytes: 18_200_000, ratio: 0.48),
                IPASizeSegment(name: "Assets.car", category: "图片资源包", bytes: 9_800_000, ratio: 0.26),
                IPASizeSegment(name: "Alamofire.framework", category: "Framework", bytes: 4_800_000, ratio: 0.12),
                IPASizeSegment(name: "Kingfisher.framework", category: "Framework", bytes: 3_100_000, ratio: 0.08),
                IPASizeSegment(name: "Widget.appex", category: "App Extensions", bytes: 2_300_000, ratio: 0.06)
            ],
            allSizeSegments: [
                IPASizeSegment(name: "CloudNotes", category: "主程序二进制", bytes: 18_200_000, ratio: 0.48),
                IPASizeSegment(name: "Assets.car", category: "图片资源包", bytes: 9_800_000, ratio: 0.26),
                IPASizeSegment(name: "Alamofire.framework", category: "Framework", bytes: 4_800_000, ratio: 0.12),
                IPASizeSegment(name: "Kingfisher.framework", category: "Framework", bytes: 3_100_000, ratio: 0.08),
                IPASizeSegment(name: "Widget.appex", category: "App Extensions", bytes: 2_300_000, ratio: 0.06)
            ],
            auditFindings: [
                IPAAuditFinding(ruleKey: "arch-ok", severity: .pass, title: "真机二进制架构合规（arm64）", detail: "未检测到模拟器切片残留。"),
                IPAAuditFinding(ruleKey: "privacy-manifest", severity: .pass, title: "已包含 PrivacyInfo.xcprivacy 隐私清单", detail: "满足苹果 2024+ 隐私 API 声明规范。")
            ],
            deepAnalysis: deep
        )

        func renderPNG<V: View>(_ view: V, size: NSSize, mode: AppThemeMode, path: String) throws {
            store.themeMode = mode
            let app = NSAppearance(named: mode == .dark ? .darkAqua : .aqua)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = app
            let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
            host.appearance = app
            host.frame = NSRect(origin: .zero, size: size)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.12))
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                XCTFail("Failed to allocate bitmapImageRep")
                return
            }
            host.cacheDisplay(in: host.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else {
                XCTFail("Failed to encode PNG")
                return
            }
            try png.write(to: URL(fileURLWithPath: path))
        }

        if let result = store.ipaInspection {
            for (label, mode) in [("light", AppThemeMode.light), ("dark", .dark)] {
                for (width, height) in [(1060, 740), (1280, 820)] {
                    let size = NSSize(width: width, height: height)
                    try renderPNG(ScrollView { IPAInspectorBundleExplorerTab(result: result).padding() }
                        .background(Color(nsColor: .windowBackgroundColor)), size: size, mode: mode,
                        path: "\(outDir)/window_explorer_\(label)_\(width).png")
                    try renderPNG(DeviceWorkbenchView(store: store), size: size, mode: mode,
                                  path: "\(outDir)/window_connected_\(label)_\(width).png")
                }
            }
        }

        // 1. DeviceWorkbenchView (Full-Page Dark + Light)
        try renderPNG(DeviceWorkbenchView(store: store), size: NSSize(width: 1080, height: 760), mode: .dark, path: "\(outDir)/device_hub_dark.png")
        try renderPNG(DeviceWorkbenchView(store: store), size: NSSize(width: 1080, height: 760), mode: .light, path: "\(outDir)/device_hub_light.png")

        // 2. IPA Inspector 2.0 Treemap & Security (Dark + Light, narrow 1060x740 & standard 1280x820)
        if let insp = store.ipaInspection {
            try renderPNG(
                ScrollView { IPAInspectorTreemapView(result: insp).padding(20) }.background(Color(nsColor: .windowBackgroundColor)),
                size: NSSize(width: 1060, height: 740),
                mode: .dark,
                path: "\(outDir)/inspector_treemap_dark_narrow.png"
            )
            try renderPNG(
                ScrollView { IPAInspectorSecurityTab(result: insp).padding(20) }.background(Color(nsColor: .windowBackgroundColor)),
                size: NSSize(width: 1060, height: 740),
                mode: .light,
                path: "\(outDir)/inspector_security_light_narrow.png"
            )
        }

        // 3. Beginner 3-Step Build Wizard (Dark + Light)
        store.updateProject(proj.id) { $0.workbenchMode = .wizard }
        if let updatedProj = store.selectedProject {
            try renderPNG(
                BuildWorkbenchView(store: store, project: updatedProj).background(Color(nsColor: .windowBackgroundColor)),
                size: NSSize(width: 1060, height: 740),
                mode: .dark,
                path: "\(outDir)/workbench_wizard_dark_narrow.png"
            )
            try renderPNG(
                BuildWorkbenchView(store: store, project: updatedProj).background(Color(nsColor: .windowBackgroundColor)),
                size: NSSize(width: 1280, height: 820),
                mode: .light,
                path: "\(outDir)/workbench_wizard_light_std.png"
            )
        }

        // 4. MenuBar Console 2.0 (Dark + Light, with connected device mini-bar)
        store.deviceHub.devices = [
            ConnectedIOSDevice(
                identifier: "CORE-DEV-001",
                udid: "00008130-001122334455667E",
                name: "QA iPhone 16 Pro",
                model: "iPhone 16 Pro",
                osVersion: "18.5",
                transport: "wired",
                isAvailableNow: true
            )
        ]
        try renderPNG(MenuBarConsoleView(store: store), size: NSSize(width: 360, height: 540), mode: .dark, path: "\(outDir)/menubar_v2_dark.png")
        try renderPNG(MenuBarConsoleView(store: store), size: NSSize(width: 360, height: 540), mode: .light, path: "\(outDir)/menubar_v2_light.png")

        // 5. 主导航栏在真机在线/断开/未连接状态下的 Light/Dark Audit
        store.deviceHub.devices = [
            ConnectedIOSDevice(
                identifier: "CORE-DEV-001",
                udid: "00008150-0011223344556677",
                name: "QA iPhone 17",
                model: "iPhone 17",
                osVersion: "27.2.1",
                transport: "wired",
                isAvailableNow: true
            )
        ]
        try renderPNG(SidebarView(store: store).background(Color(nsColor: .windowBackgroundColor)), size: NSSize(width: 266, height: 740), mode: .light, path: "\(outDir)/sidebar_connected_light.png")

        store.deviceHub.devices = []
        store.deviceHub.lastDisconnectedDeviceName = "QA iPhone 17"
        try renderPNG(SidebarView(store: store).background(Color(nsColor: .windowBackgroundColor)), size: NSSize(width: 266, height: 740), mode: .dark, path: "\(outDir)/sidebar_disconnected_dark.png")

        store.deviceHub.lastDisconnectedDeviceName = nil
        try renderPNG(SidebarView(store: store).background(Color(nsColor: .windowBackgroundColor)), size: NSSize(width: 266, height: 740), mode: .light, path: "\(outDir)/sidebar_unconnected_light.png")
    }
}

extension ReleaseAutomationTests {
    func testReexportValidatesArchiveAndApplicationIdentifiers() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".xcarchive")
        let app = root.appendingPathComponent("Products/Applications/Test.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = "CFBundleIdentifier"
        let id = "org.example.test"
        XCTAssertNotNil(BuildEngine.archiveIssue(at: root.path, expected: id))
        try PropertyListEncoder().encode(["ApplicationProperties": [key: id]]).write(to: root.appendingPathComponent("Info.plist"))
        try PropertyListEncoder().encode([key: id]).write(to: app.appendingPathComponent("Info.plist"))
        XCTAssertNil(BuildEngine.archiveIssue(at: root.path, expected: id))
        XCTAssertNotNil(BuildEngine.archiveIssue(at: root.path, expected: "org.example.other"))
        try PropertyListEncoder().encode([key: "org.example.other"]).write(to: app.appendingPathComponent("Info.plist"))
        XCTAssertNotNil(BuildEngine.archiveIssue(at: root.path, expected: id))
    }
}
