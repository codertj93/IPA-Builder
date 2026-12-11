import Foundation
import Observation

nonisolated enum DeviceConnectionEvent: Sendable {
    case connected(ConnectedIOSDevice)
    case disconnected(ConnectedIOSDevice)
}

/// 独立领域子 Store：物理真机协同中心运行态（严格纯内存，热拔出/退出即清态，绝不落盘，且与主侧边栏/背景层完全隔离渲染）
@Observable
final class DeviceHubStore {
    var devices: [ConnectedIOSDevice] = []
    var selectedDeviceID: String? = nil
    var isScanning: Bool = false
    var isWorkbenchVisible: Bool = false
    var hasCompletedInitialScan: Bool = false
    var lastDisconnectedDeviceName: String? = nil
    var lastDisconnectedAt: Date? = nil

    // 活跃设备明细（仅在打开真机协同面板或手动刷新时按需拉取）
    var isDeviceLocked: Bool? = nil
    var installedApps: [DeviceInstalledApp] = []
    var installedProfiles: [DeviceProvisioningProfileItem] = []
    var crashLogFiles: [DeviceCrashLogItem] = []
    var isLoadingDeviceDetails: Bool = false
    var lastDetailsSyncedAt: Date? = nil

    // 会话截图画廊与本次装机流水（纯内存态）
    var capturedScreenshots: [DeviceScreenshotItem] = []
    var sessionInstallLogs: [DeviceInstallLogEntry] = []
    var statusMessage: String? = nil

    var lastCapturedScreenshotPath: String? {
        capturedScreenshots.first?.filePath
    }

    // 多机并发装机实时进度：[deviceID: statusText]
    var batchInstallStatuses: [String: String] = [:]
    var isBatchInstalling: Bool = false

    @ObservationIgnored private var inFlightScanTask: Task<Void, Never>? = nil
    @ObservationIgnored private var lastScanAt: Date = .distantPast
    @ObservationIgnored private var usbMonitor: USBDeviceHotPlugMonitor? = nil
    @ObservationIgnored private var followUpScanTask: Task<Void, Never>? = nil
    @ObservationIgnored private var detailLoadTask: Task<Void, Never>? = nil
    @ObservationIgnored private var detailLoadGeneration: UInt64 = 0
    @ObservationIgnored var onDeviceConnectionEvent: (@MainActor (DeviceConnectionEvent) -> Void)? = nil

    var availableDevices: [ConnectedIOSDevice] {
        devices.filter(\.isAvailableNow)
    }

    var primaryDevice: ConnectedIOSDevice? {
        if let sel = selectedDeviceID, let found = devices.first(where: { $0.id == sel }) {
            return found
        }
        return availableDevices.first ?? devices.first
    }

    /// 启动底层 IOKit Apple USB 热插拔实时监听（0% 空闲 CPU，插拔/切换 iPhone 毫秒级感知）
    func startHotPlugMonitoring() {
        guard usbMonitor == nil else { return }
        let monitor = USBDeviceHotPlugMonitor { [weak self] attached in
            Task { @MainActor [weak self] in
                self?.handleUSBHotPlugEvent(attached: attached)
            }
        }
        monitor.start()
        usbMonitor = monitor
    }

    func stopHotPlugMonitoring() {
        usbMonitor?.stop()
        usbMonitor = nil
        followUpScanTask?.cancel()
        followUpScanTask = nil
    }

