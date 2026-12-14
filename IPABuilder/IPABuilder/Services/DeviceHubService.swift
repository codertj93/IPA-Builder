import Foundation
import AppKit

nonisolated struct BatchInstallDeviceOutcome: Identifiable, Sendable, Equatable {
    var id: String { deviceID }
    var deviceID: String
    var deviceName: String
    var succeeded: Bool
    var message: String
}

/// 一次临时当前画面读取结果。
///
/// 只携带内存数据，不暴露临时文件路径，调用方无法误把自动预览登记为持久截屏。
nonisolated struct DeviceTransientPreviewResult: Sendable {
    let succeeded: Bool
    let data: Data?
    let message: String
}

/// CoreDevice 应用清单查询策略，按信息完整度从高到低逐级降级。
nonisolated enum DeviceAppQueryStrategy: String, Sendable, Equatable, CaseIterable {
    case allApps
    case defaultApps
    case removableApps

    var arguments: [String] {
        switch self {
        case .allApps:
            return ["--include-all-apps"]
        case .defaultApps:
            return ["--include-default-apps", "--include-app-clips"]
        case .removableApps:
            return ["--include-removable-apps", "--include-app-clips"]
        }
    }

    var displayName: String {
        switch self {
        case .allApps: return "全部应用查询"
        case .defaultApps: return "默认应用兼容查询"
        case .removableApps: return "可移除应用兼容查询"
        }
    }
}

/// 真机应用枚举失败的稳定语义，供 UI 给出准确原因和可执行建议。
nonisolated enum DeviceAppInventoryFailure: Sendable, Equatable {
    case legacyUnsupported
    case usageAssertionUnavailable
    case connectionUnavailable
    case queryFailed

    var isTerminal: Bool {
        switch self {
        case .legacyUnsupported, .usageAssertionUnavailable, .connectionUnavailable:
            return true
        case .queryFailed:
            return false
        }
    }

    var title: String {
        switch self {
        case .legacyUnsupported:
            return "当前设备不支持应用枚举"
        case .usageAssertionUnavailable:
            return "设备暂时无法提供应用列表"
        case .connectionUnavailable:
            return "真机连接尚不可用"
        case .queryFailed:
            return "应用列表读取失败"
        }
    }

    var guidance: String {
        switch self {
        case .legacyUnsupported:
            return "该设备的 CoreDevice 能力受限，仍可复制 UDID、核验白名单和查看设备信息。"
        case .usageAssertionUnavailable:
            return "请解锁当前设备并保持亮屏，优先使用 USB 连接，等待开发者服务就绪后重新读取。"
        case .connectionUnavailable:
            return "请恢复 USB 或同局域网 Wi-Fi 连接、确认已信任此电脑，然后重新读取。"
        case .queryFailed:
            return "请保持设备解锁并检查 Xcode 工具链状态，随后重新读取应用列表。"
        }
    }
}

nonisolated struct DeviceAppQueryExecution: Sendable {
    var exitCode: Int32
    var data: Data
    var stderr: String
}

nonisolated struct DeviceAppInventoryDiagnostic: Sendable, Equatable {
    var strategy: DeviceAppQueryStrategy?
    var rawEntryCount: Int
    var excludedSystemCount: Int
    var failure: DeviceAppInventoryFailure?
    var rawMessage: String

    var usedCompatibilityFallback: Bool {
        strategy == .defaultApps || strategy == .removableApps
    }
}

nonisolated struct DeviceAppInventoryResult: Sendable, Equatable {
    var apps: [DeviceInstalledApp]
    var diagnostic: DeviceAppInventoryDiagnostic

    var strategy: DeviceAppQueryStrategy? { diagnostic.strategy }
    var failure: DeviceAppInventoryFailure? { diagnostic.failure }
}

typealias DeviceAppQueryRunner = @Sendable (DeviceAppQueryStrategy) async -> DeviceAppQueryExecution

