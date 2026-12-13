import XCTest
@testable import IPABuilder

final class V13DeviceReplacementAndMultiDeviceTests: XCTestCase {
    @MainActor
    func testPrimaryDeviceFallsBackToOnlineDeviceWhenSelectedDeviceIsOffline() {
        let hub = DeviceHubStore()
        let offline = ConnectedIOSDevice(
            identifier: "CORE-OFFLINE",
            udid: "00008150-0000000000000001",
            name: "Offline iPhone",
            model: "iPhone 17",
            osVersion: "27.2",
            transport: "wired",
            isAvailableNow: false,
            connectionState: .offline
        )
        let online = ConnectedIOSDevice(
            identifier: "CORE-ONLINE",
            udid: "00008150-0000000000000002",
            name: "Online iPhone",
            model: "iPhone 16",
            osVersion: "18.5",
            transport: "wired",
            isAvailableNow: true,
            connectionState: .coreDeviceReady
        )
        hub.devices = [offline, online]
        hub.selectedDeviceID = offline.id

        XCTAssertEqual(hub.primaryDevice?.id, online.id)
    }

    func testParserMergesDuplicatePhysicalRecordsWithSameUDID() throws {
        let json = """
        {
          "result": {
            "devices": [
              {
                "identifier": "CORE-READY",
                "visibilityClass": "default",
                "properties": {
                  "hardware": {
                    "reality": "physical",
                    "platform": "iOS",
                    "deviceType": "iPhone",
                    "marketingName": "iPhone 17"
                  },
                  "state": {"name": "QA iPhone"},
                  "connection": {"state": "connected", "transportType": "wired", "pairingState": "paired"}
                },
                "hardwareProperties": {"udid": "00008150-0011223344556677"},
                "deviceProperties": {"osVersionNumber": "27.2"}
              },
              {
                "identifier": "CORE-STALE",
                "visibilityClass": "default",
                "properties": {
                  "hardware": {
                    "reality": "physical",
                    "platform": "iOS",
                    "deviceType": "iPhone",
                    "marketingName": "iPhone 17"
                  },
                  "state": {"name": "QA iPhone"},
                  "connection": {"state": "unavailable", "transportType": "wired", "pairingState": "paired"}
                },
                "hardwareProperties": {"udid": "00008150-0011223344556677"},
                "deviceProperties": {"osVersionNumber": "27.2"}
              }
            ]
          }
        }
        """

        let devices = DeviceInstallService.parseDevicesJSON(Data(json.utf8))

        XCTAssertEqual(devices.count, 1)
        XCTAssertEqual(devices.first?.udid, "00008150-0011223344556677")
        XCTAssertEqual(devices.first?.identifier, "CORE-READY")
        XCTAssertEqual(devices.first?.connectionState, .coreDeviceReady)
    }

    @MainActor
    func testRefreshSelectsReplacementDeviceAndClearsPreviousDeviceDetails() async {
        let previous = ConnectedIOSDevice(
            identifier: "CORE-PREVIOUS",
            udid: "00008150-0000000000000011",
            name: "Previous iPhone",
            model: "iPhone 15",
            osVersion: "17.5",
            transport: "wired",
            isAvailableNow: true,
            connectionState: .coreDeviceReady
        )
        let replacement = ConnectedIOSDevice(
            identifier: "CORE-REPLACEMENT",
            udid: "00008150-0000000000000022",
            name: "Replacement iPhone",
            model: "iPhone 17",
            osVersion: "27.2",
            transport: "wired",
            isAvailableNow: true,
            connectionState: .coreDeviceReady
        )
        let provider = DeviceSnapshotProvider(snapshots: [[replacement]])
        let hub = DeviceHubStore(deviceDiscovery: { await provider.next() })
        hub.devices = [previous]
        hub.selectedDeviceID = previous.id
        hub.hasCompletedInitialScan = true
        hub.detailsByDeviceID[previous.id] = DeviceDetailSnapshot(
            installedApps: [
                DeviceInstalledApp(
                    bundleIdentifier: "com.example.previous",
                    name: "Previous",
                    version: "1.0",
                    buildNumber: "1",
                    isDeveloperApp: true,
                    isRemovable: true
                )
            ],
            lastSyncedAt: Date()
        )

        await hub.refreshDevices(force: true, silent: true)

        XCTAssertEqual(hub.selectedDeviceID, replacement.id)
        XCTAssertTrue(hub.detailsByDeviceID[previous.id] == nil)
        XCTAssertTrue(hub.availableDevices.contains { $0.id == replacement.id })
    }

