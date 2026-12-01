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
            .replacingOccurrences(of: "{downloadUrl}", with: downloadURL ?? "仅本地归档导出")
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

    // MARK: - 飞书群机器人 (Interactive Card + Optional HMAC-SHA256 Sign)

    private static func sendFeishu(bot: BotConfig, webhook: String, context: BotMessageContext) async throws -> BotNotificationOutcome {
        guard let url = URL(string: webhook) else {
            return BotNotificationOutcome(botName: bot.name, platform: .feishu, succeeded: false, message: "无效的飞书 Webhook")
        }

        let title = context.render(bot.customTitleTemplate)
        var bodyMd = context.render(bot.customBodyTemplate)
        if bot.mentionAll {
            bodyMd += "\n\n<at id=all></at>"
        }
        if !context.succeeded, let err = context.errorSummary, !err.isEmpty {
            bodyMd += "\n\n**失败原因**：\(err)"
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
            let timestamp = String(Int(Date().timeIntervalSince1970))
            let stringToSign = "\(timestamp)\n\(secret)"
            let key = SymmetricKey(data: Data(stringToSign.utf8))
            let mac = HMAC<SHA256>.authenticationCode(for: Data(), using: key)
            payload["timestamp"] = timestamp
            payload["sign"] = Data(mac).base64EncodedString()
        }

        let (status, data) = try await postJSON(payload, to: url)
        if (200...299).contains(status),
           let resp = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let code = (resp["code"] as? Int) ?? (resp["StatusCode"] as? Int) ?? 0
            if code == 0 {
                return BotNotificationOutcome(botName: bot.name, platform: .feishu, succeeded: true, message: "飞书消息发送成功")
            }
            let msg = (resp["msg"] as? String) ?? (resp["StatusMessage"] as? String) ?? "code=\(code)"
            return BotNotificationOutcome(botName: bot.name, platform: .feishu, succeeded: false, message: "飞书返回错误：\(msg)")
        }
        return BotNotificationOutcome(botName: bot.name, platform: .feishu, succeeded: false, message: "HTTP \(status)")
    }

    // MARK: - 钉钉群机器人 (ActionCard / Markdown + Optional HMAC-SHA256 Sign)

    private static func sendDingTalk(bot: BotConfig, webhook: String, context: BotMessageContext) async throws -> BotNotificationOutcome {
        var finalURLString = webhook
        let secret = bot.signingSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        if !secret.isEmpty {
            let timestampMs = String(Int64(Date().timeIntervalSince1970 * 1000))
            let stringToSign = "\(timestampMs)\n\(secret)"
            let key = SymmetricKey(data: Data(secret.utf8))
            let mac = HMAC<SHA256>.authenticationCode(for: Data(stringToSign.utf8), using: key)
            let base64 = Data(mac).base64EncodedString()
            var allowed = CharacterSet.urlQueryAllowed
            allowed.remove(charactersIn: "+/=")
            let encodedSign = base64.addingPercentEncoding(withAllowedCharacters: allowed) ?? base64
            let separator = finalURLString.contains("?") ? "&" : "?"
            finalURLString += "\(separator)timestamp=\(timestampMs)&sign=\(encodedSign)"
        }

        guard let url = URL(string: finalURLString) else {
            return BotNotificationOutcome(botName: bot.name, platform: .dingTalk, succeeded: false, message: "钉钉 Webhook URL 拼接失败")
        }

        let title = context.render(bot.customTitleTemplate)
        var text = "### \(title)\n\n" + context.render(bot.customBodyTemplate)
        if !context.succeeded, let err = context.errorSummary, !err.isEmpty {
            text += "\n\n**失败原因**：\(err)"
        }

        let mobiles = bot.mentionMobiles
            .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "，" })
            .map(String.init)
            .filter { !$0.isEmpty }

        let payload: [String: Any]
        if let link = context.downloadURL, !link.isEmpty, !bot.mentionAll && mobiles.isEmpty {
            payload = [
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
            payload = [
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

        let (status, data) = try await postJSON(payload, to: url)
        if (200...299).contains(status),
           let resp = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let errcode = resp["errcode"] as? Int ?? -1
            if errcode == 0 {
                return BotNotificationOutcome(botName: bot.name, platform: .dingTalk, succeeded: true, message: "钉钉消息发送成功")
            }
            let errmsg = resp["errmsg"] as? String ?? "errcode=\(errcode)"
            return BotNotificationOutcome(botName: bot.name, platform: .dingTalk, succeeded: false, message: "钉钉返回错误：\(errmsg)")
        }
        return BotNotificationOutcome(botName: bot.name, platform: .dingTalk, succeeded: false, message: "HTTP \(status)")
    }

    // MARK: - 企业微信群机器人 (WeCom Markdown)

    private static func sendWeCom(bot: BotConfig, webhook: String, context: BotMessageContext) async throws -> BotNotificationOutcome {
        guard let url = URL(string: webhook) else {
            return BotNotificationOutcome(botName: bot.name, platform: .weCom, succeeded: false, message: "无效的企业微信 Webhook")
        }

        let title = context.render(bot.customTitleTemplate)
        var content = "## \(title)\n" + context.render(bot.customBodyTemplate)
        if let link = context.downloadURL, !link.isEmpty {
            content += "\n\n[点击下载 / 查看安装包](\(link))"
        }

        let payload: [String: Any] = [
            "msgtype": "markdown",
            "markdown": [
                "content": content
            ]
        ]

        let (status, data) = try await postJSON(payload, to: url)
        if (200...299).contains(status),
           let resp = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let errcode = resp["errcode"] as? Int ?? -1
            if errcode == 0 {
                return BotNotificationOutcome(botName: bot.name, platform: .weCom, succeeded: true, message: "企业微信消息发送成功")
            }
            let errmsg = resp["errmsg"] as? String ?? "errcode=\(errcode)"
            return BotNotificationOutcome(botName: bot.name, platform: .weCom, succeeded: false, message: "企业微信返回错误：\(errmsg)")
        }
        return BotNotificationOutcome(botName: bot.name, platform: .weCom, succeeded: false, message: "HTTP \(status)")
    }

    // MARK: - Slack Incoming Webhook

    private static func sendSlack(bot: BotConfig, webhook: String, context: BotMessageContext) async throws -> BotNotificationOutcome {
        guard let url = URL(string: webhook) else {
            return BotNotificationOutcome(botName: bot.name, platform: .slack, succeeded: false, message: "无效的 Slack Webhook")
        }

        let title = context.render(bot.customTitleTemplate)
        var text = "*\(title)*\n" + context.render(bot.customBodyTemplate).replacingOccurrences(of: "**", with: "*")
        if let link = context.downloadURL, !link.isEmpty {
            text += "\n<\(link)|Download / Open Build>"
        }

        let payload: [String: Any] = ["text": text]
        let (status, _) = try await postJSON(payload, to: url)
        let ok = (200...299).contains(status)
        return BotNotificationOutcome(
            botName: bot.name,
            platform: .slack,
            succeeded: ok,
            message: ok ? "Slack 消息发送成功" : "Slack 返回 HTTP \(status)"
        )
    }

    // MARK: - Generic JSON Webhook

    private static func sendGenericWebhook(bot: BotConfig, webhook: String, context: BotMessageContext) async throws -> BotNotificationOutcome {
        guard let url = URL(string: webhook) else {
            return BotNotificationOutcome(botName: bot.name, platform: .customWebhook, succeeded: false, message: "无效的 Webhook URL")
        }

        let payload: [String: Any] = [
            "title": context.render(bot.customTitleTemplate),
            "body": context.render(bot.customBodyTemplate),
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
            "succeeded": context.succeeded
        ]

        let (status, _) = try await postJSON(payload, to: url)
        let ok = (200...299).contains(status)
        return BotNotificationOutcome(
            botName: bot.name,
            platform: .customWebhook,
            succeeded: ok,
            message: ok ? "Webhook 推送成功 (HTTP \(status))" : "Webhook 推送失败 (HTTP \(status))"
        )
    }

    private static func postJSON(_ body: [String: Any], to url: URL) async throws -> (Int, Data) {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 30
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        return (status, data)
    }
}
