import XCTest
import SwiftUI
import Network
@testable import IPABuilder

final class NetworkDebuggerTests: XCTestCase {

    // MARK: - LocalDevCAManager Host Sanitization

    func testSanitizedHostAcceptsValidDomainsAndIPv4() {
        XCTAssertEqual(LocalDevCAManager.sanitizedHostForCert("API.Example.COM"), "api.example.com")
        XCTAssertEqual(LocalDevCAManager.sanitizedHostForCert("192.168.1.42"), "192.168.1.42")
        XCTAssertEqual(LocalDevCAManager.sanitizedHostForCert("sub-1.gateway.internal"), "sub-1.gateway.internal")
        XCTAssertTrue(LocalDevCAManager.isIPv4Address("192.168.1.42"))
        XCTAssertFalse(LocalDevCAManager.isIPv4Address("api.example.com"))
        XCTAssertFalse(LocalDevCAManager.isIPv4Address("999.168.1.1"))
    }

    func testSanitizedHostRejectsInjectionPatterns() {
        XCTAssertNil(LocalDevCAManager.sanitizedHostForCert(""))
        XCTAssertNil(LocalDevCAManager.sanitizedHostForCert("evil.com\nDNS:other.com"))
        XCTAssertNil(LocalDevCAManager.sanitizedHostForCert("evil.com;rm -rf /"))
        XCTAssertNil(LocalDevCAManager.sanitizedHostForCert("../etc/passwd"))
        XCTAssertNil(LocalDevCAManager.sanitizedHostForCert("-badhost.com"))
        XCTAssertNil(LocalDevCAManager.sanitizedHostForCert("bad..host.com"))
    }

    // MARK: - LAN Interface Discovery & VPN Demotion

    func testRankLANInterfacesPrioritizesPhysicalWiFiOverVPN() {
        let raw: [(name: String, address: String)] = [
            ("utun4", "198.18.0.1"),
            ("awdl0", "10.0.0.9"),
            ("en1", "192.168.10.22"),
            ("en0", "192.168.1.105"),
            ("utun3", "10.8.0.2")
        ]
        let ranked = NetworkProxyServer.rankLANInterfaces(raw)
        XCTAssertEqual(ranked.count, 5)
        XCTAssertEqual(ranked.first?.name, "en0")
        XCTAssertEqual(ranked.first?.ipAddress, "192.168.1.105")
        XCTAssertTrue(ranked.first?.isPrimaryWiFi == true)
        XCTAssertEqual(ranked[1].name, "en1")
        XCTAssertFalse(ranked.last?.isPrimaryWiFi == true)
    }

    // MARK: - HTTPS Decryption Bypass Policy

    func testShouldBypassDecryptionProtectsSensitiveDefaultAndUserDomains() {
        XCTAssertTrue(NetworkProxyServer.shouldBypassDecryption(host: "api.apple.com", decryptHTTPS: true, userBypassDomains: []))
        XCTAssertTrue(NetworkProxyServer.shouldBypassDecryption(host: "pay.alipay.com", decryptHTTPS: true, userBypassDomains: []))
        XCTAssertTrue(NetworkProxyServer.shouldBypassDecryption(host: "wx.qq.com", decryptHTTPS: true, userBypassDomains: []))
        XCTAssertTrue(NetworkProxyServer.shouldBypassDecryption(host: "gateway.icbc.com.cn", decryptHTTPS: true, userBypassDomains: []))

        XCTAssertFalse(NetworkProxyServer.shouldBypassDecryption(host: "api.my-staging-app.com", decryptHTTPS: true, userBypassDomains: []))
        XCTAssertTrue(NetworkProxyServer.shouldBypassDecryption(host: "api.my-staging-app.com", decryptHTTPS: false, userBypassDomains: []))
        XCTAssertTrue(NetworkProxyServer.shouldBypassDecryption(
            host: "auth.pinned-sdk.io",
            decryptHTTPS: true,
            userBypassDomains: ["*.pinned-sdk.io"]
        ))
        // 中国大陆区苹果与云上贵州 iCloud 系统域名默认直连放行，避免系统进程 SSL Pinning 触发 -9816 刷屏
        XCTAssertTrue(NetworkProxyServer.shouldBypassDecryption(
            host: "gateway.icloud.com.cn",
            decryptHTTPS: true,
            userBypassDomains: []
        ))
        XCTAssertTrue(NetworkProxyServer.shouldBypassDecryption(
            host: "p12-ckdatabasews.icloud.com.cn",
            decryptHTTPS: true,
            userBypassDomains: []
        ))
        XCTAssertTrue(NetworkProxyServer.shouldBypassDecryption(
            host: "init.itunes.apple.com.cn",
            decryptHTTPS: true,
            userBypassDomains: []
        ))
        XCTAssertTrue(NetworkProxyServer.shouldBypassDecryption(
            host: "cvws.icloud-content.com",
            decryptHTTPS: true,
            userBypassDomains: []
        ))
    }

    // MARK: - HTTP Request Head Parser

    func testParseHTTPRequestHeadHandlesStandardAndConnectRequests() {
        let rawGET = Data("GET /api/v1/orders?page=2 HTTP/1.1\r\nHost: api.example.com\r\nAuthorization: Bearer secret123\r\n\r\n".utf8)
        let parsed = NetworkProxyServer.parseHTTPRequestHead(rawGET)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.method, "GET")
        XCTAssertEqual(parsed?.target, "/api/v1/orders?page=2")
        XCTAssertEqual(parsed?.headerValue("host"), "api.example.com")
        XCTAssertEqual(parsed?.headerValue("Authorization"), "Bearer secret123")
        XCTAssertEqual(parsed?.bodyStartIndex, rawGET.count)

        let rawConnect = Data("CONNECT api.example.com:443 HTTP/1.1\r\nHost: api.example.com:443\r\n\r\n".utf8)
        let parsedConnect = NetworkProxyServer.parseHTTPRequestHead(rawConnect)
        XCTAssertEqual(parsedConnect?.method, "CONNECT")
        XCTAssertEqual(parsedConnect?.target, "api.example.com:443")

