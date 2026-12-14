@preconcurrency import AVFoundation
import CoreImage
import CoreMedia
import CoreMediaIO
import Foundation
import os
import VideoToolbox

/// 视频生产端和工作台之间只保留最新一帧，主线程繁忙时旧画面可以被覆盖。
typealias DeviceLiveFrames = AsyncThrowingStream<CGImage, Error>
typealias DeviceLiveFrameProvider = @Sendable (ConnectedIOSDevice) -> DeviceLiveFrames

/// 实况音频不可用时通知界面给出可行动的原因（例如麦克风权限被拒）。
extension Notification.Name {
    nonisolated static let deviceLiveAudioNotice = Notification.Name("com.ipabuilder.deviceLiveAudioNotice")
}

/// 实况音频诊断日志。
///
/// 音频问题无法从界面判断卡在哪一段（权限 / 端口 / 缓冲 / 引擎输出），
/// 这里把每一段的结果落到 `~/Library/Logs/IPABuilder/live-audio.log`，便于直接定位。
nonisolated enum LiveAudioLog {
    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/IPABuilder", isDirectory: true)
        .appendingPathComponent("live-audio.log")

    private static let lock = NSLock()

    static func write(_ message: String) {
        guard ProcessInfo.processInfo.arguments.contains("--live-audio-self-test") ||
                ProcessInfo.processInfo.arguments.contains("--live-audio-teardown-test") else { return }
        lock.lock()
        defer { lock.unlock() }
        let stamp = ISO8601DateFormatter.string(
            from: Date(), timeZone: .current, formatOptions: [.withInternetDateTime, .withFractionalSeconds]
        )
        let line = "\(stamp) \(message)\n"
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }
}

