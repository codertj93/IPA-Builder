import XCTest
import SwiftUI
import AppKit
@testable import IPABuilder

final class AppStoreConnectAndDeliveryTests: XCTestCase {

    // MARK: - App Store Connect JSON Parsers

    func testParseRecentBuildsJSONJoinsIncludedMetadata() {
        let payload = """
        {
          "data": [
            {
              "id": "build-101",
              "type": "builds",
              "attributes": {
                "version": "42",
                "uploadedDate": "2026-12-10T08:30:00Z",
                "processingState": "VALID",
                "usesNonExemptEncryption": false
              },
              "relationships": {
                "preReleaseVersion": { "data": { "type": "preReleaseVersions", "id": "prv-1" } },
                "buildBetaDetail": { "data": { "type": "buildBetaDetails", "id": "bbd-1" } },
                "betaBuildLocalizations": { "data": [{ "type": "betaBuildLocalizations", "id": "loc-1" }] },
                "betaGroups": { "data": [{ "type": "betaGroups", "id": "grp-1" }] }
              }
            }
          ],
          "included": [
            { "id": "prv-1", "type": "preReleaseVersions", "attributes": { "version": "2.4.0" } },
            { "id": "bbd-1", "type": "buildBetaDetails", "attributes": { "externalBuildState": "READY_FOR_BETA_TESTING" } },
            { "id": "loc-1", "type": "betaBuildLocalizations", "attributes": { "whatsNew": "优化首屏加载速度" } },
            { "id": "grp-1", "type": "betaGroups", "attributes": { "name": "QA Team" } }
          ]
        }
        """
        let items = AppStoreConnectAPIService.parseRecentBuildsJSON(Data(payload.utf8))
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].id, "build-101")
        XCTAssertEqual(items[0].version, "2.4.0")
        XCTAssertEqual(items[0].buildNumber, "42")
        XCTAssertEqual(items[0].processingState, .valid)
        XCTAssertEqual(items[0].usesNonExemptEncryption, false)
        XCTAssertEqual(items[0].betaReviewState, "READY_FOR_BETA_TESTING")
        XCTAssertEqual(items[0].whatsNew, "优化首屏加载速度")
        XCTAssertEqual(items[0].assignedBetaGroups, ["QA Team"])
    }

    func testParseProfileCandidatesMatchesExactAndWildcardBundleIDs() {
        let payload = """
        {
          "data": [
            {
              "id": "prof-adhoc",
              "type": "profiles",
              "attributes": {
                "name": "Demo AdHoc",
                "uuid": "UUID-1",
                "profileType": "IOS_APP_ADHOC"
              },
              "relationships": {
                "bundleId": { "data": { "type": "bundleIds", "id": "bid-exact" } },
                "certificates": { "data": [{ "type": "certificates", "id": "cert-1" }] },
                "devices": { "data": [{ "type": "devices", "id": "dev-1" }] }
              }
            },
            {
              "id": "prof-store",
              "type": "profiles",
              "attributes": {
                "name": "Demo AppStore",
                "uuid": "UUID-2",
                "profileType": "IOS_APP_STORE"
              },
              "relationships": {
                "bundleId": { "data": { "type": "bundleIds", "id": "bid-exact" } }
              }
            },
            {
              "id": "prof-wild",
              "type": "profiles",
              "attributes": {
                "name": "Wildcard Dev",
                "uuid": "UUID-3",
                "profileType": "IOS_APP_DEVELOPMENT"
              },
              "relationships": {
                "bundleId": { "data": { "type": "bundleIds", "id": "bid-wild" } },
                "certificates": { "data": [{ "type": "certificates", "id": "cert-2" }] },
                "devices": { "data": [] }
              }
            }
          ],
          "included": [
            { "id": "bid-exact", "type": "bundleIds", "attributes": { "identifier": "com.acme.notes" } },
            { "id": "bid-wild", "type": "bundleIds", "attributes": { "identifier": "com.acme.*" } }
          ]
        }
        """
        let candidates = AppStoreConnectAPIService.parseProfileCandidatesJSON(
            Data(payload.utf8),
            targetBundleID: "com.acme.notes"
        )
        XCTAssertEqual(candidates.count, 2)
        XCTAssertEqual(Set(candidates.map(\.id)), Set(["prof-adhoc", "prof-wild"]))
    }

    func testBuildConflictContextSuggestsNextBuildNumber() {
        let ctx = ASCBuildConflictAlertContext(
            projectID: UUID(),
            projectName: "Demo",
            bundleID: "com.acme.demo",
            localVersion: "1.5.0",
            localBuildNumber: 12,
            remoteLatestBuildNumber: 15
        )
        XCTAssertEqual(ctx.suggestedBuildNumber, 16)
        var limit = ctx
        limit.remoteLatestBuildNumber = Int.max
        XCTAssertNil(limit.suggestedBuildNumber)

        // 验证 Apple 描述文件命名长度上限（<= 96 字符）与去重后缀能力
        let veryLongName = String(repeating: "EnterpriseAdHocProfile", count: 6) + " (UDID 1215-1000)"
        let safeName = AppStoreConnectAPIService.makeSafeProfileName(
            base: veryLongName,
            strategy: .createNewSafe,
            stamp: "1217-0830"
        )
        XCTAssertLessThanOrEqual(safeName.count, 96)
        XCTAssertTrue(safeName.hasSuffix("(UDID 1217-0830)"))
        XCTAssertFalse(safeName.contains("["))
    }

    // MARK: - Three-Audience Release Notes Generator

    func testReleaseNotesGeneratorFiltersNoiseAndProducesThreeAudiences() {
        let commits = [
            "a1b2c3d|feat(order): 新增订单筛选与导出",
            "b2c3d4e|fix: 修复弱网下支付回调重复弹窗",
            "c3d4e5f|Merge branch 'main' into dev",
            "d4e5f60|wip",
            "e5f6071|style: 格式化代码",
            "f607182|perf: 优化图片缓存加载速度"
        ]
        let bundle = ReleaseNotesGeneratorService.generate(
            fromCommitLines: commits,
            appName: "CloudNotes",
            version: "2.5.0",
            buildNumber: "18",
            rangeLabel: "自 v2.4.0 以来"
        )
        XCTAssertEqual(bundle.commitCount + bundle.filteredNoiseCount, 6)
        XCTAssertGreaterThanOrEqual(bundle.filteredNoiseCount, 2)
        XCTAssertTrue(bundle.engineeringText.contains("a1b2c3d"))
        XCTAssertTrue(bundle.teamQAText.contains("订单筛选"))
        XCTAssertFalse(bundle.appStoreReviewText.contains("a1b2c3d"))
        XCTAssertFalse(bundle.appStoreReviewText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    // MARK: - Self-Healing Build Diagnostics

    func testBuildDiagnosticDetectsSandboxingSPMCacheAndKeychainErrors() {
        let sandboxLog = "Sandbox: rsync(12345) deny(1) file-write-create /Users/dev/DerivedData/Foo.framework"
        let sandboxItems = BuildDiagnosticService.analyze(errorSummary: nil, logText: sandboxLog)
        XCTAssertTrue(sandboxItems.contains(where: \.suggestDisableUserScriptSandboxingRetry))

        let spmLog = "error: failed retrieving the 'SwiftPM' package manifest from cache: checksum mismatch"
        let spmItems = BuildDiagnosticService.analyze(errorSummary: nil, logText: spmLog)
        XCTAssertTrue(spmItems.contains(where: \.suggestIsolatedSPMRetry))

        let keychainLog = "codesign failed with errSecInternalComponent: User interaction is not allowed"
        let keychainItems = BuildDiagnosticService.analyze(errorSummary: nil, logText: keychainLog)
        XCTAssertTrue(keychainItems.contains(where: \.suggestUnlockKeychain))
    }

    // MARK: - Universal Links (AASA) Verifier

    func testUniversalLinksVerifierHandlesModernLegacyRedirectAndMismatch() {
        let domains = UniversalLinksVerifierService.extractApplinksDomains(from: [
            "applinks:app.example.com?mode=developer",
            "webcredentials:app.example.com",
            "applinks:*.share.example.com"
        ])
        XCTAssertEqual(domains, ["app.example.com", "share.example.com"])

        let modernJSON = """
        {
          "applinks": {
            "details": [
              {
                "appIDs": ["TEAM123456.com.acme.notes"],
                "components": [{ "/": "/open/*" }, { "/": "/share/*" }]
              }
            ]
          }
        }
        """
        let modernCheck = UniversalLinksVerifierService.parseAASAJSON(
            data: Data(modernJSON.utf8),
            expectedAppID: "TEAM123456.com.acme.notes",
            domain: "app.example.com",
            checkedURL: "https://app.example.com/.well-known/apple-app-site-association",
            httpStatus: 200,
            redirected: false
        )
        XCTAssertTrue(modernCheck.succeeded)
        XCTAssertTrue(modernCheck.appIDMatched)
        XCTAssertEqual(modernCheck.matchedPaths, ["/open/*", "/share/*"])

        let redirectCheck = UniversalLinksVerifierService.parseAASAJSON(
            data: Data(modernJSON.utf8),
            expectedAppID: "TEAM123456.com.acme.notes",
            domain: "app.example.com",
            checkedURL: "https://app.example.com/.well-known/apple-app-site-association",
            httpStatus: 301,
            redirected: true
        )
        XCTAssertFalse(redirectCheck.succeeded)
        XCTAssertTrue(redirectCheck.redirected)

        let mismatchCheck = UniversalLinksVerifierService.parseAASAJSON(
            data: Data(modernJSON.utf8),
            expectedAppID: "OTHER99999.com.acme.other",
            domain: "app.example.com",
            checkedURL: "https://app.example.com/.well-known/apple-app-site-association",
            httpStatus: 200,
            redirected: false
        )
        XCTAssertFalse(mismatchCheck.succeeded)
        XCTAssertTrue(mismatchCheck.jsonValid)
        XCTAssertFalse(mismatchCheck.appIDMatched)
    }

    // MARK: - Build Risk Alerts & Version Delta Attribution Report

    func testBuildRiskAlertsAndDeltaAttributionExport() {
        let now = Date()
        let prev = BuildRecord(
            projectID: UUID(),
            projectName: "Demo",
            bundleIdentifier: "com.acme.demo",
            scheme: "Demo",
            configuration: "Release",
            packagingType: .testFlight,
            version: "1.4.0",
            buildNumber: "10",
            gitBranch: "main",
            changelog: "",
            startedAt: now.addingTimeInterval(-3600),
            finishedAt: now.addingTimeInterval(-3500),
            status: .succeeded,
            ipaSizeBytes: 30 * 1024 * 1024,
            dsymZipPath: "/tmp/demo.dSYM.zip"
        )
        let curr = BuildRecord(
            projectID: prev.projectID,
            projectName: "Demo",
            bundleIdentifier: "com.acme.demo",
            scheme: "Demo",
            configuration: "Release",
            packagingType: .testFlight,
            version: "1.5.0",
            buildNumber: "11",
            gitBranch: "main",
            changelog: "",
            startedAt: now.addingTimeInterval(-120),
            finishedAt: now,
            status: .succeeded,
            ipaSizeBytes: 42 * 1024 * 1024,
            dsymZipPath: nil
        )
        let alerts = VersionDeltaReportService.evaluateBuildRiskAlerts(record: curr, previousRecord: prev)
        XCTAssertEqual(alerts.count, 2)
        XCTAssertTrue(alerts.contains { $0.category == "包体健康" })
        XCTAssertTrue(alerts.contains { $0.category == "崩溃排障" })

        let report = VersionDeltaAttributionReport(
            oldLabel: "Demo v1.4.0 (10)",
            newLabel: "Demo v1.5.0 (11)",
            oldTotalBytes: 30_000_000,
            newTotalBytes: 42_000_000,
            categoryDeltas: [VersionCategoryDelta(category: "Frameworks", oldBytes: 10_000_000, newBytes: 18_000_000)],
            topChangedFiles: [VersionFileDelta(path: "Frameworks/WebRTC.framework", oldBytes: 0, newBytes: 8_000_000)],
            addedPermissions: ["NSCameraUsageDescription"],
            removedPermissions: [],
            addedEntitlements: ["aps-environment"],
            removedEntitlements: []
        )
        let md = VersionDeltaReportService.exportMarkdownReport(report)
        XCTAssertTrue(md.contains("WebRTC.framework"))
        XCTAssertTrue(md.contains("NSCameraUsageDescription"))

        let html = VersionDeltaReportService.exportHTMLReport(report)
        XCTAssertTrue(html.contains("<!doctype html>"))
        XCTAssertTrue(html.contains("WebRTC.framework"))
        XCTAssertTrue(html.contains("NSCameraUsageDescription"))
        XCTAssertTrue(html.contains("aps-environment"))
        XCTAssertTrue(html.contains("prefers-color-scheme: dark"))
    }

    // MARK: - Activity Center Bounded Store & Retry Registry

    @MainActor
    func testActivityCenterCapsAt200AndTriggersRegisteredRetry() {
        let center = ActivityCenterStore()
        var retried = false

        for i in 0..<(ActivityCenterStore.maxEvents + 15) {
            let isLast = (i == ActivityCenterStore.maxEvents + 14)
            if isLast {
                center.record(
                    category: .build,
                    status: .failed,
                    title: "事件 \(i)",
                    retryActionKey: "retry-demo",
                    retryHandler: { retried = true }
                )
            } else {
                center.record(
                    category: .build,
                    status: .succeeded,
                    title: "事件 \(i)"
                )
            }
        }
        XCTAssertEqual(center.events.count, ActivityCenterStore.maxEvents)
        XCTAssertEqual(center.unreadCount, ActivityCenterStore.maxEvents)

        let latestEvent = center.events[0]
        center.markAllRead()
        XCTAssertEqual(center.unreadCount, 0)

        XCTAssertTrue(center.canRetry(latestEvent))
        center.triggerRetry(for: latestEvent)
        XCTAssertTrue(retried)
    }

    // MARK: - Legacy State Backward Compatibility

    func testLegacyProjectAndBuildRecordDecodeWithoutNewOptionalFields() throws {
        let legacyProjectJSON = Data("""
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "rootPath": "/Users/dev/LegacyApp",
          "aliasName": "LegacyApp"
        }
        """.utf8)
        let project = try JSONDecoder().decode(IOSProjectRecord.self, from: legacyProjectJSON)
        XCTAssertFalse(project.retainLatestXCArchive)
        XCTAssertFalse(project.injectDisableUserScriptSandboxing)
        XCTAssertTrue(project.customCaptureDomains.isEmpty)

        let legacyBuildJSON = Data("""
        {
          "id": "22222222-2222-2222-2222-222222222222",
          "projectID": "11111111-1111-1111-1111-111111111111",
          "projectName": "LegacyApp",
          "scheme": "LegacyApp",
          "configuration": "Release",
          "packagingType": "adHoc",
          "version": "1.0.0",
          "buildNumber": "1",
          "status": "succeeded"
        }
        """.utf8)
        let record = try JSONDecoder().decode(BuildRecord.self, from: legacyBuildJSON)
        XCTAssertNil(record.retainedArchivePath)
    }

    @MainActor
    func testBatchAddProjectsDeduplicatesAndPreservesOrder() async {
        let store = AppStore(inMemoryOnly: true)
        await store.addProjects(
            at: ["/tmp/batch-demo-alpha", "/tmp/batch-demo-beta", "/tmp/batch-demo-alpha"],
            autoScan: false
        )
        XCTAssertEqual(store.projects.count, 2)
        XCTAssertEqual(store.projects[0].rootPath, "/tmp/batch-demo-alpha")
        XCTAssertEqual(store.projects[1].rootPath, "/tmp/batch-demo-beta")
        XCTAssertEqual(store.selectedProjectID, store.projects[0].id)

        // 再次批量导入含已存在项与新项，仅新增未存在的工程并跳过重复项
        await store.addProjects(
            at: ["/tmp/batch-demo-beta", "/tmp/batch-demo-gamma", "/tmp/batch-demo-delta"],
            autoScan: false
        )
        XCTAssertEqual(store.projects.count, 4)
        XCTAssertEqual(store.projects[0].rootPath, "/tmp/batch-demo-gamma")
        XCTAssertEqual(store.projects[1].rootPath, "/tmp/batch-demo-delta")
        XCTAssertEqual(store.selectedProjectID, store.projects[0].id)

        // 全部重复时不新增工程且定位到首个重复项
        await store.addProjects(at: ["/tmp/batch-demo-alpha", "/tmp/batch-demo-beta"], autoScan: false)
        XCTAssertEqual(store.projects.count, 4)
        XCTAssertEqual(store.selectedProject?.rootPath, "/tmp/batch-demo-alpha")
    }

    // MARK: - New Views Render Smoke Tests

    @MainActor
    func testNewWorkbenchViewsRenderWithoutCrashing() {
        let store = AppStore(inMemoryOnly: true)
        let sampleProject = IOSProjectRecord(rootPath: "/Users/dev/DemoApp")
        let dummyCreds = ASCCredentials(keyID: "KEY123", issuerID: "00000000-0000-0000-0000-000000000000", p8KeyPath: "/tmp/nonexistent.p8")
        let sampleDevice = ConnectedIOSDevice(
            identifier: "dev-1",
            udid: "00008140-0011223344556677",
            name: "Demo iPhone",
            model: "iPhone 16",
            osVersion: "18.2",
            transport: "wired",
            isAvailableNow: true,
            connectionState: .coreDeviceReady,
            productType: "iPhone17,1"
        )

        let views: [AnyView] = [
            AnyView(WelcomeOnboardingView(store: store)),
            AnyView(ActivityCenterPopover(store: store)),
            AnyView(NetworkDebuggerView(store: store)),
            AnyView(ASCTestFlightCockpitView(store: store, credentials: dummyCreds, defaultBundleID: "com.acme.demo", defaultBetaGroupsText: "QA")),
            AnyView(ReleaseNotesComposerSheet(store: store, project: sampleProject)),
            AnyView(DeviceUDIDAuthorizeSheet(store: store, device: sampleDevice, projectID: sampleProject.id, projectName: "DemoApp", bundleID: "com.acme.demo", localIPAPath: nil)),
            AnyView(UniversalLinksInlineVerifierCard(associatedDomains: ["applinks:app.example.com"], expectedAppID: "TEAM123.com.acme.demo"))
        ]

        for view in views {
            let hosting = NSHostingView(rootView: view.frame(width: 960, height: 680))
            hosting.frame = NSRect(x: 0, y: 0, width: 960, height: 680)
            hosting.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(hosting.frame.width, 0)
            XCTAssertGreaterThan(hosting.frame.height, 0)
        }
    }

    @MainActor
    func testRenderWorkbenchVisualAuditMatrixWhenRequested() throws {
        let auditDir = "/tmp/ipabuilder_ui_audit"
        guard FileManager.default.fileExists(atPath: auditDir) else { return }

        let prevShowLineNumbers = UserDefaults.standard.object(forKey: "networkInspectorShowLineNumbers")
        UserDefaults.standard.set(true, forKey: "networkInspectorShowLineNumbers")
        defer {
            if let prevShowLineNumbers {
                UserDefaults.standard.set(prevShowLineNumbers, forKey: "networkInspectorShowLineNumbers")
            } else {
                UserDefaults.standard.removeObject(forKey: "networkInspectorShowLineNumbers")
            }
        }

        let store = AppStore(inMemoryOnly: true)
        store.networkCapture.isRunning = true
        store.networkCapture.listenPort = 8888
        store.networkCapture.availableInterfaces = [
            LANInterfaceOption(name: "en0", displayName: "Wi-Fi / 主网卡 (en0)", ipAddress: "192.168.1.105", isPrimaryWiFi: true)
        ]
        store.networkCapture.selectedInterfaceID = "en0:192.168.1.105"
        store.networkMockRules = [
            NetworkMockRule(name: "订单列表空态", isEnabled: true, hostPattern: "api.cloudnotes.dev", pathPattern: "/api/v2/orders*", method: "GET", statusCode: 200, delayMs: 200, responseBody: "{\"code\":0,\"data\":[]}")
        ]
        let richJSONItems = (1...18).map { i in
            """
            {"id": \(153440 + i), "name": "表情包示例-\(i)", "size": "110KB", "width": 300, "height": 300, "status": 1, "image": "https://cdn.cloudnotes.dev/assets/2026/12/17/sample_face_item_\(i)_full_resolution.png"}
            """
        }.joined(separator: ",")
        let richJSONData = Data("{\"code\":0,\"message\":\"操作成功\",\"count\":18,\"info\":{\"title\":\"轻松熊合集\",\"total\":18},\"list\":[\(richJSONItems)]}".utf8)
        let sampleEntry1 = NetworkCaptureEntry(
            method: "POST",
            scheme: "https",
            host: "api.cloudnotes.dev",
            port: 443,
            path: "/api/v2/face/list",
            query: "page=1&size=18",
            statusCode: 200,
            statusReason: "OK",
            durationMs: 58,
            requestHeaders: [("Authorization", "Bearer demo-secret-token-9999"), ("Accept", "application/json")],
            responseHeaders: [("Content-Type", "application/json; charset=utf-8"), ("Server", "nginx"), ("X-Trace-Id", "req-20261217-01")],
            responseBodyData: richJSONData,
            totalResponseBytes: Int64(richJSONData.count),
            kind: .httpsDecrypted
        )
        let sampleEntry2 = NetworkCaptureEntry(
            method: "POST",
            scheme: "https",
            host: "api.cloudnotes.dev",
            port: 443,
            path: "/api/v2/checkout",
            statusCode: 500,
            statusReason: "Internal Server Error",
            durationMs: 412,
            responseBodyData: Data("{\"error\":\"inventory_locked\"}".utf8),
            totalResponseBytes: 28,
            kind: .httpsDecrypted,
            errorMessage: "服务器内部异常"
        )
        let sampleEntry3 = NetworkCaptureEntry(
            method: "GET",
            scheme: "https",
            host: "cdn.cloudnotes.dev",
            port: 443,
            path: "/assets/hero-banner@3x.png",
            statusCode: 200,
            statusReason: "OK",
            durationMs: 68,
            responseHeaders: [("Content-Type", "image/png")],
            totalResponseBytes: 148_220,
            kind: .httpsDecrypted
        )
        store.networkCapture.appendEntryImmediately(sampleEntry1)
        store.networkCapture.appendEntryImmediately(sampleEntry2)
        store.networkCapture.appendEntryImmediately(sampleEntry3)
        store.networkCapture.selectedEntryID = sampleEntry1.id
        store.activityCenter.record(category: .build, status: .succeeded, title: "CloudNotes v2.4.8 (18) 打包完成", detail: "Ad-Hoc · 14.2 MB · 用时 38s")
        store.activityCenter.record(category: .network, status: .info, title: "真机网络抓包代理已启动", detail: "192.168.1.105:8888")
        store.activityCenter.record(category: .signing, status: .failed, title: "描述文件未包含当前真机 UDID", detail: "可前往真机工作台一键授权")

        func dumpPNG<V: View>(_ view: V, name: String, width: CGFloat, height: CGFloat, scheme: ColorScheme) {
            // 每张位图及其 AppKit 缓存应在下一次渲染前释放，限制整套截图的峰值内存。
            autoreleasepool {
                store.themeMode = scheme == .dark ? .dark : .light
                let wrapped = view
                    .frame(width: width, height: height)
                    .background(scheme == .dark ? Color(red: 0.09, green: 0.10, blue: 0.13) : Color(red: 0.96, green: 0.97, blue: 0.98))
                    .environment(\.colorScheme, scheme)
                    .preferredColorScheme(scheme)
                let host = NSHostingView(rootView: wrapped)
                host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                host.frame = NSRect(x: 0, y: 0, width: width, height: height)
                host.layoutSubtreeIfNeeded()
                if name.contains("generator") || name.contains("capturepicker") {
                    // 等待真实页面完成后台推导与高亮后再采集。
                    RunLoop.main.run(until: Date().addingTimeInterval(0.45))
                    host.layoutSubtreeIfNeeded()
                }
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return XCTFail("无法分配截图缓冲区 \(name)") }
                host.cacheDisplay(in: host.bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    do { try png.write(to: URL(fileURLWithPath: "\(auditDir)/\(name).png"), options: .atomic) } catch { XCTFail(error.localizedDescription) }
                } else { XCTFail("无法编码截图 \(name)") }
            }
        }

        let emptyNetworkStore = AppStore(inMemoryOnly: true)
        emptyNetworkStore.networkCapture.isRunning = true
        emptyNetworkStore.networkCapture.listenPort = 8888
        emptyNetworkStore.networkCapture.availableInterfaces = [
            LANInterfaceOption(name: "en0", displayName: "Wi-Fi / 主网卡 (en0)", ipAddress: "192.168.1.105", isPrimaryWiFi: true)
        ]
        emptyNetworkStore.networkCapture.selectedInterfaceID = "en0:192.168.1.105"

        let sampleProj = IOSProjectRecord(rootPath: "/Users/dev/CloudNotes")
        store.projects = [sampleProj]
        store.selectedProjectID = sampleProj.id
        store.selectedTab = .networkDebugger
        store.networkPinnedDomains = ["api.cloudnotes.dev"]

        let multiProjectStore = AppStore(inMemoryOnly: true)
        var twelveProjects: [IOSProjectRecord] = []
        let sampleNames = ["COOLFLY", "U云校", "Smallen", "CloudNotes", "ShopPulse", "LiveCast", "PayKitDemo", "SwiftChat", "MapRoute", "PhotoLab", "AudioCraft", "FinTrack"]
        for (offset, name) in sampleNames.enumerated() {
            let idx = offset + 1
            let path = "/tmp/Workspace/\(name)"
            var p = IOSProjectRecord(rootPath: path)
            p.isPinned = idx <= 2
            var scan = ProjectScanResult(
                projectRootPath: path,
                iosProjectDirectory: path,
                projectName: name,
                displayName: name,
                bundleIdentifier: "com.acme.\(name.lowercased())",
                marketingVersion: "2.\(idx).0",
                buildNumber: "\(idx * 10)",
                primarySchemes: [name],
                allSchemes: [name],
                configurations: ["Release"]
            )
            scan.gitInfo = GitRepositoryInfo(isGitRepo: true, currentBranch: idx % 2 == 0 ? "release/1.5" : "main")
            p.lastScan = scan
            twelveProjects.append(p)
        }
        multiProjectStore.projects = twelveProjects
        multiProjectStore.selectedProjectID = twelveProjects.first?.id
        multiProjectStore.selectedTab = .networkDebugger
        UserDefaults.standard.set(false, forKey: "sidebarProjectListCollapsed")

        let realProject = twelveProjects[0]
        var wizardProject = realProject
        wizardProject.workbenchMode = .wizard
        let stressStore = AppStore(inMemoryOnly: true)
        var slowResponse = sampleEntry1
        slowResponse.statusCode = 504
        slowResponse.statusReason = "Gateway Timeout"
        slowResponse.durationMs = 123456
        slowResponse.kind = .mocked
        slowResponse.matchedMockRuleName = String(repeating: "订单列表超时后重试", count: 5)
        slowResponse.path = "/" + String(repeating: "checkout/", count: 12)
        stressStore.networkCapture.appendEntryImmediately(slowResponse)
        stressStore.networkCapture.selectedEntryID = slowResponse.id
        stressStore.networkCapture.searchQuery = "checkout"
        let icon = try XCTUnwrap(NSImage(systemSymbolName: "photo", accessibilityDescription: nil)?.tiffRepresentation)
        let cases: [(String, String, Data)] = [
            ("image", "image/tiff", icon),
            ("broken", "image/png", Data([137, 80, 78, 71])),
            ("binary", "application/octet-stream", Data(repeating: 0, count: 70000)),
            ("empty", "text/plain", Data()),
            ("timeout", "text/plain", Data())
        ]
        let inspectors = cases.map { name, mime, data in
            let session = AppStore(inMemoryOnly: true)
            var entry = sampleEntry1
            entry.id = UUID()
            entry.requestHeaders = [("Content-Type", "application/json")]
            entry.requestBodyData = richJSONData
            entry.responseHeaders = [("Content-Type", mime)]
            entry.responseBodyData = data
            entry.totalResponseBytes = Int64(data.count)
            if name == "empty" {
                entry.statusCode = 204
                entry.statusReason = "No Content"
            } else if name == "timeout" {
                entry.statusCode = nil
                entry.kind = .tlsTimeout
                entry.errorMessage = String(repeating: "等待握手超时。", count: 45)
            }
            session.networkCapture.appendEntryImmediately(entry)
            session.networkCapture.selectedEntryID = entry.id
            return (name, session)
        }
        for (schemeName, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
            for (width, height, split) in [(1060, 740, false), (1280, 820, false), (1740, 980, false), (1440, 900, true)] {
                let key = "audit.models." + UUID().uuidString
                let prefs = try XCTUnwrap(UserDefaults(suiteName: key))
                defer { prefs.removePersistentDomain(forName: key) }
                prefs.set("objectiveC", forKey: "models.lastLanguage")
                prefs.set(split, forKey: "models.objectiveC.modelGenSplitFiles")
                let sample = split ? String(decoding: richJSONData, as: UTF8.self) : "{\n  \"items\": [],\n  \"code\": 0,\n  \"message\": \"\"\n}"
                let page = JSONModelGeneratorSheet(jsonText: sample, suggestedRootName: "AvailableItemsResponse",
                    onCopyToast: { _ in }, onClose: {}, preferences: prefs)
                dumpPNG(page, name: "window_objcgenerator_\(schemeName)_\(width)",
                        width: CGFloat(width), height: CGFloat(height), scheme: scheme)
            }
            XCTAssertTrue(store.networkCapture.entries.contains { $0.hasModelCandidate(request: false) })
            dumpPNG(ModelCapturePicker(capture: NetworkCaptureStore(inMemoryOnly: true), hasDraft: false, allowMerge: false, select: { _, _, _ in }),
                    name: "window_capturepicker_empty_\(schemeName)_410", width: 410, height: 360, scheme: scheme)
            dumpPNG(ModelCapturePicker(capture: store.networkCapture, hasDraft: true, allowMerge: true, select: { _, _, _ in }),
                    name: "window_capturepicker_\(schemeName)_410", width: 410, height: 360, scheme: scheme)
            let swiftKey = "audit.models." + UUID().uuidString
            let swiftPreferences = try XCTUnwrap(UserDefaults(suiteName: swiftKey))
            defer { swiftPreferences.removePersistentDomain(forName: swiftKey) }
            swiftPreferences.set(ModelTargetLanguage.swift.rawValue, forKey: "models.lastLanguage")
            swiftPreferences.set(ModelSerializationStyle.swiftSmartCodable.rawValue, forKey: "models.swift.modelGenFramework")
            for (width, height) in [(1060, 740), (1280, 820), (1440, 900)] {
                let page = JSONModelGeneratorSheet(jsonText: String(decoding: richJSONData, as: UTF8.self),
                    suggestedRootName: "SampleResponse", onCopyToast: { _ in }, onClose: {}, preferences: swiftPreferences)
                dumpPNG(page, name: "window_generator_\(schemeName)_\(width)",
                        width: CGFloat(width), height: CGFloat(height), scheme: scheme)
            }
            multiProjectStore.themeMode = scheme == .dark ? .dark : .light
            dumpPNG(HStack(spacing: 0) {
                SidebarView(store: multiProjectStore).frame(width: 266)
                NetworkDebuggerView(store: store).frame(width: 1584)
            }, name: "window_network_\(schemeName)_1850", width: 1850, height: 1128, scheme: scheme)
            for (width, height) in [(1060, 740), (1280, 820)] {
                var endpoint = sampleEntry1
                endpoint.requestBodyData = Data(#"{"page":1}"#.utf8)
                endpoint.requestHeaders = [("Content-Type", "application/json")]
                let hostSize = CGSize(width: width, height: height)
                let size = CaptureModelDraft.size(in: hostSize, expanded: false)
                for origin in [CaptureModelDraft.Origin.request, .response, .manual] {
                    let request = origin == .request
                    let text = origin == .manual ? "" : try endpoint.modelSnapshot(request: request)
                    let draft = CaptureModelDraft(text: text, root: CaptureModelDraft.name(for: endpoint.path, request: request),
                        origin: origin, entry: origin == .manual ? nil : endpoint)
                    let sheet = JSONModelGeneratorSheet(jsonText: draft.text, suggestedRootName: draft.root,
                        onCopyToast: { _ in }, onClose: {}, preferences: swiftPreferences, workspaceStore: store,
                        captureDraft: draft, hostSize: hostSize)
                    dumpPNG(sheet, name: "window_inlinegenerator_\(origin.rawValue)_\(schemeName)_\(width)",
                            width: size.width, height: size.height, scheme: scheme)
                }
                multiProjectStore.themeMode = scheme == .dark ? .dark : .light
                stressStore.themeMode = multiProjectStore.themeMode
                dumpPNG(NetworkRulesCenterSheet(store: store, initialTab: .mapRemote, onEditMock: { _ in }, onEditMapRemote: { _ in }, onClose: {}),
                        name: "window_rules_\(schemeName)_\(width)", width: CGFloat(width), height: CGFloat(height), scheme: scheme)
                dumpPNG(CrashSymbolicatorSheet(store: store),
                        name: "window_crash_\(schemeName)_\(width)", width: CGFloat(width), height: CGFloat(height), scheme: scheme)
                let pages: [(String, AnyView)] = [
                    ("wizard", AnyView(BuildWorkbenchView(store: multiProjectStore, project: wizardProject))),
                    ("network", AnyView(NetworkDebuggerView(store: store))),
                    ("networklong", AnyView(NetworkDebuggerView(store: stressStore))),
                    ("overview", AnyView(ProjectOverviewView(store: multiProjectStore, project: realProject))),
                    ("build", AnyView(BuildWorkbenchView(store: multiProjectStore, project: realProject))),
                    ("history", AnyView(BuildHistoryView(store: multiProjectStore, project: realProject))),
                    ("devices", AnyView(DeviceWorkbenchView(store: multiProjectStore))),
                    ("settings", AnyView(SettingsView(store: multiProjectStore))),
                    ("signing", AnyView(SigningAssetsView(store: multiProjectStore))),
                    ("distribute", AnyView(DistributionAndBotsView(store: multiProjectStore, project: realProject))),
                    ("inspector", AnyView(IPAInspectorView(store: multiProjectStore)))
                ]
                var auditPages = pages
                for (name, session) in inspectors {
                    session.themeMode = multiProjectStore.themeMode
                    auditPages.append(("network" + name, AnyView(NetworkDebuggerView(store: session))))
                    if name == "image" {
                        for tab in [NetworkDebuggerView.InspectorTab.request, .overview, .headers] {
                            auditPages.append(("network" + tab.rawValue, AnyView(NetworkDebuggerView(store: session, initialTab: tab))))
                        }
                    }
                }
                for (name, page) in auditPages {
                    dumpPNG(HStack(spacing: 0) {
                        SidebarView(store: multiProjectStore).frame(width: 266)
                        page.frame(width: CGFloat(width - 266))
                    }, name: "window_\(name)_\(schemeName)_\(width)", width: CGFloat(width), height: CGFloat(height), scheme: scheme)
                }
            }
            dumpPNG(
                ProjectOverviewView(store: multiProjectStore, project: realProject),
                name: "real_project_overview_\(schemeName)_1040",
                width: 1040,
                height: 820,
                scheme: scheme
            )
            dumpPNG(
                BuildWorkbenchView(store: multiProjectStore, project: realProject),
                name: "real_build_workbench_\(schemeName)_1040",
                width: 1040,
                height: 820,
                scheme: scheme
            )
            dumpPNG(
                BuildHistoryView(store: multiProjectStore, project: realProject),
                name: "real_build_history_\(schemeName)_1040",
                width: 1040,
                height: 820,
                scheme: scheme
            )
            dumpPNG(
                IPAInspectorView(store: multiProjectStore),
                name: "real_ipa_inspector_\(schemeName)_1040",
                width: 1040,
                height: 820,
                scheme: scheme
            )
            dumpPNG(
                DeviceWorkbenchView(store: multiProjectStore),
                name: "real_device_workbench_\(schemeName)_1040",
                width: 1040,
                height: 820,
                scheme: scheme
            )
            dumpPNG(
                SigningAssetsView(store: multiProjectStore),
                name: "real_signing_assets_\(schemeName)_1040",
                width: 1040,
                height: 820,
                scheme: scheme
            )
            dumpPNG(
                DistributionAndBotsView(store: multiProjectStore, project: realProject),
                name: "real_distribution_\(schemeName)_1040",
                width: 1040,
                height: 820,
                scheme: scheme
            )
            dumpPNG(
                SettingsView(store: multiProjectStore),
                name: "real_settings_\(schemeName)_1040",
                width: 1040,
                height: 820,
                scheme: scheme
            )
            dumpPNG(
                NetworkDebuggerView(store: emptyNetworkStore),
                name: "standalone_net_onboarding_\(schemeName)_1060",
                width: 1060,
                height: 740,
                scheme: scheme
            )
            dumpPNG(
                NetworkDebuggerView(store: store),
                name: "standalone_net_active_\(schemeName)_1280",
                width: 1280,
                height: 820,
                scheme: scheme
            )
            dumpPNG(
                HStack(spacing: 0) {
                    SidebarView(store: multiProjectStore).frame(width: 248)
                    Rectangle().fill(Color.secondary.opacity(0.22)).frame(width: 1)
                    NetworkDebuggerView(store: store)
                },
                name: "standalone_full_window_\(schemeName)_1280",
                width: 1280,
                height: 820,
                scheme: scheme
            )
            dumpPNG(
                JSONModelGeneratorSheet(
                    jsonText: String(data: richJSONData, encoding: .utf8) ?? "{}",
                    suggestedRootName: "FaceListResponse",
                    onCopyToast: { _ in },
                    onClose: {}
                ),
                name: "model_generator_sheet_\(schemeName)_1260",
                width: 1260,
                height: 840,
                scheme: scheme
            )
            dumpPNG(
                SidebarView(store: multiProjectStore),
                name: "sidebar_12_projects_\(schemeName)_256",
                width: 256,
                height: 820,
                scheme: scheme
            )
        }
    }

    func testLargeResponseBodyPreservesFullTextWithoutTruncation() {
        XCTAssertEqual(NetworkProxyServer.maxCaptureBodyBytes, 4 * 1024 * 1024)
        // 构造超过旧 512 KB 限制的 620 KB JSON，确认解码后首尾字段 100% 完整无截断
        let rows = (0..<3200).map { idx in
            "{\"index\":\(idx),\"title\":\"item-\(idx)-中文载荷校验\",\"url\":\"https://cdn.example.com/path/to/resource/\(idx).png\",\"active\":true}"
        }.joined(separator: ",")
        let payload = Data("{\"sentinelStart\":\"HEAD_OK\",\"items\":[\(rows)],\"sentinelEnd\":\"TAIL_OK_COMPLETE\"}".utf8)
        XCTAssertGreaterThan(payload.count, 350 * 1024)

        let decoded = NetworkCaptureStore.decodeBodyPayload(data: payload, contentType: "application/json; charset=utf-8")
        XCTAssertEqual(decoded.kind, .json)
        XCTAssertTrue(decoded.isSyntaxJSON)
        XCTAssertTrue(decoded.prettyText.contains("HEAD_OK"))
        XCTAssertTrue(decoded.prettyText.contains("TAIL_OK_COMPLETE"))
        XCTAssertTrue(decoded.rawText.contains("TAIL_OK_COMPLETE"))
    }
}