        XCTAssertNil(NetworkProxyServer.parseHTTPRequestHead(Data("INCOMPLETE HEADER".utf8)))
    }

    func testDecodeChunkedBodyHandlesMultiChunkAndIncompleteStreams() {
        let validChunked = Data("5\r\nHello\r\n7;ext=1\r\n, World\r\n0\r\n\r\n".utf8)
        let decoded = NetworkProxyServer.decodeChunkedBody(validChunked)
        XCTAssertTrue(decoded.complete)
        XCTAssertEqual(String(data: decoded.decoded, encoding: .utf8), "Hello, World")

        let incompleteChunked = Data("5\r\nHel".utf8)
        let partial = NetworkProxyServer.decodeChunkedBody(incompleteChunked)
        XCTAssertFalse(partial.complete)
    }

    // MARK: - Local Mock Rule Matching & Backward-Compatible Decoding

    func testMockRuleWildcardMatchingAndToggle() throws {
        var rule = NetworkMockRule(
            name: "订单列表空态",
            isEnabled: true,
            hostPattern: "*.demo.com",
            pathPattern: "/api/v2/orders*",
            method: "GET",
            statusCode: 200,
            delayMs: 500,
            responseBody: "{\"list\":[]}"
        )
        XCTAssertTrue(rule.matches(method: "GET", host: "staging.demo.com", path: "/api/v2/orders/list"))
        XCTAssertFalse(rule.matches(method: "POST", host: "staging.demo.com", path: "/api/v2/orders/list"))
        XCTAssertFalse(rule.matches(method: "GET", host: "other.com", path: "/api/v2/orders/list"))

        rule.isEnabled = false
        XCTAssertFalse(rule.matches(method: "GET", host: "staging.demo.com", path: "/api/v2/orders/list"))

        // 验证最小字段向后兼容解码
        let minimalJSON = Data("{\"pathPattern\":\"/health\"}".utf8)
        let decoded = try JSONDecoder().decode(NetworkMockRule.self, from: minimalJSON)
        XCTAssertEqual(decoded.pathPattern, "/health")
        XCTAssertEqual(decoded.statusCode, 200)
        XCTAssertEqual(decoded.method, "ALL")
        XCTAssertTrue(decoded.isEnabled)
    }

    // MARK: - NetworkCaptureStore Ring Buffer, Filtering, Redaction & Exports

    @MainActor
    func testCaptureStoreRingBufferEnforcesMaxEntriesAndMarkers() {
        let store = NetworkCaptureStore(inMemoryOnly: true)
        for idx in 0..<(NetworkCaptureStore.maxEntries + 35) {
            store.appendEntryImmediately(NetworkCaptureEntry(
                method: "GET",
                scheme: "https",
                host: "api.app.com",
                port: 443,
                path: "/items/\(idx)",
                statusCode: idx % 10 == 0 ? 500 : 200,
                durationMs: 42
            ))
        }
        XCTAssertEqual(store.entries.count, NetworkCaptureStore.maxEntries)
        XCTAssertTrue(store.hasReceivedFirstTraffic)
        XCTAssertEqual(store.entries.last?.path, "/items/\(NetworkCaptureStore.maxEntries + 34)")

        store.addTimelineMarker(label: "点击下单")
        XCTAssertTrue(store.entries.last?.isMarker == true)
        XCTAssertTrue(store.entries.last?.markerLabel?.contains("点击下单") == true)
    }

    @MainActor
    func testCaptureStoreFiltersProjectDomainsErrorsAndMocked() {
        let store = NetworkCaptureStore(inMemoryOnly: true)
        store.appendEntryImmediately(NetworkCaptureEntry(method: "GET", scheme: "https", host: "api.myapp.com", port: 443, path: "/profile", statusCode: 200, kind: .httpsDecrypted))
        store.appendEntryImmediately(NetworkCaptureEntry(method: "POST", scheme: "https", host: "analytics.thirdparty.io", port: 443, path: "/track", statusCode: 503, kind: .httpsDecrypted))
        store.appendEntryImmediately(NetworkCaptureEntry(method: "GET", scheme: "https", host: "api.myapp.com", port: 443, path: "/orders", statusCode: 200, kind: .mocked, matchedMockRuleName: "空列表"))

        store.focusFilter = .projectOnly
        XCTAssertEqual(store.filteredEntries(projectDomains: ["myapp.com"]).count, 2)

        store.focusFilter = .errorsOnly
        XCTAssertEqual(store.filteredEntries(projectDomains: ["myapp.com"]).count, 1)

        store.focusFilter = .mockedOnly
        XCTAssertEqual(store.filteredEntries(projectDomains: ["myapp.com"]).count, 1)
    }

    func testSensitiveHeaderMaskingCurlQABugAndRedactedHAR() throws {
        let entry = NetworkCaptureEntry(
            method: "POST",
            scheme: "https",
            host: "api.myapp.com",
            port: 443,
            path: "/v1/checkout",
            query: "env=qa",
            statusCode: 500,
            statusReason: "Internal Server Error",
            durationMs: 185,
            requestHeaders: [
                ("Authorization", "Bearer super-secret-jwt-token-9999"),
                ("Content-Type", "application/json")
            ],
            requestBodyData: Data("{\"sku\":\"pro\"}".utf8),
            responseHeaders: [
                ("Content-Type", "application/json"),
                ("Set-Cookie", "sid=abcdef1234567890")
            ],
            responseBodyData: Data("{\"code\":500,\"msg\":\"fail\"}".utf8),
            totalResponseBytes: 25,
            kind: .httpsDecrypted
        )

        let maskedCurl = NetworkCaptureStore.generateCurl(for: entry, maskSensitive: true)
        XCTAssertFalse(maskedCurl.contains("super-secret-jwt-token-9999"))
        XCTAssertTrue(maskedCurl.contains("https://api.myapp.com/v1/checkout?env=qa"))

        let rawCurl = NetworkCaptureStore.generateCurl(for: entry, maskSensitive: false)
        XCTAssertTrue(rawCurl.contains("super-secret-jwt-token-9999"))

        let bugMD = NetworkCaptureStore.generateQABugMarkdown(for: entry, appName: "CloudNotes", deviceName: "iPhone 16")
        XCTAssertTrue(bugMD.contains("HTTP 500"))
        XCTAssertFalse(bugMD.contains("super-secret-jwt-token-9999"))

        let harData = try XCTUnwrap(NetworkCaptureStore.exportRedactedHAR(entries: [entry]))
        let harString = try XCTUnwrap(String(data: harData, encoding: .utf8))
        XCTAssertFalse(harString.contains("super-secret-jwt-token-9999"))
        XCTAssertFalse(harString.contains("abcdef1234567890"))
        let harJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: harData) as? [String: Any])
        let logDict = try XCTUnwrap(harJSON["log"] as? [String: Any])
        let harEntries = try XCTUnwrap(logDict["entries"] as? [[String: Any]])
        let reqDict = try XCTUnwrap(harEntries.first?["request"] as? [String: Any])
        XCTAssertEqual(reqDict["url"] as? String, "https://api.myapp.com/v1/checkout?env=qa")

        let pretty = NetworkCaptureStore.prettyPrintedJSON(from: entry.responseBodyData)
        XCTAssertNotNil(pretty)
        XCTAssertTrue(pretty?.contains("\"code\" : 500") == true)
    }

    // MARK: - Live Loopback Proxy Smoke Test

    func testLoopbackProxyServesHealthAndSetupEndpoints() async throws {
        let ca = LocalDevCAManager(inMemoryOnly: true)
        let proxy = NetworkProxyServer(caManager: ca)
        let port = try await proxy.start(preferredPort: 18891)
        defer { Task { await proxy.stop() } }

        let healthURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/health"))
        let (healthData, healthResp) = try await URLSession.shared.data(from: healthURL)
        XCTAssertEqual((healthResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(data: healthData, encoding: .utf8)?.contains("IPA Builder") == true)

        let setupURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/setup"))
        let (setupData, setupResp) = try await URLSession.shared.data(from: setupURL)
        XCTAssertEqual((setupResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(data: setupData, encoding: .utf8)?.contains("安装 IPA Builder 联调证书") == true)

        await proxy.stop()
    }

    func testBuiltinSetupPathMatchesRelativeAbsoluteProxyAndMagicDomain() {
        let ips: Set<String> = ["127.0.0.1", "192.168.31.156"]
        XCTAssertEqual(
            NetworkProxyServer.matchBuiltinSetupPath(target: "/setup", hostHeader: "192.168.31.156:8888", boundPort: 8888, localIPs: ips),
            "/setup"
        )
        XCTAssertEqual(
            NetworkProxyServer.matchBuiltinSetupPath(target: "http://192.168.31.156:8888/setup", hostHeader: "192.168.31.156:8888", boundPort: 8888, localIPs: ips),
            "/setup"
        )
        XCTAssertEqual(
            NetworkProxyServer.matchBuiltinSetupPath(target: "http://192.168.31.156:8888/ca", hostHeader: "192.168.31.156:8888", boundPort: 8888, localIPs: ips),
            "/ca"
        )
        XCTAssertEqual(
            NetworkProxyServer.matchBuiltinSetupPath(target: "http://ipa.local/ca", hostHeader: "ipa.local", boundPort: 8888, localIPs: ips),
            "/ca"
        )
        XCTAssertEqual(
            NetworkProxyServer.matchBuiltinSetupPath(target: "http://ipa.local/", hostHeader: "ipa.local", boundPort: 8888, localIPs: ips),
            "/setup"
        )
        XCTAssertNil(
            NetworkProxyServer.matchBuiltinSetupPath(target: "http://api.example.com/v1/orders", hostHeader: "api.example.com", boundPort: 8888, localIPs: ips)
        )
    }

    @MainActor
    func testDomainSummariesAndHostFilterWorkLikeCharles() {
        let store = NetworkCaptureStore(inMemoryOnly: true)
        store.appendEntryImmediately(NetworkCaptureEntry(method: "GET", scheme: "https", host: "api.coolfly.cn", port: 443, path: "/v1/feed", statusCode: 200))
        store.appendEntryImmediately(NetworkCaptureEntry(method: "POST", scheme: "https", host: "api.coolfly.cn", port: 443, path: "/v1/order", statusCode: 500))
        store.appendEntryImmediately(NetworkCaptureEntry(method: "GET", scheme: "https", host: "cdn.other.com", port: 443, path: "/img.png", statusCode: 200))

        let summaries = store.domainSummaries()
        XCTAssertEqual(summaries.first?.host, "api.coolfly.cn")
        XCTAssertEqual(summaries.first?.count, 2)
        XCTAssertEqual(summaries.first?.errorCount, 1)

        store.selectedHostFilter = "cdn.other.com"
        XCTAssertEqual(store.filteredEntries(projectDomains: []).count, 1)
        XCTAssertEqual(store.filteredEntries(projectDomains: []).first?.host, "cdn.other.com")

        store.selectedHostFilter = nil
        store.methodFilter = "POST"
        XCTAssertEqual(store.filteredEntries(projectDomains: []).count, 1)
        XCTAssertEqual(store.filteredEntries(projectDomains: []).first?.method, "POST")

        store.methodFilter = "ALL"
        store.clearEntries(forHost: "api.coolfly.cn")
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertEqual(store.totalCapturedCount, 1)
    }

    func testParseHostPortHandlesIPv6IPv4AndDomainAuthorities() {
        let ipv6WithPort = NetworkProxyServer.parseHostPort("[2001:db8::1]:8443", defaultPort: 443)
        XCTAssertEqual(ipv6WithPort.host, "2001:db8::1")
        XCTAssertEqual(ipv6WithPort.port, 8443)

        let ipv6Default = NetworkProxyServer.parseHostPort("[::1]", defaultPort: 443)
        XCTAssertEqual(ipv6Default.host, "::1")
        XCTAssertEqual(ipv6Default.port, 443)

        let ipv4 = NetworkProxyServer.parseHostPort("192.168.31.156:8888", defaultPort: 80)
        XCTAssertEqual(ipv4.host, "192.168.31.156")
        XCTAssertEqual(ipv4.port, 8888)

        let domain = NetworkProxyServer.parseHostPort("api.example.com", defaultPort: 443)
        XCTAssertEqual(domain.host, "api.example.com")
        XCTAssertEqual(domain.port, 443)
    }

    @MainActor
    func testPayloadMemoryBudgetEvictsOldestBodiesWhilePreservingSelectedEntryAndMetadata() {
        let store = NetworkCaptureStore(inMemoryOnly: true)
        let twoMB = Data(repeating: 0x41, count: 2 * 1024 * 1024)
        let first = NetworkCaptureEntry(
            method: "GET",
            scheme: "https",
            host: "cdn.example.com",
            port: 443,
            path: "/asset-0.bin",
            statusCode: 200,
            responseBodyData: twoMB,
            totalResponseBytes: Int64(twoMB.count)
        )
        store.appendEntryImmediately(first)
        store.selectedEntryID = first.id

        for idx in 1...35 {
            store.appendEntryImmediately(NetworkCaptureEntry(
                method: "GET",
                scheme: "https",
                host: "cdn.example.com",
                port: 443,
                path: "/asset-\(idx).bin",
                statusCode: 200,
                responseBodyData: twoMB,
                totalResponseBytes: Int64(twoMB.count)
            ))
        }

        let totalStored = store.entries.reduce(0) { $0 + $1.requestBodyData.count + $1.responseBodyData.count }
        XCTAssertLessThanOrEqual(totalStored, NetworkCaptureStore.maxTotalPayloadBytes)
        // 当前选中项即使是最旧条目也不应被清空正文
        XCTAssertEqual(store.entries.first?.id, first.id)
        XCTAssertEqual(store.entries.first?.responseBodyData.count, twoMB.count)
        // 非选中较旧记录正文已被释放，但路径与状态码元数据完整保留
        XCTAssertTrue(store.entries[1].responseBodyData.isEmpty)
        XCTAssertTrue(store.entries[1].responseBodyTruncated)
        XCTAssertEqual(store.entries[1].statusCode, 200)
    }

    // MARK: - Full Real-World End-to-End Integration Test (Real OpenSSL CA + Real CONNECT TLS MITM + Mock + ipa.local + Expect 100-continue)

    func testEndToEndRealCAHTTPSMitmMockAndMagicDomainWithRealCurlClient() async throws {
        let fm = FileManager.default
        let tempCADir = fm.temporaryDirectory.appendingPathComponent("ipabuilder-e2e-ca-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempCADir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempCADir) }

        let ca = LocalDevCAManager(baseDirectory: tempCADir, inMemoryOnly: false)
        let rootCA = try await ca.ensureRootCA()
        XCTAssertFalse(rootCA.certDERData.isEmpty)

        // 1. 验证生成的 .cer 符合 iOS 13+ 根证书规范（CA:TRUE + SHA-256 + DER 有效）
        let certInspect = await ShellRunner.inspect(
            executable: "/usr/bin/openssl",
            arguments: ["x509", "-inform", "DER", "-in", rootCA.certPath, "-text", "-noout"],
            timeout: .seconds(10)
        )
        XCTAssertTrue(certInspect.succeeded, "OpenSSL 无法解析导出的 DER 根证书: \(certInspect.stderr)")
        XCTAssertTrue(certInspect.stdout.contains("CA:TRUE"), "根证书缺少 CA:TRUE 扩展")
        XCTAssertTrue(certInspect.stdout.lowercased().contains("sha256"), "根证书必须使用 SHA-256 签名")

        // 2. 启动真实代理并配置一条 HTTPS Mock 规则
        let proxy = NetworkProxyServer(caManager: ca)
        let mockRule = NetworkMockRule(
            name: "E2E 订单接口",
            isEnabled: true,
            hostPattern: "mock-e2e.ipabuilder.test",
            pathPattern: "/v1/orders*",
            method: "ALL",
            statusCode: 200,
            delayMs: 0,
            contentType: "application/json; charset=utf-8",
            responseBody: "{\"ok\":true,\"source\":\"e2e-mock\"}"
        )
        await proxy.updateConfiguration(decryptHTTPS: true, mockRules: [mockRule], userBypassDomains: [])

        final class CaptureCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [NetworkCaptureEntry] = []
            func append(_ e: NetworkCaptureEntry) {
                lock.lock()
                items.append(e)
                lock.unlock()
            }
            func snapshot() -> [NetworkCaptureEntry] {
                lock.lock()
                defer { lock.unlock() }
                return items
            }
        }
        let collector = CaptureCollector()
        await proxy.setCaptureHandler { entry in
            collector.append(entry)
        }

        let port = try await proxy.start(preferredPort: 18895)
        defer { Task { await proxy.stop() } }

        // 3. 验证通过代理访问魔法域名 http://ipa.local 与 /ca 下载证书
        let magicRes = await ShellRunner.inspect(
            executable: "/usr/bin/curl",
            arguments: ["--noproxy", "", "--proxy", "http://127.0.0.1:\(port)", "--max-time", "6", "-sS", "http://ipa.local/"],
            timeout: .seconds(10)
        )
        XCTAssertTrue(magicRes.succeeded, "代理拦截 http://ipa.local 失败: \(magicRes.stderr)")
        XCTAssertTrue(magicRes.stdout.contains("安装 IPA Builder 联调证书"), "http://ipa.local 未返回引导页: \(magicRes.stdout.prefix(200))")

        let caDownloadRes = await ShellRunner.inspect(
            executable: "/usr/bin/curl",
            arguments: ["--noproxy", "", "--proxy", "http://127.0.0.1:\(port)", "--max-time", "6", "-sS", "-D", "-", "-o", "/dev/null", "http://ipa.local/IPABuilder-DevCA.cer"],
            timeout: .seconds(10)
        )
        XCTAssertTrue(caDownloadRes.succeeded)
        let caHeadersLower = caDownloadRes.stdout.lowercased()
        XCTAssertTrue(caHeadersLower.contains("200 ok"), "证书下载状态码异常: \(caDownloadRes.stdout)")
        XCTAssertTrue(caHeadersLower.contains("content-type: application/x-x509-ca-cert"), "证书 MIME 类型异常: \(caDownloadRes.stdout)")
        XCTAssertFalse(caHeadersLower.contains("content-disposition: attachment"), "严禁返回 attachment，否则 iOS Safari 会存进文件 App 而非弹出描述文件安装弹窗")
        XCTAssertTrue(caHeadersLower.contains("cache-control: no-store"), "应禁用证书缓存以防重置根证书后命中旧证书")

        // 4. 真实 HTTPS CONNECT + 动态叶子证书 TLS MITM 握手 + Mock JSON 返回（带真实 CA 校验证书链！）
        let rootPEMPath = tempCADir.appendingPathComponent("rootCA.crt").path
        let httpsGetRes = await ShellRunner.inspect(
            executable: "/usr/bin/curl",
            arguments: [
                "--noproxy", "",
                "--proxy", "http://127.0.0.1:\(port)",
                "--cacert", rootPEMPath,
                "--max-time", "10",
                "-sS",
                "https://mock-e2e.ipabuilder.test/v1/orders?page=1"
            ],
            timeout: .seconds(15)
        )
        XCTAssertTrue(httpsGetRes.succeeded, "真实 HTTPS MITM 握手/请求失败: \(httpsGetRes.stderr)")
        XCTAssertEqual(httpsGetRes.stdout, "{\"ok\":true,\"source\":\"e2e-mock\"}", "HTTPS 解密返回正文不匹配: \(httpsGetRes.stdout)")

        // 5. 真实 HTTPS POST JSON + Expect: 100-continue 握手测试
        let httpsPostRes = await ShellRunner.inspect(
            executable: "/usr/bin/curl",
            arguments: [
                "--noproxy", "",
                "--proxy", "http://127.0.0.1:\(port)",
                "--cacert", rootPEMPath,
                "--max-time", "8",
                "-sS",
                "-X", "POST",
                "-H", "Content-Type: application/json",
                "-H", "Expect: 100-continue",
                "-d", "{\"sku\":\"pro\",\"qty\":2}",
                "https://mock-e2e.ipabuilder.test/v1/orders/create"
            ],
            timeout: .seconds(12)
        )
        XCTAssertTrue(httpsPostRes.succeeded, "HTTPS POST + Expect: 100-continue 失败: \(httpsPostRes.stderr)")
        XCTAssertEqual(httpsPostRes.stdout, "{\"ok\":true,\"source\":\"e2e-mock\"}")

        let captured = collector.snapshot()
        XCTAssertEqual(captured.count, 2, "应捕获 2 条真实 HTTPS 请求，实际 \(captured.count) 条")
        XCTAssertEqual(captured.first?.scheme, "https")
        XCTAssertEqual(captured.first?.host, "mock-e2e.ipabuilder.test")
        XCTAssertEqual(captured.first?.query, "page=1")
        XCTAssertEqual(captured.first?.kind, .mocked)
        let postCaptured = captured.last
        XCTAssertEqual(postCaptured?.method, "POST")
        XCTAssertEqual(String(data: postCaptured?.requestBodyData ?? Data(), encoding: .utf8), "{\"sku\":\"pro\",\"qty\":2}")

        // 6. 验证真实上游转发 + 302 重定向原样透传（不静默跟随吞掉 Location / Set-Cookie）
        let upstreamListener = try NWListener(using: .tcp, on: .any)
        let upstreamQueue = DispatchQueue(label: "com.ipabuilder.test.upstream")
        let upstreamPort: UInt16 = try await withCheckedThrowingContinuation { cont in
            upstreamListener.stateUpdateHandler = { state in
                if case .ready = state, let p = upstreamListener.port?.rawValue {
                    cont.resume(returning: p)
                }
            }
            upstreamListener.newConnectionHandler = { conn in
                conn.start(queue: upstreamQueue)
                conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { _, _, _, _ in
                    let resp = "HTTP/1.1 302 Found\r\nLocation: https://auth.example.com/sso\r\nSet-Cookie: sid=demo123; Path=/\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
                }
            }
            upstreamListener.start(queue: upstreamQueue)
        }
        defer { upstreamListener.cancel() }

        let redirectRes = await ShellRunner.inspect(
            executable: "/usr/bin/curl",
            arguments: [
                "--noproxy", "",
                "--proxy", "http://127.0.0.1:\(port)",
                "--max-time", "8",
                "-sS", "-i",
                "http://127.0.0.1:\(upstreamPort)/login"
            ],
            timeout: .seconds(12)
        )
        XCTAssertTrue(redirectRes.succeeded, "真实上游 302 代理转发失败: \(redirectRes.stderr)")
        XCTAssertTrue(redirectRes.stdout.contains("302"), "代理不应吞掉 302 状态码: \(redirectRes.stdout)")
        XCTAssertTrue(redirectRes.stdout.lowercased().contains("location: https://auth.example.com/sso"), "代理应原样保留 Location 响应头")

        // 7. 回归验证：未信任根证书的客户端发起 HTTPS（TLS 1.3 拒绝后主动断开），代理必须在 2 秒内立即记录 .tlsHandshakeFailure 绝不挂起泄漏端口
        let beforeUntrustedCount = collector.snapshot().count
        let untrustedRes = await ShellRunner.inspect(
            executable: "/usr/bin/curl",
            arguments: [
                "--noproxy", "",
                "--proxy", "http://127.0.0.1:\(port)",
                "--max-time", "5",
                "-sS",
                "https://untrusted-client.ipabuilder.test/ping"
            ],
            timeout: .seconds(8)
        )
        XCTAssertFalse(untrustedRes.succeeded, "未信任根证书的客户端应拒绝连接")
        // 给代理异步捕获回调留出短暂窗口（< 1.5s），确认不会挂起
        var sawTLSError = false
        for _ in 0..<25 {
            let items = collector.snapshot().dropFirst(beforeUntrustedCount)
            if items.contains(where: { $0.host == "untrusted-client.ipabuilder.test" && $0.kind.isTLSFailure }) {
                sawTLSError = true
                break
            }
            try? await Task.sleep(for: .milliseconds(80))
        }
        XCTAssertTrue(sawTLSError, "未信任证书断开后代理必须立即上报 .tlsHandshakeFailure，绝不可挂起导致界面 0 条")

        await proxy.stop()
    }

    // MARK: - Full Response Body Decoder Compatibility Tests

    func testDecodeBodyPayloadHandlesBOMJSONJSONPGB18030FormGzipSVGAndBinaryHex() throws {
        // 1. UTF-8 BOM + JSON URL without escaping slashes
        var bomJSON = Data([0xEF, 0xBB, 0xBF])
        bomJSON.append(Data("{\"url\":\"https://api.example.com/v1/item\",\"ok\":true}".utf8))
        let res1 = NetworkCaptureStore.decodeBodyPayload(data: bomJSON, contentType: "application/json")
        XCTAssertEqual(res1.kind, .json)
        XCTAssertTrue(res1.isSyntaxJSON)
        XCTAssertEqual(res1.encodingLabel, "UTF-8 (BOM)")
        XCTAssertTrue(res1.prettyText.contains("https://api.example.com/v1/item"))
        XCTAssertFalse(res1.prettyText.contains("\\/"))

        // 2. JSONP callback({...})
        let jsonp = Data("cb_123({\"code\":0,\"msg\":\"ok\"});".utf8)
        let res2 = NetworkCaptureStore.decodeBodyPayload(data: jsonp, contentType: "application/javascript")
        XCTAssertEqual(res2.kind, .jsonp)
        XCTAssertTrue(res2.isSyntaxJSON)
        XCTAssertTrue(res2.prettyText.contains("\"code\" : 0"))

        // 3. GB18030 / GBK Chinese payload (not valid UTF-8!)
        let gbEnc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let gbData = try XCTUnwrap("{\"title\":\"中文接口返回\"}".data(using: gbEnc))
        let res3 = NetworkCaptureStore.decodeBodyPayload(data: gbData, contentType: "text/plain; charset=gbk")
        XCTAssertEqual(res3.kind, .json)
        XCTAssertEqual(res3.encodingLabel, "GB18030")
        XCTAssertTrue(res3.prettyText.contains("中文接口返回"))

        // 4. Form URL-encoded body
        let form = Data("user=jett+dev&city=%E4%B8%8A%E6%B5%B7".utf8)
        let res4 = NetworkCaptureStore.decodeBodyPayload(data: form, contentType: "application/x-www-form-urlencoded")
        XCTAssertEqual(res4.kind, .formURLEncoded)
        XCTAssertTrue(res4.prettyText.contains("user = jett dev"))
        XCTAssertTrue(res4.prettyText.contains("city = 上海"))

        // 5. Image vs SVG XML
        let svg = Data("<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>".utf8)
        let res5 = NetworkCaptureStore.decodeBodyPayload(data: svg, contentType: "image/svg+xml")
        XCTAssertEqual(res5.kind, .xml)

        let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let res6 = NetworkCaptureStore.decodeBodyPayload(data: pngHeader, contentType: "image/png")
        XCTAssertEqual(res6.kind, .image)

        // 6. Binary Protobuf / octet-stream falls back to Hex Dump (never blank!)
        let proto = Data([0x08, 0x96, 0x01, 0x12, 0x05, 0x68, 0x65, 0x6C, 0x6C, 0x6F, 0x00, 0xFF])
        let res7 = NetworkCaptureStore.decodeBodyPayload(data: proto, contentType: "application/x-protobuf")
        XCTAssertEqual(res7.kind, .binary)
        let hex = NetworkCaptureStore.formatHexDump(res7.effectiveData)
        XCTAssertTrue(hex.contains("00000000"))
        XCTAssertTrue(hex.contains("08 96 01 12"))
        XCTAssertTrue(hex.contains("hello"))
    }

    @MainActor
    func testStandardReasonPhraseContentTypeFilterPauseModeAndJSONTreeParser() {
        XCTAssertEqual(NetworkProxyServer.standardHTTPReasonPhrase(for: 200), "OK")
        XCTAssertEqual(NetworkProxyServer.standardHTTPReasonPhrase(for: 204), "No Content")
        XCTAssertEqual(NetworkProxyServer.standardHTTPReasonPhrase(for: 302), "Found")
        XCTAssertEqual(NetworkProxyServer.standardHTTPReasonPhrase(for: 502), "Bad Gateway")

        let store = NetworkCaptureStore(inMemoryOnly: true)
        store.appendEntryImmediately(NetworkCaptureEntry(
            method: "GET", scheme: "https", host: "api.demo.com", port: 443, path: "/v1/list",
            statusCode: 200,
            responseHeaders: [("Content-Type", "application/json")],
            responseBodyData: Data("{\"items\":[{\"name\":\"pro\"}],\"total\":1}".utf8)
        ))
        store.appendEntryImmediately(NetworkCaptureEntry(
            method: "GET", scheme: "https", host: "cdn.demo.com", port: 443, path: "/hero.heif",
            statusCode: 200,
            responseHeaders: [("Content-Type", "image/heif")],
            responseBodyData: Data([0x00, 0x01, 0x02])
        ))

        store.contentTypeFilter = .json
        XCTAssertEqual(store.filteredEntries(projectDomains: []).count, 1)
        XCTAssertEqual(store.filteredEntries(projectDomains: []).first?.path, "/v1/list")

        store.contentTypeFilter = .image
        XCTAssertEqual(store.filteredEntries(projectDomains: []).count, 1)
        XCTAssertEqual(store.filteredEntries(projectDomains: []).first?.path, "/hero.heif")

        store.contentTypeFilter = .all
        store.isCapturePaused = true
        store.enqueueCapturedEntry(NetworkCaptureEntry(method: "GET", scheme: "https", host: "api.demo.com", port: 443, path: "/ignored", statusCode: 200))
        store.flushPendingBatch()
        XCTAssertEqual(store.entries.count, 2, "暂停模式下应忽略新抓包记录，不打断当前排查列表")

        let nodes = JSONTreeNode.parse(fromJSONText: "{\"items\":[{\"name\":\"pro\"}],\"total\":1}")
        XCTAssertEqual(nodes?.count, 2)
        let itemsNode = nodes?.first(where: { $0.key == "items" })
        XCTAssertEqual(itemsNode?.jsonPath, "$.items")
        XCTAssertEqual(itemsNode?.children.first?.children.first?.jsonPath, "$.items[0].name")
        XCTAssertEqual(itemsNode?.children.first?.children.first?.copyValue, "pro")
    }

    func testLocalDevCAIssuesPureInMemoryIdentityWithoutKeychainPrompts() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ipabuilder-ca-mem-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let ca = LocalDevCAManager(baseDirectory: tempDir, inMemoryOnly: false)
        let root = try await ca.ensureRootCA()
        XCTAssertFalse(root.certDERData.isEmpty)

        // 并发签发多个域名的纯内存 SecIdentity，验证零 Keychain 弹窗、零竞争且可被 sec_identity_create 直接消费
        let identityA = try await ca.identity(forHost: "api.example.com")
        let identityB = try await ca.identity(forHost: "cdn.example.com")
        let cachedA = try await ca.identity(forHost: "api.example.com")

        XCTAssertNotNil(sec_identity_create(identityA))
        XCTAssertNotNil(sec_identity_create(identityB))
        XCTAssertNotNil(sec_identity_create(cachedA))

        var certRef: SecCertificate?
        XCTAssertEqual(SecIdentityCopyCertificate(identityA, &certRef), errSecSuccess)
        if let certRef, let summary = SecCertificateCopySubjectSummary(certRef) as String? {
            XCTAssertEqual(summary, "api.example.com")
        } else {
            XCTFail("Expected certificate subject summary for api.example.com")
        }
    }

    func testSwiftCodableGeneratorHandlesNestedObjectsArraysSnakeCaseAndKeywords() {
        let json = """
        {
          "code": 0,
          "user_info": {
            "user_id": 10086,
            "default": true,
            "score": 98.5
          },
          "items": [
            {"id": 1, "name": "A"},
            {"id": 2, "name": "B", "extra_tag": "vip"}
          ]
        }
        """
        let code = SwiftCodableGenerator.generate(
            fromJSONText: json,
            options: SwiftCodableGenerator.Options(
                rootName: "OrderListResponse",
                allOptional: true,
                includeSendable: true,
                camelCaseProperties: true
            )
        )
        XCTAssertNotNil(code)
        XCTAssertTrue(code?.contains("struct OrderListResponse: Codable, Sendable") == true)
        XCTAssertTrue(code?.contains("let userInfo: UserInfo?") == true)
        XCTAssertTrue(code?.contains("case userInfo = \"user_info\"") == true)
        XCTAssertTrue(code?.contains("let `default`: Bool?") == true)
        XCTAssertTrue(code?.contains("let extraTag: String?") == true)
        XCTAssertEqual(SwiftCodableGenerator.suggestRootName(fromPath: "/api/v2/face_list.xhtml"), "FaceListResponse")
    }

    func testJWTDecoderCookieParserAndStructuredDiffEngine() {
        func b64URL(_ s: String) -> String {
            Data(s.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        let futureExp = Int(Date().timeIntervalSince1970) + 7200
        let jwt = "\(b64URL("{\"alg\":\"HS256\",\"typ\":\"JWT\"}")).\(b64URL("{\"sub\":\"u_42\",\"iss\":\"ipabuilder\",\"exp\":\(futureExp)}")).sig123456"
        let entry = NetworkCaptureEntry(
            method: "GET",
            scheme: "https",
            host: "api.example.com",
            port: 443,
            path: "/me",
            requestHeaders: [
                ("Authorization", "Bearer \(jwt)"),
                ("Cookie", "sid=abcdef1234567890; theme=dark")
            ],
            responseHeaders: [
                ("Set-Cookie", "refresh=secret987654321; Path=/; HttpOnly; Secure")
            ]
        )
        let tokens = JWTDecoder.extractTokens(from: entry)
        XCTAssertEqual(tokens.count, 1)
        XCTAssertEqual(tokens.first?.algorithm, "HS256")
        XCTAssertEqual(tokens.first?.subject, "u_42")
        XCTAssertFalse(tokens.first?.isExpired ?? true)

        let reqCookies = NetworkCookieParser.parseRequestCookies(headers: entry.requestHeaders, maskSensitive: true)
        XCTAssertEqual(reqCookies.count, 2)
        XCTAssertEqual(reqCookies.first?.name, "sid")
        XCTAssertTrue(reqCookies.first?.value.contains("••••") == true)

        let setCookies = NetworkCookieParser.parseResponseSetCookies(headers: entry.responseHeaders, maskSensitive: false)
        XCTAssertEqual(setCookies.count, 1)
        XCTAssertEqual(setCookies.first?.name, "refresh")
        XCTAssertTrue(setCookies.first?.attributes.contains("HttpOnly") == true)

        let diff = StructuredDiffEngine.diff(
            baseline: "{\n  \"code\": 0,\n  \"name\": \"old\"\n}",
            target: "{\n  \"code\": 0,\n  \"name\": \"new\",\n  \"extra\": true\n}"
        )
        XCTAssertTrue(diff.hasDifferences)
        XCTAssertEqual(diff.removedCount, 1)
        XCTAssertEqual(diff.addedCount, 2)
    }

    @MainActor
    func testMapRemoteThrottlingSystemProxyParserHARRoundtripAndQuerySyntax() {
        // 1. Map Remote matching & rewriting
        let mapRule = NetworkMapRemoteRule(
            name: "切本地服务",
            sourceHostPattern: "*.prod.example.com",
            sourcePathPattern: "/api/*",
            targetScheme: "http",
            targetHost: "127.0.0.1",
            targetPort: 8080,
            targetPathPrefix: "/dev"
        )
        XCTAssertTrue(mapRule.matches(method: "POST", host: "api.prod.example.com", path: "/api/v2/orders"))
        XCTAssertFalse(mapRule.matches(method: "GET", host: "other.com", path: "/api/v2/orders"))
        let rewritten = mapRule.rewriteURL(path: "/api/v2/orders", query: "page=1")
        XCTAssertEqual(rewritten?.urlString, "http://127.0.0.1:8080/dev/api/v2/orders?page=1")
        XCTAssertEqual(rewritten?.hostHeader, "127.0.0.1:8080")

        // 2. Throttling delay bounds
        XCTAssertEqual(NetworkThrottlingProfile.disabled.simulatedDelayMs(forPayloadBytes: 1_000_000), 0)
        XCTAssertGreaterThanOrEqual(NetworkThrottlingProfile.slow3G.simulatedDelayMs(forPayloadBytes: 102_400), 1300)
        XCTAssertLessThanOrEqual(NetworkThrottlingProfile.edge2G.simulatedDelayMs(forPayloadBytes: 50_000_000), 12_000)

        // 3. SystemProxyManager parsers
        let services = SystemProxyManager.parseNetworkServicesOutput("""
        An asterisk (*) denotes that a network service is disabled.
        Wi-Fi
        *Thunderbolt Bridge
        USB 10/100/1000 LAN
        """)
        XCTAssertEqual(services, ["Wi-Fi", "USB 10/100/1000 LAN"])
        let parsedProxy = SystemProxyManager.parseProxyStateOutput("""
        Enabled: Yes
        Server: 127.0.0.1
        Port: 8888
        """)
        XCTAssertEqual(parsedProxy, SystemProxyManager.ProxyEndpointState(enabled: true, server: "127.0.0.1", port: 8888))

        // 4. Advanced query syntax, sorting, muting, starring & HAR roundtrip
        let store = NetworkCaptureStore(inMemoryOnly: true)
        let e1 = NetworkCaptureEntry(method: "GET", scheme: "https", host: "api.app.com", port: 443, path: "/v1/feed", statusCode: 200, durationMs: 120, responseBodyData: Data("{\"ok\":true}".utf8), totalResponseBytes: 11)
        let e2 = NetworkCaptureEntry(method: "POST", scheme: "https", host: "api.app.com", port: 443, path: "/v1/order", statusCode: 500, durationMs: 1450, responseBodyData: Data("{\"err\":1}".utf8), totalResponseBytes: 9)
        let e3 = NetworkCaptureEntry(method: "GET", scheme: "https", host: "ads.tracker.com", port: 443, path: "/ping", statusCode: 200, durationMs: 30, totalResponseBytes: 2)
        store.appendEntryImmediately(e1)
        store.appendEntryImmediately(e2)
        store.appendEntryImmediately(e3)

        // Mute ads.tracker.com
        XCTAssertEqual(store.filteredEntries(projectDomains: [], mutedDomains: ["ads.tracker.com"]).count, 2)

        // Query syntax: status:5xx method:post -tracker
        store.searchQuery = "status:5xx method:post -tracker"
        let syntaxHits = store.filteredEntries(projectDomains: [])
        XCTAssertEqual(syntaxHits.count, 1)
        XCTAssertEqual(syntaxHits.first?.id, e2.id)

        // Sort by duration descending
        store.searchQuery = ""
        store.toggleSort(column: .duration)
        let sorted = store.filteredEntries(projectDomains: [])
        XCTAssertEqual(sorted.first?.id, e2.id)
        XCTAssertEqual(sorted.last?.id, e3.id)

        // Star + clear keeping starred
        store.toggleStar(id: e1.id)
        store.clearEntries(keepStarred: true)
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertEqual(store.entries.first?.id, e1.id)

        // HAR export & import roundtrip
        guard let harData = NetworkCaptureStore.exportRedactedHAR(entries: [e1, e2]) else {
            return XCTFail("Expected HAR export data")
        }
        let importedStore = NetworkCaptureStore(inMemoryOnly: true)
        let importedCount = importedStore.appendHAR(NetworkCaptureStore.decodeHAR(harData))
        XCTAssertEqual(importedCount, 2)
        XCTAssertEqual(importedStore.entries.count, 2)
        XCTAssertEqual(importedStore.entries.first?.path, "/v1/feed")
    }

    func testAllModelTargetsAndDualFileObjC() {
        let sampleJSON = """
        {
          "code": 0,
          "user_profile": {
            "user_id": 1024,
            "is_vip": true,
            "class": "gold",
            "balance": 99.5
          },
          "items": [
            { "item_id": 1, "title": "First", "price": 10 },
            { "item_id": 2, "title": "Second", "price": 12.5, "extra_tag": "hot" }
          ]
        }
        """

        // 覆盖全部生成目标与默认框架，确认全部能生成有效代码且合并数组元素字段
        for lang in ModelTargetLanguage.allCases {
            var opts = JSONModelGenerator.Options()
            opts.language = lang
            opts.framework = lang.defaultFramework
            opts.rootName = "OrderDetailResponse"
            opts.classPrefix = lang == .objectiveC ? "CF" : ""
            opts.allOptional = true
            opts.camelCaseProperties = true

            guard let output = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: opts) else {
                XCTFail("Expected generated output for language \(lang.displayName)")
                continue
            }
            XCTAssertGreaterThanOrEqual(output.entityCount, 3, "Language \(lang.displayName) should emit root + nested entities")
            XCTAssertFalse(output.primaryCode.isEmpty)

            if lang == .objectiveC {
                XCTAssertEqual(output.files.count, 2, "Objective-C must emit both .h and .m files")
                XCTAssertEqual(output.files[0].fileName, "CFOrderDetailResponse.h")
                XCTAssertEqual(output.files[1].fileName, "CFOrderDetailResponse.m")
                XCTAssertTrue(output.files[0].content.contains("@interface CFOrderDetailResponse : NSObject"))
                XCTAssertTrue(output.files[1].content.contains("modelContainerPropertyGenericClass"))
                XCTAssertTrue(output.files[1].content.contains("modelCustomPropertyMapper"))
            }
        }

        // 专项校验数组多元素合并（price 整数+浮点自动提升为 Double，仅部分元素存在的 extra_tag 自动标记可选）
        var swiftNonOpt = JSONModelGenerator.Options(
            language: .swift,
            framework: .swiftCodableStruct,
            rootName: "OrderDetailResponse",
            allOptional: false,
            camelCaseProperties: true
        )
        let swiftOut = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: swiftNonOpt)
        XCTAssertTrue(swiftOut?.primaryCode.contains("let price: Double") == true)
        XCTAssertTrue(swiftOut?.primaryCode.contains("let extraTag: String?") == true)
        XCTAssertTrue(swiftOut?.primaryCode.contains("let `class`: String") == true)

        // Kotlin kotlinx.serialization / Java Lombok / Go / TS / JS / Dart / Python / Rust 关键语法断言
        swiftNonOpt.language = .kotlin
        swiftNonOpt.framework = .kotlinSerialization
        let ktOut = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: swiftNonOpt)
        XCTAssertTrue(ktOut?.primaryCode.contains("@Serializable") == true)
        XCTAssertTrue(ktOut?.primaryCode.contains("@SerialName(\"user_profile\")") == true)

        swiftNonOpt.language = .java
        swiftNonOpt.framework = .javaLombokGson
        let javaOut = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: swiftNonOpt)
        XCTAssertTrue(javaOut?.primaryCode.contains("@Data") == true)
        XCTAssertTrue(javaOut?.primaryCode.contains("@SerializedName(\"user_id\")") == true)

        swiftNonOpt.language = .go
        swiftNonOpt.framework = .goStandardJson
        let goOut = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: swiftNonOpt)
        XCTAssertTrue(goOut?.primaryCode.contains("UserID int64 `json:\"user_id\"`") == true)

        swiftNonOpt.language = .typeScript
        swiftNonOpt.framework = .tsInterface
        let tsOut = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: swiftNonOpt)
        XCTAssertTrue(tsOut?.primaryCode.contains("export interface OrderDetailResponse") == true)

        swiftNonOpt.language = .javaScript
        swiftNonOpt.framework = .jsES6Class
        let jsOut = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: swiftNonOpt)
        XCTAssertTrue(jsOut?.primaryCode.contains("export class OrderDetailResponse") == true)
        XCTAssertTrue(jsOut?.primaryCode.contains("static fromJSON") == true)

        swiftNonOpt.language = .dart
        swiftNonOpt.framework = .dartManualFromJson
        let dartOut = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: swiftNonOpt)
        XCTAssertTrue(dartOut?.primaryCode.contains("factory OrderDetailResponse.fromJson") == true)

        swiftNonOpt.language = .python
        swiftNonOpt.framework = .pythonPydanticV2
        let pyOut = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: swiftNonOpt)
        XCTAssertTrue(pyOut?.primaryCode.contains("class OrderDetailResponse(BaseModel):") == true)

        swiftNonOpt.language = .rust
        swiftNonOpt.framework = .rustSerde
        let rsOut = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: swiftNonOpt)
        XCTAssertTrue(rsOut?.primaryCode.contains("#[derive(Debug, Clone, Serialize, Deserialize)]") == true)

        // 兼容真实接口响应中的 UTF-8 BOM 与 JSONP 回调壳
        let bomAndJSONP = "\u{FEFF}  jsonpCallback({\"ok\": true, \"count\": 3});  "
        let jsonpOut = JSONModelGenerator.generate(fromJSONText: bomAndJSONP, options: JSONModelGenerator.Options(language: .swift, rootName: "PingResponse"))
        XCTAssertNotNil(jsonpOut)
        XCTAssertTrue(jsonpOut?.primaryCode.contains("struct PingResponse") == true)

        // 全量遍历全部生成目标和框架，确认零空输出且关键语法正确
        XCTAssertEqual(ModelTargetLanguage.allCases.count, 20)
        XCTAssertEqual(ModelTargetLanguage.totalFrameworkCount, 45)
        for lang in ModelTargetLanguage.allCases {
            for fw in lang.availableFrameworks {
                var o = JSONModelGenerator.Options(
                    language: lang,
                    framework: fw,
                    rootName: "OrderDetailResponse",
                    allOptional: false,
                    camelCaseProperties: true
                )
                let generated = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: o)
                XCTAssertNotNil(generated, "Failed for \(lang.displayName) / \(fw.rawValue)")
                XCTAssertFalse(generated?.primaryCode.isEmpty ?? true, "Empty code for \(lang.displayName) / \(fw.rawValue)")
                if fw.supportsSwiftClassToggle {
                    o.swiftUseClass = true
                    let classVer = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: o)
                    XCTAssertTrue(classVer?.primaryCode.contains("class OrderDetailResponse") == true, "Expected class for \(fw.rawValue)")
                }
            }
        }

        // 专项校验对标 JSONConverter 及扩展生态的核心框架语法
        let handyOut = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: JSONModelGenerator.Options(language: .swift, framework: .swiftHandyJSON, rootName: "OrderDetailResponse"))
        XCTAssertTrue(handyOut?.primaryCode.contains("import HandyJSON") == true)
        XCTAssertTrue(handyOut?.primaryCode.contains("mapper <<< self.userProfile <-- \"user_profile\"") == true)

        let kakaOut = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: JSONModelGenerator.Options(language: .swift, framework: .swiftKakaJSON, rootName: "OrderDetailResponse"))
        XCTAssertTrue(kakaOut?.primaryCode.contains("Convertible") == true)
        XCTAssertTrue(kakaOut?.primaryCode.contains("kj_modelKey") == true)

        let omOut = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: JSONModelGenerator.Options(language: .swift, framework: .swiftObjectMapper, rootName: "OrderDetailResponse"))
        XCTAssertTrue(omOut?.primaryCode.contains("Mappable") == true)
        XCTAssertTrue(omOut?.primaryCode.contains("userProfile <- map[\"user_profile\"]") == true)

        let sjOut = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: JSONModelGenerator.Options(language: .swift, framework: .swiftSwiftyJSON, rootName: "OrderDetailResponse"))
        XCTAssertTrue(sjOut?.primaryCode.contains("import SwiftyJSON") == true)
        XCTAssertTrue(sjOut?.primaryCode.contains("init(json: JSON)") == true)

        let jmOut = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: JSONModelGenerator.Options(language: .objectiveC, framework: .objcJSONModel, rootName: "OrderDetailResponse"))
        XCTAssertEqual(jmOut?.files.count, 2)
        XCTAssertTrue(jmOut?.files[0].content.contains("@interface OrderDetailResponse : JSONModel") == true)
        XCTAssertTrue(jmOut?.files[1].content.contains("JSONKeyMapper") == true)

        let freezedOut = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: JSONModelGenerator.Options(language: .dart, framework: .dartFreezed, rootName: "OrderDetailResponse"))
        XCTAssertTrue(freezedOut?.primaryCode.contains("@freezed") == true)
        XCTAssertTrue(freezedOut?.primaryCode.contains(".freezed.dart") == true)

        let arkOut = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: JSONModelGenerator.Options(language: .arkTS, framework: .arkTSObservedClass, rootName: "OrderDetailResponse"))
        XCTAssertTrue(arkOut?.primaryCode.contains("@Observed") == true)
        XCTAssertTrue(arkOut?.files.first?.fileName == "OrderDetailResponse.ets")

        let zodOut = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: JSONModelGenerator.Options(language: .typeScript, framework: .tsZodSchema, rootName: "OrderDetailResponse"))
        XCTAssertTrue(zodOut?.primaryCode.contains("z.object") == true)
        XCTAssertTrue(zodOut?.primaryCode.contains("z.infer") == true)

        let fjOut = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: JSONModelGenerator.Options(language: .java, framework: .javaFastJSON2, rootName: "OrderDetailResponse"))
        XCTAssertTrue(fjOut?.primaryCode.contains("@JSONField(name = \"user_profile\")") == true)

        let recOut = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: JSONModelGenerator.Options(language: .java, framework: .javaRecordJackson, rootName: "OrderDetailResponse"))
        XCTAssertTrue(recOut?.primaryCode.contains("public record OrderDetailResponse") == true)

        let csOut = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: JSONModelGenerator.Options(language: .csharp, framework: .csharpSystemTextJson, rootName: "OrderDetailResponse"))
        XCTAssertTrue(csOut?.primaryCode.contains("[JsonPropertyName(\"user_profile\")]") == true)

        let cppOut = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: JSONModelGenerator.Options(language: .cpp, framework: .cppNlohmannJson, rootName: "OrderDetailResponse"))
        XCTAssertTrue(cppOut?.primaryCode.contains("inline void from_json") == true)

        let phpOut = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: JSONModelGenerator.Options(language: .php, framework: .phpReadonlyClass, rootName: "OrderDetailResponse"))
        XCTAssertTrue(phpOut?.primaryCode.contains("final readonly class OrderDetailResponse") == true)

        let rbOut = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: JSONModelGenerator.Options(language: .ruby, framework: .rubyClass, rootName: "OrderDetailResponse"))
        XCTAssertTrue(rbOut?.primaryCode.contains("def self.from_hash(data)") == true)

        let protoOut = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: JSONModelGenerator.Options(language: .protobuf, framework: .protobufV3, rootName: "OrderDetailResponse"))
        XCTAssertTrue(protoOut?.primaryCode.contains("syntax = \"proto3\";") == true)
        XCTAssertTrue(protoOut?.primaryCode.contains("message OrderDetailResponse") == true)

        let schemaOut = JSONModelGenerator.generate(fromJSONText: sampleJSON, options: JSONModelGenerator.Options(language: .jsonSchema, framework: .jsonSchemaDraft2020, rootName: "OrderDetailResponse"))
        XCTAssertNotNil(schemaOut)
        if let schemaText = schemaOut?.primaryCode, let schemaData = schemaText.data(using: .utf8) {
            let parsed = try? JSONSerialization.jsonObject(with: schemaData) as? [String: Any]
            XCTAssertEqual(parsed?["title"] as? String, "OrderDetailResponse")
            XCTAssertEqual(parsed?["type"] as? String, "object")
        } else {
            XCTFail("Generated JSON Schema must be valid JSON")
        }
    }
}

