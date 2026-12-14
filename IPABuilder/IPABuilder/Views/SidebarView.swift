import SwiftUI
import AppKit

struct SidebarView: View {
    @Bindable var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHoveringImportButton = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // 1. 品牌标识栏（自然位于红绿灯安全区下方，字体清晰大方）
                HStack(spacing: 11) {
                    if let appIcon = NSApp?.applicationIconImage {
                        Image(nsImage: appIcon)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 34, height: 34)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("IPA Builder")
                            .font(AppFont.display(15, weight: .bold))
                            .lineLimit(1)
                        Text("iOS 打包与分发")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6)
                .padding(.top, 4)

                // 2. 已导入工程（单一明确的导入入口，与工程列表语义强绑定）
                VStack(alignment: .leading, spacing: 7) {
                    let accentFg = store.accentPalette.readableForeground(for: colorScheme)
                    HStack {
                        Text("iOS 工程 (\(store.projects.count))")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            store.presentAddProjectPanel()
                        } label: {
                            HStack(spacing: 3.5) {
                                Image(systemName: "plus")
                                    .font(.system(size: 10, weight: .bold))
                                Text("导入")
                                    .font(AppFont.ui(11.5, weight: .semibold))
                            }
                            .foregroundStyle(accentFg)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3.5)
                            .background(
                                Capsule()
                                    .fill(accentFg.opacity(isHoveringImportButton ? (colorScheme == .dark ? 0.22 : 0.16) : (colorScheme == .dark ? 0.13 : 0.09)))
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(accentFg.opacity(isHoveringImportButton ? 0.42 : 0.24), lineWidth: AppStroke.hairline)
                            )
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in
                            withAnimation(.easeOut(duration: 0.14)) {
                                isHoveringImportButton = hovering
                            }
                        }
                        .help("导入 iOS 工程 (⌘O)")
                    }
                    .padding(.horizontal, 8)

                    if store.projects.isEmpty {
                        Button {
                            store.presentAddProjectPanel()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "folder.badge.plus")
                                    .font(.system(size: 18))
                                    .foregroundStyle(Color.accentColor)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("导入首个工程")
                                        .font(AppFont.bodySemibold)
                                        .lineLimit(1)
                                    Text("原生 / Flutter / RN")
                                        .font(AppFont.captionRegular)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                                    .strokeBorder(Color.accentColor.opacity(0.24), lineWidth: AppStroke.hairline)
                            )
                        }
                        .buttonStyle(.plain)
                    } else {
                        VStack(spacing: 4) {
                            ForEach(store.sortedProjects) { project in
                                projectSwitchRow(project: project)
                            }
                        }
                    }
                }

                Divider()
                    .padding(.horizontal, 4)

                // 3 & 4. 工程工作台 + 工作台全局配置（独立子视图，切 Tab 时不牵连上方工程列表与底部主题栏重算）
                SidebarNavigationSection(store: store)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()

                if let release = store.latestAvailableRelease {
                    Button {
                        store.showUpdateSheet = true
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 6.5, height: 6.5)
                            Text("发现新版 v\(release.version)")
                                .font(AppFont.caption)
                                .foregroundStyle(Color.accentColor)
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 11)
                    .padding(.top, 9)
                }
                HStack(spacing: 4) {
                    ForEach(AppThemeMode.allCases) { mode in
                        let active = store.themeMode == mode
                        Button {
                            var t = Transaction()
                            t.disablesAnimations = true
                            withTransaction(t) {
                                store.themeMode = mode
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: mode.iconName)
                                    .font(.system(size: 12))
                                    .foregroundStyle(active ? store.accentPalette.readableForeground(for: colorScheme) : Color.secondary)
                                Text(mode.shortTitle)
                                    .font(AppFont.ui(12.5, weight: active ? .semibold : .medium))
                                    .foregroundStyle(active ? (colorScheme == .dark ? Color.primary : store.accentPalette.readableForeground(for: colorScheme)) : Color.secondary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6.5)
                            .background {
                                if active {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                            .fill(colorScheme == .light ? Color.white.opacity(0.90) : Color.white.opacity(0.11))
                                        RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                            .fill(store.accentPalette.color.opacity(colorScheme == .light ? 0.12 : 0.16))
                                    }
                                    .overlay(
                                        RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                            .strokeBorder(store.accentPalette.resolvedColor(for: colorScheme).opacity(colorScheme == .light ? 0.38 : 0.36), lineWidth: AppStroke.hairline)
                                    )
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(4)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(colorScheme == .light ? Color.white.opacity(0.55) : Color.primary.opacity(0.055))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            colorScheme == .light ? Color(red: 0.08, green: 0.15, blue: 0.30).opacity(0.11) : Color.clear,
                            lineWidth: AppStroke.hairline
                        )
                )
                .padding(11)
            }
            .background {
                if store.backdropStyle.usesGlassSurface {
                    ZStack {
                        Rectangle().fill(.ultraThinMaterial)
                        if colorScheme == .light {
                            Rectangle().fill(Color.white.opacity(0.28))
                        }
                    }
                } else {
                    Rectangle().fill(.bar)
                }
            }
        }
    }

    // MARK: - Project Switcher Row

    private func projectSwitchRow(project: IOSProjectRecord) -> some View {
        let isSelected = store.selectedProjectID == project.id
        let isScanning = store.scanningProjectIDs.contains(project.id)
        let isBuilding = store.activeBuildProjectID == project.id && store.isBuilding
        let readiness = store.readinessReport(for: project)

        let dotColor: Color = {
            if project.lastScan == nil { return .secondary }
            switch readiness.status {
            case .ready: return .green
            case .readyWithWarnings: return .orange
            case .blocked: return .red
            }
        }()

        return Button {
            let targetTab: WorkspaceTab = WorkspaceTab.globalTabs.contains(store.selectedTab) ? .overview : store.selectedTab
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) {
                store.navigate(to: targetTab, projectID: project.id)
            }
        } label: {
            HStack(spacing: 10) {
                ProjectAppIconView(
                    iconPath: project.lastScan?.appIconPath,
                    fallbackTitle: project.displayTitle,
                    size: 36
                )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        if project.isPinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(Color.accentColor)
                        }
                        Text(project.displayTitle)
                            .font(isSelected ? AppFont.navItemActive : AppFont.navItem)
                            .lineLimit(1)
                        if isBuilding || isScanning {
                            ProgressView().controlSize(.mini)
                        }
                    }

                    HStack(spacing: 5) {
                        Circle()
                            .fill(dotColor)
                            .frame(width: 7, height: 7)
                        if let scan = project.lastScan {
                            Text("v\(scan.marketingVersion)")
                                .font(AppFont.code(11.5))
                                .foregroundStyle(.secondary)
                            if scan.gitInfo.isGitRepo && !scan.gitInfo.currentBranch.isEmpty {
                                Text("· \(scan.gitInfo.currentBranch)")
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        } else {
                            Text("扫描中...")
                                .font(AppFont.captionRegular)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hoverHighlight(cornerRadius: AppRadius.innerCard, isSelected: isSelected)
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor.opacity(colorScheme == .light ? 0.38 : 0.30) : Color.clear, lineWidth: AppStroke.hairline)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(project.isPinned ? "取消置顶" : "置顶此工程") {
                store.togglePinProject(id: project.id)
            }
            Button("前往并开始打包") {
                store.navigate(to: .build, projectID: project.id)
                store.requestStartBuild(for: project.id)
            }
            .disabled(store.isBuilding)
            Button("加入批量打包队列") {
                store.enqueueBuild(projectID: project.id)
            }
            Divider()
            Button("重新扫描工程") {
                Task { await store.rescanProject(id: project.id) }
            }
            Button("在 Xcode 中打开") {
                store.openInXcode(project: project)
            }
            Button("在 Finder 中打开") {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: project.rootPath)
            }
            Button("在终端中打开") {
                store.openInTerminal(path: project.rootPath)
            }
            Divider()
            Button("移除工程", role: .destructive) {
                store.removeProject(id: project.id)
            }
        }
    }
}

