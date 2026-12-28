import XCTest
import SwiftUI
import AppKit
@testable import IPABuilder

final class DeviceWorkbenchPerformanceTests: XCTestCase {

    func testConnectedIOSDeviceRichHardwareAndIntegrityJSONParsing() throws {
        let jsonStr = """
        {
          "result": {
            "devices": [
              {
                "identifier": "C25B65F1-CD15-5ED4-BD7C-A05A9F9D49E2",
                "connectionProperties": {
                  "pairingState": "paired",
                  "transportType": "wired",
                  "tunnelState": "connected",
                  "tunnelTransportProtocol": "tcp",
                  "tunnelIPAddress": "fd00::1"
                },
                "deviceProperties": {
                  "name": "QA iPhone 17",
                  "osVersionNumber": "27.2.1",
                  "osBuildUpdate": "24B156",
                  "developerModeStatus": "enabled",
                  "ddiServicesAvailable": true,
                  "bootedFromSnapshot": true,
                  "rootFileSystemIsWritable": false
                },
                "hardwareProperties": {
                  "platform": "iOS",
                  "reality": "physical",
                  "marketingName": "iPhone 17",
                  "productType": "iPhone18,3",
                  "hardwareModel": "D47AP",
                  "internalStorageCapacity": 256000000000,
                  "isProductionFused": true,
                  "udid": "00008150-0011223344556677",
                  "ecid": 123456789,
                  "serialNumber": "M7TEST12345",
                  "cpuType": { "name": "arm64e" }
                },
                "properties": {
                  "hardware": {
                    "cpuCount": { "physicalCores": 6, "logicalCores": 6 },
                    "hasActionButton": true,
                    "supportedBiometrics": ["faceID"]
                  }
                }
              }
            ]
          }
        }
        """
        let devices = DeviceInstallService.parseDevicesJSON(Data(jsonStr.utf8))
        XCTAssertEqual(devices.count, 1)
        let dev = try XCTUnwrap(devices.first)
        XCTAssertEqual(dev.hardwareModel, "D47AP")
        XCTAssertEqual(dev.cpuPhysicalCores, 6)
        XCTAssertEqual(dev.chipDisplayName, "Apple A19 · 6 核 (arm64e)")
        XCTAssertEqual(dev.systemIntegrityLabel, "官方密封快照 · 未越狱")
        XCTAssertEqual(dev.hardwareFeaturesLabel, "Face ID · 操作按钮")
        XCTAssertTrue(dev.isProductionFused)
        XCTAssertEqual(dev.tunnelSummaryLabel, "USB 有线 · TCP")
    }

