import Foundation
import AppKit
import UniformTypeIdentifiers

/// 全局签名资产三态加载、并发合并、代次防覆盖回填与手动签名保护逻辑。
extension AppStore {
    /// 构建前是否需要先等待首轮签名资产加载收敛（纯内存或自定义目录仅在注入测试加载器时等待）。
    var shouldAutoLoadSigningAssetsBeforeBuild: Bool {
        if inMemoryOnly || isCustomStorageDirectory {
            return hasCustomSigningAssetsLoader
        }
        return true
    }

    /// 构建或队列启动前是否需要等待在途或首轮签名资产加载收敛（含 `ready` 态发起的强制刷新）。
    var needsToWaitForSigningAssetsBeforeBuild: Bool {
        guard shouldAutoLoadSigningAssetsBeforeBuild else { return false }
        return signingAssetsLoadState.isPending || activeSigningRefreshTask != nil || isLoadingSigningAssets
    }

    var canAutoReplaceManualProfiles: Bool {
        !lastProfilesOutcome.isDegraded
    }

    var canAutoReplaceManualIdentities: Bool {
        !lastIdentitiesOutcome.isDegraded
    }

    /// 供构建与批量队列在修改任何工程签名、消费重导路径或标记 running 前调用：
    /// 仅在未完成首轮加载或正在加载中时加入等待（`force: false` 绝不触发多余二次刷新）。
    func ensureSigningAssetsLoadedIfNeeded() async {
        guard shouldAutoLoadSigningAssetsBeforeBuild else { return }
        if signingAssetsLoadState.isPending || activeSigningRefreshTask != nil || isLoadingSigningAssets {
            await refreshSigningAssets(force: false)
        }
    }

    var expiredProvisioningProfiles: [ProvisioningProfileInfo] {
        localProvisioningProfiles.filter(\.isExpired)
    }

    var expiringSoonProvisioningProfiles: [ProvisioningProfileInfo] {
        localProvisioningProfiles.filter { profile in
            guard !profile.isExpired, let days = profile.daysUntilExpiration else { return false }
            return days <= 14
        }
    }

    /// 刷新全局签名资产（描述文件、签名证书、Xcode 开发者团队）：
    /// - `force == false`（纯等待加入）：若已有在途刷新则直接等待该轮完成，若已加载则立即返回；
    /// - `force == true`（显式失效重刷）：若已有在途刷新则排队补跑一轮，并在进入加载时立即置状态；
    /// - 通过单调代次号防止旧刷新（或被删除操作失效的在途读）覆盖新状态或复活已删除工程；
    /// - 失败保留上次有效快照，部分解析失败禁止自动改投已有显式手签配置；
    /// - 回填过程绝不反向触发 `persist()`。
    func refreshSigningAssets(force: Bool = true) async {
        if let activeTask = activeSigningRefreshTask {
            if force {
                pendingSigningRefreshRequested = true
            }
            await activeTask.value
            if !pendingSigningRefreshRequested {
                return
            }
        } else if !force && hasCompletedSigningAssetsLoad {
            return
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            repeat {
                self.pendingSigningRefreshRequested = false
                await self.performSingleSigningAssetsRefresh()
            } while self.pendingSigningRefreshRequested
        }
        activeSigningRefreshTask = task
        await task.value
        if activeSigningRefreshTask == task {
            activeSigningRefreshTask = nil
        }
    }

    private func performSingleSigningAssetsRefresh() async {
        signingRefreshGeneration &+= 1
        let generation = signingRefreshGeneration
        isLoadingSigningAssets = true
        if !hasCompletedSigningAssetsLoad || signingAssetsLoadState.isDegraded {
            signingAssetsLoadState = .loading
        }
        defer {
            if signingRefreshGeneration == generation {
                isLoadingSigningAssets = false
            }
        }

        let loader = signingAssetsLoader
        let snapshot = await loader()
        // 若期间被用户删除/导入操作推进了代次，丢弃可能含已删文件的迟到快照
        guard signingRefreshGeneration == generation else { return }

        applySigningAssetSnapshot(snapshot)
    }