/// 进程级常驻的实况音频播放器。
///
/// 关键设计：`AVAudioEngine` **不跟随采集会话生死**。
/// 实测日志显示，若每个会话都新建并销毁引擎，三次会话后 CoreAudio IO 线程会在
/// `platform_memmove` 处越界崩溃（`EXC_BAD_ACCESS`）。原因是重复启停引擎与 CMIO
/// 音频单元反复重建转换器（`RebuildAudioConverter ... failed`）产生竞态。
/// 因此这里只启动一次，之后会话重连只负责往引擎里投递 PCM。
nonisolated final class LiveAudioOutput: @unchecked Sendable {
    static let shared = LiveAudioOutput()

    private let queue = DispatchQueue(label: "com.ipabuilder.liveaudio", qos: .userInitiated)
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var configObserver: NSObjectProtocol?
    private var failed = false
    private var scheduledCount = 0
    private var pendingBuffers = 0
    private static let maxPendingBuffers = 12
    /// 引擎首次连接时锁定的输入格式。之后重连若 CMIO 换了采样格式（Int16 ↔ Float32、
    /// 交织 ↔ 平面），必须先转换再调度——播放器连接格式与缓冲格式不一致会直接崩溃。
    private var establishedFormat: AVAudioFormat?
    private var cachedConverter: (source: AVAudioFormat, target: AVAudioFormat, converter: AVAudioConverter)?

    /// 停止播放并暂停引擎，立即清空未播完的缓冲并释放 CoreAudio IO 硬件线程，
    /// 同时保留单一 `AVAudioEngine` 实例，避免反复创建/销毁触发系统竞态。
    func suspend() {
        queue.async { [weak self] in
            guard let self else { return }
            self.player?.stop()
            self.pendingBuffers = 0
            if let engine = self.engine, engine.isRunning {
                engine.pause()
                LiveAudioLog.write("[audio] 播放引擎已暂停并清空缓冲队列")
            }
        }
    }

    /// 把一段采集到的 PCM 投递给常驻播放引擎。
    func enqueue(_ sampleBuffer: CMSampleBuffer) {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription),
              let format = AVAudioFormat(streamDescription: asbd) else { return }
        guard format.sampleRate >= 8000,
              format.channelCount > 0,
              format.channelCount <= 8,
              Self.supportedPCMFormats.contains(format.commonFormat) else { return }

        let frameCount = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else { return }
        buffer.frameLength = frameCount
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer, at: 0, frameCount: Int32(frameCount), into: buffer.mutableAudioBufferList
        ) == noErr else { return }

        // 采集回调内完成复制，只有新分配的 PCM 缓冲区交给播放队列。
        schedule(buffer)
    }

    private func schedule(_ buffer: sending AVAudioPCMBuffer) {
        queue.async { [weak self] in self?.play(buffer) }
    }

    private func play(_ buffer: AVAudioPCMBuffer) {
        let format = buffer.format
        guard !failed, ensureRunning(inputFormat: format) else { return }
        guard let target = establishedFormat else { return }
        // 限制在途 PCM 缓冲数量，防止输出设备短时卡顿时声音延迟无限堆积。
        guard pendingBuffers < Self.maxPendingBuffers else { return }
        guard let playable = Self.sameFormat(format, target)
            ? buffer
            : converted(buffer, from: format, to: target) else { return }
        guard let player, player.isPlaying else { return }
        pendingBuffers += 1
        player.scheduleBuffer(playable) { [weak self] in
            self?.queue.async { [weak self] in
                guard let self, self.pendingBuffers > 0 else { return }
                self.pendingBuffers -= 1
            }
        }
        scheduledCount += 1
        if scheduledCount % 100 == 0 {
            LiveAudioLog.write(
                "[audio] 已调度 \(scheduledCount) 个（在途 \(pendingBuffers)），峰值=\(String(format: "%.3f", Self.peakLevel(of: buffer)))"
            )
        }
    }

    /// 首次投递时启动引擎，之后一直复用（含静音暂停或输出设备切换后的恢复），绝不销毁重建引擎。
    private func ensureRunning(inputFormat: AVAudioFormat) -> Bool {
        if let engine {
            if engine.isRunning {
                if let player, !player.isPlaying { player.play() }
                return true
            }
            if failed { return false }
            do {
                try engine.start()
                player?.play()
                LiveAudioLog.write("[audio] 播放引擎已恢复运行")
                return true
            } catch {
                LiveAudioLog.write("[audio] 播放引擎恢复失败：\(error.localizedDescription)")
                return false
            }
        }
        if failed { return false }

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: inputFormat)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            failed = true
            LiveAudioLog.write("[audio] 引擎启动失败，本次运行不再尝试：\(error.localizedDescription)")
            return false
        }
        player.play()
        self.engine = engine
        self.player = player
        self.establishedFormat = inputFormat
        self.configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            self?.queue.async { [weak self] in
                self?.pendingBuffers = 0
                LiveAudioLog.write("[audio] 检测到 Mac 音频输出路由变更，等待下一帧恢复播放")
            }
        }
        LiveAudioLog.write(
            "[audio] 播放引擎已启动（常驻可暂停），输入=\(inputFormat)，输出=\(engine.mainMixerNode.outputFormat(forBus: 0))"
        )
        return true
    }

    /// 把后续会话换来的不同采样格式转换回引擎已锁定的输入格式，保证调度缓冲始终与播放器连接格式一致。
    private func converted(
        _ buffer: AVAudioPCMBuffer,
        from source: AVAudioFormat,
        to target: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        if cachedConverter?.source != source || cachedConverter?.target != target {
            guard let converter = AVAudioConverter(from: source, to: target) else { return nil }
            cachedConverter = (source, target, converter)
        }
        guard let converter = cachedConverter?.converter else { return nil }

        let ratio = target.sampleRate / source.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }

        var consumed = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, output.frameLength > 0 else {
            if let conversionError {
                LiveAudioLog.write("[audio] 格式转换失败：\(conversionError.localizedDescription)")
            }
            return nil
        }
        return output
    }

    private static func sameFormat(_ lhs: AVAudioFormat, _ rhs: AVAudioFormat) -> Bool {
        lhs.sampleRate == rhs.sampleRate
            && lhs.channelCount == rhs.channelCount
            && lhs.commonFormat == rhs.commonFormat
            && lhs.isInterleaved == rhs.isInterleaved
    }

    /// AVAudioPCMBuffer 能直接承载的线性 PCM 采样格式。
    private static let supportedPCMFormats: Set<AVAudioCommonFormat> = [
        .pcmFormatFloat32, .pcmFormatFloat64, .pcmFormatInt16, .pcmFormatInt32
    ]

    /// 计算一段 PCM 的峰值，用于判断设备是否真的在出声（0 表示静音）。
    static func peakLevel(of buffer: AVAudioPCMBuffer) -> Float {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return 0 }
        let channels = Int(buffer.format.channelCount)
        let samples = buffer.format.isInterleaved ? frames * channels : frames
        let passes = buffer.format.isInterleaved ? 1 : channels
        if let data = buffer.floatChannelData {
            var peak: Float = 0
            for channel in 0..<passes {
                for index in 0..<samples { peak = max(peak, abs(data[channel][index])) }
            }
            return peak
        }
        if let data = buffer.int16ChannelData {
            var peak: Float = 0
            for channel in 0..<passes {
                for index in 0..<samples { peak = max(peak, abs(Float(data[channel][index]) / 32768)) }
            }
            return peak
        }
        if let data = buffer.int32ChannelData {
            var peak: Float = 0
            for channel in 0..<passes {
                for index in 0..<samples { peak = max(peak, abs(Float(data[channel][index]) / 2147483648)) }
            }
            return peak
        }
        return 0
    }
}

