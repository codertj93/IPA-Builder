import Foundation
import Observation

extension ConnectedIOSDevice {
    /// 助手需要通过设备管理通道检查版本和安装。视频可用并不代表该通道可用。
    var controlBlockReason: String? {
        guard supportsLiveStream else { return "请用 USB 数据线连接手机并保持解锁。" }
        switch effectiveConnectionState {
        case .usbNeedsTrust: return "请解锁手机，点「信任此电脑」，然后刷新设备。"
        case .usbLocked: return "请解锁手机，保持 USB 连接并刷新设备。"
        case .legacyUSBConnected:
            return "当前是传统 USB 连接，可以观看实况、保存画面和全屏查看。IPA 助手需要 iOS 17 或更高版本及可用的设备管理通道。更换签名无法解决此限制。"
        case .offline: return "请重新连接手机。"
        case .coreDeviceReady: break
        }
        if let major = Int(osVersion.prefix(while: { $0.isNumber })), major > 0, major < 17 {
            return "当前助手需要 iOS 17 或更高版本。此设备可继续观看实况。"
        }
        guard supportsCoreDeviceCommands else { return "设备管理通道尚未就绪，请解锁手机并刷新设备。" }
        if developerModeDisabled { return "请在手机「设置 → 隐私与安全性 → 开发者模式」中开启，按系统提示重启并确认，然后刷新设备。" }
        return nil
    }
}

/// 一台物理设备对应一个签名测试会话。上一手势收到设备回执前禁止积压下一次点击。
@MainActor @Observable
final class DeviceWiredControl: DeviceInputChannel {
    enum Phase: Equatable { case idle, starting, needsInstall(team: String, updating: Bool), active, failed(String) }
    private(set) var phase: Phase = .idle
    private(set) var progress = "正在检查手机"
    private(set) var busy = false
    private(set) var targetID: String?
    /// 非致命的交互提示（例如发送文本时手机端未聚焦输入框），不中断操控会话。
    private(set) var lastNotice: String?
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var drainingProcess: Process?
    @ObservationIgnored private var drainWatchdog: Task<Void, Never>?
    @ObservationIgnored private var input: FileHandle?
    @ObservationIgnored private var reader: Task<Void, Never>?
    @ObservationIgnored private var stderrReader: Task<String, Never>?
    @ObservationIgnored private var origin: (CGPoint, CGSize, ContinuousClock.Instant, Bool)?
    @ObservationIgnored private var awaitingDrag = false
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var idleTask: Task<Void, Never>?
    private let idleTimeout: Duration
    private let bridgeURL: URL?

    init(idleTimeout: Duration = .seconds(60), bridgeURL: URL? = Bundle.main
        .url(forResource: "USBControl", withExtension: "bundle")?.appendingPathComponent("bridge.py")) {
        self.idleTimeout = idleTimeout
        self.bridgeURL = bridgeURL
    }

