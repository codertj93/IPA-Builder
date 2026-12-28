import Foundation
import OSLog

nonisolated struct PersistFileWriteHandler: Sendable {
    let write: @Sendable (Data, URL) throws -> Void
}

/// 串行写入队列 `AppStore.persistQueue` 独占的已提交状态单一事实来源（严禁在队列外读写）。
nonisolated final class PersistenceCommitTracker: @unchecked Sendable {
    var committedGeneration: UInt64 = 0
    var committedHistoryIDs: Set<UUID> = []
}

/// 单次持久化写入的不可变快照与外置日志事务结果。
nonisolated struct PersistenceWriteOutcome: Sendable {
    let saved: Bool
    let committedHistoryIDs: Set<UUID>
    let externalizedPreviews: [UUID: String]
    let sanitizedInlinePreviews: [UUID: String]
    let failedNewLogIDs: Set<UUID>
    let vaultRollbackFailed: Bool
}

/// 本地持久化（AES-256-GCM 保险箱 + 脱敏 `state.json` + 事务化外置构建日志 `BuildLogs/`）。
extension AppStore {
    nonisolated static let vaultRevisionMetadataKey = "__ipabuilder.vault.revision__"
    private static let maxCachedExternalLogsCount = 16
    private static let maxCachedExternalLogsBytes = 4 * 1024 * 1024

    var storageDirectoryURL: URL {
        storageURL.deletingLastPathComponent()
    }

    var vaultBackupURL: URL {
        vaultURL.deletingLastPathComponent().appendingPathComponent(".secrets.vault.bak")
    }

    private func isBuildRecordAlive(_ recordID: UUID) -> Bool {
        buildHistory.contains(where: { $0.id == recordID }) || latestBuildRecord?.id == recordID
    }

    private func removeCachedExternalLog(for recordID: UUID) {
        if let old = loadedExternalLogCache.removeValue(forKey: recordID) {
            loadedExternalLogCacheBytes = max(0, loadedExternalLogCacheBytes - old.utf8.count)
        }
        loadedExternalLogCacheOrder.removeAll { $0 == recordID }
    }

    /// 登记新构建产出的所有日志（含 ≤ 1 KiB 短日志与 > 1 KiB 长日志）：
    /// 不在主线程跑正则，交由 `persistQueue` 统一脱敏后按字节决定内嵌或外置归档。
    func stageNewBuildLogIfNeeded(for record: BuildRecord) {
        guard !record.logSnippet.isEmpty else { return }
        pendingNewExternalLogs[record.id] = record.logSnippet
        removeCachedExternalLog(for: record.id)
    }

    private func cacheLoadedExternalLog(_ text: String, for recordID: UUID) {
        guard isBuildRecordAlive(recordID) else {
            return
        }
        if let existing = loadedExternalLogCache[recordID] {
            loadedExternalLogCacheBytes = max(0, loadedExternalLogCacheBytes - existing.utf8.count)
            loadedExternalLogCacheOrder.removeAll { $0 == recordID }
        }
        loadedExternalLogCache[recordID] = text
        loadedExternalLogCacheOrder.append(recordID)
        loadedExternalLogCacheBytes += text.utf8.count
        while loadedExternalLogCacheOrder.count > Self.maxCachedExternalLogsCount
                || loadedExternalLogCacheBytes > Self.maxCachedExternalLogsBytes {
            guard !loadedExternalLogCacheOrder.isEmpty else { break }
            let evicted = loadedExternalLogCacheOrder.removeFirst()
            if let old = loadedExternalLogCache.removeValue(forKey: evicted) {
                loadedExternalLogCacheBytes = max(0, loadedExternalLogCacheBytes - old.utf8.count)
            }
        }
    }

    private func pruneLoadedExternalLogCache(keeping keepIDs: Set<UUID>) {
        var newOrder: [UUID] = []
        var newBytes = 0
        for id in loadedExternalLogCacheOrder where keepIDs.contains(id) {
            if let val = loadedExternalLogCache[id] {
                newOrder.append(id)
                newBytes += val.utf8.count
            }
        }
        loadedExternalLogCache = loadedExternalLogCache.filter { keepIDs.contains($0.key) }
        loadedExternalLogCacheOrder = newOrder
        loadedExternalLogCacheBytes = newBytes
    }

