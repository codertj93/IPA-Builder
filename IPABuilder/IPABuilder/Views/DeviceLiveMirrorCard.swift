import SwiftUI

/// 实况画面在卡片中的几何尺寸。
///
/// 设备画面来自不同宽高比的 iPhone、iPad 或横屏会话；如果继续使用固定的手机机身尺寸，
/// iPad 和横屏画面会出现大面积黑边，竖屏 iPhone 又会被不必要地缩小。这里按原始像素比例计算显示区域，
/// 外层机身只保留固定的物理边框厚度。
nonisolated struct DeviceMirrorMetrics: Equatable {
    static let maximumDisplayWidth: CGFloat = 250
    static let maximumDisplayHeight: CGFloat = 530
    static let bezelInset: CGFloat = 20
    static let defaultIPhoneAspectRatio: CGFloat = 0.51
    static let defaultIPadAspectRatio: CGFloat = 0.75

    let displaySize: CGSize
    let outerSize: CGSize

    static func resolve(frameSize: CGSize?, model: String) -> DeviceMirrorMetrics {
        let fallbackRatio = model.localizedCaseInsensitiveContains("ipad")
            ? defaultIPadAspectRatio
            : defaultIPhoneAspectRatio
        let sourceRatio: CGFloat
        if let frameSize,
           frameSize.width > 0,
           frameSize.height > 0 {
            sourceRatio = frameSize.width / frameSize.height
        } else {
            sourceRatio = fallbackRatio
        }

        // 只做一次等比约束，避免横屏视频把卡片高度拉到不可用；异常尺寸回退到设备默认比例。
        let aspectRatio = sourceRatio.isFinite && sourceRatio > 0
            ? min(max(sourceRatio, 0.30), 2.40)
            : fallbackRatio
        let displayWidth = min(maximumDisplayWidth, maximumDisplayHeight * aspectRatio)
        let displayHeight = displayWidth / aspectRatio
        return DeviceMirrorMetrics(
            displaySize: CGSize(width: displayWidth, height: displayHeight),
            outerSize: CGSize(
                width: displayWidth + bezelInset,
                height: displayHeight + bezelInset
            )
        )
    }
}

/// 只有画面订阅逐帧变化，避免手势、机身和工具栏随每帧重新计算。
private struct DeviceVideoFrame: View {
    let store: DeviceLivePreviewStore

    var body: some View {
        if let frame = store.frame {
            Image(decorative: frame, scale: 1)
                .resizable()
                .interpolation(.high)
        }
    }
}

/// 真机画面的物理机身层。
///
/// 屏幕内容由原始捕获比例决定，机身只负责提供与屏幕等比的实体边框、侧键和顶部听筒区域；
/// 这样不会为了填充固定矩形而拉伸画面，也不会在屏幕左右留下人为黑边。
private struct DeviceHardwareChassis: View {
    let size: CGSize

    var body: some View {
        let cornerRadius = min(36, max(26, size.width * 0.125))
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.19, green: 0.20, blue: 0.23),
                            Color(red: 0.055, green: 0.06, blue: 0.075),
                            Color(red: 0.12, green: 0.125, blue: 0.15)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.38), Color.white.opacity(0.05), Color.white.opacity(0.20)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.3
                )
            RoundedRectangle(cornerRadius: max(18, cornerRadius - 5), style: .continuous)
                .strokeBorder(Color.black.opacity(0.65), lineWidth: 2.5)
                .padding(3)
        }
        .frame(width: size.width, height: size.height)
        .overlay(alignment: .trailing) {
            VStack(spacing: 6) {
                Capsule()
                    .fill(Color(red: 0.12, green: 0.13, blue: 0.16))
                    .frame(width: 3, height: size.height * 0.09)
                Capsule()
                    .fill(Color(red: 0.12, green: 0.13, blue: 0.16))
                    .frame(width: 3, height: size.height * 0.16)
            }
            .offset(x: 1.5)
        }
        .overlay(alignment: .leading) {
            Capsule()
                .fill(Color(red: 0.12, green: 0.13, blue: 0.16))
                .frame(width: 3, height: size.height * 0.12)
                .offset(x: -1.5, y: -size.height * 0.13)
        }
        .allowsHitTesting(false)
    }
}

