import Foundation
import AppKit
import ImageIO
import Observation

nonisolated enum DeviceConnectionEvent: Sendable {
    case connected(ConnectedIOSDevice)
    case disconnected(ConnectedIOSDevice)
}

typealias DeviceDiscoveryProvider = @Sendable () async -> [ConnectedIOSDevice]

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

    // 按设备 ID 彻底隔离的真机明细缓存（多台真机同时连接时，秒切零串数、零重复全量拉取、单机拔出仅清该机）
    var detailsByDeviceID: [String: DeviceDetailSnapshot] = [:]
    var loadingDeviceIDs: Set<String> = []
    var fetchedAppIconsRevision: Int = 0

    private var activeSnapshotKey: String {
        primaryDevice?.id ?? selectedDeviceID ?? "__default__"
    }

    var isDeviceLocked: Bool? {
        get { detailsByDeviceID[activeSnapshotKey]?.isDeviceLocked }
        set {
            var snap = detailsByDeviceID[activeSnapshotKey] ?? DeviceDetailSnapshot()
            snap.isDeviceLocked = newValue
            detailsByDeviceID[activeSnapshotKey] = snap
        }
    }

    var installedApps: [DeviceInstalledApp] {
        get { detailsByDeviceID[activeSnapshotKey]?.installedApps ?? [] }
        set {
            var snap = detailsByDeviceID[activeSnapshotKey] ?? DeviceDetailSnapshot()
            snap.installedApps = newValue
            detailsByDeviceID[activeSnapshotKey] = snap
        }
    }

    var installedProfiles: [DeviceProvisioningProfileItem] {
        get { detailsByDeviceID[activeSnapshotKey]?.installedProfiles ?? [] }
        set {
            var snap = detailsByDeviceID[activeSnapshotKey] ?? DeviceDetailSnapshot()
            snap.installedProfiles = newValue
            detailsByDeviceID[activeSnapshotKey] = snap
        }
    }

    var crashLogFiles: [DeviceCrashLogItem] {
        get { detailsByDeviceID[activeSnapshotKey]?.crashLogFiles ?? [] }
        set {
            var snap = detailsByDeviceID[activeSnapshotKey] ?? DeviceDetailSnapshot()
            snap.crashLogFiles = newValue
            detailsByDeviceID[activeSnapshotKey] = snap
        }
    }

    var runningProcesses: [DeviceRunningProcess] {
        get { detailsByDeviceID[activeSnapshotKey]?.runningProcesses ?? [] }
        set {
            var snap = detailsByDeviceID[activeSnapshotKey] ?? DeviceDetailSnapshot()
            snap.runningProcesses = newValue
            detailsByDeviceID[activeSnapshotKey] = snap
        }
    }

    var lastDetailsSyncedAt: Date? {
        get { detailsByDeviceID[activeSnapshotKey]?.lastSyncedAt }
        set {
            var snap = detailsByDeviceID[activeSnapshotKey] ?? DeviceDetailSnapshot()
            snap.lastSyncedAt = newValue
            detailsByDeviceID[activeSnapshotKey] = snap
        }
    }

    /// 当前设备最近一次应用清单读取结果，用于区分“确实没有应用”和“CoreDevice 查询失败”。
    var appInventoryDiagnostic: DeviceAppInventoryDiagnostic? {
        detailsByDeviceID[activeSnapshotKey]?.appInventoryDiagnostic
    }

    var isLoadingDeviceDetails: Bool {
        get { loadingDeviceIDs.contains(activeSnapshotKey) }
        set {
            if newValue { loadingDeviceIDs.insert(activeSnapshotKey) }
            else { loadingDeviceIDs.remove(activeSnapshotKey) }
        }
    }

    // 会话截图画廊与本次装机流水（纯内存态）
    var capturedScreenshots: [DeviceScreenshotItem] = []
    var sessionInstallLogs: [DeviceInstallLogEntry] = []
    var statusMessage: String? = nil
    /// 由真机领域 Store 持有的实况会话，避免切换主界面或工作台 Tab 时丢失用户已开启的状态。
    var livePreview = DeviceLivePreviewStore()

    var lastCapturedScreenshotPath: String? {
        primaryDevice.flatMap { latestScreenshot(forDeviceID: $0.id)?.filePath }
    }

    // 多机并发装机实时进度：[deviceID: statusText]
    var batchInstallStatuses: [String: String] = [:]
    var isBatchInstalling: Bool = false

    @ObservationIgnored private var inFlightScanTask: Task<Void, Never>? = nil
    @ObservationIgnored private var usbGeneration: UInt64 = 0
    @ObservationIgnored private var pendingForceRescan: Bool = false
    @ObservationIgnored private var lastScanAt: Date = .distantPast
    @ObservationIgnored private var usbMonitor: USBDeviceHotPlugMonitor? = nil
    @ObservationIgnored private var followUpScanTask: Task<Void, Never>? = nil
    @ObservationIgnored private var detailLoadTasksByDeviceID: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var detailGenerationsByDeviceID: [String: UInt64] = [:]
    @ObservationIgnored private var inFlightIconBundleIDs: Set<String> = []
    @ObservationIgnored private var failedIconBundleIDsByDeviceID: [String: Set<String>] = [:]
    @ObservationIgnored var onDeviceConnectionEvent: (@MainActor (DeviceConnectionEvent) -> Void)? = nil
    @ObservationIgnored private let deviceDiscovery: DeviceDiscoveryProvider

    init(
        deviceDiscovery: @escaping DeviceDiscoveryProvider = {
            await DeviceInstallService.listConnectedDevices()
        }
    ) {
        self.deviceDiscovery = deviceDiscovery
    }

    /// 全部物理在线或已接入真机（含 iOS 17+ CoreDevice 就绪、USB 待信任新机、iOS ≤ 16 传统 USB 接入）
    var availableDevices: [ConnectedIOSDevice] {
        devices.filter(\.isAvailableNow)
    }

    /// 具备完整 CoreDevice 命令行能力（直装 IPA / 应用管理 / 沙盒 / 截屏 / 崩溃日志）的在线真机
    var coreDeviceReadyDevices: [ConnectedIOSDevice] {
        availableDevices.filter(\.supportsCoreDeviceCommands)
    }

    /// 返回指定真机的截屏，按拍摄时间倒序，避免多机并排时展示到另一台设备的画面。
    func screenshots(forDeviceID deviceID: String) -> [DeviceScreenshotItem] {
        capturedScreenshots
            .filter { $0.deviceID == deviceID }
            .sorted { $0.capturedAt > $1.capturedAt }
    }

    /// 返回指定真机最近一张截屏，供机身预览和截屏完成后的选中状态使用。
    func latestScreenshot(forDeviceID deviceID: String) -> DeviceScreenshotItem? {
        capturedScreenshots.lazy.filter { $0.deviceID == deviceID }.max { $0.capturedAt < $1.capturedAt }
    }

    var primaryDevice: ConnectedIOSDevice? {
        if let sel = selectedDeviceID,
           let found = devices.first(where: { $0.isAvailableNow && $0.id == sel }) {
            return found
        }
        return devices.first(where: \.isAvailableNow)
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
        usbGeneration &+= 1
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

    /// 切换当前选中的在线物理真机（多设备场景 0ms 瞬切，独立缓存零串数，仅在无缓存或超过 20s 时静默刷新）
    func selectDevice(_ deviceID: String) {
        guard selectedDeviceID != deviceID else { return }
        guard availableDevices.contains(where: { $0.id == deviceID }) else { return }
        selectedDeviceID = deviceID
        livePreview.switchDeviceIfRequested(
            to: primaryDevice,
            available: availableDevices,
            userInitiated: true
        )
        if isWorkbenchVisible {
            let cached = detailsByDeviceID[deviceID]
            let isStale = cached?.lastSyncedAt.map { Date().timeIntervalSince($0) > 20 } ?? true
            if isStale {
                Task { await loadDetails(for: deviceID, force: false) }
            }
        }
    }

    /// 事件驱动 + 单飞锁 + 防吞刷新重扫探测物理真机，并精确 diff 上下线/切换事件
    /// - Parameter silent: true 时仅静默更新数据，不翻转 `isScanning`，避免后台热插拔触发按钮闪烁
    /// - Parameter minInterval: 非强制刷新时的最短防抖间隔（默认 2.0s；窗口切回可传入 15.0s）
    func refreshDevices(force: Bool = false, silent: Bool = false, minInterval: TimeInterval = 2.0) async {
        if !force && Date().timeIntervalSince(lastScanAt) < minInterval && hasCompletedInitialScan {
            return
        }
        if let existing = inFlightScanTask {
            // 关键修复：若正在扫描旧状态期间触发了手动刷新或 USB 换机热插拔，绝不吞掉本次强制请求，等旧任务结束后立刻补扫一次
            if force {
                pendingForceRescan = true
            }
            await existing.value
            if pendingForceRescan {
                pendingForceRescan = false
                await refreshDevices(force: true, silent: silent, minInterval: 0)
            }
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

            let generation = self.usbGeneration
            let discovered = await self.deviceDiscovery()
            // 枚举期间可能换机或切换选择，旧拓扑的结果不能回写。
            guard generation == self.usbGeneration else { return }
            let list = DeviceInstallService.canonicalizeDiscoveredDevices(discovered)
            if list == self.devices, let selected = self.selectedDeviceID,
               list.contains(where: { $0.id == selected && $0.isAvailableNow }) {
                return
            }
            let prevAvailableByID = Dictionary(
                self.availableDevices.map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let prevAvailableByKey = Dictionary(
                self.availableDevices.map { ($0.physicalIdentityKey, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let prevSelectedID = self.selectedDeviceID
            let previousSelection = prevSelectedID.flatMap { prevAvailableByID[$0] }
            let newAvailableByID = Dictionary(
                list.filter(\.isAvailableNow).map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let newAvailableByKey = Dictionary(
                list.filter(\.isAvailableNow).map { ($0.physicalIdentityKey, $0) },
                uniquingKeysWith: { first, _ in first }
            )

            let newlyConnected = list.filter {
                $0.isAvailableNow && prevAvailableByKey[$0.physicalIdentityKey] == nil
            }
            let newlyDisconnected = prevAvailableByKey.values.filter {
                newAvailableByKey[$0.physicalIdentityKey] == nil
            }

            if self.devices != list { self.devices = list }

            // 1. CoreDevice 句柄变化时先迁移同一物理设备的缓存，避免一次普通重连被误判为新设备。
            for previous in prevAvailableByKey.values {
                guard let current = newAvailableByKey[previous.physicalIdentityKey],
                      current.id != previous.id else { continue }
                self.migrateTransientDeviceDetails(from: previous.id, to: current.id)
            }

            // 2. 仅清理已断开设备的专属缓存，绝不波及其他仍在线的真机
            for lost in newlyDisconnected {
                self.clearTransientDeviceDetails(for: lost.id)
            }
            if let lost = newlyDisconnected.first {
                self.lastDisconnectedDeviceName = lost.name
                self.lastDisconnectedAt = Date()
                if self.hasCompletedInitialScan {
                    self.onDeviceConnectionEvent?(.disconnected(lost))
                }
            }

            // 3. 选择始终保持有效：优先精确句柄，其次按硬件 UDID 迁移，最后才降级到新的在线设备。
            let exactSelection = self.selectedDeviceID.flatMap { newAvailableByID[$0] }
            let identitySelection = previousSelection.flatMap {
                newAvailableByKey[$0.physicalIdentityKey]
            }
            if let retained = exactSelection ?? identitySelection {
                self.selectedDeviceID = retained.id
            } else if let joined = newlyConnected.first ?? list.first(where: \.isAvailableNow) {
                self.selectedDeviceID = joined.id
            } else if let firstKnown = list.first {
                self.selectedDeviceID = firstKnown.id
            } else {
                self.selectedDeviceID = nil
            }

            // 设备拔出或 CoreDevice 句柄变化时由统一 Store 迁移/释放实况，避免后台采集会话指向旧设备。
            self.livePreview.switchDeviceIfRequested(
                to: self.primaryDevice,
                available: self.availableDevices
            )

            if !newlyConnected.isEmpty {
                self.lastDisconnectedDeviceName = nil
                self.lastDisconnectedAt = nil
                if self.hasCompletedInitialScan {
                    for joined in newlyConnected {
                        self.onDeviceConnectionEvent?(.connected(joined))
                    }
                }
                if self.isWorkbenchVisible {
                    for dev in newlyConnected where dev.supportsCoreDeviceCommands && dev.id == self.selectedDeviceID {
                        Task { await self.loadDetails(for: dev.id, force: false) }
                    }
                }
            } else if let currentID = self.selectedDeviceID,
                      let previousDevice = newAvailableByID[currentID],
                      let previousRecord = prevAvailableByID[currentID],
                      !previousRecord.supportsCoreDeviceCommands,
                      previousDevice.supportsCoreDeviceCommands,
                      self.isWorkbenchVisible {
                // 设备刚从「待信任」升级为「CoreDevice 就绪」，立刻拉取详情
                Task { await self.loadDetails(for: currentID, force: true) }
            }
        }
        inFlightScanTask = task
        await task.value
    }

    func clearTransientDeviceDetails(for deviceID: String? = nil) {
        if let deviceID {
            detailGenerationsByDeviceID[deviceID, default: 0] &+= 1
            detailLoadTasksByDeviceID[deviceID]?.cancel()
            detailLoadTasksByDeviceID.removeValue(forKey: deviceID)
            loadingDeviceIDs.remove(deviceID)
            detailsByDeviceID.removeValue(forKey: deviceID)
            failedIconBundleIDsByDeviceID.removeValue(forKey: deviceID)
        } else {
            for id in detailLoadTasksByDeviceID.keys {
                detailGenerationsByDeviceID[id, default: 0] &+= 1
                detailLoadTasksByDeviceID[id]?.cancel()
            }
            detailLoadTasksByDeviceID.removeAll()
            loadingDeviceIDs.removeAll()
            detailsByDeviceID.removeAll()
            inFlightIconBundleIDs.removeAll()
            failedIconBundleIDsByDeviceID.removeAll()
        }
    }

    private func migrateTransientDeviceDetails(from previousID: String, to currentID: String) {
        guard previousID != currentID else { return }
        detailGenerationsByDeviceID[previousID, default: 0] &+= 1
        detailLoadTasksByDeviceID[previousID]?.cancel()
        detailLoadTasksByDeviceID.removeValue(forKey: previousID)
        // 旧句柄加载任务已取消，必须清理旧 loading 态而非迁移到新句柄，否则新句柄会永久停留在加载中。
        loadingDeviceIDs.remove(previousID)
        if let failed = failedIconBundleIDsByDeviceID.removeValue(forKey: previousID) {
            failedIconBundleIDsByDeviceID[currentID] = failed
        }

        if let snapshot = detailsByDeviceID.removeValue(forKey: previousID) {
            detailsByDeviceID[currentID] = snapshot
        }
    }

    func cleanupTempMediaFiles() {
        for shot in capturedScreenshots {
            MediaCacheService.shared.invalidateDeviceScreenshot(atPath: shot.filePath)
            try? FileManager.default.removeItem(atPath: shot.filePath)
        }
        capturedScreenshots.removeAll()
    }

    /// 仅清理指定真机的截屏，多机切换时不会误删其他设备的联调证据。
    func clearScreenshots(forDeviceID deviceID: String) {
        let removed = capturedScreenshots.filter { $0.deviceID == deviceID }
        for shot in removed {
            MediaCacheService.shared.invalidateDeviceScreenshot(atPath: shot.filePath)
            try? FileManager.default.removeItem(atPath: shot.filePath)
        }
        capturedScreenshots.removeAll { $0.deviceID == deviceID }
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

    func loadDetailsForSelectedDevice(force: Bool = true) async {
        guard let device = primaryDevice else { return }
        await loadDetails(for: device.id, force: force)
    }

    /// 按设备 ID 独立拉取并写入专属快照（支持多台真机互不干扰并发加载，严格防串数）
    func loadDetails(for targetDeviceID: String, force: Bool = true) async {
        guard let device = devices.first(where: { $0.id == targetDeviceID }),
              device.supportsCoreDeviceCommands else {
            return
        }
        if !force, loadingDeviceIDs.contains(targetDeviceID), let current = detailLoadTasksByDeviceID[targetDeviceID] {
            await current.value
            return
        }
        if !force, let existing = detailsByDeviceID[targetDeviceID],
           let syncedAt = existing.lastSyncedAt,
           Date().timeIntervalSince(syncedAt) < 15 {
            return
        }

        if force {
            failedIconBundleIDsByDeviceID.removeValue(forKey: targetDeviceID)
        }
        detailGenerationsByDeviceID[targetDeviceID, default: 0] &+= 1
        let generation = detailGenerationsByDeviceID[targetDeviceID] ?? 1
        detailLoadTasksByDeviceID[targetDeviceID]?.cancel()

        loadingDeviceIDs.insert(targetDeviceID)
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            // 已配对的有线设备在发现阶段完成锁定核验，避免并行重复唤醒同一隧道。
            async let lockedTask = device.transport == "wired" && device.pairingState == "paired"
                ? false : DeviceHubService.checkLockState(device: device)
            async let appsTask = DeviceHubService.loadInstalledApps(device: device)
            async let profilesTask = DeviceHubService.listProvisioningProfiles(device: device)
            async let crashesTask = DeviceHubService.listCrashLogs(device: device)
            async let processesTask = DeviceHubService.listRunningProcesses(device: device)

            let locked = await lockedTask
            let appInventory = await appsTask
            let profiles = await profilesTask
            let crashes = await crashesTask
            let processes = await processesTask

            // 按设备代际校验：仅当该设备仍在线且未被新一轮刷新取代时，写入该设备专属快照
            guard !Task.isCancelled,
                  self.detailGenerationsByDeviceID[targetDeviceID] == generation,
                  self.devices.first(where: { $0.id == targetDeviceID })?.supportsCoreDeviceCommands == true else {
                if self.detailGenerationsByDeviceID[targetDeviceID] == generation {
                    self.loadingDeviceIDs.remove(targetDeviceID)
                }
                return
            }

            self.detailsByDeviceID[targetDeviceID] = DeviceDetailSnapshot(
                isDeviceLocked: locked,
                installedApps: appInventory.apps,
                installedProfiles: profiles,
                crashLogFiles: crashes,
                runningProcesses: processes,
                lastSyncedAt: Date(),
                appInventoryDiagnostic: appInventory.diagnostic
            )
            self.loadingDeviceIDs.remove(targetDeviceID)
        }
        detailLoadTasksByDeviceID[targetDeviceID] = task
        await task.value
        if detailGenerationsByDeviceID[targetDeviceID] == generation {
            detailLoadTasksByDeviceID.removeValue(forKey: targetDeviceID)
        }
    }

    /// 轻量刷新当前选中真机的运行态进程列表（兼容既有调用方）。
    func refreshRunningProcesses() async {
        guard let device = primaryDevice else { return }
        await refreshRunningProcesses(for: device.id)
    }

    /// 按设备 ID 刷新运行态进程，避免异步操作期间切换设备后把结果写到错误设备。
    func refreshRunningProcesses(for targetID: String) async {
        guard let device = devices.first(where: { $0.id == targetID }),
              device.supportsCoreDeviceCommands else {
            return
        }
        let generation = detailGenerationsByDeviceID[targetID]
        let processes = await DeviceHubService.listRunningProcesses(device: device)
        guard !Task.isCancelled, detailGenerationsByDeviceID[targetID] == generation,
              devices.contains(where: { $0.id == targetID && $0.physicalIdentityKey == device.physicalIdentityKey &&
                  $0.supportsCoreDeviceCommands }) else { return }
        var snap = detailsByDeviceID[targetID] ?? DeviceDetailSnapshot()
        snap.runningProcesses = processes
        detailsByDeviceID[targetID] = snap
    }

    /// 按需限流抓取可见行真机官方 App 图标（0 联网、0 隐私外泄、并发上限 2，绝不阻塞 120Hz 滚动）
    func requestOfficialAppIcons(for bundleIDs: [String], device: ConnectedIOSDevice) {
        guard device.supportsCoreDeviceCommands else { return }
        let targetDeviceID = device.id
        let failedForDevice = failedIconBundleIDsByDeviceID[targetDeviceID] ?? []
        let pending = bundleIDs.filter { bid in
            !bid.isEmpty
                && MediaCacheService.shared.cachedDeviceAppOfficialIcon(forBundleID: bid) == nil
                && !inFlightIconBundleIDs.contains(bid)
                && !failedForDevice.contains(bid)
        }
        guard !pending.isEmpty else { return }
        let batch = Array(pending.prefix(16))
        for bid in batch { inFlightIconBundleIDs.insert(bid) }
        let generation = detailGenerationsByDeviceID[targetDeviceID] ?? 0

        Task(priority: .utility) { [weak self] in
            var loadedCount = 0
            await withTaskGroup(of: (String, NSImage?).self) { group in
                var iter = batch.makeIterator()
                var active = 0
                while active < 2, let bid = iter.next() {
                    active += 1
                    group.addTask {
                        let img = await DeviceHubService.fetchOfficialAppIcon(bundleID: bid, device: device)
                        return (bid, img)
                    }
                }
                while let (bid, img) = await group.next() {
                    if let img {
                        MediaCacheService.shared.storeDeviceAppOfficialIcon(img, forBundleID: bid)
                        loadedCount += 1
                    } else {
                        await MainActor.run { [weak self] in
                            _ = self?.failedIconBundleIDsByDeviceID[targetDeviceID, default: []].insert(bid)
                        }
                    }
                    await MainActor.run { [weak self] in
                        _ = self?.inFlightIconBundleIDs.remove(bid)
                    }
                    if let nextBid = iter.next() {
                        group.addTask {
                            let img = await DeviceHubService.fetchOfficialAppIcon(bundleID: nextBid, device: device)
                            return (nextBid, img)
                        }
                    }
                }
            }
            guard loadedCount > 0 else { return }
            await MainActor.run { [weak self] in
                guard let self,
                      (self.detailGenerationsByDeviceID[targetDeviceID] ?? 0) == generation,
                      self.primaryDevice?.id == targetDeviceID else { return }
                self.fetchedAppIconsRevision &+= 1
            }
        }
    }

    /// 传统连接只能保存实况帧，不能把它标为系统原生截屏。
    /// - Parameter target: 用户点击时的设备，防止任务调度时切换目标。
    /// - Returns: 本次操作是否成功及提示信息。
    func captureScreenshot(for target: ConnectedIOSDevice? = nil) async -> (Bool, String) {
        guard let device = primaryDevice, target == nil || target == device else {
            return (false, "设备已切换，请重新截屏。")
        }
        let res: (succeeded: Bool, filePath: String?, message: String)
        if device.supportsCoreDeviceCommands {
            res = await DeviceHubService.captureScreenshot(device: device)
        } else if device.supportsLiveStream, let frame = livePreview.currentFrame(for: device) {
            res = await Task.detached(priority: .userInitiated) { () -> (Bool, String?, String) in
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("IPA-Live-\(UUID().uuidString).png")
                guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
                    return (false, nil, "无法创建实况图片。")
                }
                CGImageDestinationAddImage(destination, frame, nil)
                guard CGImageDestinationFinalize(destination) else {
                    try? FileManager.default.removeItem(at: url)
                    return (false, nil, "保存失败，请检查磁盘空间。")
                }
                return (true, url.path, "已保存实况画面，可在「截屏与排障」查看。")
            }.value
        } else {
            return (false, "请先在设备概览中开启实况，待画面恢复后再保存。")
        }
        guard primaryDevice?.id == device.id, primaryDevice?.physicalIdentityKey == device.physicalIdentityKey else {
            if let path = res.filePath { try? FileManager.default.removeItem(atPath: path) }
            return (false, "设备已切换，已取消保存。")
        }
        if res.succeeded, let path = res.filePath {
            let item = DeviceScreenshotItem(
                id: UUID(),
                filePath: path,
                deviceName: device.name,
                capturedAt: Date(),
                deviceID: device.id
            )
            capturedScreenshots.insert(item, at: 0)
            if capturedScreenshots.count > 12 {
                let dropped = capturedScreenshots.removeLast()
                MediaCacheService.shared.invalidateDeviceScreenshot(atPath: dropped.filePath)
                try? FileManager.default.removeItem(atPath: dropped.filePath)
            }
        }
        statusMessage = res.message
        return (res.succeeded, res.message)
    }

    func batchInstall(ipaPath: String, to devices: [ConnectedIOSDevice]) async -> [BatchInstallDeviceOutcome] {
        let targets = DeviceInstallService.canonicalizeDiscoveredDevices(devices)
        guard !targets.isEmpty else { return [] }
        // 同一个句柄对应多个硬件身份时，不能通过去重任选一台执行安装。
        let ids = Set(targets.map(\.id))
        guard !isBatchInstalling, !ids.contains(""), ids.count == targets.count else {
            let reason = isBatchInstalling ? "已有批量安装任务，请等待完成" : "设备标识冲突，请刷新设备列表后重试"
            return targets.map { BatchInstallDeviceOutcome(deviceID: $0.id, deviceName: $0.name,
                                                           succeeded: false, message: reason) }
        }
        isBatchInstalling = true
        batchInstallStatuses = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, "排队中…") })
        defer { isBatchInstalling = false }

        return await DeviceHubService.batchInstallIPA(ipaPath: ipaPath, to: targets) { [weak self] deviceID, status in
            self?.batchInstallStatuses[deviceID] = status
        }
    }
}

/// 单台真机的隔离详情快照（多台真机同时连接时各机独立读写，绝不串数）
nonisolated struct DeviceDetailSnapshot: Sendable, Equatable {
    var isDeviceLocked: Bool? = nil
    var installedApps: [DeviceInstalledApp] = []
    var installedProfiles: [DeviceProvisioningProfileItem] = []
    var crashLogFiles: [DeviceCrashLogItem] = []
    var runningProcesses: [DeviceRunningProcess] = []
    var lastSyncedAt: Date? = nil
    var appInventoryDiagnostic: DeviceAppInventoryDiagnostic? = nil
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
    var appURL: String = ""
}

/// 本机所有描述文件对该真机 UDID 的白名单收录汇总
nonisolated struct DeviceWhitelistSummary: Sendable, Equatable {
    var authorizedProfileCount: Int
    var totalDeviceScopedProfileCount: Int
    var enterpriseProfileCount: Int

    var summaryText: String {
        if totalDeviceScopedProfileCount > 0 {
            return "已录入 \(authorizedProfileCount) / \(totalDeviceScopedProfileCount) 份"
        }
        if enterpriseProfileCount > 0 {
            return "企业签可用 (\(enterpriseProfileCount) 份)"
        }
        return "本机暂无设备白名单"
    }

    var isAuthorizedInAny: Bool {
        authorizedProfileCount > 0 || enterpriseProfileCount > 0
    }
}

/// 单个本地工程针对当前连接物理真机的白名单准入状态
nonisolated enum DeviceProjectWhitelistState: Sendable, Equatable {
    case authorized(matchedTypes: [String]) // Dev / Ad-Hoc 已包含此机 UDID
    case enterpriseAvailable                // 企业签通配（无需 UDID）
    case missingUDID(candidateCount: Int)   // 本机有 Dev/Ad-Hoc 描述文件但未包含此机 UDID
    case noLocalProfile                     // 本机尚未导入该工程有效描述文件

    var isInstallAllowed: Bool {
        switch self {
        case .authorized, .enterpriseAvailable: return true
        case .missingUDID, .noLocalProfile: return false
        }
    }

    var badgeText: String {
        switch self {
        case .authorized(let types):
            return types.isEmpty ? "已授权" : "已授权 (\(types.joined(separator: "/")))"
        case .enterpriseAvailable:
            return "企业签直装"
        case .missingUDID:
            return "未录此机 UDID"
        case .noLocalProfile:
            return "缺本地描述文件"
        }
    }
}

/// 真机 × 本机工程装机准入与版本对照行模型
nonisolated struct DeviceProjectEligibilityRow: Identifiable, Sendable, Equatable {
    var id: UUID { projectID }
    var projectID: UUID
    var projectName: String
    var bundleIdentifier: String
    var appIconPath: String?
    var isSelectedProject: Bool
    var whitelistState: DeviceProjectWhitelistState
    var installedApp: DeviceInstalledApp?
    var runningProcess: DeviceRunningProcess?
    var latestInstallableRecord: BuildRecord?
    var hasNewerLocalBuild: Bool

    var canDirectInstallLatest: Bool {
        latestInstallableRecord != nil && whitelistState.isInstallAllowed
    }
}

/// 真机开发包沙盒文件条目（来自官方 `devicectl device info files --domain-type appDataContainer`）
nonisolated struct DeviceSandboxFileEntry: Identifiable, Sendable, Hashable {
    var id: String { remotePath }
    var name: String
    var remotePath: String
    var isDirectory: Bool
    var sizeBytes: Int64
    var modifiedAt: Date?
}

/// 真机当前运行态进程条目（来自官方 `devicectl device info processes`）
nonisolated struct DeviceRunningProcess: Identifiable, Sendable, Equatable, Hashable {
    var id: Int { pid }
    var pid: Int
    var executablePath: String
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
    var deviceID: String = ""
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
