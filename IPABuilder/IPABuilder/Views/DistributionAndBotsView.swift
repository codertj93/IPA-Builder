import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct DistributionAndBotsView: View {
    @Bindable var store: AppStore
    let project: IOSProjectRecord?

    @State private var selectedSection: Int = 0
    @State private var selectedDistributionID: UUID?
    @State private var selectedBotID: UUID?

    // 草稿编辑状态：提供明确的「保存配置 / 还原修改 / 删除配置」闭环体验
    @State private var draftDistribution: DistributionProfile?
    @State private var draftBot: BotConfig?
    @State private var testingBotID: UUID?

    // 删除二次确认弹窗
    @State private var pendingDeleteDistribution: DistributionProfile?
    @State private var pendingDeleteBot: BotConfig?

    var body: some View {
        VStack(spacing: 0) {
            // Sub-navigation Header
            HStack {
                Picker("", selection: $selectedSection) {
                    Text("分发渠道配置 (\(store.distributionProfiles.count))").tag(0)
                    Text("办公群机器人 (\(store.botConfigs.count))").tag(1)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()

                Spacer()

                if selectedSection == 0 {
                    Menu {
                        ForEach(DistributionPlatform.allCases) { platform in
                            Button {
                                let created = store.addDistributionProfile(platform: platform)
                                selectedDistributionID = created.id
                                draftDistribution = created
                            } label: {
                                Label(platform.title, systemImage: platform.iconName)
                            }
                        }
                    } label: {
                        Label("新增分发渠道", systemImage: "plus")
                    }
                    .menuStyle(.borderedButton)
                } else {
                    Menu {
                        ForEach(BotPlatform.allCases) { platform in
                            Button {
                                let created = store.addBotConfig(platform: platform)
                                selectedBotID = created.id
                                draftBot = created
                            } label: {
                                Label(platform.title, systemImage: platform.iconName)
                            }
                        }
                    } label: {
                        Label("新增群机器人", systemImage: "plus")
                    }
                    .menuStyle(.borderedButton)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 13)

            Divider()

            if selectedSection == 0 {
                distributionSplitView
            } else {
                botsSplitView
            }
        }
        .onAppear {
            if let focusID = store.pendingDistributionFocusID {
                selectedSection = 0
                selectedDistributionID = focusID
                store.pendingDistributionFocusID = nil
            } else if selectedDistributionID == nil {
                selectedDistributionID = store.distributionProfiles.first?.id
            }
            if selectedBotID == nil {
                selectedBotID = store.botConfigs.first?.id
            }
            syncDraftDistribution()
            syncDraftBot()
        }
        .onChange(of: store.pendingDistributionFocusID) { _, newFocus in
            if let focusID = newFocus {
                selectedSection = 0
                selectedDistributionID = focusID
                store.pendingDistributionFocusID = nil
                syncDraftDistribution()
            }
        }
        .onChange(of: selectedDistributionID) { _, _ in
            syncDraftDistribution()
        }
        .onChange(of: selectedBotID) { _, _ in
            syncDraftBot()
        }
        .confirmationDialog(
            "确认删除分发渠道？",
            isPresented: Binding(
                get: { pendingDeleteDistribution != nil },
                set: { if !$0 { pendingDeleteDistribution = nil } }
            ),
            presenting: pendingDeleteDistribution
        ) { target in
            Button("确认删除「\(target.name)」", role: .destructive) {
                store.deleteDistributionProfile(id: target.id)
                pendingDeleteDistribution = nil
                selectedDistributionID = store.distributionProfiles.first?.id
                syncDraftDistribution()
                store.showToast("已删除分发渠道「\(target.name)」")
            }
            Button("取消", role: .cancel) {
                pendingDeleteDistribution = nil
            }
        } message: { target in
            Text("删除后，已关联「\(target.name)」的工程将自动切回「仅本地导出」。")
        }
        .confirmationDialog(
            "确认删除群机器人？",
            isPresented: Binding(
                get: { pendingDeleteBot != nil },
                set: { if !$0 { pendingDeleteBot = nil } }
            ),
            presenting: pendingDeleteBot
        ) { target in
            Button("确认删除「\(target.name)」", role: .destructive) {
                store.deleteBotConfig(id: target.id)
                pendingDeleteBot = nil
                selectedBotID = store.botConfigs.first?.id
                syncDraftBot()
                store.showToast("已删除群机器人「\(target.name)」")
            }
            Button("取消", role: .cancel) {
                pendingDeleteBot = nil
            }
        } message: { target in
            Text("删除后「\(target.name)」将不再接收打包通知。")
        }
    }

    private func syncDraftDistribution() {
        if let id = selectedDistributionID,
           let saved = store.distributionProfiles.first(where: { $0.id == id }) {
            draftDistribution = saved
        } else {
            draftDistribution = nil
        }
    }

    private func syncDraftBot() {
        if let id = selectedBotID,
           let saved = store.botConfigs.first(where: { $0.id == id }) {
            draftBot = saved
        } else {
            draftBot = nil
        }
    }

    // MARK: - Distribution Channels

    private var distributionSplitView: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                if store.distributionProfiles.isEmpty {
                    VStack(spacing: 12) {
                        Spacer()
                        Image(systemName: "icloud.and.arrow.up")
                            .font(.system(size: 34))
                            .foregroundStyle(.secondary)
                        Text("尚未配置分发渠道")
                            .font(AppFont.sectionTitle)
                        Text("支持蒲公英、fir.im、TestFlight 与自定义企业分发服务器")
                            .font(AppFont.secondary)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 18)
                        HStack(spacing: 8) {
                            Button("添加蒲公英") {
                                let created = store.addDistributionProfile(platform: .pgyer)
                                selectedDistributionID = created.id
                                draftDistribution = created
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            Button("添加 TestFlight") {
                                let created = store.addDistributionProfile(platform: .testFlight)
                                selectedDistributionID = created.id
                                draftDistribution = created
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(selection: $selectedDistributionID) {
                        ForEach(store.distributionProfiles) { item in
                            HStack(spacing: 10) {
                                Image(systemName: item.platform.iconName)
                                    .font(.system(size: 15))
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                        .font(AppFont.bodyMedium)
                                        .lineLimit(1)
                                    Text(item.platform.title)
                                        .font(AppFont.captionRegular)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Circle()
                                    .fill(item.isConfigured && item.isEnabled ? Color.green : Color.orange)
                                    .frame(width: 7.5, height: 7.5)
                            }
                            .padding(.vertical, 5)
                            .tag(item.id)
                            .contextMenu {
                                Button("删除配置", role: .destructive) {
                                    pendingDeleteDistribution = item
                                }
                            }
                        }
                    }
                    .listStyle(.inset)
                }
            }
            .frame(width: 256)
            .frame(maxHeight: .infinity)

            Divider()

            if let draft = draftDistribution,
               let saved = store.distributionProfiles.first(where: { $0.id == draft.id }) {
                ScrollView {
                    distributionEditor(saved: saved)
                        .padding(22)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 34))
                        .foregroundStyle(.tertiary)
                    Text("请在左侧选择或新建一个分发渠道")
                        .font(AppFont.body)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func distributionEditor(saved: DistributionProfile) -> some View {
        let strBinding: (WritableKeyPath<DistributionProfile, String>) -> Binding<String> = { keyPath in
            Binding(
                get: { draftDistribution?[keyPath: keyPath] ?? "" },
                set: { draftDistribution?[keyPath: keyPath] = $0 }
            )
        }
        let hasUnsavedChanges = draftDistribution != saved
        let current = draftDistribution ?? saved

        return SurfaceCard(padding: 20) {
            VStack(alignment: .leading, spacing: 16) {
                SectionHeaderRow(
                    title: current.platform.title,
                    subtitle: current.platform.description,
                    icon: current.platform.iconName
                ) {
                    Toggle("启用", isOn: Binding(
                        get: { draftDistribution?.isEnabled ?? true },
                        set: { draftDistribution?.isEnabled = $0 }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .fixedSize()
                }

                HStack(spacing: 8) {
                    let compatLabel = current.platform == .testFlight
                        ? "仅适用于 TestFlight / App Store 打包"
                        : "适用于 Development / Ad-Hoc / Enterprise 打包"
                    StatusPill(text: compatLabel, icon: "shippingbox", tint: .accentColor)
                    if let warn = current.configurationWarning {
                        StatusPill(text: warn, icon: "exclamationmark.triangle.fill", tint: .orange)
                    } else {
                        StatusPill(text: "配置已就绪", icon: "checkmark.circle.fill", tint: .green)
                    }
                    Spacer()
                }

                Divider()

                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 13) {
                    GridRow {
                        Text("配置名称").frame(width: 124, alignment: .leading)
                        TextField("例如：蒲公英内测通道", text: strBinding(\.name))
                            .textFieldStyle(.roundedBorder)
                    }

                    switch current.platform {
                    case .pgyer:
                        GridRow {
                            Text("API Key")
                            SecureField("输入蒲公英 _api_key", text: strBinding(\.pgyerAPIKey))
                                .textFieldStyle(.roundedBorder)
                        }
                        GridRow {
                            Text("安装方式")
                            Picker("", selection: Binding(
                                get: { draftDistribution?.pgyerInstallType ?? .publicInstall },
                                set: { draftDistribution?.pgyerInstallType = $0 }
                            )) {
                                ForEach(PgyerInstallType.allCases) { t in
                                    Text(t.title).tag(t)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                        }
                        if current.pgyerInstallType == .passwordInstall {
                            GridRow {
                                Text("安装密码")
                                SecureField("输入安装密码", text: strBinding(\.pgyerPassword))
                                    .textFieldStyle(.roundedBorder)
                            }
                        }

                    case .firIm:
                        GridRow {
                            Text("API Token")
                            SecureField("输入 fir.im API Token", text: strBinding(\.firAPIToken))
                                .textFieldStyle(.roundedBorder)
                        }

                    case .testFlight:
                        GridRow {
                            Text("Key ID")
                            TextField("例如：ABC1234567", text: strBinding(\.ascKeyID))
                                .textFieldStyle(.roundedBorder)
                                .font(AppFont.mono)
                        }
                        GridRow {
                            Text("Issuer ID")
                            TextField("UUID 格式，如 00000000-0000-0000-0000-000000000000", text: strBinding(\.ascIssuerID))
                                .textFieldStyle(.roundedBorder)
                                .font(AppFont.mono)
                        }
                        GridRow {
                            Text(".p8 密钥文件")
                            HStack {
                                TextField("选择 AuthKey_XXXXXX.p8 文件路径", text: strBinding(\.ascP8FilePath))
                                    .textFieldStyle(.roundedBorder)
                                    .font(AppFont.monoSmall)
                                Button("选择文件") {
                                    let panel = NSOpenPanel()
                                    panel.canChooseFiles = true
                                    panel.canChooseDirectories = false
                                    panel.allowedContentTypes = [.item]
                                    if panel.runModal() == .OK, let url = panel.url {
                                        applyP8PathToDraft(url.path)
                                    }
                                }
                            }
                        }

                    case .customHTTP:
                        GridRow {
                            Text("上传接口 URL")
                            TextField("https://ota.example.com/api/upload", text: strBinding(\.customUploadURL))
                                .textFieldStyle(.roundedBorder)
                        }
                        GridRow {
                            Text("文件表单字段名")
                            TextField("file", text: strBinding(\.customFileFieldName))
                                .textFieldStyle(.roundedBorder)
                        }
                        GridRow {
                            Text("鉴权 Header 名")
                            TextField("Authorization", text: strBinding(\.customAuthHeaderName))
                                .textFieldStyle(.roundedBorder)
                        }
                        GridRow {
                            Text("鉴权 Header 值")
                            SecureField("Bearer xxxxxx", text: strBinding(\.customAuthHeaderValue))
                                .textFieldStyle(.roundedBorder)
                        }
                        GridRow {
                            Text("响应链接字段路径")
                            TextField("例如：data.downloadUrl", text: strBinding(\.customDownloadURLJSONKey))
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                }
                .font(AppFont.body)

                if current.platform == .testFlight,
                   let discovered = project?.lastScan?.discoveredP8Paths,
                   !discovered.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 7) {
                        Text("在当前工程中自动发现了 .p8 密钥，点击快速填充（填充后请点击下方「保存配置」）：")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.secondary)
                        ForEach(discovered, id: \.self) { p8 in
                            Button {
                                applyP8PathToDraft(p8)
                            } label: {
                                Label(URL(fileURLWithPath: p8).lastPathComponent, systemImage: "key.fill")
                                    .font(AppFont.monoSmall)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }

                Divider()

                // 明确的保存 / 还原 / 删除操作底栏
                HStack(spacing: 10) {
                    if hasUnsavedChanges {
                        StatusPill(text: "有未保存的修改", icon: "pencil.circle.fill", tint: .orange)
                    } else if current.isConfigured {
                        StatusPill(text: "配置已保存", icon: "checkmark.circle.fill", tint: .green)
                    } else {
                        StatusPill(text: "待完善必填参数", icon: "exclamationmark.circle", tint: .orange)
                    }

                    Spacer()

                    Button(role: .destructive) {
                        pendingDeleteDistribution = saved
                    } label: {
                        Label("删除配置", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)

                    if hasUnsavedChanges {
                        Button("还原修改") {
                            draftDistribution = saved
                        }
                        .buttonStyle(.bordered)
                    }

                    Button {
                        saveDraftDistribution()
                    } label: {
                        Label("保存配置", systemImage: "checkmark.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!hasUnsavedChanges && saved.isConfigured)
                }
            }
        }
    }

    private func applyP8PathToDraft(_ path: String) {
        draftDistribution?.ascP8FilePath = path
        let fileName = URL(fileURLWithPath: path).lastPathComponent
        if let regex = try? NSRegularExpression(pattern: #"AuthKey_([A-Za-z0-9]+)\.p8"#, options: .caseInsensitive),
           let match = regex.firstMatch(in: fileName, range: NSRange(fileName.startIndex..., in: fileName)),
           let r1 = Range(match.range(at: 1), in: fileName) {
            draftDistribution?.ascKeyID = String(fileName[r1])
        }
        store.showToast("已填充 .p8 路径与 Key ID，请点击「保存配置」生效")
    }

    private func saveDraftDistribution() {
        guard var draft = draftDistribution else { return }
        let trimmedName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            store.showToast("请填写分发渠道名称", isError: true)
            return
        }
        draft.name = trimmedName
        if let warning = draft.configurationWarning {
            store.showToast("无法保存：\(warning)", isError: true)
            return
        }
        store.updateDistributionProfile(draft)
        draftDistribution = draft
        store.showToast("已保存分发渠道「\(draft.name)」")
    }

    // MARK: - Office Group Bots

    private var botsSplitView: some View {
        VStack(spacing: 0) {
            if !store.hasAnyConfiguredDistribution {
                HStack(spacing: 10) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.orange)
                    Text("群机器人推送的是分发平台生成的「iOS 在线安装链接卡片」（iOS 无法通过聊天文件直接安装 .ipa）。请先配置并启用至少一个分发渠道（如蒲公英 / fir.im / TestFlight），打包时才可联动群推送。")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("先去配置分发渠道 →") {
                        selectedSection = 0
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .fixedSize()
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(Color.orange.opacity(0.09))

                Divider()
            }

            HStack(spacing: 0) {
            VStack(spacing: 0) {
                if store.botConfigs.isEmpty {
                    VStack(spacing: 12) {
                        Spacer()
                        Image(systemName: "bell.and.waves.left.and.right")
                            .font(.system(size: 34))
                            .foregroundStyle(.secondary)
                        Text("尚未配置群机器人")
                            .font(AppFont.sectionTitle)
                        Text("打包与上传完成后，自动向研发/测试群推送带下载按钮的富文本卡片")
                            .font(AppFont.secondary)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 18)
                        HStack(spacing: 8) {
                            Button("添加飞书机器人") {
                                let created = store.addBotConfig(platform: .feishu)
                                selectedBotID = created.id
                                draftBot = created
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            Button("添加钉钉机器人") {
                                let created = store.addBotConfig(platform: .dingTalk)
                                selectedBotID = created.id
                                draftBot = created
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(selection: $selectedBotID) {
                        ForEach(store.botConfigs) { bot in
                            HStack(spacing: 10) {
                                Image(systemName: bot.platform.iconName)
                                    .font(.system(size: 15))
                                    .foregroundStyle(.green)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(bot.name)
                                        .font(AppFont.bodyMedium)
                                        .lineLimit(1)
                                    Text(bot.platform.title)
                                        .font(AppFont.captionRegular)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Circle()
                                    .fill(bot.isConfigured && bot.isEnabled ? Color.green : Color.orange)
                                    .frame(width: 7.5, height: 7.5)
                            }
                            .padding(.vertical, 5)
                            .tag(bot.id)
                            .contextMenu {
                                Button("删除配置", role: .destructive) {
                                    pendingDeleteBot = bot
                                }
                            }
                        }
                    }
                    .listStyle(.inset)
                }
            }
            .frame(width: 256)
            .frame(maxHeight: .infinity)

            Divider()

            if let draft = draftBot,
               let saved = store.botConfigs.first(where: { $0.id == draft.id }) {
                ScrollView {
                    botEditor(saved: saved)
                        .padding(22)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "bubble.left.and.exclamationmark.bubble.right")
                        .font(.system(size: 34))
                        .foregroundStyle(.tertiary)
                    Text("请在左侧选择或新建一个办公群机器人")
                        .font(AppFont.body)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        }
    }

    private func botEditor(saved: BotConfig) -> some View {
        let strBinding: (WritableKeyPath<BotConfig, String>) -> Binding<String> = { keyPath in
            Binding(
                get: { draftBot?[keyPath: keyPath] ?? "" },
                set: { draftBot?[keyPath: keyPath] = $0 }
            )
        }
        let hasUnsavedChanges = draftBot != saved
        let current = draftBot ?? saved
        let templateVars = ["{appName}", "{version}", "{build}", "{branch}", "{packType}", "{configuration}", "{ipaSize}", "{duration}", "{changelog}", "{downloadUrl}"]

        return SurfaceCard(padding: 20) {
            VStack(alignment: .leading, spacing: 16) {
                SectionHeaderRow(
                    title: current.platform.title,
                    subtitle: "上传至分发平台后，自动向群内推送带 iOS 在线安装链接的富文本卡片",
                    icon: current.platform.iconName
                ) {
                    HStack(spacing: 10) {
                        Toggle("启用", isOn: Binding(
                            get: { draftBot?.isEnabled ?? true },
                            set: { draftBot?.isEnabled = $0 }
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.small)

                        Button {
                            testingBotID = current.id
                            Task {
                                _ = await store.sendTestBot(current)
                                testingBotID = nil
                            }
                        } label: {
                            if testingBotID == current.id {
                                ProgressView().controlSize(.mini)
                            } else {
                                Label("测试推送", systemImage: "paperplane.fill")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!current.isConfigured || testingBotID == current.id)
                    }
                    .fixedSize()
                }

                Divider()

                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 13) {
                    GridRow {
                        Text("机器人名称").frame(width: 118, alignment: .leading)
                        TextField("例如：iOS 测试群飞书机器人", text: strBinding(\.name))
                            .textFieldStyle(.roundedBorder)
                    }
                    GridRow {
                        Text("Webhook URL")
                        TextField(current.platform.webhookPlaceholder, text: strBinding(\.webhookURL))
                            .textFieldStyle(.roundedBorder)
                            .font(AppFont.mono)
                    }
                    if current.platform.supportsSigningSecret {
                        GridRow {
                            Text("加签密钥 Secret")
                            SecureField("可选：若机器人开启了「签名校验」请填写 Secret", text: strBinding(\.signingSecret))
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                    GridRow {
                        Text("提醒设置")
                        HStack(spacing: 16) {
                            Toggle("@所有人", isOn: Binding(
                                get: { draftBot?.mentionAll ?? false },
                                set: { draftBot?.mentionAll = $0 }
                            ))
                            if current.platform == .dingTalk {
                                TextField("指定 @手机号（逗号分隔）", text: strBinding(\.mentionMobiles))
                                    .textFieldStyle(.roundedBorder)
                            }
                        }
                    }
                }
                .font(AppFont.body)

                Divider()

                VStack(alignment: .leading, spacing: 9) {
                    Text("消息标题模板")
                        .font(AppFont.bodySemibold)
                    TextField("标题模板", text: strBinding(\.customTitleTemplate))
                        .textFieldStyle(.roundedBorder)

                    Text("消息正文模板（支持 Markdown 与变量替换）")
                        .font(AppFont.bodySemibold)
                        .padding(.top, 4)

                    TextEditor(text: strBinding(\.customBodyTemplate))
                        .font(AppFont.monoSmall)
                        .frame(minHeight: 120)
                        .padding(6)
                        .scrollContentBackground(.hidden)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))

                    Text("点击变量快速追加到正文模板：")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)

                    FlowChipWrap(items: templateVars) { variable in
                        Button {
                            draftBot?.customBodyTemplate += " \(variable)"
                        } label: {
                            Text(variable)
                                .font(AppFont.monoSmall)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                                .foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(.plain)
                    }
                }

                Divider()

                // 明确的保存 / 还原 / 删除操作底栏
                HStack(spacing: 10) {
                    if hasUnsavedChanges {
                        StatusPill(text: "有未保存的修改", icon: "pencil.circle.fill", tint: .orange)
                    } else if current.isConfigured {
                        StatusPill(text: "配置已保存", icon: "checkmark.circle.fill", tint: .green)
                    } else {
                        StatusPill(text: "请填写有效的 Webhook URL", icon: "exclamationmark.circle", tint: .orange)
                    }

                    Spacer()

                    Button(role: .destructive) {
                        pendingDeleteBot = saved
                    } label: {
                        Label("删除配置", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)

                    if hasUnsavedChanges {
                        Button("还原修改") {
                            draftBot = saved
                        }
                        .buttonStyle(.bordered)
                    }

                    Button {
                        saveDraftBot()
                    } label: {
                        Label("保存配置", systemImage: "checkmark.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!hasUnsavedChanges && saved.isConfigured)
                }
            }
        }
    }

    private func saveDraftBot() {
        guard var draft = draftBot else { return }
        let trimmedName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            store.showToast("请填写群机器人名称", isError: true)
            return
        }
        draft.name = trimmedName
        if !draft.isConfigured {
            store.showToast("请填写合法的 Webhook URL 后再保存", isError: true)
            return
        }
        store.updateBotConfig(draft)
        draftBot = draft
        store.showToast("已保存群机器人「\(draft.name)」")
    }
}
