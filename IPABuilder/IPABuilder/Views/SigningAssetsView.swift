import SwiftUI
import AppKit

/// 签名与证书资产管家：
/// 集中可视化管理本机钥匙串代码签名证书与 Xcode Provisioning Profiles，支持临期/过期预警、检索、导入与一键清理过期描述文件。
struct SigningAssetsView: View {
    @Bindable var store: AppStore
    @Environment(\.colorScheme) private var colorScheme

    @State private var activeSection: Int = 0 // 0 = 描述文件, 1 = 签名证书
    @State private var searchText: String = ""
    @State private var debouncedSearchText: String = ""
    @State private var profileHealthFilter: String = "all" // all | valid | expiring | expired
    @State private var showCleanupExpiredConfirm = false
    @State private var showTeamVaultSheet = false
    @State private var isSyncingASCProfiles = false
    @State private var pendingDeleteProfile: ProvisioningProfileInfo? = nil

    private var filteredProfiles: [ProvisioningProfileInfo] {
        store.localProvisioningProfiles.filter { p in
            switch profileHealthFilter {
            case "valid":
                if p.isExpired { return false }
            case "expiring":
                guard !p.isExpired, let days = p.daysUntilExpiration, days <= 14 else { return false }
            case "expired":
                if !p.isExpired { return false }
            default:
                break
            }
            let q = debouncedSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !q.isEmpty {
                let hay = "\(p.name) \(p.appIDPattern) \(p.teamID) \(p.teamName) \(p.uuid) \(p.profileType.rawValue)".lowercased()
                if !hay.contains(q.lowercased()) { return false }
            }
            return true
        }
    }

