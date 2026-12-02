import Foundation

nonisolated enum DistributionPlatform: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case pgyer
    case firIm
    case testFlight
    case customHTTP

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pgyer: return "蒲公英 (Pgyer)"
        case .firIm: return "fir.im (BetaApp)"
        case .testFlight: return "TestFlight / App Store Connect"
        case .customHTTP: return "自定义 HTTP 分发接口"
        }
    }

    var shortTitle: String {
        switch self {
        case .pgyer: return "蒲公英"
        case .firIm: return "fir.im"
        case .testFlight: return "TestFlight"
        case .customHTTP: return "自定义上传"
        }
    }

    var iconName: String {
        switch self {
        case .pgyer: return "cloud.fill"
        case .firIm: return "flame.fill"
        case .testFlight: return "airplane.departure"
        case .customHTTP: return "network"
        }
    }

    var description: String {
        switch self {
        case .pgyer: return "使用蒲公英 API v2 上传 IPA 并自动获取下载链接与二维码"
        case .firIm: return "使用 fir.im 开放接口上传内测包并获取短链"
        case .testFlight: return "通过 App Store Connect API Key (.p8) 原生上传至 TestFlight"
        case .customHTTP: return "通过 Multipart POST 上传至企业自建分发平台 / OSS 网关"
        }
    }

    /// 校验该分发平台是否与当前所选 IPA 打包类型兼容（严格按打包类型决定允许的分发模式）
    func compatibility(with packagingType: PackagingType) -> (compatible: Bool, reason: String?) {
        switch packagingType {
        case .testFlight:
            if self == .testFlight {
                return (true, nil)
            }
            return (false, "TestFlight / App Store 签名包仅支持上传至 TestFlight（或本地导出），无法通过\(shortTitle)安装")
        case .development, .adHoc, .enterprise:
            if self == .testFlight {
                return (false, "\(packagingType.title) 签名包无法上传至 TestFlight，请选择蒲公英、fir.im、自定义分发或仅本地导出")
            }
            return (true, nil)
        }
    }

    /// 返回指定打包类型允许使用的分发平台集合
    static func supportedPlatforms(for packagingType: PackagingType) -> [DistributionPlatform] {
        switch packagingType {
        case .testFlight:
            return [.testFlight]
        case .development, .adHoc, .enterprise:
            return [.pgyer, .firIm, .customHTTP]
        }
    }
}

nonisolated enum PgyerInstallType: Int, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case publicInstall = 1
    case passwordInstall = 2
    case inviteInstall = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .publicInstall: return "公开安装"
        case .passwordInstall: return "密码安装"
        case .inviteInstall: return "邀请安装"
        }
    }
}

nonisolated struct DistributionProfile: Identifiable, Codable, Sendable, Hashable {
    var id: UUID = UUID()
    var name: String
    var platform: DistributionPlatform
    var isEnabled: Bool = true

    // 蒲公英配置
    var pgyerAPIKey: String = ""
    var pgyerInstallType: PgyerInstallType = .publicInstall
    var pgyerPassword: String = ""

    // fir.im 配置
    var firAPIToken: String = ""

    // TestFlight (App Store Connect API Key) 配置
    var ascKeyID: String = ""
    var ascIssuerID: String = ""
    var ascP8FilePath: String = ""

    // 自定义 HTTP 上传配置
    var customUploadURL: String = ""
    var customFileFieldName: String = "file"
    var customAuthHeaderName: String = "Authorization"
    var customAuthHeaderValue: String = ""
    var customDownloadURLJSONKey: String = "url"

    var configurationWarning: String? {
        switch platform {
        case .pgyer:
            if pgyerAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "缺少蒲公英 API Key"
            }
            if pgyerInstallType == .passwordInstall && pgyerPassword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "已选择密码安装，但未填写安装密码"
            }
            return nil
        case .firIm:
            if firAPIToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "缺少 fir.im API Token"
            }
            return nil
        case .testFlight:
            if ascKeyID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "缺少 App Store Connect Key ID"
            }
            if ascIssuerID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "缺少 Issuer ID"
            }
            let p8 = ascP8FilePath.trimmingCharacters(in: .whitespacesAndNewlines)
            if p8.isEmpty {
                return "未选择 .p8 私钥文件"
            }
            if !FileManager.default.fileExists(atPath: p8) {
                return "找不到 .p8 私钥文件，请重新选择"
            }
            return nil
        case .customHTTP:
            let trimmed = customUploadURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: trimmed),
                  let scheme = url.scheme?.lowercased(),
                  (scheme == "http" || scheme == "https"),
                  url.host != nil else {
                return "请输入有效的 http(s) 上传地址"
            }
            return nil
        }
    }

    var isConfigured: Bool {
        configurationWarning == nil
    }
}

