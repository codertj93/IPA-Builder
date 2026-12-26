import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 统一规则中心弹窗（Mock 模拟 + Map Remote 环境映射 + 弱网限速 + 规则包导入/导出）

struct NetworkRulesCenterSheet: View {
    @Bindable var store: AppStore
    let initialTab: RulesTab
    let onEditMock: (NetworkMockRule) -> Void
    let onEditMapRemote: (NetworkMapRemoteRule) -> Void
    let onClose: () -> Void

    enum RulesTab: String, CaseIterable, Identifiable {
        case mock = "本地 Mock"
        case mapRemote = "Map Remote 映射"
        case breakpoint = "实时断点"
        case throttling = "弱网与限速"
        var id: String { rawValue }
    }

    @State private var activeTab: RulesTab
    @Environment(\.colorScheme) private var colorScheme

    init(
        store: AppStore,
        initialTab: RulesTab = .mock,
        onEditMock: @escaping (NetworkMockRule) -> Void,
        onEditMapRemote: @escaping (NetworkMapRemoteRule) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.store = store
        self.initialTab = initialTab
        self.onEditMock = onEditMock
        self.onEditMapRemote = onEditMapRemote
        self.onClose = onClose
        _activeTab = State(initialValue: initialTab)
    }

    private var capture: NetworkCaptureStore { store.networkCapture }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                QuietGlyphBadge(icon: "slider.horizontal.below.square.and.square.filled", tint: .purple, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text("联调规则中心")
                        .font(AppFont.sectionTitle)
                    Text("集中管理本地 API Mock、环境域名映射（Map Remote）与弱网限速演练")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("导入规则包") { importBundle() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("导出规则包") { exportBundle() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.networkMockRules.isEmpty && store.networkMapRemoteRules.isEmpty && store.networkBreakpointRules.isEmpty)
            }

            Picker("", selection: $activeTab) {
                ForEach(RulesTab.allCases) { tab in
                    Text(tabTitle(tab)).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)

            Group {
                switch activeTab {
                case .mock:
                    mockTabContent
                case .mapRemote:
                    mapRemoteTabContent
                case .breakpoint:
                    breakpointTabContent
                case .throttling:
                    throttlingTabContent
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            AppDivider()

            HStack {
                let activeMocks = store.networkMockRules.filter(\.isEnabled).count
                let activeMaps = store.networkMapRemoteRules.filter(\.isEnabled).count
                let activeBPs = store.networkBreakpointRules.filter(\.isEnabled).count
                if activeMocks > 0 || activeMaps > 0 || activeBPs > 0 || capture.breakpointQueue.isEnabled || capture.throttlingProfile != .disabled {
                    Button("恢复正常转发") {
                        store.disableAllNetworkMockRules()
                        store.disableAllNetworkMapRemoteRules()
                        store.disableAllNetworkBreakpointRules()
                        capture.throttlingProfile = .disabled
                        store.syncAllNetworkProxyRules()
                        store.showToast("已停用全部 Mock、映射、实时断点与弱网限速")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Spacer()
                Button("完成") { onClose() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .frame(width: 660, height: 500)
    }

    private func tabTitle(_ tab: RulesTab) -> String {
        switch tab {
        case .mock:
            let on = store.networkMockRules.filter(\.isEnabled).count
            return on > 0 ? "本地 Mock (\(on)/\(store.networkMockRules.count))" : "本地 Mock (\(store.networkMockRules.count))"
        case .mapRemote:
            let on = store.networkMapRemoteRules.filter(\.isEnabled).count
            return on > 0 ? "Map Remote (\(on)/\(store.networkMapRemoteRules.count))" : "Map Remote (\(store.networkMapRemoteRules.count))"
        case .breakpoint:
            let on = store.networkBreakpointRules.filter(\.isEnabled).count
            return on > 0 ? "实时断点 (\(on)/\(store.networkBreakpointRules.count))" : "实时断点 (\(store.networkBreakpointRules.count))"
        case .throttling:
            return capture.throttlingProfile == .disabled ? "弱网与限速" : "弱网 · \(capture.throttlingProfile.shortTitle)"
        }
    }

    // MARK: - Tab 1: Mock

    private var mockTabContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("命中接口后直接返回本地自定义 JSON 与状态码，无需修改服务端代码。")
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    onEditMock(NetworkMockRule(
                        name: "新建模拟接口",
                        pathPattern: "/api/*",
                        responseBody: "{\n  \"code\": 0,\n  \"data\": []\n}"
                    ))
                } label: {
                    Label("新建 Mock", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            if store.networkMockRules.isEmpty {
                emptyRuleCard(
                    icon: "wand.and.stars",
                    title: "暂无本地 Mock 规则",
                    subtitle: "在抓包列表中右键任意接口选择「Mock 此接口」，即可直接基于真实返回 JSON 修改调试。"
                )
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(store.networkMockRules) { rule in
                            let hits = capture.mockRuleHitCounts[rule.name] ?? 0
                            HStack(spacing: 10) {
                                Toggle("", isOn: Binding(
                                    get: { rule.isEnabled },
                                    set: { _ in store.toggleNetworkMockRule(id: rule.id) }
                                ))
                                .toggleStyle(.switch)
                                .labelsHidden()
                                .controlSize(.small)

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(rule.name).font(AppFont.bodySemibold)
                                        StatusPill(text: "HTTP \(rule.statusCode)", tint: rule.statusCode >= 400 ? .red : .green)
                                        if rule.delayMs > 0 {
                                            StatusPill(text: "延迟 \(rule.delayMs)ms", tint: .orange)
                                        }
                                        if hits > 0 {
                                            StatusPill(text: "已命中 \(hits) 次", tint: .purple)
                                        }
                                    }
                                    Text("\(rule.method) \(rule.hostPattern.isEmpty ? "*" : rule.hostPattern)\(rule.pathPattern)")
                                        .font(AppFont.code(11))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Button("编辑") { onEditMock(rule) }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                Button(role: .destructive) {
                                    store.deleteNetworkMockRule(id: rule.id)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(10)
                            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                                    .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                            )
                        }
                    }
                }
            }
        }
    }

    // MARK: - Tab 2: Map Remote

    private var mapRemoteTabContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("将 App 内写死的线上/预发域名透明转发至本地开发机或测试环境，无需重新打包。")
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    onEditMapRemote(NetworkMapRemoteRule(
                        name: "切换本地开发后端",
                        sourceHostPattern: "api.example.com",
                        sourcePathPattern: "*",
                        targetScheme: "http",
                        targetHost: "127.0.0.1",
                        targetPort: 8080
                    ))
                } label: {
                    Label("新建映射", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            if store.networkMapRemoteRules.isEmpty {
                emptyRuleCard(
                    icon: "arrow.triangle.swap",
                    title: "暂无环境域名映射规则",
                    subtitle: "将指定接口转发到测试环境或本机服务，无需重新打包。"
                )
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(store.networkMapRemoteRules) { rule in
                            let hits = capture.mapRemoteRuleHitCounts[rule.name] ?? 0
                            HStack(spacing: 10) {
                                Toggle("", isOn: Binding(
                                    get: { rule.isEnabled },
                                    set: { _ in store.toggleNetworkMapRemoteRule(id: rule.id) }
                                ))
                                .toggleStyle(.switch)
                                .labelsHidden()
                                .controlSize(.small)

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(rule.name).font(AppFont.bodySemibold)
                                        StatusPill(text: rule.method, tint: .blue)
                                        if hits > 0 {
                                            StatusPill(text: "已转发 \(hits) 次", tint: .purple)
                                        }
                                    }
                                    HStack(spacing: 5) {
                                        Text("\(rule.sourceHostPattern)\(rule.sourcePathPattern)")
                                            .font(AppFont.code(11))
                                            .foregroundStyle(.secondary)
                                        Image(systemName: "arrow.right")
                                            .font(.system(size: 9.5, weight: .bold))
                                            .foregroundStyle(.purple)
                                        Text(rule.targetSummary)
                                            .font(AppFont.code(11, weight: .semibold))
                                            .foregroundStyle(.primary)
                                    }
                                    .lineLimit(1)
                                }
                                Spacer()
                                Button("编辑") { onEditMapRemote(rule) }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                Button(role: .destructive) {
                                    store.deleteNetworkMapRemoteRule(id: rule.id)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(10)
                            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                                    .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                            )
                        }
                    }
                }
            }
        }
    }