/// 物理真机协同中心底层服务（100% 基于 Apple 官方 xcrun devicectl，零私有逆向/越狱依赖，严格遵守隐私与反侵权原则）
nonisolated enum DeviceHubService {
    // MARK: - Presentation Privacy Display Helpers (Default: Full Real Name & Full UDID)

    static func displayName(for device: ConnectedIOSDevice, privacyMode: Bool) -> String {
        guard privacyMode else { return device.name }
        let modelTag = device.model.isEmpty ? "iOS Device" : device.model
        let shortHash = String(device.udid.suffix(4)).uppercased()
        return "\(modelTag) (•••\(shortHash))"
    }

    static func displayUDID(for device: ConnectedIOSDevice, privacyMode: Bool) -> String {
        guard privacyMode else { return device.udid }
        let raw = device.udid
        guard raw.count > 10 else { return "••••••" }
        return "\(raw.prefix(4))••••••••\(raw.suffix(4))"
    }

    /// 生成可直接发给发版负责人或团队群登记的设备信息卡片（遵循隐私规则，不含敏感序列号）
    static func deviceRegistrationSummary(for device: ConnectedIOSDevice, privacyMode: Bool) -> String {
        let name = displayName(for: device, privacyMode: privacyMode)
        let udid = displayUDID(for: device, privacyMode: privacyMode)
        let modelPart: String = {
            if !device.model.isEmpty && !device.productType.isEmpty {
                return "\(device.model) (\(device.productType))"
            }
            return !device.model.isEmpty ? device.model : device.productType
        }()
        let osPart = device.osVersion.isEmpty ? "未读取" : device.osBuildVersion.isEmpty
            ? "iOS \(device.osVersion)"
            : "iOS \(device.osVersion) (\(device.osBuildVersion))"
        var lines = [
            "设备名称：\(name)",
            "设备型号：\(modelPart.isEmpty ? "iOS Device" : modelPart)",
            "系统版本：\(osPart)",
            "UDID：\(udid)"
        ]
        if !device.ecid.isEmpty && !privacyMode {
            lines.append("ECID：\(device.ecid)")
        }
        return lines.joined(separator: "\n")
    }

    /// 生成 Apple Developer Portal 官方「Register Multiple Devices」原生制表符批量导入文件（.txt）
    static func applePortalDevicesTSV(for devices: [ConnectedIOSDevice]) -> String {
        var lines = ["Device ID\tDevice Name\tDevice Platform"]
        for dev in devices where !dev.udid.isEmpty {
            let safeName = dev.name
                .replacingOccurrences(of: "\t", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let name = safeName.isEmpty ? (dev.model.isEmpty ? "iOS Device" : dev.model) : safeName
            lines.append("\(dev.udid)\t\(name)\tios")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Lock State

    static func checkLockState(device: ConnectedIOSDevice) async -> Bool? {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("devicectl-lock-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: ["devicectl", "device", "info", "lockState", "--device", device.identifier, "--timeout", "6", "--json-output", tmp.path]
        )
        guard res.succeeded, let data = try? Data(contentsOf: tmp) else { return nil }
        return parseLockStateJSON(data)
    }

    static func parseLockStateJSON(_ data: Data) -> Bool? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = json["result"] as? [String: Any] else {
            return nil
        }
        if let locked = result["passcodeRequired"] as? Bool {
            return locked
        }
        if let locked = result["locked"] as? Bool {
            return locked
        }
        return nil
    }

    // MARK: - Installed Apps (All Third-Party User Apps)

    static func listInstalledApps(device: ConnectedIOSDevice) async -> [DeviceInstalledApp] {
        await loadInstalledApps(device: device).apps
    }

    /// 读取设备的全部第三方应用，并在 `--include-all-apps` 不可用时执行只读兼容降级。
    static func loadInstalledApps(
        device: ConnectedIOSDevice,
        queryRunner: DeviceAppQueryRunner? = nil
    ) async -> DeviceAppInventoryResult {
        let runner: DeviceAppQueryRunner = queryRunner ?? { strategy in
            await executeInstalledAppsQuery(device: device, strategy: strategy)
        }
        var lastFailure: DeviceAppInventoryFailure?
        var lastMessage = ""
        var lastStrategy: DeviceAppQueryStrategy?
        var lastRawCount = 0
        var lastExcludedSystemCount = 0

        for strategy in DeviceAppQueryStrategy.allCases {
            let execution = await runner(strategy)
            lastStrategy = strategy
            lastMessage = execution.stderr.trimmingCharacters(in: .whitespacesAndNewlines)

            guard execution.exitCode == 0 else {
                let failure = classifyInstalledAppsFailure(
                    exitCode: execution.exitCode,
                    output: execution.stderr
                )
                lastFailure = failure
                if failure.isTerminal {
                    return failedAppInventory(
                        strategy: strategy,
                        failure: failure,
                        message: lastMessage
                    )
                }
                continue
            }

            guard let payload = parseInstalledAppsPayload(execution.data) else {
                lastFailure = .queryFailed
                if lastMessage.isEmpty {
                    lastMessage = "CoreDevice 返回了无法解析的应用清单。"
                }
                continue
            }

            lastFailure = nil
            lastRawCount = payload.rawEntryCount
            lastExcludedSystemCount = payload.excludedSystemCount
            if payload.rawEntryCount > 0 {
                return DeviceAppInventoryResult(
                    apps: payload.apps,
                    diagnostic: DeviceAppInventoryDiagnostic(
                        strategy: strategy,
                        rawEntryCount: payload.rawEntryCount,
                        excludedSystemCount: payload.excludedSystemCount,
                        failure: nil,
                        rawMessage: ""
                    )
                )
            }
        }

        if let lastFailure {
            return failedAppInventory(
                strategy: lastStrategy,
                failure: lastFailure,
                message: lastMessage
            )
        }

        return DeviceAppInventoryResult(
            apps: [],
            diagnostic: DeviceAppInventoryDiagnostic(
                strategy: lastStrategy,
                rawEntryCount: lastRawCount,
                excludedSystemCount: lastExcludedSystemCount,
                failure: nil,
                rawMessage: ""
            )
        )
    }

    private static func executeInstalledAppsQuery(
        device: ConnectedIOSDevice,
        strategy: DeviceAppQueryStrategy
    ) async -> DeviceAppQueryExecution {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("devicectl-apps-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: [
                "devicectl", "device", "info", "apps",
                "--device", device.identifier
            ] + strategy.arguments + [
                "--timeout", "20",
                "--json-output", tmp.path
            ]
        )
        let data = (try? Data(contentsOf: tmp)) ?? Data()
        return DeviceAppQueryExecution(
            exitCode: res.exitCode,
            data: data,
            stderr: res.combinedOutput
        )
    }

    /// 将 CoreDevice 原始错误转换为稳定业务语义，避免 UI 把连接失败误报为“零应用”。
    static func classifyInstalledAppsFailure(
        exitCode: Int32,
        output: String
    ) -> DeviceAppInventoryFailure {
        let lower = output.lowercased()
        if lower.contains("error 1014")
            || lower.contains("does not support acquiring a usage assertion") {
            return .legacyUnsupported
        }
        if lower.contains("error 4016")
            || lower.contains("fulfill the requested usage assertion requirements") {
            return .usageAssertionUnavailable
        }
        if lower.contains("unable to connect")
            || lower.contains("not connected")
            || lower.contains("timed out")
            || lower.contains("no route to host")
            || lower.contains("unavailable") {
            return .connectionUnavailable
        }
        return .queryFailed
    }

    private static func failedAppInventory(
        strategy: DeviceAppQueryStrategy?,
        failure: DeviceAppInventoryFailure,
        message: String
    ) -> DeviceAppInventoryResult {
        DeviceAppInventoryResult(
            apps: [],
            diagnostic: DeviceAppInventoryDiagnostic(
                strategy: strategy,
                rawEntryCount: 0,
                excludedSystemCount: 0,
                failure: failure,
                rawMessage: message
            )
        )
    }

    static func parseInstalledAppsJSON(_ data: Data) -> [DeviceInstalledApp] {
        parseInstalledAppsPayload(data)?.apps ?? []
    }

    private static func parseInstalledAppsPayload(
        _ data: Data
    ) -> (apps: [DeviceInstalledApp], rawEntryCount: Int, excludedSystemCount: Int)? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = json["result"] as? [String: Any],
              let apps = result["apps"] as? [[String: Any]] else {
            return nil
        }

        var itemsByBundleID: [String: DeviceInstalledApp] = [:]
        var excludedSystemCount = 0
        for app in apps {
            let bundleID = ((app["bundleIdentifier"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !bundleID.isEmpty else { continue }
            if bundleID.lowercased().hasPrefix("com.apple.") {
                excludedSystemCount += 1
                continue
            }

            let name = (app["name"] as? String) ?? bundleID
            let version = (app["version"] as? String) ?? ""
            let buildNumber = (app["bundleVersion"] as? String) ?? ""

            let appURL = (app["url"] as? String) ?? ""
            let isDeveloper = (app["developerApp"] as? Bool)
                ?? (app["isDeveloperApp"] as? Bool)
                ?? appURL.contains("/Containers/Bundle/Application/")
            let isRemovable = (app["removable"] as? Bool) ?? true

            let item = DeviceInstalledApp(
                bundleIdentifier: bundleID,
                name: name,
                version: version,
                buildNumber: buildNumber,
                isDeveloperApp: isDeveloper,
                isRemovable: isRemovable,
                appURL: appURL
            )
            let key = bundleID.lowercased()
            if let existing = itemsByBundleID[key] {
                itemsByBundleID[key] = richerInstalledApp(existing, item)
            } else {
                itemsByBundleID[key] = item
            }
        }

        let sortedApps = itemsByBundleID.values.sorted { lhs, rhs in
            if lhs.isDeveloperApp != rhs.isDeveloperApp { return lhs.isDeveloperApp }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        return (sortedApps, apps.count, excludedSystemCount)
    }

    private static func richerInstalledApp(
        _ lhs: DeviceInstalledApp,
        _ rhs: DeviceInstalledApp
    ) -> DeviceInstalledApp {
        let lhsScore = installedAppCompletenessScore(lhs)
        let rhsScore = installedAppCompletenessScore(rhs)
        // 同一 Bundle ID 的后续记录通常来自更新的系统快照，完整度相同时保留新记录。
        return rhsScore >= lhsScore ? rhs : lhs
    }

    private static func installedAppCompletenessScore(_ app: DeviceInstalledApp) -> Int {
        var score = 0
        if app.name != app.bundleIdentifier { score += 1 }
        if !app.version.isEmpty { score += 1 }
        if !app.buildNumber.isEmpty { score += 1 }
        if !app.appURL.isEmpty { score += 1 }
        return score
    }

    static func uninstallApp(bundleID: String, from device: ConnectedIOSDevice) async -> (Bool, String) {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (false, "Bundle ID 为空") }
        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: ["devicectl", "device", "uninstall", "app", "--device", device.identifier, trimmed]
        )
        if res.succeeded {
            return (true, "已从「\(device.name)」卸载 \(trimmed)")
        }
        return (false, "卸载失败：\(DeviceInstallService.friendlyInstallError(rawOutput: res.combinedOutput, exitCode: res.exitCode, device: device))")
    }

    // MARK: - Provisioning Profiles on Device

    static func listProvisioningProfiles(device: ConnectedIOSDevice) async -> [DeviceProvisioningProfileItem] {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("devicectl-prof-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: ["devicectl", "device", "profile", "list", "--device", device.identifier, "--type", "provisioning", "--json-output", tmp.path]
        )
        guard res.succeeded, let data = try? Data(contentsOf: tmp) else { return [] }
        return parseDeviceProfilesJSON(data)
    }

    static func parseDeviceProfilesJSON(_ data: Data) -> [DeviceProvisioningProfileItem] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = json["result"] as? [String: Any] else {
            return []
        }
        let rawList = (result["profiles"] as? [[String: Any]])
            ?? (result["provisioningProfiles"] as? [[String: Any]])
            ?? []
        let isoFormatter = ISO8601DateFormatter()
        var items: [DeviceProvisioningProfileItem] = []
        for entry in rawList {
            let uuid = (entry["uuid"] as? String) ?? (entry["UUID"] as? String) ?? ""
            guard !uuid.isEmpty else { continue }
            let name = (entry["name"] as? String) ?? (entry["Name"] as? String) ?? uuid
            let teamName = (entry["teamName"] as? String) ?? (entry["TeamName"] as? String) ?? ""
            var expDate: Date? = nil
            if let expStr = (entry["expirationDate"] as? String) ?? (entry["ExpirationDate"] as? String) {
                expDate = isoFormatter.date(from: expStr)
            } else if let ts = entry["expirationDate"] as? Double {
                expDate = Date(timeIntervalSinceReferenceDate: ts)
            }
            items.append(DeviceProvisioningProfileItem(
                uuid: uuid,
                name: name,
                teamName: teamName,
                expirationDate: expDate
            ))
        }
        return items.sorted { lhs, rhs in
            if lhs.isExpired != rhs.isExpired { return lhs.isExpired }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    static func removeProvisioningProfile(uuid: String, from device: ConnectedIOSDevice) async -> (Bool, String) {
        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: ["devicectl", "device", "profile", "remove", "--device", device.identifier, uuid, "--type", "provisioning"]
        )
        if res.succeeded {
            return (true, "已从设备移除描述文件")
        }
        return (false, "移除描述文件失败：\(res.combinedOutput.prefix(160))")
    }

    static func installProvisioningProfile(atPath path: String, to device: ConnectedIOSDevice) async -> (Bool, String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, FileManager.default.fileExists(atPath: trimmed) else {
            return (false, "描述文件不存在：\(trimmed)")
        }
        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: [
                "devicectl", "device", "profile", "install",
                "--device", device.identifier,
                trimmed,
                "--type", "provisioning",
                "--replace-existing"
            ]
        )
        if res.succeeded {
            let fileName = URL(fileURLWithPath: trimmed).lastPathComponent
            return (true, "已将描述文件「\(fileName)」安装至「\(device.name)」")
        }
        return (false, "安装描述文件失败（请确认手机已解锁并信任此电脑）：\(res.combinedOutput.prefix(180))")
    }

    // MARK: - Crash Logs (.ips) Direct Pull

    static func listCrashLogs(device: ConnectedIOSDevice) async -> [DeviceCrashLogItem] {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("devicectl-crash-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: [
                "devicectl", "device", "info", "files",
                "--device", device.identifier,
                "--domain-type", "systemCrashLogs",
                "--json-output", tmp.path
            ]
        )
        guard res.succeeded, let data = try? Data(contentsOf: tmp) else { return [] }
        return parseCrashLogsJSON(data)
    }

    static func parseCrashLogsJSON(_ data: Data) -> [DeviceCrashLogItem] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = json["result"] as? [String: Any],
              let files = result["files"] as? [[String: Any]] else {
            return []
        }

        let isoFormatter = ISO8601DateFormatter()
        var items: [DeviceCrashLogItem] = []
        for f in files {
            let relPath = (f["relativePath"] as? String) ?? (f["name"] as? String) ?? ""
            let lower = relPath.lowercased()
            guard lower.hasSuffix(".ips") || lower.hasSuffix(".crash") else { continue }
            // 排除系统统计/Jetsam 事件，优先聚焦可读崩溃报告
            if lower.contains("analytics") || lower.contains("stacks+") { continue }

            let fileName = URL(fileURLWithPath: relPath).lastPathComponent
            let size = (f["resources"] as? [String: Any])?["fileSize"] as? Int64
                ?? (f["size"] as? Int64)
                ?? Int64((f["size"] as? Int) ?? 0)
            var modDate: Date? = nil
            if let dateStr = (f["resources"] as? [String: Any])?["contentModificationDate"] as? String
                ?? (f["lastModDate"] as? String) {
                modDate = isoFormatter.date(from: dateStr)
            }
            items.append(DeviceCrashLogItem(
                fileName: fileName,
                remotePath: relPath,
                sizeBytes: size,
                modifiedAt: modDate
            ))
        }

        return items.sorted { lhs, rhs in
            let ld = lhs.modifiedAt ?? .distantPast
            let rd = rhs.modifiedAt ?? .distantPast
            if ld != rd { return ld > rd }
            return lhs.fileName > rhs.fileName
        }
    }

    static func pullCrashLog(remotePath: String, from device: ConnectedIOSDevice) async -> (succeeded: Bool, content: String, error: String?) {
        let tmpFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("ipabuilder-crash-\(UUID().uuidString).ips")
        defer { try? FileManager.default.removeItem(at: tmpFile) }

        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: [
                "devicectl", "device", "copy", "from",
                "--device", device.identifier,
                "--domain-type", "systemCrashLogs",
                "--source", remotePath,
                "--destination", tmpFile.path
            ]
        )
        guard res.succeeded, let text = try? String(contentsOf: tmpFile, encoding: .utf8) else {
            return (false, "", "拉取崩溃日志失败：\(res.combinedOutput.prefix(180))")
        }
        return (true, text, nil)
    }

    // MARK: - Debug App Sandbox Export (Authorized Developer Apps Only)

    static func exportAppDocuments(bundleID: String, from device: ConnectedIOSDevice, destinationDir: String) async -> (Bool, String) {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (false, "请先指定可调试应用的 Bundle ID") }
        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: [
                "devicectl", "device", "copy", "from",
                "--device", device.identifier,
                "--domain-type", "appDataContainer",
                "--domain-identifier", trimmed,
                "--source", "Documents",
                "--destination", destinationDir
            ]
        )
        if res.succeeded {
            return (true, "已导出 \(trimmed) 的 Documents 沙盒目录")
        }
        let lower = res.combinedOutput.lowercased()
        if lower.contains("not debuggable") || lower.contains("not installed") || lower.contains("permission") || lower.contains("denied") {
            return (false, "仅支持导出具备 get-task-allow 调试权限的开发态 App 沙盒（App Store 正式包受 iOS 沙盒机制保护，无法访问）。")
        }
        return (false, "导出沙盒失败：\(res.combinedOutput.prefix(180))")
    }

    // MARK: - App Launch & DeepLink

    static func launchApp(bundleID: String, on device: ConnectedIOSDevice) async -> (Bool, String) {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (false, "Bundle ID 为空") }
        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: ["devicectl", "device", "process", "launch", "--device", device.identifier, trimmed]
        )
        if res.succeeded {
            return (true, "已在「\(device.name)」启动 \(trimmed)")
        }
        return (false, "启动失败：\(friendlyProcessControlError(rawOutput: res.combinedOutput, exitCode: res.exitCode, device: device))")
    }

    static func openDeepLink(urlString: String, bundleID: String, on device: ConnectedIOSDevice) async -> (Bool, String) {
        let cleanURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanURL.isEmpty, URL(string: cleanURL) != nil else {
            return (false, "请输入合法的 URL Scheme 或 Universal Link")
        }
        guard !cleanBundle.isEmpty else {
            return (false, "请先选择目标 App Bundle ID")
        }
        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: [
                "devicectl", "device", "process", "launch",
                "--device", device.identifier,
                "--payload-url", cleanURL,
                cleanBundle
            ]
        )
        if res.succeeded {
            return (true, "已向「\(device.name)」唤起链接：\(cleanURL)")
        }
        return (false, "唤起失败：\(friendlyProcessControlError(rawOutput: res.combinedOutput, exitCode: res.exitCode, device: device))")
    }

    // MARK: - Screenshot Capture

    static func captureScreenshot(device: ConnectedIOSDevice) async -> (succeeded: Bool, filePath: String?, message: String) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("IPABuilder-DeviceScreenshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let safeName = device.name.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.prefix(3).joined(separator: "-")
        let prefix = safeName.isEmpty ? "iPhone" : safeName
        let outURL = dir.appendingPathComponent("\(prefix)-\(stamp)-\(UUID().uuidString.prefix(4)).png")
        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: [
                "devicectl", "device", "capture", "screenshot",
                "--device", device.identifier,
                "--destination", outURL.path
            ]
        )
        if res.succeeded && FileManager.default.fileExists(atPath: outURL.path) {
            return (true, outURL.path, "已截取「\(device.name)」高清静态画面")
        }
        return (false, nil, "截屏失败（请确认手机已解锁且开启开发者模式）：\(res.combinedOutput.prefix(160))")
    }

    /// 读取一次当前屏幕到内存，不登记为用户截屏档案；用于进入设备概览时的自动当前画面预览。
    ///
    /// 临时 PNG 只作为 `devicectl` 的输出载体，读取 Data 后立即删除，避免“自动预览”在用户不知情时污染截屏历史。
    static func captureTransientPreview(
        device: ConnectedIOSDevice
    ) async -> DeviceTransientPreviewResult {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("devicectl-preview-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: [
                "devicectl", "device", "capture", "screenshot",
                "--device", device.identifier,
                "--destination", tmp.path,
                "--timeout", "8"
            ]
        )
        guard res.succeeded,
              let data = try? Data(contentsOf: tmp),
              !data.isEmpty else {
            return DeviceTransientPreviewResult(
                succeeded: false,
                data: nil,
                message: "当前画面读取失败，请保持设备解锁并重试。"
            )
        }
        return DeviceTransientPreviewResult(
            succeeded: true,
            data: data,
            message: "已读取当前设备画面。"
        )
    }

    // MARK: - Device Pasteboard Sync & Power Control

    static func copyTextToDevicePasteboard(_ text: String, on device: ConnectedIOSDevice) async -> (Bool, String) {
        let trimmed = text.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty else { return (false, "当前 Mac 剪贴板为空，请先复制文本后再同步") }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ipabuilder-pb-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: tmp) }
        do {
            try text.write(to: tmp, atomically: true, encoding: .utf8)
        } catch {
            return (false, "准备剪贴板内容失败：\(error.localizedDescription)")
        }
        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: ["devicectl", "device", "pasteboard", "copy", "--device", device.identifier, "--file", tmp.path]
        )
        if res.succeeded {
            return (true, "已将 Mac 剪贴板文本同步至「\(device.name)」")
        }
        return (false, "同步剪贴板失败（请确认手机已解锁并信任此电脑）：\(res.combinedOutput.prefix(150))")
    }

    static func rebootDevice(_ device: ConnectedIOSDevice) async -> (Bool, String) {
        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: ["devicectl", "device", "reboot", "--device", device.identifier]
        )
        if res.succeeded {
            return (true, "已向「\(device.name)」发送重启指令，稍后重新解锁即可自动恢复连接")
        }
        return (false, "发送重启指令失败：\(res.combinedOutput.prefix(150))")
    }

    // MARK: - Multi-Device Bounded Concurrent Install (maxConcurrency = 3)

    static func batchInstallIPA(
        ipaPath: String,
        to devices: [ConnectedIOSDevice],
        maxConcurrency: Int = 3,
        onDeviceUpdate: @escaping @MainActor @Sendable (String, String) -> Void
    ) async -> [BatchInstallDeviceOutcome] {
        guard !devices.isEmpty else { return [] }
        let limit = max(1, min(maxConcurrency, 4))
        let policy = await DeviceInstallService.readInstallPolicy(forIPAAt: ipaPath)
        let decisions = DeviceInstallService.makeBatchInstallDecisions(
            devices: devices,
            policy: policy
        )

        return await withTaskGroup(of: BatchInstallDeviceOutcome.self) { group in
            var outcomes: [BatchInstallDeviceOutcome] = []
            var iterator = decisions.makeIterator()
            var inFlight = 0

            while inFlight < limit, let decision = iterator.next() {
                inFlight += 1
                group.addTask {
                    await runBatchInstallDecision(
                        decision,
                        ipaPath: ipaPath,
                        policy: policy,
                        onDeviceUpdate: onDeviceUpdate
                    )
                }
            }

            while let result = await group.next() {
                outcomes.append(result)
                if let nextDecision = iterator.next() {
                    group.addTask {
                        await runBatchInstallDecision(
                            nextDecision,
                            ipaPath: ipaPath,
                            policy: policy,
                            onDeviceUpdate: onDeviceUpdate
                        )
                    }
                }
            }

            return outcomes
        }
    }

    private static func runBatchInstallDecision(
        _ decision: BatchInstallDecision,
        ipaPath: String,
        policy: IPAInstallPolicy?,
        onDeviceUpdate: @escaping @MainActor @Sendable (String, String) -> Void
    ) async -> BatchInstallDeviceOutcome {
        let device = decision.device
        guard !Task.isCancelled else {
            await onDeviceUpdate(device.id, "已取消")
            return BatchInstallDeviceOutcome(deviceID: device.id, deviceName: device.name,
                                             succeeded: false, message: "已取消安装")
        }
        guard decision.eligibility.canInstall else {
            let reason = decision.eligibility.blockingReason ?? decision.eligibility.badgeText
            await onDeviceUpdate(device.id, "安装失败：\(decision.eligibility.badgeText)")
            return BatchInstallDeviceOutcome(
                deviceID: device.id,
                deviceName: device.name,
                succeeded: false,
                message: reason
            )
        }

        await onDeviceUpdate(device.id, "正在安装...")
        let result = await DeviceInstallService.installIPA(
            ipaPath: ipaPath,
            to: device,
            policy: policy
        )
        await onDeviceUpdate(device.id, result.succeeded ? "安装成功" : "安装失败")
        return BatchInstallDeviceOutcome(
            deviceID: device.id,
            deviceName: device.name,
            succeeded: result.succeeded,
            message: result.message
        )
    }

    // MARK: - v1.3.0 本机工程 × 真机 UDID 白名单准入与版本对照引擎（离线瞬时计算，零子进程开销）

    /// 汇总本机有效描述文件对当前真机 UDID 的收录覆盖情况
    static func evaluateWhitelistSummary(
        for device: ConnectedIOSDevice,
        localProfiles: [ProvisioningProfileInfo]
    ) -> DeviceWhitelistSummary {
        let valid = localProfiles.filter { !$0.isExpired }
        let deviceScoped = valid.filter {
            ($0.profileType == .development || $0.profileType == .adHoc) && !$0.provisionedDeviceUDIDs.isEmpty
        }
        let authorized = deviceScoped.filter { $0.containsDeviceUDID(device.udid) }
        let enterpriseCount = valid.filter { $0.profileType == .enterprise }.count
        return DeviceWhitelistSummary(
            authorizedProfileCount: authorized.count,
            totalDeviceScopedProfileCount: deviceScoped.count,
            enterpriseProfileCount: enterpriseCount
        )
    }

    /// 交叉比对当前连接真机与工作台内全部 iOS 工程：
    /// 1) 本地描述文件是否已收录该机 UDID；2) 真机当前已装版本与本机最新归档 IPA 差值；3) 实时运行态进程 PID。
    static func evaluateProjectEligibilityMatrix(
        device: ConnectedIOSDevice,
        projects: [IOSProjectRecord],
        selectedProjectID: UUID?,
        localProfiles: [ProvisioningProfileInfo],
        buildHistory: [BuildRecord],
        installedApps: [DeviceInstalledApp],
        runningProcesses: [DeviceRunningProcess],
        fileExists: (String?) -> Bool
    ) -> [DeviceProjectEligibilityRow] {
        let validProfiles = localProfiles.filter { !$0.isExpired }

        let rows: [DeviceProjectEligibilityRow] = projects.map { project in
            let bundleID = project.lastScan?.bundleIdentifier ?? ""
            let matchingProfiles = bundleID.isEmpty
                ? []
                : validProfiles.filter { $0.matches(bundleIdentifier: bundleID) }

            let deviceProfiles = matchingProfiles.filter {
                $0.profileType == .development || $0.profileType == .adHoc
            }
            let authorizedProfiles = deviceProfiles.filter { $0.containsDeviceUDID(device.udid) }
            let hasEnterprise = matchingProfiles.contains { $0.profileType == .enterprise }

            let whitelistState: DeviceProjectWhitelistState
            if !authorizedProfiles.isEmpty {
                var types: [String] = []
                if authorizedProfiles.contains(where: { $0.profileType == .development }) { types.append("Dev") }
                if authorizedProfiles.contains(where: { $0.profileType == .adHoc }) { types.append("Ad-Hoc") }
                whitelistState = .authorized(matchedTypes: types)
            } else if hasEnterprise {
                whitelistState = .enterpriseAvailable
            } else if !deviceProfiles.isEmpty {
                whitelistState = .missingUDID(candidateCount: deviceProfiles.count)
            } else {
                whitelistState = .noLocalProfile
            }

            let installedApp = bundleID.isEmpty
                ? nil
                : installedApps.first(where: { $0.bundleIdentifier.caseInsensitiveCompare(bundleID) == .orderedSame })

            let runningProcess = installedApp.flatMap { findRunningProcess(forApp: $0, in: runningProcesses) }

            let latestRecord: BuildRecord? = buildHistory.first { (rec: BuildRecord) -> Bool in
                guard rec.projectID == project.id else { return false }
                guard rec.status == .succeeded else { return false }
                guard rec.packagingType != .testFlight else { return false }
                return fileExists(rec.ipaPath)
            }

            let hasNewer: Bool
            if let latest = latestRecord, let installed = installedApp {
                hasNewer = isVersionNewer(
                    localVersion: latest.version,
                    localBuild: latest.buildNumber,
                    thanInstalledVersion: installed.version,
                    installedBuild: installed.buildNumber
                )
            } else {
                hasNewer = false
            }

            let resolvedProjectName = project.lastScan?.displayName
                ?? project.lastScan?.projectName
                ?? URL(fileURLWithPath: project.rootPath).lastPathComponent

            return DeviceProjectEligibilityRow(
                projectID: project.id,
                projectName: resolvedProjectName,
                bundleIdentifier: bundleID,
                appIconPath: project.lastScan?.appIconPath,
                isSelectedProject: project.id == selectedProjectID,
                whitelistState: whitelistState,
                installedApp: installedApp,
                runningProcess: runningProcess,
                latestInstallableRecord: latestRecord,
                hasNewerLocalBuild: hasNewer
            )
        }

        // 当前选中的工程永远置顶，其余按「有可升级产物 → 已装 → 名称升序」稳定排列
        return rows.sorted { lhs, rhs in
            if lhs.isSelectedProject != rhs.isSelectedProject { return lhs.isSelectedProject }
            if lhs.hasNewerLocalBuild != rhs.hasNewerLocalBuild { return lhs.hasNewerLocalBuild }
            if (lhs.installedApp != nil) != (rhs.installedApp != nil) { return lhs.installedApp != nil }
            return lhs.projectName.localizedCaseInsensitiveCompare(rhs.projectName) == .orderedAscending
        }
    }

    /// 语义化比较本机归档产物版本（Marketing Version + Build）是否高于真机已装版本
    static func isVersionNewer(
        localVersion: String,
        localBuild: String,
        thanInstalledVersion installedVersion: String,
        installedBuild: String
    ) -> Bool {
        let lv = localVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let iv = installedVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        if !lv.isEmpty, !iv.isEmpty {
            let cmp = lv.compare(iv, options: .numeric)
            if cmp == .orderedDescending { return true }
            if cmp == .orderedAscending { return false }
        }
        let lb = localBuild.trimmingCharacters(in: .whitespacesAndNewlines)
        let ib = installedBuild.trimmingCharacters(in: .whitespacesAndNewlines)
        if !lb.isEmpty, !ib.isEmpty {
            return lb.compare(ib, options: .numeric) == .orderedDescending
        }
        return false
    }

    // MARK: - v1.3.0 开发包沙盒双向文件直通车（Documents / Library / tmp 单文件浏览、秒拉取、拖入推送）

    /// 列出指定开发态应用沙盒内某个子目录的直接文件与文件夹（仅限开发包，官方 CoreDevice 协议）
    static func listAppSandboxFiles(
        bundleID: String,
        subdirectory: String,
        on device: ConnectedIOSDevice
    ) async -> (succeeded: Bool, files: [DeviceSandboxFileEntry], error: String?) {
        let cleanSub = subdirectory.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("devicectl-sandbox-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        var args = [
            "devicectl", "device", "info", "files",
            "--timeout", "20",
            "--device", device.identifier,
            "--domain-type", "appDataContainer",
            "--domain-identifier", bundleID,
            "--no-recurse",
            "--json-output", tmp.path
        ]
        if !cleanSub.isEmpty {
            args += ["--subdirectory", cleanSub]
        }

        let res = await ShellRunner.run(executable: "/usr/bin/xcrun", arguments: args)
        guard res.succeeded, let data = try? Data(contentsOf: tmp) else {
            let friendly = DeviceInstallService.friendlyInstallError(
                rawOutput: res.combinedOutput,
                exitCode: res.exitCode,
                device: device
            )
            return (false, [], friendly.isEmpty ? "无法读取沙盒目录（仅开发签名的测试包支持访问沙盒）" : friendly)
        }
        return (true, parseAppSandboxFilesJSON(data, baseSubdirectory: cleanSub), nil)
    }

    static func parseAppSandboxFilesJSON(_ data: Data, baseSubdirectory: String) -> [DeviceSandboxFileEntry] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = json["result"] as? [String: Any],
              let files = result["files"] as? [[String: Any]] else {
            return []
        }

        let cleanBase = baseSubdirectory.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let isoFormatter = ISO8601DateFormatter()
        var entries: [DeviceSandboxFileEntry] = []

        for f in files {
            let rawRel = ((f["relativePath"] as? String) ?? (f["name"] as? String) ?? "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !rawRel.isEmpty else { continue }
            // 排除当前目录自身条目
            if !cleanBase.isEmpty && rawRel == cleanBase { continue }

            let name = (f["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? URL(fileURLWithPath: rawRel).lastPathComponent
            guard !name.isEmpty, name != ".", name != ".." else { continue }

            let fullRemotePath: String
            if !cleanBase.isEmpty && !rawRel.hasPrefix(cleanBase + "/") && !rawRel.contains("/") {
                fullRemotePath = "\(cleanBase)/\(rawRel)"
            } else {
                fullRemotePath = rawRel
            }

            let resources = f["resources"] as? [String: Any]
            let isDir = (resources?["isDirectory"] as? Bool)
                ?? (f["isDirectory"] as? Bool)
                ?? false
            let size = (resources?["fileSize"] as? Int64)
                ?? Int64((resources?["fileSize"] as? Int) ?? (f["size"] as? Int) ?? 0)
            var modDate: Date? = nil
            if let dateStr = (resources?["contentModificationDate"] as? String) ?? (f["lastModDate"] as? String) {
                modDate = isoFormatter.date(from: dateStr)
            }

            entries.append(DeviceSandboxFileEntry(
                name: name,
                remotePath: fullRemotePath,
                isDirectory: isDir,
                sizeBytes: size,
                modifiedAt: modDate
            ))
        }

        // 文件夹排前面，其次按名称自然升序
        return entries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// 从真机开发包沙盒单文件/目录秒速拉取到 Mac 指定路径
    static func pullSandboxItem(
        bundleID: String,
        remotePath: String,
        destinationURL: URL,
        from device: ConnectedIOSDevice
    ) async -> (Bool, String) {
        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: [
                "devicectl", "device", "copy", "from",
                "--timeout", "60",
                "--device", device.identifier,
                "--domain-type", "appDataContainer",
                "--domain-identifier", bundleID,
                "--source", remotePath,
                "--destination", destinationURL.path
            ]
        )
        if res.succeeded {
            return (true, "已拉取「\(URL(fileURLWithPath: remotePath).lastPathComponent)」到 Mac")
        }
        return (false, "拉取沙盒文件失败：\(DeviceInstallService.friendlyInstallError(rawOutput: res.combinedOutput, exitCode: res.exitCode, device: device))")
    }

    /// 将 Mac 本地测试配置/JSON/资源文件直接推送至真机开发包沙盒指定目录
    static func pushFileToSandbox(
        bundleID: String,
        localURL: URL,
        destinationDirectory: String,
        to device: ConnectedIOSDevice
    ) async -> (Bool, String) {
        let cleanDir = destinationDirectory.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let fileName = localURL.lastPathComponent
        let remoteDest = cleanDir.isEmpty ? fileName : "\(cleanDir)/\(fileName)"
        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: [
                "devicectl", "device", "copy", "to",
                "--timeout", "60",
                "--device", device.identifier,
                "--domain-type", "appDataContainer",
                "--domain-identifier", bundleID,
                "--source", localURL.path,
                "--destination", remoteDest
            ]
        )
        if res.succeeded {
            return (true, "已推送「\(fileName)」至真机沙盒 /\(remoteDest)")
        }
        return (false, "推送文件至沙盒失败：\(DeviceInstallService.friendlyInstallError(rawOutput: res.combinedOutput, exitCode: res.exitCode, device: device))")
    }

    // MARK: - v1.3.0 Running Process Control & Sysdiagnose

    /// 把 CoreDevice 进程控制失败翻译成可行动的原因。
    ///
    /// 实测两类错误：
    /// - iOS 16 及以下（如 iPhone X）返回 1014 `does not support acquiring a usage assertion`
    ///   —— 能力根本不存在，重试无意义。
    /// - iOS 17+ 锁屏/睡眠返回 4016 `not able to fulfill the requested usage assertion`
    ///   —— 解锁即可恢复。
    static func friendlyProcessControlError(
        rawOutput: String,
        exitCode: Int32,
        device: ConnectedIOSDevice
    ) -> String {
        let lower = rawOutput.lowercased()
        if lower.contains("does not support acquiring a usage assertion") || lower.contains("error 1014") {
            return "「\(device.name)」不支持远程进程控制：该能力需要 iOS 17 及以上并已建立 CoreDevice 隧道。请在手机上直接操作。"
        }
        if lower.contains("error 4016")
            || lower.contains("not able to fulfill the requested usage assertion")
            || lower.contains("currentlyassertablestates") {
            return "「\(device.name)」当前未就绪，请解锁手机并保持亮屏后重试。"
        }
        return DeviceInstallService.friendlyInstallError(rawOutput: rawOutput, exitCode: exitCode, device: device)
    }

    /// 触发 Apple 官方 CoreDevice 配对流程（用于新插入尚未信任的 iOS 17+ 真机）
    static func pairDevice(_ device: ConnectedIOSDevice) async -> (Bool, String) {
        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: ["devicectl", "manage", "pair", "--timeout", "30", "--device", device.identifier]
        )
        if res.succeeded {
            return (true, "已成功与「\(device.name)」完成配对信任")
        }
        return (false, "配对未完成：请解锁手机并点击屏幕上的「信任此电脑」后重试（\(res.combinedOutput.prefix(140))）")
    }

    static func listRunningProcesses(device: ConnectedIOSDevice) async -> [DeviceRunningProcess] {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("devicectl-procs-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: ["devicectl", "device", "info", "processes", "--device", device.identifier, "--json-output", tmp.path]
        )
        guard res.succeeded, let data = try? Data(contentsOf: tmp) else { return [] }
        return parseRunningProcessesJSON(data)
    }

    static func parseRunningProcessesJSON(_ data: Data) -> [DeviceRunningProcess] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = json["result"] as? [String: Any],
              let procs = result["runningProcesses"] as? [[String: Any]] else {
            return []
        }
        return procs.compactMap { item in
            guard let pid = item["processIdentifier"] as? Int,
                  let executable = item["executable"] as? String,
                  !executable.isEmpty else { return nil }
            return DeviceRunningProcess(pid: pid, executablePath: executable)
        }
    }

    /// 根据已安装应用的 .app 容器路径精准定位其真机运行态 PID
    static func findRunningProcess(forApp app: DeviceInstalledApp, in processes: [DeviceRunningProcess]) -> DeviceRunningProcess? {
        if !app.appURL.isEmpty {
            let normalized = app.appURL
                .replacingOccurrences(of: "file://", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !normalized.isEmpty,
               let exact = processes.first(where: { $0.executablePath.contains(normalized) }) {
                return exact
            }
        }
        let appSuffix = "/\(app.name).app/"
        return processes.first(where: { $0.executablePath.localizedCaseInsensitiveContains(appSuffix) })
    }

    static func sendMemoryWarning(pid: Int, on device: ConnectedIOSDevice) async -> (Bool, String) {
        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: ["devicectl", "device", "process", "sendMemoryWarning", "--device", device.identifier, "--pid", "\(pid)"]
        )
        if res.succeeded {
            return (true, "已向 PID \(pid) 发送低内存警告（Memory Warning）")
        }
        return (false, "发送低内存警告失败：\(friendlyProcessControlError(rawOutput: res.combinedOutput, exitCode: res.exitCode, device: device))")
    }

    static func terminateProcess(pid: Int, on device: ConnectedIOSDevice) async -> (Bool, String) {
        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: ["devicectl", "device", "process", "terminate", "--device", device.identifier, "--pid", "\(pid)"]
        )
        if res.succeeded {
            return (true, "已终止真机进程 PID \(pid)")
        }
        return (false, "终止进程失败：\(friendlyProcessControlError(rawOutput: res.combinedOutput, exitCode: res.exitCode, device: device))")
    }

    static func coldRelaunchApp(bundleID: String, runningPID: Int?, on device: ConnectedIOSDevice) async -> (Bool, String) {
        if let pid = runningPID {
            _ = await terminateProcess(pid: pid, on: device)
            try? await Task.sleep(nanoseconds: 350_000_000)
        }
        let res = await launchApp(bundleID: bundleID, on: device)
        if res.0 {
            return (true, "已完成「\(bundleID)」真机冷重启")
        }
        return res
    }

    static func gatherSysdiagnose(device: ConnectedIOSDevice, destinationDir: String) async -> (Bool, String) {
        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: ["devicectl", "device", "sysdiagnose", "--timeout", "180", "--device", device.identifier, "--destination", destinationDir]
        )
        if res.succeeded {
            return (true, "已成功拉取真机 Sysdiagnose 系统诊断包至目标目录")
        }
        return (false, "拉取 Sysdiagnose 失败：\(DeviceInstallService.friendlyInstallError(rawOutput: res.combinedOutput, exitCode: res.exitCode, device: device))")
    }

    // MARK: - v1.3.0 Official On-Device App Icon Fetch (Zero Internet, Zero Privacy Leak)

    static func fetchOfficialAppIcon(bundleID: String, device: ConnectedIOSDevice) async -> NSImage? {
        guard !bundleID.isEmpty else { return nil }
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("devicectl-icon-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: [
                "devicectl", "device", "info", "appIcon",
                "--timeout", "8",
                "--device", device.identifier,
                "--app-bundle-id", bundleID,
                "--width", "68",
                "--height", "68",
                "--scale", "2.0",
                "--destination", tmp.path
            ]
        )
        guard res.succeeded,
              let data = try? Data(contentsOf: tmp),
              !data.isEmpty,
              let img = NSImage(data: data) else {
            return nil
        }
        return img
    }
}
