import Foundation
import Observation

// MARK: - Breakpoint Phase, Decision & Wire-Level Validation

nonisolated enum BreakpointPhase: String, Sendable {
    case request
    case response
}

nonisolated struct BreakpointRequestEdit: Sendable, Equatable {
    var method: String
    var urlString: String
    var headers: [(key: String, value: String)]
    var bodyText: String

    static func == (lhs: BreakpointRequestEdit, rhs: BreakpointRequestEdit) -> Bool {
        lhs.method == rhs.method
            && lhs.urlString == rhs.urlString
            && lhs.bodyText == rhs.bodyText
            && lhs.headers.count == rhs.headers.count
            && zip(lhs.headers, rhs.headers).allSatisfy { $0.key == $1.key && $0.value == $1.value }
    }
}

nonisolated struct BreakpointResponseEdit: Sendable, Equatable {
    var statusCode: Int
    var headers: [(key: String, value: String)]
    var bodyText: String

    static func == (lhs: BreakpointResponseEdit, rhs: BreakpointResponseEdit) -> Bool {
        lhs.statusCode == rhs.statusCode
            && lhs.bodyText == rhs.bodyText
            && lhs.headers.count == rhs.headers.count
            && zip(lhs.headers, rhs.headers).allSatisfy { $0.key == $1.key && $0.value == $1.value }
    }
}

nonisolated enum BreakpointRequestDecision: Sendable {
    case passThrough
    case modified(BreakpointRequestEdit)
    case abort
}

nonisolated enum BreakpointResponseDecision: Sendable {
    case passThrough
    case modified(BreakpointResponseEdit)
    case abort
}

nonisolated enum BreakpointValidationError: LocalizedError, Sendable {
    case invalidStatusCode(Int)
    case bodyExceedsLimit(bytes: Int, limit: Int)
    case invalidHeaderCRLF(String)
    case invalidRequestURL(String)

    var errorDescription: String? {
        switch self {
        case .invalidStatusCode(let code):
            return "非法 HTTP 状态码 \(code)（必须在 100–599 之间）"
        case .bodyExceedsLimit(let bytes, let limit):
            return "修改后正文体积（\(bytes) 字节）超过断点安全上限（\(limit) 字节）"
        case .invalidHeaderCRLF(let key):
            return "请求/响应头「\(key)」包含非法换行符或控制字符（防 CRLF 注入）"
        case .invalidRequestURL(let url):
            return "修改后的请求 URL 无效：\(url)"
        }
    }
}

