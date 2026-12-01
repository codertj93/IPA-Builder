import SwiftUI
import UniformTypeIdentifiers
import AppKit

struct MainWorkbenchView: View {
    @Bindable var store: AppStore
    @State private var isDropTargeted = false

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

    var body: some View {
        ZStack(alignment: .bottom) {
            NavigationSplitView {
                SidebarView(store: store)
                    .navigationSplitViewColumnWidth(min: 244, ideal: 266, max: 320)
            } detail: {
                VStack(spacing: 0) {
                    // 当从某个工程跳转至子页面/全局配置时，提供轻量级「返回上一页」上下文条，让回退无比顺手
                    if store.canGoBack, let backTitle = store.backDestinationTitle {
                        HStack(spacing: 8) {
                            Button {
                                store.goBack()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "chevron.left")
                                        .font(.system(size: 11.5, weight: .semibold))
                                    Text("返回：\(backTitle)")
                                        .font(AppFont.caption)
                                }
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .hoverHighlight(cornerRadius: 7)
                            }
                            .buttonStyle(.plain)
                            .help("返回上一页 (⌘[)")

                            if store.canGoForward, let forwardTitle = store.forwardDestinationTitle {
                                Button {
                                    store.goForward()
                                } label: {
                                    HStack(spacing: 4) {
                                        Text("前进：\(forwardTitle)")
                                            .font(AppFont.caption)
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 11.5, weight: .semibold))
                                    }
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .hoverHighlight(cornerRadius: 7)
                                }
                                .buttonStyle(.plain)
                                .help("前进下一页 (⌘])")
                            }

                            Spacer()
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                        .background(Color(nsColor: .windowBackgroundColor))

                        Divider()
                    }

                    detailContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(nsColor: .windowBackgroundColor))
                }
                .navigationTitle(windowNavigationTitle)
                .navigationSubtitle(windowNavigationSubtitle)
            }
            .navigationSplitViewStyle(.balanced)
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
                    if let proj = store.selectedProject, WorkspaceTab.projectTabs.contains(store.selectedTab) {
                        Button {
                            store.openInXcode(project: proj)
                        } label: {
                            Label("在 Xcode 中打开", systemImage: "hammer")
                        }
                        .help("在 Xcode 中打开当前工程")

                        Button {
                            Task { await store.rescanProject(id: proj.id) }
                        } label: {
                            Label("刷新扫描", systemImage: "arrow.clockwise")
                        }
                        .help("重新扫描当前工程 (⌘R)")
                        .disabled(store.scanningProjectIDs.contains(proj.id))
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
                            Text("松开鼠标以导入并全面体检 iOS 工程")
                                .font(.system(size: 17, weight: .bold))
                            Text("支持原生 iOS、Flutter 混编、React Native 混编工程目录")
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

            // Floating Toast Banner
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
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.18), radius: 12, x: 0, y: 4)
                .padding(.bottom, 20)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: store.toastMessage)
        .preferredColorScheme(store.themeMode.preferredColorScheme)
        .sheet(item: $store.pendingPreBuildGitAlert) { context in
            PreBuildGitAlertSheet(store: store, context: context)
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch store.selectedTab {
        case .overview:
            if let project = store.selectedProject {
                ProjectOverviewView(store: store, project: project)
            } else {
                welcomeEmptyView(contextSubtitle: "导入 iOS 工程即可自动完成架构识别、签名体检、Git 记录解析与一键打包分发")
            }
        case .build:
            if let project = store.selectedProject {
                BuildWorkbenchView(store: store, project: project)
            } else {
                welcomeEmptyView(contextSubtitle: "请先导入一个 iOS 工程，随后即可在此配置签名、打包类型并实时查看构建进度与日志")
            }
        case .history:
            BuildHistoryView(store: store, project: store.selectedProject)
        case .ipaInspector:
            IPAInspectorView(store: store)
        case .distribute:
            DistributionAndBotsView(store: store, project: store.selectedProject)
        case .settings:
            SettingsView(store: store)
        }
    }

    private func welcomeEmptyView(contextSubtitle: String) -> some View {
        ScrollView {
            VStack(spacing: 24) {
                Spacer(minLength: 48)

                if let appIcon = NSApp?.applicationIconImage {
                    Image(nsImage: appIcon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 102, height: 102)
                        .shadow(color: .black.opacity(0.16), radius: 16, x: 0, y: 6)
                }

                VStack(spacing: 8) {
                    Text("欢迎使用 IPA Builder")
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                    Text(contextSubtitle)
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 560)
                }

                Grid(horizontalSpacing: 14, verticalSpacing: 14) {
                    GridRow {
                        featureHighlight(icon: "doc.text.magnifyingglass", title: "原生 & 混编全扫描", desc: "支持原生 iOS、Flutter、React Native 工程动态体检与打包门禁")
                        featureHighlight(icon: "checkmark.seal.fill", title: "自动 & 手动签名", desc: "无 Apple 账号也能直接选用本地证书与 .mobileprovision 打包")
                        featureHighlight(icon: "paperplane.circle.fill", title: "分发与群机器人", desc: "沙盒归档导出，联动蒲公英、TestFlight、飞书与钉钉群通知")
                    }
                }
                .frame(maxWidth: 760)

                HStack(spacing: 12) {
                    Button {
                        store.presentAddProjectPanel()
                    } label: {
                        Label("导入 iOS 工程目录", systemImage: "folder.badge.plus")
                            .font(.system(size: 14, weight: .semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    Button {
                        store.navigate(to: .distribute)
                    } label: {
                        Label("先去配置分发与机器人", systemImage: "paperplane")
                            .font(.system(size: 13.5, weight: .medium))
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
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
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
                    if path.lowercased().hasSuffix(".ipa") {
                        store.inspectIPA(at: path)
                    } else {
                        await store.addProject(at: path)
                    }
                }
            }
        }
        return true
    }
}
