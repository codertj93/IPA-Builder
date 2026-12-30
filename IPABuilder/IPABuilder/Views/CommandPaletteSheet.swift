import SwiftUI
import AppKit

/// 全局快捷命令面板 (⌘K)：快速切换工程、工作台页面、触发打包/扫描/主题切换
struct CommandPaletteSheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selectedIndex = 0
    @State private var showConfirmCleanIsolatedCache = false
    @FocusState private var searchFocused: Bool

    private struct PaletteCommand: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let icon: String
        let tint: Color
        var moduleTab: WorkspaceTab? = nil
        var keepsSheetOpen: Bool = false
        let keywords: String
        let action: () -> Void
    }

    private var allCommands: [PaletteCommand] {
        var list: [PaletteCommand] = []

        // 1. 快速切换已导入工程
        for proj in store.sortedProjects {
            let ver = proj.lastScan.map { "v\($0.marketingVersion) · \($0.bundleIdentifier)" } ?? proj.rootPath
            list.append(PaletteCommand(
                id: "proj-\(proj.id.uuidString)",
                title: "切换工程：\(proj.displayTitle)",
                subtitle: ver,
                icon: proj.isPinned ? "pin.fill" : "folder.fill",
                tint: .indigo,
                keywords: "\(proj.displayTitle) \(proj.rootPath) \(proj.lastScan?.bundleIdentifier ?? "")",
                action: {
                    let targetTab: WorkspaceTab = WorkspaceTab.globalTabs.contains(store.selectedTab) ? .overview : store.selectedTab
                    store.navigate(to: targetTab, projectID: proj.id)
                }
            ))
        }

        // 2. 当前工程高频动作
        if let proj = store.selectedProject {
            if store.isBuilding {
                list.append(PaletteCommand(
                    id: "act-cancel-build",
                    title: "中止当前打包任务",
                    subtitle: "正在编译构建中（\(Int(store.buildProgress * 100))%）",
                    icon: "stop.circle.fill",
                    tint: .red,
                    keywords: "cancel stop abort build 中止 停止 取消 打包",
                    action: {
                        store.cancelActiveBuild()
                    }
                ))
            } else {
                let ready = store.readinessReport(for: proj).canBuild
                list.append(PaletteCommand(
                    id: "act-build",
                    title: ready ? "开始一键打包（\(proj.displayTitle)）" : "查看打包阻断（\(proj.displayTitle)）",
                    subtitle: [proj.selectedScheme, proj.selectedConfiguration, proj.selectedPackagingType.title]
                        .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                        .joined(separator: " · "),
                    icon: ready ? "play.circle.fill" : "exclamationmark.triangle.fill",
                    tint: ready ? .green : .orange,
                    keywords: "build package 打包 编译 archive ipa",
                    action: {
                        store.navigate(to: .build, projectID: proj.id)
                        store.requestStartBuild(for: proj.id)
                    }
                ))
            }
            list.append(PaletteCommand(
                id: "act-rescan",
                title: "重新扫描当前工程（\(proj.displayTitle)）",
                subtitle: "刷新 Scheme、配置、证书、描述文件与 Git 状态",
                icon: "arrow.clockwise",
                tint: .accentColor,
                keywords: "rescan refresh 扫描 刷新",
                action: {
                    Task { await store.rescanProject(id: proj.id) }
                }
            ))
            list.append(PaletteCommand(
                id: "act-deep-rescan",
                title: "深度重扫当前工程（绕过扫描缓存 ⌥⌘R）",
                subtitle: "强制忽略内容摘要缓存，完整重新执行 xcodebuild 与签名/分发复验",
                icon: "arrow.triangle.2.circlepath",
                tint: .orange,
                keywords: "deep rescan cache bypass 深度重扫 绕过缓存 强制扫描",
                action: {
                    Task { await store.rescanProject(id: proj.id, bypassScanCache: true) }
                }
            ))
            list.append(PaletteCommand(
                id: "act-xcode",
                title: "在 Xcode 中打开（\(proj.displayTitle)）",
                subtitle: proj.lastScan?.buildContainerDescription ?? proj.rootPath,
                icon: "hammer.fill",
                tint: .blue,
                keywords: "xcode open 打开",
                action: {
                    store.openInXcode(project: proj)
                }
            ))
            list.append(PaletteCommand(
                id: "act-git-workbench",
                title: "打开代码仓库工作台（\(proj.displayTitle)）",
                subtitle: proj.lastScan?.gitInfo.isGitRepo == true
                    ? "当前分支：\(proj.lastScan?.gitInfo.currentBranch ?? "") · 查看 Diff、提交、切分支与同步"
                    : "初始化并管理当前工程的 Git 源码仓库",
                icon: "arrow.triangle.branch",
                tint: .orange,
                moduleTab: .gitRepository,
                keywords: "git repo branch diff commit 代码仓库 分支 提交 差异",
                action: {
                    store.navigate(to: .gitRepository, projectID: proj.id)
                }
            ))
            if proj.lastScan?.gitInfo.isGitRepo == true {
                list.append(PaletteCommand(
                    id: "act-git-pull",
                    title: "Git 拉取远端最新代码（\(proj.displayTitle)）",
                    subtitle: "安全快进拉取（git pull --ff-only），脏工作区自动拦截保护",
                    icon: "arrow.down.circle.fill",
                    tint: .teal,
                    keywords: "git pull fetch sync 拉取 同步 更新 代码",
                    action: {
                        Task { _ = await store.pullLatestGit(for: proj.id) }
                    }
                ))
                list.append(PaletteCommand(
                    id: "act-git-push",
                    title: "Git 推送当前分支到远端（\(proj.displayTitle)）",
                    subtitle: "原生支持 HTTPS 与 SSH，无上游跟踪分支时自动绑定",
                    icon: "arrow.up.circle.fill",
                    tint: .green,
                    keywords: "git push 推送 上传 提交 远端",
                    action: {
                        let rootPath = proj.rootPath
                        let projectID = proj.id
                        Task {
                            let res = await GitService.pushCurrentBranch(at: rootPath)
                            store.showToast(res.message, isError: !res.succeeded)
                            if res.succeeded {
                                await store.rescanProject(id: projectID)
                            }
                        }
                    }
                ))
                list.append(PaletteCommand(
                    id: "act-git-stash",
                    title: "Git 一键贮藏本地未提交修改（\(proj.displayTitle)）",
                    subtitle: "执行 git stash push -u，保护当前工作区改动与未跟踪文件",
                    icon: "tray.full.fill",
                    tint: .purple,
                    keywords: "git stash 贮藏 暂存 清理 工作区",
                    action: {
                        let rootPath = proj.rootPath
                        let projectID = proj.id
                        Task {
                            let res = await GitService.createStash(at: rootPath, message: "Quick stash from Command Palette", includeUntracked: true)
                            store.showToast(res.message, isError: !res.succeeded)
                            if res.succeeded {
                                await store.rescanProject(id: projectID)
                            }
                        }
                    }
                ))
            }
        }

        // 3. 工作台导航
        for tab in WorkspaceTab.allCases {
            list.append(PaletteCommand(
                id: "tab-\(tab.rawValue)",
                title: "前往：\(tab.title)",
                subtitle: "切换至工作台「\(tab.title)」页面",
                icon: tab.iconName,
                tint: .accentColor,
                moduleTab: tab,
                keywords: "\(tab.title) \(tab.rawValue)",
                action: {
                    store.navigate(to: tab)
                }
            ))
        }

        list.append(PaletteCommand(
            id: "act-model-window",
            title: "新建模型窗口",
            subtitle: "粘贴或导入 JSON、XML、Plist，无需启动抓包",
            icon: "curlybraces.square",
            tint: .teal,
            keywords: "模型生成器 JSON XML Plist Codable Model",
            action: { ModelWorkspace.open(store: store) }
        ))

        // 4. 全局工具与外观
        list.append(PaletteCommand(
            id: "act-network-debugger",
            title: "打开真机网络抓包与本地 Mock 工作台",
            subtitle: store.networkCapture.isRunning
                ? "本地代理运行中：\(store.networkCapture.activeIPAddress):\(store.networkCapture.listenPort)（已抓 \(store.networkCapture.totalCapturedCount) 条）"
                : "免 USB 局域网 HTTPS 抓包、JSON 检查、重放请求与接口本地 Mock",
            icon: "antenna.radiowaves.left.and.right",
            tint: .purple,
            keywords: "network proxy capture mock charles抓包 网络 代理 联调 mock",
            action: {
                store.openNetworkDebugger()
            }
        ))
        list.append(PaletteCommand(
            id: "act-toggle-breakpoints",
            title: store.networkCapture.breakpointQueue.isEnabled ? "暂停抓包实时断点（原样放行）" : "开启抓包实时断点监听",
            subtitle: "当前 \(store.networkBreakpointRules.filter(\.isEnabled).count) 条启用规则，关闭后所有挂起请求将立即原样放行",
            icon: store.networkCapture.breakpointQueue.isEnabled ? "pause.circle.fill" : "pause.circle",
            tint: .orange,
            keywords: "breakpoint 断点 拦截 改包 放行",
            action: {
                store.networkCapture.breakpointQueue.isEnabled.toggle()
                let enabled = store.networkCapture.breakpointQueue.isEnabled
                store.showToast(enabled ? "已开启实时断点总开关" : "已关闭实时断点并原样放行挂起请求")
            }
        ))
        list.append(PaletteCommand(
            id: "act-network-diagnostics",
            title: "打开抓包四步连通性实证诊断",
            subtitle: "排查代理端口、局域网连通、证书安装信任与防火墙状态",
            icon: "stethoscope",
            tint: .teal,
            keywords: "diagnostics connectivity firewall cert 诊断 连通 防火墙 证书",
            action: {
                store.networkCapture.pendingOpenDiagnosticsSheet = true
                store.openNetworkDebugger()
            }
        ))
        list.append(PaletteCommand(
            id: "act-network-session-diff",
            title: "打开抓包会话快照与批量接口 Diff",
            subtitle: "纯内存保存最多 5 份快照（≤ 32 MiB），批量比对接口增删、状态回归与 Schema 变化",
            icon: "arrow.left.arrow.right.square",
            tint: .purple,
            keywords: "snapshot diff har schema 会话 快照 对比 差异",
            action: {
                store.networkCapture.pendingOpenSessionDiffSheet = true
                store.openNetworkDebugger()
            }
        ))
        list.append(PaletteCommand(
            id: "act-clean-isolated-cache",
            title: "清理闲置隔离构建缓存…",
            subtitle: "二次确认后清理 ~/Library/Caches/IPABuilder 闲置分区，绝不触碰 Xcode 共享目录",
            icon: "trash.circle",
            tint: .red,
            keepsSheetOpen: true,
            keywords: "cache clean deriveddata 缓存 清理 隔离 构建",
            action: {
                showConfirmCleanIsolatedCache = true
            }
        ))
        if !store.hiddenSidebarTabs.isEmpty {
            list.append(PaletteCommand(
                id: "act-restore-sidebar-tabs",
                title: "恢复全部隐藏的侧边栏工具（\(store.hiddenSidebarTabs.count) 项）",
                subtitle: "重新在左侧栏常驻显示已隐藏的辅助调试模块",
                icon: "sidebar.squares.left",
                tint: .blue,
                keywords: "sidebar restore hide 侧边栏 恢复 显示 隐藏",
                action: {
                    store.restoreAllHiddenSidebarTabs()
                    store.showToast("已恢复全部侧边栏工具项")
                }
            ))
        }

        list.append(PaletteCommand(
            id: "act-device-hub",
            title: "打开真机工作台",
            subtitle: store.deviceHub.availableDevices.isEmpty
                ? "查看物理真机硬件信息、IPA 直装、高清截屏、崩溃符号化与描述文件治理 (⇧⌘D)"
                : "当前已连接 \(store.deviceHub.availableDevices.count) 台真机，点击进入真机工作台 (⇧⌘D)",
            icon: "iphone.radiowaves.left.and.right",
            tint: .green,
            keywords: "device iphone ipad udid crash screenshot deeplink profile 真机 设备 工作台 截屏",
            action: { store.openDeviceHub() }
        ))
        list.append(PaletteCommand(
            id: "act-privacy-mode",
            title: store.presentationPrivacyMode ? "关闭演示隐私模式" : "开启演示/录屏隐私模式",
            subtitle: "默认明文展示完整 UDID；仅在共享屏幕/录屏时按需开启遮蔽 (⇧⌘P)",
            icon: store.presentationPrivacyMode ? "eye.fill" : "eye.slash.fill",
            tint: .orange,
            keywords: "privacy mask presentation 隐私 演示 录屏 脱敏",
            action: {
                store.presentationPrivacyMode.toggle()
                store.showToast(store.presentationPrivacyMode ? "已开启演示隐私模式" : "已关闭演示隐私模式")
            }
        ))
        list.append(PaletteCommand(
            id: "act-build-queue",
            title: "打开多任务批量打包队列",
            subtitle: store.pendingQueueCount > 0 ? "当前有 \(store.pendingQueueCount) 项排队任务等待执行 (⇧⌘Q)" : "连续排队执行多个打包类型或工程 (⇧⌘Q)",
            icon: "square.stack.3d.down.right",
            tint: store.accentPalette.color,
            keywords: "queue batch 队列 批量 排队",
            action: { store.showBuildQueueSheet = true }
        ))
        list.append(PaletteCommand(
            id: "act-ipa-resign",
            title: "打开 IPA 重签名工作台",
            subtitle: "无需重新编译源码，直接替换证书、描述文件与 Bundle ID",
            icon: "signature",
            tint: .indigo,
            keywords: "resign sign ipa 重签 签名 描述文件",
            action: { store.openResignWorkbench() }
        ))
        list.append(PaletteCommand(
            id: "act-crash-symbolicate",
            title: "打开 dSYM 崩溃日志符号化",
            subtitle: "自动按 UUID 匹配沙盒归档 .dSYM.zip，调用 atos 还原源码行号",
            icon: "ladybug.fill",
            tint: .orange,
            keywords: "crash dsym atos ips symbolicate 崩溃 符号化 堆栈",
            action: { store.openCrashSymbolicator() }
        ))
        list.append(PaletteCommand(
            id: "act-dsym-upload-config",
            title: "配置 dSYM 符号表上传平台",
            subtitle: "管理 Bugly / Firebase / Sentry / 友盟+ U-APM 与自定义上传通道",
            icon: "arrow.up.doc.fill",
            tint: .teal,
            keywords: "dsym upload bugly firebase sentry umeng 符号表 友盟 上传",
            action: {
                store.pendingDistributeSection = 3
                store.navigate(to: .distribute)
            }
        ))
        list.append(PaletteCommand(
            id: "act-import-project",
            title: "导入新的 iOS 工程...",
            subtitle: "选择目录、.xcworkspace 或 .xcodeproj (⌘O)",
            icon: "folder.badge.plus",
            tint: .teal,
            keywords: "import add 导入 工程",
            action: { store.presentAddProjectPanel() }
        ))
        list.append(PaletteCommand(
            id: "act-inspect-ipa",
            title: "体检本地 IPA 安装包...",
            subtitle: "解析签名、描述文件、UDID 与包体积分布 (⇧⌘I)",
            icon: "magnifyingglass.circle.fill",
            tint: .orange,
            keywords: "ipa inspect 体检 解析",
            action: { store.presentOpenIPAPanel() }
        ))
        list.append(PaletteCommand(
            id: "act-choose-backdrop",
            title: "更换自定义窗口背景图...",
            subtitle: "选择本地 PNG / JPG / HEIC 图片作为毛玻璃窗口底图",
            icon: "photo.on.rectangle.angled",
            tint: .purple,
            keywords: "backdrop wallpaper background 壁纸 背景 毛玻璃 图片",
            action: { store.presentChooseCustomBackdropPanel() }
        ))
        list.append(PaletteCommand(
            id: "act-check-update",
            title: "检查软件更新",
            subtitle: "查询 GitHub Releases 最新版本",
            icon: "arrow.down.circle.fill",
            tint: .blue,
            keywords: "update version release 更新 版本",
            action: { Task { await store.checkForUpdates(userInitiated: true) } }
        ))
        for mode in AppThemeMode.allCases {
            list.append(PaletteCommand(
                id: "theme-\(mode.rawValue)",
                title: "切换外观：\(mode.title)",
                subtitle: "立即应用 \(mode.title)",
                icon: mode.iconName,
                tint: .purple,
                keywords: "theme dark light system 主题 深色 浅色 白天 夜间",
                action: { store.themeMode = mode }
            ))
        }

        return list
    }

    private var filteredCommands: [PaletteCommand] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return allCommands }
        return allCommands.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.subtitle.localizedCaseInsensitiveContains(q)
                || $0.keywords.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("搜索工程、页面或快捷命令", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($searchFocused)
                    .onSubmit {
                        let items = filteredCommands
                        guard !items.isEmpty else { return }
                        let idx = min(max(0, selectedIndex), items.count - 1)
                        run(items[idx])
                    }
                if !query.isEmpty {
                    SearchClearButton(text: $query)
                }
                Text("⌘K")
                    .font(AppFont.monoSmall)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)

            Divider()

            if filteredCommands.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 24))
                        .foregroundStyle(.tertiary)
                    Text("没有匹配的快捷命令")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 3) {
                            ForEach(Array(filteredCommands.enumerated()), id: \.element.id) { index, cmd in
                                let isSelected = index == min(max(0, selectedIndex), max(0, filteredCommands.count - 1))
                                Button {
                                    run(cmd)
                                } label: {
                                    HStack(spacing: 11) {
                                        if let tab = cmd.moduleTab {
                                            StudioModuleIcon(tab: tab, size: 26, isSelected: isSelected)
                                        } else {
                                            OriginalVectorBadge(
                                                gradientColors: [cmd.tint, cmd.tint.opacity(0.74)],
                                                size: 26
                                            ) {
                                                Image(systemName: cmd.icon)
                                                    .resizable()
                                                    .scaledToFit()
                                                    .fontWeight(.semibold)
                                                    .foregroundStyle(.white)
                                                    .padding(0.5)
                                            }
                                        }

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(cmd.title)
                                                .font(AppFont.bodyMedium)
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text(cmd.subtitle)
                                                .font(AppFont.captionRegular)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                        Spacer(minLength: 0)
                                        if isSelected {
                                            Text("↵")
                                                .font(AppFont.monoSmall)
                                                .foregroundStyle(Color.accentColor)
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
                                    )
                                    .hoverHighlight(cornerRadius: 8)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .id(cmd.id)
                            }
                        }
                        .padding(10)
                    }
                    .frame(maxHeight: 340)
                    .onChange(of: selectedIndex) { _, newIdx in
                        let items = filteredCommands
                        if newIdx >= 0 && newIdx < items.count {
                            proxy.scrollTo(items[newIdx].id, anchor: .center)
                        }
                    }
                }
            }

            Divider()

            HStack {
                Text("↑↓ 选择命令 · 回车执行 · Esc 关闭")
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .frame(width: 520)
        .environment(\.colorScheme, store.resolvedColorScheme)
        .preferredColorScheme(store.resolvedColorScheme)
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onKeyPress(.downArrow) {
            let count = filteredCommands.count
            guard count > 0 else { return .ignored }
            selectedIndex = (selectedIndex + 1) % count
            return .handled
        }
        .onKeyPress(.upArrow) {
            let count = filteredCommands.count
            guard count > 0 else { return .ignored }
            selectedIndex = (selectedIndex - 1 + count) % count
            return .handled
        }
        .onAppear {
            selectedIndex = 0
            searchFocused = true
        }
        .confirmationDialog(
            "确认清理闲置隔离构建缓存？",
            isPresented: $showConfirmCleanIsolatedCache,
            titleVisibility: .visible
        ) {
            Button("清理闲置编译产物（保留 SwiftPM 依赖）", role: .destructive) {
                dismiss()
                Task {
                    let res = await Task.detached(priority: .userInitiated) {
                        BuildCacheManager.cleanAllIdleCaches(includeSourcePackages: false)
                    }.value
                    let freed = FormatHelper.bytes(res.reclaimedBytes)
                    await MainActor.run {
                        if res.removedCount > 0 {
                            let skipNote = res.skippedInUseCount > 0 ? "（已跳过 \(res.skippedInUseCount) 个编译中分区）" : ""
                            store.showToast("已清理 \(res.removedCount) 处闲置隔离缓存，释放 \(freed)\(skipNote)")
                        } else if res.skippedInUseCount > 0 {
                            store.showToast("所有缓存分区正被编译任务占用，已自动保护跳过", isError: true)
                        } else {
                            store.showToast("当前暂无可清理的闲置隔离缓存")
                        }
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将自动跳过正在执行打包的持锁分区，绝不触碰用户 Xcode 共享 DerivedData 目录。")
        }
    }

    private func run(_ cmd: PaletteCommand) {
        if cmd.keepsSheetOpen {
            cmd.action()
            return
        }
        dismiss()
        // 延迟一帧执行，确保弹窗退场不被 NSOpenPanel 等模态面板阻塞
        DispatchQueue.main.async {
            cmd.action()
        }
    }
}
