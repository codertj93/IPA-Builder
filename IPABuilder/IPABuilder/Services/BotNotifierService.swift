import Foundation
import CryptoKit

nonisolated struct BotMessageContext: Sendable {
    var appName: String
    var bundleID: String
    var version: String
    var buildNumber: String
    var branch: String
    var packType: String
    var configuration: String
    var ipaSize: String
    var duration: String
    var changelog: String
    var downloadURL: String?
    var succeeded: Bool
    var errorSummary: String?

    func render(_ template: String) -> String {
        template
            .replacingOccurrences(of: "{appName}", with: appName)
            .replacingOccurrences(of: "{bundleId}", with: bundleID)
            .replacingOccurrences(of: "{version}", with: version)
            .replacingOccurrences(of: "{build}", with: buildNumber)
            .replacingOccurrences(of: "{branch}", with: branch.isEmpty ? "default" : branch)
            .replacingOccurrences(of: "{packType}", with: packType)
            .replacingOccurrences(of: "{configuration}", with: configuration)
            .replacingOccurrences(of: "{ipaSize}", with: ipaSize)
            .replacingOccurrences(of: "{duration}", with: duration)
            .replacingOccurrences(of: "{changelog}", with: changelog.isEmpty ? "常规版本更新与优化" : changelog)
            .replacingOccurrences(of: "{downloadUrl}", with: downloadURL ?? (succeeded && packType == PackagingType.testFlight.title ? "已提交至 TestFlight，等待处理" : "仅本地归档导出"))
    }

    static func sample() -> BotMessageContext {
        BotMessageContext(
            appName: "IPA Builder 测试消息",
            bundleID: "com.example.demoapp",
            version: "2.4.0",
            buildNumber: "108",
            branch: "release/2.4.0",
            packType: "Ad-Hoc 内测包",
            configuration: "Release",
            ipaSize: "46.8 MB",
            duration: "1分28秒",
            changelog: "- 验证群机器人 Webhook 连通性与卡片渲染效果\n- 支持飞书 / 钉钉加签安全校验",
            downloadURL: "https://www.pgyer.com/demo",
            succeeded: true,
            errorSummary: nil
        )
    }
}

