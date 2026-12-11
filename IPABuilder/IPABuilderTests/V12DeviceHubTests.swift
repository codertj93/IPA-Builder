import XCTest
import SwiftUI
import CryptoKit
import AppKit
@testable import IPABuilder

final class V12DeviceHubTests: XCTestCase {
    func testDeviceHubJSONParsersFilterSystemNoiseAndSortProperly() {
        let lockJSON = #"{"result":{"passcodeRequired":true}}"#.data(using: .utf8)!
        XCTAssertEqual(DeviceHubService.parseLockStateJSON(lockJSON), true)

        let appsJSON = """
        {
          "result": {
            "apps": [
              {"bundleIdentifier":"com.apple.mobilesafari","name":"Safari","version":"18.0"},
              {"bundleIdentifier":"com.demo.beta","name":"BetaApp","version":"2.1.0","bundleVersion":"42","developerApp":true,"removable":true},
              {"bundleIdentifier":"com.vendor.storeapp","name":"AStoreApp","version":"1.0","developerApp":false,"removable":true}
            ]
          }
        }
        """.data(using: .utf8)!
        let apps = DeviceHubService.parseInstalledAppsJSON(appsJSON)
        XCTAssertEqual(apps.count, 2)
        XCTAssertEqual(apps.first?.bundleIdentifier, "com.demo.beta")
        XCTAssertTrue(apps.first?.isDeveloperApp == true)

        let profilesJSON = """
        {
          "result": {
            "profiles": [
              {"uuid":"u-valid","name":"Valid Profile","teamName":"Demo Team","expirationDate":"2099-01-01T00:00:00Z"},
              {"uuid":"u-expired","name":"Old Profile","teamName":"Demo Team","expirationDate":"2020-01-01T00:00:00Z"}
            ]
          }
        }
        """.data(using: .utf8)!
        let profiles = DeviceHubService.parseDeviceProfilesJSON(profilesJSON)
        XCTAssertEqual(profiles.count, 2)
        XCTAssertEqual(profiles.first?.uuid, "u-expired")
        XCTAssertTrue(profiles.first?.isExpired == true)

        let crashJSON = """
        {
          "result": {
            "files": [
              {"relativePath":"Analytics-2026-01-01.ips","size":1024},
              {"relativePath":"DemoApp-2026-06-01-120000.ips","size":8192,"lastModDate":"2026-06-01T12:00:00Z"}
            ]
          }
        }
        """.data(using: .utf8)!
        let crashes = DeviceHubService.parseCrashLogsJSON(crashJSON)
        XCTAssertEqual(crashes.count, 1)
        XCTAssertEqual(crashes.first?.fileName, "DemoApp-2026-06-01-120000.ips")
    }

    func testDevicePrivacyHelpersShowFullUDIDByDefaultAndMaskOnlyInPresentationMode() {
        let dev = ConnectedIOSDevice(
            identifier: "CORE-123",
            udid: "00008130-001122334455667E",
            name: "QA iPhone 16 Pro",
            model: "iPhone 16 Pro",
            osVersion: "18.5",
            transport: "wired",
            isAvailableNow: true
        )

        XCTAssertEqual(DeviceHubService.displayName(for: dev, privacyMode: false), "QA iPhone 16 Pro")
        XCTAssertEqual(DeviceHubService.displayUDID(for: dev, privacyMode: false), "00008130-001122334455667E")

        let maskedName = DeviceHubService.displayName(for: dev, privacyMode: true)
        let maskedUDID = DeviceHubService.displayUDID(for: dev, privacyMode: true)
        XCTAssertFalse(maskedName.contains("QA"))
        XCTAssertTrue(maskedUDID.contains("••••"))
        XCTAssertTrue(maskedUDID.hasPrefix("0000"))
        XCTAssertTrue(maskedUDID.hasSuffix("667E"))
    }