/// 独立侧边栏导航分区：严格零动画瞬时切换，零 `matchedGeometryEffect` 过渡开销，
/// 切 Tab 时侧边栏选中态与右侧详情页在同一帧同步切换，实现原生极致丝滑体验。
private struct SidebarNavigationSection: View {
    @Bindable var store: AppStore
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("工程工作台")
                    .font(AppFont.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 2)

                ForEach(WorkspaceTab.projectTabs) { tab in
                    sidebarNavItem(tab: tab, isProjectScoped: true)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("工作台配置")
                    .font(AppFont.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 2)

                ForEach(WorkspaceTab.globalTabs) { tab in
                    sidebarNavItem(tab: tab, isProjectScoped: false)
                }
            }
        }
        .transaction { $0.animation = nil }
    }

    private func sidebarNavItem(tab: WorkspaceTab, isProjectScoped: Bool) -> some View {
        SidebarNavigationRow(store: store, tab: tab, isSelected: store.selectedTab == tab,
                             isProjectScoped: isProjectScoped)
    }
}

/// 徽标状态只由所属行订阅，日志进度和 USB 刷新无需重算整组导航。
private struct SidebarNavigationRow: View {
    let store: AppStore
    let tab: WorkspaceTab
    let isSelected: Bool
    let isProjectScoped: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let hasProject = store.selectedProject != nil
        let isMuted = isProjectScoped && !hasProject && tab != .history

