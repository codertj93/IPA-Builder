import Foundation
import SwiftUI

nonisolated struct ASCBuildConflictAlertContext: Identifiable, Sendable, Equatable {
    var id: UUID = UUID()
    var projectID: UUID
    var projectName: String
    var bundleID: String
    var localVersion: String
    var localBuildNumber: Int
    var remoteLatestBuildNumber: Int

    var retry: BuildRetryOption? = nil
    var originalProject: IOSProjectRecord? = nil

    var suggestedBuildNumber: Int? {
        let latest = max(localBuildNumber, remoteLatestBuildNumber)
        guard latest >= 0, latest < Int.max else { return nil }
        return latest + 1
    }
}

extension AppStore {
    // MARK: - ASC 凭证解析

    func activeASCCredentials(for projectID: UUID? = nil) -> ASCCredentials? {
        if let pid = projectID,
           let proj = projects.first(where: { $0.id == pid }),
           let selectedID = proj.selectedDistributionID,
           let selected = distributionProfiles.first(where: { $0.id == selectedID && $0.platform == .testFlight }) {
            let creds = ASCCredentials(
                keyID: selected.ascKeyID,
                issuerID: selected.ascIssuerID,
                p8KeyPath: selected.ascP8FilePath
            )
            if creds.isValid && FileManager.default.fileExists(atPath: creds.p8KeyPath) {
                return creds
            }
        }
        for profile in distributionProfiles where profile.platform == .testFlight && profile.isEnabled {
            let creds = ASCCredentials(
                keyID: profile.ascKeyID,
                issuerID: profile.ascIssuerID,
                p8KeyPath: profile.ascP8FilePath
            )
            if creds.isValid && FileManager.default.fileExists(atPath: creds.p8KeyPath) {
                return creds
            }
        }
        for profile in distributionProfiles where profile.platform == .testFlight {
            let creds = ASCCredentials(
                keyID: profile.ascKeyID,
                issuerID: profile.ascIssuerID,
                p8KeyPath: profile.ascP8FilePath
            )
            if creds.isValid && FileManager.default.fileExists(atPath: creds.p8KeyPath) {
                return creds
            }
        }
        return nil
    }

    // MARK: - TestFlight 打包前 Build 号冲突预检

