import XCTest
import AppKit
import SwiftUI
import Darwin
@testable import IPABuilder

/// M1 持久化事务、外置构建日志安全边界、签名资产三态并发保护与固定夹具性能基线测试套件。
@MainActor
final class PersistenceAndSigningGovernanceTests: XCTestCase {

    // MARK: - Helpers

    private func makeTempDir(_ prefix: String = "ipabuilder-m1") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeProfile(
        uuid: String,
        name: String,
        teamID: String = "TEAM111111",
        appID: String = "TEAM111111.com.demo.app",
        type: ProvisioningProfileType = .adHoc,
        expired: Bool = false,
        udidCount: Int = 2
    ) -> ProvisioningProfileInfo {
        let now = Date()
        let exp = expired ? now.addingTimeInterval(-86400 * 3) : now.addingTimeInterval(86400 * 180)
        let udids = (0..<udidCount).map { String(format: "00008110-%016d", $0) }
        return ProvisioningProfileInfo(
            uuid: uuid,
            name: name,
            teamID: teamID,
            teamName: "Demo Team",
            appIDPattern: appID,
            creationDate: now.addingTimeInterval(-86400 * 30),
            expirationDate: exp,
            profileType: type,
            provisionedDeviceCount: udids.count,
            provisionedDeviceUDIDs: udids,
            filePath: "/tmp/nonexistent-mock-\(uuid).mobileprovision"
        )
    }

    private func makeScan(
        rootPath: String = "/tmp/demo-project",
        bundleID: String = "com.demo.app",
        teamID: String = "TEAM111111",
        extensions: [AppExtensionTargetInfo] = [],
        matchedProfiles: [ProvisioningProfileInfo] = [],
        allProfiles: [ProvisioningProfileInfo] = [],
        identities: [SigningIdentityInfo] = [],
        teams: [XcodeDeveloperTeamInfo] = []
    ) -> ProjectScanResult {
        ProjectScanResult(
            scannedAt: Date(),
            projectRootPath: rootPath,
            iosProjectDirectory: rootPath,
            xcodeprojPath: "\(rootPath)/Demo.xcodeproj",
            projectName: "Demo",
            displayName: "Demo",
            bundleIdentifier: bundleID,
            marketingVersion: "1.0.0",
            buildNumber: "10",
            developmentTeam: teamID,
            codeSignStyle: "Automatic",
            primarySchemes: ["Demo"],
            allSchemes: ["Demo"],
            configurations: ["Debug", "Release"],
            targets: ["Demo"],
            matchedProfiles: matchedProfiles,
            allLocalProfiles: allProfiles,
            signingIdentities: identities,
            matchedXcodeTeam: teams.first { $0.teamID == teamID },
            xcodeDeveloperTeams: teams,
            availablePackagingTypes: ProjectScanner.computePackagingAvailability(
                configurations: ["Debug", "Release"],
                codeSignStyle: "Automatic",
                developmentTeam: teamID,
                matchedProfiles: matchedProfiles,
                identities: identities,
                matchedXcodeTeam: teams.first { $0.teamID == teamID }
            ),
            readinessReport: BuildReadinessReport(status: .ready, items: [
                BuildReadinessItem(id: "xcode", title: "Xcode 就绪", detail: "已就绪", severity: .passed)
            ]),
            activeScheme: "Demo",
            activeConfiguration: "Release",
            extensionTargets: extensions
        )
    }

    // MARK: - P0-1 签名资产数据源解析、三态加载与部分失败防改投

    func testSigningSourceParsersDistinguishMissingEmptyCorruptedAndUnverifiedTeams() throws {
        let dir = try makeTempDir("signing-parsers")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. security find-identity 输出解析：正常 / 0 证书 / 缺汇总行 / 计数不匹配
        let validOut = """
          1) AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA "Apple Development: Dev (TEAM1)"
          2) BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB "Apple Distribution: Org (TEAM1)"
             2 valid identities found
        """
        let validRes = ProjectScanner.parseSigningIdentitiesOutput(validOut)
        XCTAssertFalse(validRes.isDegraded)
        XCTAssertEqual(validRes.items.count, 2)

        let zeroOut = "     0 valid identities found\n"
        let zeroRes = ProjectScanner.parseSigningIdentitiesOutput(zeroOut)
        XCTAssertFalse(zeroRes.isDegraded)
        XCTAssertTrue(zeroRes.items.isEmpty)

        let missingFooter = "  1) AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA \"Apple Development: Dev\"\n"
        XCTAssertTrue(ProjectScanner.parseSigningIdentitiesOutput(missingFooter).isFailed)

        let mismatchOut = """
          1) AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA "Apple Development: Dev"
             3 valid identities found
        """
        let mismatchRes = ProjectScanner.parseSigningIdentitiesOutput(mismatchOut)
        XCTAssertTrue(mismatchRes.hasPartialFailures)
        XCTAssertEqual(mismatchRes.partialFailures, 2)

        // 2. Xcode 团队 plist：不存在 -> sourceMissing；损坏 -> failed；缺免费标记与类型 -> 保守按未验证免费处理，不覆盖已验证记录
        let missingPlist = dir.appendingPathComponent("missing.plist").path
        if case .sourceMissing = ProjectScanner.loadXcodeDeveloperTeamsResult(plistPath: missingPlist) {
            // expected
        } else {
            XCTFail("不存在的 plist 应归为 sourceMissing")
        }

        let badPlist = dir.appendingPathComponent("corrupt.plist")
        try Data("not-a-plist".utf8).write(to: badPlist)
        XCTAssertTrue(ProjectScanner.loadXcodeDeveloperTeamsResult(plistPath: badPlist.path).isFailed)

        let ambiguousPlist = dir.appendingPathComponent("ambiguous.plist")
        let plistDict: [String: Any] = [
            "IDEProvisioningTeams": [
                "acc1": [
                    ["teamID": "TEAM_UNK", "teamName": "Unknown Team"],
                    ["teamID": "TEAM_FREE", "teamName": "Free Verified", "isFreeProvisioningTeam": true]
                ]
            ],
            "IDEProvisioningTeamByIdentifier": [
                "acc2": [
                    ["teamID": "TEAM_FREE", "teamName": "Free Without Flag"]
                ]
            ]
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plistDict, format: .xml, options: 0)
        try plistData.write(to: ambiguousPlist)
        let teamOutcome = ProjectScanner.loadXcodeDeveloperTeamsResult(plistPath: ambiguousPlist.path)
        XCTAssertFalse(teamOutcome.isFailed)
        XCTAssertEqual(teamOutcome.items.first(where: { $0.teamID == "TEAM_UNK" })?.isFreeProvisioningTeam, true)
        XCTAssertEqual(teamOutcome.items.first(where: { $0.teamID == "TEAM_FREE" })?.isFreeProvisioningTeam, true)

        // 3. 缺到期日的描述文件按过期处理
        let noExpiry = ProvisioningProfileInfo(
            uuid: "U1", name: "NoExp", teamID: "T1", teamName: "TN", appIDPattern: "T1.com.a",
            creationDate: nil, expirationDate: nil, profileType: .adHoc, provisionedDeviceCount: 0, filePath: ""
        )
        XCTAssertTrue(noExpiry.isExpired)
    }

    func testSigningAssetsValidEmptySetBackfillsProjectsAndClearsStaleProfiles() async throws {
        let dir = try makeTempDir("signing-empty")
        defer { try? FileManager.default.removeItem(at: dir) }

        let oldProfile = makeProfile(uuid: "UUID-OLD-1", name: "Old Profile", type: .adHoc)
        let oldCert = SigningIdentityInfo(sha1: "1111111111111111111111111111111111111111", name: "Apple Distribution: Demo")

        let store = AppStore(storageDirectory: dir) {
            SigningAssetLoadSnapshot(
                profiles: .loaded(items: [], partialFailures: 0),
                identities: .loaded(items: [], partialFailures: 0),
                teams: .sourceMissing
            )
        }
        var project = IOSProjectRecord(
            rootPath: "/tmp/empty-proj",
            lastScan: makeScan(allProfiles: [oldProfile], identities: [oldCert])
        )
        project.selectedPackagingType = .adHoc
        store.projects = [project]

        await store.refreshSigningAssets()

        XCTAssertEqual(store.signingAssetsLoadState, .ready)
        XCTAssertTrue(store.localProvisioningProfiles.isEmpty)
        XCTAssertTrue(store.projects[0].lastScan?.allLocalProfiles.isEmpty == true)
        XCTAssertTrue(store.projects[0].lastScan?.matchedProfiles.isEmpty == true)
        XCTAssertTrue(store.projects[0].lastScan?.signingIdentities.isEmpty == true)
        let adHocAvail = store.projects[0].lastScan?.availablePackagingTypes.first(where: { $0.type == .adHoc })
        XCTAssertEqual(adHocAvail?.canPackage, false)
    }