/// 实况音频的播放开关（跨线程读取，供采集回调实时判断）。
nonisolated final class LivePreviewAudioControl: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled: Bool

    init(enabled: Bool = false) {
        self.enabled = enabled
    }

    var isEnabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return enabled
    }

    func setEnabled(_ value: Bool) {
        lock.lock()
        enabled = value
        lock.unlock()
    }
}

/// 串行化 CMIO 采集会话：上一个会话（含音频单元）完全拆除前，绝不开下一个会话。
///
/// 重连/切换设备时旧 `frames(for:)` 只是 `cancel()`，其 worker 里的 `stop(session)`
/// 是异步 defer，新会话可能在旧音频单元还挂着时启动。CMIO 此时会重建音频转换器
/// （`RebuildAudioConverter ... failed`），随后 CoreAudio IO 线程在 `platform_memmove`
/// 处崩溃。用进程级闸门保证「拆除 → 再启动」严格顺序。
nonisolated final class CaptureSessionGate: @unchecked Sendable {
    static let shared = CaptureSessionGate()

    private let lock = NSLock()
    private var isBusy = false
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

    /// 获取会话许可；排队期间被取消时返回 false，调用方无需释放。
    func acquire() async -> Bool {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(returning: false)
                } else if isBusy {
                    waiters.append((id, continuation))
                    lock.unlock()
                } else {
                    isBusy = true
                    lock.unlock()
                    continuation.resume(returning: true)
                }
            }
        } onCancel: {
            lock.lock()
            if let index = waiters.firstIndex(where: { $0.id == id }) {
                let waiter = waiters.remove(at: index)
                lock.unlock()
                waiter.continuation.resume(returning: false)
            } else {
                lock.unlock()
            }
        }
    }

    func release() {
        lock.lock()
        if waiters.isEmpty {
            isBusy = false
            lock.unlock()
        } else {
            let next = waiters.removeFirst()
            lock.unlock()
            next.continuation.resume(returning: true)
        }
    }
}