/// 真机概览中的大尺寸实况画面卡。
///
/// 实况启动必须由用户明确触发；静态截屏是独立动作，不再作为“加载画面”的隐式副作用。
struct DeviceLiveMirrorCard: View {
    let device: ConnectedIOSDevice
    let displayName: String
    let previewStore: DeviceLivePreviewStore
    let latestScreenshot: DeviceScreenshotItem?
    let isCapturingScreenshot: Bool
    let onCaptureScreenshot: () -> Void
    let onOpenScreenshot: (DeviceScreenshotItem) -> Void
    let onOpenFullscreen: () -> Void
    var compactHeight = false

    @Environment(\.colorScheme) private var colorScheme

    private var fallbackImage: NSImage? {
        guard let path = latestScreenshot?.filePath else { return nil }
        return MediaCacheService.shared.deviceScreenshotImage(atPath: path)
    }

    var body: some View {
        VStack(spacing: 12) {
            header
            // 当可视区域装不下完整手机时，让操控与停止入口仍在首屏。
            if compactHeight { controls }
            screenSurface
            if !compactHeight { controls }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                .fill(
                    colorScheme == .dark
                        ? Color(red: 0.075, green: 0.085, blue: 0.115)
                        : Color(red: 0.975, green: 0.978, blue: 0.984)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.09), lineWidth: AppStroke.hairline)
        )
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        HStack(spacing: 8) {
            // 只展示设备本身的名称（「关于本机」里的名字）。型号与系统版本在右侧硬件表里已有，
            // 这里再写一行会造成同名/半空字段的重复。
            Text(displayName)
                .font(AppFont.bodySemibold)
                .lineLimit(1)

            Spacer(minLength: 8)
            liveStatusPill
        }
    }

    private var liveStatusPill: some View {
        Group {
            switch previewStore.phase {
            case .idle:
                if previewStore.idleImage != nil {
                    StatusPill(text: "当前画面", icon: "photo.fill", tint: .blue)
                } else if previewStore.isRefreshingIdlePreview {
                    StatusPill(text: "读取画面", icon: "arrow.triangle.2.circlepath", tint: .blue)
                } else {
                    StatusPill(text: "实况未开启", icon: "display", tint: .secondary)
                }
            case .starting:
                StatusPill(
                    text: device.connectionState == .usbLocked ? "等待解锁" : "正在连接实况",
                    icon: "arrow.triangle.2.circlepath",
                    tint: .blue
                )
            case let .live(width, height):
                StatusPill(
                    text: previewStore.framesPerSecond > 0
                        ? "实况 · \(previewStore.framesPerSecond) fps"
                        : "实况",
                    icon: "dot.radiowaves.left.and.right",
                    tint: previewStore.framesPerSecond > 0 ? .green : .orange
                )
                .help("画面分辨率 · \(width) × \(height)")
            case .unavailable:
                StatusPill(text: "实况不可用", icon: "exclamationmark.triangle.fill", tint: .orange)
            }
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var screenSurface: some View {
        let metrics = mirrorMetrics
        return Button(action: handleScreenTap) {
            ZStack {
                DeviceHardwareChassis(size: metrics.outerSize)

                if previewStore.frameSize != nil {
                    if previewStore.isFullscreenPresented {
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .fill(Color.black.opacity(0.88))
                            .frame(width: metrics.displaySize.width, height: metrics.displaySize.height)
                            .overlay {
                                VStack(spacing: 8) {
                                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                                        .font(.system(size: 20, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.75))
                                    Text("全屏实况查看中")
                                        .font(AppFont.caption)
                                        .foregroundStyle(.white.opacity(0.85))
                                }
                            }
                    } else {
                        previewImage(
                            DeviceVideoFrame(store: previewStore),
                            metrics: metrics,
                            isLiveVideo: true
                        )
                    }
                } else if let idleImage = previewStore.idleImage {
                    previewImage(
                        Image(nsImage: idleImage).resizable().interpolation(.high),
                        metrics: metrics,
                        bottomLabel: "当前画面 · 自动预览"
                    )
                } else if let fallbackImage {
                    previewImage(
                        Image(nsImage: fallbackImage).resizable().interpolation(.high),
                        metrics: metrics,
                        bottomLabel: "最近一次静态截屏 · 点击全屏"
                    )
                } else if !isPreviewConnecting, !previewStore.isRefreshingIdlePreview {
                    // 连接中/读取中由各自的遮罩显示进度文案，此处不能再画空态文案，否则两层文字会重叠。
                    emptyMirrorState(metrics: metrics)
                } else {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(Color.black.opacity(0.92))
                        .frame(width: metrics.displaySize.width, height: metrics.displaySize.height)
                }

                if previewStore.isRefreshingIdlePreview,
                   previewStore.frameSize == nil,
                   previewStore.idleImage == nil {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(Color.black.opacity(0.48))
                        .frame(width: metrics.displaySize.width, height: metrics.displaySize.height)
                        .overlay {
                            VStack(spacing: 9) {
                                ProgressView().controlSize(.small).tint(.white)
                                Text("正在读取当前画面")
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.white.opacity(0.84))
                            }
                        }
                }

                if case .starting = previewStore.phase {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(Color.black.opacity(0.48))
                        .frame(width: metrics.displaySize.width, height: metrics.displaySize.height)
                        .overlay {
                            VStack(spacing: 9) {
                                ProgressView().controlSize(.small).tint(.white)
                                Text(
                                    device.connectionState == .usbLocked
                                        ? "设备已锁定 · 解锁后自动连接"
                                        : "正在读取第一帧画面"
                                )
                                .font(AppFont.captionRegular)
                                .foregroundStyle(.white.opacity(0.84))
                            }
                        }
                }
            }
            .frame(width: metrics.outerSize.width, height: metrics.outerSize.height)
        }
        .buttonStyle(.plain)
        // 按钮禁用样式会改变整个标签的显示效果。只切换命中区域，保留原始像素。
        .allowsHitTesting(!isPreviewConnecting && !previewStore.isControlling)
        .accessibilityHidden(previewStore.isControlling)
        .overlay {
            if previewStore.isControlling {
                DevicePointerSurface(device: device, store: previewStore)
                    .frame(width: metrics.displaySize.width, height: metrics.displaySize.height)
            }
        }
        .help(previewStore.isControlling ? "点按或拖动以操控手机" : screenTapHelp)
        .accessibilityLabel("真机实况画面")
        .accessibilityValue(accessibilityState)
    }

    private func previewImage(
        _ image: some View,
        metrics: DeviceMirrorMetrics,
        bottomLabel: String? = nil,
        isLiveVideo: Bool = false
    ) -> some View {
        let showSyntheticIsland = device.usesDynamicIslandChassis
            && !isLiveVideo
            && metrics.displaySize.height > metrics.displaySize.width
        return image
            .scaledToFill()
            .frame(width: metrics.displaySize.width, height: metrics.displaySize.height)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(alignment: .top) {
                if showSyntheticIsland {
                    Capsule()
                        .fill(Color.black.opacity(0.92))
                        .frame(
                            width: min(44, metrics.displaySize.width * 0.20),
                            height: 9
                        )
                        .padding(.top, 7)
                }
            }
            .overlay(alignment: .bottom) {
                if let bottomLabel {
                    Text(bottomLabel)
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.white.opacity(0.88))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.62), in: Capsule())
                        .padding(.bottom, 12)
                }
            }
    }

    private func emptyMirrorState(metrics: DeviceMirrorMetrics) -> some View {
        VStack(spacing: 13) {
            Image(systemName: device.resolvedHandheldFamily.symbolName)
                .font(.system(size: 38, weight: .ultraLight))
                .foregroundStyle(Color.accentColor.opacity(0.92))
            VStack(spacing: 4) {
                Text("打开原生实况画面")
                    .font(AppFont.bodySemibold)
                    .foregroundStyle(.white.opacity(0.94))
                Text("通过 USB 在工作台中查看真机画面")
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.white.opacity(0.58))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: max(120, metrics.displaySize.width - 28))
            }

        }
        .frame(width: metrics.displaySize.width, height: metrics.displaySize.height)
        .background(
            LinearGradient(
                colors: [Color(red: 0.10, green: 0.14, blue: 0.22), Color(red: 0.04, green: 0.055, blue: 0.09)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
    }

    private var controls: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    if previewStore.isLive || previewStore.hasIntent {
                        previewStore.stop()
                        Task {
                            await previewStore.loadIdlePreviewIfNeeded(for: device, force: true)
                        }
                    } else {
                        previewStore.start(for: device)
                    }
                } label: {
                    Label(
                        liveButtonTitle,
                        systemImage: previewStore.isLive ? "stop.fill" : "play.rectangle.fill"
                    )
                    .font(AppFont.caption)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!device.supportsLiveStream && !previewStore.hasIntent)
                .help(liveButtonHelp)

                Button(action: onCaptureScreenshot) {
                    Label(isCapturingScreenshot ? "截屏中..." : (device.supportsCoreDeviceCommands ? "单次截屏" : "保存画面"), systemImage: "camera.fill")
                        .font(AppFont.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isCapturingScreenshot || isPreviewConnecting || (!device.supportsCoreDeviceCommands &&
                    (device.effectiveConnectionState != .legacyUSBConnected || !previewStore.isLive)))
                .help(device.supportsCoreDeviceCommands ? "获取系统截屏" : "开始实况后可保存当前画面")

                if previewStore.isLive {
                    Button {
                        previewStore.setAudioEnabled(!previewStore.isAudioEnabled, for: device)
                    } label: {
                        Image(systemName: previewStore.isAudioEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!previewStore.isAudioEnabled && previewStore.wiredControl.phase != .idle)
                    .accessibilityLabel(previewStore.isAudioEnabled ? "在 Mac 上静音" : "在 Mac 上播放")
                    .help(previewStore.isAudioEnabled ? "在 Mac 上静音" :
                            (previewStore.wiredControl.phase == .idle ? "重新连接实况并在 Mac 上播放声音，需要麦克风权限" : "请先切回仅观看，再开启 Mac 播放"))
                }
            }

            if previewStore.isLive {
                HStack(spacing: 10) {
                    if !previewStore.isFullscreenPresented {
                        WiredControlBar(device: device, displayName: displayName, store: previewStore)
                    }
                    Button(action: onOpenFullscreen) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("全屏查看实况")
                    .help("全屏查看实况")
                }
            } else if previewStore.frameSize != nil || previewStore.idleImage != nil {
                Button(action: onOpenFullscreen) {
                    Label(
                        previewStore.frameSize == nil ? "全屏查看当前画面" : "全屏查看实况",
                        systemImage: "arrow.up.left.and.arrow.down.right"
                    )
                        .font(AppFont.captionRegular)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            } else {
                Text(
                    previewStore.idlePreviewMessage
                        ?? (device.supportsCoreDeviceCommands ? "静态截屏仅在点击“单次截屏”时创建" : "开启实况后可保存画面")
                )
                    .font(AppFont.captionRegular)
                    .foregroundStyle(previewStore.idlePreviewMessage == nil ? Color.secondary : Color.orange)
            }

            if !previewStore.isLive {
                DeviceControlHelp(reason: device.controlBlockReason)
            }

            if let audioNotice = previewStore.audioNotice, previewStore.hasIntent {
                VStack(spacing: 6) {
                    Text(audioNotice)
                        .font(AppFont.captionRegular)
                        .foregroundStyle(previewStore.audioNoticeNeedsPermissionSettings ? Color.orange : Color.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    if previewStore.audioNoticeNeedsPermissionSettings {
                        Button("打开麦克风设置") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
            }

            if let notice = previewStore.wiredControl.lastNotice, previewStore.isControlling {
                Text(notice)
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if case let .unavailable(message) = previewStore.phase {
                Text(message)
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var isPreviewConnecting: Bool {
        if case .starting = previewStore.phase { return true }
        return false
    }

    private var liveButtonTitle: String {
        if isPreviewConnecting { return "取消连接" }
        return previewStore.isLive ? "停止实况" : "打开实况"
    }

    private var liveButtonHelp: String {
        if previewStore.hasIntent { return "停止刷新真机画面" }
        if !device.supportsLiveStream {
            if device.connectionState == .offline { return "设备未连接，无法开启实况" }
            return "实况仅支持 USB 有线连接"
        }
        return "在工作台中打开 USB 实况"
    }

    private var mirrorMetrics: DeviceMirrorMetrics {
        DeviceMirrorMetrics.resolve(
            frameSize: previewStore.frameSize ?? previewStore.idleImage.map(\.size) ?? fallbackImage?.size,
            model: device.model
        )
    }

    private var screenTapHelp: String {
        if previewStore.frameSize != nil {
            return "点击全屏查看真机实况画面"
        }
        if previewStore.idleImage != nil {
            return "点击全屏查看当前设备画面"
        }
        if latestScreenshot != nil {
            return "点击全屏查看 \(displayName) 的最近静态截屏"
        }
        return "点击连续查看真机画面"
    }

    private var accessibilityState: String {
        switch previewStore.phase {
        case .idle:
            if previewStore.idleImage != nil { return "显示当前设备画面" }
            if previewStore.isRefreshingIdlePreview { return "正在读取当前设备画面" }
            return "未开启"
        case .starting:
            return "正在连接"
        case let .live(width, height):
            return "实况运行中，分辨率 \(width) 乘 \(height)"
        case let .unavailable(message):
            return message
        }
    }

    private func handleScreenTap() {
        guard !isPreviewConnecting, !previewStore.isControlling else { return }
        if previewStore.frameSize != nil || previewStore.idleImage != nil {
            onOpenFullscreen()
        } else if let latestScreenshot {
            onOpenScreenshot(latestScreenshot)
        } else {
            previewStore.start(for: device)
        }
    }
}

/// 实况全屏查看弹窗。
struct DeviceLiveMirrorFullscreenSheet: View {
    let device: ConnectedIOSDevice
    let displayName: String
    let privacyMode: Bool
    let previewStore: DeviceLivePreviewStore

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.model.isEmpty ? displayName : device.model)
                        .font(AppFont.sectionTitle)
                    Text(previewStore.isLive ? "USB 实况" : (previewStore.hasIntent ? "等待连接" : "当前画面"))
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if previewStore.isLive, !privacyMode, let sourceName = previewStore.sourceName {
                    StatusPill(text: sourceName, icon: "display", tint: .green)
                }
                if previewStore.isLive {
                    WiredControlBar(device: device, displayName: displayName, store: previewStore)
                }
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Divider()

            ZStack {
                Color.black
                if previewStore.frameSize != nil {
                    DeviceVideoFrame(store: previewStore)
                        .scaledToFit()
                        .overlay {
                            if !previewStore.isLive {
                                Text("正在重新连接，画面已暂停")
                                    .padding(10).background(.black.opacity(0.75), in: Capsule())
                            }
                        }
                        .overlay {
                            if previewStore.isControlling {
                                DevicePointerSurface(device: device, store: previewStore)
                            }
                        }
                        .padding(24)
                } else if let idleImage = previewStore.idleImage {
                    Image(nsImage: idleImage)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .padding(24)
                } else if case let .unavailable(message) = previewStore.phase {
                    VStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 28))
                            .foregroundStyle(.orange)
                        Text(message)
                            .font(AppFont.secondary)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 420)
                    }
                } else {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text(
                            device.connectionState == .usbLocked
                                ? "设备已锁定 · 解锁后自动连接"
                                : "等待实况画面..."
                        )
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.colorScheme, .dark)
        }
        .frame(minWidth: 560, idealWidth: 760, maxWidth: .infinity,
               minHeight: 440, idealHeight: 820, maxHeight: .infinity)
        .onAppear { previewStore.isFullscreenPresented = true }
        .onDisappear { previewStore.isFullscreenPresented = false }
    }
}

/// 仅在用户主动请求操控且手机缺少兼容助手时展示安装说明。
struct DeviceHelperGuide: View {
    let deviceName: String
    let updating: Bool
    let cancel: () -> Void
    let approve: () -> Void

    private static let icon = Bundle.main.url(forResource: "USBControl", withExtension: "bundle")
        .flatMap { NSImage(contentsOf: $0.appendingPathComponent("Helper60@2x.png")) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if let icon = Self.icon {
                    Image(nsImage: icon).resizable().frame(width: 42, height: 42)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(updating ? "更新 IPA 助手" : "安装 IPA 助手").font(AppFont.sectionTitle)
                    Text(deviceName).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                }
            }
            Text(updating ? "将替换手机上的旧版操控助手，保留同一个应用。"
                          : "在这台手机上安装助手后，可直接在实况画面里点按、滑动和返回主屏幕。")
            Text("保持手机解锁，若提示信任开发者，请先核对身份。操控时 iOS 可能使屏幕变暗，点「仅观看」即可结束操控。")
                .foregroundStyle(.secondary)
            Divider()
            Text("仅观看、截图和全屏查看无需安装。")
            HStack {
                Button("仅观看", action: cancel).keyboardShortcut(.cancelAction)
                Spacer()
                Button(action: approve) {
                    Text(updating ? "更新并操控" : "安装并操控").padding(.horizontal, 10).padding(.vertical, 5)
                }
                .buttonStyle(TactilePrimaryButtonStyle(cornerRadius: 7))
            }
        }
        .font(AppFont.secondary)
        .multilineTextAlignment(.leading)
        .frame(width: 286, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(18)
    }
}