/// 严格一期断点 HTTP 线级边界校验与头重算工具（纯函数，全量可单测）。
nonisolated enum BreakpointHTTPValidator {
    static let maxBodyBytes = 256 * 1024 // 256 KiB

    private static let binaryContentTypePrefixes = [
        "image/", "video/", "audio/", "font/",
        "application/octet-stream", "application/pdf",
        "application/zip", "application/gzip", "application/x-protobuf",
        "multipart/form-data", "text/event-stream"
    ]

    /// 判定请求是否满足一期断点严格准入（完整、已知长度、未压缩、非 chunked、小文本 ≤ 256 KiB）。
    static func isRequestEligible(
        method: String,
        headers: [(key: String, value: String)],
        body: Data,
        hasStreamingUpload: Bool
    ) -> Bool {
        guard !hasStreamingUpload else { return false }
        let upper = method.uppercased()
        guard upper != "CONNECT" else { return false }
        for h in headers {
            let k = h.key.lowercased()
            let v = h.value.lowercased()
            if k == "transfer-encoding" { return false }
            if k == "content-encoding" && v.trimmingCharacters(in: .whitespaces) != "identity" { return false }
            if k == "upgrade" && v.contains("websocket") { return false }
            if k == "content-type" && binaryContentTypePrefixes.contains(where: { v.hasPrefix($0) }) { return false }
        }
        guard body.count <= maxBodyBytes else { return false }
        if !body.isEmpty && String(data: body, encoding: .utf8) == nil { return false }
        return true
    }

    /// 判定响应头是否满足一期断点严格准入（已知长度、未压缩、非 chunked、非 SSE/二进制、≤ 256 KiB）。
    static func isResponseHeadersEligible(
        method: String,
        statusCode: Int,
        headers: [(key: String, value: String)],
        expectedContentLength: Int64
    ) -> Bool {
        if method.uppercased() == "HEAD" || [204, 205, 304].contains(statusCode) {
            return true
        }
        for h in headers {
            let k = h.key.lowercased()
            let v = h.value.lowercased().trimmingCharacters(in: .whitespaces)
            if k == "transfer-encoding" { return false }
            if k == "content-encoding" && !v.isEmpty && v != "identity" { return false }
            if k == "content-type" && binaryContentTypePrefixes.contains(where: { v.hasPrefix($0) }) { return false }
        }
        // 未知长度（-1）或超过 256 KiB 直接旁路
        guard expectedContentLength >= 0 && expectedContentLength <= Int64(maxBodyBytes) else {
            return false
        }
        return true
    }

    /// 校验修改后的请求头与正文，跨域改写时自动清理 `Authorization` / `Cookie` 防止凭据泄漏到第三方主机。
    static func validateAndNormalizeRequestEdit(
        _ edit: BreakpointRequestEdit,
        originalHost: String,
        originalPort: Int,
        originalScheme: String
    ) throws -> (edit: BreakpointRequestEdit, strippedCrossOriginCredentials: Bool) {
        guard let newURL = URLComponents(string: edit.urlString),
              let newHost = newURL.host, !newHost.isEmpty,
              let newScheme = newURL.scheme?.lowercased(),
              ["http", "https"].contains(newScheme) else {
            throw BreakpointValidationError.invalidRequestURL(edit.urlString)
        }
        let bodyBytes = Data(edit.bodyText.utf8)
        if bodyBytes.count > maxBodyBytes {
            throw BreakpointValidationError.bodyExceedsLimit(bytes: bodyBytes.count, limit: maxBodyBytes)
        }
        try validateHeadersNoCRLF(edit.headers)

        let newPort = newURL.port ?? (newScheme == "https" ? 443 : 80)
        let isCrossOrigin = newScheme != originalScheme.lowercased()
            || newHost.lowercased() != originalHost.lowercased()
            || newPort != originalPort

        var cleanedHeaders: [(key: String, value: String)] = []
        var strippedCreds = false
        let defaultNewPort = (newScheme == "https" && newPort == 443) || (newScheme == "http" && newPort == 80)
        let newHostHeader = defaultNewPort ? newHost : "\(newHost):\(newPort)"
        for h in edit.headers {
            let lower = h.key.lowercased()
            if lower == "content-length" || lower == "transfer-encoding"
                || lower == "content-encoding" || lower == "content-md5"
                || lower == "digest" || lower == "content-digest" || lower == "repr-digest" {
                continue
            }
            if isCrossOrigin && lower == "host" {
                // 跨域改写必须同步更新 Host 头，避免将旧主机 Host 发往新目标服务器
                continue
            }
            if isCrossOrigin && (lower == "authorization" || lower == "cookie" || lower == "proxy-authorization") {
                strippedCreds = true
                continue
            }
            cleanedHeaders.append(h)
        }
        if isCrossOrigin {
            cleanedHeaders.insert(("Host", newHostHeader), at: 0)
        }
        if !bodyBytes.isEmpty && !["GET", "HEAD"].contains(edit.method.uppercased()) {
            cleanedHeaders.append(("Content-Length", String(bodyBytes.count)))
        }

        var normalized = edit
        normalized.headers = cleanedHeaders
        return (normalized, strippedCreds)
    }

    /// 校验修改后的响应并组装完整线级 HTTP/1.1 响应报文（精确重算 Content-Length、与 chunked 严格二选一、清除失效强 ETag/摘要头、正确处理 HEAD/204/205/304）。
    static func buildValidatedWireResponse(
        from edit: BreakpointResponseEdit,
        headOnly: Bool,
        keepAlive: Bool
    ) throws -> (wireData: Data, finalHeaders: [(key: String, value: String)], finalBody: Data) {
        guard (200...599).contains(edit.statusCode) else {
            throw BreakpointValidationError.invalidStatusCode(edit.statusCode)
        }
        try validateHeadersNoCRLF(edit.headers)

        let noBodyStatus = [204, 205, 304].contains(edit.statusCode)
        let rawBody = (headOnly || noBodyStatus) ? Data() : Data(edit.bodyText.utf8)
        if rawBody.count > maxBodyBytes {
            throw BreakpointValidationError.bodyExceedsLimit(bytes: rawBody.count, limit: maxBodyBytes)
        }

        let strippedKeys: Set<String> = [
            "connection", "proxy-connection", "keep-alive",
            "transfer-encoding", "content-length", "content-encoding",
            "etag", "content-md5", "digest", "repr-digest", "content-digest"
        ]
        var finalHeaders: [(key: String, value: String)] = []
        for h in edit.headers {
            let lower = h.key.lowercased()
            guard !strippedKeys.contains(lower) else { continue }
            finalHeaders.append(h)
        }

        let reason = NetworkProxyServer.standardHTTPReasonPhrase(for: edit.statusCode)
        var raw = "HTTP/1.1 \(edit.statusCode) \(reason)\r\n"
        for h in finalHeaders {
            raw += "\(h.key): \(h.value)\r\n"
        }
        if !headOnly && !noBodyStatus {
            raw += "Content-Length: \(rawBody.count)\r\n"
            finalHeaders.append(("Content-Length", String(rawBody.count)))
        } else if edit.statusCode == 205 {
            raw += "Content-Length: 0\r\n"
            finalHeaders.append(("Content-Length", "0"))
        }
        raw += keepAlive ? "Connection: keep-alive\r\n\r\n" : "Connection: close\r\n\r\n"

        var wire = Data(raw.utf8)
        if !rawBody.isEmpty {
            wire.append(rawBody)
        }
        return (wire, finalHeaders, rawBody)
    }

    static func validateHeadersNoCRLF(_ headers: [(key: String, value: String)]) throws {
        // RFC 9110 §5.6.2 token (tchar) 严格校验原始 Header 名称，杜绝首尾/内部空白或非法字符走私
        let isValidTokenChar: (UnicodeScalar) -> Bool = { s in
            let v = s.value
            if (0x30...0x39).contains(v) || (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v) {
                return true
            }
            switch v {
            case 0x21, 0x23, 0x24, 0x25, 0x26, 0x27, 0x2A, 0x2B, 0x2D, 0x2E, 0x5E, 0x5F, 0x60, 0x7C, 0x7E:
                return true
            default:
                return false
            }
        }
        let hasInvalidValueScalar: (String) -> Bool = { text in
            text.unicodeScalars.contains { s in
                let v = s.value
                // 拒绝 CR/LF/NUL 与除 HTAB(0x09) 外的全部 ASCII 控制字符 (0x00-0x1F, 0x7F)
                return (v < 0x20 && v != 0x09) || v == 0x7F
            }
        }
        for h in headers {
            if h.key.isEmpty || !h.key.unicodeScalars.allSatisfy(isValidTokenChar) {
                throw BreakpointValidationError.invalidHeaderCRLF(h.key)
            }
            if hasInvalidValueScalar(h.value) {
                throw BreakpointValidationError.invalidHeaderCRLF(h.key)
            }
        }
    }
}

