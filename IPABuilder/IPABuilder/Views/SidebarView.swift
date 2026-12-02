import SwiftUI
import AppKit

struct SidebarView: View {
    @Bindable var store: AppStore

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
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .lineLimit(1)
                        Text("iOS 打包与分发")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Button {
                        store.presentAddProjectPanel()
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.bordered)
                    .help("导入 iOS 工程 (⌘O)")
                }
                .padding(.horizontal, 6)
                .padding(.top, 4)

                // 2. 已导入工程（以工程为核心入口，逻辑更自然）
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("iOS 工程 (\(store.projects.count))")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            store.presentAddProjectPanel()
                        } label: {
                            Text("+ 导入")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.link)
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
                            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Color.accentColor.opacity(0.22), lineWidth: 1)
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

                // 3. 当前工程工作台导航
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

                // 4. 工作台全局配置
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
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                store.themeMode = mode
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: mode.iconName)
                                    .font(.system(size: 12))
                                Text(mode.shortTitle)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6.5)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(store.themeMode == mode ? Color.accentColor.opacity(0.16) : Color.clear)
                            )
                            .foregroundStyle(store.themeMode == mode ? Color.accentColor : Color.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(4)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                )
                .padding(11)
            }
            .background(.bar)
        }
    }

    // MARK: - Left Sidebar Nav Item

    private func sidebarNavItem(tab: WorkspaceTab, isProjectScoped: Bool) -> some View {
        let isSelected = store.selectedTab == tab
        let hasProject = store.selectedProject != nil
        let isMuted = isProjectScoped && !hasProject && tab != .history

        return Button {
            store.navigate(to: tab)
        } label: {
            HStack(spacing: 10) {
                // 左侧灵动高亮指示条
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(isSelected ? Color.accentColor : Color.clear)
                    .frame(width: 3, height: 16)

                Image(systemName: tab.iconName)
                    .font(.system(size: 14.5, weight: isSelected ? .semibold : .regular))
                    .frame(width: 20)

                Text(tab.title)
                    .font(isSelected ? AppFont.navItemActive : AppFont.navItem)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if tab == .build && store.isBuilding {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini)
                        Text("\(Int(store.buildProgress * 100))%")
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    }
                    .foregroundStyle(Color.accentColor)
                } else if tab == .overview, let proj = store.selectedProject, !store.readinessReport(for: proj).canBuild {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 8, height: 8)
                } else if tab == .history {
                    let count = store.historyForSelectedProject().count
                    if count > 0 {
                        Text("\(count)")
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                    }
                }
            }
            .padding(.leading, 4)
            .padding(.trailing, 10)
            .padding(.vertical, 8.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(isSelected ? Color.accentColor : (isMuted ? Color.secondary : Color.primary))
            .hoverHighlight(cornerRadius: 9, isSelected: isSelected)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
            store.navigate(to: targetTab, projectID: project.id)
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
                                .font(.system(size: 11.5, design: .monospaced))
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
            .hoverHighlight(cornerRadius: 10, isSelected: isSelected)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.28) : Color.clear, lineWidth: 1)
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