/// 在安装检查之前也可查看，打开指南不会启动助手或读取签名。
struct DeviceControlGuide: View {
    let reason: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("IPA 助手 · 操控指南").font(AppFont.sectionTitle)
            if let reason {
                Text(reason).foregroundStyle(.secondary)
                Divider()
                Text("在支持操控的设备上安装").font(AppFont.caption)
            }
            Label("用 USB 连接 iOS 17 或更高版本的手机，解锁并信任这台 Mac。", systemImage: "1.circle")
            Label("开启手机的开发者模式。请开发团队在 Mac 上准备包含这台手机的助手开发描述文件。", systemImage: "2.circle")
            Label("开始实况，点「操控手机」。首次使用时核对设备，再点「安装并操控」。已有兼容助手会直接连接。", systemImage: "3.circle")
            Label("在画面上点击或拖动，点「主屏幕」返回桌面。点「仅观看」结束操控。", systemImage: "4.circle")
            Divider()
            HStack {
                Text("仅观看无需安装。").foregroundStyle(.secondary)
                Spacer()
                Button("知道了") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .font(AppFont.secondary)
        .multilineTextAlignment(.leading)
        .frame(width: 300, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(18)
    }
}

/// 指南入口在预览、实况和全屏之间共用。
private struct DeviceControlHelp: View {
    let reason: String?
    @Environment(\.colorScheme) private var colorScheme
    @State private var presented = false

