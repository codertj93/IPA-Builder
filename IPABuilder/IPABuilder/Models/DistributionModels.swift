import Foundation

nonisolated enum DistributionPlatform: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case pgyer
    case firIm
    case testFlight
    case s3OTA
    case customHTTP

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pgyer: return "蒲公英 (Pgyer)"
        case .firIm: return "fir.im (BetaApp)"
        case .testFlight: return "TestFlight / App Store Connect"
        case .s3OTA: return "私有云 HTTPS OTA (OSS / COS / R2 / S3)"
        case .customHTTP: return "自定义 HTTP 分发接口"
        }
    }

    var shortTitle: String {
        switch self {
        case .pgyer: return "蒲公英"
        case .firIm: return "fir.im"
        case .testFlight: return "TestFlight"
        case .s3OTA: return "私有云 OTA"
        case .customHTTP: return "自定义上传"
        }
    }

    var iconName: String {
        switch self {
        case .pgyer: return "cloud.fill"
        case .firIm: return "flame.fill"
        case .testFlight: return "airplane.departure"
        case .s3OTA: return "externaldrive.badge.icloud"
        case .customHTTP: return "network"
        }
    }

    var description: String {
        switch self {
        case .pgyer: return "使用蒲公英 API v2 上传 IPA 并自动获取下载链接与二维码"
        case .firIm: return "使用 fir.im 开放接口上传内测包并获取短链"
        case .testFlight: return "通过 App Store Connect API Key (.p8) 原生上传至 TestFlight 并追踪处理状态"
        case .s3OTA: return "纯 Swift SigV4 直传阿里云 OSS / 腾讯云 COS / R2 / S3，自动生成 manifest.plist 与扫码安装页"
        case .customHTTP: return "通过 Multipart POST 上传至企业自建分发平台 / 网关"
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
                return (false, "\(packagingType.title) 签名包无法上传至 TestFlight，请选择蒲公英、fir.im、私有云 OTA、自定义分发或仅本地导出")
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
            return [.pgyer, .firIm, .s3OTA, .customHTTP]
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

    /// 与可轮换的鉴权材料分开，使用平台公开账号和目标应用编号。
    var deliveryAccount = ""
    var deliveryApplication = ""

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
    /// v1.2.0: TestFlight ASC 自动化闭环选项
    var ascTrackProcessing: Bool = true
    var ascAutoExportCompliance: Bool = false
    var ascAutoSyncWhatsNew: Bool = true
    var ascDefaultBetaGroupName: String = ""
    var ascDelayBotUntilProcessed: Bool = true

    // v1.2.0: 私有云 S3 兼容 HTTPS OTA 配置 (阿里云 OSS / 腾讯云 COS / Cloudflare R2 / AWS S3 / MinIO)
    var s3Provider: S3ProviderPreset = .aliyunOSS
    var s3Endpoint: String = ""
    var s3Region: String = "oss-cn-hangzhou"
    var s3Bucket: String = ""
    var s3AccessKeyID: String = ""
    var s3SecretAccessKey: String = ""
    var s3PublicBaseURL: String = ""
    var s3PathPrefix: String = "ios-ota"
    var s3UsePathStyle: Bool = false

    // 自定义 HTTP 上传配置
    var customUploadURL: String = ""
    var customFileFieldName: String = "file"
    var customAuthHeaderName: String = "Authorization"
    var customAuthHeaderValue: String = ""
    var customDownloadURLJSONKey: String = "url"

    enum CodingKeys: String, CodingKey {
        case id, name, platform, isEnabled, deliveryAccount, deliveryApplication
        case pgyerAPIKey, pgyerInstallType, pgyerPassword
        case firAPIToken
        case ascKeyID, ascIssuerID, ascP8FilePath
        case ascTrackProcessing, ascAutoExportCompliance, ascAutoSyncWhatsNew, ascDefaultBetaGroupName, ascDelayBotUntilProcessed
        case s3Provider, s3Endpoint, s3Region, s3Bucket, s3AccessKeyID, s3SecretAccessKey, s3PublicBaseURL, s3PathPrefix, s3UsePathStyle
        case customUploadURL, customFileFieldName, customAuthHeaderName, customAuthHeaderValue, customDownloadURLJSONKey
    }

    init(
        id: UUID = UUID(),
        name: String,
        platform: DistributionPlatform,
        isEnabled: Bool = true,
        pgyerAPIKey: String = "",
        pgyerInstallType: PgyerInstallType = .publicInstall,
        pgyerPassword: String = "",
        firAPIToken: String = "",
        ascKeyID: String = "",
        ascIssuerID: String = "",
        ascP8FilePath: String = "",
        ascTrackProcessing: Bool = true,
        ascAutoExportCompliance: Bool = false,
        ascAutoSyncWhatsNew: Bool = true,
        ascDefaultBetaGroupName: String = "",
        ascDelayBotUntilProcessed: Bool = true,
        s3Provider: S3ProviderPreset = .aliyunOSS,
        s3Endpoint: String = "",
        s3Region: String = "oss-cn-hangzhou",
        s3Bucket: String = "",
        s3AccessKeyID: String = "",
        s3SecretAccessKey: String = "",
        s3PublicBaseURL: String = "",
        s3PathPrefix: String = "ios-ota",
        s3UsePathStyle: Bool = false,
        customUploadURL: String = "",
        customFileFieldName: String = "file",
        customAuthHeaderName: String = "Authorization",
        customAuthHeaderValue: String = "",
        customDownloadURLJSONKey: String = "url"
    ) {
        self.id = id
        self.name = name
        self.platform = platform
        self.isEnabled = isEnabled
        self.pgyerAPIKey = pgyerAPIKey
        self.pgyerInstallType = pgyerInstallType
        self.pgyerPassword = pgyerPassword
        self.firAPIToken = firAPIToken
        self.ascKeyID = ascKeyID
        self.ascIssuerID = ascIssuerID
        self.ascP8FilePath = ascP8FilePath
        self.ascTrackProcessing = ascTrackProcessing
        self.ascAutoExportCompliance = ascAutoExportCompliance
        self.ascAutoSyncWhatsNew = ascAutoSyncWhatsNew
        self.ascDefaultBetaGroupName = ascDefaultBetaGroupName
        self.ascDelayBotUntilProcessed = ascDelayBotUntilProcessed
        self.s3Provider = s3Provider
        self.s3Endpoint = s3Endpoint
        self.s3Region = s3Region
        self.s3Bucket = s3Bucket
        self.s3AccessKeyID = s3AccessKeyID
        self.s3SecretAccessKey = s3SecretAccessKey
        self.s3PublicBaseURL = s3PublicBaseURL
        self.s3PathPrefix = s3PathPrefix
        self.s3UsePathStyle = s3UsePathStyle
        self.customUploadURL = customUploadURL
        self.customFileFieldName = customFileFieldName
        self.customAuthHeaderName = customAuthHeaderName
        self.customAuthHeaderValue = customAuthHeaderValue
        self.customDownloadURLJSONKey = customDownloadURLJSONKey
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        platform = try c.decodeIfPresent(DistributionPlatform.self, forKey: .platform) ?? .pgyer
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        deliveryAccount = try c.decodeIfPresent(String.self, forKey: .deliveryAccount) ?? ""
        deliveryApplication = try c.decodeIfPresent(String.self, forKey: .deliveryApplication) ?? ""
        pgyerAPIKey = try c.decodeIfPresent(String.self, forKey: .pgyerAPIKey) ?? ""
        pgyerInstallType = try c.decodeIfPresent(PgyerInstallType.self, forKey: .pgyerInstallType) ?? .publicInstall
        pgyerPassword = try c.decodeIfPresent(String.self, forKey: .pgyerPassword) ?? ""
        firAPIToken = try c.decodeIfPresent(String.self, forKey: .firAPIToken) ?? ""
        ascKeyID = try c.decodeIfPresent(String.self, forKey: .ascKeyID) ?? ""
        ascIssuerID = try c.decodeIfPresent(String.self, forKey: .ascIssuerID) ?? ""
        ascP8FilePath = try c.decodeIfPresent(String.self, forKey: .ascP8FilePath) ?? ""
        ascTrackProcessing = try c.decodeIfPresent(Bool.self, forKey: .ascTrackProcessing) ?? true
        ascAutoExportCompliance = try c.decodeIfPresent(Bool.self, forKey: .ascAutoExportCompliance) ?? false
        ascAutoSyncWhatsNew = try c.decodeIfPresent(Bool.self, forKey: .ascAutoSyncWhatsNew) ?? true
        ascDefaultBetaGroupName = try c.decodeIfPresent(String.self, forKey: .ascDefaultBetaGroupName) ?? ""
        ascDelayBotUntilProcessed = try c.decodeIfPresent(Bool.self, forKey: .ascDelayBotUntilProcessed) ?? true
        s3Provider = try c.decodeIfPresent(S3ProviderPreset.self, forKey: .s3Provider) ?? .aliyunOSS
        s3Endpoint = try c.decodeIfPresent(String.self, forKey: .s3Endpoint) ?? ""
        s3Region = try c.decodeIfPresent(String.self, forKey: .s3Region) ?? "oss-cn-hangzhou"
        s3Bucket = try c.decodeIfPresent(String.self, forKey: .s3Bucket) ?? ""
        s3AccessKeyID = try c.decodeIfPresent(String.self, forKey: .s3AccessKeyID) ?? ""
        s3SecretAccessKey = try c.decodeIfPresent(String.self, forKey: .s3SecretAccessKey) ?? ""
        s3PublicBaseURL = try c.decodeIfPresent(String.self, forKey: .s3PublicBaseURL) ?? ""
        s3PathPrefix = try c.decodeIfPresent(String.self, forKey: .s3PathPrefix) ?? "ios-ota"
        s3UsePathStyle = try c.decodeIfPresent(Bool.self, forKey: .s3UsePathStyle) ?? false
        customUploadURL = try c.decodeIfPresent(String.self, forKey: .customUploadURL) ?? ""
        customFileFieldName = try c.decodeIfPresent(String.self, forKey: .customFileFieldName) ?? "file"
        customAuthHeaderName = try c.decodeIfPresent(String.self, forKey: .customAuthHeaderName) ?? "Authorization"
        customAuthHeaderValue = try c.decodeIfPresent(String.self, forKey: .customAuthHeaderValue) ?? ""
        customDownloadURLJSONKey = try c.decodeIfPresent(String.self, forKey: .customDownloadURLJSONKey) ?? "url"
    }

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
        case .s3OTA:
            let ep = s3Endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: ep), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", url.host != nil else {
                return "请输入有效的 S3 / OSS / COS Endpoint 地址"
            }
            if s3Bucket.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "请填写 Bucket 存储桶名称"
            }
            if s3AccessKeyID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
               s3SecretAccessKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "缺少 AccessKey ID 或 SecretAccessKey"
            }
            let pub = s3PublicBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if !pub.isEmpty {
                guard let pubURL = URL(string: pub), pubURL.scheme?.lowercased() == "https", pubURL.host != nil else {
                    return "公开访问域名必须使用 https://（iOS OTA 安装强制要求 HTTPS）"
                }
            } else if scheme != "https" {
                return "Endpoint 非 HTTPS 时必须填写 https:// 公开访问域名"
            }
            return nil
        case .customHTTP:
            return Self.validateCustomUploadURL(customUploadURL)
        }
    }

    /// 严格校验自定义上传地址：仅允许 http/https，严禁 URL 内嵌 userinfo、敏感凭据查询参数（含连字符/下划线形式）或 fragment 凭据。
    static func validateCustomUploadURL(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = comps.host, !host.isEmpty else {
            return "请输入有效的 http(s) 上传地址"
        }
        if comps.user != nil || comps.password != nil {
            return "自定义上传地址禁止内嵌账号、密码或令牌，请改用鉴权请求头"
        }
        let sensitiveQueryKeys: Set<String> = [
            "token", "access_token", "refresh_token", "id_token", "api_key", "apikey",
            "key", "secret", "client_secret", "signing_secret", "private_key",
            "password", "passwd", "pwd", "auth", "authorization", "sig", "signature", "credential", "session_id"
        ]
        func isSensitiveParamName(_ rawName: String) -> Bool {
            let normalized = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .replacingOccurrences(of: "-", with: "_")
            guard !normalized.isEmpty else { return false }
            return sensitiveQueryKeys.contains(normalized)
                || normalized.hasSuffix("_token")
                || normalized.hasSuffix("_key")
                || normalized.hasSuffix("_secret")
                || normalized.hasSuffix("_password")
                || normalized.hasSuffix("_passwd")
                || normalized.hasSuffix("_pwd")
                || normalized.hasSuffix("_auth")
                || normalized.hasSuffix("_signature")
        }
        if let items = comps.queryItems,
           items.contains(where: { isSensitiveParamName($0.name) }) {
            return "自定义上传地址查询参数禁止携带令牌或密钥，请改用鉴权请求头"
        }
        if let fragment = comps.fragment, !fragment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let pairs = fragment.split { $0 == "&" || $0 == ";" }
            for pair in pairs {
                let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
                if parts.count == 2 && isSensitiveParamName(parts[0]) {
                    return "自定义上传地址片段（#）禁止携带令牌或密钥，请改用鉴权请求头"
                }
            }
            let lowerFrag = fragment.lowercased()
            if lowerFrag.contains("bearer ") || lowerFrag.contains("basic ") || lowerFrag.contains("token=") || lowerFrag.contains("secret=") {
                return "自定义上传地址片段（#）禁止携带令牌或密钥，请改用鉴权请求头"
            }
        }
        return nil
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
    var customBodyTemplate: String = BotConfig.defaultBodyTemplate
    /// 脱敏展示用主机名（仅含主机，不含路径/查询令牌），用于本地配置无明文展示
    var webhookDisplayHost: String? = nil
    /// 团队导出包或脱敏状态标志：指示真实 Webhook 需重新配置
    var requiresWebhookReconfiguration: Bool? = nil

    static let defaultBodyTemplate: String = """
    **应用版本**：v{version} (Build {build})
    **打包类型**：{packType} ({configuration})
    **代码分支**：`{branch}`
    **安装包大小**：{ipaSize}
    **构建耗时**：{duration}
    **更新说明**：{changelog}
    """

    init(
        id: UUID = UUID(),
        name: String,
        platform: BotPlatform,
        webhookURL: String = "",
        signingSecret: String = "",
        isEnabled: Bool = true,
        mentionAll: Bool = false,
        mentionMobiles: String = "",
        customTitleTemplate: String = "📦 {appName} iOS 新版本已打包",
        customBodyTemplate: String = BotConfig.defaultBodyTemplate,
        webhookDisplayHost: String? = nil,
        requiresWebhookReconfiguration: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.platform = platform
        self.webhookURL = webhookURL
        self.signingSecret = signingSecret
        self.isEnabled = isEnabled
        self.mentionAll = mentionAll
        self.mentionMobiles = mentionMobiles
        self.customTitleTemplate = customTitleTemplate
        self.customBodyTemplate = customBodyTemplate
        self.webhookDisplayHost = webhookDisplayHost
        self.requiresWebhookReconfiguration = requiresWebhookReconfiguration
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        platform = try c.decodeIfPresent(BotPlatform.self, forKey: .platform) ?? .feishu
        webhookURL = try c.decodeIfPresent(String.self, forKey: .webhookURL) ?? ""
        signingSecret = try c.decodeIfPresent(String.self, forKey: .signingSecret) ?? ""
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        mentionAll = try c.decodeIfPresent(Bool.self, forKey: .mentionAll) ?? false
        mentionMobiles = try c.decodeIfPresent(String.self, forKey: .mentionMobiles) ?? ""
        customTitleTemplate = try c.decodeIfPresent(String.self, forKey: .customTitleTemplate) ?? "📦 {appName} iOS 新版本已打包"
        customBodyTemplate = try c.decodeIfPresent(String.self, forKey: .customBodyTemplate) ?? Self.defaultBodyTemplate
        webhookDisplayHost = try c.decodeIfPresent(String.self, forKey: .webhookDisplayHost)
        requiresWebhookReconfiguration = try c.decodeIfPresent(Bool.self, forKey: .requiresWebhookReconfiguration)
    }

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