extension NetworkDebuggerTests {
    func testChunkReaderKeepsNextRequestAfterFragmentedTrailer() {
        var parser = NetworkProxyServer.ChunkReader()
        var data = Data()
        for byte in Data("3;foo=1\r\nabc\r\n0\r\nDigest: test\r\n\r".utf8) {
            data.append(byte)
            XCTAssertEqual(parser.consume(data), .pending)
        }
        data.append(Data("\nGET /next HTTP/1.1\r\n\r\n".utf8))
        XCTAssertEqual(parser.consume(data), .complete)
        XCTAssertEqual(parser.decoded, Data("abc".utf8))
        XCTAssertEqual(NetworkProxyServer.parseHTTPRequestHead(Data(data[parser.cursor...]))?.target, "/next")
        for raw in ["7fffffffffffffff\r\n", "1\r\naXX0\r\n\r\n", "0\r\n", "z\r\n"] {
            XCTAssertFalse(NetworkProxyServer.decodeChunkedBody(Data(raw.utf8)).complete)
        }
    }

    @MainActor
    func testProxyRoutingAndFailureAggregation() {
        let capture = AppStore(inMemoryOnly: true).networkCapture
        capture.availableInterfaces = NetworkProxyServer.rankLANInterfaces([("utun8", "198.18.0.1"), ("en0", "192.168.2.3")])
        XCTAssertEqual(capture.phoneSetupURL, "http://192.168.2.3:8888/setup")
        XCTAssertEqual(capture.localSetupURLString, "http://127.0.0.1:8888/setup")
        XCTAssertTrue(SystemProxyManager.conflictNotice(pac: true, interfaces: []).contains("PAC"))
        XCTAssertTrue(SystemProxyManager.conflictNotice(pac: false, interfaces: ["utun1"]).contains("VPN"))
        XCTAssertTrue(SystemProxyManager.conflictNotice(pac: false, interfaces: ["en0"]).isEmpty)
        for _ in 0..<4 {
            capture.appendEntryImmediately(NetworkCaptureEntry(method: "CONNECT", scheme: "https", host: "test.example.org", port: 443, path: "/", kind: .tlsHandshakeFailure))
        }
        XCTAssertEqual(capture.frequentTLSFailure(excluding: [])?.count, 4)
        XCTAssertNil(capture.frequentTLSFailure(excluding: ["test.example.org"]))
    }
}