nonisolated enum BotNotifierService {
    static func send(bot: BotConfig, context: BotMessageContext) async -> BotNotificationOutcome {
        let webhook = bot.webhookURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !webhook.isEmpty, URL(string: webhook) != nil else {
            return BotNotificationOutcome(botName: bot.name, platform: bot.platform, succeeded: false, message: "Webhook URL 格式无效")
        }

        do {
            switch bot.platform {
            case .feishu:
                return try await sendFeishu(bot: bot, webhook: webhook, context: context)
            case .dingTalk:
                return try await sendDingTalk(bot: bot, webhook: webhook, context: context)
            case .weCom:
                return try await sendWeCom(bot: bot, webhook: webhook, context: context)
            case .slack:
                return try await sendSlack(bot: bot, webhook: webhook, context: context)
            case .customWebhook:
                return try await sendGenericWebhook(bot: bot, webhook: webhook, context: context)
            }
        } catch {
            return BotNotificationOutcome(botName: bot.name, platform: bot.platform, succeeded: false, message: error.localizedDescription)
        }
    }

    static func sendTestMessage(bot: BotConfig) async -> BotNotificationOutcome {
        await send(bot: bot, context: .sample())
    }

    /// 独立复用底层加签 HTTP 投递通道发送严格脱敏告警（与发版机器人云端分发门禁解耦，绝不触发 @all）。
    static func sendSanitizedAlert(
        bot: BotConfig,
        title: String,
        markdownBody: String
    ) async -> BotNotificationOutcome {
        let webhook = bot.webhookURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !webhook.isEmpty, let baseURL = URL(string: webhook) else {
            return BotNotificationOutcome(botName: bot.name, platform: bot.platform, succeeded: false, message: "Webhook URL 格式无效")
        }

        do {
            switch bot.platform {
            case .feishu:
                var payload: [String: Any] = [
                    "msg_type": "interactive",
                    "card": [
                        "config": ["wide_screen_mode": true],
                        "header": [
                            "template": "red",
                            "title": ["tag": "plain_text", "content": title]
                        ],
                        "elements": [
                            ["tag": "div", "text": ["tag": "lark_md", "content": markdownBody]]
                        ]
                    ]
                ]
                let secret = bot.signingSecret.trimmingCharacters(in: .whitespacesAndNewlines)
                if !secret.isEmpty {
                    let ts = String(Int(Date().timeIntervalSince1970))
                    let stringToSign = "\(ts)\n\(secret)"
                    let key = SymmetricKey(data: Data(stringToSign.utf8))
                    let mac = HMAC<SHA256>.authenticationCode(for: Data(), using: key)
                    payload["timestamp"] = ts
                    payload["sign"] = Data(mac).base64EncodedString()
                }
                let (status, data) = try await postJSON(payload, to: baseURL)
                if (200...299).contains(status),
                   let resp = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let code = (resp["code"] as? Int) ?? (resp["StatusCode"] as? Int) {
                    return BotNotificationOutcome(
                        botName: bot.name,
                        platform: .feishu,
                        succeeded: code == 0,
                        message: code == 0 ? "飞书异常摘要推送成功" : "飞书返回错误 (code=\(code))"
                    )
                }
                return BotNotificationOutcome(botName: bot.name, platform: .feishu, succeeded: false, message: formatHTTPError(platform: "飞书", status: status, data: data))

            case .dingTalk:
                let signedURLString = buildDingTalkSignedURL(webhook: webhook, secret: bot.signingSecret)
                guard let url = URL(string: signedURLString) else {
                    return BotNotificationOutcome(botName: bot.name, platform: .dingTalk, succeeded: false, message: "钉钉 Webhook URL 拼接失败")
                }
                let payload: [String: Any] = [
                    "msgtype": "markdown",
                    "markdown": [
                        "title": title,
                        "text": "### \(title)\n\n" + formatDingTalkMarkdown(markdownBody)
                    ],
                    "at": ["isAtAll": false, "atMobiles": []]
                ]
                let (status, data) = try await postJSON(payload, to: url)
                if (200...299).contains(status),
                   let resp = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let errcode = resp["errcode"] as? Int {
                    return BotNotificationOutcome(
                        botName: bot.name,
                        platform: .dingTalk,
                        succeeded: errcode == 0,
                        message: errcode == 0 ? "钉钉异常摘要推送成功" : "钉钉返回错误 (errcode=\(errcode))"
                    )
                }
                return BotNotificationOutcome(botName: bot.name, platform: .dingTalk, succeeded: false, message: formatHTTPError(platform: "钉钉", status: status, data: data))

            case .weCom:
                let content = truncateUTF8("## \(title)\n\(markdownBody)", maxBytes: 3950)
                let payload: [String: Any] = ["msgtype": "markdown", "markdown": ["content": content]]
                let (status, data) = try await postJSON(payload, to: baseURL)
                if (200...299).contains(status),
                   let resp = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let errcode = resp["errcode"] as? Int {
                    return BotNotificationOutcome(
                        botName: bot.name,
                        platform: .weCom,
                        succeeded: errcode == 0,
                        message: errcode == 0 ? "企业微信异常摘要推送成功" : "企业微信返回错误 (errcode=\(errcode))"
                    )
                }
                return BotNotificationOutcome(botName: bot.name, platform: .weCom, succeeded: false, message: formatHTTPError(platform: "企业微信", status: status, data: data))

            case .slack:
                let text = "*\(title)*\n" + markdownBody.replacingOccurrences(of: "**", with: "*")
                let (status, data) = try await postJSON(["text": text], to: baseURL)
                let ok = (200...299).contains(status)
                return BotNotificationOutcome(
                    botName: bot.name,
                    platform: .slack,
                    succeeded: ok,
                    message: ok ? "Slack 异常摘要推送成功" : formatHTTPError(platform: "Slack", status: status, data: data)
                )

            case .customWebhook:
                let payload: [String: Any] = [
                    "title": title,
                    "body": markdownBody,
                    "category": "network_anomaly",
                    "timestamp": ISO8601DateFormatter().string(from: Date())
                ]
                let (status, data) = try await postJSON(payload, to: baseURL)
                let ok = (200...299).contains(status)
                return BotNotificationOutcome(
                    botName: bot.name,
                    platform: .customWebhook,
                    succeeded: ok,
                    message: ok ? "Webhook 异常摘要推送成功 (HTTP \(status))" : formatHTTPError(platform: "Webhook", status: status, data: data)
                )
            }
        } catch {
            return BotNotificationOutcome(botName: bot.name, platform: bot.platform, succeeded: false, message: error.localizedDescription)
        }
    }

    // MARK: - 飞书群机器人 (Interactive Card + Optional HMAC-SHA256 Sign)

    static func buildFeishuPayload(
        bot: BotConfig,
        context: BotMessageContext,
        timestamp: String? = nil
    ) -> [String: Any] {
        let title = context.render(bot.customTitleTemplate)
        var bodyMd = context.render(bot.customBodyTemplate)
            .replacingOccurrences(of: "\r\n", with: "\n")
        if !context.succeeded, let err = context.errorSummary, !err.isEmpty {
            bodyMd += "\n\n**失败原因**：\(err)"
        }
        if bot.mentionAll {
            bodyMd += "\n\n<at id=all></at>"
        }

        var elements: [[String: Any]] = [
            [
                "tag": "div",
                "text": [
                    "tag": "lark_md",
                    "content": bodyMd
                ]
            ]
        ]

        if let link = context.downloadURL, !link.isEmpty {
            elements.append(["tag": "hr"])
            elements.append([
                "tag": "action",
                "actions": [
                    [
                        "tag": "button",
                        "text": [
                            "tag": "plain_text",
                            "content": "立即下载 / 查看安装包"
                        ],
                        "type": "primary",
                        "url": link
                    ]
                ]
            ])
        }

        var payload: [String: Any] = [
            "msg_type": "interactive",
            "card": [
                "config": ["wide_screen_mode": true],
                "header": [
                    "template": context.succeeded ? "indigo" : "red",
                    "title": [
                        "tag": "plain_text",
                        "content": title
                    ]
                ],
                "elements": elements
            ]
        ]

        let secret = bot.signingSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        if !secret.isEmpty {
            let ts = timestamp ?? String(Int(Date().timeIntervalSince1970))
            let stringToSign = "\(ts)\n\(secret)"
            let key = SymmetricKey(data: Data(stringToSign.utf8))
            let mac = HMAC<SHA256>.authenticationCode(for: Data(), using: key)
            payload["timestamp"] = ts
            payload["sign"] = Data(mac).base64EncodedString()
        }
        return payload
    }

    private static func sendFeishu(bot: BotConfig, webhook: String, context: BotMessageContext) async throws -> BotNotificationOutcome {
        guard let url = URL(string: webhook) else {
            return BotNotificationOutcome(botName: bot.name, platform: .feishu, succeeded: false, message: "无效的飞书 Webhook")
        }

        let payload = buildFeishuPayload(bot: bot, context: context)
        let (status, data) = try await postJSON(payload, to: url)
        if (200...299).contains(status),
           let resp = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let code = (resp["code"] as? Int) ?? (resp["StatusCode"] as? Int) {
            if code == 0 {
                return BotNotificationOutcome(botName: bot.name, platform: .feishu, succeeded: true, message: "飞书消息发送成功")
            }
            let msg = (resp["msg"] as? String) ?? (resp["StatusMessage"] as? String) ?? "code=\(code)"
            if code == 19021 || msg.lowercased().contains("sign") {
                return BotNotificationOutcome(
                    botName: bot.name,
                    platform: .feishu,
                    succeeded: false,
                    message: "飞书加签校验失败：请检查「加签密钥 Secret」是否与飞书机器人「签名校验」配置完全一致"
                )
            }
            if code == 19024 || msg.lowercased().contains("key word") || msg.contains("关键词") {
                return BotNotificationOutcome(
                    botName: bot.name,
                    platform: .feishu,
                    succeeded: false,
                    message: "飞书拒绝推送（关键词不匹配）：请在标题/正文模板中加入飞书机器人设置的自定义关键词，或关闭关键词仅保留签名校验"
                )
            }
            return BotNotificationOutcome(botName: bot.name, platform: .feishu, succeeded: false, message: "飞书返回错误：\(msg) (code=\(code))")
        }
        return BotNotificationOutcome(botName: bot.name, platform: .feishu, succeeded: false, message: formatHTTPError(platform: "飞书", status: status, data: data))
    }

    // MARK: - 钉钉群机器人 (ActionCard / Markdown + Optional HMAC-SHA256 Sign)

    static func buildDingTalkSignedURL(webhook: String, secret: String, timestampMs: String? = nil) -> String {
        let trimmedSecret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSecret.isEmpty else { return webhook }
        let ts = timestampMs ?? String(Int64(Date().timeIntervalSince1970 * 1000))
        let stringToSign = "\(ts)\n\(trimmedSecret)"
        let key = SymmetricKey(data: Data(trimmedSecret.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(stringToSign.utf8), using: key)
        let base64 = Data(mac).base64EncodedString()
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+/=")
        let encodedSign = base64.addingPercentEncoding(withAllowedCharacters: allowed) ?? base64
        let separator = webhook.contains("?") ? "&" : "?"
        return "\(webhook)\(separator)timestamp=\(ts)&sign=\(encodedSign)"
    }

    static func buildDingTalkPayload(bot: BotConfig, context: BotMessageContext) -> [String: Any] {
        let title = context.render(bot.customTitleTemplate)
        let renderedBody = formatDingTalkMarkdown(context.render(bot.customBodyTemplate))
        var text = "### \(title)\n\n" + renderedBody
        if !context.succeeded, let err = context.errorSummary, !err.isEmpty {
            text += "\n\n**失败原因**：\(err)"
        }

        let mobiles = bot.mentionMobiles
            .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "，" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        if let link = context.downloadURL, !link.isEmpty, !bot.mentionAll && mobiles.isEmpty {
            return [
                "msgtype": "actionCard",
                "actionCard": [
                    "title": title,
                    "text": text,
                    "btnOrientation": "0",
                    "singleTitle": "立即下载 / 查看安装包",
                    "singleURL": link
                ]
            ]
        } else {
            if let link = context.downloadURL, !link.isEmpty {
                text += "\n\n[点击下载安装包](\(link))"
            }
            // 钉钉官方要求：markdown 消息 @指定手机号 时，正文中也必须显式包含 @手机号 才会高亮并触发提醒
            if !mobiles.isEmpty {
                text += "\n\n" + mobiles.map { "@\($0)" }.joined(separator: " ")
            }
            return [
                "msgtype": "markdown",
                "markdown": [
                    "title": title,
                    "text": text
                ],
                "at": [
                    "isAtAll": bot.mentionAll,
                    "atMobiles": mobiles
                ]
            ]
        }
    }

    private static func sendDingTalk(bot: BotConfig, webhook: String, context: BotMessageContext) async throws -> BotNotificationOutcome {
        let finalURLString = buildDingTalkSignedURL(webhook: webhook, secret: bot.signingSecret)
        guard let url = URL(string: finalURLString) else {
            return BotNotificationOutcome(botName: bot.name, platform: .dingTalk, succeeded: false, message: "钉钉 Webhook URL 拼接失败")
        }

        let payload = buildDingTalkPayload(bot: bot, context: context)
        let (status, data) = try await postJSON(payload, to: url)
        if (200...299).contains(status),
           let resp = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let errcode = resp["errcode"] as? Int {
            if errcode == 0 {
                return BotNotificationOutcome(botName: bot.name, platform: .dingTalk, succeeded: true, message: "钉钉消息发送成功")
            }
            let errmsg = resp["errmsg"] as? String ?? "errcode=\(errcode)"
            if errmsg.contains("关键词") || errmsg.lowercased().contains("keywords") {
                return BotNotificationOutcome(
                    botName: bot.name,
                    platform: .dingTalk,
                    succeeded: false,
                    message: "钉钉拒绝推送（关键词不匹配）：请在消息标题/正文模板中加入机器人设置的自定义关键词，或在钉钉机器人安全设置中取消「自定义关键词」（仅保留「加签」）"
                )
            }
            if errmsg.lowercased().contains("sign not match") || errmsg.contains("签名") {
                return BotNotificationOutcome(
                    botName: bot.name,
                    platform: .dingTalk,
                    succeeded: false,
                    message: "钉钉加签校验失败：请检查「加签密钥 Secret」(SEC...) 是否与钉钉机器人设置完全一致"
                )
            }
            return BotNotificationOutcome(botName: bot.name, platform: .dingTalk, succeeded: false, message: "钉钉返回错误：\(errmsg)")
        }
        return BotNotificationOutcome(botName: bot.name, platform: .dingTalk, succeeded: false, message: formatHTTPError(platform: "钉钉", status: status, data: data))
    }

    /// 钉钉 Markdown / ActionCard 严格遵循 CommonMark 规则：单个 `\n` 会被折叠为空格，
    /// 必须在每行末尾补齐两个空格（`  \n`）才能在 macOS / iOS / Android 钉钉客户端稳定换行展示。
    static func formatDingTalkMarkdown(_ raw: String) -> String {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        return lines.enumerated().map { idx, line in
            let trimmedEnd = line.replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression)
            guard idx < lines.count - 1 else { return trimmedEnd }
            if trimmedEnd.isEmpty { return "" }
            return trimmedEnd + "  "
        }.joined(separator: "\n")
    }

    // MARK: - 企业微信群机器人 (WeCom Markdown + Optional @all Text Ping)

    static func buildWeComPayloads(bot: BotConfig, context: BotMessageContext) -> (markdownPayload: [String: Any], mentionAllTextPayload: [String: Any]?) {
        let title = context.render(bot.customTitleTemplate)
        var body = "## \(title)\n" + context.render(bot.customBodyTemplate)
            .replacingOccurrences(of: "\r\n", with: "\n")
        if !context.succeeded, let err = context.errorSummary, !err.isEmpty {
            body += "\n\n> **失败原因**：\(err)"
        }
        let linkSuffix: String
        if let link = context.downloadURL, !link.isEmpty {
            linkSuffix = "\n\n[点击下载 / 查看安装包](\(link))"
        } else {
            linkSuffix = ""
        }

        // 企业微信 markdown.content 严格限制 <= 4096 UTF-8 字节；超限时安全按字节截断正文并保留底部下载链接
        let maxTotalBytes = 3950
        let suffixBytes = linkSuffix.utf8.count
        let budget = max(256, maxTotalBytes - suffixBytes)
        let safeBody = truncateUTF8(body, maxBytes: budget)
        let content = safeBody + linkSuffix

        let mdPayload: [String: Any] = [
            "msgtype": "markdown",
            "markdown": [
                "content": content
            ]
        ]

        // 企业微信官方规范：markdown 消息不支持 @all 强提醒，仅 text 消息的 mentioned_list: ["@all"] 生效
        let pingPayload: [String: Any]? = bot.mentionAll ? [
            "msgtype": "text",
            "text": [
                "content": "📢 \(context.appName) v\(context.version) (\(context.buildNumber)) 已完成打包分发，请查看上方安装卡片。",
                "mentioned_list": ["@all"]
            ]
        ] : nil

        return (mdPayload, pingPayload)
    }

    private static func sendWeCom(bot: BotConfig, webhook: String, context: BotMessageContext) async throws -> BotNotificationOutcome {
        guard let url = URL(string: webhook) else {
            return BotNotificationOutcome(botName: bot.name, platform: .weCom, succeeded: false, message: "无效的企业微信 Webhook")
        }

        let (mdPayload, pingPayload) = buildWeComPayloads(bot: bot, context: context)
        let (status, data) = try await postJSON(mdPayload, to: url)
        if (200...299).contains(status),
           let resp = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let errcode = resp["errcode"] as? Int {
            if errcode == 0 {
                if let pingPayload {
                    _ = try? await postJSON(pingPayload, to: url)
                }
                return BotNotificationOutcome(botName: bot.name, platform: .weCom, succeeded: true, message: "企业微信消息发送成功")
            }
            let errmsg = resp["errmsg"] as? String ?? "errcode=\(errcode)"
            if errcode == 93000 || errmsg.lowercased().contains("invalid webhook") {
                return BotNotificationOutcome(botName: bot.name, platform: .weCom, succeeded: false, message: "企业微信 Webhook key 无效或机器人已被移除，请核对地址")
            }
            if errcode == 45009 {
                return BotNotificationOutcome(botName: bot.name, platform: .weCom, succeeded: false, message: "企业微信触发频率限制（每分钟最多 20 条），请稍后重试")
            }
            return BotNotificationOutcome(botName: bot.name, platform: .weCom, succeeded: false, message: "企业微信返回错误：\(errmsg) (errcode=\(errcode))")
        }
        return BotNotificationOutcome(botName: bot.name, platform: .weCom, succeeded: false, message: formatHTTPError(platform: "企业微信", status: status, data: data))
    }

    // MARK: - Slack Incoming Webhook

    static func buildSlackPayload(bot: BotConfig, context: BotMessageContext) -> [String: Any] {
        let title = context.render(bot.customTitleTemplate)
        let renderedBody = context.render(bot.customBodyTemplate)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "**", with: "*")
        var text = "*\(title)*\n\(renderedBody)"
        if !context.succeeded, let err = context.errorSummary, !err.isEmpty {
            text += "\n\n*失败原因*：\(err)"
        }
        if let link = context.downloadURL, !link.isEmpty {
            text += "\n\n<\(link)|立即下载 / 查看安装包>"
        }
        if bot.mentionAll {
            text = "<!channel>\n" + text
        }
        return ["text": text]
    }

    private static func sendSlack(bot: BotConfig, webhook: String, context: BotMessageContext) async throws -> BotNotificationOutcome {
        guard let url = URL(string: webhook) else {
            return BotNotificationOutcome(botName: bot.name, platform: .slack, succeeded: false, message: "无效的 Slack Webhook")
        }

        let payload = buildSlackPayload(bot: bot, context: context)
        let (status, data) = try await postJSON(payload, to: url)
        let ok = (200...299).contains(status)
        return BotNotificationOutcome(
            botName: bot.name,
            platform: .slack,
            succeeded: ok,
            message: ok ? "Slack 消息发送成功" : formatHTTPError(platform: "Slack", status: status, data: data)
        )
    }

    // MARK: - Generic JSON Webhook

    static func buildGenericWebhookPayload(bot: BotConfig, context: BotMessageContext) -> [String: Any] {
        [
            "title": context.render(bot.customTitleTemplate),
            "body": context.render(bot.customBodyTemplate).replacingOccurrences(of: "\r\n", with: "\n"),
            "appName": context.appName,
            "bundleId": context.bundleID,
            "version": context.version,
            "buildNumber": context.buildNumber,
            "branch": context.branch,
            "packType": context.packType,
            "configuration": context.configuration,
            "ipaSize": context.ipaSize,
            "duration": context.duration,
            "changelog": context.changelog,
            "downloadUrl": context.downloadURL ?? "",
            "succeeded": context.succeeded,
            "errorSummary": context.errorSummary ?? "",
            "mentionAll": bot.mentionAll,
            "timestamp": ISO8601DateFormatter().string(from: Date())
        ]
    }

    private static func sendGenericWebhook(bot: BotConfig, webhook: String, context: BotMessageContext) async throws -> BotNotificationOutcome {
        guard let url = URL(string: webhook) else {
            return BotNotificationOutcome(botName: bot.name, platform: .customWebhook, succeeded: false, message: "无效的 Webhook URL")
        }

        let payload = buildGenericWebhookPayload(bot: bot, context: context)
        let (status, data) = try await postJSON(payload, to: url)
        let ok = (200...299).contains(status)
        return BotNotificationOutcome(
            botName: bot.name,
            platform: .customWebhook,
            succeeded: ok,
            message: ok ? "Webhook 推送成功 (HTTP \(status))" : formatHTTPError(platform: "Webhook", status: status, data: data)
        )
    }

    static func truncateUTF8(_ string: String, maxBytes: Int) -> String {
        guard string.utf8.count > maxBytes else { return string }
        let ellipsis = "\n...(内容过长已截断)"
        let limit = max(0, maxBytes - ellipsis.utf8.count)
        var result = ""
        var used = 0
        for ch in string {
            let bytes = String(ch).utf8.count
            if used + bytes > limit { break }
            result.append(ch)
            used += bytes
        }
        return result + ellipsis
    }

    private static func formatHTTPError(platform: String, status: Int, data: Data) -> String {
        let body = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !body.isEmpty {
            let snippet = String(body.prefix(120))
            return "\(platform)返回 HTTP \(status)：\(snippet)"
        }
        return "\(platform)返回 HTTP \(status)"
    }

    private static func postJSON(_ body: [String: Any], to url: URL) async throws -> (Int, Data) {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 30
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await BusinessNetwork.session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        return (status, data)
    }
}