    private var filteredIdentities: [SigningIdentityInfo] {
        let q = debouncedSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return store.localSigningIdentities }
        return store.localSigningIdentities.filter {
            $0.name.localizedCaseInsensitiveContains(q) || $0.sha1.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部总览与操作栏
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 14) {
                    SigningAssetHeroArtwork(
                        accent: store.accentPalette.color,
                        hasExpired: !store.expiredProvisioningProfiles.isEmpty
                    )

                    VStack(alignment: .leading, spacing: 3) {
                        Text("签名与描述文件资产管家")
                            .font(AppFont.pageTitle)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        // 说明文案允许折行，窄窗口下不再被尾部按钮挤成省略号。
                        Text("管理本机签名证书与描述文件，自动预警临期与已过期项")
                            .font(AppFont.secondary)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .layoutPriority(1)

                    Spacer(minLength: 10)

                    HStack(spacing: 7) {
                        if !store.expiredProvisioningProfiles.isEmpty {
                            Button(role: .destructive) {
                                showCleanupExpiredConfirm = true
                            } label: {
                                Label("清理过期 (\(store.expiredProvisioningProfiles.count))", systemImage: "trash")
                                    .font(AppFont.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize()
                        }

                        Menu {
                            Button {
                                showTeamVaultSheet = true
                            } label: {
                                Label("团队签名包（导出 / 导入 .ipabuilder-vault）", systemImage: "lock.doc")
                            }

                            if store.activeASCCredentials != nil {
                                Button {
                                    isSyncingASCProfiles = true
                                    Task {
                                        await store.syncCloudProfilesFromASC()
                                        isSyncingASCProfiles = false
                                    }
                                } label: {
                                    Label("从 App Store Connect 同步云端描述文件", systemImage: "icloud.and.arrow.down")
                                }
                                .disabled(isSyncingASCProfiles)
                            }
                        } label: {
                            if isSyncingASCProfiles {
                                ProgressView().controlSize(.mini).frame(width: 14, height: 14)
                            } else {
                                Label("团队与同步", systemImage: "lock.doc")
                                    .font(AppFont.caption)
                            }
                        }
                        .menuStyle(.borderedButton)
                        .controlSize(.small)
                        .fixedSize()
                        .help("团队加密签名包导入/导出与 App Store Connect 云端描述文件同步")

                        Button {
                            store.importGlobalProvisioningProfile()
                        } label: {
                            Label("导入描述文件", systemImage: "square.and.arrow.down")
                                .font(AppFont.caption)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5.5)
                        }
                        .buttonStyle(TactilePrimaryButtonStyle(accent: store.accentPalette.color, cornerRadius: 8))
                        .fixedSize()

                        Button {
                            Task { await store.refreshSigningAssets() }
                        } label: {
                            if store.isLoadingSigningAssets {
                                ProgressView().controlSize(.mini).frame(width: 14, height: 14)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(store.isLoadingSigningAssets)
                        .fixedSize()
                        .help("刷新本机签名证书与描述文件")
                    }
                }

                // 4 宫格资产健康指标卡片
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12)
                    ],
                    spacing: 12
                ) {
                    metricSummaryTile(
                        title: "有效签名证书",
                        value: "\(store.localSigningIdentities.count)",
                        subtitle: "本机钥匙串",
                        icon: "signature",
                        tint: store.accentPalette.color
                    )
                    metricSummaryTile(
                        title: "本地描述文件",
                        value: "\(store.localProvisioningProfiles.count)",
                        subtitle: "描述文件",
                        icon: "doc.badge.gearshape.fill",
                        tint: .indigo
                    )
                    metricSummaryTile(
                        title: "14 天内临期",
                        value: "\(store.expiringSoonProvisioningProfiles.count)",
                        subtitle: store.expiringSoonProvisioningProfiles.isEmpty ? "状态健康" : "尽快续签",
                        icon: "clock.badge.exclamationmark",
                        tint: store.expiringSoonProvisioningProfiles.isEmpty ? .green : .orange
                    )
                    metricSummaryTile(
                        title: "已过期描述文件",
                        value: "\(store.expiredProvisioningProfiles.count)",
                        subtitle: store.expiredProvisioningProfiles.isEmpty ? "无过期项" : "可一键清理",
                        icon: "exclamationmark.triangle.fill",
                        tint: store.expiredProvisioningProfiles.isEmpty ? .secondary : .red
                    )
                }

                // 分段切换与搜索栏
                HStack(spacing: 10) {
                    Picker("", selection: $activeSection) {
                        Text("描述文件 (\(store.localProvisioningProfiles.count))").tag(0)
                        Text("签名证书 (\(store.localSigningIdentities.count))").tag(1)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()

                    if activeSection == 0 {
                        Picker("", selection: $profileHealthFilter) {
                            Text("全部").tag("all")
                            Text("有效").tag("valid")
                            Text("临期").tag("expiring")
                            Text("已过期").tag("expired")
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }

                    Spacer(minLength: 8)

                    AppGlassSearchField(
                        placeholder: activeSection == 0 ? "搜索名称、Bundle ID 或 UUID..." : "搜索证书名称或 SHA-1...",
                        text: $searchText
                    )
                    .frame(minWidth: 180, maxWidth: 270)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)

            Divider()

            // 主内容列表
            if activeSection == 0 {
                profilesListView
            } else {
                identitiesListView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if store.localProvisioningProfiles.isEmpty && store.localSigningIdentities.isEmpty && !store.isLoadingSigningAssets {
                Task { await store.refreshSigningAssets() }
            }
        }
        .task(id: searchText) {
            if searchText.isEmpty {
                debouncedSearchText = ""
                return
            }
            try? await Task.sleep(nanoseconds: 120_000_000)
            if !Task.isCancelled {
                debouncedSearchText = searchText
            }
        }
        .sheet(isPresented: $showTeamVaultSheet) {
            TeamSigningVaultSheet(store: store)
        }
        .confirmationDialog(
            "一键清理所有已过期描述文件？",
            isPresented: $showCleanupExpiredConfirm
        ) {
            Button("彻底删除 \(store.expiredProvisioningProfiles.count) 个过期文件", role: .destructive) {
                _ = store.cleanupExpiredProvisioningProfiles()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅移除已超过有效期的本地 .mobileprovision 文件，不影响当前有效描述文件与 Xcode 账号云端配置。")
        }
        .confirmationDialog(
            "确认删除描述文件？",
            isPresented: Binding(
                get: { pendingDeleteProfile != nil },
                set: { if !$0 { pendingDeleteProfile = nil } }
            ),
            presenting: pendingDeleteProfile
        ) { target in
            Button("删除「\(target.name)」", role: .destructive) {
                _ = store.deleteProvisioningProfile(uuid: target.uuid)
                pendingDeleteProfile = nil
            }
            Button("取消", role: .cancel) {
                pendingDeleteProfile = nil
            }
        } message: { target in
            Text("将从本地描述文件目录中移除 \(target.uuid).mobileprovision。")
        }
    }

    private func metricSummaryTile(title: String, value: String, subtitle: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 11) {
            OriginalVectorBadge(
                gradientColors: [tint, tint.opacity(0.74)],
                size: 34
            ) {
                Image(systemName: icon)
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.semibold)
                    .foregroundStyle(.white)
                    .padding(0.5)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(value)
                        .font(AppFont.metricNumber)
                    Text(subtitle)
                        .font(AppFont.ui(11))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background {
            if store.backdropStyle.usesGlassSurface {
                ZStack {
                    RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous).fill(.ultraThinMaterial)
                    if colorScheme == .dark {
                        RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous).fill(Color(nsColor: .controlBackgroundColor).opacity(0.22))
                    } else {
                        RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous).fill(Color.white.opacity(0.52))
                    }
                }
            } else {
                RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous).fill(Color(nsColor: .controlBackgroundColor))
            }
        }
        .interactiveGlassBorder(isSelected: false, cornerRadius: AppRadius.innerCard)
    }

    private var profilesListView: some View {
        Group {
            if filteredProfiles.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    SigningAssetHeroArtwork(accent: store.accentPalette.color, hasExpired: false)
                    Text(store.localProvisioningProfiles.isEmpty ? "本机暂未检测到 .mobileprovision 描述文件" : "当前筛选条件下暂无匹配的描述文件")
                        .font(AppFont.sectionTitle)
                    Text("点击右上角「导入描述文件」或在 Xcode 中下载配置后刷新即可自动识别")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(filteredProfiles) { profile in
                            profileRowCard(profile)
                        }
                    }
                    .padding(20)
                }
            }
        }
    }

    private func profileRowCard(_ profile: ProvisioningProfileInfo) -> some View {
        let expiryPill: (text: String, tint: Color) = {
            if profile.isExpired {
                return ("已过期", .red)
            }
            if let days = profile.daysUntilExpiration {
                if days <= 14 {
                    return ("剩余 \(max(0, days)) 天", .orange)
                }
                return ("有效 · 剩 \(days) 天", .green)
            }
            return ("有效", .green)
        }()

        let typeTint: Color = {
            switch profile.profileType {
            case .development: return .blue
            case .adHoc: return .teal
            case .appStore: return .indigo
            case .enterprise: return .purple
            case .unknown: return .secondary
            }
        }()

        return ListRowSurface(padding: 14) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .center, spacing: 8) {
                    StatusPill(text: profile.profileType.rawValue, tint: typeTint)
                    Text(profile.name)
                        .font(AppFont.bodySemibold)
                        .lineLimit(1)
                    StatusPill(text: expiryPill.text, tint: expiryPill.tint)
                    Spacer(minLength: 6)
                    if let exp = profile.expirationDate {
                        Text("到期：\(AppDateFormat.formatDate(exp))")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                }

                HStack(spacing: 14) {
                    Label(profile.appIDPattern.isEmpty ? "--" : profile.appIDPattern, systemImage: "app.badge")
                        .font(AppFont.monoSmall)
                        .lineLimit(1)
                    if !profile.teamID.isEmpty {
                        Label("\(profile.teamName.isEmpty ? profile.teamID : "\(profile.teamName) (\(profile.teamID))")", systemImage: "person.2.fill")
                            .font(AppFont.captionRegular)
                            .lineLimit(1)
                    }
                    if profile.provisionedDeviceCount > 0 {
                        Label("\(profile.provisionedDeviceCount) 台设备", systemImage: "iphone")
                            .font(AppFont.captionRegular)
                            .fixedSize()
                    }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    Text("UUID: \(profile.uuid)")
                        .font(AppFont.code(11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: 8)

                    Button {
                        ClipboardHelper.copy(profile.uuid)
                        store.showToast("已复制描述文件 UUID")
                    } label: {
                        Label("复制 UUID", systemImage: "doc.on.doc")
                            .font(AppFont.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()

                    if !profile.filePath.isEmpty {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: profile.filePath)])
                        } label: {
                            Label("Finder", systemImage: "folder")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                    }

                    Button(role: .destructive) {
                        pendingDeleteProfile = profile
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("删除该本地描述文件")
                }
            }
        }
    }

    private var identitiesListView: some View {
        Group {
            if filteredIdentities.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "key.horizontal")
                        .font(.system(size: 36))
                        .foregroundStyle(.tertiary)
                    Text("本机钥匙串暂未找到有效代码签名证书")
                        .font(AppFont.sectionTitle)
                    Text("请在 Xcode → Settings → Accounts 中登录开发者账号并下载签名证书，或双击导入 .p12 证书")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(filteredIdentities) { cert in
                            ListRowSurface(padding: 14) {
                                HStack(spacing: 12) {
                                    Image(systemName: cert.isDistribution ? "checkmark.seal.fill" : "wrench.and.screwdriver.fill")
                                        .font(.system(size: 17))
                                        .foregroundStyle(cert.isDistribution ? .green : store.accentPalette.color)
                                        .frame(width: 34, height: 34)
                                        .background((cert.isDistribution ? Color.green : store.accentPalette.color).opacity(0.13), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 7) {
                                            Text(cert.name)
                                                .font(AppFont.bodySemibold)
                                                .lineLimit(1)
                                            StatusPill(
                                                text: cert.isDistribution ? "发布证书" : "开发证书",
                                                tint: cert.isDistribution ? .green : .blue
                                            )
                                        }
                                        Text("SHA-1: \(cert.sha1)")
                                            .font(AppFont.code(11.5))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }

                                    Spacer(minLength: 8)

                                    Button {
                                        ClipboardHelper.copy(cert.name)
                                        store.showToast("已复制证书名称")
                                    } label: {
                                        Label("复制名称", systemImage: "doc.on.doc")
                                            .font(AppFont.caption)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .fixedSize()
                                }
                            }
                        }
                    }
                    .padding(20)
                }
            }
        }
    }
}