    /// 按需异步加载历史构建记录的完整日志（查看与复制日志共用；后台脱敏/读盘并校验取消与记录存活；`inMemoryOnly` 严格零磁盘读写）。
    func loadBuildLogText(for record: BuildRecord) async -> (text: String, missingExternalFile: Bool) {
        guard isBuildRecordAlive(record.id) else { return ("", false) }
        if let cached = loadedExternalLogCache[record.id] {
            return (cached, false)
        }
        if let staged = pendingNewExternalLogs[record.id] {
            let sanitized = await Task.detached(priority: .userInitiated) {
                BuildLogArchiveStore.sanitize(staged)
            }.value
            guard !Task.isCancelled, isBuildRecordAlive(record.id) else { return ("", false) }
            cacheLoadedExternalLog(sanitized, for: record.id)
            return (sanitized, false)
        }
        guard record.hasExternalLogFile, !inMemoryOnly else {
            let raw = record.logSnippet
            if raw.isEmpty { return ("", false) }
            let sanitized = await Task.detached(priority: .userInitiated) {
                BuildLogArchiveStore.sanitize(raw)
            }.value
            guard !Task.isCancelled, isBuildRecordAlive(record.id) else { return ("", false) }
            return (sanitized, false)
        }
        let dir = storageDirectoryURL
        let recordID = record.id
        let diskText = await Task.detached(priority: .userInitiated) {
            BuildLogArchiveStore.readLog(for: recordID, in: dir)
        }.value
        guard !Task.isCancelled, isBuildRecordAlive(recordID) else { return ("", false) }
        if let diskText {
            cacheLoadedExternalLog(diskText, for: recordID)
            return (diskText, false)
        }
        let fallbackRaw = record.logSnippet
        let fallbackSanitized = await Task.detached(priority: .userInitiated) {
            BuildLogArchiveStore.sanitize(fallbackRaw)
        }.value
        guard !Task.isCancelled, isBuildRecordAlive(recordID) else { return ("", false) }
        return (fallbackSanitized, true)
    }

    func loadPersistedState() {
        isLoadingPersistedState = true
        defer { isLoadingPersistedState = false }

        let fm = FileManager.default
        let state: PersistedState
        do {
            state = try JSONDecoder().decode(PersistedState.self, from: Data(contentsOf: storageURL))
        } catch CocoaError.fileReadNoSuchFile where !fm.fileExists(atPath: vaultURL.path) && !fm.fileExists(atPath: vaultBackupURL.path) {
            let tracker = persistCommitTracker
            Self.persistQueue.sync {
                tracker.committedHistoryIDs = []
            }
            return
        } catch {
            storageReadFailed = true
            showToast("无法读取本地配置，已暂停保存以保留原始数据。", isError: true)
            return
        }
        self.projects = state.projects
        self.buildHistory = state.buildHistory
        let initialIDs = Set(state.buildHistory.map(\.id))
        let tracker = persistCommitTracker
        Self.persistQueue.sync {
            tracker.committedHistoryIDs = initialIDs
        }
        self.networkMockRules = state.networkMockRules
        self.networkMapRemoteRules = state.networkMapRemoteRules
        self.networkBreakpointRules = state.networkBreakpointRules
        self.networkBypassDomains = state.networkBypassDomains
        self.networkPinnedDomains = state.networkPinnedDomains
        self.networkMutedDomains = state.networkMutedDomains
        self.hiddenSidebarTabs = Set(
            state.hiddenSidebarTabRawValues
                .compactMap(WorkspaceTab.init(rawValue:))
                .filter { WorkspaceTab.toolTabs.contains($0) }
        )
        refreshHistoryFileAvailability()

        let resolvedSecrets = resolvePairedSecretsOnStartup(for: state, fileManager: fm)
        if let secrets = resolvedSecrets {
            let hydrated = KeychainService.hydrate(
                distributions: state.distributionProfiles,
                bots: state.botConfigs,
                emails: state.emailConfigs,
                dsymConfigs: state.dsymUploadConfigs,
                secrets: secrets
            )
            self.distributionProfiles = hydrated.dists
            self.botConfigs = hydrated.bots
            self.emailConfigs = hydrated.emails
            self.dsymUploadConfigs = hydrated.dsymConfigs
        } else {
            self.distributionProfiles = state.distributionProfiles
            self.botConfigs = state.botConfigs
            self.emailConfigs = state.emailConfigs
            self.dsymUploadConfigs = state.dsymUploadConfigs
        }
        for i in self.projects.indices {
            sanitizeDistributionSelection(for: &self.projects[i])
        }
        // 放在最后赋值且受 isLoadingPersistedState 保护，杜绝 didSet 触发 persist() 反向清空磁盘配置与密钥库
        self.themeMode = state.themeMode
        self.accentPalette = state.accentPalette
        self.glassIntensity = state.glassIntensity
        self.customBackdropPath = state.customBackdropPath
        self.animateBackdrop = state.animateBackdrop
        self.showMenuBarExtra = state.showMenuBarExtra
        if state.backdropStyle == .customImage,
           let path = state.customBackdropPath,
           !fm.fileExists(atPath: path) {
            self.backdropStyle = .studioObsidian
        } else {
            self.backdropStyle = state.backdropStyle
        }
    }