// MARK: - v1.0.7 主流 Crashlytics 平台 dSYM 符号表自动上传模型（Bugly / Firebase / Sentry / 友盟 U-APM / 自定义 HTTP）

nonisolated enum DSYMUploadPlatform: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case bugly
    case firebase
    case sentry
    case umeng
    case customHTTP

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bugly: return "腾讯 Bugly"
        case .firebase: return "Firebase Crashlytics"
        case .sentry: return "Sentry"
        case .umeng: return "友盟+ U-APM"
        case .customHTTP: return "自定义 HTTP"
        }
    }

    var shortTitle: String {
        switch self {
        case .bugly: return "Bugly"
        case .firebase: return "Firebase"
        case .sentry: return "Sentry"
        case .umeng: return "友盟 U-APM"
        case .customHTTP: return "自定义"
        }
    }

    var description: String {
        switch self {
        case .bugly: return "原生 HTTP OpenAPI 直传 .dSYM.zip（免装 Java），亦支持官方 JAR 兜底模式"
        case .firebase: return "调用工程自带官方 upload-symbols 与 GoogleService-Info.plist 自动上传"
        case .sentry: return "调用官方 sentry-cli debug-files upload，支持私有化部署与源码上下文"
        case .umeng: return "原生两步 OpenAPI（HMAC-SHA1 签名 + 阿里云 OSS 直传），免装 Java/Python SDK"
        case .customHTTP: return "通过自定义 Multipart HTTP 接口将 .dSYM.zip 上传至企业自研 APM 平台"
        }
    }
}