    /// 自动化会话会令手机显示系统蒙层。仅按用户输入计时，桥接心跳和视频帧不能续期。
    private func scheduleIdleStop() {
        idleTask?.cancel()
        let session = generation, delay = idleTimeout
        idleTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, self.generation == session, self.phase == .active else { return }
            self.stop()
        }
    }

    private struct Reply: Decodable { let state: String; let message: String }
    private struct Gesture: Encodable {
        let action: String
        var x: Double?
        var y: Double?
        var endX: Double?
        var endY: Double?
        var duration: Double?
        var aspect: Double?
        var text: String?
    }

    /// 仅允许与当前设备和独立运行器同时匹配的本地开发描述文件。
    /// - Parameters:
    ///   - udid: USB 设备硬件标识。
    ///   - profiles: 本机开发描述文件快照。
    /// - Returns: 已去重的运行器团队，排除其他工程及通配符。
    static func localRunnerTeams(udid: String, profiles: [ProvisioningProfileInfo]) -> [String] {
        let hardwareID = udid.replacingOccurrences(of: "-", with: "").lowercased()
        guard !hardwareID.isEmpty else { return [] }
        let now = Date()
        let teams = profiles.compactMap { profile -> String? in
            let team = profile.teamID
            guard team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil,
                  profile.profileType == .development, let expiry = profile.expirationDate, expiry > now,
                  !profile.appIDPattern.contains("*"),
                  profile.matches(bundleIdentifier: "com.ipabuilder.devicecontrol.t\(team.lowercased()).xctrunner"),
                  profile.provisionedDeviceUDIDs.contains(where: {
                      $0.replacingOccurrences(of: "-", with: "").lowercased() == hardwareID
                  }) else { return nil }
            return team
        }
        return Set(teams).sorted()
    }

    /// 优先查询正在运行的应用，减少从桌面切换到应用后的逐项等待。
    /// - Parameters:
    ///   - apps: 当前手机的应用清单。
    ///   - processes: 当次工作台保存的进程快照，只用于排序。
    /// - Returns: 先运行中、后其余应用的标识列表，最终仍由手机确认前台状态。
    static func orderedApps(_ apps: [DeviceInstalledApp], processes: [DeviceRunningProcess]) -> [String] {
        let paths = Set(processes.compactMap { process -> String? in
            guard let end = process.executablePath.range(of: ".app/") else { return nil }
            return String(process.executablePath[..<end.upperBound]).replacingOccurrences(of: "/private/var/", with: "/var/")
        })
        var running: [String] = [], others: [String] = []
        for app in apps {
            if let url = URL(string: app.appURL), url.isFileURL,
               paths.contains(url.path.replacingOccurrences(of: "/private/var/", with: "/var/") + "/") {
                running.append(app.bundleIdentifier)
            } else {
                others.append(app.bundleIdentifier)
            }
        }
        return running + others
    }

    func start(device: ConnectedIOSDevice, team: String, apps: [String], install: Bool = false) {
        stop()
        // 若上一代优雅退出的桥接进程仍在收尾，新会话启动前立即终止，防止双 xcodebuild 冲突。
        drainWatchdog?.cancel()
        drainWatchdog = nil
        if let previous = drainingProcess, previous.isRunning {
            previous.terminate()
        }
        drainingProcess = nil

        if let reason = device.controlBlockReason {
            phase = .failed(reason)
            return
        }
        guard let bridgeURL else {
            phase = .failed("安装包缺少 USB 控制端。"); return
        }
        let child = Process(), commands = Pipe(), replies = Pipe(), errors = Pipe()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        let candidates = apps + ["com.apple.Preferences", "com.apple.MobileAddressBook", "com.apple.mobiletimer"]
        child.arguments = ["python3", "-I", "-B", bridgeURL.path, device.udid, team]
            + (install ? ["--install"] : []) + Array(candidates.filter { !$0.hasPrefix("-") }.prefix(512))
        child.standardInput = commands
        child.standardOutput = replies
        child.standardError = errors
        do { try child.run() } catch {
            try? commands.fileHandleForReading.close()
            try? commands.fileHandleForWriting.close()
            try? replies.fileHandleForReading.close()
            try? replies.fileHandleForWriting.close()
            try? errors.fileHandleForReading.close()
            try? errors.fileHandleForWriting.close()
            phase = .failed(error.localizedDescription)
            return
        }
        try? commands.fileHandleForReading.close()
        try? replies.fileHandleForWriting.close()
        try? errors.fileHandleForWriting.close()
        input = commands.fileHandleForWriting
        process = child
        progress = "正在检查手机"
        phase = .starting
        targetID = device.physicalIdentityKey
        let current = generation, output = replies.fileHandleForReading
        let errorHandle = errors.fileHandleForReading
        let errorCollector = Task.detached(priority: .utility) { () -> String in
            defer { try? errorHandle.close() }
            guard let data = try? errorHandle.readToEnd(), !data.isEmpty else { return "" }
            let tail = data.count > 4096 ? data.suffix(4096) : data[...]
            return String(decoding: tail, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        stderrReader = errorCollector
        reader = Task { [weak self] in
            defer { try? output.close() }
            do {
                for try await line in output.bytes.lines {
                    guard !Task.isCancelled, let self, self.generation == current else { return }
                    let event = try JSONDecoder().decode(Reply.self, from: Data(line.utf8))
                    switch event.state {
                    case "progress": self.progress = event.message
                    case "needsInstall":
                        self.stop()
                        self.phase = .needsInstall(team: team, updating: event.message == "update")
                        return
                    case "ready":
                        self.lastNotice = nil
                        self.phase = .active
                        self.scheduleIdleStop()
                    case "notice":
                        self.lastNotice = event.message
                    case "ack":
                        self.awaitingDrag = false
                        self.busy = false
                    default: self.fail(event.message); return
                    }
                }
            } catch {
                if self?.generation == current { self?.fail(error.localizedDescription) }
                return
            }
            if let self, self.generation == current {
                let stderrText = await errorCollector.value
                let lastLine = stderrText.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
                if !lastLine.isEmpty {
                    self.fail("USB 控制会话已结束（\(lastLine.prefix(140))）。")
                } else {
                    self.fail("USB 控制会话已结束。")
                }
            }
        }
    }

    func acceptsInput(for identity: String) -> Bool {
        phase == .active && targetID == identity
    }

    func receive(_ event: DeviceInputEvent) {
        if event == .cancel { origin = nil; return }
        guard phase == .active else { return }
        switch event {
        case let .press(point, size):
            guard !busy || awaitingDrag else { return }
            scheduleIdleStop()
            // 等待回执时先记录手势，只有松手前已收到回执的拖动可以继续。
            origin = (point, size, .now, busy)
        case .home:
            guard !busy, origin == nil else { return }
            send(Gesture(action: "home"))
        case let .systemButton(button):
            guard !busy, origin == nil else { return }
            send(Gesture(action: button.rawValue))
        case let .text(value):
            guard !busy, origin == nil, !value.isEmpty else { return }
            send(Gesture(action: "text", text: value))
        case let .scroll(start, end, size, duration):
            guard !busy, origin == nil, size.height > 0 else { return }
            send(Gesture(
                action: "drag",
                x: start.x,
                y: start.y,
                endX: end.x,
                endY: end.y,
                duration: duration,
                aspect: size.width / size.height
            ))
        case let .release(point):
            defer { origin = nil }
            guard !busy, let (start, size, time, beganWhileBusy) = origin else { return }
            let elapsed = time.duration(to: .now).components
            let duration = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
            let drag = hypot((point.x - start.x) * size.width, (point.y - start.y) * size.height) >= 4
            // 页面切换中的点击和长按可能落在新页面的其他控件上，不能补发。
            guard !beganWhileBusy || drag else { return }
            let action = drag ? "drag" : (duration >= 0.5 ? "hold" : "tap")
            send(Gesture(action: action, x: start.x, y: start.y, endX: point.x, endY: point.y,
                         duration: duration, aspect: size.width / size.height))
        case .move, .cancel:
            // XCTest 仅支持在手势结束后一次性提交起点与终点。
            return
        }
    }

    private func send(_ gesture: Gesture) {
        guard let input else { return }
        do {
            scheduleIdleStop()
            lastNotice = nil
            awaitingDrag = gesture.action == "drag"
            busy = true
            try input.write(contentsOf: JSONEncoder().encode(gesture) + Data([10]))
        } catch { fail(error.localizedDescription) }
    }

    private func fail(_ message: String) { stop(); phase = .failed(message) }

    /// 应用退出时同步终止全部运行中与收尾中的桥接子进程，避免残留后台 xcodebuild。
    func terminateImmediately() {
        stop()
        drainWatchdog?.cancel()
        drainWatchdog = nil
        if let previous = drainingProcess, previous.isRunning {
            previous.terminate()
        }
        drainingProcess = nil
    }

    func stop() {
        generation = UUID()
        idleTask?.cancel()
        idleTask = nil
        reader?.cancel()
        reader = nil
        stderrReader?.cancel()
        stderrReader = nil
        try? input?.close()
        input = nil
        // 空闲时先关闭标准输入让桥接进程优雅通知手机退出；
        // 但同时挂载 1.5 秒兜底看门狗，避免桥接卡在心跳/退出请求时残留后台 xcodebuild。
        if let activeProcess = process, activeProcess.isRunning {
            if phase != .active || busy {
                activeProcess.terminate()
            } else {
                drainWatchdog?.cancel()
                if let prev = drainingProcess, prev.isRunning { prev.terminate() }
                drainingProcess = activeProcess
                drainWatchdog = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
                    if activeProcess.isRunning {
                        activeProcess.terminate()
                    }
                    if self?.drainingProcess === activeProcess {
                        self?.drainingProcess = nil
                    }
                }
            }
        }
        process = nil
        origin = nil
        targetID = nil
        lastNotice = nil
        awaitingDrag = false
        busy = false
        phase = .idle
    }
}