extension NetworkDebuggerTests {
    func testFormPreviewKeepsRepeatedKeysAndHidesCredentials() {
        let pairs = FormPreview.rows(data: Data("a=x+y&a=%2B&token=private&empty=".utf8),
                                     contentType: "application/x-www-form-urlencoded; charset=UTF-8", masked: true)
        XCTAssertEqual(pairs.map { $0.1 }, ["x y", "+", "••••", ""])
        let body = "--abc\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.dat\"\r\n\r\nxyz\r\n--abc--\r\n"
        let file = FormPreview.rows(data: Data(body.utf8), contentType: "multipart/form-data; boundary=\"abc\"", masked: true)
        XCTAssertEqual(file.first?.1, "文件 · a.dat · 3 B")
    }

    func testNestedReuseAndSplitExportForEveryLanguage() throws {
        let sample = #"{"a":{"class":1},"b":{"class":2},"c":{"class":"3"},"1":true,"a-b":0,"a b":1,"中文":"字","a\"b":2,"self":3,"type":4}"#
        for language in ModelTargetLanguage.allCases {
            var options = JSONModelGenerator.Options(language: language)
            XCTAssertEqual(JSONModelGenerator.generate(fromJSONText: sample, options: options)?.entityCount, 4)
            options.reuseNestedTypes = true
            options.splitByType = true
            let output = try XCTUnwrap(JSONModelGenerator.generate(fromJSONText: sample, options: options))
            XCTAssertEqual(output.entityCount, 3, language.rawValue)
            XCTAssertGreaterThanOrEqual(output.files.count, 3)
            XCTAssertEqual(Set(output.files.map { $0.fileName.lowercased() }).count, output.files.count)
            let code = output.files.map(\.content).joined()
            XCTAssertFalse(code.contains("a\"b"), language.rawValue)
            XCTAssertTrue(code.contains("中文"), language.rawValue)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let result = try JSONModelGenerator.export(output, to: folder)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: result.path).count, output.files.count)
            XCTAssertThrowsError(try JSONModelGenerator.export(output, to: folder))
        }
    }
}