nonisolated enum BuglyUploadMode: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case openAPI
    case officialJar

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openAPI: return "原生 HTTP OpenAPI（免装 Java）"
        case .officialJar: return "官方 JAR 工具（buglyqq-upload-symbol.jar）"
        }
    }
}

nonisolated struct DSYMUploadConfig: Identifiable, Codable, Sendable, Hashable {
    var id: UUID = UUID()
    var name: String
    var platform: DSYMUploadPlatform
    var isEnabled: Bool = true
    /// 关联的本地已导入工程 ID（导出给团队时剥离，导入时按 boundBundleID 自动重新关联）
    var boundProjectID: UUID? = nil
    /// 严格应用级隔离：绑定的目标 iOS App Bundle ID（Bugly / Sentry / 友盟 AppKey 均与单个 App 一一对应，杜绝 A 应用 dSYM 错传至 B 应用）
    var boundBundleID: String = ""

    // Tencent Bugly
    var buglyUploadMode: BuglyUploadMode = .openAPI
    var buglyAppID: String = ""
    var buglyAppKey: String = ""          // 加密托管至本地 AES-256-GCM 保险箱
    var buglyChannel: String = ""
    var buglyJarPath: String = ""

    // Firebase Crashlytics（留空时自动从当前工程 Pods / 根目录探测）
    var firebaseGoogleServicePlistPath: String = ""
    var firebaseUploadSymbolsPath: String = ""

    // Sentry（含私有化部署）
    var sentryAuthToken: String = ""      // 加密托管至本地 AES-256-GCM 保险箱
    var sentryOrgSlug: String = ""
    var sentryProjectSlug: String = ""
    var sentryServerURL: String = ""
    var sentryIncludeSources: Bool = false
    var sentryWait: Bool = false

    // 友盟+ U-APM OpenAPI
    var umengAppKey: String = ""          // dataSourceId
    var umengOpenAPIKey: String = ""
    var umengOpenAPISecret: String = ""   // 加密托管至本地 AES-256-GCM 保险箱

    // 自定义 HTTP Multipart
    var customUploadURL: String = ""
    var customFileFieldName: String = "file"
    var customAuthHeaderName: String = ""
    var customAuthHeaderValue: String = "" // 加密托管至本地 AES-256-GCM 保险箱

    enum CodingKeys: String, CodingKey {
        case id, name, platform, isEnabled, boundProjectID, boundBundleID
        case buglyUploadMode, buglyAppID, buglyAppKey, buglyChannel, buglyJarPath
        case firebaseGoogleServicePlistPath, firebaseUploadSymbolsPath
        case sentryAuthToken, sentryOrgSlug, sentryProjectSlug, sentryServerURL, sentryIncludeSources, sentryWait
        case umengAppKey, umengOpenAPIKey, umengOpenAPISecret
        case customUploadURL, customFileFieldName, customAuthHeaderName, customAuthHeaderValue
    }

    init(
        id: UUID = UUID(),
        name: String,
        platform: DSYMUploadPlatform,
        isEnabled: Bool = true,
        boundProjectID: UUID? = nil,
        boundBundleID: String = ""
    ) {
        self.id = id
        self.name = name
        self.platform = platform
        self.isEnabled = isEnabled
        self.boundProjectID = boundProjectID
        self.boundBundleID = boundBundleID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        platform = try c.decodeIfPresent(DSYMUploadPlatform.self, forKey: .platform) ?? .bugly
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        boundProjectID = try c.decodeIfPresent(UUID.self, forKey: .boundProjectID)
        boundBundleID = try c.decodeIfPresent(String.self, forKey: .boundBundleID) ?? ""

        buglyUploadMode = try c.decodeIfPresent(BuglyUploadMode.self, forKey: .buglyUploadMode) ?? .openAPI
        buglyAppID = try c.decodeIfPresent(String.self, forKey: .buglyAppID) ?? ""
        buglyAppKey = try c.decodeIfPresent(String.self, forKey: .buglyAppKey) ?? ""
        buglyChannel = try c.decodeIfPresent(String.self, forKey: .buglyChannel) ?? ""
        buglyJarPath = try c.decodeIfPresent(String.self, forKey: .buglyJarPath) ?? ""

        firebaseGoogleServicePlistPath = try c.decodeIfPresent(String.self, forKey: .firebaseGoogleServicePlistPath) ?? ""
        firebaseUploadSymbolsPath = try c.decodeIfPresent(String.self, forKey: .firebaseUploadSymbolsPath) ?? ""

        sentryAuthToken = try c.decodeIfPresent(String.self, forKey: .sentryAuthToken) ?? ""
        sentryOrgSlug = try c.decodeIfPresent(String.self, forKey: .sentryOrgSlug) ?? ""
        sentryProjectSlug = try c.decodeIfPresent(String.self, forKey: .sentryProjectSlug) ?? ""
        sentryServerURL = try c.decodeIfPresent(String.self, forKey: .sentryServerURL) ?? ""
        sentryIncludeSources = try c.decodeIfPresent(Bool.self, forKey: .sentryIncludeSources) ?? false
        sentryWait = try c.decodeIfPresent(Bool.self, forKey: .sentryWait) ?? false

        umengAppKey = try c.decodeIfPresent(String.self, forKey: .umengAppKey) ?? ""
        umengOpenAPIKey = try c.decodeIfPresent(String.self, forKey: .umengOpenAPIKey) ?? ""
        umengOpenAPISecret = try c.decodeIfPresent(String.self, forKey: .umengOpenAPISecret) ?? ""

        customUploadURL = try c.decodeIfPresent(String.self, forKey: .customUploadURL) ?? ""
        customFileFieldName = try c.decodeIfPresent(String.self, forKey: .customFileFieldName) ?? "file"
        customAuthHeaderName = try c.decodeIfPresent(String.self, forKey: .customAuthHeaderName) ?? ""
        customAuthHeaderValue = try c.decodeIfPresent(String.self, forKey: .customAuthHeaderValue) ?? ""
    }

    var normalizedBoundBundleID: String {
        boundBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 唯一性归属标识：同一工程（或同一 Bundle ID / 全局作用域）下，同一种平台仅允许存在 1 份配置
    func occupiesSamePlatformSlot(as other: DSYMUploadConfig) -> Bool {
        guard platform == other.platform else { return false }
        if let pid1 = boundProjectID, let pid2 = other.boundProjectID, pid1 == pid2 {
            return true
        }
        let b1 = normalizedBoundBundleID.lowercased()
        let b2 = other.normalizedBoundBundleID.lowercased()
        if b1.isEmpty && b2.isEmpty {
            return true
        }
        return !b1.isEmpty && b1 == b2
    }

    /// 该平台的凭证是否物理绑定于单个 iOS App（Bugly AppID / Sentry Project / 友盟 AppKey / 指定 GoogleService-Info.plist）
    var requiresExplicitBundleID: Bool {
        switch platform {
        case .bugly, .sentry, .umeng:
            return true
        case .firebase:
            // 留空自动探测时动态读取当前工程自身的 GoogleService-Info.plist（且上传前强校验其内 BUNDLE_ID）；
            // 若手动指定了固定 plist 文件，则必须关联对应的工程防止跨项目误用
            return !firebaseGoogleServicePlistPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .customHTTP:
            // 企业自研 APM 接口会通过 bundleId 表单字段路由，允许全局通用，也支持关联限定单工程
            return false
        }
    }

    /// 校验该符号表上传配置是否允许用于指定 Bundle ID 的产物（防止 A 应用 dSYM 错传到 B 应用）
    func matches(bundleID: String) -> Bool {
        let bound = normalizedBoundBundleID
        let target = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        if bound.isEmpty {
            return !requiresExplicitBundleID
        }
        guard !target.isEmpty else { return false }
        return bound.caseInsensitiveCompare(target) == .orderedSame
    }

    /// 从指定的 GoogleService-Info.plist 中提取 BUNDLE_ID 字段，供配置自动关联与上传前强校验
    static func extractBundleID(fromGoogleServicePlistPath path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = try? Data(contentsOf: URL(fileURLWithPath: trimmed)),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let bid = plist["BUNDLE_ID"] as? String else {
            return nil
        }
        let clean = bid.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }

    var scopeSummary: String {
        let bound = normalizedBoundBundleID
        if !bound.isEmpty {
            return bound
        }
        if platform == .firebase {
            return "随当前工程自动探测"
        }
        return requiresExplicitBundleID ? "未关联工程" : "全部工程通用"
    }

    var configurationWarning: String? {
        if requiresExplicitBundleID && normalizedBoundBundleID.isEmpty {
            return "请关联一个已导入的 iOS 工程（防止跨应用错传 dSYM）"
        }
        switch platform {
        case .bugly:
            if buglyAppID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "缺少 Bugly App ID"
            }
            if buglyAppKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "缺少 Bugly App Key"
            }
            if buglyUploadMode == .officialJar {
                let jar = buglyJarPath.trimmingCharacters(in: .whitespacesAndNewlines)
                if jar.isEmpty { return "请指定 buglyqq-upload-symbol.jar 路径" }
                if !FileManager.default.fileExists(atPath: jar) { return "指定的 Bugly JAR 文件不存在" }
            }
            return nil
        case .firebase:
            let gsp = firebaseGoogleServicePlistPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !gsp.isEmpty {
                if !FileManager.default.fileExists(atPath: gsp) {
                    return "指定的 GoogleService-Info.plist 文件不存在"
                }
                if let plistBid = Self.extractBundleID(fromGoogleServicePlistPath: gsp),
                   !normalizedBoundBundleID.isEmpty,
                   plistBid.caseInsensitiveCompare(normalizedBoundBundleID) != .orderedSame {
                    return "绑定的 Bundle ID 与 GoogleService-Info.plist (\(plistBid)) 不一致"
                }
            }
            let tool = firebaseUploadSymbolsPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !tool.isEmpty && !FileManager.default.fileExists(atPath: tool) {
                return "指定的 upload-symbols 工具路径不存在"
            }
            // 留空允许在打包时自动从当前工程探测 GoogleService-Info.plist 与 Pods/FirebaseCrashlytics/upload-symbols
            return nil
        case .sentry:
            if sentryAuthToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "缺少 Sentry Auth Token"
            }
            if sentryOrgSlug.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "缺少 Sentry Organization Slug"
            }
            if sentryProjectSlug.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "缺少 Sentry Project Slug"
            }
            let srv = sentryServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if !srv.isEmpty {
                guard let url = URL(string: srv), let scheme = url.scheme?.lowercased(),
                      (scheme == "http" || scheme == "https"), url.host != nil else {
                    return "自建 Sentry URL 格式无效"
                }
            }
            return nil
        case .umeng:
            if umengAppKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "缺少友盟应用 AppKey (dataSourceId)"
            }
            if umengOpenAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "缺少友盟 OpenAPI apiKey"
            }
            if umengOpenAPISecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "缺少友盟 OpenAPI apiSecurity"
            }
            return nil
        case .customHTTP:
            let trimmed = customUploadURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: trimmed),
                  let scheme = url.scheme?.lowercased(),
                  (scheme == "http" || scheme == "https"),
                  let host = url.host, !host.isEmpty else {
                return "请输入有效的 http(s) 符号表上传 URL"
            }
            return nil
        }
    }

    var isConfigured: Bool {
        configurationWarning == nil
    }
}