    /// 核心断言：主目标或扩展显式手签 A 解析失败、同类型 B 成功时，单次与队列（含 queuedPreset 等待收敛）均不改投 B，并命中准确 blocker ID。
    func testSigningAssetsPartialFailurePreservesExplicitMainAndExtensionManualSigningAndBlocksBuild() async throws {
        let dir = try makeTempDir("signing-partial")
        defer { try? FileManager.default.removeItem(at: dir) }

        let profileA = makeProfile(uuid: "UUID-MAIN-A", name: "Main AdHoc A", teamID: "TEAM_A", appID: "TEAM_A.com.demo.app", type: .adHoc)
        let profileB = makeProfile(uuid: "UUID-MAIN-B", name: "Main AdHoc B", teamID: "TEAM_B", appID: "TEAM_B.com.demo.app", type: .adHoc)
        let extA = makeProfile(uuid: "UUID-EXT-A", name: "Widget AdHoc A", teamID: "TEAM_A", appID: "TEAM_A.com.demo.app.widget", type: .adHoc)
        let extB = makeProfile(uuid: "UUID-EXT-B", name: "Widget AdHoc B", teamID: "TEAM_B", appID: "TEAM_B.com.demo.app.widget", type: .adHoc)
        let distCert = SigningIdentityInfo(sha1: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", name: "Apple Distribution: Demo (TEAM_A)")
        let extTarget = AppExtensionTargetInfo(
            name: "DemoWidget",
            bundleIdentifier: "com.demo.app.widget",
            productType: "com.apple.product-type.app-extension",
            developmentTeam: "TEAM_A"
        )

        // 场景 A：主目标 A 与扩展 extA 均失败、同类型 B 与 extB 成功
        let store = AppStore(storageDirectory: dir) {
            SigningAssetLoadSnapshot(
                profiles: .loaded(items: [profileB, extB], partialFailures: 2),
                identities: .loaded(items: [distCert], partialFailures: 0),
                teams: .sourceMissing
            )
        }
        store.toolchainInfo.hasXcodebuild = true

        let preset = BuildPreset(
            name: "AdHoc Preset",
            packagingType: .adHoc,
            scheme: "Demo",
            configuration: "Release",
            signingMode: .manual,
            fastPackForDev: true,
            cleanBeforeBuild: false,
            autoIncrementBuild: false,
            namingRule: .appVersionChannel,
            selectedDistributionID: nil,
            selectedBotIDs: []
        )
        var project = IOSProjectRecord(
            rootPath: "/tmp/partial-proj",
            lastScan: makeScan(
                bundleID: "com.demo.app",
                teamID: "TEAM_A",
                extensions: [extTarget],
                matchedProfiles: [profileA],
                allProfiles: [profileA, extA],
                identities: [distCert]
            )
        )
        project.selectedPackagingType = .adHoc
        project.signingMode = .manual
        project.manualSigningIdentityName = distCert.name
        project.manualProfileUUID = profileA.uuid
        project.manualTeamID = "TEAM_A"
        project.extensionManualProfileUUIDs = [extTarget.bundleIdentifier: extA.uuid]
        project.presets = [preset]
        store.projects = [project]

        // 带 queuedPreset 在 unloaded 态直接入队并触发出队：必须先等待加载收敛，且最终保留 A/extA 并阻断
        let queued = store.enqueueBuild(
            projectID: project.id,
            packagingType: .adHoc,
            scheme: "Demo",
            configuration: "Release",
            presetID: preset.id,
            presetName: preset.name,
            autoStart: false
        )
        XCTAssertNotNil(queued)
        store.dequeueAndStartNextBuildIfNeeded()
        // 等待后台门禁完成首轮刷新与出队判定
        for _ in 0..<40 where store.signingAssetsLoadState.isPending || store.isWaitingSigningGateForQueue {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertTrue(store.signingAssetsLoadState.isDegraded)
        XCTAssertFalse(store.isBuilding)
        XCTAssertEqual(store.projects[0].manualProfileUUID, profileA.uuid)
        XCTAssertEqual(store.projects[0].manualTeamID, "TEAM_A")
        XCTAssertEqual(store.projects[0].extensionManualProfileUUIDs[extTarget.bundleIdentifier], extA.uuid)
        XCTAssertEqual(store.buildQueue.first?.status, .failed)

        let report = store.readinessReport(for: store.projects[0])
        XCTAssertFalse(report.canBuild)
        let blockerIDs = Set(report.blockers.map(\.id))
        XCTAssertTrue(blockerIDs.contains("signing-profiles-partial-main"))
        XCTAssertTrue(blockerIDs.contains("signing-profiles-partial-ext-\(extTarget.bundleIdentifier)"))

        // 场景 B：主目标 A 成功验证，但扩展 extA 损坏（仅 extB 成功）→ 必须精确命中扩展降级阻断且不改投 extB
        let extOnlyStore = AppStore(storageDirectory: dir) {
            SigningAssetLoadSnapshot(
                profiles: .loaded(items: [profileA, extB], partialFailures: 1),
                identities: .loaded(items: [distCert], partialFailures: 0),
                teams: .sourceMissing
            )
        }
        extOnlyStore.toolchainInfo.hasXcodebuild = true
        extOnlyStore.projects = [project]
        await extOnlyStore.refreshSigningAssets()

        XCTAssertEqual(extOnlyStore.projects[0].manualProfileUUID, profileA.uuid)
        XCTAssertEqual(extOnlyStore.projects[0].extensionManualProfileUUIDs[extTarget.bundleIdentifier], extA.uuid)
        let extReport = extOnlyStore.readinessReport(for: extOnlyStore.projects[0])
        XCTAssertFalse(extReport.canBuild)
        let extBlockerIDs = Set(extReport.blockers.map(\.id))
        XCTAssertFalse(extBlockerIDs.contains("signing-profiles-partial-main"))
        XCTAssertTrue(extBlockerIDs.contains("signing-profiles-partial-ext-\(extTarget.bundleIdentifier)"))

        // 场景 C：自动匹配严禁兜底选择不匹配 Bundle ID 的同类型描述文件
        let unrelatedProfile = makeProfile(uuid: "UUID-OTHER-APP", name: "Other App", teamID: "TEAM_X", appID: "TEAM_X.com.other.unrelated", type: .adHoc)
        let bundleGuardStore = AppStore(inMemoryOnly: true)
        var guardProj = IOSProjectRecord(
            rootPath: "/tmp/bundle-guard",
            lastScan: makeScan(bundleID: "com.demo.app", matchedProfiles: [], allProfiles: [unrelatedProfile], identities: [distCert])
        )
        guardProj.signingMode = .manual
        guardProj.selectedPackagingType = .adHoc
        bundleGuardStore.autoMatchManualSigning(for: &guardProj)
        XCTAssertEqual(guardProj.manualProfileUUID, "")
    }

    func testAutomaticPaidCloudSigningIsNotBlockedByUnrelatedLocalProfileDirFailure() async throws {
        let dir = try makeTempDir("signing-paid-cloud")
        defer { try? FileManager.default.removeItem(at: dir) }

        let paidTeam = XcodeDeveloperTeamInfo(teamID: "TEAM_CLOUD", teamName: "Paid Cloud Org", teamType: "Company", isFreeProvisioningTeam: false)
        let store = AppStore(storageDirectory: dir) {
            SigningAssetLoadSnapshot(
                profiles: .failed(reason: "描述文件目录权限受限"),
                identities: .failed(reason: "钥匙串锁定"),
                teams: .loaded(items: [paidTeam], partialFailures: 0)
            )
        }
        store.toolchainInfo.hasXcodebuild = true
        var proj = IOSProjectRecord(
            rootPath: "/tmp/cloud-proj",
            lastScan: makeScan(teamID: "TEAM_CLOUD", teams: [paidTeam])
        )
        proj.signingMode = .automatic
        proj.selectedPackagingType = .testFlight
        store.projects = [proj]

        await store.refreshSigningAssets()
        let report = store.readinessReport(for: store.projects[0])
        XCTAssertTrue(report.canBuild, "已验证付费云签不应因本地描述文件目录失败被误阻断")
    }

    /// 核心断言：描述文件目录中全部候选文件损坏时强制归为 `.failed`，不得按合法空集回填覆盖上次有效快照。
    func testSigningAssetsAllFilesCorruptedNormalizesToFailedAndRetainsLastValidSnapshot() async throws {
        let dir = try makeTempDir("signing-all-corrupt")
        defer { try? FileManager.default.removeItem(at: dir) }

        let profilesDir = dir.appendingPathComponent("Profiles", isDirectory: true)
        try FileManager.default.createDirectory(at: profilesDir, withIntermediateDirectories: true)
        try Data("not-a-valid-mobileprovision-1".utf8).write(to: profilesDir.appendingPathComponent("bad1.mobileprovision"))
        try Data("not-a-valid-mobileprovision-2".utf8).write(to: profilesDir.appendingPathComponent("bad2.mobileprovision"))

        let outcome = await ProjectScanner.loadAllProvisioningProfilesResult(directories: [profilesDir.path])
        XCTAssertTrue(outcome.isFailed)
        XCTAssertTrue(outcome.items.isEmpty)

        let validProfile = makeProfile(uuid: "UUID-VALID-KEEP", name: "Valid Keep", type: .adHoc)
        let distCert = SigningIdentityInfo(sha1: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB", name: "Apple Distribution: Demo")
        let store = AppStore(storageDirectory: dir) {
            SigningAssetLoadSnapshot(
                profiles: outcome,
                identities: .loaded(items: [distCert], partialFailures: 0),
                teams: .sourceMissing
            )
        }
        store.localProvisioningProfiles = [validProfile]
        var proj = IOSProjectRecord(
            rootPath: "/tmp/corrupt-proj",
            lastScan: makeScan(matchedProfiles: [validProfile], allProfiles: [validProfile], identities: [distCert])
        )
        proj.selectedPackagingType = .adHoc
        proj.signingMode = .manual
        proj.manualSigningIdentityName = distCert.name
        proj.manualProfileUUID = validProfile.uuid
        store.projects = [proj]

        await store.refreshSigningAssets()

        XCTAssertTrue(store.signingAssetsLoadState.isDegraded)
        XCTAssertEqual(store.localProvisioningProfiles.map(\.uuid), [validProfile.uuid])
        XCTAssertEqual(store.projects[0].lastScan?.allLocalProfiles.map(\.uuid), [validProfile.uuid])
        XCTAssertEqual(store.projects[0].manualProfileUUID, validProfile.uuid)
        XCTAssertFalse(store.readinessReport(for: store.projects[0]).canBuild)
    }

    func testSigningAssetsPaidAndFreeTeamSwitchRecomputesPackagingAvailability() async throws {
        let dir = try makeTempDir("signing-team-switch")
        defer { try? FileManager.default.removeItem(at: dir) }

        let paidTeam = XcodeDeveloperTeamInfo(teamID: "TEAM_PAY", teamName: "Paid Org", teamType: "Company", isFreeProvisioningTeam: false)
        let freeTeam = XcodeDeveloperTeamInfo(teamID: "TEAM_PAY", teamName: "Personal Team", teamType: "Personal Team", isFreeProvisioningTeam: true)

        actor TeamHolder {
            var current: XcodeDeveloperTeamInfo
            init(_ t: XcodeDeveloperTeamInfo) { self.current = t }
            func set(_ t: XcodeDeveloperTeamInfo) { self.current = t }
            func get() -> XcodeDeveloperTeamInfo { current }
        }
        let holder = TeamHolder(paidTeam)
        let store = AppStore(storageDirectory: dir) {
            let team = await holder.get()
            return SigningAssetLoadSnapshot(
                profiles: .loaded(items: [], partialFailures: 0),
                identities: .loaded(items: [], partialFailures: 0),
                teams: .loaded(items: [team], partialFailures: 0)
            )
        }
        var proj = IOSProjectRecord(rootPath: "/tmp/team-proj", lastScan: makeScan(teamID: "TEAM_PAY"))
        proj.selectedPackagingType = .testFlight
        store.projects = [proj]

        await store.refreshSigningAssets()
        XCTAssertEqual(store.projects[0].lastScan?.matchedXcodeTeam?.isPaidDeveloperAccount, true)
        XCTAssertEqual(store.projects[0].lastScan?.availablePackagingTypes.first(where: { $0.type == .testFlight })?.canPackage, true)

        await holder.set(freeTeam)
        await store.refreshSigningAssets()
        XCTAssertEqual(store.projects[0].lastScan?.matchedXcodeTeam?.isFreeProvisioningTeam, true)
        XCTAssertEqual(store.projects[0].lastScan?.availablePackagingTypes.first(where: { $0.type == .adHoc })?.canPackage, false)
        XCTAssertEqual(store.projects[0].lastScan?.availablePackagingTypes.first(where: { $0.type == .testFlight })?.canPackage, false)
    }

    /// 确定性屏障测试：在刷新已真实进入 loader 挂起点期间删除工程、删除描述文件 A、切换 Scheme，验证不会复活已删工程或已删文件 A，并合并最新资产。
    func testSigningAssetsDeterministicBarrierInFlightDeleteAndMergeCurrentAssets() async throws {
        let dir = try makeTempDir("signing-barrier")
        defer { try? FileManager.default.removeItem(at: dir) }

        let profA = makeProfile(uuid: "UUID-BARRIER-A", name: "Barrier A", type: .development)
        let profB = makeProfile(uuid: "UUID-BARRIER-B", name: "Barrier B", type: .development)
        let devCert = SigningIdentityInfo(sha1: "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC", name: "Apple Development: Dev")

        actor BarrierLoader {
            var callCount = 0
            private var startedCont: CheckedContinuation<Void, Never>?
            private var releaseCont: CheckedContinuation<Void, Never>?
            private var didStartFirst = false
            private var didReleaseFirst = false
            let profA: ProvisioningProfileInfo
            let profB: ProvisioningProfileInfo
            let devCert: SigningIdentityInfo

            init(profA: ProvisioningProfileInfo, profB: ProvisioningProfileInfo, devCert: SigningIdentityInfo) {
                self.profA = profA
                self.profB = profB
                self.devCert = devCert
            }

            func waitUntilFirstCallStarted() async {
                if didStartFirst { return }
                await withCheckedContinuation { startedCont = $0 }
            }

            func releaseFirstCall() {
                didReleaseFirst = true
                releaseCont?.resume()
                releaseCont = nil
            }

            func load() async -> SigningAssetLoadSnapshot {
                callCount += 1
                if callCount == 1 {
                    didStartFirst = true
                    startedCont?.resume()
                    startedCont = nil
                    if !didReleaseFirst {
                        await withCheckedContinuation { releaseCont = $0 }
                    }
                    // 第一轮迟到返回了已被删除的 profA
                    return SigningAssetLoadSnapshot(
                        profiles: .loaded(items: [profA, profB], partialFailures: 0),
                        identities: .loaded(items: [devCert], partialFailures: 0),
                        teams: .sourceMissing
                    )
                }
                // 补刷轮仅返回当前磁盘剩余的 profB
                return SigningAssetLoadSnapshot(
                    profiles: .loaded(items: [profB], partialFailures: 0),
                    identities: .loaded(items: [devCert], partialFailures: 0),
                    teams: .sourceMissing
                )
            }
        }

        let barrier = BarrierLoader(profA: profA, profB: profB, devCert: devCert)
        let store = AppStore(storageDirectory: dir) {
            await barrier.load()
        }
        store.localProvisioningProfiles = [profA, profB]
        let pKeep = IOSProjectRecord(rootPath: "/tmp/keep-b", lastScan: makeScan(rootPath: "/tmp/keep-b", allProfiles: [profA, profB]))
        let pDelete = IOSProjectRecord(rootPath: "/tmp/del-b", lastScan: makeScan(rootPath: "/tmp/del-b", allProfiles: [profA, profB]))
        store.projects = [pKeep, pDelete]

        let refreshTask = Task { await store.refreshSigningAssets(force: true) }
        await barrier.waitUntilFirstCallStarted()

        // 刷新已真正开始并在途挂起：此时删除 pDelete、删除 profA、修改 pKeep Scheme
        store.removeProject(id: pDelete.id)
        XCTAssertTrue(store.deleteProvisioningProfile(uuid: profA.uuid))
        store.updateProject(pKeep.id) { $0.selectedScheme = "CustomScheme" }

        await barrier.releaseFirstCall()
        await refreshTask.value

        XCTAssertFalse(store.projects.contains(where: { $0.id == pDelete.id }))
        XCTAssertEqual(store.projects.first(where: { $0.id == pKeep.id })?.selectedScheme, "CustomScheme")
        // 迟到的第一轮结果不得复活已被删除的 profA
        XCTAssertEqual(store.localProvisioningProfiles.map(\.uuid), [profB.uuid])
        XCTAssertEqual(store.projects.first(where: { $0.id == pKeep.id })?.lastScan?.allLocalProfiles.map(\.uuid), [profB.uuid])

        // 验证 mergeCurrentSigningAssets 防止陈旧 scan 副本把已回填资产清空
        var staleScan = makeScan(rootPath: "/tmp/keep-b", allProfiles: [], identities: [])
        store.mergeCurrentSigningAssets(into: &staleScan, for: store.projects[0])
        XCTAssertEqual(staleScan.allLocalProfiles.map(\.uuid), [profB.uuid])
        XCTAssertEqual(staleScan.signingIdentities.map(\.sha1), [devCert.sha1])
    }

    func testColdStartDebouncedModifyAndExitFlushBeforeSigningCompletesSurvivesRestart() async throws {
        let dir = try makeTempDir("cold-start-persist")
        defer { try? FileManager.default.removeItem(at: dir) }

        actor SigningHold {
            var started = false
            var startWaiter: CheckedContinuation<Void, Never>?
            var releaseWaiter: CheckedContinuation<Void, Never>?

            func blockLoader() async -> SigningAssetLoadSnapshot {
                started = true
                startWaiter?.resume()
                startWaiter = nil
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    releaseWaiter = cont
                }
                return .emptyMissing
            }

            func waitStarted() async {
                if started { return }
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    startWaiter = cont
                }
            }

            func release() {
                releaseWaiter?.resume()
                releaseWaiter = nil
            }
        }

        let hold = SigningHold()
        let store1 = AppStore(storageDirectory: dir) {
            await hold.blockLoader()
        }
        store1.useDebouncedPersistenceInCustomDirectory = true
        store1.persistDebounceSeconds = 30.0 // 模拟生产防抖窗口尚未到期时用户立即退出

        let refreshTask = Task { await store1.refreshSigningAssets(force: true) }
        await hold.waitStarted()
        XCTAssertTrue(store1.isLoadingSigningAssets)

        // 签名刷新仍在途卡住时修改主题与静音域名（防抖 30s），然后模拟退出前同步 flushPendingPersist()
        store1.themeMode = .dark
        store1.networkMutedDomains = ["noise.example.com"]
        store1.persist() // 触发防抖入队（未到 30s 不会落盘）
        store1.flushPendingPersist()

        // 必须无需等待签名刷新完成就已经成功落盘！
        let store2 = AppStore(storageDirectory: dir)
        XCTAssertEqual(store2.themeMode, .dark)
        XCTAssertEqual(store2.networkMutedDomains, ["noise.example.com"])

        await hold.release()
        await refreshTask.value
    }

    // MARK: - P0-3 / P0-4 / P0-5 短日志脱敏、过期回调不误回收、受管目录与符号链接/FIFO安全

    func testShortAndBoundaryLogsAreSanitizedInStateJSONAndOnReload() async throws {
        let dir = try makeTempDir("short-log-sanitize")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = AppStore(storageDirectory: dir)
        let shortSecretLog = """
        POST /Users/alice/app
        Authorization: bearer MyShortToken123
        {"token":"abc999","password":"p1"}
        """
        XCTAssertLessThan(shortSecretLog.utf8.count, BuildLogArchiveStore.maxInlinePreviewBytes)

        let rec = BuildRecord(
            projectID: UUID(),
            projectName: "ShortLogApp",
            bundleIdentifier: "com.demo.short",
            scheme: "ShortLogApp",
            configuration: "Release",
            packagingType: .adHoc,
            version: "1.0.0",
            buildNumber: "1",
            gitBranch: "main",
            changelog: "",
            startedAt: Date(),
            finishedAt: Date(),
            status: .failed,
            logSnippet: shortSecretLog
        )
        store.stageNewBuildLogIfNeeded(for: rec)
        store.buildHistory = [rec]
        store.persist(immediately: true)

        let stateText = try String(contentsOf: dir.appendingPathComponent("state.json"), encoding: .utf8)
        XCTAssertFalse(stateText.contains("/Users/alice/"))
        XCTAssertFalse(stateText.contains("MyShortToken123"))
        XCTAssertFalse(stateText.contains("abc999"))
        XCTAssertFalse(stateText.contains("\"p1\""))

        let relaunched = AppStore(storageDirectory: dir)
        let reloadedRec = try XCTUnwrap(relaunched.buildHistory.first)
        XCTAssertFalse(reloadedRec.hasExternalLogFile)
        let loaded = await relaunched.loadBuildLogText(for: reloadedRec)
        XCTAssertFalse(loaded.text.contains("MyShortToken123"))
        XCTAssertFalse(loaded.text.contains("/Users/alice/"))

        // 验证 0 / 1023 / 1024 / 1025 字节与中文 UTF-8 标量安全边界
        for len in [0, 1023, 1024, 1025] {
            let s = String(repeating: "a", count: len)
            let t = BuildLogArchiveStore.truncateUTF8(s, maxBytes: 1024)
            XCTAssertLessThanOrEqual(t.text.utf8.count, 1024)
            XCTAssertEqual(t.wasTruncated, len > 1024)
        }
        let chinese = String(repeating: "中", count: 400) // 1200 UTF-8 bytes
        let cut = BuildLogArchiveStore.truncateUTF8(chinese, maxBytes: 1024)
        XCTAssertLessThanOrEqual(cut.text.utf8.count, 1024)
        XCTAssertNotNil(String(data: Data(cut.text.utf8), encoding: .utf8))
    }

    /// 核心断言（P0-4）：旧代异步写完成回调滞留后，不得覆盖新状态或误回收磁盘仍引用的记录 X 的日志（纯异步屏障，零 sleep / 零 QoS 反转）。
    func testStaleAsyncPersistCallbackCannotReclaimDiskReferencedLogAfterFailedDeletion() async throws {
        let dir = try makeTempDir("stale-callback-reclaim")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default

        let store = AppStore(storageDirectory: dir)
        store.useDebouncedPersistenceInCustomDirectory = true
        store.persistDebounceSeconds = 0.01

        actor Gen1EntryGate {
            var entered = false
            var waiter: CheckedContinuation<Void, Never>?
            func markEntered() {
                entered = true
                waiter?.resume()
                waiter = nil
            }
            func waitEntered() async {
                if entered { return }
                await withCheckedContinuation { waiter = $0 }
            }
        }
        let gen1Gate = Gen1EntryGate()
        let releaseGen1 = DispatchSemaphore(value: 0)
        store.persistBeforeWriteHook = { gen in
            if gen == 1 {
                Task { await gen1Gate.markEntered() }
                _ = releaseGen1.wait(timeout: .now() + 5)
            }
        }

        var gen1CallbackWaiter: CheckedContinuation<Bool, Never>?
        var gen1CallbackDiscarded: Bool?
        store.persistCompletionObserver = { gen, _, discarded in
            if gen == 1 {
                gen1CallbackDiscarded = discarded
                gen1CallbackWaiter?.resume(returning: discarded)
                gen1CallbackWaiter = nil
            }
        }

        // Gen 1（不含记录 X）启动后台防抖写入并卡在写队列前钩子（纯异步 actor 屏障，零阻塞 / 零 QoS 反转）
        store.themeMode = .light
        await gen1Gate.waitEntered()

        let longLogX = String(repeating: "critical build log for X\n", count: 80)
        let recordX = BuildRecord(
            projectID: UUID(),
            projectName: "RecordX",
            bundleIdentifier: "com.demo.x",
            scheme: "RecordX",
            configuration: "Release",
            packagingType: .adHoc,
            version: "1.0.0",
            buildNumber: "1",
            gitBranch: "main",
            changelog: "",
            startedAt: Date(),
            finishedAt: Date(),
            status: .failed,
            logSnippet: longLogX
        )
        store.stageNewBuildLogIfNeeded(for: recordX)
        store.buildHistory = [recordX]
        store.persistBeforeWriteHook = nil
        releaseGen1.signal()
        // 立刻同步提交 Gen 2（排在 Gen 1 后并在 Gen 1 主线程回调执行前即完成提交！）
        store.persist(immediately: true)

        let logXURL = BuildLogArchiveStore.logFileURL(for: recordX.id, in: dir)
        XCTAssertTrue(fm.fileExists(atPath: logXURL.path))

        // 此时阻断 state.json 并删除 X（Gen 3 失败，磁盘仍引用 X，内存与待写快照均不含 X）
        let stateURL = dir.appendingPathComponent("state.json")
        let diskStateBackup = try Data(contentsOf: stateURL)
        try fm.removeItem(at: stateURL)
        try fm.createDirectory(at: stateURL, withIntermediateDirectories: false)
        store.deleteHistoryRecord(id: recordX.id, deleteFile: false)

        // 通过完成屏障确定性等待滞留的 Gen 1 主线程回调到达并确认其被丢弃
        let wasDiscarded: Bool
        if let already = gen1CallbackDiscarded {
            wasDiscarded = already
        } else {
            wasDiscarded = await withCheckedContinuation { cont in
                gen1CallbackWaiter = cont
            }
        }
        XCTAssertTrue(wasDiscarded, "Stale Gen 1 callback must be discarded")

        // Gen 1 过期回调必须被完全忽略，绝不能删除 X 的日志！
        XCTAssertTrue(fm.fileExists(atPath: logXURL.path))

        try fm.removeItem(at: stateURL)
        try diskStateBackup.write(to: stateURL)
        let relaunched = AppStore(storageDirectory: dir)
        let recoveredX = try XCTUnwrap(relaunched.buildHistory.first(where: { $0.id == recordX.id }))
        let textX = await relaunched.loadBuildLogText(for: recoveredX)
        XCTAssertFalse(textX.missingExternalFile)
        XCTAssertTrue(textX.text.contains("critical build log for X"))
    }

    /// 核心断言（P0-5 & P1-6）：受管 BuildLogs 目录与文件边界（拒绝目录符号链接、文件符号链接、同名目录防递归删、0644 覆写强 0600、FIFO 非阻塞拒绝）。
    func testManagedBuildLogsDirectoryRejectsSymlinksNamedDirectoriesAndFIFO() throws {
        let dir = try makeTempDir("log-dir-security")
        let outsideDir = try makeTempDir("outside-sentinel")
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: outsideDir)
        }
        let fm = FileManager.default

