import XCTest
import Network
@testable import IPABuilder

/// M3 实时请求/响应断点引擎（线级边界、头重算、旁路、预算、超时、断连取消、双窗原子竞态）与四步连通性实证诊断测试套件。
@MainActor
final class BreakpointEngineTests: XCTestCase {

    // MARK: - 1. 一期线级准入与头重算安全校验

    func testPhase1EligibilityBypassesChunkedCompressedStreamingOversizedAndSSE() {
        // 完整小文本请求允许进入断点
        XCTAssertTrue(BreakpointHTTPValidator.isRequestEligible(
            method: "POST",
            headers: [("Content-Type", "application/json"), ("Content-Length", "16")],
            body: Data("{\"hello\":\"ok\"}".utf8),
            hasStreamingUpload: false
        ))

        // 统一旁路：原始头含 Transfer-Encoding: chunked（即使首包已解完且 hasStreamingUpload == false！）
        XCTAssertFalse(BreakpointHTTPValidator.isRequestEligible(
            method: "POST",
            headers: [("Transfer-Encoding", "chunked"), ("Content-Type", "application/json")],
            body: Data("{\"hello\":\"ok\"}".utf8),
            hasStreamingUpload: false
        ))
        // 旁路压缩请求、流式上传、超 256 KiB、WebSocket、二进制
        XCTAssertFalse(BreakpointHTTPValidator.isRequestEligible(
            method: "POST", headers: [("Content-Encoding", "gzip")], body: Data("abc".utf8), hasStreamingUpload: false
        ))
        XCTAssertFalse(BreakpointHTTPValidator.isRequestEligible(
            method: "POST", headers: [], body: Data(), hasStreamingUpload: true
        ))
        XCTAssertFalse(BreakpointHTTPValidator.isRequestEligible(
            method: "POST", headers: [], body: Data(repeating: 0x61, count: 256 * 1024 + 1), hasStreamingUpload: false
        ))
        XCTAssertFalse(BreakpointHTTPValidator.isRequestEligible(
            method: "GET", headers: [("Upgrade", "websocket")], body: Data(), hasStreamingUpload: false
        ))

        // 响应头准入：旁路 chunked、压缩、未知长度 -1、超 256 KiB、SSE、图片
        XCTAssertTrue(BreakpointHTTPValidator.isResponseHeadersEligible(
            method: "GET", statusCode: 200, headers: [("Content-Type", "application/json")], expectedContentLength: 1024
        ))
        XCTAssertFalse(BreakpointHTTPValidator.isResponseHeadersEligible(
            method: "GET", statusCode: 200, headers: [("Transfer-Encoding", "chunked")], expectedContentLength: 1024
        ))
        XCTAssertFalse(BreakpointHTTPValidator.isResponseHeadersEligible(
            method: "GET", statusCode: 200, headers: [("Content-Encoding", "gzip")], expectedContentLength: 1024
        ))
        XCTAssertFalse(BreakpointHTTPValidator.isResponseHeadersEligible(
            method: "GET", statusCode: 200, headers: [("Content-Type", "text/event-stream")], expectedContentLength: 128
        ))
        XCTAssertFalse(BreakpointHTTPValidator.isResponseHeadersEligible(
            method: "GET", statusCode: 200, headers: [("Content-Type", "application/json")], expectedContentLength: -1
        ))
        XCTAssertFalse(BreakpointHTTPValidator.isResponseHeadersEligible(
            method: "GET", statusCode: 200, headers: [("Content-Type", "application/json")], expectedContentLength: 256 * 1024 + 1
        ))
        // HEAD / 204 / 205 / 304 均允许改写响应头/状态码
        XCTAssertTrue(BreakpointHTTPValidator.isResponseHeadersEligible(
            method: "HEAD", statusCode: 200, headers: [], expectedContentLength: -1
        ))
        XCTAssertTrue(BreakpointHTTPValidator.isResponseHeadersEligible(
            method: "GET", statusCode: 204, headers: [], expectedContentLength: -1
        ))
    }

