import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 真机概览在窄窗下改为上下排布，避免大尺寸实况卡挤压右侧双列硬件表。
nonisolated enum DeviceOverviewLayoutMode: Equatable {
    case sideBySide
    case stacked

    static let minimumSideBySideWidth: CGFloat = 860

    static func resolve(availableWidth: CGFloat) -> DeviceOverviewLayoutMode {
        availableWidth >= minimumSideBySideWidth ? .sideBySide : .stacked
    }
}

/// 根据可用宽度在“实况 + 硬件信息”双栏与上下堆叠之间切换。
private struct DeviceOverviewResponsiveLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        guard subviews.count >= 2 else { return .zero }
        let width = proposal.width ?? 900
        let mode = DeviceOverviewLayoutMode.resolve(availableWidth: width)
        let mirrorWidth = min(306, width)

        switch mode {
        case .sideBySide:
            let hardwareWidth = max(0, width - mirrorWidth - spacing)
            let mirrorSize = subviews[0].sizeThatFits(
                ProposedViewSize(width: mirrorWidth, height: nil)
            )
            let hardwareSize = subviews[1].sizeThatFits(
                ProposedViewSize(width: hardwareWidth, height: nil)
            )
            let contentHeight = max(mirrorSize.height, hardwareSize.height)
            return CGSize(
                width: width,
                height: contentHeight
            )
        case .stacked:
            let mirrorSize = subviews[0].sizeThatFits(
                ProposedViewSize(width: mirrorWidth, height: nil)
            )
            let hardwareSize = subviews[1].sizeThatFits(
                ProposedViewSize(width: width, height: nil)
            )
            return CGSize(
                width: width,
                height: mirrorSize.height + spacing + hardwareSize.height
            )
        }
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard subviews.count >= 2 else { return }
        let mode = DeviceOverviewLayoutMode.resolve(availableWidth: bounds.width)
        let mirrorWidth = min(306, bounds.width)

        switch mode {
        case .sideBySide:
            let hardwareWidth = max(0, bounds.width - mirrorWidth - spacing)
            let mirrorSize = subviews[0].sizeThatFits(
                ProposedViewSize(width: mirrorWidth, height: nil)
            )
            let hardwareSize = subviews[1].sizeThatFits(
                ProposedViewSize(width: hardwareWidth, height: nil)
            )
            let contentHeight = max(mirrorSize.height, hardwareSize.height)
            subviews[0].place(
                at: CGPoint(x: bounds.minX, y: bounds.minY),
                proposal: ProposedViewSize(width: mirrorWidth, height: contentHeight)
            )
            subviews[1].place(
                at: CGPoint(x: bounds.minX + mirrorWidth + spacing, y: bounds.minY),
                proposal: ProposedViewSize(width: hardwareWidth, height: contentHeight)
            )
        case .stacked:
            let mirrorSize = subviews[0].sizeThatFits(
                ProposedViewSize(width: mirrorWidth, height: nil)
            )
            subviews[0].place(
                at: CGPoint(
                    x: bounds.midX - mirrorSize.width / 2,
                    y: bounds.minY
                ),
                proposal: ProposedViewSize(width: mirrorWidth, height: nil)
            )
            subviews[1].place(
                at: CGPoint(
                    x: bounds.minX,
                    y: bounds.minY + mirrorSize.height + spacing
                ),
                proposal: ProposedViewSize(width: bounds.width, height: nil)
            )
        }
    }
}

/// 完整全屏「真机工作台」
/// 设计原则：
/// 1. 严格开源合规与隐私最小必要：仅保留开发交付必需的设备概览、开发包管理、截屏、崩溃符号化与描述文件治理（移除实时控制台监听，默认仅展示开发态应用）；
/// 2. 全宽对称网格布局：彻底消除左右不等高导致的瀑布流留白空洞，点对点严丝合缝；
/// 3. 零后台轮询耗电：依赖底层 IOKit 硬件热插拔回调，多台真机支持并排快切与并发批量装机。
struct DeviceWorkbenchView: View {
    @Bindable var store: AppStore
    @Environment(\.colorScheme) private var colorScheme

    enum WorkbenchSection: String, CaseIterable, Identifiable {
        case overview = "overview"
        case apps = "apps"
        case captureDiagnostics = "captureDiagnostics"

        var id: String { rawValue }

        var title: String {
            switch self {
            case .overview: return "设备概览"
            case .apps: return "应用管理"
            case .captureDiagnostics: return "截屏与排障"
            }
        }
    }

    enum AppListFilter: String, CaseIterable, Identifiable {
        case developer = "dev"
        case all = "all"

        var id: String { rawValue }

        var title: String {
            switch self {
            case .developer: return "工程与开发包"
            case .all: return "全部用户应用"
            }
        }
    }

    @State private var selectedSection: WorkbenchSection
    @State private var appFilter: AppListFilter
    private let disableAutoRefreshOnAppear: Bool

    init(
        store: AppStore,
        initialSection: WorkbenchSection = .overview,
        initialAppFilter: AppListFilter = .developer,
        disableAutoRefreshOnAppear: Bool = false
    ) {
        self.store = store
        self._selectedSection = State(initialValue: initialSection)
        self._appFilter = State(initialValue: initialAppFilter)
        self.disableAutoRefreshOnAppear = disableAutoRefreshOnAppear || !store.allowsAutomaticDeviceDiscovery
    }
    @State private var appSearchQuery: String = ""
    @State private var debouncedAppSearchQuery: String = ""
    @State private var crashSearchQuery: String = ""
    @State private var selectedBundleID: String = ""
    @State private var revealSerialNumber: Bool = false
    @State private var isWorkingAction: Bool = false
    @State private var isCapturingScreenshot: Bool = false
    @State private var fullscreenDevice: ConnectedIOSDevice?
    @State private var actionFeedback: (succeeded: Bool, text: String)? = nil
    @State private var blockedInstallIPAPath: String? = nil
    @State private var isDropTargeted: Bool = false
    @State private var showDeviceRoster = false

    // 截屏选中与全屏 Lightbox 预览
    @State private var selectedScreenshotID: UUID? = nil
    @State private var lightboxScreenshot: DeviceScreenshotItem? = nil

    // 一键真机 UDID 授权目标
    private struct DeviceAuthorizeTarget: Identifiable {
        let id = UUID()
        let device: ConnectedIOSDevice
        let projectID: UUID
        let projectName: String
        let bundleID: String
        let localIPAPath: String?
    }
    @State private var authorizeTarget: DeviceAuthorizeTarget? = nil

    // 开发包沙盒双向文件直通浏览器目标应用
    @State private var sandboxBrowserTarget: DeviceInstalledApp? = nil

    // 危险操作在确认前固定目标设备，防止确认期间热插拔或选中设备变化导致误操作。
    @State private var pendingDeviceAction: PendingDeviceAction? = nil
    @State private var pendingProfileRemoval: PendingProfileRemovalRequest? = nil

    // DeepLink 唤起状态
    @State private var deepLinkInput: String = ""
    @State private var newTemplateName: String = ""
    @State private var newTemplateURL: String = ""

    private var hub: DeviceHubStore { store.deviceHub }
    private var hasAppInventory: Bool {
        hub.primaryDevice?.supportsCoreDeviceCommands == true && hub.lastDetailsSyncedAt != nil &&
            hub.appInventoryDiagnostic?.failure == nil
    }
    private var livePreview: DeviceLivePreviewStore { hub.livePreview }
    private var onlineDevices: [ConnectedIOSDevice] { hub.availableDevices }
    private var batchInstallableDevices: [ConnectedIOSDevice] { hub.coreDeviceReadyDevices }
    private var activeOnlineDevice: ConnectedIOSDevice? {
        hub.primaryDevice
    }
    private var referenceOfflineDevice: ConnectedIOSDevice? {
        hub.devices.first(where: { !$0.isAvailableNow })
    }
    private var activeProjectBundleID: String {
        store.selectedProject?.lastScan?.bundleIdentifier ?? ""
    }
    private var latestProjectIPA: BuildRecord? {
        guard let pid = store.selectedProjectID else {
            return store.buildHistory.first {
                $0.status == .succeeded && $0.packagingType != .testFlight && store.fileAvailability.exists(atPath: $0.ipaPath)
            }
        }
        return store.buildHistory.first {
            $0.projectID == pid && $0.status == .succeeded && $0.packagingType != .testFlight && store.fileAvailability.exists(atPath: $0.ipaPath)
        }
    }

    private var developerAppsCount: Int {
        let bundleID = activeProjectBundleID
        return hub.installedApps.lazy.filter { $0.isDeveloperApp || $0.bundleIdentifier == bundleID }.count
    }

