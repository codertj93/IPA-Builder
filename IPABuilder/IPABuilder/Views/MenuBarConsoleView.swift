import SwiftUI
import AppKit

/// macOS 顶部菜单栏液态玻璃微型控制台（.menuBarExtraStyle(.window)）
struct MenuBarConsoleView: View {
    @Bindable var store: AppStore
    @Environment(\.colorScheme) private var colorScheme

    private var activeBuildProject: IOSProjectRecord? {
        guard let id = store.activeBuildProjectID ?? store.selectedProjectID else { return nil }
        return store.projects.first(where: { $0.id == id })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 顶部品牌与主窗口快捷唤起
            HStack(spacing: 9) {
                if let appIcon = NSApp?.applicationIconImage {
                    Image(nsImage: appIcon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 28, height: 28)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                } else {
                    StudioModuleIcon(tab: .build, size: 28, isSelected: true)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text("IPA Builder")
                        .font(AppFont.bodySemibold)
                    Text(store.isBuilding ? "后台构建中" : "iOS 交付与排障工作台")
                        .font(AppFont.code(10.5))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    bringMainWindowToFront()
                } label: {
                    Label("主窗口", systemImage: "macwindow")
                        .font(AppFont.caption)
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Divider()

            // 1. 实时打包监控卡 OR 快捷开打入口
            if store.isBuilding {
                activeBuildCard
            } else if let proj = store.selectedProject {
                quickLaunchCard(project: proj)
            } else {
                Text("尚未导入 iOS 工程，打开主窗口即可拖入工程。")
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
            }

            // 2. 最近产物快捷操作（最多展示最近 3 条）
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

            Divider()

            // 3. 底部快捷工具栏
            HStack(spacing: 12) {
                Button {
                    store.openManagedVaultFolder()
                } label: {
                    Label("产物库", systemImage: "folder")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                Button {
                    store.openCrashSymbolicator()
                    bringMainWindowToFront()
                } label: {
                    Label("崩溃符号化", systemImage: "ladybug")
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
        .frame(width: 344)
        .background {
            ZStack {
                Rectangle().fill(.thickMaterial)
                if colorScheme == .dark {
                    Color(red: 0.07, green: 0.09, blue: 0.13).opacity(0.45)
                }
            }
        }
        .accentColor(store.accentPalette.color)
        .preferredColorScheme(store.themeMode.preferredColorScheme)
    }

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
                    .foregroundStyle(store.accentPalette.color)
                    .monospacedDigit()
            }

            ShimmerProgressBar(
                progress: store.buildProgress,
                accent: store.accentPalette.color,
                secondaryAccent: store.accentPalette.secondaryGradientColor,
                isAnimating: store.isBuilding
            )
            .frame(height: 6)

            HStack(spacing: 4) {
                ForEach(BuildStage.allCases) { st in
                    let done = st.rawValue < store.currentBuildStage.rawValue
                    let current = st == store.currentBuildStage
                    Capsule(style: .continuous)
                        .fill(done ? Color.green : (current ? store.accentPalette.color : Color.primary.opacity(0.10)))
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
                .buttonStyle(TactilePrimaryButtonStyle(accent: store.accentPalette.color, cornerRadius: 7))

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
            store.accentPalette.color.opacity(colorScheme == .light ? 0.08 : 0.14),
            in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder(store.accentPalette.color.opacity(0.24), lineWidth: AppStroke.hairline)
        )
    }

    private func quickLaunchCard(project: IOSProjectRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(project.displayTitle)
                        .font(AppFont.bodySemibold)
                        .lineLimit(1)
                    Text("\(project.selectedScheme) · \(project.selectedPackagingType.shortTitle)")
                        .font(AppFont.code(11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button {
                    store.navigate(to: .build, projectID: project.id)
                    store.requestStartBuild(for: project.id)
                    bringMainWindowToFront()
                } label: {
                    Label("一键打包", systemImage: "play.fill")
                        .font(AppFont.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                }
                .buttonStyle(TactilePrimaryButtonStyle(accent: store.accentPalette.color, cornerRadius: 7))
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
            store.navigate(to: .build, projectID: project.id)
            store.requestStartBuild(for: project.id)
            bringMainWindowToFront()
        } label: {
            Text("⚡ \(preset.name)")
                .font(AppFont.ui(10.5, weight: .medium))
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
    }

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

        return HStack(spacing: 8) {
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
                    ClipboardHelper.copy(link)
                    store.showToast("已复制分发链接")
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
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
    }

    private func bringMainWindowToFront() {
        NSApp?.activate(ignoringOtherApps: true)
        NSApp?.windows.first(where: { $0.canBecomeMain })?.makeKeyAndOrderFront(nil)
    }
}