nonisolated struct DSYMUploadOutcome: Identifiable, Codable, Sendable, Hashable {
    var id: UUID = UUID()
    var configName: String
    var platform: DSYMUploadPlatform
    var succeeded: Bool
    var message: String
    var uploadedUUIDs: [String] = []
    var durationSeconds: TimeInterval = 0

    enum CodingKeys: String, CodingKey {
        case id, configName, platform, succeeded, message, uploadedUUIDs, durationSeconds
    }

    init(
        id: UUID = UUID(),
        configName: String,
        platform: DSYMUploadPlatform,
        succeeded: Bool,
        message: String,
        uploadedUUIDs: [String] = [],
        durationSeconds: TimeInterval = 0
    ) {
        self.id = id
        self.configName = configName
        self.platform = platform
        self.succeeded = succeeded
        self.message = message
        self.uploadedUUIDs = uploadedUUIDs
        self.durationSeconds = durationSeconds
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        configName = try c.decodeIfPresent(String.self, forKey: .configName) ?? ""
        platform = try c.decodeIfPresent(DSYMUploadPlatform.self, forKey: .platform) ?? .bugly
        succeeded = try c.decodeIfPresent(Bool.self, forKey: .succeeded) ?? false
        message = try c.decodeIfPresent(String.self, forKey: .message) ?? ""
        uploadedUUIDs = try c.decodeIfPresent([String].self, forKey: .uploadedUUIDs) ?? []
        durationSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .durationSeconds) ?? 0
    }
}

