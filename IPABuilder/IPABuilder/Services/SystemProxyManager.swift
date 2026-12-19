import Foundation
import SystemConfiguration
import os

/// 业务请求与抓包转发分离，防止将分发凭据或通知内容写入本机抓包历史。
nonisolated enum BusinessNetwork {
    private static let managed = OSAllocatedUnfairLock(initialState: false)
    static var isManaged: Bool {
        get { managed.withLock { $0 } }
        set { managed.withLock { $0 = newValue } }
    }
    static var session: URLSession { isManaged ? direct : .shared }
    private static let direct: URLSession = {
        let config = URLSessionConfiguration.default
        config.connectionProxyDictionary = [:]
        return URLSession(configuration: config)
    }()
}


/// macOS 本机与 Xcode iOS 模拟器一键系统代理托管服务（基于系统自带 `/usr/sbin/networksetup`）
/// 安全机制：
/// 1. 开启前将所有活跃网络服务的原 HTTP / HTTPS 代理配置原子快照落盘（`system_proxy_backup.json`）；
/// 2. 停止抓包、关闭开关或应用正常退出时自动无损还原；
/// 3. 若上次运行异常崩溃导致快照残留，下次启动自动静默恢复，绝不遗留断网脏配置。
actor SystemProxyManager {
    nonisolated struct ProxyEndpointState: Codable, Sendable, Equatable {
        var enabled: Bool
        var server: String
        var port: Int
    }

    nonisolated struct ServiceProxyBackup: Codable, Sendable, Equatable {
        var serviceName: String
        var webProxy: ProxyEndpointState
        var secureWebProxy: ProxyEndpointState
    }

    nonisolated struct BackupSnapshot: Codable, Sendable, Equatable {
        var createdAt: Date = Date()
        var services: [ServiceProxyBackup]
    }

    private let backupURL: URL
    private let inMemoryOnly: Bool
    private var activeSnapshot: BackupSnapshot?

    init(backupURL: URL? = nil, inMemoryOnly: Bool = false) {
        self.inMemoryOnly = inMemoryOnly
        if let backupURL {
            self.backupURL = backupURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.backupURL = appSupport.appendingPathComponent("IPABuilder/system_proxy_backup.json")
        }
    }

    // MARK: - 纯函数输出解析（支持完全离线单元测试）

    static func parseNetworkServicesOutput(_ raw: String) -> [String] {
        raw.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                guard !line.isEmpty else { return false }
                if line.hasPrefix("An asterisk") { return false }
                if line.hasPrefix("*") { return false } // 已禁用的网络服务
                return true
            }
    }

    static func parseProxyStateOutput(_ raw: String) -> ProxyEndpointState {
        var enabled = false
        var server = ""
        var port = 0
        for line in raw.components(separatedBy: .newlines) {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            switch key {
            case "enabled":
                enabled = value.lowercased() == "yes"
            case "server":
                server = value
            case "port":
                port = Int(value) ?? 0
            default:
                break
            }
        }
        return ProxyEndpointState(enabled: enabled, server: server, port: port)
    }

    static func prioritizeTargetServices(_ allServices: [String]) -> [String] {
        let preferredKeywords = ["wi-fi", "wifi", "ethernet", "lan", "thunderbolt", "usb"]
        let matched = allServices.filter { svc in
            let lower = svc.lowercased()
            return preferredKeywords.contains(where: { lower.contains($0) })
        }
        return matched.isEmpty ? Array(allServices.prefix(2)) : matched
    }

    // MARK: - 开启 / 还原系统代理

    static func conflictNotice(pac: Bool, interfaces: [String]) -> String {
        let tunnel = interfaces.contains { name in
            ["utun", "tun", "tap", "ppp", "ipsec"].contains { name.hasPrefix($0) }
        }
        let names = [pac ? "PAC 自动代理" : nil, tunnel ? "VPN 或隧道网卡" : nil].compactMap { $0 }
        return names.isEmpty ? "" : "检测到" + names.joined(separator: "和") + "，部分流量可能不经过本机代理。"
    }

    func enableSystemProxy(host: String = "127.0.0.1", port: UInt16) async -> (succeeded: Bool, message: String) {
        if inMemoryOnly {
            return (true, "测试模式下已模拟开启系统代理 \(host):\(port)")
        }

        let proxies = SCDynamicStoreCopyProxies(nil) as? [String: Any]
        let pac = ["ProxyAutoConfigEnable", "ProxyAutoDiscoveryEnable"].contains { (proxies?[$0] as? NSNumber)?.boolValue == true }
        let scoped = proxies?["__SCOPED__"] as? [String: Any]
        let interfaces = NetworkProxyServer.discoverLANInterfaces().map(\.name) + Array((scoped ?? [:]).keys)
        let notice = Self.conflictNotice(pac: pac, interfaces: interfaces)
        let listRes = await ShellRunner.inspect(
            executable: "/usr/sbin/networksetup",
            arguments: ["-listallnetworkservices"],
            timeout: .seconds(8)
        )
        guard listRes.succeeded else {
            return (false, "无法读取 macOS 网络服务列表，请检查系统权限")
        }

        let targetServices = Self.prioritizeTargetServices(Self.parseNetworkServicesOutput(listRes.stdout))
        guard !targetServices.isEmpty else {
            return (false, "未检测到可用的 Wi-Fi 或有线网络服务")
        }

        // 若尚未保存快照，先备份原系统代理配置（避免重复开启覆盖原始备份）
        if activeSnapshot == nil {
            var backups: [ServiceProxyBackup] = []
            for svc in targetServices {
                let webRes = await ShellRunner.inspect(
                    executable: "/usr/sbin/networksetup",
                    arguments: ["-getwebproxy", svc],
                    timeout: .seconds(5)
                )
                let secRes = await ShellRunner.inspect(
                    executable: "/usr/sbin/networksetup",
                    arguments: ["-getsecurewebproxy", svc],
                    timeout: .seconds(5)
                )
                guard webRes.succeeded, secRes.succeeded,
                      webRes.stdout.contains("Enabled:"), secRes.stdout.contains("Enabled:") else {
                    return (false, "无法读取原代理配置，未修改系统设置")
                }
                backups.append(ServiceProxyBackup(
                    serviceName: svc,
                    webProxy: Self.parseProxyStateOutput(webRes.stdout),
                    secureWebProxy: Self.parseProxyStateOutput(secRes.stdout)
                ))
            }
            let snap = BackupSnapshot(services: backups)
            do {
                try persistBackupSnapshot(snap)
                activeSnapshot = snap
            } catch {
                return (false, "无法保存代理备份，未修改系统设置")
            }
        }

        BusinessNetwork.isManaged = true
        var appliedCount = 0
        for svc in targetServices {
            let r1 = await ShellRunner.inspect(
                executable: "/usr/sbin/networksetup",
                arguments: ["-setwebproxy", svc, host, String(port)],
                timeout: .seconds(6)
            )
            let r2 = await ShellRunner.inspect(
                executable: "/usr/sbin/networksetup",
                arguments: ["-setsecurewebproxy", svc, host, String(port)],
                timeout: .seconds(6)
            )
            let r3 = await ShellRunner.inspect(
                executable: "/usr/sbin/networksetup",
                arguments: ["-setwebproxystate", svc, "on"],
                timeout: .seconds(6)
            )
            let r4 = await ShellRunner.inspect(
                executable: "/usr/sbin/networksetup",
                arguments: ["-setsecurewebproxystate", svc, "on"],
                timeout: .seconds(6)
            )
            if r1.succeeded && r2.succeeded && r3.succeeded && r4.succeeded {
                appliedCount += 1
            }
        }

        if appliedCount == targetServices.count {
            let names = targetServices.joined(separator: " / ")
            return (true, notice + "已托管 Mac 与 iOS 模拟器系统代理（\(names) → \(host):\(port)），停止抓包时自动还原")
        }
        await restoreSystemProxy()
        return (false, "设置 macOS 系统代理失败（可能取消了系统授权或当前账号无网络修改权限）")
    }

    /// 共用正常停止与进程退出的还原顺序，原先关闭的服务也恢复原地址。
    static func restoreCommands(for snapshot: BackupSnapshot) -> [[String]] {
        var commands: [[String]] = []
        for item in snapshot.services {
            for (kind, endpoint) in [("webproxy", item.webProxy), ("securewebproxy", item.secureWebProxy)] {
                let configured = !endpoint.server.isEmpty && endpoint.port > 0
                if configured {
                    commands.append(["-set" + kind, item.serviceName, endpoint.server, String(endpoint.port)])
                }
                commands.append(["-set" + kind + "state", item.serviceName, configured && endpoint.enabled ? "on" : "off"])
            }
        }
        return commands
    }

    @discardableResult
    func restoreSystemProxy() async -> Bool {
        guard !inMemoryOnly else { return true }
        guard let snapshot = activeSnapshot ?? loadBackupSnapshotFromDisk() else {
            return !FileManager.default.fileExists(atPath: backupURL.path)
        }
        var restored = true
        for args in Self.restoreCommands(for: snapshot) {
            let result = await ShellRunner.inspect(executable: "/usr/sbin/networksetup", arguments: args, timeout: .seconds(5))
            if !result.succeeded { restored = false }
        }
        guard restored else { return false }
        activeSnapshot = nil
        BusinessNetwork.isManaged = false
        clearBackupSnapshotFile()
        return true
    }

    /// 启动时检测上次异常退出是否遗留代理快照，若有则自动静默还原
    func restoreIfDirtyOnStartup() async {
        guard !inMemoryOnly else { return }
        if FileManager.default.fileExists(atPath: backupURL.path) {
            await restoreSystemProxy()
        }
    }

    /// 进程退出同步安全兜底（`applicationWillTerminate` 中同步调用，保证绝不留脏代理）
    nonisolated static func restoreSynchronouslyOnTerminateIfNeeded() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let url = appSupport.appendingPathComponent("IPABuilder/system_proxy_backup.json")
        guard let data = try? Data(contentsOf: url),
              let snap = try? JSONDecoder().decode(BackupSnapshot.self, from: data) else {
            return
        }
        var restored = true
        for args in restoreCommands(for: snap) {
            if !runSyncNetworkSetup(args) { restored = false }
        }
        if restored { try? FileManager.default.removeItem(at: url) }
    }

    private nonisolated static func runSyncNetworkSetup(_ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        do { try p.run() } catch { return false }
        guard done.wait(timeout: .now() + 3) == .success else {
            if p.isRunning { p.terminate() }
            return false
        }
        return p.terminationStatus == 0
    }

    private func persistBackupSnapshot(_ snap: BackupSnapshot) throws {
        let dir = backupURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(snap).write(to: backupURL, options: .atomic)
    }

    private func loadBackupSnapshotFromDisk() -> BackupSnapshot? {
        guard let data = try? Data(contentsOf: backupURL) else { return nil }
        return try? JSONDecoder().decode(BackupSnapshot.self, from: data)
    }

    private func clearBackupSnapshotFile() {
        if FileManager.default.fileExists(atPath: backupURL.path) {
            try? FileManager.default.removeItem(at: backupURL)
        }
    }
}