    @MainActor
    func testRefreshMigratesSelectionAndSnapshotWhenSameDeviceGetsNewCoreDeviceIdentifier() async {
        let previous = ConnectedIOSDevice(
            identifier: "CORE-OLD-IDENTIFIER",
            udid: "00008150-0000000000000033",
            name: "QA iPhone",
            model: "iPhone 17",
            osVersion: "27.2",
            transport: "wired",
            isAvailableNow: true,
            connectionState: .coreDeviceReady
        )
        let refreshed = ConnectedIOSDevice(
            identifier: "CORE-NEW-IDENTIFIER",
            udid: previous.udid,
            name: previous.name,
            model: previous.model,
            osVersion: previous.osVersion,
            transport: previous.transport,
            isAvailableNow: true,
            connectionState: .coreDeviceReady
        )
        let snapshot = DeviceDetailSnapshot(
            installedApps: [
                DeviceInstalledApp(
                    bundleIdentifier: "com.example.qa",
                    name: "QA App",
                    version: "2.0",
                    buildNumber: "20",
                    isDeveloperApp: true,
                    isRemovable: true
                )
            ],
            lastSyncedAt: Date()
        )
        let provider = DeviceSnapshotProvider(snapshots: [[refreshed]])
        let hub = DeviceHubStore(deviceDiscovery: { await provider.next() })
        hub.devices = [previous]
        hub.selectedDeviceID = previous.id
        hub.hasCompletedInitialScan = true
        hub.detailsByDeviceID[previous.id] = snapshot

        await hub.refreshDevices(force: true, silent: true)

        XCTAssertEqual(hub.selectedDeviceID, refreshed.id)
        XCTAssertNil(hub.detailsByDeviceID[previous.id])
        XCTAssertEqual(hub.detailsByDeviceID[refreshed.id], snapshot)
    }

    @MainActor
    func testScreenshotsAndLatestCaptureAreScopedToRequestedDevice() {
        let hub = DeviceHubStore()
        let older = DeviceScreenshotItem(
            id: UUID(),
            filePath: "/tmp/device-a-old.png",
            deviceName: "QA iPhone A",
            capturedAt: Date(timeIntervalSince1970: 100),
            deviceID: "DEVICE-A"
        )
        let newer = DeviceScreenshotItem(
            id: UUID(),
            filePath: "/tmp/device-a-new.png",
            deviceName: "QA iPhone A",
            capturedAt: Date(timeIntervalSince1970: 300),
            deviceID: "DEVICE-A"
        )
        let otherDevice = DeviceScreenshotItem(
            id: UUID(),
            filePath: "/tmp/device-b.png",
            deviceName: "QA iPhone B",
            capturedAt: Date(timeIntervalSince1970: 500),
            deviceID: "DEVICE-B"
        )
        hub.capturedScreenshots = [otherDevice, older, newer]

        XCTAssertEqual(hub.screenshots(forDeviceID: "DEVICE-A").map(\.id), [newer.id, older.id])
        XCTAssertEqual(hub.latestScreenshot(forDeviceID: "DEVICE-A")?.id, newer.id)
    }

    @MainActor
    func testSelectDeviceRejectsOfflineTarget() {
        let hub = DeviceHubStore()
        let online = ConnectedIOSDevice(
            identifier: "CORE-ONLINE",
            udid: "00008150-0000000000000044",
            name: "Online iPhone",
            model: "iPhone 17",
            osVersion: "27.2",
            transport: "wired",
            isAvailableNow: true,
            connectionState: .coreDeviceReady
        )
        let offline = ConnectedIOSDevice(
            identifier: "CORE-OFFLINE",
            udid: "00008150-0000000000000055",
            name: "Offline iPhone",
            model: "iPhone 16",
            osVersion: "18.5",
            transport: "wired",
            isAvailableNow: false,
            connectionState: .offline
        )
        hub.devices = [online, offline]
        hub.selectedDeviceID = online.id

        hub.selectDevice(offline.id)

        XCTAssertEqual(hub.selectedDeviceID, online.id)
    }