    func applySigningAssetSnapshot(_ snapshot: SigningAssetLoadSnapshot) {
        lastProfilesOutcome = snapshot.profiles
        lastIdentitiesOutcome = snapshot.identities
        lastTeamsOutcome = snapshot.teams
        hasCompletedSigningAssetsLoad = true

        switch snapshot.profiles {
        case .loaded(let items, _):
            localProvisioningProfiles = items
        case .sourceMissing:
            localProvisioningProfiles = []
        case .failed:
            // 保留上次有效快照，严禁清空已有描述文件缓存
            break
        }

        switch snapshot.identities {
        case .loaded(let items, _):
            localSigningIdentities = items
        case .sourceMissing:
            localSigningIdentities = []
        case .failed:
            // 保留上次有效快照，严禁清空已有证书缓存
            break
        }

        switch snapshot.teams {
        case .loaded(let items, _):
            localXcodeDeveloperTeams = items
        case .sourceMissing:
            localXcodeDeveloperTeams = []
        case .failed:
            // 保留上次有效快照，严禁清空已有开发者团队缓存
            break
        }

        toolchainInfo.signingIdentityCount = localSigningIdentities.count
        toolchainInfo.provisioningProfileCount = localProvisioningProfiles.count

        let degradedReasons = [
            snapshot.profiles.failureReason,
            snapshot.identities.failureReason,
            snapshot.teams.failureReason
        ].compactMap { $0 }

        if degradedReasons.isEmpty {
            signingAssetsLoadState = .ready
        } else {
            signingAssetsLoadState = .degraded(degradedReasons.joined(separator: "；"))
        }

        backfillSigningAssetsToProjects(
            updateProfiles: !snapshot.profiles.isFailed,
            updateIdentities: !snapshot.identities.isFailed,
            updateTeams: !snapshot.teams.isFailed,
            removedProfileUUIDs: [],
            shouldPersistChanges: false
        )
    }

    /// 将当前最后已知有效的全局签名资产合并到单个新扫描或热刷新出的 `ProjectScanResult` 上：
    /// - 正常/缺失态同步最新全局值；
    /// - 失败态严禁把单次失败投影出的空数组写回覆盖工程，改用全局保留的上次有效快照（若全局尚空则保留该工程原 `lastScan` 有效资产）。
    func mergeCurrentSigningAssets(into scan: inout ProjectScanResult, for project: IOSProjectRecord) {
        let previousScan = project.lastScan

        if hasCompletedSigningAssetsLoad {
            if !lastProfilesOutcome.isFailed {
                scan.allLocalProfiles = localProvisioningProfiles
                scan.matchedProfiles = ProjectScanner.matchProfiles(
                    localProvisioningProfiles,
                    bundleID: scan.bundleIdentifier,
                    developmentTeam: scan.developmentTeam
                )
            } else if !localProvisioningProfiles.isEmpty {
                scan.allLocalProfiles = localProvisioningProfiles
                scan.matchedProfiles = ProjectScanner.matchProfiles(
                    localProvisioningProfiles,
                    bundleID: scan.bundleIdentifier,
                    developmentTeam: scan.developmentTeam
                )
            } else if let prev = previousScan {
                if !prev.allLocalProfiles.isEmpty {
                    scan.allLocalProfiles = prev.allLocalProfiles
                    scan.matchedProfiles = ProjectScanner.matchProfiles(
                        prev.allLocalProfiles,
                        bundleID: scan.bundleIdentifier,
                        developmentTeam: scan.developmentTeam
                    )
                } else if !prev.matchedProfiles.isEmpty {
                    scan.matchedProfiles = prev.matchedProfiles
                }
            }

            if !lastIdentitiesOutcome.isFailed {
                scan.signingIdentities = localSigningIdentities
            } else if !localSigningIdentities.isEmpty {
                scan.signingIdentities = localSigningIdentities
            } else if let prev = previousScan, !prev.signingIdentities.isEmpty {
                scan.signingIdentities = prev.signingIdentities
            }

            if !lastTeamsOutcome.isFailed {
                scan.xcodeDeveloperTeams = localXcodeDeveloperTeams
                scan.matchedXcodeTeam = localXcodeDeveloperTeams.first {
                    !$0.teamID.isEmpty && $0.teamID == scan.developmentTeam
                }
            } else if !localXcodeDeveloperTeams.isEmpty {
                scan.xcodeDeveloperTeams = localXcodeDeveloperTeams
                scan.matchedXcodeTeam = localXcodeDeveloperTeams.first {
                    !$0.teamID.isEmpty && $0.teamID == scan.developmentTeam
                }
            } else if let prev = previousScan {
                if !prev.xcodeDeveloperTeams.isEmpty {
                    scan.xcodeDeveloperTeams = prev.xcodeDeveloperTeams
                }
                if prev.matchedXcodeTeam != nil {
                    scan.matchedXcodeTeam = prev.matchedXcodeTeam
                }
            }
        }
        recomputeDerivedSigningFields(in: &scan, for: project)
    }

