import XCTest

final class IPABuilderUITests: XCTestCase {
    /// 冷启动测试不应继承用户上次退出时关闭的窗口或其他用例的恢复数据。
    @MainActor
    private func isolatedApplication() -> XCUIApplication {
        let application = XCUIApplication()
        application.launchArguments = ["--isolated-ui-test", "-ApplePersistenceIgnoreState", "YES"]
        return application
    }

    /// 连续导航并验证主工作台立即呈现（无启动拦截弹窗），可顺畅切换至代码仓库、真机工作台与环境设置。
    @MainActor
    func testImmediateLaunchAndCoreNavigation() {
        let app = isolatedApplication()
        app.launch()
        app.activate()
        defer { app.terminate() }

        guard app.windows.firstMatch.waitForExistence(timeout: 10) else {
            XCTFail("未找到工作台窗口")
            return
        }
        // 严禁在启动时弹出迁移拦截框
        XCTAssertFalse(app.buttons["确认升级交付配置"].exists)
        XCTAssertFalse(app.dialogs.firstMatch.exists)

        // 切换至真机工作台
        app.typeKey("d", modifierFlags: [.command, .shift])
        let refresh = app.buttons["立即检测真机"]
        XCTAssertTrue(refresh.waitForExistence(timeout: 5))

        // 切换至环境与设置
        let settings = app.buttons["workspace.settings"]
        XCTAssertTrue(settings.exists)
        if settings.isHittable {
            settings.click()
        } else {
            app.typeKey("8", modifierFlags: .command)
        }
        XCTAssertTrue(app.staticTexts["外观与主题"].waitForExistence(timeout: 5))
        XCTAssertTrue(refresh.waitForNonExistence(timeout: 5))

        // 返回真机工作台
        app.typeKey("d", modifierFlags: [.command, .shift])
        XCTAssertTrue(refresh.waitForExistence(timeout: 5))
    }

    @MainActor
    func testLaunchPerformance() {
        let app = isolatedApplication()
        measure(metrics: [XCTApplicationLaunchMetric()]) { app.launch() }
    }
}
