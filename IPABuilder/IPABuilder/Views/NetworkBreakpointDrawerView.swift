import SwiftUI

/// 非阻塞式实时请求/响应断点抽屉视图（与主窗口 Tab 及独立抓包窗口共享单一 `BreakpointQueueStore`）。
struct NetworkBreakpointDrawerView: View {
    @Bindable var store: AppStore
    @Bindable var queue: BreakpointQueueStore

    @State private var selectedItemID: UUID? = nil
    @State private var draftMethod: String = "GET"
    @State private var draftURL: String = ""
    @State private var draftStatusCode: String = "200"
    @State private var draftHeadersText: String = ""
    @State private var draftBodyText: String = ""
    private struct PendingMockSnapshot {
        let item: PendingBreakpointItem
        let statusCodeText: String
        let headersText: String
        let bodyText: String
    }

    @State private var validationError: String? = nil
    @State private var pendingMockSnapshot: PendingMockSnapshot? = nil

    private var selectedItem: PendingBreakpointItem? {
        if let id = selectedItemID, let match = queue.pendingItems.first(where: { $0.id == id }) {
            return match
        }
        return queue.pendingItems.first
    }

    var body: some View {
        SurfaceCard(padding: 0) {
            VStack(spacing: 0) {
                headerBar
                AppDivider()
                if let item = selectedItem {
                    HStack(spacing: 0) {
                        if queue.pendingItems.count > 1 {
                            queueSidebar
                                .frame(width: 190)
                            Divider()
                        }
                        editorPane(for: item)
                    }
                    .frame(height: 250)
                }
            }
        }
        .onChange(of: queue.pendingItems.map(\.id)) { _, ids in
            if let current = selectedItemID, ids.contains(current) { return }
            if let first = queue.pendingItems.first {
                loadDraft(from: first)
            } else {
                selectedItemID = nil
                validationError = nil
            }
        }
        .onAppear {
            if let first = selectedItem {
                loadDraft(from: first)
            }
        }
        .alert("转为持久 Mock 规则？", isPresented: Binding(
            get: { pendingMockSnapshot != nil },
            set: { if !$0 { pendingMockSnapshot = nil } }
        )) {
            Button("确认保存为持久 Mock") {
                if let snap = pendingMockSnapshot {
                    saveAsPersistentMock(from: snap)
                }
                pendingMockSnapshot = nil
            }
            Button("取消", role: .cancel) {
                pendingMockSnapshot = nil
            }
        } message: {
            Text("响应正文将持久写入本地规则，请确认已去除敏感信息（如 Token、手机号或 Cookie）。")
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "pause.circle.fill")
                .foregroundStyle(.orange)
            Text("实时断点队列（\(queue.pendingItems.count) 条挂起）")
                .font(AppFont.bodySemibold)
            Text("· 超时 120s 自动原样放行（客户端可能更早超时）")
                .font(AppFont.micro)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Button("全部原样放行") {
                queue.passThroughAllPending()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.08))
    }

    private var queueSidebar: some View {
        ScrollView {
            VStack(spacing: 4) {
                ForEach(queue.pendingItems) { item in
                    let isSelected = (selectedItem?.id == item.id)
                    Button {
                        loadDraft(from: item)
                    } label: {
                        HStack(spacing: 6) {
                            Text(item.phase == .request ? "REQ" : "RES")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(
                                    (item.phase == .request ? Color.blue : Color.purple).opacity(0.16),
                                    in: RoundedRectangle(cornerRadius: 4)
                                )
                                .foregroundStyle(item.phase == .request ? .blue : .purple)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(item.method) \(item.path)")
                                    .font(AppFont.micro)
                                    .lineLimit(1)
                                Text(item.host)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(isSelected ? Color.accentColor.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(6)
        }
    }

    private func editorPane(for item: PendingBreakpointItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                StatusPill(
                    text: item.phase == .request ? "拦截请求" : "拦截响应",
                    icon: item.phase == .request ? "arrow.up.circle.fill" : "arrow.down.circle.fill",
                    tint: item.phase == .request ? .blue : .purple
                )
                if item.phase == .request {
                    TextField("URL", text: $draftURL)
                        .textFieldStyle(.roundedBorder)
                        .font(AppFont.monoSmall)
                } else {
                    Text("状态码")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                    TextField("200", text: $draftStatusCode)
                        .textFieldStyle(.roundedBorder)
                        .font(AppFont.monoSmall)
                        .frame(width: 66)
                    Text("\(item.method) \(item.host)\(item.path)")
                        .font(AppFont.monoSmall)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                if item.phase == .response {
                    Button("转为持久 Mock") {
                        pendingMockSnapshot = PendingMockSnapshot(
                            item: item,
                            statusCodeText: draftStatusCode,
                            headersText: draftHeadersText,
                            bodyText: draftBodyText
                        )
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                }
                Button("中止", role: .destructive) {
                    _ = queue.abort(id: item.id)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                Button("原样放行") {
                    _ = queue.passThrough(id: item.id)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                Button("应用修改并放行") {
                    applyAndResume(item)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .fixedSize()
            }

            if let validationError {
                Text("⚠️ \(validationError)")
                    .font(AppFont.micro)
                    .foregroundStyle(.red)
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Headers（每行 Key: Value）")
                        .font(AppFont.micro)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $draftHeadersText)
                        .font(AppFont.monoSmall)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.12)))
                }
                .frame(width: 280)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Body（上限 256 KiB · 当前 \(draftBodyText.utf8.count) 字节）")
                        .font(AppFont.micro)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $draftBodyText)
                        .font(AppFont.monoSmall)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.12)))
                }
            }
        }
        .padding(10)
    }

    private func loadDraft(from item: PendingBreakpointItem) {
        selectedItemID = item.id
        draftMethod = item.method
        draftURL = item.urlString
        draftStatusCode = String(item.statusCode ?? 200)
        draftHeadersText = item.headers.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
        draftBodyText = item.bodyText
        validationError = nil
    }

    private func parseHeadersText(_ text: String) -> [(key: String, value: String)] {
        var result: [(key: String, value: String)] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, let colonIdx = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colonIdx]).trimmingCharacters(in: .whitespaces)
            let val = String(line[line.index(after: colonIdx)...]).trimmingCharacters(in: .whitespaces)
            if !key.isEmpty {
                result.append((key: key, value: val))
            }
        }
        return result
    }

    private func applyAndResume(_ item: PendingBreakpointItem) {
        validationError = nil
        let parsedHeaders = parseHeadersText(draftHeadersText)
        do {
            if item.phase == .request {
                let edit = BreakpointRequestEdit(
                    method: draftMethod,
                    urlString: draftURL.trimmingCharacters(in: .whitespacesAndNewlines),
                    headers: parsedHeaders,
                    bodyText: draftBodyText
                )
                let validated = try BreakpointHTTPValidator.validateAndNormalizeRequestEdit(
                    edit,
                    originalHost: item.host,
                    originalPort: item.port,
                    originalScheme: item.scheme
                )
                if validated.strippedCrossOriginCredentials {
                    store.showToast("断点修改已跨域，已自动清理原 Authorization / Cookie 头以防凭据外泄")
                }
                _ = queue.resumeRequest(id: item.id, edit: validated.edit)
            } else {
                guard let code = Int(draftStatusCode.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                    validationError = "请输入有效整数状态码（200–599）"
                    return
                }
                let edit = BreakpointResponseEdit(
                    statusCode: code,
                    headers: parsedHeaders,
                    bodyText: draftBodyText
                )
                _ = try BreakpointHTTPValidator.buildValidatedWireResponse(from: edit, headOnly: item.method.uppercased() == "HEAD", keepAlive: true)
                _ = queue.resumeResponse(id: item.id, edit: edit)
            }
        } catch {
            validationError = error.localizedDescription
        }
    }

    private func saveAsPersistentMock(from snap: PendingMockSnapshot) {
        let item = snap.item
        let code = Int(snap.statusCodeText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? (item.statusCode ?? 200)
        let contentType = parseHeadersText(snap.headersText)
            .first(where: { $0.key.caseInsensitiveCompare("Content-Type") == .orderedSame })?.value
            ?? "application/json; charset=utf-8"
        let mock = NetworkMockRule(
            name: "断点转化 · \(item.path)",
            isEnabled: true,
            hostPattern: item.host,
            pathPattern: item.path,
            method: item.method,
            statusCode: max(200, min(599, code)),
            contentType: contentType,
            responseBody: snap.bodyText
        )
        store.saveNetworkMockRule(mock)
        store.showToast("已将响应保存为持久 Mock 规则「\(mock.name)」")
    }
}

