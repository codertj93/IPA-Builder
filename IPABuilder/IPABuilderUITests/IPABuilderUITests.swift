import XCTest

final class IPABuilderUITests: XCTestCase {
    /// 通过真实场景启动覆盖旧配置弹窗重入，纯内存宿主无法触发该路径。
    /// - Throws: 隔离配置创建或备份读取失败。
    @MainActor
    func testLegacyLaunchCancelConfirmAndReopen() throws {
        let files = FileManager.default
        let id = UUID().uuidString
        let directory = files.temporaryDirectory.appendingPathComponent(id)
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }
        let state = directory.appendingPathComponent("state.json")
        let original = Data(#"{"showMenuBarExtra":false}"#.utf8)
        try original.write(to: state)
        let app = XCUIApplication()
        app.launchArguments = ["--isolated-ui-test"]
        app.launchEnvironment["IPA_MIGRATION_FIXTURE"] = id
        defer { app.terminate() }
        let review = app.buttons["确认升级交付配置"]
        let settings = app.buttons["workspace.settings"]
        app.launch()
        app.activate()
        guard review.waitForExistence(timeout: 12) else { return XCTFail("未显示升级确认") }
        app.buttons["取消"].firstMatch.click()
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        app.terminate()
        XCTAssertEqual(try Data(contentsOf: state), original)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: directory.path), ["state.json"])

        app.launch()
        app.activate()
        guard review.waitForExistence(timeout: 12) else { return XCTFail("取消后应可重试") }
        review.click()
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        app.terminate()
        let backups = try files.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix("BeforeDelivery-") }
        XCTAssertEqual(backups.count, 1)
        let backup = directory.appendingPathComponent(try XCTUnwrap(backups.first))
        XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent("state.json")), original)
        XCTAssertNotEqual(try Data(contentsOf: state), original)

        app.launch()
        app.activate()
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        XCTAssertFalse(review.exists)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix("BeforeDelivery-") }, backups)
    }

    /// 连续导航后，以可见页面内容验证最终选择，避免仅检查进程已启动。
    @MainActor
    func testNavigationReturnsToDeviceWorkbench() {
        let app = XCUIApplication()
        app.launchArguments = ["--isolated-ui-test"]
        app.launch()
        app.activate()
        guard app.windows.firstMatch.waitForExistence(timeout: 10) else {
            XCTFail("未找到工作台窗口")
            return
        }
        app.typeKey("d", modifierFlags: [.command, .shift])
        let refresh = app.buttons["立即检测真机"]
        XCTAssertTrue(refresh.waitForExistence(timeout: 5))
        let settings = app.buttons["workspace.settings"]
        XCTAssertTrue(settings.exists)
        if settings.isHittable {
            settings.click()
        } else {
            // 自动化框架无法定位屏幕外的滚动目标时，使用同一入口的菜单快捷键并核验目标页面。
            app.typeKey("7", modifierFlags: .command)
        }
        XCTAssertTrue(app.staticTexts["外观与主题"].waitForExistence(timeout: 5))
        XCTAssertTrue(refresh.waitForNonExistence(timeout: 5))
        app.typeKey("d", modifierFlags: [.command, .shift])
        XCTAssertTrue(refresh.waitForExistence(timeout: 5))
    }

    @MainActor
    func testLaunchPerformance() {
        let app = XCUIApplication()
        app.launchArguments = ["--isolated-ui-test"]
        measure(metrics: [XCTApplicationLaunchMetric()]) { app.launch() }
    }
}
