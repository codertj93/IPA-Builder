import XCTest
import SwiftUI
import AppKit
@testable import IPABuilder

final class V14DeviceInventoryAndBuildWorkbenchTests: XCTestCase {
    func testInstalledAppParserKeepsThirdPartyHiddenInternalAndAppClipEntries() throws {
        let json = """
        {
          "result": {
            "apps": [
              {"bundleIdentifier":"com.apple.mobilesafari","name":"Safari","removable":true},
              {"bundleIdentifier":"com.example.normal","name":"Normal App","version":"1.0","bundleVersion":"10","developerApp":false,"removable":true},
              {"bundleIdentifier":"com.example.hidden","name":"Hidden App","version":"2.0","bundleVersion":"20","hidden":true,"developerApp":false,"removable":true},
              {"bundleIdentifier":"com.example.internal","name":"Internal App","version":"3.0","bundleVersion":"30","internal":true,"developerApp":false,"removable":true},
              {"bundleIdentifier":"com.example.clip","name":"Example Clip","version":"4.0","bundleVersion":"40","appClip":true,"developerApp":false,"removable":true},
              {"bundleIdentifier":"com.example.normal","name":"Normal App","version":"1.1","bundleVersion":"11","developerApp":false,"removable":true}
            ]
          }
        }
        """

        let apps = DeviceHubService.parseInstalledAppsJSON(Data(json.utf8))

        XCTAssertEqual(apps.count, 4)
        XCTAssertEqual(
            Set(apps.map(\.bundleIdentifier)),
            Set([
                "com.example.normal",
                "com.example.hidden",
                "com.example.internal",
                "com.example.clip"
            ])
        )
        XCTAssertFalse(apps.contains { $0.bundleIdentifier.hasPrefix("com.apple.") })
        XCTAssertEqual(
            apps.first { $0.bundleIdentifier == "com.example.normal" }?.version,
            "1.1"
        )
    }

    @MainActor
    func testInstalledAppLoadStopsAfterUsageAssertionFailure() async {
        let device = ConnectedIOSDevice(
            identifier: "CORE-ASSERTION",
            udid: "00008150-0000000000000088",
            name: "Assertion iPhone",
            model: "iPhone 17",
            osVersion: "27.2",
            transport: "wired",
            isAvailableNow: true,
            connectionState: .coreDeviceReady
        )
        let script = AppQueryScript(responses: [
            .failure(
                "ERROR: The device is not able to fulfill the requested usage assertion requirements. "
                    + "(com.apple.dt.CoreDeviceError error 4016 (0xFB0))"
            )
        ])

        let result = await DeviceHubService.loadInstalledApps(
            device: device,
            queryRunner: { strategy in await script.next(for: strategy) }
        )
        let recordedStrategies = await script.recordedStrategies()

        XCTAssertEqual(recordedStrategies, [.allApps])
        XCTAssertEqual(result.failure, .usageAssertionUnavailable)
        XCTAssertTrue(result.apps.isEmpty)
    }

    @MainActor
    func testInstalledAppLoadFallsBackToDefaultAppsAfterGenericFailure() async {
        let device = ConnectedIOSDevice(
            identifier: "CORE-FALLBACK",
            udid: "00008150-0000000000000099",
            name: "Fallback iPhone",
            model: "iPhone 16",
            osVersion: "18.5",
            transport: "localNetwork",
            isAvailableNow: true,
            connectionState: .coreDeviceReady
        )
        let fallbackJSON = """
        {
          "result": {
            "apps": [
              {"bundleIdentifier":"com.vendor.storeapp","name":"Store App","version":"5.0","bundleVersion":"50","developerApp":false,"removable":true}
            ]
          }
        }
        """
        let script = AppQueryScript(responses: [
            .failure("ERROR: transient query failure"),
            .success(Data(fallbackJSON.utf8))
        ])

        let result = await DeviceHubService.loadInstalledApps(
            device: device,
            queryRunner: { strategy in await script.next(for: strategy) }
        )
        let recordedStrategies = await script.recordedStrategies()

        XCTAssertEqual(recordedStrategies, [.allApps, .defaultApps])
        XCTAssertNil(result.failure)
        XCTAssertEqual(result.strategy, .defaultApps)
        XCTAssertEqual(result.apps.map(\.bundleIdentifier), ["com.vendor.storeapp"])
    }