nonisolated enum BotPlatform: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case feishu
    case dingTalk
    case weCom
    case slack
    case customWebhook

    var id: String { rawValue }

    var title: String {
        switch self {
        case .feishu: return "飞书群机器人 (Feishu / Lark)"
        case .dingTalk: return "钉钉群机器人 (DingTalk)"
        case .weCom: return "企业微信群机器人 (WeCom)"
        case .slack: return "Slack Incoming Webhook"
        case .customWebhook: return "通用 JSON Webhook"
        }
    }

    var shortTitle: String {
        switch self {
        case .feishu: return "飞书"
        case .dingTalk: return "钉钉"
        case .weCom: return "企业微信"
        case .slack: return "Slack"
        case .customWebhook: return "Webhook"
        }
    }

    var iconName: String {
        switch self {
        case .feishu: return "paperplane.circle.fill"
        case .dingTalk: return "bell.badge.fill"
        case .weCom: return "bubble.left.and.bubble.right.fill"
        case .slack: return "number.square.fill"
        case .customWebhook: return "curlybraces.square.fill"
        }
    }

    var supportsSigningSecret: Bool {
        self == .feishu || self == .dingTalk
    }

    var webhookPlaceholder: String {
        switch self {
        case .feishu: return "https://open.feishu.cn/open-apis/bot/v2/hook/xxxxxxxx"
        case .dingTalk: return "https://oapi.dingtalk.com/robot/send?access_token=xxxxxxxx"
        case .weCom: return "https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=xxxxxxxx"
        case .slack: return "https://hooks.slack.com/services/T000/B000/XXXX"
        case .customWebhook: return "https://your-server.example.com/hooks/ipa-release"
        }
    }
}

nonisolated struct BotConfig: Identifiable, Codable, Sendable, Hashable {
    var id: UUID = UUID()
    var name: String
    var platform: BotPlatform
    var webhookURL: String = ""
    var signingSecret: String = ""
    var isEnabled: Bool = true
    var mentionAll: Bool = false
    var mentionMobiles: String = ""
    var customTitleTemplate: String = "📦 {appName} iOS 新版本已打包"
    var customBodyTemplate: String = """
    **应用版本**：v{version} (Build {build})
    **打包类型**：{packType} ({configuration})
    **代码分支**：`{branch}`
    **安装包大小**：{ipaSize}
    **构建耗时**：{duration}
    **更新说明**：{changelog}
    """

    var isConfigured: Bool {
        let trimmed = webhookURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && URL(string: trimmed) != nil
    }
}

nonisolated struct DistributionOutcome: Identifiable, Codable, Sendable, Hashable {
    var id: UUID = UUID()
    var profileName: String
    var platform: DistributionPlatform
    var succeeded: Bool
    var downloadURL: String?
    var qrCodeURL: String?
    var message: String
}

nonisolated struct BotNotificationOutcome: Identifiable, Codable, Sendable, Hashable {
    var id: UUID = UUID()
    var botName: String
    var platform: BotPlatform
    var succeeded: Bool
    var message: String
}

// MARK: - 邮件通知（SMTP 多配置方案，与群机器人平级，发送在线安装链接 + 内嵌二维码 + 更新说明）