    var body: some View {
        Button { presented = true } label: {
            Label(reason == nil ? "操控指南" : "为何无法操控", systemImage: "questionmark.circle")
        }
        .controlSize(.small)
        .buttonStyle(.bordered)
        .popover(isPresented: $presented) {
            DeviceControlGuide(reason: reason)
                .environment(\.colorScheme, colorScheme)
                .preferredColorScheme(colorScheme)
        }
    }
}

/// 工作台和全屏共用操控会话，安装确认只在发起操作的视图出现。
private struct WiredControlBar: View {
    let device: ConnectedIOSDevice
    let displayName: String
    let store: DeviceLivePreviewStore
    @Environment(AppStore.self) private var appStore
    @State private var checking = false
    @State private var forceProfileReload = false
    @State private var initiated = false
    @State private var showDetails = false
    @State private var showKeyboardPopover = false
    @State private var keyboardText = ""
    @State private var teams: [String] = []

    private func connect(_ team: String, install: Bool = false) {
        guard device.controlBlockReason == nil, teams.contains(team) else { return }
        let hub = appStore.deviceHub
        let apps = DeviceWiredControl.orderedApps(hub.installedApps, processes: hub.runningProcesses)
        initiated = true
        store.startControl(for: device, team: team, apps: apps, install: install)
        showDetails = false
    }