// MARK: - Pending Breakpoint Snapshot (Shared Across Main Tab & Standalone Window)

nonisolated struct PendingBreakpointItem: Identifiable, Sendable {
    let id: UUID
    let ruleID: UUID
    let ruleName: String
    let connectionID: UUID
    let phase: BreakpointPhase
    let createdAt: Date
    let deadline: ContinuousClock.Instant
    let timeoutSeconds: TimeInterval
    let method: String
    let scheme: String
    let host: String
    let port: Int
    let path: String
    let urlString: String
    let statusCode: Int?
    let headers: [(key: String, value: String)]
    let bodyText: String
    let payloadBytes: Int
}

/// 跨主窗口 Tab 与独立抓包窗口共享的原子断点队列仓库：
/// - 原子终态锁（`pending → resolved` 严格仅可消费一次，杜绝双窗竞态二次 resume 崩溃）；
/// - 预算上界：全局 ≤ 32 项、单连接 ≤ 1 项、总字节 ≤ 8 MiB（耗尽自动旁路原样放行并计数）；
/// - 单调时钟 120s 超时原样放行；关规则/关总开关/关闭最后窗口 → 原样放行；断连/停代理/退出 → 安全取消。
@Observable
final class BreakpointQueueStore {
    nonisolated static let maxGlobalPendingItems = 32
    nonisolated static let maxPendingPerConnection = 1
    nonisolated static let maxGlobalPendingBytes = 8 * 1024 * 1024
    nonisolated static let defaultTimeoutSeconds: TimeInterval = 120