    /// 跨文件事务配对校验：
    /// 1. `expectsSecretsVault == false`：显式无凭据状态，绝不误读残留旧保险箱，顺手重试清理；
    /// 2. `secretsVaultRevision` 非空：严格比对主保险箱与 `.secrets.vault.bak` 的内部配对版本，绝不把旧状态与新密钥拼接；仅在确认匹配或恢复成功后才清理备份；
    /// 3. 旧版 `state.json`（无版本标记）：若主文件含新版配对标记且备份为旧版无标记，优先按旧版备份恢复，否则沿用兼容加载逻辑。
    private func resolvePairedSecretsOnStartup(
        for state: PersistedState,
        fileManager fm: FileManager
    ) -> [String: String]? {
        let stripMeta: ([String: String]) -> [String: String] = { raw in
            var copy = raw
            copy.removeValue(forKey: Self.vaultRevisionMetadataKey)
            return copy
        }

        if state.expectsSecretsVault == false {
            if fm.fileExists(atPath: vaultURL.path) {
                // 仅当残留的旧保险箱仍可正常解密（确认是清空凭据时未能及时删除的旧代副本）才清理；
                // 若磁盘上的 .secrets.vault 不可解密/已损坏，则严禁静默删除，进入禁写保护保留现场待人工恢复。
                if KeychainService.loadSecretsMap(vaultURL: vaultURL, allowLegacyKeychainMigration: false) != nil {
                    try? fm.removeItem(at: vaultURL)
                } else {
                    storageReadFailed = true
                    showToast("无法读取加密保险箱，已暂停保存以保留原始文件。", isError: true)
                    return nil
                }
            }
            if fm.fileExists(atPath: vaultBackupURL.path) {
                try? fm.removeItem(at: vaultBackupURL)
            }
            return [:]
        }

        if let expectedRevision = state.secretsVaultRevision, !expectedRevision.isEmpty {
            let primaryMap = KeychainService.loadSecretsMap(vaultURL: vaultURL, allowLegacyKeychainMigration: false)
            if let primaryMap, primaryMap[Self.vaultRevisionMetadataKey] == expectedRevision {
                if fm.fileExists(atPath: vaultBackupURL.path) {
                    try? fm.removeItem(at: vaultBackupURL)
                }
                return stripMeta(primaryMap)
            }

            if fm.fileExists(atPath: vaultBackupURL.path),
               let backupMap = KeychainService.loadSecretsMap(vaultURL: vaultBackupURL, allowLegacyKeychainMigration: false),
               backupMap[Self.vaultRevisionMetadataKey] == expectedRevision {
                do {
                    let backupBytes = try Data(contentsOf: vaultBackupURL)
                    try backupBytes.write(to: vaultURL, options: .atomic)
                    try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: vaultURL.path)
                    try? fm.removeItem(at: vaultBackupURL)
                } catch {
                    // 恢复写盘失败时必须保留唯一备份并进入禁写保护，绝不删除 .bak
                    storageReadFailed = true
                    showToast("已按备份读取旧版凭据，但恢复主保险箱失败，已保留 .secrets.vault.bak 并暂停保存以防丢失。", isError: true)
                }
                return stripMeta(backupMap)
            }

            storageReadFailed = true
            showToast("加密保险箱版本与配置不匹配或无法解密，已保留备份文件并暂停保存，请检查磁盘后重试。", isError: true)
            return nil
        }