    func testProjectEligibilityMatrixWhitelistAndSandboxJSONParsing() throws {
        let now = Date()
        let dev = ConnectedIOSDevice(
            identifier: "DEV-ELIG",
            udid: "00008150-0011223344556677",
            name: "QA iPhone 17",
            model: "iPhone 17",
            osVersion: "27.2.1",
            transport: "wired",
            isAvailableNow: true
        )

        var p1 = IOSProjectRecord(rootPath: "/tmp/CloudNotes")
        p1.lastScan = ProjectScanResult(
            projectRootPath: "/tmp/CloudNotes",
            iosProjectDirectory: "/tmp/CloudNotes",
            projectName: "CloudNotes",
            displayName: "CloudNotes",
            bundleIdentifier: "com.cloudnotes.ios",
            marketingVersion: "2.5.0",
            buildNumber: "210",
            primarySchemes: ["CloudNotes"],
            allSchemes: ["CloudNotes"],
            configurations: ["Release"]
        )
        var p2 = IOSProjectRecord(rootPath: "/tmp/CoolFly")
        p2.lastScan = ProjectScanResult(
            projectRootPath: "/tmp/CoolFly",
            iosProjectDirectory: "/tmp/CoolFly",
            projectName: "CoolFly",
            displayName: "CoolFly",
            bundleIdentifier: "com.demo.coolfly",
            marketingVersion: "4.12.0",
            buildNumber: "1",
            primarySchemes: ["CoolFly"],
            allSchemes: ["CoolFly"],
            configurations: ["Release"]
        )

        let profiles: [ProvisioningProfileInfo] = [
            ProvisioningProfileInfo(
                uuid: "P1-ADHOC",
                name: "CloudNotes AdHoc",
                teamID: "TEAM1",
                teamName: "Studio",
                appIDPattern: "TEAM1.com.cloudnotes.ios",
                creationDate: now.addingTimeInterval(-86_400),
                expirationDate: now.addingTimeInterval(86_400 * 100),
                profileType: .adHoc,
                provisionedDeviceCount: 2,
                provisionedDeviceUDIDs: ["00008150-0011223344556677"],
                filePath: "/tmp/p1.mobileprovision"
            ),
            ProvisioningProfileInfo(
                uuid: "P2-DEV",
                name: "CoolFly Dev",
                teamID: "TEAM2",
                teamName: "Demo",
                appIDPattern: "TEAM2.com.demo.coolfly",
                creationDate: now.addingTimeInterval(-86_400),
                expirationDate: now.addingTimeInterval(86_400 * 100),
                profileType: .development,
                provisionedDeviceCount: 1,
                provisionedDeviceUDIDs: ["00008150-9999999999999999"],
                filePath: "/tmp/p2.mobileprovision"
            )
        ]

        let summary = DeviceHubService.evaluateWhitelistSummary(for: dev, localProfiles: profiles)
        XCTAssertEqual(summary.authorizedProfileCount, 1)
        XCTAssertEqual(summary.totalDeviceScopedProfileCount, 2)
        XCTAssertEqual(summary.summaryText, "已录入 1 / 2 份")

        let history = [
            BuildRecord(
                projectID: p1.id,
                projectName: "CloudNotes",
                bundleIdentifier: "com.cloudnotes.ios",
                scheme: "CloudNotes",
                configuration: "Release",
                packagingType: .adHoc,
                version: "2.5.0",
                buildNumber: "212",
                gitBranch: "main",
                changelog: "",
                startedAt: now,
                finishedAt: now,
                status: .succeeded,
                ipaPath: "/tmp/CloudNotes.ipa",
                ipaSizeBytes: 24_000_000
            )
        ]
        let installedApps = [
            DeviceInstalledApp(
                bundleIdentifier: "com.cloudnotes.ios",
                name: "CloudNotes",
                version: "2.5.0",
                buildNumber: "210",
                isDeveloperApp: true,
                isRemovable: true,
                appURL: "file:///private/var/containers/Bundle/Application/UUID-ABC/CloudNotes.app/"
            )
        ]
        let procsJSON = """
        {
          "result": {
            "runningProcesses": [
              { "processIdentifier": 100, "executable": "/usr/libexec/SpringBoard" },
              { "processIdentifier": 8421, "executable": "/private/var/containers/Bundle/Application/UUID-ABC/CloudNotes.app/CloudNotes" }
            ]
          }
        }
        """
        let procs = DeviceHubService.parseRunningProcessesJSON(Data(procsJSON.utf8))
        XCTAssertEqual(procs.count, 2)

        let matrix = DeviceHubService.evaluateProjectEligibilityMatrix(
            device: dev,
            projects: [p2, p1],
            selectedProjectID: p1.id,
            localProfiles: profiles,
            buildHistory: history,
            installedApps: installedApps,
            runningProcesses: procs,
            fileExists: { $0 == "/tmp/CloudNotes.ipa" }
        )
        XCTAssertEqual(matrix.count, 2)
        XCTAssertEqual(matrix[0].projectName, "CloudNotes")
        XCTAssertEqual(matrix[0].whitelistState, .authorized(matchedTypes: ["Ad-Hoc"]))
        XCTAssertTrue(matrix[0].hasNewerLocalBuild)
        XCTAssertEqual(matrix[0].runningProcess?.pid, 8421)
        XCTAssertTrue(matrix[0].canDirectInstallLatest)

        XCTAssertEqual(matrix[1].projectName, "CoolFly")
        XCTAssertEqual(matrix[1].whitelistState, .missingUDID(candidateCount: 1))
        XCTAssertFalse(matrix[1].canDirectInstallLatest)

        let sandboxJSON = """
        {
          "result": {
            "files": [
              { "name": "Documents", "relativePath": "Documents", "resources": { "isDirectory": true } },
              { "name": "app.log", "relativePath": "Documents/app.log", "resources": { "isDirectory": false, "fileSize": 4096 } },
              { "name": "CacheDB", "relativePath": "Documents/CacheDB", "resources": { "isDirectory": true, "fileSize": 0 } }
            ]
          }
        }
        """
        let entries = DeviceHubService.parseAppSandboxFilesJSON(Data(sandboxJSON.utf8), baseSubdirectory: "Documents")
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].name, "CacheDB")
        XCTAssertTrue(entries[0].isDirectory)
        XCTAssertEqual(entries[1].name, "app.log")
        XCTAssertEqual(entries[1].sizeBytes, 4096)
    }

    func testBuildHistoryGrouperPerformanceOn300Records() {
        verifyHistoryGrouping(count: 300)
    }

    func testBuildHistoryGrouperPerformanceOn3000Records() {
        verifyHistoryGrouping(count: 3000)
    }

    func testHistoryGroupingWithRepeatedBuildsOfSameVersion() {
        verifyHistoryGrouping(count: 3000, sameVersion: true)
    }

    private func verifyHistoryGrouping(count: Int, sameVersion: Bool = false) {
        let now = Date()
        let pid = UUID()
        var records: [BuildRecord] = []
        records.reserveCapacity(count)
        for i in 0..<count {
            let started = now.addingTimeInterval(-Double(i) * 3600)
            let finished = started.addingTimeInterval(48)
            let status: BuildStatus = (i % 9 == 0) ? .failed : .succeeded
            records.append(BuildRecord(
                projectID: pid,
                projectName: "PerfApp",
                bundleIdentifier: "com.perf.app",
                scheme: "PerfApp",
                configuration: "Release",
                packagingType: .adHoc,
                version: sameVersion ? "1.0" : "2.\(i / 20).\(i % 10)",
                buildNumber: "\(i + 1)",
                gitBranch: "main",
                changelog: "",
                startedAt: started,
                finishedAt: finished,
                status: status,
                ipaSizeBytes: 28_000_000
            ))
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        let byDate = BuildHistoryGrouper.group(records: records, mode: .byDate, referenceDate: now)
        let byVer = BuildHistoryGrouper.group(records: records, mode: .byVersion, referenceDate: now)
        let elapsed = CFAbsoluteTimeGetCurrent() - t0
        XCTAssertFalse(byDate.isEmpty)
        XCTAssertFalse(byVer.isEmpty)
        if sameVersion {
            XCTAssertEqual(byVer.count, 1)
            XCTAssertEqual(byVer.first?.records.map(\.id), records.map(\.id))
        }
        XCTAssertLessThan(elapsed, 0.5, "\(count) 条历史记录分组排序应在 500ms 内完成，实际耗时 \(elapsed)s")
    }

    @MainActor
    func testBuildLogTerminal5000LinesRendersFastInLightAndDarkModes() {
        verifyLogRendering(count: 5000)
    }

    @MainActor
    func testBuildLogTerminal50000LinesInBothThemes() {
        verifyLogRendering(count: 50000)
    }

    @MainActor
    private func verifyLogRendering(count: Int) {
        let lines: [BuildLogLine] = (0..<count).map { i in
            let level: BuildLogLevel = (i % 100 == 0) ? .error : (i % 40 == 0 ? .warning : .info)
            return BuildLogLine(
                level: level,
                text: "[\(i)] CompileSwift normal arm64 ViewController\(i).swift"
            )
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        for scheme in [ColorScheme.dark, ColorScheme.light] {
            let view = BuildLogTerminalView(
                lines: lines,
                revision: 1,
                autoScroll: true,
                targetLogID: lines[100].id,
                resolvedColorScheme: scheme,
                accentColor: .systemBlue,
                onCopyLine: { _ in }
            )
            let host = NSHostingView(rootView: view.frame(width: 640, height: 420))
            host.frame = NSRect(x: 0, y: 0, width: 640, height: 420)
            host.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(host.fittingSize.width, 0)
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - t0
        XCTAssertLessThan(elapsed, 2.0, "\(count) 行日志终端双模式首帧渲染应小于 2s，实际 \(elapsed)s")
    }

    @MainActor
    func testDeviceOverviewV2RendersCleanlyInLightAndDarkAndNarrowModes() throws {
        let store = AppStore(inMemoryOnly: true)
        var proj = IOSProjectRecord(rootPath: "/tmp/CloudNotes")
        proj.lastScan = ProjectScanResult(
            projectRootPath: "/tmp/CloudNotes",
            iosProjectDirectory: "/tmp/CloudNotes",
            projectName: "CloudNotes",
            displayName: "CloudNotes",
            bundleIdentifier: "com.cloudnotes.ios",
            marketingVersion: "2.5.0",
            buildNumber: "210",
            primarySchemes: ["CloudNotes"],
            allSchemes: ["CloudNotes"],
            configurations: ["Debug", "Release"]
        )
        var proj2 = IOSProjectRecord(rootPath: "/tmp/CoolFly")
        proj2.lastScan = ProjectScanResult(
            projectRootPath: "/tmp/CoolFly",
            iosProjectDirectory: "/tmp/CoolFly",
            projectName: "CoolFly",
            displayName: "CoolFly",
            bundleIdentifier: "com.demo.coolfly",
            marketingVersion: "4.12.0",
            buildNumber: "1",
            primarySchemes: ["CoolFly"],
            allSchemes: ["CoolFly"],
            configurations: ["Release"]
        )
        store.projects = [proj, proj2]
        store.selectedProjectID = proj.id

        let dev = ConnectedIOSDevice(
            identifier: "DEV-V13",
            udid: "00008150-0011223344556677",
            name: "QA iPhone 17",
            model: "iPhone 17",
            osVersion: "27.2.1",
            transport: "wired",
            isAvailableNow: true,
            productType: "iPhone18,3",
            osBuildVersion: "24B156",
            cpuArchitecture: "arm64e",
            storageCapacityBytes: 256_000_000_000,
            ecid: "0x123456789ABCDE",
            serialNumber: "M7TEST12345",
            biometrics: "Face ID",
            pairingState: "paired",
            ddiServicesAvailable: true,
            isSystemReadOnly: true,
            hardwareModel: "D47AP",
            cpuPhysicalCores: 6,
            isProductionFused: true,
            bootedFromSnapshot: true,
            hasActionButton: true,
            tunnelTransportProtocol: "tcp"
        )
        store.deviceHub.devices = [dev]
        store.deviceHub.selectedDeviceID = dev.id
        store.deviceHub.hasCompletedInitialScan = true
        store.deviceHub.isDeviceLocked = false
        let previewPNGData = try XCTUnwrap(makeDevicePreviewPNGData())
        let previewImage = try XCTUnwrap(NSImage(data: previewPNGData))
        store.deviceHub.livePreview = DeviceLivePreviewStore(
            transientPreviewProvider: { _ in
                DeviceTransientPreviewResult(
                    succeeded: true,
                    data: previewPNGData,
                    message: "已读取当前设备画面。"
                )
            },
            initialIdleImage: previewImage,
            initialIdlePreviewDeviceID: dev.id
        )
        let app = DeviceInstalledApp(
            bundleIdentifier: "com.cloudnotes.ios",
            name: "CloudNotes",
            version: "2.5.0",
            buildNumber: "210",
            isDeveloperApp: true,
            isRemovable: true,
            appURL: "file:///private/var/containers/Bundle/Application/UUID-1/CloudNotes.app/"
        )
        store.deviceHub.installedApps = [app]
        store.deviceHub.runningProcesses = [
            DeviceRunningProcess(pid: 9012, executablePath: "/private/var/containers/Bundle/Application/UUID-1/CloudNotes.app/CloudNotes")
        ]

        let shouldDump = FileManager.default.fileExists(atPath: "/tmp/ipabuilder_v13_audit")
        let outDir = "/tmp/ipabuilder_ui_audit"
        if shouldDump {
            try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        }

        for (mode, name, size) in [
            (AppThemeMode.dark, "v13_device_v2_dark_std", NSSize(width: 1120, height: 820)),
            (AppThemeMode.light, "v13_device_v2_light_std", NSSize(width: 1120, height: 820)),
            (AppThemeMode.dark, "v13_device_v2_dark_narrow", NSSize(width: 840, height: 740))
        ] {
            store.themeMode = mode
            let appearance = NSAppearance(named: mode == .dark ? .darkAqua : .aqua)
            let root = DeviceWorkbenchView(store: store)
                .background(mode == .dark ? Color(red: 0.08, green: 0.09, blue: 0.12) : Color(red: 0.95, green: 0.95, blue: 0.96))
                .environment(\.colorScheme, mode == .dark ? .dark : .light)
                .frame(width: size.width, height: size.height)
            let host = NSHostingView(rootView: root)
            host.appearance = appearance
            host.frame = NSRect(origin: .zero, size: size)
            let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false
            win.appearance = appearance
            win.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            host.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(host.fittingSize.width, 0)
            if shouldDump, let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: "\(outDir)/\(name).png"))
                }
            }
            win.contentView = nil
            win.orderOut(nil)
        }
    }

    @MainActor
    func testExhaustiveAllScreensAndControlsVisualAudit() throws {
        guard FileManager.default.fileExists(atPath: "/tmp/ipabuilder_v13_audit") else {
            throw XCTSkip("未请求全页面视觉审计")
        }
        let outDir = "/tmp/ipabuilder_ui_audit"
        try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

        let store = AppStore(inMemoryOnly: true)
        var proj = IOSProjectRecord(rootPath: "/tmp/CloudNotes")
        proj.lastScan = ProjectScanResult(
            projectRootPath: "/tmp/CloudNotes",
            iosProjectDirectory: "/tmp/CloudNotes",
            projectName: "CloudNotes",
            displayName: "CloudNotes",
            bundleIdentifier: "com.cloudnotes.ios",
            marketingVersion: "2.5.0",
            buildNumber: "210",
            primarySchemes: ["CloudNotes", "CloudNotesWidget"],
            allSchemes: ["CloudNotes", "CloudNotesWidget"],
            configurations: ["Debug", "Release"]
        )
        var proj2 = IOSProjectRecord(rootPath: "/tmp/CoolFly")
        proj2.lastScan = ProjectScanResult(
            projectRootPath: "/tmp/CoolFly",
            iosProjectDirectory: "/tmp/CoolFly",
            projectName: "CoolFly",
            displayName: "CoolFly",
            bundleIdentifier: "com.demo.coolfly",
            marketingVersion: "4.12.0",
            buildNumber: "1",
            primarySchemes: ["CoolFly"],
            allSchemes: ["CoolFly"],
            configurations: ["Release"]
        )
        store.projects = [proj, proj2]
        store.selectedProjectID = proj.id

        let now = Date()
        store.buildHistory = [
            BuildRecord(
                projectID: proj.id,
                projectName: "CloudNotes",
                bundleIdentifier: "com.cloudnotes.ios",
                scheme: "CloudNotes",
                configuration: "Release",
                packagingType: .adHoc,
                version: "2.5.0",
                buildNumber: "210",
                gitBranch: "release/2.5.0",
                changelog: "优化真机 120Hz 滚动性能与离线预览",
                startedAt: now.addingTimeInterval(-180),
                finishedAt: now.addingTimeInterval(-120),
                status: .succeeded,
                ipaPath: "/tmp/CloudNotes_2.5.0.ipa",
                ipaSizeBytes: 34_800_000
            ),
            BuildRecord(
                projectID: proj.id,
                projectName: "CloudNotes",
                bundleIdentifier: "com.cloudnotes.ios",
                scheme: "CloudNotes",
                configuration: "Release",
                packagingType: .development,
                version: "2.4.9",
                buildNumber: "209",
                gitBranch: "main",
                changelog: "修复签名校验与崩溃日志符号化",
                startedAt: now.addingTimeInterval(-86_400),
                finishedAt: now.addingTimeInterval(-86_330),
                status: .failed,
                ipaSizeBytes: 0,
                errorSummary: "CodeSign failed: missing certificate"
            )
        ]

        store.localProvisioningProfiles = [
            ProvisioningProfileInfo(
                uuid: "UUID-DEV-001",
                name: "iOS Team Provisioning Profile: com.cloudnotes.ios",
                teamID: "TEAM123456",
                teamName: "CloudNotes Studio Co., Ltd.",
                appIDPattern: "TEAM123456.com.cloudnotes.ios",
                creationDate: now.addingTimeInterval(-86_400 * 30),
                expirationDate: now.addingTimeInterval(86_400 * 300),
                profileType: .development,
                provisionedDeviceCount: 18,
                provisionedDeviceUDIDs: ["00008150-0011223344556677"],
                filePath: "/tmp/dev.mobileprovision"
            ),
            ProvisioningProfileInfo(
                uuid: "UUID-ADHOC-002",
                name: "CloudNotes AdHoc Release Profile",
                teamID: "TEAM123456",
                teamName: "CloudNotes Studio Co., Ltd.",
                appIDPattern: "TEAM123456.com.cloudnotes.ios",
                creationDate: now.addingTimeInterval(-86_400 * 120),
                expirationDate: now.addingTimeInterval(86_400 * 12),
                profileType: .adHoc,
                provisionedDeviceCount: 42,
                provisionedDeviceUDIDs: ["00008150-0011223344556677"],
                filePath: "/tmp/adhoc.mobileprovision"
            ),
            ProvisioningProfileInfo(
                uuid: "UUID-COOLFLY-003",
                name: "CoolFly Dev Profile",
                teamID: "TEAM999",
                teamName: "CoolFly Team",
                appIDPattern: "TEAM999.com.demo.coolfly",
                creationDate: now.addingTimeInterval(-86_400 * 10),
                expirationDate: now.addingTimeInterval(86_400 * 180),
                profileType: .development,
                provisionedDeviceCount: 5,
                provisionedDeviceUDIDs: ["00008150-9999999999999999"],
                filePath: "/tmp/coolfly.mobileprovision"
            )
        ]
        store.localSigningIdentities = [
            SigningIdentityInfo(sha1: "AABBCC1122334455", name: "Apple Development: Dev Engineer (TEAM123456)"),
            SigningIdentityInfo(sha1: "DDEEFF6677889900", name: "Apple Distribution: CloudNotes Studio Co., Ltd. (TEAM123456)")
        ]

        store.logStore.replaceAll([
            BuildLogLine(level: .command, text: "$ xcodebuild -workspace CloudNotes.xcworkspace -scheme CloudNotes -configuration Release archive -archivePath /tmp/CloudNotes.xcarchive"),
            BuildLogLine(level: .info, text: "▸ Compiling ViewController.swift normal arm64 com.apple.xcode.tools.swift.compiler (this is an intentionally very long build log line to verify smooth word wrapping across narrow and wide viewports without horizontal clipping or row overlap)"),
            BuildLogLine(level: .warning, text: "⚠️ MainScene.swift:128: warning: 'keyWindow' was deprecated in iOS 13.0"),
            BuildLogLine(level: .error, text: "❌ CodeSign error: Provisioning profile doesn't include signing certificate Apple Distribution: CloudNotes Studio Co., Ltd."),
            BuildLogLine(level: .success, text: "✅ Export succeeded: CloudNotes_2.5.0_AdHoc.ipa (34.8 MB)")
        ])

        let dev1 = ConnectedIOSDevice(
            identifier: "DEV-V13-1",
            udid: "00008150-0011223344556677",
            name: "QA_iPhone17",
            model: "iPhone 17",
            osVersion: "27.2.1",
            transport: "wired",
            isAvailableNow: true,
            productType: "iPhone18,3",
            osBuildVersion: "24B156",
            cpuArchitecture: "arm64e",
            storageCapacityBytes: 256_000_000_000,
            ecid: "0x123456789ABCDE",
            serialNumber: "M7TEST12345",
            biometrics: "Face ID",
            pairingState: "paired",
            ddiServicesAvailable: true,
            isSystemReadOnly: true,
            hardwareModel: "D47AP",
            cpuPhysicalCores: 6,
            isProductionFused: true,
            bootedFromSnapshot: true,
            hasActionButton: true,
            tunnelTransportProtocol: "tcp"
        )
        let dev2 = ConnectedIOSDevice(
            identifier: "DEV-V13-2",
            udid: "00008140-0099887766554433",
            name: "iPad_Pro_QA",
            model: "iPad Pro",
            osVersion: "27.2",
            transport: "localNetwork",
            isAvailableNow: true
        )
        store.deviceHub.devices = [dev1, dev2]
        store.deviceHub.selectedDeviceID = dev1.id
        store.deviceHub.hasCompletedInitialScan = true
        store.deviceHub.isDeviceLocked = false
        store.deviceHub.lastDetailsSyncedAt = now
        store.deviceHub.installedApps = [
            DeviceInstalledApp(bundleIdentifier: "com.cloudnotes.ios", name: "CloudNotes", version: "2.5.0", buildNumber: "210", isDeveloperApp: true, isRemovable: true, appURL: "file:///private/var/containers/Bundle/Application/UUID-1/CloudNotes.app/"),
            DeviceInstalledApp(bundleIdentifier: "com.cloudnotes.beta", name: "CloudNotes Beta 测试版", version: "2.6.0", buildNumber: "220", isDeveloperApp: true, isRemovable: true, appURL: ""),
            DeviceInstalledApp(bundleIdentifier: "com.alibaba.wireless", name: "阿里巴巴", version: "12.29.2", buildNumber: "60673739", isDeveloperApp: false, isRemovable: true, appURL: ""),
            DeviceInstalledApp(bundleIdentifier: "com.baidu.BaiduMobile", name: "百度", version: "15.87.0", buildNumber: "15.87.0.12", isDeveloperApp: false, isRemovable: true, appURL: ""),
            DeviceInstalledApp(bundleIdentifier: "tv.danmaku.bilianime", name: "哔哩哔哩", version: "9.22.0", buildNumber: "92200100", isDeveloperApp: false, isRemovable: true, appURL: ""),
            DeviceInstalledApp(bundleIdentifier: "com.ss.iphone.ugc.Aweme", name: "抖音", version: "41.4.0", buildNumber: "414023", isDeveloperApp: false, isRemovable: true, appURL: "")
        ]
        store.deviceHub.runningProcesses = [
            DeviceRunningProcess(pid: 9012, executablePath: "/private/var/containers/Bundle/Application/UUID-1/CloudNotes.app/CloudNotes")
        ]
        store.deviceHub.crashLogFiles = [
            DeviceCrashLogItem(fileName: "CloudNotes-2026-12-11-194022.ips", remotePath: "/CloudNotes-2026-12-11-194022.ips", sizeBytes: 84_210, modifiedAt: now)
        ]
        store.deviceHub.installedProfiles = [
            DeviceProvisioningProfileItem(uuid: "UUID-DEV-001", name: "iOS Team Provisioning Profile: com.cloudnotes.ios", teamName: "CloudNotes Studio", expirationDate: now.addingTimeInterval(86_400 * 180)),
            DeviceProvisioningProfileItem(uuid: "UUID-EXP-002", name: "Old Expired Profile", teamName: "CloudNotes Studio", expirationDate: now.addingTimeInterval(-86_400 * 5))
        ]

        func render<V: View>(_ view: V, name: String, mode: AppThemeMode, size: NSSize) {
            // 每张审计图独立释放窗口和位图，避免批量截图时累积上百个 AppKit 窗口。
            autoreleasepool {
                store.themeMode = mode
                let scheme: ColorScheme = (mode == .dark ? .dark : .light)
                let appearance = NSAppearance(named: mode == .dark ? .darkAqua : .aqua)
                let wrapped = view
                    .background(mode == .dark ? Color(red: 0.08, green: 0.09, blue: 0.12) : Color(red: 0.94, green: 0.95, blue: 0.97))
                    .environment(\.colorScheme, scheme)
                    .environment(\.isGlassBackdropEnabled, true)
                    .frame(width: size.width, height: size.height)
                let host = NSHostingView(rootView: wrapped)
                host.appearance = appearance
                host.frame = NSRect(origin: .zero, size: size)
                let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
                win.isReleasedWhenClosed = false
                win.appearance = appearance
                win.contentView = host
                host.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.12))
                host.layoutSubtreeIfNeeded()
                do {
                    let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds), name)
                    host.cacheDisplay(in: host.bounds, to: rep)
                    let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]), name)
                    try png.write(to: URL(fileURLWithPath: "\(outDir)/\(name).png"), options: .atomic)
                } catch {
                    XCTFail("无法生成审计图 \(name) · \(error.localizedDescription)")
                }
                win.contentView = nil
                win.close()
            }
        }

        let std = NSSize(width: 1280, height: 820)
        let narrow = NSSize(width: 1060, height: 740)
        let detailStd = NSSize(width: 1040, height: 800)
        let detailNarrow = NSSize(width: 820, height: 720)

        // 空态与满载使用独立数据源，避免空态审计清空后续弹窗所需的工程与设备。
        let empty = AppStore(inMemoryOnly: true)
        for tab in WorkspaceTab.allCases {
            for mode in [AppThemeMode.light, .dark] {
                let suffix = mode == .dark ? "dark" : "light"
                for (source, scope) in [(store, "loaded"), (empty, "empty")] {
                    source.selectedTab = tab
                    source.themeMode = mode
                    for size in [narrow, std] {
                        render(MainWorkbenchView(store: source),
                               name: "audit_\(scope)_\(Int(size.width))_\(tab.rawValue)_\(suffix)",
                               mode: mode, size: size)
                    }
                }
                render(MainWorkbenchView(store: store), name: "audit_min_\(tab.rawValue)_\(suffix)",
                       mode: mode, size: NSSize(width: 1060, height: 700))
            }
        }

        // 1. Device Workbench: Tab 2 (Apps - All User + Developer), Tab 1 (Overview), Tab 3 (Diagnostics)
        render(DeviceWorkbenchView(store: store, initialSection: .apps, initialAppFilter: .all, disableAutoRefreshOnAppear: true), name: "audit_01_device_apps_all_dark", mode: .dark, size: detailStd)
        render(DeviceWorkbenchView(store: store, initialSection: .apps, initialAppFilter: .all, disableAutoRefreshOnAppear: true), name: "audit_02_device_apps_all_light", mode: .light, size: detailStd)
        render(DeviceWorkbenchView(store: store, initialSection: .apps, initialAppFilter: .developer, disableAutoRefreshOnAppear: true), name: "audit_03_device_apps_dev_narrow", mode: .dark, size: detailNarrow)
        render(DeviceWorkbenchView(store: store, initialSection: .overview, disableAutoRefreshOnAppear: true), name: "audit_04_device_overview_dark_narrow", mode: .dark, size: detailNarrow)
        render(DeviceWorkbenchView(store: store, initialSection: .overview, disableAutoRefreshOnAppear: true), name: "audit_05_device_overview_light_std", mode: .light, size: detailStd)
        render(DeviceWorkbenchView(store: store, initialSection: .overview, disableAutoRefreshOnAppear: true), name: "audit_05b_device_overview_dark_std", mode: .dark, size: detailStd)
        let sandboxSampleApp = DeviceInstalledApp(
            bundleIdentifier: "com.cloudnotes.ios",
            name: "CloudNotes",
            version: "2.5.0",
            buildNumber: "210",
            isDeveloperApp: true,
            isRemovable: true,
            appURL: "file:///private/var/containers/Bundle/Application/UUID-1/CloudNotes.app/"
        )
        render(
            DeviceSandboxBrowserSheet(
                device: dev1,
                displayName: dev1.name,
                app: sandboxSampleApp,
                resolvedColorScheme: .dark,
                onExportAllDocuments: {},
                onNotify: { _ in }
            ),
            name: "audit_31_sandbox_browser_dark",
            mode: .dark,
            size: NSSize(width: 740, height: 520)
        )
        render(
            DeviceSandboxBrowserSheet(
                device: dev1,
                displayName: dev1.name,
                app: sandboxSampleApp,
                resolvedColorScheme: .light,
                onExportAllDocuments: {},
                onNotify: { _ in }
            ),
            name: "audit_32_sandbox_browser_light",
            mode: .light,
            size: NSSize(width: 740, height: 520)
        )
        render(DeviceWorkbenchView(store: store, initialSection: .captureDiagnostics), name: "audit_06_device_diag_dark", mode: .dark, size: detailStd)
        render(DeviceWorkbenchView(store: store, initialSection: .captureDiagnostics), name: "audit_07_device_diag_light_narrow", mode: .light, size: detailNarrow)

        // 2. Full MainWorkbenchView across all primary tabs (Dark + Light + Narrow)
        store.selectedTab = .overview
        render(MainWorkbenchView(store: store), name: "audit_08_main_overview_dark", mode: .dark, size: std)
        render(MainWorkbenchView(store: store), name: "audit_09_main_overview_light_narrow", mode: .light, size: narrow)

        store.selectedTab = .build
        render(MainWorkbenchView(store: store), name: "audit_10_main_build_dark", mode: .dark, size: std)
        render(MainWorkbenchView(store: store), name: "audit_11_main_build_light_narrow", mode: .light, size: narrow)

        store.selectedTab = .history
        render(MainWorkbenchView(store: store), name: "audit_12_main_history_dark", mode: .dark, size: std)
        render(MainWorkbenchView(store: store), name: "audit_13_main_history_light_narrow", mode: .light, size: narrow)

        store.selectedTab = .signingAssets
        render(MainWorkbenchView(store: store), name: "audit_14_main_signing_dark_narrow", mode: .dark, size: narrow)
        render(MainWorkbenchView(store: store), name: "audit_15_main_signing_light", mode: .light, size: std)

        store.selectedTab = .ipaInspector
        render(MainWorkbenchView(store: store), name: "audit_16_main_inspector_dark", mode: .dark, size: std)
        render(MainWorkbenchView(store: store), name: "audit_17_main_inspector_light", mode: .light, size: std)

        store.selectedTab = .distribute
        render(MainWorkbenchView(store: store), name: "audit_18_main_dist_dark", mode: .dark, size: std)
        render(MainWorkbenchView(store: store), name: "audit_19_main_dist_light_narrow", mode: .light, size: narrow)

        store.selectedTab = .settings
        render(MainWorkbenchView(store: store), name: "audit_20_main_settings_dark", mode: .dark, size: std)
        render(MainWorkbenchView(store: store), name: "audit_21_main_settings_light_narrow", mode: .light, size: narrow)

        // 3. MenuBar Console, Build Wizard & Key Sheets (at actual sheet frames)
        if var wizardProj = store.projects.first {
            wizardProj.workbenchMode = .wizard
            store.projects[0] = wizardProj
            store.selectedTab = .build
            render(MainWorkbenchView(store: store), name: "audit_28_main_build_wizard_light_narrow", mode: .light, size: narrow)
            wizardProj.workbenchMode = .expert
            store.projects[0] = wizardProj
        }
        render(MenuBarConsoleView(store: store), name: "audit_22_menubar_dark", mode: .dark, size: NSSize(width: 360, height: 520))
        render(MenuBarConsoleView(store: store), name: "audit_23_menubar_light", mode: .light, size: NSSize(width: 360, height: 520))
        let configurationStore = AppStore(inMemoryOnly: true)
        configurationStore.projects = [proj]
        configurationStore.selectedProjectID = proj.id
        configurationStore.distributionProfiles = [DistributionProfile(name: "开发包发布", platform: .pgyer)]
        configurationStore.botConfigs = [BotConfig(name: "测试通知", platform: .feishu, webhookURL: "")]
        configurationStore.emailConfigs = [EmailNotificationConfig(name: "测试邮件")]
        configurationStore.dsymUploadConfigs = [DSYMUploadConfig(name: "崩溃监控", platform: .sentry)]
        for mode in [AppThemeMode.light, .dark] {
            let suffix = mode == .dark ? "dark" : "light"
            configurationStore.themeMode = mode
            for section in 0...3 {
                for size in [narrow, std] {
                    render(DistributionAndBotsView(store: configurationStore, project: proj, initialSection: section),
                           name: "audit_delivery_\(section)_\(suffix)_\(Int(size.width))",
                           mode: mode, size: NSSize(width: size.width - 266, height: size.height))
                }
            }
            render(CommandPaletteSheet(store: store), name: "audit_24_sheet_palette_\(suffix)", mode: mode, size: NSSize(width: 580, height: 420))
            render(BuildQueueSheet(store: store), name: "audit_25_sheet_queue_\(suffix)", mode: mode, size: NSSize(width: 640, height: 500))
            render(ReleaseNotesComposerSheet(store: store, project: proj), name: "audit_sheet_notes_\(suffix)", mode: mode, size: NSSize(width: 600, height: 620))
            render(DeviceUDIDAuthorizeSheet(store: store, device: dev1, projectID: proj.id, projectName: "CloudNotes",
                                           bundleID: "com.cloudnotes.ios", localIPAPath: nil),
                   name: "audit_sheet_authorize_\(suffix)", mode: mode, size: NSSize(width: 540, height: 560))
            render(ActivityCenterPopover(store: store), name: "audit_activity_\(suffix)", mode: mode, size: NSSize(width: 400, height: 510))
        }
        render(CrashSymbolicatorSheet(store: store), name: "audit_26_sheet_crash_dark", mode: .dark, size: NSSize(width: 860, height: 640))
        render(TeamSigningVaultSheet(store: store), name: "audit_27_sheet_vault_light", mode: .light, size: NSSize(width: 560, height: 460))
        render(VaultPruneSheet(store: store), name: "audit_29_sheet_prune_dark", mode: .dark, size: NSSize(width: 500, height: 590))
        render(IPAResignWorkbenchView(store: store, installTarget: .constant(nil)), name: "audit_30_ipa_resign_dark", mode: .dark, size: detailStd)
    }

    /// 生成仅用于布局验收的原始手机屏幕比例图像，验证机身框不会因固定尺寸产生左右黑边。
    @MainActor
    private func makeDevicePreviewPNGData() -> Data? {
        let pixelWidth = 402
        let pixelHeight = 874
        let width = CGFloat(pixelWidth)
        let height = CGFloat(pixelHeight)
        guard let representation = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: representation) else {
            return nil
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        defer {
            NSGraphicsContext.restoreGraphicsState()
        }

        NSGradient(
            colors: [
                NSColor(calibratedRed: 0.10, green: 0.32, blue: 0.68, alpha: 1),
                NSColor(calibratedRed: 0.55, green: 0.25, blue: 0.62, alpha: 1)
            ]
        )?.draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: -90)

        NSColor.white.withAlphaComponent(0.16).setFill()
        NSBezierPath(roundedRect: NSRect(x: 16, y: 786, width: 370, height: 64), xRadius: 20, yRadius: 20).fill()

        let palette: [NSColor] = [.systemGreen, .systemBlue, .systemOrange, .systemPink]
        for row in 0..<6 {
            for column in 0..<4 {
                let index = row * 4 + column
                palette[index % palette.count].withAlphaComponent(0.92).setFill()
                let rect = NSRect(
                    x: 28 + CGFloat(column) * 92,
                    y: 650 - CGFloat(row) * 108,
                    width: 62,
                    height: 62
                )
                NSBezierPath(roundedRect: rect, xRadius: 14, yRadius: 14).fill()
            }
        }

        NSColor.white.withAlphaComponent(0.24).setFill()
        NSBezierPath(roundedRect: NSRect(x: 24, y: 18, width: 354, height: 84), xRadius: 28, yRadius: 28).fill()
        return representation.representation(using: .png, properties: [:])
    }
}