    func testWireResponseRecomputationCRLFRejectionCrossOriginStripAndNoBodyStatuses() throws {
        // 1. 非法状态码、CRLF 注入、超限正文必须全部拒绝
        XCTAssertThrowsError(try BreakpointHTTPValidator.buildValidatedWireResponse(
            from: BreakpointResponseEdit(statusCode: 99, headers: [], bodyText: ""),
            headOnly: false, keepAlive: true
        ))
        XCTAssertThrowsError(try BreakpointHTTPValidator.buildValidatedWireResponse(
            from: BreakpointResponseEdit(statusCode: 200, headers: [("X-Inject", "ok\r\nEvil: 1")], bodyText: "hi"),
            headOnly: false, keepAlive: true
        ))
        XCTAssertThrowsError(try BreakpointHTTPValidator.buildValidatedWireResponse(
            from: BreakpointResponseEdit(statusCode: 200, headers: [], bodyText: String(repeating: "a", count: 256 * 1024 + 1)),
            headOnly: false, keepAlive: true
        ))

        // 2. 精确 UTF-8 字节 Content-Length 重算（含多字节中文）、与 chunked 严格二选一、清除失效强 ETag/Digest
        let chineseBody = "{\"msg\":\"修改成功\"}"
        let built = try BreakpointHTTPValidator.buildValidatedWireResponse(
            from: BreakpointResponseEdit(
                statusCode: 201,
                headers: [
                    ("Content-Type", "application/json"),
                    ("ETag", "\"strong-old-etag\""),
                    ("Content-MD5", "oldmd5=="),
                    ("Transfer-Encoding", "chunked"),
                    ("Content-Length", "9999")
                ],
                bodyText: chineseBody
            ),
            headOnly: false,
            keepAlive: true
        )
        let wireText = String(decoding: built.wireData, as: UTF8.self)
        XCTAssertTrue(wireText.hasPrefix("HTTP/1.1 201 Created\r\n"))
        XCTAssertTrue(wireText.contains("Content-Length: \(Data(chineseBody.utf8).count)\r\n"))
        XCTAssertFalse(wireText.lowercased().contains("transfer-encoding"))
        XCTAssertFalse(wireText.lowercased().contains("etag"))
        XCTAssertFalse(wireText.lowercased().contains("content-md5"))
        XCTAssertTrue(wireText.hasSuffix("\r\n\r\n\(chineseBody)"))

        // 3. 204 / 205 / 304 / HEAD 正确不带响应体
        let built204 = try BreakpointHTTPValidator.buildValidatedWireResponse(
            from: BreakpointResponseEdit(statusCode: 204, headers: [], bodyText: "ignored"),
            headOnly: false, keepAlive: true
        )
        XCTAssertTrue(built204.finalBody.isEmpty)
        XCTAssertFalse(String(decoding: built204.wireData, as: UTF8.self).contains("ignored"))

        let built205 = try BreakpointHTTPValidator.buildValidatedWireResponse(
            from: BreakpointResponseEdit(statusCode: 205, headers: [], bodyText: "ignored"),
            headOnly: false, keepAlive: true
        )
        XCTAssertTrue(String(decoding: built205.wireData, as: UTF8.self).contains("Content-Length: 0\r\n"))

        // 4. 请求断点跨域改写 URL 时必须自动清理 Authorization / Cookie
        let reqRes = try BreakpointHTTPValidator.validateAndNormalizeRequestEdit(
            BreakpointRequestEdit(
                method: "GET",
                urlString: "https://other.example.com/v2/test",
                headers: [("Authorization", "Bearer secret"), ("Cookie", "sid=123"), ("X-Trace", "ok")],
                bodyText: ""
            ),
            originalHost: "api.origin.com",
            originalPort: 443,
            originalScheme: "https"
        )
        XCTAssertTrue(reqRes.strippedCrossOriginCredentials)
        XCTAssertFalse(reqRes.edit.headers.contains(where: { $0.key.lowercased() == "authorization" || $0.key.lowercased() == "cookie" }))
        XCTAssertTrue(reqRes.edit.headers.contains(where: { $0.key == "X-Trace" }))
    }

    // MARK: - 2. 原子队列：预算耗尽旁路、单调超时放行、关规则/关窗放行、断连取消与双窗竞态

