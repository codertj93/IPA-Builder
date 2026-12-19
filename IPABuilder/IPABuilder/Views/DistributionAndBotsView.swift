import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct DistributionAndBotsView: View {
    @Bindable var store: AppStore
    let project: IOSProjectRecord?

    @State private var selectedSection: Int

    init(store: AppStore, project: IOSProjectRecord?, initialSection: Int = 0) {
        self.store = store
        self.project = project
        _selectedSection = State(initialValue: initialSection)
    }
    @State private var selectedDistributionID: UUID?
    @State private var selectedBotID: UUID?
    @State private var selectedEmailID: UUID?
    @State private var selectedDSYMID: UUID?

    // 草稿编辑状态：提供明确的「保存配置 / 还原修改 / 删除配置」闭环体验
    @State private var draftDistribution: DistributionProfile?
    @State private var draftBot: BotConfig?
    @State private var draftEmail: EmailNotificationConfig?
    @State private var draftDSYM: DSYMUploadConfig?
    @State private var testingBotID: UUID?
    @State private var testingEmailID: UUID?

    // 删除二次确认弹窗
    @State private var pendingDeleteDistribution: DistributionProfile?
    @State private var pendingDeleteBot: BotConfig?
    @State private var pendingDeleteEmail: EmailNotificationConfig?
    @State private var pendingDeleteDSYM: DSYMUploadConfig?

    var body: some View {
        VStack(spacing: 0) {
            // Sub-navigation Header
            HStack {
                Picker("", selection: $selectedSection) {
                    Text("分发渠道 (\(store.distributionProfiles.count))").tag(0)
                    Text("办公群机器人 (\(store.botConfigs.count))").tag(1)
                    Text("邮件通知 (\(store.emailConfigs.count))").tag(2)
                    Text("符号表上传 (\(store.dsymUploadConfigs.count))").tag(3)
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
                } else if selectedSection == 1 {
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
                } else if selectedSection == 2 {
                    Menu {
                        ForEach(EmailProviderPreset.allCases) { preset in
                            Button {
                                let created = store.addEmailConfig(provider: preset)
                                selectedEmailID = created.id
                                draftEmail = created
                            } label: {
                                Label(preset.title, systemImage: "envelope.fill")
                            }
                        }
                    } label: {
                        Label("新增邮件通知", systemImage: "plus")
                    }
                    .menuStyle(.borderedButton)
                } else {
                    let scannedProjects = store.projects.filter { !($0.lastScan?.bundleIdentifier.isEmpty ?? true) }
                    Menu {
                        ForEach(DSYMUploadPlatform.allCases) { platform in
                            let supportsGlobal = (platform == .firebase || platform == .customHTTP)
                            if scannedProjects.count > 1 || supportsGlobal {
                                Menu(platform.title) {
                                    if supportsGlobal {
                                        let existingGlobal = store.existingDSYMUploadConfig(platform: platform, projectID: nil, bundleID: "")
                                        let labelText = ""
                                            + (platform == .firebase ? "全部工程（随当前工程自动探测）" : "全部工程通用")
                                            + (existingGlobal != nil ? " · 已配置" : "")
                                        Button(labelText) {
                                            let target = store.addDSYMUploadConfig(platform: platform, forceGlobalScope: true)
                                            selectedDSYMID = target.id
                                            draftDSYM = target
                                        }
                                        if !scannedProjects.isEmpty {
                                            Divider()
                                        }
                                    }
                                    ForEach(scannedProjects) { proj in
                                        let bid = proj.lastScan?.bundleIdentifier ?? ""
                                        let existing = store.existingDSYMUploadConfig(platform: platform, projectID: proj.id, bundleID: bid)
                                        Button("\(proj.displayTitle) (\(bid))\(existing != nil ? " · 已配置" : "")") {
                                            let target = store.addDSYMUploadConfig(
                                                platform: platform,
                                                projectID: proj.id,
                                                boundBundleID: bid,
                                                appDisplayName: proj.displayTitle
                                            )
                                            selectedDSYMID = target.id
                                            draftDSYM = target
                                        }
                                    }
                                    if scannedProjects.isEmpty && !supportsGlobal {
                                        Button("导入 iOS 工程…") {
                                            store.presentAddProjectPanel()
                                        }
                                    }
                                }
                            } else if let onlyProj = scannedProjects.first {
                                let bid = onlyProj.lastScan?.bundleIdentifier ?? ""
                                let existing = store.existingDSYMUploadConfig(platform: platform, projectID: onlyProj.id, bundleID: bid)
                                Button {
                                    let target = store.addDSYMUploadConfig(
                                        platform: platform,
                                        projectID: onlyProj.id,
                                        boundBundleID: bid,
                                        appDisplayName: onlyProj.displayTitle
                                    )
                                    selectedDSYMID = target.id
                                    draftDSYM = target
                                } label: {
                                    Label(
                                        existing != nil ? "\(platform.title)（\(onlyProj.displayTitle) 已配置）" : "\(platform.title) · \(onlyProj.displayTitle)",
                                        systemImage: existing != nil ? "checkmark.circle.fill" : "cpu.fill"
                                    )
                                }
                            } else {
                                Button {
                                    store.showToast("请先导入至少一个 iOS 工程，再为其配置 \(platform.title)", isError: true)
                                    store.presentAddProjectPanel()
                                } label: {
                                    Label("\(platform.title)（请先导入工程）", systemImage: "folder.badge.plus")
                                }
                            }
                        }
                    } label: {
                        Label("新增符号表平台", systemImage: "plus")
                    }
                    .menuStyle(.borderedButton)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 13)

            Divider()

            if selectedSection == 0 {
                distributionSplitView
            } else if selectedSection == 1 {
                botsSplitView
            } else if selectedSection == 2 {
                emailsSplitView
            } else {
                dsymUploadsSplitView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        .onAppear {
            if let focusDSYM = store.pendingDSYMFocusID {
                selectedSection = 3
                selectedDSYMID = focusDSYM
                store.pendingDSYMFocusID = nil
            } else if let focusID = store.pendingDistributionFocusID {
                selectedSection = 0
                selectedDistributionID = focusID
                store.pendingDistributionFocusID = nil
            } else if let targetSec = store.pendingDistributeSection {
                selectedSection = targetSec
                store.pendingDistributeSection = nil
            } else if selectedDistributionID == nil {
                selectedDistributionID = store.distributionProfiles.first?.id
            }
            if selectedBotID == nil {
                selectedBotID = store.botConfigs.first?.id
            }
            if selectedEmailID == nil {
                selectedEmailID = store.emailConfigs.first?.id
            }
            if selectedDSYMID == nil {
                selectedDSYMID = store.dsymUploadConfigs.first?.id
            }
            syncDraftDistribution()
            syncDraftBot()
            syncDraftEmail()
            syncDraftDSYM()
        }
        .onChange(of: store.pendingDistributionFocusID) { _, newFocus in
            if let focusID = newFocus {
                selectedSection = 0
                selectedDistributionID = focusID
                store.pendingDistributionFocusID = nil
                syncDraftDistribution()
            }
        }
        .onChange(of: store.pendingDSYMFocusID) { _, newFocus in
            if let focusID = newFocus {
                selectedSection = 3
                selectedDSYMID = focusID
                store.pendingDSYMFocusID = nil
                syncDraftDSYM()
            }
        }
        .onChange(of: store.pendingDistributeSection) { _, newSec in
            if let targetSec = newSec {
                selectedSection = targetSec
                store.pendingDistributeSection = nil
            }
        }
        .onChange(of: selectedDistributionID) { oldID, _ in
            autoSavePendingDistributionIfValid(previousID: oldID)
            syncDraftDistribution()
        }
        .onChange(of: selectedBotID) { oldID, _ in
            autoSavePendingBotIfValid(previousID: oldID)
            syncDraftBot()
        }
        .onChange(of: selectedEmailID) { oldID, _ in
            autoSavePendingEmailIfValid(previousID: oldID)
            syncDraftEmail()
        }
        .onChange(of: selectedDSYMID) { oldID, _ in
            autoSavePendingDSYMIfValid(previousID: oldID)
            syncDraftDSYM()
        }
        .onChange(of: selectedSection) { oldSec, newSec in
            if oldSec == 0 {
                autoSavePendingDistributionIfValid(previousID: selectedDistributionID)
            } else if oldSec == 1 {
                autoSavePendingBotIfValid(previousID: selectedBotID)
            } else if oldSec == 2 {
                autoSavePendingEmailIfValid(previousID: selectedEmailID)
            } else {
                autoSavePendingDSYMIfValid(previousID: selectedDSYMID)
            }
            if newSec == 0 {
                if selectedDistributionID == nil { selectedDistributionID = store.distributionProfiles.first?.id }
                syncDraftDistribution()
            } else if newSec == 1 {
                if selectedBotID == nil { selectedBotID = store.botConfigs.first?.id }
                syncDraftBot()
            } else if newSec == 2 {
                if selectedEmailID == nil { selectedEmailID = store.emailConfigs.first?.id }
                syncDraftEmail()
            } else {
                if selectedDSYMID == nil { selectedDSYMID = store.dsymUploadConfigs.first?.id }
                syncDraftDSYM()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .ipaBuilderWillLeaveDistributeTab)) { _ in
            autoSavePendingDistributionIfValid(previousID: selectedDistributionID)
            autoSavePendingBotIfValid(previousID: selectedBotID)
            autoSavePendingEmailIfValid(previousID: selectedEmailID)
            autoSavePendingDSYMIfValid(previousID: selectedDSYMID)
        }
        .onDisappear {
            autoSavePendingDistributionIfValid(previousID: selectedDistributionID)
            autoSavePendingBotIfValid(previousID: selectedBotID)
            autoSavePendingEmailIfValid(previousID: selectedEmailID)
            autoSavePendingDSYMIfValid(previousID: selectedDSYMID)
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
            Text("删除后，已关联「\(target.name)」的工程将自动切回「仅本地打包」。")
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
        .confirmationDialog(
            "确认删除邮件通知方案？",
            isPresented: Binding(
                get: { pendingDeleteEmail != nil },
                set: { if !$0 { pendingDeleteEmail = nil } }
            ),
            presenting: pendingDeleteEmail
        ) { target in
            Button("确认删除「\(target.name)」", role: .destructive) {
                store.deleteEmailConfig(id: target.id)
                pendingDeleteEmail = nil
                selectedEmailID = store.emailConfigs.first?.id
                syncDraftEmail()
                store.showToast("已删除邮件通知方案「\(target.name)」")
            }
            Button("取消", role: .cancel) {
                pendingDeleteEmail = nil
            }
        } message: { target in
            Text("删除后「\(target.name)」将不再接收发版通知邮件。")
        }
        .confirmationDialog(
            "确认删除 dSYM 符号表上传配置？",
            isPresented: Binding(
                get: { pendingDeleteDSYM != nil },
                set: { if !$0 { pendingDeleteDSYM = nil } }
            ),
            presenting: pendingDeleteDSYM
        ) { target in
            Button("确认删除「\(target.name)」", role: .destructive) {
                store.deleteDSYMUploadConfig(id: target.id)
                pendingDeleteDSYM = nil
                selectedDSYMID = store.dsymUploadConfigs.first?.id
                syncDraftDSYM()
                store.showToast("已删除符号表平台「\(target.name)」")
            }
            Button("取消", role: .cancel) {
                pendingDeleteDSYM = nil
            }
        } message: { target in
            Text("删除后，打包与历史补传将不再自动上传 dSYM 至「\(target.name)」。")
        }
    }

    private func autoSavePendingDSYMIfValid(previousID: UUID?) {
        guard let prevID = previousID,
              var draft = draftDSYM,
              draft.id == prevID,
              let saved = store.dsymUploadConfigs.first(where: { $0.id == prevID }),
              draft != saved else { return }
        let trimmedName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty,
              draft.configurationWarning == nil,
              store.hasDuplicateDSYMUploadConfig(for: draft) == nil else { return }
        draft.name = trimmedName
        if store.updateDSYMUploadConfig(draft) {
            store.showToast("已自动保存对「\(draft.name)」的修改")
        }
    }

    private func syncDraftDSYM() {
        if let id = selectedDSYMID,
           let saved = store.dsymUploadConfigs.first(where: { $0.id == id }) {
            draftDSYM = saved
        } else {
            draftDSYM = nil
        }
    }

    private func autoSavePendingEmailIfValid(previousID: UUID?) {
        guard let prevID = previousID,
              var draft = draftEmail,
              draft.id == prevID,
              let saved = store.emailConfigs.first(where: { $0.id == prevID }),
              draft != saved else { return }
        let trimmedName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, draft.configurationWarning == nil else { return }
        draft.name = trimmedName
        store.updateEmailConfig(draft)
        store.showToast("已自动保存对「\(draft.name)」的修改")
    }

    private func syncDraftEmail() {
        if let id = selectedEmailID,
           let saved = store.emailConfigs.first(where: { $0.id == id }) {
            draftEmail = saved
        } else {
            draftEmail = nil
        }
    }

    private func autoSavePendingDistributionIfValid(previousID: UUID?) {
        guard let prevID = previousID,
              var draft = draftDistribution,
              draft.id == prevID,
              let saved = store.distributionProfiles.first(where: { $0.id == prevID }),
              draft != saved else { return }
        let trimmedName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, draft.configurationWarning == nil else { return }
        draft.name = trimmedName
        store.updateDistributionProfile(draft)
        store.showToast("已自动保存对「\(draft.name)」的修改")
    }

    private func autoSavePendingBotIfValid(previousID: UUID?) {
        guard let prevID = previousID,
              var draft = draftBot,
              draft.id == prevID,
              let saved = store.botConfigs.first(where: { $0.id == prevID }),
              draft != saved else { return }
        let trimmedName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, draft.isConfigured else { return }
        draft.name = trimmedName
        store.updateBotConfig(draft)
        store.showToast("已自动保存对「\(draft.name)」的修改")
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
                        Text("支持蒲公英、fir.im、TestFlight\n与自定义企业分发服务器")
                            .font(AppFont.secondary)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 14)
                        HStack(spacing: 8) {
                            Button("添加蒲公英") {
                                let created = store.addDistributionProfile(platform: .pgyer)
                                selectedDistributionID = created.id
                                draftDistribution = created
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.regular)
                            Button("添加 TestFlight") {
                                let created = store.addDistributionProfile(platform: .testFlight)
                                selectedDistributionID = created.id
                                draftDistribution = created
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                        }
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(selection: $selectedDistributionID) {
                        ForEach(store.distributionProfiles) { item in
                            HStack(spacing: 10) {
                                DistributionPlatformBadge(platform: item.platform, size: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                        .font(AppFont.bodyMedium)
                                        .lineLimit(1)
                                    // 侧栏宽度有限，用短名称；完整名称在右侧详情头部展示。
                                    Text(item.platform.shortTitle)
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
                    .scrollContentBackground(.hidden)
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                HStack(alignment: .center, spacing: 12) {
                    DistributionPlatformBadge(platform: current.platform, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(current.platform.title)
                            .font(AppFont.sectionTitle)
                        Text(current.platform.description)
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 8)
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
                        Text("配置名称").frame(width: AppSpacing.formLabelWidth, alignment: .leading)
                        TextField("例如：蒲公英内测通道", text: strBinding(\.name))
                            .textFieldStyle(.roundedBorder)
                    }

                    switch current.platform {
                    case .pgyer:
                        GridRow {
                            Text("API Key")
                            RevealableSecretField("输入蒲公英 _api_key", text: strBinding(\.pgyerAPIKey), defaultRevealed: true)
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
                                RevealableSecretField("输入安装密码", text: strBinding(\.pgyerPassword), defaultRevealed: false, useMonospace: false)
                            }
                        }

                    case .firIm:
                        GridRow {
                            Text("API Token")
                            RevealableSecretField("输入 fir.im API Token", text: strBinding(\.firAPIToken), defaultRevealed: true)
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
                        GridRow {
                            Text("云端处理追踪")
                            Toggle("上传后后台自动追踪 TestFlight 处理状态（Valid 即通知）", isOn: Binding(
                                get: { draftDistribution?.ascTrackProcessing ?? current.ascTrackProcessing },
                                set: { draftDistribution?.ascTrackProcessing = $0 }
                            ))
                            .toggleStyle(.switch)
                        }
                        GridRow {
                            Text("免手动出口合规")
                            Toggle("处理就绪后自动声明 usesNonExemptEncryption = false", isOn: Binding(
                                get: { draftDistribution?.ascAutoExportCompliance ?? current.ascAutoExportCompliance },
                                set: { draftDistribution?.ascAutoExportCompliance = $0 }
                            ))
                            .toggleStyle(.switch)
                        }
                        GridRow {
                            Text("同步测试说明")
                            Toggle("自动将本次更新日志写入 TestFlight「What to Test」", isOn: Binding(
                                get: { draftDistribution?.ascAutoSyncWhatsNew ?? current.ascAutoSyncWhatsNew },
                                set: { draftDistribution?.ascAutoSyncWhatsNew = $0 }
                            ))
                            .toggleStyle(.switch)
                        }
                        GridRow {
                            Text("默认分发测试组")
                            TextField("可选，多个测试组用英文逗号分隔，如 QA, Internal", text: strBinding(\.ascDefaultBetaGroupName))
                                .textFieldStyle(.roundedBorder)
                                .font(AppFont.monoSmall)
                        }

                    case .s3OTA:
                        GridRow {
                            Text("对象存储预设")
                            Picker("", selection: Binding(
                                get: { draftDistribution?.s3Provider ?? current.s3Provider },
                                set: { preset in
                                    draftDistribution?.s3Provider = preset
                                    if (draftDistribution?.s3Region ?? "").isEmpty {
                                        draftDistribution?.s3Region = preset.defaultRegion
                                    }
                                }
                            )) {
                                ForEach(S3ProviderPreset.allCases) { preset in
                                    Text(preset.title).tag(preset)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        GridRow {
                            Text("Endpoint 地址")
                            TextField(current.s3Provider.endpointPlaceholder, text: strBinding(\.s3Endpoint))
                                .textFieldStyle(.roundedBorder)
                                .font(AppFont.monoSmall)
                        }
                        GridRow {
                            Text("Region 地域")
                            TextField(current.s3Provider.defaultRegion, text: strBinding(\.s3Region))
                                .textFieldStyle(.roundedBorder)
                                .font(AppFont.monoSmall)
                        }
                        GridRow {
                            Text("Bucket 存储桶")
                            TextField("例如：my-ios-ota-bucket", text: strBinding(\.s3Bucket))
                                .textFieldStyle(.roundedBorder)
                                .font(AppFont.monoSmall)
                        }
                        GridRow {
                            Text("AccessKey ID")
                            RevealableSecretField("输入 S3 / OSS / COS AccessKey ID", text: strBinding(\.s3AccessKeyID), defaultRevealed: true)
                        }
                        GridRow {
                            Text("SecretAccessKey")
                            RevealableSecretField("输入 SecretAccessKey（本机 AES-256-GCM 加密托管）", text: strBinding(\.s3SecretAccessKey), defaultRevealed: false)
                        }
                        GridRow {
                            Text("公开 HTTPS 域名")
                            TextField("可选，例如：https://ota.company.com", text: strBinding(\.s3PublicBaseURL))
                                .textFieldStyle(.roundedBorder)
                                .font(AppFont.monoSmall)
                        }
                        GridRow {
                            Text("存储路径前缀")
                            TextField("ios-ota", text: strBinding(\.s3PathPrefix))
                                .textFieldStyle(.roundedBorder)
                                .font(AppFont.monoSmall)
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
                            RevealableSecretField("Bearer xxxxxx", text: strBinding(\.customAuthHeaderValue), defaultRevealed: true)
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

                if current.platform == .testFlight {
                    let liveCreds = ASCCredentials(
                        keyID: draftDistribution?.ascKeyID ?? current.ascKeyID,
                        issuerID: draftDistribution?.ascIssuerID ?? current.ascIssuerID,
                        p8KeyPath: draftDistribution?.ascP8FilePath ?? current.ascP8FilePath
                    )
                    if liveCreds.isValid {
                        ASCTestFlightCockpitView(
                            store: store,
                            credentials: liveCreds,
                            defaultBundleID: project?.lastScan?.bundleIdentifier ?? "",
                            defaultBetaGroupsText: draftDistribution?.ascDefaultBetaGroupName ?? current.ascDefaultBetaGroupName
                        )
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
                    .keyboardShortcut("s", modifiers: .command)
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
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.orange)
                    Text("群机器人推送的是分发平台生成的「iOS 在线安装链接卡片」（iOS 无法通过聊天文件直接安装 .ipa）。请先配置并启用至少一个分发渠道（如蒲公英 / fir.im / TestFlight），打包时才可联动群推送。")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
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
                            VStack(spacing: 8) {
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
                                    BotPlatformBadge(platform: bot.platform, size: 28)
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
                    .scrollContentBackground(.hidden)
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
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                HStack(alignment: .center, spacing: 12) {
                    BotPlatformBadge(platform: current.platform, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(current.platform.title)
                            .font(AppFont.sectionTitle)
                        Text("上传至分发平台后，自动向群内推送带 iOS 在线安装链接的富文本卡片")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 8)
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
                        Text("机器人名称").frame(width: AppSpacing.formLabelWidth, alignment: .leading)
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
                            VStack(alignment: .leading, spacing: 4) {
                                RevealableSecretField("可选：若机器人开启了「签名校验」请填写 Secret", text: strBinding(\.signingSecret), defaultRevealed: true)
                                if current.platform == .dingTalk {
                                    Text("提示：钉钉安全设置中若同时勾选「自定义关键词」与「加签」，需同时满足两者（建议仅勾选「加签」，或在下方标题/正文模板中加入关键词）。")
                                        .font(AppFont.captionRegular)
                                        .foregroundStyle(.secondary)
                                } else if current.platform == .feishu {
                                    Text("提示：若飞书机器人同时开启了「自定义关键词」与「签名校验」，需确保标题或正文模板包含关键词（建议仅开启「签名校验」）。")
                                        .font(AppFont.captionRegular)
                                        .foregroundStyle(.secondary)
                                }
                            }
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
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.09), lineWidth: AppStroke.hairline)
                        )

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
                                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous))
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
                    .keyboardShortcut("s", modifiers: .command)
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

    // MARK: - Multi-Email Notifications (SMTP)

    private var emailsSplitView: some View {
        VStack(spacing: 0) {
            if !store.hasAnyConfiguredDistribution {
                HStack(spacing: 10) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.orange)
                    Text("邮件通知发送的是分发平台生成的「iOS 在线安装链接与二维码」（不附带过大且 iPhone 无法直接安装的 .ipa 附件）。请先配置并启用至少一个云端分发渠道，打包时即可勾选自动发信。")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("先去配置分发渠道 →") {
                        selectedSection = 0
                    }
                    .buttonStyle(.link)
                    .font(AppFont.caption)
                    .fixedSize()
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(Color.orange.opacity(0.08))
                Divider()
            }

            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if store.emailConfigs.isEmpty {
                        VStack(spacing: 12) {
                            Spacer()
                            Image(systemName: "envelope.badge.shield.half.filled")
                                .font(.system(size: 34))
                                .foregroundStyle(.secondary)
                            Text("尚未配置邮件通知")
                                .font(AppFont.sectionTitle)
                            Text("支持配置多个发件箱或收件人群组，上传成功后自动发送含安装链接与二维码的 HTML 发版邮件")
                                .font(AppFont.secondary)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 18)
                            VStack(spacing: 8) {
                                Button("添加 QQ 邮箱通知") {
                                    let created = store.addEmailConfig(provider: .qq)
                                    selectedEmailID = created.id
                                    draftEmail = created
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                Button("添加企业邮箱通知") {
                                    let created = store.addEmailConfig(provider: .exmailQQ)
                                    selectedEmailID = created.id
                                    draftEmail = created
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List(selection: $selectedEmailID) {
                            ForEach(store.emailConfigs) { item in
                                HStack(spacing: 10) {
                                    EmailProviderBadge(provider: item.provider, size: 28)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name)
                                            .font(AppFont.bodyMedium)
                                            .lineLimit(1)
                                        let rcptCount = item.parsedRecipients.count
                                        let sub = rcptCount > 0 ? "\(item.provider.shortTitle) · \(rcptCount) 位收件人" : item.provider.shortTitle
                                        Text(sub)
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
                                    Button("复制发件箱配置") {
                                        let cloned = store.duplicateEmailConfig(item)
                                        selectedEmailID = cloned.id
                                        draftEmail = cloned
                                    }
                                    Divider()
                                    Button("删除配置", role: .destructive) {
                                        pendingDeleteEmail = item
                                    }
                                }
                            }
                        }
                        .listStyle(.inset)
                    .scrollContentBackground(.hidden)
                    }
                }
                .frame(width: 256)
                .frame(maxHeight: .infinity)

                Divider()

                if let draft = draftEmail,
                   let saved = store.emailConfigs.first(where: { $0.id == draft.id }) {
                    ScrollView {
                        emailEditor(saved: saved)
                            .padding(22)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "envelope.open")
                            .font(.system(size: 34))
                            .foregroundStyle(.tertiary)
                        Text("请在左侧选择或新建一个邮件通知方案")
                            .font(AppFont.body)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func emailEditor(saved: EmailNotificationConfig) -> some View {
        let strBinding: (WritableKeyPath<EmailNotificationConfig, String>) -> Binding<String> = { keyPath in
            Binding(
                get: { draftEmail?[keyPath: keyPath] ?? "" },
                set: { draftEmail?[keyPath: keyPath] = $0 }
            )
        }
        let hasUnsavedChanges = draftEmail != saved
        let current = draftEmail ?? saved
        let templateVars = ["{appName}", "{version}", "{build}", "{branch}", "{packType}", "{configuration}", "{ipaSize}", "{duration}", "{changelog}", "{downloadUrl}"]

        return SurfaceCard(padding: 20) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 12) {
                    EmailProviderBadge(provider: current.provider, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(current.name.isEmpty ? "邮件通知方案" : current.name)
                            .font(AppFont.sectionTitle)
                        Text("上传至云端分发平台后，自动发送含下载按钮与扫码二维码的 HTML 发版邮件")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 8) {
                        Toggle("启用", isOn: Binding(
                            get: { draftEmail?.isEnabled ?? true },
                            set: { draftEmail?.isEnabled = $0 }
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.small)

                        Button {
                            let cloned = store.duplicateEmailConfig(current)
                            selectedEmailID = cloned.id
                            draftEmail = cloned
                        } label: {
                            Label("复制配置", systemImage: "doc.on.doc")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("复用当前发件箱 SMTP 配置，快速新建另一个收件人群组")

                        Button {
                            testingEmailID = current.id
                            Task {
                                _ = await store.sendTestEmail(current)
                                testingEmailID = nil
                            }
                        } label: {
                            if testingEmailID == current.id {
                                ProgressView().controlSize(.mini)
                            } else {
                                Label("发送测试邮件", systemImage: "paperplane.fill")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!current.isConfigured || testingEmailID == current.id)
                    }
                    .fixedSize()
                }

                HStack(spacing: 8) {
                    StatusPill(text: "发送在线下载链接 + 二维码（不发 .ipa 附件）", icon: "link", tint: .accentColor)
                    if let warn = current.configurationWarning {
                        StatusPill(text: warn, icon: "exclamationmark.triangle.fill", tint: .orange)
                    } else {
                        StatusPill(text: "配置已就绪 · \(current.parsedRecipients.count) 位收件人", icon: "checkmark.circle.fill", tint: .green)
                    }
                    Spacer()
                }

                Divider()

                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                    GridRow {
                        Text("方案名称").frame(width: AppSpacing.formLabelWidth, alignment: .leading)
                        TextField("例如：甲方客户验收邮件组", text: strBinding(\.name))
                            .textFieldStyle(.roundedBorder)
                    }
                    GridRow {
                        Text("邮箱服务预设")
                        Picker("", selection: Binding(
                            get: { draftEmail?.provider ?? .qq },
                            set: { newProvider in
                                draftEmail?.provider = newProvider
                                if newProvider != .custom {
                                    draftEmail?.smtpHost = newProvider.defaultHost
                                    draftEmail?.smtpPort = newProvider.defaultPort
                                    draftEmail?.securityMode = newProvider.defaultSecurity
                                }
                            }
                        )) {
                            ForEach(EmailProviderPreset.allCases) { p in
                                Text(p.title).tag(p)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    GridRow {
                        Text("SMTP 服务器")
                        HStack(spacing: 8) {
                            TextField("smtp.example.com", text: strBinding(\.smtpHost))
                                .textFieldStyle(.roundedBorder)
                                .font(AppFont.mono)
                            Text("端口")
                                .font(AppFont.caption)
                                .foregroundStyle(.secondary)
                            TextField("465", value: Binding(
                                get: { draftEmail?.smtpPort ?? 465 },
                                set: { draftEmail?.smtpPort = $0 }
                            ), format: .number.grouping(.never))
                            .textFieldStyle(.roundedBorder)
                            .font(AppFont.mono)
                            .frame(width: 68)
                            Picker("", selection: Binding(
                                get: { draftEmail?.securityMode ?? .sslTLS },
                                set: { draftEmail?.securityMode = $0 }
                            )) {
                                ForEach(SMTPSecurityMode.allCases) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 146)
                        }
                    }
                    GridRow {
                        Text("发件人邮箱")
                        HStack(spacing: 8) {
                            TextField("release@company.com", text: strBinding(\.senderAddress))
                                .textFieldStyle(.roundedBorder)
                                .font(AppFont.mono)
                            TextField("发件人名称（可选）", text: strBinding(\.senderDisplayName))
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 160)
                        }
                    }
                    GridRow {
                        Text("SMTP 授权码")
                        VStack(alignment: .leading, spacing: 4) {
                            RevealableSecretField("输入邮箱 SMTP 授权码 / 客户端专用密码", text: strBinding(\.smtpPassword), defaultRevealed: true)
                            Text(current.provider.authHint)
                                .font(AppFont.captionRegular)
                                .foregroundStyle(.secondary)
                        }
                    }
                    GridRow {
                        Text("收件人 (To)")
                        VStack(alignment: .leading, spacing: 3) {
                            TextField("qa@company.com, pm@company.com（支持逗号 / 分号 / 空格分隔多个邮箱）", text: strBinding(\.recipients))
                                .textFieldStyle(.roundedBorder)
                                .font(AppFont.mono)
                            if !current.parsedRecipients.isEmpty {
                                Text("已识别 \(current.parsedRecipients.count) 位收件人：\(current.parsedRecipients.joined(separator: "、"))")
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                    }
                    GridRow {
                        Text("抄送 (CC)")
                        TextField("可选：多个邮箱以逗号分隔", text: strBinding(\.ccRecipients))
                            .textFieldStyle(.roundedBorder)
                            .font(AppFont.mono)
                    }
                    GridRow {
                        Text("二维码展示")
                        Toggle("在邮件正文中自动内嵌扫码安装二维码（推荐，电脑看邮件手机直接扫）", isOn: Binding(
                            get: { draftEmail?.embedQRCode ?? true },
                            set: { draftEmail?.embedQRCode = $0 }
                        ))
                    }
                }
                .font(AppFont.body)

                Divider()

                VStack(alignment: .leading, spacing: 9) {
                    Text("邮件主题模板")
                        .font(AppFont.bodySemibold)
                    TextField("邮件主题", text: strBinding(\.customSubjectTemplate))
                        .textFieldStyle(.roundedBorder)

                    Text("邮件正文模板（将自动渲染为精美 HTML 卡片并附带下载按钮）")
                        .font(AppFont.bodySemibold)
                        .padding(.top, 4)

                    TextEditor(text: strBinding(\.customBodyTemplate))
                        .font(AppFont.monoSmall)
                        .frame(minHeight: 110)
                        .padding(6)
                        .scrollContentBackground(.hidden)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.09), lineWidth: AppStroke.hairline)
                        )

                    Text("点击变量快速追加到正文模板：")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)

                    FlowChipWrap(items: templateVars) { variable in
                        Button {
                            draftEmail?.customBodyTemplate += " \(variable)"
                        } label: {
                            Text(variable)
                                .font(AppFont.monoSmall)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous))
                                .foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(.plain)
                    }
                }

                Divider()

                HStack(spacing: 10) {
                    if hasUnsavedChanges {
                        StatusPill(text: "有未保存的修改", icon: "pencil.circle.fill", tint: .orange)
                    } else if current.isConfigured {
                        StatusPill(text: "配置已保存", icon: "checkmark.circle.fill", tint: .green)
                    } else {
                        StatusPill(text: current.configurationWarning ?? "待完善必填参数", icon: "exclamationmark.circle", tint: .orange)
                    }

                    Spacer()

                    Button(role: .destructive) {
                        pendingDeleteEmail = saved
                    } label: {
                        Label("删除配置", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)

                    if hasUnsavedChanges {
                        Button("还原修改") {
                            draftEmail = saved
                        }
                        .buttonStyle(.bordered)
                    }

                    Button {
                        saveDraftEmail()
                    } label: {
                        Label("保存配置", systemImage: "checkmark.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!hasUnsavedChanges && saved.isConfigured)
                }
            }
        }
    }

    private func saveDraftEmail() {
        guard var draft = draftEmail else { return }
        let trimmedName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            store.showToast("请填写邮件通知方案名称", isError: true)
            return
        }
        draft.name = trimmedName
        if let warning = draft.configurationWarning {
            store.showToast("无法保存：\(warning)", isError: true)
            return
        }
        store.updateEmailConfig(draft)
        draftEmail = draft
        store.showToast("已保存邮件通知方案「\(draft.name)」")
    }

    // MARK: - dSYM 符号表上传平台（Bugly / Firebase / Sentry / 友盟 U-APM / 自定义 HTTP）

    private var dsymUploadsSplitView: some View {
        VStack(spacing: 0) {
            // 独立性与应用隔离说明条
            HStack(spacing: 10) {
                Image(systemName: "shield.lefthalf.filled")
                    .foregroundStyle(.teal)
                Text("dSYM 符号表上传与云端分发解耦，且严格按 Bundle ID 应用级隔离：打包页、历史补传与上传引擎三层强校验 Bundle ID，杜绝 A 应用符号表错传至 B 应用。")
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(Color.teal.opacity(0.08))
            Divider()

            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if store.dsymUploadConfigs.isEmpty {
                        VStack(spacing: 12) {
                            Spacer()
                            Image(systemName: "ladybug.circle.fill")
                                .font(.system(size: 34))
                                .foregroundStyle(.secondary)
                            Text("尚未配置符号表上传平台")
                                .font(AppFont.sectionTitle)
                            Text("支持腾讯 Bugly、Firebase Crashlytics、Sentry、友盟+ U-APM 与企业自定义接口")
                                .font(AppFont.secondary)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 18)
                            VStack(spacing: 8) {
                                Button("添加腾讯 Bugly") {
                                    let created = store.addDSYMUploadConfig(platform: .bugly)
                                    selectedDSYMID = created.id
                                    draftDSYM = created
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                HStack(spacing: 6) {
                                    Button("Firebase") {
                                        let created = store.addDSYMUploadConfig(platform: .firebase, forceGlobalScope: true)
                                        selectedDSYMID = created.id
                                        draftDSYM = created
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    Button("Sentry") {
                                        let created = store.addDSYMUploadConfig(platform: .sentry)
                                        selectedDSYMID = created.id
                                        draftDSYM = created
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                                Button("友盟+ U-APM") {
                                    let created = store.addDSYMUploadConfig(platform: .umeng)
                                    selectedDSYMID = created.id
                                    draftDSYM = created
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List(selection: $selectedDSYMID) {
                            ForEach(store.dsymUploadConfigs) { item in
                                HStack(spacing: 10) {
                                    DSYMPlatformBadge(platform: item.platform, size: 28)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name)
                                            .font(AppFont.bodyMedium)
                                            .lineLimit(1)
                                        Text(item.scopeSummary)
                                            .font(AppFont.captionRegular)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer()
                                    Circle()
                                        .fill(item.isEnabled ? (item.isConfigured ? Color.green : Color.orange) : Color.secondary.opacity(0.3))
                                        .frame(width: 7, height: 7)
                                }
                                .padding(.vertical, 3)
                                .tag(item.id)
                                .contextMenu {
                                    Button("删除配置", role: .destructive) {
                                        pendingDeleteDSYM = item
                                    }
                                }
                            }
                        }
                        .listStyle(.inset)
                        .scrollContentBackground(.hidden)
                    }
                }
                .frame(width: 248)
                .frame(maxHeight: .infinity)

                Divider()

                if let draft = draftDSYM,
                   let saved = store.dsymUploadConfigs.first(where: { $0.id == draft.id }) {
                    ScrollView {
                        dsymEditor(saved: saved)
                            .padding(22)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "arrow.up.doc.on.clipboard")
                            .font(.system(size: 34))
                            .foregroundStyle(.secondary)
                        Text("请在左侧选择或新建一个 dSYM 符号表上传平台")
                            .font(AppFont.body)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func dsymEditor(saved: DSYMUploadConfig) -> some View {
        let strBinding: (WritableKeyPath<DSYMUploadConfig, String>) -> Binding<String> = { keyPath in
            Binding(
                get: { draftDSYM?[keyPath: keyPath] ?? "" },
                set: { draftDSYM?[keyPath: keyPath] = $0 }
            )
        }
        let hasUnsavedChanges = draftDSYM != saved
        let current = draftDSYM ?? saved

        return SurfaceCard(padding: 20) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 12) {
                    DSYMPlatformBadge(platform: current.platform, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(current.platform.title)
                            .font(AppFont.sectionTitle)
                        Text(current.platform.description)
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    Toggle("启用", isOn: Binding(
                        get: { draftDSYM?.isEnabled ?? true },
                        set: { draftDSYM?.isEnabled = $0 }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .fixedSize()
                }

                HStack(spacing: 8) {
                    StatusPill(text: "敏感密钥经 AES-256-GCM 加密托管", icon: "lock.shield.fill", tint: .green)
                    if current.isConfigured {
                        StatusPill(text: "配置就绪", icon: "checkmark.circle.fill", tint: .green)
                    } else if let warn = current.configurationWarning {
                        StatusPill(text: warn, icon: "exclamationmark.triangle.fill", tint: .orange)
                    }
                }

                Divider()

                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 13) {
                    GridRow {
                        Text("配置名称").frame(width: AppSpacing.formLabelWidth, alignment: .leading)
                        TextField("例如：生产环境 Bugly / 正式服 Sentry", text: strBinding(\.name))
                            .textFieldStyle(.roundedBorder)
                    }

                    GridRow {
                        Text("关联工程")
                        dsymProjectBindingControl(current: current)
                    }

                    switch current.platform {
                    case .bugly:
                        GridRow {
                            Text("上传模式")
                            GlassMenuPicker(
                                items: BuglyUploadMode.allCases,
                                selection: Binding(
                                    get: { draftDSYM?.buglyUploadMode ?? .openAPI },
                                    set: { draftDSYM?.buglyUploadMode = $0 }
                                ),
                                title: { $0.title }
                            )
                        }
                        GridRow {
                            Text("Bugly App ID")
                            TextField("在 Bugly 后台 -> 设置 -> 产品信息中查看", text: strBinding(\.buglyAppID))
                                .textFieldStyle(.roundedBorder)
                                .font(AppFont.mono)
                        }
                        GridRow {
                            Text("Bugly App Key")
                            RevealableSecretField("必填：Bugly App Key（将加密存储）", text: strBinding(\.buglyAppKey), defaultRevealed: true)
                        }
                        GridRow {
                            Text("渠道标识（可选）")
                            TextField("例如：AppStore / Enterprise（留空不传）", text: strBinding(\.buglyChannel))
                                .textFieldStyle(.roundedBorder)
                        }
                        if current.buglyUploadMode == .officialJar {
                            GridRow {
                                Text("官方 JAR 路径")
                                HStack(spacing: 8) {
                                    TextField("选择 buglyqq-upload-symbol.jar", text: strBinding(\.buglyJarPath))
                                        .textFieldStyle(.roundedBorder)
                                        .font(AppFont.mono)
                                    Button("选择文件…") {
                                        if let path = chooseSingleFile(title: "选择 buglyqq-upload-symbol.jar") {
                                            draftDSYM?.buglyJarPath = path
                                        }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }

                    case .firebase:
                        GridRow {
                            Text("GoogleService-Info")
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 8) {
                                    TextField("留空则自动探测当前工程中的 GoogleService-Info.plist", text: strBinding(\.firebaseGoogleServicePlistPath))
                                        .textFieldStyle(.roundedBorder)
                                        .font(AppFont.mono)
                                    Button("选择文件…") {
                                        if let path = chooseSingleFile(title: "选择 GoogleService-Info.plist") {
                                            draftDSYM?.firebaseGoogleServicePlistPath = path
                                            if let extractedBid = DSYMUploadConfig.extractBundleID(fromGoogleServicePlistPath: path) {
                                                draftDSYM?.boundBundleID = extractedBid
                                                if let matched = store.projects.first(where: {
                                                    ($0.lastScan?.bundleIdentifier ?? "").caseInsensitiveCompare(extractedBid) == .orderedSame
                                                }) {
                                                    draftDSYM?.boundProjectID = matched.id
                                                }
                                            }
                                        }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                                if let autoGSP = project?.lastScan?.discoveredGoogleServicePlistPath {
                                    Text("当前工程已自动发现：\(autoGSP)")
                                        .font(AppFont.captionRegular)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                        }
                        GridRow {
                            Text("upload-symbols")
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 8) {
                                    TextField("留空则自动探测 Pods/FirebaseCrashlytics/upload-symbols", text: strBinding(\.firebaseUploadSymbolsPath))
                                        .textFieldStyle(.roundedBorder)
                                        .font(AppFont.mono)
                                    Button("选择工具…") {
                                        if let path = chooseSingleFile(title: "选择 Firebase upload-symbols 可执行文件") {
                                            draftDSYM?.firebaseUploadSymbolsPath = path
                                        }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                                if let autoBin = project?.lastScan?.discoveredFirebaseUploadSymbolsPath {
                                    Text("当前工程已自动发现：\(autoBin)")
                                        .font(AppFont.captionRegular)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                } else {
                                    Text("提示：SwiftPM 接入 Firebase 时，可在 DerivedData/SourcePackages/checkouts/firebase-ios-sdk/Crashlytics 中找到 upload-symbols。")
                                        .font(AppFont.captionRegular)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                    case .sentry:
                        GridRow {
                            Text("Auth Token")
                            VStack(alignment: .leading, spacing: 4) {
                                RevealableSecretField("sntrys_...（需包含 project:releases / org:read 权限）", text: strBinding(\.sentryAuthToken), defaultRevealed: true)
                                Text("安全保障：Token 仅通过 SENTRY_AUTH_TOKEN 环境变量传递给 sentry-cli，绝不出现在命令行参数或日志中。")
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        GridRow {
                            Text("Org Slug")
                            TextField("Sentry 组织标识，例如 my-company", text: strBinding(\.sentryOrgSlug))
                                .textFieldStyle(.roundedBorder)
                                .font(AppFont.mono)
                        }
                        GridRow {
                            Text("Project Slug")
                            TextField("Sentry 项目标识，例如 ios-app", text: strBinding(\.sentryProjectSlug))
                                .textFieldStyle(.roundedBorder)
                                .font(AppFont.mono)
                        }
                        GridRow {
                            Text("服务器 URL（可选）")
                            TextField("私有部署地址（官方云留空）", text: strBinding(\.sentryServerURL))
                                .textFieldStyle(.roundedBorder)
                                .font(AppFont.mono)
                        }

                    case .umeng:
                        GridRow {
                            Text("AppKey")
                            TextField("友盟应用 AppKey（即 U-APM dataSourceId）", text: strBinding(\.umengAppKey))
                                .textFieldStyle(.roundedBorder)
                                .font(AppFont.mono)
                        }
                        GridRow {
                            Text("OpenAPI Key")
                            TextField("在友盟开放平台 -> API 密钥中申请的 API Key", text: strBinding(\.umengOpenAPIKey))
                                .textFieldStyle(.roundedBorder)
                                .font(AppFont.mono)
                        }
                        GridRow {
                            Text("OpenAPI Secret")
                            VStack(alignment: .leading, spacing: 4) {
                                RevealableSecretField("必填：友盟 OpenAPI Secret（用于 AOP HMAC-SHA1 签名）", text: strBinding(\.umengOpenAPISecret), defaultRevealed: true)
                                Text("采用纯 Swift 两步 OpenAPI + 阿里云 OSS 直传，无需安装 Java 或 Python SDK。")
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.secondary)
                            }
                        }

                    case .customHTTP:
                        GridRow {
                            Text("上传接口 URL")
                            TextField("https://apm.company.com/api/v1/dsym/upload", text: strBinding(\.customUploadURL))
                                .textFieldStyle(.roundedBorder)
                                .font(AppFont.mono)
                        }
                        GridRow {
                            Text("文件表单字段名")
                            TextField("默认 file", text: strBinding(\.customFileFieldName))
                                .textFieldStyle(.roundedBorder)
                                .font(AppFont.mono)
                        }
                        GridRow {
                            Text("鉴权 Header（可选）")
                            HStack(spacing: 8) {
                                TextField("例如 Authorization", text: strBinding(\.customAuthHeaderName))
                                    .textFieldStyle(.roundedBorder)
                                    .font(AppFont.mono)
                                    .frame(width: 170)
                                RevealableSecretField("例如 Bearer xxxxx", text: strBinding(\.customAuthHeaderValue), defaultRevealed: true)
                            }
                        }
                    }
                }
                .font(AppFont.body)

                if current.platform == .sentry {
                    VStack(spacing: 0) {
                        SettingsToggleRow(
                            title: "同步上传源码上下文 (--include-sources)",
                            subtitle: "在 Sentry 崩溃堆栈中直接显示对应 Swift/ObjC 源码上下文",
                            isOn: Binding(
                                get: { draftDSYM?.sentryIncludeSources ?? false },
                                set: { draftDSYM?.sentryIncludeSources = $0 }
                            )
                        )
                        Divider().padding(.horizontal, 12)
                        SettingsToggleRow(
                            title: "等待服务端索引完成 (--wait)",
                            subtitle: "阻塞等待 Sentry 完成符号文件校验与索引，略微增加上传耗时",
                            isOn: Binding(
                                get: { draftDSYM?.sentryWait ?? false },
                                set: { draftDSYM?.sentryWait = $0 }
                            )
                        )
                    }
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: AppStroke.hairline)
                    )
                }

                Divider()

                HStack(spacing: 10) {
                    if hasUnsavedChanges {
                        StatusPill(text: "有未保存的修改", icon: "pencil.circle.fill", tint: .orange)
                    } else if current.isConfigured {
                        StatusPill(text: "配置已保存", icon: "checkmark.circle.fill", tint: .green)
                    } else {
                        StatusPill(text: current.configurationWarning ?? "待完善必填参数", icon: "exclamationmark.circle", tint: .orange)
                    }

                    Spacer()

                    Button(role: .destructive) {
                        pendingDeleteDSYM = saved
                    } label: {
                        Label("删除配置", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)

                    if hasUnsavedChanges {
                        Button("还原修改") {
                            draftDSYM = saved
                        }
                        .buttonStyle(.bordered)
                    }

                    Button {
                        saveDraftDSYM()
                    } label: {
                        Label("保存配置", systemImage: "checkmark.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!hasUnsavedChanges && saved.isConfigured)
                }
            }
        }
    }

    private enum DSYMProjectBindingOption: Hashable {
        case global
        case project(UUID)
        case externalBundle(String)
        case unassigned
    }

    @ViewBuilder
    private func dsymProjectBindingControl(current: DSYMUploadConfig) -> some View {
        let scannedProjects = store.projects.filter { !($0.lastScan?.bundleIdentifier.isEmpty ?? true) }
        let matchedLocalProject: IOSProjectRecord? = {
            if let pid = current.boundProjectID,
               let byID = scannedProjects.first(where: { $0.id == pid }) {
                return byID
            }
            if !current.normalizedBoundBundleID.isEmpty {
                return scannedProjects.first(where: {
                    ($0.lastScan?.bundleIdentifier ?? "").caseInsensitiveCompare(current.normalizedBoundBundleID) == .orderedSame
                })
            }
            return nil
        }()

        let currentOption: DSYMProjectBindingOption = {
            if let proj = matchedLocalProject {
                return .project(proj.id)
            }
            if !current.normalizedBoundBundleID.isEmpty {
                return .externalBundle(current.normalizedBoundBundleID)
            }
            return current.requiresExplicitBundleID ? .unassigned : .global
        }()

        let options: [DSYMProjectBindingOption] = {
            var list: [DSYMProjectBindingOption] = []
            if !current.requiresExplicitBundleID {
                list.append(.global)
            }
            for proj in scannedProjects {
                list.append(.project(proj.id))
            }
            if case .externalBundle(let extBid) = currentOption {
                list.append(.externalBundle(extBid))
            }
            if list.isEmpty {
                list.append(.unassigned)
            }
            return list
        }()

        let liveBundleMismatch: String? = {
            guard let proj = matchedLocalProject,
                  let liveBid = proj.lastScan?.bundleIdentifier,
                  !liveBid.isEmpty,
                  !current.normalizedBoundBundleID.isEmpty,
                  liveBid.caseInsensitiveCompare(current.normalizedBoundBundleID) != .orderedSame else {
                return nil
            }
            return liveBid
        }()

        VStack(alignment: .leading, spacing: 6) {
            if scannedProjects.isEmpty && current.requiresExplicitBundleID && current.normalizedBoundBundleID.isEmpty {
                HStack(spacing: 10) {
                    Text("尚未导入任何已扫描的 iOS 工程，请先导入工程后再关联")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("导入 iOS 工程") {
                        store.presentAddProjectPanel()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else {
                GlassMenuPicker(
                    items: options,
                    selection: Binding<DSYMProjectBindingOption>(
                        get: { currentOption },
                        set: { chosen in
                            applyDSYMProjectBinding(chosen, current: current)
                        }
                    ),
                    title: { option in
                        switch option {
                        case .global:
                            let conflict = store.existingDSYMUploadConfig(platform: current.platform, projectID: nil, bundleID: "", excludingID: current.id)
                            let base = current.platform == .firebase ? "全部工程（随当前工程自动探测）" : "全部工程通用"
                            return conflict != nil ? "\(base)（已配置）" : base
                        case .project(let pid):
                            guard let proj = scannedProjects.first(where: { $0.id == pid }) else { return "已关联工程" }
                            let bid = proj.lastScan?.bundleIdentifier ?? ""
                            let conflict = store.existingDSYMUploadConfig(platform: current.platform, projectID: pid, bundleID: bid, excludingID: current.id)
                            return conflict != nil
                                ? "\(proj.displayTitle) · \(bid)（已配置 \(current.platform.shortTitle)）"
                                : "\(proj.displayTitle) · \(bid)"
                        case .externalBundle(let extBid):
                            return "未导入本机工程 · \(extBid)"
                        case .unassigned:
                            return "请选择关联的 iOS 工程…"
                        }
                    },
                    placeholder: "请选择关联的 iOS 工程…"
                )
            }

            if let newLiveBid = liveBundleMismatch {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                    Text("该工程当前 Bundle ID 已变更为 \(newLiveBid)（原锁定：\(current.normalizedBoundBundleID)）")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Button("同步最新 Bundle ID") {
                        draftDSYM?.boundBundleID = newLiveBid
                    }
                    .buttonStyle(.link)
                    .font(AppFont.caption)
                    .fixedSize()
                }
            } else if !current.normalizedBoundBundleID.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.teal)
                    Text("已自动锁定 Bundle ID：\(current.normalizedBoundBundleID)（同工程同平台唯一，绝不跨应用错传）")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            } else {
                Text(
                    current.platform == .firebase
                        ? "自动模式：打包时读取当前工程自身的 GoogleService-Info.plist，上传前强制校验 BUNDLE_ID 一致性。"
                        : (current.requiresExplicitBundleID
                           ? "请选择一个已导入的 iOS 工程，系统将自动读取并锁定其 Bundle ID。"
                           : "通用模式：透传当前产物的 bundleId 字段至企业 APM 接口；也可在上方限定绑定单个工程。")
                )
                .font(AppFont.captionRegular)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func applyDSYMProjectBinding(_ option: DSYMProjectBindingOption, current: DSYMUploadConfig) {
        switch option {
        case .global:
            if let conflict = store.existingDSYMUploadConfig(platform: current.platform, projectID: nil, bundleID: "", excludingID: current.id) {
                store.showToast("切换失败：已存在全局配置「\(conflict.name)」", isError: true)
                return
            }
            draftDSYM?.boundProjectID = nil
            draftDSYM?.boundBundleID = ""
            if let name = draftDSYM?.name,
               name == current.platform.title || name.hasPrefix("\(current.platform.shortTitle) · ") {
                draftDSYM?.name = current.platform.title
            }
        case .project(let pid):
            guard let proj = store.projects.first(where: { $0.id == pid }),
                  let bid = proj.lastScan?.bundleIdentifier, !bid.isEmpty else { return }
            if let conflict = store.existingDSYMUploadConfig(platform: current.platform, projectID: pid, bundleID: bid, excludingID: current.id) {
                store.showToast("「\(proj.displayTitle)」已存在 \(current.platform.title) 配置（「\(conflict.name)」），同一工程同平台仅限 1 份", isError: true)
                return
            }
            draftDSYM?.boundProjectID = pid
            draftDSYM?.boundBundleID = bid
            if let name = draftDSYM?.name,
               name == current.platform.title || name.hasPrefix("\(current.platform.shortTitle) · ") {
                draftDSYM?.name = "\(current.platform.shortTitle) · \(proj.displayTitle)"
            }
        case .externalBundle, .unassigned:
            break
        }
    }

    private func chooseSingleFile(title: String) -> String? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url?.path : nil
    }

    private func saveDraftDSYM() {
        guard var draft = draftDSYM else { return }
        let trimmedName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            store.showToast("请填写符号表平台名称", isError: true)
            return
        }
        draft.name = trimmedName
        if let warning = draft.configurationWarning {
            store.showToast("无法保存：\(warning)", isError: true)
            return
        }
        if let conflict = store.hasDuplicateDSYMUploadConfig(for: draft) {
            store.showToast("无法保存：同一工程已存在 \(draft.platform.title) 配置「\(conflict.name)」", isError: true)
            return
        }
        if store.updateDSYMUploadConfig(draft) {
            draftDSYM = draft
            store.showToast("已保存符号表平台「\(draft.name)」")
        }
    }
}
