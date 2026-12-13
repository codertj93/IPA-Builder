import AppKit
import Observation

/// 真机实况画面状态。
nonisolated enum DeviceLivePreviewPhase: Sendable, Equatable {
    case idle
    case starting
    case live(width: Int, height: Int)
    case unavailable(String)
}

typealias DeviceTransientPreviewProvider = @Sendable (ConnectedIOSDevice) async -> DeviceTransientPreviewResult

/// 在工作台和全屏视图间共享同一条 USB 视频流。
@Observable
final class DeviceLivePreviewStore {
    let wiredControl: DeviceWiredControl
    var isControlling: Bool { wiredControl.phase == .active }
    @ObservationIgnored private var latestFrameTime: ContinuousClock.Instant?

    @ObservationIgnored private lazy var inputService = DeviceInputService(channel: wiredControl)

    func stopControl() {
        inputService.cancel()
        wiredControl.stop()
    }

    /// 应用退出时同步清理采集流、音频引擎与有线操控子进程，防止残留后台 xcodebuild。
    func terminateForAppExit() {
        stop()
        wiredControl.terminateImmediately()
    }

    /// 窗口失焦时仅取消未松手的拖拽触点，保留操控会话（由 60 秒空闲超时自动回收），
    /// 避免切去 Xcode/浏览器复制测试账号回来又要重新建连。
    func cancelActiveGesture() {
        inputService.cancel()
    }

    /// 全屏弹窗打开期间置为 true，避免底层卡片与全屏弹窗双份 60fps 重复渲染。
    var isFullscreenPresented: Bool = false

    func startControl(for device: ConnectedIOSDevice, team: String, apps: [String], install: Bool = false) {
        guard acceptsInput(for: device) else { return }
        inputService.cancel()
        wiredControl.start(device: device, team: team, apps: apps, install: install)
    }

    /// 只在用户请求保存时读取当前帧，避免让整个工作台逐帧重绘。
    /// - Parameter device: 点击时选中的物理设备。
    /// - Returns: 属于当前会话且在两秒内收到的画面。
    func currentFrame(for device: ConnectedIOSDevice) -> CGImage? {
        guard isLive, requestedDeviceID == device.id, desiredIdentityKey == device.physicalIdentityKey,
              let latestFrameTime, latestFrameTime.duration(to: .now) < .seconds(2) else { return nil }
        return frame
    }

    private func acceptsInput(for device: ConnectedIOSDevice) -> Bool {
        guard currentFrame(for: device) != nil else {
            stopControl()
            return false
        }
        return true
    }

    func sendPointer(_ point: CGPoint, size: CGSize, phase: DeviceInputService.Phase, device: ConnectedIOSDevice) {
        guard acceptsInput(for: device) else { return }
        inputService.pointer(phase, at: point, size: size, for: device.physicalIdentityKey)
    }

    func sendHome(to device: ConnectedIOSDevice) {
        guard acceptsInput(for: device) else { return }
        inputService.home(for: device.physicalIdentityKey)
    }

    func sendSystemButton(_ button: DeviceSystemButton, to device: ConnectedIOSDevice) {
        guard acceptsInput(for: device) else { return }
        inputService.systemButton(button, for: device.physicalIdentityKey)
    }

    func sendText(_ text: String, to device: ConnectedIOSDevice) {
        guard acceptsInput(for: device) else { return }
        inputService.text(text, for: device.physicalIdentityKey)
    }

    func sendScroll(at point: CGPoint, deltaX: CGFloat, deltaY: CGFloat, size: CGSize, device: ConnectedIOSDevice) {
        guard acceptsInput(for: device) else { return }
        inputService.scroll(at: point, deltaX: deltaX, deltaY: deltaY, size: size, for: device.physicalIdentityKey)
    }

    private(set) var phase: DeviceLivePreviewPhase = .idle
    /// 断线重连期间保留末帧，布局只在画面出现、消失或旋转时刷新。
    private(set) var frameSize: CGSize?
    private(set) var frame: CGImage? {
        didSet {
            let size = frame.map { CGSize(width: $0.width, height: $0.height) }
            if frameSize != size { frameSize = size }
        }
    }
    private(set) var idleImage: NSImage?
    private(set) var idlePreviewMessage: String?
    private(set) var isRefreshingIdlePreview: Bool = false
    private(set) var idlePreviewDeviceID: String?
    private(set) var sourceName: String?
    private(set) var requestedDeviceID: String?
    /// 实测帧率（每秒刷新一次），用于让用户确认画面是真实时而不是冻结帧。
    private(set) var framesPerSecond: Int = 0

