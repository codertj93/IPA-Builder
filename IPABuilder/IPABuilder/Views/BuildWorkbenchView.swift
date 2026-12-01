import SwiftUI
import AppKit

struct BuildWorkbenchView: View {
    @Bindable var store: AppStore
    let project: IOSProjectRecord

    @State private var logFilterOnlyIssues = false
    @State private var logAutoScroll = true
    @State private var logSearchQuery = ""
    @State private var showAllSchemesInPicker = false
    @State private var showAdvancedOptions = false
    @State private var showSavePresetSheet = false
    @State private var newPresetName = ""
    @State private var installTarget: DeviceInstallTarget? = nil

    private var scan: ProjectScanResult? { project.lastScan }
    private var readiness: BuildReadinessReport { store.readinessReport(for: project) }
    private var availabilities: [PackagingTypeAvailability] { store.packagingAvailabilities(for: project) }
    private var currentTypeAvailability: PackagingTypeAvailability? {
        availabilities.first(where: { $0.type == project.selectedPackagingType })
    }

    private var nonTypeBlockers: [BuildReadinessItem] {
        readiness.blockers.filter { !$0.id.hasPrefix("packaging-type-") }
    }

    var body: some View {
        HSplitView {
            // Left: 打包配置区
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    presetsBarCard

                    if !nonTypeBlockers.isEmpty {
                        readinessBlockedBanner
                    }

                    packagingTypeSelectorCard
                    coreBuildAndSigningCard
                    distributionAndBotCard
                    changelogCard
                    advancedOptionsCard
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(minWidth: 340, idealWidth: 430)

            // Right: 打包进度、状态与实时控制台
            VStack(spacing: 14) {
                pipelineProgressCard
                logConsoleCard
            }
            .padding(18)
            .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(isPresented: $store.showReadinessBlockerSheet) {
            readinessBlockerSheet
        }
        .sheet(isPresented: $showSavePresetSheet) {
            savePresetSheet
        }
        .sheet(item: $installTarget) { target in
            DeviceInstallSheet(store: store, target: target)
        }
    }

    // MARK: - Build Presets Bar (一键打包方案)

    private var presetsBarCard: some View {
        SurfaceCard(padding: 13) {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label("快捷打包方案", systemImage: "bookmark.fill")
                        .font(AppFont.bodySemibold)
                        .foregroundStyle(.primary)
                    Spacer()
                    Button {
                        newPresetName = "\(project.selectedPackagingType.shortTitle) · \(project.selectedConfiguration)"
                        showSavePresetSheet = true
                    } label: {
                        Label("存为方案", systemImage: "plus")
                            .font(AppFont.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if project.presets.isEmpty {
                    Text("将常用组合（如「日常测试包 → Dev + 蒲公英 + 飞书」）存为方案，下次一键切换。")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                } else {
                    FlowLayout(spacing: 7) {
                        ForEach(project.presets) { preset in
                            HStack(spacing: 5) {
                                Button {
                                    store.applyPreset(preset, for: project.id)
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: preset.packagingType.iconName)
                                            .font(.system(size: 11))
                                        Text(preset.name)
                                            .font(AppFont.caption)
                                    }
                                    .foregroundStyle(Color.accentColor)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    store.deletePreset(id: preset.id, for: project.id)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("删除此方案")
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Color.accentColor.opacity(0.11), in: Capsule())
                        }
                    }
                }
            }
        }
    }

    private var savePresetSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("保存当前配置为快捷方案")
                .font(AppFont.pageTitle)
            Text("将记住当前的打包类型（\(project.selectedPackagingType.title)）、配置环境（\(project.selectedConfiguration)）、签名方式、分发渠道与群机器人选择。")
                .font(AppFont.secondary)
                .foregroundStyle(.secondary)

            TextField("例如：日常测试包 / TestFlight 提审包", text: $newPresetName)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button("取消") { showSavePresetSheet = false }
                    .keyboardShortcut(.cancelAction)
                Button("保存方案") {
                    store.saveCurrentConfigAsPreset(name: newPresetName, for: project.id)
                    showSavePresetSheet = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 400)
    }

    // MARK: - Pre-Flight Blocked Banner

