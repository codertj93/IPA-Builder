import Foundation
import Network

/// 共享异步无阻塞上游转发结果（替代旧式单请求新建 `URLSession` + 同步信号量阻塞的 `ResponseRelay`）。
nonisolated struct UpstreamRelayOutcome: Sendable {
    let status: Int
    let headers: [(key: String, value: String)]
    let preview: Data
    let total: Int64
    let succeeded: Bool
    let negotiatedProtocol: String?
    let wasBreakpointIntercepted: Bool

    init(
        status: Int,
        headers: [(key: String, value: String)],
        preview: Data,
        total: Int64,
        succeeded: Bool,
        negotiatedProtocol: String?,
        wasBreakpointIntercepted: Bool = false
    ) {
        self.status = status
        self.headers = headers
        self.preview = preview
        self.total = total
        self.succeeded = succeeded
        self.negotiatedProtocol = negotiatedProtocol
        self.wasBreakpointIntercepted = wasBreakpointIntercepted
    }
}

/// 共享异步无阻塞 `URLSession` 代理池：
/// - 每次 `NetworkProxyServer.start()` 按唯一代次号创建，绝不在单个请求结束时销毁共享池；
/// - `delegate` 回调内零 `DispatchSemaphore.wait`、零 `Thread.sleep`；
/// - 每任务独占有序异步写队列 + 上下水位背压（`suspend` / `resume`）+ 全局积压上限 + 异步定时器弱网限速；
/// - 仅在「上游正常结束（`error == nil`）且下游无写错且为 `chunked` 有正文响应」时，待队列排空后再写 `0\r\n\r\n`；
///   响应头已发后若上游出错，严禁写终止块，立刻标记失败并断开客户端连接防 Keep-Alive 复用截断响应。
nonisolated final class SharedUpstreamRelayPool: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private static let taskHighWatermarkBytes = 256 * 1024
    private static let taskLowWatermarkBytes = 64 * 1024
    private static let globalMaxQueuedBytes = 16 * 1024 * 1024
    private static let maxChunkFrameBytes = 65_536

    let generation: UInt64
    private let relayQueue: DispatchQueue
    private let lock = NSLock()
    private var session: URLSession?
    private var contexts: [Int: TaskRelayContext] = [:]
    private var isShuttingDown = false
    private var globalQueuedBytes = 0

    private final class TaskRelayContext: @unchecked Sendable {
        let taskID: Int
        weak var task: URLSessionDataTask?
        let connection: NWConnection
        let keepAlive: Bool
        let headOnly: Bool
        let mapTarget: String?
        let profile: NetworkThrottlingProfile
        let responseBreakpointEvaluator: (@Sendable (Int, [(key: String, value: String)], Data) async -> BreakpointResponseDecision)?
        private var continuation: CheckedContinuation<UpstreamRelayOutcome, Error>?

        var status: Int = 0
        var headers: [(key: String, value: String)] = []
        var preview = Data()
        var total: Int64 = 0
        var hasBody = false
        var started = false
        var writeFailed = false
        var upstreamCompleted = false
        var upstreamError: Error? = nil
        var negotiatedProtocol: String? = nil

        // 响应断点缓冲态（必须在首次向客户端写回响应头之前决策；一旦超限立即按原序回放已缓冲头+前缀并切直通流）
        var isBufferingForBreakpoint = false
        var bufferedHeaderFrame: Data? = nil
        var bufferedBody = Data()
        var awaitingBreakpointDecision = false
        var wasBreakpointIntercepted = false

        var pendingFrames: [(data: Data, throttleDelay: TimeInterval)] = []
        var pendingBytes: Int = 0
        var inFlightBytes: Int = 0
        var isSending = false
        var isSuspended = false
        var finalized = false

        init(
            taskID: Int,
            task: URLSessionDataTask,
            connection: NWConnection,
            keepAlive: Bool,
            headOnly: Bool,
            mapTarget: String?,
            profile: NetworkThrottlingProfile,
            responseBreakpointEvaluator: (@Sendable (Int, [(key: String, value: String)], Data) async -> BreakpointResponseDecision)?,
            continuation: CheckedContinuation<UpstreamRelayOutcome, Error>
        ) {
            self.taskID = taskID
            self.task = task
            self.connection = connection
            self.keepAlive = keepAlive
            self.headOnly = headOnly
            self.mapTarget = mapTarget
            self.profile = profile
            self.responseBreakpointEvaluator = responseBreakpointEvaluator
            self.continuation = continuation
        }

        func takeContinuation() -> CheckedContinuation<UpstreamRelayOutcome, Error>? {
            let c = continuation
            continuation = nil
            return c
        }
    }

    init(generation: UInt64) {
        self.generation = generation
        self.relayQueue = DispatchQueue(label: "com.ipabuilder.networkproxy.relay.\(generation)", qos: .userInitiated)
        super.init()

        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 300
        config.timeoutIntervalForResource = 86_400
        config.httpMaximumConnectionsPerHost = 12

        let opQueue = OperationQueue()
        opQueue.name = "com.ipabuilder.networkproxy.session.\(generation)"
        opQueue.maxConcurrentOperationCount = 1
        opQueue.underlyingQueue = relayQueue
        self.session = URLSession(configuration: config, delegate: self, delegateQueue: opQueue)
    }

    /// 异步转发单个请求：先在映射表注册上下文，再 `resume()`，保证任何回调都不会丢失上下文。
    func forward(
        request: URLRequest,
        connection: NWConnection,
        keepAlive: Bool,
        headOnly: Bool,
        mapTarget: String?,
        throttlingProfile: NetworkThrottlingProfile,
        responseBreakpointEvaluator: (@Sendable (Int, [(key: String, value: String)], Data) async -> BreakpointResponseDecision)? = nil,
        onTaskCreated: (@Sendable (URLSessionDataTask) -> Void)? = nil
    ) async throws -> UpstreamRelayOutcome {
        try await withCheckedThrowingContinuation { continuation in
            let taskToStart: URLSessionDataTask? = lock.withLock {
                guard !isShuttingDown, let session else {
                    return nil
                }
                let dataTask = session.dataTask(with: request)
                let ctx = TaskRelayContext(
                    taskID: dataTask.taskIdentifier,
                    task: dataTask,
                    connection: connection,
                    keepAlive: keepAlive,
                    headOnly: headOnly,
                    mapTarget: mapTarget,
                    profile: throttlingProfile,
                    responseBreakpointEvaluator: responseBreakpointEvaluator,
                    continuation: continuation
                )
                contexts[dataTask.taskIdentifier] = ctx
                return dataTask
            }

            guard let taskToStart else {
                continuation.resume(throwing: CancellationError())
                return
            }
            onTaskCreated?(taskToStart)
            taskToStart.resume()
        }
    }

    /// 仅在代理 `stop()` 时调用：先拒绝新任务，取消全部在途任务并原子收敛所有挂起 continuation，再销毁当前代次会话。
    func shutdownAndInvalidate() {
        let (sessionToInvalidate, activeContexts): (URLSession?, [TaskRelayContext]) = lock.withLock {
            isShuttingDown = true
            let s = session
            session = nil
            let all = Array(contexts.values)
            contexts.removeAll()
            globalQueuedBytes = 0
            return (s, all)
        }

        for ctx in activeContexts {
            ctx.task?.cancel()
            if let cont = ctx.takeContinuation() {
                if ctx.started {
                    let outcome = UpstreamRelayOutcome(
                        status: ctx.status,
                        headers: ctx.headers,
                        preview: ctx.preview,
                        total: ctx.total,
                        succeeded: false,
                        negotiatedProtocol: ctx.negotiatedProtocol
                    )
                    cont.resume(returning: outcome)
                } else {
                    cont.resume(throwing: CancellationError())
                }
            }
        }
        sessionToInvalidate?.invalidateAndCancel()
    }

    // MARK: - URLSessionDataDelegate (Zero Blocking!)

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        let proto = metrics.transactionMetrics.last?.networkProtocolName
        lock.withLock {
            contexts[task.taskIdentifier]?.negotiatedProtocol = proto
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            return
        }

        let status = http.statusCode
        let rawHeaders: [(key: String, value: String)] = http.allHeaderFields.map {
            (key: String(describing: $0.key), value: String(describing: $0.value))
        }
        let expectedLen = http.expectedContentLength

        let (ctxOpt, shouldPumpNow): (TaskRelayContext?, Bool) = lock.withLock {
            guard !isShuttingDown, let ctx = contexts[dataTask.taskIdentifier] else { return (nil, false) }
            ctx.status = status
            ctx.hasBody = !ctx.headOnly && ![204, 205, 304].contains(status)

            var skip: Set<String> = [
                "connection", "proxy-connection", "keep-alive", "transfer-encoding",
                "trailer", "upgrade", "content-length", "content-encoding"
            ]
            for name in (http.value(forHTTPHeaderField: "Connection") ?? "").split(separator: ",") {
                skip.insert(name.trimmingCharacters(in: .whitespaces).lowercased())
            }
            var raw = "HTTP/1.1 \(status) \(NetworkProxyServer.standardHTTPReasonPhrase(for: status))\r\n"
            for field in rawHeaders {
                guard !skip.contains(field.key.lowercased()) else { continue }
                ctx.headers.append(field)
            }
            if let mapTarget = ctx.mapTarget {
                ctx.headers.append(("X-IPA-Builder-MapRemote", mapTarget))
            }
            for field in ctx.headers where !field.value.unicodeScalars.contains(where: { $0.value == 0x0D || $0.value == 0x0A || $0.value == 0x00 }) {
                raw += "\(field.key): \(field.value)\r\n"
            }
            if ctx.hasBody {
                raw += "Transfer-Encoding: chunked\r\n"
            } else if ctx.headOnly, let size = http.value(forHTTPHeaderField: "Content-Length").flatMap(Int64.init), size >= 0 {
                raw += "Content-Length: \(size)\r\n"
            } else if status == 205 {
                raw += "Content-Length: 0\r\n"
            }
            raw += ctx.keepAlive ? "Connection: keep-alive\r\n\r\n" : "Connection: close\r\n\r\n"
            let headerData = Data(raw.utf8)

            // 若命中响应断点规则且严格满足一期准入（已知长度、未压缩、非 chunked、非 SSE/二进制、≤ 256 KiB），先缓冲而不写回响应头
            if ctx.responseBreakpointEvaluator != nil,
               BreakpointHTTPValidator.isResponseHeadersEligible(
                   method: ctx.headOnly ? "HEAD" : "GET",
                   statusCode: status,
                   headers: rawHeaders,
                   expectedContentLength: expectedLen
               ) {
                ctx.isBufferingForBreakpoint = true
                ctx.bufferedHeaderFrame = headerData
                return (ctx, false)
            }

            ctx.started = true
            let initialDelay: TimeInterval = ctx.profile.addedLatencyMs > 0
                ? Double(ctx.profile.addedLatencyMs) / 1000.0
                : 0
            enqueueFrameLocked(headerData, delay: initialDelay, on: ctx)
            return (ctx, true)
        }

        guard let ctx = ctxOpt else {
            completionHandler(.cancel)
            return
        }
        if shouldPumpNow {
            pumpSendQueue(for: ctx)
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !data.isEmpty else { return }
        let ctxToPump: TaskRelayContext? = lock.withLock {
            guard !isShuttingDown,
                  let ctx = contexts[dataTask.taskIdentifier],
                  ctx.hasBody,
                  !ctx.writeFailed else {
                return nil
            }
            if ctx.isBufferingForBreakpoint {
                if ctx.bufferedBody.count + data.count <= BreakpointHTTPValidator.maxBodyBytes {
                    ctx.bufferedBody.append(data)
                    return nil
                }
                // 超出 256 KiB 断点上限：立刻退出断点模式，原序回放已缓冲响应头 + 前缀，无缝切换回流式直通！
                ctx.isBufferingForBreakpoint = false
                ctx.started = true
                if let savedHeader = ctx.bufferedHeaderFrame {
                    ctx.bufferedHeaderFrame = nil
                    let initialDelay: TimeInterval = ctx.profile.addedLatencyMs > 0
                        ? Double(ctx.profile.addedLatencyMs) / 1000.0
                        : 0
                    enqueueFrameLocked(savedHeader, delay: initialDelay, on: ctx)
                }
                let combinedPrefix = ctx.bufferedBody + data
                ctx.bufferedBody = Data()
                enqueueChunkedPayloadLocked(combinedPrefix, on: ctx)
                return ctx
            }
            enqueueChunkedPayloadLocked(data, on: ctx)
            return ctx
        }
        if let ctxToPump {
            pumpSendQueue(for: ctxToPump)
        }
    }

    private func enqueueChunkedPayloadLocked(_ data: Data, on ctx: TaskRelayContext) {
        for offset in stride(from: 0, to: data.count, by: Self.maxChunkFrameBytes) {
            let part = data.dropFirst(offset).prefix(Self.maxChunkFrameBytes)
            var frame = Data((String(part.count, radix: 16) + "\r\n").utf8)
            frame.append(part)
            frame.append(contentsOf: [13, 10])
            let throttleDelay: TimeInterval = ctx.profile.bandwidthKBps > 0
                ? Double(part.count) / (Double(ctx.profile.bandwidthKBps) * 1024.0)
                : 0
            ctx.total += Int64(part.count)
            let remainPreview = NetworkProxyServer.maxCaptureBodyBytes - ctx.preview.count
            if remainPreview > 0 {
                ctx.preview.append(part.prefix(remainPreview))
            }
            enqueueFrameLocked(frame, delay: throttleDelay, on: ctx)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let breakpointPayload: (ctx: TaskRelayContext, evaluator: (@Sendable (Int, [(key: String, value: String)], Data) async -> BreakpointResponseDecision), status: Int, headers: [(key: String, value: String)], body: Data)? = lock.withLock {
            guard let ctx = contexts[task.taskIdentifier] else { return nil }
            guard error == nil, ctx.isBufferingForBreakpoint, let eval = ctx.responseBreakpointEvaluator else { return nil }
            // 二进制非 UTF-8 响应体旁路直通，不进文本断点编辑器
            if !ctx.bufferedBody.isEmpty && String(data: ctx.bufferedBody, encoding: .utf8) == nil {
                return nil
            }
            ctx.isBufferingForBreakpoint = false
            ctx.awaitingBreakpointDecision = true
            ctx.wasBreakpointIntercepted = true
            ctx.upstreamCompleted = true
            return (ctx, eval, ctx.status, ctx.headers, ctx.bufferedBody)
        }

        if let bp = breakpointPayload {
            Task { [weak self] in
                guard let self else { return }
                let decision = await bp.evaluator(bp.status, bp.headers, bp.body)
                self.completeBufferedResponseBreakpoint(ctx: bp.ctx, originalBody: bp.body, decision: decision)
            }
            return
        }

        let action: (ctx: TaskRelayContext?, shouldPump: Bool, shouldFinalizeNow: Bool, resumableTasks: [URLSessionDataTask]) = lock.withLock {
            guard let ctx = contexts[task.taskIdentifier] else { return (nil, false, false, []) }
            ctx.upstreamCompleted = true
            ctx.upstreamError = error

            // 若在缓冲断点期遇到非 UTF-8 二进制响应或上游失败，按原序回放/报错收敛
            if ctx.isBufferingForBreakpoint {
                ctx.isBufferingForBreakpoint = false
                if error == nil {
                    ctx.started = true
                    if let savedHeader = ctx.bufferedHeaderFrame {
                        ctx.bufferedHeaderFrame = nil
                        let initialDelay: TimeInterval = ctx.profile.addedLatencyMs > 0
                            ? Double(ctx.profile.addedLatencyMs) / 1000.0
                            : 0
                        enqueueFrameLocked(savedHeader, delay: initialDelay, on: ctx)
                    }
                    if ctx.hasBody {
                        let body = ctx.bufferedBody
                        ctx.bufferedBody = Data()
                        if !body.isEmpty { enqueueChunkedPayloadLocked(body, on: ctx) }
                        enqueueFrameLocked(Data("0\r\n\r\n".utf8), delay: 0, on: ctx)
                    }
                    return (ctx, true, false, [])
                } else {
                    ctx.bufferedHeaderFrame = nil
                    ctx.bufferedBody = Data()
                    return (ctx, false, true, [])
                }
            }

            if let error {
                // 响应头已发出后上游出错/中断：严禁写终止块 `0\r\n\r\n`，仅释放尚未发出的 pendingBytes（不动 inFlightBytes，避免重复扣减）
                _ = error
                ctx.writeFailed = true
                globalQueuedBytes = max(0, globalQueuedBytes - ctx.pendingBytes)
                ctx.pendingBytes = 0
                ctx.pendingFrames.removeAll()
                let wake = collectResumableTasksLocked()
                return (ctx, false, true, wake)
            }

            if !ctx.writeFailed && ctx.hasBody {
                // 仅在上游正常完成且下游无写错的有正文 chunked 响应时，排队写入终止块 `0\r\n\r\n`
                enqueueFrameLocked(Data("0\r\n\r\n".utf8), delay: 0, on: ctx)
                return (ctx, true, false, [])
            }

            let queueEmpty = ctx.pendingFrames.isEmpty && !ctx.isSending
            return (ctx, !queueEmpty, queueEmpty, [])
        }

        for t in action.resumableTasks { t.resume() }
        guard let ctx = action.ctx else { return }
        if action.shouldPump {
            pumpSendQueue(for: ctx)
        }
        if action.shouldFinalizeNow {
            finalizeContext(ctx)
        }
    }

    private func completeBufferedResponseBreakpoint(
        ctx: TaskRelayContext,
        originalBody: Data,
        decision: BreakpointResponseDecision
    ) {
        let shouldPump: Bool = lock.withLock {
            guard !ctx.finalized, !isShuttingDown else { return false }
            ctx.awaitingBreakpointDecision = false
            let savedHeaderFrame = ctx.bufferedHeaderFrame
            ctx.bufferedHeaderFrame = nil
            ctx.bufferedBody = Data()

            switch decision {
            case .abort:
                ctx.started = true
                ctx.writeFailed = true
                return false
            case .passThrough:
                // 原样放行严禁改写原始 ETag / Digest / HEAD Content-Length，直接回放预构建的安全响应头 + 原文 chunked 流并保留弱网延迟
                guard let savedHeaderFrame else {
                    ctx.started = true
                    ctx.writeFailed = true
                    return false
                }
                ctx.started = true
                let initialDelay: TimeInterval = ctx.profile.addedLatencyMs > 0
                    ? Double(ctx.profile.addedLatencyMs) / 1000.0
                    : 0
                enqueueFrameLocked(savedHeaderFrame, delay: initialDelay, on: ctx)
                if ctx.hasBody {
                    if !originalBody.isEmpty {
                        enqueueChunkedPayloadLocked(originalBody, on: ctx)
                    }
                    enqueueFrameLocked(Data("0\r\n\r\n".utf8), delay: 0, on: ctx)
                }
                return true
            case .modified(let edit):
                if let built = try? BreakpointHTTPValidator.buildValidatedWireResponse(
                    from: edit,
                    headOnly: ctx.headOnly,
                    keepAlive: ctx.keepAlive
                ) {
                    ctx.started = true
                    ctx.status = edit.statusCode
                    ctx.headers = built.finalHeaders
                    ctx.preview = Data(built.finalBody.prefix(NetworkProxyServer.maxCaptureBodyBytes))
                    ctx.total = Int64(built.finalBody.count)
                    let initialDelay: TimeInterval = ctx.profile.addedLatencyMs > 0
                        ? Double(ctx.profile.addedLatencyMs) / 1000.0
                        : 0
                    enqueueFrameLocked(built.wireData, delay: initialDelay, on: ctx)
                    return true
                }
                ctx.started = true
                ctx.writeFailed = true
                return false
            }
        }
        if shouldPump {
            pumpSendQueue(for: ctx)
        } else {
            finalizeContext(ctx)
        }
    }

    // MARK: - Ordered Per-Task Async Write Pump & Paired Backpressure

    private func collectResumableTasksLocked() -> [URLSessionDataTask] {
        guard globalQueuedBytes <= (Self.globalMaxQueuedBytes * 3 / 4) else { return [] }
        var toResume: [URLSessionDataTask] = []
        for other in contexts.values {
            if !other.finalized && !other.writeFailed && other.isSuspended
                && other.pendingBytes <= Self.taskLowWatermarkBytes,
               let t = other.task {
                other.isSuspended = false
                toResume.append(t)
            }
        }
        return toResume
    }

    private func enqueueFrameLocked(_ data: Data, delay: TimeInterval, on ctx: TaskRelayContext) {
        ctx.pendingFrames.append((data: data, throttleDelay: delay))
        ctx.pendingBytes += data.count
        globalQueuedBytes += data.count

        if !ctx.isSuspended && (ctx.pendingBytes >= Self.taskHighWatermarkBytes || globalQueuedBytes >= Self.globalMaxQueuedBytes) {
            ctx.isSuspended = true
            ctx.task?.suspend()
        }
    }

    private func pumpSendQueue(for ctx: TaskRelayContext) {
        let nextItem: (data: Data, delay: TimeInterval)? = lock.withLock { () -> (data: Data, delay: TimeInterval)? in
            guard !ctx.finalized, !ctx.writeFailed, !ctx.isSending else { return nil }
            guard !ctx.pendingFrames.isEmpty else { return nil }
            ctx.isSending = true
            let item = ctx.pendingFrames.removeFirst()
            // 将出队字节从 pendingBytes 转入 inFlightBytes，确保错误清空 pendingBytes 时绝不重复扣减 globalQueuedBytes
            ctx.pendingBytes = max(0, ctx.pendingBytes - item.data.count)
            ctx.inFlightBytes += item.data.count
            return (data: item.data, delay: item.throttleDelay)
        }

        guard let nextItem else {
            let readyToFinalize = lock.withLock {
                !ctx.finalized && ctx.upstreamCompleted && !ctx.isSending && ctx.pendingFrames.isEmpty
            }
            if readyToFinalize {
                finalizeContext(ctx)
            }
            return
        }

        let performSend: @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            let (stillActive, wakeOnBail): (Bool, [URLSessionDataTask]) = self.lock.withLock {
                let active = !ctx.finalized && !ctx.writeFailed && !self.isShuttingDown
                if !active {
                    ctx.isSending = false
                    let released = min(ctx.inFlightBytes, nextItem.data.count)
                    ctx.inFlightBytes = max(0, ctx.inFlightBytes - released)
                    self.globalQueuedBytes = max(0, self.globalQueuedBytes - released)
                    return (false, self.collectResumableTasksLocked())
                }
                return (true, [])
            }
            guard stillActive else {
                for t in wakeOnBail { t.resume() }
                self.finalizeContext(ctx)
                return
            }

            ctx.connection.send(content: nextItem.data, completion: .contentProcessed { [weak self] sendErr in
                guard let self else { return }
                let (shouldCancelTask, shouldResumeCancelledTask, shouldFinalize, resumableTasks) = self.lock.withLock { () -> (Bool, Bool, Bool, [URLSessionDataTask]) in
                    ctx.isSending = false
                    let released = min(ctx.inFlightBytes, nextItem.data.count)
                    ctx.inFlightBytes = max(0, ctx.inFlightBytes - released)
                    self.globalQueuedBytes = max(0, self.globalQueuedBytes - released)

                    if sendErr != nil {
                        ctx.writeFailed = true
                        self.globalQueuedBytes = max(0, self.globalQueuedBytes - ctx.pendingBytes)
                        ctx.pendingBytes = 0
                        ctx.pendingFrames.removeAll()
                        let wasSuspended = ctx.isSuspended
                        ctx.isSuspended = false
                        let wake = self.collectResumableTasksLocked()
                        return (true, wasSuspended, true, wake)
                    }

                    // 成对低水位恢复：不仅恢复本任务，也扫描恢复因全局水位挂起的其他任务，彻底杜绝跨任务饥饿死锁
                    let wake = self.collectResumableTasksLocked()
                    let done = ctx.upstreamCompleted && ctx.pendingFrames.isEmpty
                    return (false, false, done, wake)
                }

                for t in resumableTasks { t.resume() }
                if shouldCancelTask {
                    ctx.task?.cancel()
                    if shouldResumeCancelledTask {
                        ctx.task?.resume()
                    }
                }
                if shouldFinalize {
                    self.finalizeContext(ctx)
                } else if !shouldCancelTask {
                    self.pumpSendQueue(for: ctx)
                }
            })
        }

        if nextItem.delay > 0 {
            relayQueue.asyncAfter(deadline: .now() + nextItem.delay, execute: performSend)
        } else {
            performSend()
        }
    }

    private func finalizeContext(_ ctx: TaskRelayContext) {
        let (continuation, outcome, thrownError, shouldAbortDownstream, resumableTasks): (
            CheckedContinuation<UpstreamRelayOutcome, Error>?,
            UpstreamRelayOutcome?,
            Error?,
            Bool,
            [URLSessionDataTask]
        ) = lock.withLock {
            guard !ctx.finalized else { return (nil, nil, nil, false, []) }
            ctx.finalized = true
            globalQueuedBytes = max(0, globalQueuedBytes - ctx.pendingBytes)
            ctx.pendingBytes = 0
            ctx.pendingFrames.removeAll()
            contexts.removeValue(forKey: ctx.taskID)
            let wake = collectResumableTasksLocked()

            guard let cont = ctx.takeContinuation() else {
                return (nil, nil, nil, false, wake)
            }
            if let err = ctx.upstreamError, !ctx.started {
                return (cont, nil, err, false, wake)
            }
            let succeeded = ctx.started && !ctx.writeFailed && ctx.upstreamError == nil
            let abortConn = ctx.started && !succeeded
            let res = UpstreamRelayOutcome(
                status: ctx.status,
                headers: ctx.headers,
                preview: ctx.preview,
                total: ctx.total,
                succeeded: succeeded,
                negotiatedProtocol: ctx.negotiatedProtocol,
                wasBreakpointIntercepted: ctx.wasBreakpointIntercepted
            )
            return (cont, res, nil, abortConn, wake)
        }

        for t in resumableTasks { t.resume() }
        if shouldAbortDownstream {
            // 中途失败严禁复用 Keep-Alive 连接，立刻断开避免客户端把截断正文误判为完整响应
            ctx.connection.cancel()
        }
        if let continuation {
            if let thrownError {
                continuation.resume(throwing: thrownError)
            } else if let outcome {
                continuation.resume(returning: outcome)
            }
        }
    }
}