    /// 在最终签名选择确定后重算 `availablePackagingTypes` 与 `readinessReport`，保证存储派生值与最终配置严格一致。
    func recomputeDerivedSigningFields(in scan: inout ProjectScanResult, for project: IOSProjectRecord) {
        scan.availablePackagingTypes = ProjectScanner.computePackagingAvailability(
            configurations: scan.configurations,
            codeSignStyle: scan.codeSignStyle,
            developmentTeam: scan.developmentTeam,
            matchedProfiles: scan.matchedProfiles,
            identities: scan.signingIdentities,
            matchedXcodeTeam: scan.matchedXcodeTeam
        )
        let effectiveHasXcode = toolchainInfo.hasXcodebuild
            || scan.readinessReport.items.first(where: { $0.id == "xcode" })?.severity == .passed
        scan.readinessReport = ProjectScanner.evaluateReadiness(
            scan: scan,
            packagingType: project.selectedPackagingType,
            signingMode: project.signingMode,
            manualIdentity: project.manualSigningIdentityName,
            manualProfileUUID: project.manualProfileUUID,
            extensionManualProfileUUIDs: project.extensionManualProfileUUIDs,
            hasXcodebuild: effectiveHasXcode
        )
    }

    /// 按当前工程列表原子回填全局签名资产：先合并资产 → 再做受保护的手动签名匹配 → 最后重算全部派生报告。
    func backfillSigningAssetsToProjects(
        updateProfiles: Bool,
        updateIdentities: Bool,
        updateTeams: Bool,
        removedProfileUUIDs: Set<String> = [],
        shouldPersistChanges: Bool = false
    ) {
        for idx in projects.indices {
            guard var scan = projects[idx].lastScan else { continue }

            if !removedProfileUUIDs.isEmpty {
                scan.allLocalProfiles.removeAll { removedProfileUUIDs.contains($0.uuid) }
                scan.matchedProfiles.removeAll { removedProfileUUIDs.contains($0.uuid) }
                if removedProfileUUIDs.contains(projects[idx].manualProfileUUID) {
                    projects[idx].manualProfileUUID = ""
                }
                projects[idx].extensionManualProfileUUIDs = projects[idx].extensionManualProfileUUIDs.filter {
                    !removedProfileUUIDs.contains($0.value)
                }
            }

            if updateProfiles {
                scan.allLocalProfiles = localProvisioningProfiles
                scan.matchedProfiles = ProjectScanner.matchProfiles(
                    localProvisioningProfiles,
                    bundleID: scan.bundleIdentifier,
                    developmentTeam: scan.developmentTeam
                )
            }

            if updateIdentities {
                scan.signingIdentities = localSigningIdentities
            }

            if updateTeams {
                scan.xcodeDeveloperTeams = localXcodeDeveloperTeams
                scan.matchedXcodeTeam = localXcodeDeveloperTeams.first {
                    !$0.teamID.isEmpty && $0.teamID == scan.developmentTeam
                }
            }

            projects[idx].lastScan = scan

            // 仅手动模式执行受保护的手动/扩展匹配；非手动模式绝不篡改已保存的显式扩展绑定
            if projects[idx].signingMode == .manual {
                autoMatchManualSigning(for: &projects[idx])
            }

            // 最后基于最终选定的签名配置重算派生字段，避免存储的 readinessReport 与最终选择不一致
            if var settledScan = projects[idx].lastScan {
                recomputeDerivedSigningFields(in: &settledScan, for: projects[idx])
                projects[idx].lastScan = settledScan
            }
        }

        invalidateSigningEvaluationCaches()
        if shouldPersistChanges {
            persist()
        }
    }

