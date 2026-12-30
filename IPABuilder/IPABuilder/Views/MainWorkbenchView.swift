import SwiftUI
import UniformTypeIdentifiers
import AppKit

extension Notification.Name {
    static let ipaBuilderWillLeaveDistributeTab = Notification.Name("ipaBuilderWillLeaveDistributeTab")
}

struct MainWorkbenchView: View {
    @Bindable var store: AppStore
    @State private var isDropTargeted = false
    @State private var dropTask: Task<Void, Never>? = nil
    @State private var dropGeneration: UInt64 = 0

    var body: some View {
        NavigationSplitView {
            SidebarView(store: store)
                .navigationSplitViewColumnWidth(min: 244, ideal: 266, max: 320)
        } detail: {
            WorkbenchDetailColumn(store: store)
        }
        .navigationSplitViewStyle(.balanced)
        .background {
            WindowBackdropView(
                style: store.backdropStyle,
                intensity: store.glassIntensity,
                accentPalette: store.accentPalette,
                customImagePath: store.customBackdropPath,
                isFlowAnimated: store.animateBackdrop,
                resolvedColorScheme: store.resolvedColorScheme
            )
            .equatable()
            .ignoresSafeArea()
        }
        .environment(\.isGlassBackdropEnabled, store.backdropStyle.usesGlassSurface)
        .environment(\.appGlassIntensity, store.glassIntensity)
        .environment(\.appAccentPalette, store.accentPalette)
        .font(AppFont.body)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .toolbar {
                // 独立封装每个动态工具栏按钮，确保 store.backStack / store.selectedTab 变更时
                // 绝不触发 MainWorkbenchView.body / NavigationSplitView / WindowBackdropView 重建！
                ToolbarItemGroup(placement: .navigation) {
                    ToolbarBackButton(store: store)
                    ToolbarForwardButton(store: store)
                }

                ToolbarItem(placement: .principal) {
                    ToolbarCommandPaletteButton(store: store)
                }

                // 保持 ToolbarItem 结构恒定，仅保留原生 Label 控件，杜绝自定义 HStack 在切换白天/夜间时停留在白色图标；
                // 真机在线状态徽标位于侧边栏「真机工作台」入口，点击即可查看多设备详情与实况。
                ToolbarItemGroup(placement: .primaryAction) {
                    ToolbarActivityButton(store: store)
                    ToolbarQueueButton(store: store)
                    ToolbarOpenXcodeButton(store: store)
                    ToolbarRescanButton(store: store)
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleDroppedProviders(providers)
            }
            .overlay {
                if isDropTargeted {
                    ZStack {
                        Color.accentColor.opacity(0.14)
                        VStack(spacing: 12) {
                            Image(systemName: "arrow.down.doc.fill")
                                .font(.system(size: 46))
                                .foregroundStyle(Color.accentColor)
                            Text("松开鼠标立即导入")
                                .font(.system(size: 17, weight: .bold))
                            Text("支持工程、安装包、归档、崩溃日志、签名文件及 JSON、XML、Plist")
                                .font(AppFont.body)
                                .foregroundStyle(.secondary)
                        }
                        .padding(34)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                        )
                    }
                    .ignoresSafeArea()
                }
            }
        .overlay(alignment: .bottom) {
            WorkbenchBottomOverlay(store: store)
        }
        // 仅注入 .accentColor 供主按钮、开关与选中态读取，严禁在窗口根节点注入全局 .tint，
        // 避免 macOS 26/27 活跃窗口将全站所有 .buttonStyle(.bordered) 次级按钮染成低对比度深色文字
        .accentColor(store.accentPalette.resolvedColor(for: store.resolvedColorScheme))
        .environment(\.colorScheme, store.resolvedColorScheme)
        .preferredColorScheme(store.resolvedColorScheme)
        .sheet(item: $store.pendingPreBuildGitAlert) { context in
            PreBuildGitAlertSheet(store: store, context: context)
                .environment(\.colorScheme, store.resolvedColorScheme)
                .preferredColorScheme(store.resolvedColorScheme)
        }
        .sheet(item: $store.pendingASCBuildConflictAlert) { alertCtx in
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    QuietGlyphBadge(icon: "exclamationmark.triangle.fill", tint: .orange, size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("检测到 TestFlight Build 号冲突")
                            .font(AppFont.sectionTitle)
                        Text("\(alertCtx.projectName) · \(alertCtx.bundleID)")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.secondary)
                    }
                }
                Text("App Store Connect 云端最新构建号为 Build \(alertCtx.remoteLatestBuildNumber)，而本地当前为 Build \(alertCtx.localBuildNumber)。若直接上传将被 Apple 拒收。")
                    .font(AppFont.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Spacer()
                    Button("取消") {
                        store.pendingASCBuildConflictAlert = nil
                    }
                    .buttonStyle(.bordered)
                    Button("忽略并继续") {
                        store.resolveASCBuildConflictAndStart(alertCtx, increment: false)
                    }
                    .buttonStyle(.bordered)
                    if let next = alertCtx.suggestedBuildNumber {
                        Button("写回 Build \(next) 并打包") {
                            store.resolveASCBuildConflictAndStart(alertCtx)
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Text("Build 号超出可递增范围").foregroundStyle(.red)
                    }
                }
            }
            .padding(18)
            .frame(width: 470)
            .environment(\.colorScheme, store.resolvedColorScheme)
            .preferredColorScheme(store.resolvedColorScheme)
        }
        .sheet(isPresented: $store.showCommandPalette) {
            CommandPaletteSheet(store: store)
                .environment(\.colorScheme, store.resolvedColorScheme)
                .preferredColorScheme(store.resolvedColorScheme)
        }
        .sheet(isPresented: $store.showBuildQueueSheet) {
            BuildQueueSheet(store: store)
                .environment(\.colorScheme, store.resolvedColorScheme)
                .preferredColorScheme(store.resolvedColorScheme)
        }
        .sheet(item: $store.crashInput) { input in
            CrashSymbolicatorSheet(store: store, input: input)
                .environment(\.colorScheme, store.resolvedColorScheme)
                .preferredColorScheme(store.resolvedColorScheme)
        }
        .sheet(item: $store.presentedRelease) { release in
            UpdateAvailableSheet(release: release)
                .environment(\.colorScheme, store.resolvedColorScheme)
                .preferredColorScheme(store.resolvedColorScheme)
        }
        .onDisappear {
            dropGeneration &+= 1
            dropTask?.cancel()
            dropTask = nil
        }
    }

    private func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }

        dropTask?.cancel()
        dropGeneration &+= 1
        let generation = dropGeneration
        dropTask = Task { @MainActor in
            var droppedURLs: [URL] = []
            for provider in fileProviders {
                guard !Task.isCancelled, dropGeneration == generation else { return }
                if let url = await Self.loadDroppedFileURL(from: provider) {
                    droppedURLs.append(url)
                }
            }
            guard !Task.isCancelled, dropGeneration == generation, !droppedURLs.isEmpty else { return }

            var projectPaths: [String] = []
            var provisioningPaths: [String] = []

            for fileURL in droppedURLs {
                guard !Task.isCancelled, dropGeneration == generation else { return }
                let path = fileURL.path
                let ext = fileURL.pathExtension.lowercased()
                if ["json", "xml", "plist"].contains(ext), !fileURL.hasDirectoryPath {
                    do {
                        let source = try await Task.detached(priority: .userInitiated) { try ModelSample.read(fileURL) }.value
                        guard !Task.isCancelled, dropGeneration == generation else { return }
                        ModelWorkspace.open(jsonText: source, store: store)
                    } catch {
                        guard !Task.isCancelled, dropGeneration == generation else { return }
                        store.showToast(error.localizedDescription, isError: true)
                    }
                } else if ext == "ipa" {
                    store.inspectIPA(at: path)
                } else if ext == "xcarchive" {
                    if let pid = store.selectedProjectID {
                        let projType = store.selectedProject?.selectedPackagingType ?? .adHoc
                        store.reexportFromArchive(archivePath: path, for: pid, targetPackagingType: projType)
                    } else {
                        store.showToast("请先导入并选中对应工程，再拖入 .xcarchive 执行免编译重导", isError: true)
                    }
                } else if ext == "ips" || ext == "crash" {
                    do {
                        let raw = try await Task.detached(priority: .userInitiated) {
                            try SafeBoundedTextReader.readUTF8(at: fileURL)
                        }.value
                        guard !Task.isCancelled, dropGeneration == generation else { return }
                        store.openCrashSymbolicator(rawCrashText: raw)
                    } catch {
                        guard !Task.isCancelled, dropGeneration == generation else { return }
                        store.showToast(error.localizedDescription, isError: true)
                    }
                } else if ext == "p12" || ext == "cer" || ext == "pem" {
                    NSWorkspace.shared.open(URL(fileURLWithPath: path))
                    store.navigate(to: .signingAssets)
                    store.showToast("已交由系统钥匙串导入证书，并跳转至签名资产页")
                } else if ext == "mobileprovision" {
                    provisioningPaths.append(path)
                } else {
                    projectPaths.append(path)
                }
            }

            if !provisioningPaths.isEmpty {
                var importedProfiles: [ProvisioningProfileInfo] = []
                for path in provisioningPaths {
                    if let profile = await ProjectScanner.importProvisioningProfile(from: path) {
                        importedProfiles.append(profile)
                    }
                }
                if let lastProfile = importedProfiles.last {
                    await store.refreshSigningAssets()
                    if importedProfiles.count == 1, let pid = store.selectedProjectID {
                        store.updateProject(pid) { proj in
                            proj.signingMode = .manual
                            proj.manualProfileUUID = lastProfile.uuid
                            if !lastProfile.teamID.isEmpty { proj.manualTeamID = lastProfile.teamID }
                        }
                        await store.rescanProject(id: pid)
                    } else {
                        store.navigate(to: .signingAssets)
                    }
                    store.activityCenter.record(
                        category: .signing,
                        status: .succeeded,
                        title: importedProfiles.count == 1
                            ? "已导入描述文件「\(lastProfile.name)」"
                            : "已批量导入 \(importedProfiles.count) 份描述文件",
                        detail: "\(lastProfile.profileType.rawValue) · Team \(lastProfile.teamID)"
                    )
                    store.showToast(
                        importedProfiles.count == 1
                            ? "已导入描述文件「\(lastProfile.name)」(\(lastProfile.profileType.rawValue))"
                            : "已批量导入 \(importedProfiles.count) 份描述文件"
                    )
                } else {
                    store.showToast("无法解析拖入的描述文件，请确认格式有效", isError: true)
                }
            }

            if !projectPaths.isEmpty {
                await store.addProjects(at: projectPaths)
            }
        }
        return true
    }

    private nonisolated static func loadDroppedFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data {
                    continuation.resume(returning: URL(dataRepresentation: data, relativeTo: nil))
                } else if let url = item as? URL {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

// MARK: - Isolated Detail Column & Bottom Overlay (Zero MainWorkbenchView Invalidation on Tab Switch)

/// 独立承载右侧详情页、标题栏文案与刷新 HUD：
/// 将 `store.selectedTab` 的观察依赖严格收敛于此子视图，切换 Tab 时不会触发外层 `MainWorkbenchView`、`NavigationSplitView`、`WindowBackdropView` 与 `.toolbar` 重建。
private struct WorkbenchDetailColumn: View {
    @Bindable var store: AppStore

    private var windowNavigationTitle: String {
        if let proj = store.selectedProject, WorkspaceTab.projectTabs.contains(store.selectedTab) {
            return proj.displayTitle
        }
        return store.selectedTab.title
    }

    private var windowNavigationSubtitle: String {
        if let proj = store.selectedProject, WorkspaceTab.projectTabs.contains(store.selectedTab) {
            if let scan = proj.lastScan, !scan.bundleIdentifier.isEmpty {
                return "\(store.selectedTab.title) · \(scan.bundleIdentifier)"
            }
            return store.selectedTab.title
        }
        return "IPA Builder"
    }

    private var refreshHUDContent: (title: String, subtitle: String)? {
        if let proj = store.selectedProject,
           WorkspaceTab.projectTabs.contains(store.selectedTab),
           store.scanningProjectIDs.contains(proj.id),
           proj.lastScan != nil {
            return ("正在刷新「\(proj.displayTitle)」工程扫描...", "实时同步 BuildSettings、证书、描述文件与 Git 状态")
        }
        if store.isRefreshingBuildContext && store.selectedTab == .build {
            return ("正在同步编译参数...", "实时读取所选 Scheme / Configuration 对应的 Bundle ID 与版本号")
        }
        return nil
    }

    var body: some View {
        AppKitDetachedTabHost(
            store: store,
            selectedTab: store.selectedTab,
            themeMode: store.themeMode,
            resolvedColorScheme: store.resolvedColorScheme
        )
            .transaction { $0.animation = nil }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(store.backdropStyle.usesGlassSurface ? Color.clear : Color(nsColor: .windowBackgroundColor))
            .onChange(of: store.selectedTab) { oldTab, newTab in
                if oldTab == .distribute && newTab != .distribute {
                    NotificationCenter.default.post(name: .ipaBuilderWillLeaveDistributeTab, object: nil)
                }
                // 历史、签名与体检页面由各自的出现回调按需刷新，避免每次切页重复触发同类查询。
            }
            .overlay(alignment: .top) {
                if let hud = refreshHUDContent {
                    HStack(spacing: 11) {
                        ProgressView()
                            .controlSize(.small)
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text(hud.title)
                                .font(AppFont.bodySemibold)
                                .lineLimit(1)
                            Text(hud.subtitle)
                                .font(AppFont.captionRegular)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThickMaterial, in: Capsule(style: .continuous))
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: AppStroke.hairline)
                    )
                    .shadow(color: .black.opacity(0.14), radius: 14, x: 0, y: 5)
                    .padding(.top, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
                }
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.86), value: refreshHUDContent?.title)
            .navigationTitle(windowNavigationTitle)
            .navigationSubtitle(windowNavigationSubtitle)
    }
}