    // MARK: - Tab 3: Breakpoints

    private var breakpointTabContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("命中接口后将实时挂起请求或响应以供就地编辑；关闭总开关或窗口将自动原样放行。")
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.secondary)
                Spacer()
                Toggle("断点总开关", isOn: Binding(
                    get: { capture.breakpointQueue.isEnabled },
                    set: { enabled in
                        capture.breakpointQueue.isEnabled = enabled
                        store.showToast(enabled ? "已开启实时断点总开关" : "已关闭实时断点，挂起请求已自动放行")
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            if store.networkBreakpointRules.isEmpty {
                emptyRuleCard(
                    icon: "pause.circle",
                    title: "暂无实时断点规则",
                    subtitle: "在抓包列表中右键任意接口选择「设为断点（请求 / 响应 / 双向）」，即可创建精确命中的断点规则。"
                )
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(store.networkBreakpointRules) { rule in
                            HStack(spacing: 10) {
                                Toggle("", isOn: Binding(
                                    get: { rule.isEnabled },
                                    set: { _ in store.toggleNetworkBreakpointRule(id: rule.id) }
                                ))
                                .toggleStyle(.switch)
                                .labelsHidden()
                                .controlSize(.small)

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(rule.name)
                                            .font(AppFont.bodySemibold)
                                            .lineLimit(1)
                                        StatusPill(text: rule.method, tint: .blue)
                                        if rule.interceptRequest {
                                            StatusPill(text: "请求", tint: .orange)
                                        }
                                        if rule.interceptResponse {
                                            StatusPill(text: "响应", tint: .purple)
                                        }
                                    }
                                    Text("\(rule.hostPattern)\(rule.pathPattern)")
                                        .font(AppFont.code(11))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Button(role: .destructive) {
                                    store.deleteNetworkBreakpointRule(id: rule.id)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(10)
                            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                                    .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                            )
                        }
                    }
                }
            }
        }
    }

    // MARK: - Tab 4: Throttling

    private var throttlingTabContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("在代理转发层精准注入网络延迟与带宽上限，验证 App 弱网 Loading、重试与超时兜底表现。")
                .font(AppFont.captionRegular)
                .foregroundStyle(.secondary)

            VStack(spacing: 6) {
                ForEach(NetworkThrottlingProfile.allCases) { profile in
                    let selected = capture.throttlingProfile == profile
                    Button {
                        capture.throttlingProfile = profile
                        store.syncAllNetworkProxyRules()
                        store.showToast(profile == .disabled ? "已关闭弱网限速，恢复正常网速" : "已开启弱网模拟：\(profile.title)")
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selected ? store.accentPalette.color : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(profile.title)
                                    .font(selected ? AppFont.bodySemibold : AppFont.body)
                                    .foregroundStyle(.primary)
                            }
                            Spacer()
                            if profile != .disabled {
                                Text("+\(profile.addedLatencyMs)ms")
                                    .font(AppFont.code(11))
                                    .foregroundStyle(.orange)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            selected ? store.accentPalette.color.opacity(colorScheme == .dark ? 0.16 : 0.10) : Color.primary.opacity(0.03),
                            in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                                .strokeBorder(selected ? store.accentPalette.color.opacity(0.45) : AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            Toggle(isOn: Binding(
                get: { capture.throttlingScopedToPinnedDomains },
                set: { val in
                    capture.throttlingScopedToPinnedDomains = val
                    store.syncAllNetworkProxyRules()
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("仅对「置顶关注域名」生效（推荐）")
                        .font(AppFont.caption)
                    Text(store.networkPinnedDomains.isEmpty
                         ? "当前暂无置顶域名；开启后需先在左侧域名树右键置顶目标业务域名，否则对全部域名生效。"
                         : "当前将仅限速：\(store.networkPinnedDomains.joined(separator: "、"))，不拖慢手机其他日常应用。")
                        .font(AppFont.micro)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.checkbox)
            .padding(.top, 4)

            Spacer()
        }
    }

    private func emptyRuleCard(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: icon)
                .font(.system(size: 26))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(AppFont.bodySemibold)
            Text(subtitle)
                .font(AppFont.captionRegular)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
    }

    private func exportBundle() {
        guard let data = store.exportNetworkRuleBundleData() else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "ipa-builder-network-rules.json"
        if panel.runModal() == .OK, let url = panel.url {
            store.saveNetworkFile(to: url) { data }
        }
    }

    private func importBundle() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) {
            if let res = store.importNetworkRuleBundleData(data) {
                store.showToast("导入成功：新增 \(res.mocks) 条 Mock、\(res.maps) 条 Map Remote、\(res.breakpoints) 条断点规则")
            } else {
                store.showToast("规则包格式无效，请选择 IPA Builder 导出的 JSON 规则文件", isError: true)
            }
        }
    }
}

