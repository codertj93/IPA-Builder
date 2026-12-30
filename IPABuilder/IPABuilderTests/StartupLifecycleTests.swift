import XCTest
@testable import IPABuilder

/// 验证应用冷启动静默兼容升级（兼容全新安装、v1.7.0 旧版与 v1.8.x 遗留字段，零启动弹窗与零误锁）。
@MainActor
final class StartupLifecycleTests: XCTestCase {
    private let files = FileManager.default

    private func makeIsolatedDirectory() throws -> URL {
        let root = files.temporaryDirectory.appendingPathComponent("ipabuilder-startup-\(UUID().uuidString)")
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: root.path) {
                try? FileManager.default.removeItem(at: root)
            }
        }
        try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return root
    }

    func testFreshInstallStartsImmediatelyWithoutErrors() throws {
        let root = files.temporaryDirectory.appendingPathComponent("ipabuilder-fresh-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = AppStore(storageDirectory: root)
        XCTAssertFalse(store.storageReadFailed)
        XCTAssertFalse(store.isLoadingPersistedState)
        XCTAssertTrue(store.projects.isEmpty)
    }

    func testLegacyV17StateLoadsSilentlyWithoutModal() throws {
        let root = try makeIsolatedDirectory()
        let legacyJSON = Data(#"{"showMenuBarExtra":false,"themeMode":"dark"}"#.utf8)
        try legacyJSON.write(to: root.appendingPathComponent("state.json"))

        let store = AppStore(storageDirectory: root)
        XCTAssertFalse(store.storageReadFailed)
        XCTAssertFalse(store.showMenuBarExtra)
        XCTAssertEqual(store.themeMode, .dark)
        // 后续保存不受阻断
        store.themeMode = .light
        store.persist(immediately: true)
        let reloaded = AppStore(storageDirectory: root)
        XCTAssertFalse(reloaded.storageReadFailed)
        XCTAssertEqual(reloaded.themeMode, .light)
    }

    func testV18StateWithDeliveryStateFreshDeliveryAndEvidenceMigratesSilently() throws {
        let root = try makeIsolatedDirectory()
        let projectID = UUID()
        let recordID = UUID()
        let v18JSON = """
        {
          "showMenuBarExtra": true,
          "deliveryState": {
            "schema": 1,
            "templates": [],
            "attempts": [],
            "drafts": {},
            "queue": [
              {
                "id": "\(UUID().uuidString)",
                "projectID": "\(projectID.uuidString)",
                "projectName": "DemoApp",
                "packagingType": "adHoc",
                "scheme": "DemoApp",
                "configuration": "Release",
                "status": "running"
              }
            ]
          },
          "projects": [
            {
              "id": "\(projectID.uuidString)",
              "rootPath": "/tmp/demo",
              "derivedDataPolicy": "freshDelivery"
            }
          ],
          "buildHistory": [
            {
              "id": "\(recordID.uuidString)",
              "projectID": "\(projectID.uuidString)",
              "projectName": "DemoApp",
              "bundleIdentifier": "com.example.demo",
              "scheme": "DemoApp",
              "configuration": "Release",
              "packagingType": "adHoc",
              "version": "1.0.0",
              "buildNumber": "10",
              "gitBranch": "main",
              "changelog": "test",
              "status": "succeeded",
              "evidence": {
                "id": "\(UUID().uuidString)",
                "head": "abc123"
              }
            }
          ]
        }
        """
        try Data(v18JSON.utf8).write(to: root.appendingPathComponent("state.json"))

        let store = AppStore(storageDirectory: root)
        XCTAssertFalse(store.storageReadFailed)
        XCTAssertEqual(store.projects.count, 1)
        // 旧版 freshDelivery 静默升级为 persistentIsolated
        XCTAssertEqual(store.projects.first?.derivedDataPolicy, .persistentIsolated)
        XCTAssertEqual(store.buildHistory.count, 1)
        XCTAssertEqual(store.buildHistory.first?.id, recordID)
        // 旧版 deliveryState.queue 中的 running 任务温和复位为 cancelled
        XCTAssertEqual(store.buildQueue.count, 1)
        XCTAssertEqual(store.buildQueue.first?.status, .cancelled)
    }

    func testURLSchemeNavigatesDirectly() throws {
        let store = AppStore(inMemoryOnly: true)
        store.handleIncomingURL(try XCTUnwrap(URL(string: "ipabuilder://tab?name=gitRepository")))
        XCTAssertEqual(store.selectedTab, .gitRepository)
        store.handleIncomingURL(try XCTUnwrap(URL(string: "ipabuilder://tab?name=history")))
        XCTAssertEqual(store.selectedTab, .history)
    }
}
