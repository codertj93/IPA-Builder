import XCTest
import UIKit
import Darwin
import Foundation

/// 仅在明确启动的签名测试会话中处理本机回环端口的输入，每条请求都校验本次会话密钥。
final class WiredInputRunner: XCTestCase {
    /// 只接受当前会话密钥与归一化画面坐标或文本输入。
    private struct Command: Decodable {
        let token: String
        let action: String
        let x: Double?
        let y: Double?
        let endX: Double?
        let endY: Double?
        let duration: Double?
        let aspect: Double?
        let text: String?
    }

    func testInputSession() async throws {
        continueAfterFailure = true
        let env = ProcessInfo.processInfo.environment
        guard let key = env["IPA_CONTROL_TOKEN"], UUID(uuidString: key) != nil,
              let port = UInt16(env["IPA_CONTROL_PORT"] ?? ""), port >= 49152 else {
            throw XCTSkip("需要由 IPA Builder 启动控制会话。")
        }
        let apps = (env["IPA_CONTROL_APPS"] ?? "").split(separator: ",").prefix(512).map(String.init)
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(listener, 0)
        guard listener >= 0 else { return }
        defer { close(listener) }
        var reuse: Int32 = 1
        setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout.size(ofValue: reuse)))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(listener, 4) == 0 else { XCTFail("无法建立本地输入会话。"); return }
        var lastActivity = ProcessInfo.processInfo.systemUptime
        var foreground: String?
        while ProcessInfo.processInfo.systemUptime - lastActivity < 60 {
            var event = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
            guard poll(&event, 1, 1000) > 0 else { continue }
            let client = accept(listener, nil, nil)
            guard client >= 0 else { continue }
            var enabled: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout.size(ofValue: enabled)))
            setsockopt(client, IPPROTO_TCP, TCP_NODELAY, &enabled, socklen_t(MemoryLayout.size(ofValue: enabled)))
            let shouldStop = await handleClient(
                client,
                key: key,
                apps: apps,
                lastActivity: &lastActivity,
                foreground: &foreground
            )
            close(client)
            if shouldStop { return }
        }
    }

    /// 在单条持久 TCP 连接上循环按行处理多条命令（兼容短连接客户端），减少 usbmuxd 反复握手开销。
    private func handleClient(
        _ client: Int32,
        key: String,
        apps: [String],
        lastActivity: inout TimeInterval,
        foreground: inout String?
    ) async -> Bool {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while ProcessInfo.processInfo.systemUptime - lastActivity < 60 {
            if let newlineIndex = buffer.firstIndex(of: 10) {
                let lineData = buffer[buffer.startIndex..<newlineIndex]
                buffer.removeSubrange(buffer.startIndex...newlineIndex)
                guard lineData.count <= 4096,
                      let cmd = try? JSONDecoder().decode(Command.self, from: Data(lineData)),
                      cmd.token == key else {
                    return false
                }
                lastActivity = ProcessInfo.processInfo.systemUptime
                let result = await perform(cmd, candidates: apps, recent: foreground, client: client)
                foreground = result.app
                let response = Data((result.message + "\n").utf8)
                let sent = response.withUnsafeBytes { send(client, $0.baseAddress, $0.count, 0) }
                if sent <= 0 || cmd.action == "stop" { return cmd.action == "stop" }
                continue
            }
            var event = pollfd(fd: client, events: Int16(POLLIN), revents: 0)
            let ready = poll(&event, 1, 1000)
            if ready == 0 { continue }
            if ready < 0 { return false }
            let count = chunk.withUnsafeMutableBytes { recv(client, $0.baseAddress, $0.count, 0) }
            if count <= 0 { return false }
            buffer.append(contentsOf: chunk[0..<count])
            if buffer.count > 8192 { return false }
        }
        return false
    }

    /// 仅将从桌面中部开始、终点合法且方向明确的短滑识别为翻页。
    /// - Parameters:
    ///   - cmd: 已通过会话校验的手势。
    ///   - x: 起点横向比例。
    ///   - y: 起点纵向比例。
    /// - Returns: 是否可用系统翻页代替精确拖动。
    private func isPageSwipe(_ cmd: Command, x: Double, y: Double) -> Bool {
        guard cmd.action == "drag", let ex = cmd.endX, let ey = cmd.endY,
              (0...1).contains(ex), (0...1).contains(ey), let duration = cmd.duration,
              duration >= 0, duration < 0.65 else { return false }
        return abs(ex - x) >= 0.35 && abs(ey - y) <= 0.12 && (0.12...0.78).contains(y)
    }

    @MainActor
    private func hasFocusedInput(in app: XCUIApplication) -> Bool {
        if app.keyboards.count > 0 { return true }
        let focused = NSPredicate(format: "hasKeyboardFocus == true")
        return app.textFields.matching(focused).firstMatch.exists
            || app.secureTextFields.matching(focused).firstMatch.exists
            || app.searchFields.matching(focused).firstMatch.exists
            || app.textViews.matching(focused).firstMatch.exists
    }

    @MainActor
    private func perform(_ cmd: Command, candidates: [String], recent: String?, client: Int32) -> (message: String, app: String?) {
        switch cmd.action {
        case "ping", "stop": return ("OK", recent)
        case "home":
            XCUIDevice.shared.press(.home)
            return ("OK", "com.apple.springboard")
        case "volumeUp":
            XCUIDevice.shared.press(.volumeUp)
            return ("OK", recent)
        case "volumeDown":
            XCUIDevice.shared.press(.volumeDown)
            return ("OK", recent)
        case "appSwitcher":
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let start = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99))
            let end = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0.35)
            return ("OK", "com.apple.springboard")
        case "text":
            guard let text = cmd.text, !text.isEmpty, text.count <= 512 else { return ("SOFT:输入文本无效", recent) }
            let deadline = ProcessInfo.processInfo.systemUptime + 4
            var seen = Set<String>()
            for id in ([recent].compactMap { $0 } + candidates + ["com.apple.springboard"]) where seen.insert(id).inserted {
                guard ProcessInfo.processInfo.systemUptime < deadline else { return ("SOFT:确认前台应用超时", nil) }
                let app = XCUIApplication(bundleIdentifier: id)
                guard app.state == .runningForeground else { continue }
                guard hasFocusedInput(in: app) else {
                    return ("SOFT:请先在手机画面中点中输入框后再发送文本", id)
                }
                app.typeText(text)
                return ("OK", id)
            }
            return ("SOFT:未找到可输入文本的前台应用", nil)
        case "tap", "drag", "hold": break
        default: return ("未知手势", recent)
        }
        guard let x = cmd.x, let y = cmd.y, let aspect = cmd.aspect, aspect > 0,
              (0...1).contains(x), (0...1).contains(y) else { return ("坐标无效", recent) }
        // 只查询状态。激活某个候选 App 会改变用户当前看到的界面。
        let deadline = ProcessInfo.processInfo.systemUptime + 4
        var seen = Set<String>()
        for id in ([recent].compactMap { $0 } + ["com.apple.springboard"] + candidates) where seen.insert(id).inserted {
            guard ProcessInfo.processInfo.systemUptime < deadline else { return ("确认前台应用超时", nil) }
            let app = XCUIApplication(bundleIdentifier: id)
            guard app.state == .runningForeground else { continue }
            // 竖屏手机桌面翻页只依赖方向。读取 app.frame 会额外触发一次完整的辅助功能快照。
            let pageSwipe = id == "com.apple.springboard" && isPageSwipe(cmd, x: x, y: y)
            let directionOnly = pageSwipe && aspect < 1 && UIDevice.current.userInterfaceIdiom == .phone
                && XCUIDevice.shared.orientation == .portrait
            let frame: CGRect
            if directionOnly {
                frame = .zero
            } else {
                frame = app.frame
                guard frame.width > 0, frame.height > 0,
                      abs(log(Double(frame.width / frame.height) / aspect)) < 0.06 else {
                    return ("设备方向或画面尺寸已改变", id)
                }
            }
            var marker: UInt8 = 0
            let peer = recv(client, &marker, 1, MSG_PEEK | MSG_DONTWAIT)
            guard peer < 0, errno == EWOULDBLOCK, ProcessInfo.processInfo.systemUptime < deadline else {
                return ("控制请求已过期", id)
            }
            if pageSwipe, let endX = cmd.endX {
                if endX < x { app.swipeLeft(velocity: .fast) }
                else { app.swipeRight(velocity: .fast) }
                return ("OK", id)
            }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
            switch cmd.action {
            case "drag":
                guard let ex = cmd.endX, let ey = cmd.endY, (0...1).contains(ex), (0...1).contains(ey) else {
                    return ("拖动终点无效", id)
                }
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: ex, dy: ey))
                let distance = hypot((ex - x) * frame.width, (ey - y) * frame.height)
                let seconds = min(1.5, max(0.12, cmd.duration ?? 0.25))
                let speed = XCUIGestureVelocity(rawValue: min(2800, max(150, distance / seconds)))
                start.press(forDuration: 0.05, thenDragTo: end, withVelocity: speed, thenHoldForDuration: 0)
            case "hold": start.press(forDuration: min(3, max(0.5, cmd.duration ?? 0.5)))
            default: start.tap()
            }
            return ("OK", id)
        }
        return ("无法确认当前前台应用，未发送手势", nil)
    }
}