nonisolated enum SMTPSecurityMode: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case sslTLS      // smtps:// (常见端口 465)
    case startTLS    // smtp:// + --ssl-reqd (常见端口 587)
    case plain       // smtp:// (仅内网非加密中继)

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sslTLS: return "SSL / TLS (465)"
        case .startTLS: return "STARTTLS (587)"
        case .plain: return "无加密 (25)"
        }
    }
}

nonisolated enum EmailProviderPreset: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case qq
    case exmailQQ
    case netease163
    case aliyunEnterprise
    case feishuMail
    case gmail
    case outlook
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .qq: return "QQ 邮箱"
        case .exmailQQ: return "腾讯企业邮"
        case .netease163: return "网易 163 邮箱"
        case .aliyunEnterprise: return "阿里企业邮箱"
        case .feishuMail: return "飞书邮箱"
        case .gmail: return "Gmail"
        case .outlook: return "Outlook / Office365"
        case .custom: return "自定义 SMTP 服务器"
        }
    }

    var shortTitle: String {
        switch self {
        case .qq: return "QQ 邮箱"
        case .exmailQQ: return "腾讯企业邮"
        case .netease163: return "163 邮箱"
        case .aliyunEnterprise: return "阿里企业邮"
        case .feishuMail: return "飞书邮箱"
        case .gmail: return "Gmail"
        case .outlook: return "Outlook"
        case .custom: return "自定义 SMTP"
        }
    }

    var defaultHost: String {
        switch self {
        case .qq: return "smtp.qq.com"
        case .exmailQQ: return "smtp.exmail.qq.com"
        case .netease163: return "smtp.163.com"
        case .aliyunEnterprise: return "smtp.qiye.aliyun.com"
        case .feishuMail: return "smtp.feishu.cn"
        case .gmail: return "smtp.gmail.com"
        case .outlook: return "smtp.office365.com"
        case .custom: return ""
        }
    }

    var defaultPort: Int {
        switch self {
        case .outlook: return 587
        case .custom: return 465
        default: return 465
        }
    }

    var defaultSecurity: SMTPSecurityMode {
        switch self {
        case .outlook: return .startTLS
        default: return .sslTLS
        }
    }

    var authHint: String {
        switch self {
        case .qq, .netease163:
            return "提示：请在邮箱网页端开启 POP3/SMTP 服务，并填写生成的「授权码」（非网页登录密码）。"
        case .gmail:
            return "提示：Google 账号需开启两步验证，并填写「应用专用密码 (App Password)」。"
        case .exmailQQ, .aliyunEnterprise, .feishuMail, .outlook:
            return "提示：若企业邮箱开启了客户端专用密码，请填写客户端授权密码。"
        case .custom:
            return "提示：请确认服务器支持对应端口的 SSL/TLS 或 STARTTLS 认证。"
        }
    }
}

