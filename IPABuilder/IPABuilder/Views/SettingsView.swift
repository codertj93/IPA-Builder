import SwiftUI
import AppKit

struct SettingsView: View {
    @Bindable var store: AppStore
    @State private var redactSecretsOnExport = true
    @State private var showPruneSheet = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // 1. 外观主题设置（白天 / 夜间 / 跟随系统）
                SurfaceCard {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeaderRow(
                            title: "外观与主题设置",
                            subtitle: "支持白天、夜间以及跟随 macOS 系统外观自动切换",
                            icon: "paintbrush.fill"
                        )
                        Divider()
                        HStack(spacing: 12) {
                            ForEach(AppThemeMode.allCases) { mode in
                                themeCard(mode: mode)
                            }
                        }
                    }
                }

                // 2. 软件专属沙盒 IPA 存储目录管理
                SurfaceCard {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeaderRow(
                            title: "软件沙盒产物存储库",
                            subtitle: "所有打包生成的 IPA 与 dSYM 均统一归档于此，整洁隔离且可随时导出或智能清理",
                            icon: "archivebox.fill"
                        ) {
                            HStack(spacing: 8) {
                                Button {
                                    showPruneSheet = true
                                } label: {
                                    Label("智能清理", systemImage: "sparkles.rectangle.stack")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(store.buildHistory.isEmpty)

                                Button {
                                    store.openManagedVaultFolder()
                                } label: {
                                    Label("在 Finder 中打开", systemImage: "folder")
                                }
                                .buttonStyle(.bordered)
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
                            title: "安全凭证与团队协作配置",
                            subtitle: "敏感 API Key 与机器人加签密钥由 macOS 钥匙串托管，支持团队一键共享模板",
                            icon: "key.fill"
                        ) {
                            StatusPill(text: "Keychain 加密托管", icon: "lock.shield.fill", tint: .green)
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
                                Label("导出团队配置", systemImage: "square.and.arrow.up")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button {
                                store.importTeamConfig()
                            } label: {
                                Label("导入团队配置", systemImage: "square.and.arrow.down")
                            }
                            .buttonStyle(.borderedProminent)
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
                                Task { await store.refreshToolchain() }
                            } label: {
                                if store.isRefreshingToolchain {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Label("重新检测", systemImage: "arrow.clockwise")
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        Divider()
                        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 10) {
                            envRow("Xcode 版本", value: store.toolchainInfo.xcodeVersion, ok: store.toolchainInfo.hasXcodebuild)
                            envRow("TestFlight altool", value: store.toolchainInfo.hasAltool ? "已就绪" : "未找到", ok: store.toolchainInfo.hasAltool)
                            envRow("Git 版本控制", value: store.toolchainInfo.hasGit ? "已安装" : "未安装", ok: store.toolchainInfo.hasGit)
                            envRow("CocoaPods", value: store.toolchainInfo.hasCocoaPods ? (store.toolchainInfo.cocoaPodsVersion.isEmpty ? "已安装" : "v\(store.toolchainInfo.cocoaPodsVersion)") : "未安装（原生非必需）", ok: store.toolchainInfo.hasCocoaPods)
                            envRow("Flutter SDK", value: store.toolchainInfo.hasFlutter ? store.toolchainInfo.flutterVersion : "未安装（Flutter 混编需要）", ok: store.toolchainInfo.hasFlutter)
                            envRow("Node.js (RN)", value: store.toolchainInfo.hasNode ? store.toolchainInfo.nodeVersion : "未安装（RN 混编需要）", ok: store.toolchainInfo.hasNode)
                            envRow("本机签名证书", value: "\(store.toolchainInfo.signingIdentityCount) 个有效签名证书", ok: store.toolchainInfo.signingIdentityCount > 0)
                            envRow("本地描述文件", value: "\(store.toolchainInfo.provisioningProfileCount) 个 .mobileprovision", ok: store.toolchainInfo.provisioningProfileCount > 0)
                        }
                        .font(AppFont.body)
                    }
                }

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
                                StatusPill(text: appVersionLabel, tint: .accentColor)
                            }
                            Text("纯原生 SwiftUI 构建，支持原生/Flutter/React Native 工程动态体检、自动与手动证书签名、dSYM 自动归档、真机一键安装与主流办公群机器人推送。")
                                .font(AppFont.secondary)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
            }
            .padding(20)
        }
        .sheet(isPresented: $showPruneSheet) {
            VaultPruneSheet(store: store)
        }
    }

    private func themeCard(mode: AppThemeMode) -> some View {
        let isSelected = store.themeMode == mode
        return Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                store.themeMode = mode
            }
        } label: {
            VStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(previewBackground(for: mode))
                        .frame(height: 52)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                        )
                    Image(systemName: mode.iconName)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(previewIconColor(for: mode))
                }
                HStack(spacing: 4) {
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.accentColor)
                    }
                    Text(mode.title)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(.primary)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.03))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: isSelected ? 1.5 : 1)
            )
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
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.3"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "4"
        return "v\(short) (\(build))"
    }

    private func envRow(_ label: String, value: String, ok: Bool) -> some View {
        GridRow {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 128, alignment: .leading)
            HStack(spacing: 7) {
                Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(ok ? .green : .orange)
                Text(value)
                    .font(AppFont.monoSmall)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }
}