    private func dismissDetails() {
        showDetails = false
        if !store.isControlling { store.stopControl() }
    }

    @ViewBuilder
    private var details: some View {
        switch store.wiredControl.phase {
        case let .needsInstall(team, updating):
            DeviceHelperGuide(deviceName: displayName, updating: updating, cancel: dismissDetails,
                              approve: { connect(team, install: true) })
        case let .failed(message):
            VStack(alignment: .leading, spacing: 12) {
                Text("暂时无法操控").font(AppFont.sectionTitle)
                Text(message).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("仅观看", action: dismissDetails)
                    Spacer()
                    Button("重试") { dismissDetails(); forceProfileReload = true; checking = true }
                }
            }.frame(width: 270).padding()
        default:
            VStack(alignment: .leading, spacing: 10) {
                if teams.isEmpty {
                    Text("未找到 IPA 助手的开发描述文件").font(AppFont.sectionTitle)
                    Text("请开发团队将这台手机的 UDID 加入助手的 iOS 开发描述文件，并在此 Mac 安装有效的描述文件和对应的开发证书。普通工程的描述文件不能代替。")
                        .fixedSize(horizontal: false, vertical: true)
                    Text("助手标识中的团队 ID 使用小写").foregroundStyle(.secondary)
                    Text("com.ipabuilder.devicecontrol.t<团队ID>.xctrunner")
                        .font(AppFont.code(11)).textSelection(.enabled)
                    HStack {
                        Button("复制 UDID") { ClipboardHelper.copy(device.udid) }
                        Spacer()
                        Button("仅观看", action: dismissDetails)
                        Button("重新检查") { dismissDetails(); forceProfileReload = true; checking = true }
                    }
                } else {
                    Text("选择操控助手的开发团队").font(AppFont.sectionTitle)
                    ForEach(teams, id: \.self) { team in
                        Button(team) { connect(team) }
                    }
                    Button("仅观看", action: dismissDetails)
                }
            }.frame(width: 320, alignment: .leading).padding()
        }
    }