    var isEnabled: Bool = false {
        didSet {
            registry.setEnabled(isEnabled)
            if !isEnabled {
                passThroughAllPending()
            }
        }
    }
    private(set) var pendingItems: [PendingBreakpointItem] = []
    private(set) var bypassedDueToBudgetCount: Int = 0
    private(set) var openDebuggerViewCount: Int = 0

    /// 供代理层免跳主线程原子检查：总开关开启且不存在“已关闭最后可操作抓包窗口”场景时才激活断点与 `Accept-Encoding: identity`。
    nonisolated var isActivelyIntercepting: Bool {
        registry.isActivelyIntercepting()
    }

    var timeoutSeconds: TimeInterval {
        get { registry.getTimeoutSeconds() }
        set { registry.setTimeoutSeconds(newValue) }
    }
    @ObservationIgnored private nonisolated let registry = SlotRegistry()

    private nonisolated enum SlotContinuation {
        case request(CheckedContinuation<BreakpointRequestDecision, Never>)
        case response(CheckedContinuation<BreakpointResponseDecision, Never>)
    }

    private nonisolated enum SlotAdmitResult {
        case admitted
        case bypassedDisabledOrClosed
        case bypassedBudget
        case cancelledBeforeAdmit
    }

    private nonisolated final class PendingSlot: @unchecked Sendable {
        let item: PendingBreakpointItem
        var continuation: SlotContinuation?
        var timeoutTask: Task<Void, Never>?
        var resolved = false

        init(item: PendingBreakpointItem, continuation: SlotContinuation) {
            self.item = item
            self.continuation = continuation
        }
    }

    private nonisolated final class SlotRegistry: @unchecked Sendable {
        let lock = NSLock()
        var activeSlots: [UUID: PendingSlot] = [:]
        var cancelledBeforeAdmit: Set<UUID> = []
        var pendingPerConnection: [UUID: Int] = [:]
        var totalPendingBytes: Int = 0
        var timeoutSeconds: TimeInterval = BreakpointQueueStore.defaultTimeoutSeconds
        var isEnabled: Bool = false
        var openDebuggerViewCount: Int = 0
        var hasEverRegisteredDebuggerView: Bool = false

        func getTimeoutSeconds() -> TimeInterval {
            lock.withLock { timeoutSeconds }
        }

        func setTimeoutSeconds(_ value: TimeInterval) {
            lock.withLock { timeoutSeconds = value }
        }

        func setEnabled(_ value: Bool) {
            lock.withLock { isEnabled = value }
        }

        func isActivelyIntercepting() -> Bool {
            lock.withLock { isEnabled && (!hasEverRegisteredDebuggerView || openDebuggerViewCount > 0) }
        }
    }

    func registerDebuggerViewOpened() {
        let nextCount = registry.lock.withLock { () -> Int in
            registry.hasEverRegisteredDebuggerView = true
            registry.openDebuggerViewCount += 1
            return registry.openDebuggerViewCount
        }
        openDebuggerViewCount = nextCount
    }

    /// 当最后一个可操作抓包视图关闭时，立即在锁内无条件原样放行全部待处理断点请求，避免新入队或未同步项悬空。
    @discardableResult
    func registerDebuggerViewClosed() -> Int {
        let (nextCount, shouldReleaseAll) = registry.lock.withLock { () -> (Int, Bool) in
            registry.openDebuggerViewCount = max(0, registry.openDebuggerViewCount - 1)
            return (registry.openDebuggerViewCount, registry.openDebuggerViewCount == 0)
        }
        openDebuggerViewCount = nextCount
        if shouldReleaseAll {
            return passThroughAllPending()
        }
        return 0
    }

