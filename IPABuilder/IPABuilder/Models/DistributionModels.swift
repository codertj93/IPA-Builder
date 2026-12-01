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

/// 团队配置导出/导入数据包（支持敏感密钥自动脱敏分享）
nonisolated struct TeamConfigBundle: Codable, Sendable {
    var schemaVersion: Int = 1
    var exportedAt: Date = Date()
    var redactedSecrets: Bool = true
    var distributionProfiles: [DistributionProfile] = []
    var botConfigs: [BotConfig] = []
}
