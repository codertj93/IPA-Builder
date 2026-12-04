import SwiftUI
import UniformTypeIdentifiers
import AppKit

struct MainWorkbenchView: View {
    @Bindable var store: AppStore
    @State private var isDropTargeted = false
    /// 按需懒挂载 + 切页保活缓存栈：首次访问某 Tab 才挂载，后续来回切换直接 0ms 切换可见性，
    /// 彻底杜绝每次切页重复销毁/重建 AppKit 控件与 Swift Charts 引起的卡顿迟缓。
    @State private var mountedTabs: Set<WorkspaceTab> = []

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

    private var shouldShowFloatingMiniBuildBar: Bool {
        if store.isBuilding {
            let viewingActiveBuildTab = (store.selectedTab == .build && store.selectedProjectID == store.activeBuildProjectID)
            return !viewingActiveBuildTab
        }
        return store.pendingQueueCount > 0
    }

    var body: some View {
        NavigationSplitView {
            SidebarView(store: store)
                .navigationSplitViewColumnWidth(min: 244, ideal: 266, max: 320)
        } detail: {
            detailContent
                .transaction { $0.animation = nil }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(store.backdropStyle.usesGlassSurface ? Color.clear : Color(nsColor: .windowBackgroundColor))
                .onAppear {
                    mountedTabs.insert(store.selectedTab)
                }
                .onChange(of: store.selectedTab) { _, newTab in
                    mountedTabs.insert(newTab)
                    if newTab == .history || newTab == .ipaInspector {
                        store.refreshHistoryFileAvailability()
                    }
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
        .navigationSplitViewStyle(.balanced)
        .background {
            WindowBackdropView(
                style: store.backdropStyle,
                intensity: store.glassIntensity,
                accentPalette: store.accentPalette,
                customImagePath: store.customBackdropPath,
                isFlowAnimated: store.animateBackdrop
            )
            .ignoresSafeArea()
        }
        .environment(\.isGlassBackdropEnabled, store.backdropStyle.usesGlassSurface)
        .environment(\.appGlassIntensity, store.glassIntensity)
        .environment(\.appAccentPalette, store.accentPalette)
        .font(AppFont.body)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .toolbar {
                // 原生 macOS 后退 / 前进工具栏按钮（与 Safari / Xcode / Finder 完全一致的交互）
                ToolbarItemGroup(placement: .navigation) {
                    Button {
                        store.goBack()
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(!store.canGoBack)
                    .help(store.backDestinationTitle.map { "返回：\($0) (⌘[)" } ?? "返回上一页 (⌘[)")

                    Button {
                        store.goForward()
                    } label: {
                        Image(systemName: "chevron.right")
                    }
                    .disabled(!store.canGoForward)
                    .help(store.forwardDestinationTitle.map { "前进：\($0) (⌘])" } ?? "前进下一页 (⌘])")
                }

                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        store.showBuildQueueSheet = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "square.stack.3d.down.right")
                            if store.pendingQueueCount > 0 {
                                Text("\(store.pendingQueueCount)")
                                    .font(AppFont.code(11, weight: .bold))
                                    .foregroundStyle(store.accentPalette.color)
                            }
                        }
                    }
                    .help("打开多任务批量打包队列 (⌘⇧Q)")

                    Button {
                        store.showCommandPalette = true
                    } label: {
                        Label("快捷命令", systemImage: "magnifyingglass")
                    }
                    .help("打开快捷命令面板 (⌘K)")

                    if let proj = store.selectedProject, WorkspaceTab.projectTabs.contains(store.selectedTab) {
                        Button {
                            store.openInXcode(project: proj)
                        } label: {
                            Label("在 Xcode 中打开", systemImage: "hammer")
                        }
                        .help("在 Xcode 中打开当前工程")

                        let scanning = store.scanningProjectIDs.contains(proj.id)
                        Button {
                            Task { await store.rescanProject(id: proj.id) }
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
                        .disabled(scanning)
                    }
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
                            Text("支持 iOS 工程目录、.ipa 安装包或 .mobileprovision 描述文件")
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
            VStack(spacing: 10) {
                if let toast = store.toastMessage {
                    HStack(spacing: 9) {
                        Image(systemName: store.toastIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(store.toastIsError ? .red : .green)
                        Text(toast)
                            .font(AppFont.bodyMedium)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 11)
                    .background(.ultraThickMaterial, in: Capsule(style: .continuous))
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: AppStroke.hairline)
                    )
                    .shadow(color: .black.opacity(0.18), radius: 12, x: 0, y: 4)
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
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: store.toastMessage)
        .animation(.spring(response: 0.32, dampingFraction: 0.84), value: shouldShowFloatingMiniBuildBar)
        // 仅注入 .accentColor 供主按钮、开关与选中态读取，严禁在窗口根节点注入全局 .tint，
        // 避免 macOS 26/27 活跃窗口将全站所有 .buttonStyle(.bordered) 次级按钮染成低对比度深色文字
        .accentColor(store.accentPalette.color)
        .preferredColorScheme(store.themeMode.preferredColorScheme)
        .sheet(item: $store.pendingPreBuildGitAlert) { context in
            PreBuildGitAlertSheet(store: store, context: context)
        }
        .sheet(isPresented: $store.showCommandPalette) {
            CommandPaletteSheet(store: store)
        }
        .sheet(isPresented: $store.showBuildQueueSheet) {
            BuildQueueSheet(store: store)
        }
        .sheet(isPresented: $store.showCrashSymbolicatorSheet) {
            CrashSymbolicatorSheet(store: store)
        }
        .sheet(isPresented: $store.showUpdateSheet) {
            if let release = store.latestAvailableRelease {
                UpdateAvailableSheet(release: release)
            }
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        ZStack {
            if isTabMounted(.overview) {
                tabContainer(for: .overview) {
                    if let project = store.selectedProject {
                        ProjectOverviewView(store: store, project: project)
                    } else {
                        welcomeEmptyView(contextSubtitle: "导入 iOS 工程即可自动完成架构识别、签名体检、Git 记录解析与一键打包分发")
                    }
                }
            }
            if isTabMounted(.build) {
                tabContainer(for: .build) {
                    if let project = store.selectedProject {
                        BuildWorkbenchView(store: store, project: project)
                    } else {
                        welcomeEmptyView(contextSubtitle: "请先导入一个 iOS 工程，随后即可在此配置签名、打包类型并实时查看构建进度与日志")
                    }
                }
            }
            if isTabMounted(.history) {
                tabContainer(for: .history) {
                    BuildHistoryView(store: store, project: store.selectedProject)
                }
            }
            if isTabMounted(.ipaInspector) {
                tabContainer(for: .ipaInspector) {
                    IPAInspectorView(store: store)
                }
            }
            if isTabMounted(.signingAssets) {
                tabContainer(for: .signingAssets) {
                    SigningAssetsView(store: store)
                }
            }
            if isTabMounted(.distribute) {
                tabContainer(for: .distribute) {
                    DistributionAndBotsView(store: store, project: store.selectedProject)
                }
            }
            if isTabMounted(.settings) {
                tabContainer(for: .settings) {
                    SettingsView(store: store)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func isTabMounted(_ tab: WorkspaceTab) -> Bool {
        store.selectedTab == tab || mountedTabs.contains(tab)
    }

    private func tabContainer<Content: View>(for tab: WorkspaceTab, @ViewBuilder content: () -> Content) -> some View {
        let isActive = (store.selectedTab == tab)
        return content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(isActive ? 1 : 0)
            .allowsHitTesting(isActive)
            .accessibilityHidden(!isActive)
            .zIndex(isActive ? 1 : 0)
    }

    private func welcomeEmptyView(contextSubtitle: String) -> some View {
        ScrollView {
            VStack(spacing: 24) {
                Spacer(minLength: 48)

                WelcomeHeroArtwork(accent: store.accentPalette.color)

                VStack(spacing: 8) {
                    Text("欢迎使用 IPA Builder")
                        .font(AppFont.display(26, weight: .bold))
                    Text(contextSubtitle)
                        .font(AppFont.ui(14))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 560)
                }

                Grid(horizontalSpacing: 14, verticalSpacing: 14) {
                    GridRow {
                        featureHighlight(icon: "doc.text.magnifyingglass", title: "原生 & 混编全扫描", desc: "支持原生 iOS、Flutter、React Native 工程动态体检与打包门禁")
                        featureHighlight(icon: "checkmark.seal.fill", title: "自动 & 手动签名", desc: "无 Apple 账号也能直接选用本地证书与 .mobileprovision 打包")
                        featureHighlight(icon: "paperplane.circle.fill", title: "分发与消息通知", desc: "沙盒归档导出，联动蒲公英、TestFlight、飞书/钉钉群机器人与多邮箱通知")
                    }
                }
                .frame(maxWidth: 760)

                HStack(spacing: 12) {
                    Button {
                        store.presentAddProjectPanel()
                    } label: {
                        Label("导入 iOS 工程目录", systemImage: "folder.badge.plus")
                            .font(AppFont.ui(14, weight: .semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    Button {
                        store.navigate(to: .distribute)
                    } label: {
                        Label("先去配置分发与通知", systemImage: "paperplane")
                            .font(AppFont.ui(13.5, weight: .medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }

                Text("支持直接拖拽工程根目录、ios 目录、.xcworkspace 或 .xcodeproj 到本窗口任意位置")
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)

                Spacer(minLength: 48)
            }
            .padding(32)
            .frame(maxWidth: .infinity)
        }
    }

    private func featureHighlight(icon: String, title: String, desc: String) -> some View {
        SurfaceCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                OriginalVectorBadge(
                    gradientColors: [store.accentPalette.color, store.accentPalette.secondaryGradientColor],
                    size: 34
                ) {
                    Image(systemName: icon)
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(.white)
                }
                Text(title)
                    .font(AppFont.display(14, weight: .semibold))
                Text(desc)
                    .font(AppFont.secondary)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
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
            if let path = url?.path {
                Task { @MainActor in
                    let lower = path.lowercased()
                    if lower.hasSuffix(".ipa") {
                        store.inspectIPA(at: path)
                    } else if lower.hasSuffix(".mobileprovision") {
                        if let pid = store.selectedProjectID {
                            if let profile = await ProjectScanner.importProvisioningProfile(from: path) {
                                store.updateProject(pid) { proj in
                                    proj.signingMode = .manual
                                    proj.manualProfileUUID = profile.uuid
                                    if !profile.teamID.isEmpty { proj.manualTeamID = profile.teamID }
                                }
                                await store.rescanProject(id: pid)
                                store.showToast("已导入描述文件「\(profile.name)」(\(profile.profileType.rawValue))")
                            } else {
                                store.showToast("无法解析拖入的描述文件，请确认格式有效", isError: true)
                            }
                        } else {
                            store.showToast("请先导入一个 iOS 工程后再拖入 .mobileprovision", isError: true)
                        }
                    } else {
                        await store.addProject(at: path)
                    }
                }
            }
        }
        return true
    }
}