/// 底部 Toast 胶囊：宽度先按内容自适应，只有超长文案才回落到 560pt 换行。
///
/// 关键约束：只给 `Text` 加 `frame(maxWidth:)` 会让胶囊在父容器里撑满上限；
/// 用 `ViewThatFits` 先尝试「完全按内容排版」，放不下才启用限宽换行版本。
struct WorkbenchToastView: View {
    let message: String
    let isError: Bool

    private var normalizedText: String {
        ToastTextNormalizer.normalized(message)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(content: Text(normalizedText)
                .font(AppFont.bodyMedium)
                .fixedSize(horizontal: true, vertical: false))
            row(content: Text(normalizedText)
                .font(AppFont.bodyMedium)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 560, alignment: .leading))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
        .background(.ultraThickMaterial, in: Capsule(style: .continuous))
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: AppStroke.hairline)
        )
        .shadow(color: .black.opacity(0.18), radius: 12, x: 0, y: 4)
    }

    private func row(content: some View) -> some View {
        HStack(spacing: 9) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(isError ? .red : .green)
            content
        }
    }
}

/// 独立承载底部 Toast 与悬浮构建条，避免 `toastMessage` / `selectedTab` 变动牵连主窗口根节点重算。
private struct WorkbenchBottomOverlay: View {
    @Bindable var store: AppStore

