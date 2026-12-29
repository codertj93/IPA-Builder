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
        let summary = Self.formatCockpitApprovalSummary(
            appLabel: appLabel,
            bundleID: bundleID,
            version: version,
            buildNumber: buildNumber,
            buildID: buildID,
            detail: "确认已核实应用出口合规依据，声明本构建不使用非豁免加密算法。"
        )
        guard let permit = authorize("声明不使用非豁免加密", recordID: nil, target: credentials.issuerID + buildID,
                                     body: summary) else { return (false, "未获批准") }
        let accepted = await AppStoreConnectAPIService.setExportCompliance(
            buildID: buildID,
            usesNonExemptEncryption: false,
            token: token
        )
        let observed = accepted ? try? await AppStoreConnectAPIService.readGroupBuild(buildID, token: token) : nil
        let ok = observed?.data.attributes.usesNonExemptEncryption == false
        completeAttempt(permit, success: ok)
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
        let previous: AppStoreConnectAPIService.Localization?
        do { previous = try await AppStoreConnectAPIService.localization(buildID: buildID, locale: locale, token: token) }
        catch { return (false, "未能确认旧说明，未发送") }
        if previous?.attributes.whatsNew == text { return (true, "平台正文一致，无需写入") }
        guard let permit = authorize("同步测试说明", recordID: nil, target: credentials.issuerID + buildID + locale.lowercased(),
                                     body: "\(credentials.issuerID) · \(buildID) · \(locale)\n旧稿\n\(previous?.attributes.whatsNew ?? "无")\n新稿\n\(text)") else { return (false, "未获批准") }
        let ok = await AppStoreConnectAPIService.syncWhatToTest(
            buildID: buildID,
            locale: locale,
            whatsNew: text,
            token: token, previous: previous
        )
        completeAttempt(permit, success: ok)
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

    /// 查询仅保存观测，不补记上次写入成功，也不会触发分组或通知。
    func reconcileGroups(buildID: String, appID: String, credentials: ASCCredentials) async {
        do {
            let token = try AppStoreConnectAPIService.makeAuthorizationToken(credentials: credentials)
            let groups = try await AppStoreConnectAPIService.reviewedGroups(appID: appID, token: token)
            let labels = groups.map { "\($0.attributes.name) · \($0.id)" }
            guard Self.review("只读核对测试组", "\(appID) · \(buildID)\n" + labels.joined(separator: "\n")) else { return }
            let key = [credentials.issuerID, appID, buildID].joined(separator: "/")
            let generation = UUID()
            if deliveryState.groupQueries == nil { deliveryState.groupQueries = [:] }
            deliveryState.groupQueries?[key] = generation
            guard await AppStoreConnectAPIService.belongsToApp(buildID: buildID, appID: appID, token: token) else {
                throw RepositoryIssue("无法确认构建所属应用")
            }
            let build = try await AppStoreConnectAPIService.readGroupBuild(buildID, token: token)
            var observations = [String: DeliveryState.GroupObservation]()
            var rows = [String]()
            for group in groups {
                try Task.checkCancellation()
                let linked = await AppStoreConnectAPIService.associated(groupID: group.id, buildID: buildID, token: token)
                let status = linked == .unknown ? "关系未知" : build.status(internalGroup: group.attributes.isInternalGroup, linked: linked == .present, now: Date())
                observations[key + "/" + group.id] = .init(checkedAt: Date(), member: linked == .unknown ? nil : linked == .present,
                                                            available: status == "可测试", detail: status)
                rows.append("\(group.attributes.name) · \(group.id) · \(status)")
            }
            guard deliveryState.groupQueries?[key] == generation, !Task.isCancelled else { return }
            if deliveryState.groupRelations == nil { deliveryState.groupRelations = [:] }
            deliveryState.groupRelations?.merge(observations) { _, latest in latest }
            if deliveryState.groupObservations == nil { deliveryState.groupObservations = [:] }
            deliveryState.groupObservations?[key] = ["核对时间 " + Date().formatted()] + rows
            deliveryState.capGroupObservations()
            persist(immediately: true)
        } catch { showToast("组状态未更新，请核对权限及连接", isError: true) }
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
                guard matches.count == 1, let group = matches.first else { results.append("\(name) · 名称不唯一或已移除"); continue }
                let label = "\(name) · \(group.id)"
                switch await AppStoreConnectAPIService.associated(groupID: group.id, buildID: buildID, token: token) {
                case .unknown:
                    results.append(label + " · 关系未知，未发送")
                    continue
                case .absent: break
                case .present:
                    results.append(label + " · 已有关联，未确认可用性")
                    verified += 1
                    continue
                }
                guard group.attributes.publicLinkEnabled == false, group.attributes.autoNotifyEnabled == false, group.attributes.hasAccessToAllBuilds == false else {
                    results.append(label + " · 无法排除公开链接、自动通知或自动分组")
                    continue
                }
                let kind = group.attributes.isInternalGroup ? "内部" : "外部"
                guard let permit = authorize("关联测试组", recordID: nil, target: credentials.issuerID + buildID + group.id,
                                             body: "\(credentials.issuerID) · \(appID) · \(buildID)\n\(kind) · \(label)\n公开链接、自动通知、全量分组均已关闭") else {
                    results.append(label + " · 未批准或待核对")
                    continue
                }
                let response = await AppStoreConnectAPIService.associate(group, appID: appID, buildID: buildID, token: token)
                guard response.sent else {
                    if let index = deliveryState.attempts.firstIndex(where: { $0.id == permit }) {
                        deliveryState.attempts[index].rejected = true
                        persist(immediately: true)
                    }
                    results.append(label + " · 审批后条件变化或查询失败，未提交，请重新核对")
                    continue
                }
                let ok = response.linked
                deliveryState.recordGroupResponse(id: permit, code: response.code, membership: ok)
                persist(immediately: true)
                if deliveryState.attempts.contains(where: { $0.id == permit && $0.rejected == true }) {
                    results.append(label + " · 请求明确被拒，请核对权限后重新审批")
                    continue
                }
                if ok { verified += 1 }
                results.append(label + (ok ? " · 已关联，未确认可用性" : " · 待核对"))
            }
            return (verified > 0 && verified == results.count, results.joined(separator: "\n"))
        } catch { return (false, error.localizedDescription) }
    }

    func cockpitSubmitExternalReview(
        buildID: String,
        appLabel: String = "",
        bundleID: String = "",
        version: String = "",
        buildNumber: String = "",
        credentials: ASCCredentials
    ) async -> (Bool, String) {
        let summary = Self.formatCockpitApprovalSummary(
            appLabel: appLabel,
            bundleID: bundleID,
            version: version,
            buildNumber: buildNumber,
            buildID: buildID,
            detail: "确认提交该构建至 TestFlight 外部测试审核。"
        )
        guard let permit = authorize("提交外部审核", recordID: nil, target: credentials.issuerID + buildID,
                                     body: summary) else { return (false, "未获批准") }
        let res = await AppStoreConnectAPIService.submitBuildForExternalBetaReview(
            buildID: buildID,
            credentials: credentials
        )
        completeAttempt(permit, success: res.succeeded)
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