/// 通过 CoreMediaIO 发现 USB 屏幕，在应用内建立只连接视频端口的采集会话。
nonisolated enum DeviceNativeScreenStream {
    /// 打开选中设备的视频流。取消消费会释放会话及其设备输入。
    /// - Parameter device: 用户当前选中的物理设备。
    /// - Returns: 最新的屏幕帧。授权、设备发现与会话错误通过流返回。
    static func frames(
        for device: ConnectedIOSDevice,
        audio: LivePreviewAudioControl? = nil
    ) -> DeviceLiveFrames {
        let (frames, output) = DeviceLiveFrames.makeStream(bufferingPolicy: .bufferingNewest(1))
        let (lifetime, end) = AsyncStream<Void>.makeStream()
        let worker = Task.detached(priority: .userInitiated) {
            // 任何新会话都必须等上一个会话把音频单元/转换器彻底拆完再开始。
            guard await CaptureSessionGate.shared.acquire() else {
                output.finish(throwing: CancellationError())
                return
            }
            defer { CaptureSessionGate.shared.release() }
            do {
                guard await AVCaptureDevice.requestAccess(for: .video) else {
                    throw CaptureFailure.permission
                }
                try Task.checkCancellation()
                // 音频权限在建立会话之前解决：实测「运行中再接音频」会让 CMIO 在会话运行状态下
                // 重建音频转换器并失败，随后 CoreAudio IO 线程崩溃。建会话时一次接好最稳。
                var audioAllowed = false
                if let audio, audio.isEnabled {
                    let status = AVCaptureDevice.authorizationStatus(for: .audio)
                    LiveAudioLog.write("[attach] 麦克风授权状态=\(status.rawValue)")
                    audioAllowed = await AVCaptureDevice.requestAccess(for: .audio)
                    LiveAudioLog.write("[attach] requestAccess(audio) -> \(audioAllowed)")
                    if !audioAllowed {
                        NotificationCenter.default.post(
                            name: .deviceLiveAudioNotice,
                            object: audio,
                            userInfo: ["message": "系统未允许麦克风权限，设备声音无法回放。请在「系统设置 › 隐私与安全性 › 麦克风」中勾选 IPA Builder。"]
                        )
                    }
                }
                try Task.checkCancellation()
                let source = try await findDevice(device)
                try Task.checkCancellation()
                let session = AVCaptureSession()
                let receiver = FrameReceiver(output: output, audio: audio)
                try receiver.configure(session, source: source, audioEnabled: audioAllowed)
                let observer = NotificationCenter.default.addObserver(
                    forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil
                ) { notification in
                    let error = notification.userInfo?[AVCaptureSessionErrorKey] as? NSError
                    output.finish(throwing: error ?? CaptureFailure.interrupted as NSError)
                }
                let disconnect = NotificationCenter.default.addObserver(
                    forName: AVCaptureDevice.wasDisconnectedNotification, object: source, queue: nil
                ) { _ in output.finish(throwing: CaptureFailure.interrupted) }
                // 会话被系统打断（锁屏、Mac 休眠、链路让出）时立刻结束，交给上层重连；
                // 等 watchdog 兜底会让界面停格最多 5 秒。
                let interrupted = NotificationCenter.default.addObserver(
                    forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil
                ) { _ in output.finish(throwing: CaptureFailure.stalled) }
                defer {
                    NotificationCenter.default.removeObserver(interrupted)
                    NotificationCenter.default.removeObserver(disconnect)
                    NotificationCenter.default.removeObserver(observer)
                    receiver.stop(session)
                }
                try Task.checkCancellation()
                try receiver.start(session)
                for await _ in lifetime {}
            } catch {
                output.finish(throwing: error)
            }
        }
        output.onTermination = { _ in
            end.finish()
            worker.cancel()
        }
        return frames
    }

    /// USB 插入后系统异步公布屏幕设备，名称仅在唯一匹配时作为硬件标识的后备条件。
    ///
    /// 锁屏态（`.usbLocked`）时 USB 已接且已配对，仅等用户解锁；给予更长的重连窗口，
    /// 解锁后 CoreMediaIO 一旦公布屏幕源即自动续流，无需用户手动重开。
    private static func findDevice(_ device: ConnectedIOSDevice) async throws -> AVCaptureDevice {
        if device.transport == "localNetwork" { throw CaptureFailure.wireless }

        let waitingForUnlock = device.connectionState == .usbLocked
        let maxAttempts = waitingForUnlock ? 60 : 20
        let wait: Duration = waitingForUnlock ? .seconds(1) : .milliseconds(250)

        var property = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        var enabled: UInt32 = 1
        guard CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &property, 0, nil,
                                        UInt32(MemoryLayout<UInt32>.size), &enabled) == 0 else {
            throw CaptureFailure.discovery
        }
        let udid = normalizedIdentifier(device.udid)
        // 实测（macOS 27 / iPhone X）：CoreMediaIO 屏幕源的 uniqueID 是不含硬件信息的随机 UUID，
        // 真正能与设备关联的只有 localizedName。ECID/UDID 匹配仅作为未来系统版本的后备。
        let ecidKeys = ecidIdentifiers(device.ecid)
        let deviceNameKey = nameKey(device.name)
        for _ in 0..<maxAttempts {
            try Task.checkCancellation()
            let sources = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.external], mediaType: .muxed, position: .unspecified
            ).devices
            let candidates = sources.filter(\.isConnected)
            let keys = candidates.map { ($0.uniqueID, $0.localizedName) }
            if let index = try matchingSource(in: keys, udid: udid, ecidKeys: ecidKeys, name: deviceNameKey),
               await confirmed(candidates[index], wait: wait) {
                let refreshed = AVCaptureDevice.DiscoverySession(
                    deviceTypes: [.external], mediaType: .muxed, position: .unspecified
                ).devices.filter(\.isConnected)
                let updated = refreshed.map { ($0.uniqueID, $0.localizedName) }
                if let match = try matchingSource(in: updated, udid: udid, ecidKeys: ecidKeys, name: deviceNameKey),
                   refreshed[match].uniqueID == candidates[index].uniqueID { return refreshed[match] }
            }
            try await Task.sleep(for: wait)
        }
        throw waitingForUnlock ? CaptureFailure.locked : CaptureFailure.discovery
    }

    /// 硬件标识优先，禁止仅凭系统恰好公布一个屏幕源推断目标。
    /// - Parameters:
    ///   - sources: 系统公布的屏幕标识和名称。
    ///   - udid: 已归一化的目标硬件标识。
    ///   - ecidKeys: 目标芯片标识的十进制及十六进制形式。
    ///   - name: 已归一化的设备名称。
    /// - Returns: 唯一匹配的下标，未发现时返回空值。
    /// - Throws: 同一优先级存在多个候选时拒绝连接。
    static func matchingSource(in sources: [(String, String)], udid: String, ecidKeys: [String],
                               name: String) throws -> Int? {
        let hardware = sources.indices.filter { index in
            let id = normalizedIdentifier(sources[index].0)
            return !udid.isEmpty && id == udid || ecidKeys.contains { $0.count >= 10 && id.contains($0) }
        }
        guard hardware.count <= 1 else { throw CaptureFailure.ambiguous }
        if let match = hardware.first { return match }
        guard !name.isEmpty else { return nil }
        let matches = sources.indices.filter { nameKey(sources[$0].1) == name }
        guard matches.count <= 1 else { throw CaptureFailure.ambiguous }
        return matches.first
    }

    /// 等设备公布完成后再复核，避免连接到刚刚拔出的屏幕源。
    private static func confirmed(_ source: AVCaptureDevice, wait: Duration) async -> Bool {
        do { try await Task.sleep(for: wait) } catch { return false }
        return !Task.isCancelled && source.isConnected
    }

    /// 当前系统公布的 USB 屏幕源名称。
    ///
    /// 这是老机型唯一能拿到「关于本机」真实设备名的地方——devicectl 对 iPhone 10,3 这类设备
    /// 不返回 name 字段。设备锁屏时系统不公布屏幕源，此时返回空数组。
    static func screenSourceNames() -> [String] {
        var property = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        var enabled: UInt32 = 1
        _ = CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &property, 0, nil,
                                      UInt32(MemoryLayout<UInt32>.size), &enabled)
        return AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external], mediaType: .muxed, position: .unspecified
        ).devices.map(\.localizedName)
    }

    /// 设备名归一化：只保留字母与数字并统一小写，抹平 "iPhone X" / "QA_iPhoneX" 这类差异。
    static func nameKey(_ value: String) -> String {
        value.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// 归一化硬件标识：去掉 0x 前缀与连字符，统一小写。
    private static func normalizedIdentifier(_ value: String) -> String {
        value
            .replacingOccurrences(of: "0x", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "-", with: "")
            .lowercased()
    }

    /// ECID 的两种可能字符串形态（十六进制 / 十进制），用于匹配 CoreMediaIO 的 uniqueID。
    static func ecidIdentifiers(_ ecid: String) -> [String] {
        let trimmed = ecid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let hexDigits = normalizedIdentifier(trimmed)
        guard !hexDigits.isEmpty,
              hexDigits.count <= 16,
              hexDigits.allSatisfy(\.isHexDigit),
              let value = UInt64(hexDigits, radix: 16)
        else { return [] }
        return [hexDigits, String(value)]
    }

}