    func testXcode27DevicectlJSONParsesRealHardwareUDIDAndStrictDisconnectState() {
        // 还原真实 Xcode 27 devicectl 输出结构：properties.hardware 无 udid，properties.connection 用 state 而非 tunnelState
        let xcode27JSON = """
        {
          "result": {
            "devices": [
              {
                "identifier": "CORE-UUID-ONLINE",
                "visibilityClass": "default",
                "properties": {
                  "hardware": {"reality": "physical", "platform": "iOS", "deviceType": "iPhone", "marketingName": "iPhone 17"},
                  "software": {"osVersionNumber": "27.2.1"},
                  "connection": {"state": "connected", "transportType": "wired", "pairingState": "paired"}
                },
                "hardwareProperties": {"udid": "00008150-0011223344556677", "reality": "physical", "platform": "iOS"},
                "deviceProperties": {"name": "QA iPhone 17", "osVersionNumber": "27.2.1", "developerModeStatus": "enabled"},
                "connectionProperties": {"transportType": "wired", "tunnelState": "connected", "pairingState": "paired"}
              },
              {
                "identifier": "CORE-UUID-UNPLUGGED",
                "visibilityClass": "default",
                "properties": {
                  "hardware": {"reality": "physical", "platform": "iOS", "deviceType": "iPhone", "marketingName": "iPhone 16 Pro"},
                  "software": {"osVersionNumber": "18.5"},
                  "connection": {"state": "unavailable", "transportType": "wired", "pairingState": "paired"}
                },
                "hardwareProperties": {"udid": "00008130-AABBCCDDEEFF0011", "reality": "physical", "platform": "iOS"},
                "deviceProperties": {"name": "Old Unplugged iPhone", "osVersionNumber": "18.5"},
                "connectionProperties": {"transportType": "wired", "tunnelState": "unavailable", "pairingState": "paired"}
              }
            ]
          }
        }
        """.data(using: .utf8)!

        let parsed = DeviceInstallService.parseDevicesJSON(xcode27JSON)
        XCTAssertEqual(parsed.count, 2)

        let online = parsed.first { $0.identifier == "CORE-UUID-ONLINE" }
        XCTAssertEqual(online?.udid, "00008150-0011223344556677")
        XCTAssertEqual(online?.name, "QA iPhone 17")
        XCTAssertEqual(online?.isAvailableNow, true)

        // 关键回归保护：即使 transportType 为 wired，只要 state/tunnelState 为 unavailable 必须判定为离线！
        let unplugged = parsed.first { $0.identifier == "CORE-UUID-UNPLUGGED" }
        XCTAssertEqual(unplugged?.udid, "00008130-AABBCCDDEEFF0011")
        XCTAssertEqual(unplugged?.isAvailableNow, false)
    }

    @MainActor
    func testSidebarDeviceStatusCardRendersAllThreeStatesInLightAndDarkModes() {
        let store = AppStore(inMemoryOnly: true)
        for mode in [AppThemeMode.light, AppThemeMode.dark] {
            store.themeMode = mode

            // State 1: Idle unconnected
            store.deviceHub.devices = []
            store.deviceHub.lastDisconnectedDeviceName = nil
            let h1 = NSHostingView(rootView: SidebarDeviceStatusCard(store: store))
            h1.frame = NSRect(x: 0, y: 0, width: 240, height: 60)
            h1.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(h1.fittingSize.width, 0)

            // State 2: Recently disconnected
            store.deviceHub.lastDisconnectedDeviceName = "QA iPhone 17"
            let h2 = NSHostingView(rootView: SidebarDeviceStatusCard(store: store))
            h2.frame = NSRect(x: 0, y: 0, width: 240, height: 60)
            h2.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(h2.fittingSize.width, 0)

            // State 3: Connected online
            store.deviceHub.devices = [
                ConnectedIOSDevice(identifier: "D1", udid: "00008150-0011223344556677", name: "QA iPhone 17", model: "iPhone 17", osVersion: "27.2.1", transport: "wired", isAvailableNow: true)
            ]
            let h3 = NSHostingView(rootView: SidebarDeviceStatusCard(store: store))
            h3.frame = NSRect(x: 0, y: 0, width: 240, height: 60)
            h3.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(h3.fittingSize.width, 0)
        }
    }