        return Button {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) {
                store.navigate(to: tab)
            }
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(store.accentPalette.readableForeground(for: colorScheme))
                            .frame(width: 3.2, height: 17)
                    }
                }
                .frame(width: 3.2, height: 17)

                StudioModuleIcon(tab: tab, size: 22, isSelected: isSelected)
                    .opacity(isMuted ? 0.55 : 1.0)

                Text(tab.title)
                    .font(isSelected ? AppFont.navItemActive : AppFont.navItem)
                    .foregroundStyle(
                        isSelected
                            ? (colorScheme == .dark ? Color.primary : store.accentPalette.readableForeground(for: colorScheme))
                            : (isMuted ? Color.secondary : Color.primary)
                    )
                    .lineLimit(1)

                Spacer(minLength: 4)

                if tab == .build && store.isBuilding {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini)
                        Text("\(Int(store.buildProgress * 100))%")
                            .font(AppFont.code(11.5, weight: .semibold))
                    }
                    .foregroundStyle(store.accentPalette.color)
                } else if tab == .build && store.pendingQueueCount > 0 {
                    Text("队列 \(store.pendingQueueCount)")
                        .font(AppFont.code(11, weight: .semibold))
                        .foregroundStyle(store.accentPalette.color)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(store.accentPalette.color.opacity(0.13), in: Capsule())
                } else if tab == .overview, let proj = store.selectedProject, !store.readinessReport(for: proj).canBuild {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 8, height: 8)
                } else if tab == .signingAssets {
                    let expired = store.expiredProvisioningProfiles.count
                    let expiring = store.expiringSoonProvisioningProfiles.count
                    if expired > 0 {
                        Text("\(expired)")
                            .font(AppFont.code(11, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 1.5)
                            .background(Color.red.opacity(0.88), in: Capsule())
                    } else if expiring > 0 {
                        Text("\(expiring)")
                            .font(AppFont.code(11, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 1.5)
                            .background(Color.orange.opacity(0.90), in: Capsule())
                    }
                } else if tab == .history {
                    let count = store.selectedProjectID.map { id in
                        store.buildHistory.lazy.filter { $0.projectID == id }.count
                    } ?? store.buildHistory.count
                    if count > 0 {
                        Text("\(count)")
                            .font(AppFont.code(11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                    }
                } else if tab == .devices {
                    let onlineDevices = store.deviceHub.availableDevices
                    let onlineCount = onlineDevices.count
                    if onlineCount > 0 {
                        let needsAttentionCount = onlineDevices.filter {
                            $0.effectiveConnectionState == .usbNeedsTrust
                                || $0.effectiveConnectionState == .usbLocked
                                || $0.effectiveConnectionState == .usbUnverified
                                || $0.developerModeDisabled
                        }.count
                        let hasReadyCoreDevice = onlineDevices.contains { $0.supportsCoreDeviceCommands }
                        let badgeTint: Color = needsAttentionCount > 0
                            ? .orange
                            : (hasReadyCoreDevice ? .green : .blue)
                        let helpText: String = {
                            if needsAttentionCount > 0 {
                                return "当前有 \(onlineCount) 台真机在线（其中 \(needsAttentionCount) 台需检查连接、解锁、信任或开启开发者模式）"
                            }
                            if !hasReadyCoreDevice {
                                return "当前有 \(onlineCount) 台传统 USB 真机在线（可观看实况与保存画面）"
                            }
                            return "当前有 \(onlineCount) 台真机在线就绪"
                        }()
                        HStack(spacing: 3) {
                            if needsAttentionCount > 0 {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            Text(onlineCount > 99 ? "99+" : "\(onlineCount)")
                                .font(AppFont.code(11, weight: .semibold))
                        }
                        .foregroundStyle(badgeTint)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(badgeTint.opacity(0.12), in: Capsule())
                        .help(helpText)
                    }
                }
            }
            .padding(.leading, 4)
            .padding(.trailing, 10)
            .padding(.vertical, 8.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if isSelected {
                    ZStack {
                        if colorScheme == .dark {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.white.opacity(0.095))
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(store.accentPalette.color.opacity(0.16))
                        } else {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.white.opacity(0.86))
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(store.accentPalette.color.opacity(0.08))
                        }
                    }
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(
                                colorScheme == .dark
                                    ? Color.white.opacity(0.14)
                                    : store.accentPalette.color.opacity(0.24),
                                lineWidth: AppStroke.hairline
                            )
                    )
                }
            }
            .hoverHighlight(cornerRadius: 9, isSelected: false, accent: store.accentPalette.color)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("workspace.\(tab.rawValue)")
        .buttonStyle(.plain)
    }
}
