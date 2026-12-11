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
    var developerModeDisabled: Bool = false
    var productType: String = ""
    var osBuildVersion: String = ""
    var cpuArchitecture: String = ""
    var storageCapacityBytes: Int64 = 0
    var ecid: String = ""
    var serialNumber: String = ""
    var biometrics: String = ""
    var pairingState: String = ""
    var ddiServicesAvailable: Bool = false
    var isSystemReadOnly: Bool = true

    var transportLabel: String {
        if transport == "wired" { return "USB 有线" }
        if transport == "localNetwork" { return "Wi-Fi 无线" }
        return isAvailableNow ? "已连接" : "离线"
    }

    var formattedStorageCapacity: String {
        guard storageCapacityBytes > 0 else { return "" }
        let gb = Double(storageCapacityBytes) / 1_000_000_000.0
        let standardBuckets: [Double] = [16, 32, 64, 128, 256, 512, 1024, 2048]
        if let nearest = standardBuckets.min(by: { abs($0 - gb) < abs($1 - gb) }), abs(nearest - gb) / nearest < 0.15 {
            if nearest >= 1024 {
                return "\(Int(nearest / 1024)) TB"
            }
            return "\(Int(nearest)) GB"
        }
        return ByteCountFormatter.string(fromByteCount: storageCapacityBytes, countStyle: .decimal)
    }

    var displaySubtitle: String {
        var parts: [String] = []
        if !model.isEmpty { parts.append(model) }
        if !osVersion.isEmpty { parts.append("iOS \(osVersion)") }
        if transport == "wired" {
            parts.append("USB 有线")
        } else if transport == "localNetwork" {
            parts.append("Wi-Fi 无线")
        }
        return parts.joined(separator: " · ")
    }
}

/// 从待安装 .ipa 中极速提取的真实安装准入策略（描述文件类型、有效期、UDID 白名单、最低系统版本）
nonisolated struct IPAInstallPolicy: Sendable, Equatable {
    var isAppStoreBuild: Bool = false
    var isEnterpriseAllDevices: Bool = false
    var isProfileExpired: Bool = false
    var hasEmbeddedProfile: Bool = false
    var provisionedUDIDs: Set<String> = []
    var minimumOSVersion: String = ""
    var profileName: String = ""
}

/// 单台物理真机的安装准入判定结果（只有 100% 满足安装与启动条件的设备才允许点击安装）
nonisolated struct DeviceInstallEligibility: Sendable, Equatable {
    var canInstall: Bool
    var badgeText: String
    var blockingReason: String?
    var allowCopyUDID: Bool = false
}