    private var shouldShowFloatingMiniBuildBar: Bool {
        if store.isBuilding {
            let viewingActiveBuildTab = (store.selectedTab == .build && store.selectedProjectID == store.activeBuildProjectID)
            return !viewingActiveBuildTab
        }
        return store.pendingQueueCount > 0
    }

    var body: some View {
        VStack(spacing: 10) {
            if let toast = store.toastMessage {
                WorkbenchToastView(message: toast, isError: store.toastIsError)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if shouldShowFloatingMiniBuildBar {
                FloatingMiniBuildBar(store: store) {
                    store.showBuildQueueSheet = true
                }
                .padding(.horizontal, 20)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.bottom, 18)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: store.toastMessage)
        .animation(.spring(response: 0.32, dampingFraction: 0.84), value: shouldShowFloatingMiniBuildBar)
    }
}

// MARK: - AppKit Detached Tab Host (120Hz Instant Tab Switching + Zero Hidden WindowServer Layers)

/// 原生 AppKit 分离式 Tab 宿主容器（对标 Xcode / macOS 系统设置）：
/// 1. 首次访问某个 Tab 时懒创建独立 `NSHostingView`（关闭 `sizingOptions` 自动撑窗约束）并缓存；
/// 2. 离开该 Tab 时调用 `removeFromSuperview()` 从窗口视图树彻底摘除：
///    - 容器永远仅挂 1 个活跃子视图，WindowServer 零隐身 `CABackdropLayer` 合成开销、AppKit 零隐藏子树 layout 遍历；
///    - 自动触发 SwiftUI `.onDisappear` 保障草稿自动保存；
/// 3. 再次切回时直接 `addSubview()` 复挂载已缓存的 `NSHostingView`，彻底免去整页 SwiftUI 视图树重建，保留滚动位置！
/// 仅作为挂载容器。子 NSHostingView 通过 autoresizingMask 跟随尺寸，
/// 不在 layout() 里同步改写子视图 frame —— 那会在外层 SwiftUI 渲染途中触发内层
/// NSHostingView 重入布局（"laid out reentrantly while rendering" 告警的来源）。
private final class CachedTabContainerNSView: NSView {}

private struct AppKitDetachedTabHost: NSViewRepresentable {
    let store: AppStore
    let selectedTab: WorkspaceTab
    let themeMode: AppThemeMode
    let resolvedColorScheme: ColorScheme

