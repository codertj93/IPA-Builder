import SwiftUI

/// 首次启动与空工作区 30 秒就绪引导视图
/// 展示本机开发环境实时检测结果（Xcode、签名证书、描述文件、物理真机），
/// 并提供直达导入工程、IPA 体检与真机网络抓包的三条核心入口。
struct WelcomeOnboardingView: View {
    @Bindable var store: AppStore
    @Environment(\.colorScheme) private var colorScheme

    private var hasXcode: Bool { store.toolchainInfo.hasXcodebuild }
    private var validCertCount: Int { store.localSigningIdentities.count }
    private var validProfileCount: Int { store.localProvisioningProfiles.filter { !$0.isExpired }.count }
    private var onlineDeviceCount: Int { store.deviceHub.availableDevices.count }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Spacer(minLength: 18)

                // 顶部品牌识别与一句话价值主张
                VStack(spacing: 12) {
                    WelcomeHeroArtwork(accent: store.accentPalette.color)
                    Text("欢迎使用 IPA Builder")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(.primary)
                    Text("从 iOS 工程体检、签名编译、云端分发到真机操控与接口联调，一站完成交付闭环。")
                        .font(AppFont.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 540)
                }

                // 主操作卡片组
                HStack(spacing: 14) {
                    primaryActionCard(
                        icon: "folder.badge.plus",
                        tint: store.accentPalette.color,
                        title: "导入 iOS 工程",
                        subtitle: "支持原生 iOS、Flutter、React Native、UniApp 工程目录，自动识别 Scheme、签名与 Git 状态",
                        buttonTitle: "选择工程目录",
                        isPrimary: true
                    ) {
                        store.presentAddProjectPanel()
                    }

                    primaryActionCard(
                        icon: "doc.text.magnifyingglass",
                        tint: .teal,
                        title: "体验 IPA 体检仪",
                        subtitle: "无需导入源码，直接拖入任意 .ipa 查看体积构成、权限隐私、证书白名单与一键重签",
                        buttonTitle: "打开 IPA 体检仪",
                        isPrimary: false
                    ) {
                        store.navigate(to: .ipaInspector)
                    }

                    primaryActionCard(
                        icon: "antenna.radiowaves.left.and.right",
                        tint: .purple,
                        title: "独立网络抓包与 Mock",
                        subtitle: "无需导入源码、无需连接 USB 线，手机配置局域网代理即可抓包、看高亮 JSON 与本地 Mock",
                        buttonTitle: "打开网络抓包",
                        isPrimary: false
                    ) {
                        store.navigate(to: .networkDebugger)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 880)

                // 本机环境 4 维实时就绪度面板
                SurfaceCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("本机开发环境实时自检")
                                .font(AppFont.sectionTitle)
                            Spacer()
                            Button {
                                Task {
                                    await store.refreshToolchain()
                                    await store.refreshSigningAssets()
                                    await store.deviceHub.refreshDevices(force: true, silent: true)
                                }
                            } label: {
                                Label("重新检测", systemImage: "arrow.clockwise")
                                    .font(AppFont.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize()
                        }

                        AppDivider()

                        HStack(spacing: 12) {
                            readinessTile(
                                title: "Xcode 编译链",
                                value: hasXcode ? (store.toolchainInfo.xcodeVersion.isEmpty ? "已就绪" : store.toolchainInfo.xcodeVersion) : "未检测到",
                                ok: hasXcode,
                                icon: "hammer.fill"
                            )
                            readinessTile(
                                title: "本机签名证书",
                                value: validCertCount > 0 ? "\(validCertCount) 张有效" : "暂未发现",
                                ok: validCertCount > 0,
                                icon: "checkmark.seal.fill"
                            )
                            readinessTile(
                                title: "本地描述文件",
                                value: validProfileCount > 0 ? "\(validProfileCount) 份有效" : "自动托管或待导入",
                                ok: validProfileCount > 0,
                                icon: "doc.badge.gearshape.fill"
                            )
                            readinessTile(
                                title: "已连接真机",
                                value: onlineDeviceCount > 0 ? "\(onlineDeviceCount) 台在线" : "未连接（支持抓包）",
                                ok: onlineDeviceCount > 0,
                                icon: "iphone"
                            )
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 880)

                HStack(spacing: 14) {
                    Label("直接拖入工程目录、.ipa、.xcarchive、.ips 崩溃日志或 .mobileprovision 到窗口即可自动识别处理", systemImage: "hand.draw")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 2)

                Spacer(minLength: 24)
            }
            .padding(AppSpacing.pagePadding)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func primaryActionCard(
        icon: String,
        tint: Color,
        title: String,
        subtitle: String,
        buttonTitle: String,
        isPrimary: Bool,
        action: @escaping () -> Void
    ) -> some View {
        SurfaceCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                QuietGlyphBadge(icon: icon, tint: tint, size: 34)
                Text(title)
                    .font(AppFont.sectionTitle)
                Text(subtitle)
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 48, alignment: .topLeading)
                Spacer(minLength: 4)
                if isPrimary {
                    Button(action: action) {
                        Text(buttonTitle)
                            .font(AppFont.bodyMedium)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(TactilePrimaryButtonStyle())
                } else {
                    Button(action: action) {
                        Text(buttonTitle)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func readinessTile(title: String, value: String, ok: Bool, icon: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(ok ? .green : .secondary)
                .frame(width: 24, height: 24)
                .background((ok ? Color.green : Color.secondary).opacity(0.10), in: RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(AppFont.micro)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(AppFont.caption)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
        )
    }
}