    @ObservationIgnored private var captureTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectAttempts: Int = 0
    /// 用户已开启实况的物理硬件身份；设备从列表消失（拔线/休眠）时保留，重插同型号设备即自动续流。
    @ObservationIgnored private var desiredIdentityKey: String?
    @ObservationIgnored private var idlePreviewGeneration: UInt64 = 0
    @ObservationIgnored private var framesInWindow: Int = 0
    @ObservationIgnored private var frameWindowStart: ContinuousClock.Instant = .now
    @ObservationIgnored private let transientPreviewProvider: DeviceTransientPreviewProvider

    @ObservationIgnored private let liveFrameProvider: DeviceLiveFrameProvider?
    @ObservationIgnored private var audioControl: LivePreviewAudioControl?
    private(set) var isAudioEnabled = false

    var isLive: Bool {
        if case .live = phase { return true }
        return false
    }

    var hasIntent: Bool {
        requestedDeviceID != nil
    }

    init(
        transientPreviewProvider: @escaping DeviceTransientPreviewProvider = {
            await DeviceHubService.captureTransientPreview(device: $0)
        },
        liveFrameProvider: DeviceLiveFrameProvider? = nil,
        initialIdleImage: NSImage? = nil,
        initialIdlePreviewDeviceID: String? = nil,
        wiredControl: DeviceWiredControl? = nil
    ) {
        self.wiredControl = wiredControl ?? DeviceWiredControl()
        self.liveFrameProvider = liveFrameProvider
        self.transientPreviewProvider = transientPreviewProvider
        self.idleImage = initialIdleImage
        self.idlePreviewDeviceID = initialIdlePreviewDeviceID
        audioNoticeObserver = NotificationCenter.default.addObserver(
            forName: .deviceLiveAudioNotice, object: nil, queue: .main
        ) { [weak self] note in
            guard let sender = note.object as? LivePreviewAudioControl else { return }
            let message = note.userInfo?["message"] as? String
            let needsPermission = note.userInfo?["needsPermission"] as? Bool ?? false
            Task { @MainActor [weak self] in
                guard let self, self.audioControl === sender, self.isAudioEnabled else { return }
                self.audioNotice = message
                self.audioNoticeNeedsPermissionSettings = (message != nil) && needsPermission
            }
        }
    }

    /// 实况音频不可用时的可行动提示（例如麦克风权限被拒）；nil 表示音频正常。
    private(set) var audioNotice: String?
    /// 标记当前音频提示是否需要引导用户打开系统麦克风权限设置（静音静止画面不弹橙色告警）。
    private(set) var audioNoticeNeedsPermissionSettings: Bool = false

    /// 默认仅接视频。首次请求在 Mac 播放时需在采集启动前接入音频，禁止热插音频端口。
    /// - Parameters:
    ///   - enabled: 用户是否明确选择本次在 Mac 播放。
    ///   - device: 当前画面所属设备，过期按钮事件不能重启其他设备。
    func setAudioEnabled(_ enabled: Bool, for device: ConnectedIOSDevice) {
        guard isLive, requestedDeviceID == device.id, desiredIdentityKey == device.physicalIdentityKey,
              enabled != isAudioEnabled else { return }
        if !enabled {
            audioControl?.setEnabled(false)
            LiveAudioOutput.shared.suspend()
            isAudioEnabled = false
            audioNotice = nil
            audioNoticeNeedsPermissionSettings = false
            return
        }
        guard wiredControl.phase == .idle else { return }
        stop()
        start(for: device, playAudio: true)
    }

    @ObservationIgnored private var audioNoticeObserver: NSObjectProtocol?

    deinit {
        captureTask?.cancel()
        reconnectTask?.cancel()
        if let audioNoticeObserver {
            NotificationCenter.default.removeObserver(audioNoticeObserver)
        }
    }

    /// 用户开启概览后，订阅目标设备的视频流。
    /// - Parameter device: 当前选中的在线真机。
    /// - Parameter resetReconnect: 仅用户显式启动时重置重连预算；自动迁移/重连不得重置。
    func start(for device: ConnectedIOSDevice, resetReconnect: Bool = true) {
        start(for: device, resetReconnect: resetReconnect,
              playAudio: isAudioEnabled && desiredIdentityKey == device.physicalIdentityKey)
    }

