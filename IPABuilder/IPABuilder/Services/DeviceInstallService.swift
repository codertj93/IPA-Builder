import Foundation

/// 物理真机连接状态（区分 iOS 17+ CoreDevice 全功能在线、USB 待信任新机、iOS ≤ 16 传统 USB 接入与历史离线）
nonisolated enum DeviceConnectionState: String, Sendable, Hashable, Codable {
    case coreDeviceReady     // iOS 17+ CoreDevice 隧道已连接（全功能：直装 IPA、应用管理、沙盒、截屏、崩溃日志、进程控制）
    case usbNeedsTrust       // USB 已物理接入，等待在手机点击「信任此电脑」或解锁完成 CoreDevice 握手
    case usbLocked           // 设备明确报告需要解锁
    case usbUnverified       // 物理连接存在，尚未确认管理通道
    case legacyUSBConnected  // USB 已物理接入的传统协议设备（如 iPhone X / iOS 16 及以下，CoreDevice 不支持但可获取真实 UDID、白名单体检与登记）
    case offline             // 历史已配对设备，当前已拔出/离线

    var sortPriority: Int {
        switch self {
        case .coreDeviceReady: return 0
        case .usbLocked, .usbUnverified: return 1
        case .usbNeedsTrust: return 2
        case .legacyUSBConnected: return 3
        case .offline: return 4
        }
    }
}

/// Apple 手持设备族，用于把“设备发现”与“IPA 设备族准入”绑定到同一份事实模型。
///
/// `UIDeviceFamily` 的官方编码为 iPhone/iPod touch = 1、iPad = 2；未知设备保留为 `.unknown`，
/// 不能用产品名猜测后强行放行或拦截。
nonisolated enum AppleHandheldDeviceFamily: String, Sendable, Hashable, Codable {
    case iphone
    case ipad
    case ipodTouch
    case unknown

    var installFamilyCode: Int? {
        switch self {
        case .iphone, .ipodTouch: return 1
        case .ipad: return 2
        case .unknown: return nil
        }
    }

    var displayName: String {
        switch self {
        case .iphone: return "iPhone"
        case .ipad: return "iPad"
        case .ipodTouch: return "iPod touch"
        case .unknown: return "未知 iOS 手持设备"
        }
    }

    var symbolName: String {
        switch self {
        case .ipad: return "ipad"
        case .ipodTouch: return "ipodtouch"
        case .iphone, .unknown: return "iphone"
        }
    }

    static func resolve(
        deviceType: String,
        productType: String,
        marketingName: String
    ) -> AppleHandheldDeviceFamily {
        let typeValue = deviceType.lowercased()
        let productValue = productType.lowercased()
        let nameValue = marketingName.lowercased()

        if productValue.contains("ipad")
            || typeValue.contains("ipad")
            || nameValue.contains("ipad") {
            return .ipad
        }
        if productValue.contains("ipod")
            || typeValue.contains("ipod")
            || nameValue.contains("ipod") {
            return .ipodTouch
        }
        if productValue.contains("iphone")
            || typeValue.contains("iphone")
            || nameValue.contains("iphone") {
            return .iphone
        }
        return .unknown
    }
}