    var body: some View {
        let session = store.wiredControl
        HStack(spacing: 6) {
            switch session.phase {
            case .starting:
                ProgressView().controlSize(.small)
                Text(session.progress)
                Button("取消") { store.stopControl() }
            case .active:
                if session.busy { ProgressView().controlSize(.small).help("手机正在响应") }
                Button("主屏幕") { store.sendHome(to: device) }.disabled(session.busy)
                Button {
                    showKeyboardPopover = true
                } label: {
                    Image(systemName: "keyboard")
                }
                .disabled(session.busy)
                .help("向真机当前焦点输入框发送文本")
                .accessibilityLabel("发送键盘文本")
                .popover(isPresented: $showKeyboardPopover, arrowEdge: .top) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("向真机输入文本")
                            .font(AppFont.bodySemibold)
                        Text("发送前请先在真机画面点击要输入的文本框。")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.secondary)
                        TextField("输入账号、链接或验证码...", text: $keyboardText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 240)
                            .onSubmit {
                                submitKeyboardText()
                            }
                        HStack {
                            Spacer()
                            Button("取消") { showKeyboardPopover = false }
                            Button("发送") { submitKeyboardText() }
                                .buttonStyle(.borderedProminent)
                                .disabled(keyboardText.isEmpty || session.busy)
                        }
                    }
                    .padding(14)
                    .environment(\.colorScheme, appStore.resolvedColorScheme)
                    .preferredColorScheme(appStore.resolvedColorScheme)
                }
                Menu {
                    Button {
                        store.sendSystemButton(.appSwitcher, to: device)
                    } label: {
                        Label("多任务切换", systemImage: "square.stack")
                    }
                    Divider()
                    Button {
                        store.sendSystemButton(.volumeUp, to: device)
                    } label: {
                        Label("音量 +", systemImage: "speaker.plus")
                    }
                    Button {
                        store.sendSystemButton(.volumeDown, to: device)
                    } label: {
                        Label("音量 -", systemImage: "speaker.minus")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderedButton)
                .disabled(session.busy)
                .help("更多真机快捷键（多任务 / 音量）")
                .accessibilityLabel("更多真机快捷键")
                Button("仅观看", systemImage: "eye") { store.stopControl() }
                    .help("结束操控并保留实况。60 秒不操作也会自动切回仅观看。")
                    .accessibilityLabel("结束操控，切回仅观看")
            case .idle, .failed, .needsInstall:
                if let reason = device.controlBlockReason {
                    Text("仅观看").foregroundStyle(.secondary)
                    DeviceControlHelp(reason: reason)
                } else {
                    Button {
                        if session.phase == .idle { checking = true }
                        else { showDetails = true }
                    } label: {
                        if checking { Text("正在检查手机") }
                        else if case .failed = session.phase { Label("连接帮助", systemImage: "exclamationmark.circle") }
                        else { Label("操控手机", systemImage: "cursorarrow.click") }
                    }
                    .disabled(checking)
                    .help("操控时 iOS 可能使手机屏幕变暗。点「仅观看」或 60 秒不操作即可结束操控。")
                    if !checking { DeviceControlHelp(reason: nil) }
                }
            }
        }
        .font(AppFont.captionRegular)
        .controlSize(.small)
        .buttonStyle(.bordered)
        .popover(isPresented: $showDetails) {
            details
                .environment(\.colorScheme, appStore.resolvedColorScheme)
                .preferredColorScheme(appStore.resolvedColorScheme)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            // 失焦仅取消未完成拖拽，保留操控会话（60 秒无操作仍会自动切回仅观看），
            // 避免切到 Xcode 或浏览器复制测试账号回来时重复建连。
            checking = false
            store.cancelActiveGesture()
        }
        .task(id: checking) {
            guard checking, device.controlBlockReason == nil else { return }
            let cached = appStore.localProvisioningProfiles
            let profiles: [ProvisioningProfileInfo]
            if !forceProfileReload, !cached.isEmpty {
                profiles = cached
            } else {
                profiles = await ProjectScanner.loadAllProvisioningProfiles()
            }
            forceProfileReload = false
            guard !Task.isCancelled, device.controlBlockReason == nil else { return }
            checking = false
            teams = DeviceWiredControl.localRunnerTeams(udid: device.udid, profiles: profiles)
            if teams.count == 1, let team = teams.first { connect(team) }
            else { showDetails = true }
        }
        .onChange(of: session.phase) { _, phase in
            switch phase {
            case .needsInstall, .failed:
                if initiated { showDetails = true }
                initiated = false
            case .idle, .active:
                initiated = false
                showDetails = false
            case .starting: break
            }
        }
        .onChange(of: showDetails) { _, visible in
            if !visible, case .needsInstall = session.phase { store.stopControl() }
        }
        .onChange(of: device.controlBlockReason) { _, reason in
            guard reason != nil else { return }
            checking = false
            showDetails = false
            initiated = false
            teams = []
            store.stopControl()
        }
        .onChange(of: device.physicalIdentityKey) { _, _ in
            checking = false
            forceProfileReload = false
            initiated = false
            showDetails = false
            showKeyboardPopover = false
            keyboardText = ""
            teams = []
        }
    }

    private func submitKeyboardText() {
        let payload = keyboardText
        guard !payload.isEmpty else { return }
        store.sendText(payload, to: device)
        keyboardText = ""
        showKeyboardPopover = false
    }
}