    func makeCoordinator() -> Coordinator {
        Coordinator(store: store)
    }

    func makeNSView(context: Context) -> CachedTabContainerNSView {
        let container = CachedTabContainerNSView(frame: .zero)
        container.autoresizesSubviews = true
        context.coordinator.syncAppearance(themeMode: themeMode, resolvedScheme: resolvedColorScheme, in: container)
        context.coordinator.activate(tab: selectedTab, in: container)
        return container
    }

    func updateNSView(_ nsView: CachedTabContainerNSView, context: Context) {
        if context.coordinator.store !== store {
            context.coordinator.resetCache(for: store)
        }
        // 不在 SwiftUI 的 update 事务里直接换挂 NSHostingView / 重设 rootView：
        // 那会让内层 hosting view 在外层布局进行中被要求重新布局，触发
        // "NSHostingView is being laid out reentrantly" 告警。推迟到本次更新结束后执行。
        context.coordinator.scheduleSync(
            themeMode: themeMode,
            resolvedScheme: resolvedColorScheme,
            tab: selectedTab,
            in: nsView
        )
    }

    @MainActor
    final class Coordinator {
        var store: AppStore
        private var cachedHosts: [WorkspaceTab: NSHostingView<CachedTabRootView>] = [:]
        private var activeTab: WorkspaceTab?
        private var lastThemeMode: AppThemeMode?
        private var lastResolvedScheme: ColorScheme?
        private var pendingSync: DispatchWorkItem?