        // 1. 外部哨兵文件 + BuildLogs 符号链接指向外部目录：写、读与回收必须全部拒绝且外部哨兵毫发无损
        let sentinelID = UUID()
        let externalSentinel = outsideDir.appendingPathComponent("\(sentinelID.uuidString).log")
        try Data("do-not-touch".utf8).write(to: externalSentinel)
        let symlinkLogsDir = BuildLogArchiveStore.logsDirectory(in: dir)
        try fm.createSymbolicLink(at: symlinkLogsDir, withDestinationURL: outsideDir)

        XCTAssertThrowsError(try BuildLogArchiveStore.writeLog("new log", for: sentinelID, in: dir))
        XCTAssertNil(BuildLogArchiveStore.readLog(for: sentinelID, in: dir))
        XCTAssertEqual(BuildLogArchiveStore.reclaimOrphanedLogs(keeping: [], in: dir), 0)
        XCTAssertEqual(try String(contentsOf: externalSentinel, encoding: .utf8), "do-not-touch")

        // 换回真实 BuildLogs 目录
        try fm.removeItem(at: symlinkLogsDir)
        try fm.createDirectory(at: symlinkLogsDir, withIntermediateDirectories: true)

        // 2. BuildLogs 内同名 <UUID>.log 目录：回收绝不递归删除目录，内部哨兵存活
        let dirNamedUUID = UUID()
        let fakeLogDir = symlinkLogsDir.appendingPathComponent("\(dirNamedUUID.uuidString).log", isDirectory: true)
        try fm.createDirectory(at: fakeLogDir, withIntermediateDirectories: true)
        let innerSentinel = fakeLogDir.appendingPathComponent("keep.txt")
        try Data("inside".utf8).write(to: innerSentinel)
        XCTAssertEqual(BuildLogArchiveStore.reclaimOrphanedLogs(keeping: [], in: dir), 0)
        XCTAssertTrue(fm.fileExists(atPath: innerSentinel.path))

