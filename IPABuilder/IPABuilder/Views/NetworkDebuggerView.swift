import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 独立全屏「网络抓包与接口联调工作台」（对标 Charles / Proxyman 桌面专业体验）
/// 产品定位：
/// 1. 100% 独立于 USB 真机与具体工程：不插线、不导入源码也能抓取任意局域网 iPhone / iPad / 模拟器 HTTP 与 HTTPS 流量；
/// 2. 经典三区布局：可折叠左侧「域名结构树」 + 中间 60fps 5 列请求瀑布流 + 右侧「概览 / 请求 / 响应」语法高亮检查器；
/// 3. 零门槛配置体验：顶部清晰分离「服务器」与「端口」两个独立胶囊（支持改端口），内置图文对照向导、扫码/隔空投送证书与一键本机自测；
/// 4. 严格合规：纯内存环形保留最近 2,000 条记录，默认直连放行苹果/银行/微信/支付宝域名，导出的 HAR 与缺陷单自动脱敏。
struct NetworkDebuggerView: View {
    @Environment(\.openWindow) private var openWindow
    @Bindable var store: AppStore
    var standalone = false
    @State private var conversion = ModelSampleConversion()
    @State private var modelPanel: CaptureModelPanel

    init(store: AppStore, standalone: Bool = false, modelPanel: CaptureModelPanel? = nil,
         initialTab: InspectorTab = .response) {
        self.store = store
        self.standalone = standalone
        _modelPanel = State(initialValue: modelPanel ?? CaptureModelPanel())
        _inspectorTab = State(initialValue: initialTab)
    }
    @Environment(\.colorScheme) private var colorScheme

    @State private var showDomainSidebar = true
    @State private var showInspectorSidebar = true
    @State private var setupGuideDraft: SheetDraft<SetupGuideTab>?
    @State private var showInlineOnboardingCard = true
    @State private var rulesTab: NetworkRulesCenterSheet.RulesTab?
    @State private var editingMockRule: NetworkMockRule? = nil
    @State private var editingMapRemoteRule: NetworkMapRemoteRule? = nil
    @State private var showBypassSheet = false
    @State private var newBypassHost = ""
    @State private var customPortDraft: SheetDraft<String>?
    @State private var showMarkerPrompt = false
    @State private var markerLabelInput = ""

    @State private var inspectorTab: InspectorTab
    @State private var responseSearchQuery = ""
    @State private var headerSearchQuery = ""
    @State private var responseMatchCount = 0
    @State private var responseActiveMatchIndex = 0
    @State private var responseViewMode: ResponseViewMode = .pretty
    @State private var wrapBodyLines = true
    @State private var domainSearchQuery = ""
    @State private var domainViewMode: DomainViewMode = .list
    @State private var expandedTreeHosts: Set<String> = []
    @State private var showMutedDomainsSection = false
    @State private var isInstallingSimCert = false
    @State private var showCertSecurityExplain = false
    @State private var isDropTargetNetworkFile = false

    private struct JWTInspectorPayload: Identifiable {
        let id = UUID()
        let tokens: [DecodedJWTToken]
    }

    @State private var jwtInspectorPayload: JWTInspectorPayload? = nil
    @State private var diffTargetEntry: NetworkCaptureEntry? = nil

    @FocusState private var focusedSearchField: SearchFieldFocus?
    @AppStorage("networkInspectorFontSize") private var codeFontSize: Double = 13.5
    @AppStorage("networkInspectorShowLineNumbers") private var showLineNumbers: Bool = true

    private enum SearchFieldFocus: Hashable {
        case waterfall
        case responseBody
    }

    private enum DomainViewMode: String, CaseIterable, Identifiable {
        case list = "列表"
        case tree = "路径树"
        var id: String { rawValue }
    }

    private enum SetupGuideTab: String, CaseIterable, Identifiable {
        case iPhone = "iPhone 真机（Wi-Fi）"
        case simulator = "Xcode 模拟器"
        var id: String { rawValue }
    }

    private static let minCodeFontSize: Double = 11.0
    private static let maxCodeFontSize: Double = 20.0
    private static let defaultCodeFontSize: Double = 13.5

    private var clampedCodeFontSize: Double {
        min(Self.maxCodeFontSize, max(Self.minCodeFontSize, codeFontSize))
    }

    private var formattedFontSizeLabel: String {
        let rounded = (clampedCodeFontSize * 2).rounded() / 2
        if rounded.truncatingRemainder(dividingBy: 1) == 0 {
            return String(Int(rounded))
        }
        return String(format: "%.1f", rounded)
    }

    enum ResponseViewMode: String, Identifiable {
        case image = "图片"
        case pretty = "美化"
        case tree = "树状"
        case raw = "原始"
        case hex = "Hex"

        static func available(for kind: NetworkCaptureStore.DecodedBodyKind, isJSON: Bool) -> [Self] {
            switch kind {
            case .empty: return []
            case .binary: return [.hex]
            case .image: return [.image, .hex]
            default: return isJSON ? [.pretty, .tree, .raw, .hex] : [.pretty, .raw, .hex]
            }
        }

        var id: String { rawValue }
    }

    @State private var isRunningSelfTest = false
    @State private var selfTestResult: (succeeded: Bool, message: String)? = nil

    @State private var editingReplayEntry: NetworkCaptureEntry? = nil
    @State private var pendingRuleEditAfterCenterDismiss: PendingRuleEditorTarget? = nil

    private enum PendingRuleEditorTarget {
        case mock(NetworkMockRule)
        case mapRemote(NetworkMapRemoteRule)
    }

    enum InspectorTab: String, CaseIterable, Identifiable {
        case overview = "概览"
        case request = "请求"
        case response = "响应"
        case headers = "头部"
        var id: String { rawValue }
    }

    private static let methodOptions = ["ALL", "GET", "POST", "PUT", "DELETE", "PATCH"]

    private var capture: NetworkCaptureStore { store.networkCapture }

    private var projectDomains: [String] {
        store.projectFocusDomains(for: store.selectedProjectID)
    }

    private var filteredEntries: [NetworkCaptureEntry] {
        capture.filteredEntries(projectDomains: projectDomains, mutedDomains: store.networkMutedDomains)
    }

    private var domainSummaries: [(host: String, count: Int, errorCount: Int)] {
        modelPanel.domains ?? capture.domainSummaries()
    }

    private var enabledMockRules: [NetworkMockRule] {
        store.networkMockRules.filter(\.isEnabled)
    }

    private var enabledMapRemoteRules: [NetworkMapRemoteRule] {
        store.networkMapRemoteRules.filter(\.isEnabled)
    }

    private var activeRulesTotalCount: Int {
        enabledMockRules.count + enabledMapRemoteRules.count
    }

    private var shouldShowInlineOnboarding: Bool {
        showInlineOnboardingCard && !capture.hasReceivedFirstTraffic && capture.entries.isEmpty
    }