/// 团队配置导出/导入数据包（支持敏感密钥自动脱敏分享）
nonisolated struct TeamConfigBundle: Codable, Sendable {
    var schemaVersion: Int = 3
    var exportedAt: Date = Date()
    var redactedSecrets: Bool = true
    var distributionProfiles: [DistributionProfile] = []
    var botConfigs: [BotConfig] = []
    var emailConfigs: [EmailNotificationConfig] = []
    var dsymUploadConfigs: [DSYMUploadConfig] = []

    enum CodingKeys: String, CodingKey {
        case schemaVersion, exportedAt, redactedSecrets, distributionProfiles, botConfigs, emailConfigs, dsymUploadConfigs
    }

    init(
        schemaVersion: Int = 3,
        exportedAt: Date = Date(),
        redactedSecrets: Bool = true,
        distributionProfiles: [DistributionProfile] = [],
        botConfigs: [BotConfig] = [],
        emailConfigs: [EmailNotificationConfig] = [],
        dsymUploadConfigs: [DSYMUploadConfig] = []
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.redactedSecrets = redactedSecrets
        self.distributionProfiles = distributionProfiles
        self.botConfigs = botConfigs
        self.emailConfigs = emailConfigs
        self.dsymUploadConfigs = dsymUploadConfigs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        exportedAt = try c.decodeIfPresent(Date.self, forKey: .exportedAt) ?? Date()
        redactedSecrets = try c.decodeIfPresent(Bool.self, forKey: .redactedSecrets) ?? true
        distributionProfiles = try c.decodeIfPresent([DistributionProfile].self, forKey: .distributionProfiles) ?? []
        botConfigs = try c.decodeIfPresent([BotConfig].self, forKey: .botConfigs) ?? []
        emailConfigs = try c.decodeIfPresent([EmailNotificationConfig].self, forKey: .emailConfigs) ?? []
        dsymUploadConfigs = try c.decodeIfPresent([DSYMUploadConfig].self, forKey: .dsymUploadConfigs) ?? []
    }
}