nonisolated struct EmailNotificationConfig: Identifiable, Codable, Sendable, Hashable {
    var id: UUID = UUID()
    var name: String
    var provider: EmailProviderPreset = .qq
    var isEnabled: Bool = true

    var smtpHost: String = "smtp.qq.com"
    var smtpPort: Int = 465
    var securityMode: SMTPSecurityMode = .sslTLS
    var senderAddress: String = ""
    var senderDisplayName: String = "IPA Builder"
    var smtpUsername: String = ""   // 留空时默认与 senderAddress 一致
    var smtpPassword: String = ""   // 加密托管至本地 AES-256-GCM 保险箱

    /// 收件人列表（逗号、分号、中文逗号、空格或换行分隔）
    var recipients: String = ""
    /// 抄送列表（可选）
    var ccRecipients: String = ""
    /// 当存在在线下载链接时，自动在 HTML 邮件中内嵌 CID 扫码安装二维码
    var embedQRCode: Bool = true

    var customSubjectTemplate: String = "[{appName}] iOS 新版本 v{version} (Build {build}) 已发布"
    var customBodyTemplate: String = """
    应用版本：v{version} (Build {build})
    打包类型：{packType} ({configuration})
    代码分支：{branch}
    安装包大小：{ipaSize}
    构建耗时：{duration}
    更新说明：
    {changelog}
    """

    static func parseEmailAddresses(_ raw: String) -> [String] {
        raw.split(whereSeparator: { ch in
            ch == "," || ch == "，" || ch == ";" || ch == "；" || ch == "\n" || ch == "\r" || ch == " " || ch == "\t"
        })
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
    }

    static func isValidEmail(_ address: String) -> Bool {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return false }
        let parts = trimmed.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains(".") else { return false }
        let domainParts = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        return domainParts.allSatisfy { !$0.isEmpty } && (domainParts.last?.count ?? 0) >= 2
    }

    var parsedRecipients: [String] {
        Self.parseEmailAddresses(recipients)
    }

    var parsedCCRecipients: [String] {
        Self.parseEmailAddresses(ccRecipients)
    }

    var effectiveUsername: String {
        let u = smtpUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        return u.isEmpty ? senderAddress.trimmingCharacters(in: .whitespacesAndNewlines) : u
    }

    var configurationWarning: String? {
        if smtpHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "缺少 SMTP 服务器地址"
        }
        if !(1...65535).contains(smtpPort) {
            return "SMTP 端口号无效 (1-65535)"
        }
        let sender = senderAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if !Self.isValidEmail(sender) {
            return "请填写有效的发件人邮箱地址"
        }
        if smtpPassword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "缺少 SMTP 授权码 / 密码"
        }
        let toList = parsedRecipients
        if toList.isEmpty {
            return "请至少填写 1 个收件人邮箱"
        }
        if let bad = toList.first(where: { !Self.isValidEmail($0) }) {
            return "收件人邮箱格式无效：\(bad)"
        }
        if let badCC = parsedCCRecipients.first(where: { !Self.isValidEmail($0) }) {
            return "抄送邮箱格式无效：\(badCC)"
        }
        return nil
    }

    var isConfigured: Bool {
        configurationWarning == nil
    }
}

nonisolated struct EmailNotificationOutcome: Identifiable, Codable, Sendable, Hashable {
    var id: UUID = UUID()
    var configName: String
    var recipientCount: Int
    var succeeded: Bool
    var message: String
}

/// 团队配置导出/导入数据包（支持敏感密钥自动脱敏分享）
nonisolated struct TeamConfigBundle: Codable, Sendable {
    var schemaVersion: Int = 2
    var exportedAt: Date = Date()
    var redactedSecrets: Bool = true
    var distributionProfiles: [DistributionProfile] = []
    var botConfigs: [BotConfig] = []
    var emailConfigs: [EmailNotificationConfig] = []

    enum CodingKeys: String, CodingKey {
        case schemaVersion, exportedAt, redactedSecrets, distributionProfiles, botConfigs, emailConfigs
    }

    init(
        schemaVersion: Int = 2,
        exportedAt: Date = Date(),
        redactedSecrets: Bool = true,
        distributionProfiles: [DistributionProfile] = [],
        botConfigs: [BotConfig] = [],
        emailConfigs: [EmailNotificationConfig] = []
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.redactedSecrets = redactedSecrets
        self.distributionProfiles = distributionProfiles
        self.botConfigs = botConfigs
        self.emailConfigs = emailConfigs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        exportedAt = try c.decodeIfPresent(Date.self, forKey: .exportedAt) ?? Date()
        redactedSecrets = try c.decodeIfPresent(Bool.self, forKey: .redactedSecrets) ?? true
        distributionProfiles = try c.decodeIfPresent([DistributionProfile].self, forKey: .distributionProfiles) ?? []
        botConfigs = try c.decodeIfPresent([BotConfig].self, forKey: .botConfigs) ?? []
        emailConfigs = try c.decodeIfPresent([EmailNotificationConfig].self, forKey: .emailConfigs) ?? []
    }
}