    /// 按实际构建依赖计算签名资产失败或部分解析失败时的阻断项：
    /// - 手动模式：保护主目标与扩展显式配置，无法验证时阻断；
    /// - 自动/默认模式：按实际依赖判断，保留已证明有效的付费云端托管签名路径（不因无关本地描述文件目录故障误阻断）。
    func signingAssetDegradationBlockers(
        for project: IOSProjectRecord,
        scan: ProjectScanResult
    ) -> [BuildReadinessItem] {
        var blockers: [BuildReadinessItem] = []

        if project.signingMode == .manual {
            if lastProfilesOutcome.isFailed {
                blockers.append(BuildReadinessItem(
                    id: "signing-profiles-load-failed",
                    title: "本机描述文件读取失败",
                    detail: "\(lastProfilesOutcome.failureReason ?? "无法读取本地描述文件")，已保留原手动签名配置并阻断构建",
                    severity: .blocker,
                    suggestion: "请检查描述文件目录权限或移除损坏文件后点击重试刷新",
                    quickAction: .rescan
                ))
            } else if lastProfilesOutcome.hasPartialFailures {
                let targetType = project.selectedPackagingType.matchingProfileType
                let verifiedMain: ProvisioningProfileInfo? = {
                    guard !project.manualProfileUUID.isEmpty else { return nil }
                    return localProvisioningProfiles.first {
                        $0.uuid == project.manualProfileUUID
                            && !$0.isExpired
                            && $0.profileType == targetType
                            && (scan.bundleIdentifier.isEmpty || $0.matches(bundleIdentifier: scan.bundleIdentifier))
                    }
                }()
                if verifiedMain == nil {
                    blockers.append(BuildReadinessItem(
                        id: "signing-profiles-partial-main",
                        title: "部分描述文件解析失败，无法验证主目标手动签名",
                        detail: "检测到 \(lastProfilesOutcome.partialFailures) 份描述文件损坏或不可读，无法确认当前显式选择的描述文件，已保留原配置且不会自动改投其他文件",
                        severity: .blocker,
                        suggestion: "请修复或重新导入对应 .mobileprovision 后重试刷新",
                        quickAction: .rescan
                    ))
                }

                for ext in scan.extensionTargets {
                    let extUUID = project.extensionManualProfileUUIDs[ext.bundleIdentifier] ?? ""
                    guard !extUUID.isEmpty else { continue }
                    let verifiedExt = localProvisioningProfiles.first {
                        $0.uuid == extUUID
                            && !$0.isExpired
                            && $0.profileType == targetType
                            && $0.matches(bundleIdentifier: ext.bundleIdentifier)
                    }
                    if verifiedExt == nil {
                        blockers.append(BuildReadinessItem(
                            id: "signing-profiles-partial-ext-\(ext.bundleIdentifier)",
                            title: "无法验证扩展「\(ext.name)」的手动描述文件",
                            detail: "存在 \(lastProfilesOutcome.partialFailures) 份描述文件解析失败，无法确认该扩展显式绑定的描述文件，已保留原配置并阻断构建",
                            severity: .blocker,
                            suggestion: "请修复或重新导入扩展对应的 .mobileprovision 后重试刷新",
                            quickAction: .rescan
                        ))
                    }
                }
            }

            if lastIdentitiesOutcome.isFailed {
                blockers.append(BuildReadinessItem(
                    id: "signing-identities-load-failed",
                    title: "本机签名证书读取失败",
                    detail: "\(lastIdentitiesOutcome.failureReason ?? "无法读取钥匙串证书")，已保留原配置并阻断构建",
                    severity: .blocker,
                    suggestion: "请确认本机钥匙串已解锁后点击重试刷新",
                    quickAction: .rescan
                ))
            } else if lastIdentitiesOutcome.hasPartialFailures {
                let needsDist = project.selectedPackagingType != .development
                let verifiedCert = !project.manualSigningIdentityName.isEmpty && localSigningIdentities.contains {
                    $0.name == project.manualSigningIdentityName && $0.isDistribution == needsDist
                }
                if !verifiedCert {
                    blockers.append(BuildReadinessItem(
                        id: "signing-identities-partial-failed",
                        title: "部分签名证书解析失败，无法验证当前手签证书",
                        detail: "钥匙串证书输出存在解析异常，无法确认当前显式证书，已保留原配置并阻断构建",
                        severity: .blocker,
                        suggestion: "请检查钥匙串证书状态后重试刷新",
                        quickAction: .rescan
                    ))
                }
            }
        } else {
            let isAutomatic = project.signingMode == .automatic
                || (project.signingMode == .projectDefault && scan.codeSignStyle.lowercased() == "automatic")
            let hasVerifiedPaidCloudSigning = isAutomatic
                && !scan.developmentTeam.isEmpty
                && !lastTeamsOutcome.isFailed
                && (scan.matchedXcodeTeam?.isPaidDeveloperAccount == true)
                && project.selectedPackagingType != .enterprise
            let hasVerifiedEnterpriseCloudSigning = isAutomatic
                && !scan.developmentTeam.isEmpty
                && !lastTeamsOutcome.isFailed
                && (scan.matchedXcodeTeam?.isEnterpriseTeam == true)
                && project.selectedPackagingType == .enterprise
            let satisfiedByVerifiedCloudTeam = hasVerifiedPaidCloudSigning || hasVerifiedEnterpriseCloudSigning

            if isAutomatic && !scan.developmentTeam.isEmpty && lastTeamsOutcome.isFailed {
                blockers.append(BuildReadinessItem(
                    id: "signing-teams-load-failed",
                    title: "Xcode 开发者账号团队读取失败",
                    detail: "\(lastTeamsOutcome.failureReason ?? "无法读取 Xcode 账号偏好")，无法确认云端自动签名权限，已阻断构建",
                    severity: .blocker,
                    suggestion: "请确认 Xcode 偏好文件可读后点击重试刷新",
                    quickAction: .rescan
                ))
            }
            if !satisfiedByVerifiedCloudTeam && lastProfilesOutcome.isFailed {
                blockers.append(BuildReadinessItem(
                    id: "signing-profiles-load-failed",
                    title: "本机描述文件读取失败",
                    detail: "\(lastProfilesOutcome.failureReason ?? "无法读取描述文件")，请重试刷新后再打包",
                    severity: .blocker,
                    suggestion: "请检查描述文件目录权限或损坏文件后重试",
                    quickAction: .rescan
                ))
            }
            if !satisfiedByVerifiedCloudTeam && lastIdentitiesOutcome.isFailed {
                blockers.append(BuildReadinessItem(
                    id: "signing-identities-load-failed",
                    title: "本机签名证书读取失败",
                    detail: "\(lastIdentitiesOutcome.failureReason ?? "无法读取钥匙串证书")，请重试刷新后再打包",
                    severity: .blocker,
                    suggestion: "请解锁本机钥匙串后重试",
                    quickAction: .rescan
                ))
            }
        }

        return blockers
    }

