import SwiftUI
import AppKit

@main
struct IPABuilderApp: App {
    @State private var store = AppStore()

    init() {
        AppTypography.registerBundledFonts()
    }

    var body: some Scene {
        WindowGroup("IPA Builder") {
            ContentView(store: store)
                .frame(minWidth: 1060, minHeight: 700)
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("导入 iOS 工程...") {
                    store.presentAddProjectPanel()
                }
                .keyboardShortcut("o", modifiers: [.command])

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
                        store.themeMode = mode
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

        // macOS 顶部菜单栏常驻监控：切回 Xcode 写代码时也能实时看打包进度、拷贝链接或打开产物目录
        MenuBarExtra {
            VStack(alignment: .leading, spacing: 6) {
                if store.isBuilding {
                    Text("打包中 · \(Int(store.buildProgress * 100))%")
                        .font(.headline)
                    if !store.currentStageSubtitle.isEmpty {
                        Text(store.currentStageSubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Divider()
                    Button("中止当前打包") {
                        store.cancelActiveBuild()
                    }
                } else if let last = store.buildHistory.first {
                    Text("最近构建：\(last.projectName)")
                        .font(.headline)
                    Text("\(last.status.title) · v\(last.version) (\(last.buildNumber)) · \(last.formattedFileSize)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let link = last.primaryDownloadURL {
                        Button("复制最新分发链接") {
                            ClipboardHelper.copy(link)
                        }
                    }
                    if let ipa = last.ipaPath, store.fileAvailability.exists(atPath: ipa) {
                        Button("在 Finder 中显示最新 IPA") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: ipa)])
                        }
                    }
                } else {
                    Text("IPA Builder · 就绪")
                        .font(.headline)
                }

                Divider()

                Button("打开主窗口") {
                    NSApp?.activate(ignoringOtherApps: true)
                    NSApp?.windows.first(where: { $0.canBecomeMain })?.makeKeyAndOrderFront(nil)
                }
                Button("打开沙盒产物目录") {
                    store.openManagedVaultFolder()
                }
                Divider()
                Button("退出 IPA Builder") {
                    NSApp?.terminate(nil)
                }
            }
        } label: {
            if store.isBuilding {
                Label("\(Int(store.buildProgress * 100))%", systemImage: "shippingbox.fill")
            } else {
                Image(systemName: "shippingbox.fill")
            }
        }

        Settings {
            SettingsView(store: store)
                .frame(width: 680, height: 580)
                .preferredColorScheme(store.themeMode.preferredColorScheme)
        }
    }
}