        // 旧版 state.json（无配对版本字段）
        let needsMigration = !isCustomStorageDirectory && KeychainService.needsLegacyKeychainHydration(
            distributions: state.distributionProfiles,
            bots: state.botConfigs
        )
        let primaryMap = KeychainService.loadSecretsMap(
            vaultURL: vaultURL,
            allowLegacyKeychainMigration: needsMigration
        )
        let backupMap: [String: String]? = fm.fileExists(atPath: vaultBackupURL.path)
            ? KeychainService.loadSecretsMap(vaultURL: vaultBackupURL, allowLegacyKeychainMigration: false)
            : nil

        // 若主保险箱已含未提交新版配对标记，而备份仍为旧版无标记文件，则说明升级写盘中途崩溃，优先使用匹配旧状态的备份
        if let primaryMap,
           primaryMap[Self.vaultRevisionMetadataKey] != nil,
           let backupMap,
           backupMap[Self.vaultRevisionMetadataKey] == nil {
            do {
                let backupBytes = try Data(contentsOf: vaultBackupURL)
                try backupBytes.write(to: vaultURL, options: .atomic)
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: vaultURL.path)
                try? fm.removeItem(at: vaultBackupURL)
            } catch {
                storageReadFailed = true
                showToast("检测到未完成的保险箱更新，但恢复旧备份失败，已保留 .secrets.vault.bak 并暂停保存。", isError: true)
            }
            return stripMeta(backupMap)
        }

        if let primaryMap {
            if fm.fileExists(atPath: vaultBackupURL.path) {
                try? fm.removeItem(at: vaultBackupURL)
            }
            return stripMeta(primaryMap)
        }

        if let backupMap {
            do {
                let backupBytes = try Data(contentsOf: vaultBackupURL)
                try backupBytes.write(to: vaultURL, options: .atomic)
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: vaultURL.path)
                try? fm.removeItem(at: vaultBackupURL)
            } catch {
                storageReadFailed = true
                showToast("无法将备份保险箱恢复至主位置，已保留 .secrets.vault.bak 并暂停保存。", isError: true)
            }
            return stripMeta(backupMap)
        }

        if fm.fileExists(atPath: vaultURL.path) || fm.fileExists(atPath: vaultBackupURL.path) {
            storageReadFailed = true
            showToast("无法读取加密保险箱，已暂停保存以保护现有配置。", isError: true)
        }
        return nil
    }

    func persist(immediately: Bool = false) {
        guard !inMemoryOnly, !isLoadingPersistedState else { return }
        guard !storageReadFailed else {
            showToast("原配置读取失败，本次更改未保存。请恢复配置后重启。", isError: true)
            return
        }
        persistGeneration &+= 1
        let generation = persistGeneration
        let snapshot = makeCurrentPersistedState()
        let historyIDs = Set(snapshot.buildHistory.map(\.id))
        let stagedNewLogs = pendingNewExternalLogs.filter { historyIDs.contains($0.key) }
        let targetStorageURL = storageURL
        let targetVaultURL = vaultURL
        let targetVaultBackupURL = vaultBackupURL
        let tracker = persistCommitTracker
        let writeHook = persistBeforeWriteHook
        let stateWriteOverride = persistStateWriteOverride
        let vaultRollbackOverride = persistVaultRollbackWriteOverride

        pendingPersistState = snapshot
        pendingPersistStagedLogs = stagedNewLogs
        pendingPersistWorkItem?.cancel()
        if immediately || (isCustomStorageDirectory && !useDebouncedPersistenceInCustomDirectory) {
            flushPendingPersist()
            return
        }

        let workItem = DispatchWorkItem { [weak self] in
            writeHook?(generation)
            let outcome = Self.writePersistedSnapshot(
                snapshot,
                generation: generation,
                stagedNewLogs: stagedNewLogs,
                storageURL: targetStorageURL,
                vaultURL: targetVaultURL,
                vaultBackupURL: targetVaultBackupURL,
                tracker: tracker,
                stateWriteOverride: stateWriteOverride,
                vaultRollbackWriteOverride: vaultRollbackOverride
            )
            Task { @MainActor [weak self] in
                self?.finishPersistence(outcome: outcome, generation: generation, synchronous: false)
            }
        }
        pendingPersistWorkItem = workItem
        Self.persistQueue.asyncAfter(deadline: .now() + persistDebounceSeconds, execute: workItem)
    }

    /// 同步保存必须排在已启动的后台写入之后，防止旧快照覆盖新配置。
    func flushPendingPersist() {
        guard !inMemoryOnly, !storageReadFailed, let snapshot = pendingPersistState else { return }
        persistGeneration &+= 1
        let generation = persistGeneration
        pendingPersistWorkItem?.cancel()
        let targetStorageURL = storageURL
        let targetVaultURL = vaultURL
        let targetVaultBackupURL = vaultBackupURL
        let stagedNewLogs = pendingPersistStagedLogs
        let tracker = persistCommitTracker
        let writeHook = persistBeforeWriteHook
        let stateWriteOverride = persistStateWriteOverride
        let vaultRollbackOverride = persistVaultRollbackWriteOverride
        let outcome = Self.persistQueue.sync {
            writeHook?(generation)
            return Self.writePersistedSnapshot(
                snapshot,
                generation: generation,
                stagedNewLogs: stagedNewLogs,
                storageURL: targetStorageURL,
                vaultURL: targetVaultURL,
                vaultBackupURL: targetVaultBackupURL,
                tracker: tracker,
                stateWriteOverride: stateWriteOverride,
                vaultRollbackWriteOverride: vaultRollbackOverride
            )
        }
        finishPersistence(outcome: outcome, generation: generation, synchronous: true)
    }

    private func finishPersistence(outcome: PersistenceWriteOutcome, generation: UInt64, synchronous: Bool) {
        // 严格代次隔离：过期回调禁止修改任何内存状态、禁止清理 staged、禁止触发日志回收！
        guard self.persistGeneration == generation else {
            persistCompletionObserver?(generation, outcome.saved, true)
            return
        }

        pendingPersistWorkItem = nil
        if outcome.saved {
            // 仅在对应状态成功落盘后回收，失败时继续保留磁盘上旧状态引用的归档。
            if !supersededArchives.isEmpty {
                let referenced = Set(buildHistory.compactMap(\.retainedArchivePath))
                let obsolete = supersededArchives.filter { !referenced.contains($0.path) }
                supersededArchives.removeAll()
                Task.detached(priority: .utility) {
                    for url in obsolete {
                        guard url.resolvingSymlinksInPath().path == url.path else { continue }
                        do { try FileManager.default.removeItem(at: url) }
                        catch { Logger(subsystem: "IPABuilder", category: "Vault").error("回收旧归档失败，错误码 \((error as NSError).code)") }
                    }
                }
            }
            pendingPersistState = nil
            pendingPersistStagedLogs = [:]

            for (recordID, preview) in outcome.externalizedPreviews {
                pendingNewExternalLogs.removeValue(forKey: recordID)
                if let idx = buildHistory.firstIndex(where: { $0.id == recordID }) {
                    buildHistory[idx].logSnippet = preview
                    buildHistory[idx].hasExternalLogFile = true
                }
                if latestBuildRecord?.id == recordID {
                    latestBuildRecord?.logSnippet = preview
                    latestBuildRecord?.hasExternalLogFile = true
                }
            }
            for (recordID, cleanInline) in outcome.sanitizedInlinePreviews {
                pendingNewExternalLogs.removeValue(forKey: recordID)
                if let idx = buildHistory.firstIndex(where: { $0.id == recordID }) {
                    buildHistory[idx].logSnippet = cleanInline
                    buildHistory[idx].hasExternalLogFile = false
                }
                if latestBuildRecord?.id == recordID {
                    latestBuildRecord?.logSnippet = cleanInline
                    latestBuildRecord?.hasExternalLogFile = false
                }
            }
            if !outcome.failedNewLogIDs.isEmpty {
                for failedID in outcome.failedNewLogIDs {
                    removeCachedExternalLog(for: failedID)
                }
                showToast("部分构建日志写入失败，已先保存脱敏摘要，下次保存时自动重试。", isError: true)
            }
        } else {
            if outcome.vaultRollbackFailed {
                storageReadFailed = true
                showToast("配置写入失败且保险箱回滚未完成，已保留 .secrets.vault.bak 并暂停后续保存，请检查磁盘权限后重启恢复。", isError: true)
            } else {
                showToast("配置保存失败，请检查磁盘空间和目录权限后重试。", isError: true)
            }
            persistCompletionObserver?(generation, false, false)
            return
        }

        // 仅在最新代次 state.json 与保险箱均成功提交后，在串行写队列上再次核对队列内的已提交代次与有效引用并集后再幂等回收。
        guard !storageReadFailed else {
            persistCompletionObserver?(generation, true, false)
            return
        }
        var liveAndPendingIDs = Set(buildHistory.map(\.id))
        if let pending = pendingPersistState {
            for rec in pending.buildHistory { liveAndPendingIDs.insert(rec.id) }
        }
        pruneLoadedExternalLogCache(keeping: liveAndPendingIDs)
        pendingNewExternalLogs = pendingNewExternalLogs.filter { liveAndPendingIDs.contains($0.key) }

        let dir = storageDirectoryURL
        let tracker = persistCommitTracker
        let liveSnapshotIDs = liveAndPendingIDs
        let reclaimWork = {
            guard tracker.committedGeneration == generation else { return }
            let keepIDs = tracker.committedHistoryIDs.union(liveSnapshotIDs)
            _ = BuildLogArchiveStore.reclaimOrphanedLogs(keeping: keepIDs, in: dir)
        }
        if synchronous {
            Self.persistQueue.sync(execute: reclaimWork)
        } else {
            Self.persistQueue.async(execute: reclaimWork)
        }
        persistCompletionObserver?(generation, true, false)
    }

    /// 同一有序写入链：
    /// 1. 统一脱敏所有新增短/长日志（短日志直接脱敏内嵌；长日志先 0600 独占原子落盘）；
    /// 2. 已外置记录绝不被 1 KiB 摘要反向覆盖；旧版长片段迁移失败保持原内嵌可读；
    /// 3. 为非空保险箱写入不可变配对版本号，备份失败立即中止；状态写盘失败且回滚失败时保留 `.secrets.vault.bak` 并通知进入禁写保护；
    /// 4. 仅在提交成功且代次单调递增时更新 `tracker.committedGeneration / committedHistoryIDs`。
    nonisolated static func writePersistedSnapshot(
        _ raw: PersistedState,
        generation: UInt64,
        stagedNewLogs: [UUID: String],
        storageURL: URL,
        vaultURL: URL,
        vaultBackupURL: URL,
        tracker: PersistenceCommitTracker,
        stateWriteOverride: PersistFileWriteHandler? = nil,
        vaultRollbackWriteOverride: PersistFileWriteHandler? = nil
    ) -> PersistenceWriteOutcome {
        let storageDir = storageURL.deletingLastPathComponent()
        let logger = Logger(subsystem: "IPABuilder", category: "Persistence")

        let (cleanDists, cleanBots, cleanEmails, cleanDSYMs, secrets) = KeychainService.extractAndRedact(
            distributions: raw.distributionProfiles,
            bots: raw.botConfigs,
            emails: raw.emailConfigs,
            dsymConfigs: raw.dsymUploadConfigs
        )
        var state = raw
        state.distributionProfiles = cleanDists
        state.botConfigs = cleanBots
        state.emailConfigs = cleanEmails
        state.dsymUploadConfigs = cleanDSYMs

        var externalizedPreviews: [UUID: String] = [:]
        var sanitizedInlinePreviews: [UUID: String] = [:]
        var failedNewLogIDs: Set<UUID> = []

        for idx in state.buildHistory.indices {
            let rec = state.buildHistory[idx]
            if let newlyStagedRaw = stagedNewLogs[rec.id] {
                let sanitized = BuildLogArchiveStore.sanitize(newlyStagedRaw)
                if sanitized.utf8.count <= BuildLogArchiveStore.maxInlinePreviewBytes {
                    // 短日志同样强制脱敏后再内嵌写入 state.json
                    state.buildHistory[idx].logSnippet = sanitized
                    state.buildHistory[idx].hasExternalLogFile = false
                    sanitizedInlinePreviews[rec.id] = sanitized
                } else {
                    do {
                        let preview = try BuildLogArchiveStore.writeLog(newlyStagedRaw, for: rec.id, in: storageDir)
                        state.buildHistory[idx].logSnippet = preview
                        state.buildHistory[idx].hasExternalLogFile = true
                        externalizedPreviews[rec.id] = preview
                    } catch {
                        // 新日志写盘失败：绝不将未脱敏原始长日志写回 state.json，仅写脱敏降级摘要并保留待重试
                        logger.error("新构建日志外置写入失败：\(error.localizedDescription)")
                        state.buildHistory[idx].logSnippet = BuildLogArchiveStore.inlinePreview(
                            from: newlyStagedRaw,
                            externalized: false,
                            includeWriteFailureNotice: true
                        )
                        state.buildHistory[idx].hasExternalLogFile = false
                        failedNewLogIDs.insert(rec.id)
                    }
                }
            } else if !rec.hasExternalLogFile && rec.logSnippet.utf8.count > BuildLogArchiveStore.maxInlinePreviewBytes {
                // 旧版内嵌长片段平滑迁移：写盘失败时保留旧内嵌片段不动，绝不丢数据
                do {
                    let preview = try BuildLogArchiveStore.writeLog(rec.logSnippet, for: rec.id, in: storageDir)
                    state.buildHistory[idx].logSnippet = preview
                    state.buildHistory[idx].hasExternalLogFile = true
                    externalizedPreviews[rec.id] = preview
                } catch {
                    logger.error("旧版日志迁移写入失败，保留原内嵌片段：\(error.localizedDescription)")
                }
            }
            // 已标记 hasExternalLogFile == true 且不在 stagedNewLogs 中的记录保持只读引用，绝不反写覆盖长日志！
        }

        let committedIDs = Set(state.buildHistory.map(\.id))
        let files = FileManager.default
        let writeStateData: (Data, URL) throws -> Void = { payload, dest in
            if let stateWriteOverride {
                try stateWriteOverride.write(payload, dest)
            } else {
                try payload.write(to: dest, options: .atomic)
            }
        }
        let writeRollbackVault: (Data, URL) throws -> Void = { payload, dest in
            if let vaultRollbackWriteOverride {
                try vaultRollbackWriteOverride.write(payload, dest)
            } else {
                try payload.write(to: dest, options: .atomic)
            }
        }

        do {
            let hasVault = files.fileExists(atPath: vaultURL.path)
            if secrets.isEmpty {
                state.expectsSecretsVault = false
                state.secretsVaultRevision = nil
                let data = try JSONEncoder().encode(state)
                try writeStateData(data, storageURL)
                // 状态文件已原子提交成功并显式标记无凭据；清理旧保险箱失败仅记日志，绝不误报状态未保存，重启也不会误恢复旧凭据
                if hasVault {
                    do {
                        try files.removeItem(at: vaultURL)
                    } catch {
                        logger.error("状态已提交但清理空保险箱失败：\(error.localizedDescription)")
                    }
                }
                if files.fileExists(atPath: vaultBackupURL.path) {
                    try? files.removeItem(at: vaultBackupURL)
                }
                if generation >= tracker.committedGeneration {
                    tracker.committedGeneration = generation
                    tracker.committedHistoryIDs = committedIDs
                }
                return PersistenceWriteOutcome(
                    saved: true,
                    committedHistoryIDs: committedIDs,
                    externalizedPreviews: externalizedPreviews,
                    sanitizedInlinePreviews: sanitizedInlinePreviews,
                    failedNewLogIDs: failedNewLogIDs,
                    vaultRollbackFailed: false
                )
            }

            let newRevision = UUID().uuidString
            state.expectsSecretsVault = true
            state.secretsVaultRevision = newRevision
            var pairedSecrets = secrets
            pairedSecrets[Self.vaultRevisionMetadataKey] = newRevision
            let data = try JSONEncoder().encode(state)

            let previous = hasVault ? try Data(contentsOf: vaultURL) : nil
            if let previous {
                try previous.write(to: vaultBackupURL, options: .atomic)
                try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: vaultBackupURL.path)
            }
            guard KeychainService.saveSecretsMap(pairedSecrets, vaultURL: vaultURL) else {
                logger.error("保险箱保存失败，取消配置写入")
                if previous != nil && files.fileExists(atPath: vaultBackupURL.path) {
                    // 主保险箱未被替换前保留一致性，若原保险箱仍可读则安全清备份
                    if KeychainService.loadSecretsMap(vaultURL: vaultURL, allowLegacyKeychainMigration: false) != nil {
                        try? files.removeItem(at: vaultBackupURL)
                    }
                }
                return PersistenceWriteOutcome(
                    saved: false,
                    committedHistoryIDs: [],
                    externalizedPreviews: [:],
                    sanitizedInlinePreviews: [:],
                    failedNewLogIDs: failedNewLogIDs,
                    vaultRollbackFailed: false
                )
            }
            do {
                try writeStateData(data, storageURL)
            } catch {
                logger.error("配置写入失败，正在恢复保险箱")
                var rollbackFailed = false
                if let previous {
                    do {
                        try writeRollbackVault(previous, vaultURL)
                        try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: vaultURL.path)
                        if files.fileExists(atPath: vaultBackupURL.path) {
                            try? files.removeItem(at: vaultBackupURL)
                        }
                    } catch {
                        // 恢复旧保险箱失败：绝对保留 .secrets.vault.bak 并通知进入禁写保护
                        rollbackFailed = true
                        logger.error("恢复旧保险箱失败，已保留 .secrets.vault.bak：\(error.localizedDescription)")
                    }
                } else {
                    do {
                        if files.fileExists(atPath: vaultURL.path) {
                            try files.removeItem(at: vaultURL)
                        }
                    } catch {
                        rollbackFailed = true
                        logger.error("清理未提交的新保险箱失败：\(error.localizedDescription)")
                    }
                }
                return PersistenceWriteOutcome(
                    saved: false,
                    committedHistoryIDs: [],
                    externalizedPreviews: [:],
                    sanitizedInlinePreviews: [:],
                    failedNewLogIDs: failedNewLogIDs,
                    vaultRollbackFailed: rollbackFailed
                )
            }
            if files.fileExists(atPath: vaultBackupURL.path) {
                try? files.removeItem(at: vaultBackupURL)
            }
            if generation >= tracker.committedGeneration {
                tracker.committedGeneration = generation
                tracker.committedHistoryIDs = committedIDs
            }
            return PersistenceWriteOutcome(
                saved: true,
                committedHistoryIDs: committedIDs,
                externalizedPreviews: externalizedPreviews,
                sanitizedInlinePreviews: sanitizedInlinePreviews,
                failedNewLogIDs: failedNewLogIDs,
                vaultRollbackFailed: false
            )
        } catch {
            logger.error("本地配置保存或恢复失败，错误码 \((error as NSError).code)")
            return PersistenceWriteOutcome(
                saved: false,
                committedHistoryIDs: [],
                externalizedPreviews: [:],
                sanitizedInlinePreviews: [:],
                failedNewLogIDs: failedNewLogIDs,
                vaultRollbackFailed: false
            )
        }
    }
}