    /// 当工程处于手动签名模式时，按当前打包类型自动匹配最合适的本地证书与匹配 Bundle ID 的有效描述文件；
    /// 若数据源存在解析失败或读取失败，严格保护用户原有显式手签配置，绝不自动改投或清空。
    func autoMatchManualSigning(for project: inout IOSProjectRecord) {
        guard project.signingMode == .manual, let scan = project.lastScan else { return }
        let needsDistribution = project.selectedPackagingType != .development

        // 1. 证书匹配：降级态下若用户已有显式证书，严禁覆盖或清空
        let currentCertMatches = !project.manualSigningIdentityName.isEmpty
            && scan.signingIdentities.contains(where: { $0.name == project.manualSigningIdentityName && $0.isDistribution == needsDistribution })
        if !currentCertMatches {
            let preserveExistingCert = !canAutoReplaceManualIdentities && !project.manualSigningIdentityName.isEmpty
            if !preserveExistingCert,
               let matchedCert = scan.signingIdentities.first(where: { $0.isDistribution == needsDistribution }) {
                project.manualSigningIdentityName = matchedCert.name
            }
        }

        // 2. 描述文件匹配：缺少 Bundle ID 时绝不自动选主签；
        //    仅从严格匹配当前 Bundle ID 且尊重显式 Team 的有效描述文件中挑选，绝不兜底匹配任意不相关 Bundle ID；
        //    降级/部分解析失败态下若用户已有显式 UUID，严禁自动改投或清空。
        let targetProfileType = project.selectedPackagingType.matchingProfileType
        let explicitTeam = project.manualTeamID.trimmingCharacters(in: .whitespacesAndNewlines)
        let preferredTeam = explicitTeam.isEmpty ? scan.developmentTeam : explicitTeam
        let hasValidBundleID = !scan.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        if hasValidBundleID {
            let currentProfileValid: Bool = {
                guard let prof = scan.allLocalProfiles.first(where: { $0.uuid == project.manualProfileUUID }) else { return false }
                let teamOK = explicitTeam.isEmpty || prof.teamID == explicitTeam
                return !prof.isExpired
                    && prof.profileType == targetProfileType
                    && prof.matches(bundleIdentifier: scan.bundleIdentifier)
                    && teamOK
            }()
            if !currentProfileValid {
                let preserveExistingProfile = !canAutoReplaceManualProfiles && !project.manualProfileUUID.isEmpty
                if !preserveExistingProfile {
                    let matchedCandidates = scan.matchedProfiles.filter {
                        !$0.isExpired
                            && $0.profileType == targetProfileType
                            && $0.matches(bundleIdentifier: scan.bundleIdentifier)
                            && (explicitTeam.isEmpty || $0.teamID == explicitTeam)
                    }
                    let allCandidates = scan.allLocalProfiles.filter {
                        !$0.isExpired
                            && $0.profileType == targetProfileType
                            && $0.matches(bundleIdentifier: scan.bundleIdentifier)
                            && (explicitTeam.isEmpty || $0.teamID == explicitTeam)
                    }
                    let bundleMatchedCandidate =
                        matchedCandidates.first(where: { !preferredTeam.isEmpty && $0.teamID == preferredTeam })
                        ?? matchedCandidates.first
                        ?? allCandidates.first(where: { !preferredTeam.isEmpty && $0.teamID == preferredTeam })
                        ?? allCandidates.first
                    if let matchedProf = bundleMatchedCandidate {
                        project.manualProfileUUID = matchedProf.uuid
                        if !matchedProf.teamID.isEmpty {
                            project.manualTeamID = matchedProf.teamID
                        }
                    } else {
                        if let existing = scan.allLocalProfiles.first(where: { $0.uuid == project.manualProfileUUID }),
                           existing.isExpired || !existing.matches(bundleIdentifier: scan.bundleIdentifier) {
                            project.manualProfileUUID = ""
                        }
                    }
                }
            }
        }

        // 3. 同步为所有 App Extension Target 自动匹配对应的有效描述文件
        autoMatchExtensionProfiles(for: &project)
    }