    private var readinessBlockedBanner: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.shield.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.red)
                    Text("当前配置暂不可执行打包（\(nonTypeBlockers.count) 项阻断）")
                        .font(AppFont.bodySemibold)
                        .foregroundStyle(.red)
                    Spacer()
                    Button("查看详情") {
                        store.showReadinessBlockerSheet = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                ForEach(nonTypeBlockers) { item in
                    HStack(alignment: .top, spacing: 8) {
                        Text("• \(item.title)：\(item.detail)")
                            .font(AppFont.secondary)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 6)
                        if let action = item.quickAction {
                            Button(quickActionTitle(action)) {
                                store.performQuickAction(action, for: project.id)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(store.repairingProjectIDs.contains(project.id))
                        }
                    }
                }
            }
        }
    }

    // MARK: - Packaging Type Selector（提前校验可用性，不支持类型明确标识与拦截提示）

    private var packagingTypeSelectorCard: some View {
        SurfaceCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeaderRow(
                    title: "打包类型",
                    subtitle: "根据本机证书、描述文件与签名模式实时校验可用状态",
                    icon: "square.grid.2x2.fill"
                )

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(availabilities) { item in
                        packagingTypeCard(item: item)
                    }
                }

                // 若当前选中的打包类型不支持，直接在卡片下方展示清晰原因与一键切回/修复操作（同时右侧打包按钮已严格禁用）
                if let current = currentTypeAvailability, !current.canPackage {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("当前无法执行「\(current.type.title)」打包")
                                    .font(AppFont.bodySemibold)
                                    .foregroundStyle(.orange)
                                Text(current.blockingReason ?? current.statusHint)
                                    .font(AppFont.secondary)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                        }

                        HStack(spacing: 8) {
                            if let fallback = availabilities.first(where: \.canPackage) {
                                Button {
                                    store.updatePackagingType(for: project.id, to: fallback.type)
                                } label: {
                                    Label("切回可用的 \(fallback.type.title)", systemImage: "arrow.uturn.backward.circle.fill")
                                        .font(AppFont.caption)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }

                            Button {
                                store.importProvisioningProfile(for: project.id)
                            } label: {
                                Label("导入 .mobileprovision", systemImage: "square.and.arrow.down")
                                    .font(AppFont.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            if project.signingMode != .manual {
                                Button {
                                    store.updateProject(project.id) { $0.signingMode = .manual }
                                } label: {
                                    Label("切换为手动签名", systemImage: "checkmark.seal")
                                        .font(AppFont.caption)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                    .padding(12)
                    .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }

    // MARK: - Core Build & Signing Settings

    private func packagingTypeCard(item: PackagingTypeAvailability) -> some View {
        // 严格单选：界面中永远只有唯一一张被选中的打包类型卡片，绝不出现双框冲突
        let isSelected = project.selectedPackagingType == item.type
        let isSupported = item.canPackage
        let iconColor: Color = isSelected ? (isSupported ? .accentColor : .orange) : (isSupported ? .primary : .secondary)
        let borderColor: Color = isSelected ? (isSupported ? .accentColor : .orange) : Color.primary.opacity(0.08)
        let borderWidth: CGFloat = isSelected ? 1.6 : 1.0
        let fillColor: Color = isSelected
            ? (isSupported ? Color.accentColor.opacity(0.11) : Color.orange.opacity(0.10))
            : Color.primary.opacity(isSupported ? 0.03 : 0.02)

        return Button {
            store.updatePackagingType(for: project.id, to: item.type)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: item.type.iconName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(iconColor)
                    Text(item.type.title)
                        .font(AppFont.bodySemibold)
                        .foregroundStyle(isSupported || isSelected ? .primary : .secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if isSupported {
                        Text(item.hasMatchingProfile ? "已匹配" : "自动托管")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.14), in: Capsule())
                    } else {
                        Label("不可用", systemImage: "lock.fill")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                    }
                }

                Text(item.statusHint)
                    .font(AppFont.captionRegular)
                    .foregroundStyle(isSupported ? Color.secondary : Color.orange.opacity(0.9))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(11)
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(fillColor))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(borderColor, lineWidth: borderWidth))
            .opacity(isSupported || isSelected ? 1.0 : 0.65)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var coreBuildAndSigningCard: some View {
        SurfaceCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeaderRow(
                    title: "编译与签名配置",
                    subtitle: "支持自动托管签名，或无 Apple 账号时手动指定本地证书与描述文件",
                    icon: "checkmark.seal.fill"
                )

                Divider()

                let schemes = showAllSchemesInPicker ? (scan?.allSchemes ?? []) : (scan?.primarySchemes ?? [])
                HStack {
                    Text("Scheme")
                        .font(AppFont.body)
                        .frame(width: 88, alignment: .leading)
                    Picker("", selection: Binding(
                        get: { project.selectedScheme },
                        set: { newVal in store.updateProject(project.id) { $0.selectedScheme = newVal } }
                    )) {
                        ForEach(schemes.isEmpty ? [project.selectedScheme] : schemes, id: \.self) { s in
                            Text(s).tag(s)
                        }
                    }
                    .labelsHidden()

                    if (scan?.allSchemes.count ?? 0) > (scan?.primarySchemes.count ?? 0) {
                        Toggle("含 Pods", isOn: $showAllSchemesInPicker)
                            .toggleStyle(.checkbox)
                            .font(AppFont.captionRegular)
                    }
                }

                let configs = scan?.configurations ?? ["Debug", "Release"]
                HStack {
                    Text("配置环境")
                        .font(AppFont.body)
                        .frame(width: 88, alignment: .leading)
                    if configs.count <= 3 {
                        Picker("", selection: Binding(
                            get: { project.selectedConfiguration },
                            set: { newVal in store.updateProject(project.id) { $0.selectedConfiguration = newVal } }
                        )) {
                            ForEach(configs, id: \.self) { cfg in
                                Text(cfg).tag(cfg)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    } else {
                        Picker("", selection: Binding(
                            get: { project.selectedConfiguration },
                            set: { newVal in store.updateProject(project.id) { $0.selectedConfiguration = newVal } }
                        )) {
                            ForEach(configs, id: \.self) { cfg in
                                Text(cfg).tag(cfg)
                            }
                        }
                        .labelsHidden()
                    }
                }

                HStack {
                    Text("签名方式")
                        .font(AppFont.body)
                        .frame(width: 88, alignment: .leading)
                    Picker("", selection: Binding(
                        get: { project.signingMode },
                        set: { newVal in
                            store.updateProject(project.id) { $0.signingMode = newVal }
                        }
                    )) {
                        ForEach(SigningMode.allCases) { mode in
                            Text(mode.shortTitle).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }

                if project.signingMode == .manual {
                    VStack(alignment: .leading, spacing: 10) {
                        let certs = scan?.signingIdentities ?? []
                        HStack {
                            Text("签名证书")
                                .font(AppFont.secondary)
                                .foregroundStyle(.secondary)
                                .frame(width: 88, alignment: .leading)
                            if certs.isEmpty {
                                Text("本机钥匙串未检测到有效证书（请先导入 .p12）")
                                    .font(AppFont.secondary)
                                    .foregroundStyle(.red)
                            } else {
                                Picker("", selection: Binding(
                                    get: { project.manualSigningIdentityName },
                                    set: { val in store.updateProject(project.id) { $0.manualSigningIdentityName = val } }
                                )) {
                                    Text("请选择本地签名证书...").tag("")
                                    ForEach(certs) { cert in
                                        Text(cert.name).tag(cert.name)
                                    }
                                }
                                .labelsHidden()
                            }
                        }

                        let profiles = scan?.allLocalProfiles ?? []
                        HStack {
                            Text("描述文件")
                                .font(AppFont.secondary)
                                .foregroundStyle(.secondary)
                                .frame(width: 88, alignment: .leading)
                            Picker("", selection: Binding(
                                get: { project.manualProfileUUID },
                                set: { val in store.updateProject(project.id) { $0.manualProfileUUID = val } }
                            )) {
                                Text("请选择 .mobileprovision...").tag("")
                                ForEach(profiles) { prof in
                                    let status = prof.isExpired ? "[已过期] " : ""
                                    Text("\(status)\(prof.name) (\(prof.profileType.rawValue))").tag(prof.uuid)
                                }
                            }
                            .labelsHidden()

                            Button {
                                store.importProvisioningProfile(for: project.id)
                            } label: {
                                Label("导入", systemImage: "square.and.arrow.down")
                                    .font(AppFont.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        if let selectedProf = profiles.first(where: { $0.uuid == project.manualProfileUUID }) {
                            FlowLayout(spacing: 6) {
                                StatusPill(text: selectedProf.profileType.rawValue, tint: .accentColor)
                                StatusPill(text: "Team: \(selectedProf.teamID)", tint: .secondary)
                                if let days = selectedProf.daysUntilExpiration {
                                    StatusPill(
                                        text: selectedProf.isExpired ? "已过期" : "剩 \(days) 天",
                                        tint: selectedProf.isExpired ? .red : (days <= 14 ? .orange : .green)
                                    )
                                }
                            }
                            .padding(.leading, 92)
                        }
                    }
                    .padding(11)
                    .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }

    // MARK: - Single-Select Distribution & Multi-Select Group Bots

    private var distributionAndBotCard: some View {
        SurfaceCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeaderRow(
                    title: "分发渠道（单选）与群机器人",
                    subtitle: "单次打包产物仅对应唯一分发目标，群机器人支持多群同时播报",
                    icon: "paperplane.fill"
                ) {
                    Button("管理配置") {
                        store.navigate(to: .distribute)
                    }
                    .buttonStyle(.link)
                    .font(AppFont.caption)
                }

                Divider()

                // 单选分发渠道（互斥单选 + 与当前打包类型兼容性校验）
                VStack(alignment: .leading, spacing: 7) {
                    Text("分发目标（单选）")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)

                    FlowLayout(spacing: 8) {
                        // 选项 0：仅本地导出
                        let isLocalOnly = project.selectedDistributionID == nil
                        Button {
                            store.selectDistribution(nil, for: project.id)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: isLocalOnly ? "largecircle.fill.circle" : "circle")
                                    .font(.system(size: 12.5))
                                Text("仅本地导出")
                                    .font(AppFont.bodyMedium)
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(isLocalOnly ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.05))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(isLocalOnly ? Color.accentColor : Color.clear, lineWidth: 1)
                            )
                            .foregroundStyle(isLocalOnly ? Color.accentColor : Color.primary)
                        }
                        .buttonStyle(.plain)

                        // 已配置的云端分发渠道（单选 + 兼容性门禁）
                        ForEach(store.distributionProfiles.filter(\.isEnabled)) { profile in
                            let isSelected = project.selectedDistributionID == profile.id
                            let compat = profile.platform.compatibility(with: project.selectedPackagingType)
                            let selectable = profile.isConfigured && compat.compatible

                            Button {
                                store.selectDistribution(profile.id, for: project.id)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: !selectable ? "slash.circle" : (isSelected ? "largecircle.fill.circle" : "circle"))
                                        .font(.system(size: 12.5))
                                    Image(systemName: profile.platform.iconName)
                                        .font(.system(size: 12))
                                    Text(profile.name)
                                        .font(AppFont.bodyMedium)
                                    if !profile.isConfigured {
                                        Text("未完善")
                                            .font(.system(size: 11))
                                            .foregroundStyle(.orange)
                                    } else if !compat.compatible {
                                        Text("不兼容")
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(isSelected && selectable ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.05))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(isSelected && selectable ? Color.accentColor : Color.clear, lineWidth: 1)
                                )
                                .foregroundStyle(isSelected && selectable ? Color.accentColor : (selectable ? Color.primary : Color.secondary))
                            }
                            .buttonStyle(.plain)
                            .disabled(!selectable)
                            .opacity(selectable ? 1.0 : 0.55)
                            .help(compat.reason ?? (profile.isConfigured ? "打包完成后自动上传至 \(profile.name)" : "请先在「分发与机器人」完善并保存配置"))
                        }
                    }

                    if store.distributionProfiles.isEmpty {
                        Text("尚未添加蒲公英、fir.im 或 TestFlight 渠道，点击右上角「管理配置」即可添加。")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.tertiary)
                    }
                }

                // 群机器人通知（支持多选）
                if !store.botConfigs.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 7) {
                        Text("群机器人通知（可多选）")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)

                        FlowLayout(spacing: 8) {
                            ForEach(store.botConfigs.filter(\.isEnabled)) { bot in
                                let selected = project.selectedBotIDs.contains(bot.id)
                                Button {
                                    store.updateProject(project.id) { proj in
                                        if selected {
                                            proj.selectedBotIDs.removeAll { $0 == bot.id }
                                        } else {
                                            proj.selectedBotIDs.append(bot.id)
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: selected ? "checkmark.square.fill" : "square")
                                            .font(.system(size: 12.5))
                                        Text(bot.name)
                                            .font(AppFont.bodyMedium)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(selected ? Color.green.opacity(0.15) : Color.primary.opacity(0.05))
                                    )
                                    .foregroundStyle(selected ? Color.green : Color.primary)
                                }
                                .buttonStyle(.plain)
                                .disabled(!bot.isConfigured)
                                .opacity(bot.isConfigured ? 1.0 : 0.55)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Changelog Card

    private var changelogCard: some View {
        SurfaceCard(padding: 16) {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label("更新说明 (Changelog)", systemImage: "text.bubble.fill")
                        .font(AppFont.bodySemibold)
                    Spacer()
                    if let commits = scan?.gitInfo.recentCommits, !commits.isEmpty {
                        Button {
                            store.changelogDraft = commits.prefix(5).joined(separator: "\n")
                            store.showToast("已从最近 5 条 Git 提交生成更新说明")
                        } label: {
                            Label("从 Git 生成", systemImage: "sparkles")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                ZStack(alignment: .topLeading) {
                    if store.changelogDraft.isEmpty {
                        Text("填写本次发版更新内容，或点击右上角从 Git 提交记录自动生成...")
                            .font(AppFont.secondary)
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 9)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $store.changelogDraft)
                        .font(AppFont.body)
                        .frame(minHeight: 68, maxHeight: 100)
                        .padding(5)
                        .scrollContentBackground(.hidden)
                }
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    // MARK: - Collapsible Advanced Options

    private var advancedOptionsCard: some View {
        SurfaceCard(padding: 14) {
            DisclosureGroup(isExpanded: $showAdvancedOptions) {
                VStack(alignment: .leading, spacing: 11) {
                    Divider().padding(.top, 6)

                    HStack {
                        Text("IPA 命名规范")
                            .font(AppFont.body)
                            .frame(width: 92, alignment: .leading)
                        Picker("", selection: Binding(
                            get: { project.namingRule },
                            set: { v in store.updateProject(project.id) { $0.namingRule = v } }
                        )) {
                            ForEach(IPANamingRule.allCases) { rule in
                                Text("\(rule.title) · \(rule.example)").tag(rule)
                            }
                        }
                        .labelsHidden()
                    }

                    if project.selectedPackagingType == .development {
                        Toggle("⚡ Dev 包极速封装（校验签名后直接封装 Payload）", isOn: Binding(
                            get: { project.fastPackForDev },
                            set: { v in store.updateProject(project.id) { $0.fastPackForDev = v } }
                        ))
                        .font(AppFont.body)
                    }

                    HStack(spacing: 16) {
                        Toggle("编译前 Clean", isOn: Binding(
                            get: { project.cleanBeforeBuild },
                            set: { v in store.updateProject(project.id) { $0.cleanBeforeBuild = v } }
                        ))
                        Toggle("自动自增 Build", isOn: Binding(
                            get: { project.autoIncrementBuild },
                            set: { v in store.updateProject(project.id) { $0.autoIncrementBuild = v } }
                        ))
                        if project.signingMode != .manual {
                            Toggle("自动更新签名", isOn: Binding(
                                get: { project.allowProvisioningUpdates },
                                set: { v in store.updateProject(project.id) { $0.allowProvisioningUpdates = v } }
                            ))
                        }
                    }
                    .font(AppFont.body)

                    HStack {
                        Text("额外编译参数")
                            .font(AppFont.body)
                            .frame(width: 92, alignment: .leading)
                        TextField("可选，如 -quiet", text: Binding(
                            get: { project.extraXcodebuildArgs },
                            set: { v in store.updateProject(project.id) { $0.extraXcodebuildArgs = v } }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(AppFont.monoSmall)
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 6) {
                        Text("打包前自定义脚本（Pre-Build Hook，可选）")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                        TextField("如：echo \"Building $IPA_BUILDER_VERSION\"", text: Binding(
                            get: { project.preBuildScript },
                            set: { v in store.updateProject(project.id) { $0.preBuildScript = v } }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(AppFont.monoSmall)

                        Text("打包后自定义脚本（Post-Build Hook，如自动上传 dSYM 到 Bugly / Sentry）")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                        TextField("可用变量：$IPA_BUILDER_IPA_PATH / $IPA_BUILDER_DSYM_PATH / $IPA_BUILDER_VERSION", text: Binding(
                            get: { project.postBuildScript },
                            set: { v in store.updateProject(project.id) { $0.postBuildScript = v } }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(AppFont.monoSmall)
                    }
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Text("高级打包选项（命名规范 / Clean / 自定义脚本钩子）")
                        .font(AppFont.bodyMedium)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Right Panel: Live Progress, Status & Action Header

    private var pipelineProgressCard: some View {
        let canLaunchBuild = scan != nil && readiness.canBuild && (currentTypeAvailability?.canPackage ?? false)

        return SurfaceCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("打包进度与状态")
                                .font(AppFont.pageTitle)
                            statusBadge
                            if store.isBuilding, let started = store.buildStartedAt {
                                TimelineView(.periodic(from: started, by: 1.0)) { context in
                                    let sec = max(0, Int(context.date.timeIntervalSince(started)))
                                    Text(String(format: "%02d:%02d", sec / 60, sec % 60))
                                        .font(AppFont.monoSmall)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        if let scan {
                            let previewName = project.namingRule.resolveFileName(
                                appName: scan.projectName,
                                version: scan.marketingVersion,
                                build: scan.buildNumber,
                                branch: scan.gitInfo.currentBranch,
                                packType: project.selectedPackagingType
                            )
                            Text("产物命名：\(previewName)  ·  存入软件沙盒产物库")
                                .font(AppFont.monoSmall)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    if store.isBuilding {
                        Button(role: .destructive) {
                            store.cancelActiveBuild()
                        } label: {
                            let labelText = store.activeBuildProjectID == project.id ? "中止打包" : "中止进行中的打包"
                            Label(labelText, systemImage: "stop.circle.fill")
                                .font(.system(size: 13.5, weight: .semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .controlSize(.large)
                    } else {
                        Button {
                            store.requestStartBuild(for: project.id)
                        } label: {
                            Label(canLaunchBuild ? "开始打包" : "暂不可打包", systemImage: canLaunchBuild ? "play.fill" : "exclamationmark.shield")
                                .font(.system(size: 13.5, weight: .semibold))
                                .padding(.horizontal, 8)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        // 不具备打包能力时严格禁用打包触发，杜绝盲目执行后失败
                        .disabled(!canLaunchBuild)
                        .help(canLaunchBuild ? "开始编译打包 (⌘B)" : (readiness.blockers.first?.detail ?? "请先解决左侧阻断项"))
                    }
                }

                if store.buildStatus != .idle {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(store.isBuilding ? store.currentStageSubtitle : statusSummaryLine)
                                .font(AppFont.bodyMedium)
                                .foregroundStyle(store.buildStatus == .failed ? .red : .primary)
                            Spacer()
                            Text("\(Int(store.buildProgress * 100))%")
                                .font(AppFont.monoSmall)
                                .foregroundStyle(progressTint)
                        }

                        ProgressView(value: store.buildProgress, total: 1.0)
                            .progressViewStyle(.linear)
                            .tint(progressTint)
                    }
                }

                HStack(spacing: 6) {
                    ForEach(BuildStage.allCases) { stage in
                        stagePill(stage: stage)
                    }
                }

                if store.buildStatus == .succeeded, let rec = store.latestBuildRecord, let ipaPath = rec.ipaPath {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 20))
                                .foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rec.ipaFileName)
                                    .font(AppFont.bodySemibold)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text("\(rec.formattedFileSize) · 耗时 \(rec.formattedDuration) · 已存入软件沙盒")
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }

                        FlowLayout(spacing: 7) {
                            if rec.packagingType != .testFlight {
                                Button {
                                    installTarget = DeviceInstallTarget(
                                        ipaPath: ipaPath,
                                        displayName: rec.ipaFileName,
                                        isAppStoreBuild: false
                                    )
                                } label: {
                                    Label("安装真机", systemImage: "iphone.and.arrow.forward")
                                        .font(AppFont.caption)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }

                            Button {
                                store.exportIPA(at: ipaPath)
                            } label: {
                                Label("导出 IPA", systemImage: "square.and.arrow.up")
                                    .font(AppFont.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            if let dsym = rec.dsymZipPath, FileManager.default.fileExists(atPath: dsym) {
                                Button {
                                    store.exportDSYM(at: dsym)
                                } label: {
                                    Label("导出 dSYM", systemImage: "doc.zipper")
                                        .font(AppFont.caption)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }

                            Button {
                                store.inspectIPA(at: ipaPath)
                            } label: {
                                Label("静态体检", systemImage: "magnifyingglass.circle")
                                    .font(AppFont.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: ipaPath)])
                            } label: {
                                Label("Finder", systemImage: "folder")
                                    .font(AppFont.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .padding(12)
                    .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                }

                if let err = store.latestBuildError, store.buildStatus == .failed {
                    let diagnosis = BuildErrorAdvisor.diagnose(errorText: err)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "xmark.octagon.fill")
                                .foregroundStyle(.red)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(diagnosis?.title ?? "关键报错诊断")
                                        .font(AppFont.bodySemibold)
                                        .foregroundStyle(.red)
                                    Spacer()
                                    Button {
                                        let report = """
                                        [IPA Builder 构建错误诊断]
                                        工程：\(project.displayTitle) (\(project.selectedScheme) / \(project.selectedConfiguration))
                                        打包类型：\(project.selectedPackagingType.title)
                                        诊断：\(diagnosis?.title ?? "构建失败")
                                        建议：\(diagnosis?.suggestion ?? "请排查下方原始报错")
                                        报错详情：
                                        \(err)
                                        """
                                        ClipboardHelper.copy(report)
                                        store.showToast("已复制错误诊断报告")
                                    } label: {
                                        Label("复制诊断", systemImage: "doc.on.doc")
                                            .font(AppFont.caption)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                                if let suggestion = diagnosis?.suggestion {
                                    Text("修复建议：\(suggestion)")
                                        .font(AppFont.secondary)
                                        .foregroundStyle(.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Text(err)
                                    .font(AppFont.monoSmall)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                    .padding(12)
                    .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }

    private var statusSummaryLine: String {
        switch store.buildStatus {
        case .succeeded: return "IPA 打包与分发流程已全部完成"
        case .failed: return "构建中断，请查看下方错误诊断与日志"
        case .cancelled: return "本次打包任务已被用户手动中止"
        default: return ""
        }
    }

    private var progressTint: Color {
        switch store.buildStatus {
        case .succeeded: return .green
        case .failed: return .red
        case .cancelled: return .orange
        default: return .accentColor
        }
    }

    private var statusBadge: some View {
        let color: Color = {
            switch store.buildStatus {
            case .idle: return .secondary
            case .running: return .blue
            case .succeeded: return .green
            case .failed: return .red
            case .cancelled: return .orange
            }
        }()
        return StatusPill(text: store.buildStatus.title, tint: color)
    }

    private func stagePill(stage: BuildStage) -> some View {
        let state: Int = {
            if store.buildStatus == .idle { return 0 }
            if store.buildStatus == .succeeded { return 2 }
            if stage.rawValue < store.currentBuildStage.rawValue { return 2 }
            if stage == store.currentBuildStage {
                return store.buildStatus == .failed ? 3 : 1
            }
            return 0
        }()

        let tint: Color = {
            switch state {
            case 1: return .accentColor
            case 2: return .green
            case 3: return .red
            default: return .secondary
            }
        }()

        return VStack(spacing: 5) {
            HStack(spacing: 4) {
                if state == 1 {
                    ProgressView().controlSize(.mini)
                } else if state == 2 {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(.green)
                } else if state == 3 {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(.red)
                } else {
                    Image(systemName: stage.iconName).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Text(stage.title)
                    .font(.system(size: 12, weight: state == 1 ? .semibold : .medium))
                    .lineLimit(1)
            }
            RoundedRectangle(cornerRadius: 2)
                .fill(state == 0 ? Color.primary.opacity(0.08) : tint)
                .frame(height: 3)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(state == 1 ? tint.opacity(0.11) : Color.primary.opacity(0.03))
        )
    }

    // MARK: - Live Terminal Log Console

    private var logConsoleCard: some View {
        SurfaceCard(padding: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Label("构建日志", systemImage: "terminal.fill")
                        .font(AppFont.bodySemibold)
                        .fixedSize()
                    Text("\(filteredLogs.count) 行")
                        .font(AppFont.monoSmall)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    Spacer(minLength: 4)

                    TextField("搜索日志...", text: $logSearchQuery)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .frame(minWidth: 105, maxWidth: 145)

                    Toggle("仅异常", isOn: $logFilterOnlyIssues)
                        .toggleStyle(.checkbox)
                        .font(AppFont.captionRegular)
                        .fixedSize()

                    Toggle("自动滚底", isOn: $logAutoScroll)
                        .toggleStyle(.checkbox)
                        .font(AppFont.captionRegular)
                        .fixedSize()

                    Button {
                        ClipboardHelper.copy(store.liveLogs.map(\.text).joined(separator: "\n"))
                        store.showToast("已复制完整构建日志")
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .help("复制日志")

                    Button {
                        let name = "\(project.selectedScheme.isEmpty ? "IPABuilder" : project.selectedScheme)_build.log"
                        store.exportBuildLogs(defaultName: name, content: store.liveLogs.map(\.text).joined(separator: "\n"))
                    } label: {
                        Image(systemName: "square.and.arrow.down")
                    }
                    .buttonStyle(.borderless)
                    .disabled(store.liveLogs.isEmpty)
                    .help("导出构建日志为文件")

                    Button {
                        store.liveLogs.removeAll()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .help("清空日志")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                Divider()

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            if filteredLogs.isEmpty {
                                VStack(spacing: 8) {
                                    Image(systemName: "terminal")
                                        .font(.system(size: 26))
                                        .foregroundStyle(.tertiary)
                                    Text("点击「开始打包」后，此处将实时输出 xcodebuild 编译、签名封装、上传分发与群推送日志")
                                        .font(AppFont.secondary)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 64)
                            } else {
                                ForEach(filteredLogs) { line in
                                    Text(line.text)
                                        .font(AppFont.monoSmall)
                                        .foregroundStyle(colorForLog(line.level))
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .id(line.id)
                                }
                            }
                        }
                        .padding(12)
                    }
                    .background(Color(nsColor: .textBackgroundColor).opacity(0.65))
                    .onChange(of: store.liveLogs.count) { _, _ in
                        guard logAutoScroll, let lastID = filteredLogs.last?.id else { return }
                        proxy.scrollTo(lastID, anchor: .bottom)
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: - Pre-Flight Readiness Blocker Sheet

    private var readinessBlockerSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 3) {
                    Text("当前配置暂不具备打包能力")
                        .font(AppFont.pageTitle)
                    Text("请先解决以下阻断项，确保打包流程可靠执行。")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(readiness.blockers) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Image(systemName: "xmark.octagon.fill")
                                    .foregroundStyle(.red)
                                Text(item.title)
                                    .font(AppFont.bodySemibold)
                                Spacer()
                                if let action = item.quickAction {
                                    Button(quickActionTitle(action)) {
                                        store.performQuickAction(action, for: project.id)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                }
                            }
                            Text(item.detail)
                                .font(AppFont.secondary)
                                .foregroundStyle(.secondary)
                            if let suggestion = item.suggestion {
                                Text("建议方案：\(suggestion)")
                                    .font(AppFont.caption)
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(12)
                        .background(Color.red.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
            .frame(maxHeight: 300)

            Divider()

            HStack {
                Button {
                    store.importProvisioningProfile(for: project.id)
                    store.showReadinessBlockerSheet = false
                } label: {
                    Label("导入 .mobileprovision", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.bordered)

                Spacer()

                Button("我知道了") {
                    store.showReadinessBlockerSheet = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 540)
    }

    private var filteredLogs: [BuildLogLine] {
        store.liveLogs.filter { line in
            if logFilterOnlyIssues && line.level != .warning && line.level != .error {
                return false
            }
            if !logSearchQuery.isEmpty && !line.text.localizedCaseInsensitiveContains(logSearchQuery) {
                return false
            }
            return true
        }
    }

    private func colorForLog(_ level: BuildLogLevel) -> Color {
        switch level {
        case .info: return .primary.opacity(0.88)
        case .command: return .accentColor
        case .success: return .green
        case .warning: return .orange
        case .error: return .red
        }
    }

    private func quickActionTitle(_ action: ReadinessQuickAction) -> String {
        switch action {
        case .podInstall: return "一键 pod install"
        case .flutterPubGet: return "运行 flutter pub get"
        case .nodeInstall: return "安装 JS 依赖"
        case .switchToManualSigning: return "切换手动签名"
        case .switchToSupportedPackagingType: return "切回可用类型"
        case .importProvisioningProfile: return "导入描述文件"
        case .rescan: return "重新扫描"
        }
    }
}