// MARK: - Bounded N+1 Streaming Replay Client (防 SSE/大响应无界内存增长)

nonisolated struct BoundedReplayResponse: Sendable {
    let statusCode: Int
    let headers: [(key: String, value: String)]
    let bodyData: Data
    let truncated: Bool
    let totalBytes: Int64
}

nonisolated final class BoundedReplayExecutor: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let maxBodyBytes: Int
    private let lock = NSLock()
    private var continuation: CheckedContinuation<BoundedReplayResponse, Error>?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var statusCode: Int = 200
    private var headers: [(key: String, value: String)] = []
    private var bodyData = Data()
    private var totalBytes: Int64 = 0
    private var truncated = false
    private var receivedHeaders = false
    private var completed = false
    private var deadlineWorkItem: DispatchWorkItem?
    private let timeoutQueue = DispatchQueue(label: "com.ipabuilder.networkproxy.replay.timeout", qos: .utility)

    private init(maxBodyBytes: Int) {
        self.maxBodyBytes = max(1, maxBodyBytes)
        super.init()
    }

    /// 流式执行单次请求重放：
    /// - 严格读到第 `maxBodyBytes + 1` 字节才判定截断（恰好等于 `maxBodyBytes` 不误报截断）；
    /// - 达到上限后立即取消上游任务，绝不把大文件或无限 SSE 整包读入内存；
    /// - 受总截止时间与 Swift Task 取消双重约束。
    static func execute(
        request: URLRequest,
        maxBodyBytes: Int,
        timeoutSeconds: TimeInterval
    ) async throws -> BoundedReplayResponse {
        let executor = BoundedReplayExecutor(maxBodyBytes: maxBodyBytes)
        return try await withTaskCancellationHandler {
            try await executor.run(request: request, timeoutSeconds: timeoutSeconds)
        } onCancel: {
            executor.cancelForExternalReason(CancellationError())
        }
    }

    private func run(request: URLRequest, timeoutSeconds: TimeInterval) async throws -> BoundedReplayResponse {
        try await withCheckedThrowingContinuation { cont in
            let config = URLSessionConfiguration.ephemeral
            config.connectionProxyDictionary = [:]
            config.httpShouldSetCookies = false
            config.httpCookieAcceptPolicy = .never
            config.httpCookieStorage = nil
            config.urlCache = nil
            config.urlCredentialStorage = nil
            config.timeoutIntervalForRequest = max(2, timeoutSeconds + 2)
            config.timeoutIntervalForResource = max(2, timeoutSeconds + 2)

            let createdSession = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            let createdTask = createdSession.dataTask(with: request)

            let deadline = DispatchWorkItem { [weak self] in
                self?.handleDeadlineReached()
            }

            let startNow: Bool = lock.withLock {
                guard !completed else { return false }
                self.continuation = cont
                self.session = createdSession
                self.task = createdTask
                self.deadlineWorkItem = deadline
                return true
            }

            guard startNow else {
                createdSession.invalidateAndCancel()
                cont.resume(throwing: CancellationError())
                return
            }

            timeoutQueue.asyncAfter(deadline: .now() + max(0.05, timeoutSeconds), execute: deadline)
            createdTask.resume()
        }
    }

    private func handleDeadlineReached() {
        let (cont, sess, tsk, responseIfPartial): (
            CheckedContinuation<BoundedReplayResponse, Error>?,
            URLSession?,
            URLSessionDataTask?,
            BoundedReplayResponse?
        ) = lock.withLock {
            guard !completed else { return (nil, nil, nil, nil) }
            completed = true
            deadlineWorkItem?.cancel()
            deadlineWorkItem = nil
            let c = continuation
            continuation = nil
            let s = session
            session = nil
            let t = task
            task = nil
            // 若已收到响应头（例如低速或无限 SSE 流）在总截止时间到来时，截断返回已收到的安全前缀而非报错吞掉已捕获内容
            if receivedHeaders {
                let resp = BoundedReplayResponse(
                    statusCode: statusCode,
                    headers: headers,
                    bodyData: bodyData,
                    truncated: true,
                    totalBytes: totalBytes
                )
                return (c, s, t, resp)
            }
            return (c, s, t, nil)
        }
        tsk?.cancel()
        sess?.invalidateAndCancel()
        if let cont {
            if let responseIfPartial {
                cont.resume(returning: responseIfPartial)
            } else {
                cont.resume(throwing: URLError(.timedOut))
            }
        }
    }

    private func cancelForExternalReason(_ error: Error) {
        let (cont, sess, tsk): (CheckedContinuation<BoundedReplayResponse, Error>?, URLSession?, URLSessionDataTask?) = lock.withLock {
            guard !completed else { return (nil, nil, nil) }
            completed = true
            deadlineWorkItem?.cancel()
            deadlineWorkItem = nil
            let c = continuation
            continuation = nil
            let s = session
            session = nil
            let t = task
            task = nil
            return (c, s, t)
        }
        tsk?.cancel()
        sess?.invalidateAndCancel()
        cont?.resume(throwing: error)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let allow: Bool = lock.withLock {
            guard !completed else { return false }
            receivedHeaders = true
            if let http = response as? HTTPURLResponse {
                statusCode = http.statusCode
                var list: [(key: String, value: String)] = []
                for (k, v) in http.allHeaderFields {
                    list.append((key: String(describing: k), value: String(describing: v)))
                }
                headers = list
            }
            return true
        }
        completionHandler(allow ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !data.isEmpty else { return }
        let hitLimit: (Bool, CheckedContinuation<BoundedReplayResponse, Error>?, URLSession?, BoundedReplayResponse?) = lock.withLock {
            guard !completed else { return (false, nil, nil, nil) }
            totalBytes += Int64(data.count)
            let remaining = maxBodyBytes - bodyData.count
            if remaining > 0 {
                bodyData.append(data.prefix(remaining))
            }
            // 严格读到第 maxBodyBytes + 1 字节才判定截断并立即中止上游！
            if totalBytes > Int64(maxBodyBytes) {
                truncated = true
                completed = true
                deadlineWorkItem?.cancel()
                deadlineWorkItem = nil
                let c = continuation
                continuation = nil
                let s = self.session
                self.session = nil
                self.task = nil
                let resp = BoundedReplayResponse(
                    statusCode: statusCode,
                    headers: headers,
                    bodyData: bodyData,
                    truncated: true,
                    totalBytes: totalBytes
                )
                return (true, c, s, resp)
            }
            return (false, nil, nil, nil)
        }
        if hitLimit.0 {
            dataTask.cancel()
            hitLimit.2?.invalidateAndCancel()
            if let cont = hitLimit.1, let resp = hitLimit.3 {
                cont.resume(returning: resp)
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (cont, sess, result): (
            CheckedContinuation<BoundedReplayResponse, Error>?,
            URLSession?,
            Result<BoundedReplayResponse, Error>?
        ) = lock.withLock {
            guard !completed else { return (nil, nil, nil) }
            completed = true
            deadlineWorkItem?.cancel()
            deadlineWorkItem = nil
            let c = continuation
            continuation = nil
            let s = self.session
            self.session = nil
            self.task = nil
            if let error {
                if let urlErr = error as? URLError, urlErr.code == .timedOut, receivedHeaders {
                    let partial = BoundedReplayResponse(
                        statusCode: statusCode,
                        headers: headers,
                        bodyData: bodyData,
                        truncated: true,
                        totalBytes: totalBytes
                    )
                    return (c, s, .success(partial))
                }
                return (c, s, .failure(error))
            }
            let resp = BoundedReplayResponse(
                statusCode: statusCode,
                headers: headers,
                bodyData: bodyData,
                truncated: truncated,
                totalBytes: totalBytes
            )
            return (c, s, .success(resp))
        }
        sess?.invalidateAndCancel()
        if let cont, let result {
            cont.resume(with: result)
        }
    }
}