    func testAppleES256JWTBuilderGeneratesValidES256Token() throws {
        let ephemeralKey = P256.Signing.PrivateKey()
        let pem = ephemeralKey.pemRepresentation
        let token = try AppleES256JWTBuilder.makeToken(
            keyID: "ABC123DEF4",
            issuerID: "TEAM123456",
            audience: "appstoreconnect-v1",
            privateKeyPEM: pem,
            ttlSeconds: 600
        )
        let parts = token.split(separator: ".")
        XCTAssertEqual(parts.count, 3)
        XCTAssertFalse(parts[0].isEmpty)
        XCTAssertFalse(parts[1].isEmpty)
        XCTAssertFalse(parts[2].isEmpty)
    }

    @MainActor
    func testDeviceHubSheetRendersCleanlyInLightAndDarkModes() {
        let store = AppStore(inMemoryOnly: true)
        store.deviceHub.devices = [
            ConnectedIOSDevice(
                identifier: "DEV-1",
                udid: "00008130-001122334455667E",
                name: "Test iPhone 16 Pro",
                model: "iPhone 16 Pro",
                osVersion: "18.5",
                transport: "wired",
                isAvailableNow: true,
                productType: "iPhone17,1",
                osBuildVersion: "22F76",
                cpuArchitecture: "arm64e",
                storageCapacityBytes: 256_000_000_000,
                ecid: "0x00112233445566",
                serialNumber: "F2LTEST12345",
                biometrics: "Face ID",
                pairingState: "paired",
                ddiServicesAvailable: true
            )
        ]

        XCTAssertEqual(store.deviceHub.devices.first?.formattedStorageCapacity, "256 GB")

        for mode in [AppThemeMode.light, AppThemeMode.dark] {
            store.themeMode = mode
            let host = NSHostingView(rootView: DeviceWorkbenchView(store: store))
            host.frame = NSRect(x: 0, y: 0, width: 1080, height: 760)
            host.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(host.fittingSize.width, 0)
        }

        // Multi-device state (2 online physical devices) renders cleanly in both Sidebar & Full-Page Workbench
        store.deviceHub.devices = [
            ConnectedIOSDevice(
                identifier: "DEV-1",
                udid: "00008130-001122334455667E",
                name: "Test iPhone 17",
                model: "iPhone 17",
                osVersion: "27.2.1",
                transport: "wired",
                isAvailableNow: true
            ),
            ConnectedIOSDevice(
                identifier: "DEV-2",
                udid: "00008130-9988776655443322",
                name: "QA iPad Pro",
                model: "iPad Pro",
                osVersion: "18.5",
                transport: "localNetwork",
                isAvailableNow: true
            )
        ]
        store.deviceHub.selectDevice("DEV-2")
        XCTAssertEqual(store.deviceHub.selectedDeviceID, "DEV-2")

        let multiSidebar = NSHostingView(rootView: SidebarDeviceStatusCard(store: store))
        multiSidebar.frame = NSRect(x: 0, y: 0, width: 244, height: 140)
        multiSidebar.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(multiSidebar.fittingSize.width, 0)

        let multiWorkbench = NSHostingView(rootView: DeviceWorkbenchView(store: store))
        multiWorkbench.frame = NSRect(x: 0, y: 0, width: 1080, height: 760)
        multiWorkbench.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(multiWorkbench.fittingSize.width, 0)

        // Offline/disconnected full-page state renders cleanly without dead tabs
        store.deviceHub.devices = [
            ConnectedIOSDevice(
                identifier: "DEV-1",
                udid: "00008130-001122334455667E",
                name: "Test iPhone 16 Pro",
                model: "iPhone 16 Pro",
                osVersion: "18.5",
                transport: "wired",
                isAvailableNow: false
            )
        ]
        store.deviceHub.lastDisconnectedDeviceName = "Test iPhone 16 Pro"
        let offlineHost = NSHostingView(rootView: DeviceWorkbenchView(store: store))
        offlineHost.frame = NSRect(x: 0, y: 0, width: 1080, height: 760)
        offlineHost.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(offlineHost.fittingSize.width, 0)
    }