extension NetworkDebuggerTests {
    /// 上游等待客户端看到第一条事件才允许结束响应，防止整包下载也通过测试。
    func testStreamingRelayFlushesFirstEventAndBoundsCapture() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appendingPathComponent("events")
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let origin = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "test.local.events")
        let size = NetworkProxyServer.maxCaptureBodyBytes + 4096
        let first = Data("data: ready\n\n".utf8)
        let gate = DispatchSemaphore(value: 0)
        origin.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { _, _, _, _ in
                var head = Data("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: \(size + first.count)\r\nConnection: close\r\n\r\n".utf8)
                head.append(first)
                connection.send(content: head, completion: .contentProcessed { _ in
                    DispatchQueue.global().async {
                        _ = gate.wait(timeout: .now() + 6)
                        connection.send(content: Data(repeating: 65, count: size), completion: .contentProcessed { _ in connection.cancel() })
                    }
                })
            }
        }
        origin.start(queue: queue)
        defer { origin.cancel() }
        for _ in 0..<100 where (origin.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
        let port = try XCTUnwrap(origin.port)
        XCTAssertGreaterThan(port.rawValue, 0)
        let proxy = NetworkProxyServer(caManager: LocalDevCAManager(inMemoryOnly: true))
        let captured = expectation(description: "仅保留上限以内的预览")
        await proxy.setCaptureHandler { entry in
            XCTAssertEqual(entry.totalResponseBytes, Int64(size + first.count))
            XCTAssertEqual(entry.responseBodyData.count, NetworkProxyServer.maxCaptureBodyBytes)
            XCTAssertTrue(entry.responseBodyTruncated)
            captured.fulfill()
        }
        let local = try await proxy.start(preferredPort: 18951)
        defer { Task { await proxy.stop() } }
        async let client = ShellRunner.inspect(executable: "/usr/bin/curl", arguments: [
            "--silent", "--no-buffer", "--noproxy", "", "--proxy", "http://127.0.0.1:\(local)",
            "--output", output.path, "http://127.0.0.1:\(port.rawValue)/events"
        ], timeout: .seconds(15))
        for _ in 0..<120 {
            if (try? Data(contentsOf: output)) == first { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(try? Data(contentsOf: output), first)
        gate.signal()
        let result = await client
        XCTAssertTrue(result.succeeded, result.stderr)
        await fulfillment(of: [captured], timeout: 3)
        let bytes = try Data(contentsOf: output)
        XCTAssertEqual(bytes.count, size + first.count)
        XCTAssertEqual(bytes.last, 65)
    }
}

extension NetworkDebuggerTests {
    func testWebSocketPreviewLimitsAndMaskedFrames() {
        let masked = Data([0x81, 0x82, 1, 2, 3, 4, 73, 107])
        XCTAssertEqual(WebSocketPreview.frames(masked, upstream: true).first?.text, "Hi")
        XCTAssertTrue(WebSocketPreview.frames(masked.dropLast(), upstream: true).isEmpty)
        let compressed = Data([0xc1, 1, 42])
        XCTAssertNil(WebSocketPreview.frames(compressed, upstream: false).first?.text)
        let invalid = Data([0x82, 127] + Array(repeating: 255, count: 8))
        XCTAssertTrue(WebSocketPreview.frames(invalid, upstream: false).isEmpty)
        XCTAssertEqual(WebSocketPreview.frames(Data(Array(repeating: [0x89, 0], count: 40).flatMap { $0 }), upstream: false).count, 32)
    }
}

extension NetworkDebuggerTests {
    @MainActor
    func testSheetInputDoesNotReusePreviousCrashLog() throws {
        let store = AppStore(inMemoryOnly: true)
        store.openCrashSymbolicator(preferredDSYMPath: "test.dSYM", rawCrashText: "simulated")
        let first = try XCTUnwrap(store.crashInput)
        store.openCrashSymbolicator()
        let second = try XCTUnwrap(store.crashInput)
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertNil(second.rawText)
        XCTAssertNil(second.dsymPath)
    }

    func testRestoreProxyPreservesDisabledAddress() {
        let item = SystemProxyManager.ServiceProxyBackup(serviceName: "Wi-Fi",
            webProxy: .init(enabled: false, server: "proxy.example.org", port: 3128),
            secureWebProxy: .init(enabled: true, server: "secure.example.org", port: 8888))
        let commands = SystemProxyManager.restoreCommands(for: .init(services: [item]))
        XCTAssertEqual(commands.first, ["-setwebproxy", "Wi-Fi", "proxy.example.org", "3128"])
        XCTAssertEqual(commands[1].last, "off")
        XCTAssertEqual(commands.last?.last, "on")
    }
}

extension NetworkDebuggerTests {
    func testIdleAndPartialReadsAreNotCertificateFailures() {
        XCTAssertNil(NetworkProxyServer.firstRequestFailure(error: nil, receivedBytes: false))
        XCTAssertNil(NetworkProxyServer.firstRequestFailure(error: .posix(.ECONNRESET), receivedBytes: false))
        XCTAssertEqual(NetworkProxyServer.firstRequestFailure(error: nil, receivedBytes: true), .incompleteRequest)
        XCTAssertEqual(NetworkProxyServer.firstRequestFailure(error: .tls(errSSLPeerUnknownCA), receivedBytes: false), .tlsCertificateRejected)
    }

    @MainActor
    func testHandshakeWindowIsScopedToSourceAndReason() {
        let store = NetworkCaptureStore(inMemoryOnly: true)
        let now = Date()
        func emit(_ client: String, _ kind: NetworkTrafficKind) {
            store.appendEntryImmediately(NetworkCaptureEntry(timestamp: now, method: "HTTPS", scheme: "https",
                host: "sample.example.org", port: 443, path: "/", kind: kind, clientIP: client))
        }
        emit("one", .tlsTimeout)
        emit("one", .tlsCertificateRejected)
        emit("one", .tlsCertificateRejected)
        emit("two", .tlsCertificateRejected)
        XCTAssertNil(store.frequentTLSFailure(excluding: [], now: now))
        emit("one", .tlsCertificateRejected)
        emit("two", .httpsDecrypted)
        XCTAssertEqual(store.frequentTLSFailure(excluding: [], now: now)?.count, 3)
        XCTAssertNil(store.frequentTLSFailure(excluding: [], now: now.addingTimeInterval(61)))
        emit("one", .httpsDecrypted)
        XCTAssertNil(store.frequentTLSFailure(excluding: [], now: now))
    }

    @MainActor
    func testSharedPayloadsDoNotExposeQueryOrBody() throws {
        let marker = "sample-private-field"
        let data = Data(marker.utf8)
        let item = NetworkCaptureEntry(method: "POST", scheme: "https", host: "example.org", port: 443,
            path: "/users/" + marker, query: "key=" + marker, requestHeaders: [("X-Custom", marker)],
            requestBodyData: data, responseBodyData: data, errorMessage: marker)
        let har = try XCTUnwrap(NetworkCaptureStore.exportRedactedHAR(entries: [item]))
        for text in [String(decoding: har, as: UTF8.self), NetworkCaptureStore.generateCurl(for: item, maskSensitive: true),
                     NetworkCaptureStore.generateQABugMarkdown(for: item, appName: "", deviceName: "")] {
            XCTAssertFalse(text.contains(marker))
        }
    }
}

extension NetworkDebuggerTests {
    /// 使用回环端点验证完整上行字节，避免只断言预览长度。
    func testUploadExceedingOldLimitReachesOrigin() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let payload = Data(repeating: 65, count: 8 * 1024 * 1024 + 1)
        try payload.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "test.upload.loopback")
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            Task {
                defer { connection.cancel() }
                var input = Data()
                var start: Int?
                while input.count < payload.count + (start ?? 65536) {
                    let part: Data? = await withCheckedContinuation { continuation in
                        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { bytes, _, _, _ in
                            continuation.resume(returning: bytes)
                        }
                    }
                    guard let part, !part.isEmpty else { return }
                    input.append(part)
                    if start == nil, let head = NetworkProxyServer.parseHTTPRequestHead(input) {
                        start = head.bodyStartIndex
                    }
                }
                guard let start else { return }
                XCTAssertEqual(input.dropFirst(start), payload)
                let reply = Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nOK".utf8)
                await withCheckedContinuation { continuation in
                    connection.send(content: reply, completion: .contentProcessed { _ in continuation.resume() })
                }
            }
        }
        listener.start(queue: queue)
        defer { listener.cancel() }
        for _ in 0..<100 where (listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
        let port = try XCTUnwrap(listener.port)
        let proxy = NetworkProxyServer(caManager: LocalDevCAManager(inMemoryOnly: true))
        let captured = expectation(description: "预览受限")
        await proxy.setCaptureHandler { item in
            XCTAssertTrue(item.requestBodyTruncated)
            XCTAssertEqual(item.requestBodyData.count, NetworkProxyServer.maxCaptureBodyBytes)
            captured.fulfill()
        }
        let local = try await proxy.start(preferredPort: 18959)
        defer { Task { await proxy.stop() } }
        let result = await ShellRunner.inspect(executable: "/usr/bin/curl", arguments: [
            "--fail", "--silent", "--show-error", "--max-time", "12", "--noproxy", "",
            "--proxy", "http://127.0.0.1:\(local)", "--upload-file", file.path,
            "http://127.0.0.1:\(port.rawValue)/upload"
        ], timeout: .seconds(15))
        XCTAssertTrue(result.succeeded, result.stderr)
        XCTAssertEqual(result.stdout, "OK")
        await fulfillment(of: [captured], timeout: 3)
    }

    func testContractDraftsAndScalaMappings() throws {
        let text = #"{"user_name":"sample","meta":{"id":1}}"#
        for language in [ModelTargetLanguage.scala, .graphQL, .openAPI] {
            for style in language.availableFrameworks {
                let opts = JSONModelGenerator.Options(language: language, framework: style, rootName: "Account")
                let code = try XCTUnwrap(JSONModelGenerator.generate(fromJSONText: text, options: opts)?.primaryCode)
                XCTAssertTrue(code.contains("user_name"))
                if language == .openAPI {
                    XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(code.utf8)))
                    XCTAssertTrue(code.contains("#/components/schemas/"))
                } else if language == .graphQL {
                    XCTAssertTrue(code.contains(style == .graphInput ? "input AccountInput" : "type Account"))
                } else {
                    XCTAssertTrue(code.contains("case class Account"))
                }
            }
        }
    }
}