    /// 硬件 USB 插拔事件驱动回调（0% 闲置 CPU、无后台定时轮询、无按钮闪烁）：
    /// - 280ms 硬件接口枚举防抖，合并 iPhone 插拔瞬间的多次 IOKit 突发回调；
    /// - 插入时：静默探测 + CoreDevice 隧道握手 2.2s 后补检一次；
    /// - 拔出时：单次静默探测立即同步离线状态，绝不反复轮询。
    func handleUSBHotPlugEvent(attached: Bool) {
        followUpScanTask?.cancel()
        followUpScanTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 280_000_000)
            if Task.isCancelled { return }
            await self.refreshDevices(force: true, silent: true)
            if attached {
                try? await Task.sleep(nanoseconds: 2_200_000_000)
                if Task.isCancelled { return }
                await self.refreshDevices(force: true, silent: true)
            }
        }
    }

    /// 切换当前选中的在线物理真机（多设备场景一键秒切，自动刷新目标设备详情）
    func selectDevice(_ deviceID: String) {
        guard selectedDeviceID != deviceID else { return }
        clearTransientDeviceDetails()
        selectedDeviceID = deviceID
        if isWorkbenchVisible {
            Task { await loadDetailsForSelectedDevice() }
        }
    }

    /// 事件驱动 + 单飞锁探测物理真机，并精确 diff 上下线/切换事件
    /// - Parameter silent: true 时仅静默更新数据，不翻转 `isScanning`，避免后台热插拔触发按钮闪烁
    func refreshDevices(force: Bool = false, silent: Bool = false) async {
        if !force && Date().timeIntervalSince(lastScanAt) < 2.0 && hasCompletedInitialScan {
            return
        }
        if let existing = inFlightScanTask {
            await existing.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            if !silent {
                self.isScanning = true
            }
            defer {
                if !silent {
                    self.isScanning = false
                }
                self.inFlightScanTask = nil
                self.lastScanAt = Date()
                self.hasCompletedInitialScan = true
            }

            let prevAvailableByID = Dictionary(uniqueKeysWithValues: self.availableDevices.map { ($0.id, $0) })
            let prevSelectedID = self.selectedDeviceID
            let list = await DeviceInstallService.listConnectedDevices()
            let newAvailableByID = Dictionary(uniqueKeysWithValues: list.filter(\.isAvailableNow).map { ($0.id, $0) })

            let newlyConnected = newAvailableByID.values.filter { prevAvailableByID[$0.id] == nil }
            let newlyDisconnected = prevAvailableByID.values.filter { newAvailableByID[$0.id] == nil }

            self.devices = list

            // 1. 若有真机断开连接，立刻清缓存态并记录显眼的断开状态
            if let lost = newlyDisconnected.first {
                self.lastDisconnectedDeviceName = lost.name
                self.lastDisconnectedAt = Date()
                if prevSelectedID == lost.id || newAvailableByID.isEmpty {
                    self.clearTransientDeviceDetails()
                }
                if self.hasCompletedInitialScan {
                    self.onDeviceConnectionEvent?(.disconnected(lost))
                }
            }

            // 2. 若有新真机上线或切换设备，自动选中最新在线真机并清除断开警示
            if let joined = newlyConnected.first {
                self.lastDisconnectedDeviceName = nil
                self.lastDisconnectedAt = nil
                let currentSelectionOnline = prevSelectedID.flatMap { newAvailableByID[$0] } != nil
                if !currentSelectionOnline || prevSelectedID == nil {
                    self.clearTransientDeviceDetails()
                    self.selectedDeviceID = joined.id
                }
                if self.hasCompletedInitialScan {
                    self.onDeviceConnectionEvent?(.connected(joined))
                }
                if self.isWorkbenchVisible {
                    Task { await self.loadDetailsForSelectedDevice() }
                }
            } else {
                // 保持选中的设备有效：若当前选中的已离线但还有其他在线真机，自动切到在线真机
                let selectedStillExists = self.selectedDeviceID.map { id in list.contains(where: { $0.id == id }) } ?? false
                let selectedStillOnline = self.selectedDeviceID.flatMap { newAvailableByID[$0] } != nil
                if !selectedStillOnline, let anyOnline = list.first(where: \.isAvailableNow) {
                    self.clearTransientDeviceDetails()
                    self.selectedDeviceID = anyOnline.id
                    if self.isWorkbenchVisible {
                        Task { await self.loadDetailsForSelectedDevice() }
                    }
                } else if !selectedStillExists {
                    self.selectedDeviceID = list.first(where: \.isAvailableNow)?.id ?? list.first?.id
                }
            }
        }
        inFlightScanTask = task
        await task.value
    }

    func clearTransientDeviceDetails() {
        detailLoadGeneration &+= 1
        detailLoadTask?.cancel()
        detailLoadTask = nil
        isLoadingDeviceDetails = false
        isDeviceLocked = nil
        installedApps = []
        installedProfiles = []
        crashLogFiles = []
        lastDetailsSyncedAt = nil
    }

    func cleanupTempMediaFiles() {
        for shot in capturedScreenshots {
            MediaCacheService.shared.invalidateDeviceScreenshot(atPath: shot.filePath)
            try? FileManager.default.removeItem(atPath: shot.filePath)
        }
        capturedScreenshots.removeAll()
    }

    func removeScreenshot(id: UUID) {
        if let idx = capturedScreenshots.firstIndex(where: { $0.id == id }) {
            let removed = capturedScreenshots.remove(at: idx)
            MediaCacheService.shared.invalidateDeviceScreenshot(atPath: removed.filePath)
            try? FileManager.default.removeItem(atPath: removed.filePath)
        }
    }

    func recordInstallAttempt(
        deviceName: String,
        ipaFileName: String,
        succeeded: Bool,
        message: String,
        durationSeconds: TimeInterval
    ) {
        let entry = DeviceInstallLogEntry(
            id: UUID(),
            timestamp: Date(),
            deviceName: deviceName,
            ipaFileName: ipaFileName,
            succeeded: succeeded,
            message: message,
            durationSeconds: durationSeconds
        )
        sessionInstallLogs.insert(entry, at: 0)
        if sessionInstallLogs.count > 15 {
            sessionInstallLogs.removeLast()
        }
    }

    // MARK: - Device Detail & Action Pipelines

    func loadDetailsForSelectedDevice() async {
        guard let device = primaryDevice, device.isAvailableNow else { return }
        detailLoadGeneration &+= 1
        let generation = detailLoadGeneration
        let targetDeviceID = device.id
        detailLoadTask?.cancel()

        isLoadingDeviceDetails = true
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            async let lockedTask = DeviceHubService.checkLockState(device: device)
            async let appsTask = DeviceHubService.listInstalledApps(device: device)
            async let profilesTask = DeviceHubService.listProvisioningProfiles(device: device)
            async let crashesTask = DeviceHubService.listCrashLogs(device: device)

            let locked = await lockedTask
            let apps = await appsTask
            let profiles = await profilesTask
            let crashes = await crashesTask

            // 代际 + 目标真机在线校验：彻底防止多机快切或中途拔线时旧任务结果反写污染当前视图
            guard !Task.isCancelled,
                  self.detailLoadGeneration == generation,
                  self.primaryDevice?.id == targetDeviceID,
                  self.primaryDevice?.isAvailableNow == true else {
                if self.detailLoadGeneration == generation {
                    self.isLoadingDeviceDetails = false
                }
                return
            }

            self.isDeviceLocked = locked
            self.installedApps = apps
            self.installedProfiles = profiles
            self.crashLogFiles = crashes
            self.lastDetailsSyncedAt = Date()
            self.isLoadingDeviceDetails = false
        }
        detailLoadTask = task
        await task.value
    }

    func captureScreenshot() async -> (Bool, String) {
        guard let device = primaryDevice, device.isAvailableNow else {
            return (false, "未找到可用真机")
        }
        let res = await DeviceHubService.captureScreenshot(device: device)
        if res.succeeded, let path = res.filePath {
            let item = DeviceScreenshotItem(
                id: UUID(),
                filePath: path,
                deviceName: device.name,
                capturedAt: Date()
            )
            capturedScreenshots.insert(item, at: 0)
            if capturedScreenshots.count > 12 {
                let dropped = capturedScreenshots.removeLast()
                MediaCacheService.shared.invalidateDeviceScreenshot(atPath: dropped.filePath)
                try? FileManager.default.removeItem(atPath: dropped.filePath)
            }
            statusMessage = res.message
        } else {
            statusMessage = res.message
        }
        return (res.succeeded, res.message)
    }

    func batchInstall(ipaPath: String, to devices: [ConnectedIOSDevice]) async -> [BatchInstallDeviceOutcome] {
        guard !devices.isEmpty else { return [] }
        isBatchInstalling = true
        batchInstallStatuses = Dictionary(uniqueKeysWithValues: devices.map { ($0.id, "排队中...") })
        defer { isBatchInstalling = false }

        return await DeviceHubService.batchInstallIPA(ipaPath: ipaPath, to: devices) { [weak self] deviceID, status in
            Task { @MainActor [weak self] in
                self?.batchInstallStatuses[deviceID] = status
            }
        }
    }
}