    func testQueueBudgetMonotonicTimeoutDisableCloseWindowDisconnectAndDualWindowRace() async throws {
        let queue = BreakpointQueueStore()
        queue.isEnabled = true
        let ruleID = UUID()

        // 1. 单连接 ≤ 1 预算：同连接第二条直接旁路原样放行
        let conn1 = UUID()
        let firstTask = Task {
            await queue.awaitRequestDecision(
                ruleID: ruleID, ruleName: "R1", connectionID: conn1,
                method: "GET", scheme: "http", host: "a.com", port: 80, path: "/1", urlString: "http://a.com/1",
                headers: [], bodyText: ""
            )
        }
        try await waitUntil { queue.pendingItems.count == 1 }
        let secondDecision = await queue.awaitRequestDecision(
            ruleID: ruleID, ruleName: "R1", connectionID: conn1,
            method: "GET", scheme: "http", host: "a.com", port: 80, path: "/2", urlString: "http://a.com/2",
            headers: [], bodyText: ""
        )
        if case .passThrough = secondDecision { } else { XCTFail("Second item on same connection must bypass as passThrough") }

        // 2. 双窗并发抢答同一挂起项：严格仅消费一次，零崩溃！
        let itemID = try XCTUnwrap(queue.pendingItems.first?.id)
        let winners = await withTaskGroup(of: Bool.self) { group in
            for i in 0..<8 {
                group.addTask { @MainActor in
                    if i % 2 == 0 {
                        return queue.passThrough(id: itemID)
                    } else {
                        return queue.abort(id: itemID)
                    }
                }
            }
            var count = 0
            for await won in group where won { count += 1 }
            return count
        }
        XCTAssertEqual(winners, 1, "Atomic single-shot lock must allow strictly one window to resolve a pending breakpoint")
        _ = await firstTask.value
        try await waitUntil { queue.pendingItems.isEmpty }

        // 3. 单调时钟超时自动原样放行
        queue.timeoutSeconds = 0.12
        let timeoutDecision = await queue.awaitResponseDecision(
            ruleID: ruleID, ruleName: "R1", connectionID: UUID(),
            method: "GET", scheme: "http", host: "a.com", port: 80, path: "/timeout", urlString: "http://a.com/timeout",
            statusCode: 200, headers: [], bodyText: "ok"
        )
        if case .passThrough = timeoutDecision { } else { XCTFail("Timeout must resolve to passThrough") }

        // 4. 关闭最后一个窗口 → 原样放行；客户端断连 → 安全取消
        queue.timeoutSeconds = 30
        queue.registerDebuggerViewOpened()
        let windowTask = Task {
            await queue.awaitRequestDecision(
                ruleID: ruleID, ruleName: "R1", connectionID: UUID(),
                method: "GET", scheme: "http", host: "a.com", port: 80, path: "/win", urlString: "http://a.com/win",
                headers: [], bodyText: ""
            )
        }
        try await waitUntil { queue.pendingItems.count == 1 }
        let releasedOnClose = queue.registerDebuggerViewClosed()
        XCTAssertEqual(releasedOnClose, 1)
        if case .passThrough = await windowTask.value { } else { XCTFail("Closing last window must passThrough pending items") }

        // 最后一个抓包窗口已关闭时，即使总开关仍为 true，新请求也不得悬空挂起
        let closedWindowBypass = await queue.awaitRequestDecision(
            ruleID: ruleID, ruleName: "R1", connectionID: UUID(),
            method: "GET", scheme: "http", host: "a.com", port: 80, path: "/after-close", urlString: "http://a.com/after-close",
            headers: [], bodyText: ""
        )
        if case .passThrough = closedWindowBypass { } else { XCTFail("Must not trap requests when all debugger views are closed") }

        // 重新打开窗口后：客户端断连 → 安全取消；已取消 Task 进入断点 → 立即 .abort 零槽位泄漏
        queue.registerDebuggerViewOpened()
        let connAbort = UUID()
        let disconnectTask = Task {
            await queue.awaitRequestDecision(
                ruleID: ruleID, ruleName: "R1", connectionID: connAbort,
                method: "GET", scheme: "http", host: "a.com", port: 80, path: "/disc", urlString: "http://a.com/disc",
                headers: [], bodyText: ""
            )
        }
        try await waitUntil { queue.pendingItems.count == 1 }
        queue.cancelAll(forConnectionID: connAbort)
        if case .abort = await disconnectTask.value { } else { XCTFail("Client disconnect must abort pending item") }

        let cancelledTask = Task { () -> BreakpointRequestDecision in
            withUnsafeCurrentTask { $0?.cancel() }
            return await queue.awaitRequestDecision(
                ruleID: ruleID, ruleName: "R1", connectionID: UUID(),
                method: "GET", scheme: "http", host: "a.com", port: 80, path: "/pre-cancelled", urlString: "http://a.com/pre-cancelled",
                headers: [], bodyText: ""
            )
        }
        if case .abort = await cancelledTask.value { } else { XCTFail("Pre-cancelled task must abort immediately without leaking slot") }
        XCTAssertTrue(queue.pendingItems.isEmpty)

        // 校验强化：拒绝 1xx 最终响应状态码、拒绝带空白 Header 名、跨域请求改写同步替换 Host
        XCTAssertThrowsError(try BreakpointHTTPValidator.buildValidatedWireResponse(
            from: BreakpointResponseEdit(statusCode: 103, headers: [], bodyText: "nope"),
            headOnly: false,
            keepAlive: true
        ))
        XCTAssertThrowsError(try BreakpointHTTPValidator.validateHeadersNoCRLF([("X-Bad Key ", "val")]))
        let crossHostEdit = try BreakpointHTTPValidator.validateAndNormalizeRequestEdit(
            BreakpointRequestEdit(method: "GET", urlString: "https://new.example.com/v2", headers: [("Host", "old.example.com"), ("Authorization", "Bearer secret")], bodyText: ""),
            originalHost: "old.example.com",
            originalPort: 443,
            originalScheme: "https"
        )
        XCTAssertTrue(crossHostEdit.strippedCrossOriginCredentials)
        XCTAssertEqual(crossHostEdit.edit.headers.first(where: { $0.key.lowercased() == "host" })?.value, "new.example.com")
    }