extension NetworkDebuggerTests {
    func testSelectiveHTTPSUsesExactHostAndRespectsBypass() {
        let hosts: Set<String> = ["api.example.org", "api.apple.com"]
        func bypass(_ host: String, _ exclusions: [String] = []) -> Bool {
            NetworkProxyServer.shouldBypassDecryption(host: host, decryptHTTPS: true,
                userBypassDomains: exclusions, decryptionHosts: hosts)
        }
        XCTAssertFalse(bypass("API.EXAMPLE.ORG"))
        XCTAssertTrue(bypass("api.example.org.invalid"))
        XCTAssertTrue(bypass("api.apple.com"))
        XCTAssertTrue(bypass("api.example.org", ["api.example.org"]))
    }
}

extension NetworkDebuggerTests {
    func testFieldOverridesKeepOriginalCodingKeysAndDropUnusedTypes() throws {
        let sample = #"{"user_id":8,"details":{"value":1},"name":"Example"}"#
        let key = ModelFieldKey(entity: "Sample", rawKey: "user_id")
        let nested = ModelFieldKey(entity: "Sample", rawKey: "details")
        var options = JSONModelGenerator.Options(rootName: "Sample")
        options.edits[key] = ModelFieldEdit(name: "accountCode", scalar: .string, nullable: false)
        options.edits[nested] = ModelFieldEdit(ignored: true)
        let output = try XCTUnwrap(JSONModelGenerator.generate(fromJSONText: sample, options: options))
        XCTAssertTrue(output.primaryCode.contains("accountCode: String"))
        XCTAssertFalse(output.primaryCode.contains("accountCode: String?"))
        XCTAssertTrue(output.primaryCode.contains("accountCode = \"user_id\""))
        XCTAssertEqual(output.entityCount, 1)
        XCTAssertTrue(output.fields.contains { $0.id == nested })
        XCTAssertFalse(output.primaryCode.contains("details"))
        options.edits.removeAll()
        let restored = try XCTUnwrap(JSONModelGenerator.generate(fromJSONText: sample, options: options))
        XCTAssertEqual(restored.entityCount, 2)
    }
}