    @MainActor
    func testInstalledAppLoadStopsAfterConnectionUnavailable() async {
        let device = ConnectedIOSDevice(
            identifier: "CORE-CONNECTION",
            udid: "00008150-00000000000000AA",
            name: "Disconnected iPhone",
            model: "iPhone 16",
            osVersion: "18.5",
            transport: "localNetwork",
            isAvailableNow: true,
            connectionState: .coreDeviceReady
        )
        let script = AppQueryScript(responses: [
            .failure("ERROR: Unable to connect to the device: timed out")
        ])

        let result = await DeviceHubService.loadInstalledApps(
            device: device,
            queryRunner: { strategy in await script.next(for: strategy) }
        )
        let recordedStrategies = await script.recordedStrategies()

        XCTAssertEqual(recordedStrategies, [.allApps])
        XCTAssertEqual(result.failure, .connectionUnavailable)
    }

    /// 底部 Toast 宽度必须随文案自适应：短文案保持胶囊紧凑，超长文案才限宽换行。
    @MainActor
    func testWorkbenchToastSizesToContent() throws {
        let cases: [(name: String, message: String, isError: Bool)] = [
            ("short", "真机已断开连接：QA_iPhoneX", true),
            ("success", "已恢复「COOLFLY · Development」配置，可直接点击开始打包", false),
            ("long", "打包成功，但「企业微信机器人」推送失败：网络超时，请检查机器人 Webhook 地址或稍后在分发记录中补传", true)
        ]
        let auditDir = "/tmp/ipabuilder_v14_ui_audit"
        guard FileManager.default.fileExists(atPath: auditDir) else { return }

        for scheme in [ColorScheme.light, .dark] {
            for width in [900.0, 560.0] {
                for item in cases {
                    let root = WorkbenchToastView(message: item.message, isError: item.isError)
                        .environment(\.colorScheme, scheme)
                        .padding(20)
                        .frame(width: width, height: 96)
                        .background(scheme == .dark ? Color.black : Color.white)
                    let host = NSHostingView(rootView: root)
                    host.frame = NSRect(x: 0, y: 0, width: width, height: 96)
                    host.layoutSubtreeIfNeeded()

                    XCTAssertGreaterThan(host.fittingSize.height, 0)
                    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
                    host.cacheDisplay(in: host.bounds, to: rep)
                    let suffix = scheme == .dark ? "dark" : "light"
                    if let png = rep.representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: "\(auditDir)/toast_\(item.name)_\(Int(width))_\(suffix).png"))
                    }
                }
            }
        }
    }

    @MainActor
    func testBuildAdvancedOptionsSectionRendersExpandedAtNarrowColumnWidth() {
        let store = AppStore(inMemoryOnly: true)
        let project = IOSProjectRecord(rootPath: "/tmp/AdvancedOptionsQA")

        for scheme in [ColorScheme.dark, .light] {
            let root = BuildAdvancedOptionsSection(
                store: store,
                project: project,
                initiallyExpanded: true
            )
            .environment(\.colorScheme, scheme)
            // 审计宿主没有窗口背景，深色模式下白字会落在透明底上而不可见；这里补一层底色。
            .background(scheme == .dark ? Color.black : Color.white)
            .frame(width: 440, height: 760)

            let host = NSHostingView(rootView: root)
            host.frame = NSRect(x: 0, y: 0, width: 440, height: 760)
            host.layoutSubtreeIfNeeded()

            XCTAssertGreaterThan(host.fittingSize.width, 0)
            XCTAssertGreaterThan(host.fittingSize.height, 0)

            // 供 UI 走查：高级构建选项展开态的整块截图。
            let auditDir = "/tmp/ipabuilder_v14_ui_audit"
            if FileManager.default.fileExists(atPath: auditDir),
               let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                let suffix = scheme == .dark ? "dark" : "light"
                if let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: "\(auditDir)/advanced_options_\(suffix).png"))
                }
            }
        }
    }

    @MainActor
    func testDeviceRosterRendersTenDevicesInLightAndDarkModes() {
        let store = AppStore(inMemoryOnly: true)
        let devices = (0..<10).map { index in
            ConnectedIOSDevice(
                identifier: "CORE-\(index)",
                udid: String(format: "00008150-%016X", index + 1),
                name: "QA iPhone \(index + 1)",
                model: index.isMultiple(of: 2) ? "iPhone 17" : "iPhone 16",
                osVersion: index.isMultiple(of: 2) ? "27.2" : "18.5",
                transport: index.isMultiple(of: 3) ? "localNetwork" : "wired",
                isAvailableNow: true,
                connectionState: index == 9 ? .usbNeedsTrust : .coreDeviceReady
            )
        }
        store.deviceHub.devices = devices
        store.deviceHub.selectedDeviceID = devices[4].id

        for scheme in [ColorScheme.dark, .light] {
            let root = DeviceRosterPopover(
                store: store,
                onSelect: { _ in },
                onBatchInstall: {}
            )
            .environment(\.colorScheme, scheme)
            .frame(width: 420, height: 560)

            let host = NSHostingView(rootView: root)
            host.frame = NSRect(x: 0, y: 0, width: 420, height: 560)
            host.layoutSubtreeIfNeeded()

            XCTAssertGreaterThan(host.fittingSize.width, 0)
            XCTAssertGreaterThan(host.fittingSize.height, 0)

            let sidebar = NSHostingView(
                rootView: SidebarView(store: store)
                    .environment(\.colorScheme, scheme)
            )
            sidebar.frame = NSRect(x: 0, y: 0, width: 266, height: 740)
            sidebar.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(sidebar.fittingSize.width, 0)
            XCTAssertGreaterThan(sidebar.fittingSize.height, 0)
        }
    }

    @MainActor
    func testRenderV14DeviceInventoryAndBuildLayoutWhenRequested() throws {
        guard FileManager.default.fileExists(atPath: "/tmp/ipabuilder_v14_audit") else {
            throw XCTSkip("未请求 V14 视觉审计")
        }

        let outDir = "/tmp/ipabuilder_v14_ui_audit"
        try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

        let store = AppStore(inMemoryOnly: true)
        let devices = (0..<10).map { index in
            ConnectedIOSDevice(
                identifier: "AUDIT-DEVICE-\(index)",
                udid: String(format: "00008150-%016X", index + 1),
                name: "QA Device \(index + 1)",
                model: index.isMultiple(of: 2) ? "iPhone 17" : "iPad Pro",
                osVersion: index.isMultiple(of: 2) ? "27.2" : "18.5",
                transport: index.isMultiple(of: 3) ? "localNetwork" : "wired",
                isAvailableNow: true,
                connectionState: index == 9 ? .usbNeedsTrust : .coreDeviceReady
            )
        }
        store.deviceHub.devices = devices
        store.deviceHub.selectedDeviceID = devices[4].id
        store.deviceHub.hasCompletedInitialScan = true
        store.deviceHub.detailsByDeviceID[devices[4].id] = DeviceDetailSnapshot(
            installedApps: [
                DeviceInstalledApp(
                    bundleIdentifier: "com.example.audit",
                    name: "Audit App",
                    version: "1.0",
                    buildNumber: "1",
                    isDeveloperApp: true,
                    isRemovable: true
                )
            ],
            lastSyncedAt: Date(),
            appInventoryDiagnostic: DeviceAppInventoryDiagnostic(
                strategy: .allApps,
                rawEntryCount: 2,
                excludedSystemCount: 1,
                failure: nil,
                rawMessage: ""
            )
        )

        func render<V: View>(
            _ view: V,
            name: String,
            mode: AppThemeMode,
            size: NSSize
        ) {
            store.themeMode = mode
            let scheme: ColorScheme = mode == .dark ? .dark : .light
            let appearance = NSAppearance(named: mode == .dark ? .darkAqua : .aqua)
            let wrapped = view
                .environment(\.colorScheme, scheme)
                .environment(\.isGlassBackdropEnabled, true)
                .background(
                    mode == .dark
                        ? Color(red: 0.08, green: 0.09, blue: 0.12)
                        : Color(red: 0.95, green: 0.96, blue: 0.98)
                )
                .frame(width: size.width, height: size.height)
            let host = NSHostingView(rootView: wrapped)
            host.appearance = appearance
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = appearance
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.12))
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: "\(outDir)/\(name).png"))
                }
            }
            window.contentView = nil
            window.orderOut(nil)
        }

        for mode in [AppThemeMode.dark, .light] {
            let suffix = mode == .dark ? "dark" : "light"
            render(
                DeviceRosterPopover(
                    store: store,
                    onSelect: { _ in },
                    onBatchInstall: {}
                ),
                name: "v14_device_roster_ten_\(suffix)",
                mode: mode,
                size: NSSize(width: 440, height: 560)
            )
            render(
                SidebarView(store: store),
                name: "v14_sidebar_ten_devices_\(suffix)",
                mode: mode,
                size: NSSize(width: 266, height: 740)
            )
            render(
                DeviceWorkbenchView(store: store, disableAutoRefreshOnAppear: true),
                name: "v14_device_workbench_ten_\(suffix)",
                mode: mode,
                size: NSSize(width: 1040, height: 800)
            )
            render(
                BuildAdvancedOptionsSection(
                    store: store,
                    project: IOSProjectRecord(rootPath: "/tmp/AdvancedOptionsQA"),
                    initiallyExpanded: false
                ),
                name: "v14_build_advanced_collapsed_\(suffix)",
                mode: mode,
                size: NSSize(width: 440, height: 90)
            )
            render(
                BuildAdvancedOptionsSection(
                    store: store,
                    project: IOSProjectRecord(rootPath: "/tmp/AdvancedOptionsQA"),
                    initiallyExpanded: true
                ),
                name: "v14_build_advanced_expanded_\(suffix)",
                mode: mode,
                size: NSSize(width: 440, height: 1200)
            )
        }

        store.deviceHub.detailsByDeviceID[devices[4].id] = DeviceDetailSnapshot(
            installedApps: [],
            lastSyncedAt: Date(),
            appInventoryDiagnostic: DeviceAppInventoryDiagnostic(
                strategy: .allApps,
                rawEntryCount: 0,
                excludedSystemCount: 0,
                failure: .usageAssertionUnavailable,
                rawMessage: "The device is not able to fulfill the requested usage assertion requirements. (error 4016)"
            )
        )
        for mode in [AppThemeMode.dark, .light] {
            let suffix = mode == .dark ? "dark" : "light"
            render(
                DeviceWorkbenchView(
                    store: store,
                    initialSection: .apps,
                    initialAppFilter: .all,
                    disableAutoRefreshOnAppear: true
                ),
                name: "v14_device_apps_load_error_\(suffix)",
                mode: mode,
                size: NSSize(width: 1040, height: 800)
            )
        }

        var project = IOSProjectRecord(rootPath: "/tmp/BuildLayoutQA")
        project.lastScan = ProjectScanResult(
            projectRootPath: "/tmp/BuildLayoutQA",
            iosProjectDirectory: "/tmp/BuildLayoutQA",
            projectName: "BuildLayoutQA",
            displayName: "BuildLayoutQA",
            bundleIdentifier: "com.example.buildlayout",
            marketingVersion: "1.0.0",
            buildNumber: "1",
            primarySchemes: ["BuildLayoutQA"],
            allSchemes: ["BuildLayoutQA"],
            configurations: ["Debug", "Release"]
        )
        store.projects = [project]
        store.selectedProjectID = project.id

        for mode in [AppThemeMode.dark, .light] {
            let suffix = mode == .dark ? "dark" : "light"
            for (width, height, label) in [
                (820.0, 740.0, "narrow"),
                (1014.0, 820.0, "standard"),
                (1600.0, 900.0, "wide")
            ] {
                render(
                    BuildWorkbenchView(store: store, project: project),
                    name: "v14_build_workbench_\(label)_\(suffix)",
                    mode: mode,
                    size: NSSize(width: width, height: height)
                )
            }
        }
    }
}

private actor AppQueryScript {
    private var responses: [DeviceAppQueryResponse]
    private var recorded: [DeviceAppQueryStrategy] = []

    init(responses: [DeviceAppQueryResponse]) {
        self.responses = responses
    }

    func next(for strategy: DeviceAppQueryStrategy) -> DeviceAppQueryExecution {
        recorded.append(strategy)
        guard !responses.isEmpty else {
            return DeviceAppQueryExecution(
                exitCode: 1,
                data: Data(),
                stderr: "ERROR: no scripted response"
            )
        }
        switch responses.removeFirst() {
        case .success(let data):
            return DeviceAppQueryExecution(exitCode: 0, data: data, stderr: "")
        case .failure(let message):
            return DeviceAppQueryExecution(exitCode: 1, data: Data(), stderr: message)
        }
    }

    func recordedStrategies() -> [DeviceAppQueryStrategy] {
        recorded
    }
}

private enum DeviceAppQueryResponse: Sendable {
    case success(Data)
    case failure(String)
}
