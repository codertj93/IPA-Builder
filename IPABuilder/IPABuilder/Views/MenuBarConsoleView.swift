import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// v1.2.0 macOS 顶部菜单栏液态玻璃微型控制台 2.0（.menuBarExtraStyle(.window)）
/// 涵盖：工程切换与绿灯静默开打、真机快捷协同条（UDID/截屏/直装）、TestFlight 云端处理态、原地扫码 QR、.ipa 拖放区、外观/隐私一键切与定时构建预览
struct MenuBarConsoleView: View {
    @Bindable var store: AppStore

    /// 直接读取 AppStore 解析后的确定性主题色，避免读取外层系统 @Environment(\.colorScheme) 导致应用内手动切换白天/夜间后菜单栏前景与底色错配
    private var colorScheme: ColorScheme { store.resolvedColorScheme }

    @State private var expandedQRRecordID: UUID? = nil
    @State private var isDropTargeted: Bool = false
    @State private var miniFeedback: String? = nil

    private var activeBuildProject: IOSProjectRecord? {
        guard let id = store.activeBuildProjectID ?? store.selectedProjectID else { return nil }
        return store.projects.first(where: { $0.id == id })
    }

    private var latestSucceededRecord: BuildRecord? {
        store.buildHistory.first {
            $0.status == .succeeded
                && $0.packagingType != .testFlight
                && store.fileAvailability.exists(atPath: $0.ipaPath)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            // 顶部品牌、外观快切与主窗口唤起
            HStack(spacing: 8) {
                if let appIcon = NSApp?.applicationIconImage {
                    Image(nsImage: appIcon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 26, height: 26)
                        .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                } else {
                    StudioModuleIcon(tab: .build, size: 26, isSelected: true)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text("IPA Builder")
                        .font(AppFont.bodySemibold)
                    Text(store.isBuilding ? "后台构建中" : "iOS 交付与真机台")
                        .font(AppFont.code(10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Button {
                    bringMainWindowToFront()
                } label: {
                    Label("打开主窗口", systemImage: "macwindow")
                        .font(AppFont.caption)
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if let fb = miniFeedback {
                Text(fb)
                    .font(AppFont.caption)
                    .foregroundStyle(.green)
                    .lineLimit(1)
            }

            Divider()

            // 1. 实时打包监控卡 OR 工程切换 + 绿灯静默开打入口
            if store.isBuilding {
                activeBuildCard
            } else if let proj = store.selectedProject {
                quickLaunchCard(project: proj)
            } else {
                Text("尚未导入 iOS 工程，打开主窗口即可拖入工程或直接把 .ipa 拖到此弹窗体检。")
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
            }

            // 1.5 TestFlight 云端处理态实时胶囊（仅在处理中时出现）
            if let activeTF = store.ascTracker.primaryActiveBuild {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("TestFlight · \(activeTF.appName) v\(activeTF.version) (\(activeTF.buildNumber))")
                            .font(AppFont.caption)
                            .lineLimit(1)
                        Text(activeTF.note.isEmpty ? activeTF.state.title : activeTF.note)
                            .font(AppFont.code(10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.indigo.opacity(0.10), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
            }

            // 2. 已连接物理真机快捷协同条（未连接或已断开时同样给出明确状态提示 + 一键刷新）
            if let dev = store.deviceHub.primaryDevice {
                connectedDeviceMiniBar(dev)
            } else {
                let lost = store.deviceHub.lastDisconnectedDeviceName
                HStack(spacing: 7) {
                    Image(systemName: "iphone.slash")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(lost != nil ? Color.orange : Color.secondary)
                    Text(lost.map { "真机已断开：\($0)" } ?? "未连接物理真机（插上 USB 自动识别）")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(lost != nil ? Color.orange : Color.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button {
                        Task { await store.deviceHub.refreshDevices(force: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(store.deviceHub.isScanning)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background((lost != nil ? Color.orange : Color.primary).opacity(lost != nil ? 0.09 : 0.035), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
            }

            // 3. 最近产物快捷操作（支持原地展开 QR 码、复制链接、Finder 显示）
            if !store.buildHistory.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("最近构建产物")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("查看全部") {
                            store.navigate(to: .history)
                            bringMainWindowToFront()
                        }
                        .buttonStyle(.link)
                        .font(AppFont.caption)
                    }

                    ForEach(store.buildHistory.prefix(3)) { rec in
                        recentBuildRow(rec)
                    }
                }
            }

            // 4. 轻量拖放提示
            if isDropTargeted {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.doc.fill")
                        .foregroundStyle(Color.accentColor)
                    Text("松开鼠标立即打开「IPA 体检仪」解析此安装包")
                        .font(AppFont.caption)
                }
                .padding(8)
                .frame(maxWidth: .infinity)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
            }

            Divider()

            // 5. 底部快捷工具栏（克制聚焦：真机工作台 / 产物目录 / 退出）
            HStack(spacing: 14) {
                Button {
                    store.openDeviceHub()
                    bringMainWindowToFront()
                } label: {
                    Label("真机工作台", systemImage: "iphone")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                Button {
                    store.openManagedVaultFolder()
                } label: {
                    Label("产物库", systemImage: "folder")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                Spacer()

                Button("退出") {
                    NSApp?.terminate(nil)
                }
                .buttonStyle(.plain)
                .font(AppFont.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 360)
        .background {
            ZStack {
                Rectangle().fill(.thickMaterial)
                if colorScheme == .dark {
                    Color(red: 0.07, green: 0.09, blue: 0.13).opacity(0.45)
                }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedIPA(providers)
        }
        .accentColor(store.accentPalette.resolvedColor(for: store.resolvedColorScheme))
        .environment(\.colorScheme, store.resolvedColorScheme)
        .preferredColorScheme(store.resolvedColorScheme)
    }

    // MARK: - Connected Device Mini-Bar

    private func connectedDeviceMiniBar(_ dev: ConnectedIOSDevice) -> some View {
        HStack(spacing: 7) {
            Circle()
                .fill(Color.green)
                .frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(DeviceHubService.displayName(for: dev, privacyMode: store.presentationPrivacyMode))
                        .font(AppFont.caption)
                        .lineLimit(1)
                    if store.deviceHub.availableDevices.count > 1 {
                        Text("+\(store.deviceHub.availableDevices.count - 1)")
                            .font(AppFont.code(10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(Color.green.opacity(0.85), in: Capsule())
                    }
                }
                Text(DeviceHubService.displayUDID(for: dev, privacyMode: store.presentationPrivacyMode))
                    .font(AppFont.code(10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)

            Button {
                ClipboardHelper.copy(dev.udid)
                miniFeedback = "已复制完整 UDID"
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 10.5))
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .help("复制完整设备 UDID")

            if let latest = latestSucceededRecord, let ipaPath = latest.ipaPath {
                Button {
                    miniFeedback = "正在安装 \(latest.projectName)..."
                    Task {
                        let res = await store.installIPA(ipaPath, to: dev)
                        miniFeedback = res.0 ? "已安装至真机" : res.1
                    }
                } label: {
                    Image(systemName: "iphone.and.arrow.forward")
                        .font(.system(size: 10.5))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("安装最新产物（\(latest.ipaFileName)）到此真机")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(Color.green.opacity(colorScheme == .dark ? 0.12 : 0.08), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                .strokeBorder(Color.green.opacity(0.22), lineWidth: AppStroke.hairline)
        )
    }

    // MARK: - Active Build Card

    private var activeBuildCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(activeBuildProject?.displayTitle ?? "正在打包")
                    .font(AppFont.bodySemibold)
                    .lineLimit(1)
                Spacer()
                Text("\(Int(store.buildProgress * 100))%")
                    .font(AppFont.code(12, weight: .semibold))
                    .foregroundStyle(store.accentPalette.resolvedColor(for: colorScheme))
                    .monospacedDigit()
            }

            ShimmerProgressBar(
                progress: store.buildProgress,
                accent: store.accentPalette.resolvedColor(for: colorScheme),
                secondaryAccent: store.accentPalette.resolvedSecondaryGradientColor(for: colorScheme),
                isAnimating: store.isBuilding
            )
            .frame(height: 6)

            HStack(spacing: 4) {
                ForEach(BuildStage.allCases) { st in
                    let done = st.rawValue < store.currentBuildStage.rawValue
                    let current = st == store.currentBuildStage
                    Capsule(style: .continuous)
                        .fill(done ? Color.green : (current ? store.accentPalette.resolvedColor(for: colorScheme) : Color.primary.opacity(0.10)))
                        .frame(height: 3.5)
                }
            }

            Text(store.currentStageSubtitle.isEmpty ? store.currentBuildStage.title : store.currentStageSubtitle)
                .font(AppFont.captionRegular)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            HStack(spacing: 8) {
                Button {
                    if let id = store.activeBuildProjectID {
                        store.navigate(to: .build, projectID: id)
                    } else {
                        store.navigate(to: .build)
                    }
                    bringMainWindowToFront()
                } label: {
                    Label("查看实时日志", systemImage: "terminal")
                        .font(AppFont.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                }
                .buttonStyle(TactilePrimaryButtonStyle(accent: store.accentPalette.resolvedColor(for: colorScheme), cornerRadius: 7))

                if store.pendingQueueCount > 0 {
                    StatusPill(text: "队列 +\(store.pendingQueueCount)", tint: .secondary)
                }

                Spacer()

                Button("中止", role: .destructive) {
                    store.cancelActiveBuild()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(11)
        .background(
            store.accentPalette.resolvedColor(for: colorScheme).opacity(colorScheme == .light ? 0.08 : 0.14),
            in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder(store.accentPalette.resolvedColor(for: colorScheme).opacity(0.24), lineWidth: AppStroke.hairline)
        )
    }

    // MARK: - Quick Launch Card with Inline Project Switcher & Silent Green-Light Launch

    private func quickLaunchCard(project: IOSProjectRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    if store.projects.count > 1 {
                        Picker("", selection: Binding(
                            get: { store.selectedProjectID ?? project.id },
                            set: { id in store.selectedProjectID = id }
                        )) {
                            ForEach(store.sortedProjects) { p in
                                Text(p.displayTitle).tag(p.id)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .controlSize(.small)
                        .frame(maxWidth: 165, alignment: .leading)
                    } else {
                        Text(project.displayTitle)
                            .font(AppFont.bodySemibold)
                            .lineLimit(1)
                    }
                    let metaParts = [project.selectedScheme, project.selectedPackagingType.shortTitle]
                        .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    Text(metaParts.joined(separator: " · "))
                        .font(AppFont.code(10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button {
                    let startedSilently = store.startSilentBuildIfGreenLight(for: project.id)
                    if !startedSilently {
                        store.navigate(to: .build, projectID: project.id)
                        store.requestStartBuild(for: project.id)
                        bringMainWindowToFront()
                    } else {
                        miniFeedback = "已在后台静默启动打包，不打断当前窗口"
                    }
                } label: {
                    Label("一键打包", systemImage: "play.fill")
                        .font(AppFont.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                }
                .buttonStyle(TactilePrimaryButtonStyle(accent: store.accentPalette.resolvedColor(for: colorScheme), cornerRadius: 7))
            }

            if !project.presets.isEmpty {
                let topPresets = Array(project.presets.prefix(3))
                FlowLayout(spacing: 6) {
                    ForEach(topPresets) { preset in
                        presetLaunchButton(preset, for: project)
                    }
                }
            }
        }
        .padding(10)
        .background(
            colorScheme == .light ? Color.white.opacity(0.62) : Color.primary.opacity(0.05),
            in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: AppStroke.hairline)
        )
    }

    private func presetLaunchButton(_ preset: BuildPreset, for project: IOSProjectRecord) -> some View {
        Button {
            store.applyPreset(preset, for: project.id)
            if !store.startSilentBuildIfGreenLight(for: project.id) {
                store.navigate(to: .build, projectID: project.id)
                store.requestStartBuild(for: project.id)
                bringMainWindowToFront()
            } else {
                miniFeedback = "已静默启动「\(preset.name)」"
            }
        } label: {
            Text("\(preset.name)")
                .font(AppFont.ui(10.5, weight: .medium))
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
    }

    // MARK: - Recent Build Row with In-Place QR Code Preview

    private func recentBuildRow(_ rec: BuildRecord) -> some View {
        let ipaExists = store.fileAvailability.exists(atPath: rec.ipaPath)
        let dotColor: Color = {
            switch rec.status {
            case .succeeded: return .green
            case .failed: return .red
            case .cancelled: return .orange
            default: return .secondary
            }
        }()

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)

                VStack(alignment: .leading, spacing: 1) {
                    Text("\(rec.projectName) v\(rec.version) (\(rec.buildNumber))")
                        .font(AppFont.caption)
                        .lineLimit(1)
                    Text("\(rec.packagingType.shortTitle) · \(rec.formattedFileSize) · \(rec.formattedDuration)")
                        .font(AppFont.code(10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if let link = rec.primaryDownloadURL {
                    Button {
                        expandedQRRecordID = (expandedQRRecordID == rec.id) ? nil : rec.id
                    } label: {
                        Image(systemName: "qrcode")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(expandedQRRecordID == rec.id ? Color.accentColor : Color.primary)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("原地展开扫码安装二维码")

                    Button {
                        ClipboardHelper.copy(link)
                        miniFeedback = "已复制分发安装链接"
                    } label: {
                        Image(systemName: "link")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.primary)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("复制分发安装链接")
                }

                if let ipa = rec.ipaPath, ipaExists {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: ipa)])
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.primary)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("在 Finder 中显示 IPA")
                }
            }

            if expandedQRRecordID == rec.id, let link = rec.primaryDownloadURL {
                HStack(spacing: 10) {
                    QRCodeImageView(content: link, size: 96)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("扫码直接安装测试包")
                            .font(AppFont.caption)
                        Text(link)
                            .font(AppFont.code(9.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        Button("浏览器打开") {
                            if let u = URL(string: link) { NSWorkspace.shared.open(u) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    Spacer()
                }
                .padding(8)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
    }

    // MARK: - Helpers

    private func handleDroppedIPA(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else if let u = item as? URL {
                url = u
            } else {
                url = nil
            }
            if let path = url?.path, path.lowercased().hasSuffix(".ipa") {
                Task { @MainActor in
                    store.inspectIPA(at: path)
                    bringMainWindowToFront()
                }
            }
        }
        return true
    }

    private func bringMainWindowToFront() {
        NSApp?.activate(ignoringOtherApps: true)
        NSApp?.windows.first(where: { $0.canBecomeMain })?.makeKeyAndOrderFront(nil)
    }
}