        init(store: AppStore) {
            self.store = store
        }

        func resetCache(for newStore: AppStore) {
            pendingSync?.cancel()
            pendingSync = nil
            for host in cachedHosts.values {
                host.removeFromSuperview()
            }
            cachedHosts.removeAll()
            activeTab = nil
            lastThemeMode = nil
            lastResolvedScheme = nil
            store = newStore
        }

        /// 把挂载/换肤推迟到当前 SwiftUI 更新事务之后执行，避免嵌套 NSHostingView 重入布局。
        /// 目标状态已达成时直接返回，父视图的普通重算不会产生额外异步开销。
        func scheduleSync(
            themeMode: AppThemeMode,
            resolvedScheme: ColorScheme,
            tab: WorkspaceTab,
            in container: CachedTabContainerNSView
        ) {
            pendingSync?.cancel()
            pendingSync = nil
            if activeTab == tab,
               lastThemeMode == themeMode,
               lastResolvedScheme == resolvedScheme,
               cachedHosts[tab]?.superview === container {
                return
            }

            let work = DispatchWorkItem { [weak self, weak container] in
                guard let self, let container else { return }
                self.syncAppearance(themeMode: themeMode, resolvedScheme: resolvedScheme, in: container)
                self.activate(tab: tab, in: container)
            }
            pendingSync = work
            DispatchQueue.main.async(execute: work)
        }

        /// v1.2.0 根治离屏缓存 Tab 外观残留：切换主题时同步全部活跃与离屏 NSHostingView 的 NSAppearance 并强制重刷子控件
        func syncAppearance(themeMode: AppThemeMode, resolvedScheme: ColorScheme, in container: CachedTabContainerNSView) {
            guard lastThemeMode != themeMode || lastResolvedScheme != resolvedScheme else { return }
            lastThemeMode = themeMode
            lastResolvedScheme = resolvedScheme

            let targetAppearance = themeMode.targetNSAppearance ?? NSAppearance(named: resolvedScheme == .dark ? .darkAqua : .aqua)
            container.appearance = targetAppearance
            for (tab, host) in cachedHosts {
                host.appearance = targetAppearance
                host.rootView = CachedTabRootView(store: store, tab: tab)
                invalidateAppKitSubtree(host)
            }
        }

