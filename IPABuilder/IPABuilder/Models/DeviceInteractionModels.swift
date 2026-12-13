import Foundation

/// 真机危险操作的稳定目标快照。
///
/// 确认弹窗展示期间，USB 热插拔可能改变当前选中设备；因此执行阶段必须按创建操作时的设备 ID 重新解析目标，
/// 不能再次读取 `primaryDevice`，否则可能把卸载或重启发送到另一台真机。
nonisolated struct DeviceActionScope: Identifiable, Sendable, Equatable {
    var id: String { deviceID }

    let deviceID: String
    let deviceName: String

    init(device: ConnectedIOSDevice) {
        self.deviceID = device.id
        self.deviceName = device.name
    }

    /// 从最新设备列表中重新解析原目标；设备已断开或不再支持 CoreDevice 时返回 `nil`。
    func resolve(in devices: [ConnectedIOSDevice]) -> ConnectedIOSDevice? {
        devices.first {
            $0.id == deviceID
                && $0.isAvailableNow
                && $0.supportsCoreDeviceCommands
        }
    }
}

/// 待用户确认的真机破坏性操作。
nonisolated struct PendingDeviceAction: Identifiable, Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        case uninstallApplication(name: String, bundleID: String)
        case reboot
    }

    let id: UUID
    let scope: DeviceActionScope
    let kind: Kind

    init(scope: DeviceActionScope, kind: Kind) {
        self.id = UUID()
        self.scope = scope
        self.kind = kind
    }

    var title: String {
        switch kind {
        case .uninstallApplication:
            return "确认卸载真机应用？"
        case .reboot:
            return "确认重启真机？"
        }
    }

    var confirmTitle: String {
        switch kind {
        case .uninstallApplication:
            return "确认卸载"
        case .reboot:
            return "确认重启"
        }
    }

    var message: String {
        switch kind {
        case let .uninstallApplication(appName, bundleID):
            return "即将从「\(scope.deviceName)」卸载「\(appName)」（\(bundleID)），应用本地数据也会一并清除，请确认无误。"
        case .reboot:
            return "将向「\(scope.deviceName)」发送重启指令，设备重启期间连接会暂时断开。"
        }
    }
}

/// 描述文件删除请求在确认前固定设备与文件集合，避免确认时读取到已经切换的设备或刷新的列表。
nonisolated struct PendingProfileRemovalRequest: Identifiable, Sendable, Equatable {
    let id: UUID
    let scope: DeviceActionScope
    let profiles: [DeviceProvisioningProfileItem]

    init(scope: DeviceActionScope, profiles: [DeviceProvisioningProfileItem]) {
        self.id = UUID()
        self.scope = scope
        self.profiles = profiles
    }

    var title: String {
        profiles.count == 1 ? "确认移除描述文件？" : "确认清理过期描述文件？"
    }

    var confirmTitle: String {
        profiles.count == 1 ? "确认移除" : "清理 \(profiles.count) 个文件"
    }
}

/// 描述文件批量删除结果。
///
/// 只要存在失败项，就不能显示绿色成功态；用户需要看到实际移除数量，而不是“命令已执行”的假成功。
nonisolated struct DeviceProfileRemovalSummary: Sendable, Equatable {
    let requestedCount: Int
    let removedCount: Int

    var failedCount: Int {
        max(0, requestedCount - removedCount)
    }

    var succeeded: Bool {
        requestedCount > 0 && failedCount == 0
    }

    var message: String {
        switch (removedCount, failedCount) {
        case (_, 0):
            return "已从真机清理 \(removedCount) 个描述文件"
        case (0, _):
            return "描述文件清理失败（共 \(requestedCount) 个）"
        default:
            return "已清理 \(removedCount) 个描述文件，\(failedCount) 个失败"
        }
    }
}

/// 沙盒目录异步加载的代际门禁。
///
/// 用户快速切换目录时，旧请求可能晚于新请求返回；只有最新目录且最新代际的响应才能写回界面。
nonisolated struct DeviceSandboxDirectoryLoadGuard: Sendable, Equatable {
    struct Request: Sendable, Equatable {
        let generation: UInt64
        let directory: String
    }

    private(set) var activeGeneration: UInt64 = 0
    private(set) var activeDirectory: String = ""

    mutating func begin(directory: String) -> Request {
        activeGeneration &+= 1
        activeDirectory = directory
        return Request(generation: activeGeneration, directory: directory)
    }

    func shouldApply(_ request: Request) -> Bool {
        request.generation == activeGeneration && request.directory == activeDirectory
    }
}

/// 沙盒快速预览创建的临时文件集合，在弹窗关闭时统一回收。
nonisolated struct DeviceSandboxPreviewFiles: Sendable {
    private var directories: [URL] = []

    mutating func createDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ipabuilder-sandbox-preview-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        directories.append(directory)
        return directory
    }

    mutating func cleanup() {
        for directory in directories {
            try? FileManager.default.removeItem(at: directory)
        }
        directories.removeAll(keepingCapacity: false)
    }
}
