import SwiftUI
import AppKit

struct SettingsView: View {
    @Bindable var store: AppStore
    @State private var redactSecretsOnExport = true
    @State private var showPruneSheet = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // 1. 外观主题、强调色与窗口毛玻璃背景设置
                SurfaceCard {
                    VStack(alignment: .leading, spacing: 14) {
                        SectionHeaderRow(
                            title: "外观与主题",
                            subtitle: "明暗外观、强调色与窗口毛玻璃背景",
                            icon: "paintbrush.fill"
                        ) {
                            Button {
                                store.resetAppearanceToDefault()
                            } label: {
                                Label("恢复默认", systemImage: "arrow.counterclockwise")
                                    .font(AppFont.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(!store.hasCustomAppearanceSettings)
                            .fixedSize()
                            .help("恢复默认外观（跟随系统 · 深海蓝 · 曜石暖瓷）")
                        }
                        Divider()
                        HStack(spacing: 12) {
                            ForEach(AppThemeMode.allCases) { mode in
                                themeCard(mode: mode)
                            }
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            Text("界面强调色")
                                .font(AppFont.caption)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 10) {
                                ForEach(AppAccentPalette.allCases) { palette in
                                    accentPaletteCard(palette: palette)
                                }
                            }
                        }

                        Divider()

                        // 窗口背景图与毛玻璃融合质感（默认门面「极光流云」，支持自由替换自定义图片）
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .center, spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("窗口背景与毛玻璃")
                                        .font(AppFont.bodySemibold)
                                    Text("选择内置流光壁纸或本地图片，与毛玻璃卡片自然融合")
                                        .font(AppFont.captionRegular)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                HStack(spacing: 7) {
                                    if store.customBackdropPath != nil {
                                        Button("移除图片") {
                                            store.clearCustomBackdrop()
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                        .fixedSize()
                                    }
                                    Button {
                                        store.presentChooseCustomBackdropPanel()
                                    } label: {
                                        Label(store.customBackdropPath == nil ? "上传自定义背景" : "更换背景图", systemImage: "photo.badge.plus")
                                            .font(AppFont.caption)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                    }
                                    .buttonStyle(TactilePrimaryButtonStyle())
                                    .fixedSize()
                                }
                            }
                            .zIndex(2)

                            LazyVGrid(
                                columns: [
                                    GridItem(.flexible(), spacing: 10),
                                    GridItem(.flexible(), spacing: 10),
                                    GridItem(.flexible(), spacing: 10)
                                ],
                                spacing: 10
                            ) {
                                ForEach(AppBackdropStyle.builtInPresets) { style in
                                    backdropCard(style: style)
                                }
                                customBackdropCard
                            }

                            VStack(spacing: 0) {
                                if store.backdropStyle == .auroraGlass || store.backdropStyle == .oceanSilk || store.backdropStyle == .sunsetMist {
                                    SettingsToggleRow(
                                        icon: "sparkles",
                                        title: "动态流光动画",
                                        subtitle: "轻量 Metal 流体光影，切后台自动休眠 0% GPU（曜石暖瓷为静帧）",
                                        isOn: $store.animateBackdrop
                                    )
                                    Divider()
                                        .padding(.horizontal, 12)
                                }

                                SettingsToggleRow(
                                    icon: "menubar.rectangle",
                                    title: "顶部菜单栏微型控制台",
                                    subtitle: "切回 Xcode 时在系统菜单栏实时查看构建阶段、快捷触发打包与获取产物",
                                    isOn: $store.showMenuBarExtra
                                )

                                Divider()
                                    .padding(.horizontal, 12)

                                SettingsToggleRow(
                                    icon: "eye.slash",
                                    title: "演示 / 录屏隐私遮蔽（默认关闭）",
                                    subtitle: "共享屏幕/录教程时按需开启（⌘⇧P），自动脱敏真机名称与 UDID",
                                    isOn: $store.presentationPrivacyMode
                                )
                            }
                            .background(
                                ElevatedInnerWellBackground(
                                    cornerRadius: AppRadius.innerCard,
                                    isSelected: false,
                                    accent: store.accentPalette.color
                                )
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                                    .strokeBorder(
                                        colorScheme == .light
                                            ? Color(red: 0.08, green: 0.15, blue: 0.30).opacity(0.10)
                                            : Color.white.opacity(0.10),
                                        lineWidth: AppStroke.hairline
                                    )
                            )
                            .padding(.top, 4)
                        }
                    }
                }

