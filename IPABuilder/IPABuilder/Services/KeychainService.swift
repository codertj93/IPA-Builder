import Foundation
import Security
import CryptoKit
import IOKit

/// 敏感凭证安全托管服务（CryptoKit AES-256-GCM 独立加密文件，POSIX 0600 仅当前用户可读）：
/// 彻底解决开源未公证 / Xcode 每次重编后 macOS 旧式登录钥匙串反复弹出授权密码框的痛点，
/// 同时保证 state.json 中绝不落盘明文 API Key、Token 与机器人加签密钥，并支持从旧版 Keychain 无损静默迁移。
nonisolated enum KeychainService {
    private static let legacyServiceName = "com.ipabuilder.mac.secrets"
    private static let legacyAccountName = "vault.v1"

    private static var defaultVaultURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("IPABuilder", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(".secrets.vault")
    }

    /// 获取本机硬件平台 UUID 作为密钥派生熵源（仅用于本机加密绑定，绝不上传或外泄）
    private static func machineEntropy() -> String {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        if service != 0 {
            defer { IOObjectRelease(service) }
            if let prop = IORegistryEntryCreateCFProperty(service, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String,
               !prop.isEmpty {
                return prop
            }
        }
        return ProcessInfo.processInfo.hostName + "::" + NSUserName()
    }

    private static func deriveVaultKey() -> SymmetricKey {
        let ikm = SymmetricKey(data: Data((machineEntropy() + "::com.ipabuilder.mac.vault.v2").utf8))
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: ikm,
            salt: Data("IPABuilder-Local-Secrets-Salt-v2".utf8),
            info: Data("aes-256-gcm-secrets".utf8),
            outputByteCount: 32
        )
    }

    /// 读取全部加密存储的敏感凭证字典（优先读取本地 AES-256-GCM 加密库，零钥匙串弹窗）
    /// - Parameter allowLegacyKeychainMigration: 仅当本地加密库尚不存在且历史 state.json 确实存在空密钥的已配置项时，才执行一次性的旧版 Keychain 迁移
    static func loadSecretsMap(
        vaultURL: URL? = nil,
        allowLegacyKeychainMigration: Bool = false
    ) -> [String: String]? {
        let targetURL = vaultURL ?? defaultVaultURL
        if FileManager.default.fileExists(atPath: targetURL.path),
           let encrypted = try? Data(contentsOf: targetURL),
           let box = try? AES.GCM.SealedBox(combined: encrypted),
           let plaintext = try? AES.GCM.open(box, using: deriveVaultKey()),
           let dict = try? JSONDecoder().decode([String: String].self, from: plaintext) {
            return dict
        }

        // 仅在必要时做一次性旧版 Keychain 平滑迁移，迁移完成后立即落盘到 AES-256-GCM 加密库，永不再弹窗
        if allowLegacyKeychainMigration, !FileManager.default.fileExists(atPath: targetURL.path),
           let legacy = loadLegacyKeychainSecretsMap() {
            _ = saveSecretsMap(legacy, vaultURL: targetURL)
            return legacy
        }
        return nil
    }

    /// 原子加密保存全部敏感凭证至本地 AES-256-GCM 独立加密文件（目录 0700、临时文件创建即 0600，拒绝符号链接，零钥匙串弹窗）
    @discardableResult
    static func saveSecretsMap(_ secrets: [String: String], vaultURL: URL? = nil) -> Bool {
        let targetURL = vaultURL ?? defaultVaultURL
        guard let plaintext = try? JSONEncoder().encode(secrets),
              let sealed = try? AES.GCM.seal(plaintext, using: deriveVaultKey()),
              let combined = sealed.combined else {
            return false
        }
        do {
            try AppStore.writePrivateFileAtomic(combined, to: targetURL)
            return true
        } catch {
            return false
        }
    }

    /// 当用户删除所有含密钥的配置时，安全清除本地加密保险箱文件，避免已删除凭证残留磁盘
    static func clearVaultIfPresent(vaultURL: URL? = nil) {
        let targetURL = vaultURL ?? defaultVaultURL
        if FileManager.default.fileExists(atPath: targetURL.path) {
            try? FileManager.default.removeItem(at: targetURL)
        }
    }

    /// 检测持久化数据中是否存在“因旧版脱敏而被清空密钥”的渠道或机器人（仅此类历史数据才需要一次性读取旧 Keychain）
    static func needsLegacyKeychainHydration(
        distributions: [DistributionProfile],
        bots: [BotConfig]
    ) -> Bool {
        let distNeedsSecret = distributions.contains(where: { d in
            switch d.platform {
            case .pgyer: return d.pgyerAPIKey.isEmpty
            case .firIm: return d.firAPIToken.isEmpty
            case .customHTTP: return !d.customAuthHeaderName.isEmpty && d.customAuthHeaderValue.isEmpty
            case .s3OTA: return d.s3SecretAccessKey.isEmpty
            case .testFlight: return false
            }
        })
        let botNeedsSecret = bots.contains(where: { b in
            (b.platform == .feishu || b.platform == .dingTalk) && !b.webhookURL.isEmpty && b.signingSecret.isEmpty
        })
        return distNeedsSecret || botNeedsSecret
    }

    private static func loadLegacyKeychainSecretsMap() -> [String: String]? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: legacyServiceName,
            kSecAttrAccount as String: legacyAccountName,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else {
            return nil
        }
        return dict
    }

    // MARK: - Helpers for Secret Extraction & Hydration

    /// 仅提取非敏感主机名用于脱敏展示（剥离路径、查询串与凭据）。
    static func safeWebhookDisplayHost(from rawURL: String) -> String? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let host = comps.host, !host.isEmpty else { return nil }
        return "\(scheme)://\(host)"
    }

    static func extractAndRedact(
        distributions: [DistributionProfile],
        bots: [BotConfig],
        emails: [EmailNotificationConfig] = [],
        dsymConfigs: [DSYMUploadConfig] = []
    ) -> (redactedDists: [DistributionProfile], redactedBots: [BotConfig], redactedEmails: [EmailNotificationConfig], redactedDSYMs: [DSYMUploadConfig], secrets: [String: String]) {
        var secrets: [String: String] = [:]

        let cleanDists: [DistributionProfile] = distributions.map { item in
            var copy = item
            let prefix = "dist.\(item.id.uuidString)"
            if !copy.pgyerAPIKey.isEmpty {
                secrets["\(prefix).pgyerAPIKey"] = copy.pgyerAPIKey
                copy.pgyerAPIKey = ""
            }
            if !copy.pgyerPassword.isEmpty {
                secrets["\(prefix).pgyerPassword"] = copy.pgyerPassword
                copy.pgyerPassword = ""
            }
            if !copy.firAPIToken.isEmpty {
                secrets["\(prefix).firAPIToken"] = copy.firAPIToken
                copy.firAPIToken = ""
            }
            if !copy.ascIssuerID.isEmpty {
                secrets["\(prefix).ascIssuerID"] = copy.ascIssuerID
                copy.ascIssuerID = ""
            }
            if !copy.customAuthHeaderValue.isEmpty {
                secrets["\(prefix).customAuthHeaderValue"] = copy.customAuthHeaderValue
                copy.customAuthHeaderValue = ""
            }
            if !copy.s3AccessKeyID.isEmpty {
                secrets["\(prefix).s3AccessKeyID"] = copy.s3AccessKeyID
                copy.s3AccessKeyID = ""
            }
            if !copy.s3SecretAccessKey.isEmpty {
                secrets["\(prefix).s3SecretAccessKey"] = copy.s3SecretAccessKey
                copy.s3SecretAccessKey = ""
            }
            return copy
        }

        let cleanBots: [BotConfig] = bots.map { item in
            var copy = item
            let prefix = "bot.\(item.id.uuidString)"
            if !copy.webhookURL.isEmpty {
                secrets["\(prefix).webhookURL"] = copy.webhookURL
                copy.webhookDisplayHost = safeWebhookDisplayHost(from: copy.webhookURL)
                copy.webhookURL = ""
            }
            if !copy.signingSecret.isEmpty {
                secrets["\(prefix).signingSecret"] = copy.signingSecret
                copy.signingSecret = ""
            }
            return copy
        }

        let cleanEmails: [EmailNotificationConfig] = emails.map { item in
            var copy = item
            let prefix = "email.\(item.id.uuidString)"
            if !copy.smtpPassword.isEmpty {
                secrets["\(prefix).smtpPassword"] = copy.smtpPassword
                copy.smtpPassword = ""
            }
            return copy
        }

        let cleanDSYMs: [DSYMUploadConfig] = dsymConfigs.map { item in
            var copy = item
            let prefix = "dsym.\(item.id.uuidString)"
            if !copy.buglyAppKey.isEmpty {
                secrets["\(prefix).buglyAppKey"] = copy.buglyAppKey
                copy.buglyAppKey = ""
            }
            if !copy.sentryAuthToken.isEmpty {
                secrets["\(prefix).sentryAuthToken"] = copy.sentryAuthToken
                copy.sentryAuthToken = ""
            }
            if !copy.umengOpenAPISecret.isEmpty {
                secrets["\(prefix).umengOpenAPISecret"] = copy.umengOpenAPISecret
                copy.umengOpenAPISecret = ""
            }
            if !copy.customAuthHeaderValue.isEmpty {
                secrets["\(prefix).customAuthHeaderValue"] = copy.customAuthHeaderValue
                copy.customAuthHeaderValue = ""
            }
            return copy
        }

        return (cleanDists, cleanBots, cleanEmails, cleanDSYMs, secrets)
    }

    static func hydrate(
        distributions: [DistributionProfile],
        bots: [BotConfig],
        emails: [EmailNotificationConfig] = [],
        dsymConfigs: [DSYMUploadConfig] = [],
        secrets: [String: String]
    ) -> (dists: [DistributionProfile], bots: [BotConfig], emails: [EmailNotificationConfig], dsymConfigs: [DSYMUploadConfig]) {
        let hydratedDists: [DistributionProfile] = distributions.map { item in
            var copy = item
            let prefix = "dist.\(item.id.uuidString)"
            if copy.pgyerAPIKey.isEmpty, let v = secrets["\(prefix).pgyerAPIKey"] { copy.pgyerAPIKey = v }
            if copy.pgyerPassword.isEmpty, let v = secrets["\(prefix).pgyerPassword"] { copy.pgyerPassword = v }
            if copy.firAPIToken.isEmpty, let v = secrets["\(prefix).firAPIToken"] { copy.firAPIToken = v }
            if copy.ascIssuerID.isEmpty, let v = secrets["\(prefix).ascIssuerID"] { copy.ascIssuerID = v }
            if copy.customAuthHeaderValue.isEmpty, let v = secrets["\(prefix).customAuthHeaderValue"] { copy.customAuthHeaderValue = v }
            if copy.s3AccessKeyID.isEmpty, let v = secrets["\(prefix).s3AccessKeyID"] { copy.s3AccessKeyID = v }
            if copy.s3SecretAccessKey.isEmpty, let v = secrets["\(prefix).s3SecretAccessKey"] { copy.s3SecretAccessKey = v }
            return copy
        }

        let hydratedBots: [BotConfig] = bots.map { item in
            var copy = item
            let prefix = "bot.\(item.id.uuidString)"
            if copy.webhookURL.isEmpty, let v = secrets["\(prefix).webhookURL"] {
                copy.webhookURL = v
                copy.requiresWebhookReconfiguration = nil
            }
            if copy.signingSecret.isEmpty, let v = secrets["\(prefix).signingSecret"] { copy.signingSecret = v }
            return copy
        }

        let hydratedEmails: [EmailNotificationConfig] = emails.map { item in
            var copy = item
            let prefix = "email.\(item.id.uuidString)"
            if copy.smtpPassword.isEmpty, let v = secrets["\(prefix).smtpPassword"] { copy.smtpPassword = v }
            return copy
        }

        let hydratedDSYMs: [DSYMUploadConfig] = dsymConfigs.map { item in
            var copy = item
            let prefix = "dsym.\(item.id.uuidString)"
            if copy.buglyAppKey.isEmpty, let v = secrets["\(prefix).buglyAppKey"] { copy.buglyAppKey = v }
            if copy.sentryAuthToken.isEmpty, let v = secrets["\(prefix).sentryAuthToken"] { copy.sentryAuthToken = v }
            if copy.umengOpenAPISecret.isEmpty, let v = secrets["\(prefix).umengOpenAPISecret"] { copy.umengOpenAPISecret = v }
            if copy.customAuthHeaderValue.isEmpty, let v = secrets["\(prefix).customAuthHeaderValue"] { copy.customAuthHeaderValue = v }
            return copy
        }

        return (hydratedDists, hydratedBots, hydratedEmails, hydratedDSYMs)
    }

    /// 生成可安全分享给团队成员的配置包（默认脱敏所有私钥、Token、Webhook Secret、SMTP 授权码与符号表上传密钥）
    static func makeTeamConfigBundle(
        distributions: [DistributionProfile],
        bots: [BotConfig],
        emails: [EmailNotificationConfig] = [],
        dsymConfigs: [DSYMUploadConfig] = [],
        redactSecrets: Bool
    ) -> TeamConfigBundle {
        if redactSecrets {
            let (cleanDists, cleanBots, cleanEmails, cleanDSYMs, _) = extractAndRedact(
                distributions: distributions,
                bots: bots,
                emails: emails,
                dsymConfigs: dsymConfigs
            )
            let safeDists = cleanDists.map { d -> DistributionProfile in
                var copy = d
                copy.ascP8FilePath = "" // 脱敏本机私密 .p8 路径
                return copy
            }
            let safeBots = cleanBots.map { b -> BotConfig in
                var copy = b
                // 团队共享包绝不含真实 Webhook URL 与主机信息，仅保留需重配标志
                copy.webhookURL = ""
                copy.webhookDisplayHost = nil
                copy.requiresWebhookReconfiguration = true
                return copy
            }
            let safeDSYMs = cleanDSYMs.map { c -> DSYMUploadConfig in
                var copy = c
                copy.boundProjectID = nil // 剥离本机工程 UUID，团队成员导入时按 boundBundleID 自动关联本地工程
                copy.buglyJarPath = ""
                copy.firebaseGoogleServicePlistPath = ""
                copy.firebaseUploadSymbolsPath = ""
                return copy
            }
            return TeamConfigBundle(
                schemaVersion: 3,
                exportedAt: Date(),
                redactedSecrets: true,
                distributionProfiles: safeDists,
                botConfigs: safeBots,
                emailConfigs: cleanEmails,
                dsymUploadConfigs: safeDSYMs
            )
        }
        return TeamConfigBundle(
            schemaVersion: 3,
            exportedAt: Date(),
            redactedSecrets: false,
            distributionProfiles: distributions,
            botConfigs: bots,
            emailConfigs: emails,
            dsymUploadConfigs: dsymConfigs
        )
    }
}
