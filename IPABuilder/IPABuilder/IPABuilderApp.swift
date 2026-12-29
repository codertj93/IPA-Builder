import SwiftUI
import AppKit

final class IPABuilderAppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillTerminate(_ notification: Notification) {
        // 退出时同步安全还原可能开启的 macOS 系统代理托管，绝不残留断网配置
        SystemProxyManager.restoreSynchronouslyOnTerminateIfNeeded()
    }
}

@main
struct IPABuilderApp: App {
    @NSApplicationDelegateAdaptor(IPABuilderAppDelegate.self) private var appDelegate
    @State private var store = makeStore()

    private static func makeStore() -> AppStore {
        #if DEBUG
        let isolated = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil ||
            ProcessInfo.processInfo.arguments.contains("--isolated-ui-test")
        if isolated, let value = ProcessInfo.processInfo.environment["IPA_MIGRATION_FIXTURE"],
           let id = UUID(uuidString: value) {
            // UI 测试运行器使用独立沙盒，不能用宿主进程的临时目录定位样本。
            let directory = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Containers/com.ipabuilder.mac.IPABuilderUITests.xctrunner/Data/tmp")
                .appendingPathComponent(id.uuidString)
            return AppStore(storageDirectory: directory, interactiveStartup: true)
        } else {
            return AppStore(inMemoryOnly: isolated)
        }
        #else
        return AppStore()
        #endif
    }

    init() {
        AppTypography.registerBundledFonts()
        #if DEBUG
        LiveAudioSelfTest.runIfRequested()
        #endif
    }

    var body: some Scene {
        WindowGroup("IPA Builder") {
            ZStack {
                if store.startupComplete {
                    ContentView(store: store)
                } else {
                    ProgressView("正在加载配置…")
                }
            }
            .frame(minWidth: 1060, minHeight: 700)
            .onOpenURL { url in store.openWhenReady(url) }
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开…") {
                    if !ModelFileCommand.openIfActive() { store.presentAddProjectPanel() }
                }
                .keyboardShortcut("o", modifiers: [.command])

                Button("导入 iOS 工程…") { store.presentAddProjectPanel() }

                if store.repositoryImport != nil {
                    Button("取消仓库导入并保留现场") { store.repositoryImport?.cancel() }
                } else {
                    Button("初始化 Git 仓库…") { store.prepareRepository(clone: false) }
                    Button("克隆 Git 仓库…") { store.prepareRepository(clone: true) }
                }
                Button("体检本地 IPA 安装包...") {
                    store.presentOpenIPAPanel()
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])