extension NetworkDebuggerTests {
    @MainActor
    func testResetCaptureFiltersPreservesPause() {
        let store = NetworkCaptureStore(inMemoryOnly: true)
        store.isCapturePaused = true
        store.focusFilter = .errorsOnly
        store.searchQuery = "status:500"
        store.methodFilter = "POST"
        store.selectedHostFilter = "example.org"
        store.selectedPathPrefixFilter = "/login"
        XCTAssertTrue(store.hasActiveFilters)
        store.resetFilters()
        XCTAssertFalse(store.hasActiveFilters)
        XCTAssertTrue(store.isCapturePaused)
    }

    func testReplayRequiresCompleteHTTPTransaction() {
        var entry = NetworkCaptureEntry(method: "POST", scheme: "https", host: "example.org", port: 443, path: "/")
        XCTAssertTrue(entry.canReplay)
        entry.requestBodyTruncated = true
        XCTAssertFalse(entry.canReplay)
        entry.requestBodyTruncated = false
        for kind: NetworkTrafficKind in [.httpsTunnel, .websocket, .tlsHandshakeFailure, .tlsTimeout,
                                        .tlsCertificateRejected, .localCertificateFailure, .incompleteRequest] {
            entry.kind = kind
            XCTAssertFalse(entry.canReplay)
        }
        entry.kind = .http
        entry.method = "CONNECT"
        XCTAssertFalse(entry.canReplay)
    }

    func testObjectiveCPreviewPairsBothExtensionsByStem() throws {
        let input = #"{"items":[{"name":"Sample"}],"metadata":{"count":1}}"#
        for style in ModelTargetLanguage.objectiveC.availableFrameworks {
            for split in [true, false] {
                let options = JSONModelGenerator.Options(language: .objectiveC, framework: style, rootName: "Sample", splitByType: split)
                var output = try XCTUnwrap(JSONModelGenerator.generate(fromJSONText: input, options: options))
                XCTAssertEqual(output.files.count, split ? 6 : 2)
                output.files.sort { $0.fileName.suffix(1) > $1.fileName.suffix(1) }
                for (index, file) in output.files.enumerated() {
                    let pair = try XCTUnwrap(output.objectiveCPair(at: index))
                    let stem = file.fileName.dropLast(2)
                    XCTAssertEqual(pair.header.fileName, stem + ".h")
                    XCTAssertEqual(pair.implementation.fileName, stem + ".m")
                }
                output.files.removeAll { $0.fileName.hasSuffix(".h") }
                XCTAssertNil(output.objectiveCPair(at: 0))
                XCTAssertNil(output.objectiveCPair(at: -1))
            }
        }
    }
}

extension NetworkDebuggerTests {
    func testModelSampleXMLAndNodeSelection() throws {
        let xml = #"<feed xmlns:p="urn:items"><p:item id="001">A</p:item><p:item id="2"><![CDATA[B]]></p:item><empty/></feed>"#
        let root = try ModelSample.parse(xml)
        XCTAssertEqual(root.format, .xml)
        XCTAssertEqual(root.children, [.key("feed")])
        let item = try ModelSample.parse(xml, path: [.key("feed"), .key("p:item"), .index(0)])
        let fields = try JSONDecoder().decode([String: String].self, from: Data(item.json.utf8))
        XCTAssertEqual(fields, ["@id": "001", "#text": "A"])
        XCTAssertThrowsError(try ModelSample.parse("<foo>"))
        XCTAssertThrowsError(try ModelSample.parse("<!DOCTYPE item><item/>"))
        XCTAssertThrowsError(try ModelSample.parse(String(repeating: "<a>", count: 66) + String(repeating: "</a>", count: 66)))
    }

