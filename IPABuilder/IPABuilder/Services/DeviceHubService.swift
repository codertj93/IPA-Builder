import Foundation

nonisolated struct BatchInstallDeviceOutcome: Identifiable, Sendable, Equatable {
    var id: String { deviceID }
    var deviceID: String
    var deviceName: String
    var succeeded: Bool
    var message: String
}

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
        let osPart = device.osBuildVersion.isEmpty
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
            arguments: ["devicectl", "device", "info", "lockState", "--device", device.identifier, "--json-output", tmp.path]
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

    // MARK: - Installed Apps (Focus on Developer & Removable Apps)

    static func listInstalledApps(device: ConnectedIOSDevice) async -> [DeviceInstalledApp] {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("devicectl-apps-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: ["devicectl", "device", "info", "apps", "--device", device.identifier, "--include-all-apps", "--json-output", tmp.path]
        )
        guard res.succeeded, let data = try? Data(contentsOf: tmp) else { return [] }
        return parseInstalledAppsJSON(data)
    }

    static func parseInstalledAppsJSON(_ data: Data) -> [DeviceInstalledApp] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = json["result"] as? [String: Any],
              let apps = result["apps"] as? [[String: Any]] else {
            return []
        }

        var items: [DeviceInstalledApp] = []
        for app in apps {
            let bundleID = (app["bundleIdentifier"] as? String) ?? ""
            guard !bundleID.isEmpty else { continue }
            if bundleID.hasPrefix("com.apple.") { continue }

            let name = (app["name"] as? String) ?? bundleID
            let version = (app["version"] as? String) ?? ""
            let buildNumber = (app["bundleVersion"] as? String) ?? ""
            let isInternal = (app["internal"] as? Bool) ?? false
            let isHidden = (app["hidden"] as? Bool) ?? false
            if isInternal || isHidden { continue }

            let isAppClip = (app["appClip"] as? Bool) ?? false
            if isAppClip { continue }

            let isDeveloper = (app["developerApp"] as? Bool)
                ?? (app["isDeveloperApp"] as? Bool)
                ?? ((app["url"] as? String)?.contains("/Containers/Bundle/Application/") ?? false)
            let isRemovable = (app["removable"] as? Bool) ?? true

            items.append(DeviceInstalledApp(
                bundleIdentifier: bundleID,
                name: name,
                version: version,
                buildNumber: buildNumber,
                isDeveloperApp: isDeveloper,
                isRemovable: isRemovable
            ))
        }

        return items.sorted { lhs, rhs in
            if lhs.isDeveloperApp != rhs.isDeveloperApp { return lhs.isDeveloperApp }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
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
        return (false, "启动失败：\(DeviceInstallService.friendlyInstallError(rawOutput: res.combinedOutput, exitCode: res.exitCode, device: device))")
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
        return (false, "唤起失败：\(DeviceInstallService.friendlyInstallError(rawOutput: res.combinedOutput, exitCode: res.exitCode, device: device))")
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
            return (true, outURL.path, "已截取「\(device.name)」实时高清画面")
        }
        return (false, nil, "截屏失败（请确认手机已解锁且开启开发者模式）：\(res.combinedOutput.prefix(160))")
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
        onDeviceUpdate: @escaping @Sendable (String, String) -> Void
    ) async -> [BatchInstallDeviceOutcome] {
        guard !devices.isEmpty else { return [] }
        let limit = max(1, min(maxConcurrency, 4))

        return await withTaskGroup(of: BatchInstallDeviceOutcome.self) { group in
            var outcomes: [BatchInstallDeviceOutcome] = []
            var iterator = devices.makeIterator()
            var inFlight = 0

            while inFlight < limit, let dev = iterator.next() {
                inFlight += 1
                group.addTask {
                    onDeviceUpdate(dev.id, "正在安装...")
                    let res = await DeviceInstallService.installIPA(ipaPath: ipaPath, to: dev)
                    onDeviceUpdate(dev.id, res.succeeded ? "安装成功" : "安装失败")
                    return BatchInstallDeviceOutcome(
                        deviceID: dev.id,
                        deviceName: dev.name,
                        succeeded: res.succeeded,
                        message: res.message
                    )
                }
            }

            while let result = await group.next() {
                outcomes.append(result)
                if let nextDev = iterator.next() {
                    group.addTask {
                        onDeviceUpdate(nextDev.id, "正在安装...")
                        let res = await DeviceInstallService.installIPA(ipaPath: ipaPath, to: nextDev)
                        onDeviceUpdate(nextDev.id, res.succeeded ? "安装成功" : "安装失败")
                        return BatchInstallDeviceOutcome(
                            deviceID: nextDev.id,
                            deviceName: nextDev.name,
                            succeeded: res.succeeded,
                            message: res.message
                        )
                    }
                }
            }

            return outcomes
        }
    }
}