                if let id = store.selectedProjectID {
                    Divider()
                    Button("重新扫描当前工程") {
                        Task { await store.rescanProject(id: id) }
                    }
                    .keyboardShortcut("r", modifiers: [.command])
                    .disabled(store.scanningProjectIDs.contains(id))

                    Button("深度重扫当前工程（绕过扫描缓存）") {
                        Task { await store.rescanProject(id: id, afterBranchChange: false, bypassScanCache: true) }
                    }
                    .keyboardShortcut("r", modifiers: [.command, .option])
                    .disabled(store.scanningProjectIDs.contains(id))

                    Button("开始一键打包") {
                        store.navigate(to: .build, projectID: id)
                        store.requestStartBuild(for: id)
                    }
                    .keyboardShortcut("b", modifiers: [.command])
                    .disabled(store.isBuilding)
                }
            }

            CommandMenu("导航") {
                Button("快捷命令面板...") { store.showCommandPalette = true }
                    .keyboardShortcut("k", modifiers: [.command])

                Button("多任务批量打包队列...") { store.showBuildQueueSheet = true }
                    .keyboardShortcut("q", modifiers: [.command, .shift])

                Button("真机工作台") { store.openDeviceHub() }
                    .keyboardShortcut("d", modifiers: [.command, .shift])

                Button("网络抓包工作台") { store.navigate(to: .networkDebugger) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])

                Button("新建模型窗口") { ModelWorkspace.open(store: store) }

                Button(store.presentationPrivacyMode ? "关闭演示隐私模式" : "开启演示隐私模式") {
                    store.presentationPrivacyMode.toggle()
                    store.showToast(store.presentationPrivacyMode ? "已开启演示隐私模式（遮蔽设备名与路径）" : "已关闭演示隐私模式")
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])

                if let pid = store.selectedProjectID {
                    Button("切换向导 / 专家打包模式") {
                        store.updateProject(pid) { p in
                            p.workbenchMode = (p.workbenchMode == .wizard) ? .expert : .wizard
                        }
                        store.navigate(to: .build, projectID: pid)
                    }
                    .keyboardShortcut("w", modifiers: [.command, .shift])
                }

                Divider()

                Button("返回上一页") { store.goBack() }
                    .keyboardShortcut("[", modifiers: [.command])
                    .disabled(!store.canGoBack)

                Button("前进下一页") { store.goForward() }
                    .keyboardShortcut("]", modifiers: [.command])
                    .disabled(!store.canGoForward)

                Divider()

                Button("工程概览") { store.navigate(to: .overview) }
                    .keyboardShortcut("1", modifiers: [.command])
                Button("打包与日志") { store.navigate(to: .build) }
                    .keyboardShortcut("2", modifiers: [.command])
                Button("产物与历史") { store.navigate(to: .history) }
                    .keyboardShortcut("3", modifiers: [.command])
                Divider()
                Button("IPA 体检仪") { store.navigate(to: .ipaInspector) }
                    .keyboardShortcut("4", modifiers: [.command])
                Button("证书与描述文件") { store.navigate(to: .signingAssets) }
                    .keyboardShortcut("5", modifiers: [.command])
                Button("分发与通知") { store.navigate(to: .distribute) }
                    .keyboardShortcut("6", modifiers: [.command])
                Button("环境与设置") { store.navigate(to: .settings) }
                    .keyboardShortcut("7", modifiers: [.command])
                Divider()
                Button("检查软件更新...") {
                    Task { await store.checkForUpdates(userInitiated: true) }
                }
            }

            CommandMenu("外观主题") {
                ForEach(AppThemeMode.allCases) { mode in
                    Button(mode.title) {
                        var t = Transaction()
                        t.disablesAnimations = true
                        withTransaction(t) {
                            store.themeMode = mode
                        }
                    }
                }
                Divider()
                ForEach(AppAccentPalette.allCases) { palette in
                    Button("强调色：\(palette.title)") {
                        store.accentPalette = palette
                    }
                }
                Divider()
                ForEach(AppBackdropStyle.builtInPresets) { style in
                    Button("背景图：\(style.title)") {
                        store.backdropStyle = style
                    }
                }
                Button("更换自定义背景图...") {
                    store.presentChooseCustomBackdropPanel()
                }
            }
        }

        Window("网络抓包工作台", id: "network-workbench") {
            if store.startupComplete {
                NetworkDebuggerView(store: store, standalone: true)
                    .padding(12)
                    .frame(minWidth: 960, minHeight: 640)
                    .overlay(alignment: .bottom) {
                        if let toast = store.toastMessage {
                            WorkbenchToastView(message: toast, isError: store.toastIsError).padding()
                        }
                    }
                    .preferredColorScheme(store.resolvedColorScheme)
            }
        }
        .defaultSize(width: 1280, height: 820)

        // 多态感知菜单栏图标：实时透传打包进度 / TestFlight 云端处理 / 队列 / 过期提醒
        MenuBarExtra(isInserted: $store.showMenuBarExtra) {
            if store.startupComplete {
                MenuBarConsoleView(store: store)
                    .environment(\.colorScheme, store.resolvedColorScheme)
                    .preferredColorScheme(store.resolvedColorScheme)
            }
        } label: {
            if store.isBuilding {
                Label("\(Int(store.buildProgress * 100))% · \(store.currentBuildStage.title)", systemImage: "shippingbox.fill")
            } else if store.ascTracker.activeProcessingCount > 0 {
                Label("TF 处理中", systemImage: "airplane")
            } else if store.pendingQueueCount > 0 {
                Label("队列 \(store.pendingQueueCount)", systemImage: "square.stack.3d.down.right")
            } else {
                Image(systemName: store.expiredProvisioningProfiles.isEmpty ? "shippingbox.fill" : "shippingbox.badge.exclamationmark")
            }
        }
        .menuBarExtraStyle(.window)

        Settings {
            if store.startupComplete {
                SettingsView(store: store)
                    .frame(width: 680, height: 580)
                    .environment(\.colorScheme, store.resolvedColorScheme)
                    .preferredColorScheme(store.resolvedColorScheme)
            }
        }
    }
}