        private func invalidateAppKitSubtree(_ view: NSView) {
            view.needsLayout = true
            view.needsDisplay = true
            for sub in view.subviews {
                invalidateAppKitSubtree(sub)
            }
        }

        func activate(tab: WorkspaceTab, in container: CachedTabContainerNSView) {
            let targetAppearance = (lastThemeMode ?? store.themeMode).targetNSAppearance
                ?? NSAppearance(named: (lastResolvedScheme ?? store.resolvedColorScheme) == .dark ? .darkAqua : .aqua)

            if activeTab == tab, let existing = cachedHosts[tab], existing.superview === container {
                if existing.appearance?.name != targetAppearance?.name {
                    existing.appearance = targetAppearance
                    invalidateAppKitSubtree(existing)
                }
                if existing.frame != container.bounds {
                    existing.frame = container.bounds
                }
                return
            }

            CATransaction.begin()
            CATransaction.setDisableActions(true)

            if let prevTab = activeTab, let prevHost = cachedHosts[prevTab], prevHost.superview === container {
                prevHost.removeFromSuperview()
            }

            let nextHost: NSHostingView<CachedTabRootView>
            if let cached = cachedHosts[tab] {
                if cached.appearance?.name != targetAppearance?.name { cached.appearance = targetAppearance }
                nextHost = cached
            } else {
                let host = NSHostingView(rootView: CachedTabRootView(store: store, tab: tab))
                host.sizingOptions = []
                host.autoresizingMask = [.width, .height]
                host.appearance = targetAppearance
                cachedHosts[tab] = host
                nextHost = host
            }

            // 同尺寸缓存页沿用已有布局，换肤时由独立路径刷新子树。
            if nextHost.frame != container.bounds { nextHost.frame = container.bounds }
            container.addSubview(nextHost)
            activeTab = tab
            CATransaction.commit()
        }
    }
}

// MARK: - Isolated Toolbar Leaf Buttons (Zero Root MainWorkbenchView Invalidation)

private struct ToolbarBackButton: View {
    @Bindable var store: AppStore
    var body: some View {
        Button {
            store.goBack()
        } label: {
            Label("返回", systemImage: "chevron.left")
        }
        .id("tb-back-\(store.resolvedColorScheme)")
        .disabled(!store.canGoBack)
        .help(store.backDestinationTitle.map { "返回：\($0) (⌘[)" } ?? "返回上一页 (⌘[)")
    }
}

private struct ToolbarForwardButton: View {
    @Bindable var store: AppStore
    var body: some View {
        Button {
            store.goForward()
        } label: {
            Label("前进", systemImage: "chevron.right")
        }
        .id("tb-fwd-\(store.resolvedColorScheme)")
        .disabled(!store.canGoForward)
        .help(store.forwardDestinationTitle.map { "前进：\($0) (⌘])" } ?? "前进下一页 (⌘])")
    }
}

private struct ToolbarCommandPaletteButton: View {
    @Bindable var store: AppStore
    var body: some View {
        let isDark = store.resolvedColorScheme == .dark
        let fg: Color = isDark ? Color.white.opacity(0.80) : Color.black.opacity(0.68)
        let bg: Color = isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.055)
        let stroke: Color = isDark ? Color.white.opacity(0.15) : Color.black.opacity(0.11)
        Button {
            store.showCommandPalette = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(fg)
                Text("快速命令...")
                    .font(AppFont.ui(12, weight: .medium))
                    .foregroundStyle(fg)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text("⌘K")
                    .font(AppFont.code(10.5, weight: .semibold))
                    .foregroundStyle(fg)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.075), in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)
            .frame(minWidth: 145, idealWidth: 196, maxWidth: 230)
            .background(bg, in: Capsule(style: .continuous))
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(stroke, lineWidth: AppStroke.hairline)
            )
        }
        .buttonStyle(.plain)
        .id("cmd-palette-\(store.resolvedColorScheme)")
        .help("打开快捷命令面板 (⌘K)")
    }
}