nonisolated enum CaptureFailure: LocalizedError {
    case permission, ambiguous, wireless, locked, discovery, videoConnection, interrupted, firstFrame, stalled

    /// 是否值得由 Store 层自动重连。
    ///
    /// `.locked` 已由 `findDevice` 在流内等待 60s（解锁即续流），流内耗尽后不再重复；
    /// 发现失败、断流、首帧超时、画面停更属于短暂抖动，交 Store 层有界重连。
    var isTransient: Bool {
        switch self {
        case .discovery, .interrupted, .firstFrame, .stalled:
            return true
        case .permission, .ambiguous, .wireless, .locked, .videoConnection:
            return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .ambiguous: return "发现同名屏幕，请在手机上修改设备名称或断开其他同名设备后重试。"
        case .permission: return "请在系统设置的相机权限中允许 IPA Builder 读取 USB 屏幕视频。"
        case .wireless: return "实况仅支持 USB 有线连接，当前设备为无线网络连接。"
        case .locked: return "设备已锁定，请解锁并点亮屏幕后重试。"
        case .discovery: return "未找到所选真机的 USB 屏幕，请检查连接、解锁与信任状态。"
        case .videoConnection: return "系统未提供可单独连接的视频端口，请使用当前画面预览。"
        case .interrupted: return "真机视频采集中断，请检查 USB 连接并重试。"
        case .firstFrame: return "未收到屏幕视频帧，请解锁真机后重试。"
        case .stalled: return "真机画面已停止更新（可能已锁屏或休眠），解锁后会自动恢复。"
        }
    }
}