nonisolated enum DeviceInstallService {
    /// 通过 Xcode 15+ 原生 xcrun devicectl 发现本机已配对及已连接的物理 iOS 真机（严格过滤 Xcode 27 返回的 iOS 模拟器）
    static func listConnectedDevices() async -> [ConnectedIOSDevice] {
        let tmpFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("devicectl-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmpFile) }

        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: ["devicectl", "list", "devices", "--json-output", tmpFile.path]
        )
        guard res.succeeded, let data = try? Data(contentsOf: tmpFile) else {
            return []
        }
        return parseDevicesJSON(data)
    }

    /// 纯函数解析 devicectl JSON：严格过滤 Simulator（reality=simulated / visibilityClass=simulators / transportType=sameMachine）
    static func parseDevicesJSON(_ data: Data) -> [ConnectedIOSDevice] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = json["result"] as? [String: Any],
              let devices = result["devices"] as? [[String: Any]] else {
            return []
        }

        var parsed: [ConnectedIOSDevice] = []
        for dev in devices {
            let identifier = (dev["identifier"] as? String) ?? ""
            guard !identifier.isEmpty else { continue }

            // 完整兼容 Xcode 27.2 正式版（properties.connection.state / hardware / software / state）、
            // Xcode 27 测试版（properties.device）与 Xcode 15-26 经典字段
            let props = dev["properties"] as? [String: Any]
            let propsHW = (props?["hardware"] as? [String: Any]) ?? [:]
            let propsDevice = (props?["device"] as? [String: Any]) ?? [:]
            let propsSoftware = (props?["software"] as? [String: Any]) ?? [:]
            let propsState = (props?["state"] as? [String: Any]) ?? [:]
            let propsConn = (props?["connection"] as? [String: Any]) ?? [:]

            let legacyHW = (dev["hardwareProperties"] as? [String: Any]) ?? [:]
            let legacyDP = (dev["deviceProperties"] as? [String: Any]) ?? [:]
            let legacyCP = (dev["connectionProperties"] as? [String: Any]) ?? [:]

            // 彻底排除 Xcode 27 devicectl 一并返回的 iOS Simulator（真机 IPA 无法安装至模拟器）
            let reality = ((propsHW["reality"] as? String) ?? (legacyHW["reality"] as? String) ?? "").lowercased()
            let visibility = (dev["visibilityClass"] as? String ?? "").lowercased()
            let transportRaw = (propsConn["transportType"] as? String) ?? (legacyCP["transportType"] as? String) ?? ""
            if reality == "simulated" || visibility == "simulators" || transportRaw.lowercased() == "samemachine" {
                continue
            }

            let platform = ((propsHW["platform"] as? String) ?? (legacyHW["platform"] as? String) ?? "").lowercased()
            let deviceType = ((propsHW["deviceType"] as? String) ?? (legacyHW["deviceType"] as? String) ?? "").lowercased()
            let isIOS = platform.contains("ios") || deviceType.contains("iphone") || deviceType.contains("ipad")
            guard isIOS else { continue }

            let model = (propsHW["marketingName"] as? String)
                ?? (legacyHW["marketingName"] as? String)
                ?? (propsHW["productType"] as? String)
                ?? (legacyHW["productType"] as? String)
                ?? ""
            let name = (legacyDP["name"] as? String)
                ?? (propsDevice["name"] as? String)
                ?? (propsState["name"] as? String)
                ?? (model.isEmpty ? "iOS Device" : model)
            let osVersion = (legacyDP["osVersionNumber"] as? String)
                ?? (propsDevice["osVersionNumber"] as? String)
                ?? (propsSoftware["osVersionNumber"] as? String)
                ?? ""
            // 关键修复：Xcode 27 的 properties.hardware 不含 udid，必须优先读取 hardwareProperties.udid
            let udid = (legacyHW["udid"] as? String)
                ?? (propsHW["udid"] as? String)
                ?? identifier

            // 关键修复：Xcode 27 在 properties.connection 中使用 "state"，而旧字段使用 "tunnelState"
            let tunnelState = (
                (propsConn["state"] as? String)
                    ?? (propsConn["tunnelState"] as? String)
                    ?? (legacyCP["tunnelState"] as? String)
                    ?? ""
            ).lowercased()
            let pairingState = ((propsConn["pairingState"] as? String) ?? (legacyCP["pairingState"] as? String) ?? "").lowercased()
            let devModeStatus = (
                (legacyDP["developerModeStatus"] as? String)
                    ?? (propsDevice["developerModeStatus"] as? String)
                    ?? (propsState["developerModeStatus"] as? String)
                    ?? ""
            ).lowercased()

            let isExplicitlyOffline = tunnelState == "unavailable" || tunnelState == "disconnected"
            let availableNow: Bool
            if tunnelState == "connected" {
                availableNow = true
            } else if isExplicitlyOffline {
                availableNow = false
            } else {
                // 兼容早期 devicectl 无 state/tunnelState 字段的回退判定
                availableNow = transportRaw == "wired" && pairingState != "unpaired"
            }

            if pairingState == "unpaired" && !availableNow {
                continue
            }

            let productType = (propsHW["productType"] as? String)
                ?? (legacyHW["productType"] as? String)
                ?? ""
            let osBuildVersion = (legacyDP["osBuildUpdate"] as? String)
                ?? (propsDevice["osBuildUpdate"] as? String)
                ?? ((propsSoftware["osBuildVersions"] as? [String])?.first)
                ?? ""
            let cpuDict = (propsHW["cpuType"] as? [String: Any]) ?? (legacyHW["cpuType"] as? [String: Any])
            let cpuArchitecture = (cpuDict?["name"] as? String) ?? ""
            let storageCapacityBytes: Int64 = {
                if let n = propsHW["internalStorageCapacity"] as? Int64 { return n }
                if let n = propsHW["internalStorageCapacity"] as? Int { return Int64(n) }
                if let n = propsHW["internalStorageCapacity"] as? Double { return Int64(n) }
                if let n = legacyHW["internalStorageCapacity"] as? Int64 { return n }
                if let n = legacyHW["internalStorageCapacity"] as? Int { return Int64(n) }
                if let n = legacyHW["internalStorageCapacity"] as? Double { return Int64(n) }
                return 0
            }()
            let ecid: String = {
                let raw = propsHW["ecid"] ?? legacyHW["ecid"]
                if let num = raw as? Int64 { return String(format: "0x%llX", num) }
                if let num = raw as? UInt64 { return String(format: "0x%llX", num) }
                if let num = raw as? Int { return String(format: "0x%llX", Int64(num)) }
                if let str = raw as? String { return str }
                return ""
            }()
            let serialNumber = (propsHW["serialNumber"] as? String)
                ?? (legacyHW["serialNumber"] as? String)
                ?? ""
            let biometrics: String = {
                if let bioList = propsHW["supportedBiometrics"] as? [String], !bioList.isEmpty {
                    let joined = bioList.joined(separator: ", ").lowercased()
                    if joined.contains("face") { return "Face ID" }
                    if joined.contains("touch") || joined.contains("pearl") { return joined.contains("pearl") ? "Face ID" : "Touch ID" }
                    return bioList.joined(separator: " / ")
                }
                return ""
            }()
            let ddiReady = (legacyDP["ddiServicesAvailable"] as? Bool)
                ?? (propsDevice["ddiServicesAvailable"] as? Bool)
                ?? ((propsState["preparednessState"] as? String)?.lowercased() == "ready")
            let rootWritable = (legacyDP["rootFileSystemIsWritable"] as? Bool) ?? false

            parsed.append(ConnectedIOSDevice(
                identifier: identifier,
                udid: udid,
                name: name,
                model: model,
                osVersion: osVersion,
                transport: transportRaw,
                isAvailableNow: availableNow,
                developerModeDisabled: devModeStatus == "disabled",
                productType: productType,
                osBuildVersion: osBuildVersion,
                cpuArchitecture: cpuArchitecture,
                storageCapacityBytes: storageCapacityBytes,
                ecid: ecid,
                serialNumber: serialNumber,
                biometrics: biometrics,
                pairingState: pairingState,
                ddiServicesAvailable: ddiReady,
                isSystemReadOnly: !rootWritable
            ))
        }

        return parsed.sorted { lhs, rhs in
            if lhs.isAvailableNow != rhs.isAvailableNow { return lhs.isAvailableNow }
            return lhs.name < rhs.name
        }
    }

    /// 极速解析目标 .ipa 内的 Info.plist 与 embedded.mobileprovision，用于安装前逐台校验真机是否真正满足安装与启动条件
    static func readInstallPolicy(forIPAAt ipaPath: String) async -> IPAInstallPolicy? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: ipaPath) else { return nil }

        let tempDir = fm.temporaryDirectory.appendingPathComponent("ipabuilder-policy-\(UUID().uuidString)")
        try? fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        // 仅解压最外层 .app 下的 Info.plist 与 embedded.mobileprovision，毫秒级完成且不解包整个 IPA
        _ = await ShellRunner.run(
            executable: "/usr/bin/unzip",
            arguments: ["-qq", "-o", ipaPath, "Payload/*.app/Info.plist", "Payload/*.app/embedded.mobileprovision", "-d", tempDir.path]
        )

        let payloadDir = tempDir.appendingPathComponent("Payload")
        guard let entries = try? fm.contentsOfDirectory(atPath: payloadDir.path),
              let appName = entries.first(where: { $0.hasSuffix(".app") }) else {
            return nil
        }
        let appDir = payloadDir.appendingPathComponent(appName)
        var policy = IPAInstallPolicy()

        // 1. 读取 MinimumOSVersion
        let infoPlistURL = appDir.appendingPathComponent("Info.plist")
        if let infoData = try? Data(contentsOf: infoPlistURL),
           let infoDict = try? PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any],
           let minOS = infoDict["MinimumOSVersion"] as? String {
            policy.minimumOSVersion = minOS
        }

        // 2. 读取 embedded.mobileprovision 描述文件
        let profPath = appDir.appendingPathComponent("embedded.mobileprovision").path
        if fm.fileExists(atPath: profPath) {
            policy.hasEmbeddedProfile = true
            let cmsRes = await ShellRunner.run(executable: "/usr/bin/security", arguments: ["cms", "-D", "-i", profPath])
            if cmsRes.succeeded,
               let cmsData = cmsRes.stdout.data(using: .utf8),
               let plist = try? PropertyListSerialization.propertyList(from: cmsData, format: nil) as? [String: Any] {
                policy.profileName = (plist["Name"] as? String) ?? ""
                if let exp = plist["ExpirationDate"] as? Date, exp < Date() {
                    policy.isProfileExpired = true
                }
                let provisionsAll = (plist["ProvisionsAllDevices"] as? Bool) ?? false
                let devices = (plist["ProvisionedDevices"] as? [String]) ?? []
                policy.isEnterpriseAllDevices = provisionsAll
                policy.provisionedUDIDs = Set(devices.map { $0.uppercased() })
                if !provisionsAll && devices.isEmpty {
                    policy.isAppStoreBuild = true
                }
            }
        }

        return policy
    }

    /// 严格评估单台物理真机是否具备该 IPA 的完整安装与可启动条件（避免“假安装成功但点击闪退/无法启动”误导用户）
    static func evaluateEligibility(
        device: ConnectedIOSDevice,
        policy: IPAInstallPolicy?,
        fallbackIsAppStore: Bool
    ) -> DeviceInstallEligibility {
        if (policy?.isAppStoreBuild ?? false) || fallbackIsAppStore {
            return DeviceInstallEligibility(
                canInstall: false,
                badgeText: "禁止侧载",
                blockingReason: "App Store / TestFlight 签名包不支持本地真机侧载安装，请上传 TestFlight 或改打 Development / Ad-Hoc 包。"
            )
        }
        if let policy, policy.isProfileExpired {
            return DeviceInstallEligibility(
                canInstall: false,
                badgeText: "签名已过期",
                blockingReason: "该 IPA 内嵌描述文件\(policy.profileName.isEmpty ? "" : "「\(policy.profileName)」")已过期，安装后无法启动，请更新描述文件重新打包。"
            )
        }
        if let policy, !policy.hasEmbeddedProfile {
            return DeviceInstallEligibility(
                canInstall: false,
                badgeText: "缺少描述文件",
                blockingReason: "该 IPA 未内嵌 embedded.mobileprovision，真机无法校验签名并启动。"
            )
        }
        if !device.isAvailableNow {
            return DeviceInstallEligibility(
                canInstall: false,
                badgeText: "离线/未连接",
                blockingReason: "请通过 USB 数据线连接真机，或解锁手机并保持与 Mac 同局域网 Wi-Fi 后刷新。"
            )
        }
        if device.developerModeDisabled {
            return DeviceInstallEligibility(
                canInstall: false,
                badgeText: "未开开发者模式",
                blockingReason: "请在 iPhone「设置 -> 隐私与安全性 -> 开发者模式」中开启并重启后安装，否则点击图标无法启动。"
            )
        }
        if let policy, !policy.minimumOSVersion.isEmpty, !device.osVersion.isEmpty {
            if isOSVersion(device.osVersion, lowerThan: policy.minimumOSVersion) {
                return DeviceInstallEligibility(
                    canInstall: false,
                    badgeText: "系统版本过低",
                    blockingReason: "设备当前为 iOS \(device.osVersion)，低于该 IPA 最低支持版本 iOS \(policy.minimumOSVersion)。"
                )
            }
        }
        if let policy, !policy.isEnterpriseAllDevices {
            let udidTrimmed = device.udid.trimmingCharacters(in: .whitespacesAndNewlines)
            let isAuthorized = policy.provisionedUDIDs.contains {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(udidTrimmed) == .orderedSame
            }
            if !isAuthorized {
                return DeviceInstallEligibility(
                    canInstall: false,
                    badgeText: "UDID 未授权",
                    blockingReason: "该设备 UDID 不在此 IPA 的描述文件白名单中（已收录 \(policy.provisionedUDIDs.count) 台设备），安装后将无法校验启动。",
                    allowCopyUDID: true
                )
            }
        }

        return DeviceInstallEligibility(
            canInstall: true,
            badgeText: "可安装",
            blockingReason: nil
        )
    }

    private static func isOSVersion(_ current: String, lowerThan required: String) -> Bool {
        let a = current.split(separator: ".").map { Int($0) ?? 0 }
        let b = required.split(separator: ".").map { Int($0) ?? 0 }
        let count = max(a.count, b.count)
        for i in 0..<count {
            let va = i < a.count ? a[i] : 0
            let vb = i < b.count ? b[i] : 0
            if va != vb { return va < vb }
        }
        return false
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
            let friendly = friendlyInstallError(rawOutput: res.combinedOutput, exitCode: res.exitCode, device: device)
            return (false, friendly)
        }
    }

    /// 将 xcrun devicectl / CoreDevice 晦涩底层报错精准转译为可读的中文排查引导
    static func friendlyInstallError(rawOutput: String, exitCode: Int32, device: ConnectedIOSDevice) -> String {
        let lower = rawOutput.lowercased()
        if lower.contains("not in the provisioning profile") || lower.contains("valid provisioning profile") || lower.contains("0xe8008015") {
            return "设备 UDID (\(device.udid)) 未包含在该 IPA 的描述文件白名单中，或该 IPA 为 App Store 签名包无法直接侧载安装。"
        }
        if lower.contains("developer mode") {
            return "设备「\(device.name)」尚未开启开发者模式，请在 iPhone「设置 -> 隐私与安全性 -> 开发者模式」中开启并重启后重试。"
        }
        if lower.contains("locked") || lower.contains("passcode") {
            return "请先解锁「\(device.name)」屏幕并点击「信任此电脑」后重试。"
        }
        if lower.contains("remoteservicediscoverytrustedconnectivityavailable")
            || lower.contains("powerassertiontaken")
            || lower.contains("unable to connect")
            || lower.contains("unavailable")
            || lower.contains("not connected")
            || lower.contains("timed out")
            || lower.contains("no route to host") {
            return "无法与真机「\(device.name)」建立受信任调试连接。请插入 USB 数据线（或解锁手机并保持与 Mac 同局域网 Wi-Fi），确认点击「信任此电脑」后刷新重试。"
        }

        let lines = rawOutput
            .split(separator: "\n")
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("\"com.apple.coredevice.") && $0 != ")" }
        if let primaryErr = lines.first(where: { $0.localizedCaseInsensitiveContains("error:") || $0.localizedCaseInsensitiveContains("failed") }) {
            return primaryErr
        }
        let fallback = lines.prefix(2).joined(separator: " | ")
        return fallback.isEmpty ? "安装失败 (exit=\(exitCode))" : fallback
    }
}