    private func start(for device: ConnectedIOSDevice, resetReconnect: Bool = true, playAudio: Bool) {
        // 同一设备且采集任务仍在运行/等待重连中，无需重复启动。
        if requestedDeviceID == device.id, desiredIdentityKey == device.physicalIdentityKey, captureTask != nil { return }
        reconnectTask?.cancel()
        reconnectTask = nil
        stop()
        if resetReconnect { reconnectAttempts = 0 }
        requestedDeviceID = device.id
        sourceName = device.name
        desiredIdentityKey = device.physicalIdentityKey
        framesInWindow = 0
        frameWindowStart = .now
        framesPerSecond = 0
        phase = .starting
        let audio = playAudio ? LivePreviewAudioControl(enabled: true) : nil
        audioControl = audio
        isAudioEnabled = playAudio
        let provider = liveFrameProvider
        captureTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let startedAt = ContinuousClock.now
            var sustained = false
            do {
                let stream = provider?(device) ?? DeviceNativeScreenStream.frames(for: device, audio: audio)
                for try await image in stream {
                    guard !Task.isCancelled, let self else { return }
                    // 只有稳定出流一段时间才清零重连预算；「出一帧就卡住」不应无限重试。
                    if !sustained, startedAt.duration(to: .now) > .seconds(5) {
                        sustained = true
                        self.reconnectAttempts = 0
                    }
                    if case let .live(width, height) = self.phase, width != image.width || height != image.height {
                        self.stopControl()
                    }
                    let now = ContinuousClock.now
                    self.latestFrameTime = now
                    self.frame = image
                    let live = DeviceLivePreviewPhase.live(width: image.width, height: image.height)
                    if self.phase != live { self.phase = live }
                    self.framesInWindow += 1
                    let elapsedDuration = self.frameWindowStart.duration(to: now)
                    let elapsedSeconds = Double(elapsedDuration.components.seconds)
                        + Double(elapsedDuration.components.attoseconds) / 1e18
                    if elapsedSeconds >= 1 {
                        self.framesPerSecond = Int((Double(self.framesInWindow) / elapsedSeconds).rounded())
                        self.framesInWindow = 0
                        self.frameWindowStart = now
                    }
                }
                guard !Task.isCancelled, let self else { return }
                self.handleCaptureEnd(message: "真机视频流已结束。", device: device, transient: true)
            } catch {
                guard !Task.isCancelled, let self else { return }
                let transient = (error as? CaptureFailure)?.isTransient ?? false
                self.handleCaptureEnd(message: error.localizedDescription, device: device, transient: transient)
            }
        }
    }

    /// 采集结束统一收尾：瞬态失败保留意图并有界重连，终态失败清空意图。
    ///
    /// 重连期间刻意保留最后一帧：短暂抖动（锁屏、链路让出）冻结画面远好于闪回空白，
    /// 用户也能直观看到「画面停住」而不是「功能失效」。
    private func handleCaptureEnd(message: String, device: ConnectedIOSDevice, transient: Bool) {
        captureTask = nil
        stopControl()
        let canRetry = transient && requestedDeviceID == device.id && reconnectAttempts < 8
        framesPerSecond = 0
        framesInWindow = 0
        guard canRetry else {
            clearAudio()
            frame = nil
            phase = .unavailable(message)
            requestedDeviceID = nil
            sourceName = nil
            desiredIdentityKey = nil
            reconnectTask?.cancel()
            reconnectTask = nil
            return
        }
        phase = .starting
        scheduleReconnect(for: device)
    }

    private func scheduleReconnect(for device: ConnectedIOSDevice) {
        reconnectTask?.cancel()
        let target = device
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard let self, !Task.isCancelled, self.requestedDeviceID == target.id else { return }
            self.reconnectTask = nil
            self.reconnectAttempts += 1
            self.start(for: target, resetReconnect: false)
        }
    }

    /// 设备从列表中消失（拔线、Mac 休眠）：暂停采集但保留用户意图，同型号设备重插后自动续流。
    private func pauseForDisconnect(message: String) {
        stopControl()
        captureTask?.cancel()
        captureTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        phase = .unavailable(message)
        framesPerSecond = 0
        framesInWindow = 0
        // 只保留重连目标，自动选中的下一台手机不能显示上一台手机的画面。
        frame = nil
        latestFrameTime = nil
        clearAudio()
    }

    private func clearAudio() {
        audioControl?.setEnabled(false)
        if isAudioEnabled || audioControl != nil {
            LiveAudioOutput.shared.suspend()
        }
        audioControl = nil
        audioNotice = nil
        audioNoticeNeedsPermissionSettings = false
        isAudioEnabled = false
    }

    /// 停止连续刷新，同时使仍在传输的旧帧失效。
    func stop() {
        stopControl()
        clearAudio()
        latestFrameTime = nil
        captureTask?.cancel()
        captureTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        idlePreviewGeneration &+= 1
        requestedDeviceID = nil
        sourceName = nil
        desiredIdentityKey = nil
        phase = .idle
        frame = nil
        framesPerSecond = 0
        framesInWindow = 0
        isRefreshingIdlePreview = false
    }

    /// 读取当前屏幕的临时静帧，作为用户尚未开启实况时的默认完整画面。
    ///
    /// 这里不把结果写入 `DeviceHubStore.capturedScreenshots`，也不保留临时 PNG；用户仍通过“单次截屏”
    /// 才产生可管理的截屏档案。实况启动期间不会触发静帧请求，避免两条采集链路互相争抢设备。
    func loadIdlePreviewIfNeeded(
        for device: ConnectedIOSDevice,
        force: Bool = false
    ) async {
        guard !isLive, !hasIntent else { return }
        // 传统 USB 只有视频流，进入概览时调用系统截屏会多等一次失败超时。
        guard device.supportsCoreDeviceCommands else {
            idlePreviewGeneration &+= 1
            idlePreviewDeviceID = nil
            idleImage = nil
            idlePreviewMessage = nil
            isRefreshingIdlePreview = false
            return
        }
        if !force, idlePreviewDeviceID == device.id, idleImage != nil || isRefreshingIdlePreview {
            return
        }

        idlePreviewGeneration &+= 1
        let generation = idlePreviewGeneration
        isRefreshingIdlePreview = true
        idlePreviewMessage = nil
        if force || idlePreviewDeviceID != device.id {
            idleImage = nil
        }

        idlePreviewDeviceID = device.id
        let result = await transientPreviewProvider(device)
        guard idlePreviewGeneration == generation,
              !isLive,
              !hasIntent else {
            return
        }
        isRefreshingIdlePreview = false
        if result.succeeded,
           let data = result.data,
           let image = NSImage(data: data) {
            idleImage = image
            idlePreviewMessage = nil
        } else {
            idleImage = nil
            idlePreviewMessage = result.message
        }
    }

    /// 设备切换时只有原先已明确启动的实况才自动迁移到新设备。
    ///
    /// 三种情况区分：
    /// 1. 仍是同一台设备 → 仅在采集链路已停（无任务也无重连）时补启动；
    /// 2. 换了 CoreDevice 句柄但硬件身份相同（重插、隧道重建）→ 直接续流；
    /// 3. 仅用户主动选择新硬件时迁移实况，不迁移音频和操控。
    func switchDeviceIfRequested(
        to device: ConnectedIOSDevice?,
        available: [ConnectedIOSDevice] = [],
        userInitiated: Bool = false
    ) {
        if let device, idlePreviewDeviceID != device.id {
            idlePreviewGeneration &+= 1
            idleImage = nil
            idlePreviewMessage = nil
            isRefreshingIdlePreview = false
            idlePreviewDeviceID = device.id
        }
        guard hasIntent else { return }
        guard let desiredIdentityKey else {
            if let device { start(for: device, resetReconnect: false) } else { stop() }
            return
        }
        // 1. 目标硬件仍在：同一台设备（句柄可能变化）直接续流。
        if let device, device.isAvailableNow, device.physicalIdentityKey == desiredIdentityKey {
            if reconnectTask != nil, requestedDeviceID == device.id { return }
            start(for: device, resetReconnect: false)
            return
        }
        // 2. 用户在设备列表里主动切到另一台真机：实况随之迁移。
        if userInitiated, let device, device.isAvailableNow {
            start(for: device)
            return
        }
        // 3. 目标硬件暂时掉线且非用户切换：保留意图等待重插，绝不静默迁移到别的设备。
        let targetStillPresent = available.contains { $0.physicalIdentityKey == desiredIdentityKey }
        if !targetStillPresent {
            pauseForDisconnect(message: "设备已断开，重新连接后会自动恢复实况。")
        }
    }
}