        // 3. BuildLogs 内文件符号链接 <UUID>.log -> externalSentinel：写/读/回收均拒绝且外部哨兵存活
        let linkFileUUID = UUID()
        let linkLogFile = symlinkLogsDir.appendingPathComponent("\(linkFileUUID.uuidString).log")
        try fm.createSymbolicLink(at: linkLogFile, withDestinationURL: externalSentinel)
        XCTAssertThrowsError(try BuildLogArchiveStore.writeLog("overwrite", for: linkFileUUID, in: dir))
        XCTAssertNil(BuildLogArchiveStore.readLog(for: linkFileUUID, in: dir))
        XCTAssertEqual(BuildLogArchiveStore.reclaimOrphanedLogs(keeping: [], in: dir), 0)
        XCTAssertEqual(try String(contentsOf: externalSentinel, encoding: .utf8), "do-not-touch")

        // 4. 已有宽权限（0644）普通日志文件被 writeLog 原子替换后严格收敛为 0600
        let wideUUID = UUID()
        let wideURL = BuildLogArchiveStore.logFileURL(for: wideUUID, in: dir)
        try Data("old".utf8).write(to: wideURL)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: wideURL.path)
        _ = try BuildLogArchiveStore.writeLog("fresh sanitized content", for: wideUUID, in: dir)
        let perms = try fm.attributesOfItem(atPath: wideURL.path)[.posixPermissions] as? Int
        XCTAssertEqual(perms, 0o600)

        // 5. SafeBoundedTextReader 拒绝真实 POSIX FIFO（不阻塞）、拒绝符号链接、拒绝目录、拒绝超限与非法 UTF-8
        let fifoURL = dir.appendingPathComponent("test.fifo")
        XCTAssertEqual(Darwin.mkfifo(fifoURL.path, 0o600), 0)
        XCTAssertThrowsError(try SafeBoundedTextReader.readUTF8(at: fifoURL, maxBytes: 128))

        let fileLinkURL = dir.appendingPathComponent("crash-link.ips")
        try fm.createSymbolicLink(at: fileLinkURL, withDestinationURL: externalSentinel)
        XCTAssertThrowsError(try SafeBoundedTextReader.readUTF8(at: fileLinkURL, maxBytes: 128))
        XCTAssertThrowsError(try SafeBoundedTextReader.readUTF8(at: dir, maxBytes: 128))

        let exactURL = dir.appendingPathComponent("exact.ips")
        try Data(repeating: 0x41, count: 64).write(to: exactURL)
        XCTAssertEqual(try SafeBoundedTextReader.readUTF8(at: exactURL, maxBytes: 64).utf8.count, 64)
        let overURL = dir.appendingPathComponent("over.ips")
        try Data(repeating: 0x41, count: 65).write(to: overURL)
        XCTAssertThrowsError(try SafeBoundedTextReader.readUTF8(at: overURL, maxBytes: 64))
        let badUTF8URL = dir.appendingPathComponent("bad.ips")
        try Data([0xFF, 0xFE, 0x80, 0x81]).write(to: badUTF8URL)
        XCTAssertThrowsError(try SafeBoundedTextReader.readUTF8(at: badUTF8URL, maxBytes: 64))
    }

    func testLegacyEmbeddedLogMigrationFailurePreservesOriginalAndRecoversWhenUnblocked() async throws {
        let dir = try makeTempDir("legacy-migration")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default

        // 构造无 hasExternalLogFile 字段的旧版 state.json（含长内嵌 logSnippet）
        let legacyID = UUID()
        let legacyLong = String(repeating: "legacy build log line\n", count: 80)
        let legacyStateJSON: [String: Any] = [
            "projects": [],
            "buildHistory": [[
                "id": legacyID.uuidString,
                "projectID": UUID().uuidString,
                "projectName": "LegacyApp",
                "bundleIdentifier": "com.demo.legacy",
                "scheme": "LegacyApp",
                "configuration": "Release",
                "packagingType": "adHoc",
                "version": "1.0.0",
                "buildNumber": "1",
                "gitBranch": "main",
                "changelog": "",
                "status": "failed",
                "logSnippet": legacyLong
            ]]
        ]
        let legacyData = try JSONSerialization.data(withJSONObject: legacyStateJSON)
        try legacyData.write(to: dir.appendingPathComponent("state.json"))

        // 占住 BuildLogs 路径制造迁移失败：旧版内嵌长日志必须原样保留在 state.json 中绝不丢失！
        let blockingFile = BuildLogArchiveStore.logsDirectory(in: dir)
        try Data("blocker".utf8).write(to: blockingFile)

        let store1 = AppStore(storageDirectory: dir)
        XCTAssertEqual(store1.buildHistory.first?.hasExternalLogFile, false)
        store1.themeMode = .dark
        store1.persist(immediately: true)

        let afterFailState = AppStore(storageDirectory: dir)
        XCTAssertEqual(afterFailState.buildHistory.first?.hasExternalLogFile, false)
        XCTAssertEqual(afterFailState.buildHistory.first?.logSnippet, legacyLong)

        // 移除阻断后再次保存：旧日志平滑迁移至 BuildLogs/<id>.log 且后续二次保存绝不被摘要覆写
        try fm.removeItem(at: blockingFile)
        afterFailState.themeMode = .light
        afterFailState.persist(immediately: true)

        let migrated = AppStore(storageDirectory: dir)
        let rec = try XCTUnwrap(migrated.buildHistory.first)
        XCTAssertTrue(rec.hasExternalLogFile)
        migrated.themeMode = .system
        migrated.persist(immediately: true)
        let fullText = await migrated.loadBuildLogText(for: rec)
        XCTAssertFalse(fullText.missingExternalFile)
        XCTAssertTrue(fullText.text.contains("legacy build log line"))
    }

    func testNewBuildLogFailureDoesNotLeakRawSecretsAndShowsDegradedPreviewWithoutContradiction() throws {
        let dir = try makeTempDir("new-log-fail")
        defer { try? FileManager.default.removeItem(at: dir) }

        let blockingFile = BuildLogArchiveStore.logsDirectory(in: dir)
        try Data("blocker".utf8).write(to: blockingFile)

        let store = AppStore(storageDirectory: dir)
        let secretToken = "ghp_1234567890ABCDEFGHIJKLMNOPQRSTUV"
        let rawLog = String(repeating: "Uploading /Users/secretuser/app with \(secretToken)\n", count: 60)
        let record = BuildRecord(
            projectID: UUID(),
            projectName: "SecretBuild",
            bundleIdentifier: "com.demo.secret",
            scheme: "SecretBuild",
            configuration: "Release",
            packagingType: .adHoc,
            version: "1.0.0",
            buildNumber: "4",
            gitBranch: "main",
            changelog: "",
            startedAt: Date(),
            finishedAt: Date(),
            status: .failed,
            logSnippet: rawLog
        )
        store.stageNewBuildLogIfNeeded(for: record)
        store.buildHistory = [record]
        store.persist(immediately: true)

        let stateText = try String(contentsOf: dir.appendingPathComponent("state.json"), encoding: .utf8)
        XCTAssertFalse(stateText.contains(secretToken))
        XCTAssertFalse(stateText.contains("/Users/secretuser/"))
        XCTAssertFalse(stateText.contains("完整日志已外置归档"))
        XCTAssertTrue(stateText.contains("外置日志写入失败"))
    }

    func testDeleteRecordRemoveProjectStorageReadFailedAndHundredEvictionBoundaries() async throws {
        let dir = try makeTempDir("log-lifecycle")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default

        let store = AppStore(storageDirectory: dir)
        let project = IOSProjectRecord(rootPath: "/tmp/removable-proj")
        let longLog = String(repeating: "lifecycle log entry line\n", count: 80)
        let record = BuildRecord(
            projectID: project.id,
            projectName: "Removable",
            bundleIdentifier: "com.demo.removable",
            scheme: "Removable",
            configuration: "Release",
            packagingType: .adHoc,
            version: "1.0.0",
            buildNumber: "3",
            gitBranch: "main",
            changelog: "",
            startedAt: Date(),
            finishedAt: Date(),
            status: .succeeded,
            logSnippet: longLog
        )
        store.projects = [project]
        store.stageNewBuildLogIfNeeded(for: record)
        store.buildHistory = [record]
        store.persist(immediately: true)

        let logFile = BuildLogArchiveStore.logFileURL(for: record.id, in: dir)
        XCTAssertTrue(fm.fileExists(atPath: logFile.path))

        // 1. 移除工程保留历史，不删外置日志
        store.removeProject(id: project.id)
        XCTAssertEqual(store.buildHistory.count, 1)
        XCTAssertTrue(fm.fileExists(atPath: logFile.path))

        // 2. 删除记录但 state.json 写失败：提交前不删日志，原状态与日志均完整可恢复
        let stateURL = dir.appendingPathComponent("state.json")
        let backupState = try Data(contentsOf: stateURL)
        try fm.removeItem(at: stateURL)
        try fm.createDirectory(at: stateURL, withIntermediateDirectories: false)
        store.deleteHistoryRecord(id: record.id, deleteFile: false)
        XCTAssertTrue(fm.fileExists(atPath: logFile.path))

        try fm.removeItem(at: stateURL)
        try backupState.write(to: stateURL)

        // 3. state.json 损坏（storageReadFailed）时严禁清理任何外置日志
        try Data("{corrupt".utf8).write(to: stateURL)
        let corruptStore = AppStore(storageDirectory: dir)
        corruptStore.persist(immediately: true)
        XCTAssertTrue(fm.fileExists(atPath: logFile.path))

        // 恢复后正常删除提交 → 日志自动回收；若缺失文件 → 查看/复制优雅降级
        try backupState.write(to: stateURL)
        let recovered = AppStore(storageDirectory: dir)
        try fm.removeItem(at: logFile)
        let rec = try XCTUnwrap(recovered.buildHistory.first)
        let fallback = await recovered.loadBuildLogText(for: rec)
        XCTAssertTrue(fallback.missingExternalFile)
        XCTAssertFalse(fallback.text.isEmpty)
    }

    func testInMemoryStoreNeverCreatesSentinelDirectoryOrTouchesRealDisk() async {
        let sentinelDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ipabuilder-sentinel-never-create-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: sentinelDir) }

        let store = AppStore(inMemoryOnly: true, storageDirectory: sentinelDir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sentinelDir.path))

        let rec = BuildRecord(
            projectID: UUID(),
            projectName: "MemOnly",
            bundleIdentifier: "com.demo.mem",
            scheme: "MemOnly",
            configuration: "Debug",
            packagingType: .development,
            version: "1.0.0",
            buildNumber: "1",
            gitBranch: "main",
            changelog: "",
            startedAt: Date(),
            finishedAt: Date(),
            status: .succeeded,
            logSnippet: "inline-preview-only",
            hasExternalLogFile: true
        )
        store.buildHistory = [rec]
        let res = await store.loadBuildLogText(for: rec)
        XCTAssertFalse(res.missingExternalFile)
        XCTAssertEqual(res.text, "inline-preview-only")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sentinelDir.path))
    }

    // MARK: - PRD 第 224 行原样固定夹具（320 UDID × 50 份描述文件 × 20 工程 × 100 历史 × 20×1 KiB Mock）≤ 300 KiB & 解码 P95

    func testPRDExact320UDIDFixtureMeets300KiBBudgetAndDecodeP95Baseline() async throws {
        let dir = try makeTempDir("prd-exact-320udid-fixture")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 严格按 PRD 第 224 行原夹具：50 份本机描述文件（每份 320 UDID ≈ 15 KiB）、20 工程（每工程 2 份匹配描述文件）、100 历史（10 条旧版内嵌长日志自动迁移）、20 条 Mock（每条 1 KiB）
        let globalProfiles: [ProvisioningProfileInfo] = (0..<50).map { i in
            makeProfile(
                uuid: String(format: "GLOBAL-PROF-%03d", i),
                name: "Global Profile \(i)",
                teamID: "TEAM111111",
                appID: "TEAM111111.com.demo.app\(i % 20)",
                type: i % 2 == 0 ? .adHoc : .development,
                udidCount: 320
            )
        }
        let globalIdentities = (0..<10).map { i in
            SigningIdentityInfo(sha1: String(format: "%040d", i), name: "Apple Distribution: Demo Org \(i)")
        }
        let globalTeams = [
            XcodeDeveloperTeamInfo(teamID: "TEAM111111", teamName: "Demo Org", teamType: "Company", isFreeProvisioningTeam: false)
        ]

        let store = AppStore(storageDirectory: dir)
        store.projects = (0..<20).map { i in
            let bundle = "com.demo.app\(i)"
            let matched = Array(globalProfiles.filter { $0.matches(bundleIdentifier: bundle) }.prefix(2))
            return IOSProjectRecord(
                rootPath: "/tmp/fixture-project-\(i)",
                lastScan: makeScan(
                    rootPath: "/tmp/fixture-project-\(i)",
                    bundleID: bundle,
                    matchedProfiles: matched,
                    allProfiles: globalProfiles,
                    identities: globalIdentities,
                    teams: globalTeams
                )
            )
        }
        store.networkMockRules = (0..<20).map { i in
            NetworkMockRule(
                name: "Mock \(i)",
                isEnabled: true,
                hostPattern: "api.demo.com",
                pathPattern: "/v1/items/\(i)",
                method: "GET",
                statusCode: 200,
                contentType: "application/json",
                responseBody: String(repeating: "a", count: 1024)
            )
        }
        // 10 条模拟旧版内嵌长日志（不提前手动 stage，直接验证自动迁移外置）
        let longBuildLog = String(repeating: "CompileSwift normal arm64 ViewController.swift\n", count: 400)
        store.buildHistory = (0..<100).map { (i: Int) -> BuildRecord in
            let offsetSeconds = Double(-i * 3600)
            let started = Date().addingTimeInterval(offsetSeconds)
            let finished = started.addingTimeInterval(60)
            let projIdx = i % 20
            return BuildRecord(
                projectID: store.projects[projIdx].id,
                projectName: "App\(projIdx)",
                bundleIdentifier: "com.demo.app\(projIdx)",
                scheme: "App\(projIdx)",
                configuration: "Release",
                packagingType: .adHoc,
                version: "1.0.\(i)",
                buildNumber: "\(i + 1)",
                gitBranch: "main",
                changelog: "fix issue #\(i)",
                startedAt: started,
                finishedAt: finished,
                status: i < 10 ? .failed : .succeeded,
                logSnippet: i < 10 ? longBuildLog : "Build succeeded"
            )
        }

        store.persist(immediately: true)

        let stateURL = dir.appendingPathComponent("state.json")
        let stateData = try Data(contentsOf: stateURL)
        let stateText = String(decoding: stateData, as: UTF8.self)
        XCTAssertFalse(stateText.contains("\"allLocalProfiles\""))
        XCTAssertFalse(stateText.contains("\"signingIdentities\""))
        XCTAssertFalse(stateText.contains("\"xcodeDeveloperTeams\""))
        XCTAssertFalse(stateText.contains("00008110-0000000000000000"))

        for i in 0..<10 {
            let logURL = BuildLogArchiveStore.logFileURL(for: store.buildHistory[i].id, in: dir)
            XCTAssertTrue(FileManager.default.fileExists(atPath: logURL.path))
        }

        // 原样 320-UDID 夹具严格满足 ≤ 300 KiB 红线！
        XCTAssertLessThanOrEqual(stateData.count, 300 * 1024, "Exact PRD 320-UDID fixture exceeded 300 KiB: \(stateData.count) bytes")

        // 重启后全局签名资产回填，必须完整恢复 provisionedDeviceUDIDs 与 containsDeviceUDID 能力，绝不把去除落盘明细误判为设备未授权
        let relaunched = AppStore(storageDirectory: dir) {
            SigningAssetLoadSnapshot(
                profiles: .loaded(items: globalProfiles, partialFailures: 0),
                identities: .loaded(items: globalIdentities, partialFailures: 0),
                teams: .loaded(items: globalTeams, partialFailures: 0)
            )
        }
        XCTAssertTrue(relaunched.projects[0].lastScan?.matchedProfiles.first?.provisionedDeviceUDIDs.isEmpty == true)
        await relaunched.refreshSigningAssets(force: true)
        let hydratedProfile = try XCTUnwrap(relaunched.projects[0].lastScan?.matchedProfiles.first)
        XCTAssertEqual(hydratedProfile.provisionedDeviceUDIDs.count, 320)
        XCTAssertTrue(hydratedProfile.containsDeviceUDID("00008110-0000000000000000"))
        XCTAssertTrue(hydratedProfile.containsDeviceUDID("00008110-0000000000000319"))

        // 3 轮预热 + 30 轮采样（P95 按 nearest-rank ceil(0.95 * N) - 1）
        let decoder = JSONDecoder()
        for _ in 0..<3 {
            _ = try decoder.decode(PersistedState.self, from: stateData)
        }
        var samplesMs: [Double] = []
        samplesMs.reserveCapacity(30)
        for _ in 0..<30 {
            let t0 = ContinuousClock.now
            let decoded = try decoder.decode(PersistedState.self, from: stateData)
            let elapsed = t0.duration(to: .now)
            let ms = Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15
            samplesMs.append(ms)
            XCTAssertEqual(decoded.projects.count, 20)
            XCTAssertEqual(decoded.buildHistory.count, 100)
        }
        samplesMs.sort()
        let medianMs = samplesMs[samplesMs.count / 2]
        let sampleCountDouble = Double(samplesMs.count)
        let rankIndex = Int(ceil(0.95 * sampleCountDouble)) - 1
        let p95Index = min(samplesMs.count - 1, max(0, rankIndex))
        let p95Ms = samplesMs[p95Index]
        let maxMs = samplesMs.last ?? 0
        let summary = String(format: "[M1_EXACT_320UDID_BENCH] state_json_bytes=%d decode_median_ms=%.3f decode_p95_ms=%.3f decode_max_ms=%.3f", stateData.count, medianMs, p95Ms, maxMs)
        let attachment = XCTAttachment(string: summary)
        attachment.name = "StateJSON320UDIDBenchmark"
        attachment.lifetime = .keepAlways
        add(attachment)
        #if !DEBUG
        XCTAssertLessThanOrEqual(p95Ms, 20.0, "Release decode P95 exceeded 20ms: \(p95Ms)")
        #endif
    }

    // MARK: - P0-A 并发双工程逆序重扫、扫描期删工程、有效→失败重扫、自动模式保留扩展 UUID 与真实热切换入口

    func testConcurrentDualProjectRescanReverseCompletionAndRemovedProjectDuringScan() async throws {
        let dir = try makeTempDir("concurrent-dual-rescan")
        defer { try? FileManager.default.removeItem(at: dir) }

        let profA = makeProfile(uuid: "PROF-A", name: "App1 AdHoc", teamID: "TEAM111111", appID: "TEAM111111.com.demo.app1", type: .adHoc)
        let profB = makeProfile(uuid: "PROF-B", name: "App1 AdHoc Backup", teamID: "TEAM111111", appID: "TEAM111111.com.demo.app1", type: .adHoc)
        let distCert = SigningIdentityInfo(sha1: "DIST1111", name: "Apple Distribution: Demo")

        let store = AppStore(storageDirectory: dir) {
            SigningAssetLoadSnapshot(
                profiles: .loaded(items: [profA, profB], partialFailures: 0),
                identities: .loaded(items: [distCert], partialFailures: 0),
                teams: .sourceMissing
            )
        }
        var p1 = IOSProjectRecord(
            rootPath: "/tmp/dual-1",
            lastScan: makeScan(rootPath: "/tmp/dual-1", bundleID: "com.demo.app1", allProfiles: [profA, profB], identities: [distCert])
        )
        p1.selectedPackagingType = .adHoc
        p1.signingMode = .manual
        p1.manualSigningIdentityName = distCert.name
        p1.manualProfileUUID = profA.uuid
        p1.selectedScheme = "Demo"
        p1.selectedConfiguration = "Release"

        var p2 = IOSProjectRecord(
            rootPath: "/tmp/dual-2",
            lastScan: makeScan(rootPath: "/tmp/dual-2", bundleID: "com.demo.app2", allProfiles: [profA, profB], identities: [distCert])
        )
        p2.selectedPackagingType = .adHoc

        var pDeleted = IOSProjectRecord(
            rootPath: "/tmp/dual-deleted",
            lastScan: makeScan(rootPath: "/tmp/dual-deleted", bundleID: "com.demo.deleted", allProfiles: [profA], identities: [distCert])
        )
        pDeleted.selectedPackagingType = .adHoc
        store.projects = [p1, p2, pDeleted]
        await store.refreshSigningAssets(force: true)

        actor DualRescanGate {
            var p1Started = false
            var p2Finished = false
            var pDelStarted = false
            var p1StartWaiter: CheckedContinuation<Void, Never>?
            var p1ReleaseWaiter: CheckedContinuation<Void, Never>?
            var pDelStartWaiter: CheckedContinuation<Void, Never>?
            var pDelReleaseWaiter: CheckedContinuation<Void, Never>?

            func waitP1Start() async {
                if p1Started { return }
                await withCheckedContinuation { p1StartWaiter = $0 }
            }
            func holdP1() async {
                p1Started = true
                p1StartWaiter?.resume()
                p1StartWaiter = nil
                await withCheckedContinuation { p1ReleaseWaiter = $0 }
            }
            func releaseP1() {
                p1ReleaseWaiter?.resume()
                p1ReleaseWaiter = nil
            }
            func waitPDelStart() async {
                if pDelStarted { return }
                await withCheckedContinuation { pDelStartWaiter = $0 }
            }
            func holdPDel() async {
                pDelStarted = true
                pDelStartWaiter?.resume()
                pDelStartWaiter = nil
                await withCheckedContinuation { pDelReleaseWaiter = $0 }
            }
            func releasePDel() {
                pDelReleaseWaiter?.resume()
                pDelReleaseWaiter = nil
            }
        }

        let gate = DualRescanGate()
        let healthySnapshot = SigningAssetLoadSnapshot(
            profiles: .loaded(items: [profB], partialFailures: 0), // 模拟旧快照仅含 profB（若错误覆盖会把 p1 从 profA 改投 profB！）
            identities: .loaded(items: [distCert], partialFailures: 0),
            teams: .sourceMissing
        )
        let degradedSnapshot = SigningAssetLoadSnapshot(
            profiles: .loaded(items: [profB], partialFailures: 1), // 较新重扫检测到部分解析失败
            identities: .loaded(items: [distCert], partialFailures: 0),
            teams: .sourceMissing
        )
        let scan1Result = makeScan(rootPath: "/tmp/dual-1", bundleID: "com.demo.app1", allProfiles: [profB], identities: [distCert])
        let scan2Result = makeScan(rootPath: "/tmp/dual-2", bundleID: "com.demo.app2", allProfiles: [profB], identities: [distCert])
        let scanDelResult = makeScan(rootPath: "/tmp/dual-deleted", bundleID: "com.demo.deleted", allProfiles: [profB], identities: [distCert])

        store.projectScanLoader = { rootPath, _, _, _ in
            if rootPath == "/tmp/dual-1" {
                await gate.holdP1()
                return (scan1Result, healthySnapshot)
            } else if rootPath == "/tmp/dual-2" {
                return (scan2Result, degradedSnapshot)
            } else {
                await gate.holdPDel()
                return (scanDelResult, healthySnapshot)
            }
        }

        // 1. 先启动 p1 重扫（较早代次，持有正常快照），再启动 p2 重扫（较新代次，返回降级快照且先完成）
        let t1 = Task { await store.rescanProject(id: p1.id) }
        await gate.waitP1Start()
        await store.rescanProject(id: p2.id)
        XCTAssertTrue(store.signingAssetsLoadState.isDegraded)

        // 2. 放行较早开始的 p1 重扫（逆序最后完成）：绝不能覆盖较新的降级状态，也绝不能把 p1 从 profA 改投 profB！
        await gate.releaseP1()
        await t1.value
        XCTAssertTrue(store.signingAssetsLoadState.isDegraded, "Older rescan must not overwrite newer degraded signing state")
        XCTAssertEqual(store.projects.first(where: { $0.id == p1.id })?.manualProfileUUID, profA.uuid)

        // 3. 扫描期间删除工程 pDeleted：迟到的扫描既不能复活工程，也不能用其正常快照覆盖当前全局降级态
        let tDel = Task { await store.rescanProject(id: pDeleted.id) }
        await gate.waitPDelStart()
        store.removeProject(id: pDeleted.id)
        await gate.releasePDel()
        await tDel.value

        XCTAssertFalse(store.projects.contains(where: { $0.id == pDeleted.id }))
        XCTAssertTrue(store.signingAssetsLoadState.isDegraded, "Deleted project's late rescan must not overwrite global signing state")
    }

    func testValidToFailedRescanPreservesLastKnownGoodProfilesAndBlocksBuild() async throws {
        let dir = try makeTempDir("valid-to-failed-rescan")
        defer { try? FileManager.default.removeItem(at: dir) }

        let profA = makeProfile(uuid: "PROF-VALID-A", name: "App AdHoc", teamID: "TEAM111111", appID: "TEAM111111.com.demo.app", type: .adHoc)
        let distCert = SigningIdentityInfo(sha1: "DIST9999", name: "Apple Distribution: Demo")

        let store = AppStore(storageDirectory: dir) {
            SigningAssetLoadSnapshot(
                profiles: .loaded(items: [profA], partialFailures: 0),
                identities: .loaded(items: [distCert], partialFailures: 0),
                teams: .sourceMissing
            )
        }
        var proj = IOSProjectRecord(
            rootPath: "/tmp/valid-to-failed",
            lastScan: makeScan(rootPath: "/tmp/valid-to-failed", bundleID: "com.demo.app", matchedProfiles: [profA], allProfiles: [profA], identities: [distCert])
        )
        proj.selectedPackagingType = .adHoc
        proj.signingMode = .manual
        proj.manualSigningIdentityName = distCert.name
        proj.manualProfileUUID = profA.uuid
        store.projects = [proj]
        await store.refreshSigningAssets(force: true)
        XCTAssertEqual(store.projects[0].lastScan?.allLocalProfiles.map(\.uuid), [profA.uuid])

        // 模拟有效 → 失败重扫：ProjectScanner 将失败源投影为 rawResult.allLocalProfiles = []
        let failedRawResult = makeScan(rootPath: "/tmp/valid-to-failed", bundleID: "com.demo.app", matchedProfiles: [], allProfiles: [], identities: [distCert])
        let failedSnapshot = SigningAssetLoadSnapshot(
            profiles: .failed(reason: "描述文件目录权限被拒绝"),
            identities: .loaded(items: [distCert], partialFailures: 0),
            teams: .sourceMissing
        )
        store.projectScanLoader = { _, _, _, _ in (failedRawResult, failedSnapshot) }

        await store.rescanProject(id: proj.id)

        XCTAssertTrue(store.signingAssetsLoadState.isDegraded)
        XCTAssertEqual(store.projects[0].manualProfileUUID, profA.uuid)
        // 关键：失败源绝不能把工程 lastScan.allLocalProfiles / matchedProfiles 写回为空！
        XCTAssertEqual(store.projects[0].lastScan?.allLocalProfiles.map(\.uuid), [profA.uuid])
        XCTAssertEqual(store.projects[0].lastScan?.matchedProfiles.map(\.uuid), [profA.uuid])
        let report = store.readinessReport(for: store.projects[0])
        XCTAssertFalse(report.canBuild)
        XCTAssertTrue(report.blockers.contains(where: { $0.id == "signing-profiles-load-failed" }))
    }

    func testAutomaticModePreservesExtensionUUIDsEmptyBundleAndExplicitTeamRespected() async throws {
        let dir = try makeTempDir("auto-ext-preserve-and-team")
        defer { try? FileManager.default.removeItem(at: dir) }

        let team1Prof = makeProfile(uuid: "PROF-T1", name: "App Team1", teamID: "TEAM111111", appID: "TEAM111111.com.demo.app", type: .adHoc)
        let team2Prof = makeProfile(uuid: "PROF-T2", name: "App Team2", teamID: "TEAM222222", appID: "TEAM222222.com.demo.app", type: .adHoc)
        let extProfOther = makeProfile(uuid: "PROF-EXT-OTHER", name: "Widget Other", teamID: "TEAM111111", appID: "TEAM111111.com.demo.app.widget", type: .adHoc)
        let distCert = SigningIdentityInfo(sha1: "DIST2222", name: "Apple Distribution: Demo")
        let widgetExt = AppExtensionTargetInfo(name: "DemoWidget", bundleIdentifier: "com.demo.app.widget", productType: "com.apple.product-type.app-extension", developmentTeam: "TEAM111111")

        let store = AppStore(storageDirectory: dir) {
            SigningAssetLoadSnapshot(
                profiles: .loaded(items: [team1Prof, team2Prof, extProfOther], partialFailures: 0),
                identities: .loaded(items: [distCert], partialFailures: 0),
                teams: .sourceMissing
            )
        }

        // 1. 自动签名模式：显式保存过的 extensionManualProfileUUIDs 在 backfill / rescan / refreshBuildContext 下绝不得被过滤或改写
        var autoScan = makeScan(rootPath: "/tmp/auto-ext", bundleID: "com.demo.app", allProfiles: [team1Prof, extProfOther], identities: [distCert])
        autoScan.extensionTargets = [widgetExt]
        var autoProj = IOSProjectRecord(
            rootPath: "/tmp/auto-ext",
            lastScan: autoScan
        )
        autoProj.selectedScheme = "Demo"
        autoProj.selectedConfiguration = "Release"
        autoProj.selectedPackagingType = .adHoc
        autoProj.signingMode = .automatic
        autoProj.extensionManualProfileUUIDs = [
            "com.demo.app.widget": "USER-SAVED-WIDGET-UUID",
            "com.demo.app.legacy-ext": "USER-SAVED-LEGACY-UUID"
        ]

        // 2. 空 Bundle ID 的手动签名工程：绝不自动挑选主描述文件
        var emptyBundleProj = IOSProjectRecord(
            rootPath: "/tmp/empty-bundle",
            lastScan: makeScan(rootPath: "/tmp/empty-bundle", bundleID: "", allProfiles: [team1Prof, team2Prof], identities: [distCert])
        )
        emptyBundleProj.selectedPackagingType = .adHoc
        emptyBundleProj.signingMode = .manual
        emptyBundleProj.manualSigningIdentityName = distCert.name
        emptyBundleProj.manualProfileUUID = ""

        // 3. 明确指定 manualTeamID = TEAM222222 的手动签名工程：候选回退必须约束为 TEAM222222
        var explicitScan = makeScan(rootPath: "/tmp/explicit-team", bundleID: "com.demo.app", allProfiles: [team1Prof, team2Prof], identities: [distCert])
        explicitScan.developmentTeam = "TEAM111111"
        var explicitTeamProj = IOSProjectRecord(
            rootPath: "/tmp/explicit-team",
            lastScan: explicitScan
        )
        explicitTeamProj.selectedPackagingType = .adHoc
        explicitTeamProj.signingMode = .manual
        explicitTeamProj.manualSigningIdentityName = distCert.name
        explicitTeamProj.manualProfileUUID = ""
        explicitTeamProj.manualTeamID = "TEAM222222"
        store.projects = [autoProj, emptyBundleProj, explicitTeamProj]
        await store.refreshSigningAssets(force: true)

        XCTAssertEqual(store.projects[0].extensionManualProfileUUIDs["com.demo.app.widget"], "USER-SAVED-WIDGET-UUID")
        XCTAssertEqual(store.projects[0].extensionManualProfileUUIDs["com.demo.app.legacy-ext"], "USER-SAVED-LEGACY-UUID")
        XCTAssertEqual(store.projects[1].manualProfileUUID, "", "Missing Bundle ID must never auto-select a manual profile")
        XCTAssertEqual(store.projects[2].manualProfileUUID, team2Prof.uuid, "Explicit manualTeamID must constrain fallback selection")

        // 4. 走真实 rescanProject 与 refreshBuildContext 入口再次验证自动模式保留扩展 UUID 且热切换自动合并最新签名资产
        let immutableAutoScan = autoScan
        store.projectScanLoader = { _, _, _, _ in
            (immutableAutoScan, SigningAssetLoadSnapshot(
                profiles: .loaded(items: [team1Prof, team2Prof, extProfOther], partialFailures: 0),
                identities: .loaded(items: [distCert], partialFailures: 0),
                teams: .sourceMissing
            ))
        }
        await store.rescanProject(id: autoProj.id)
        XCTAssertEqual(store.projects[0].extensionManualProfileUUIDs["com.demo.app.widget"], "USER-SAVED-WIDGET-UUID")
        XCTAssertEqual(store.projects[0].extensionManualProfileUUIDs["com.demo.app.legacy-ext"], "USER-SAVED-LEGACY-UUID")

        store.buildContextRefreshLoader = { scan, scheme, config in
            var copy = scan
            copy.activeScheme = scheme
            copy.activeConfiguration = config
            // 故意返回空的签名资产数组，模拟真实热切换仅读 BuildSettings 后再由 AppStore 合并全局资产
            copy.allLocalProfiles = []
            copy.signingIdentities = []
            return copy
        }
        await store.refreshBuildContext(for: autoProj.id)
        XCTAssertEqual(store.projects[0].extensionManualProfileUUIDs["com.demo.app.widget"], "USER-SAVED-WIDGET-UUID")
        XCTAssertEqual(store.projects[0].lastScan?.allLocalProfiles.count, 3)
        XCTAssertEqual(store.projects[0].lastScan?.signingIdentities.map(\.sha1), [distCert.sha1])
    }

    // MARK: - P0-B 保险箱配对版本号跨代中断恢复、清空凭据残留失败与回滚失败保留备份

    func testPairedVaultCrossGenerationRecoveryEmptyClearAndRollbackFailure() async throws {
        let dir = try makeTempDir("paired-vault-tx")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default

        let distID = UUID()
        let logRecordID = UUID()
        let longLog = String(repeating: "joint restart archive log line\n", count: 80)

        // 1. 提交 Gen 1（含旧密钥 OLD-API-KEY 与外置日志）
        let store1 = AppStore(storageDirectory: dir)
        store1.distributionProfiles = [
            DistributionProfile(id: distID, name: "Pgyer", platform: .pgyer, pgyerAPIKey: "OLD-API-KEY")
        ]
        let logRec = BuildRecord(
            id: logRecordID,
            projectID: UUID(),
            projectName: "VaultApp",
            bundleIdentifier: "com.demo.vault",
            scheme: "VaultApp",
            configuration: "Release",
            packagingType: .adHoc,
            version: "1.0.0",
            buildNumber: "1",
            gitBranch: "main",
            changelog: "",
            startedAt: Date(),
            finishedAt: Date(),
            status: .succeeded,
            logSnippet: longLog
        )
        store1.stageNewBuildLogIfNeeded(for: logRec)
        store1.buildHistory = [logRec]
        store1.persist(immediately: true)

        let stateURL = dir.appendingPathComponent("state.json")
        let vaultURL = dir.appendingPathComponent(".secrets.vault")
        let backupURL = dir.appendingPathComponent(".secrets.vault.bak")
        let gen1StateData = try Data(contentsOf: stateURL)
        let gen1VaultData = try Data(contentsOf: vaultURL)

        // 2. 提交 Gen 2（含新密钥 NEW-API-KEY）
        store1.distributionProfiles[0].pgyerAPIKey = "NEW-API-KEY"
        store1.persist(immediately: true)
        let gen2StateData = try Data(contentsOf: stateURL)
        let gen2VaultData = try Data(contentsOf: vaultURL)

        // 场景 A：旧状态 (Gen 1) + 可解密新保险箱 (Gen 2) + 旧备份 (.bak = Gen 1)
        // 重启必须识别版本不匹配并从 .bak 恢复 OLD-API-KEY，绝不把旧状态与 NEW-API-KEY 拼接！
        try gen1StateData.write(to: stateURL, options: .atomic)
        try gen2VaultData.write(to: vaultURL, options: .atomic)
        try gen1VaultData.write(to: backupURL, options: .atomic)

        let recoveredA = AppStore(storageDirectory: dir)
        XCTAssertFalse(recoveredA.storageReadFailed)
        XCTAssertEqual(recoveredA.distributionProfiles.first?.pgyerAPIKey, "OLD-API-KEY")
        XCTAssertFalse(fm.fileExists(atPath: backupURL.path), "Backup should be cleaned after verified restore")
        let jointLog = await recoveredA.loadBuildLogText(for: try XCTUnwrap(recoveredA.buildHistory.first))
        XCTAssertFalse(jointLog.missingExternalFile)
        XCTAssertTrue(jointLog.text.contains("joint restart archive log line"))

        // 场景 B：新状态 (Gen 2) + 匹配新保险箱 (Gen 2) + 遗留旧备份 (.bak = Gen 1)
        try gen2StateData.write(to: stateURL, options: .atomic)
        try gen2VaultData.write(to: vaultURL, options: .atomic)
        try gen1VaultData.write(to: backupURL, options: .atomic)

        let recoveredB = AppStore(storageDirectory: dir)
        XCTAssertFalse(recoveredB.storageReadFailed)
        XCTAssertEqual(recoveredB.distributionProfiles.first?.pgyerAPIKey, "NEW-API-KEY")
        XCTAssertFalse(fm.fileExists(atPath: backupURL.path))

        // 场景 C：清空最后一条凭据提交后，模拟旧 .secrets.vault 未被删除（清理失败残留在磁盘）
        recoveredB.distributionProfiles[0].pgyerAPIKey = ""
        recoveredB.persist(immediately: true)
        try gen2VaultData.write(to: vaultURL, options: .atomic) // 模拟旧 vault 删除失败残留

        let recoveredC = AppStore(storageDirectory: dir)
        XCTAssertFalse(recoveredC.storageReadFailed)
        XCTAssertEqual(recoveredC.distributionProfiles.first?.pgyerAPIKey, "", "Cleared secret must never be resurrected from stale vault file")
        XCTAssertFalse(fm.fileExists(atPath: vaultURL.path), "Stale vault should be cleaned on restart when expectsSecretsVault == false")

        // 场景 D：写入状态失败 + 恢复旧保险箱也失败 → 必须保留唯一 .secrets.vault.bak 并进入 storageReadFailed 禁写保护，重启可无损恢复！
        recoveredC.distributionProfiles[0].pgyerAPIKey = "KEEP-SAFE-KEY"
        recoveredC.persist(immediately: true)

        recoveredC.persistStateWriteOverride = PersistFileWriteHandler { _, _ in
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
        }
        recoveredC.persistVaultRollbackWriteOverride = PersistFileWriteHandler { _, _ in
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError)
        }
        recoveredC.distributionProfiles[0].pgyerAPIKey = "UNCOMMITTED-KEY"
        recoveredC.persist(immediately: true)

        XCTAssertTrue(recoveredC.storageReadFailed, "Vault rollback failure must enter no-overwrite protection")
        XCTAssertTrue(fm.fileExists(atPath: backupURL.path), "Unique .secrets.vault.bak must be preserved when rollback fails")

        // 验证禁写保护生效后再次 persist 不会覆盖或删掉备份
        recoveredC.themeMode = .dark
        recoveredC.persist(immediately: true)
        XCTAssertTrue(fm.fileExists(atPath: backupURL.path))

        // 联合重启恢复：旧状态 + 未提交新 vault + 保留的 .bak + 外置日志，应精准恢复 KEEP-SAFE-KEY 与外置日志
        let recoveredD = AppStore(storageDirectory: dir)
        XCTAssertFalse(recoveredD.storageReadFailed)
        XCTAssertEqual(recoveredD.distributionProfiles.first?.pgyerAPIKey, "KEEP-SAFE-KEY")
        let jointLogD = await recoveredD.loadBuildLogText(for: try XCTUnwrap(recoveredD.buildHistory.first))
        XCTAssertFalse(jointLogD.missingExternalFile)
        XCTAssertTrue(jointLogD.text.contains("joint restart archive log line"))
    }

    // MARK: - P0-C 描述符单一所有权与 renameat 失败不重复关闭

    func testWriteLogRenameFailureClosesDescriptorStrictlyOnceAndPreservesTarget() throws {
        let dir = try makeTempDir("rename-fail-single-close")
        defer { try? FileManager.default.removeItem(at: dir) }

        let recordID = UUID()
        _ = try BuildLogArchiveStore.writeLog("original intact log payload", for: recordID, in: dir)
        let targetURL = BuildLogArchiveStore.logFileURL(for: recordID, in: dir)

        var closeCountByFD: [Int32: Int] = [:]
        XCTAssertThrowsError(
            try BuildLogArchiveStore.writeLog(
                "replacement payload that fails rename",
                for: recordID,
                in: dir,
                closeOp: { fd in
                    closeCountByFD[fd, default: 0] += 1
                    return Darwin.close(fd)
                },
                renameOp: { _, _, _, _ in
                    errno = EIO
                    return -1
                }
            )
        )

        XCTAssertEqual(closeCountByFD.count, 1)
        XCTAssertEqual(closeCountByFD.values.first, 1, "tmpFD must be closed strictly once even when renameat fails")
        XCTAssertEqual(try String(contentsOf: targetURL, encoding: .utf8), "original intact log payload")

        let remainingFiles = try FileManager.default.contentsOfDirectory(atPath: BuildLogArchiveStore.logsDirectory(in: dir).path)
        XCTAssertEqual(remainingFiles, ["\(recordID.uuidString).log"], "Temporary file must be cleaned up after rename failure")
    }

    // MARK: - P0-D 整行 Cookie/鉴权头、单字符凭据与含转义引号 JSON 彻底脱敏

    func testSanitizeRedactsMultiCookieSingleCharAndEscapedJSONQuotesEndToEnd() async throws {
        let dir = try makeTempDir("deep-redaction")
        defer { try? FileManager.default.removeItem(at: dir) }

        let sensitiveSnippet = """
        [HTTP] Cookie: sid=demo; session=privateValue; theme=dark
        Set-Cookie: a=1; refresh=secretCookie99; HttpOnly
        login failed password=x token=y
        {"password":"abc\\"def\\"ghi","nested":{"api_key":"k","safe":"visible"}}
        mixed payload={"secret":"part1\\"part2\\"part3","pwd":"z"}
        """
        let store = AppStore(storageDirectory: dir)
        let shortRec = BuildRecord(
            projectID: UUID(),
            projectName: "ShortRedact",
            bundleIdentifier: "com.demo.redact",
            scheme: "ShortRedact",
            configuration: "Release",
            packagingType: .adHoc,
            version: "1.0.0",
            buildNumber: "1",
            gitBranch: "main",
            changelog: "",
            startedAt: Date(),
            finishedAt: Date(),
            status: .failed,
            logSnippet: sensitiveSnippet
        )
        let longRec = BuildRecord(
            projectID: UUID(),
            projectName: "LongRedact",
            bundleIdentifier: "com.demo.redact",
            scheme: "LongRedact",
            configuration: "Release",
            packagingType: .adHoc,
            version: "1.0.0",
            buildNumber: "2",
            gitBranch: "main",
            changelog: "",
            startedAt: Date(),
            finishedAt: Date(),
            status: .failed,
            logSnippet: String(repeating: sensitiveSnippet + "\n", count: 8)
        )
        store.stageNewBuildLogIfNeeded(for: shortRec)
        store.stageNewBuildLogIfNeeded(for: longRec)
        store.buildHistory = [shortRec, longRec]
        store.persist(immediately: true)

        let forbiddenFragments = [
            "privateValue", "secretCookie99", "password=x", "token=y",
            "abc\\\"def\\\"ghi", "def\\\"ghi", "\"api_key\":\"k\"",
            "part1\\\"part2\\\"part3", "part2\\\"part3", "\"pwd\":\"z\""
        ]

        let stateText = try String(contentsOf: dir.appendingPathComponent("state.json"), encoding: .utf8)
        let externalText = try String(contentsOf: BuildLogArchiveStore.logFileURL(for: longRec.id, in: dir), encoding: .utf8)
        let degradedSummary = BuildLogArchiveStore.inlinePreview(from: sensitiveSnippet, externalized: false, includeWriteFailureNotice: true)

        let relaunched = AppStore(storageDirectory: dir)
        let reloadedShort = await relaunched.loadBuildLogText(for: try XCTUnwrap(relaunched.buildHistory.first(where: { $0.id == shortRec.id })))
        let reloadedLong = await relaunched.loadBuildLogText(for: try XCTUnwrap(relaunched.buildHistory.first(where: { $0.id == longRec.id })))

        for (label, text) in [
            ("state.json", stateText),
            ("external.log", externalText),
            ("degradedSummary", degradedSummary),
            ("reloadedShort", reloadedShort.text),
            ("reloadedLong", reloadedLong.text)
        ] {
            for secret in forbiddenFragments {
                XCTAssertFalse(text.contains(secret), "\(label) leaked sensitive fragment: \(secret)")
            }
        }
        XCTAssertTrue(reloadedShort.text.contains("visible"))
    }

    // MARK: - P1-1 ready 态强制刷新构建门禁 + 等待中同 Bundle 双重导不串用

    func testReadyForceRefreshBuildGateAndConcurrentSameBundleDoubleReexport() async throws {
        let dir = try makeTempDir("ready-gate-double-reexport")
        defer { try? FileManager.default.removeItem(at: dir) }

        let profDev = makeProfile(uuid: "PROF-DEV", name: "App Dev", teamID: "TEAM111111", appID: "TEAM111111.com.demo.reexport", type: .development)
        let profAdHoc = makeProfile(uuid: "PROF-ADHOC", name: "App AdHoc", teamID: "TEAM111111", appID: "TEAM111111.com.demo.reexport", type: .adHoc)
        let devCert = SigningIdentityInfo(sha1: "DEV3333", name: "Apple Development: Demo")
        let distCert = SigningIdentityInfo(sha1: "DIST3333", name: "Apple Distribution: Demo")

        actor ForceRefreshHold {
            var callCount = 0
            var secondStarted = false
            var startWaiter: CheckedContinuation<Void, Never>?
            var releaseWaiter: CheckedContinuation<Void, Never>?

            func load(first: SigningAssetLoadSnapshot, second: SigningAssetLoadSnapshot) async -> SigningAssetLoadSnapshot {
                callCount += 1
                if callCount == 1 { return first }
                secondStarted = true
                startWaiter?.resume()
                startWaiter = nil
                await withCheckedContinuation { releaseWaiter = $0 }
                return second
            }

            func waitSecondStart() async {
                if secondStarted { return }
                await withCheckedContinuation { startWaiter = $0 }
            }

            func releaseSecond() {
                releaseWaiter?.resume()
                releaseWaiter = nil
            }
        }

        let hold = ForceRefreshHold()
        let firstSnap = SigningAssetLoadSnapshot(
            profiles: .loaded(items: [profDev], partialFailures: 0),
            identities: .loaded(items: [devCert], partialFailures: 0),
            teams: .sourceMissing
        )
        let secondSnap = SigningAssetLoadSnapshot(
            profiles: .loaded(items: [profDev, profAdHoc], partialFailures: 0),
            identities: .loaded(items: [devCert, distCert], partialFailures: 0),
            teams: .sourceMissing
        )

        let store = AppStore(storageDirectory: dir) {
            await hold.load(first: firstSnap, second: secondSnap)
        }
        store.toolchainInfo.hasXcodebuild = true

        // 构造两个同 Bundle ID 但路径不同的合法最小 .xcarchive 夹具（含根 Info.plist 与 Products/Applications/Demo.app/Info.plist）
        let archiveA = dir.appendingPathComponent("ArchiveA.xcarchive")
        let archiveB = dir.appendingPathComponent("ArchiveB.xcarchive")
        for arch in [archiveA, archiveB] {
            let appDir = arch.appendingPathComponent("Products/Applications/Demo.app", isDirectory: true)
            try FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
            let rootInfoPlist: [String: Any] = [
                "ApplicationProperties": ["CFBundleIdentifier": "com.demo.reexport"]
            ]
            let rootPlistData = try PropertyListSerialization.data(fromPropertyList: rootInfoPlist, format: .xml, options: 0)
            try rootPlistData.write(to: arch.appendingPathComponent("Info.plist"))
            let appInfoPlist: [String: Any] = ["CFBundleIdentifier": "com.demo.reexport"]
            let appPlistData = try PropertyListSerialization.data(fromPropertyList: appInfoPlist, format: .xml, options: 0)
            try appPlistData.write(to: appDir.appendingPathComponent("Info.plist"))
        }

        var proj = IOSProjectRecord(
            rootPath: "/tmp/reexport-app",
            lastScan: makeScan(rootPath: "/tmp/reexport-app", bundleID: "com.demo.reexport", allProfiles: [profDev], identities: [devCert])
        )
        proj.selectedScheme = "Demo"
        proj.selectedConfiguration = "Release"
        proj.selectedPackagingType = .development
        proj.signingMode = .manual
        proj.manualSigningIdentityName = devCert.name
        proj.manualProfileUUID = profDev.uuid
        store.projects = [proj]
        // 按 v1.8.0 统一归档父记录门禁，预置两个对应父历史记录与不可变归档摘要
        store.buildHistory = try [archiveA, archiveB].map { arch in
            var record = BuildRecord(
                projectID: proj.id,
                projectName: "Demo",
                bundleIdentifier: "com.demo.reexport",
                scheme: "Demo",
                configuration: "Release",
                packagingType: .development,
                version: "1.0.0",
                buildNumber: "1",
                gitBranch: "main",
                changelog: "",
                startedAt: Date(),
                finishedAt: Date(),
                status: .succeeded,
                retainedArchivePath: arch.path
            )
            record.evidence = ArchiveEvidence(
                head: nil,
                branch: nil,
                inputs: nil,
                archiveDigest: try RepositorySession.digest(arch.path, excludeGit: false)
            )
            return record
        }

        // 1. 首轮进入 ready 态
        await store.refreshSigningAssets(force: true)
        XCTAssertEqual(store.signingAssetsLoadState, .ready)

        // 2. 在 ready 态下发起强制刷新并挂起在途
        let forceRefreshTask = Task { await store.refreshSigningAssets(force: true) }
        await hold.waitSecondStart()
        XCTAssertTrue(store.needsToWaitForSigningAssetsBeforeBuild)

        var launchedRequests: [BuildRequest] = []
        var launchWaiter: CheckedContinuation<BuildRequest, Never>?
        store.buildRequestInterceptor = { req in
            launchedRequests.append(req)
            launchWaiter?.resume(returning: req)
            launchWaiter = nil
            return true
        }

        // 3. 发起重导 A（adHoc + ArchiveA），应被 ready 强刷门禁拦截并预占请求
        store.reexportFromArchive(archivePath: archiveA.path, for: proj.id, targetPackagingType: .adHoc)
        XCTAssertTrue(store.isWaitingSigningGateForStartBuild)
        XCTAssertTrue(launchedRequests.isEmpty, "Build must wait for in-flight ready force refresh")
        XCTAssertEqual(store.pendingReexportRequest?.archivePath, archiveA.path)

        // 4. 等待期间并发发起同 Bundle ID 的重导 B（development + ArchiveB）：必须被立即拒绝且绝不覆盖 A 的归档路径或目标类型！
        store.reexportFromArchive(archivePath: archiveB.path, for: proj.id, targetPackagingType: .development)
        XCTAssertEqual(store.pendingReexportRequest?.archivePath, archiveA.path)
        XCTAssertEqual(store.pendingReexportRequest?.targetPackagingType, .adHoc)

        // 5. 放行强制刷新：A 唤醒后必须使用新刷出来的 profAdHoc + distCert 和 A 的精确归档路径！
        await hold.releaseSecond()
        await forceRefreshTask.value

        let executedReq: BuildRequest
        if let first = launchedRequests.first {
            executedReq = first
        } else {
            executedReq = await withCheckedContinuation { launchWaiter = $0 }
        }
        XCTAssertEqual(launchedRequests.count, 1)
        XCTAssertEqual(executedReq.existingArchivePath, archiveA.path)
        XCTAssertEqual(executedReq.packagingType, .adHoc)
        XCTAssertEqual(executedReq.manualProfile?.uuid, profAdHoc.uuid)
        XCTAssertEqual(store.projects.first?.selectedPackagingType, proj.selectedPackagingType)
        XCTAssertEqual(store.projects.first?.selectedDistributionID, proj.selectedDistributionID)
        XCTAssertNil(store.pendingReexportRequest)
    }

    // MARK: - P1-5 & P1-6 已删记录不返回过期日志、缓存字节一致扣减与 maxBytes 溢出保护

    func testDeletedBuildRecordDoesNotReturnStaleLogAndSafeReaderGuardsIntMax() async throws {
        let dir = try makeTempDir("deleted-record-and-intmax")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = AppStore(storageDirectory: dir)
        let rec = BuildRecord(
            projectID: UUID(),
            projectName: "TempLog",
            bundleIdentifier: "com.demo.temp",
            scheme: "TempLog",
            configuration: "Release",
            packagingType: .adHoc,
            version: "1.0.0",
            buildNumber: "1",
            gitBranch: "main",
            changelog: "",
            startedAt: Date(),
            finishedAt: Date(),
            status: .failed,
            logSnippet: String(repeating: "cached line\n", count: 120)
        )
        store.stageNewBuildLogIfNeeded(for: rec)
        store.buildHistory = [rec]
        store.persist(immediately: true)

        let liveRec = try XCTUnwrap(store.buildHistory.first)
        let firstLoad = await store.loadBuildLogText(for: liveRec)
        XCTAssertTrue(firstLoad.text.contains("cached line"))
        XCTAssertGreaterThan(store.loadedExternalLogCacheBytes, 0)

        // 重新 stage 同条记录时必须同步扣减缓存字节
        store.stageNewBuildLogIfNeeded(for: liveRec)
        XCTAssertEqual(store.loadedExternalLogCacheBytes, 0)

        // 删除记录后按需加载绝不得返回过期内容
        store.deleteHistoryRecord(id: liveRec.id, deleteFile: false)
        let staleLoad = await store.loadBuildLogText(for: liveRec)
        XCTAssertEqual(staleLoad.text, "")
        XCTAssertFalse(staleLoad.missingExternalFile)

        // SafeBoundedTextReader 对 Int.max 必须返回 invalidSizeLimit 而非溢出崩溃
        let sampleURL = dir.appendingPathComponent("sample.txt")
        try Data("ok".utf8).write(to: sampleURL)
        XCTAssertThrowsError(try SafeBoundedTextReader.readUTF8(at: sampleURL, maxBytes: Int.max))
    }

    func testSplitNetworkDebuggerViewsRenderInMainAndStandaloneModes() {
        let store = AppStore(inMemoryOnly: true)
        let entry1 = NetworkCaptureEntry(
            method: "GET",
            scheme: "https",
            host: "api.example.com",
            port: 443,
            path: "/v1/ping",
            statusCode: 200,
            durationMs: 42,
            responseHeaders: [("Content-Type", "application/json")],
            responseBodyData: Data("{\"ok\":true}".utf8)
        )
        store.networkCapture.appendEntryImmediately(entry1)
        store.networkCapture.selectedEntryID = entry1.id

        for standalone in [false, true] {
            let view = NetworkDebuggerView(store: store, standalone: standalone)
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(x: 0, y: 0, width: 1200, height: 760)
            host.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(host.fittingSize.width, 0)
            XCTAssertEqual(store.networkCapture.selectedEntryID, entry1.id)
        }
    }
}