/// 真机已安装应用摘要（纯内存，聚焦开发测试态与当前关联工程）
nonisolated struct DeviceInstalledApp: Identifiable, Sendable, Hashable {
    var id: String { bundleIdentifier }
    var bundleIdentifier: String
    var name: String
    var version: String
    var buildNumber: String
    var isDeveloperApp: Bool
    var isRemovable: Bool
}

/// 真机已安装描述文件条目
nonisolated struct DeviceProvisioningProfileItem: Identifiable, Sendable, Hashable {
    var id: String { uuid }
    var uuid: String
    var name: String
    var teamName: String
    var expirationDate: Date?

    var isExpired: Bool {
        guard let exp = expirationDate else { return false }
        return exp < Date()
    }
}

/// 真机系统崩溃日志条目（.ips）
nonisolated struct DeviceCrashLogItem: Identifiable, Sendable, Hashable {
    var id: String { remotePath }
    var fileName: String
    var remotePath: String
    var sizeBytes: Int64
    var modifiedAt: Date?
}

/// 本次会话真机截屏条目（支持点击直接大图预览、系统预览打开与另存）
nonisolated struct DeviceScreenshotItem: Identifiable, Sendable, Equatable {
    var id: UUID
    var filePath: String
    var deviceName: String
    var capturedAt: Date
}

/// 本次会话真机装机流水记录（纯内存，重启自动清空）
nonisolated struct DeviceInstallLogEntry: Identifiable, Sendable, Equatable {
    var id: UUID
    var timestamp: Date
    var deviceName: String
    var ipaFileName: String
    var succeeded: Bool
    var message: String
    var durationSeconds: TimeInterval
}
