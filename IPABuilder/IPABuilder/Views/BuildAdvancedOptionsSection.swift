import SwiftUI

/// 高级构建选项：命名规范、构建治理、构建行为与脚本钩子。
///
/// 排版规范（全部四个分组共用一套节奏，别再各写一套）：
/// - 分组之间 16pt；分组标题到内容 8pt
/// - 所有设置项都放进统一的 well 卡片，行间用等宽分隔线
/// - 表单行统一为「96pt 标签列 + 自适应控件列」，行内边距 12/9
/// - 图标统一走 QuietGlyphBadge，避免一排高饱和彩色方块
struct BuildAdvancedOptionsSection: View {
    @Bindable var store: AppStore
    let project: IOSProjectRecord

    @Environment(\.colorScheme) private var colorScheme
    @State private var isExpanded: Bool

    init(
        store: AppStore,
        project: IOSProjectRecord,
        initiallyExpanded: Bool = false
    ) {
        self.store = store
        self.project = project
        _isExpanded = State(initialValue: initiallyExpanded)
    }

    private var activeBadges: [String] {
        var badges: [String] = []
        if project.cleanBeforeBuild { badges.append("Clean") }
        if project.autoIncrementBuild { badges.append("自增 Build") }
        if project.retainLatestXCArchive { badges.append("保留 Archive") }
        if project.injectDisableUserScriptSandboxing { badges.append("绕过脚本沙盒") }
        if project.selectedPackagingType == .development && project.fastPackForDev {
            badges.append("快速封装")
        }
        if !project.preBuildScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !project.postBuildScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            badges.append("脚本钩子")
        }
        return badges
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.18, extraBounce: 0)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 10) {
                    QuietGlyphBadge(
                        icon: "slider.horizontal.3",
                        tint: store.accentPalette.color,
                        size: 24
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text("高级构建选项")
                            .font(AppFont.bodySemibold)
                            .foregroundStyle(.primary)

                        Text(
                            activeBadges.isEmpty
                                ? "命名规范、构建治理、编译参数与脚本钩子"
                                : activeBadges.joined(separator: " · ")
                        )
                        .font(AppFont.captionRegular)
                        .foregroundStyle(activeBadges.isEmpty ? Color.secondary : store.accentPalette.color)
                        .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    if !activeBadges.isEmpty {
                        Text("\(activeBadges.count) 项已启用")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverHighlight(
                cornerRadius: AppRadius.control,
                isSelected: isExpanded,
                accent: store.accentPalette.color
            )
            .accessibilityLabel("高级构建选项")
            .accessibilityValue(isExpanded ? "已展开" : "已收起")
            .accessibilityHint("显示命名规范、构建治理、编译参数和脚本钩子")
            .help(isExpanded ? "收起高级构建选项" : "展开高级构建选项")

            if isExpanded {
                AppDivider(style: .subtleFade)
                    .padding(.vertical, 10)

                expandedContent
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.snappy(duration: 0.18, extraBounce: 0), value: isExpanded)
    }

    private var expandedContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            advancedGroup(
                icon: "textformat",
                title: "命名与编译参数",
                subtitle: "控制归档文件名，并追加原生 xcodebuild 参数"
            ) {
                SettingFormRow(label: "IPA 命名规范") {
                    Picker("", selection: Binding(
                        get: { project.namingRule },
                        set: { rule in store.updateProject(project.id) { $0.namingRule = rule } }
                    )) {
                        ForEach(IPANamingRule.allCases) { rule in
                            Text("\(rule.title) · \(rule.example)").tag(rule)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                }

                SettingRowDivider()

                SettingStackedFieldRow(
                    label: "额外编译参数",
                    hint: "可选。追加到 xcodebuild 命令末尾，例如 -quiet 或 OTHER_SWIFT_FLAGS=\"-DQA\""
                ) {
                    TextField("例如 -quiet 或 OTHER_SWIFT_FLAGS=\"-DQA\"", text: Binding(
                        get: { project.extraXcodebuildArgs },
                        set: { value in store.updateProject(project.id) { $0.extraXcodebuildArgs = value } }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(AppFont.monoSmall)
                }
            }

            advancedGroup(
                icon: "checkmark.shield.fill",
                title: "构建治理与环境",
                subtitle: "环境色标、工具链绑定、质量门禁与缓存隔离"
            ) {
                BuildGovernancePanelView(store: store, project: project)
            }

            advancedGroup(
                icon: "gearshape.2.fill",
                title: "构建行为",
                subtitle: "仅对当前工程生效，可按排查需求组合开启"
            ) {
                if project.selectedPackagingType == .development {
                    SettingsToggleRow(
                        icon: "bolt.fill",
                        title: "开发包快速封装",
                        subtitle: "校验签名后直接封装 Payload，跳过冗长 exportArchive",
                        isOn: Binding(
                            get: { project.fastPackForDev },
                            set: { value in store.updateProject(project.id) { $0.fastPackForDev = value } }
                        ),
                        compact: true,
                        iconStyle: .quiet
                    )
                    SettingRowDivider()
                }

                SettingsToggleRow(
                    icon: "eraser",
                    title: "编译前 Clean",
                    subtitle: "清除旧构建缓存后再归档，排查缓存污染时建议开启",
                    isOn: Binding(
                        get: { project.cleanBeforeBuild },
                        set: { value in store.updateProject(project.id) { $0.cleanBeforeBuild = value } }
                    ),
                    compact: true,
                    iconStyle: .quiet
                )
                SettingRowDivider()

                SettingsToggleRow(
                    icon: "number.circle.fill",
                    title: "自动自增 Build 号",
                    subtitle: "打包前自动递增 CFBundleVersion，避免 TestFlight 撞号",
                    isOn: Binding(
                        get: { project.autoIncrementBuild },
                        set: { value in store.updateProject(project.id) { $0.autoIncrementBuild = value } }
                    ),
                    compact: true,
                    iconStyle: .quiet
                )

                if project.signingMode != .manual {
                    SettingRowDivider()
                    SettingsToggleRow(
                        icon: "seal.fill",
                        title: "自动更新签名",
                        subtitle: "允许 xcodebuild 从 Apple Developer 拉取并更新描述文件",
                        isOn: Binding(
                            get: { project.allowProvisioningUpdates },
                            set: { value in store.updateProject(project.id) { $0.allowProvisioningUpdates = value } }
                        ),
                        compact: true,
                        iconStyle: .quiet
                    )
                }

                SettingRowDivider()

                SettingsToggleRow(
                    icon: "archivebox.fill",
                    title: "保留最近一次归档 (.xcarchive)",
                    subtitle: "开启后每个工程仅保留最新 1 份归档，可在产物历史中免编译切换分发渠道并重新导出",
                    isOn: Binding(
                        get: { project.retainLatestXCArchive },
                        set: { value in store.updateProject(project.id) { $0.retainLatestXCArchive = value } }
                    ),
                    compact: true,
                    iconStyle: .quiet
                )

                SettingRowDivider()

                SettingsToggleRow(
                    icon: "shield.slash.fill",
                    title: "临时关闭脚本沙盒（不修改源码）",
                    subtitle: "仅编译传参 ENABLE_USER_SCRIPT_SANDBOXING=NO，规避 Xcode 15+ 沙盒拦截且不脏 Git",
                    isOn: Binding(
                        get: { project.injectDisableUserScriptSandboxing },
                        set: { value in store.updateProject(project.id) { $0.injectDisableUserScriptSandboxing = value } }
                    ),
                    compact: true,
                    iconStyle: .quiet
                )
            }

            advancedGroup(
                icon: "terminal.fill",
                title: "脚本钩子",
                subtitle: "在归档前后执行自定义命令，失败策略按阶段区分"
            ) {
                SettingStackedFieldRow(
                    label: "Pre-Build Hook",
                    hint: "打包前执行；失败将中止构建"
                ) {
                    TextField("例如：echo \"Building $IPA_BUILDER_VERSION\"", text: Binding(
                        get: { project.preBuildScript },
                        set: { value in store.updateProject(project.id) { $0.preBuildScript = value } }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(AppFont.monoSmall)
                }

                SettingRowDivider()

                SettingStackedFieldRow(
                    label: "Post-Build Hook",
                    hint: "IPA 与 dSYM 归档后执行；失败仅告警，不会丢弃产物。可用 $IPA_BUILDER_IPA_PATH / $IPA_BUILDER_DSYM_PATH / $IPA_BUILDER_VERSION"
                ) {
                    TextField("例如：open \"$IPA_BUILDER_DSYM_PATH\"", text: Binding(
                        get: { project.postBuildScript },
                        set: { value in store.updateProject(project.id) { $0.postBuildScript = value } }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(AppFont.monoSmall)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 统一排版原语

    /// 分组：标题行 + 统一 well 卡片容器。
    @ViewBuilder
    private func advancedGroup<Content: View>(
        icon: String,
        title: String,
        subtitle: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 9) {
                QuietGlyphBadge(icon: icon, tint: store.accentPalette.color, size: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(AppFont.bodySemibold)
                    Text(subtitle)
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            // 与卡片内设置行的图标列（12pt 内边距）对齐，避免标题图标贴住外框。
            .padding(.horizontal, 12)

            VStack(spacing: 0) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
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
            .clipShape(RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
        }
    }

}