    func testProvisioningProfileContainsDeviceUDIDAndScreenshotGalleryManagement() {
        let profile = ProvisioningProfileInfo(
            uuid: "UUID-1",
            name: "Dev Profile",
            teamID: "TEAM123456",
            teamName: "Demo Team",
            appIDPattern: "TEAM123456.com.demo.app",
            creationDate: nil,
            expirationDate: Date().addingTimeInterval(86400),
            profileType: .development,
            provisionedDeviceCount: 2,
            provisionedDeviceUDIDs: ["00008150-0011223344556677", "00008130-AABBCCDDEEFF0011"],
            filePath: "/tmp/dev.mobileprovision"
        )
        XCTAssertTrue(profile.containsDeviceUDID("00008150-0011223344556677"))
        XCTAssertTrue(profile.containsDeviceUDID("  00008130-aabbccddeeff0011 "))
        XCTAssertFalse(profile.containsDeviceUDID("00008150-9999999999999999"))

        let dev = ConnectedIOSDevice(
            identifier: "DEV-REG",
            udid: "00008150-0011223344556677",
            name: "QA iPhone 17",
            model: "iPhone 17",
            osVersion: "27.2.1",
            transport: "wired",
            isAvailableNow: true,
            productType: "iPhone18,3",
            osBuildVersion: "24B156",
            ecid: "0x123456",
            serialNumber: "SECRET_SERIAL_999"
        )
        let card = DeviceHubService.deviceRegistrationSummary(for: dev, privacyMode: false)
        XCTAssertTrue(card.contains("QA iPhone 17"))
        XCTAssertTrue(card.contains("00008150-0011223344556677"))
        XCTAssertTrue(card.contains("iPhone 17 (iPhone18,3)"))
        // 登记卡片绝不暴露敏感设备序列号
        XCTAssertFalse(card.contains("SECRET_SERIAL_999"))

        // Apple Developer Portal 批量导入 TSV 格式验证
        let tsv = DeviceHubService.applePortalDevicesTSV(for: [dev])
        XCTAssertTrue(tsv.hasPrefix("Device ID\tDevice Name\tDevice Platform\n"))
        XCTAssertTrue(tsv.contains("00008150-0011223344556677\tQA iPhone 17\tios"))
    }

    @MainActor
    func testDeviceScreenshotThumbnailCacheAndTransientReset() throws {
        // 1. 生成一张 600×900 测试 PNG，验证截屏缓存命中、260px 缩略图降采样及失效清理
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ipabuilder-shot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let pngURL = tmpDir.appendingPathComponent("device_shot.png")
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 600,
            pixelsHigh: 900,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        let pngData = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try pngData.write(to: pngURL)

        let full1 = MediaCacheService.shared.deviceScreenshotImage(atPath: pngURL.path)
        let full2 = MediaCacheService.shared.deviceScreenshotImage(atPath: pngURL.path)
        XCTAssertNotNil(full1)
        XCTAssertTrue(full1 === full2, "截屏原图应命中 LRU 内存缓存")

        let thumb1 = MediaCacheService.shared.deviceScreenshotThumbnail(atPath: pngURL.path)
        let thumb2 = MediaCacheService.shared.deviceScreenshotThumbnail(atPath: pngURL.path)
        XCTAssertNotNil(thumb1)
        XCTAssertTrue(thumb1 === thumb2, "截屏缩略图应命中 LRU 内存缓存")
        XCTAssertLessThanOrEqual(max(thumb1?.size.width ?? 999, thumb1?.size.height ?? 999), 260)

        MediaCacheService.shared.invalidateDeviceScreenshot(atPath: pngURL.path)

        // 2. 验证 clearTransientDeviceDetails 原子重置加载态与时间戳
        let hub = DeviceHubStore()
        hub.isLoadingDeviceDetails = true
        hub.lastDetailsSyncedAt = Date()
        hub.isDeviceLocked = false
        hub.installedApps = [
            DeviceInstalledApp(bundleIdentifier: "com.demo.app", name: "Demo", version: "1.0", buildNumber: "1", isDeveloperApp: true, isRemovable: true)
        ]
        hub.clearTransientDeviceDetails()
        XCTAssertFalse(hub.isLoadingDeviceDetails)
        XCTAssertNil(hub.lastDetailsSyncedAt)
        XCTAssertNil(hub.isDeviceLocked)
        XCTAssertTrue(hub.installedApps.isEmpty)
    }
}