    /// 供代理层调用：挂起等待请求断点决策（返回决策及是否实际进入了断点队列）。
    nonisolated func awaitRequestDecisionWithTelemetry(
        ruleID: UUID,
        ruleName: String,
        connectionID: UUID,
        method: String,
        scheme: String,
        host: String,
        port: Int,
        path: String,
        urlString: String,
        headers: [(key: String, value: String)],
        bodyText: String
    ) async -> (decision: BreakpointRequestDecision, wasIntercepted: Bool) {
        guard registry.isActivelyIntercepting() else { return (.passThrough, false) }

        let bytes = bodyText.utf8.count + headers.reduce(0) { $0 + $1.key.utf8.count + $1.value.utf8.count }
        let timeout = registry.getTimeoutSeconds()
        let item = PendingBreakpointItem(
            id: UUID(),
            ruleID: ruleID,
            ruleName: ruleName,
            connectionID: connectionID,
            phase: .request,
            createdAt: Date(),
            deadline: ContinuousClock.now.advanced(by: .seconds(timeout)),
            timeoutSeconds: timeout,
            method: method,
            scheme: scheme,
            host: host,
            port: port,
            path: path,
            urlString: urlString,
            statusCode: nil,
            headers: headers,
            bodyText: bodyText,
            payloadBytes: bytes
        )

        var admittedFlag = false
        let decision: BreakpointRequestDecision = await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<BreakpointRequestDecision, Never>) in
                switch admitSlot(item: item, continuation: .request(cont)) {
                case .admitted:
                    admittedFlag = true
                case .bypassedDisabledOrClosed, .bypassedBudget:
                    cont.resume(returning: .passThrough)
                case .cancelledBeforeAdmit:
                    cont.resume(returning: .abort)
                }
            }
        } onCancel: {
            self.resolveSlot(id: item.id, requestDecision: .abort, responseDecision: .abort, markCancelledIfMissing: true)
        }
        return (decision, admittedFlag)
    }

    /// 兼容旧签名：挂起等待请求断点决策。
    nonisolated func awaitRequestDecision(
        ruleID: UUID,
        ruleName: String,
        connectionID: UUID,
        method: String,
        scheme: String,
        host: String,
        port: Int,
        path: String,
        urlString: String,
        headers: [(key: String, value: String)],
        bodyText: String
    ) async -> BreakpointRequestDecision {
        await awaitRequestDecisionWithTelemetry(
            ruleID: ruleID,
            ruleName: ruleName,
            connectionID: connectionID,
            method: method,
            scheme: scheme,
            host: host,
            port: port,
            path: path,
            urlString: urlString,
            headers: headers,
            bodyText: bodyText
        ).decision
    }

    /// 供代理层调用：挂起等待响应断点决策（超预算或关闭状态立即旁路原样放行）。
    nonisolated func awaitResponseDecision(
        ruleID: UUID,
        ruleName: String,
        connectionID: UUID,
        method: String,
        scheme: String,
        host: String,
        port: Int,
        path: String,
        urlString: String,
        statusCode: Int,
        headers: [(key: String, value: String)],
        bodyText: String
    ) async -> BreakpointResponseDecision {
        guard registry.isActivelyIntercepting() else { return .passThrough }

        let bytes = bodyText.utf8.count + headers.reduce(0) { $0 + $1.key.utf8.count + $1.value.utf8.count }
        let timeout = registry.getTimeoutSeconds()
        let item = PendingBreakpointItem(
            id: UUID(),
            ruleID: ruleID,
            ruleName: ruleName,
            connectionID: connectionID,
            phase: .response,
            createdAt: Date(),
            deadline: ContinuousClock.now.advanced(by: .seconds(timeout)),
            timeoutSeconds: timeout,
            method: method,
            scheme: scheme,
            host: host,
            port: port,
            path: path,
            urlString: urlString,
            statusCode: statusCode,
            headers: headers,
            bodyText: bodyText,
            payloadBytes: bytes
        )

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<BreakpointResponseDecision, Never>) in
                switch admitSlot(item: item, continuation: .response(cont)) {
                case .admitted:
                    break
                case .bypassedDisabledOrClosed, .bypassedBudget:
                    cont.resume(returning: .passThrough)
                case .cancelledBeforeAdmit:
                    cont.resume(returning: .abort)
                }
            }
        } onCancel: {
            self.resolveSlot(id: item.id, requestDecision: .abort, responseDecision: .abort, markCancelledIfMissing: true)
        }
    }

    // MARK: - User & Lifecycle Resolution Actions (Atomic Single-Shot)

    @discardableResult
    func resumeRequest(id: UUID, edit: BreakpointRequestEdit?) -> Bool {
        let decision: BreakpointRequestDecision = edit.map { .modified($0) } ?? .passThrough
        return resolveSlot(id: id, requestDecision: decision, responseDecision: .passThrough)
    }

    @discardableResult
    func resumeResponse(id: UUID, edit: BreakpointResponseEdit?) -> Bool {
        let decision: BreakpointResponseDecision = edit.map { .modified($0) } ?? .passThrough
        return resolveSlot(id: id, requestDecision: .passThrough, responseDecision: decision)
    }

    @discardableResult
    func passThrough(id: UUID) -> Bool {
        resolveSlot(id: id, requestDecision: .passThrough, responseDecision: .passThrough)
    }

    @discardableResult
    func abort(id: UUID) -> Bool {
        resolveSlot(id: id, requestDecision: .abort, responseDecision: .abort)
    }

    /// 关闭单条规则时，原样放行该规则关联的全部挂起请求。
    func passThroughAll(forRuleID ruleID: UUID) {
        let matchingIDs: [UUID] = registry.lock.withLock {
            registry.activeSlots.values.filter { $0.item.ruleID == ruleID }.map(\.item.id)
        }
        for id in matchingIDs {
            _ = resolveSlot(id: id, requestDecision: .passThrough, responseDecision: .passThrough)
        }
    }

    /// 关总开关 / 关闭最后窗口 / 一键放行全部 → 原样放行全部待处理请求，返回实际放行条数。
    @discardableResult
    func passThroughAllPending() -> Int {
        let allIDs: [UUID] = registry.lock.withLock { Array(registry.activeSlots.keys) }
        var released = 0
        for id in allIDs {
            if resolveSlot(id: id, requestDecision: .passThrough, responseDecision: .passThrough) {
                released += 1
            }
        }
        return released
    }

    /// 客户端断连 → 安全取消该连接上挂起的断点项。
    nonisolated func cancelAll(forConnectionID connectionID: UUID) {
        let matchingIDs: [UUID] = registry.lock.withLock {
            registry.activeSlots.values.filter { $0.item.connectionID == connectionID }.map(\.item.id)
        }
        for id in matchingIDs {
            _ = resolveSlot(id: id, requestDecision: .abort, responseDecision: .abort)
        }
    }

    /// 停代理 / 退出应用 → 安全取消全部挂起断点项。
    nonisolated func cancelAllPendingForShutdown() {
        let allIDs: [UUID] = registry.lock.withLock { Array(registry.activeSlots.keys) }
        for id in allIDs {
            _ = resolveSlot(id: id, requestDecision: .abort, responseDecision: .abort)
        }
    }

    // MARK: - Internal Atomic Slot Management

    private nonisolated func admitSlot(item: PendingBreakpointItem, continuation: SlotContinuation) -> SlotAdmitResult {
        let reg = registry
        let result: SlotAdmitResult = reg.lock.withLock {
            if reg.cancelledBeforeAdmit.remove(item.id) != nil || Task.isCancelled {
                return .cancelledBeforeAdmit
            }
            guard reg.isEnabled && (!reg.hasEverRegisteredDebuggerView || reg.openDebuggerViewCount > 0) else {
                return .bypassedDisabledOrClosed
            }
            let connCount = reg.pendingPerConnection[item.connectionID] ?? 0
            if reg.activeSlots.count >= Self.maxGlobalPendingItems
                || connCount >= Self.maxPendingPerConnection
                || reg.totalPendingBytes + item.payloadBytes > Self.maxGlobalPendingBytes {
                return .bypassedBudget
            }
            let slot = PendingSlot(item: item, continuation: continuation)
            reg.activeSlots[item.id] = slot
            reg.pendingPerConnection[item.connectionID] = connCount + 1
            reg.totalPendingBytes += item.payloadBytes

            let waitDuration = item.timeoutSeconds
            slot.timeoutTask = Task.detached(priority: .utility) { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(max(0.05, waitDuration)), clock: .continuous)
                } catch {
                    return
                }
                // 单调时钟超时自动原样放行
                _ = self?.resolveSlot(id: item.id, requestDecision: .passThrough, responseDecision: .passThrough)
            }
            return .admitted
        }

        switch result {
        case .admitted:
            syncPublishedItemsToMainActor()
        case .bypassedBudget:
            Task { @MainActor [weak self] in
                self?.bypassedDueToBudgetCount += 1
            }
        case .bypassedDisabledOrClosed, .cancelledBeforeAdmit:
            break
        }
        return result
    }

    @discardableResult
    private nonisolated func resolveSlot(
        id: UUID,
        requestDecision: BreakpointRequestDecision,
        responseDecision: BreakpointResponseDecision,
        markCancelledIfMissing: Bool = false
    ) -> Bool {
        let reg = registry
        let resolvedCont: SlotContinuation? = reg.lock.withLock {
            guard let slot = reg.activeSlots.removeValue(forKey: id), !slot.resolved else {
                if markCancelledIfMissing {
                    reg.cancelledBeforeAdmit.insert(id)
                    if reg.cancelledBeforeAdmit.count > 256 {
                        reg.cancelledBeforeAdmit.removeFirst()
                    }
                }
                return nil
            }
            slot.resolved = true
            slot.timeoutTask?.cancel()
            slot.timeoutTask = nil

            let connCount = (reg.pendingPerConnection[slot.item.connectionID] ?? 1) - 1
            if connCount <= 0 {
                reg.pendingPerConnection.removeValue(forKey: slot.item.connectionID)
            } else {
                reg.pendingPerConnection[slot.item.connectionID] = connCount
            }
            reg.totalPendingBytes = max(0, reg.totalPendingBytes - slot.item.payloadBytes)

            let cont = slot.continuation
            slot.continuation = nil
            return cont
        }

        guard let resolvedCont else { return false }
        syncPublishedItemsToMainActor()

        switch resolvedCont {
        case .request(let c):
            c.resume(returning: requestDecision)
        case .response(let c):
            c.resume(returning: responseDecision)
        }
        return true
    }

    private nonisolated func syncPublishedItemsToMainActor() {
        let reg = registry
        Task { @MainActor [weak self] in
            // 在主线程任务执行瞬间从锁内读取最新快照，杜绝并发入/出队乱序回写幽灵条目
            let latest: [PendingBreakpointItem] = reg.lock.withLock {
                reg.activeSlots.values.map(\.item).sorted { $0.createdAt < $1.createdAt }
            }
            self?.pendingItems = latest
        }
    }
}