private struct ToolbarQueueButton: View {
    @Bindable var store: AppStore
    var body: some View {
        let isDark = store.resolvedColorScheme == .dark
        let ink: Color = isDark ? Color.white.opacity(0.88) : Color.black.opacity(0.82)
        Button {
            store.showBuildQueueSheet = true
        } label: {
            if store.pendingQueueCount > 0 {
                HStack(spacing: 4) {
                    Image(systemName: "square.stack.3d.down.right")
                        .foregroundStyle(ink)
                    Text("\(store.pendingQueueCount)")
                        .font(AppFont.code(11, weight: .bold))
                        .foregroundStyle(store.accentPalette.resolvedColor(for: store.resolvedColorScheme))
                }
            } else {
                Label("批量队列", systemImage: "square.stack.3d.down.right")
            }
        }
        .id("toolbar-queue-\(store.resolvedColorScheme)-\(store.pendingQueueCount > 0)")
        .help("打开多任务批量打包队列 (⌘⇧Q)")
    }
}

private struct ToolbarActivityButton: View {
    @Bindable var store: AppStore
    @State private var isPresented = false

    var body: some View {
        let unread = store.activityCenter.unreadCount
        let hasFailure = store.activityCenter.unreadFailureCount > 0
        let symbol = hasFailure ? "bell.badge.fill" : (unread > 0 ? "bell.badge" : "bell")
        Button {
            isPresented.toggle()
        } label: {
            Label("活动中心", systemImage: symbol)
        }
        .help(unread > 0 ? "活动中心（\(unread) 条新动态）" : "查看构建、分发、真机与抓包活动记录")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            ActivityCenterPopover(store: store)
                .environment(\.colorScheme, store.resolvedColorScheme)
                .preferredColorScheme(store.resolvedColorScheme)
        }
    }
}

private struct ToolbarOpenXcodeButton: View {
    @Bindable var store: AppStore
    var body: some View {
        Button {
            if let proj = store.selectedProject {
                store.openInXcode(project: proj)
            }
        } label: {
            Label("在 Xcode 中打开", systemImage: "hammer")
        }
        .disabled(store.selectedProject == nil)
        .help("在 Xcode 中打开当前工程")
    }
}

private struct ToolbarRescanButton: View {
    @Bindable var store: AppStore
    var body: some View {
        let scanning = store.selectedProject.map { store.scanningProjectIDs.contains($0.id) } ?? false
        Button {
            if let proj = store.selectedProject {
                Task { await store.rescanProject(id: proj.id) }
            }
        } label: {
            if scanning {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 16, height: 16)
            } else {
                Label("刷新扫描", systemImage: "arrow.clockwise")
            }
        }
        .help(scanning ? "正在刷新工程与签名环境..." : "重新扫描当前工程 (⌘R)")
        .disabled(store.selectedProject == nil || scanning)
    }
}

/// 每个独立 `NSHostingView` 内部的页面壳：严格不读取 `store.selectedTab`，确保切页期间零页面 body 失效。
private struct CachedTabRootView: View {
    @Bindable var store: AppStore
    let tab: WorkspaceTab

    var body: some View {
        Group {
            switch tab {
            case .overview:
                if let project = store.selectedProject {
                    ProjectOverviewView(store: store, project: project)
                } else {
                    WelcomeOnboardingView(store: store)
                }
            case .gitRepository:
                if let project = store.selectedProject {
                    GitWorkbenchView(store: store, project: project)
                } else {
                    WelcomeOnboardingView(store: store)
                }
            case .build:
                if let project = store.selectedProject {
                    BuildWorkbenchView(store: store, project: project)
                } else {
                    WelcomeOnboardingView(store: store)
                }
            case .history:
                BuildHistoryView(store: store, project: store.selectedProject)
            case .ipaInspector:
                IPAInspectorView(store: store)
            case .devices:
                DeviceWorkbenchView(store: store)
            case .networkDebugger:
                NetworkDebuggerView(store: store)
            case .signingAssets:
                SigningAssetsView(store: store)
            case .distribute:
                DistributionAndBotsView(store: store, project: store.selectedProject)
            case .settings:
                SettingsView(store: store)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.isGlassBackdropEnabled, store.backdropStyle.usesGlassSurface)
        .environment(\.appGlassIntensity, store.glassIntensity)
        .environment(\.appAccentPalette, store.accentPalette)
        .font(AppFont.body)
        .accentColor(store.accentPalette.resolvedColor(for: store.resolvedColorScheme))
        .environment(\.colorScheme, store.resolvedColorScheme)
        .preferredColorScheme(store.resolvedColorScheme)
    }
}