// MARK: - Map Remote 域名映射编辑器弹窗

struct NetworkMapRemoteEditorSheet: View {
    @State var rule: NetworkMapRemoteRule
    let onSave: (NetworkMapRemoteRule) -> Void
    let onCancel: () -> Void

    @State private var portInput: String

    init(rule: NetworkMapRemoteRule, onSave: @escaping (NetworkMapRemoteRule) -> Void, onCancel: @escaping () -> Void) {
        _rule = State(initialValue: rule)
        _portInput = State(initialValue: rule.targetPort.map(String.init) ?? "")
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("编辑 Map Remote 环境映射规则")
                    .font(AppFont.sectionTitle)
                Spacer()
                Toggle("启用", isOn: $rule.isEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            HStack(spacing: 6) {
                Text("快捷预设：")
                    .font(AppFont.caption)
                    .foregroundStyle(.secondary)
                Button("指向本机 127.0.0.1:8080") {
                    rule.targetScheme = "http"
                    rule.targetHost = "127.0.0.1"
                    portInput = "8080"
                    rule.targetPort = 8080
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button("指向本机 127.0.0.1:3000") {
                    rule.targetScheme = "http"
                    rule.targetHost = "127.0.0.1"
                    portInput = "3000"
                    rule.targetPort = 3000
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 9) {
                GridRow {
                    Text("规则名称").frame(width: 78, alignment: .leading)
                    TextField("例如：线上接口切本地联调", text: $rule.name)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("源域名")
                    TextField("例如 api.prod.com 或 *.prod.com", text: $rule.sourceHostPattern)
                        .textFieldStyle(.roundedBorder)
                        .font(AppFont.monoSmall)
                }
                GridRow {
                    Text("源路径")
                    TextField("* 或 /api/v2/*", text: $rule.sourcePathPattern)
                        .textFieldStyle(.roundedBorder)
                        .font(AppFont.monoSmall)
                }
                GridRow {
                    Text("目标服务")
                    HStack(spacing: 8) {
                        Picker("", selection: $rule.targetScheme) {
                            Text("http").tag("http")
                            Text("https").tag("https")
                        }
                        .labelsHidden()
                        .frame(width: 78)

                        TextField("目标主机，如 127.0.0.1 或 test.api.com", text: $rule.targetHost)
                            .textFieldStyle(.roundedBorder)
                            .font(AppFont.monoSmall)

                        TextField("端口(可选)", text: $portInput)
                            .textFieldStyle(.roundedBorder)
                            .font(AppFont.monoSmall)
                            .frame(width: 82)
                            .onChange(of: portInput) { _, val in
                                let clean = val.trimmingCharacters(in: .whitespacesAndNewlines)
                                rule.targetPort = Int(clean)
                            }
                    }
                }
                GridRow {
                    Text("路径前缀")
                    TextField("留空保持原路径，例如 /staging", text: $rule.targetPathPrefix)
                        .textFieldStyle(.roundedBorder)
                        .font(AppFont.monoSmall)
                }
            }
            .font(AppFont.body)

            if let preview = rule.rewriteURL(path: "/api/v1/demo", query: "page=1") {
                HStack(spacing: 6) {
                    Text("转发预览：")
                        .font(AppFont.micro)
                        .foregroundStyle(.secondary)
                    Text(preview.urlString)
                        .font(AppFont.code(11))
                        .foregroundStyle(.purple)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.purple.opacity(0.08), in: RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous))
            }

            HStack {
                Spacer()
                Button("取消", action: onCancel)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
                Button("保存映射规则") {
                    onSave(rule)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(rule.sourceHostPattern.trimmingCharacters(in: .whitespaces).isEmpty || rule.targetHost.trimmingCharacters(in: .whitespaces).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 560)
    }
}