    func runASCPreBuildCheckAndStart(for projectID: UUID, retry: BuildRetryOption? = nil) {
        guard let proj = projects.first(where: { $0.id == projectID }),
              let scan = proj.lastScan else {
            startBuild(for: projectID, retry: retry)
            return
        }
        guard proj.selectedPackagingType == .testFlight,
              proj.buildIncrementStrategy == .none,
              let creds = activeASCCredentials(for: projectID),
              !scan.bundleIdentifier.isEmpty,
              let localBuild = Int(scan.buildNumber.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            startBuild(for: projectID, retry: retry)
            return
        }

        isCheckingPreBuildGit = true
        let bundleID = scan.bundleIdentifier
        let projectName = proj.displayTitle
        let localVersion = scan.marketingVersion

        Task {
            let remoteLatest = await withTaskGroup(of: Int?.self) { group -> Int? in
                group.addTask {
                    await AppStoreConnectAPIService.fetchLatestBuildNumber(bundleID: bundleID, credentials: creds)
                }
                group.addTask {
                    try? await Task.sleep(for: .seconds(4.5))
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }

            self.isCheckingPreBuildGit = false
            guard self.projects.first(where: { $0.id == projectID }) == proj else {
                self.showToast("工程配置已变化，请复核后重新打包", isError: true)
                return
            }
            if let remoteLatest, remoteLatest >= localBuild {
                self.pendingASCBuildConflictAlert = ASCBuildConflictAlertContext(
                    projectID: projectID,
                    projectName: projectName,
                    bundleID: bundleID,
                    localVersion: localVersion,
                    localBuildNumber: localBuild,
                    remoteLatestBuildNumber: remoteLatest,
                    retry: retry,
                    originalProject: proj
                )
            } else {
                self.startBuild(for: projectID, retry: retry)
            }
        }
    }

    /// 弹窗可能在配置已修改后才被确认，写源码前与启动前必须分别复核。
    /// - Parameters:
    ///   - context: 本次冲突的原始工程和云端构建号。
    ///   - increment: 是否已明确选择写回建议构建号。
    func resolveASCBuildConflictAndStart(_ context: ASCBuildConflictAlertContext, increment: Bool = true) {
        guard pendingASCBuildConflictAlert == context else { return }
        pendingASCBuildConflictAlert = nil
        guard !isBuildLaunchBusy, let original = context.originalProject,
              projects.first(where: { $0.id == context.projectID }) == original else {
            showToast("工程配置已变化或已有任务在运行，请重新确认", isError: true)
            return
        }
        guard increment else {
            startBuild(for: context.projectID, retry: context.retry)
            return
        }
        guard let next = context.suggestedBuildNumber else {
            showToast("Build 号超出可递增范围，请手动调整", isError: true)
            return
        }
        isResolvingBuildConflict = true
        Task { [weak self] in
            guard let self else { return }
            await self.saveVersionAndBuild(for: context.projectID, version: context.localVersion, build: String(next))
            self.isResolvingBuildConflict = false
            var expected = original
            expected.lastScan?.buildNumber = String(next)
            guard let current = self.projects.first(where: { $0.id == context.projectID }),
                  current.matchesBuildSelection(expected) else {
                self.showToast("未确认 Build 写回成功或工程已变化，已停止打包", isError: true)
                return
            }
            self.activityCenter.record(
                category: .distribution,
                status: .succeeded,
                title: "已自动递增 Build 号至 \(next)",
                detail: "避免与 App Store Connect 云端 Build \(context.remoteLatestBuildNumber) 冲突",
                projectID: context.projectID
            )
            self.startBuild(for: context.projectID, retry: context.retry == .increment ? nil : context.retry)
        }
    }

    // MARK: - TestFlight 驾驶舱操作

    func loadTestFlightCockpitBuilds(
        bundleID: String,
        credentials: ASCCredentials
    ) async -> (succeeded: Bool, appID: String?, builds: [ASCBuildSummaryItem], betaGroups: [String], message: String) {
        let res = await AppStoreConnectAPIService.fetchRecentBuilds(
            bundleID: bundleID,
            credentials: credentials,
            limit: 10
        )
        let groups: [String]
        if let appID = res.appID {
            groups = await AppStoreConnectAPIService.fetchBetaGroupNames(appID: appID, credentials: credentials)
        } else {
            groups = []
        }
        return (res.succeeded, res.appID, res.builds, groups, res.message)
    }

    func cockpitSetExportCompliance(
        buildID: String,
        credentials: ASCCredentials
    ) async -> (Bool, String) {
        guard let token = try? AppStoreConnectAPIService.makeAuthorizationToken(credentials: credentials) else {
            return (false, "ASC 鉴权令牌生成失败，请核对 .p8 密钥")
        }
        let ok = await AppStoreConnectAPIService.setExportCompliance(
            buildID: buildID,
            usesNonExemptEncryption: false,
            token: token
        )
        let msg = ok ? "已声明免出口合规（usesNonExemptEncryption = false）" : "更新出口合规状态失败"
        activityCenter.record(
            category: .distribution,
            status: ok ? .succeeded : .failed,
            title: ok ? "TestFlight 出口合规已更新" : "TestFlight 出口合规更新失败",
            detail: msg
        )
        showToast(msg, isError: !ok)
        return (ok, msg)
    }

    func cockpitSyncWhatsNew(
        buildID: String,
        whatsNew: String,
        credentials: ASCCredentials
    ) async -> (Bool, String) {
        guard let token = try? AppStoreConnectAPIService.makeAuthorizationToken(credentials: credentials) else {
            return (false, "ASC 鉴权令牌生成失败")
        }
        let ok = await AppStoreConnectAPIService.syncWhatToTest(
            buildID: buildID,
            locale: "zh-Hans",
            whatsNew: whatsNew,
            token: token
        )
        let msg = ok ? "已将测试说明写入 TestFlight（What to Test）" : "写入 TestFlight 测试说明失败"
        activityCenter.record(
            category: .distribution,
            status: ok ? .succeeded : .failed,
            title: ok ? "TestFlight 测试说明已同步" : "TestFlight 测试说明同步失败",
            detail: msg
        )
        showToast(msg, isError: !ok)
        return (ok, msg)
    }

    func cockpitDispatchBetaGroups(
        buildID: String,
        appID: String,
        groupNames: [String],
        credentials: ASCCredentials
    ) async -> (Bool, String) {
        guard let token = try? AppStoreConnectAPIService.makeAuthorizationToken(credentials: credentials) else {
            return (false, "ASC 鉴权令牌生成失败")
        }
        let count = await AppStoreConnectAPIService.dispatchToBetaGroups(
            buildID: buildID,
            appID: appID,
            groupNames: groupNames,
            token: token
        )
        let ok = count > 0
        let msg = ok ? "已分发至 \(count) 个 TestFlight 测试组" : "未匹配到指定测试组，请检查组名拼写"
        activityCenter.record(
            category: .distribution,
            status: ok ? .succeeded : .failed,
            title: ok ? "TestFlight 测试组分发完成" : "TestFlight 测试组分发未命中",
            detail: msg
        )
        showToast(msg, isError: !ok)
        return (ok, msg)
    }

    func cockpitSubmitExternalReview(
        buildID: String,
        credentials: ASCCredentials
    ) async -> (Bool, String) {
        let res = await AppStoreConnectAPIService.submitBuildForExternalBetaReview(
            buildID: buildID,
            credentials: credentials
        )
        activityCenter.record(
            category: .distribution,
            status: res.succeeded ? .succeeded : .failed,
            title: res.succeeded ? "TestFlight 外测审核已提交" : "TestFlight 外测审核提交失败",
            detail: res.message
        )
        showToast(res.message, isError: !res.succeeded)
        return (res.succeeded, res.message)
    }

    // MARK: - 真机 UDID 一键授权与描述文件安全更新

    func authorizeRealDeviceAndSyncProfile(
        device: ConnectedIOSDevice,
        projectID: UUID,
        candidate: ASCProfileCandidate,
        strategy: ASCProfileUpdateStrategy,
        credentials: ASCCredentials
    ) async -> (succeeded: Bool, installedProfilePath: String?, message: String) {
        let res = await AppStoreConnectAPIService.authorizeDeviceAndSyncProfile(
            deviceName: device.name,
            udid: device.udid,
            candidate: candidate,
            strategy: strategy,
            credentials: credentials
        )
        activityCenter.record(
            category: .device,
            status: res.succeeded ? .succeeded : .failed,
            title: res.succeeded ? "真机 UDID 授权与描述文件同步成功" : "真机 UDID 授权失败",
            detail: "\(device.name) · \(res.message)",
            projectID: projectID
        )
        if res.succeeded {
            await refreshSigningAssets()
            await rescanProject(id: projectID)
            showToast(res.message)
        } else {
            showToast(res.message, isError: true)
        }
        return res
    }
}
