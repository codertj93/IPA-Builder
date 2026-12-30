import SwiftUI
import AppKit

struct SidebarView: View {
    @Bindable var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHoveringImportButton = false
    @State private var projectSearchQuery = ""
    @State private var popoverSearchQuery = ""
    @State private var popoverScopeFilter: PopoverProjectFilter = .all
    @State private var showAllProjectsPopover = false
    @AppStorage("sidebarProjectListCollapsed") private var isProjectListCollapsed = false

    private enum PopoverProjectFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case pinned = "已置顶"
        case attention = "需关注"
        var id: String { rawValue }
    }

    private func selectProject(_ project: IOSProjectRecord, closePopover: Bool = false) {
        let targetTab: WorkspaceTab = WorkspaceTab.globalTabs.contains(store.selectedTab) ? .overview : store.selectedTab
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            store.navigate(to: targetTab, projectID: project.id)
        }
        if closePopover {
            showAllProjectsPopover = false
        }
    }

    private var isMultiProjectMode: Bool {
        store.projects.count >= 5
    }

    private func filterProjects(_ query: String) -> [IOSProjectRecord] {
        let all = store.sortedProjects
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return all }
        return all.filter { proj in
            proj.displayTitle.lowercased().contains(q)
                || (proj.lastScan?.bundleIdentifier.lowercased().contains(q) ?? false)
                || (proj.lastScan?.gitInfo.currentBranch.lowercased().contains(q) ?? false)
                || proj.rootPath.lowercased().contains(q)
        }
    }

    private var visibleProjects: [IOSProjectRecord] {
        filterProjects(projectSearchQuery)
    }

    private var activeProjectForCollapsedCard: IOSProjectRecord? {
        if let selected = store.selectedProject {
            return selected
        }
        return store.sortedProjects.first
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
            VStack(alignment: .leading, spacing: isMultiProjectMode ? 13 : 18) {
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

                // 2. 已导入工程（1-4 个直铺；5 个及以上自动启用独立有界滚动容器 + 折叠态 + 全局快切浮层，绝不挤占下方工作台导航）
                VStack(alignment: .leading, spacing: 7) {
                    let accentFg = store.accentPalette.readableForeground(for: colorScheme)
                    HStack(spacing: 4) {
                        if isMultiProjectMode {
                            Button {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    isProjectListCollapsed.toggle()
                                }
                            } label: {
                                HStack(spacing: 3.5) {
                                    Image(systemName: isProjectListCollapsed ? "chevron.right" : "chevron.down")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 9)
                                    Text("iOS 工程 (\(store.projects.count))")
                                        .font(AppFont.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(isProjectListCollapsed ? "展开工程列表" : "折叠工程列表（仅保留当前工程）")
                        } else {
                            Text("iOS 工程 (\(store.projects.count))")
                                .font(AppFont.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }

                        Spacer(minLength: 2)

                        if isMultiProjectMode {
                            Button {
                                popoverSearchQuery = ""
                                popoverScopeFilter = .all
                                showAllProjectsPopover.toggle()
                            } label: {
                                HStack(spacing: 2.5) {
                                    Image(systemName: "square.grid.2x2")
                                        .font(.system(size: 9, weight: .semibold))
                                    Text("全部")
                                        .font(AppFont.ui(10.5, weight: .medium))
                                }
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 3)
                                .background(Color.primary.opacity(0.05), in: Capsule())
                                .overlay(
                                    Capsule()
                                        .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                                )
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .fixedSize()
                            .help("打开全部工程快速切换面板")
                            .popover(isPresented: $showAllProjectsPopover, arrowEdge: .trailing) {
                                allProjectsPopoverContent
                                    .environment(\.colorScheme, store.resolvedColorScheme)
                                    .preferredColorScheme(store.resolvedColorScheme)
                            }
                        }

                        Button {
                            store.presentAddProjectPanel()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "plus")
                                    .font(.system(size: 9.5, weight: .bold))
                                Text("导入")
                                    .font(AppFont.ui(11, weight: .semibold))
                            }
                            .foregroundStyle(accentFg)
                            .padding(.horizontal, 7.5)
                            .padding(.vertical, 3)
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
                        .fixedSize()
                        .onHover { hovering in
                            withAnimation(.easeOut(duration: 0.14)) {
                                isHoveringImportButton = hovering
                            }
                        }
                        .help("导入 iOS 工程 (⌘O)")
                    }
                    .padding(.horizontal, 4)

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
                    } else if isMultiProjectMode && isProjectListCollapsed {
                        // 折叠模式：仅高亮展示当前选中工程 + 一键切换其余工程，极大释放侧边栏导航空间
                        VStack(spacing: 6) {
                            if let active = activeProjectForCollapsedCard {
                                projectSwitchRow(project: active, compact: false)
                            }
                            Button {
                                popoverSearchQuery = ""
                                popoverScopeFilter = .all
                                showAllProjectsPopover = true
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.left.arrow.right")
                                        .font(.system(size: 10, weight: .semibold))
                                    Text("切换其他 \(max(store.projects.count - 1, 0)) 个工程")
                                        .font(AppFont.caption)
                                    Spacer(minLength: 0)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6.5)
                                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                        .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    } else if isMultiProjectMode {
                        // 多工程模式（5+ 工程）：内联搜索 + 固定最大高度独立滚动视口（约展示 4 项），确保下方工作台导航永不被挤出首屏
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            TextField("工程名、Bundle ID 或分支", text: $projectSearchQuery)
                                .textFieldStyle(.plain)
                                .font(AppFont.captionRegular)
                                .onSubmit {
                                    if let first = visibleProjects.first {
                                        selectProject(first)
                                    }
                                }
                            if !projectSearchQuery.isEmpty {
                                SearchClearButton(text: $projectSearchQuery)
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5.5)
                        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                        )

                        if visibleProjects.isEmpty {
                            HStack(spacing: 6) {
                                Text("未匹配到工程")
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("清空") {
                                    projectSearchQuery = ""
                                }
                                .buttonStyle(.link)
                                .font(AppFont.caption)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 10)
                            .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                                    .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                            )
                        } else {
                            let boundedHeight: CGFloat = min(CGFloat(visibleProjects.count) * 46 + 10, 148)
                            VStack(spacing: 0) {
                                ScrollViewReader { proxy in
                                    ScrollView(.vertical, showsIndicators: true) {
                                        LazyVStack(spacing: 3) {
                                            ForEach(visibleProjects) { project in
                                                projectSwitchRow(project: project, compact: true)
                                                    .id(project.id)
                                            }
                                        }
                                        .padding(5)
                                    }
                                    .frame(height: boundedHeight)
                                    .onAppear {
                                        if let currentID = store.selectedProjectID {
                                            proxy.scrollTo(currentID, anchor: .center)
                                        }
                                    }
                                    .onChange(of: store.selectedProjectID) { _, newID in
                                        if let newID {
                                            withAnimation(.easeOut(duration: 0.16)) {
                                                proxy.scrollTo(newID, anchor: .center)
                                            }
                                        }
                                    }
                                }

                                if visibleProjects.count > 4 {
                                    AppDivider()
                                    HStack(spacing: 4) {
                                        let pinnedCount = store.projects.filter(\.isPinned).count
                                        Text(projectSearchQuery.isEmpty
                                             ? (pinnedCount > 0 ? "已置顶 \(pinnedCount) · 可上下滚动" : "共 \(store.projects.count) 个工程 · 可上下滚动")
                                             : "匹配 \(visibleProjects.count) / 共 \(store.projects.count) 个")
                                            .font(AppFont.micro)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                        Button("展开全部") {
                                            popoverSearchQuery = projectSearchQuery
                                            showAllProjectsPopover = true
                                        }
                                        .buttonStyle(.link)
                                        .font(AppFont.micro)
                                    }
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(Color.primary.opacity(0.02))
                                }
                            }
                            .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                                    .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                            )
                        }
                    } else {
                        VStack(spacing: 4) {
                            ForEach(visibleProjects) { project in
                                projectSwitchRow(project: project, compact: false)
                            }
                        }
                    }
                }

                AppDivider()
                    .padding(.horizontal, 4)

                // 3 & 4. 工程工作台 + 工作台全局配置（独立子视图，切 Tab 时不牵连上方工程列表与底部主题栏重算）
                SidebarNavigationSection(store: store)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            VStack(spacing: 0) {
                Divider()

                if let release = store.latestAvailableRelease {
                    Button {
                        store.presentedRelease = release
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

    // MARK: - Project Switcher Row & Full Workspace Switcher Popover

    private var allProjectsPopoverContent: some View {
        let baseFiltered = filterProjects(popoverSearchQuery)
        let filtered: [IOSProjectRecord] = baseFiltered.filter { proj in
            switch popoverScopeFilter {
            case .all:
                return true
            case .pinned:
                return proj.isPinned
            case .attention:
                return proj.lastScan != nil && store.readinessReport(for: proj).status != .ready
            }
        }
        let pinned = filtered.filter(\.isPinned)
        let others = filtered.filter { !$0.isPinned }
        let attentionTotal = store.projects.filter { $0.lastScan != nil && store.readinessReport(for: $0).status != .ready }.count
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("全部 iOS 工程（\(store.projects.count)）")
                        .font(AppFont.sectionTitle)
                    Text("按回车直接切换首项 · 支持批量多选导入")
                        .font(AppFont.micro)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    showAllProjectsPopover = false
                    store.presentAddProjectPanel()
                } label: {
                    Label("导入工程", systemImage: "plus")
                        .font(AppFont.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                }
                .buttonStyle(TactilePrimaryButtonStyle())
                .fixedSize()
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                TextField("搜索工程、Bundle ID、分支或路径", text: $popoverSearchQuery)
                    .textFieldStyle(.plain)
                    .font(AppFont.secondary)
                    .onSubmit {
                        if let first = filtered.first {
                            selectProject(first, closePopover: true)
                        }
                    }
                if !popoverSearchQuery.isEmpty {
                    SearchClearButton(text: $popoverSearchQuery)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                    .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
            )

            HStack(spacing: 6) {
                ForEach(PopoverProjectFilter.allCases) { scope in
                    let isActive = popoverScopeFilter == scope
                    let countLabel: String = {
                        switch scope {
                        case .all: return "\(store.projects.count)"
                        case .pinned: return "\(store.projects.filter(\.isPinned).count)"
                        case .attention: return "\(attentionTotal)"
                        }
                    }()
                    Button {
                        popoverScopeFilter = scope
                    } label: {
                        HStack(spacing: 4) {
                            Text(scope.rawValue)
                            Text(countLabel)
                                .font(AppFont.code(10.5, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(isActive ? store.accentPalette.readableForeground(for: colorScheme) : .secondary)
                        }
                        .font(AppFont.caption)
                        .foregroundStyle(isActive ? store.accentPalette.readableForeground(for: colorScheme) : .secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            isActive ? store.accentPalette.color.opacity(colorScheme == .dark ? 0.18 : 0.12) : Color.primary.opacity(0.04),
                            in: RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous)
                                .strokeBorder(isActive ? store.accentPalette.color.opacity(0.32) : AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                        )
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }

            if filtered.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "folder.badge.questionmark")
                        .font(.system(size: 24))
                        .foregroundStyle(.tertiary)
                    Text(popoverSearchQuery.isEmpty ? "当前筛选下暂无工程" : "未匹配到「\(popoverSearchQuery)」")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, minHeight: 160)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        if !pinned.isEmpty {
                            Text("置顶常用（\(pinned.count)）")
                                .font(AppFont.micro)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)
                                .padding(.top, 2)
                            ForEach(pinned) { project in
                                popoverProjectRow(project: project)
                            }
                        }

                        if !others.isEmpty {
                            if !pinned.isEmpty {
                                Text("其他工程（\(others.count)）")
                                    .font(AppFont.micro)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 4)
                                    .padding(.top, 6)
                            }
                            ForEach(others) { project in
                                popoverProjectRow(project: project)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(14)
        .frame(width: 372, height: 452)
    }

    private func popoverProjectRow(project: IOSProjectRecord) -> some View {
        let isSelected = store.selectedProjectID == project.id
        let readiness = store.readinessReport(for: project)
        let dotColor: Color = {
            if project.lastScan == nil { return .secondary }
            switch readiness.status {
            case .ready: return .green
            case .readyWithWarnings: return .orange
            case .blocked: return .red
            }
        }()

        return HStack(spacing: 10) {
            Button {
                selectProject(project, closePopover: true)
            } label: {
                HStack(spacing: 10) {
                    ProjectAppIconView(
                        iconPath: project.lastScan?.appIconPath,
                        fallbackTitle: project.displayTitle,
                        size: 32
                    )
                    VStack(alignment: .leading, spacing: 2.5) {
                        HStack(spacing: 5) {
                            Text(project.displayTitle)
                                .font(isSelected ? AppFont.navItemActive : AppFont.navItem)
                                .lineLimit(1)
                            if isSelected {
                                StatusPill(text: "当前", tint: store.accentPalette.color)
                            }
                        }
                        HStack(spacing: 5) {
                            Circle()
                                .fill(dotColor)
                                .frame(width: 6.5, height: 6.5)
                            if let scan = project.lastScan {
                                Text("v\(scan.marketingVersion)")
                                    .font(AppFont.code(11))
                                    .foregroundStyle(.secondary)
                                if !scan.bundleIdentifier.isEmpty {
                                    Text("· \(scan.bundleIdentifier)")
                                        .font(AppFont.code(10.5))
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            } else {
                                Text("扫描中...")
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                store.togglePinProject(id: project.id)
            } label: {
                Image(systemName: project.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 11.5))
                    .foregroundStyle(project.isPinned ? store.accentPalette.color : .secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(project.isPinned ? "取消置顶" : "置顶此工程")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            isSelected ? store.accentPalette.color.opacity(colorScheme == .dark ? 0.18 : 0.11) : Color.primary.opacity(0.03),
            in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder(isSelected ? store.accentPalette.color.opacity(0.36) : AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
        )
        .contextMenu {
            projectContextMenu(for: project, closePopoverOnNavigate: true)
        }
    }

    @ViewBuilder
    private func projectContextMenu(for project: IOSProjectRecord, closePopoverOnNavigate: Bool = false) -> some View {
        Button(project.isPinned ? "取消置顶" : "置顶此工程") {
            store.togglePinProject(id: project.id)
        }
        Button("前往并开始打包") {
            if closePopoverOnNavigate { showAllProjectsPopover = false }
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

    private func projectSwitchRow(project: IOSProjectRecord, compact: Bool = false) -> some View {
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
            selectProject(project)
        } label: {
            HStack(spacing: compact ? 8.5 : 10) {
                ProjectAppIconView(
                    iconPath: project.lastScan?.appIconPath,
                    fallbackTitle: project.displayTitle,
                    size: compact ? 30 : 36
                )

                VStack(alignment: .leading, spacing: compact ? 2 : 3) {
                    HStack(spacing: 5) {
                        if project.isPinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 9.5))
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
                            .frame(width: 6.5, height: 6.5)
                        if let scan = project.lastScan {
                            Text("v\(scan.marketingVersion)")
                                .font(AppFont.code(compact ? 11 : 11.5))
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
            .padding(.horizontal, compact ? 8 : 9)
            .padding(.vertical, compact ? 6 : 7.5)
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
            projectContextMenu(for: project)
        }
    }
}

/// 独立侧边栏导航分区：严格零动画瞬时切换，零 `matchedGeometryEffect` 过渡开销，
/// 切 Tab 时侧边栏选中态与右侧详情页在同一帧同步切换，实现原生极致丝滑体验。
private struct SidebarNavigationSection: View {
    @Bindable var store: AppStore
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            VStack(alignment: .leading, spacing: 3.5) {
                Text("工程工作台")
                    .font(AppFont.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 1)

                ForEach(WorkspaceTab.projectTabs) { tab in
                    sidebarNavItem(tab: tab, isProjectScoped: true)
                }
            }

            let visibleToolTabs = WorkspaceTab.toolTabs.filter { store.isSidebarTabVisible($0) }
            if !visibleToolTabs.isEmpty {
                VStack(alignment: .leading, spacing: 3.5) {
                    Text("调试与质检")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 1)

                    ForEach(visibleToolTabs) { tab in
                        let isTempVisible = store.hiddenSidebarTabs.contains(tab)
                        sidebarNavItem(tab: tab, isProjectScoped: false)
                            .contextMenu {
                                if isTempVisible {
                                    Button("保持在侧边栏显示") {
                                        store.setSidebarTabHidden(tab, hidden: false)
                                        store.showToast("已恢复侧边栏常驻显示「\(tab.title)」")
                                    }
                                } else {
                                    Button("在侧边栏隐藏「\(tab.title)」") {
                                        store.setSidebarTabHidden(tab, hidden: true)
                                        store.showToast("已隐藏侧边栏项「\(tab.title)」（仍可通过 ⌘K 或快捷键直达）")
                                    }
                                }
                                if !store.hiddenSidebarTabs.isEmpty {
                                    Divider()
                                    Button("恢复全部隐藏工具") {
                                        store.restoreAllHiddenSidebarTabs()
                                        store.showToast("已恢复全部侧边栏工具项")
                                    }
                                }
                            }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 3.5) {
                Text("全局配置")
                    .font(AppFont.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 1)

                ForEach(WorkspaceTab.configTabs) { tab in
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
                } else if tab == .gitRepository, let git = store.selectedProject?.lastScan?.gitInfo, git.isGitRepo {
                    if git.modifiedFileCount > 0 {
                        Text("\(git.modifiedFileCount)")
                            .font(AppFont.code(11, weight: .semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                    } else if git.behindCount > 0 {
                        Text("↓\(git.behindCount)")
                            .font(AppFont.code(11, weight: .semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                    } else if git.aheadCount > 0 {
                        Text("↑\(git.aheadCount)")
                            .font(AppFont.code(11, weight: .semibold))
                            .foregroundStyle(.teal)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(Color.teal.opacity(0.14), in: Capsule())
                    }
                } else if tab == .networkDebugger {
                    if store.networkCapture.isRunning {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 6, height: 6)
                            if store.networkCapture.totalCapturedCount > 0 {
                                Text("\(store.networkCapture.totalCapturedCount)")
                                    .font(AppFont.code(10.5, weight: .bold))
                                    .monospacedDigit()
                            } else {
                                Text("运行中")
                                    .font(AppFont.micro)
                            }
                        }
                        .foregroundStyle(.green)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.14), in: Capsule())
                    }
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
            .padding(.vertical, 7.5)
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