/// R2.3 四步连通性实证诊断面板（区分证书下载 vs iOS 完全信任、排除本机 `/health`、诚实展示防火墙状态）。
struct NetworkConnectivityDiagnosticsSheet: View {
    @Bindable var capture: NetworkCaptureStore
    @Environment(\.dismiss) private var dismiss
    @State private var report: ConnectivityDiagnosticReport? = nil
    @State private var isProbing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("四步连通性实证诊断", systemImage: "stethoscope")
                    .font(AppFont.sectionTitle)
                Spacer()
                Button {
                    Task { await runProbe() }
                } label: {
                    if isProbing {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("重新探测", systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isProbing)
                Button("完成") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }

            Divider()

            if let report {
                VStack(alignment: .leading, spacing: 10) {
                    stepRow(
                        step: 1,
                        title: "本机监听与局域网可达性（已排除本机 /health 自检干扰）",
                        passed: report.proxyRunning && report.localLoopbackReachable && report.lanIPReachable,
                        detail: report.proxyRunning
                            ? "监听 \(report.listenAddress):\(report.listenPort) · 环回\(report.localLoopbackReachable ? "正常" : "不可达") · 局域网 IP \(report.lanIPReachable ? "可达" : "不可达")"
                            : "抓包代理尚未开启，请先点击「开启抓包」"
                    )

                    stepRow(
                        step: 2,
                        title: "macOS 应用防火墙状态",
                        passed: report.firewallState == .off,
                        warningOnly: report.firewallState != .off,
                        detail: report.firewallState.title
                    )

                    stepRow(
                        step: 3,
                        title: "真机接入与证书下载实证",
                        passed: !report.remoteClientIPs.isEmpty && report.hasServedCertDownload,
                        warningOnly: report.remoteClientIPs.isEmpty || !report.hasServedCertDownload,
                        detail: {
                            let ipText = report.remoteClientIPs.isEmpty
                                ? "尚未收到远端真机请求（本机 /health 不计入）"
                                : "已接入客户端：\(report.remoteClientIPs.joined(separator: ", "))（共 \(report.remoteConnectionCount) 次远端连接）"
                            let certText = report.hasServedCertDownload
                                ? "已下载根证书描述文件（注意：已下载 ≠ 已在 iPhone「设置 › 通用 › 关于本机 › 证书信任设置」中开启完全信任）"
                                : "尚未检测到证书下载记录"
                            return "\(ipText) · \(certText)"
                        }()
                    )

                    stepRow(
                        step: 4,
                        title: "HTTPS 明文解密与 SSL Pinning 实证",
                        passed: report.hasDecryptedAnyHTTPS && report.tlsHandshakeFailureCount == 0,
                        warningOnly: report.tlsHandshakeFailureCount > 0 || !report.hasDecryptedAnyHTTPS,
                        detail: {
                            if report.hasDecryptedAnyHTTPS && report.tlsHandshakeFailureCount == 0 {
                                return "已成功解密本代次 HTTPS 流量，零 TLS 握手异常"
                            }
                            if report.tlsHandshakeFailureCount > 0 {
                                return "已观测到 \(report.tlsHandshakeFailureCount) 次 TLS 握手拒绝：请先确认 iOS 已开启根证书完全信任；若仅特定域名失败，可能为 App SSL Pinning，可加入直连绕过清单"
                            }
                            return "本代次尚未收到 HTTPS 明文流量，请打开目标 App 触发接口请求"
                        }()
                    )
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在执行本地环回、局域网可达性与系统防火墙实证探测...")
                        .font(AppFont.body)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 24)
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(width: 560, height: 390)
        .task {
            await runProbe()
        }
    }

    private func stepRow(step: Int, title: String, passed: Bool, warningOnly: Bool = false, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: passed ? "checkmark.circle.fill" : (warningOnly ? "exclamationmark.triangle.fill" : "xmark.circle.fill"))
                .foregroundStyle(passed ? .green : (warningOnly ? .orange : .red))
                .font(.system(size: 16))
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text("第 \(step) 步 · \(title)")
                    .font(AppFont.bodySemibold)
                Text(detail)
                    .font(AppFont.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
    }

    private func runProbe() async {
        isProbing = true
        report = await capture.runFourStepConnectivityDiagnostics()
        isProbing = false
    }
}
