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

    // MARK: - TestFlight 打包前 Build 号冲突处理（历史弹窗回调兼容入口）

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
            guard let token = try? AppStoreConnectAPIService.makeAuthorizationToken(credentials: credentials),
                  let reviewed = try? await AppStoreConnectAPIService.reviewedGroups(appID: appID, token: token) else {
                return (false, appID, res.builds, [], "无法读取完整测试组，未发送请求")
            }
            groups = reviewed.map { $0.attributes.name }
        } else {
            groups = []
        }
        return (res.succeeded, res.appID, res.builds, groups, res.message)
    }

    func cockpitSetExportCompliance(
        buildID: String,
        appLabel: String = "",
        bundleID: String = "",
        version: String = "",
        buildNumber: String = "",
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
        let msg = ok ? "已声明免出口合规（不使用非豁免加密）" : "更新出口合规状态失败"
        activityCenter.record(
            category: .distribution,
            status: ok ? .succeeded : .failed,
            title: ok ? "TestFlight 出口合规已更新" : "TestFlight 出口合规更新失败",
            detail: msg
        )
        showToast(msg, isError: !ok)
        return (ok, msg)
    }

    nonisolated static func formatCockpitApprovalSummary(
        appLabel: String,
        bundleID: String,
        version: String,
        buildNumber: String,
        buildID: String,
        detail: String
    ) -> String {
        var lines: [String] = []
        let cleanApp = appLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanApp.isEmpty && !cleanBundle.isEmpty && cleanApp != cleanBundle {
            lines.append("应用：\(cleanApp)（\(cleanBundle)）")
        } else if !cleanBundle.isEmpty {
            lines.append("应用：\(cleanBundle)")
        } else if !cleanApp.isEmpty {
            lines.append("应用：\(cleanApp)")
        }
        if !version.isEmpty || !buildNumber.isEmpty {
            let verText = version.isEmpty ? "Build \(buildNumber)" : "v\(version) (Build \(buildNumber))"
            lines.append("版本：\(verText)")
        }
        lines.append("构建标识：\(buildID)")
        lines.append(detail)
        return lines.joined(separator: "\n")
    }

    func cockpitSyncWhatsNew(
        buildID: String,
        whatsNew: String,
        locale: String = "zh-Hans",
        credentials: ASCCredentials
    ) async -> (Bool, String) {
        guard let token = try? AppStoreConnectAPIService.makeAuthorizationToken(credentials: credentials) else {
            return (false, "ASC 鉴权令牌生成失败")
        }
        let text = whatsNew.trimmingCharacters(in: .whitespacesAndNewlines)
        guard UUID(uuidString: buildID) != nil, !text.isEmpty, text.count <= 4000,
              locale.range(of: #"^[a-z]{2,3}(-[a-zA-Z]{2,4})?$"#, options: .regularExpression) != nil else {
            return (false, "构建、语言代码或说明长度无效")
        }
        let previous = try? await AppStoreConnectAPIService.localization(buildID: buildID, locale: locale, token: token)
        if previous?.attributes.whatsNew == text {
            showToast("TestFlight 测试说明与当前内容一致")
            return (true, "平台正文一致，无需重复写入")
        }
        let ok = await AppStoreConnectAPIService.syncWhatToTest(
            buildID: buildID,
            locale: locale,
            whatsNew: text,
            token: token,
            previous: previous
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
        do {
            let groups = try await AppStoreConnectAPIService.reviewedGroups(appID: appID, token: token)
            var results = [String]()
            var verified = 0
            for name in Set(groupNames).sorted() {
                let matches = groups.filter { $0.attributes.name == name }
                guard matches.count == 1, let group = matches.first else {
                    results.append("\(name) · 未找到同名测试组")
                    continue
                }
                let linkedState = await AppStoreConnectAPIService.associated(groupID: group.id, buildID: buildID, token: token)
                if linkedState == .present {
                    verified += 1
                    results.append("\(name) · 已关联")
                    continue
                }
                let response = await AppStoreConnectAPIService.associate(group, appID: appID, buildID: buildID, token: token)
                if response.linked {
                    verified += 1
                    results.append("\(name) · 已成功关联")
                } else {
                    results.append("\(name) · 关联未确认（状态码 \(response.code.map(String.init) ?? "-")）")
                }
            }
            let ok = verified > 0 && verified == results.count
            let msg = results.joined(separator: "；")
            showToast(ok ? "已关联 \(verified) 个测试组" : msg, isError: !ok)
            return (ok, msg)
        } catch {
            showToast(error.localizedDescription, isError: true)
            return (false, error.localizedDescription)
        }
    }

    func cockpitSubmitExternalReview(
        buildID: String,
        appLabel: String = "",
        bundleID: String = "",
        version: String = "",
        buildNumber: String = "",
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