// MARK: - R2.3 4-Step Empirical Connectivity Diagnostics

nonisolated enum FirewallDiagnosticState: String, Sendable, Equatable {
    case off
    case on
    case unknown

    var title: String {
        switch self {
        case .off: return "已关闭（不拦截局域网入站）"
        case .on: return "已开启（请确认已放行 IPA Builder 入站）"
        case .unknown: return "未知（权限受限，请前往系统设置 › 网络 › 防火墙确认）"
        }
    }
}

nonisolated struct ConnectivityDiagnosticReport: Sendable {
    let generatedAt: Date
    let proxyRunning: Bool
    let listenAddress: String
    let listenPort: UInt16
    let localLoopbackReachable: Bool
    let lanIPReachable: Bool
    let firewallState: FirewallDiagnosticState
    let remoteClientIPs: [String]
    let remoteConnectionCount: Int
    let hasServedCertDownload: Bool
    let hasDecryptedAnyHTTPS: Bool
    let tlsHandshakeFailureCount: Int
}

nonisolated enum ConnectivityDiagnosticsService {
    /// 诚实探测 macOS 应用防火墙状态：无法读取或权限受限时绝不误报“已放行”，一律返回 `.unknown`。
    static func probeMacOSFirewallState() async -> FirewallDiagnosticState {
        let res = await ShellRunner.inspect(
            executable: "/usr/libexec/ApplicationFirewall/socketfilterfw",
            arguments: ["--getglobalstate"],
            timeout: .seconds(4)
        )
        guard res.succeeded else { return .unknown }
        return parseFirewallGlobalState(res.stdout)
    }

    static func parseFirewallGlobalState(_ stdout: String) -> FirewallDiagnosticState {
        let lower = stdout.lowercased()
        if lower.contains("disabled") || lower.contains("state = 0") {
            return .off
        }
        if lower.contains("enabled") || lower.contains("state = 1") || lower.contains("state = 2") {
            return .on
        }
        return .unknown
    }
}
