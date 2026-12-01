import Foundation
import Security

/// 基于 macOS Keychain 的统一敏感凭证安全存储（单条目聚合存储，最大限度减少权限弹窗并支持无损回退）
nonisolated enum KeychainService {
    private static let serviceName = "com.ipabuilder.mac.secrets"
    private static let accountName = "vault.v1"

    /// 读取全部加密存储的敏感凭证字典
    static func loadSecretsMap() -> [String: String]? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: accountName,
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

    /// 原子更新全部敏感凭证至 macOS Keychain；返回 true 表示写入成功
    @discardableResult
    static func saveSecretsMap(_ secrets: [String: String]) -> Bool {
        guard let data = try? JSONEncoder().encode(secrets) else { return false }

        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: accountName
        ]

        let attributesToUpdate: [String: Any] = [
            kSecValueData as String: data
        ]

        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributesToUpdate as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }
        if updateStatus == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            return addStatus == errSecSuccess
        }
        return false
    }

    // MARK: - Helpers for Secret Extraction & Hydration (v1.0.0 -> v1.0.1 无损兼容迁移)

    static func extractAndRedact(
        distributions: [DistributionProfile],
        bots: [BotConfig]
    ) -> (redactedDists: [DistributionProfile], redactedBots: [BotConfig], secrets: [String: String]) {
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
            if !copy.customAuthHeaderValue.isEmpty {
                secrets["\(prefix).customAuthHeaderValue"] = copy.customAuthHeaderValue
                copy.customAuthHeaderValue = ""
            }
            return copy
        }

        let cleanBots: [BotConfig] = bots.map { item in
            var copy = item
            let prefix = "bot.\(item.id.uuidString)"
            if !copy.signingSecret.isEmpty {
                secrets["\(prefix).signingSecret"] = copy.signingSecret
                copy.signingSecret = ""
            }
            return copy
        }

        return (cleanDists, cleanBots, secrets)
    }

    static func hydrate(
        distributions: [DistributionProfile],
        bots: [BotConfig],
        secrets: [String: String]
    ) -> (dists: [DistributionProfile], bots: [BotConfig]) {
        let hydratedDists: [DistributionProfile] = distributions.map { item in
            var copy = item
            let prefix = "dist.\(item.id.uuidString)"
            if copy.pgyerAPIKey.isEmpty, let v = secrets["\(prefix).pgyerAPIKey"] { copy.pgyerAPIKey = v }
            if copy.pgyerPassword.isEmpty, let v = secrets["\(prefix).pgyerPassword"] { copy.pgyerPassword = v }
            if copy.firAPIToken.isEmpty, let v = secrets["\(prefix).firAPIToken"] { copy.firAPIToken = v }
            if copy.customAuthHeaderValue.isEmpty, let v = secrets["\(prefix).customAuthHeaderValue"] { copy.customAuthHeaderValue = v }
            return copy
        }

        let hydratedBots: [BotConfig] = bots.map { item in
            var copy = item
            let prefix = "bot.\(item.id.uuidString)"
            if copy.signingSecret.isEmpty, let v = secrets["\(prefix).signingSecret"] { copy.signingSecret = v }
            return copy
        }

        return (hydratedDists, hydratedBots)
    }

    /// 生成可安全分享给团队成员的配置包（默认脱敏所有私钥、Token 与 Webhook Secret）
    static func makeTeamConfigBundle(
        distributions: [DistributionProfile],
        bots: [BotConfig],
        redactSecrets: Bool
    ) -> TeamConfigBundle {
        if redactSecrets {
            let (cleanDists, cleanBots, _) = extractAndRedact(distributions: distributions, bots: bots)
            let safeDists = cleanDists.map { d -> DistributionProfile in
                var copy = d
                copy.ascP8FilePath = "" // 脱敏本机私密 .p8 路径
                return copy
            }
            return TeamConfigBundle(
                schemaVersion: 1,
                exportedAt: Date(),
                redactedSecrets: true,
                distributionProfiles: safeDists,
                botConfigs: cleanBots
            )
        }
        return TeamConfigBundle(
            schemaVersion: 1,
            exportedAt: Date(),
            redactedSecrets: false,
            distributionProfiles: distributions,
            botConfigs: bots
        )
    }
}