    private var filteredApps: [DeviceInstalledApp] {
        let base: [DeviceInstalledApp]
        switch appFilter {
        case .developer:
            let bundleID = activeProjectBundleID
            base = hub.installedApps.filter { $0.isDeveloperApp || $0.bundleIdentifier == bundleID }
        case .all:
            base = hub.installedApps
        }
        let q = debouncedAppSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return base }
        return base.filter {
            $0.name.localizedCaseInsensitiveContains(q) || $0.bundleIdentifier.localizedCaseInsensitiveContains(q)
        }
    }

    private var activeProjectInstalledApp: DeviceInstalledApp? {
        let bundleID = activeProjectBundleID
        guard !bundleID.isEmpty else { return nil }
        return hub.installedApps.first(where: { $0.bundleIdentifier == bundleID })
    }

    /// 远程进程控制不可用时的统一说明。
    ///
    /// iOS 16 及以下设备对 `devicectl device process` 一律返回 1014，能力本身不存在，
    /// 必须禁用按钮并说明原因，不能让用户点了才看到英文报错。
    private var remoteControlUnavailableReason: String {
        "该机型不支持远程启停与深链唤起（需 iOS 17 及以上、已开启开发者模式并解锁连接）。请在手机上直接操作。"
    }

    private var activeScreenshot: DeviceScreenshotItem? {
        let scopedScreenshots = activeDeviceScreenshots
        if let sel = selectedScreenshotID,
           let match = scopedScreenshots.first(where: { $0.id == sel }) {
            return match
        }
        return scopedScreenshots.first
    }

    private var activeDeviceScreenshots: [DeviceScreenshotItem] {
        guard let deviceID = activeOnlineDevice?.id else { return [] }
        return hub.screenshots(forDeviceID: deviceID)
    }

    private var filteredCrashLogs: [DeviceCrashLogItem] {
        let q = crashSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return hub.crashLogFiles }
        return hub.crashLogFiles.filter { $0.fileName.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        Group {
            if let device = activeOnlineDevice {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 14) {
                        if onlineDevices.count > 1 {
                            multiDeviceSwitcherBar(activeDevice: device)
                        }

                        onlineDeviceHeaderCard(device: device)

                        if !hub.batchInstallStatuses.isEmpty {
                            batchInstallProgressCard
                        }

                        if let fb = actionFeedback {
                            feedbackBanner(succeeded: fb.succeeded, text: fb.text)
                        }

                        sectionNavigationBar
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 20)

                    switch selectedSection {
                    case .overview:
                        GeometryReader { viewport in
                            ScrollView {
                                deviceOverviewSection(device: device, compactHeight: viewport.size.height < 740)
                                    .padding(.horizontal, 22)
                                    .padding(.bottom, 22)
                                    .frame(maxWidth: .infinity, alignment: .topLeading)
                            }
                        }
                    case .apps:
                        // 120Hz 虚拟化列表架构：固定视口尺寸的静止毛玻璃卡片 + 原生 AppKit NSTableView 复用 List，
                        // 彻底消灭 8,000pt 巨型移动 CABackdropLayer 与上百个常驻 NSButton 引发的滑动卡顿。
                        Group {
                            if device.supportsCoreDeviceCommands {
                                appManagerSection(device: device)
                            } else {
                                ContentUnavailableView {
                                    Label("当前连接无法读取应用列表", systemImage: "iphone")
                                } description: {
                                    Text(device.effectiveConnectionState == .legacyUSBConnected
                                         ? "应用管理需要 iOS 17 或更高版本。可返回概览观看实况或核验白名单。"
                                         : "请解锁手机并信任这台 Mac，然后刷新设备。")
                                } actions: {
                                    Button("返回概览") { selectedSection = .overview }
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        }
                            .padding(.horizontal, 22)
                            .padding(.bottom, 22)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    case .captureDiagnostics:
                        ScrollView {
                            captureAndDiagnosticsSection(device: device)
                                .padding(.horizontal, 22)
                                .padding(.bottom, 22)
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollView {
                    offlineFullPageCanvas
                        .padding(22)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedIPA(providers)
        }
        .overlay {
            if isDropTargeted, let dev = activeOnlineDevice {
                ZStack {
                    Color.green.opacity(0.14)
                    VStack(spacing: 10) {
                        Image(systemName: "iphone.and.arrow.forward")
                            .font(.system(size: 40))
                            .foregroundStyle(.green)
                        Text("松开鼠标立即安装到「\(DeviceHubService.displayName(for: dev, privacyMode: store.presentationPrivacyMode))」")
                            .font(AppFont.sectionTitle)
                        Text("支持直接拖入本地 .ipa 文件快速安装至当前在线物理真机")
                            .font(AppFont.secondary)
                            .foregroundStyle(.secondary)
                    }
                    .padding(30)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.green, style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                    )
                }
            }
        }
        .sheet(item: $lightboxScreenshot) { shot in
            DeviceScreenshotLightboxSheet(
                initialItem: shot,
                allItems: activeDeviceScreenshots,
                resolvedColorScheme: store.resolvedColorScheme,
                onCopy: { img in copyImageToPasteboard(img) },
                onSaveAs: { path in saveScreenshotFile(from: path) }
            )
        }
        .sheet(item: $authorizeTarget) { target in
            DeviceUDIDAuthorizeSheet(
                store: store,
                device: target.device,
                projectID: target.projectID,
                projectName: target.projectName,
                bundleID: target.bundleID,
                localIPAPath: target.localIPAPath
            )
            .environment(\.colorScheme, store.resolvedColorScheme)
            .preferredColorScheme(store.resolvedColorScheme)
        }
        .sheet(item: $fullscreenDevice) { device in
            DeviceLiveMirrorFullscreenSheet(
                device: device,
                displayName: DeviceHubService.displayName(for: device, privacyMode: store.presentationPrivacyMode),
                privacyMode: store.presentationPrivacyMode,
                previewStore: livePreview
            )
            .environment(store)
            .environment(\.colorScheme, store.resolvedColorScheme)
            .preferredColorScheme(store.resolvedColorScheme)
        }
        .alert(
            pendingDeviceAction?.title ?? "确认设备操作？",
            isPresented: Binding(
                get: { pendingDeviceAction != nil },
                set: { if !$0 { pendingDeviceAction = nil } }
            ),
            presenting: pendingDeviceAction
        ) { action in
            Button("取消", role: .cancel) {
                pendingDeviceAction = nil
            }
            Button(action.confirmTitle, role: .destructive) {
                executePendingDeviceAction(action)
            }
        } message: { action in
            Text(action.message)
        }
        .alert(
            pendingProfileRemoval?.title ?? "确认移除描述文件？",
            isPresented: Binding(
                get: { pendingProfileRemoval != nil },
                set: { if !$0 { pendingProfileRemoval = nil } }
            ),
            presenting: pendingProfileRemoval
        ) { request in
            Button("取消", role: .cancel) {
                pendingProfileRemoval = nil
            }
            Button(request.confirmTitle, role: .destructive) {
                executeProfileRemoval(request)
            }
        } message: { request in
            Text(
                request.profiles.count == 1
                    ? "将从「\(request.scope.deviceName)」移除描述文件「\(request.profiles[0].name)」，此操作不可撤销。"
                    : "将从「\(request.scope.deviceName)」移除 \(request.profiles.count) 个描述文件，此操作不可撤销。"
            )
        }
        .onAppear {
            hub.isWorkbenchVisible = true
            if selectedBundleID.isEmpty {
                selectedBundleID = activeProjectBundleID
            }
            if selectedScreenshotID == nil {
                selectedScreenshotID = activeOnlineDevice.flatMap {
                    hub.latestScreenshot(forDeviceID: $0.id)
                }?.id
            }
            guard !disableAutoRefreshOnAppear else { return }
            Task {
                await hub.refreshDevices(force: !hub.hasCompletedInitialScan, silent: true)
                await hub.loadDetailsForSelectedDevice(force: false)
                if selectedSection == .overview, let device = activeOnlineDevice {
                    await livePreview.loadIdlePreviewIfNeeded(for: device)
                }
            }
        }
        .onDisappear {
            hub.isWorkbenchVisible = false
            livePreview.stop()
        }
        .onChange(of: livePreview.isLive) { _, live in
            guard live, let device = activeOnlineDevice,
                  device.connectionState == .usbUnverified || device.connectionState == .usbLocked else { return }
            Task { await hub.refreshDevices(silent: true, minInterval: 0) }
        }
        .onChange(of: hub.selectedDeviceID) { _, _ in
            fullscreenDevice = nil
            revealSerialNumber = false
            lightboxScreenshot = nil
            actionFeedback = nil
            appSearchQuery = ""
            debouncedAppSearchQuery = ""
            crashSearchQuery = ""
            selectedScreenshotID = activeOnlineDevice.flatMap {
                hub.latestScreenshot(forDeviceID: $0.id)
            }?.id
            if !disableAutoRefreshOnAppear, selectedSection == .overview, let device = activeOnlineDevice {
                Task {
                    await livePreview.loadIdlePreviewIfNeeded(for: device)
                }
            }
        }
        .onChange(of: selectedSection) { _, newSection in
            guard !disableAutoRefreshOnAppear, newSection == .overview, let device = activeOnlineDevice else {
                livePreview.stop()
                return
            }
            Task {
                await livePreview.loadIdlePreviewIfNeeded(for: device)
            }
        }
        .task(id: appSearchQuery) {
            if appSearchQuery.isEmpty {
                debouncedAppSearchQuery = ""
                return
            }
            try? await Task.sleep(for: .milliseconds(60))
            if !Task.isCancelled {
                debouncedAppSearchQuery = appSearchQuery
            }
        }
        .sheet(item: $sandboxBrowserTarget) { app in
            if let dev = activeOnlineDevice {
                DeviceSandboxBrowserSheet(
                    device: dev,
                    displayName: DeviceHubService.displayName(for: dev, privacyMode: store.presentationPrivacyMode),
                    app: app,
                    resolvedColorScheme: store.resolvedColorScheme,
                    onExportAllDocuments: {
                        exportDocumentsSandbox(bundleID: app.bundleIdentifier, device: dev)
                    },
                    onNotify: { msg in
                        store.showToast(msg)
                    }
                )
            }
        }
        .onChange(of: activeProjectBundleID) { _, newBundleID in
            if !newBundleID.isEmpty {
                selectedBundleID = newBundleID
            }
        }
    }

    // MARK: - Multi-Device Horizontal Switcher Bar + Batch Concurrent Install

    private func multiDeviceSwitcherBar(activeDevice: ConnectedIOSDevice) -> some View {
        SurfaceCard(padding: 12) {
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 8, height: 8)
                    Text("已连接 \(onlineDevices.count) 台真机")
                        .font(AppFont.bodySemibold)
                }
                .fixedSize()

                if onlineDevices.count <= 4 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(onlineDevices) { dev in
                                deviceSwitcherChip(dev, activeDevice: activeDevice)
                            }
                        }
                    }
                } else {
                    HStack(spacing: 8) {
                        deviceSwitcherChip(activeDevice, activeDevice: activeDevice)

                        Button {
                            showDeviceRoster = true
                        } label: {
                            Label("全部 \(onlineDevices.count) 台", systemImage: "list.bullet.rectangle")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                        .help("搜索并切换全部在线真机")
                    }
                    Spacer(minLength: 8)
                }

                Menu {
                    if let latest = latestProjectIPA, let ipaPath = latest.ipaPath {
                        Button {
                            runBatchInstall(ipaPath: ipaPath, displayLabel: "\(latest.projectName) v\(latest.version)")
                        } label: {
                            Label("批量安装最新产物（\(latest.ipaFileName)）", systemImage: "shippingbox.fill")
                        }
                    }
                    Button {
                        chooseAndBatchInstallLocalIPA()
                    } label: {
                        Label("选择本地 .ipa 安装到全部 \(batchInstallableDevices.count) 台可直装真机…", systemImage: "doc.badge.plus")
                    }
                } label: {
                    Label(
                        hub.isBatchInstalling
                            ? "正在并发安装…"
                            : "批量装机 (\(batchInstallableDevices.count) 台可直装)",
                        systemImage: "square.stack.3d.down.forward.fill"
                    )
                }
                .menuStyle(.borderedButton)
                .controlSize(.small)
                .fixedSize()
                .disabled(hub.isBatchInstalling || store.isInstallingToDevice || isWorkingAction || batchInstallableDevices.isEmpty)
            }
        }
        .popover(isPresented: $showDeviceRoster, arrowEdge: .top) {
            DeviceRosterPopover(
                store: store,
                onSelect: { deviceID in
                    hub.selectDevice(deviceID)
                    showDeviceRoster = false
                },
                onBatchInstall: {
                    showDeviceRoster = false
                    chooseAndBatchInstallLocalIPA()
                }
            )
            .frame(width: 440, height: 560)
            .environment(\.colorScheme, store.resolvedColorScheme)
            .preferredColorScheme(store.resolvedColorScheme)
        }
    }

    private func deviceSwitcherChip(
        _ device: ConnectedIOSDevice,
        activeDevice: ConnectedIOSDevice
    ) -> some View {
        let isSelected = device.id == activeDevice.id
        let name = DeviceHubService.displayName(
            for: device,
            privacyMode: store.presentationPrivacyMode
        )
        return Button {
            hub.selectDevice(device.id)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: device.resolvedHandheldFamily.symbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(
                        isSelected
                            ? store.accentPalette.readableForeground(for: colorScheme)
                            : Color.secondary
                    )
                VStack(alignment: .leading, spacing: 1) {
                    Text(name)
                        .font(AppFont.ui(12, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(device.osVersion.isEmpty ? "" : "iOS \(device.osVersion) · ")\(device.transportLabel)")
                        .font(AppFont.code(10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                    .fill(
                        isSelected
                            ? store.accentPalette.color.opacity(colorScheme == .dark ? 0.22 : 0.12)
                            : Color.primary.opacity(0.04)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? store.accentPalette.color.opacity(0.45)
                            : Color.primary.opacity(0.08),
                        lineWidth: isSelected ? 1.2 : AppStroke.hairline
                    )
            )
        }
        .buttonStyle(.plain)
    }

    private var batchInstallProgressCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(hub.isBatchInstalling ? "多设备并发装机进度" : "多设备批量装机结果")
                        .font(AppFont.bodySemibold)
                    Spacer()
                    if !hub.isBatchInstalling {
                        Button("关闭") {
                            hub.batchInstallStatuses.removeAll()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 8) {
                    ForEach(batchInstallableDevices) { dev in
                        if let st = hub.batchInstallStatuses[dev.id] {
                            let isOK = st.contains("成功") || st.contains("✅")
                            let isFail = st.contains("失败") || st.contains("❌")
                            HStack(spacing: 8) {
                                Image(systemName: isOK ? "checkmark.circle.fill" : (isFail ? "xmark.octagon.fill" : "arrow.triangle.2.circlepath"))
                                    .foregroundStyle(isOK ? .green : (isFail ? .red : .blue))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(DeviceHubService.displayName(for: dev, privacyMode: store.presentationPrivacyMode))
                                        .font(AppFont.caption)
                                        .lineLimit(1)
                                    Text(st)
                                        .font(AppFont.code(10))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                        }
                    }
                }
            }
        }
    }

    // MARK: - Top Online Device Hero Header

    private func onlineDeviceHeaderCard(device: ConnectedIOSDevice) -> some View {
        let displayName = DeviceHubService.displayName(for: device, privacyMode: store.presentationPrivacyMode)
        return SurfaceCard(padding: 18) {
            HStack(spacing: 14) {
                ZStack(alignment: .bottomTrailing) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.green.opacity(colorScheme == .dark ? 0.20 : 0.13))
                        .frame(width: 46, height: 46)
                    Image(systemName: device.resolvedHandheldFamily.symbolName)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(colorScheme == .dark ? Color(red: 0.36, green: 0.92, blue: 0.62) : Color(red: 0.05, green: 0.56, blue: 0.32))
                        .frame(width: 46, height: 46)
                    Circle()
                        .fill(Color.green)
                        .frame(width: 10, height: 10)
                        .overlay(Circle().stroke(colorScheme == .dark ? Color.black : Color.white, lineWidth: 1.6))
                        .offset(x: 2, y: 2)
                }

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(displayName)
                            .font(AppFont.display(18, weight: .bold))
                            .lineLimit(1)
                            .help(displayName)

                        StatusPill(text: device.transportLabel, icon: device.transport == "wired" ? "cable.connector" : "wifi", tint: device.supportsCoreDeviceCommands ? .green : .orange)
                        if !device.osVersion.isEmpty {
                            StatusPill(text: "iOS \(device.osVersion)", tint: .blue)
                        }
                        if device.developerModeDisabled {
                            StatusPill(text: "未开开发者模式", icon: "exclamationmark.triangle.fill", tint: .orange)
                        } else if device.supportsCoreDeviceCommands && hub.isDeviceLocked == true {
                            StatusPill(text: "已锁屏", icon: "lock.fill", tint: .orange)
                        }
                    }

                    HStack(spacing: 8) {
                        Text("UDID:")
                            .font(AppFont.caption)
                            .foregroundStyle(.tertiary)
                        Text(DeviceHubService.displayUDID(for: device, privacyMode: store.presentationPrivacyMode))
                            .font(AppFont.code(11.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Button {
                            ClipboardHelper.copy(device.udid)
                            store.showToast("已复制完整设备 UDID")
                        } label: {
                            Label("复制 UDID", systemImage: "doc.on.doc")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()

                        Button {
                            let card = DeviceHubService.deviceRegistrationSummary(for: device, privacyMode: store.presentationPrivacyMode)
                            ClipboardHelper.copy(card)
                            store.showToast("已复制设备登记信息卡片（含型号、系统与 UDID）")
                        } label: {
                            Label("登记卡", systemImage: "person.text.rectangle")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                        .help("一键复制设备名、型号、iOS 版本与 UDID，方便直接发送给管理员登记白名单")
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 7) {
                    Button {
                        chooseAndInstallLocalIPA(to: device)
                    } label: {
                        Label("安装 IPA", systemImage: "iphone.and.arrow.forward")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(isWorkingAction || !device.supportsCoreDeviceCommands)

                    Button {
                        triggerScreenshotCapture(openDiagnostics: !livePreview.hasIntent)
                    } label: {
                        Label(isCapturingScreenshot ? "截屏中…" : (device.supportsCoreDeviceCommands ? "截屏" : "保存画面"), systemImage: "camera.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(isWorkingAction || (!device.supportsCoreDeviceCommands &&
                        (!device.supportsLiveStream || !livePreview.isLive)))
                    .help(device.supportsCoreDeviceCommands ? "获取系统截屏" : "在设备概览开启实况后保存画面")

                    Button {
                        syncMacPasteboardToDevice(device)
                    } label: {
                        Label("剪贴板", systemImage: "doc.on.clipboard")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(isWorkingAction || !device.supportsCoreDeviceCommands)
                    .help(device.supportsCoreDeviceCommands ? "将当前 Mac 剪贴板文本直接发送到手机剪贴板" : "当前连接不支持同步剪贴板")

                    Button {
                        Task {
                            await hub.refreshDevices(force: true, silent: false)
                            await hub.loadDetailsForSelectedDevice()
                        }
                    } label: {
                        if hub.isScanning || hub.isLoadingDeviceDetails {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(hub.isScanning)
                    .help("重新读取设备信息、应用与描述文件")

                    Menu {
                        Button {
                            exportAppleDevicesTSV(devices: onlineDevices)
                        } label: {
                            Label(
                                onlineDevices.count > 1 ? "导出全部 \(onlineDevices.count) 台 Apple 设备登记表 (.txt)…" : "导出 Apple 设备登记表 (.txt)…",
                                systemImage: "square.and.arrow.up"
                            )
                        }
                        Button {
                            openSystemConsoleApp()
                        } label: {
                            Label("打开 macOS 系统控制台 (Console.app)", systemImage: "terminal")
                        }
                        Button {
                            gatherDeviceSysdiagnose(device: device)
                        } label: {
                            Label("拉取 Sysdiagnose 诊断包…", systemImage: "stethoscope")
                        }
                        .disabled(isWorkingAction || !device.supportsCoreDeviceCommands)
                        Divider()
                        Button(role: .destructive) {
                            pendingDeviceAction = PendingDeviceAction(
                                scope: DeviceActionScope(device: device),
                                kind: .reboot
                            )
                        } label: {
                            Label("重启此真机…", systemImage: "power")
                        }.disabled(isWorkingAction || !device.supportsCoreDeviceCommands)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderedButton)
                    .controlSize(.small)
                    .fixedSize()
                    .help("更多设备操作")
                }
            }
        }
    }

    /// 管理通道未建立时仅显示设备上报的信息和本地可完成的操作。
    private func basicDeviceDetails(_ device: ConnectedIOSDevice) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 0) {
                specLedgerDoubleRow(
                    leftLabel: "产品型号", leftValue: device.productType.isEmpty ? device.model : device.productType,
                    rightLabel: "处理器", rightValue: device.chipDisplayName
                )
                specLedgerSerialAndWhitelistRow(device: device)
                if !device.ecid.isEmpty && !store.presentationPrivacyMode {
                    specLedgerDoubleRow(leftLabel: "ECID", leftValue: device.ecid,
                                        rightLabel: "连接", rightValue: device.transportLabel)
                }
            }
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: AppRadius.innerCard))
            if let reason = device.controlBlockReason {
                Label(reason, systemImage: "info.circle")
                    .font(AppFont.secondary)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if device.effectiveConnectionState == .legacyUSBConnected {
                HStack {
                    Label("已保存 \(activeDeviceScreenshots.count) 张画面", systemImage: "photo.on.rectangle")
                    Spacer()
                    Button("查看画廊") { selectedSection = .captureDiagnostics }
                        .disabled(activeDeviceScreenshots.isEmpty)
                        .controlSize(.small)
                }
                .font(AppFont.caption)
            }
        }
    }

    @ViewBuilder
    private func managedDeviceDetails(_ device: ConnectedIOSDevice) -> some View {
        deviceSummaryMetrics(device)

        // 双列 8 行高密属性表（16 项真实官方 devicectl 指标）
        VStack(spacing: 0) {
            specLedgerDoubleRow(
                leftLabel: "系统版本",
                leftValue: device.osVersion.isEmpty ? "未读取" : device.osBuildVersion.isEmpty ? "iOS \(device.osVersion)" : "iOS \(device.osVersion) (\(device.osBuildVersion))",
                rightLabel: "系统完整性",
                rightValue: device.systemIntegrityLabel,
                rightTint: device.isSystemReadOnly ? .green : .orange
            )
            specLedgerDoubleRow(
                leftLabel: "产品型号",
                leftValue: device.productType.isEmpty ? (device.model.isEmpty ? "--" : device.model) : "\(device.model) (\(device.productType))",
                rightLabel: "产线状态",
                rightValue: device.isProductionFused ? "量产正式机" : "工程开发机"
            )
            specLedgerDoubleRow(
                leftLabel: "主板代号",
                leftValue: device.hardwareModel.isEmpty ? "--" : device.hardwareModel,
                rightLabel: "开发者模式",
                rightValue: device.developerModeDisabled ? "未开启" : "已开启",
                rightTint: device.developerModeDisabled ? .orange : .green
            )
            specLedgerDoubleRow(
                leftLabel: "处理器芯片",
                leftValue: device.chipDisplayName,
                rightLabel: "DDI 调试镜像",
                rightValue: device.ddiServicesAvailable ? "已就绪" : "待挂载",
                rightTint: device.ddiServicesAvailable ? .green : .orange
            )
            specLedgerDoubleRow(
                leftLabel: "机身容量",
                leftValue: device.formattedStorageCapacity.isEmpty ? "--" : device.formattedStorageCapacity,
                rightLabel: "配对与解锁",
                rightValue: device.pairingAndLockLabel,
                rightTint: device.supportsCoreDeviceCommands ? .green : .orange
            )
            specLedgerDoubleRow(
                leftLabel: "交互硬件",
                leftValue: device.hardwareFeaturesLabel,
                rightLabel: "调试隧道",
                rightValue: device.tunnelSummaryLabel
            )
            specLedgerSerialAndWhitelistRow(device: device)
            specLedgerECIDAndAssetsRow(device: device)
        }
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: AppStroke.hairline)
        )
    }

    private func deviceSummaryMetrics(_ device: ConnectedIOSDevice) -> some View {
        HStack(spacing: 9) {
            deviceMetricTile(
                icon: "gearshape.2.fill",
                label: "系统",
                value: device.osVersion.isEmpty ? "未读取" : "iOS \(device.osVersion)",
                tint: .blue
            )
            deviceMetricTile(
                icon: "internaldrive.fill",
                label: "容量",
                value: device.formattedStorageCapacity.isEmpty ? "--" : device.formattedStorageCapacity,
                tint: .teal
            )
            deviceMetricTile(
                icon: device.transport == "wired" ? "cable.connector" : "wifi",
                label: "连接",
                value: device.transportLabel,
                tint: .green
            )
            deviceMetricTile(
                icon: "checkmark.shield.fill",
                label: "安全",
                value: device.isSystemReadOnly ? "只读系统" : "可写系统",
                tint: device.isSystemReadOnly ? .green : .orange
            )
        }
    }

    /// 设备概览右栏的真实会话摘要。
    ///
    /// 左栏机身高度由完整屏幕比例决定，右栏不能只放一组静态属性后留下大块空白；
    /// 这里使用当前设备缓存中的真实应用、截屏、崩溃与同步时间填满可用高度，并提供相邻工作流入口。
    private func deviceSessionSummary(device: ConnectedIOSDevice) -> some View {
        let synced = hub.lastDetailsSyncedAt != nil
        return VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack(spacing: 8) {
                Label("本次会话概览", systemImage: "rectangle.3.group")
                    .font(AppFont.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button {
                    Task {
                        await hub.loadDetailsForSelectedDevice()
                        await livePreview.loadIdlePreviewIfNeeded(for: device, force: true)
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("刷新设备详情与当前画面")
            }

            HStack(spacing: 0) {
                deviceSessionFact(
                    icon: "square.stack.3d.up.fill",
                    label: "应用",
                    value: hasAppInventory ? "\(hub.installedApps.count) 项" : "未读取",
                    tint: .blue
                )
                Divider().frame(height: 25)
                deviceSessionFact(
                    icon: "photo.on.rectangle",
                    label: "截屏",
                    value: "\(activeDeviceScreenshots.count) 张",
                    tint: .teal
                )
                Divider().frame(height: 25)
                deviceSessionFact(
                    icon: "exclamationmark.triangle.fill",
                    label: "崩溃日志",
                    value: synced ? ("\(hub.crashLogFiles.count) 条") : "未读取",
                    tint: .orange
                )
                Divider().frame(height: 25)
                deviceSessionFact(
                    icon: "clock.arrow.circlepath",
                    label: "最近同步",
                    value: hub.lastDetailsSyncedAt.map { AppDateFormat.formatTime($0) } ?? "等待同步",
                    tint: .secondary
                )
            }

            Divider()

            HStack(spacing: 0) {
                deviceSessionFact(
                    icon: "hammer.fill",
                    label: "开发应用",
                    value: hasAppInventory ? "\(developerAppsCount) 项" : "未读取",
                    tint: .purple
                )
                Divider().frame(height: 25)
                deviceSessionFact(
                    icon: "play.circle.fill",
                    label: "运行中",
                    value: synced ? ("\(hub.runningProcesses.count) 个") : "未读取",
                    tint: .green
                )
                Divider().frame(height: 25)
                deviceSessionFact(
                    icon: "person.text.rectangle.fill",
                    label: "描述文件",
                    value: synced ? ("\(hub.installedProfiles.count) 份") : "未读取",
                    tint: .orange
                )
                Divider().frame(height: 25)
                deviceSessionFact(
                    icon: "shippingbox.fill",
                    label: "当前工程",
                    value: hasAppInventory ? (activeProjectInstalledApp?.version ?? "未安装") : "未读取",
                    tint: .secondary
                )
            }

            HStack(spacing: 8) {
                Button("应用管理") {
                    selectedSection = .apps
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button("截屏与排障") {
                    selectedSection = .captureDiagnostics
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Spacer(minLength: 8)
                Text("会话数据仅本次运行保留")
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: AppStroke.hairline)
        )
    }

    private func deviceSessionFact(
        icon: String,
        label: String,
        value: String,
        tint: Color
    ) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(value)
                    .font(AppFont.ui(11.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func deviceMetricTile(
        icon: String,
        label: String,
        value: String,
        tint: Color
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 24, height: 24)
                .background(tint.opacity(colorScheme == .dark ? 0.16 : 0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

            VStack(alignment: .leading, spacing: 1.5) {
                Text(label)
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(value)
                    .font(AppFont.ui(12, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: AppStroke.hairline)
        )
    }

    private func feedbackBanner(succeeded: Bool, text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(succeeded ? .green : .orange)
            Text(text)
                .font(AppFont.secondary)
                .foregroundStyle(succeeded ? .green : .orange)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if !succeeded, let blockedPath = blockedInstallIPAPath {
                Button {
                    blockedInstallIPAPath = nil
                    actionFeedback = nil
                    store.openResignWorkbench(forIPAPath: blockedPath)
                } label: {
                    Label("去 IPA 重签名", systemImage: "signature")
                        .font(AppFont.caption)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            Button {
                actionFeedback = nil
                blockedInstallIPAPath = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background((succeeded ? Color.green : Color.orange).opacity(0.09), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder((succeeded ? Color.green : Color.orange).opacity(0.24), lineWidth: AppStroke.hairline)
        )
    }

    private var sectionNavigationBar: some View {
        HStack(spacing: 12) {
            Picker("", selection: $selectedSection) {
                ForEach(WorkbenchSection.allCases) { sec in
                    Text(sec.title).tag(sec)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()

            Spacer()

            if !activeDeviceScreenshots.isEmpty {
                Button {
                    selectedSection = .captureDiagnostics
                } label: {
                    StatusPill(text: "本机截屏 \(activeDeviceScreenshots.count) 张", icon: "photo", tint: .blue)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Tab 1: Device Overview 2.0 (Left Real-Screen Bezel + Right High-Density 2-Col Ledger + Developer QA Studio)

    private func deviceOverviewSection(device: ConnectedIOSDevice, compactHeight: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            // Card 1: 左「拟真机身实景屏」+ 右「双列高密硬件/安全/开发护照表」+ 底部通栏 UDID
            SurfaceCard(padding: 20) {
                DeviceOverviewResponsiveLayout(spacing: 22) {
                    // 左侧：实景真机展示栏
                    VStack(spacing: 10) {
                        DeviceLiveMirrorCard(
                            device: device,
                            displayName: DeviceHubService.displayName(for: device, privacyMode: store.presentationPrivacyMode),
                            previewStore: livePreview,
                            latestScreenshot: hub.latestScreenshot(forDeviceID: device.id),
                            onOpenScreenshot: { shot in
                                lightboxScreenshot = shot
                            },
                            onOpenFullscreen: {
                                fullscreenDevice = device
                            },
                            compactHeight: compactHeight
                        ).environment(store)
                    }
                    .frame(width: 306)

                    // 右侧：高密度双列硬件/内核/开发对照表（左键右值 + 精细隔线，零空洞）
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            Text(device.model.isEmpty ? DeviceHubService.displayName(for: device, privacyMode: store.presentationPrivacyMode) : device.model)
                                .font(AppFont.display(17, weight: .bold))
                            if !device.formattedStorageCapacity.isEmpty {
                                StatusPill(text: device.formattedStorageCapacity, tint: .blue)
                            }
                            if !device.supportsCoreDeviceCommands {
                                StatusPill(text: "设备管理不可用", icon: "info.circle", tint: .secondary)
                            } else if !device.developerModeDisabled && !device.ddiServicesAvailable {
                                StatusPill(text: "调试待就绪", icon: "clock", tint: .orange)
                            } else {
                                StatusPill(
                                    text: device.developerModeDisabled ? "开发者模式未开" : "开发就绪",
                                    icon: device.developerModeDisabled ? "exclamationmark.triangle.fill" : "checkmark.seal.fill",
                                    tint: device.developerModeDisabled ? .orange : .green
                                )
                            }
                            Spacer()
                            Button {
                                let card = DeviceHubService.deviceRegistrationSummary(for: device, privacyMode: store.presentationPrivacyMode)
                                ClipboardHelper.copy(card)
                                store.showToast("已复制真机体检信息卡")
                            } label: {
                                Label("复制体检卡", systemImage: "doc.on.doc")
                                    .font(AppFont.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize()
                        }

                        if device.supportsCoreDeviceCommands {
                            managedDeviceDetails(device)
                        } else {
                            basicDeviceDetails(device)
                        }

                        // 底部通栏 UDID 与批量登记条
                        HStack(spacing: 10) {
                            Text("设备标识 (UDID)")
                                .font(AppFont.caption)
                                .foregroundStyle(.secondary)
                            Text(DeviceHubService.displayUDID(for: device, privacyMode: store.presentationPrivacyMode))
                                .font(AppFont.code(12, weight: .semibold))
                                .textSelection(.enabled)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button {
                                ClipboardHelper.copy(device.udid)
                                store.showToast("已复制完整 UDID")
                            } label: {
                                Label("复制 UDID", systemImage: "doc.on.doc")
                                    .font(AppFont.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize()

                            Button {
                                exportAppleDevicesTSV(devices: onlineDevices)
                            } label: {
                                Label("Apple 登记表", systemImage: "tablecells")
                                    .font(AppFont.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))

                        if device.supportsCoreDeviceCommands {
                            deviceSessionSummary(device: device)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)

            // Card 2: 本机工程装机准入与快捷直装（核心闭环：UDID 白名单交叉核验 + 真机/产物版本对比 + 一键安装/升级/冷重启/沙盒直通）
            projectEligibilityAndInstallCard(device: device)

            sessionInstallHistory
        }
    }

    // MARK: - Device Overview 2.0 Ledger & Remote Appearance QA Helpers

    @ViewBuilder
    private var sessionInstallHistory: some View {
        if !hub.sessionInstallLogs.isEmpty {
            SurfaceCard(padding: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeaderRow(
                        title: "本次会话装机记录（\(hub.sessionInstallLogs.count)）",
                        subtitle: "记录本次启动以来的真机安装结果与耗时，便于多包连续联调核对",
                        icon: "clock.arrow.circlepath"
                    ) {
                        Button("清空记录") {
                            hub.sessionInstallLogs.removeAll()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    Divider()
                    VStack(spacing: 6) {
                        ForEach(hub.sessionInstallLogs.prefix(6)) { log in
                            HStack(spacing: 10) {
                                Image(systemName: log.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                    .foregroundStyle(log.succeeded ? .green : .red)
                                VStack(alignment: .leading, spacing: 1.5) {
                                    HStack(spacing: 6) {
                                        Text(log.ipaFileName)
                                            .font(AppFont.bodyMedium)
                                            .lineLimit(1)
                                        StatusPill(text: log.deviceName, tint: .secondary)
                                    }
                                    Text(log.message)
                                        .font(AppFont.captionRegular)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                                Spacer(minLength: 8)
                                Text(String(format: "%.1fs · %@", log.durationSeconds, AppDateFormat.formatTime(log.timestamp)))
                                    .font(AppFont.code(10.5))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                        }
                    }
                }
            }
        }
    }

    private func specLedgerDoubleRow(
        leftLabel: String,
        leftValue: String,
        rightLabel: String,
        rightValue: String,
        rightTint: Color? = nil
    ) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text(leftLabel)
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    Text(leftValue)
                        .font(AppFont.code(11.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7.5)
                .frame(maxWidth: .infinity)

                Divider()
                    .frame(height: 18)

                HStack(spacing: 8) {
                    Text(rightLabel)
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    Text(rightValue)
                        .font(AppFont.code(11.5, weight: .medium))
                        .foregroundStyle(rightTint ?? Color.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7.5)
                .frame(maxWidth: .infinity)
            }
            Divider().opacity(0.6)
        }
    }

    private func specLedgerSerialAndWhitelistRow(device: ConnectedIOSDevice) -> some View {
        let whitelist = DeviceHubService.evaluateWhitelistSummary(
            for: device,
            localProfiles: store.localProvisioningProfiles
        )
        let whitelistTint: Color = {
            if whitelist.authorizedProfileCount > 0 || whitelist.enterpriseProfileCount > 0 { return .green }
            if whitelist.totalDeviceScopedProfileCount > 0 { return .orange }
            return .secondary
        }()

        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    Text("序列号")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    if device.serialNumber.isEmpty {
                        Text("--")
                            .font(AppFont.code(11.5, weight: .medium))
                    } else {
                        let masked = String(device.serialNumber.prefix(2)) + "••••••" + String(device.serialNumber.suffix(2))
                        Text(revealSerialNumber ? device.serialNumber : masked)
                            .font(AppFont.code(11.5, weight: .medium))
                            .lineLimit(1)
                            .textSelection(.enabled)
                            .help(revealSerialNumber ? device.serialNumber : "点击右侧按钮显示完整序列号")
                        Button {
                            revealSerialNumber.toggle()
                        } label: {
                            Image(systemName: revealSerialNumber ? "eye.slash" : "eye")
                                .font(.system(size: 10.5))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help(revealSerialNumber ? "隐藏序列号" : "显示完整序列号")

                        Button {
                            ClipboardHelper.copy(device.serialNumber)
                            store.showToast("已复制设备序列号")
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 10))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7.5)
                .frame(maxWidth: .infinity)

                Divider()
                    .frame(height: 18)

                HStack(spacing: 8) {
                    Text("本机白名单命中")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    Text(whitelist.summaryText)
                        .font(AppFont.code(11.5, weight: .medium))
                        .foregroundStyle(whitelistTint)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7.5)
                .frame(maxWidth: .infinity)
            }
            Divider().opacity(0.6)
        }
    }

    private func specLedgerECIDAndAssetsRow(device: ConnectedIOSDevice) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("ECID")
                    .font(AppFont.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 6)
                Text(device.ecid.isEmpty ? "--" : device.ecid)
                    .font(AppFont.code(11.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(device.ecid.isEmpty ? "设备未上报 ECID" : device.ecid)
                if !device.ecid.isEmpty {
                    Button {
                        ClipboardHelper.copy(device.ecid)
                        store.showToast("已复制 ECID")
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7.5)
            .frame(maxWidth: .infinity)

            Divider()
                .frame(height: 18)

            HStack(spacing: 8) {
                Text("真机资产概览")
                    .font(AppFont.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 6)
                Text(hasAppInventory ? "开发包 \(developerAppsCount) · 描述文件 \(hub.installedProfiles.count)" : "未读取")
                    .font(AppFont.code(11.5, weight: .medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7.5)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Card 2: Workspace Project Eligibility, Version Delta & Quick Install Matrix

    private func projectEligibilityAndInstallCard(device: ConnectedIOSDevice) -> some View {
        let rows = DeviceHubService.evaluateProjectEligibilityMatrix(
            device: device,
            projects: store.projects,
            selectedProjectID: store.selectedProjectID,
            localProfiles: store.localProvisioningProfiles,
            buildHistory: store.buildHistory,
            installedApps: hub.installedApps,
            runningProcesses: hub.runningProcesses,
            fileExists: { store.fileAvailability.exists(atPath: $0) }
        )
        let missingUDIDCount = rows.filter {
            if case .missingUDID = $0.whitelistState { return true }
            return false
        }.count

        return SurfaceCard(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeaderRow(
                    title: device.supportsCoreDeviceCommands ? "本机工程装机准入与快捷直装" : "本机工程白名单核验",
                    subtitle: device.supportsCoreDeviceCommands ? "核验描述文件白名单、真机已装版本与最新归档 IPA，支持一键直装" : "可复制 UDID 并核验本地描述文件。当前连接不支持直装。",
                    icon: "checkmark.shield.fill"
                ) {
                    HStack(spacing: 8) {
                        if missingUDIDCount > 0 {
                            Button {
                                store.selectedTab = .signingAssets
                            } label: {
                                Label("描述文件 (\(missingUDIDCount) 项待补白名单)", systemImage: "exclamationmark.triangle.fill")
                                    .font(AppFont.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize()
                        }

                        Button {
                            chooseAndInstallLocalIPA(to: device)
                        } label: {
                            Label("安装本地 .ipa", systemImage: "arrow.down.doc.fill")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(isWorkingAction || !device.supportsCoreDeviceCommands)
                    }
                }

                Divider()

                if rows.isEmpty {
                    HStack(spacing: 14) {
                        Image(systemName: "arrow.down.doc.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 40, height: 40)
                            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(device.supportsCoreDeviceCommands ? "尚未导入 iOS 工程，可直接拖拽本地 .ipa 到此窗口直装" : "导入工程后可核验白名单")
                                .font(AppFont.bodySemibold)
                            Text("导入工程后，此处将自动核验每个工程的描述文件 UDID 白名单、真机版本差值与运行态进程")
                                .font(AppFont.captionRegular)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            chooseAndInstallLocalIPA(to: device)
                        } label: {
                            Label("选择 .ipa 安装", systemImage: "folder")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(isWorkingAction || !device.supportsCoreDeviceCommands)
                    }
                    .padding(14)
                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
                } else {
                    VStack(spacing: 8) {
                        ForEach(rows) { row in
                            projectEligibilityRowView(row: row, device: device)
                        }
                    }

                    // 底部轻量化拖放直装提示栏（零视觉冗余）
                    HStack(spacing: 8) {
                        Image(systemName: "tray.and.arrow.down")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Text(device.supportsCoreDeviceCommands ? "提示：随时将任意本地 .ipa 拖入本窗口即可直装（安装前自动预检描述文件与 UDID 白名单）；点击开发包「沙盒」可双向传输 Documents 测试数据。" : "白名单仅反映本地工程签名范围，与实况操控能力无关。")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                }
            }
        }
    }

    private func projectEligibilityRowView(
        row: DeviceProjectEligibilityRow,
        device: ConnectedIOSDevice
    ) -> some View {
        let whitelistTint: Color = {
            switch row.whitelistState {
            case .authorized: return .green
            case .enterpriseAvailable: return .blue
            case .missingUDID: return .orange
            case .noLocalProfile: return .secondary
            }
        }()

        let iconImage: NSImage = {
            if let path = row.appIconPath, let img = MediaCacheService.shared.appIcon(atPath: path) {
                return img
            }
            if !row.bundleIdentifier.isEmpty,
               let official = MediaCacheService.shared.cachedDeviceAppOfficialIcon(forBundleID: row.bundleIdentifier) {
                return official
            }
            return MediaCacheService.shared.deviceAppMonogramIcon(
                name: row.projectName,
                bundleID: row.bundleIdentifier.isEmpty ? row.projectName : row.bundleIdentifier,
                isCurrentProject: row.isSelectedProject,
                isDeveloperApp: row.installedApp?.isDeveloperApp ?? false
            )
        }()

        return HStack(spacing: 12) {
            Image(nsImage: iconImage)
                .resizable()
                .scaledToFill()
                .frame(width: 34, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 8.5, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(row.projectName)
                        .font(AppFont.bodySemibold)
                        .lineLimit(1)

                    if row.isSelectedProject {
                        StatusPill(text: "当前工程", tint: .accentColor)
                    }

                    StatusPill(
                        text: row.whitelistState.badgeText,
                        icon: row.whitelistState.isInstallAllowed ? "checkmark.seal.fill" : "exclamationmark.triangle.fill",
                        tint: whitelistTint
                    )

                    if let proc = row.runningProcess {
                        StatusPill(text: "运行中 · PID \(proc.pid)", tint: .green)
                    }
                }

                HStack(spacing: 8) {
                    if !row.bundleIdentifier.isEmpty {
                        Text(row.bundleIdentifier)
                            .font(AppFont.code(11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Text("·")
                        .foregroundStyle(.tertiary)

                    if !hasAppInventory {
                        Text("未读取真机安装状态").font(AppFont.captionRegular).foregroundStyle(.secondary)
                    } else if let installed = row.installedApp {
                        let instVer = installed.version.isEmpty ? "已安装" : "v\(installed.version)\(installed.buildNumber.isEmpty ? "" : " (\(installed.buildNumber))")"
                        if row.hasNewerLocalBuild, let latest = row.latestInstallableRecord {
                            Text("真机 \(instVer) → 可升级 v\(latest.version) (\(latest.buildNumber))")
                                .font(AppFont.code(11, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                                .lineLimit(1)
                        } else if let latest = row.latestInstallableRecord {
                            Text("真机 \(instVer) · 本地最新 \(latest.packagingType.shortTitle) \(latest.formattedFileSize)")
                                .font(AppFont.code(11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else {
                            Text("真机已装 \(instVer)")
                                .font(AppFont.code(11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    } else if let latest = row.latestInstallableRecord {
                        Text("真机未安装 · 归档 v\(latest.version) (\(latest.buildNumber)) · \(latest.formattedFileSize)")
                            .font(AppFont.code(11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text("真机未安装 · 暂无本地归档 IPA")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                if device.supportsCoreDeviceCommands, let latest = row.latestInstallableRecord, let ipaPath = latest.ipaPath {
                    if row.whitelistState.isInstallAllowed {
                        if row.hasNewerLocalBuild || row.installedApp == nil {
                            Button {
                                verifyAndInstallIPA(atPath: ipaPath, to: device)
                            } label: {
                                Label(row.hasNewerLocalBuild ? "覆盖升级" : "一键安装", systemImage: "arrow.down.circle.fill")
                                    .font(AppFont.caption)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .fixedSize()
                            .disabled(isWorkingAction)
                        } else {
                            Button {
                                verifyAndInstallIPA(atPath: ipaPath, to: device)
                            } label: {
                                Label("重装", systemImage: "arrow.down.circle")
                                    .font(AppFont.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize()
                            .disabled(isWorkingAction)
                        }
                    } else {
                        Button {
                            authorizeTarget = DeviceAuthorizeTarget(
                                device: device,
                                projectID: row.id,
                                projectName: row.projectName,
                                bundleID: row.bundleIdentifier,
                                localIPAPath: ipaPath
                            )
                        } label: {
                            Label("一键授权", systemImage: "checkmark.seal")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .fixedSize()
                        .help("通过 Apple 官方 API 一键登记此设备 UDID 并安全同步新描述文件")

                        Button {
                            ClipboardHelper.copy(device.udid)
                            store.showToast("已复制 UDID，请前往 Apple 后台添加白名单")
                        } label: {
                            Label("复制 UDID", systemImage: "doc.on.doc")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()

                        Button {
                            store.openResignWorkbench(forIPAPath: ipaPath)
                        } label: {
                            Label("重签直装", systemImage: "signature")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                    }
                } else if !row.whitelistState.isInstallAllowed {
                    Button {
                        authorizeTarget = DeviceAuthorizeTarget(
                            device: device,
                            projectID: row.id,
                            projectName: row.projectName,
                            bundleID: row.bundleIdentifier,
                            localIPAPath: row.latestInstallableRecord?.ipaPath
                        )
                    } label: {
                        Label("一键授权", systemImage: "checkmark.seal")
                            .font(AppFont.caption)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .fixedSize()
                    .help("通过 Apple 官方 API 一键登记此设备 UDID 并安全同步新描述文件")

                    Button {
                        ClipboardHelper.copy(device.udid)
                        store.showToast("已复制 UDID，方便添加到此工程白名单")
                    } label: {
                        Label("复制 UDID", systemImage: "doc.on.doc")
                            .font(AppFont.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                }

                if hasAppInventory, let installed = row.installedApp {
                    if let proc = row.runningProcess {
                        Button {
                            isWorkingAction = true
                            Task {
                                let res = await DeviceHubService.coldRelaunchApp(
                                    bundleID: installed.bundleIdentifier,
                                    runningPID: proc.pid,
                                    on: device
                                )
                                actionFeedback = res
                                isWorkingAction = false
                                await hub.refreshRunningProcesses(for: device.id)
                            }
                        } label: {
                            Label("冷重启", systemImage: "arrow.triangle.2.circlepath")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(isWorkingAction || !device.supportsRemoteProcessControl)
                        .help(device.supportsRemoteProcessControl ? "结束进程后重新启动，验证冷启动路径" : remoteControlUnavailableReason)
                    } else {
                        Button {
                            isWorkingAction = true
                            Task {
                                let res = await DeviceHubService.launchApp(bundleID: installed.bundleIdentifier, on: device)
                                actionFeedback = res
                                isWorkingAction = false
                                await hub.refreshRunningProcesses(for: device.id)
                            }
                        } label: {
                            Label("启动", systemImage: "play.fill")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(isWorkingAction || !device.supportsRemoteProcessControl)
                        .help(device.supportsRemoteProcessControl ? "在真机上启动该应用" : remoteControlUnavailableReason)
                    }

                    if installed.isDeveloperApp {
                        Button {
                            sandboxBrowserTarget = installed
                        } label: {
                            Label("沙盒", systemImage: "folder")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(isWorkingAction)
                        .help("打开开发包沙盒文件直通车（支持浏览、单文件秒拉取与拖入推送测试数据）")
                    }

                    if let proc = row.runningProcess {
                        Menu {
                            Button {
                                isWorkingAction = true
                                Task {
                                    let res = await DeviceHubService.sendMemoryWarning(pid: proc.pid, on: device)
                                    actionFeedback = res
                                    isWorkingAction = false
                                }
                            } label: {
                                Label("发送低内存警告 (Memory Warning)", systemImage: "memorychip")
                            }
                            Divider()
                            Button(role: .destructive) {
                                isWorkingAction = true
                                Task {
                                    let res = await DeviceHubService.terminateProcess(pid: proc.pid, on: device)
                                    actionFeedback = res
                                    isWorkingAction = false
                                    await hub.refreshRunningProcesses(for: device.id)
                                }
                            } label: {
                                Label("终止进程 (PID \(proc.pid))", systemImage: "stop.circle")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .menuStyle(.borderedButton)
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(isWorkingAction || !device.supportsRemoteProcessControl)
                        .help(device.supportsRemoteProcessControl ? "更多进程控制（低内存演练 / 终止进程）" : remoteControlUnavailableReason)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            row.isSelectedProject
                ? Color.accentColor.opacity(colorScheme == .dark ? 0.08 : 0.055)
                : Color.primary.opacity(colorScheme == .dark ? 0.04 : 0.028),
            in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder(
                    row.isSelectedProject ? Color.accentColor.opacity(0.24) : Color.primary.opacity(0.08),
                    lineWidth: AppStroke.hairline
                )
        )
    }


    private func gatherDeviceSysdiagnose(device: ConnectedIOSDevice) {
        let panel = NSOpenPanel()
        panel.title = "选择保存「\(DeviceHubService.displayName(for: device, privacyMode: store.presentationPrivacyMode))」官方 Sysdiagnose 诊断包的目录"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        isWorkingAction = true
        actionFeedback = (true, "正在从「\(DeviceHubService.displayName(for: device, privacyMode: store.presentationPrivacyMode))」抓取 Apple 官方 Sysdiagnose 诊断包（约需 1～2 分钟，请保持连接）…")
        Task {
            let res = await DeviceHubService.gatherSysdiagnose(device: device, destinationDir: dir.path)
            actionFeedback = res
            isWorkingAction = false
            if res.0 {
                NSWorkspace.shared.open(dir)
            }
        }
    }

    // MARK: - Tab 2: App Manager (120Hz Virtualized List + Stationary Glass Backdrop + Zero NSButton Churn)

    private func appManagerSection(device: ConnectedIOSDevice) -> some View {
        let apps = filteredApps
        let activeID = activeProjectBundleID
        let iconByBundleID: [String: String] = Dictionary(
            store.projects.compactMap { proj -> (String, String)? in
                guard let bid = proj.lastScan?.bundleIdentifier, !bid.isEmpty,
                      let icon = proj.lastScan?.appIconPath, !icon.isEmpty else { return nil }
                return (bid, icon)
            },
            uniquingKeysWith: { first, _ in first }
        )

        return SurfaceCard(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Picker("", selection: $appFilter) {
                        ForEach(AppListFilter.allCases) { f in
                            Text(f.title).tag(f)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()

                    AppGlassSearchField(placeholder: "搜索应用名或 Bundle ID…", text: $appSearchQuery)
                        .frame(maxWidth: 260)

                    Spacer()

                    if let syncedAt = hub.lastDetailsSyncedAt {
                        Text("上次同步 \(AppDateFormat.formatTimeSeconds(syncedAt))")
                            .font(AppFont.code(11))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }

                    if let diagnostic = hub.appInventoryDiagnostic,
                       diagnostic.failure == nil,
                       diagnostic.usedCompatibilityFallback {
                        StatusPill(
                            text: diagnostic.strategy?.displayName ?? "兼容查询",
                            icon: "arrow.triangle.branch",
                            tint: .orange
                        )
                        .help("标准全量查询不可用，已自动改用兼容查询并成功读取应用列表")
                        .fixedSize()
                    }

                    if let failure = hub.appInventoryDiagnostic?.failure {
                        Text("读取失败")
                            .font(AppFont.caption)
                            .foregroundStyle(.orange)
                            .fixedSize()
                            .help(failure.guidance)
                    } else {
                        Text("共 \(apps.count) 项")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                            .help(
                                hub.appInventoryDiagnostic.map {
                                    "已排除 \($0.excludedSystemCount) 个 Apple 系统应用"
                                } ?? "全部第三方用户应用"
                            )
                    }

                    Button {
                        chooseAndInstallLocalIPA(to: device)
                    } label: {
                        Label("安装 IPA", systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(isWorkingAction)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)

                Divider()

                if hub.installedApps.isEmpty {
                    VStack(spacing: 10) {
                        if hub.isLoadingDeviceDetails {
                            ProgressView()
                            Text("正在读取真机应用列表…")
                                .font(AppFont.secondary)
                                .foregroundStyle(.secondary)
                        } else if let diagnostic = hub.appInventoryDiagnostic,
                                  let failure = diagnostic.failure {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 30))
                                .foregroundStyle(.orange)
                            Text(failure.title)
                                .font(AppFont.sectionTitle)
                            Text(failure.guidance)
                                .font(AppFont.secondary)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)

                            if !diagnostic.rawMessage.isEmpty {
                                Text(diagnostic.rawMessage)
                                    .font(AppFont.code(10.5))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(2)
                                    .truncationMode(.middle)
                                    .help(diagnostic.rawMessage)
                            }

                            Button {
                                Task { await hub.loadDetailsForSelectedDevice() }
                            } label: {
                                Label("重新读取应用", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        } else {
                            Image(systemName: "square.grid.2x2")
                                .font(.system(size: 30))
                                .foregroundStyle(.tertiary)
                            Text("当前设备没有可显示的第三方用户应用")
                                .font(AppFont.secondary)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.vertical, 36)
                } else if apps.isEmpty {
                    VStack(spacing: 8) {
                        Text(appFilter == .developer ? "当前真机尚未安装开发态测试包。" : "没有匹配当前关键词的应用。")
                            .font(AppFont.secondary)
                            .foregroundStyle(.secondary)
                        if appFilter == .developer {
                            Button("查看全部已安装用户应用 (\(hub.installedApps.count))") {
                                appFilter = .all
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .padding(.vertical, 28)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    DeviceAppsTableView(
                        apps: apps,
                        activeProjectBundleID: activeID,
                        iconByBundleID: iconByBundleID,
                        iconsRevision: hub.fetchedAppIconsRevision,
                        isWorkingAction: isWorkingAction,
                        resolvedColorScheme: store.resolvedColorScheme,
                        onRequestIcons: { bundleIDs in
                            hub.requestOfficialAppIcons(for: bundleIDs, device: device)
                        },
                        onCopyBundleID: { bundleID in
                            ClipboardHelper.copy(bundleID)
                            store.showToast("已复制 Bundle ID：\(bundleID)")
                        },
                        onLaunch: { app in
                            isWorkingAction = true
                            Task {
                                let res = await DeviceHubService.launchApp(bundleID: app.bundleIdentifier, on: device)
                                actionFeedback = res
                                isWorkingAction = false
                            }
                        },
                        onExportSandbox: { app in
                            sandboxBrowserTarget = app
                        },
                        onRequestUninstall: { app in
                            pendingDeviceAction = PendingDeviceAction(
                                scope: DeviceActionScope(device: device),
                                kind: .uninstallApplication(
                                    name: app.name,
                                    bundleID: app.bundleIdentifier
                                )
                            )
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Tab 3: Screenshots, Crash Logs, Provisioning Profiles & DeepLink

    private func captureAndDiagnosticsSection(device: ConnectedIOSDevice) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            // 1. 高清截屏与全屏预览
            SurfaceCard(padding: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    SectionHeaderRow(
                        title: device.supportsCoreDeviceCommands ? "真机高清截屏与全屏预览" : "实况中保存的画面",
                        subtitle: "点击截图全屏查看原图，可用「预览」打开、复制或另存为 PNG",
                        icon: "camera.viewfinder"
                    ) {
                        HStack(spacing: 8) {
                            if activeDeviceScreenshots.count > 1 {
                                Button {
                                    exportAllScreenshotsToFolder()
                                } label: {
                                    Label("本机导出 (\(activeDeviceScreenshots.count))", systemImage: "folder.badge.plus")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            if !activeDeviceScreenshots.isEmpty {
                                Button("清空画廊") {
                                    hub.clearScreenshots(forDeviceID: device.id)
                                    selectedScreenshotID = nil
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            Button {
                                if device.supportsCoreDeviceCommands { triggerScreenshotCapture() }
                                else { selectedSection = .overview }
                            } label: {
                                HStack(spacing: 5) {
                                    if isWorkingAction { ProgressView().controlSize(.mini) }
                                    else { Image(systemName: device.supportsCoreDeviceCommands ? "camera.fill" : "arrow.left") }
                                    Text(device.supportsCoreDeviceCommands ? (isCapturingScreenshot ? "截屏中…" : "立即截屏") : "返回概览")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(isWorkingAction)
                        }
                    }

                    Divider()

                    if let shot = activeScreenshot, let img = MediaCacheService.shared.deviceScreenshotImage(atPath: shot.filePath) {
                        HStack(alignment: .top, spacing: 22) {
                            Button {
                                lightboxScreenshot = shot
                            } label: {
                                ZStack(alignment: .bottomTrailing) {
                                    Image(nsImage: img)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(maxWidth: 280, maxHeight: 380)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .strokeBorder(Color.primary.opacity(0.16), lineWidth: AppStroke.hairline)
                                        )
                                        .shadow(color: .black.opacity(0.18), radius: 12, x: 0, y: 5)

                                    HStack(spacing: 4) {
                                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                                            .font(.system(size: 10.5, weight: .semibold))
                                        Text("点击全屏查看大图")
                                            .font(AppFont.ui(11, weight: .semibold))
                                    }
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4.5)
                                    .background(Color.black.opacity(0.72), in: Capsule())
                                    .padding(10)
                                }
                            }
                            .buttonStyle(.plain)
                            .help("点击全屏放大查看高清原图")

                            VStack(alignment: .leading, spacing: 14) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(URL(fileURLWithPath: shot.filePath).lastPathComponent)
                                        .font(AppFont.sectionTitle)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    let px = screenshotPixelSize(img)
                                    Text("设备：\(shot.deviceName) · 原始分辨率：\(px.width) × \(px.height) px")
                                        .font(AppFont.code(11.5))
                                        .foregroundStyle(.secondary)
                                    Text("拍摄时间：\(AppDateFormat.formatTimeSeconds(shot.capturedAt))")
                                        .font(AppFont.captionRegular)
                                        .foregroundStyle(.tertiary)
                                }

                                FlowLayout(spacing: 9) {
                                    Button {
                                        lightboxScreenshot = shot
                                    } label: {
                                        Label("全屏查看大图", systemImage: "magnifyingglass.circle.fill")
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.regular)

                                    Button {
                                        NSWorkspace.shared.open(URL(fileURLWithPath: shot.filePath))
                                    } label: {
                                        Label("用系统「预览」打开", systemImage: "eye.fill")
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.regular)

                                    Button {
                                        copyImageToPasteboard(img)
                                    } label: {
                                        Label("复制图片", systemImage: "doc.on.doc")
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.regular)

                                    Button {
                                        saveScreenshotFile(from: shot.filePath)
                                    } label: {
                                        Label("另存为 PNG…", systemImage: "square.and.arrow.down")
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.regular)

                                    Button {
                                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: shot.filePath)])
                                    } label: {
                                        Label("在 Finder 中显示", systemImage: "folder")
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.regular)

                                    Button(role: .destructive) {
                                        hub.removeScreenshot(id: shot.id)
                                        selectedScreenshotID = hub.latestScreenshot(forDeviceID: device.id)?.id
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.regular)
                                }

                                if activeDeviceScreenshots.count > 1 {
                                    Divider()
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text("当前真机截屏（共 \(activeDeviceScreenshots.count) 张，点击切换）")
                                            .font(AppFont.caption)
                                            .foregroundStyle(.secondary)
                                        ScrollView(.horizontal, showsIndicators: false) {
                                            HStack(spacing: 10) {
                                                ForEach(activeDeviceScreenshots) { item in
                                                    if let thumb = MediaCacheService.shared.deviceScreenshotThumbnail(atPath: item.filePath) {
                                                        let isSelected = item.id == shot.id
                                                        Button {
                                                            selectedScreenshotID = item.id
                                                        } label: {
                                                            Image(nsImage: thumb)
                                                                .resizable()
                                                                .scaledToFill()
                                                                .frame(width: 52, height: 90)
                                                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                                                .overlay(
                                                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                                        .strokeBorder(
                                                                            isSelected ? Color.accentColor : Color.primary.opacity(0.14),
                                                                            lineWidth: isSelected ? 2 : AppStroke.hairline
                                                                        )
                                                                )
                                                        }
                                                        .buttonStyle(.plain)
                                                    }
                                                }
                                            }
                                            .padding(.vertical, 2)
                                        }
                                    }
                                }
                            }
                            Spacer(minLength: 0)
                        }
                    } else {
                        VStack(spacing: 10) {
                            Image(systemName: "photo.on.rectangle.angled")
                                .font(.system(size: 34))
                                .foregroundStyle(.tertiary)
                            Text(device.supportsCoreDeviceCommands ? "点击右上角「立即截屏」获取当前真机无损 PNG 画面" : "在设备概览中开启实况后，点击「保存画面」即可在此查看。")
                                .font(AppFont.secondary)
                                .foregroundStyle(.secondary)
                            Text("支持连续拍摄、点击全屏原图缩放查看、用系统「预览」打开与一键复制")
                                .font(AppFont.captionRegular)
                                .foregroundStyle(.tertiary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                    }
                }
            }

            if device.supportsCoreDeviceCommands {
                deviceDiagnostics(device: device)
            } else {
                Text("当前连接无法读取崩溃日志和设备描述文件。").foregroundStyle(.secondary)
            }

            // 4. URL Scheme / Universal Link 真机直达唤起
            if device.supportsRemoteProcessControl || store.selectedProject != nil {
                deepLinkCard(device: device)
            }

            sessionInstallHistory

        }
    }

    private func deepLinkCard(device: ConnectedIOSDevice) -> some View {
        SurfaceCard(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeaderRow(
                    title: "URL Scheme / Universal Link 真机唤起",
                    subtitle: device.supportsRemoteProcessControl
                        ? "直接向真机发送 URL Scheme 或 Universal Link，快速验证目标页面跳转"
                        : remoteControlUnavailableReason,
                    icon: "arrow.up.forward.app.fill"
                )
                HStack(spacing: 8) {
                    TextField("myapp://detail?id=1024 或 https://example.com/invite/888", text: $deepLinkInput)
                        .textFieldStyle(.roundedBorder)
                        .font(AppFont.monoSmall)
                    Button {
                        let targetBundle = selectedBundleID.isEmpty ? activeProjectBundleID : selectedBundleID
                        isWorkingAction = true
                        Task {
                            let res = await DeviceHubService.openDeepLink(urlString: deepLinkInput, bundleID: targetBundle, on: device)
                            actionFeedback = res
                            isWorkingAction = false
                        }
                    } label: {
                        Label("真机唤起", systemImage: "paperplane.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(
                        deepLinkInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || isWorkingAction
                            || !device.supportsRemoteProcessControl
                    )
                    .help(device.supportsRemoteProcessControl ? "在真机上打开该链接" : remoteControlUnavailableReason)
                }
                if let proj = store.selectedProject {
                    if !proj.deepLinkTemplates.isEmpty {
                        VStack(spacing: 5) {
                            ForEach(proj.deepLinkTemplates) { tpl in
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 1.5) {
                                        Text(tpl.title)
                                            .font(AppFont.bodyMedium)
                                        Text(tpl.urlTemplate)
                                            .font(AppFont.code(11))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer()
                                    Button("填入") {
                                        deepLinkInput = tpl.materialize(with: [:])
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    Button {
                                        store.updateProject(proj.id) { p in
                                            p.deepLinkTemplates.removeAll { $0.id == tpl.id }
                                        }
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                            }
                        }
                    }
                    HStack(spacing: 8) {
                        TextField("模板名（如 订单详情）", text: $newTemplateName)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 170)
                        TextField("模板 URL", text: $newTemplateURL)
                            .textFieldStyle(.roundedBorder)
                            .font(AppFont.monoSmall)
                        Button("保存模板") {
                            let name = newTemplateName.trimmingCharacters(in: .whitespacesAndNewlines)
                            let url = newTemplateURL.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !name.isEmpty, !url.isEmpty else { return }
                            store.updateProject(proj.id) { p in
                                p.deepLinkTemplates.append(ProjectDeepLinkTemplate(title: name, urlTemplate: url))
                            }
                            newTemplateName = ""
                            newTemplateURL = ""
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func deviceDiagnostics(device: ConnectedIOSDevice) -> some View {
        Group {
            // 2. 崩溃日志直拉
            SurfaceCard(padding: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeaderRow(
                        title: "真机崩溃日志直拉（.ips）",
                        subtitle: "读取真机 systemCrashLogs，送入 dSYM 工作台还原源码行号",
                        icon: "ladybug.fill"
                    ) {
                        HStack(spacing: 8) {
                            if !hub.crashLogFiles.isEmpty {
                                AppGlassSearchField(placeholder: "按应用名搜索崩溃日志…", text: $crashSearchQuery)
                                    .frame(width: 200)
                            }
                            Button {
                                openSystemConsoleApp()
                            } label: {
                                Label("系统控制台", systemImage: "terminal")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize()
                            .help("打开 macOS 原生 Console.app 查看任意测试包的实时系统日志")

                            Button {
                                Task { await hub.loadDetailsForSelectedDevice() }
                            } label: {
                                Label("刷新日志", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize()
                        }
                    }

                    Divider()

                    if hub.crashLogFiles.isEmpty {
                        Text(hub.isLoadingDeviceDetails ? "正在读取崩溃日志…" : "当前未发现新的 .ips / .crash 应用崩溃记录。")
                            .font(AppFont.secondary)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    } else if filteredCrashLogs.isEmpty {
                        Text("没有匹配「\(crashSearchQuery)」的崩溃日志。")
                            .font(AppFont.secondary)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        VStack(spacing: 6) {
                            ForEach(filteredCrashLogs.prefix(15)) { item in
                                HStack(spacing: 10) {
                                    Image(systemName: "doc.text.fill")
                                        .foregroundStyle(.orange)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.fileName)
                                            .font(AppFont.bodyMedium)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        HStack(spacing: 8) {
                                            Text(ByteCountFormatter.string(fromByteCount: item.sizeBytes, countStyle: .file))
                                                .font(AppFont.captionRegular)
                                                .foregroundStyle(.secondary)
                                            if let dt = item.modifiedAt {
                                                Text(AppDateFormat.formatDateTime(dt))
                                                    .font(AppFont.captionRegular)
                                                    .foregroundStyle(.tertiary)
                                            }
                                        }
                                    }
                                    Spacer()
                                    Button {
                                        isWorkingAction = true
                                        Task {
                                            let pulled = await DeviceHubService.pullCrashLog(remotePath: item.remotePath, from: device)
                                            isWorkingAction = false
                                            if pulled.succeeded {
                                                store.openCrashSymbolicator(rawCrashText: pulled.content)
                                            } else {
                                                actionFeedback = (false, pulled.error ?? "拉取失败")
                                            }
                                        }
                                    } label: {
                                        Label("拉取并符号化", systemImage: "wand.and.stars")
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                    .fixedSize()
                                    .disabled(isWorkingAction)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                            }
                        }
                    }
                }
            }

            // 3. 真机描述文件治理
            SurfaceCard(padding: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    let expiredCount = hub.installedProfiles.filter(\.isExpired).count
                    SectionHeaderRow(
                        title: "真机描述文件治理（\(hub.installedProfiles.count)）",
                        subtitle: "管理开发与分发 .mobileprovision，及时清理过期文件避免安装冲突",
                        icon: "checkmark.seal.fill"
                    ) {
                        HStack(spacing: 8) {
                            Menu {
                                Button {
                                    chooseAndInstallProfile(to: device)
                                } label: {
                                    Label("选择本地 .mobileprovision 文件…", systemImage: "doc.badge.plus")
                                }
                                let localValid = store.localProvisioningProfiles.filter { !$0.isExpired }
                                if !localValid.isEmpty {
                                    Divider()
                                    ForEach(localValid.prefix(12)) { prof in
                                        Button {
                                            installProfileToDevice(atPath: prof.filePath, to: device)
                                        } label: {
                                            Text("[\(prof.profileType.rawValue)] \(prof.name)")
                                        }
                                    }
                                }
                            } label: {
                                Label("安装描述文件", systemImage: "plus.circle")
                            }
                            .menuStyle(.borderedButton)
                            .controlSize(.small)
                            .fixedSize()
                            .disabled(isWorkingAction)

                            if expiredCount > 0 {
                                Button("一键清理 \(expiredCount) 个过期文件") {
                                    pendingProfileRemoval = PendingProfileRemovalRequest(
                                        scope: DeviceActionScope(device: device),
                                        profiles: hub.installedProfiles.filter(\.isExpired)
                                    )
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(isWorkingAction)
                            }
                        }
                    }

                    Divider()

                    if hub.installedProfiles.isEmpty {
                        Text("真机当前未检测到可管理的开发/分发描述文件。")
                            .font(AppFont.secondary)
                            .foregroundStyle(.secondary)
                    } else {
                        LazyVGrid(
                            columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                            spacing: 8
                        ) {
                            ForEach(hub.installedProfiles.prefix(16)) { prof in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(prof.name)
                                                .font(AppFont.bodyMedium)
                                                .lineLimit(1)
                                            if prof.isExpired {
                                                StatusPill(text: "已过期", tint: .red)
                                            }
                                        }
                                        Text("\(prof.teamName.isEmpty ? "UUID" : prof.teamName) · \(prof.uuid)")
                                            .font(AppFont.code(10.5))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer()
                                    Button("移除") {
                                        pendingProfileRemoval = PendingProfileRemovalRequest(
                                            scope: DeviceActionScope(device: device),
                                            profiles: [prof]
                                        )
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .fixedSize()
                                    .disabled(isWorkingAction)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Full-Page Disconnected / Waiting Canvas

    private var offlineFullPageCanvas: some View {
        let isDisconnected = hub.lastDisconnectedDeviceName != nil || referenceOfflineDevice != nil
        return SurfaceCard(padding: 36) {
            VStack(spacing: 20) {
                ZStack {
                    Circle()
                        .fill((isDisconnected ? Color.orange : Color.accentColor).opacity(0.12))
                        .frame(width: 78, height: 78)
                    Image(systemName: isDisconnected ? "iphone.slash" : "cable.connector.horizontal")
                        .font(.system(size: 32, weight: .medium))
                        .foregroundStyle(isDisconnected ? .orange : Color.accentColor)
                }

                VStack(spacing: 7) {
                    if let lostName = hub.lastDisconnectedDeviceName {
                        Text("真机「\(lostName)」已断开连接")
                            .font(AppFont.display(20, weight: .bold))
                            .foregroundStyle(.orange)
                        Text("重新插入 USB 数据线或解锁同局域网已配对设备，系统将通过硬件热插拔自动感应恢复在线。")
                            .font(AppFont.body)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 520)
                    } else if let offline = referenceOfflineDevice {
                        Text("当前没有在线的物理真机")
                            .font(AppFont.display(20, weight: .bold))
                        Text("仅检测到已配对的离线设备「\(DeviceHubService.displayName(for: offline, privacyMode: store.presentationPrivacyMode))」，请插上 USB 线或解锁设备即可自动上线。")
                            .font(AppFont.body)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 520)
                    } else {
                        Text("连接物理 iPhone / iPad，开启真机交付与排障")
                            .font(AppFont.display(20, weight: .bold))
                        Text("通过 USB 连接物理 iPhone 或 iPad，自动识别设备状态；\n支持硬件信息概览、IPA 安装、高清截屏原图预览与崩溃符号化。")
                            .font(AppFont.body)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 580)
                    }
                }

                if let offline = referenceOfflineDevice, !offline.udid.isEmpty {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("最近配对设备（离线）· \(DeviceHubService.displayName(for: offline, privacyMode: store.presentationPrivacyMode))")
                                .font(AppFont.caption)
                                .foregroundStyle(.secondary)
                            Text(DeviceHubService.displayUDID(for: offline, privacyMode: store.presentationPrivacyMode))
                                .font(AppFont.code(12, weight: .medium))
                                .textSelection(.enabled)
                        }
                        Button {
                            ClipboardHelper.copy(offline.udid)
                            store.showToast("已复制完整设备 UDID")
                        } label: {
                            Label("复制 UDID", systemImage: "doc.on.doc")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
                }

                HStack(spacing: 12) {
                    Button {
                        Task {
                            await hub.refreshDevices(force: true, silent: false)
                            await hub.loadDetailsForSelectedDevice()
                        }
                    } label: {
                        Label(hub.isScanning ? "正在检测…" : "立即检测真机", systemImage: "arrow.clockwise")
                            .font(AppFont.bodySemibold)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 9)
                    }
                    .buttonStyle(TactilePrimaryButtonStyle())
                    .disabled(hub.isScanning)

                    if let firstShot = hub.capturedScreenshots.first {
                        Button {
                            lightboxScreenshot = firstShot
                        } label: {
                            Label("查看本次已截屏 (\(hub.capturedScreenshots.count) 张)", systemImage: "photo.on.rectangle")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }
                }

                Divider()
                    .frame(maxWidth: 560)
                    .padding(.top, 4)

                HStack(alignment: .top, spacing: 14) {
                    guideStep(number: "1", title: "连接 USB 数据线", detail: "支持有线与同局域网已配对无线真机")
                    guideStep(number: "2", title: "信任此电脑", detail: "在当前设备弹窗点按「信任」并输入锁屏密码")
                    guideStep(number: "3", title: "开启开发者模式", detail: "iOS 16+ 在「设置 → 隐私与安全性」开启")
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 700)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
        }
    }

    private func guideStep(number: String, title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(number)
                    .font(AppFont.code(11, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(Color.accentColor, in: Circle())
                Text(title)
                    .font(AppFont.bodySemibold)
            }
            Text(detail)
                .font(AppFont.captionRegular)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(14)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: AppStroke.hairline)
        )
    }

    // MARK: - Actions & Helpers

    /// 按确认前的设备快照执行危险操作，避免弹窗期间设备切换后把命令发送到新选中设备。
    private func executePendingDeviceAction(_ action: PendingDeviceAction) {
        pendingDeviceAction = nil
        guard let target = action.scope.resolve(in: hub.devices) else {
            actionFeedback = (false, "目标设备「\(action.scope.deviceName)」已断开或不再支持当前操作")
            return
        }

        isWorkingAction = true
        Task {
            let result: (Bool, String)
            switch action.kind {
            case let .uninstallApplication(_, bundleID):
                result = await DeviceHubService.uninstallApp(bundleID: bundleID, from: target)
                if result.0 {
                    await hub.loadDetails(for: target.id, force: true)
                }
            case .reboot:
                result = await DeviceHubService.rebootDevice(target)
                if result.0 {
                    await hub.refreshDevices(force: true, silent: true)
                }
            }
            actionFeedback = result
            isWorkingAction = false
        }
    }

    /// 描述文件删除按确认时的文件集合执行，并用实际成功数量生成反馈状态。
    private func executeProfileRemoval(_ request: PendingProfileRemovalRequest) {
        pendingProfileRemoval = nil
        guard let target = request.scope.resolve(in: hub.devices) else {
            actionFeedback = (false, "目标设备「\(request.scope.deviceName)」已断开，无法移除描述文件")
            return
        }

        isWorkingAction = true
        Task {
            var removedCount = 0
            for profile in request.profiles {
                let result = await DeviceHubService.removeProvisioningProfile(uuid: profile.uuid, from: target)
                if result.0 {
                    removedCount += 1
                }
            }
            let summary = DeviceProfileRemovalSummary(
                requestedCount: request.profiles.count,
                removedCount: removedCount
            )
            actionFeedback = (summary.succeeded, summary.message)
            isWorkingAction = false
            await hub.loadDetails(for: target.id, force: true)
        }
    }

    private func triggerScreenshotCapture(openDiagnostics: Bool = true) {
        guard let target = activeOnlineDevice, !isCapturingScreenshot else { return }
        let targetDeviceID = target.id
        isWorkingAction = true
        isCapturingScreenshot = true
        Task {
            let res = await hub.captureScreenshot(for: target)
            defer {
                isWorkingAction = false
                isCapturingScreenshot = false
            }
            guard activeOnlineDevice?.physicalIdentityKey == target.physicalIdentityKey else { return }
            actionFeedback = res
            if res.0, let newest = hub.latestScreenshot(forDeviceID: targetDeviceID) {
                selectedScreenshotID = newest.id
                if openDiagnostics && target.supportsCoreDeviceCommands {
                    selectedSection = .captureDiagnostics
                }
            }
        }
    }

    private func syncMacPasteboardToDevice(_ device: ConnectedIOSDevice) {
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        isWorkingAction = true
        Task {
            let res = await DeviceHubService.copyTextToDevicePasteboard(text, on: device)
            actionFeedback = res
            if res.0 { store.showToast(res.1) }
            isWorkingAction = false
        }
    }

    private func chooseAndBatchInstallLocalIPA() {
        guard !hub.isBatchInstalling, !store.isInstallingToDevice, !isWorkingAction,
              !batchInstallableDevices.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.title = "选择要安装到 \(batchInstallableDevices.count) 台可直装真机的 IPA 文件"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [UTType(filenameExtension: "ipa") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        runBatchInstall(ipaPath: url.path, displayLabel: url.lastPathComponent)
    }

    private func runBatchInstall(ipaPath: String, displayLabel: String) {
        let targets = batchInstallableDevices
        guard !targets.isEmpty else { return }
        let start = Date()
        Task {
            let outcomes = await hub.batchInstall(ipaPath: ipaPath, to: targets)
            let elapsed = Date().timeIntervalSince(start)
            for o in outcomes {
                hub.recordInstallAttempt(
                    deviceName: o.deviceName,
                    ipaFileName: displayLabel,
                    succeeded: o.succeeded,
                    message: o.message,
                    durationSeconds: elapsed
                )
            }
            let okCount = outcomes.filter(\.succeeded).count
            actionFeedback = (
                okCount == outcomes.count,
                "批量安装「\(displayLabel)」完成：\(okCount) / \(outcomes.count) 台设备成功"
            )
            let installed = Set(outcomes.filter(\.succeeded).map(\.deviceID))
            for target in targets where installed.contains(target.id) {
                await hub.loadDetails(for: target.id, force: true)
            }
        }
    }

    private func screenshotPixelSize(_ img: NSImage) -> (width: Int, height: Int) {
        if let rep = img.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            return (rep.pixelsWide, rep.pixelsHigh)
        }
        return (Int(img.size.width), Int(img.size.height))
    }

    private func copyImageToPasteboard(_ img: NSImage) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([img])
        store.showToast("已将真机高清截图复制到剪贴板")
    }

    private func chooseAndInstallLocalIPA(to device: ConnectedIOSDevice) {
        let panel = NSOpenPanel()
        panel.title = "选择要安装到「\(DeviceHubService.displayName(for: device, privacyMode: store.presentationPrivacyMode))」的 IPA 文件"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [UTType(filenameExtension: "ipa") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        verifyAndInstallIPA(atPath: url.path, to: device)
    }

    /// 安装前极速准入预检：提前拦截 App Store 包 / 过期描述文件 / 未授权 UDID，并支持一键跳转「IPA 重签名」
    private func verifyAndInstallIPA(atPath ipaPath: String, to device: ConnectedIOSDevice) {
        isWorkingAction = true
        blockedInstallIPAPath = nil
        Task {
            if let policy = await DeviceInstallService.readInstallPolicy(forIPAAt: ipaPath) {
                let elig = DeviceInstallService.evaluateEligibility(
                    device: device,
                    policy: policy,
                    fallbackIsAppStore: policy.isAppStoreBuild
                )
                if !elig.canInstall {
                    let reason = elig.blockingReason ?? elig.badgeText
                    actionFeedback = (false, "安装前预检拦截：\(reason)")
                    blockedInstallIPAPath = policy.isAppStoreBuild ? nil : ipaPath
                    isWorkingAction = false
                    return
                }
            }
            let start = Date()
            let res = await store.installIPA(ipaPath, to: device)
            let elapsed = Date().timeIntervalSince(start)
            hub.recordInstallAttempt(
                deviceName: device.name,
                ipaFileName: URL(fileURLWithPath: ipaPath).lastPathComponent,
                succeeded: res.0,
                message: res.1,
                durationSeconds: elapsed
            )
            actionFeedback = res
            blockedInstallIPAPath = res.0 ? nil : ipaPath
            isWorkingAction = false
            if res.0 { await hub.loadDetails(for: device.id, force: true) }
        }
    }

    private func exportAppleDevicesTSV(devices: [ConnectedIOSDevice]) {
        guard !devices.isEmpty else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Apple-Devices-Registration.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        let tsv = DeviceHubService.applePortalDevicesTSV(for: devices)
        do {
            try tsv.write(to: dest, atomically: true, encoding: .utf8)
            store.showToast("已导出 \(devices.count) 台设备登记表（可直接上传至 Apple Developer 后台）")
        } catch {
            actionFeedback = (false, "导出设备登记表失败：\(error.localizedDescription)")
        }
    }

    private func exportAllScreenshotsToFolder() {
        let shots = activeDeviceScreenshots
        guard !shots.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.title = "选择导出当前真机 \(shots.count) 张截屏的目录"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        Task {
            let exported = await Task.detached(priority: .userInitiated) {
                var count = 0
                for shot in shots {
                    let src = URL(fileURLWithPath: shot.filePath)
                    let dest = dir.appendingPathComponent(src.lastPathComponent)
                    try? FileManager.default.removeItem(at: dest)
                    if (try? FileManager.default.copyItem(at: src, to: dest)) != nil {
                        count += 1
                    }
                }
                return count
            }.value
            store.showToast("已导出当前真机 \(exported) 张高清截屏")
            NSWorkspace.shared.open(dir)
        }
    }

    private func openSystemConsoleApp() {
        let consoleURL = URL(fileURLWithPath: "/System/Applications/Utilities/Console.app")
        NSWorkspace.shared.open(consoleURL)
    }

    private func chooseAndInstallProfile(to device: ConnectedIOSDevice) {
        let panel = NSOpenPanel()
        panel.title = "选择要安装到「\(DeviceHubService.displayName(for: device, privacyMode: store.presentationPrivacyMode))」的描述文件 (.mobileprovision)"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [UTType(filenameExtension: "mobileprovision") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        installProfileToDevice(atPath: url.path, to: device)
    }

    private func installProfileToDevice(atPath path: String, to device: ConnectedIOSDevice) {
        isWorkingAction = true
        Task {
            let res = await DeviceHubService.installProvisioningProfile(atPath: path, to: device)
            actionFeedback = res
            isWorkingAction = false
            if res.0 { await hub.loadDetails(for: device.id, force: true) }
        }
    }

    private func exportDocumentsSandbox(bundleID: String, device: ConnectedIOSDevice) {
        let panel = NSOpenPanel()
        panel.title = "选择沙盒 Documents 导出目录"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        isWorkingAction = true
        Task {
            let res = await DeviceHubService.exportAppDocuments(bundleID: bundleID, from: device, destinationDir: url.path)
            isWorkingAction = false
            actionFeedback = res
            if res.0 { NSWorkspace.shared.open(url) }
        }
    }

    private func saveScreenshotFile(from sourcePath: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = URL(fileURLWithPath: sourcePath).lastPathComponent
        panel.allowedContentTypes = [.png]
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        Task {
            let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    if FileManager.default.fileExists(atPath: dest.path) {
                        try FileManager.default.removeItem(at: dest)
                    }
                    try FileManager.default.copyItem(atPath: sourcePath, toPath: dest.path)
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }.value
            switch result {
            case .success:
                store.showToast("已保存至 \(dest.lastPathComponent)")
            case .failure(let error):
                actionFeedback = (false, "保存失败：\(error.localizedDescription)")
            }
        }
    }

    private func handleDroppedIPA(_ providers: [NSItemProvider]) -> Bool {
        guard let device = activeOnlineDevice,
              let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
            else if let u = item as? URL { url = u }
            else { url = nil }
            if let path = url?.path, path.lowercased().hasSuffix(".ipa") {
                Task { @MainActor in
                    verifyAndInstallIPA(atPath: path, to: device)
                }
            }
        }
        return true
    }
}

// MARK: - Full-Size Interactive Screenshot Lightbox Viewer

private struct DeviceScreenshotLightboxSheet: View {
    let initialItem: DeviceScreenshotItem
    let allItems: [DeviceScreenshotItem]
    let resolvedColorScheme: ColorScheme
    let onCopy: (NSImage) -> Void
    let onSaveAs: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var currentID: UUID
    @State private var actualPixelZoom: Bool = false
    @State private var activeTool: ScreenshotAnnotationTool? = nil
    @State private var strokesByScreenshotID: [UUID: [ScreenshotAnnotationStroke]] = [:]
    @State private var draftStroke: ScreenshotAnnotationStroke? = nil

    init(
        initialItem: DeviceScreenshotItem,
        allItems: [DeviceScreenshotItem],
        resolvedColorScheme: ColorScheme,
        onCopy: @escaping (NSImage) -> Void,
        onSaveAs: @escaping (String) -> Void
    ) {
        self.initialItem = initialItem
        self.allItems = allItems.isEmpty ? [initialItem] : allItems
        self.resolvedColorScheme = resolvedColorScheme
        self.onCopy = onCopy
        self.onSaveAs = onSaveAs
        self._currentID = State(initialValue: initialItem.id)
    }

    private var currentIndex: Int {
        allItems.firstIndex(where: { $0.id == currentID }) ?? 0
    }

    private var currentItem: DeviceScreenshotItem {
        guard allItems.indices.contains(currentIndex) else { return initialItem }
        return allItems[currentIndex]
    }

    private var currentStrokes: [ScreenshotAnnotationStroke] {
        strokesByScreenshotID[currentItem.id] ?? []
    }

    var body: some View {
        let img = MediaCacheService.shared.deviceScreenshotImage(atPath: currentItem.filePath)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(URL(fileURLWithPath: currentItem.filePath).lastPathComponent)
                        .font(AppFont.bodySemibold)
                        .lineLimit(1)
                    Text("\(currentItem.deviceName) · \(AppDateFormat.formatTimeSeconds(currentItem.capturedAt))")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 6)

                // 轻量矢量标注工具栏（红框 / 箭头 / 马赛克）
                HStack(spacing: 4) {
                    Button {
                        activeTool = nil
                    } label: {
                        Label("浏览", systemImage: "hand.point.up.left")
                            .font(AppFont.caption)
                    }
                    .buttonStyle(.bordered)
                    .tint(activeTool == nil ? .accentColor : nil)
                    .controlSize(.small)

                    ForEach(ScreenshotAnnotationTool.allCases) { tool in
                        Button {
                            activeTool = (activeTool == tool) ? nil : tool
                            if activeTool != nil { actualPixelZoom = false }
                        } label: {
                            Label(tool.title, systemImage: tool.iconName)
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .tint(activeTool == tool ? .red : nil)
                        .controlSize(.small)
                    }

                    if !currentStrokes.isEmpty {
                        Button {
                            var list = currentStrokes
                            list.removeLast()
                            strokesByScreenshotID[currentItem.id] = list
                        } label: {
                            Image(systemName: "arrow.uturn.backward")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .keyboardShortcut("z", modifiers: .command)
                        .help("撤销上一笔标注 (⌘Z)")

                        Button {
                            strokesByScreenshotID[currentItem.id] = []
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("清空当前图片全部标注")
                    }
                }

                if allItems.count > 1 {
                    HStack(spacing: 4) {
                        Button {
                            let prev = (currentIndex - 1 + allItems.count) % allItems.count
                            currentID = allItems[prev].id
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Text("\(currentIndex + 1)/\(allItems.count)")
                            .font(AppFont.code(11))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 36)

                        Button {
                            let next = (currentIndex + 1) % allItems.count
                            currentID = allItems[next].id
                        } label: {
                            Image(systemName: "chevron.right")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                if activeTool == nil {
                    Button {
                        actualPixelZoom.toggle()
                    } label: {
                        Label(actualPixelZoom ? "适应" : "1:1", systemImage: actualPixelZoom ? "arrow.down.right.and.arrow.up.left" : "plus.magnifyingglass")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if let img {
                    Button {
                        let rendered = currentStrokes.isEmpty ? img : Self.composeAnnotatedImage(base: img, strokes: currentStrokes)
                        onCopy(rendered)
                    } label: {
                        Label(currentStrokes.isEmpty ? "复制" : "复制标注图", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .keyboardShortcut("c", modifiers: .command)
                    .help("将当前画面（含标注）复制到剪贴板 (⌘C)")
                }

                if let img, !currentStrokes.isEmpty {
                    Button {
                        saveAnnotatedCopy(base: img, strokes: currentStrokes)
                    } label: {
                        Label("存标注副本", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("另存为带标注的新 PNG 副本，保留原始无损截屏")
                } else {
                    Button {
                        onSaveAs(currentItem.filePath)
                    } label: {
                        Label("另存为", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button("关闭") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            AppDivider()

            ZStack {
                (resolvedColorScheme == .dark ? Color.black.opacity(0.86) : Color(nsColor: .underPageBackgroundColor))

                if let img {
                    if actualPixelZoom && activeTool == nil {
                        ScrollView([.horizontal, .vertical]) {
                            Image(nsImage: img)
                                .padding(20)
                        }
                    } else {
                        annotatableImageStage(image: img)
                            .padding(20)
                    }
                } else {
                    Text("无法加载图片文件")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 920, height: 740)
        .environment(\.colorScheme, resolvedColorScheme)
        .preferredColorScheme(resolvedColorScheme)
    }

    private func annotatableImageStage(image: NSImage) -> some View {
        let aspect = max(0.1, image.size.width / max(1, image.size.height))
        let allStrokes = currentStrokes + (draftStroke.map { [$0] } ?? [])

        return Image(nsImage: image)
            .resizable()
            .aspectRatio(aspect, contentMode: .fit)
            .overlay {
                GeometryReader { geo in
                    Canvas { ctx, size in
                        for stroke in allStrokes {
                            let sx = stroke.startNormalizedX * size.width
                            let sy = stroke.startNormalizedY * size.height
                            let ex = stroke.endNormalizedX * size.width
                            let ey = stroke.endNormalizedY * size.height
                            let rect = CGRect(
                                x: min(sx, ex),
                                y: min(sy, ey),
                                width: abs(ex - sx),
                                height: abs(ey - sy)
                            )
                            switch stroke.tool {
                            case .rectangle:
                                ctx.stroke(
                                    Path(roundedRect: rect, cornerRadius: 3),
                                    with: .color(.red),
                                    lineWidth: 2.5
                                )
                            case .arrow:
                                var path = Path()
                                path.move(to: CGPoint(x: sx, y: sy))
                                path.addLine(to: CGPoint(x: ex, y: ey))
                                let angle = atan2(ey - sy, ex - sx)
                                let headLen: CGFloat = 13
                                let spread: CGFloat = .pi / 6
                                let p1 = CGPoint(x: ex - headLen * cos(angle - spread), y: ey - headLen * sin(angle - spread))
                                let p2 = CGPoint(x: ex - headLen * cos(angle + spread), y: ey - headLen * sin(angle + spread))
                                path.move(to: CGPoint(x: ex, y: ey))
                                path.addLine(to: p1)
                                path.move(to: CGPoint(x: ex, y: ey))
                                path.addLine(to: p2)
                                ctx.stroke(path, with: .color(.red), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                            case .mosaic:
                                let block: CGFloat = 8
                                let cols = max(1, Int(ceil(rect.width / block)))
                                let rows = max(1, Int(ceil(rect.height / block)))
                                for r in 0..<rows {
                                    for c in 0..<cols {
                                        let cell = CGRect(
                                            x: rect.minX + CGFloat(c) * block,
                                            y: rect.minY + CGFloat(r) * block,
                                            width: min(block, rect.maxX - (rect.minX + CGFloat(c) * block)),
                                            height: min(block, rect.maxY - (rect.minY + CGFloat(r) * block))
                                        )
                                        let shade = ((r + c) % 2 == 0) ? 0.36 : 0.56
                                        ctx.fill(Path(cell), with: .color(Color(white: shade).opacity(0.92)))
                                    }
                                }
                            }
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { value in
                                guard let tool = activeTool, geo.size.width > 1, geo.size.height > 1 else { return }
                                let sx = min(max(value.startLocation.x / geo.size.width, 0), 1)
                                let sy = min(max(value.startLocation.y / geo.size.height, 0), 1)
                                let ex = min(max(value.location.x / geo.size.width, 0), 1)
                                let ey = min(max(value.location.y / geo.size.height, 0), 1)
                                draftStroke = ScreenshotAnnotationStroke(
                                    tool: tool,
                                    startNormalizedX: sx,
                                    startNormalizedY: sy,
                                    endNormalizedX: ex,
                                    endNormalizedY: ey
                                )
                            }
                            .onEnded { _ in
                                if let finished = draftStroke {
                                    var list = strokesByScreenshotID[currentItem.id] ?? []
                                    list.append(finished)
                                    strokesByScreenshotID[currentItem.id] = list
                                }
                                draftStroke = nil
                            }
                    )
                }
            }
            .shadow(color: .black.opacity(0.24), radius: 16, x: 0, y: 6)
    }

    private func saveAnnotatedCopy(base: NSImage, strokes: [ScreenshotAnnotationStroke]) {
        let rendered = Self.composeAnnotatedImage(base: base, strokes: strokes)
        let panel = NSSavePanel()
        let baseName = URL(fileURLWithPath: currentItem.filePath).deletingPathExtension().lastPathComponent
        panel.nameFieldStringValue = "\(baseName)-annotated.png"
        if panel.runModal() == .OK, let url = panel.url,
           let tiff = rendered.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url, options: .atomic)
        }
    }

    /// 将归一化矢量标注按原图真实像素分辨率栅格化叠加（零 Retina 缩水、零废弃 lockFocus，不修改磁盘原图）
    static func composeAnnotatedImage(base: NSImage, strokes: [ScreenshotAnnotationStroke]) -> NSImage {
        let cgBase = base.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let pixelWidth = cgBase?.width ?? max(1, Int(base.size.width))
        let pixelHeight = cgBase?.height ?? max(1, Int(base.size.height))
        guard pixelWidth > 0, pixelHeight > 0 else { return base }

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
            return base
        }

        let size = CGSize(width: CGFloat(pixelWidth), height: CGFloat(pixelHeight))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        let ctx = nsCtx.cgContext
        if let cgBase {
            ctx.draw(cgBase, in: CGRect(origin: .zero, size: size))
        } else {
            base.draw(in: NSRect(origin: .zero, size: size))
        }
        let lineWidth = max(3.0, min(size.width, size.height) * 0.0055)
        for stroke in strokes {
            // SwiftUI 坐标系 Y 向下，CGContext 原点在左下角，需翻转 Y
            let sx = stroke.startNormalizedX * size.width
            let sy = (1.0 - stroke.startNormalizedY) * size.height
            let ex = stroke.endNormalizedX * size.width
            let ey = (1.0 - stroke.endNormalizedY) * size.height
            let rect = CGRect(x: min(sx, ex), y: min(sy, ey), width: abs(ex - sx), height: abs(ey - sy))
            switch stroke.tool {
            case .rectangle:
                ctx.setStrokeColor(NSColor.systemRed.cgColor)
                ctx.setLineWidth(lineWidth)
                ctx.stroke(rect)
            case .arrow:
                ctx.setStrokeColor(NSColor.systemRed.cgColor)
                ctx.setLineWidth(lineWidth)
                ctx.setLineCap(.round)
                ctx.beginPath()
                ctx.move(to: CGPoint(x: sx, y: sy))
                ctx.addLine(to: CGPoint(x: ex, y: ey))
                let angle = atan2(ey - sy, ex - sx)
                let headLen = max(18.0, lineWidth * 4.5)
                let spread: CGFloat = .pi / 6
                ctx.move(to: CGPoint(x: ex, y: ey))
                ctx.addLine(to: CGPoint(x: ex - headLen * cos(angle - spread), y: ey - headLen * sin(angle - spread)))
                ctx.move(to: CGPoint(x: ex, y: ey))
                ctx.addLine(to: CGPoint(x: ex - headLen * cos(angle + spread), y: ey - headLen * sin(angle + spread)))
                ctx.strokePath()
            case .mosaic:
                let block = max(12.0, min(size.width, size.height) * 0.018)
                let cols = max(1, Int(ceil(rect.width / block)))
                let rows = max(1, Int(ceil(rect.height / block)))
                for r in 0..<rows {
                    for c in 0..<cols {
                        let cell = CGRect(
                            x: rect.minX + CGFloat(c) * block,
                            y: rect.minY + CGFloat(r) * block,
                            width: min(block, rect.maxX - (rect.minX + CGFloat(c) * block)),
                            height: min(block, rect.maxY - (rect.minY + CGFloat(r) * block))
                        )
                        let shade: CGFloat = ((r + c) % 2 == 0) ? 0.34 : 0.54
                        ctx.setFillColor(NSColor(white: shade, alpha: 0.96).cgColor)
                        ctx.fill(cell)
                    }
                }
            }
        }
        NSGraphicsContext.restoreGraphicsState()

        let output = NSImage(size: base.size)
        output.addRepresentation(rep)
        return output
    }
}

// MARK: - Developer App Sandbox Bidirectional File Explorer Sheet (Documents / Library / tmp)

struct DeviceSandboxBrowserSheet: View {
    let device: ConnectedIOSDevice
    let displayName: String
    let app: DeviceInstalledApp
    let resolvedColorScheme: ColorScheme
    let onExportAllDocuments: () -> Void
    let onNotify: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    enum SandboxRoot: String, CaseIterable, Identifiable {
        case documents = "Documents"
        case library = "Library"
        case tmp = "tmp"

        var id: String { rawValue }
    }

    @State private var selectedRoot: SandboxRoot = .documents
    @State private var currentSubdirectory: String = "Documents"
    @State private var entries: [DeviceSandboxFileEntry] = []
    @State private var isLoading: Bool = false
    @State private var isBusyTransfer: Bool = false
    @State private var feedback: (succeeded: Bool, text: String)? = nil
    @State private var isDropTargeted: Bool = false
    @State private var directoryLoadGuard = DeviceSandboxDirectoryLoadGuard()
    @State private var previewFiles = DeviceSandboxPreviewFiles()

    private var canNavigateUp: Bool {
        currentSubdirectory != selectedRoot.rawValue && currentSubdirectory.contains("/")
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部标题栏
            HStack(spacing: 12) {
                Image(systemName: "folder.badge.gearshape")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 36, height: 36)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text("开发包沙盒文件直通车 · \(app.name)")
                        .font(AppFont.sectionTitle)
                        .lineLimit(1)
                    Text("\(app.bundleIdentifier) · 设备：\(displayName)")
                        .font(AppFont.code(11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Button("关闭") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Divider()

            // 目录切换与上传/导出工具栏
            HStack(spacing: 10) {
                Picker("", selection: $selectedRoot) {
                    ForEach(SandboxRoot.allCases) { root in
                        Text(root.rawValue).tag(root)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()

                if canNavigateUp {
                    Button {
                        navigateUp()
                    } label: {
                        Label("上级", systemImage: "arrow.up.left")
                            .font(AppFont.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                }

                Text("/\(currentSubdirectory)")
                    .font(AppFont.code(11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)

                Spacer(minLength: 8)

                Button {
                    chooseAndPushLocalFile()
                } label: {
                    Label("推送文件", systemImage: "arrow.up.doc.fill")
                        .font(AppFont.caption)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .fixedSize()
                .disabled(isBusyTransfer || isLoading)
                .help("选择 Mac 本地 JSON / 配置 / 资源文件直接推送到真机当前沙盒目录")

                Button {
                    onExportAllDocuments()
                } label: {
                    Label("整包导出", systemImage: "square.and.arrow.down.on.square")
                        .font(AppFont.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .disabled(isBusyTransfer)
                .help("导出整个 Documents 目录到 Mac")

                Button {
                    Task { await reloadCurrentDirectory() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isLoading || isBusyTransfer)
                .help("刷新当前目录")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)

            if let fb = feedback {
                HStack(spacing: 8) {
                    Image(systemName: fb.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(fb.succeeded ? .green : .orange)
                    Text(fb.text)
                        .font(AppFont.captionRegular)
                        .foregroundStyle(fb.succeeded ? .green : .orange)
                        .lineLimit(2)
                    Spacer()
                    Button {
                        feedback = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background((fb.succeeded ? Color.green : Color.orange).opacity(0.10))
            }

            Divider()

            // 主文件列表（支持直接拖入 Mac 本地文件推送到当前沙盒目录）
            Group {
                if isLoading {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("正在读取真机沙盒 /\(currentSubdirectory)…")
                            .font(AppFont.secondary)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if entries.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "folder")
                            .font(.system(size: 32))
                            .foregroundStyle(.tertiary)
                        Text("当前目录 /\(currentSubdirectory) 暂无文件")
                            .font(AppFont.secondary)
                            .foregroundStyle(.secondary)
                        Text("可直接将 Mac 上的 JSON / 日志配置 / 测试素材拖入此窗口，一键推送至真机沙盒")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(24)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(entries) { entry in
                                sandboxEntryRow(entry)
                            }
                        }
                        .padding(14)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleDroppedLocalFiles(providers)
            }
            .overlay {
                if isDropTargeted {
                    ZStack {
                        Color.accentColor.opacity(0.12)
                        VStack(spacing: 8) {
                            Image(systemName: "arrow.up.doc.fill")
                                .font(.system(size: 34))
                                .foregroundStyle(Color.accentColor)
                            Text("松开鼠标推送文件至 /\(currentSubdirectory)")
                                .font(AppFont.sectionTitle)
                        }
                        .padding(24)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [7, 4]))
                        )
                    }
                }
            }

            Divider()

            HStack {
                Text("共 \(entries.count) 项 · 支持拖入本地文件直推真机，或单文件秒拉回 Mac 预览")
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.secondary)
                Spacer()
                if isBusyTransfer {
                    ProgressView().controlSize(.mini)
                    Text("传输中…")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
        }
        .frame(width: 740, height: 520)
        .environment(\.colorScheme, resolvedColorScheme)
        .preferredColorScheme(resolvedColorScheme)
        .onChange(of: selectedRoot) { _, newRoot in
            currentSubdirectory = newRoot.rawValue
            Task { await reloadCurrentDirectory() }
        }
        .onDisappear {
            previewFiles.cleanup()
        }
        .task {
            await reloadCurrentDirectory()
        }
    }

    private func sandboxEntryRow(_ entry: DeviceSandboxFileEntry) -> some View {
        HStack(spacing: 10) {
            Image(systemName: iconName(for: entry))
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(entry.isDirectory ? Color.accentColor : Color.secondary)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(AppFont.bodyMedium)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 8) {
                    Text(entry.isDirectory ? "文件夹" : ByteCountFormatter.string(fromByteCount: entry.sizeBytes, countStyle: .file))
                        .font(AppFont.code(10.5))
                        .foregroundStyle(.secondary)
                    if let dt = entry.modifiedAt {
                        Text(AppDateFormat.formatDateTime(dt))
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.tertiary)
                    }
                }
            }

            Spacer(minLength: 8)

            if entry.isDirectory {
                Button("进入") {
                    currentSubdirectory = entry.remotePath
                    Task { await reloadCurrentDirectory() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .disabled(isLoading || isBusyTransfer)
            } else {
                Button {
                    quickLookSandboxFile(entry)
                } label: {
                    Label("快速查看", systemImage: "eye")
                        .font(AppFont.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .disabled(isBusyTransfer)
            }

            Button {
                saveSandboxEntryToMac(entry)
            } label: {
                Label("拉取", systemImage: "square.and.arrow.down")
                    .font(AppFont.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
            .disabled(isBusyTransfer)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            if entry.isDirectory {
                currentSubdirectory = entry.remotePath
                Task { await reloadCurrentDirectory() }
            } else {
                quickLookSandboxFile(entry)
            }
        }
    }

    private func iconName(for entry: DeviceSandboxFileEntry) -> String {
        if entry.isDirectory { return "folder.fill" }
        let ext = URL(fileURLWithPath: entry.name).pathExtension.lowercased()
        switch ext {
        case "sqlite", "sqlite3", "db", "realm": return "cylinder.split.1x2.fill"
        case "json", "plist", "xml", "yaml", "yml": return "curlybraces"
        case "log", "txt", "md", "csv": return "doc.text.fill"
        case "png", "jpg", "jpeg", "webp", "heic": return "photo.fill"
        default: return "doc.fill"
        }
    }

    private func navigateUp() {
        let comps = currentSubdirectory.split(separator: "/").dropLast()
        if comps.isEmpty {
            currentSubdirectory = selectedRoot.rawValue
        } else {
            currentSubdirectory = comps.joined(separator: "/")
        }
        Task { await reloadCurrentDirectory() }
    }

    private func reloadCurrentDirectory() async {
        let request = directoryLoadGuard.begin(directory: currentSubdirectory)
        isLoading = true
        let res = await DeviceHubService.listAppSandboxFiles(
            bundleID: app.bundleIdentifier,
            subdirectory: request.directory,
            on: device
        )
        guard directoryLoadGuard.shouldApply(request) else { return }
        isLoading = false
        if res.succeeded {
            entries = res.files
        } else {
            entries = []
            feedback = (false, res.error ?? "读取沙盒目录失败")
        }
    }

    private func quickLookSandboxFile(_ entry: DeviceSandboxFileEntry) {
        isBusyTransfer = true
        let tmpDir = previewFiles.createDirectory()
        let dest = tmpDir.appendingPathComponent(entry.name)
        Task {
            let res = await DeviceHubService.pullSandboxItem(
                bundleID: app.bundleIdentifier,
                remotePath: entry.remotePath,
                destinationURL: dest,
                from: device
            )
            isBusyTransfer = false
            if res.0 {
                NSWorkspace.shared.open(dest)
                feedback = (true, "已在 Mac 默认应用中打开「\(entry.name)」")
            } else {
                feedback = res
            }
        }
    }

    private func saveSandboxEntryToMac(_ entry: DeviceSandboxFileEntry) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = entry.name
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        isBusyTransfer = true
        Task {
            let res = await DeviceHubService.pullSandboxItem(
                bundleID: app.bundleIdentifier,
                remotePath: entry.remotePath,
                destinationURL: dest,
                from: device
            )
            isBusyTransfer = false
            feedback = res
            if res.0 {
                onNotify(res.1)
                NSWorkspace.shared.activateFileViewerSelecting([dest])
            }
        }
    }

    private func chooseAndPushLocalFile() {
        let panel = NSOpenPanel()
        panel.title = "选择要推送至「\(app.name)」/\(currentSubdirectory) 的本地文件"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        pushLocalFile(url)
    }

    private func pushLocalFile(_ url: URL) {
        isBusyTransfer = true
        Task {
            let res = await DeviceHubService.pushFileToSandbox(
                bundleID: app.bundleIdentifier,
                localURL: url,
                destinationDirectory: currentSubdirectory,
                to: device
            )
            isBusyTransfer = false
            feedback = res
            if res.0 {
                onNotify(res.1)
                await reloadCurrentDirectory()
            }
        }
    }

    private func handleDroppedLocalFiles(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
            else if let u = item as? URL { url = u }
            else { url = nil }
            if let url {
                Task { @MainActor in
                    pushLocalFile(url)
                }
            }
        }
        return true
    }
}