nonisolated struct ConnectedIOSDevice: Identifiable, Sendable, Hashable {
    var id: String { identifier }
    var identifier: String        // CoreDevice identifier (used by devicectl --device) or "usb:<udid>"
    var udid: String              // Hardware UDID
    var name: String
    var model: String
    var handheldFamily: AppleHandheldDeviceFamily = .unknown
    var osVersion: String
    var transport: String         // wired / localNetwork / unknown
    var isAvailableNow: Bool      // 任意物理接入或在线态（coreDeviceReady / usbNeedsTrust / legacyUSBConnected）
    var connectionState: DeviceConnectionState = .offline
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
    var hardwareModel: String = ""
    var cpuPhysicalCores: Int = 0
    var isProductionFused: Bool = true
    var bootedFromSnapshot: Bool = true
    var hasActionButton: Bool = false
    var tunnelTransportProtocol: String = ""
    var tunnelIPAddress: String = ""

    /// 标准化的物理硬件身份键，用于合并同一台真机在不同发现源中的重复记录。
    /// CoreDevice UUID 会随扫描会话变化，不能作为跨刷新周期的设备身份。
    var physicalIdentityKey: String {
        let rawUDID = udid.trimmingCharacters(in: .whitespacesAndNewlines)
        let compactUDID = rawUDID
            .replacingOccurrences(of: "-", with: "")
            .uppercased()
        let isHardwareUDID = (compactUDID.count == 24 || compactUDID.count == 40)
            && compactUDID.allSatisfy(\.isHexDigit)
        if isHardwareUDID {
            return "udid:\(compactUDID)"
        }

        let normalizedSerial = serialNumber
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        if !normalizedSerial.isEmpty {
            return "serial:\(normalizedSerial)"
        }

        return "core:\(identifier)"
    }

    /// 是否已建立 iOS 17+ CoreDevice 隧道（支持 devicectl 直装、应用管理、沙盒、截屏、崩溃日志等全部指令）
    var supportsCoreDeviceCommands: Bool {
        if connectionState == .coreDeviceReady { return true }
        // 兼容单元测试中仅传入 isAvailableNow: true 未显式指定 connectionState 的构造
        return isAvailableNow && connectionState == .offline && !identifier.hasPrefix("usb:")
    }

    /// 是否支持远程进程控制（启动 / 结束 / 深链唤起 / 内存压力）。
    ///
    /// 实测 iOS 16 及以下设备对 `devicectl device process` 一律返回
    /// `CoreDeviceError 1014: does not support acquiring a usage assertion`，
    /// 属于能力缺失而非临时失败，界面必须据此禁用而不是让用户反复点。
    var supportsRemoteProcessControl: Bool {
        supportsCoreDeviceCommands
    }

    /// 是否可尝试开启原生实况（CoreMediaIO USB 屏幕流）。
    ///
    /// 实况走独立 USB 视频链路，与 CoreDevice 隧道就绪无关；只要 USB 物理接入即可尝试，
    /// 锁屏/待信任时由采集层返回精确原因。仅无线与离线不可尝试。
    var supportsLiveStream: Bool {
        isAvailableNow && effectiveConnectionState != .offline && transport != "localNetwork"
    }

    var effectiveConnectionState: DeviceConnectionState {
        if connectionState != .offline { return connectionState }
        return isAvailableNow ? .coreDeviceReady : .offline
    }

    static func marketingName(forProductType productType: String) -> String {
        switch productType {
        case "iPhone18,1": return "iPhone 17 Pro"
        case "iPhone18,2": return "iPhone 17 Pro Max"
        case "iPhone18,3": return "iPhone 17"
        case "iPhone18,4": return "iPhone Air"
        case "iPhone17,1": return "iPhone 16 Pro"
        case "iPhone17,2": return "iPhone 16 Pro Max"
        case "iPhone17,3": return "iPhone 16"
        case "iPhone17,4": return "iPhone 16 Plus"
        case "iPhone17,5": return "iPhone 16e"
        case "iPhone16,1": return "iPhone 15 Pro"
        case "iPhone16,2": return "iPhone 15 Pro Max"
        case "iPhone15,4": return "iPhone 15"
        case "iPhone15,5": return "iPhone 15 Plus"
        case "iPhone15,2": return "iPhone 14 Pro"
        case "iPhone15,3": return "iPhone 14 Pro Max"
        case "iPhone14,7": return "iPhone 14"
        case "iPhone14,8": return "iPhone 14 Plus"
        case "iPhone14,6": return "iPhone SE (3rd gen)"
        case "iPhone14,2": return "iPhone 13 Pro"
        case "iPhone14,3": return "iPhone 13 Pro Max"
        case "iPhone14,4": return "iPhone 13 mini"
        case "iPhone14,5": return "iPhone 13"
        case "iPhone13,1": return "iPhone 12 mini"
        case "iPhone13,2": return "iPhone 12"
        case "iPhone13,3": return "iPhone 12 Pro"
        case "iPhone13,4": return "iPhone 12 Pro Max"
        case "iPhone12,8": return "iPhone SE (2nd gen)"
        case "iPhone12,1": return "iPhone 11"
        case "iPhone12,3": return "iPhone 11 Pro"
        case "iPhone12,5": return "iPhone 11 Pro Max"
        case "iPhone11,8": return "iPhone XR"
        case "iPhone11,2": return "iPhone XS"
        case "iPhone11,4", "iPhone11,6": return "iPhone XS Max"
        case "iPhone10,3", "iPhone10,6": return "iPhone X"
        case "iPhone10,1", "iPhone10,4": return "iPhone 8"
        case "iPhone10,2", "iPhone10,5": return "iPhone 8 Plus"
        case "iPhone9,1", "iPhone9,3": return "iPhone 7"
        case "iPhone9,2", "iPhone9,4": return "iPhone 7 Plus"
        default: return ""
        }
    }

    var chipDisplayName: String {
        let soc: String = {
            switch productType {
            case "iPhone18,1", "iPhone18,2", "iPhone18,4": return "Apple A19 Pro"
            case "iPhone18,3": return "Apple A19"
            case "iPhone17,1", "iPhone17,2": return "Apple A18 Pro"
            case "iPhone17,3", "iPhone17,4", "iPhone17,5": return "Apple A18"
            case "iPhone16,1", "iPhone16,2": return "Apple A17 Pro"
            case "iPhone15,2", "iPhone15,3", "iPhone15,4", "iPhone15,5": return "Apple A16 Bionic"
            case "iPhone14,7", "iPhone14,8", "iPhone14,2", "iPhone14,3", "iPhone14,4", "iPhone14,5", "iPhone14,6": return "Apple A15 Bionic"
            case "iPhone13,1", "iPhone13,2", "iPhone13,3", "iPhone13,4": return "Apple A14 Bionic"
            case "iPhone12,1", "iPhone12,3", "iPhone12,5", "iPhone12,8": return "Apple A13 Bionic"
            case "iPhone11,2", "iPhone11,4", "iPhone11,6", "iPhone11,8": return "Apple A12 Bionic"
            case "iPhone10,1", "iPhone10,2", "iPhone10,3", "iPhone10,4", "iPhone10,5", "iPhone10,6": return "Apple A11 Bionic"
            case "iPhone9,1", "iPhone9,2", "iPhone9,3", "iPhone9,4": return "Apple A10 Fusion"
            default: return ""
            }
        }()
        var parts: [String] = []
        if !soc.isEmpty { parts.append(soc) }
        if cpuPhysicalCores > 0 { parts.append("\(cpuPhysicalCores) 核") }
        let base = parts.joined(separator: " · ")
        if !base.isEmpty {
            return cpuArchitecture.isEmpty ? base : "\(base) (\(cpuArchitecture))"
        }
        return cpuArchitecture.isEmpty ? "arm64" : cpuArchitecture
    }

    var systemIntegrityLabel: String {
        if effectiveConnectionState == .legacyUSBConnected { return "传统 USB 接入" }
        if effectiveConnectionState == .usbNeedsTrust { return "待解锁/信任" }
        return (isSystemReadOnly && bootedFromSnapshot) ? "官方密封快照 · 未越狱" : "可写系统分区"
    }

    var hardwareFeaturesLabel: String {
        var parts: [String] = []
        if !biometrics.isEmpty { parts.append(biometrics) }
        if hasActionButton { parts.append("操作按钮") }
        return parts.isEmpty ? "--" : parts.joined(separator: " · ")
    }

    var pairingAndLockLabel: String {
        switch effectiveConnectionState {
        case .usbLocked: return "已配对 · 已锁屏"
        case .usbUnverified: return "状态待确认"
        case .usbNeedsTrust: return "等待信任"
        case .legacyUSBConnected: return "传统 USB"
        case .offline: return "离线"
        case .coreDeviceReady:
            return transport == "wired" && pairingState == "paired" ? "已配对 · 已解锁" : "在线"
        }
    }

    var tunnelSummaryLabel: String {
        switch effectiveConnectionState {
        case .legacyUSBConnected:
            return "USB 有线 · 传统协议 (iOS ≤ 16)"
        case .usbNeedsTrust:
            return "USB 有线 · 等待信任配对"
        case .usbUnverified: return "USB 有线 · 管理状态未确认"
        case .usbLocked:
            return "USB 有线 · 设备已锁定"
        case .offline:
            return "未连接"
        case .coreDeviceReady:
            if !tunnelTransportProtocol.isEmpty {
                return "\(transportLabel) · \(tunnelTransportProtocol.uppercased())"
            }
            return "\(transportLabel) · CoreDevice"
        }
    }

    var transportLabel: String {
        switch effectiveConnectionState {
        case .usbNeedsTrust:
            return "USB · 待信任"
        case .usbUnverified: return "USB · 待确认"
        case .usbLocked:
            return "USB · 已锁定"
        case .legacyUSBConnected:
            return "USB · iOS ≤ 16"
        case .offline:
            return "离线"
        case .coreDeviceReady:
            if transport == "wired" { return "USB 有线" }
            if transport == "localNetwork" { return "Wi-Fi 无线" }
            return "已连接"
        }
    }

    /// 兼容旧调用方只传 model/productType 的情况；解析器明确写入 family 时始终以解析值为准。
    var resolvedHandheldFamily: AppleHandheldDeviceFamily {
        if handheldFamily != .unknown { return handheldFamily }
        return AppleHandheldDeviceFamily.resolve(
            deviceType: "",
            productType: productType,
            marketingName: model
        )
    }

    /// 只有已确认支持灵动岛的 iPhone 才绘制顶部胶囊，避免把 iPhone SE 或未知折叠设备画错。
    var usesDynamicIslandChassis: Bool {
        guard resolvedHandheldFamily == .iphone else { return false }
        let dynamicIslandProductTypes: Set<String> = [
            "iPhone15,2", "iPhone15,3", "iPhone15,4", "iPhone15,5",
            "iPhone16,1", "iPhone16,2",
            "iPhone17,1", "iPhone17,2", "iPhone17,3", "iPhone17,4", "iPhone17,5",
            "iPhone18,1", "iPhone18,2", "iPhone18,3", "iPhone18,4"
        ]
        return dynamicIslandProductTypes.contains(productType)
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
    /// Info.plist 中的 `UIDeviceFamily` 官方设备族编码；1 为 iPhone/iPod touch，2 为 iPad。
    var supportedDeviceFamilies: Set<Int> = []
}

/// 单台物理真机的安装准入判定结果（只有 100% 满足安装与启动条件的设备才允许点击安装）
nonisolated struct DeviceInstallEligibility: Sendable, Equatable {
    var canInstall: Bool
    var badgeText: String
    var blockingReason: String?
    var allowCopyUDID: Bool = false
}

/// 批量安装前针对单台真机生成的确定性决策，确保不兼容设备不会触发无意义的 CoreDevice 子进程。
nonisolated struct BatchInstallDecision: Identifiable, Sendable, Equatable {
    var id: String { device.id }
    var device: ConnectedIOSDevice
    var eligibility: DeviceInstallEligibility
}

nonisolated enum DeviceInstallService {
    /// 通过 Xcode 15+ 原生 `xcrun devicectl` + macOS 原生 IOKit USB 物理直读双引擎联合发现全部物理 iOS 真机：
    /// - 完整支持 iOS 17+ CoreDevice 在线真机（USB/Wi-Fi）
    /// - 完整支持 iOS 16 及以下老机型（如 iPhone X，devicectl 返回 pairingState=unsupported 且缺 UDID 时自动通过 IOKit 补全真实 40 位硬件 UDID）
    /// - 完整支持刚插入尚未点按「信任此电脑」的新设备（不再静默丢弃），且严格过滤全部 iOS Simulator
    static func listConnectedDevices() async -> [ConnectedIOSDevice] {
        let attachedUSB = USBDeviceHotPlugMonitor.enumerateAttachedIOSUSBDevices()

        let tmpFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("devicectl-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmpFile) }

        let res = await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: ["devicectl", "list", "devices", "--timeout", "15", "--json-output", tmpFile.path]
        )
        let data = (res.succeeded ? (try? Data(contentsOf: tmpFile)) : nil) ?? Data()
        let devices = parseDevicesJSON(data, attachedUSBDevices: attachedUSB)
        return await resolvePairedUSBDevices(devices) { device in
            await DeviceHubService.checkLockState(device: device)
        }
    }

    /// 空闲的 CoreDevice 隧道也会报告断开，只有实际查询才能区分休眠隧道和锁屏。
    /// - Parameters:
    ///   - devices: 已与物理 USB 序列号交叉核验的设备快照。
    ///   - checkLock: 返回是否需要密码，查询失败时返回空值。
    /// - Returns: 仅将确认已解锁的配对设备提升为可管理状态。
    static func resolvePairedUSBDevices(
        _ devices: [ConnectedIOSDevice],
        checkLock: @escaping @Sendable (ConnectedIOSDevice) async -> Bool?
    ) async -> [ConnectedIOSDevice] {
        await withTaskGroup(of: (Int, Bool?).self) { group in
            for (index, device) in devices.enumerated() where (device.connectionState == .usbUnverified || device.connectionState == .coreDeviceReady)
                && device.pairingState == "paired" && device.transport == "wired" && device.isAvailableNow {
                group.addTask { (index, await checkLock(device)) }
            }
            var resolved = devices
            for await (index, locked) in group {
                guard let locked else {
                    resolved[index].connectionState = .usbUnverified
                    continue
                }
                resolved[index].connectionState = locked ? .usbLocked : .coreDeviceReady
            }
            return resolved.sorted(by: compareDiscoveredDevices)
        }
    }

    /// 纯函数解析 devicectl JSON 并与 IOKit USB 物理设备交叉融合：
    /// - 严格过滤 Simulator（reality=simulated / visibilityClass=simulators / transportType=sameMachine）
    /// - 保留物理插入的 iOS ≤ 16 老机型与待信任新机，绝不因更换老机型/新手机而“永远识别不到”
    static func parseDevicesJSON(
        _ data: Data,
        attachedUSBDevices: [USBConnectedIOSHardware] = []
    ) -> [ConnectedIOSDevice] {
        var parsed: [ConnectedIOSDevice] = []
        var hasExplicitUDIDByIndex: [Int: Bool] = [:]

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let result = json["result"] as? [String: Any],
           let devices = result["devices"] as? [[String: Any]] {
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
                let isIOS = platform.contains("ios")
                    || deviceType.contains("iphone")
                    || deviceType.contains("ipad")
                    || deviceType.contains("ipod")
                guard isIOS else { continue }

                let productType = (propsHW["productType"] as? String)
                    ?? (legacyHW["productType"] as? String)
                    ?? ""
                let mappedMarketing = ConnectedIOSDevice.marketingName(forProductType: productType)
                let model = (propsHW["marketingName"] as? String)
                    ?? (legacyHW["marketingName"] as? String)
                    ?? (mappedMarketing.isEmpty ? productType : mappedMarketing)
                let handheldFamily = AppleHandheldDeviceFamily.resolve(
                    deviceType: deviceType,
                    productType: productType,
                    marketingName: model
                )

                let name = (legacyDP["name"] as? String)
                    ?? (propsDevice["name"] as? String)
                    ?? (propsState["name"] as? String)
                    ?? (model.isEmpty ? "iOS Device" : model)
                let osVersion: String = {
                    if let s = legacyDP["osVersionNumber"] as? String, !s.isEmpty { return s }
                    if let s = propsDevice["osVersionNumber"] as? String, !s.isEmpty { return s }
                    if let s = propsSoftware["osVersionNumber"] as? String, !s.isEmpty { return s }
                    if let dict = propsSoftware["osVersionNumber"] as? [String: Any],
                       let s = dict["stringValue"] as? String, !s.isEmpty { return s }
                    return ""
                }()

                // Xcode 27 的 properties.hardware 不含 udid，优先读取 hardwareProperties.udid；iOS ≤ 16 老机型可能为 nil（后续由 IOKit 补全）
                let explicitUDID = (legacyHW["udid"] as? String) ?? (propsHW["udid"] as? String)
                let udid = explicitUDID ?? identifier

                let tunnelState = (
                    (propsConn["state"] as? String)
                        ?? (propsConn["tunnelState"] as? String)
                        ?? (legacyCP["tunnelState"] as? String)
                        ?? ""
                ).lowercased()
                let pairingState = ((propsConn["pairingState"] as? String) ?? (legacyCP["pairingState"] as? String) ?? "").lowercased()
                let bootState = (
                    (legacyDP["bootState"] as? String)
                        ?? (propsState["bootState"] as? String)
                        ?? ""
                ).lowercased()
                let devModeStatus: String = {
                    if let s = legacyDP["developerModeStatus"] as? String { return s.lowercased() }
                    if let s = propsDevice["developerModeStatus"] as? String { return s.lowercased() }
                    if let s = propsState["developerModeStatus"] as? String { return s.lowercased() }
                    if let dict = propsState["developerModeStatus"] as? [String: Any] {
                        if dict["disabled"] != nil { return "disabled" }
                        if dict["enabled"] != nil { return "enabled" }
                    }
                    return ""
                }()

                let isBootedPhysically = (bootState == "booted")
                let isExplicitlyOffline = (tunnelState == "unavailable" || tunnelState == "disconnected")

                let connState: DeviceConnectionState
                var resolvedTransport = transportRaw
                if tunnelState == "connected" {
                    connState = .coreDeviceReady
                } else if isBootedPhysically && pairingState == "unsupported" {
                    // 关键修复：iPhone X / iOS ≤ 16 物理 USB 接入时，devicectl 返回 bootState=booted + pairingState=unsupported + tunnelState=unavailable
                    connState = .legacyUSBConnected
                    if resolvedTransport.isEmpty { resolvedTransport = "wired" }
                } else if isBootedPhysically && pairingState == "unpaired" {
                    // 关键修复：新插入的未信任 iOS 17+ 真机不再静默丢弃，直接呈现「待信任配对」引导
                    connState = .usbNeedsTrust
                    if resolvedTransport.isEmpty { resolvedTransport = "wired" }
                } else if isExplicitlyOffline {
                    connState = .offline
                } else if transportRaw == "wired" && pairingState != "unpaired" {
                    connState = .coreDeviceReady
                } else if transportRaw == "wired" && pairingState == "unpaired" {
                    connState = .usbNeedsTrust
                } else {
                    connState = .offline
                }

                // 仅过滤既不在线也未物理接入的幽灵未配对记录
                if pairingState == "unpaired" && connState == .offline {
                    continue
                }

                let osBuildVersion: String = {
                    if let s = legacyDP["osBuildUpdate"] as? String, !s.isEmpty { return s }
                    if let s = propsDevice["osBuildUpdate"] as? String, !s.isEmpty { return s }
                    if let arr = propsSoftware["osBuildVersions"] as? [String], let first = arr.first { return first }
                    if let dict = propsSoftware["osBuildVersions"] as? [String: Any],
                       let build = dict["buildVersion"] as? [String: Any],
                       let s = build["name"] as? String, !s.isEmpty { return s }
                    return ""
                }()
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
                let bootedFromSnapshot = (legacyDP["bootedFromSnapshot"] as? Bool) ?? true
                let hardwareModel = (legacyHW["hardwareModel"] as? String)
                    ?? (propsHW["hardwareModel"] as? String)
                    ?? ""
                let cpuCountDict = (propsHW["cpuCount"] as? [String: Any]) ?? (legacyHW["cpuCount"] as? [String: Any])
                let cpuPhysicalCores = (cpuCountDict?["physicalCores"] as? Int)
                    ?? (cpuCountDict?["logicalCores"] as? Int)
                    ?? 0
                let isProductionFused = (legacyHW["isProductionFused"] as? Bool) ?? true
                let hasActionButton = (propsHW["hasActionButton"] as? Bool) ?? false
                let tunnelTransportProtocol = (propsConn["tunnelTransportProtocol"] as? String)
                    ?? (legacyCP["tunnelTransportProtocol"] as? String)
                    ?? ""
                let tunnelIPAddress = (propsConn["tunnelIPAddressString"] as? String)
                    ?? (legacyCP["tunnelIPAddress"] as? String)
                    ?? ""

                let idx = parsed.count
                hasExplicitUDIDByIndex[idx] = (explicitUDID != nil && !(explicitUDID?.isEmpty ?? true))

                parsed.append(ConnectedIOSDevice(
                    identifier: identifier,
                    udid: udid,
                    name: name,
                    model: model,
                    handheldFamily: handheldFamily,
                    osVersion: osVersion,
                    transport: resolvedTransport,
                    isAvailableNow: connState != .offline,
                    connectionState: connState,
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
                    isSystemReadOnly: !rootWritable,
                    hardwareModel: hardwareModel,
                    cpuPhysicalCores: cpuPhysicalCores,
                    isProductionFused: isProductionFused,
                    bootedFromSnapshot: bootedFromSnapshot,
                    hasActionButton: hasActionButton,
                    tunnelTransportProtocol: tunnelTransportProtocol,
                    tunnelIPAddress: tunnelIPAddress
                ))
            }
        }

        // 第二阶段：与 IOKit 物理 USB 接入设备列表交叉融合（精准补全老机型真实 40 位 UDID + 兜底识别未握手新机）
        if !attachedUSBDevices.isEmpty {
            var remainingUSB = attachedUSBDevices

            // 2.1 先按规范化 UDID 精确匹配（去除连字符不区分大小写）
            for idx in parsed.indices {
                let normDevUDID = parsed[idx].udid.replacingOccurrences(of: "-", with: "").lowercased()
                if let matchPos = remainingUSB.firstIndex(where: {
                    $0.rawSerialNumber.replacingOccurrences(of: "-", with: "").lowercased() == normDevUDID
                }) {
                    let usb = remainingUSB.remove(at: matchPos)
                    parsed[idx].transport = "wired"
                    if parsed[idx].connectionState == .offline {
                        // 物理线已插入 Mac 但 CoreDevice 隧道尚未就绪，按配对态细分：
                        // 已配对但隧道断 → 等待异步核验；未配对 → 待信任；不支持 → 传统协议。
                        switch parsed[idx].pairingState {
                        case "unsupported":
                            parsed[idx].connectionState = .legacyUSBConnected
                        case "unpaired":
                            parsed[idx].connectionState = .usbNeedsTrust
                        default:
                            parsed[idx].connectionState = .usbUnverified
                        }
                        parsed[idx].isAvailableNow = true
                    }
                    if hasExplicitUDIDByIndex[idx] != true {
                        parsed[idx].udid = usb.normalizedUDID
                    }
                }
            }

            // 2.2 对 devicectl 已检出但缺失 UDID 的物理开机设备（如 iPhone10,3 / iOS 16），按 bcdDevice 或设备族配对剩余 USB 硬件
            for idx in parsed.indices where hasExplicitUDIDByIndex[idx] != true && parsed[idx].isAvailableNow {
                let isIPadDevice = parsed[idx].resolvedHandheldFamily == .ipad
                let productTypeSuffix = parsed[idx].productType
                    .replacingOccurrences(of: "iPhone", with: "")
                    .replacingOccurrences(of: "iPad", with: "")

                let matchPos: Int? = remainingUSB.firstIndex(where: { usb in
                    usb.isIPad == isIPadDevice && usb.bcdProductTypeHint == productTypeSuffix
                }) ?? {
                    let sameFamily = remainingUSB.indices.filter { remainingUSB[$0].isIPad == isIPadDevice }
                    return sameFamily.count == 1 ? sameFamily.first : remainingUSB.firstIndex(where: { $0.isIPad == isIPadDevice })
                }()

                if let matchPos {
                    let usb = remainingUSB.remove(at: matchPos)
                    parsed[idx].udid = usb.normalizedUDID
                    parsed[idx].transport = "wired"
                }
            }

            // 2.3 若仍有物理插入 Mac 但 devicectl 完全未返回的 iPhone/iPad，直接合成 USB 在线条目，确保零漏检
            for usb in remainingUSB {
                let fallbackFamily = usb.handheldFamily
                let fallbackModel = fallbackFamily.displayName
                parsed.append(ConnectedIOSDevice(
                    identifier: "usb:\(usb.normalizedUDID)",
                    udid: usb.normalizedUDID,
                    name: usb.productName.isEmpty ? fallbackModel : usb.productName,
                    model: fallbackModel,
                    handheldFamily: fallbackFamily,
                    osVersion: "",
                    transport: "wired",
                    isAvailableNow: true,
                    connectionState: .legacyUSBConnected,
                    pairingState: "unsupported"
                ))
            }
        }

        return applyRealDeviceNames(to: canonicalizeDiscoveredDevices(parsed))
    }

    /// 补全老机型缺失的真实设备名。
    ///
    /// devicectl 对 iPhone 10,3 这类老机型不返回 `name`，只能退化成型号名（如「iPhone X」），
    /// 而用户在「关于本机」里看到的是自己改的名字。系统已通过 CoreMediaIO 屏幕源公布了真实名称，
    /// 这里用它补全，并缓存到本地，让设备锁屏/拔出后仍能显示正确名称。
    private static func applyRealDeviceNames(to devices: [ConnectedIOSDevice]) -> [ConnectedIOSDevice] {
        var result = devices
        for index in result.indices where isPlaceholderName(result[index]) {
            if let cached = cachedRealName(for: result[index]) {
                result[index].name = cached
            }
        }

        let pending = result.indices.filter { isPlaceholderName(result[$0]) }
        guard !pending.isEmpty else { return result }
        let sourceNames = DeviceNativeScreenStream.screenSourceNames()
        guard !sourceNames.isEmpty else { return result }

        for sourceName in sourceNames {
            let sourceKey = DeviceNativeScreenStream.nameKey(sourceName)
            guard sourceKey.count >= 4 else { continue }
            let matches = pending.filter { index in
                let modelKey = DeviceNativeScreenStream.nameKey(result[index].model)
                return !modelKey.isEmpty && sourceKey.contains(modelKey)
            }
            // 只在唯一对应时采用，避免多机同名/同型号时张冠李戴。
            guard matches.count == 1 else { continue }
            result[matches[0]].name = sourceName
            cacheRealName(sourceName, for: result[matches[0]])
        }
        return result
    }

    /// 名称仍是型号占位（设备本身没有返回可用的名字）。
    private static func isPlaceholderName(_ device: ConnectedIOSDevice) -> Bool {
        let trimmed = device.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "iOS Device" { return true }
        guard !device.model.isEmpty else { return false }
        return DeviceNativeScreenStream.nameKey(trimmed) == DeviceNativeScreenStream.nameKey(device.model)
    }

    /// 仅在本次运行内存中记忆已识别到的设备真实名称（严格不写入 UserDefaults / 磁盘，恪守真机隐私不落盘原则）。
    private static let realNameCacheLock = NSLock()
    nonisolated(unsafe) private static var sessionRealNameCache: [String: String] = [:]

    private static func cachedRealName(for device: ConnectedIOSDevice) -> String? {
        realNameCacheLock.lock()
        defer { realNameCacheLock.unlock() }
        let value = sessionRealNameCache[device.physicalIdentityKey]
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func cacheRealName(_ name: String, for device: ConnectedIOSDevice) {
        guard !name.isEmpty else { return }
        realNameCacheLock.lock()
        defer { realNameCacheLock.unlock() }
        sessionRealNameCache[device.physicalIdentityKey] = name
    }

    /// 按硬件 UDID 合并重复记录，并始终优先保留当前真正在线、具备完整命令能力的 CoreDevice 句柄。
    static func canonicalizeDiscoveredDevices(_ devices: [ConnectedIOSDevice]) -> [ConnectedIOSDevice] {
        var mergedByKey: [String: ConnectedIOSDevice] = [:]
        for device in devices {
            let key = device.physicalIdentityKey
            if let existing = mergedByKey[key] {
                mergedByKey[key] = mergeDuplicateDevices(existing, device)
            } else {
                mergedByKey[key] = device
            }
        }

        return mergedByKey.values.sorted(by: compareDiscoveredDevices)
    }

    private static func mergeDuplicateDevices(
        _ lhs: ConnectedIOSDevice,
        _ rhs: ConnectedIOSDevice
    ) -> ConnectedIOSDevice {
        let lhsRank = duplicatePreferenceRank(lhs)
        let rhsRank = duplicatePreferenceRank(rhs)
        var preferred = lhsRank <= rhsRank ? lhs : rhs
        let fallback = lhsRank <= rhsRank ? rhs : lhs

        if preferred.udid.isEmpty || preferred.udid == preferred.identifier {
            preferred.udid = fallback.udid
        }
        if preferred.name.isEmpty || preferred.name == "iOS Device" {
            preferred.name = fallback.name
        }
        if preferred.model.isEmpty { preferred.model = fallback.model }
        if preferred.handheldFamily == .unknown {
            preferred.handheldFamily = fallback.handheldFamily
        }
        if preferred.osVersion.isEmpty { preferred.osVersion = fallback.osVersion }
        if preferred.osBuildVersion.isEmpty { preferred.osBuildVersion = fallback.osBuildVersion }
        if preferred.productType.isEmpty { preferred.productType = fallback.productType }
        if preferred.cpuArchitecture.isEmpty { preferred.cpuArchitecture = fallback.cpuArchitecture }
        if preferred.storageCapacityBytes == 0 {
            preferred.storageCapacityBytes = fallback.storageCapacityBytes
        }
        if preferred.ecid.isEmpty { preferred.ecid = fallback.ecid }
        if preferred.serialNumber.isEmpty { preferred.serialNumber = fallback.serialNumber }
        if preferred.biometrics.isEmpty { preferred.biometrics = fallback.biometrics }
        if preferred.pairingState.isEmpty { preferred.pairingState = fallback.pairingState }
        if preferred.hardwareModel.isEmpty { preferred.hardwareModel = fallback.hardwareModel }
        if preferred.cpuPhysicalCores == 0 { preferred.cpuPhysicalCores = fallback.cpuPhysicalCores }
        if preferred.tunnelTransportProtocol.isEmpty {
            preferred.tunnelTransportProtocol = fallback.tunnelTransportProtocol
        }
        if preferred.tunnelIPAddress.isEmpty { preferred.tunnelIPAddress = fallback.tunnelIPAddress }
        if preferred.transport.isEmpty { preferred.transport = fallback.transport }

        preferred.isAvailableNow = lhs.isAvailableNow || rhs.isAvailableNow
        preferred.connectionState = lhsRank <= rhsRank ? lhs.connectionState : rhs.connectionState
        preferred.ddiServicesAvailable = lhs.ddiServicesAvailable || rhs.ddiServicesAvailable
        preferred.hasActionButton = lhs.hasActionButton || rhs.hasActionButton
        preferred.isProductionFused = lhs.isProductionFused && rhs.isProductionFused
        preferred.bootedFromSnapshot = lhs.bootedFromSnapshot && rhs.bootedFromSnapshot
        preferred.isSystemReadOnly = lhs.isSystemReadOnly && rhs.isSystemReadOnly
        return preferred
    }

    private static func duplicatePreferenceRank(_ device: ConnectedIOSDevice) -> (Int, Int, String) {
        let availabilityRank = device.effectiveConnectionState.sortPriority
        let commandRank = device.supportsCoreDeviceCommands ? 0 : 1
        let wireRank = device.transport == "wired" ? "0" : "1"
        return (availabilityRank, commandRank, wireRank)
    }

    private static func compareDiscoveredDevices(
        _ lhs: ConnectedIOSDevice,
        _ rhs: ConnectedIOSDevice
    ) -> Bool {
        let lp = lhs.effectiveConnectionState.sortPriority
        let rp = rhs.effectiveConnectionState.sortPriority
        if lp != rp { return lp < rp }
        if (lhs.transport == "wired") != (rhs.transport == "wired") {
            return lhs.transport == "wired"
        }
        return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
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

        // 1. 一次读取 Info.plist，同时提取系统最低版本与设备族，避免主流程重复解码。
        let infoPlistURL = appDir.appendingPathComponent("Info.plist")
        if let infoData = try? Data(contentsOf: infoPlistURL),
           let infoDict = try? PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any] {
            policy.minimumOSVersion = (infoDict["MinimumOSVersion"] as? String) ?? ""
            if let families = infoDict["UIDeviceFamily"] as? [Any] {
                policy.supportedDeviceFamilies = Set(
                    families.compactMap { value in
                        if let number = value as? NSNumber { return number.intValue }
                        if let intValue = value as? Int { return intValue }
                        return nil
                    }
                )
            }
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
        if device.effectiveConnectionState == .usbNeedsTrust {
            return DeviceInstallEligibility(
                canInstall: false,
                badgeText: "待信任配对",
                blockingReason: "已检测到 USB 接入，请解锁手机并点按「信任此电脑」（或在真机工作台点击「发起配对」）后重试。"
            )
        }
        if device.effectiveConnectionState == .legacyUSBConnected {
            return DeviceInstallEligibility(
                canInstall: false,
                badgeText: "需 Xcode 装包",
                blockingReason: "Apple 官方 devicectl 命令行工具仅支持 iOS 17+ 真机直接装包；当前老机型可在此复制 UDID 与核验白名单，请通过 Xcode「Devices and Simulators」安装 IPA。",
                allowCopyUDID: true
            )
        }
        if !device.supportsCoreDeviceCommands {
            let locked = device.effectiveConnectionState == .usbLocked
            return DeviceInstallEligibility(
                canInstall: false,
                badgeText: locked ? "等待解锁" : "状态待确认",
                blockingReason: locked ? "请解锁手机后重新检测。" : "请保持 USB 连接并重新检测管理通道。"
            )
        }
        if let deviceFamilyCode = device.resolvedHandheldFamily.installFamilyCode,
           let policy,
           !policy.supportedDeviceFamilies.isEmpty,
           !policy.supportedDeviceFamilies.contains(deviceFamilyCode) {
            return DeviceInstallEligibility(
                canInstall: false,
                badgeText: "设备类型不匹配",
                blockingReason: "该 IPA 支持 \(supportedDeviceFamilyNames(policy.supportedDeviceFamilies))，当前设备为 \(device.resolvedHandheldFamily.displayName)，请使用包含当前设备族的描述文件重新打包。"
            )
        }
        if device.developerModeDisabled {
            return DeviceInstallEligibility(
                canInstall: false,
                badgeText: "未开开发者模式",
                blockingReason: "请在 \(device.resolvedHandheldFamily.displayName)「设置 -> 隐私与安全性 -> 开发者模式」中开启并重启后安装，否则点击图标无法启动。"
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

    private static func supportedDeviceFamilyNames(_ codes: Set<Int>) -> String {
        let names = codes.sorted().map { code -> String in
            switch code {
            case 1: return "iPhone / iPod touch"
            case 2: return "iPad"
            default: return "设备族 \(code)"
            }
        }
        return names.joined(separator: "、")
    }

    /// 为多机批量安装一次性计算每台设备的签名、UDID、系统版本与能力准入结果。
    static func makeBatchInstallDecisions(
        devices: [ConnectedIOSDevice],
        policy: IPAInstallPolicy?
    ) -> [BatchInstallDecision] {
        devices.map { device in
            BatchInstallDecision(
                device: device,
                eligibility: evaluateEligibility(
                    device: device,
                    policy: policy,
                    fallbackIsAppStore: policy?.isAppStoreBuild ?? false
                )
            )
        }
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

    /// 通过 xcrun devicectl 将指定 .ipa 安装到已连接的 iOS 真机。
    ///
    /// 即使 UI 或批量预检遗漏，服务层也会重新执行 IPA 准入判定，避免设备族、UDID、系统版本不匹配时
    /// 直接把文件交给 CoreDevice 后才失败。批量路径可传入已解析策略，避免每台设备重复解包。
    static func installIPA(
        ipaPath: String,
        to device: ConnectedIOSDevice,
        policy precomputedPolicy: IPAInstallPolicy? = nil
    ) async -> (succeeded: Bool, message: String) {
        guard FileManager.default.fileExists(atPath: ipaPath) else {
            return (false, "找不到 IPA 文件：\(ipaPath)")
        }

        let policy: IPAInstallPolicy?
        if let precomputedPolicy {
            policy = precomputedPolicy
        } else {
            policy = await readInstallPolicy(forIPAAt: ipaPath)
        }
        let eligibility = evaluateEligibility(
            device: device,
            policy: policy,
            fallbackIsAppStore: policy?.isAppStoreBuild ?? false
        )
        guard eligibility.canInstall else {
            return (false, eligibility.blockingReason ?? eligibility.badgeText)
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
            return "设备「\(device.name)」尚未开启开发者模式，请在 \(device.resolvedHandheldFamily.displayName)「设置 -> 隐私与安全性 -> 开发者模式」中开启并重启后重试。"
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
