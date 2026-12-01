import Foundation

nonisolated struct ConnectedIOSDevice: Identifiable, Sendable, Hashable {
    var id: String { identifier }
    var identifier: String        // CoreDevice identifier (used by devicectl --device)
    var udid: String              // Hardware UDID
    var name: String
    var model: String
    var osVersion: String
    var transport: String         // wired / localNetwork / unknown
    var isAvailableNow: Bool      // connected / tunnel ready vs paired-offline

    var displaySubtitle: String {
        var parts: [String] = []
        if !model.isEmpty { parts.append(model) }
        if !osVersion.isEmpty { parts.append("iOS \(osVersion)") }
        if !transport.isEmpty { parts.append(transport == "wired" ? "USB 有线" : "Wi-Fi 无线") }
        return parts.joined(separator: " · ")
    }
}

nonisolated enum DeviceInstallService {
    /// 通过 Xcode 15+ 原生 xcrun devicectl 发现本机已配对及已连接的 iOS 真机（兼容 jsonVersion 2~5）
    static func listConnectedDevices() async -> [ConnectedIOSDevice] {
        let tmpFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("devicectl-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmpFile) }

        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: ["devicectl", "list", "devices", "--json-output", tmpFile.path]
        )
        guard res.succeeded,
              let data = try? Data(contentsOf: tmpFile),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = json["result"] as? [String: Any],
              let devices = result["devices"] as? [[String: Any]] else {
            return []
        }

        var parsed: [ConnectedIOSDevice] = []
        for dev in devices {
            let identifier = (dev["identifier"] as? String) ?? ""
            guard !identifier.isEmpty else { continue }

            // 同时兼容 Xcode 27+ 新版 properties 与 Xcode 15-26 旧版字段
            let props = dev["properties"] as? [String: Any]
            let hw = (props?["hardware"] as? [String: Any]) ?? (dev["hardwareProperties"] as? [String: Any]) ?? [:]
            let dp = (props?["device"] as? [String: Any]) ?? (dev["deviceProperties"] as? [String: Any]) ?? [:]
            let cp = (props?["connection"] as? [String: Any]) ?? (dev["connectionProperties"] as? [String: Any]) ?? [:]

            let platform = (hw["platform"] as? String ?? "").lowercased()
            let deviceType = (hw["deviceType"] as? String ?? "").lowercased()
            let isIOS = platform.contains("ios") || deviceType.contains("iphone") || deviceType.contains("ipad")
            guard isIOS else { continue }

            let name = (dp["name"] as? String) ?? (hw["marketingName"] as? String) ?? "iOS Device"
            let model = (hw["marketingName"] as? String) ?? (hw["productType"] as? String) ?? ""
            let osVersion = (dp["osVersionNumber"] as? String) ?? ""
            let udid = (hw["udid"] as? String) ?? identifier
            let transport = (cp["transportType"] as? String) ?? ""
            let tunnelState = (cp["tunnelState"] as? String ?? "").lowercased()
            let pairingState = (cp["pairingState"] as? String ?? "").lowercased()

            let availableNow = tunnelState == "connected"
                || transport == "wired"
                || (!transport.isEmpty && tunnelState != "unavailable")

            if pairingState == "unpaired" && !availableNow {
                continue
            }

            parsed.append(ConnectedIOSDevice(
                identifier: identifier,
                udid: udid,
                name: name,
                model: model,
                osVersion: osVersion,
                transport: transport,
                isAvailableNow: availableNow
            ))
        }

        return parsed.sorted { lhs, rhs in
            if lhs.isAvailableNow != rhs.isAvailableNow { return lhs.isAvailableNow }
            return lhs.name < rhs.name
        }
    }

    /// 通过 xcrun devicectl 将指定 .ipa 安装到已连接的 iOS 真机
    static func installIPA(ipaPath: String, to device: ConnectedIOSDevice) async -> (succeeded: Bool, message: String) {
        guard FileManager.default.fileExists(atPath: ipaPath) else {
            return (false, "找不到 IPA 文件：\(ipaPath)")
        }

        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: ["devicectl", "device", "install", "app", "--device", device.identifier, ipaPath]
        )

        if res.succeeded {
            return (true, "已成功安装至「\(device.name)」")
        } else {
            let detail = res.combinedOutput
                .split(separator: "\n")
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .suffix(3)
                .joined(separator: " | ")
            let friendly: String
            let lower = detail.lowercased()
            if lower.contains("not in the provisioning profile") || lower.contains("valid provisioning profile") {
                friendly = "设备 UDID (\(device.udid)) 未包含在该 IPA 的描述文件白名单中，或该 IPA 为 App Store 签名包无法直接侧载安装。"
            } else if lower.contains("locked") || lower.contains("passcode") {
                friendly = "请先解锁 iPhone 屏幕并点击「信任此电脑」后重试。"
            } else if lower.contains("unavailable") || lower.contains("not connected") {
                friendly = "无法连接设备「\(device.name)」，请检查 USB 数据线或局域网连接状态。"
            } else {
                friendly = detail.isEmpty ? "安装失败 (exit=\(res.exitCode))" : detail
            }
            return (false, friendly)
        }
    }
}
