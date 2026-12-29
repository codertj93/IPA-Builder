import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import AppKit

/// 原生 SMTP / SMTPS 邮件通知服务（基于 macOS 内置 /usr/bin/curl + RFC 5322 MIME，零三方依赖）：
/// - 与群机器人同级：不附带过大且 iOS 无法直接安装的 .ipa 附件，而是发送含在线安装链接、内嵌二维码与更新说明的精美 HTML 邮件；
/// - 密码通过临时 0600 配置文件传入 curl，绝不暴露在命令行进程参数中；
/// - 内置 QQ / 163 / 腾讯企业邮 / 阿里企业邮 / 飞书邮箱 / Gmail / Outlook 等主流 SMTP 报错中文诊断。
nonisolated enum EmailNotifierService {
    static func send(config: EmailNotificationConfig, context: BotMessageContext, copyOnly: Bool = false) async -> EmailNotificationOutcome {
        var config = config
        if let warning = config.configurationWarning {
            return EmailNotificationOutcome(
                configName: config.name,
                recipientCount: config.parsedRecipients.count,
                succeeded: false,
                message: warning
            )
        }

        let recipientCount = config.parsedRecipients.count
        if copyOnly {
            guard recipientCount == 1, config.parsedCCRecipients.isEmpty else {
                return EmailNotificationOutcome(configName: config.name, recipientCount: 0, succeeded: false, message: "请逐个确认抄送地址")
            }
            config.ccRecipients = config.recipients
            config.recipients = ""
        }
        let toList = config.parsedRecipients
        let ccList = config.parsedCCRecipients
        let allEnvelopeRecipients = Array(Set(toList + ccList))
        let smtpURL = buildSMTPURL(for: config)

        let qrPNG: Data? = {
            guard config.embedQRCode, let link = context.downloadURL, !link.isEmpty else { return nil }
            return generateQRCodePNG(for: link)
        }()

        let mimeData = buildMIMEMessage(config: config, context: context, qrPNGData: qrPNG)
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("ipabuilder-smtp-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: tempDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch {
            return EmailNotificationOutcome(
                configName: config.name,
                recipientCount: recipientCount,
                succeeded: false,
                message: "无法创建临时邮件目录：\(error.localizedDescription)"
            )
        }
        defer { try? fm.removeItem(at: tempDir) }

        let emlURL = tempDir.appendingPathComponent("message.eml")
        do {
            try writeExclusivePrivateFile(mimeData, to: emlURL)
        } catch {
            return EmailNotificationOutcome(
                configName: config.name,
                recipientCount: recipientCount,
                succeeded: false,
                message: "生成临时邮件数据失败：\(error.localizedDescription)"
            )
        }

        // SMTP 凭据通过匿名管道经 stdin 传入 curl (--config -)，绝不以明文临时文件落盘
        let escapedUser = escapeCurlConfigValue("\(config.effectiveUsername):\(config.smtpPassword)")
        let cfgStdinData = Data("user = \"\(escapedUser)\"\n".utf8)

        let sender = config.senderAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        var args: [String] = [
            "--disable", "--silent",
            "--show-error",
            "--connect-timeout", "12",
            "--max-time", "25",
            "--config", "-",
            "--url", smtpURL,
            "--mail-from", sender
        ]
        if config.securityMode == .startTLS {
            args.append("--ssl-reqd")
        }
        for rcpt in allEnvelopeRecipients {
            args.append(contentsOf: ["--mail-rcpt", rcpt])
        }
        args.append(contentsOf: ["--upload-file", emlURL.path])

        let res = await ShellRunner.run(executable: "/usr/bin/curl", arguments: args, stdinData: cfgStdinData)
        if res.succeeded {
            let ccNote = ccList.isEmpty ? "" : "（抄送 \(ccList.count) 人）"
            return EmailNotificationOutcome(
                configName: config.name,
                recipientCount: recipientCount,
                succeeded: true,
                message: "邮件已发送至 \(toList.count) 位收件人\(ccNote)"
            )
        } else {
            return EmailNotificationOutcome(
                configName: config.name,
                recipientCount: recipientCount,
                succeeded: false,
                message: friendlySMTPError(rawOutput: res.combinedOutput, exitCode: res.exitCode)
            )
        }
    }

    /// 独占创建 0600 私有临时文件（拒符号链接），确保仅当前用户可读。
    private static func writeExclusivePrivateFile(_ data: Data, to url: URL) throws {
        let fd = Darwin.open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw RepositoryIssue("无法独占创建临时文件：\(String(cString: strerror(errno)))")
        }
        defer { Darwin.close(fd) }
        guard Darwin.fchmod(fd, 0o600) == 0 else {
            throw RepositoryIssue("无法限制临时文件权限")
        }
        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var written = 0
            while written < data.count {
                let n = Darwin.write(fd, base.advanced(by: written), data.count - written)
                if n > 0 {
                    written += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    throw RepositoryIssue("写入临时文件失败：\(String(cString: strerror(errno)))")
                }
            }
        }
    }

    static func sendTestEmail(config: EmailNotificationConfig) async -> EmailNotificationOutcome {
        await send(config: config, context: .sample())
    }

    // MARK: - Pure Builders (Unit-Testable)

    static func buildSMTPURL(for config: EmailNotificationConfig) -> String {
        let host = config.smtpHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let scheme = (config.securityMode == .sslTLS) ? "smtps" : "smtp"
        return "\(scheme)://\(host):\(config.smtpPort)"
    }

    static func buildMIMEMessage(
        config: EmailNotificationConfig,
        context: BotMessageContext,
        qrPNGData: Data?
    ) -> Data {
        let senderAddr = config.senderAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = config.senderDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let fromHeader = displayName.isEmpty
            ? "<\(senderAddr)>"
            : "\(encodeMIMEHeaderUTF8(displayName)) <\(senderAddr)>"

        let toHeader = config.parsedRecipients.isEmpty ? "undisclosed-recipients:;" : config.parsedRecipients.joined(separator: ", ")
        let ccList = config.parsedCCRecipients
        let subject = context.render(config.customSubjectTemplate)
        let domain = senderAddr.split(separator: "@").last.map(String.init) ?? "ipabuilder.local"

        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        let rfcDate = dateFormatter.string(from: Date())

        var headers: [String] = [
            "From: \(fromHeader)",
            "To: \(toHeader)"
        ]
        if !ccList.isEmpty {
            headers.append("Cc: \(ccList.joined(separator: ", "))")
        }
        headers.append("Subject: \(encodeMIMEHeaderUTF8(subject))")
        headers.append("Date: \(rfcDate)")
        headers.append("Message-ID: <\(UUID().uuidString)@\(domain)>")
        headers.append("MIME-Version: 1.0")

        let hasQR = (qrPNGData != nil && !(qrPNGData?.isEmpty ?? true))
        let html = buildHTMLBody(config: config, context: context, hasInlineQR: hasQR)
        let htmlBase64 = wrapBase64Lines(Data(html.utf8).base64EncodedString())

        if let qrPNGData, !qrPNGData.isEmpty {
            let boundary = "----=_IPABuilder_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
            headers.append("Content-Type: multipart/related; boundary=\"\(boundary)\"")

            let qrBase64 = wrapBase64Lines(qrPNGData.base64EncodedString())
            var parts: [String] = []
            parts.append(headers.joined(separator: "\r\n"))
            parts.append("")
            parts.append("--\(boundary)")
            parts.append("Content-Type: text/html; charset=UTF-8")
            parts.append("Content-Transfer-Encoding: base64")
            parts.append("")
            parts.append(htmlBase64)
            parts.append("--\(boundary)")
            parts.append("Content-Type: image/png; name=\"install-qr.png\"")
            parts.append("Content-Transfer-Encoding: base64")
            parts.append("Content-ID: <install-qr@ipabuilder>")
            parts.append("Content-Disposition: inline; filename=\"install-qr.png\"")
            parts.append("")
            parts.append(qrBase64)
            parts.append("--\(boundary)--")
            parts.append("")
            return Data(parts.joined(separator: "\r\n").utf8)
        } else {
            headers.append("Content-Type: text/html; charset=UTF-8")
            headers.append("Content-Transfer-Encoding: base64")
            let full = headers.joined(separator: "\r\n") + "\r\n\r\n" + htmlBase64 + "\r\n"
            return Data(full.utf8)
        }
    }

    static func buildHTMLBody(
        config: EmailNotificationConfig,
        context: BotMessageContext,
        hasInlineQR: Bool
    ) -> String {
        let title = escapeHTML(context.render(config.customSubjectTemplate))
        let rawBody = context.render(config.customBodyTemplate)
            .replacingOccurrences(of: "\r\n", with: "\n")
        let bodyHTML = escapeHTML(rawBody).replacingOccurrences(of: "\n", with: "<br/>")

        let downloadSection: String
        if let link = context.downloadURL, !link.isEmpty {
            let safeLink = escapeHTML(link)
            let qrBlock = hasInlineQR
                ? """
                  <div style="margin-top:16px;text-align:center;">
                    <img src="cid:install-qr@ipabuilder" alt="扫码安装二维码" width="156" height="156" style="border:1px solid #e5e7eb;border-radius:10px;padding:6px;background:#ffffff;"/>
                    <div style="font-size:12px;color:#6b7280;margin-top:6px;">使用 iPhone 相机扫码即可直接安装</div>
                  </div>
                  """
                : ""
            downloadSection = """
            <div style="margin-top:20px;padding-top:18px;border-top:1px solid #e5e7eb;">
              <a href="\(safeLink)" style="display:inline-block;background:#0a84ff;color:#ffffff;text-decoration:none;font-weight:600;font-size:14px;padding:10px 22px;border-radius:8px;">立即下载 / 安装测试包</a>
              <div style="margin-top:10px;font-size:12px;color:#6b7280;word-break:break-all;">下载链接：<a href="\(safeLink)" style="color:#0a84ff;">\(safeLink)</a></div>
              \(qrBlock)
            </div>
            """
        } else {
            downloadSection = """
            <div style="margin-top:20px;padding:12px 14px;background:#f3f4f6;border-radius:8px;font-size:13px;color:#374151;">
              该版本已提交至 App Store Connect / TestFlight，请使用 iPhone 打开 TestFlight App 查收最新测试版本。
            </div>
            """
        }

        let accentColor = context.succeeded ? "#0a84ff" : "#dc2626"
        return """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head><meta charset="UTF-8"><meta name="viewport" content="width=device-width,initial-scale=1.0"></head>
        <body style="margin:0;padding:24px;background:#f5f6f8;font-family:-apple-system,BlinkMacSystemFont,'PingFang SC','Helvetica Neue',Arial,sans-serif;color:#111827;">
          <div style="max-width:600px;margin:0 auto;background:#ffffff;border-radius:12px;overflow:hidden;border:1px solid #e5e7eb;">
            <div style="background:\(accentColor);padding:18px 22px;color:#ffffff;">
              <div style="font-size:17px;font-weight:700;line-height:1.4;">\(title)</div>
              <div style="font-size:12px;opacity:0.9;margin-top:4px;">\(escapeHTML(context.appName)) · v\(escapeHTML(context.version)) (Build \(escapeHTML(context.buildNumber))) · \(escapeHTML(context.packType))</div>
            </div>
            <div style="padding:20px 22px;font-size:14px;line-height:1.75;color:#1f2937;">
              <div>\(bodyHTML)</div>
              \(downloadSection)
            </div>
            <div style="padding:12px 22px;background:#f9fafb;border-top:1px solid #f3f4f6;font-size:11.5px;color:#9ca3af;">
              由 IPA Builder 自动构建并发送 · 请勿直接回复此通知邮件
            </div>
          </div>
        </body>
        </html>
        """
    }

    static func friendlySMTPError(rawOutput: String, exitCode: Int32) -> String {
        let lower = rawOutput.lowercased()
        if exitCode == 67 || lower.contains("535") || lower.contains("authentication") || lower.contains("login denied") || lower.contains("auth") {
            return "SMTP 认证失败：请检查发件人账号与授权码（QQ / 163 / Gmail 等需填写「SMTP 授权码 / 应用专用密码」，而非网页登录密码）"
        }
        if lower.contains("550") || lower.contains("553") || lower.contains("rcpt") || lower.contains("mail from") {
            return "邮件被服务器拒收：请确认发件人邮箱与 SMTP 登录账号一致，且所有收件人地址有效"
        }
        if exitCode == 6 || lower.contains("could not resolve host") {
            return "无法解析 SMTP 服务器域名，请检查服务器地址与网络连接"
        }
        if exitCode == 7 || exitCode == 28 || lower.contains("failed to connect") || lower.contains("timed out") {
            return "连接 SMTP 服务器超时或被拒绝，请检查主机地址、端口（465/587）及网络防火墙"
        }
        if exitCode == 35 || exitCode == 60 || lower.contains("ssl") || lower.contains("tls") || lower.contains("handshake") {
            return "SSL/TLS 握手失败：端口 465 请选择「SSL / TLS」，端口 587 请选择「STARTTLS」"
        }
        let cleaned = rawOutput
            .split(separator: "\n")
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .suffix(2)
            .joined(separator: " | ")
        return cleaned.isEmpty ? "SMTP 发送失败 (exit=\(exitCode))" : "SMTP 发送失败：\(cleaned)"
    }

    static func generateQRCodePNG(for content: String) -> Data? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(content.utf8)
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else { return nil }
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: 7, y: 7))
        let ciContext = CIContext()
        guard let cgImage = ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        return rep.representation(using: .png, properties: [:])
    }

    // MARK: - Helpers

    private static func encodeMIMEHeaderUTF8(_ value: String) -> String {
        let base64 = Data(value.utf8).base64EncodedString()
        return "=?UTF-8?B?\(base64)?="
    }

    private static func wrapBase64Lines(_ base64: String, width: Int = 76) -> String {
        guard base64.count > width else { return base64 }
        var lines: [String] = []
        var idx = base64.startIndex
        while idx < base64.endIndex {
            let next = base64.index(idx, offsetBy: width, limitedBy: base64.endIndex) ?? base64.endIndex
            lines.append(String(base64[idx..<next]))
            idx = next
        }
        return lines.joined(separator: "\r\n")
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func escapeCurlConfigValue(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
    }
}