/// 手势坐标以实际视频区域为准，排除机身边框与全屏留白。
/// 同时在操控态监听触控板双指滚动/滚轮事件，映射为自然滑动手势，不干扰点按与拖动。
private struct DevicePointerSurface: View {
    let device: ConnectedIOSDevice
    let store: DeviceLivePreviewStore
    @State private var tracking = false

    var body: some View {
        GeometryReader { geometry in
            Color.clear.contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        let phase: DeviceInputService.Phase = tracking ? .move : .press
                        tracking = true
                        store.sendPointer(value.location, size: geometry.size, phase: phase, device: device)
                    }
                    .onEnded { value in
                        guard tracking else { return }
                        tracking = false
                        store.sendPointer(value.location, size: geometry.size, phase: .release, device: device)
                    })
                .overlay {
                    DeviceScrollWheelMonitor { point, dx, dy, size in
                        guard !tracking else { return }
                        store.sendScroll(at: point, deltaX: dx, deltaY: dy, size: size, device: device)
                    }
                }
        }
        .onDisappear { if tracking { store.cancelActiveGesture(); tracking = false } }
        .onExitCommand { store.stopControl() }
    }
}

/// 透传点击事件（`hitTest -> nil`），仅在鼠标悬停于画面区域内时捕获触控板/滚轮滚动并合帧提交。
private struct DeviceScrollWheelMonitor: NSViewRepresentable {
    let onScroll: (CGPoint, CGFloat, CGFloat, CGSize) -> Void

