import XCTest

final class IPABuilderUITests: XCTestCase {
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
        app.buttons["workspace.settings"].click()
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
