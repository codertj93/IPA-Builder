import XCTest
import Security
import Network
import SwiftUI
import AppKit
@testable import IPABuilder

/// M2a 网络内核、纯 Swift 内存证书签发、共享异步代理池、限量流式重放与抓包渲染缓存测试与 `-O` 微基准套件。
@MainActor
final class NetworkEnginePerformanceTests: XCTestCase {

    // MARK: - Helpers

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func computeNearestRankP95(_ samples: [Double]) -> (median: Double, p95: Double, max: Double) {
        let sorted = samples.sorted()
        guard !sorted.isEmpty else { return (0, 0, 0) }
        let median = sorted[sorted.count / 2]
        let rankIdx = Int(ceil(0.95 * Double(sorted.count))) - 1
        let p95Idx = min(sorted.count - 1, max(0, rankIdx))
        return (median, sorted[p95Idx], sorted.last ?? 0)
    }

    private func generateTestRootCAFixture(in dir: URL, days: Int = 3650) async throws -> (pkcs1PEM: String, pkcs8PEM: String, certPEMURL: URL, certDER: Data) {
        let keyPKCS1URL = dir.appendingPathComponent("test_root_pkcs1.key")
        let keyPKCS8URL = dir.appendingPathComponent("test_root_pkcs8.key")
        let confURL = dir.appendingPathComponent("test_root.cnf")
        let certPEMURL = dir.appendingPathComponent("test_root.crt")
        let certDERURL = dir.appendingPathComponent("test_root.cer")

        let genKey = await ShellRunner.inspect(
            executable: "/usr/bin/openssl",
            arguments: ["genrsa", "-out", keyPKCS1URL.path, "2048"],
            timeout: .seconds(15)
        )
        XCTAssertTrue(genKey.succeeded, "openssl genrsa failed: \(genKey.stderr)")

        let toPKCS8 = await ShellRunner.inspect(
            executable: "/usr/bin/openssl",
            arguments: ["pkcs8", "-topk8", "-nocrypt", "-in", keyPKCS1URL.path, "-out", keyPKCS8URL.path],
            timeout: .seconds(10)
        )
        XCTAssertTrue(toPKCS8.succeeded, "openssl pkcs8 failed: \(toPKCS8.stderr)")

        let conf = """
        [req]
        distinguished_name = dn
        x509_extensions = v3_ca
        prompt = no

        [dn]
        CN = IPA Builder Test Root CA
        O = IPA Builder Test

        [v3_ca]
        subjectKeyIdentifier = hash
        authorityKeyIdentifier = keyid:always,issuer
        basicConstraints = critical,CA:true
        keyUsage = critical,digitalSignature,cRLSign,keyCertSign
        """
        try conf.write(to: confURL, atomically: true, encoding: .utf8)

        let genCert = await ShellRunner.inspect(
            executable: "/usr/bin/openssl",
            arguments: [
                "req", "-x509", "-new", "-nodes",
                "-key", keyPKCS1URL.path,
                "-sha256", "-days", "\(days)",
                "-config", confURL.path,
                "-out", certPEMURL.path
            ],
            timeout: .seconds(15)
        )
        XCTAssertTrue(genCert.succeeded, "openssl req -x509 failed: \(genCert.stderr)")

        let toDER = await ShellRunner.inspect(
            executable: "/usr/bin/openssl",
            arguments: ["x509", "-in", certPEMURL.path, "-outform", "DER", "-out", certDERURL.path],
            timeout: .seconds(10)
        )
        XCTAssertTrue(toDER.succeeded)

        let pkcs1PEM = try String(contentsOf: keyPKCS1URL, encoding: .utf8)
        let pkcs8PEM = try String(contentsOf: keyPKCS8URL, encoding: .utf8)
        let certDER = try Data(contentsOf: certDERURL)
        return (pkcs1PEM, pkcs8PEM, certPEMURL, certDER)
    }