/// 回调和首帧检测使用同一串行队列，图像转换在主线程之外完成。
nonisolated private final class FrameReceiver: NSObject,
                                             AVCaptureVideoDataOutputSampleBufferDelegate,
                                             AVCaptureAudioDataOutputSampleBufferDelegate {
    /// 画面连续停更超过该时长即判定为掉流（锁屏/休眠的典型表现）。
    ///
    /// 取 10 秒而非 5 秒：真机屏幕静止时系统帧率会明显下降，过短的阈值会把「静止画面」
    /// 误判为掉流并反复重连。10 秒无任何帧才是真的断了。
    private static let stallTimeout: TimeInterval = 10
    private static let logger = Logger(subsystem: "com.ipabuilder", category: "DeviceNativeScreenStream")

    private let output: DeviceLiveFrames.Continuation
    private let queue: DispatchQueue
    /// 音频回调单独一条队列，避免 PCM 播放阻塞视频帧。
    private let audioQueue = DispatchQueue(label: "com.ipabuilder.device.audio", qos: .userInitiated)
    /// 关闭色彩管理：USB 屏幕帧本身就是显示用 RGB，多余的色彩往返只会增加每帧成本。
    private let context = CIContext(options: [
        .cacheIntermediates: false,
        .workingColorSpace: NSNull(),
        .outputColorSpace: NSNull()
    ])
    private let video = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private let audioControl: LivePreviewAudioControl?
    private var audioConnected = false
    private var audioWatchdogScheduled = false
    private var audioBufferCount = 0
    /// 会话与输入延迟保存，供第一帧视频到达后再接音频。
    private var session: AVCaptureSession?
    private var input: AVCaptureDeviceInput?
    private let firstFrameTimeout: DispatchWorkItem
    private let watchdog: DispatchSourceTimer
    private var receivedFrame = false
    private var lastFrameAt: ContinuousClock.Instant = .now
    /// 结束标志由采集队列与工作线程共同读写，用锁保护避免数据竞争。
    private let finishedLock = NSLock()
    private var finishedFlag = false

    private var isFinished: Bool {
        finishedLock.lock()
        defer { finishedLock.unlock() }
        return finishedFlag
    }

    private func markFinished() {
        finishedLock.lock()
        finishedFlag = true
        finishedLock.unlock()
    }

    init(output: DeviceLiveFrames.Continuation, audio: LivePreviewAudioControl?) {
        self.output = output
        self.audioControl = audio
        let queue = DispatchQueue(label: "com.ipabuilder.device.video", qos: .userInitiated)
        self.queue = queue
        self.firstFrameTimeout = DispatchWorkItem { output.finish(throwing: CaptureFailure.firstFrame) }
        self.watchdog = DispatchSource.makeTimerSource(queue: queue)
        super.init()
        watchdog.schedule(deadline: .now() + 1, repeating: 1)
        watchdog.setEventHandler { [weak self] in self?.checkForStall() }
        // 立即 resume：未被 resume 的 source 在释放时会崩溃，且 checkForStall 已由
        // receivedFrame 守卫，首帧到达前不会误判。
        watchdog.resume()
    }

    func configure(_ session: AVCaptureSession, source: AVCaptureDevice, audioEnabled: Bool) throws {
        let input = try AVCaptureDeviceInput(device: source)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        // 混合输入可能改变手机声音路由。未主动选择 Mac 播放时只连接视频。
        if !audioEnabled {
            for port in input.ports where port.mediaType == .audio { port.isEnabled = false }
        }
        guard session.canAddInput(input) else { throw CaptureFailure.videoConnection }
        session.addInputWithNoConnections(input)
        video.alwaysDiscardsLateVideoFrames = true
        // 不指定 videoSettings，保留设备原生像素格式，避免采集端再做一次格式转换。
        video.videoSettings = nil
        guard session.canAddOutput(video) else { throw CaptureFailure.videoConnection }
        session.addOutputWithNoConnections(video)
        // 输入设备可能复用音视频。显式建立视频连接，避免系统自动选择其他媒体端口。
        guard let port = input.ports.first(where: { $0.mediaType == .video }) else {
            throw CaptureFailure.videoConnection
        }
        let connection = AVCaptureConnection(inputPorts: [port], output: video)
        guard session.canAddConnection(connection) else { throw CaptureFailure.videoConnection }
        session.addConnection(connection)
        // 优先直接选定设备最高分辨率格式：固定 .high 预设会把真机屏幕降采样，画面发虚。
        // macOS 没有 .inputPriority，直接设置 activeFormat 由设备输入生效。
        var appliedFormat = false
        if let best = Self.bestFormat(for: source) {
            do {
                try source.lockForConfiguration()
                source.activeFormat = best
                source.unlockForConfiguration()
                appliedFormat = true
                let dims = CMVideoFormatDescriptionGetDimensions(best.formatDescription)
                Self.logger.notice("实况采用 \(dims.width)×\(dims.height) 原生格式")
            } catch {
                Self.logger.error("实况切换原生格式失败：\(error.localizedDescription)")
            }
        }
        if !appliedFormat, session.canSetSessionPreset(.high) {
            session.sessionPreset = .high
        }
        self.session = session
        self.input = input
        video.setSampleBufferDelegate(self, queue: queue)

        // 音频端口必须与视频一起在会话启动前连接好。
        if audioEnabled {
            attachAudio(to: session, input: input)
        }
    }

    /// 在会话启动前把音频端口接好（实测这是唯一稳定的接入时机）。
    private func attachAudio(to session: AVCaptureSession, input: AVCaptureDeviceInput) {
        let authStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        if authStatus == .denied || authStatus == .restricted {
            LiveAudioLog.write("[attach] 麦克风权限被拒或受限，无法在 Mac 播放声音")
            NotificationCenter.default.post(
                name: .deviceLiveAudioNotice,
                object: audioControl,
                userInfo: [
                    "message": "麦克风权限未开启，无法在 Mac 播放真机声音。请在「系统设置 › 隐私与安全性 › 麦克风」勾选 IPA Builder。",
                    "needsPermission": true
                ]
            )
            return
        }
        guard let audioPort = input.ports.first(where: { $0.mediaType == .audio }) else {
            LiveAudioLog.write("[attach] 设备没有音频端口，端口列表=\(input.ports.map(\.mediaType.rawValue))")
            return
        }
        guard session.canAddOutput(audioOutput) else {
            LiveAudioLog.write("[attach] canAddOutput 失败")
            return
        }
        audioPort.isEnabled = true
        session.addOutputWithNoConnections(audioOutput)
        let audioConnection = AVCaptureConnection(inputPorts: [audioPort], output: audioOutput)
        guard session.canAddConnection(audioConnection) else {
            LiveAudioLog.write("[attach] canAddConnection 失败")
            return
        }
        session.addConnection(audioConnection)
        audioOutput.setSampleBufferDelegate(self, queue: audioQueue)
        audioConnected = true
        LiveAudioLog.write("[attach] 音频端口已在会话启动前连接")
        NotificationCenter.default.post(name: .deviceLiveAudioNotice, object: audioControl)
    }

    /// 端口已连接但系统迟迟不给缓冲时提示用户（区分权限不足与设备静音/锁屏）。
    private func scheduleAudioWatchdog() {
        guard audioConnected, !audioWatchdogScheduled else { return }
        audioWatchdogScheduled = true
        let check = DispatchWorkItem { [weak self] in
            guard let self, !self.isFinished, self.audioBufferCount == 0 else { return }
            // 用户主动静音时本来就不会调度缓冲，不能误报成系统没给音频。
            guard self.audioControl?.isEnabled != false else { return }
            let authStatus = AVCaptureDevice.authorizationStatus(for: .audio)
            let needsPermission = authStatus != .authorized
            LiveAudioLog.write("[audio] 端口已连接但 3 秒内没有任何音频缓冲（authStatus=\(authStatus.rawValue)）")
            let message = needsPermission
                ? "暂未收到设备音频。若需在 Mac 播放声音，请确认「系统设置 › 隐私与安全性 › 麦克风」已勾选 IPA Builder。"
                : "当前真机未输出声音（设备锁屏或静音状态属正常）。"
            NotificationCenter.default.post(
                name: .deviceLiveAudioNotice,
                object: self.audioControl,
                userInfo: [
                    "message": message,
                    "needsPermission": needsPermission
                ]
            )
        }
        audioQueue.asyncAfter(deadline: .now() + 3, execute: check)
    }

    /// 选择面积最大的、可实际出流的格式。
    ///
    /// 关键：iPhone 屏幕源会报告一个 0×0 且无帧率范围的占位格式（实测 macOS 27 + iPhone X），
    /// 把它赋给 `activeFormat` 会让会话直接失效。宽度/高度为 0 的格式必须全部丢弃，
    /// 此时保留系统默认预设即可——实测 .high 预设下出帧就是屏幕原生分辨率。
    private static func bestFormat(for source: AVCaptureDevice) -> AVCaptureDevice.Format? {
        let sized = source.formats.filter { format in
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return dims.width > 0 && dims.height > 0
        }
        guard !sized.isEmpty else { return nil }
        let live = sized.filter { format in
            format.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= 24 }
        }
        let candidates = live.isEmpty ? sized : live
        return candidates.max { lhs, rhs in
            let l = CMVideoFormatDescriptionGetDimensions(lhs.formatDescription)
            let r = CMVideoFormatDescriptionGetDimensions(rhs.formatDescription)
            return Int(l.width) * Int(l.height) < Int(r.width) * Int(r.height)
        }
    }

    func start(_ session: AVCaptureSession) throws {
        // 设备在 configure 与 start 之间被拔掉/锁屏时直接放弃，不要把半失效的音频单元拉起来。
        guard input?.device.isConnected != false else {
            throw CaptureFailure.interrupted
        }
        session.startRunning()
        guard session.isRunning else { throw CaptureFailure.interrupted }
        queue.asyncAfter(deadline: .now() + 5, execute: firstFrameTimeout)
    }

    func stop(_ session: AVCaptureSession) {
        markFinished()
        firstFrameTimeout.cancel()
        watchdog.cancel()
        video.setSampleBufferDelegate(nil, queue: nil)
        audioOutput.setSampleBufferDelegate(nil, queue: nil)
        LiveAudioLog.write("[stop] 开始拆除会话，audioConnected=\(audioConnected)")

        // 实测崩溃现场：直接 stopRunning 时 CMIO 会在音频单元仍挂着的情况下重建转换器
        // （`RebuildAudioConverter ... failed`），随后 CoreAudio IO 线程越界崩溃。
        // 正确顺序是：先把音频输出从会话上摘掉 → 再停会话 → 最后关播放引擎。
        // 先等待已经进入播放逻辑的音频回调退出，再拆除连接。
        audioQueue.sync {}
        if audioConnected {
            session.beginConfiguration()
            if let audioConnection = audioOutput.connection(with: .audio) {
                session.removeConnection(audioConnection)
            }
            session.removeOutput(audioOutput)
            session.commitConfiguration()
            LiveAudioLog.write("[stop] 音频输出已从会话移除")
        }

        if session.isRunning { session.stopRunning() }
        if audioConnected {
            LiveAudioOutput.shared.suspend()
        }
        self.session = nil
        self.input = nil
        LiveAudioLog.write("[stop] 会话已拆除")
    }

    /// 把采集到的 PCM 投递给进程级常驻播放引擎。
    ///
    /// 播放引擎不随会话销毁——实测每个会话新建/销毁引擎会在第三次重连后让
    /// CoreAudio IO 线程越界崩溃，因此引擎只启动一次、长期复用。
    private func play(_ sampleBuffer: CMSampleBuffer) {
        audioBufferCount += 1
        if audioBufferCount == 1 {
            NotificationCenter.default.post(name: .deviceLiveAudioNotice, object: audioControl)
            if let fd = CMSampleBufferGetFormatDescription(sampleBuffer),
               let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd),
               let format = AVAudioFormat(streamDescription: asbd) {
                LiveAudioLog.write("[buffer] 首个缓冲 format=\(format)")
            }
        }
        LiveAudioOutput.shared.enqueue(sampleBuffer)
    }

    /// 画面停更检测：会话仍在跑但帧不再到达时，主动结束流交由上层重连。
    ///
    /// 锁屏、Mac 休眠、USB 链路半断都属于这类「不报错但没画面」的情况，
    /// 若不处理界面会永久冻结在最后一帧。
    private func checkForStall() {
        guard receivedFrame, !isFinished else { return }
        guard lastFrameAt.duration(to: .now) > .seconds(Self.stallTimeout) else { return }
        markFinished()
        output.finish(throwing: CaptureFailure.stalled)
    }

    func captureOutput(_ captureOutput: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        if captureOutput === audioOutput {
            // 关闭声音时不再调度缓冲，避免静音期间积压旧音频。
            guard !isFinished, audioConnected, audioControl?.isEnabled == true else { return }
            play(sampleBuffer)
            return
        }
        guard !isFinished, let pixels = sampleBuffer.imageBuffer else { return }
        // 优先使用 VideoToolbox 零拷贝直出 IOSurface CGImage，省去每帧 12MB 级 RGBA 拷贝；
        // 极端像素格式不支持时无缝回退到无色彩转换的 CoreImage。
        var vtImage: CGImage?
        let frame: CGImage
        if VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &vtImage) == noErr,
           let zeroCopy = vtImage {
            frame = zeroCopy
        } else {
            let image = CIImage(cvPixelBuffer: pixels)
            guard let fallback = context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: nil) else {
                return
            }
            frame = fallback
        }
        if !receivedFrame {
            firstFrameTimeout.cancel()
            receivedFrame = true
            scheduleAudioWatchdog()
        }
        lastFrameAt = .now
        output.yield(frame)
    }

    deinit {
        watchdog.cancel()
    }
}