    @MainActor
    func testClearScreenshotsRemovesOnlyTargetDeviceItems() {
        let hub = DeviceHubStore()
        let deviceA = DeviceScreenshotItem(
            id: UUID(),
            filePath: "/tmp/nonexistent-device-a.png",
            deviceName: "QA iPhone A",
            capturedAt: Date(),
            deviceID: "DEVICE-A"
        )
        let deviceB = DeviceScreenshotItem(
            id: UUID(),
            filePath: "/tmp/nonexistent-device-b.png",
            deviceName: "QA iPhone B",
            capturedAt: Date(),
            deviceID: "DEVICE-B"
        )
        hub.capturedScreenshots = [deviceA, deviceB]

        hub.clearScreenshots(forDeviceID: "DEVICE-A")

        XCTAssertEqual(hub.capturedScreenshots.map(\.id), [deviceB.id])
    }

    func testBatchInstallPreflightBlocksUnauthorizedDeviceBeforeCLIExecution() {
        let authorized = ConnectedIOSDevice(
            identifier: "CORE-AUTHORIZED",
            udid: "00008150-0000000000000066",
            name: "Authorized iPhone",
            model: "iPhone 17",
            osVersion: "27.2",
            transport: "wired",
            isAvailableNow: true,
            connectionState: .coreDeviceReady,
            developerModeDisabled: false,
            pairingState: "paired"
        )
        let unauthorized = ConnectedIOSDevice(
            identifier: "CORE-UNAUTHORIZED",
            udid: "00008150-0000000000000077",
            name: "Unauthorized iPhone",
            model: "iPhone 16",
            osVersion: "18.5",
            transport: "wired",
            isAvailableNow: true,
            connectionState: .coreDeviceReady,
            developerModeDisabled: false,
            pairingState: "paired"
        )
        let policy = IPAInstallPolicy(
            isEnterpriseAllDevices: false,
            hasEmbeddedProfile: true,
            provisionedUDIDs: ["00008150-0000000000000066"],
            minimumOSVersion: "15.0",
            profileName: "QA Development"
        )

        let decisions = DeviceInstallService.makeBatchInstallDecisions(
            devices: [authorized, unauthorized],
            policy: policy
        )

        XCTAssertEqual(decisions.count, 2)
        XCTAssertTrue(decisions[0].eligibility.canInstall)
        XCTAssertFalse(decisions[1].eligibility.canInstall)
        XCTAssertEqual(decisions[1].eligibility.badgeText, "UDID 未授权")
    }

    @MainActor
    func testRealConnectedLegacyDeviceExposesHardwareUDIDWhenAuditRequested() async throws {
        guard FileManager.default.fileExists(atPath: "/tmp/ipabuilder_real_device_audit") else {
            throw XCTSkip("未请求本机真机发现审计")
        }

        let devices = await DeviceInstallService.listConnectedDevices()
        let legacy = try XCTUnwrap(
            devices.first { $0.effectiveConnectionState == .legacyUSBConnected }
        )
        XCTAssertTrue(legacy.isAvailableNow)
        XCTAssertFalse(legacy.udid.isEmpty)
        XCTAssertNotEqual(legacy.udid, legacy.identifier)
        XCTAssertEqual(legacy.physicalIdentityKey, "udid:\(legacy.udid.replacingOccurrences(of: "-", with: "").uppercased())")
    }
}

private actor DeviceSnapshotProvider {
    private var snapshots: [[ConnectedIOSDevice]]

    init(snapshots: [[ConnectedIOSDevice]]) {
        self.snapshots = snapshots
    }

    func next() -> [ConnectedIOSDevice] {
        guard !snapshots.isEmpty else { return [] }
        return snapshots.removeFirst()
    }
}