    func testModelSampleBinaryAndXMLPropertyLists() throws {
        for format: PropertyListSerialization.PropertyListFormat in [.binary, .xml] {
            let bytes = try PropertyListSerialization.data(fromPropertyList: ["code": 42], format: format, options: 0)
            let sample = try ModelSample.parse(ModelSample.text(bytes))
            XCTAssertEqual(sample.format, .plist)
            XCTAssertEqual(try JSONDecoder().decode([String: Int].self, from: Data(sample.json.utf8)), ["code": 42])
        }
        XCTAssertThrowsError(try ModelSample.text(Data(repeating: 0, count: ModelSample.limit + 1)))
    }

    func testModelSampleMergeAndLiteralKeys() throws {
        let input = #"{"a.b/0":[{"id":1,"nickname":null}]}"#
        let path: [ModelSample.Step] = [.key("a.b/0"), .index(0)]
        let a = try ModelSample.parse(input, path: path)
        let b = try ModelSample.parse(#"{"id":2,"nickname":"Alice","avatar":"sample.png"}"#)
        let merged = try a.merging(b)
        let options = JSONModelGenerator.Options(language: .swift, framework: .swiftCodableStruct, rootName: "User", allOptional: false)
        let output = try XCTUnwrap(JSONModelGenerator.generate(fromJSONText: merged, options: options))
        XCTAssertTrue(output.primaryCode.contains("nickname: String?"))
        XCTAssertTrue(output.primaryCode.contains("avatar: String?"))
        XCTAssertThrowsError(try a.merging(ModelSample.parse(#"{"id":true}"#)))
        XCTAssertThrowsError(try ModelSample.parse(input, path: [.key("a")]))
    }
}

extension NetworkDebuggerTests {
    @MainActor
    func testIndependentModelWorkspaceAndCaptureSnapshot() throws {
        let store = AppStore(inMemoryOnly: true)
        XCTAssertEqual(WorkspaceTab.toolTabs, [.ipaInspector, .devices, .networkDebugger])
        store.navigate(to: .networkDebugger)
        XCTAssertNil(store.selectedProject)
        XCTAssertFalse(store.networkCapture.isRunning)
        for (type, source) in [("application/xml", "<feed><name>A</name></feed>"),
                               ("application/json", #"{"code":200}"#)] {
            var entry = NetworkCaptureEntry(method: "POST", scheme: "https", host: "example.org", port: 443, path: "/feed",
                requestHeaders: [("Content-Type", type)], requestBodyData: Data(source.utf8),
                responseHeaders: [("Content-Type", type)], responseBodyData: Data(source.utf8))
            store.networkCapture.appendEntryImmediately(entry)
            let stored = try XCTUnwrap(store.networkCapture.entries.first)
            let copy = try stored.modelSnapshot(request: false)
            XCTAssertEqual(copy, try stored.modelSnapshot(request: true))
            store.networkCapture.clearEntries()
            XCTAssertTrue(store.networkCapture.entries.isEmpty)
            XCTAssertFalse(try ModelSample.parse(copy).json.isEmpty)
            entry.requestBodyTruncated = true
            entry.responseBodyTruncated = true
            XCTAssertThrowsError(try entry.modelSnapshot(request: true))
            XCTAssertThrowsError(try entry.modelSnapshot(request: false))
        }
        let plist = try PropertyListSerialization.data(fromPropertyList: ["count": 3], format: .binary, options: 0)
        let binary = NetworkCaptureStore.decodeBodyPayload(data: plist, contentType: "application/octet-stream")
        XCTAssertEqual(try ModelSample.parse(binary.modelText()).format, .plist)
        let html = NetworkCaptureStore.decodeBodyPayload(data: Data("<html/>".utf8), contentType: "text/html")
        XCTAssertThrowsError(try html.modelText())
    }
}

extension NetworkDebuggerTests {
    func testModelSampleReadsOnlyBoundedRegularFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertThrowsError(try ModelSample.read(directory))
        let url = directory.appendingPathComponent("Items.plist")
        let bytes = try PropertyListSerialization.data(fromPropertyList: ["items": [1, 2]], format: .binary, options: 0)
        try bytes.write(to: url)
        let sample = try ModelSample.parse(ModelSample.read(url))
        XCTAssertEqual(sample.children, [.key("items")])
        try Data(repeating: 32, count: ModelSample.limit + 1).write(to: url)
        XCTAssertThrowsError(try ModelSample.read(url))
    }

    @MainActor
    func testModelOpenCommandTracksAttachedWorkspace() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 660),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let key = "audit.open." + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: key))
        defer { preferences.removePersistentDomain(forName: key) }
        let host = NSHostingView(rootView: JSONModelGeneratorSheet(jsonText: "", suggestedRootName: "Item",
            onCopyToast: { _ in }, onClose: {}, preferences: preferences))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        XCTAssertNotNil(ModelFileCommand.Receiver.receivers.object(forKey: window)?.action)
        window.contentView = nil
        XCTAssertNil(ModelFileCommand.Receiver.receivers.object(forKey: window))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        XCTAssertNotNil(ModelFileCommand.Receiver.receivers.object(forKey: window)?.action)
    }
}

extension NetworkDebuggerTests {
    @MainActor
    func testCancelledGeneratorConversionCannotReplaceNewerSample() async {
        let store = AppStore(inMemoryOnly: true)
        let payload = NetworkCaptureStore.decodeBodyPayload(data: Data(#"{"ok":true}"#.utf8), contentType: "application/json")
        let route = ModelSampleConversion()
        route.convert(payload, in: store) { _ in XCTFail("旧转换不应覆盖新样本") }
        let ready = expectation(description: "最新样本")
        route.convert(payload, in: store) { text in
            XCTAssertEqual(text, payload.prettyText)
            ready.fulfill()
        }
        await fulfillment(of: [ready], timeout: 3)
    }

    func testGeneratedLineCountTracksSplitImports() {
        var file = GeneratedModelFile(fileName: "Item.swift", label: "Item", content: "struct Item {}")
        XCTAssertEqual(file.lineCount, 1)
        file.content = "import Foundation\n\n" + file.content
        XCTAssertEqual(file.lineCount, 3)
    }
}

extension NetworkDebuggerTests {
    @MainActor
    func testCaptureSheetSnapshotIsIndependentAndExcludesCredentials() throws {
        let store = AppStore(inMemoryOnly: true)
        store.selectedTab = .networkDebugger
        let entry = NetworkCaptureEntry(method: "POST", scheme: "https", host: "example.org",
            port: 443, path: "/user/list", query: "page=1", statusCode: 200,
            requestHeaders: [("Content-Type", "application/json"), ("Cookie", "private")],
            requestBodyData: Data(#"{"page":1}"#.utf8),
            responseHeaders: [("Content-Type", "application/json"), ("Set-Cookie", "private")],
            responseBodyData: Data(#"{"items":[]}"#.utf8))
        store.networkCapture.appendEntryImmediately(entry)
        let draft = CaptureModelDraft(text: try entry.modelSnapshot(request: false),
            root: CaptureModelDraft.name(for: entry.path, request: false), origin: .response, entry: entry)
        store.networkCapture.clearEntries()
        let copy = try XCTUnwrap(draft.entry)
        XCTAssertTrue(copy.query.isEmpty)
        XCTAssertEqual(copy.requestHeaders.map(\.key), ["Content-Type"])
        XCTAssertEqual(copy.responseHeaders.map(\.key), ["Content-Type"])
        XCTAssertEqual(try copy.modelSnapshot(request: false), draft.text)
        XCTAssertTrue(try copy.modelSnapshot(request: true).contains("page"))
        XCTAssertEqual(draft.root, "UserListResponse")
        XCTAssertEqual(CaptureModelDraft.name(for: copy.path, request: true), "UserListRequest")
        XCTAssertEqual(store.selectedTab, .networkDebugger)
    }

    func testCaptureSheetFitsHost() {
        for (w, h) in [(960, 640), (1060, 740), (1280, 820), (1440, 900), (1920, 1080)] {
            let host = CGSize(width: w, height: h)
            let normal = CaptureModelDraft.size(in: host, expanded: false)
            let expanded = CaptureModelDraft.size(in: host, expanded: true)
            XCTAssertGreaterThan(expanded.width, normal.width)
            XCTAssertGreaterThan(expanded.height, normal.height)
            XCTAssertLessThan(expanded.width, host.width)
            XCTAssertLessThan(expanded.height, host.height)
        }
    }
}

extension NetworkDebuggerTests {
    @MainActor
    func testCapturePanelRefreshIsolationAndDraftLifetime() throws {
        let store = AppStore(inMemoryOnly: true)
        store.selectedTab = .networkDebugger
        let panel = CaptureModelPanel()
        let other = CaptureModelPanel()
        let capture = store.networkCapture
        let item = NetworkCaptureEntry(method: "GET", scheme: "https", host: "example.org", port: 443, path: "/items")
        capture.appendEntryImmediately(item)
        capture.selectedEntryID = item.id
        capture.searchQuery = "items"
        for index in 1...100 {
            var draft = CaptureModelDraft(text: #"{"items":[]}"#, root: "Items")
            draft.path = [.key("items")]
            draft.format = .json
            panel.open(draft, host: CGSize(width: 1060, height: 740), rows: capture.entries, capture: capture)
            capture.appendEntryImmediately(NetworkCaptureEntry(method: "GET", scheme: "https", host: "example.org", port: 443, path: "/items"))
            XCTAssertEqual(panel.visibleCount, index)
            XCTAssertEqual(capture.entries.count, index + 1)
            XCTAssertEqual(panel.domains?.first?.count, index)
            panel.saved = panel.active
            panel.active = nil
            panel.resumeList()
            XCTAssertNil(panel.visibleCount)
            XCTAssertNil(panel.domains)
            XCTAssertEqual(panel.saved?.path, [.key("items")])
            XCTAssertEqual(capture.selectedEntryID, item.id)
            XCTAssertEqual(capture.searchQuery, "items")
        }
        XCTAssertNil(other.saved)
        XCTAssertEqual(store.selectedTab, .networkDebugger)
        XCTAssertTrue(store.backStack.isEmpty)
    }

    @MainActor
    func testNativeModelSheetKeepsCaptureWindowWhenRequested() throws {
        guard FileManager.default.fileExists(atPath: "/tmp/ipabuilder_ui_audit") else { return }
        let store = AppStore(inMemoryOnly: true)
        store.selectedTab = .networkDebugger
        let panel = CaptureModelPanel()
        let bounds = NSRect(x: -5000, y: -5000, width: 1060, height: 740)
        let window = NSWindow(contentRect: bounds, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: NetworkDebuggerView(store: store, modelPanel: panel))
        window.orderBack(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        let draft = CaptureModelDraft(text: #"{"name":"Sample"}"#, root: "Item")
        panel.open(draft, host: bounds.size, rows: [], capture: store.networkCapture)
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        XCTAssertNotNil(window.attachedSheet)
        XCTAssertEqual(store.selectedTab, .networkDebugger)
        panel.active = nil
        RunLoop.main.run(until: Date().addingTimeInterval(0.7))
        XCTAssertNil(window.attachedSheet)
        XCTAssertNil(panel.visibleCount)
        XCTAssertTrue(store.backStack.isEmpty)
    }
}