    /// 为工程中发现的每个 App Extension / Watch / AppClip Target 自动匹配本地最合适的有效描述文件。
    func autoMatchExtensionProfiles(for project: inout IOSProjectRecord) {
        guard let scan = project.lastScan else { return }
        let extBundleIDs = Set(scan.extensionTargets.map(\.bundleIdentifier))
        project.extensionManualProfileUUIDs = project.extensionManualProfileUUIDs.filter { extBundleIDs.contains($0.key) }

        let targetProfileType = project.selectedPackagingType.matchingProfileType
        for ext in scan.extensionTargets {
            let existingUUID = project.extensionManualProfileUUIDs[ext.bundleIdentifier] ?? ""
            let existingValid: Bool = {
                guard !existingUUID.isEmpty,
                      let prof = scan.allLocalProfiles.first(where: { $0.uuid == existingUUID }) else { return false }
                return !prof.isExpired
                    && prof.profileType == targetProfileType
                    && prof.matches(bundleIdentifier: ext.bundleIdentifier)
            }()
            if existingValid { continue }

            // 描述文件处于部分失败或读取失败态时，保留扩展原有显式手签 UUID，严禁推断删除或自动改投
            if !canAutoReplaceManualProfiles && !existingUUID.isEmpty {
                continue
            }

            let preferredTeam = ext.developmentTeam.isEmpty ? scan.developmentTeam : ext.developmentTeam
            let candidates = scan.allLocalProfiles.filter {
                !$0.isExpired
                    && $0.profileType == targetProfileType
                    && $0.matches(bundleIdentifier: ext.bundleIdentifier)
            }
            if let best = candidates.first(where: { !preferredTeam.isEmpty && $0.teamID == preferredTeam }) ?? candidates.first {
                project.extensionManualProfileUUIDs[ext.bundleIdentifier] = best.uuid
            } else if !existingUUID.isEmpty {
                project.extensionManualProfileUUIDs.removeValue(forKey: ext.bundleIdentifier)
            }
        }
    }