    private func evaluateSecTrust(leafDER: Data, rootDER: Data, host: String) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            guard let leafCert = SecCertificateCreateWithData(nil, leafDER as CFData),
                  let rootCert = SecCertificateCreateWithData(nil, rootDER as CFData) else {
                return false
            }
            let policy = SecPolicyCreateSSL(true, host as CFString)
            var trust: SecTrust?
            guard SecTrustCreateWithCertificates([leafCert] as CFArray, policy, &trust) == errSecSuccess,
                  let trust else {
                return false
            }
            SecTrustSetAnchorCertificates(trust, [rootCert] as CFArray)
            SecTrustSetAnchorCertificatesOnly(trust, true)
            var cfErr: CFError?
            return SecTrustEvaluateWithError(trust, &cfErr)
        }.value
    }

    // MARK: - 1. 纯 Swift 内存 X.509 v3 叶子证书签发 + SecTrust / openssl x509 验签 + -O 性能基准

    func testPureSwiftLeafCertificatePassesSecTrustAndOpenSSLVerifyAcrossDNSIPv4IPv6AndRejectsInvalidInputs() async throws {
        let dir = try makeTempDir("pure-swift-x509")
        defer { try? FileManager.default.removeItem(at: dir) }

        let rootA = try await generateTestRootCAFixture(in: dir)
        let dirB = try makeTempDir("pure-swift-x509-other-root")
        defer { try? FileManager.default.removeItem(at: dirB) }
        let rootB = try await generateTestRootCAFixture(in: dirB)

        // 1. 严格主机名清洗：拒绝通配符、非法标签、越界 IPv4、带 scope 的 IPv6
        XCTAssertEqual(LocalDevCAManager.sanitizedHostForCert("API.Example.COM"), "api.example.com")
        XCTAssertEqual(LocalDevCAManager.sanitizedHostForCert("192.168.10.42"), "192.168.10.42")
        XCTAssertEqual(LocalDevCAManager.sanitizedHostForCert("[2001:db8::1]"), "2001:db8::1")
        XCTAssertNil(LocalDevCAManager.sanitizedHostForCert("*.example.com"))
        XCTAssertNil(LocalDevCAManager.sanitizedHostForCert("-bad.example.com"))
        XCTAssertNil(LocalDevCAManager.sanitizedHostForCert("a..b.com"))
        XCTAssertNil(LocalDevCAManager.sanitizedHostForCert("999.1.1.1"))
        XCTAssertNil(LocalDevCAManager.sanitizedHostForCert("fe80::1%en0"))

        // 2. PKCS#1 与 PKCS#8 PEM 均应成功加载并通过公私钥配对校验；错钥与过期必须拒绝（绝不静默换根）
        let ca = LocalDevCAManager(inMemoryOnly: true)
        do {
            try await ca.injectTestMaterial(rootPrivateKeyPEM: rootB.pkcs1PEM, rootCertDER: rootA.certDER)
            XCTFail("Mismatched root key/cert must throw")
        } catch {
            // expected keyPairMismatch
        }
        do {
            try await ca.injectTestMaterial(
                rootPrivateKeyPEM: rootA.pkcs1PEM,
                rootCertDER: rootA.certDER,
                now: Date().addingTimeInterval(3700 * 24 * 3600)
            )
            XCTFail("Expired root cert must throw")
        } catch {
            // expected rootCertificateExpired
        }

        // 先用 PKCS#8 注入测试根材料
        try await ca.injectTestMaterial(rootPrivateKeyPEM: rootA.pkcs8PEM, rootCertDER: rootA.certDER)

        // 3. DNS / IPv4 / IPv6 三类主机签发并做 SecTrust + openssl x509 交叉验证
        let dnsHost = "api.staging.example.com"
        let ipv4Host = "192.168.10.42"
        let ipv6Host = "2001:db8::1"

        let dnsDER = try await ca.issueLeafCertificateDERForVerification(forHost: dnsHost)
        let ipv4DER = try await ca.issueLeafCertificateDERForVerification(forHost: ipv4Host)
        let ipv6DER = try await ca.issueLeafCertificateDERForVerification(forHost: ipv6Host)

        let dnsOK = await evaluateSecTrust(leafDER: dnsDER, rootDER: rootA.certDER, host: dnsHost)
        let dnsWrongHost = await evaluateSecTrust(leafDER: dnsDER, rootDER: rootA.certDER, host: "other.example.com")
        let dnsSibling = await evaluateSecTrust(leafDER: dnsDER, rootDER: rootA.certDER, host: "sub.api.staging.example.com")
        let dnsWrongRoot = await evaluateSecTrust(leafDER: dnsDER, rootDER: rootB.certDER, host: dnsHost)
        XCTAssertTrue(dnsOK)
        XCTAssertFalse(dnsWrongHost)
        XCTAssertFalse(dnsSibling, "Must not generalize wildcard sibling SAN")
        XCTAssertFalse(dnsWrongRoot, "Wrong trust anchor must fail")

        let ipv4OK = await evaluateSecTrust(leafDER: ipv4DER, rootDER: rootA.certDER, host: ipv4Host)
        let ipv4Wrong = await evaluateSecTrust(leafDER: ipv4DER, rootDER: rootA.certDER, host: "192.168.10.43")
        let ipv6OK = await evaluateSecTrust(leafDER: ipv6DER, rootDER: rootA.certDER, host: ipv6Host)
        XCTAssertTrue(ipv4OK)
        XCTAssertFalse(ipv4Wrong)
        XCTAssertTrue(ipv6OK)

        // openssl verify & x509 字段核验
        for (idx, item) in [(dnsDER, "DNS:\(dnsHost)"), (ipv4DER, "IP Address:\(ipv4Host)"), (ipv6DER, "IP Address:2001:DB8:0:0:0:0:0:1")].enumerated() {
            let derURL = dir.appendingPathComponent("leaf_\(idx).der")
            let pemURL = dir.appendingPathComponent("leaf_\(idx).pem")
            try item.0.write(to: derURL)

            let textRes = await ShellRunner.inspect(
                executable: "/usr/bin/openssl",
                arguments: ["x509", "-inform", "DER", "-in", derURL.path, "-text", "-noout"],
                timeout: .seconds(10)
            )
            XCTAssertTrue(textRes.succeeded)
            let txt = textRes.stdout
            XCTAssertTrue(txt.contains("Version: 3"))
            XCTAssertTrue(txt.contains("CA:FALSE"))
            XCTAssertTrue(txt.contains("TLS Web Server Authentication"))
            XCTAssertTrue(txt.contains("Authority Key Identifier") || txt.contains("keyid"))
            XCTAssertTrue(txt.localizedCaseInsensitiveContains(item.1), "Expected SAN \(item.1) in:\n\(txt)")

            let toPEM = await ShellRunner.inspect(
                executable: "/usr/bin/openssl",
                arguments: ["x509", "-inform", "DER", "-in", derURL.path, "-out", pemURL.path],
                timeout: .seconds(10)
            )
            XCTAssertTrue(toPEM.succeeded)

            let verifyRes = await ShellRunner.inspect(
                executable: "/usr/bin/openssl",
                arguments: ["verify", "-CAfile", rootA.certPEMURL.path, pemURL.path],
                timeout: .seconds(10)
            )
            XCTAssertTrue(verifyRes.succeeded, "openssl verify failed for idx \(idx): \(verifyRes.stdout) \(verifyRes.stderr)")
        }

        // 4. 改用 PKCS#1 注入并跑 3 轮预热 + 30 轮 `-O` 热根新域 & LRU 命中微基准（0 子进程 / 0 临时文件）
        try await ca.injectTestMaterial(rootPrivateKeyPEM: rootA.pkcs1PEM, rootCertDER: rootA.certDER)
        for i in 0..<3 {
            _ = try await ca.identity(forHost: "warmup-\(i).bench.example.com")
        }
        var missSamplesMs: [Double] = []
        missSamplesMs.reserveCapacity(30)
        for i in 0..<30 {
            let host = "fresh-\(i).bench.example.com"
            let t0 = ContinuousClock.now
            _ = try await ca.identity(forHost: host)
            let dt = t0.duration(to: .now)
            missSamplesMs.append(Double(dt.components.seconds) * 1000.0 + Double(dt.components.attoseconds) / 1e15)
        }
        var hitSamplesMs: [Double] = []
        hitSamplesMs.reserveCapacity(30)
        for i in 0..<30 {
            let host = "fresh-\(i % 10).bench.example.com"
            let t0 = ContinuousClock.now
            _ = try await ca.identity(forHost: host)
            let dt = t0.duration(to: .now)
            hitSamplesMs.append(Double(dt.components.seconds) * 1000.0 + Double(dt.components.attoseconds) / 1e15)
        }
        let missStats = computeNearestRankP95(missSamplesMs)
        let hitStats = computeNearestRankP95(hitSamplesMs)
        let benchSummary = String(
            format: "[M2A_CERT_BENCH] new_host_median_ms=%.3f new_host_p95_ms=%.3f new_host_max_ms=%.3f lru_hit_p95_ms=%.4f",
            missStats.median, missStats.p95, missStats.max, hitStats.p95
        )
        let att = XCTAttachment(string: benchSummary)
        att.name = "PureSwiftLeafCertBenchmark"
        att.lifetime = .keepAlways
        add(att)
        // 验证纯 Swift 签发远优于旧版 openssl 子进程（即使 Debug 也很快；Release -O 红线 ≤ 5 ms）
        XCTAssertLessThan(missStats.p95, 25.0, "In-memory leaf cert signing unexpectedly slow: \(benchSummary)")
        XCTAssertLessThan(hitStats.p95, 1.0, "LRU hit unexpectedly slow: \(benchSummary)")
    }

    // MARK: - 2. 共享异步代理池并发隔离、无队首阻塞、中途断流不发终止块与限量 N+1 流式 Replay

    /// 极简本地测试 HTTP 服务器，用于验证共享代理池并发隔离、慢/快交错与截断/SSE 流控。
    private nonisolated final class LocalTestUpstreamServer: @unchecked Sendable {
        let listener: NWListener
        let port: UInt16
        private let queue = DispatchQueue(label: "com.ipabuilder.test.upstream")

        init(handler: @escaping @Sendable (String, NWConnection) -> Void) throws {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let l = try NWListener(using: params, on: .any)
            self.listener = l
            let readySem = DispatchSemaphore(value: 0)
            l.stateUpdateHandler = { state in
                if case .ready = state { readySem.signal() }
            }
            let q = queue
            l.newConnectionHandler = { conn in
                conn.start(queue: q)
                conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, _ in
                    let reqText = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    handler(reqText, conn)
                }
            }
            l.start(queue: queue)
            _ = readySem.wait(timeout: .now() + 3)
            self.port = l.port?.rawValue ?? 0
        }

        func stop() {
            listener.cancel()
        }
    }

    private nonisolated static func sendHTTPViaProxy(port: UInt16, rawRequest: String) async throws -> String {
        let conn = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let q = DispatchQueue(label: "com.ipabuilder.test.proxyclient.\(UUID().uuidString)")
        return try await withCheckedThrowingContinuation { cont in
            let lock = NSLock()
            var finished = false
            var accumulated = Data()
            func finish(_ result: Result<String, Error>) {
                let should: Bool = lock.withLock {
                    guard !finished else { return false }
                    finished = true
                    return true
                }
                guard should else { return }
                conn.cancel()
                cont.resume(with: result)
            }
            func receiveLoop() {
                conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                    if let data, !data.isEmpty {
                        lock.withLock { accumulated.append(data) }
                    }
                    if isComplete || error != nil {
                        let out = lock.withLock { String(decoding: accumulated, as: UTF8.self) }
                        finish(.success(out))
                    } else {
                        receiveLoop()
                    }
                }
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    conn.send(content: Data(rawRequest.utf8), completion: .contentProcessed { err in
                        if let err { finish(.failure(err)) } else { receiveLoop() }
                    })
                case .failed(let err):
                    finish(.failure(err))
                default:
                    break
                }
            }
            conn.start(queue: q)
        }
    }

    func testSharedRelayPoolIsolatesCookiesAvoidsHeadOfLineBlockingAndNeverTerminatesAbortedChunkedStream() async throws {
        let server = try LocalTestUpstreamServer { reqText, conn in
            let firstLine = reqText.split(separator: "\r\n").first.map(String.init) ?? ""
            if firstLine.contains("/set-cookie-a") {
                let body = "ok-a"
                let resp = "HTTP/1.1 200 OK\r\nSet-Cookie: sid=CLIENT_A_SECRET; Path=/\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
            } else if firstLine.contains("/echo-cookie") {
                let hasCookieA = reqText.contains("CLIENT_A_SECRET")
                let body = hasCookieA ? "LEAKED" : "ISOLATED"
                let resp = "HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
            } else if firstLine.contains("/slow") {
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.35) {
                    let body = "slow-done"
                    let resp = "HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                    conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
                }
            } else if firstLine.contains("/fast") {
                let body = "fast-done"
                let resp = "HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
            } else if firstLine.contains("/abort-midstream") {
                // 声明 10000 字节正文但只发 12 字节就强行断连
                let partial = "HTTP/1.1 200 OK\r\nContent-Length: 10000\r\nConnection: close\r\n\r\npartial-data"
                conn.send(content: Data(partial.utf8), completion: .contentProcessed { _ in conn.cancel() })
            } else {
                let resp = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
            }
        }
        defer { server.stop() }
        XCTAssertGreaterThan(server.port, 0)

        let ca = LocalDevCAManager(inMemoryOnly: true)
        let proxy = NetworkProxyServer(caManager: ca)
        let proxyPort = try await proxy.start(preferredPort: UInt16.random(in: 19200...28900))
        defer { Task { await proxy.stop() } }

        // 1. 客户端 A 收到 Set-Cookie，客户端 B 随后请求同源绝不带出客户端 A 的 Cookie（且共享池在首个请求结束后继续存活！）
        let reqA = "GET http://127.0.0.1:\(server.port)/set-cookie-a HTTP/1.1\r\nHost: 127.0.0.1:\(server.port)\r\nConnection: close\r\n\r\n"
        let respA = try await Self.sendHTTPViaProxy(port: proxyPort, rawRequest: reqA)
        XCTAssertTrue(respA.contains("ok-a"))
        XCTAssertTrue(respA.contains("0\r\n\r\n"), "Clean chunked response must end with 0\\r\\n\\r\\n")

        let reqB = "GET http://127.0.0.1:\(server.port)/echo-cookie HTTP/1.1\r\nHost: 127.0.0.1:\(server.port)\r\nConnection: close\r\n\r\n"
        let respB = try await Self.sendHTTPViaProxy(port: proxyPort, rawRequest: reqB)
        XCTAssertTrue(respB.contains("ISOLATED"))
        XCTAssertFalse(respB.contains("LEAKED"))

        // 2. 慢请求与快请求并发，快请求绝不被慢请求队首阻塞
        let slowReq = "GET http://127.0.0.1:\(server.port)/slow HTTP/1.1\r\nHost: 127.0.0.1:\(server.port)\r\nConnection: close\r\n\r\n"
        let fastReq = "GET http://127.0.0.1:\(server.port)/fast HTTP/1.1\r\nHost: 127.0.0.1:\(server.port)\r\nConnection: close\r\n\r\n"
        let slowTask = Task { try await Self.sendHTTPViaProxy(port: proxyPort, rawRequest: slowReq) }
        try await Task.sleep(for: .milliseconds(30))
        let fastStart = ContinuousClock.now
        let fastResp = try await Self.sendHTTPViaProxy(port: proxyPort, rawRequest: fastReq)
        let fastElapsed = fastStart.duration(to: .now)
        let fastMs = Double(fastElapsed.components.seconds) * 1000.0 + Double(fastElapsed.components.attoseconds) / 1e15
        XCTAssertTrue(fastResp.contains("fast-done"))
        XCTAssertLessThan(fastMs, 260.0, "Fast request was head-of-line blocked by slow request: \(fastMs)ms")
        let slowResp = try await slowTask.value
        XCTAssertTrue(slowResp.contains("slow-done"))

        // 3. 响应头发出后上游中途异常断连：严禁发送 chunked 终止块 `0\r\n\r\n` 伪装为完整响应！
        let abortReq = "GET http://127.0.0.1:\(server.port)/abort-midstream HTTP/1.1\r\nHost: 127.0.0.1:\(server.port)\r\nConnection: close\r\n\r\n"
        let abortResp = try await Self.sendHTTPViaProxy(port: proxyPort, rawRequest: abortReq)
        XCTAssertFalse(abortResp.contains("\r\n0\r\n\r\n"), "Mid-stream upstream failure must NEVER emit chunked 0\\r\\n\\r\\n terminator")

        await proxy.stop()
    }

    func testBoundedStreamingReplayExactNvsNPlus1BoundaryAndSSEDeadline() async throws {
        let server = try LocalTestUpstreamServer { reqText, conn in
            let firstLine = reqText.split(separator: "\r\n").first.map(String.init) ?? ""
            if firstLine.contains("/exact-1024") {
                let payload = Data(repeating: 0x41, count: 1024)
                var raw = Data("HTTP/1.1 200 OK\r\nContent-Length: 1024\r\nConnection: close\r\n\r\n".utf8)
                raw.append(payload)
                conn.send(content: raw, completion: .contentProcessed { _ in conn.cancel() })
            } else if firstLine.contains("/over-1025") {
                let payload = Data(repeating: 0x42, count: 1025)
                var raw = Data("HTTP/1.1 200 OK\r\nContent-Length: 1025\r\nConnection: close\r\n\r\n".utf8)
                raw.append(payload)
                conn.send(content: raw, completion: .contentProcessed { _ in conn.cancel() })
            } else if firstLine.contains("/sse-hang") {
                let head = Data("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\n\r\ndata: hello\n\n".utf8)
                // 保持连接不关闭，模拟永不结束的 SSE 流
                conn.send(content: head, completion: .contentProcessed { _ in })
            }
        }
        defer { server.stop() }

        // 1. 恰好等于上限 N (1024 字节)：不得误报截断！
        let exactEntry = NetworkCaptureEntry(method: "GET", scheme: "http", host: "127.0.0.1", port: Int(server.port), path: "/exact-1024")
        let exactRes = await NetworkProxyServer.replay(entry: exactEntry, maxBodyBytes: 1024, timeoutSeconds: 5)
        XCTAssertEqual(exactRes.statusCode, 200)
        XCTAssertFalse(exactRes.responseBodyTruncated, "Exact N bytes must NOT be marked truncated")
        XCTAssertEqual(exactRes.responseBodyData.count, 1024)
        XCTAssertEqual(exactRes.totalResponseBytes, 1024)

        // 2. N + 1 (1025 字节)：严格判定截断，正文停在 1024 字节！
        let overEntry = NetworkCaptureEntry(method: "GET", scheme: "http", host: "127.0.0.1", port: Int(server.port), path: "/over-1025")
        let overRes = await NetworkProxyServer.replay(entry: overEntry, maxBodyBytes: 1024, timeoutSeconds: 5)
        XCTAssertEqual(overRes.statusCode, 200)
        XCTAssertTrue(overRes.responseBodyTruncated, "N+1 bytes MUST be marked truncated")
        XCTAssertEqual(overRes.responseBodyData.count, 1024)

        // 3. 低速/无限 SSE 流：受总截止时间约束，在 0.3s 级返回已收前缀并标记截断，绝不无限挂起！
        let sseEntry = NetworkCaptureEntry(method: "GET", scheme: "http", host: "127.0.0.1", port: Int(server.port), path: "/sse-hang")
        let t0 = ContinuousClock.now
        let sseRes = await NetworkProxyServer.replay(entry: sseEntry, maxBodyBytes: 1024 * 64, timeoutSeconds: 0.25)
        let elapsed = t0.duration(to: .now)
        let elapsedMs = Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15
        XCTAssertEqual(sseRes.statusCode, 200)
        XCTAssertTrue(sseRes.responseBodyTruncated)
        XCTAssertTrue(String(decoding: sseRes.responseBodyData, as: UTF8.self).contains("data: hello"))
        XCTAssertLessThan(elapsedMs, 1500.0)
    }

    // MARK: - 3. 抓包批汇总/过滤缓存全路径失效 + 2,000 条 `-O` 性能微基准

    func testCaptureStoreCacheInvalidationMatrixAnd2000EntriesPerformanceBenchmarks() {
        let store = NetworkCaptureStore(inMemoryOnly: true)
        let hosts = (0..<50).map { "api\($0).demo.example.com" }
        let pinnedHosts = Array(hosts.prefix(20))

        // 构建固定 2,000 条混合流量夹具
        var batch: [NetworkCaptureEntry] = []
        batch.reserveCapacity(2000)
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
        for i in 0..<2000 {
            let status = (i % 10 == 0) ? 500 : ((i % 7 == 0) ? 404 : 200)
            let method = (i % 3 == 0) ? "POST" : "GET"
            let kind: NetworkTrafficKind = (i % 15 == 0) ? .mocked : .httpsDecrypted
            batch.append(NetworkCaptureEntry(
                timestamp: baseDate.addingTimeInterval(Double(i) * 0.01),
                method: method,
                scheme: "https",
                host: hosts[i % hosts.count],
                port: 443,
                path: "/v1/items/\(i % 40)",
                query: "page=\(i % 5)",
                statusCode: status,
                durationMs: 20 + (i % 1200),
                responseHeaders: [("Content-Type", "application/json")],
                responseBodyData: Data("{\"id\":\(i)}".utf8),
                totalResponseBytes: 128,
                kind: kind
            ))
        }
        store.appendHAR(batch)
        XCTAssertEqual(store.entries.count, 2000)

        // 验证过滤/排序/域名汇总/标星/静音/单域清除/环形淘汰全路径失效
        let initialSummaries = store.domainSummaries()
        XCTAssertEqual(initialSummaries.count, 50)
        let map = store.domainSummaryMap()
        XCTAssertEqual(map["api0.demo.example.com"]?.count, 40)

        // 标星失效验证
        let firstID = store.entries[0].id
        store.focusFilter = .starredOnly
        XCTAssertEqual(store.filteredEntries(projectDomains: []).count, 0)
        store.toggleStar(id: firstID)
        XCTAssertEqual(store.filteredEntries(projectDomains: []).count, 1)
        XCTAssertEqual(store.count(for: .starredOnly, projectDomains: []), 1)
        store.focusFilter = .all

        // 静音域变更失效验证
        let unmutedCount = store.filteredEntries(projectDomains: [], mutedDomains: []).count
        let mutedCount = store.filteredEntries(projectDomains: [], mutedDomains: ["api0.demo.example.com"]).count
        XCTAssertEqual(unmutedCount - mutedCount, 40)

        // 环形淘汰失效验证（再追加 5 条触发 removeFirst(5)）
        let revBeforeEvict = store.entriesRevision
        for k in 0..<5 {
            store.appendEntryImmediately(NetworkCaptureEntry(
                method: "GET", scheme: "https", host: "evict-new.example.com", port: 443, path: "/\(k)", statusCode: 200
            ))
        }
        XCTAssertGreaterThan(store.entriesRevision, revBeforeEvict)
        XCTAssertEqual(store.entries.count, 2000)
        XCTAssertEqual(store.domainSummaryMap()["evict-new.example.com"]?.count, 5)

        // 恢复恰好 2,000 条标准夹具执行 `-O` 性能微基准（3 轮预热 + 30 轮采样）
        store.clearEntries(keepStarred: false)
        store.appendHAR(batch)
        store.sortColumn = .duration
        store.sortDirection = .descending
        store.searchQuery = "v1/items"

        // 基准 A：首算过滤 + 排序（每轮主动失效缓存）
        for _ in 0..<3 {
            store.invalidateDerivedCaches()
            _ = store.filteredEntries(projectDomains: ["demo.example.com"], mutedDomains: ["api49.demo.example.com"])
        }
        var filterColdMs: [Double] = []
        filterColdMs.reserveCapacity(30)
        for _ in 0..<30 {
            store.invalidateDerivedCaches()
            let t0 = ContinuousClock.now
            let res = store.filteredEntries(projectDomains: ["demo.example.com"], mutedDomains: ["api49.demo.example.com"])
            let dt = t0.duration(to: .now)
            filterColdMs.append(Double(dt.components.seconds) * 1000.0 + Double(dt.components.attoseconds) / 1e15)
            XCTAssertEqual(res.count, 1960)
        }

        // 基准 B：过滤缓存命中
        var filterHitMs: [Double] = []
        filterHitMs.reserveCapacity(30)
        for _ in 0..<30 {
            let t0 = ContinuousClock.now
            let res = store.filteredEntries(projectDomains: ["demo.example.com"], mutedDomains: ["api49.demo.example.com"])
            let dt = t0.duration(to: .now)
            filterHitMs.append(Double(dt.components.seconds) * 1000.0 + Double(dt.components.attoseconds) / 1e15)
            XCTAssertEqual(res.count, 1960)
        }

        // 基准 C：2,000 条 × 50 域 + 20 置顶域批汇总 + O(1) 查表
        for _ in 0..<3 {
            store.invalidateDerivedCaches()
            _ = store.domainSummaryMap()
        }
        var summaryMs: [Double] = []
        summaryMs.reserveCapacity(30)
        for _ in 0..<30 {
            store.invalidateDerivedCaches()
            let t0 = ContinuousClock.now
            let sMap = store.domainSummaryMap()
            var pinnedTotal = 0
            for h in pinnedHosts { pinnedTotal += sMap[h]?.count ?? 0 }
            let dt = t0.duration(to: .now)
            summaryMs.append(Double(dt.components.seconds) * 1000.0 + Double(dt.components.attoseconds) / 1e15)
            XCTAssertEqual(pinnedTotal, 800)
        }

        let coldStats = computeNearestRankP95(filterColdMs)
        let hitStats = computeNearestRankP95(filterHitMs)
        let sumStats = computeNearestRankP95(summaryMs)
        let benchText = String(
            format: "[M2A_CAPTURE_BENCH] filter_cold_p95_ms=%.3f filter_hit_p95_ms=%.4f domain_summary_p95_ms=%.3f",
            coldStats.p95, hitStats.p95, sumStats.p95
        )
        let att = XCTAttachment(string: benchText)
        att.name = "CaptureStore2000EntriesBenchmark"
        att.lifetime = .keepAlways
        add(att)

        // clearEntries(forHost:) 失效验证
        store.clearEntries(forHost: "api0.demo.example.com")
        XCTAssertNil(store.domainSummaryMap()["api0.demo.example.com"])
    }

    // MARK: - 4. 100 KiB JSON 两阶段异步语法高亮（含中文/表情 UTF-16 安全）与 `-O` 基准

    func testTwoStageAsyncSyntaxHighlightingUTF16SafetyAnd100KiBJSONBenchmark() {
        // 构造约 100 KiB 含中文与表情（UTF-16 代理对）的格式化 JSON
        var lines: [String] = ["{", "  \"items\": ["]
        for i in 0..<680 {
            let comma = (i == 679) ? "" : ","
            lines.append("    {\"id\": \(i), \"title\": \"项目配置 🚀 第\(i)项\", \"enabled\": \(i % 2 == 0 ? "true" : "false"), \"ratio\": 0.95, \"endpoint\": \"https://api.example.com/v1/item/\(i)\"}\(comma)")
        }
        lines.append("  ]")
        lines.append("}")
        let json100KB = lines.joined(separator: "\n")
        XCTAssertGreaterThanOrEqual(json100KB.utf8.count, 95_000)
        XCTAssertLessThanOrEqual(json100KB.utf8.count, 130_000)

        // 预热 3 轮
        for _ in 0..<3 {
            let plain = SelectableCodeTextView.buildPlainAttributedText(text: json100KB, isHex: false, wrapLines: true, fontSize: 12, colorScheme: .dark)
            let tokens = SelectableCodeTextView.computeHighlightTokens(text: json100KB, isJSON: true, isSourceCode: false, searchQuery: "endpoint")
            SelectableCodeTextView.applyHighlightTokens(tokens, to: plain, colorScheme: .dark, activeMatchIndex: 0)
        }

        var stage1Ms: [Double] = []
        var stage2Ms: [Double] = []
        stage1Ms.reserveCapacity(30)
        stage2Ms.reserveCapacity(30)

        let expectedUTF16Len = (json100KB as NSString).length
        for _ in 0..<30 {
            let t0 = ContinuousClock.now
            let storage = NSTextStorage()
            let plain = SelectableCodeTextView.buildPlainAttributedText(text: json100KB, isHex: false, wrapLines: true, fontSize: 12, colorScheme: .dark)
            storage.setAttributedString(plain)
            let dt1 = t0.duration(to: .now)
            stage1Ms.append(Double(dt1.components.seconds) * 1000.0 + Double(dt1.components.attoseconds) / 1e15)

            let t1 = ContinuousClock.now
            let computed = SelectableCodeTextView.computeHighlightTokens(text: json100KB, isJSON: true, isSourceCode: false, searchQuery: "endpoint")
            SelectableCodeTextView.applyHighlightTokens(computed, to: storage, colorScheme: .dark, activeMatchIndex: 0)
            let dt2 = t1.duration(to: .now)
            stage2Ms.append(Double(dt2.components.seconds) * 1000.0 + Double(dt2.components.attoseconds) / 1e15)

            XCTAssertEqual(computed.utf16Length, expectedUTF16Len)
            XCTAssertGreaterThan(computed.tokens.count, 1000)
            XCTAssertEqual(computed.matchRanges.count, 500)
        }

        let s1 = computeNearestRankP95(stage1Ms)
        let s2 = computeNearestRankP95(stage2Ms)
        let benchText = String(
            format: "[M2A_HIGHLIGHT_BENCH] json_bytes=%d stage1_plain_commit_p95_ms=%.3f stage2_tokens_and_merge_p95_ms=%.3f",
            json100KB.utf8.count, s1.p95, s2.p95
        )
        let att = XCTAttachment(string: benchText)
        att.name = "Highlight100KiBJSONBenchmark"
        att.lifetime = .keepAlways
        add(att)
    }
}