    // MARK: - 3. 端到端代理请求与响应断点改包 + R2.3 四步连通性诊断（/health 零污染与防火墙诚实口径）

    func testEndToEndProxyBreakpointEditAndConnectivityDiagnosticsExcludeHealth() async throws {
        // 极简本地测试上游服务器（完整读取请求头与 Content-Length 正文，兼容 URLSession 分包发送头+体）
        let q = DispatchQueue(label: "com.ipabuilder.test.bp.upstream")
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let upstream = try NWListener(using: params, on: .any)
        final class OnceFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var claimed = false
            func claim() -> Bool {
                lock.withLock {
                    guard !claimed else { return false }
                    claimed = true
                    return true
                }
            }
        }
        let upPort: UInt16 = try await withCheckedThrowingContinuation { cont in
            let once = OnceFlag()
            upstream.stateUpdateHandler = { state in
                if case .ready = state {
                    if once.claim() { cont.resume(returning: upstream.port?.rawValue ?? 0) }
                } else if case .failed(let e) = state {
                    if once.claim() { cont.resume(throwing: e) }
                }
            }
            upstream.newConnectionHandler = { conn in
                conn.start(queue: q)
                var received = Data()
                func readMore() {
                    conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, isComplete, _ in
                        if let data { received.append(data) }
                        let req = String(decoding: received, as: UTF8.self)
                        let hasBodyOrEnd: Bool = {
                            if isComplete { return true }
                            guard let split = req.range(of: "\r\n\r\n") else { return false }
                            let headPart = String(req[..<split.lowerBound])
                            let bodyPart = Data(req[split.upperBound...].utf8)
                            let contentLen = headPart
                                .split(separator: "\r\n")
                                .first(where: { $0.lowercased().hasPrefix("content-length:") })
                                .flatMap { Int($0.split(separator: ":", maxSplits: 1).last?.trimmingCharacters(in: .whitespaces) ?? "") } ?? 0
                            return bodyPart.count >= contentLen
                        }()
                        if hasBodyOrEnd {
                            let body = req.contains("EDITED_REQ") ? "{\"upstreamSaw\":\"EDITED_REQ\"}" : "{\"upstreamSaw\":\"ORIG\"}"
                            let resp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nETag: \"v1-strong\"\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                            conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
                        } else {
                            readMore()
                        }
                    }
                }
                readMore()
            }
            upstream.start(queue: q)
        }
        defer { upstream.cancel() }
        XCTAssertGreaterThan(upPort, 0)

        let capture = NetworkCaptureStore(inMemoryOnly: true)
        let bpRule = NetworkBreakpointRule(
            name: "BP Orders",
            isEnabled: true,
            method: "POST",
            hostPattern: "127.0.0.1",
            pathPattern: "/api/order",
            interceptRequest: true,
            interceptResponse: true
        )
        capture.breakpointQueue.isEnabled = true
        await capture.startProxy(
            preferredPort: UInt16.random(in: 29100...35900),
            mockRules: [],
            mapRemoteRules: [],
            breakpointRules: [bpRule],
            bypassDomains: []
        )
        defer { Task { await capture.stopProxy() } }
        XCTAssertTrue(capture.isRunning)

        // R2.3 验证：运行四步诊断（访问 /health）绝不把本机自检计入 totalAcceptedConnections！
        let diagBefore = await capture.runFourStepConnectivityDiagnostics()
        XCTAssertTrue(diagBefore.proxyRunning)
        XCTAssertTrue(diagBefore.localLoopbackReachable)
        XCTAssertEqual(diagBefore.remoteConnectionCount, 0, "Local /health probe must NOT pollute client connection stats")
        XCTAssertTrue(diagBefore.remoteClientIPs.isEmpty)

        // R2.3 防火墙解析诚实口径验证
        XCTAssertEqual(ConnectivityDiagnosticsService.parseFirewallGlobalState("Firewall is disabled. (State = 0)"), .off)
        XCTAssertEqual(ConnectivityDiagnosticsService.parseFirewallGlobalState("Firewall is enabled. (State = 1)"), .on)
        XCTAssertEqual(ConnectivityDiagnosticsService.parseFirewallGlobalState("Operation not permitted"), .unknown)
        XCTAssertEqual(ConnectivityDiagnosticsService.parseFirewallGlobalState(""), .unknown)

        // 发起经由代理的 POST /api/order 请求，依次在请求断点与响应断点改包
        let proxyPort = capture.listenPort
        let clientTask = Task<String, Error> {
            let conn = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: proxyPort)!, using: .tcp)
            let cq = DispatchQueue(label: "com.ipabuilder.test.bp.client")
            let rawReq = "POST http://127.0.0.1:\(upPort)/api/order HTTP/1.1\r\nHost: 127.0.0.1:\(upPort)\r\nContent-Type: application/json\r\nContent-Length: 12\r\nConnection: close\r\n\r\n{\"orig\":123}"
            return try await withCheckedThrowingContinuation { cont in
                let lock = NSLock()
                var done = false
                var buf = Data()
                func finish(_ r: Result<String, Error>) {
                    let ok = lock.withLock { () -> Bool in
                        guard !done else { return false }
                        done = true
                        return true
                    }
                    guard ok else { return }
                    conn.cancel()
                    cont.resume(with: r)
                }
                func recv() {
                    conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComp, err in
                        if let data { lock.withLock { buf.append(data) } }
                        if isComp || err != nil {
                            finish(.success(lock.withLock { String(decoding: buf, as: UTF8.self) }))
                        } else {
                            recv()
                        }
                    }
                }
                conn.stateUpdateHandler = { state in
                    if case .ready = state {
                        conn.send(content: Data(rawReq.utf8), completion: .contentProcessed { err in
                            if let err { finish(.failure(err)) } else { recv() }
                        })
                    } else if case .failed(let e) = state {
                        finish(.failure(e))
                    }
                }
                conn.start(queue: cq)
            }
        }

        // 等待请求断点命中并改写请求正文
        try await waitUntil { capture.breakpointQueue.pendingItems.first?.phase == .request }
        let reqItem = try XCTUnwrap(capture.breakpointQueue.pendingItems.first)
        XCTAssertTrue(capture.breakpointQueue.resumeRequest(
            id: reqItem.id,
            edit: BreakpointRequestEdit(
                method: "POST",
                urlString: reqItem.urlString,
                headers: reqItem.headers,
                bodyText: "{\"flag\":\"EDITED_REQ\"}"
            )
        ))

        // 等待响应断点命中（此时上游应已看到 EDITED_REQ），改写响应状态码为 503 并替换正文
        try await waitUntil { capture.breakpointQueue.pendingItems.first?.phase == .response }
        let resItem = try XCTUnwrap(capture.breakpointQueue.pendingItems.first)
        XCTAssertTrue(resItem.bodyText.contains("EDITED_REQ"))
        let editedRespBody = "{\"mockedByBreakpoint\":true}"
        XCTAssertTrue(capture.breakpointQueue.resumeResponse(
            id: resItem.id,
            edit: BreakpointResponseEdit(
                statusCode: 503,
                headers: resItem.headers,
                bodyText: editedRespBody
            )
        ))

        let clientRawResp = try await clientTask.value
        XCTAssertTrue(clientRawResp.hasPrefix("HTTP/1.1 503 Service Unavailable\r\n"))
        XCTAssertTrue(clientRawResp.contains("Content-Length: \(editedRespBody.utf8.count)\r\n"))
        XCTAssertFalse(clientRawResp.lowercased().contains("etag"))
        XCTAssertTrue(clientRawResp.hasSuffix("\r\n\r\n\(editedRespBody)"))

        await capture.stopProxy()
    }

    private func waitUntil(timeoutSeconds: Double = 4.0, condition: @escaping @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeoutSeconds))
        while !condition() {
            if ContinuousClock.now >= deadline {
                XCTFail("Condition timed out")
                return
            }
            try await Task.sleep(for: .milliseconds(15))
        }
    }
}