    func importGlobalProvisioningProfile() {
        guard !inMemoryOnly else { return }
        let panel = NSOpenPanel()
        panel.title = "选择要导入本机 Xcode 的 .mobileprovision 描述文件"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.item]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            if let imported = await ProjectScanner.importProvisioningProfile(from: url.path) {
                signingRefreshGeneration &+= 1
                await refreshSigningAssets(force: true)
                syncLocalProfilesToProjects()
                showToast("已导入描述文件「\(imported.name)」(\(imported.profileType.rawValue))")
            } else {
                showToast("无法解析所选 .mobileprovision 文件，请确认格式有效", isError: true)
            }
        }
    }

    @discardableResult
    func deleteProvisioningProfile(uuid: String) -> Bool {
        guard let profile = localProvisioningProfiles.first(where: { $0.uuid == uuid }) else { return false }
        if !inMemoryOnly {
            let fm = FileManager.default
            if !profile.filePath.isEmpty && fm.fileExists(atPath: profile.filePath) {
                do {
                    try fm.removeItem(atPath: profile.filePath)
                } catch {
                    showToast("移除描述文件失败：\(error.localizedDescription)", isError: true)
                    return false
                }
            }
        }
        // 推进代次废弃可能在途读取了旧文件 A 的并发刷新，若正在刷新则排队补刷一次
        signingRefreshGeneration &+= 1
        if activeSigningRefreshTask != nil {
            pendingSigningRefreshRequested = true
        }
        localProvisioningProfiles.removeAll { $0.uuid == uuid }
        toolchainInfo.provisioningProfileCount = localProvisioningProfiles.count
        syncLocalProfilesToProjects(removedUUIDs: [uuid])
        showToast("已移除描述文件「\(profile.name)」")
        return true
    }

    @discardableResult
    func cleanupExpiredProvisioningProfiles() -> Int {
        let expired = expiredProvisioningProfiles
        guard !expired.isEmpty else {
            showToast("本机暂无已过期的描述文件")
            return 0
        }
        let fm = FileManager.default
        var removedCount = 0
        var removedUUIDs: Set<String> = []
        for profile in expired {
            if !inMemoryOnly && !profile.filePath.isEmpty && fm.fileExists(atPath: profile.filePath) {
                if (try? fm.removeItem(atPath: profile.filePath)) != nil {
                    removedCount += 1
                    removedUUIDs.insert(profile.uuid)
                }
            } else {
                removedCount += 1
                removedUUIDs.insert(profile.uuid)
            }
        }
        signingRefreshGeneration &+= 1
        if activeSigningRefreshTask != nil {
            pendingSigningRefreshRequested = true
        }
        localProvisioningProfiles.removeAll { removedUUIDs.contains($0.uuid) }
        toolchainInfo.provisioningProfileCount = localProvisioningProfiles.count
        syncLocalProfilesToProjects(removedUUIDs: removedUUIDs)
        showToast("已一键清理 \(removedCount) 个已过期的描述文件")
        return removedCount
    }

    /// 跨页面实时同步用户触发的本地描述文件变动到所有已扫描工程，并落盘用户配置变更。
    func syncLocalProfilesToProjects(removedUUIDs: Set<String> = []) {
        backfillSigningAssetsToProjects(
            updateProfiles: !lastProfilesOutcome.isFailed,
            updateIdentities: false,
            updateTeams: false,
            removedProfileUUIDs: removedUUIDs,
            shouldPersistChanges: true
        )
    }
}