                // 2. 软件专属沙盒 IPA 存储目录管理
                SurfaceCard {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeaderRow(
                            title: "沙盒产物存储库",
                            subtitle: "统一归档 IPA 与 dSYM，不污染工程源码目录",
                            icon: "archivebox.fill"
                        ) {
                            HStack(spacing: 8) {
                                Button {
                                    showPruneSheet = true
                                } label: {
                                    Label("智能清理", systemImage: "sparkles.rectangle.stack")
                                        .foregroundStyle(.primary)
                                }
                                .buttonStyle(.bordered)
                                .tint(nil)
                                .controlSize(.small)
                                .disabled(store.buildHistory.isEmpty && store.toolchainInfo.managedVaultSizeBytes == 0)

                                Button {
                                    store.openManagedVaultFolder()
                                } label: {
                                    Label("在 Finder 中打开", systemImage: "folder")
                                        .foregroundStyle(.primary)
                                }
                                .buttonStyle(.bordered)
                                .tint(nil)
                                .controlSize(.small)
                            }
                        }
                        Divider()
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(store.toolchainInfo.managedVaultPath.isEmpty ? ProjectScanner.managedArchivesRootDirectory() : store.toolchainInfo.managedVaultPath)
                                    .font(AppFont.monoSmall)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                let sizeStr = FormatHelper.bytes(store.toolchainInfo.managedVaultSizeBytes)
                                Text("当前产物库磁盘占用：\(sizeStr)")
                                    .font(AppFont.bodyMedium)
                            }
                            Spacer()
                        }
                    }
                }

                // 2.5 安全存储与团队配置共享（Keychain + 团队 JSON 导入导出）
                SurfaceCard {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeaderRow(
                            title: "安全凭证与团队协作",
                            subtitle: "凭证经本机 AES-256-GCM 加密托管，支持脱敏导出与团队共享",
                            icon: "key.fill"
                        ) {
                            StatusPill(text: "AES-256 加密托管", icon: "lock.shield.fill", tint: .green)
                        }
                        Divider()
                        HStack(spacing: 12) {
                            Toggle("导出时自动脱敏密钥（推荐分享给团队）", isOn: $redactSecretsOnExport)
                                .toggleStyle(.checkbox)
                                .font(AppFont.body)
                            Spacer()
                            Button {
                                store.exportTeamConfig(redactSecrets: redactSecretsOnExport)
                            } label: {
                                Label("导出分发与机器人配置", systemImage: "square.and.arrow.up")
                                    .foregroundStyle(.primary)
                            }
                            .buttonStyle(.bordered)
                            .tint(nil)
                            .controlSize(.small)
                            .disabled(store.distributionProfiles.isEmpty && store.botConfigs.isEmpty && store.emailConfigs.isEmpty && store.dsymUploadConfigs.isEmpty)

                            Button {
                                store.importTeamConfig()
                            } label: {
                                Label("导入分发与机器人配置", systemImage: "square.and.arrow.down")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(store.accentPalette.color)
                            .controlSize(.small)
                        }
                    }
                }

                // 3. 本机工具链与跨端混编环境自检
                SurfaceCard {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeaderRow(
                            title: "本机 iOS 与混编工具链诊断",
                            subtitle: "自动检测 Xcode、altool、Git、CocoaPods、Flutter、Node.js 与签名环境",
                            icon: "stethoscope"
                        ) {
                            Button {
                                Task { await store.refreshToolchain(forceRefresh: true) }
                            } label: {
                                if store.isRefreshingToolchain {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Label("重新检测", systemImage: "arrow.clockwise")
                                        .foregroundStyle(.primary)
                                }
                            }
                            .buttonStyle(.bordered)
                            .tint(nil)
                            .controlSize(.small)
                            .disabled(store.isRefreshingToolchain)
                        }
                        Divider()
                        let needsPods = store.projects.contains { $0.lastScan?.dependencyStatus.usesCocoaPods == true }
                        let needsFlutter = store.projects.contains { $0.lastScan?.dependencyStatus.techStack == .flutter }
                        let needsRN = store.projects.contains { $0.lastScan?.dependencyStatus.techStack == .reactNative }

                        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 10) {
                            envRow("Xcode 版本", value: store.toolchainInfo.xcodeVersion, state: store.toolchainInfo.hasXcodebuild ? .ok : .missingRequired)
                            envRow("TestFlight altool", value: store.toolchainInfo.hasAltool ? "已就绪" : "未找到（仅上传 TestFlight 需要）", state: store.toolchainInfo.hasAltool ? .ok : .optionalNotNeeded)
                            envRow("Git 版本控制", value: store.toolchainInfo.hasGit ? "已安装" : "未安装", state: store.toolchainInfo.hasGit ? .ok : .missingRequired)
                            envRow(
                                "CocoaPods",
                                value: store.toolchainInfo.hasCocoaPods
                                    ? (store.toolchainInfo.cocoaPodsVersion.isEmpty ? "已安装" : "v\(store.toolchainInfo.cocoaPodsVersion)")
                                    : (needsPods ? "未安装（当前有工程使用 Podfile）" : "未安装（当前工程无需）"),
                                state: store.toolchainInfo.hasCocoaPods ? .ok : (needsPods ? .missingRequired : .optionalNotNeeded)
                            )
                            envRow(
                                "Flutter SDK",
                                value: store.toolchainInfo.hasFlutter
                                    ? store.toolchainInfo.flutterVersion
                                    : (needsFlutter ? "未安装（当前有 Flutter 混编工程）" : "未安装（纯原生工程无需）"),
                                state: store.toolchainInfo.hasFlutter ? .ok : (needsFlutter ? .missingRequired : .optionalNotNeeded)
                            )
                            envRow(
                                "Node.js (RN)",
                                value: store.toolchainInfo.hasNode
                                    ? store.toolchainInfo.nodeVersion
                                    : (needsRN ? "未安装（当前有 RN 混编工程）" : "未安装（纯原生工程无需）"),
                                state: store.toolchainInfo.hasNode ? .ok : (needsRN ? .missingRequired : .optionalNotNeeded)
                            )
                            envRow("本机签名证书", value: "\(store.toolchainInfo.signingIdentityCount) 个有效签名证书", state: store.toolchainInfo.signingIdentityCount > 0 ? .ok : .missingRequired)
                            envRow("本地描述文件", value: "\(store.toolchainInfo.provisioningProfileCount) 个 .mobileprovision", state: store.toolchainInfo.provisioningProfileCount > 0 ? .ok : .optionalNotNeeded)
                        }
                        .font(AppFont.body)
                    }
                }

                // 3.5 本地命令行 CLI 与 URL Scheme 集成
                CLIIntegrationSettingsCard(store: store)

                // 4. 关于
                SurfaceCard {
                    HStack(spacing: 14) {
                        if let icon = NSApp?.applicationIconImage {
                            Image(nsImage: icon)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: 48, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text("IPA Builder · 开源 macOS iOS 打包与分发工作台")
                                    .font(AppFont.sectionTitle)
                                StatusPill(text: appVersionLabel, tint: store.accentPalette.readableForeground(for: colorScheme))
                                if let latest = store.latestAvailableRelease {
                                    Button {
                                        store.presentedRelease = latest
                                    } label: {
                                        StatusPill(text: "发现新版 v\(latest.version)", icon: "arrow.down.circle.fill", tint: .green)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            Text("原生 macOS iOS 工程体检、签名资产管理、多类型打包队列与多渠道分发工作台。")
                                .font(AppFont.secondary)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Button {
                            Task { await store.checkForUpdates(userInitiated: true) }
                        } label: {
                            if store.isCheckingUpdate {
                                ProgressView().controlSize(.mini)
                            } else {
                                Label("检查更新", systemImage: "arrow.down.circle")
                                    .foregroundStyle(.primary)
                            }
                        }
                        .buttonStyle(.bordered)
                        .tint(nil)
                        .controlSize(.small)
                        .disabled(store.isCheckingUpdate)
                        .fixedSize()
                    }
                }
            }
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showPruneSheet) {
            VaultPruneSheet(store: store)
        }
    }

    private func themeCard(mode: AppThemeMode) -> some View {
        let isSelected = store.themeMode == mode
        return Button {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) {
                store.themeMode = mode
            }
        } label: {
            VStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                        .fill(previewBackground(for: mode))
                        .frame(height: 52)
                        .overlay(
                            RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.11), lineWidth: AppStroke.hairline)
                        )
                    Image(systemName: mode.iconName)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(previewIconColor(for: mode))
                }
                HStack(spacing: 4) {
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(store.accentPalette.readableForeground(for: colorScheme))
                    }
                    Text(mode.title)
                        .font(AppFont.ui(13, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(.primary)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(
                ElevatedInnerWellBackground(
                    cornerRadius: AppRadius.innerCard,
                    isSelected: isSelected,
                    accent: store.accentPalette.color
                )
            )
            .interactiveGlassBorder(
                isSelected: isSelected,
                cornerRadius: AppRadius.innerCard,
                accent: store.accentPalette.color,
                secondaryAccent: store.accentPalette.secondaryGradientColor
            )
            .contentShape(RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func accentPaletteCard(palette: AppAccentPalette) -> some View {
        let isSelected = store.accentPalette == palette
        return Button {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                store.accentPalette = palette
            }
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [palette.color, palette.secondaryGradientColor],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 28, height: 28)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.24 : 0.45), lineWidth: 0.75)
                        )

                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }

                Text(palette.title)
                    .font(AppFont.ui(12, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? palette.readableForeground(for: colorScheme) : .primary)
                    .lineLimit(1)
            }
            .padding(.vertical, 9)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity)
            .background(
                ElevatedInnerWellBackground(
                    cornerRadius: AppRadius.innerCard,
                    isSelected: isSelected,
                    accent: palette.color
                )
            )
            .interactiveGlassBorder(
                isSelected: isSelected,
                cornerRadius: AppRadius.innerCard,
                accent: palette.color,
                secondaryAccent: palette.secondaryGradientColor
            )
            .contentShape(RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func backdropCard(style: AppBackdropStyle) -> some View {
        let isSelected = store.backdropStyle == style
        return Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                store.backdropStyle = style
            }
        } label: {
            VStack(spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    BackdropThumbnailView(
                        style: style,
                        accentPalette: store.accentPalette,
                        customImagePath: nil
                    )
                    .frame(height: 62)
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: AppStroke.hairline)
                    )

                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.white, store.accentPalette.color)
                            .padding(4)
                    }
                }

                VStack(spacing: 1) {
                    Text(style.title)
                        .font(AppFont.ui(12, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? store.accentPalette.readableForeground(for: colorScheme) : .primary)
                        .lineLimit(1)
                    Text(style.subtitle)
                        .font(AppFont.ui(10.8))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(7)
            .frame(maxWidth: .infinity)
            .background(
                ElevatedInnerWellBackground(
                    cornerRadius: AppRadius.innerCard,
                    isSelected: isSelected,
                    accent: store.accentPalette.color
                )
            )
            .interactiveGlassBorder(
                isSelected: isSelected,
                cornerRadius: AppRadius.innerCard,
                accent: store.accentPalette.color,
                secondaryAccent: store.accentPalette.secondaryGradientColor
            )
            .contentShape(RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var customBackdropCard: some View {
        let isSelected = store.backdropStyle == .customImage
        let hasCustom = store.customBackdropPath != nil
        return Button {
            if hasCustom && !isSelected {
                withAnimation(.easeInOut(duration: 0.2)) {
                    store.backdropStyle = .customImage
                }
            } else {
                store.presentChooseCustomBackdropPanel()
            }
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    if hasCustom {
                        BackdropThumbnailView(
                            style: .customImage,
                            accentPalette: store.accentPalette,
                            customImagePath: store.customBackdropPath
                        )
                    } else {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                        VStack(spacing: 3) {
                            Image(systemName: "photo.badge.plus")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(store.accentPalette.readableForeground(for: colorScheme))
                        }
                    }
                }
                .frame(height: 62)
                .clipShape(RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                        .strokeBorder(
                            hasCustom ? Color.primary.opacity(0.12) : store.accentPalette.color.opacity(0.38),
                            style: hasCustom ? StrokeStyle(lineWidth: AppStroke.hairline) : StrokeStyle(lineWidth: 0.9, dash: [4, 3])
                        )
                )
                .overlay(alignment: .topTrailing) {
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.white, store.accentPalette.color)
                            .padding(4)
                    }
                }

                VStack(spacing: 1) {
                    Text("自定义壁纸")
                        .font(AppFont.ui(12, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? store.accentPalette.readableForeground(for: colorScheme) : .primary)
                        .lineLimit(1)
                    Text(hasCustom ? (isSelected ? "点击更换" : "已导入图片") : "点击选择")
                        .font(AppFont.ui(10.8))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(7)
            .frame(maxWidth: .infinity)
            .background(
                ElevatedInnerWellBackground(
                    cornerRadius: AppRadius.innerCard,
                    isSelected: isSelected,
                    accent: store.accentPalette.color
                )
            )
            .interactiveGlassBorder(
                isSelected: isSelected,
                cornerRadius: AppRadius.innerCard,
                accent: store.accentPalette.color,
                secondaryAccent: store.accentPalette.secondaryGradientColor
            )
            .contentShape(RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func previewBackground(for mode: AppThemeMode) -> AnyShapeStyle {
        switch mode {
        case .light:
            return AnyShapeStyle(LinearGradient(colors: [Color(white: 0.97), Color(white: 0.91)], startPoint: .top, endPoint: .bottom))
        case .dark:
            return AnyShapeStyle(LinearGradient(colors: [Color(red: 0.11, green: 0.14, blue: 0.24), Color(red: 0.06, green: 0.08, blue: 0.15)], startPoint: .top, endPoint: .bottom))
        case .system:
            return AnyShapeStyle(LinearGradient(colors: [Color(white: 0.94), Color(red: 0.10, green: 0.14, blue: 0.24)], startPoint: .leading, endPoint: .trailing))
        }
    }

    private func previewIconColor(for mode: AppThemeMode) -> Color {
        switch mode {
        case .light: return .orange
        case .dark: return .cyan
        case .system: return .accentColor
        }
    }

    private var appVersionLabel: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.5.1"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "14"
        return "v\(short) (\(build))"
    }

    private enum EnvCheckState {
        case ok
        case optionalNotNeeded
        case missingRequired
    }

    private func envRow(_ label: String, value: String, state: EnvCheckState) -> some View {
        let iconName: String
        let tint: Color
        switch state {
        case .ok:
            iconName = "checkmark.circle.fill"
            tint = .green
        case .optionalNotNeeded:
            iconName = "minus.circle.fill"
            tint = .secondary
        case .missingRequired:
            iconName = "exclamationmark.circle.fill"
            tint = .orange
        }
        return GridRow {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 128, alignment: .leading)
            HStack(spacing: 7) {
                Image(systemName: iconName)
                    .foregroundStyle(tint)
                Text(value)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(state == .optionalNotNeeded ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }
}
