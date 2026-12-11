import SwiftUI
import AppKit
import UniformTypeIdentifiers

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

    @State private var selectedSection: WorkbenchSection = .overview
    @State private var appFilter: AppListFilter = .developer
    @State private var appSearchQuery: String = ""
    @State private var crashSearchQuery: String = ""
    @State private var selectedBundleID: String = ""
    @State private var revealSerialNumber: Bool = false
    @State private var isWorkingAction: Bool = false
    @State private var actionFeedback: (succeeded: Bool, text: String)? = nil
    @State private var blockedInstallIPAPath: String? = nil
    @State private var isDropTargeted: Bool = false

    // 截屏选中与全屏 Lightbox 预览
    @State private var selectedScreenshotID: UUID? = nil
    @State private var lightboxScreenshot: DeviceScreenshotItem? = nil

    // 危险操作二次确认（防误卸载个人 App / 防误点重启）
    @State private var pendingUninstallApp: DeviceInstalledApp? = nil
    @State private var showRebootConfirm: Bool = false

    // DeepLink 唤起状态
    @State private var deepLinkInput: String = ""
    @State private var newTemplateName: String = ""
    @State private var newTemplateURL: String = ""

    private var hub: DeviceHubStore { store.deviceHub }
    private var onlineDevices: [ConnectedIOSDevice] { hub.availableDevices }
    private var activeOnlineDevice: ConnectedIOSDevice? {
        if let sel = hub.selectedDeviceID, let found = onlineDevices.first(where: { $0.id == sel }) {
            return found
        }
        return onlineDevices.first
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
        hub.installedApps.filter { $0.isDeveloperApp || $0.bundleIdentifier == activeProjectBundleID }.count
    }

    private var filteredApps: [DeviceInstalledApp] {
        let base: [DeviceInstalledApp]
        switch appFilter {
        case .developer:
            base = hub.installedApps.filter { $0.isDeveloperApp || $0.bundleIdentifier == activeProjectBundleID }
        case .all:
            base = hub.installedApps
        }
        let q = appSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return base }
        return base.filter {
            $0.name.localizedCaseInsensitiveContains(q) || $0.bundleIdentifier.localizedCaseInsensitiveContains(q)
        }
    }

    private var activeScreenshot: DeviceScreenshotItem? {
        if let sel = selectedScreenshotID,
           let match = hub.capturedScreenshots.first(where: { $0.id == sel }) {
            return match
        }
        return hub.capturedScreenshots.first
    }

    private var filteredCrashLogs: [DeviceCrashLogItem] {
        let q = crashSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return hub.crashLogFiles }
        return hub.crashLogFiles.filter { $0.fileName.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let device = activeOnlineDevice {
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

                    switch selectedSection {
                    case .overview:
                        deviceOverviewSection(device: device)
                    case .apps:
                        appManagerSection(device: device)
                    case .captureDiagnostics:
                        captureAndDiagnosticsSection(device: device)
                    }
                } else {
                    offlineFullPageCanvas
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .topLeading)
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
                        Text("松开鼠标立即安装到「\(dev.name)」")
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
                allItems: hub.capturedScreenshots,
                resolvedColorScheme: store.resolvedColorScheme,
                onCopy: { img in copyImageToPasteboard(img) },
                onSaveAs: { path in saveScreenshotFile(from: path) }
            )
        }
        .alert("确认卸载真机应用？", isPresented: Binding(
            get: { pendingUninstallApp != nil },
            set: { if !$0 { pendingUninstallApp = nil } }
        ), presenting: pendingUninstallApp) { app in
            Button("取消", role: .cancel) {
                pendingUninstallApp = nil
            }
            Button("确认卸载", role: .destructive) {
                guard let dev = activeOnlineDevice else { return }
                isWorkingAction = true
                Task {
                    let res = await DeviceHubService.uninstallApp(bundleID: app.bundleIdentifier, from: dev)
                    actionFeedback = res
                    isWorkingAction = false
                    if res.0 { await hub.loadDetailsForSelectedDevice() }
                }
            }
        } message: { app in
            Text("即将从真机卸载「\(app.name)」（\(app.bundleIdentifier)），应用本地数据也会一并清除，请确认无误。")
        }
        .alert("确认重启真机？", isPresented: $showRebootConfirm) {
            Button("取消", role: .cancel) {}
            Button("确认重启", role: .destructive) {
                guard let dev = activeOnlineDevice else { return }
                isWorkingAction = true
                Task {
                    let res = await DeviceHubService.rebootDevice(dev)
                    actionFeedback = res
                    isWorkingAction = false
                }
            }
        } message: {
            Text("将向「\(activeOnlineDevice?.name ?? "当前真机")」发送重启指令，设备重启期间连接会暂时断开。")
        }
        .onAppear {
            hub.isWorkbenchVisible = true
            if selectedBundleID.isEmpty {
                selectedBundleID = activeProjectBundleID
            }
            if selectedScreenshotID == nil {
                selectedScreenshotID = hub.capturedScreenshots.first?.id
            }
            Task {
                await hub.refreshDevices(force: !hub.hasCompletedInitialScan, silent: true)
                await hub.loadDetailsForSelectedDevice()
            }
        }
        .onDisappear {
            hub.isWorkbenchVisible = false
        }
        .onChange(of: hub.selectedDeviceID) { _, _ in
            actionFeedback = nil
            appSearchQuery = ""
            crashSearchQuery = ""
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

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(onlineDevices) { dev in
                            let isSelected = (dev.id == activeDevice.id)
                            let name = DeviceHubService.displayName(for: dev, privacyMode: store.presentationPrivacyMode)
                            Button {
                                hub.selectDevice(dev.id)
                            } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: dev.model.lowercased().contains("ipad") ? "ipad" : "iphone")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(name)
                                            .font(AppFont.ui(12, weight: isSelected ? .semibold : .medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text("\(dev.osVersion.isEmpty ? "" : "iOS \(dev.osVersion) · ")\(dev.transportLabel)")
                                            .font(AppFont.code(9.5))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                                        .fill(isSelected ? Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.12) : Color.primary.opacity(0.04))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                                        .strokeBorder(isSelected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: isSelected ? 1.2 : AppStroke.hairline)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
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
                        Label("选择本地 .ipa 批量安装到全部 \(onlineDevices.count) 台...", systemImage: "doc.badge.plus")
                    }
                } label: {
                    Label(hub.isBatchInstalling ? "正在并发安装..." : "批量装机 (\(onlineDevices.count) 台)", systemImage: "square.stack.3d.down.forward.fill")
                }
                .menuStyle(.borderedButton)
                .controlSize(.small)
                .fixedSize()
                .disabled(hub.isBatchInstalling || isWorkingAction)
            }
        }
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
                        .controlSize(.mini)
                    }
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 8) {
                    ForEach(onlineDevices) { dev in
                        if let st = hub.batchInstallStatuses[dev.id] {
                            let isOK = st.contains("成功") || st.contains("✅")
                            let isFail = st.contains("失败") || st.contains("❌")
                            HStack(spacing: 8) {
                                Image(systemName: isOK ? "checkmark.circle.fill" : (isFail ? "xmark.octagon.fill" : "arrow.triangle.2.circlepath"))
                                    .foregroundStyle(isOK ? .green : (isFail ? .red : .blue))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(dev.name)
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

            // Card 3: 本次会话装机记录（仅发生装机后按需显示，零空态噪音）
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
                            .controlSize(.mini)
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
                                    Text(String(format: "%.1fs · %@", log.durationSeconds, log.timestamp.formatted(date: .omitted, time: .shortened)))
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
                    Image(systemName: device.model.lowercased().contains("ipad") ? "ipad" : "iphone")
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

                        StatusPill(text: device.transportLabel, icon: device.transport == "wired" ? "cable.connector" : "wifi", tint: .green)
                        if !device.osVersion.isEmpty {
                            StatusPill(text: "iOS \(device.osVersion)", tint: .blue)
                        }
                        if device.developerModeDisabled {
                            StatusPill(text: "未开开发者模式", icon: "exclamationmark.triangle.fill", tint: .orange)
                        } else if hub.isDeviceLocked == true {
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
                        .controlSize(.mini)

                        Button {
                            let card = DeviceHubService.deviceRegistrationSummary(for: device, privacyMode: store.presentationPrivacyMode)
                            ClipboardHelper.copy(card)
                            store.showToast("已复制设备登记信息卡片（含型号、系统与 UDID）")
                        } label: {
                            Label("复制登记卡片", systemImage: "person.text.rectangle")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .help("一键复制设备名、型号、iOS 版本与 UDID，方便直接发送给管理员登记白名单")
                    }
                }

                Spacer(minLength: 10)

                HStack(spacing: 8) {
                    Button {
                        chooseAndInstallLocalIPA(to: device)
                    } label: {
                        Label("安装本地 IPA", systemImage: "iphone.and.arrow.forward")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isWorkingAction)

                    Button {
                        triggerScreenshotCapture()
                    } label: {
                        Label("立即截屏", systemImage: "camera.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isWorkingAction)

                    Button {
                        syncMacPasteboardToDevice(device)
                    } label: {
                        Label("同步剪贴板", systemImage: "doc.on.clipboard")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isWorkingAction)
                    .help("将当前 Mac 剪贴板文本直接发送到手机剪贴板")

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
                                onlineDevices.count > 1 ? "导出全部 \(onlineDevices.count) 台 Apple 设备登记表 (.txt)..." : "导出 Apple 设备登记表 (.txt)...",
                                systemImage: "square.and.arrow.up"
                            )
                        }
                        Button {
                            openSystemConsoleApp()
                        } label: {
                            Label("打开 macOS 系统控制台 (Console.app)", systemImage: "terminal")
                        }
                        Divider()
                        Button(role: .destructive) {
                            showRebootConfirm = true
                        } label: {
                            Label("重启此真机...", systemImage: "power")
                        }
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

            if !hub.capturedScreenshots.isEmpty {
                Button {
                    selectedSection = .captureDiagnostics
                } label: {
                    StatusPill(text: "本次截屏 \(hub.capturedScreenshots.count) 张", icon: "photo", tint: .blue)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Tab 1: Device Overview (100% Full-Width Symmetrical Dashboard, Zero Empty Voids)

    private func deviceOverviewSection(device: ConnectedIOSDevice) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            // Card 1: 全景设备护照 + 对称硬件参数矩阵 + 4 列等宽开发就绪度状态条
            SurfaceCard(padding: 20) {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .center, spacing: 24) {
                        // 左侧：真机轮廓名片
                        HStack(spacing: 16) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .fill(
                                        LinearGradient(
                                            colors: colorScheme == .dark
                                                ? [Color(red: 0.14, green: 0.22, blue: 0.30), Color(red: 0.08, green: 0.12, blue: 0.18)]
                                                : [Color(red: 0.90, green: 0.95, blue: 1.00), Color(red: 0.82, green: 0.89, blue: 0.97)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                    .frame(width: 68, height: 108)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                                            .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1.5)
                                    )

                                VStack(spacing: 8) {
                                    Capsule()
                                        .fill(Color.primary.opacity(0.32))
                                        .frame(width: 20, height: 3.5)
                                    Spacer()
                                    Image(systemName: device.model.lowercased().contains("ipad") ? "ipad" : "iphone")
                                        .font(.system(size: 24, weight: .light))
                                        .foregroundStyle(Color.accentColor)
                                    Spacer()
                                    Capsule()
                                        .fill(Color.primary.opacity(0.22))
                                        .frame(width: 24, height: 2.5)
                                }
                                .padding(.vertical, 9)
                                .frame(width: 68, height: 108)
                            }

                            VStack(alignment: .leading, spacing: 7) {
                                Text(device.model.isEmpty ? device.name : device.model)
                                    .font(AppFont.display(18, weight: .bold))
                                if !device.productType.isEmpty {
                                    Text("型号标识：\(device.productType)")
                                        .font(AppFont.code(11.5))
                                        .foregroundStyle(.secondary)
                                }
                                FlowLayout(spacing: 6) {
                                    if !device.formattedStorageCapacity.isEmpty {
                                        StatusPill(text: device.formattedStorageCapacity, icon: "internaldrive", tint: .blue)
                                    }
                                    if !device.cpuArchitecture.isEmpty {
                                        StatusPill(text: device.cpuArchitecture, icon: "cpu", tint: .purple)
                                    }
                                    if !device.biometrics.isEmpty {
                                        StatusPill(text: device.biometrics, icon: "faceid", tint: .teal)
                                    }
                                }
                                Text("开发态应用 \(developerAppsCount) 个 · 描述文件 \(hub.installedProfiles.count) 个")
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(minWidth: 270, alignment: .leading)

                        Divider()
                            .frame(height: 104)

                        // 右侧：严格对称 2 列 × 3 行硬件规格网格
                        LazyVGrid(
                            columns: [
                                GridItem(.flexible(), spacing: 18, alignment: .leading),
                                GridItem(.flexible(), spacing: 18, alignment: .leading)
                            ],
                            spacing: 12
                        ) {
                            specCell(
                                label: "系统版本",
                                value: device.osBuildVersion.isEmpty ? "iOS \(device.osVersion)" : "iOS \(device.osVersion) (\(device.osBuildVersion))"
                            )
                            specCell(label: "连接方式", value: device.transportLabel)
                            specCell(
                                label: "机身容量",
                                value: device.formattedStorageCapacity.isEmpty ? "--" : device.formattedStorageCapacity
                            )
                            specCell(
                                label: "处理器架构",
                                value: device.cpuArchitecture.isEmpty ? "arm64" : device.cpuArchitecture
                            )
                            ecidSpecCell(ecid: device.ecid)
                            serialSpecCell(serial: device.serialNumber)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Divider()

                    // 底部：4 列完全等宽对称开发就绪度状态条（点对点严丝合缝）
                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: 12),
                            GridItem(.flexible(), spacing: 12),
                            GridItem(.flexible(), spacing: 12),
                            GridItem(.flexible(), spacing: 12)
                        ],
                        spacing: 12
                    ) {
                        readinessTile(
                            title: "配对信任",
                            value: device.pairingState == "unpaired" ? "未信任" : "已配对",
                            ok: device.pairingState != "unpaired"
                        )
                        readinessTile(
                            title: "开发者模式",
                            value: device.developerModeDisabled ? "未开启" : "已开启",
                            ok: !device.developerModeDisabled
                        )
                        readinessTile(
                            title: "DDI 调试镜像",
                            value: device.ddiServicesAvailable ? "已就绪" : "待挂载",
                            ok: device.ddiServicesAvailable
                        )
                        readinessTile(
                            title: "设备解锁状态",
                            value: hub.isDeviceLocked == true ? "已锁屏" : (hub.isDeviceLocked == false ? "已解锁" : "在线"),
                            ok: hub.isDeviceLocked != true
                        )
                    }
                }
            }

            // Card 2: 全宽对称快捷直装与拖放装机区
            SurfaceCard(padding: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeaderRow(
                        title: "快捷直装 IPA",
                        subtitle: "支持一键安装当前工程最新归档产物，或将电脑中的任意 .ipa 拖放到此页面直接安装",
                        icon: "iphone.and.arrow.forward"
                    )

                    Divider()

                    Grid(alignment: .center, horizontalSpacing: 14, verticalSpacing: 12) {
                        GridRow {
                            // 左侧：当前工程最新构建直装
                            HStack(spacing: 12) {
                                Image(systemName: "shippingbox.fill")
                                    .font(.system(size: 18))
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 34, height: 34)
                                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                                if let latest = latestProjectIPA, let ipaPath = latest.ipaPath {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(latest.projectName) v\(latest.version) (\(latest.buildNumber))")
                                            .font(AppFont.bodySemibold)
                                            .lineLimit(1)
                                        Text("\(latest.packagingType.shortTitle) · \(latest.formattedFileSize)")
                                            .font(AppFont.captionRegular)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 6)
                                    Button {
                                        verifyAndInstallIPA(atPath: ipaPath, to: device)
                                    } label: {
                                        Label("一键安装", systemImage: "arrow.down.circle.fill")
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                    .disabled(isWorkingAction)
                                } else {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("当前工程暂无可直装归档 IPA")
                                            .font(AppFont.bodyMedium)
                                        Text("前往「打包与日志」完成打包后，可在此一键直装到真机")
                                            .font(AppFont.captionRegular)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                            .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                                    .strokeBorder(Color.accentColor.opacity(0.18), lineWidth: AppStroke.hairline)
                            )

                            // 右侧：选择或拖放任意本地 IPA
                            HStack(spacing: 12) {
                                Image(systemName: "arrow.down.doc.fill")
                                    .font(.system(size: 18))
                                    .foregroundStyle(.green)
                                    .frame(width: 34, height: 34)
                                    .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                                VStack(alignment: .leading, spacing: 2) {
                                    Text("安装本地任意 .ipa 文件")
                                        .font(AppFont.bodySemibold)
                                    Text("可直接拖拽 .ipa 到本窗口，或点击右侧选择文件")
                                        .font(AppFont.captionRegular)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 6)
                                Button {
                                    chooseAndInstallLocalIPA(to: device)
                                } label: {
                                    Label("选择文件", systemImage: "folder")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(isWorkingAction)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.10), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                            )
                        }
                    }
                }
            }

            // Card 3: 本次会话装机记录（仅发生装机后按需显示，零空态噪音）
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
                            .controlSize(.mini)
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
                                    Text(String(format: "%.1fs · %@", log.durationSeconds, log.timestamp.formatted(date: .omitted, time: .shortened)))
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
    }

    private func specCell(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(AppFont.code(10.5))
                .foregroundStyle(.secondary)
            Text(value)
                .font(AppFont.bodyMedium)
                .lineLimit(1)
                .textSelection(.enabled)
        }
    }

    private func ecidSpecCell(ecid: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("ECID")
                .font(AppFont.code(10.5))
                .foregroundStyle(.secondary)
            HStack(spacing: 5) {
                Text(ecid.isEmpty ? "--" : ecid)
                    .font(AppFont.code(11.5, weight: .medium))
                    .lineLimit(1)
                    .textSelection(.enabled)
                if !ecid.isEmpty {
                    Button {
                        ClipboardHelper.copy(ecid)
                        store.showToast("已复制 ECID")
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func serialSpecCell(serial: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("序列号")
                .font(AppFont.code(10.5))
                .foregroundStyle(.secondary)
            HStack(spacing: 5) {
                if serial.isEmpty {
                    Text("--")
                        .font(AppFont.bodyMedium)
                } else {
                    let masked = String(serial.prefix(2)) + "••••••" + String(serial.suffix(2))
                    Text(revealSerialNumber ? serial : masked)
                        .font(AppFont.code(11.5, weight: .medium))
                        .lineLimit(1)
                        .textSelection(.enabled)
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
                        ClipboardHelper.copy(serial)
                        store.showToast("已复制设备序列号")
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func readinessTile(title: String, value: String, ok: Bool) -> some View {
        HStack(spacing: 9) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 13))
                .foregroundStyle(ok ? .green : .orange)
            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(AppFont.code(10.5))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(AppFont.bodyMedium)
                    .foregroundStyle(ok ? Color.primary : Color.orange)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background((ok ? Color.green : Color.orange).opacity(0.07), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder((ok ? Color.green : Color.orange).opacity(0.18), lineWidth: AppStroke.hairline)
        )
    }

    // MARK: - Tab 2: App Manager (Privacy-Minimal Default: Developer Apps First + Confirm Uninstall)

    private func appManagerSection(device: ConnectedIOSDevice) -> some View {
        SurfaceCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Picker("", selection: $appFilter) {
                        ForEach(AppListFilter.allCases) { f in
                            Text(f.title).tag(f)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()

                    TextField("搜索应用名或 Bundle ID...", text: $appSearchQuery)
                        .textFieldStyle(.roundedBorder)
                        .font(AppFont.secondary)
                        .frame(maxWidth: 260)

                    Spacer()

                    if let syncedAt = hub.lastDetailsSyncedAt {
                        Text("上次同步 \(syncedAt.formatted(date: .omitted, time: .standard))")
                            .font(AppFont.code(11))
                            .foregroundStyle(.tertiary)
                    }

                    Text("共 \(filteredApps.count) 项")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)

                    Button {
                        chooseAndInstallLocalIPA(to: device)
                    } label: {
                        Label("安装 IPA", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isWorkingAction)
                }

                Divider()

                if hub.installedApps.isEmpty {
                    VStack(spacing: 10) {
                        if hub.isLoadingDeviceDetails {
                            ProgressView()
                            Text("正在读取真机应用列表...")
                                .font(AppFont.secondary)
                                .foregroundStyle(.secondary)
                        } else {
                            Image(systemName: "square.grid.2x2")
                                .font(.system(size: 30))
                                .foregroundStyle(.tertiary)
                            Text("未读取到应用列表（请解锁设备并点击右上角刷新）")
                                .font(AppFont.secondary)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
                } else if filteredApps.isEmpty {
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
                    .frame(maxWidth: .infinity)
                } else {
                    LazyVStack(spacing: 7) {
                        ForEach(filteredApps) { app in
                            let matchedIconPath = store.projects.first(where: {
                                ($0.lastScan?.bundleIdentifier ?? "") == app.bundleIdentifier
                            })?.lastScan?.appIconPath

                            HStack(spacing: 12) {
                                if let matchedIconPath, !matchedIconPath.isEmpty {
                                    ProjectAppIconView(iconPath: matchedIconPath, fallbackTitle: app.name, size: 34)
                                } else {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .fill((app.bundleIdentifier == activeProjectBundleID ? Color.green : (app.isDeveloperApp ? Color.blue : Color.secondary)).opacity(0.13))
                                            .frame(width: 34, height: 34)
                                        Image(systemName: app.isDeveloperApp ? "hammer.fill" : "app.fill")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(app.bundleIdentifier == activeProjectBundleID ? .green : (app.isDeveloperApp ? .blue : .secondary))
                                    }
                                }

                                VStack(alignment: .leading, spacing: 2.5) {
                                    HStack(spacing: 6) {
                                        Text(app.name)
                                            .font(AppFont.bodySemibold)
                                            .lineLimit(1)
                                        if app.bundleIdentifier == activeProjectBundleID {
                                            StatusPill(text: "当前工程", tint: .green)
                                        } else if app.isDeveloperApp {
                                            StatusPill(text: "开发态", tint: .blue)
                                        }
                                        if !app.version.isEmpty {
                                            Text("v\(app.version)\(app.buildNumber.isEmpty ? "" : " (\(app.buildNumber))")")
                                                .font(AppFont.code(11))
                                                .foregroundStyle(.secondary)
                                        }
                                    }

                                    Button {
                                        ClipboardHelper.copy(app.bundleIdentifier)
                                        store.showToast("已复制 Bundle ID：\(app.bundleIdentifier)")
                                    } label: {
                                        Text(app.bundleIdentifier)
                                            .font(AppFont.code(11))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    .buttonStyle(.plain)
                                    .help("点击复制 Bundle ID")
                                }

                                Spacer(minLength: 8)

                                HStack(spacing: 6) {
                                    Button {
                                        isWorkingAction = true
                                        Task {
                                            let res = await DeviceHubService.launchApp(bundleID: app.bundleIdentifier, on: device)
                                            actionFeedback = res
                                            isWorkingAction = false
                                        }
                                    } label: {
                                        Label("启动", systemImage: "play.fill")
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(isWorkingAction)

                                    if app.isDeveloperApp {
                                        Button {
                                            exportDocumentsSandbox(bundleID: app.bundleIdentifier, device: device)
                                        } label: {
                                            Label("沙盒", systemImage: "folder")
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                        .disabled(isWorkingAction)
                                        .help("导出此开发态应用的 Documents 目录")
                                    }

                                    if app.isRemovable {
                                        Button(role: .destructive) {
                                            pendingUninstallApp = app
                                        } label: {
                                            Text("卸载")
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                        .disabled(isWorkingAction)
                                    }
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
                        }
                    }
                }
            }

            // Card 3: 本次会话装机记录（仅发生装机后按需显示，零空态噪音）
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
                            .controlSize(.mini)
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
                                    Text(String(format: "%.1fs · %@", log.durationSeconds, log.timestamp.formatted(date: .omitted, time: .shortened)))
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
    }

    // MARK: - Tab 3: Screenshots, Crash Logs, Provisioning Profiles & DeepLink

    private func captureAndDiagnosticsSection(device: ConnectedIOSDevice) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            // 1. 高清截屏与全屏预览
            SurfaceCard(padding: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    SectionHeaderRow(
                        title: "真机高清截屏与全屏预览",
                        subtitle: "点击截图直接全屏放大查看原图，支持用系统「预览」打开、复制贴入工单或另存为 PNG",
                        icon: "camera.viewfinder"
                    ) {
                        HStack(spacing: 8) {
                            if hub.capturedScreenshots.count > 1 {
                                Button {
                                    exportAllScreenshotsToFolder()
                                } label: {
                                    Label("全部导出 (\(hub.capturedScreenshots.count))", systemImage: "folder.badge.plus")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            if !hub.capturedScreenshots.isEmpty {
                                Button("清空画廊") {
                                    hub.cleanupTempMediaFiles()
                                    selectedScreenshotID = nil
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            Button {
                                triggerScreenshotCapture()
                            } label: {
                                HStack(spacing: 5) {
                                    if isWorkingAction { ProgressView().controlSize(.mini) }
                                    else { Image(systemName: "camera.fill") }
                                    Text(isWorkingAction ? "截屏中..." : "立即截屏")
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
                                    Text("拍摄时间：\(shot.capturedAt.formatted(date: .omitted, time: .standard))")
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
                                        Label("另存为 PNG...", systemImage: "square.and.arrow.down")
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
                                        selectedScreenshotID = hub.capturedScreenshots.first?.id
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.regular)
                                }

                                if hub.capturedScreenshots.count > 1 {
                                    Divider()
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text("本次会话截屏（共 \(hub.capturedScreenshots.count) 张，点击切换）")
                                            .font(AppFont.caption)
                                            .foregroundStyle(.secondary)
                                        ScrollView(.horizontal, showsIndicators: false) {
                                            HStack(spacing: 10) {
                                                ForEach(hub.capturedScreenshots) { item in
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
                            Text("点击右上角「立即截屏」获取当前真机无损 PNG 画面")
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

            // 2. 崩溃日志直拉
            SurfaceCard(padding: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeaderRow(
                        title: "真机崩溃日志直拉（.ips）",
                        subtitle: "读取真机 systemCrashLogs，一键送入内置 dSYM 符号化工作台按 UUID 还原源码行号",
                        icon: "ladybug.fill"
                    ) {
                        HStack(spacing: 8) {
                            if !hub.crashLogFiles.isEmpty {
                                TextField("按应用名搜索崩溃日志...", text: $crashSearchQuery)
                                    .textFieldStyle(.roundedBorder)
                                    .font(AppFont.captionRegular)
                                    .frame(width: 190)
                            }
                            Button {
                                openSystemConsoleApp()
                            } label: {
                                Label("系统控制台", systemImage: "terminal")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("打开 macOS 原生 Console.app 查看任意测试包的实时系统日志")

                            Button {
                                Task { await hub.loadDetailsForSelectedDevice() }
                            } label: {
                                Label("刷新日志", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }

                    Divider()

                    if hub.crashLogFiles.isEmpty {
                        Text(hub.isLoadingDeviceDetails ? "正在读取崩溃日志..." : "当前未发现新的 .ips / .crash 应用崩溃记录。")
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
                                                Text(dt.formatted(date: .abbreviated, time: .shortened))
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
                        subtitle: "仅管理开发与分发 .mobileprovision 描述文件，及时清理过期文件避免安装冲突",
                        icon: "checkmark.seal.fill"
                    ) {
                        HStack(spacing: 8) {
                            Menu {
                                Button {
                                    chooseAndInstallProfile(to: device)
                                } label: {
                                    Label("选择本地 .mobileprovision 文件...", systemImage: "doc.badge.plus")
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
                                    isWorkingAction = true
                                    Task {
                                        var removed = 0
                                        for p in hub.installedProfiles where p.isExpired {
                                            let res = await DeviceHubService.removeProvisioningProfile(uuid: p.uuid, from: device)
                                            if res.0 { removed += 1 }
                                        }
                                        actionFeedback = (true, "已从真机清理 \(removed) 个过期描述文件")
                                        isWorkingAction = false
                                        await hub.loadDetailsForSelectedDevice()
                                    }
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
                                        isWorkingAction = true
                                        Task {
                                            let res = await DeviceHubService.removeProvisioningProfile(uuid: prof.uuid, from: device)
                                            actionFeedback = res
                                            isWorkingAction = false
                                            if res.0 { await hub.loadDetailsForSelectedDevice() }
                                        }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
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

            // 4. URL Scheme / Universal Link 真机直达唤起
            SurfaceCard(padding: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeaderRow(
                        title: "URL Scheme / Universal Link 真机唤起",
                        subtitle: "快速向已连接真机测试深度跳转路由，支持保存工程常用模板",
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
                        .disabled(deepLinkInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isWorkingAction)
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
                                        .controlSize(.mini)
                                        Button {
                                            store.updateProject(proj.id) { p in
                                                p.deepLinkTemplates.removeAll { $0.id == tpl.id }
                                            }
                                        } label: {
                                            Image(systemName: "trash")
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)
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

            // Card 3: 本次会话装机记录（仅发生装机后按需显示，零空态噪音）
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
                            .controlSize(.mini)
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
                                    Text(String(format: "%.1fs · %@", log.durationSeconds, log.timestamp.formatted(date: .omitted, time: .shortened)))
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
                        Text("插上 USB 数据线将通过底层硬件事件自动感应上线（零后台轮询耗电），支持硬件信息概览、IPA 直装、高清截屏原图预览与崩溃符号化。")
                            .font(AppFont.body)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 540)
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
                        Label(hub.isScanning ? "正在检测..." : "立即检测真机", systemImage: "arrow.clockwise")
                            .padding(.horizontal, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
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

                HStack(spacing: 16) {
                    guideStep(number: "1", title: "连接 USB 数据线", detail: "支持有线与同局域网已配对无线真机")
                    guideStep(number: "2", title: "信任此电脑", detail: "在 iPhone 弹窗点按「信任」并输入锁屏密码")
                    guideStep(number: "3", title: "开启开发者模式", detail: "iOS 16+ 在「设置 → 隐私与安全性」开启")
                }
                .frame(maxWidth: 680)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
        }
    }

    private func guideStep(number: String, title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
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
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(12)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
    }

    // MARK: - Actions & Helpers

    private func triggerScreenshotCapture() {
        isWorkingAction = true
        Task {
            let res = await hub.captureScreenshot()
            actionFeedback = res
            if res.0, let newest = hub.capturedScreenshots.first {
                selectedScreenshotID = newest.id
                selectedSection = .captureDiagnostics
            }
            isWorkingAction = false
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
        let panel = NSOpenPanel()
        panel.title = "选择要批量安装到 \(onlineDevices.count) 台真机的 IPA 文件"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [UTType(filenameExtension: "ipa") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        runBatchInstall(ipaPath: url.path, displayLabel: url.lastPathComponent)
    }

    private func runBatchInstall(ipaPath: String, displayLabel: String) {
        let targets = onlineDevices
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
            await hub.loadDetailsForSelectedDevice()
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
        panel.title = "选择要安装到「\(device.name)」的 IPA 文件"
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
            if res.0 { await hub.loadDetailsForSelectedDevice() }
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
        guard !hub.capturedScreenshots.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.title = "选择导出全部 \(hub.capturedScreenshots.count) 张真机截屏的目录"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        var exported = 0
        for shot in hub.capturedScreenshots {
            let src = URL(fileURLWithPath: shot.filePath)
            let dest = dir.appendingPathComponent(src.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            if (try? FileManager.default.copyItem(at: src, to: dest)) != nil {
                exported += 1
            }
        }
        store.showToast("已批量导出 \(exported) 张真机高清截屏")
        NSWorkspace.shared.open(dir)
    }

    private func openSystemConsoleApp() {
        let consoleURL = URL(fileURLWithPath: "/System/Applications/Utilities/Console.app")
        NSWorkspace.shared.open(consoleURL)
    }

    private func chooseAndInstallProfile(to device: ConnectedIOSDevice) {
        let panel = NSOpenPanel()
        panel.title = "选择要安装到「\(device.name)」的描述文件 (.mobileprovision)"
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
            if res.0 { await hub.loadDetailsForSelectedDevice() }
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
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(atPath: sourcePath, toPath: dest.path)
            store.showToast("已保存至 \(dest.lastPathComponent)")
        } catch {
            actionFeedback = (false, "保存失败：\(error.localizedDescription)")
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

    var body: some View {
        let img = MediaCacheService.shared.deviceScreenshotImage(atPath: currentItem.filePath)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(URL(fileURLWithPath: currentItem.filePath).lastPathComponent)
                        .font(AppFont.bodySemibold)
                        .lineLimit(1)
                    Text("\(currentItem.deviceName) · \(currentItem.capturedAt.formatted(date: .omitted, time: .standard))")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                }

                Spacer()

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

                        Text("\(currentIndex + 1) / \(allItems.count)")
                            .font(AppFont.code(11))
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 42)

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

                Button {
                    actualPixelZoom.toggle()
                } label: {
                    Label(actualPixelZoom ? "适应窗口" : "1:1 原尺寸", systemImage: actualPixelZoom ? "arrow.down.right.and.arrow.up.left" : "plus.magnifyingglass")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if let img {
                    Button {
                        onCopy(img)
                    } label: {
                        Label("复制", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button {
                    NSWorkspace.shared.open(URL(fileURLWithPath: currentItem.filePath))
                } label: {
                    Label("系统预览", systemImage: "eye")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    onSaveAs(currentItem.filePath)
                } label: {
                    Label("另存为", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("关闭") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            ZStack {
                (resolvedColorScheme == .dark ? Color.black.opacity(0.86) : Color(nsColor: .underPageBackgroundColor))

                if let img {
                    if actualPixelZoom {
                        ScrollView([.horizontal, .vertical]) {
                            Image(nsImage: img)
                                .padding(20)
                        }
                    } else {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFit()
                            .padding(20)
                            .shadow(color: .black.opacity(0.24), radius: 16, x: 0, y: 6)
                    }
                } else {
                    Text("无法加载图片文件")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 820, height: 700)
        .environment(\.colorScheme, resolvedColorScheme)
        .preferredColorScheme(resolvedColorScheme)
    }
}