    var body: some View {
        @Bindable var panel = modelPanel
        GeometryReader { viewport in
            VStack(spacing: 10) {
                topControlBar(compact: viewport.size.width < 1100)

                if hasAnySmartStatusNotice {
                    smartStatusStrip
                }

                if shouldShowInlineOnboarding {
                    compactOnboardingCard
                }

                HStack(spacing: 10) {
                    if showDomainSidebar {
                        domainStructureSidebar
                            .frame(width: viewport.size.width < 970 ? 144 : 200)
                    }

                    if showInspectorSidebar {
                        if viewport.size.width < 970 && showDomainSidebar {
                            waterfallColumn(compact: true).frame(width: max(222, viewport.size.width - 552))
                            inspectorColumn.frame(maxWidth: .infinity)
                        } else {
                            HSplitView {
                                GeometryReader { pane in
                                    waterfallColumn(compact: false)
                                        .frame(width: max(0, pane.size.width - 5), height: pane.size.height)
                                }
                                .frame(minWidth: 340, idealWidth: 400)
                                GeometryReader { pane in
                                    inspectorColumn
                                        .frame(width: max(0, pane.size.width - 5), height: pane.size.height)
                                        .padding(.leading, 5)
                                }
                                .frame(minWidth: 380, idealWidth: 450)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else {
                        waterfallColumn(compact: false)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(12)
            .frame(width: viewport.size.width, height: viewport.size.height, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // 专业键盘快捷键层（不与全局 ⌘K / ⌘R / ⌘[ 冲突）
            ZStack {
                Button("") { focusedSearchField = .waterfall }
                    .keyboardShortcut("f", modifiers: .command)
                Button("") {
                    inspectorTab = .response
                    focusedSearchField = .responseBody
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                Button("") {
                    Task { await capture.replaySelectedEntry() }
                }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(capture.selectedEntry?.canReplay != true || capture.isReplaying)
                Button("") {
                    codeFontSize = min(Self.maxCodeFontSize, clampedCodeFontSize + 1.0)
                }
                .keyboardShortcut("=", modifiers: .command)
                Button("") {
                    codeFontSize = max(Self.minCodeFontSize, clampedCodeFontSize - 1.0)
                }
                .keyboardShortcut("-", modifiers: .command)
                Button("") {
                    codeFontSize = Self.defaultCodeFontSize
                }
                .keyboardShortcut("0", modifiers: .command)
            }
            .opacity(0.001)
            .allowsHitTesting(false)
        }
        .onDisappear { conversion.cancel() }
        .sheet(item: $panel.active, onDismiss: modelPanel.resumeList) { draft in
            JSONModelGeneratorSheet(jsonText: draft.text, suggestedRootName: draft.root,
                onCopyToast: { _ in }, onClose: { modelPanel.active = nil }, workspaceStore: store,
                captureDraft: draft, hostSize: modelPanel.bounds, saveCapture: { modelPanel.saved = $0 })
                .preferredColorScheme(store.resolvedColorScheme)
                .interactiveDismissDisabled()
        }
        .onChange(of: capture.selectedEntryID) { _, _ in
            responseSearchQuery = ""
            headerSearchQuery = ""
            responseMatchCount = 0
            responseActiveMatchIndex = 0
            // 十六进制展开成本随响应大小增长，仅对主动选择的请求生效。
            if responseViewMode == .hex { responseViewMode = .pretty }
        }
        .onChange(of: responseSearchQuery) { _, _ in
            responseActiveMatchIndex = 0
        }
        .sheet(item: $setupGuideDraft) { draft in
            setupGuideSheet(draft)
                .environment(\.colorScheme, store.resolvedColorScheme)
                .preferredColorScheme(store.resolvedColorScheme)
        }
        .sheet(item: $customPortDraft) { draft in
            customPortSheet(draft)
                .environment(\.colorScheme, store.resolvedColorScheme)
                .preferredColorScheme(store.resolvedColorScheme)
        }
        .sheet(item: $editingMockRule) { rule in
            NetworkMockRuleEditorSheet(
                rule: rule,
                onSave: { updated in
                    store.saveNetworkMockRule(updated)
                    editingMockRule = nil
                    store.showToast("已保存本地 Mock 规则「\(updated.name)」")
                },
                onCancel: { editingMockRule = nil }
            )
            .environment(\.colorScheme, store.resolvedColorScheme)
            .preferredColorScheme(store.resolvedColorScheme)
        }
        .sheet(item: $editingMapRemoteRule) { rule in
            NetworkMapRemoteEditorSheet(
                rule: rule,
                onSave: { updated in
                    store.saveNetworkMapRemoteRule(updated)
                    editingMapRemoteRule = nil
                    store.showToast("已保存 Map Remote 映射「\(updated.name)」")
                },
                onCancel: { editingMapRemoteRule = nil }
            )
            .environment(\.colorScheme, store.resolvedColorScheme)
            .preferredColorScheme(store.resolvedColorScheme)
        }
        .sheet(item: $editingReplayEntry) { entry in
            NetworkEditReplaySheet(
                entry: entry,
                onSend: { method, url, headers, body in
                    editingReplayEntry = nil
                    Task {
                        await capture.replayEditedRequest(method: method, urlString: url, headers: headers, bodyText: body)
                        store.showToast("已发送修改后的请求")
                    }
                },
                onCancel: { editingReplayEntry = nil }
            )
            .environment(\.colorScheme, store.resolvedColorScheme)
            .preferredColorScheme(store.resolvedColorScheme)
        }
        .sheet(item: $rulesTab, onDismiss: {
            guard let target = pendingRuleEditAfterCenterDismiss else { return }
            pendingRuleEditAfterCenterDismiss = nil
            switch target {
            case .mock(let rule):
                editingMockRule = rule
            case .mapRemote(let rule):
                editingMapRemoteRule = rule
            }
        }) { tab in
            NetworkRulesCenterSheet(
                store: store,
                initialTab: tab,
                onEditMock: { rule in
                    pendingRuleEditAfterCenterDismiss = .mock(rule)
                    rulesTab = nil
                },
                onEditMapRemote: { rule in
                    pendingRuleEditAfterCenterDismiss = .mapRemote(rule)
                    rulesTab = nil
                },
                onClose: { rulesTab = nil }
            )
            .environment(\.colorScheme, store.resolvedColorScheme)
            .preferredColorScheme(store.resolvedColorScheme)
        }

        .sheet(item: $jwtInspectorPayload) { payload in
            JWTInspectorSheet(
                tokens: payload.tokens,
                onCopyToast: { msg in store.showToast(msg) },
                onClose: { jwtInspectorPayload = nil }
            )
            .environment(\.colorScheme, store.resolvedColorScheme)
            .preferredColorScheme(store.resolvedColorScheme)
        }
        .sheet(item: $diffTargetEntry) { target in
            if let base = capture.diffBaselineEntry {
                NetworkRequestDiffSheet(
                    baseline: base,
                    target: target,
                    maskSensitiveHeaders: capture.maskSensitiveHeaders,
                    onClose: { diffTargetEntry = nil }
                )
                .environment(\.colorScheme, store.resolvedColorScheme)
                .preferredColorScheme(store.resolvedColorScheme)
            }
        }
        .sheet(isPresented: $showBypassSheet) {
            bypassDomainsSheet
                .environment(\.colorScheme, store.resolvedColorScheme)
                .preferredColorScheme(store.resolvedColorScheme)
        }
        .sheet(isPresented: $showMarkerPrompt) {
            VStack(alignment: .leading, spacing: 12) {
                Text("插入测试节点标记")
                    .font(AppFont.sectionTitle)
                Text("在瀑布流中插入一条醒目分界线，方便回溯「点击下单前 / 后」分别触发了哪些接口。")
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TextField("例如：提交订单", text: $markerLabelInput)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("取消") { showMarkerPrompt = false }
                        .buttonStyle(.bordered)
                        .keyboardShortcut(.cancelAction)
                    Button("插入标记") {
                        capture.addTimelineMarker(label: markerLabelInput)
                        markerLabelInput = ""
                        showMarkerPrompt = false
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(18)
            .frame(width: 380)
            .environment(\.colorScheme, store.resolvedColorScheme)
            .preferredColorScheme(store.resolvedColorScheme)
        }
    }

    // MARK: - 顶部控制条

    private func changePort(to port: UInt16) async {
        let changed = await capture.switchPort(to: port, mockRules: store.networkMockRules,
                                               mapRemoteRules: store.networkMapRemoteRules,
                                               bypassDomains: store.networkBypassDomains,
                                               pinnedDomains: store.networkPinnedDomains)
        if changed {
            store.showToast("当前代理端口为 \(String(capture.listenPort))")
        } else {
            store.showToast(capture.lastError ?? "端口未切换，请等待当前操作完成", isError: true)
        }
    }

    private func topControlBar(compact: Bool) -> some View {
        let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 7)) : AnyLayout(HStackLayout(spacing: 6))
        return SurfaceCard(padding: 10) {
            layout {
                HStack(spacing: 6) {
                    // 【左区 · 引擎态】启停 + 暂停 + 融合式「服务器 IP | 端口」双段联动胶囊
                    Button {
                        Task {
                            if capture.isRunning {
                                await capture.stopProxy()
                            } else {
                                await capture.startProxy(
                                    mockRules: store.networkMockRules,
                                    mapRemoteRules: store.networkMapRemoteRules,
                                    bypassDomains: store.networkBypassDomains,
                                    pinnedDomains: store.networkPinnedDomains
                                )
                                if capture.isRunning {
                                    store.activityCenter.record(
                                        category: .network,
                                        status: .succeeded,
                                        title: "网络抓包代理已启动",
                                        detail: "服务器 \(capture.activeIPAddress) · 端口 \(String(capture.listenPort))"
                                    )
                                }
                            }
                        }
                    } label: {
                        if capture.isStarting || capture.isStopping {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text(capture.isStopping ? "停止中…" : "启动中…")
                            }
                        } else {
                            Label(
                                capture.isRunning ? "停止抓包" : "开启抓包",
                                systemImage: capture.isRunning ? "stop.circle.fill" : "antenna.radiowaves.left.and.right"
                            )
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(capture.proxyBusy)
                    .tint(capture.isRunning ? .red : store.accentPalette.color)
                    .controlSize(.small)
                    .fixedSize()

                    if capture.isRunning {
                        Button {
                            capture.isCapturePaused.toggle()
                            store.showToast(capture.isCapturePaused ? "已暂停记录（手机仍可正常联网）" : "已恢复实时抓包记录")
                        } label: {
                            Image(systemName: capture.isCapturePaused ? "play.fill" : "pause.fill")
                        }
                        .buttonStyle(.bordered)
                        .tint(capture.isCapturePaused ? .orange : nil)
                        .controlSize(.small)
                        .fixedSize()
                        .help(capture.isCapturePaused ? "继续记录新请求（当前已暂停）" : "暂停记录列表（不断开手机网络，方便从容排查）")
                    }

                    // 融合双段地址胶囊（左半：点击复制 IP / 下拉切网卡；右半：点击复制端口 / 下拉改端口）
                    HStack(spacing: 0) {
                        Button {
                            ClipboardHelper.copy(capture.activeIPAddress)
                            store.showToast("已复制服务器地址 \(capture.activeIPAddress)")
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(capture.isRunning ? Color.green : Color.secondary.opacity(0.45))
                                    .frame(width: 6.5, height: 6.5)
                                Text(verbatim: capture.activeIPAddress)
                                    .font(AppFont.code(11.5, weight: .semibold))
                                    .monospacedDigit()
                            }
                            .padding(.leading, 8)
                            .padding(.trailing, 4)
                            .padding(.vertical, 4.5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("服务器地址（点击复制，填入手机 Wi-Fi 代理「服务器」栏）")

                        Menu {
                            Button("复制服务器地址：\(capture.activeIPAddress)") {
                                ClipboardHelper.copy(capture.activeIPAddress)
                                store.showToast("已复制服务器地址 \(capture.activeIPAddress)")
                            }
                            Divider()
                            ForEach(capture.availableInterfaces) { iface in
                                Button {
                                    capture.selectedInterfaceID = iface.id
                                } label: {
                                    Text("\(iface.id == capture.selectedInterface?.id ? "✓ " : "")\(iface.ipAddress) · \(iface.displayName)")
                                }
                            }
                            Divider()
                            Button("重新识别局域网网卡") {
                                capture.refreshLANInterfaces()
                            }
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 4.5)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("切换局域网网卡")

                        Rectangle()
                            .fill(AppBorder.innerWell(for: colorScheme))
                            .frame(width: AppStroke.hairline, height: 14)
                            .padding(.horizontal, 2)

                        Button {
                            ClipboardHelper.copy(String(capture.listenPort))
                            store.showToast("已复制端口号 \(String(capture.listenPort))")
                        } label: {
                            Text(verbatim: ":\(String(capture.listenPort))")
                                .font(AppFont.code(11.5, weight: .semibold))
                                .monospacedDigit()
                                .padding(.leading, 4)
                                .padding(.trailing, 3)
                                .padding(.vertical, 4.5)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("监听端口（点击复制，填入手机 Wi-Fi 代理「端口」栏）")

                        Menu {
                            ForEach([UInt16(8888), 8889, 9090, 9999], id: \.self) { port in
                                Button("\(capture.listenPort == port ? "✓ " : "")使用端口 \(String(port))") {
                                    Task {
                                        await changePort(to: port)
                                    }
                                }
                            }
                            Divider()
                            Button("自定义端口…") {
                                customPortDraft = SheetDraft(String(capture.listenPort))
                            }
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.trailing, 7)
                                .padding(.leading, 2)
                                .padding(.vertical, 4.5)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .disabled(capture.proxyBusy)
                        .help("更换代理监听端口")
                    }
                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                            .strokeBorder(AppBorder.controlIdle(for: colorScheme), lineWidth: AppStroke.hairline)
                    )
                    .fixedSize()

                    // 【中区 · 工作模式】HTTPS 明文 + 本机/模拟器一键代理托管 + 弱网限速
                    httpsMenu

                    Button {
                        Task {
                            if !capture.isRunning && capture.shouldEnableSystemProxy {
                                await capture.startProxy(
                                    mockRules: store.networkMockRules,
                                    mapRemoteRules: store.networkMapRemoteRules,
                                    bypassDomains: store.networkBypassDomains,
                                    pinnedDomains: store.networkPinnedDomains
                                )
                            }
                            let res = await capture.setSystemProxy(enabled: capture.shouldEnableSystemProxy)
                            store.showToast(res.message, isError: !res.succeeded)
                        }
                    } label: {
                        if capture.isTogglingSystemProxy {
                            HStack(spacing: 4) {
                                ProgressView().controlSize(.mini)
                                Text("切换中")
                                    .font(AppFont.caption)
                            }
                        } else {
                            Label(
                                capture.needsProxyRestore ? "重试还原" : (capture.systemProxyEnabled ? "本机代理中" : "本机代理"),
                                systemImage: capture.systemProxyEnabled ? "laptopcomputer.and.iphone" : "macbook.and.iphone"
                            )
                            .font(AppFont.caption)
                        }
                    }
                    .buttonStyle(.bordered)
                    .tint(capture.systemProxyEnabled ? store.accentPalette.color : nil)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(capture.proxyBusy)
                    .help("一键托管 macOS 系统与 Xcode iOS 模拟器代理（停止抓包或退出软件时自动无损还原）")

                    Menu {
                        ForEach(NetworkThrottlingProfile.allCases) { profile in
                            Button {
                                capture.throttlingProfile = profile
                                store.syncAllNetworkProxyRules()
                                store.showToast(profile == .disabled ? "已恢复正常网速" : "已开启弱网模拟：\(profile.title)")
                            } label: {
                                Text("\(capture.throttlingProfile == profile ? "✓ " : "")\(profile.title)")
                            }
                        }
                        Divider()
                        Button("高级弱网与作用域设置…") {
                            rulesTab = .throttling
                        }
                    } label: {
                        Label(
                            capture.throttlingProfile == .disabled ? "弱网" : capture.throttlingProfile.shortTitle,
                            systemImage: capture.throttlingProfile == .disabled ? "gauge.with.dots.needle.33percent" : "tortoise.fill"
                        )
                        .font(AppFont.caption)
                    }
                    .menuStyle(.borderlessButton)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        capture.throttlingProfile == .disabled ? Color.primary.opacity(0.045) : Color.orange.opacity(0.16),
                        in: RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                            .strokeBorder(
                                capture.throttlingProfile == .disabled ? AppBorder.controlIdle(for: colorScheme) : Color.orange.opacity(0.42),
                                lineWidth: AppStroke.hairline
                            )
                    )
                    .foregroundStyle(capture.throttlingProfile == .disabled ? Color.primary : Color.orange)
                    .fixedSize()
                    .help("弱网与延迟限速模拟（支持 4G / 3G / 2G / 超时演练）")

                }
                if !compact { Spacer(minLength: 4) }
                HStack(spacing: 6) {
                    // 【右区 · 工具与视图】连接向导 + 统一规则中心 + 打标记 + 清空 + 左右栏 + 更多
                    Button {
                        setupGuideDraft = SheetDraft(.iPhone)
                    } label: {
                        Label("向导", systemImage: "qrcode.viewfinder")
                            .font(AppFont.caption)
                    }
                    .buttonStyle(.bordered)
                    .tint(!capture.hasReceivedFirstTraffic ? store.accentPalette.color : nil)
                    .controlSize(.small)
                    .fixedSize()
                    .help("打开真机 / 模拟器连接配置向导与通道自测")

                    Button {
                        rulesTab = .mock
                    } label: {
                        Label(
                            activeRulesTotalCount == 0 ? "规则" : "规则 (\(activeRulesTotalCount))",
                            systemImage: "wand.and.stars"
                        )
                        .font(AppFont.caption)
                    }
                    .buttonStyle(.bordered)
                    .tint(activeRulesTotalCount == 0 ? nil : .purple)
                    .controlSize(.small)
                    .fixedSize()
                    .help("打开联调规则中心（本地 Mock · Map Remote 环境映射 · 弱网 · 规则包导入导出）")

                    Button {
                        showMarkerPrompt = true
                    } label: {
                        Image(systemName: "flag")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                    .help("插入测试操作节点标记线 (⇧⌘M)")

                    if !capture.entries.isEmpty {
                        if capture.starredIDs.isEmpty {
                            Button {
                                capture.clearEntries(keepStarred: false)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize()
                            .help("清空当前抓包记录")
                        } else {
                            Menu {
                                Button("清空（保留 \(capture.starredIDs.count) 条标星收藏）") {
                                    capture.clearEntries(keepStarred: true)
                                }
                                Button("全部清空（含标星项）", role: .destructive) {
                                    capture.clearEntries(keepStarred: false)
                                }
                            } label: {
                                Image(systemName: "trash")
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 4)
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                                    .strokeBorder(AppBorder.controlIdle(for: colorScheme), lineWidth: AppStroke.hairline)
                            )
                            .fixedSize()
                            .help("清空记录（可选择保留已标星收藏项）")
                        }
                    }

                    if compact { Spacer(minLength: 6) }
                    HStack(spacing: 4) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                showDomainSidebar.toggle()
                            }
                        } label: {
                            Image(systemName: "sidebar.left")
                        }
                        .buttonStyle(.bordered)
                        .tint(showDomainSidebar ? store.accentPalette.color : nil)
                        .controlSize(.small)
                        .fixedSize()
                        .help(showDomainSidebar ? "收起左侧域名结构树" : "展开左侧域名结构树")

                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                showInspectorSidebar.toggle()
                            }
                        } label: {
                            Image(systemName: "sidebar.right")
                        }
                        .buttonStyle(.bordered)
                        .tint(showInspectorSidebar ? store.accentPalette.color : nil)
                        .controlSize(.small)
                        .fixedSize()
                        .help(showInspectorSidebar ? "收起右侧详情检查器" : "展开右侧详情检查器")
                    }

                    Button { showGenerator(modelPanel.saved ?? CaptureModelDraft()) } label: {
                        Label(modelPanel.saved == nil ? "模型生成器" : "继续模型草稿", systemImage: "curlybraces.square")
                    }
                    .controlSize(.small).fixedSize()
                    .help("在当前窗口编辑模型。也可在请求或响应中点击「生成模型」。")

                    Menu {
                        if !standalone { Button("独立抓包窗口") { openWindow(id: "network-workbench") } }
                        Divider()
                        Button("导入标准 .har 抓包文件…") {
                            importHARFile()
                        }
                        Button("导出脱敏 HAR（不含正文）…") {
                            exportRedactedHARFile()
                        }
                        .disabled(capture.entries.isEmpty)
                        Divider()
                        Button("一键检测本机代理通道") {
                            setupGuideDraft = SheetDraft(.iPhone)
                            Task { await runSelfTest() }
                        }
                        Button("显示 / 隐藏顶部快速引导") {
                            showInlineOnboardingCard.toggle()
                        }
                        Divider()
                        Button("管理直连放行域名（绕过清单）") {
                            showBypassSheet = true
                        }
                        if !store.networkMutedDomains.isEmpty {
                            Button("恢复全部已静音域名（\(store.networkMutedDomains.count)）") {
                                store.clearAllMutedCaptureDomains()
                            }
                        }
                        Button("导出本机联调证书 (.cer)") {
                            exportCertFile()
                        }
                        Divider()
                        Button("重置本机联调根证书") {
                            Task {
                                let res = await capture.resetLocalCA()
                                store.showToast(res.message, isError: !res.succeeded)
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 13.5))
                            .padding(.horizontal, 4)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - 左侧 Charles / Proxyman 风格「域名与路径结构树（支持 Focus 聚焦 + Mute 静音）」

    private var domainStructureSidebar: some View {
        SurfaceCard(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Text("视图与域名")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        domainViewMode = (domainViewMode == .list) ? .tree : .list
                    } label: {
                        Image(systemName: domainViewMode == .tree ? "list.bullet.indent" : "list.bullet")
                            .font(.system(size: 11))
                            .foregroundStyle(domainViewMode == .tree ? store.accentPalette.color : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(domainViewMode == .tree ? "当前：路径树视图（点击切回扁平域名列表）" : "当前：域名列表（点击切为 Charles 风格路径树）")

                    if capture.selectedHostFilter != nil || capture.selectedPathPrefixFilter != nil || capture.focusFilter != .all {
                        Button("重置") {
                            capture.focusFilter = .all
                            capture.selectedHostFilter = nil
                            capture.selectedPathPrefixFilter = nil
                        }
                        .buttonStyle(.link)
                        .font(AppFont.micro)
                    }
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            showDomainSidebar = false
                        }
                    } label: {
                        Image(systemName: "sidebar.left")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("收起左侧域名栏")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)

                AppDivider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        // 1. 快捷视图组
                        VStack(spacing: 3) {
                            sidebarFilterRow(
                                title: "全部请求",
                                icon: "tray.full",
                                tint: store.accentPalette.color,
                                count: capture.totalCapturedCount,
                                isSelected: capture.focusFilter == .all && capture.selectedHostFilter == nil
                            ) {
                                capture.focusFilter = .all
                                capture.selectedHostFilter = nil
                                capture.selectedPathPrefixFilter = nil
                            }

                            sidebarFilterRow(
                                title: "异常请求",
                                icon: "exclamationmark.triangle",
                                tint: .red,
                                count: capture.errorHitCount,
                                isSelected: capture.focusFilter == .errorsOnly && capture.selectedHostFilter == nil
                            ) {
                                capture.focusFilter = .errorsOnly
                                capture.selectedHostFilter = nil
                                capture.selectedPathPrefixFilter = nil
                            }

                            sidebarFilterRow(
                                title: "Mock / 映射",
                                icon: "wand.and.stars",
                                tint: .purple,
                                count: capture.mockedHitCount + capture.mappedRemoteHitCount,
                                isSelected: capture.focusFilter == .mockedOnly && capture.selectedHostFilter == nil
                            ) {
                                capture.focusFilter = .mockedOnly
                                capture.selectedHostFilter = nil
                                capture.selectedPathPrefixFilter = nil
                            }

                            sidebarFilterRow(
                                title: "已标星收藏",
                                icon: "star.fill",
                                tint: .orange,
                                count: capture.starredIDs.count,
                                isSelected: capture.focusFilter == .starredOnly && capture.selectedHostFilter == nil
                            ) {
                                capture.focusFilter = .starredOnly
                                capture.selectedHostFilter = nil
                                capture.selectedPathPrefixFilter = nil
                            }

                            if !projectDomains.isEmpty {
                                sidebarFilterRow(
                                    title: "当前工程域名",
                                    icon: "folder.badge.gearshape",
                                    tint: .teal,
                                    count: capture.count(for: .projectOnly, projectDomains: projectDomains),
                                    isSelected: capture.focusFilter == .projectOnly && capture.selectedHostFilter == nil
                                ) {
                                    capture.focusFilter = .projectOnly
                                    capture.selectedHostFilter = nil
                                    capture.selectedPathPrefixFilter = nil
                                }
                            }
                        }

                        // 2. 置顶关注域名
                        if !store.networkPinnedDomains.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("置顶关注")
                                    .font(AppFont.micro)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                ForEach(store.networkPinnedDomains, id: \.self) { host in
                                    let summary = domainSummaries.first(where: { $0.host.caseInsensitiveCompare(host) == .orderedSame })
                                    domainTreeRow(
                                        host: host,
                                        count: summary?.count ?? 0,
                                        errorCount: summary?.errorCount ?? 0,
                                        isPinned: true,
                                        isMuted: false
                                    )
                                }
                            }
                        }

                        // 3. 捕获到的活跃域名树（自动隐藏已静音噪音域名）
                        let mutedSet = Set(store.networkMutedDomains.map { $0.lowercased() })
                        let activeDomains = domainSummaries.filter { !mutedSet.contains($0.host.lowercased()) }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("捕获域名 (\(activeDomains.count))")
                                    .font(AppFont.micro)
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                            .padding(.horizontal, 6)

                            if activeDomains.count > 5 {
                                HStack(spacing: 5) {
                                    Image(systemName: "magnifyingglass")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                    TextField("筛选域名…", text: $domainSearchQuery)
                                        .textFieldStyle(.plain)
                                        .font(AppFont.micro)
                                    if !domainSearchQuery.isEmpty {
                                        SearchClearButton(text: $domainSearchQuery)
                                    }
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous))
                                .padding(.horizontal, 4)
                                .padding(.bottom, 2)
                            }

                            let visibleDomains: [(host: String, count: Int, errorCount: Int)] = {
                                let q = domainSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !q.isEmpty else { return activeDomains }
                                return activeDomains.filter { $0.host.localizedCaseInsensitiveContains(q) }
                            }()

                            if visibleDomains.isEmpty {
                                Text(activeDomains.isEmpty ? "捕获到请求后将自动按域名归类展示" : "未匹配到「\(domainSearchQuery)」")
                                    .font(AppFont.micro)
                                    .foregroundStyle(.tertiary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 4)
                            } else {
                                ForEach(visibleDomains, id: \.host) { item in
                                    let isPinned = store.networkPinnedDomains.contains {
                                        $0.caseInsensitiveCompare(item.host) == .orderedSame
                                    }
                                    domainTreeRow(
                                        host: item.host,
                                        count: item.count,
                                        errorCount: item.errorCount,
                                        isPinned: isPinned,
                                        isMuted: false
                                    )
                                }
                            }
                        }

                        // 4. 已静音隐藏的噪音域名抽屉
                        if !store.networkMutedDomains.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.14)) {
                                        showMutedDomainsSection.toggle()
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: showMutedDomainsSection ? "chevron.down" : "chevron.right")
                                            .font(.system(size: 9, weight: .semibold))
                                        Text("已静音噪音 (\(store.networkMutedDomains.count))")
                                            .font(AppFont.micro)
                                        Spacer()
                                    }
                                    .foregroundStyle(.tertiary)
                                    .padding(.horizontal, 6)
                                }
                                .buttonStyle(.plain)

                                if showMutedDomainsSection {
                                    ForEach(store.networkMutedDomains, id: \.self) { host in
                                        let summary = domainSummaries.first(where: { $0.host.caseInsensitiveCompare(host) == .orderedSame })
                                        domainTreeRow(
                                            host: host,
                                            count: summary?.count ?? 0,
                                            errorCount: summary?.errorCount ?? 0,
                                            isPinned: false,
                                            isMuted: true
                                        )
                                    }
                                }
                            }
                        }
                    }
                    .padding(10)
                }
            }
        }
    }

    private func sidebarFilterRow(
        title: String,
        icon: String,
        tint: Color,
        count: Int,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(isSelected ? tint : .secondary)
                    .frame(width: 15)
                Text(title)
                    .font(isSelected ? AppFont.caption : AppFont.captionRegular)
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if count > 0 {
                    Text("\(count)")
                        .font(AppFont.code(10.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? tint : .secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                isSelected ? tint.opacity(colorScheme == .dark ? 0.18 : 0.12) : Color.clear,
                in: RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func domainTreeRow(host: String, count: Int, errorCount: Int, isPinned: Bool, isMuted: Bool) -> some View {
        let selected = capture.selectedHostFilter?.caseInsensitiveCompare(host) == .orderedSame && capture.selectedPathPrefixFilter == nil
        let isExpanded = domainViewMode == .tree && expandedTreeHosts.contains(host.lowercased())

        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                if domainViewMode == .tree && !isMuted {
                    Button {
                        let key = host.lowercased()
                        if expandedTreeHosts.contains(key) {
                            expandedTreeHosts.remove(key)
                        } else {
                            expandedTreeHosts.insert(key)
                        }
                    } label: {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isExpanded ? "收起路径" : "展开路径")
                }

                Button {
                    if selected {
                        capture.selectedHostFilter = nil
                        capture.selectedPathPrefixFilter = nil
                    } else {
                        capture.focusFilter = .all
                        capture.selectedHostFilter = host
                        capture.selectedPathPrefixFilter = nil
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isMuted ? "speaker.slash" : (isPinned ? "star.fill" : "globe"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(isMuted ? Color.secondary.opacity(0.55) : (isPinned ? Color.orange : (errorCount > 0 ? Color.red : Color.secondary)))
                            .frame(width: 13)
                        Text(host)
                            .font(AppFont.code(11, weight: selected ? .semibold : .regular))
                            .foregroundStyle(isMuted ? Color.secondary.opacity(0.6) : (selected ? store.accentPalette.readableForeground(for: colorScheme) : Color.primary))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        if errorCount > 0 && !isMuted {
                            Circle().fill(Color.red).frame(width: 5, height: 5)
                        }
                        Text("\(count)")
                            .font(AppFont.code(10))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                    .background(
                        selected ? store.accentPalette.color.opacity(colorScheme == .dark ? 0.18 : 0.12) : Color.clear,
                        in: RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .help("\(host)（共 \(count) 条请求\(errorCount > 0 ? "，\(errorCount) 条异常" : "")）")
            .contextMenu {
                Button(isPinned ? "取消置顶关注" : "置顶关注此域名") {
                    store.togglePinnedCaptureDomain(host)
                }
                Button(isMuted ? "取消静音（恢复显示）" : "静音隐藏此域名（过滤噪音）") {
                    store.toggleMutedCaptureDomain(host)
                }
                Button("创建 Map Remote 环境映射…") {
                    editingMapRemoteRule = NetworkMapRemoteRule(
                        name: "映射 \(host)",
                        sourceHostPattern: host,
                        sourcePathPattern: "*",
                        targetScheme: "http",
                        targetHost: "127.0.0.1",
                        targetPort: 8080
                    )
                }
                Button("按需解密此域名") {
                    capture.decryptionHosts.insert(host.lowercased())
                    capture.sessionBypass.remove(host.lowercased())
                    capture.selectiveHTTPS = true
                    capture.decryptHTTPS = true
                    store.syncAllNetworkProxyRules()
                }
                .disabled(NetworkProxyServer.shouldBypassDecryption(host: host, decryptHTTPS: true, userBypassDomains: store.networkBypassDomains))
                Button("本次抓包直连") { bypassForSession(host) }
                Button("始终直连此域名") {
                    store.addNetworkBypassDomain(host)
                }
                if let pid = store.selectedProjectID {
                    Button("关联到当前工程") {
                        store.addProjectCaptureDomain(host, for: pid)
                    }
                }
                Divider()
                Button("清空此域名下的记录", role: .destructive) {
                    capture.clearEntries(forHost: host)
                }
            }

            if isExpanded {
                let paths = capture.domainPathSummaries(forHost: host)
                ForEach(paths, id: \.prefix) { pItem in
                    let pathSelected = capture.selectedHostFilter?.caseInsensitiveCompare(host) == .orderedSame
                        && capture.selectedPathPrefixFilter?.caseInsensitiveCompare(pItem.prefix) == .orderedSame
                    Button {
                        capture.focusFilter = .all
                        capture.selectedHostFilter = host
                        capture.selectedPathPrefixFilter = pathSelected ? nil : pItem.prefix
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "folder")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                            Text(pItem.prefix)
                                .font(AppFont.code(10.5))
                                .foregroundStyle(pathSelected ? store.accentPalette.readableForeground(for: colorScheme) : .secondary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text("\(pItem.count)")
                                .font(AppFont.code(9.5))
                                .monospacedDigit()
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.leading, 22)
                        .padding(.trailing, 6)
                        .padding(.vertical, 3.5)
                        .background(
                            pathSelected ? store.accentPalette.color.opacity(colorScheme == .dark ? 0.16 : 0.10) : Color.clear,
                            in: RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - 统一单行智能状态胶囊条（Smart Status Strip · 最多占 1 行 32pt，绝不层叠挤压工作区）

    private var httpsMenu: some View {
        Menu {
            Button("仅转发") {
                capture.decryptHTTPS = false
                store.syncAllNetworkProxyRules()
            }
            Button("按需解密（仅选中域名）") {
                capture.decryptHTTPS = true
                capture.selectiveHTTPS = true
                store.syncAllNetworkProxyRules()
                if capture.decryptionHosts.isEmpty { store.showToast("右键域名即可选择需要解密的 HTTPS 请求") }
            }
            Button("全局解密（保留直连规则）") {
                capture.decryptHTTPS = true
                capture.selectiveHTTPS = false
                store.syncAllNetworkProxyRules()
            }
            if !capture.decryptionHosts.isEmpty {
                Menu("移出按需解密列表") {
                    ForEach(capture.decryptionHosts.sorted(), id: \.self) { host in
                        Button(host) {
                            capture.decryptionHosts.remove(host)
                            store.syncAllNetworkProxyRules()
                        }
                    }
                }
            }
            if !capture.sessionBypass.isEmpty {
                Menu("撤销本次直连") {
                    ForEach(capture.sessionBypass.sorted(), id: \.self) { host in
                        Button(host) {
                            capture.sessionBypass.remove(host)
                            store.syncAllNetworkProxyRules()
                        }
                    }
                }
            }
        } label: {
            Text("HTTPS · \(capture.httpsModeTitle)").font(AppFont.caption)
        }
        .fixedSize()
        .controlSize(.small)
        .help("仅影响新连接，已设置的直连规则优先")
    }

    private func bypassForSession(_ host: String) {
        capture.sessionBypass.insert(host.lowercased())
        store.syncAllNetworkProxyRules()
        store.showToast("本次抓包期间该域名的新连接只转发，不解密。可在 HTTPS 菜单撤销。")
    }

    private var frequentTLSFailure: (host: String, count: Int)? {
        guard capture.decryptHTTPS, capture.isRunning else { return nil }
        return capture.frequentTLSFailure(excluding: store.networkBypassDomains + capture.sessionBypass.sorted())
    }

    private var hasAnySmartStatusNotice: Bool {
        let hasErr = !(capture.lastError?.isEmpty ?? true)
        let hasRulesOrThrottle = !enabledMockRules.isEmpty || !enabledMapRemoteRules.isEmpty || capture.throttlingProfile != .disabled
        let hasDiffBase = capture.diffBaselineEntry != nil
        return hasErr || frequentTLSFailure != nil || capture.showStopWiFiReminder || hasRulesOrThrottle || hasDiffBase
    }

    private var smartStatusStrip: some View {
        let hasErr = !(capture.lastError?.isEmpty ?? true)
        let tint: Color = {
            if hasErr || capture.showStopWiFiReminder { return .orange }
            if !enabledMockRules.isEmpty || !enabledMapRemoteRules.isEmpty { return .purple }
            if capture.throttlingProfile != .disabled { return .orange }
            return .blue
        }()

        return HStack(spacing: 8) {
            if let err = capture.lastError, !err.isEmpty {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(err)
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("关闭") { capture.lastError = nil }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            } else if let failure = frequentTLSFailure {
                Image(systemName: "lock.trianglebadge.exclamationmark.fill").foregroundStyle(.orange)
                Text("\(failure.host) 近一分钟内握手失败 \(failure.count) 次")
                    .font(AppFont.captionRegular).lineLimit(1)
                Spacer(minLength: 4)
                Button("本次直连") { bypassForSession(failure.host) }
                    .controlSize(.small).help("后续连接仅转发，不解密此域名的流量")
                Button("证书指引") { setupGuideDraft = SheetDraft(.iPhone) }.controlSize(.small)
            } else if capture.showStopWiFiReminder {
                Image(systemName: "wifi.exclamationmark")
                    .foregroundStyle(.orange)
                Text("代理已停止。请记得在手机「设置 → 无线局域网 → 配置代理」切回「关闭」，避免手机断网。")
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("知道了") { capture.showStopWiFiReminder = false }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            } else {
                // 聚合态：Mock + Map Remote + 弱网 + Diff 基准同屏紧凑呈现
                if !enabledMockRules.isEmpty {
                    StatusPill(text: "Mock 生效 (\(enabledMockRules.count))", tint: .purple)
                }
                if !enabledMapRemoteRules.isEmpty {
                    StatusPill(text: "Map Remote (\(enabledMapRemoteRules.count))", tint: .indigo)
                }
                if capture.throttlingProfile != .disabled {
                    StatusPill(text: "弱网 · \(capture.throttlingProfile.shortTitle)", tint: .orange)
                }
                if let base = capture.diffBaselineEntry {
                    StatusPill(text: "Diff 基准：\(base.method) \(base.path)", tint: .blue)
                }
                Spacer(minLength: 4)
                if capture.diffBaselineEntry != nil {
                    Button("清除基准") { capture.diffBaselineEntryID = nil }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                if !enabledMockRules.isEmpty || !enabledMapRemoteRules.isEmpty || capture.throttlingProfile != .disabled {
                    Button("管理规则") {
                        rulesTab = !enabledMockRules.isEmpty ? .mock : (!enabledMapRemoteRules.isEmpty ? .mapRemote : .throttling)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("一键恢复") {
                        store.disableAllNetworkMockRules()
                        store.disableAllNetworkMapRemoteRules()
                        capture.throttlingProfile = .disabled
                        store.syncAllNetworkProxyRules()
                        store.showToast("已恢复正常网络转发")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(tint)
                    .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(tint.opacity(colorScheme == .dark ? 0.14 : 0.09), in: RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                .strokeBorder(tint.opacity(0.30), lineWidth: AppStroke.hairline)
        )
    }

    // MARK: - 顶部零门槛快速引导卡片（收到首条真实请求后自动收起）

    private var compactOnboardingCard: some View {
        SurfaceCard(padding: 14) {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 8) {
                        Text("连接设备开始网络抓包")
                            .font(AppFont.sectionTitle)
                        connectivityStatusPill
                        Spacer()
                        Button("配置向导与诊断") {
                            setupGuideDraft = SheetDraft(.iPhone)
                        }
                        .buttonStyle(.link)
                        .font(AppFont.caption)

                        Button {
                            showInlineOnboardingCard = false
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("暂时收起引导（可点击右上角「向导」重新打开）")
                    }

                    HStack(alignment: .top, spacing: 10) {
                        stepTile(
                            number: "1",
                            title: "配置 Wi-Fi 代理",
                            body: "与 Mac 连接同一 Wi-Fi，进入「设置 › 无线局域网 › 当前网络 ⓘ › 配置代理 › 手动」，依次填写：\n服务器：\(capture.activeIPAddress)  ·  端口：\(String(capture.listenPort))，保存生效。"
                        )
                        stepTile(
                            number: "2",
                            title: "安装 HTTPS 根证书",
                            body: "使用手机相机扫描右侧二维码，或在 Safari 访问 http://ipa.local 下载描述文件，随后前往「设置」完成安装。"
                        )
                        stepTile(
                            number: "3",
                            title: "信任根证书",
                            body: "前往「设置 › 通用 › 关于本机 › 证书信任设置」，开启 IPA Builder Dev CA 开关，刷新应用即可查看 HTTPS 明文。"
                        )
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }

                VStack(spacing: 6) {
                    if let link = capture.phoneSetupURL {
                        QRCodeImageView(content: link, size: 92)
                    } else {
                        Text("未连接局域网").font(AppFont.caption)
                    }
                    Button("浏览器打开引导页") {
                        openSetupPageInBrowser()
                    }
                    .buttonStyle(.link)
                    .font(AppFont.micro)
                    .help("自动确保代理已启动并在本机浏览器中打开 \(capture.localSetupURLString)")
                    if let certPath = capture.rootCertFilePath, !certPath.isEmpty {
                        NativeSharePickerButton(
                            title: "隔空投送证书",
                            items: [URL(fileURLWithPath: certPath)]
                        )
                        .fixedSize()
                    } else {
                        Button("导出证书") {
                            exportCertFile()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .frame(width: 124)
            }
        }
    }

    private var connectivityStatusPill: some View {
        let info: (text: String, tint: Color) = {
            if !capture.isRunning {
                return ("未开启代理", .secondary)
            }
            if capture.hasReceivedFirstTraffic {
                let ip = capture.connectedClientIPs.last.map { " · \($0)" } ?? ""
                return ("已连通\(ip)", .green)
            }
            if capture.totalAcceptedConnections > 0 {
                let ip = capture.connectedClientIPs.last.map { " (\($0))" } ?? ""
                return ("已收到手机连接\(ip)", .orange)
            }
            return ("监听中 · 等待手机连接", .blue)
        }()
        return StatusPill(text: info.text, tint: info.tint)
    }

    private func stepTile(number: String, title: String, body: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(number)
                    .font(AppFont.code(11, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 18, height: 18)
                    .background(store.accentPalette.color, in: Circle())
                Text(title)
                    .font(AppFont.bodySemibold)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(verbatim: body)
                .font(AppFont.captionRegular)
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
        )
    }

    // MARK: - 中栏：60fps 多列请求瀑布流

    private func waterfallColumn(compact: Bool) -> some View {
        let suspended = modelPanel.visibleCount != nil
        let visible = suspended ? [] : filteredEntries
        let visibleCount = modelPanel.visibleCount ?? visible.lazy.filter { !$0.isMarker }.count
        let chronological = capture.sortColumn == .time && capture.sortDirection == .ascending
        return SurfaceCard(padding: 0) {
            VStack(spacing: 0) {
                // 搜索框 + 方法筛选 + 状态/慢请求筛选 + 内容类型筛选
                VStack(spacing: 7) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            TextField("搜索…", text: Bindable(capture).searchQuery)
                                .textFieldStyle(.plain)
                                .font(AppFont.secondary)
                                .focused($focusedSearchField, equals: .waterfall)
                                .help("支持高级组合筛选，例如：status:500 method:post host:api -cdn（快捷键 ⌘F）")
                            if capture.hasActiveFilters {
                                Button { capture.resetFilters() } label: {
                                    Image(systemName: "line.3.horizontal.decrease.circle.fill")
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(Color.accentColor)
                                .accessibilityLabel("清除全部筛选")
                                .help("清除搜索和全部筛选条件，保留静音规则")
                            }
                            if !capture.searchQuery.isEmpty {
                                SearchClearButton(text: Bindable(capture).searchQuery)
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5.5)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                        )

                        HStack(spacing: 6) {
                            Picker("", selection: Bindable(capture).methodFilter) {
                                ForEach(Self.methodOptions, id: \.self) { m in
                                    Text(m == "ALL" ? "方法" : m).tag(m)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .controlSize(.small)
                            .frame(width: 74)

                            Picker("", selection: Bindable(capture).statusFilter) {
                                ForEach(NetworkStatusFilter.allCases) { f in
                                    Text(f.title).tag(f)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .controlSize(.small)
                            .frame(width: 96)
                        }
                    }

                    // 内容类型快捷筛选条（对标 Chrome DevTools / Proxyman：一键只看 JSON 接口或图片资源）
                    AppFlowLayout(spacing: 5) {
                        ForEach(NetworkContentTypeFilter.allCases) { chip in
                            let active = capture.contentTypeFilter == chip
                            Button {
                                capture.contentTypeFilter = chip
                            } label: {
                                Text(chip.title)
                                    .font(AppFont.caption)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3.5)
                                    .background(
                                        active ? store.accentPalette.color.opacity(colorScheme == .dark ? 0.24 : 0.14) : Color.primary.opacity(0.035),
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(
                                                active ? store.accentPalette.color.opacity(0.45) : AppBorder.innerWell(for: colorScheme),
                                                lineWidth: AppStroke.hairline
                                            )
                                    )
                                    .foregroundStyle(active ? store.accentPalette.readableForeground(for: colorScheme) : .secondary)
                            }
                            .buttonStyle(.plain)
                            .fixedSize()
                        }
                    }

                    if let host = capture.selectedHostFilter {
                        HStack(spacing: 6) {
                            Image(systemName: "line.3.horizontal.decrease.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(store.accentPalette.color)
                            Text("聚焦：\(host)\(capture.selectedPathPrefixFilter ?? "")")
                                .font(AppFont.captionRegular)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer()
                            Button("查看全部") {
                                capture.selectedHostFilter = nil
                                capture.selectedPathPrefixFilter = nil
                            }
                            .buttonStyle(.link)
                            .font(AppFont.caption)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)

                AppDivider()

                // 5 列可点击排序表头（与 NSTableView.style = .plain 单元格像素级对齐）
                HStack(spacing: 8) {
                    sortableHeaderButton(title: "状态", column: .status, alignment: .leading)
                        .frame(width: 48, alignment: .leading)
                    Text("方法")
                        .frame(width: 44, alignment: .leading)
                    sortableHeaderButton(title: compact ? "路径" : "接口路径与域名", column: .time, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !compact {
                        sortableHeaderButton(title: "耗时", column: .duration, alignment: .trailing)
                            .frame(width: 54, alignment: .trailing)
                        sortableHeaderButton(title: "大小", column: .size, alignment: .trailing)
                            .frame(width: 56, alignment: .trailing)
                    } else {
                        Menu {
                            sortableHeaderButton(title: "耗时", column: .duration, alignment: .leading)
                            sortableHeaderButton(title: "大小", column: .size, alignment: .leading)
                        } label: { Image(systemName: "arrow.up.arrow.down") }
                        .menuStyle(.borderlessButton).fixedSize()
                    }
                }
                .font(AppFont.micro)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(colorScheme == .dark ? 0.03 : 0.025))

                AppDivider()

                if suspended ? !modelPanel.hadRows : visible.isEmpty {
                    waterfallEmptyState
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    NetworkWaterfallTableView(
                        compact: compact,
                        suspended: suspended,
                        entries: visible,
                        selectedID: capture.selectedEntryID,
                        starredIDs: capture.starredIDs,
                        diffBaselineID: capture.diffBaselineEntryID,
                        autoScrollToLatest: capture.autoScrollToLatest && chronological,
                        onSelect: { id in capture.selectedEntryID = id },
                        onDoubleClick: { id in
                            capture.selectedEntryID = id
                            if !showInspectorSidebar {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    showInspectorSidebar = true
                                }
                            }
                        },
                        onToggleStar: { id in
                            capture.toggleStar(id: id)
                        },
                        onSetDiffBaseline: { entry in
                            capture.diffBaselineEntryID = entry.id
                            store.showToast("已设为 Diff 基准：\(entry.method) \(entry.path)，右键另一条即可对比")
                        },
                        onCompareWithBaseline: { entry in
                            if capture.diffBaselineEntry != nil {
                                diffTargetEntry = entry
                            } else {
                                capture.diffBaselineEntryID = entry.id
                                store.showToast("已先将此条设为 Diff 基准，请再选择另一条进行对比")
                            }
                        },
                        onCreateMock: { entry in openMockEditor(from: entry) },
                        onCreateMapRemote: { entry in openMapRemoteEditor(from: entry) },
                        onEditReplay: { entry in if entry.canReplay && !capture.isReplaying { editingReplayEntry = entry } },
                        onPinHost: { host in store.togglePinnedCaptureDomain(host) },
                        onMuteHost: { host in store.toggleMutedCaptureDomain(host) },
                        onBypassHost: { host in store.addNetworkBypassDomain(host) },
                        onCopyCurl: { entry in
                            ClipboardHelper.copy(NetworkCaptureStore.generateCurl(for: entry, maskSensitive: true))
                            store.showToast("已复制脱敏 cURL 模板，已省略正文")
                        },
                        onCopyQABug: { entry in
                            let appName = store.selectedProject?.displayTitle ?? "iOS App"
                            ClipboardHelper.copy(NetworkCaptureStore.generateQABugMarkdown(for: entry, appName: appName, deviceName: entry.clientIP.isEmpty ? "真机" : entry.clientIP))
                            store.showToast("已复制脱敏 QA 缺陷单（Markdown）")
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                AppDivider()

                // 底部实时状态遥测栏
                AppFlowLayout(spacing: 7, trailingLast: true) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(!capture.isRunning ? Color.secondary.opacity(0.4) : (capture.isCapturePaused ? Color.orange : Color.green))
                            .frame(width: 6, height: 6)
                        Text(!capture.isRunning ? "已停止" : (capture.isCapturePaused ? "已暂停" : "监听中"))
                            .font(AppFont.micro)
                            .foregroundStyle(capture.isCapturePaused ? .orange : .secondary)
                    }
                    Text("显示 \(visibleCount) / 总计 \(capture.totalCapturedCount)")
                        .font(AppFont.code(10.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    if capture.errorHitCount > 0 {
                        Text("异常 \(capture.errorHitCount)")
                            .font(AppFont.code(10.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.red)
                    }
                    if capture.mockedHitCount > 0 {
                        Text("Mock \(capture.mockedHitCount)")
                            .font(AppFont.code(10.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.purple)
                    }
                    if let lastClient = capture.connectedClientIPs.last {
                        Text("客户端 \(lastClient)")
                            .font(AppFont.code(10.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } else if capture.isRunning && (capture.entries.isEmpty || capture.totalAcceptedConnections > 0) {
                        Text("入站 \(capture.totalAcceptedConnections)")
                            .font(AppFont.code(10.5))
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                    Button {
                        capture.autoScrollToLatest.toggle()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.down.to.line")
                                .font(.system(size: 11))
                            if !compact { Text("跟随最新").font(AppFont.micro) }
                        }
                        .frame(minWidth: 22, minHeight: 22)
                        .contentShape(Rectangle())
                        .foregroundStyle(chronological && capture.autoScrollToLatest ? store.accentPalette.readableForeground(for: colorScheme) : .secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(!chronological)
                    .accessibilityLabel("跟随最新请求")
                    .help(chronological ? "在列表底部且未选中请求时自动跟随新请求" : "按时间升序排列后可跟随最新请求")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.02))
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                .strokeBorder(isDropTargetNetworkFile ? store.accentPalette.color : Color.clear, lineWidth: 2)
        )
        .onDrop(of: [.fileURL], isTargeted: $isDropTargetNetworkFile) { providers in
            handleDroppedNetworkFiles(providers)
        }
    }

    private func sortableHeaderButton(title: String, column: NetworkSortColumn, alignment: Alignment) -> some View {
        let isActive = capture.sortColumn == column && !(column == .time && capture.sortDirection == .ascending)
        return Button {
            capture.toggleSort(column: column)
        } label: {
            HStack(spacing: 3) {
                if alignment == .trailing && isActive {
                    Image(systemName: capture.sortDirection == .ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(store.accentPalette.color)
                }
                Text(title)
                    .foregroundStyle(isActive ? store.accentPalette.readableForeground(for: colorScheme) : .secondary)
                if alignment == .leading && isActive {
                    Image(systemName: capture.sortDirection == .ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(store.accentPalette.color)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("点击按「\(title)」升降序排序")
    }

    @ViewBuilder
    private var waterfallEmptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            if !capture.entries.isEmpty {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .font(.system(size: 28))
                    .foregroundStyle(.orange)
                if capture.hasActiveFilters {
                    Text("没有符合筛选条件的请求").font(AppFont.bodySemibold)
                    Button("清除筛选") { capture.resetFilters() }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                } else {
                    Text(store.networkMutedDomains.isEmpty ? "当前排序隐藏了时间标记" : "请在左栏查看已静音域名")
                        .font(AppFont.secondary)
                }
            } else if capture.isRunning && capture.isCapturePaused {
                Image(systemName: "pause.circle").font(.title)
                Text("已暂停记录，代理仍在运行").font(AppFont.bodySemibold)
                Button("继续记录") { capture.isCapturePaused = false }
            } else if capture.isRunning {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 28))
                    .foregroundStyle(.secondary)
                Text(capture.totalAcceptedConnections > 0
                     ? "已检测到手机连入，正在等待有效请求…"
                     : "代理已监听，尚未收到手机流量")
                    .font(AppFont.bodySemibold)
                HStack(spacing: 10) {
                    Text("服务器：\(capture.activeIPAddress)")
                        .font(AppFont.code(11.5, weight: .semibold))
                    Text("端口：\(String(capture.listenPort))")
                        .font(AppFont.code(11.5, weight: .semibold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous))
                HStack(spacing: 8) {
                    Button("打开连接与排查向导") {
                        setupGuideDraft = SheetDraft(.iPhone)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button("本机代理自测") {
                        setupGuideDraft = SheetDraft(.iPhone)
                        Task { await runSelfTest() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 28))
                    .foregroundStyle(.tertiary)
                Text("点击左上角「开启抓包」启动本地代理")
                    .font(AppFont.bodySemibold)
                Text("无需连接 USB 线，支持任意局域网手机与模拟器 HTTP/HTTPS 明文抓包、修改重发与本地 Mock")
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
            }
            Spacer()
        }
        .padding(20)
    }

    // MARK: - 右栏：请求与响应专业检查器

    private func openModelSample(_ payload: NetworkCaptureStore.DecodedBodyPayload, entry: NetworkCaptureEntry, request: Bool) {
        let root = CaptureModelDraft.name(for: entry.path, request: request)
        conversion.convert(payload, in: store) { text in
            showGenerator(CaptureModelDraft(text: text, root: root,
                                            origin: request ? .request : .response, entry: entry))
        }
    }

    private func showGenerator(_ draft: CaptureModelDraft) {
        conversion.cancel()
        modelPanel.open(draft, host: NSApp?.keyWindow?.contentLayoutRect.size ?? modelPanel.bounds,
                        rows: filteredEntries, capture: capture)
    }

    private func inspectorActions(for entry: NetworkCaptureEntry) -> some View {
        HStack(spacing: 6) {
            Menu("规则") {
                Button("创建 Mock 规则…") { openMockEditor(from: entry) }
                Button("创建远程映射…") { openMapRemoteEditor(from: entry) }
            }
            .fixedSize()
            Group {
                Button(capture.isReplaying ? "重发中…" : "重发") {
                    Task { await capture.replaySelectedEntry() }
                }
                .help(entry.canReplay ? "原样重发（⌥⌘R）" : "仅支持重发完整的 HTTP 请求")
                Button("编辑重发…") { editingReplayEntry = entry }
            }
            .disabled(capture.isReplaying || !entry.canReplay)
            Spacer(minLength: 0)
            Menu {
                Button("复制脱敏 cURL（不含正文）") {
                    ClipboardHelper.copy(NetworkCaptureStore.generateCurl(for: entry, maskSensitive: true))
                    store.showToast("已复制脱敏 cURL 模板，已省略正文")
                }
                Button("复制脱敏缺陷单") {
                    ClipboardHelper.copy(NetworkCaptureStore.generateQABugMarkdown(
                        for: entry, appName: store.selectedProject?.displayTitle ?? "iOS App",
                        deviceName: entry.clientIP.isEmpty ? "真机" : entry.clientIP))
                    store.showToast("已复制脱敏 QA 缺陷单")
                }
                let tokens = JWTDecoder.extractTokens(from: entry)
                if !tokens.isEmpty {
                    Divider()
                    Button(tokens.contains(where: \.isExpired) ? "解码 JWT（含已过期令牌）…" : "解码 JWT…") {
                        jwtInspectorPayload = JWTInspectorPayload(tokens: tokens)
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .fixedSize()
            .accessibilityLabel("更多请求操作")
            .help("复制脱敏 cURL、缺陷单或查看 JWT")
        }
        .controlSize(.small)
    }

    private var inspectorColumn: some View {
        SurfaceCard(padding: 0) {
            if let entry = capture.selectedEntry, !entry.isMarker {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .top, spacing: 8) {
                            AppFlowLayout(spacing: 6) {
                                StatusPill(text: entry.method, tint: methodColor(entry.method)).help(entry.method)
                                if let code = entry.statusCode {
                                    StatusPill(text: "\(code) \(entry.statusReason)", tint: statusColor(code)).help(entry.statusReason)
                                } else {
                                    let label = entry.kind.badgeText
                                    StatusPill(text: label, tint: entry.kind.isTLSFailure ? .red : .secondary)
                                }
                                if let mockName = entry.matchedMockRuleName {
                                    StatusPill(text: "MOCK · \(mockName)", tint: .purple).help(mockName)
                                }
                                if let mapName = entry.mappedRemoteRuleName {
                                    StatusPill(text: "映射 · \(mapName)", tint: .indigo).help(mapName)
                                }
                                Text("\(entry.durationMs) ms · \(entry.formattedSize)")
                                    .font(AppFont.code(10.5))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                            HStack(spacing: 3) {
                                Button {
                                    capture.toggleStar(id: entry.id)
                                } label: {
                                    Image(systemName: capture.isStarred(entry.id) ? "star.fill" : "star")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(capture.isStarred(entry.id) ? Color.orange : Color.secondary)
                                        .frame(width: 24, height: 24)
                                        .contentShape(Rectangle())
                                }
                                .accessibilityLabel(capture.isStarred(entry.id) ? "取消标星" : "标星")
                                .buttonStyle(.plain)
                                .help(capture.isStarred(entry.id) ? "取消标星收藏" : "标星收藏此条请求（清空列表时可保留）")

                                Button {
                                    if let base = capture.diffBaselineEntry, base.id != entry.id {
                                        diffTargetEntry = entry
                                    } else {
                                        capture.diffBaselineEntryID = entry.id
                                        store.showToast("已设为 Diff 对比基准，再选中另一条点击对比即可查看差异")
                                    }
                                } label: {
                                    Image(systemName: "arrow.left.arrow.right")
                                        .font(.system(size: 11))
                                        .foregroundStyle(capture.diffBaselineEntryID == entry.id ? Color.blue : Color.secondary)
                                        .frame(width: 24, height: 24)
                                        .contentShape(Rectangle())
                                }
                                .accessibilityLabel(capture.diffBaselineEntry != nil && capture.diffBaselineEntryID != entry.id ? "对比请求" : "设为对比基准")
                                .buttonStyle(.plain)
                                .help(capture.diffBaselineEntry != nil && capture.diffBaselineEntryID != entry.id
                                      ? "与当前基准记录执行结构化 Diff 对比"
                                      : "将此条设为 Diff 对比基准")

                                Button {
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        showInspectorSidebar = false
                                    }
                                } label: {
                                    Image(systemName: "sidebar.right")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 24, height: 24)
                                        .contentShape(Rectangle())
                                }
                                .accessibilityLabel("收起详情栏")
                                .buttonStyle(.plain)
                                .help("收起右侧详情栏")
                            }
                            .fixedSize()
                        }

                        HStack(alignment: .top, spacing: 6) {
                            Text(verbatim: entry.fullURL)
                                .help(entry.fullURL)
                                .font(AppFont.code(11.5))
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                                .lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 2)
                            Button {
                                ClipboardHelper.copy(entry.fullURL)
                                store.showToast("已复制完整 URL")
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24, height: 20)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("复制完整请求 URL")
                            .help("复制完整请求 URL")
                        }

                        inspectorActions(for: entry)

                        if let err = entry.errorMessage, !err.isEmpty {
                            HStack(alignment: .top, spacing: 7) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: err)
                                        .lineLimit(3)
                                        .help(err)
                                        .contextMenu {
                                            Button("复制错误信息") { ClipboardHelper.copy(err) }
                                        }
                                        .font(AppFont.captionRegular)
                                        .foregroundStyle(.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if entry.kind == .tlsCertificateRejected || entry.kind == .tlsHandshakeFailure {
                                        AppFlowLayout(spacing: 8) {
                                            Button("查看证书信任指引") {
                                                setupGuideDraft = SheetDraft(.iPhone)
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                            Button("设为「直连放行」") {
                                                store.addNetworkBypassDomain(entry.host)
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                        }
                                    }
                                }
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)

                    AppDivider()

                    HStack(spacing: 8) {
                        Picker("", selection: $inspectorTab) {
                            ForEach(InspectorTab.allCases) { tab in
                                Text(tab.rawValue).tag(tab)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.small)
                        .fixedSize()

                        Spacer(minLength: 6)

                        Toggle("脱敏", isOn: Bindable(capture).maskSensitiveHeaders)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .font(AppFont.caption)
                            .fixedSize()
                            .help("自动脱敏 Authorization / Cookie / Token 等敏感请求与响应头")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color.primary.opacity(0.02))

                    AppDivider()

                    inspectorBodyView(for: entry)
                        .padding(14)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                VStack(spacing: 0) {
                    HStack {
                        Text("请求与响应详情")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                showInspectorSidebar = false
                            }
                        } label: {
                            Image(systemName: "sidebar.right")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("收起右侧详情栏")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    AppDivider()

                    VStack(spacing: 10) {
                        Spacer()
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.system(size: 30))
                            .foregroundStyle(.tertiary)
                        Text("选择左侧任意请求查看详情")
                            .font(AppFont.bodySemibold)
                        Text("支持语法高亮 JSON、请求与响应头、多语言模型生成、编辑重发与本地 Mock。")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 310)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(20)
                }
            }
        }
    }

    @ViewBuilder
    private func inspectorBodyView(for entry: NetworkCaptureEntry) -> some View {
        switch inspectorTab {
        case .overview:
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if entry.kind == .websocket {
                        Text("连接结束后显示各方向前 64 KiB 内的完整帧，最多各 32 帧。关闭脱敏可查看文本片段。")
                            .font(AppFont.captionRegular).foregroundStyle(.secondary)
                        keyValueCard(title: "客户端发出", rows: frameRows(entry.sentFrames))
                        keyValueCard(title: "服务端返回", rows: frameRows(entry.receivedFrames))
                    }
                    if let mappedURL = entry.mappedTargetURL {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.triangle.swap")
                                .foregroundStyle(.indigo)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("已由 Map Remote 规则「\(entry.mappedRemoteRuleName ?? "")」透明转发")
                                    .font(AppFont.caption)
                                    .foregroundStyle(.indigo)
                                Text(mappedURL)
                                    .font(AppFont.code(11))
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.indigo.opacity(0.10), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                    }

                    var summaryRows: [(String, String)] = [
                        ("请求地址", entry.fullURL),
                        ("请求方法", entry.method),
                        ("目标主机", "\(entry.host):\(entry.port)"),
                        ("传输类型", entry.kind.badgeText),
                        ("HTTP 状态", entry.statusCode.map { "\($0) \(entry.statusReason)" } ?? "未返回"),
                        ("总耗时", "\(entry.durationMs) ms"),
                        ("响应大小", entry.formattedSize),
                        ("响应 MIME", entry.responseContentType.isEmpty ? "--" : entry.responseContentType),
                        ("来源设备", entry.clientIP.isEmpty ? "--" : entry.clientIP),
                        ("记录时间", AppDateFormat.formatTimeSeconds(entry.timestamp))
                    ]
                    let _ = {
                        if let mappedURL = entry.mappedTargetURL {
                            summaryRows.insert(("实际转发目标", mappedURL), at: 1)
                        }
                    }()
                    keyValueCard(title: "连接与状态摘要", rows: summaryRows)
                }
            }

        case .request:
            let reqContentType = entry.requestHeaders.first(where: { $0.key.caseInsensitiveCompare("Content-Type") == .orderedSame })?.value ?? ""
            let reqDecoded = NetworkJSONPreviewCache.shared.decodedPayload(
                for: entry.id,
                slot: "req",
                data: entry.requestBodyData,
                contentType: reqContentType
            )
            let reqCookies = NetworkCookieParser.parseRequestCookies(headers: entry.requestHeaders, maskSensitive: capture.maskSensitiveHeaders)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !entry.query.isEmpty {
                        let items = URLComponents(string: "http://x?\(entry.query)")?.queryItems ?? []
                        keyValueCard(
                            title: "Query 查询参数 (\(items.count))",
                            rows: items.map { ($0.name, $0.value ?? "") }
                        )
                    }

                    let fields = FormPreview.rows(data: reqDecoded.effectiveData, contentType: reqContentType, masked: capture.maskSensitiveHeaders)
                    if !fields.isEmpty {
                        keyValueCard(title: "表单预览（最多 256 项）", rows: fields)
                    }
                    if !reqCookies.isEmpty {
                        keyValueCard(
                            title: "Request Cookies (\(reqCookies.count))",
                            rows: reqCookies.map { ($0.name, $0.value) }
                        )
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        AppFlowLayout(spacing: 6, trailingLast: reqDecoded.kind != .empty) {
                            Text("请求体")
                                .font(AppFont.caption)
                                .foregroundStyle(.secondary)
                            if reqDecoded.kind != .empty {
                                if entry.requestBodyTruncated { Text("请求体不完整，无法重发").font(AppFont.captionRegular) }
                                StatusPill(text: reqDecoded.kind.rawValue, tint: reqDecoded.isSyntaxJSON ? .blue : .secondary)
                            }
                            HStack(spacing: 6) {
                                if !entry.requestBodyTruncated, reqDecoded.canGenerateModel {
                                    Button {
                                        openModelSample(reqDecoded, entry: entry, request: true)
                                    } label: {
                                        Text("生成模型").font(AppFont.caption).fixedSize()
                                    }
                                    .buttonStyle(.bordered)
                                    .tint(.orange)
                                    .controlSize(.small)
                                    .help("在模型生成器中打开请求体副本")
                                }
                                if reqDecoded.kind == .binary {
                                    Button("复制 Hex") {
                                        ClipboardHelper.copy(NetworkCaptureStore.formatHexDump(reqDecoded.effectiveData))
                                        store.showToast("已复制请求体 Hex 预览")
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                } else if !reqDecoded.prettyText.isEmpty {
                                    Button("复制请求体") {
                                        ClipboardHelper.copy(reqDecoded.prettyText)
                                        store.showToast("已复制请求体")
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                            .fixedSize()
                        }
                        if reqDecoded.kind == .empty {
                            Text("无请求体数据")
                                .font(AppFont.captionRegular)
                                .foregroundStyle(.tertiary)
                                .padding(10)
                        } else if reqDecoded.kind == .binary {
                            let hexText = NetworkJSONPreviewCache.shared.hex(for: entry.id, request: true, data: reqDecoded.effectiveData)
                            SelectableCodeTextView(
                                contentID: "\(entry.id.uuidString)-req-hex",
                                text: hexText,
                                isJSON: false,
                                isHex: true,
                                wrapLines: false,
                                fontSize: CGFloat(clampedCodeFontSize),
                                showLineNumbers: false,
                                searchQuery: "",
                                activeMatchIndex: 0,
                                colorScheme: colorScheme,
                                onMatchCountChange: nil
                            )
                            .frame(minHeight: 180, maxHeight: 360)
                            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                    .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                            )
                        } else {
                            SelectableCodeTextView(
                                contentID: "\(entry.id.uuidString)-req-body",
                                text: reqDecoded.prettyText,
                                isJSON: reqDecoded.isSyntaxJSON,
                                isHex: false,
                                wrapLines: true,
                                fontSize: CGFloat(clampedCodeFontSize),
                                showLineNumbers: showLineNumbers,
                                searchQuery: "",
                                activeMatchIndex: 0,
                                colorScheme: colorScheme,
                                onMatchCountChange: nil
                            )
                            .frame(minHeight: 180, maxHeight: 400)
                            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                    .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                            )
                        }
                    }
                }
            }

        case .headers:
            let q = headerSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let filteredReq = entry.requestHeaders.filter { q.isEmpty || $0.key.lowercased().contains(q) || $0.value.lowercased().contains(q) }
            let filteredResp = entry.responseHeaders.filter { q.isEmpty || $0.key.lowercased().contains(q) || $0.value.lowercased().contains(q) }
            let reqCookies = NetworkCookieParser.parseRequestCookies(headers: entry.requestHeaders, maskSensitive: capture.maskSensitiveHeaders)
            let setCookies = NetworkCookieParser.parseResponseSetCookies(headers: entry.responseHeaders, maskSensitive: capture.maskSensitiveHeaders)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    TextField("筛选 Request / Response Headers…", text: $headerSearchQuery)
                        .textFieldStyle(.plain)
                        .font(AppFont.secondary)
                    if !headerSearchQuery.isEmpty {
                        SearchClearButton(text: $headerSearchQuery)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5.5)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                        .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                )

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        keyValueCard(
                            title: "Response Headers (\(filteredResp.count))",
                            rows: filteredResp.map {
                                ($0.key, NetworkCaptureStore.displayHeaderValue(name: $0.key, value: $0.value, maskSensitive: capture.maskSensitiveHeaders))
                            }
                        )
                        keyValueCard(
                            title: "Request Headers (\(filteredReq.count))",
                            rows: filteredReq.map {
                                ($0.key, NetworkCaptureStore.displayHeaderValue(name: $0.key, value: $0.value, maskSensitive: capture.maskSensitiveHeaders))
                            }
                        )
                        if !setCookies.isEmpty || !reqCookies.isEmpty {
                            keyValueCard(
                                title: "Cookies & Set-Cookie (\(setCookies.count + reqCookies.count))",
                                rows: (setCookies + reqCookies).map {
                                    ($0.isSetCookie ? "Set · \($0.name)" : $0.name, "\($0.value)  (\($0.attributes))")
                                }
                            )
                        }
                    }
                }
            }

        case .response:
            let respDecoded = NetworkJSONPreviewCache.shared.decodedPayload(
                for: entry.id,
                slot: "resp",
                data: entry.responseBodyData,
                contentType: entry.responseContentType
            )
            let availableModes = ResponseViewMode.available(for: respDecoded.kind, isJSON: respDecoded.isSyntaxJSON)
            let mode = availableModes.contains(responseViewMode) ? responseViewMode : (availableModes.first ?? .pretty)
            let isEffectiveImage = mode == .image
            let previewImage = isEffectiveImage ? NSImage(data: respDecoded.effectiveData) : nil
            let isEffectiveHex = mode == .hex && !respDecoded.effectiveData.isEmpty
            let fullBodyText: String = {
                if isEffectiveHex {
                    return NetworkJSONPreviewCache.shared.hex(for: entry.id, request: false, data: respDecoded.effectiveData)
                }
                return mode == .raw ? respDecoded.rawText : respDecoded.prettyText
            }()

            let modePicker = Picker("", selection: Binding(get: { mode }, set: { responseViewMode = $0 })) {
                ForEach(availableModes) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()

            VStack(alignment: .leading, spacing: 10) {
                if !availableModes.isEmpty, previewImage == nil {
                    AppFlowLayout(spacing: 6, trailingLast: true) {
                        if availableModes.count > 1 {
                            modePicker
                        } else {
                            StatusPill(text: respDecoded.kind.rawValue, tint: .secondary)
                        }

                        HStack(spacing: 6) {
                            if !entry.responseBodyTruncated, respDecoded.canGenerateModel {
                                Button {
                                    openModelSample(respDecoded, entry: entry, request: false)
                                } label: {
                                    Text("生成模型")
                                        .font(AppFont.caption)
                                }
                                .buttonStyle(.bordered)
                                .tint(.orange)
                                .controlSize(.small)
                                .fixedSize()
                                .help("在模型生成器中打开响应体副本")
                            }

                            if respDecoded.kind == .binary {
                                Menu {
                                    Button("复制 Hex 十六进制") {
                                        ClipboardHelper.copy(NetworkCaptureStore.formatHexDump(respDecoded.effectiveData))
                                        store.showToast("已复制 Hex 预览")
                                    }
                                    Button("复制 Base64 编码") {
                                        ClipboardHelper.copy(respDecoded.effectiveData.base64EncodedString())
                                        store.showToast("已复制 Base64")
                                    }
                                    Divider()
                                    Button("导出原始文件…") {
                                        exportBodyData(respDecoded.effectiveData, entry: entry, kind: respDecoded.kind)
                                    }
                                } label: {
                                    Label("导出", systemImage: "square.and.arrow.up")
                                        .font(AppFont.caption)
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                            } else {
                                if !fullBodyText.isEmpty {
                                    Button("复制") {
                                        ClipboardHelper.copy(fullBodyText)
                                        store.showToast("已复制当前视图内容")
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .fixedSize()
                                }
                                Button {
                                    exportBodyData(respDecoded.effectiveData, entry: entry, kind: respDecoded.kind)
                                } label: {
                                    Image(systemName: "square.and.arrow.down")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .fixedSize()
                                .help("导出已捕获的响应数据")
                            }
                        }
                        .fixedSize()
                    }
                }

                // 响应控制条 2：正文原地查找 + 字号调节器 (A- / 13.5 / A+) + 行号开关 + 自动换行
                if !isEffectiveImage && !fullBodyText.isEmpty {
                    let controls = responseSearchQuery.isEmpty
                        ? AnyLayout(HStackLayout(spacing: 6))
                        : AnyLayout(VStackLayout(alignment: .trailing, spacing: 6))
                    controls {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            TextField("查找…", text: $responseSearchQuery)
                                .textFieldStyle(.plain)
                                .font(AppFont.secondary)
                                .focused($focusedSearchField, equals: .responseBody)
                                .frame(minWidth: 40)
                                .help("在当前响应正文中高亮定位关键字（快捷键 ⇧⌘F）")
                            if !responseSearchQuery.isEmpty {
                                if mode != .tree {
                                    let displayIdx = responseMatchCount > 0 ? (((responseActiveMatchIndex % responseMatchCount) + responseMatchCount) % responseMatchCount) + 1 : 0
                                    Text(responseMatchCount > 0 ? "\(displayIdx)/\(responseMatchCount)" : "无匹配")
                                        .font(AppFont.micro)
                                        .foregroundStyle(responseMatchCount > 0 ? .green : .orange)
                                        .monospacedDigit()
                                        .fixedSize()
                                    if responseMatchCount > 1 {
                                        Button {
                                            responseActiveMatchIndex -= 1
                                        } label: {
                                            Image(systemName: "chevron.up")
                                                .font(.system(size: 10, weight: .semibold))
                                                .frame(width: 20, height: 18)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .help("上一个匹配")
                                        Button {
                                            responseActiveMatchIndex += 1
                                        } label: {
                                            Image(systemName: "chevron.down")
                                                .font(.system(size: 10, weight: .semibold))
                                                .frame(width: 20, height: 18)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .help("下一个匹配")
                                    }
                                }
                                SearchClearButton(text: $responseSearchQuery)
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5.5)
                        .frame(minWidth: 72, maxWidth: .infinity)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                        )

                        HStack(spacing: 6) {
                            // 字号步进控制胶囊（默认 13.5pt，支持 ⌘+ / ⌘- / ⌘0 快捷键）
                            HStack(spacing: 0) {
                                Button {
                                    codeFontSize = max(Self.minCodeFontSize, clampedCodeFontSize - 1.0)
                                } label: {
                                    Text("A-")
                                        .font(AppFont.code(11, weight: .semibold))
                                        .padding(.horizontal, 6.5)
                                        .padding(.vertical, 4.5)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(clampedCodeFontSize <= Self.minCodeFontSize)
                                .foregroundStyle(clampedCodeFontSize <= Self.minCodeFontSize ? .tertiary : .primary)
                                .help("缩小正文字号 (⌘-)")

                                Rectangle()
                                    .fill(AppBorder.innerWell(for: colorScheme))
                                    .frame(width: AppStroke.hairline, height: 14)

                                Button {
                                    codeFontSize = Self.defaultCodeFontSize
                                } label: {
                                    Text(formattedFontSizeLabel)
                                        .font(AppFont.code(11, weight: .medium))
                                        .monospacedDigit()
                                        .frame(minWidth: 28)
                                        .padding(.horizontal, 3)
                                        .padding(.vertical, 4.5)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                .help("当前字号 \(formattedFontSizeLabel) pt，点击或按 ⌘0 恢复默认 13.5 pt")

                                Rectangle()
                                    .fill(AppBorder.innerWell(for: colorScheme))
                                    .frame(width: AppStroke.hairline, height: 14)

                                Button {
                                    codeFontSize = min(Self.maxCodeFontSize, clampedCodeFontSize + 1.0)
                                } label: {
                                    Text("A+")
                                        .font(AppFont.code(11, weight: .semibold))
                                        .padding(.horizontal, 6.5)
                                        .padding(.vertical, 4.5)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(clampedCodeFontSize >= Self.maxCodeFontSize)
                                .foregroundStyle(clampedCodeFontSize >= Self.maxCodeFontSize ? .tertiary : .primary)
                                .help("放大正文字号 (⌘=)")
                            }
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                    .strokeBorder(AppBorder.controlIdle(for: colorScheme), lineWidth: AppStroke.hairline)
                            )
                            .fixedSize()

                            if !isEffectiveHex && mode != .tree {
                                Button {
                                    showLineNumbers.toggle()
                                } label: {
                                    Image(systemName: "list.number")
                                }
                                .buttonStyle(.bordered)
                                .tint(showLineNumbers ? store.accentPalette.color : nil)
                                .controlSize(.small)
                                .fixedSize()
                                .help(showLineNumbers ? "隐藏代码行号栏" : "显示代码行号栏")

                                Button {
                                    wrapBodyLines.toggle()
                                } label: {
                                    Image(systemName: wrapBodyLines ? "text.word.spacing" : "arrow.right.to.line.compact")
                                }
                                .buttonStyle(.bordered)
                                .tint(wrapBodyLines ? store.accentPalette.color : nil)
                                .controlSize(.small)
                                .fixedSize()
                                .help(wrapBodyLines ? "当前已开启自动换行（点击切换为横向滚动）" : "当前为单行横向滚动（点击开启自动换行）")
                            }
                        }
                    }
                }

                if entry.responseBodyTruncated {
                    Text(entry.responseBodyData.isEmpty
                         ? "该历史记录正文已为节省内存自动释放，状态码与请求头均完整保留"
                         : "仅捕获了部分响应，预览与导出均限于已捕获的数据。")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.orange)
                }

                if let img = previewImage {
                    CapturedImageInspectorView(
                        modePicker: modePicker,
                        imageData: respDecoded.effectiveData,
                        image: img,
                        entry: entry,
                        onSaveOriginal: {
                            exportBodyData(respDecoded.effectiveData, entry: entry, kind: .image)
                        },
                        onToast: { msg in
                            store.showToast(msg)
                        }
                    )
                } else if isEffectiveImage {
                    VStack(spacing: 10) {
                        Text("无法解码图片，请检查文件格式或数据是否完整。")
                            .foregroundStyle(.secondary)
                        Button("查看 Hex") { responseViewMode = .hex }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if respDecoded.kind == .empty {
                    Text(entry.kind == .httpsTunnel
                         ? "当前为直连透传连接，未解密响应体。"
                         : (entry.kind == .websocket
                            ? "WebSocket 全双工长连接已透传（累计传输 \(entry.formattedSize)，耗时 \(entry.durationMs)ms）。"
                            : (entry.statusCode == 204 || entry.statusCode == 304 ? "HTTP \(entry.statusCode ?? 0) 无响应体（协议规范）" : "无响应正文内容")))
                        .font(AppFont.secondary)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                } else if mode == .tree, respDecoded.isSyntaxJSON,
                          let treeNodes = NetworkJSONPreviewCache.shared.jsonTree(for: entry.id, text: respDecoded.prettyText) {
                    JSONTreeInspectorView(
                        nodes: treeNodes,
                        searchQuery: responseSearchQuery,
                        fontSize: CGFloat(clampedCodeFontSize),
                        onCopyToast: { msg in store.showToast(msg) },
                        onGenerate: entry.responseBodyTruncated ? nil : { node in
                            showGenerator(.init(text: node.copyValue,
                                root: JSONModelGenerator.suggestRootName(fromPath: node.key), origin: .node, entry: entry))
                        }
                    )
                } else {
                    let lineCount = NetworkJSONPreviewCache.shared.lineCount(for: fullBodyText)
                    VStack(spacing: 0) {
                        SelectableCodeTextView(
                            contentID: "\(entry.id.uuidString)-resp-\(mode.rawValue)",
                            text: fullBodyText,
                            isJSON: respDecoded.isSyntaxJSON && mode == .pretty,
                            isHex: isEffectiveHex,
                            knownLineCount: lineCount,
                            wrapLines: wrapBodyLines && !isEffectiveHex,
                            fontSize: CGFloat(clampedCodeFontSize),
                            showLineNumbers: showLineNumbers && !isEffectiveHex,
                            searchQuery: responseSearchQuery,
                            activeMatchIndex: responseActiveMatchIndex,
                            colorScheme: colorScheme,
                            onMatchCountChange: { count in
                                if responseMatchCount != count {
                                    responseMatchCount = count
                                }
                            }
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                        AppDivider()

                        AppFlowLayout(spacing: 6, trailingLast: true) {
                            StatusPill(
                                text: isEffectiveHex ? "Hex" : respDecoded.kind.rawValue,
                                tint: respDecoded.isSyntaxJSON ? .blue : (isEffectiveHex ? .orange : .secondary)
                            )
                            if !respDecoded.encodingLabel.isEmpty && respDecoded.encodingLabel != "Binary" {
                                Text(respDecoded.encodingLabel)
                                    .font(AppFont.code(10.5))
                                    .foregroundStyle(.secondary)
                            }
                            if respDecoded.autoDecompressedGzip {
                                Text("Gzip 已自动解压")
                                    .font(AppFont.micro)
                                    .foregroundStyle(.green)
                            }
                            let limited = isEffectiveHex && respDecoded.effectiveData.count > NetworkCaptureStore.hexPreviewLimit
                            let size = ByteCountFormatter.string(fromByteCount: Int64(respDecoded.effectiveData.count), countStyle: .file)
                            let summary = limited ? "仅预览前 \(NetworkCaptureStore.hexPreviewLimit / 1024) KiB" : "共 \(lineCount) 行"
                            Text("\(summary) · \(size)")
                                .font(AppFont.code(10.5))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.02))
                    }
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                            .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                    )
                }
            }
        }
    }

    private func frameRows(_ frames: [WebSocketFramePreview]) -> [(String, String)] {
        frames.enumerated().map { index, frame in
            let size = String(frame.length) + " B"
            let preview = capture.maskSensitiveHeaders ? nil : frame.text
            return ("#\(index + 1) " + frame.label, preview.map { size + " · " + $0 } ?? size)
        }
    }

    private func keyValueCard(title: String, rows: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(AppFont.caption)
                .foregroundStyle(.secondary)
            if rows.isEmpty {
                Text("无记录")
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.tertiary)
                    .padding(8)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { idx, pair in
                        CopyableKeyValueRow(
                            key: pair.0,
                            value: pair.1,
                            isStriped: idx % 2 == 1
                        ) { copiedText, label in
                            ClipboardHelper.copy(copiedText)
                            store.showToast("已复制 \(label)")
                        }
                    }
                }
                .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                        .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                )
            }
        }
    }

    // MARK: - 完整零门槛配置与自检向导弹窗

    private func setupGuideSheet(_ draft: SheetDraft<SetupGuideTab>) -> some View {
        @Bindable var input = draft
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                QuietGlyphBadge(icon: "qrcode.viewfinder", tint: store.accentPalette.color, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text("手机代理配置与连通性排查向导")
                        .font(AppFont.sectionTitle)
                    Text("无需 USB 线、不限 App；按以下 3 步对照手机设置填写即可开始抓包")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                connectivityStatusPill
                Button {
                    setupGuideDraft = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
            }

            AppDivider()

            Picker("", selection: $input.value) {
                ForEach(SetupGuideTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if input.value == .simulator {
                        // Xcode iOS 模拟器 1 秒零手配方案
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 8) {
                                QuietGlyphBadge(icon: "laptopcomputer.and.iphone", tint: store.accentPalette.color, size: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Xcode iOS 模拟器两步快速配置")
                                        .font(AppFont.bodySemibold)
                                    Text("iOS 模拟器默认复用 Mac 系统代理，完成以下两步即可捕获模拟器应用的 HTTPS 明文流量。")
                                        .font(AppFont.captionRegular)
                                        .foregroundStyle(.secondary)
                                }
                            }

                            HStack(spacing: 10) {
                                Button {
                                    Task {
                                        if !capture.isRunning && capture.shouldEnableSystemProxy {
                                            await capture.startProxy(
                                                mockRules: store.networkMockRules,
                                                mapRemoteRules: store.networkMapRemoteRules,
                                                bypassDomains: store.networkBypassDomains,
                                                pinnedDomains: store.networkPinnedDomains
                                            )
                                        }
                                        let res = await capture.setSystemProxy(enabled: capture.shouldEnableSystemProxy)
                                        store.showToast(res.message, isError: !res.succeeded)
                                    }
                                } label: {
                                    Label(
                                        capture.shouldEnableSystemProxy ? "1. 一键托管 Mac 与模拟器代理" : "1. 还原本机与模拟器代理",
                                        systemImage: capture.systemProxyEnabled ? "checkmark.circle.fill" : "macbook.and.iphone"
                                    )
                                    .font(AppFont.caption)
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(capture.proxyBusy)
                                .tint(capture.systemProxyEnabled ? .green : store.accentPalette.color)
                                .controlSize(.small)

                                Button {
                                    Task {
                                        isInstallingSimCert = true
                                        let res = await capture.installRootCAIntoBootedSimulator()
                                        isInstallingSimCert = false
                                        store.showToast(res.message, isError: !res.succeeded)
                                    }
                                } label: {
                                    if isInstallingSimCert {
                                        HStack(spacing: 5) {
                                            ProgressView().controlSize(.mini)
                                            Text("写入中…")
                                        }
                                    } else {
                                        Label("2. 一键写入模拟器信任根证书", systemImage: "checkmark.shield")
                                            .font(AppFont.caption)
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(isInstallingSimCert)
                            }

                            Text("安全承诺：停止抓包或退出 IPA Builder 时会自动无损还原 Mac 原有系统代理设置，绝不遗留断网配置。")
                                .font(AppFont.micro)
                                .foregroundStyle(.secondary)
                        }
                        .padding(14)
                        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
                    } else {
                    // 实时 3 步进度状态条（每完成一步自动亮起绿色对勾，消除盲配焦虑）
                    HStack(spacing: 8) {
                        liveWizardStepPill(
                            step: "1",
                            title: "手机代理已连入",
                            state: capture.totalAcceptedConnections > 0 ? .done : (capture.isRunning ? .active : .pending)
                        )
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.tertiary)
                        liveWizardStepPill(
                            step: "2",
                            title: "已下载联调证书",
                            state: (capture.hasServedCertDownload || capture.hasDecryptedAnyHTTPS) ? .done : (capture.totalAcceptedConnections > 0 ? .active : .pending)
                        )
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.tertiary)
                        liveWizardStepPill(
                            step: "3",
                            title: "HTTPS 信任生效",
                            state: capture.hasDecryptedAnyHTTPS ? .done : (capture.tlsHandshakeFailureCount > 0 ? .warning : .pending)
                        )
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity)
                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))

                    // 本机代理自测 + iOS 模拟器一键免配
                    HStack(spacing: 10) {
                        Button {
                            Task { await runSelfTest() }
                        } label: {
                            if isRunningSelfTest {
                                HStack(spacing: 5) {
                                    ProgressView().controlSize(.mini)
                                    Text("自测中…")
                                }
                            } else {
                                Label("本机代理自测", systemImage: "stethoscope")
                                    .font(AppFont.caption)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(isRunningSelfTest)

                        Button {
                            Task {
                                isInstallingSimCert = true
                                let res = await capture.installRootCAIntoBootedSimulator()
                                isInstallingSimCert = false
                                store.showToast(res.message, isError: !res.succeeded)
                            }
                        } label: {
                            if isInstallingSimCert {
                                HStack(spacing: 5) {
                                    ProgressView().controlSize(.mini)
                                    Text("写入中…")
                                }
                            } else {
                                Label("iOS 模拟器一键装证书", systemImage: "iphone.gen3.radiowaves.left.and.right")
                                    .font(AppFont.caption)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isInstallingSimCert)
                        .help("调用 xcrun simctl 将本机联调根证书一键信任到运行中的 iOS 模拟器，零手动操作")

                        if let res = selfTestResult {
                            HStack(spacing: 5) {
                                Image(systemName: res.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(res.succeeded ? .green : .orange)
                                Text(res.message)
                                    .font(AppFont.micro)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(10)
                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))

                    DisclosureGroup(isExpanded: $showCertSecurityExplain) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("• 证书由本 Mac 系统自带 OpenSSL 现场随机生成，私钥（0600 权限）永不离开本机、绝不上传云端；")
                            Text("• 仅在你同时开启 Wi-Fi 代理且手动信任后生效；Apple、微信支付、支付宝与主流银行域名默认直连放行；")
                            Text("• 抓包数据纯内存保存，关掉软件即清空；随时可在 iPhone「设置 → 通用 → VPN 与设备管理」一键移除证书。")
                        }
                        .font(AppFont.micro)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                    } label: {
                        Label("为什么需要装证书？本机证书安全吗？", systemImage: "lock.shield")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))

                    // 第 1 步：iPhone 代理设置精确字段对照
                    VStack(alignment: .leading, spacing: 8) {
                        Text("第 1 步 · 配置手机 Wi-Fi 手动代理")
                            .font(AppFont.bodySemibold)
                        Text("确认手机与本 Mac 连入同一 Wi-Fi → 打开「设置」→「无线局域网」→ 点击当前 Wi-Fi 右侧 ⓘ → 滑到底部进入「配置代理」→ 选择「手动」，分别填入以下两项并点击「存储」：")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 10) {
                            copyableFieldTile(title: "服务器（Server）", value: capture.activeIPAddress) {
                                ClipboardHelper.copy(capture.activeIPAddress)
                                store.showToast("已复制服务器地址 \(capture.activeIPAddress)")
                            }
                            copyableFieldTile(title: "端口（Port）", value: String(capture.listenPort)) {
                                ClipboardHelper.copy(String(capture.listenPort))
                                store.showToast("已复制端口 \(String(capture.listenPort))")
                            }
                            copyableFieldTile(title: "认证（Authentication）", value: "关闭", showCopy: false) {}
                        }
                    }
                    .padding(12)
                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))

                    // 第 2 & 3 步：安装与信任 HTTPS 证书
                    HStack(alignment: .top, spacing: 14) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("第 2 步 · 在手机安装本地联调证书")
                                .font(AppFont.bodySemibold)
                            Text(verbatim: "完成第 1 步后，使用手机相机扫描右侧二维码，或在 Safari 中输入 http://ipa.local 下载证书，随后前往「设置 › 已下载描述文件」完成安装。")
                                .font(AppFont.captionRegular)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            HStack(spacing: 8) {
                                Button {
                                    openSetupPageInBrowser()
                                } label: {
                                    Label("在浏览器打开引导页", systemImage: "safari")
                                        .font(AppFont.caption)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)

                                Button("复制引导页网址") {
                                    guard let link = capture.phoneSetupURL else { return }
                                    ClipboardHelper.copy(link)
                                    store.showToast("已复制 \(link)")
                                }
                                .disabled(capture.phoneSetupURL == nil)
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                if let certPath = capture.rootCertFilePath, !certPath.isEmpty {
                                    NativeSharePickerButton(
                                        title: "隔空投送到 iPhone",
                                        items: [URL(fileURLWithPath: certPath)]
                                    )
                                    .fixedSize()
                                }
                            }

                            AppDivider()

                            Text("第 3 步 · 开启根证书完全信任（HTTPS 解密必需）")
                                .font(AppFont.bodySemibold)
                                .foregroundStyle(.orange)
                            Text("前往 iPhone「设置 › 通用 › 关于本机 › 证书信任设置」，开启「IPA Builder Dev CA」右侧开关并确认。")
                                .font(AppFont.captionRegular)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        VStack(spacing: 6) {
                            if let link = capture.phoneSetupURL {
                                QRCodeImageView(content: link, size: 112)
                            } else {
                                Text("未连接局域网").font(AppFont.caption)
                            }
                            Button {
                                openSetupPageInBrowser()
                            } label: {
                                Text("在本机打开")
                                    .font(AppFont.code(11, weight: .semibold))
                            }
                            .buttonStyle(.link)
                            .help("点击在默认浏览器中打开 \(capture.localSetupURLString)")
                            Text("扫码或点击打开引导页")
                                .font(AppFont.micro)
                                .foregroundStyle(.secondary)
                        }
                        .frame(width: 142)
                    }
                    .padding(12)
                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))

                    VStack(alignment: .leading, spacing: 6) {
                        Text("仍未看到抓包数据？4 项快速自检")
                            .font(AppFont.bodySemibold)
                        troubleshootRow("1. 关闭手机 VPN / 代理软件", "手机若开启了 Surge / Shadowrocket / 企业 VPN，会接管系统 Wi-Fi 代理，请先临时关闭。")
                        troubleshootRow("2. 核对 Mac 网卡与 macOS 局域网权限", "确认顶部「服务器」与手机在同一网段（如 192.168.x.x），并在 macOS「系统设置 → 隐私与安全性 → 本地网络」与「防火墙」中允许 IPA Builder。")
                        troubleshootRow("3. 端口冲突可一键切换", "如果同时运行着 Charles / Whistle，点击顶部「端口」下拉可一键改用 8889 或 9090。")
                        troubleshootRow("4. 公司 Wi-Fi AP 隔离", "部分企业办公 Wi-Fi 禁止手机与电脑局域网互访，可让 Mac 连接手机热点测试，或改用「隔空投送证书」。")
                    }
                    .padding(12)
                    .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
                    } // end iPhone tab
                }
            }

            HStack {
                Text("监听状态：\(capture.isRunning ? "已运行（端口 \(String(capture.listenPort))，入站连接 \(capture.totalAcceptedConnections) 次）" : "未启动")")
                    .font(AppFont.micro)
                    .foregroundStyle(.secondary)
                Spacer()
                if !capture.isRunning {
                    Button("立即开启抓包") {
                        Task {
                            await capture.startProxy(
                                mockRules: store.networkMockRules,
                                mapRemoteRules: store.networkMapRemoteRules,
                                bypassDomains: store.networkBypassDomains,
                                pinnedDomains: store.networkPinnedDomains
                            )
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button("完成") { setupGuideDraft = nil }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .frame(width: 670, height: 640)
    }

    private func customPortSheet(_ draft: SheetDraft<String>) -> some View {
        @Bindable var input = draft
        return VStack(alignment: .leading, spacing: 12) {
            Text("自定义代理监听端口")
                .font(AppFont.sectionTitle)
            Text("请输入 1024–65535 之间的可用端口号（避免与 Charles 8888 等工具冲突）。")
                .font(AppFont.captionRegular)
                .foregroundStyle(.secondary)
            TextField("例如：9090", text: $input.value)
                .textFieldStyle(.roundedBorder)
                .font(AppFont.mono)
            HStack {
                Spacer()
                Button("取消") { customPortDraft = nil }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("应用端口") {
                    if let val = UInt16(input.value.trimmingCharacters(in: .whitespaces)), val >= 1024 {
                        customPortDraft = nil
                        Task {
                            await changePort(to: val)
                        }
                    } else {
                        store.showToast("请输入 1024–65535 之间的有效端口号", isError: true)
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 360)
    }

    private func copyableFieldTile(title: String, value: String, showCopy: Bool = true, onCopy: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(AppFont.micro)
                    .foregroundStyle(.secondary)
                Text(verbatim: value)
                    .font(AppFont.code(13, weight: .bold))
                    .monospacedDigit()
            }
            Spacer(minLength: 4)
            if showCopy {
                Button("复制", action: onCopy)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
    }

    private enum WizardStepState {
        case pending, active, warning, done
    }

    private func liveWizardStepPill(step: String, title: String, state: WizardStepState) -> some View {
        let tint: Color = {
            switch state {
            case .done: return .green
            case .active: return store.accentPalette.color
            case .warning: return .orange
            case .pending: return .secondary
            }
        }()
        return HStack(spacing: 5) {
            if state == .done {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.green)
            } else if state == .warning {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.orange)
            } else {
                Text(step)
                    .font(AppFont.code(10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 16, height: 16)
                    .background(tint.opacity(state == .active ? 1.0 : 0.45), in: Circle())
            }
            Text(title)
                .font(AppFont.micro)
                .foregroundStyle(state == .pending ? .secondary : .primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity)
        .background(tint.opacity(state == .pending ? 0.04 : 0.12), in: RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous))
    }

    private func troubleshootRow(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(AppFont.caption)
            Text(detail)
                .font(AppFont.micro)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
    }

    // MARK: - 直连放行管理弹窗

    private var bypassDomainsSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("直连放行域名（绕过 HTTPS 解密）")
                .font(AppFont.sectionTitle)
            Text("以下域名将采用透明直连转发，适合开启证书锁定（SSL Pinning）的接口或个人隐私服务。系统已内置苹果、微信、支付宝及主流银行域名。")
                .font(AppFont.captionRegular)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                TextField("输入域名或通配符，例如 *.secure-sdk.com", text: $newBypassHost)
                    .textFieldStyle(.roundedBorder)
                Button("添加") {
                    store.addNetworkBypassDomain(newBypassHost)
                    newBypassHost = ""
                }
                .buttonStyle(.borderedProminent)
                .disabled(newBypassHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if !store.networkBypassDomains.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("自定义放行列表")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                    AppFlowLayout(spacing: 6) {
                        ForEach(store.networkBypassDomains, id: \.self) { host in
                            HStack(spacing: 4) {
                                Text(host).font(AppFont.code(11))
                                Button {
                                    store.removeNetworkBypassDomain(host)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 11))
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                    }
                }
            }

            HStack {
                Spacer()
                Button("完成") { showBypassSheet = false }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 480)
    }

    // MARK: - Helpers

    private func runSelfTest() async {
        isRunningSelfTest = true
        let res = await capture.runLocalSelfTest()
        isRunningSelfTest = false
        selfTestResult = (res.succeeded, res.detail)
    }

    private func openMockEditor(from entry: NetworkCaptureEntry) {
        let initialBody = NetworkCaptureStore.prettyPrintedJSON(from: entry.responseBodyData)
            ?? String(data: entry.responseBodyData.prefix(65536), encoding: .utf8)
            ?? "{}"
        let existing = store.networkMockRules.first(where: {
            $0.hostPattern.caseInsensitiveCompare(entry.host) == .orderedSame && $0.pathPattern == entry.path
        })
        editingMockRule = existing ?? NetworkMockRule(
            name: "Mock \(entry.path)",
            isEnabled: true,
            hostPattern: entry.host,
            pathPattern: entry.path,
            method: entry.method,
            statusCode: entry.statusCode ?? 200,
            delayMs: 0,
            contentType: entry.responseContentType.isEmpty ? "application/json; charset=utf-8" : entry.responseContentType,
            responseBody: initialBody
        )
    }

    private func openMapRemoteEditor(from entry: NetworkCaptureEntry) {
        let existing = store.networkMapRemoteRules.first(where: {
            $0.sourceHostPattern.caseInsensitiveCompare(entry.host) == .orderedSame
        })
        editingMapRemoteRule = existing ?? NetworkMapRemoteRule(
            name: "映射 \(entry.host)",
            isEnabled: true,
            sourceHostPattern: entry.host,
            sourcePathPattern: "*",
            method: "ALL",
            targetScheme: "http",
            targetHost: "127.0.0.1",
            targetPort: 8080
        )
    }

    private func importHARFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "导入 HAR"
        if panel.runModal() == .OK, let url = panel.url { importHAR(from: url) }
    }

    private func importHAR(from url: URL) {
        Task {
            do {
                let count = try await capture.importHARFile(url)
                let message = count == NetworkCaptureStore.maxEntries ? "已导入最近的 \(count) 条记录" : "已导入 \(count) 条记录"
                store.showToast(count > 0 ? message : "未找到有效的 HAR 请求记录", isError: count == 0)
            } catch is CancellationError {
                return
            } catch CocoaError.fileReadTooLarge {
                store.showToast("HAR 文件超过 64 MiB，请分批导出后再导入", isError: true)
            } catch {
                store.showToast("导入失败，\(error.localizedDescription)", isError: true)
            }
        }
    }

    private func handleDroppedNetworkFiles(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL? = {
                if let u = item as? URL { return u }
                if let data = item as? Data { return URL(dataRepresentation: data, relativeTo: nil) }
                return nil
            }()
            guard let fileURL = url, fileURL.isFileURL else { return }
            let ext = fileURL.pathExtension.lowercased()
            if ["json", "xml", "plist"].contains(ext) {
                Task { @MainActor in
                    do {
                        let text = try await Task.detached(priority: .userInitiated) { try ModelSample.read(fileURL) }.value
                        showGenerator(CaptureModelDraft(text: text))
                    } catch { store.showToast(error.localizedDescription, isError: true) }
                }
                return
            }
            Task { @MainActor in
                if ext == "har" { importHAR(from: fileURL) }
                else { store.showToast("请拖入 HAR、JSON、XML 或 Plist 文件", isError: true) }
            }
        }
        return true
    }

    private func openSetupPageInBrowser() {
        Task {
            if !capture.isRunning {
                await capture.startProxy(
                    mockRules: store.networkMockRules,
                    mapRemoteRules: store.networkMapRemoteRules,
                    bypassDomains: store.networkBypassDomains,
                    pinnedDomains: store.networkPinnedDomains
                )
            }
            if let url = URL(string: capture.localSetupURLString) {
                NSWorkspace.shared.open(url)
            }
        }
    }

    private func exportCertFile() {
        Task {
            guard let data = await capture.exportRootCertificateData() else {
                store.showToast("尚未生成联调证书，请先点击「开启抓包」", isError: true)
                return
            }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "IPABuilder-DevCA.cer"
            if panel.runModal() == .OK, let url = panel.url {
                store.saveNetworkFile(to: url) { data }
            }
        }
    }

    private func exportRedactedHARFile() {
        let snapshot = capture.entries
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "ipa-builder-network-redacted.har"
        if panel.runModal() == .OK, let url = panel.url {
            store.saveNetworkFile(to: url) { NetworkCaptureStore.exportRedactedHAR(entries: snapshot) }
        }
    }

    private func exportBodyData(_ data: Data, entry: NetworkCaptureEntry, kind: NetworkCaptureStore.DecodedBodyKind) {
        let ext: String = {
            switch kind {
            case .json, .jsonp: return "json"
            case .html: return "html"
            case .xml: return "xml"
            case .javascript: return "js"
            case .css: return "css"
            case .m3u8: return "m3u8"
            case .image:
                return entry.previewImageExtension
            case .binary: return "bin"
            default: return "txt"
            }
        }()
        let safeHost = entry.host.replacingOccurrences(of: ":", with: "_")
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(safeHost)-response.\(ext)"
        if panel.runModal() == .OK, let url = panel.url {
            store.saveNetworkFile(to: url) { data }
        }
    }

    private func methodColor(_ method: String) -> Color {
        switch method.uppercased() {
        case "GET": return .blue
        case "POST": return .green
        case "PUT", "PATCH": return .orange
        case "DELETE": return .red
        default: return .secondary
        }
    }

    private func statusColor(_ code: Int) -> Color {
        switch code {
        case 200..<300: return .green
        case 300..<400: return .blue
        case 400..<500: return .orange
        default: return .red
        }
    }

}

// MARK: - 预编译正则 + 轻量 LRU 缓存：确保高并发抓包 60ms 刷新时详情检查器零主线程重复解析

@MainActor
private final class NetworkJSONPreviewCache {
    static let shared = NetworkJSONPreviewCache()

    // 抓包列表的增量刷新不应反复格式化当前正文。仅保留上一次预览，避免扩大历史缓存。
    private var lastHex: (id: UUID, request: Bool, bytes: Int, text: String)?
    private var lastLines: (text: String, count: Int)?

    func hex(for id: UUID, request: Bool, data: Data) -> String {
        if let lastHex, lastHex.id == id, lastHex.request == request, lastHex.bytes == data.count {
            return lastHex.text
        }
        let text = NetworkCaptureStore.formatHexDump(data)
        lastHex = (id, request, data.count, text)
        return text
    }

    func lineCount(for text: String) -> Int {
        if let lastLines, lastLines.text == text { return lastLines.count }
        let count = text.isEmpty ? 0 : text.utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 }
        lastLines = (text, count)
        return count
    }

    private var decodedCache: [String: NetworkCaptureStore.DecodedBodyPayload] = [:]
    private var decodedOrder: [String] = []
    private var treeCache: [String: [JSONTreeNode]] = [:]
    private var treeOrder: [String] = []
    private let capacity = 24

    func decodedPayload(for entryID: UUID, slot: String, data: Data, contentType: String) -> NetworkCaptureStore.DecodedBodyPayload {
        let key = "\(entryID.uuidString)-\(slot)-\(data.count)-\(contentType)"
        if let cached = decodedCache[key] {
            return cached
        }
        let item = NetworkCaptureStore.decodeBodyPayload(data: data, contentType: contentType)
        decodedCache[key] = item
        decodedOrder.append(key)
        if decodedOrder.count > capacity {
            let evicted = decodedOrder.removeFirst()
            decodedCache.removeValue(forKey: evicted)
        }
        return item
    }

    func jsonTree(for entryID: UUID, text: String) -> [JSONTreeNode]? {
        let key = "\(entryID.uuidString)-\(text.utf8.count)"
        if let cached = treeCache[key] {
            return cached
        }
        guard let nodes = JSONTreeNode.parse(fromJSONText: text) else { return nil }
        treeCache[key] = nodes
        treeOrder.append(key)
        if treeOrder.count > capacity {
            let evicted = treeOrder.removeFirst()
            treeCache.removeValue(forKey: evicted)
        }
        return nodes
    }
}

private struct CopyableKeyValueRow: View {
    let key: String
    let value: String
    let isStriped: Bool
    let onCopy: (String, String) -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(key)
                .font(AppFont.code(11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 124, alignment: .leading)
                .lineLimit(1)
            Text(value)
                .font(AppFont.code(11))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if isHovered && !value.isEmpty {
                Button {
                    onCopy(value, key)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("复制「\(key)」的值")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(isHovered ? Color.primary.opacity(0.05) : (isStriped ? Color.primary.opacity(0.025) : Color.clear))
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("复制值") { onCopy(value, key) }
            Button("复制 Key: Value") { onCopy("\(key): \(value)", "\(key): \(value)") }
        }
    }
}

// MARK: - 60fps AppKit NSTableView 多列虚拟化瀑布流

private final class SubtleSelectionRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { false }
        set {}
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let inset = bounds.insetBy(dx: 4, dy: 1)
        let path = NSBezierPath(roundedRect: inset, xRadius: 6, yRadius: 6)
        NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
        path.fill()
        NSColor.controlAccentColor.withAlphaComponent(0.32).setStroke()
        path.lineWidth = 0.75
        path.stroke()
    }
}

private final class WaterfallEntryCellView: NSTableCellView {
    let statusLabel = NSTextField(labelWithString: "")
    let methodLabel = NSTextField(labelWithString: "")
    let pathLabel = NSTextField(labelWithString: "")
    let hostLabel = NSTextField(labelWithString: "")
    let durationLabel = NSTextField(labelWithString: "")
    let heatTrack = NSView()
    let heatFill = NSView()
    let sizeLabel = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        pathLabel.lineBreakMode = .byTruncatingTail
        hostLabel.lineBreakMode = .byTruncatingMiddle
        durationLabel.alignment = .right
        sizeLabel.alignment = .right

        heatTrack.wantsLayer = true
        heatTrack.layer?.cornerRadius = 1.5
        heatFill.wantsLayer = true
        heatFill.layer?.cornerRadius = 1.5
        heatTrack.addSubview(heatFill)

        for v in [statusLabel, methodLabel, pathLabel, hostLabel, durationLabel, heatTrack, sizeLabel] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }

        let compact = identifier.rawValue == "CompactEntryCell"
        sizeLabel.isHidden = compact
        durationLabel.isHidden = compact
        heatTrack.isHidden = compact
        NSLayoutConstraint.activate([
            statusLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            statusLabel.widthAnchor.constraint(equalToConstant: 48),
            statusLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            methodLabel.leadingAnchor.constraint(equalTo: statusLabel.trailingAnchor, constant: 8),
            methodLabel.widthAnchor.constraint(equalToConstant: 44),
            methodLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            sizeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            sizeLabel.widthAnchor.constraint(equalToConstant: compact ? 0 : 56),
            sizeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            durationLabel.trailingAnchor.constraint(equalTo: sizeLabel.leadingAnchor, constant: compact ? 0 : -8),
            durationLabel.widthAnchor.constraint(equalToConstant: compact ? 0 : 54),
            durationLabel.topAnchor.constraint(equalTo: topAnchor, constant: 8),

            heatTrack.trailingAnchor.constraint(equalTo: durationLabel.trailingAnchor),
            heatTrack.widthAnchor.constraint(equalToConstant: 46),
            heatTrack.heightAnchor.constraint(equalToConstant: 3),
            heatTrack.topAnchor.constraint(equalTo: durationLabel.bottomAnchor, constant: 4),

            pathLabel.leadingAnchor.constraint(equalTo: methodLabel.trailingAnchor, constant: 8),
            pathLabel.trailingAnchor.constraint(lessThanOrEqualTo: durationLabel.leadingAnchor, constant: -8),
            pathLabel.topAnchor.constraint(equalTo: topAnchor, constant: 5),

            hostLabel.leadingAnchor.constraint(equalTo: pathLabel.leadingAnchor),
            hostLabel.trailingAnchor.constraint(lessThanOrEqualTo: durationLabel.leadingAnchor, constant: -8),
            hostLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5)
        ])
    }

    required init?(coder: NSCoder) {
        return nil
    }
}

private struct NetworkWaterfallTableView: NSViewRepresentable {
    let compact: Bool
    let suspended: Bool
    let entries: [NetworkCaptureEntry]
    let selectedID: UUID?
    let starredIDs: Set<UUID>
    let diffBaselineID: UUID?
    let autoScrollToLatest: Bool
    let onSelect: (UUID?) -> Void
    let onDoubleClick: (UUID) -> Void
    let onToggleStar: (UUID) -> Void
    let onSetDiffBaseline: (NetworkCaptureEntry) -> Void
    let onCompareWithBaseline: (NetworkCaptureEntry) -> Void
    let onCreateMock: (NetworkCaptureEntry) -> Void
    let onCreateMapRemote: (NetworkCaptureEntry) -> Void
    let onEditReplay: (NetworkCaptureEntry) -> Void
    let onPinHost: (String) -> Void
    let onMuteHost: (String) -> Void
    let onBypassHost: (String) -> Void
    let onCopyCurl: (NetworkCaptureEntry) -> Void
    let onCopyQABug: (NetworkCaptureEntry) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.clipsToBounds = true

        let table = NSTableView()
        table.style = .plain
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = 42
        table.intercellSpacing = NSSize(width: 0, height: 1)
        table.selectionHighlightStyle = .regular
        table.usesAlternatingRowBackgroundColors = false
        table.allowsEmptySelection = true

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("request"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)

        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        table.target = context.coordinator
        table.doubleAction = #selector(Coordinator.handleDoubleClick)
        table.menu = context.coordinator.buildContextMenu()

        scroll.documentView = table
        context.coordinator.tableView = table
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard !suspended else { return }
        let coordinator = context.coordinator
        let enabledFollowing = !coordinator.parent.autoScrollToLatest && autoScrollToLatest
        let layoutChanged = coordinator.parent.compact != compact
        coordinator.parent = self
        guard let table = coordinator.tableView else { return }
        let previous = coordinator.entries
        let atBottom = table.visibleRect.maxY >= table.bounds.maxY - 2
        let visible = table.rows(in: table.visibleRect)
        let anchor = previous.indices.contains(visible.location) ? previous[visible.location].id : nil
        let delta = anchor == nil ? 0 : table.visibleRect.minY - table.rect(ofRow: visible.location).minY
        let metadataChanged = coordinator.lastStarredIDs != starredIDs || coordinator.lastDiffBaselineID != diffBaselineID
        let appendOnly = entries.count > previous.count && zip(previous, entries).allSatisfy { $0.id == $1.id }
        let changed = previous.count != entries.count || !zip(previous, entries).allSatisfy { $0.id == $1.id }
        let oldMaximum = coordinator.maxDurationMs
        coordinator.entries = entries
        coordinator.lastStarredIDs = starredIDs
        coordinator.lastDiffBaselineID = diffBaselineID
        coordinator.applyingUpdates = true
        defer { coordinator.applyingUpdates = false }
        if appendOnly && !layoutChanged {
            coordinator.maxDurationMs = entries.dropFirst(previous.count).reduce(oldMaximum) { max($0, $1.durationMs) }
            table.insertRows(at: IndexSet(integersIn: previous.count..<entries.count), withAnimation: [])
        } else if changed || layoutChanged {
            coordinator.maxDurationMs = entries.reduce(500) { max($0, $1.durationMs) }
            table.reloadData()
            if !atBottom, let anchor, let index = entries.firstIndex(where: { $0.id == anchor }) {
                table.scroll(NSPoint(x: 0, y: table.rect(ofRow: index).minY + delta))
            }
        }
        if metadataChanged || coordinator.maxDurationMs != oldMaximum {
            let rows = table.rows(in: table.visibleRect)
            if rows.length > 0 {
                table.reloadData(forRowIndexes: IndexSet(integersIn: rows.location..<NSMaxRange(rows)),
                                 columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
            }
        }
        if !entries.isEmpty && (enabledFollowing || (autoScrollToLatest && changed && atBottom && selectedID == nil)) {
            table.scrollRowToVisible(entries.count - 1)
        }
        if let selID = selectedID, let idx = entries.firstIndex(where: { $0.id == selID }) {
            if table.selectedRow != idx {
                table.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
            }
        } else if table.selectedRow != -1 {
            table.deselectAll(nil)
        }
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuItemValidation {
        func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
            guard let entry = targetEntry() else { return false }
            return menuItem.action != #selector(handleEditReplay) || entry.canReplay
        }

        var parent: NetworkWaterfallTableView
        var entries: [NetworkCaptureEntry] = []
        var lastStarredIDs: Set<UUID> = []
        var lastDiffBaselineID: UUID? = nil
        var applyingUpdates = false
        var maxDurationMs: Int = 500
        weak var tableView: NSTableView?

        init(parent: NetworkWaterfallTableView) {
            self.parent = parent
            self.entries = parent.entries
            self.maxDurationMs = parent.entries.reduce(500) { max($0, $1.durationMs) }
            self.lastStarredIDs = parent.starredIDs
            self.lastDiffBaselineID = parent.diffBaselineID
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            entries.count
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let id = NSUserInterfaceItemIdentifier("SubtleRow")
            if let existing = tableView.makeView(withIdentifier: id, owner: self) as? SubtleSelectionRowView {
                return existing
            }
            let v = SubtleSelectionRowView()
            v.identifier = id
            return v
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard row < entries.count else { return 42 }
            return entries[row].isMarker ? 26 : 42
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row < entries.count else { return nil }
            let item = entries[row]
            let cellID = NSUserInterfaceItemIdentifier(item.isMarker ? "MarkerCell" : (parent.compact ? "CompactEntryCell" : "MultiColumnEntryCell"))

            if item.isMarker {
                let cell = (tableView.makeView(withIdentifier: cellID, owner: self) as? NSTableCellView) ?? {
                    let c = NSTableCellView()
                    c.identifier = cellID
                    let label = NSTextField(labelWithString: "")
                    label.translatesAutoresizingMaskIntoConstraints = false
                    label.tag = 10
                    c.addSubview(label)
                    NSLayoutConstraint.activate([
                        label.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 12),
                        label.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -12),
                        label.centerYAnchor.constraint(equalTo: c.centerYAnchor)
                    ])
                    return c
                }()
                let label = cell.viewWithTag(10) as? NSTextField
                label?.stringValue = "⚑  \(item.markerLabel ?? "")"
                label?.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
                label?.textColor = .systemIndigo
                return cell
            }

            let cell = (tableView.makeView(withIdentifier: cellID, owner: self) as? WaterfallEntryCellView)
                ?? WaterfallEntryCellView(identifier: cellID)

            let kindBadge = item.kind.badgeText
            let statusText: String = {
                if item.kind == .mocked { return "MOCK" }
                if item.kind == .mappedRemote { return item.statusCode.map { "\($0)" } ?? "MAP" }
                if let code = item.statusCode { return "\(code)" }
                return kindBadge
            }()
            cell.statusLabel.stringValue = statusText
            cell.statusLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold)
            let statusNSColor: NSColor = {
                if item.kind == .mocked || item.kind == .mappedRemote { return NSColor.systemPurple }
                if item.kind == .websocket { return NSColor.systemTeal }
                if item.isError { return NSColor.systemRed }
                if let code = item.statusCode, (200..<300).contains(code) { return NSColor.systemGreen }
                return NSColor.secondaryLabelColor
            }()
            cell.statusLabel.textColor = statusNSColor

            cell.methodLabel.stringValue = item.method
            cell.methodLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
            let methodNSColor: NSColor = {
                switch item.method.uppercased() {
                case "GET": return NSColor.systemBlue
                case "POST": return NSColor.systemGreen
                case "PUT", "PATCH": return NSColor.systemOrange
                case "DELETE": return NSColor.systemRed
                case "WS": return NSColor.systemTeal
                default: return NSColor.secondaryLabelColor
                }
            }()
            cell.methodLabel.textColor = methodNSColor

            let isStarred = parent.starredIDs.contains(item.id)
            let isDiffBase = parent.diffBaselineID == item.id
            let prefixMarks = (isStarred ? "★ " : "") + (isDiffBase ? "⇄ " : "")
            let fullPath = item.query.isEmpty ? item.path : "\(item.path)?\(item.query)"
            cell.toolTip = fullPath + " · \(item.durationMs) ms · " + item.formattedSize
            cell.pathLabel.stringValue = prefixMarks + fullPath
            cell.pathLabel.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium)
            cell.pathLabel.textColor = item.isError ? NSColor.systemRed : (isStarred ? NSColor.systemOrange : NSColor.labelColor)

            let subtitleSuffix = item.mappedRemoteRuleName.map { "映射→\($0)" } ?? kindBadge
            cell.hostLabel.stringValue = "\(item.host) · \(subtitleSuffix)"
            cell.hostLabel.font = NSFont.systemFont(ofSize: 10.5)
            cell.hostLabel.textColor = item.kind == .mappedRemote ? NSColor.systemPurple : NSColor.secondaryLabelColor

            cell.durationLabel.stringValue = item.durationMs >= 1000
                ? String(format: "%.2fs", Double(item.durationMs) / 1000.0)
                : "\(item.durationMs)ms"
            cell.durationLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: item.durationMs >= 1000 ? .semibold : .regular)
            cell.durationLabel.textColor = item.durationMs >= 3000 ? NSColor.systemRed : (item.durationMs >= 1000 ? NSColor.systemOrange : NSColor.secondaryLabelColor)

            let ratio = max(0.08, min(1.0, CGFloat(item.durationMs) / CGFloat(max(maxDurationMs, 1))))
            let heatColor: NSColor = item.durationMs >= 3000
                ? NSColor.systemRed
                : (item.durationMs >= 1000 ? NSColor.systemOrange : NSColor.systemTeal)
            cell.heatTrack.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
            cell.heatFill.layer?.backgroundColor = heatColor.withAlphaComponent(0.75).cgColor
            cell.heatFill.frame = NSRect(x: 0, y: 0, width: max(3, floor(46.0 * ratio)), height: 3)

            cell.sizeLabel.stringValue = item.formattedSize
            cell.sizeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
            cell.sizeLabel.textColor = NSColor.tertiaryLabelColor

            return cell
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !applyingUpdates, let table = tableView else { return }
            let row = table.selectedRow
            if row >= 0 && row < entries.count {
                parent.onSelect(entries[row].id)
            } else {
                parent.onSelect(nil)
            }
        }

        func buildContextMenu() -> NSMenu {
            let menu = NSMenu()
            menu.addItem(NSMenuItem(title: "标星 / 取消收藏", action: #selector(handleToggleStar), keyEquivalent: ""))
            menu.addItem(NSMenuItem(title: "设为 Diff 对比基准", action: #selector(handleSetDiffBase), keyEquivalent: ""))
            menu.addItem(NSMenuItem(title: "与基准执行 Diff 对比…", action: #selector(handleCompareDiff), keyEquivalent: ""))
            menu.addItem(.separator())
            menu.addItem(NSMenuItem(title: "Mock 此接口响应…", action: #selector(handleCreateMock), keyEquivalent: ""))
            menu.addItem(NSMenuItem(title: "Map Remote 环境映射…", action: #selector(handleCreateMapRemote), keyEquivalent: ""))
            menu.addItem(NSMenuItem(title: "修改参数并重发…", action: #selector(handleEditReplay), keyEquivalent: ""))
            menu.addItem(.separator())
            menu.addItem(NSMenuItem(title: "复制为 cURL 命令", action: #selector(handleCopyCurl), keyEquivalent: ""))
            menu.addItem(NSMenuItem(title: "复制 QA 缺陷单（自动脱敏）", action: #selector(handleCopyQABug), keyEquivalent: ""))
            menu.addItem(.separator())
            menu.addItem(NSMenuItem(title: "置顶关注此域名", action: #selector(handlePinHost), keyEquivalent: ""))
            menu.addItem(NSMenuItem(title: "静音隐藏此域名（过滤噪音）", action: #selector(handleMuteHost), keyEquivalent: ""))
            menu.addItem(NSMenuItem(title: "将此域名设为「直连放行」", action: #selector(handleBypassHost), keyEquivalent: ""))
            for item in menu.items {
                item.target = self
            }
            return menu
        }

        @objc func handleDoubleClick() {
            guard let table = tableView else { return }
            let row = table.clickedRow
            guard row >= 0, row < entries.count, !entries[row].isMarker else { return }
            parent.onDoubleClick(entries[row].id)
        }

        private func targetEntry() -> NetworkCaptureEntry? {
            guard let table = tableView else { return nil }
            let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
            guard row >= 0, row < entries.count, !entries[row].isMarker else { return nil }
            return entries[row]
        }

        @objc private func handleToggleStar() {
            if let entry = targetEntry() { parent.onToggleStar(entry.id) }
        }
        @objc private func handleSetDiffBase() {
            if let entry = targetEntry() { parent.onSetDiffBaseline(entry) }
        }
        @objc private func handleCompareDiff() {
            if let entry = targetEntry() { parent.onCompareWithBaseline(entry) }
        }
        @objc private func handleCreateMock() {
            if let entry = targetEntry() { parent.onCreateMock(entry) }
        }
        @objc private func handleCreateMapRemote() {
            if let entry = targetEntry() { parent.onCreateMapRemote(entry) }
        }
        @objc private func handleEditReplay() {
            if let entry = targetEntry() { parent.onEditReplay(entry) }
        }
        @objc private func handleCopyCurl() {
            if let entry = targetEntry() { parent.onCopyCurl(entry) }
        }
        @objc private func handleCopyQABug() {
            if let entry = targetEntry() { parent.onCopyQABug(entry) }
        }
        @objc private func handlePinHost() {
            if let entry = targetEntry() { parent.onPinHost(entry.host) }
        }
        @objc private func handleMuteHost() {
            if let entry = targetEntry() { parent.onMuteHost(entry.host) }
        }
        @objc private func handleBypassHost() {
            if let entry = targetEntry() { parent.onBypassHost(entry.host) }
        }
    }
}

// MARK: - 修改参数并重发弹窗（Edit & Replay）

private struct NetworkEditReplaySheet: View {
    @State private var method: String
    @State private var urlString: String
    @State private var headersText: String
    @State private var bodyText: String
    let onSend: (String, String, [(key: String, value: String)], String) -> Void
    let onCancel: () -> Void

    init(
        entry: NetworkCaptureEntry,
        onSend: @escaping (String, String, [(key: String, value: String)], String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self._method = State(initialValue: entry.method)
        self._urlString = State(initialValue: entry.fullURL)
        self._headersText = State(initialValue: entry.requestHeaders.map { "\($0.key): \($0.value)" }.joined(separator: "\n"))
        self._bodyText = State(initialValue: NetworkCaptureStore.prettyPrintedJSON(from: entry.requestBodyData)
                               ?? String(data: entry.requestBodyData, encoding: .utf8) ?? "")
        self.onSend = onSend
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                QuietGlyphBadge(icon: "paperplane.fill", tint: .blue, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text("修改参数并重发请求（Edit & Replay）")
                        .font(AppFont.sectionTitle)
                    Text("直接微调请求方法、URL、Header 或 Body，快速复现接口边界条件")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            HStack(spacing: 8) {
                Picker("", selection: $method) {
                    ForEach(["GET", "POST", "PUT", "PATCH", "DELETE"], id: \.self) { m in
                        Text(m).tag(m)
                    }
                }
                .labelsHidden()
                .frame(width: 90)
                TextField("https://api.example.com/…", text: $urlString)
                    .textFieldStyle(.roundedBorder)
                    .font(AppFont.monoSmall)
            }

            Text("请求头（每行 Key: Value）")
                .font(AppFont.caption)
                .foregroundStyle(.secondary)
            TextEditor(text: $headersText)
                .font(AppFont.code(11.5))
                .scrollContentBackground(.hidden)
                .frame(height: 110)
                .padding(6)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: AppStroke.hairline)
                )

            Text("请求体 Body")
                .font(AppFont.caption)
                .foregroundStyle(.secondary)
            TextEditor(text: $bodyText)
                .font(AppFont.code(11.5))
                .scrollContentBackground(.hidden)
                .frame(minHeight: 130)
                .padding(6)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: AppStroke.hairline)
                )

            HStack {
                Spacer()
                Button("取消") { onCancel() }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("发送请求") {
                    let parsedHeaders: [(key: String, value: String)] = headersText
                        .components(separatedBy: .newlines)
                        .compactMap { line in
                            guard let idx = line.firstIndex(of: ":") else { return nil }
                            let k = String(line[..<idx]).trimmingCharacters(in: .whitespaces)
                            let v = String(line[line.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
                            return k.isEmpty ? nil : (k, v)
                        }
                    onSend(method, urlString.trimmingCharacters(in: .whitespacesAndNewlines), parsedHeaders, bodyText)
                }
                .buttonStyle(.borderedProminent)
                .disabled(urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 580)
    }
}

// MARK: - 本地 Mock 规则编辑器

private struct NetworkMockRuleEditorSheet: View {
    @State var rule: NetworkMockRule
    let onSave: (NetworkMockRule) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                QuietGlyphBadge(icon: "wand.and.stars", tint: .purple, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text("编辑本地 Mock 响应规则")
                        .font(AppFont.sectionTitle)
                    Text("不改后端代码，直接让手机收到指定状态码、延迟或 JSON 数据")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("启用", isOn: $rule.isEnabled)
                    .toggleStyle(.switch)
            }

            HStack(spacing: 6) {
                Text("快捷预设：")
                    .font(AppFont.caption)
                    .foregroundStyle(.secondary)
                Button("500 服务异常") {
                    rule.statusCode = 500
                    rule.responseBody = "{\n  \"code\": 500,\n  \"message\": \"Internal Server Error (Mock)\"\n}"
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("401 登录过期") {
                    rule.statusCode = 401
                    rule.responseBody = "{\n  \"code\": 401,\n  \"message\": \"Token expired (Mock)\"\n}"
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("空列表数据") {
                    rule.statusCode = 200
                    rule.responseBody = "{\n  \"code\": 0,\n  \"data\": {\n    \"list\": [],\n    \"total\": 0\n  }\n}"
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("弱网 2000ms") {
                    rule.delayMs = 2000
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("规则名称").frame(width: 78, alignment: .leading)
                    TextField("例如：订单列表空态测试", text: $rule.name)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("匹配域名")
                    TextField("留空匹配任意域名，支持 *.api.com", text: $rule.hostPattern)
                        .textFieldStyle(.roundedBorder)
                        .font(AppFont.monoSmall)
                }
                GridRow {
                    Text("匹配路径")
                    TextField("例如 /api/v1/orders*", text: $rule.pathPattern)
                        .textFieldStyle(.roundedBorder)
                        .font(AppFont.monoSmall)
                }
                GridRow {
                    Text("方法与状态")
                    HStack(spacing: 8) {
                        Picker("", selection: $rule.method) {
                            ForEach(["ALL", "GET", "POST", "PUT", "DELETE", "PATCH"], id: \.self) { m in
                                Text(m).tag(m)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 88)

                        Text("状态码")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                        TextField("200", value: $rule.statusCode, format: .number.grouping(.never))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 68)
                            .monospacedDigit()

                        Text("延迟(ms)")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                        TextField("0", value: $rule.delayMs, format: .number.grouping(.never))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 74)
                            .monospacedDigit()
                    }
                }
            }
            .font(AppFont.body)

            HStack {
                Text("返回内容（JSON / 文本）")
                    .font(AppFont.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if rule.contentType.lowercased().contains("json") && !rule.responseBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let isValidJSON = (try? JSONSerialization.jsonObject(with: Data(rule.responseBody.utf8))) != nil
                    Text(isValidJSON ? "JSON 语法有效" : "JSON 语法有误（请检查引号或逗号）")
                        .font(AppFont.micro)
                        .foregroundStyle(isValidJSON ? .green : .orange)
                }
                Button("格式化 JSON") {
                    if let pretty = NetworkCaptureStore.prettyPrintedJSON(from: Data(rule.responseBody.utf8)) {
                        rule.responseBody = pretty
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            TextEditor(text: $rule.responseBody)
                .font(AppFont.code(12))
                .scrollContentBackground(.hidden)
                .frame(minHeight: 160)
                .padding(6)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: AppStroke.hairline)
                )

            HStack {
                Spacer()
                Button("取消") { onCancel() }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("保存并生效") {
                    var sanitized = rule
                    sanitized.statusCode = min(max(sanitized.statusCode, 100), 599)
                    sanitized.delayMs = min(max(sanitized.delayMs, 0), 30_000)
                    onSave(sanitized)
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)
                .disabled(rule.pathPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 560)
    }
}
