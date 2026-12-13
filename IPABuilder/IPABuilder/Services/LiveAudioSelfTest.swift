#if DEBUG
import AVFoundation
import CoreAudio
import Foundation

/// 真机实况音频自检：`IPABuilder.app/Contents/MacOS/IPABuilder --live-audio-self-test`
///
/// 直接跑在应用进程内，因此使用的是应用真实的 TCC 身份与音频环境，
/// 能把「系统权限 / 设备音频流 / AVAudioEngine 输出」三段分别验证清楚。
enum LiveAudioSelfTest {
    static func runIfRequested() {
        if CommandLine.arguments.contains("--live-audio-teardown-test") {
            Thread {
                teardownStress()
                fflush(stdout)
                exit(0)
            }.start()
            return
        }
        guard CommandLine.arguments.contains("--live-audio-self-test") else { return }
        Thread {
            run()
            fflush(stdout)
            exit(0)
        }.start()
    }

    /// 反复「开实况 → 放音 → 停实况」，复现拆除路径的崩溃。
    private static func teardownStress() {
        print("=== TEARDOWN STRESS ===")
        let sem = DispatchSemaphore(value: 0)
        AVCaptureDevice.requestAccess(for: .audio) { _ in sem.signal() }
        _ = sem.wait(timeout: .now() + 10)
        _ = DeviceNativeScreenStream.screenSourceNames()
        guard let source = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external], mediaType: .muxed, position: .unspecified
        ).devices.first else {
            print("NO SOURCE")
            return
        }
        var device = ConnectedIOSDevice(
            identifier: "selftest", udid: "", name: source.localizedName, model: "Self Test",
            osVersion: "", transport: "wired", isAvailableNow: true,
            connectionState: .coreDeviceReady
        )
        device.ecid = ""

        for round in 0..<8 {
            let control = LivePreviewAudioControl(enabled: true)
            let stream = DeviceNativeScreenStream.frames(for: device, audio: control)
            let sessionDone = DispatchSemaphore(value: 0)
            let task = Task.detached {
                var frames = 0
                do {
                    for try await _ in stream {
                        frames += 1
                        if frames >= 60 { break }
                    }
                } catch {}
                sessionDone.signal()
            }
            _ = sessionDone.wait(timeout: .now() + 10)
            task.cancel()
            print("round \(round): 消费 60 帧后取消")
            sleep(1)
        }
        print("DONE no crash")
    }

    private static func run() {
        print("=== LIVE AUDIO SELF TEST ===")
        print("[TCC] camera:", AVCaptureDevice.authorizationStatus(for: .video).rawValue,
              "audio:", AVCaptureDevice.authorizationStatus(for: .audio).rawValue)

        let sem = DispatchSemaphore(value: 0)
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            print("[TCC] requestAccess(audio) ->", granted)
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 10)
        sleep(1)

        print("[OUTPUT] default device:", defaultOutputDeviceName())
        let engine = AVAudioEngine()
        print("[OUTPUT] engine mainMixer outputFormat:", engine.mainMixerNode.outputFormat(forBus: 0))
        print("[OUTPUT] engine outputNode outputFormat:", engine.outputNode.outputFormat(forBus: 0))

        // 必须先把系统级「允许屏幕采集设备」打开，否则发现结果为空（真实链路里由 findDevice 完成）。
        _ = DeviceNativeScreenStream.screenSourceNames()
        let sources = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external], mediaType: .muxed, position: .unspecified
        ).devices
        print("[CMIO] sources:", sources.map(\.localizedName))
        guard let source = sources.first else {
            print("[CMIO] NO SOURCE — unlock the phone and retry")
            return
        }

        // 1) 走真实实况链路：确认视频能出帧。
        var device = ConnectedIOSDevice(
            identifier: "selftest",
            udid: "",
            name: source.localizedName,
            model: "Self Test",
            osVersion: "",
            transport: "wired",
            isAvailableNow: true,
            connectionState: .coreDeviceReady
        )
        device.ecid = ""
        let control = LivePreviewAudioControl(enabled: true)
        let stream = DeviceNativeScreenStream.frames(for: device, audio: control)
        var frames = 0
        let deadline = Date().addingTimeInterval(5)
        let streamSem = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                for try await _ in stream {
                    frames += 1
                    if Date() > deadline { break }
                }
            } catch {
                print("[STREAM] error:", error.localizedDescription)
            }
            streamSem.signal()
        }
        _ = streamSem.wait(timeout: .now() + 8)
        print("[STREAM] video frames in 5s:", frames)

        // 2) 单独验证音频链路：连音频输出、统计缓冲与峰值、并实际播放。
        verifyAudioOnly(source: source)
    }

    /// 独立的音频链路验证，用来区分「系统不给音频」与「我们的播放没有出声」。
    private static func verifyAudioOnly(source: AVCaptureDevice) {
        let session = AVCaptureSession()
        guard let input = try? AVCaptureDeviceInput(device: source) else {
            print("[AUDIO] cannot create input")
            return
        }
        session.beginConfiguration()
        session.addInputWithNoConnections(input)
        let vout = AVCaptureVideoDataOutput()
        session.addOutputWithNoConnections(vout)
        if let port = input.ports.first(where: { $0.mediaType == .video }) {
            session.addConnection(AVCaptureConnection(inputPorts: [port], output: vout))
        }
        let aout = AVCaptureAudioDataOutput()
        var connected = false
        if let port = input.ports.first(where: { $0.mediaType == .audio }), session.canAddOutput(aout) {
            session.addOutputWithNoConnections(aout)
            let connection = AVCaptureConnection(inputPorts: [port], output: aout)
            if session.canAddConnection(connection) {
                session.addConnection(connection)
                connected = true
            }
        }
        session.commitConfiguration()
        print("[AUDIO] connected:", connected)

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        var buffers = 0
        var peak: Float = 0
        var started = false
        var startError: String?
        let queue = DispatchQueue(label: "selftest.audio")

        final class Receiver: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate,
                               AVCaptureVideoDataOutputSampleBufferDelegate {
            var onAudio: ((CMSampleBuffer) -> Void)?
            func captureOutput(_ o: AVCaptureOutput, didOutput sb: CMSampleBuffer, from c: AVCaptureConnection) {
                if o is AVCaptureAudioDataOutput { onAudio?(sb) }
            }
        }
        let receiver = Receiver()
        receiver.onAudio = { sb in
            buffers += 1
            guard let fd = CMSampleBufferGetFormatDescription(sb),
                  let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd),
                  let format = AVAudioFormat(streamDescription: asbd) else { return }
            let frameCount = AVAudioFrameCount(CMSampleBufferGetNumSamples(sb))
            guard frameCount > 0,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else { return }
            buffer.frameLength = frameCount
            guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
                sb, at: 0, frameCount: Int32(frameCount), into: buffer.mutableAudioBufferList
            ) == noErr else { return }
            if let data = buffer.floatChannelData {
                for ch in 0..<Int(buffer.format.channelCount) {
                    for i in 0..<Int(frameCount) { peak = max(peak, abs(data[ch][i])) }
                }
            }
            if !started {
                engine.attach(player)
                engine.connect(player, to: engine.mainMixerNode, format: format)
                engine.prepare()
                do {
                    try engine.start()
                    player.play()
                    started = true
                } catch {
                    startError = error.localizedDescription
                }
            }
            if started { player.scheduleBuffer(buffer) }
        }
        vout.setSampleBufferDelegate(receiver, queue: queue)
        aout.setSampleBufferDelegate(receiver, queue: queue)
        session.startRunning()
        sleep(6)
        print("[AUDIO] buffers in 6s:", buffers, "peak:", peak, "engine started:", started,
              "error:", startError ?? "-", "engineRunning:", engine.isRunning)
        player.stop()
        if engine.isRunning { engine.stop() }
        session.stopRunning()
    }

    private static func defaultOutputDeviceName() -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device
        ) == noErr else { return "?" }
        var nameAddress = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var name: CFString = "" as CFString
        var nameSize = UInt32(MemoryLayout<CFString>.size)
        let status = withUnsafeMutablePointer(to: &name) { pointer in
            AudioObjectGetPropertyData(device, &nameAddress, 0, nil, &nameSize, pointer)
        }
        return status == noErr ? "\(name) (id \(device))" : "id \(device)"
    }
}
#endif