    func makeNSView(context: Context) -> ScrollMonitorNSView {
        let view = ScrollMonitorNSView()
        view.onScroll = onScroll
        return view
    }

    func updateNSView(_ nsView: ScrollMonitorNSView, context: Context) {
        nsView.onScroll = onScroll
    }

    static func dismantleNSView(_ nsView: ScrollMonitorNSView, coordinator: ()) {
        nsView.tearDownMonitor()
    }

    final class ScrollMonitorNSView: NSView {
        var onScroll: ((CGPoint, CGFloat, CGFloat, CGSize) -> Void)?
        private var monitor: Any?
        private var accumulatedX: CGFloat = 0
        private var accumulatedY: CGFloat = 0
        private var anchorPoint: CGPoint?
        private var flushWorkItem: DispatchWorkItem?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil {
                tearDownMonitor()
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self else { return event }
                return self.handleScroll(event)
            }
        }

        func tearDownMonitor() {
            flushWorkItem?.cancel()
            flushWorkItem = nil
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            accumulatedX = 0
            accumulatedY = 0
            anchorPoint = nil
        }

        private func handleScroll(_ event: NSEvent) -> NSEvent? {
            guard let win = window, event.window === win else { return event }
            let local = convert(event.locationInWindow, from: nil)
            guard bounds.width > 0, bounds.height > 0, bounds.contains(local) else { return event }
            // 忽略惯性收尾阶段，避免一次双指轻滑触发两次拖动。
            if !event.momentumPhase.isEmpty { return nil }
            let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1.0 : 24.0
            let dx = event.scrollingDeltaX * scale
            let dy = event.scrollingDeltaY * scale
            if anchorPoint == nil {
                anchorPoint = CGPoint(x: local.x, y: bounds.height - local.y)
            }
            accumulatedX += dx
            accumulatedY += dy

            if event.phase == .ended || event.phase == .cancelled {
                flushScroll()
            } else {
                flushWorkItem?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    self?.flushScroll()
                }
                flushWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: work)
            }
            return nil
        }

        private func flushScroll() {
            flushWorkItem?.cancel()
            flushWorkItem = nil
            let dx = accumulatedX
            let dy = accumulatedY
            let origin = anchorPoint ?? CGPoint(x: bounds.width * 0.5, y: bounds.height * 0.5)
            accumulatedX = 0
            accumulatedY = 0
            anchorPoint = nil
            guard bounds.width > 0, bounds.height > 0 else { return }
            onScroll?(origin, dx, dy, bounds.size)
        }
    }
}
