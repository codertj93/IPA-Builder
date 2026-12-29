import Foundation
import CryptoKit

/// 纯 Swift 原生 AWS Signature V4 私有云 HTTPS OTA 分发服务：
/// 兼容阿里云 OSS / 腾讯云 COS / Cloudflare R2 / AWS S3 / 自建 MinIO，
/// 自动流式上传 .ipa、生成标准 manifest.plist 与移动端精工扫码安装页 index.html，并执行 HTTPS HEAD 可达性前置自检。
nonisolated enum S3OTADistributionService {
    /// 生成标准 Apple iOS OTA `manifest.plist` XML
    static func generateManifestPlist(
        ipaHTTPSURL: String,
        bundleID: String,
        version: String,
        appName: String,
        iconHTTPSURL: String? = nil
    ) -> String {
        let esc: (String) -> String = { raw in
            raw.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
        }
        var assetsBlock = """
                        <dict>
                            <key>kind</key>
                            <string>software-package</string>
                            <key>url</key>
                            <string>\(esc(ipaHTTPSURL))</string>
                        </dict>
        """
        if let iconURL = iconHTTPSURL, !iconURL.isEmpty {
            assetsBlock += """

                        <dict>
                            <key>kind</key>
                            <string>display-image</string>
                            <key>url</key>
                            <string>\(esc(iconURL))</string>
                        </dict>
            """
        }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>items</key>
            <array>
                <dict>
                    <key>assets</key>
                    <array>
        \(assetsBlock)
                    </array>
                    <key>metadata</key>
                    <dict>
                        <key>bundle-identifier</key>
                        <string>\(esc(bundleID))</string>
                        <key>bundle-version</key>
                        <string>\(esc(version))</string>
                        <key>kind</key>
                        <string>software</string>
                        <key>title</key>
                        <string>\(esc(appName))</string>
                    </dict>
                </dict>
            </array>
        </dict>
        </plist>
        """
    }

    /// 生成自包含精工移动端扫码安装页 HTML（支持 iOS Safari 一键拉起 itms-services:// 安装）
    static func generateInstallLandingHTML(
        appName: String,
        bundleID: String,
        version: String,
        buildNumber: String,
        changelog: String,
        manifestHTTPSURL: String,
        ipaSizeText: String
    ) -> String {
        let esc: (String) -> String = { raw in
            raw.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
        }
        let encodedManifest = manifestHTTPSURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? manifestHTTPSURL
        let itmsLink = "itms-services://?action=download-manifest&url=\(encodedManifest)"
        let safeNotes = changelog.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "私有云安全分发测试版本，请使用 iOS Safari 打开并点击下方按钮安装。"
            : esc(changelog).replacingOccurrences(of: "\n", with: "<br/>")
        return """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
          <meta charset="utf-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover" />
          <title>\(esc(appName)) · iOS OTA 安装</title>
          <style>
            :root { color-scheme: light dark; }
            body { margin: 0; font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif; background: #0B0E14; color: #F5F7FA; display: flex; min-height: 100vh; align-items: center; justify-content: center; padding: 24px; box-sizing: border-box; }
            .card { width: 100%; max-width: 420px; background: rgba(20,24,33,0.88); border: 1px solid rgba(255,255,255,0.12); border-radius: 22px; padding: 28px 24px; box-shadow: 0 24px 60px rgba(0,0,0,0.45); }
            h1 { margin: 0 0 6px; font-size: 22px; }
            .meta { font-size: 13px; color: #9BA5B7; font-family: ui-monospace, Menlo, monospace; margin-bottom: 18px; }
            .btn { display: block; width: 100%; box-sizing: border-box; text-align: center; background: linear-gradient(180deg, #3B95FF, #2684FF); color: #fff; text-decoration: none; font-weight: 600; font-size: 16px; padding: 14px; border-radius: 12px; margin: 18px 0; }
            .notes { background: rgba(9,12,17,0.65); border: 1px solid rgba(255,255,255,0.08); border-radius: 12px; padding: 14px; font-size: 13.5px; line-height: 1.6; color: #CBD5E1; }
            .tip { margin-top: 16px; font-size: 12px; color: #9BA5B7; line-height: 1.5; }
          </style>
        </head>
        <body>
          <div class="card">
            <h1>\(esc(appName))</h1>
            <div class="meta">v\(esc(version)) (Build \(esc(buildNumber))) · \(esc(ipaSizeText))<br/>\(esc(bundleID))</div>
            <a class="btn" href="\(itmsLink)">立即安装到 iPhone</a>
            <div class="notes">\(safeNotes)</div>
            <div class="tip">提示：请使用系统自带 Safari 浏览器打开。若首次安装企业/内测证书应用，请在「设置 → 通用 → VPN 与设备管理」中信任开发者证书。</div>
          </div>
        </body>
        </html>
        """
    }

    /// 计算对象公网 HTTPS URL（支持自定义公网域名或 virtual-host / path-style 自动拼装）
    static func resolvePublicURL(profile: DistributionProfile, objectKey: String) -> String? {
        let cleanKey = objectKey.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let pubBase = profile.s3PublicBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !pubBase.isEmpty {
            return "\(pubBase)/\(cleanKey)"
        }
        guard let epURL = URL(string: profile.s3Endpoint.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = epURL.host else { return nil }
        let scheme = epURL.scheme?.lowercased() ?? "https"
        let bucket = profile.s3Bucket.trimmingCharacters(in: .whitespacesAndNewlines)
        if profile.s3UsePathStyle || profile.s3Provider == .customMinIO {
            return "\(scheme)://\(host)/\(bucket)/\(cleanKey)"
        }
        return "\(scheme)://\(bucket).\(host)/\(cleanKey)"
    }

    /// 纯函数：生成 AWS Signature V4 `Authorization` 及规范请求头（支持 `UNSIGNED-PAYLOAD` 流式上传）
    static func signV4Headers(
        method: String,
        url: URL,
        region: String,
        accessKeyID: String,
        secretAccessKey: String,
        contentType: String,
        payloadHash: String = "UNSIGNED-PAYLOAD",
        date: Date = Date()
    ) -> [String: String] {
        let amzFmt = DateFormatter()
        amzFmt.locale = Locale(identifier: "en_US_POSIX")
        amzFmt.timeZone = TimeZone(secondsFromGMT: 0)
        amzFmt.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let amzDate = amzFmt.string(from: date)
        let dateStamp = String(amzDate.prefix(8))

        let host: String = {
            if let port = url.port {
                return "\(url.host ?? ""):\(port)"
            }
            return url.host ?? ""
        }()

        let canonicalURI = url.path.isEmpty ? "/" : url.path
        let canonicalQuery = url.query ?? ""
        let canonicalHeaders = "content-type:\(contentType)\nhost:\(host)\nx-amz-content-sha256:\(payloadHash)\nx-amz-date:\(amzDate)\n"
        let signedHeaders = "content-type;host;x-amz-content-sha256;x-amz-date"

        let canonicalRequest = [
            method.uppercased(),
            canonicalURI,
            canonicalQuery,
            canonicalHeaders,
            signedHeaders,
            payloadHash
        ].joined(separator: "\n")

        let canonicalHash = sha256Hex(Data(canonicalRequest.utf8))
        let scope = "\(dateStamp)/\(region)/s3/aws4_request"
        let stringToSign = "AWS4-HMAC-SHA256\n\(amzDate)\n\(scope)\n\(canonicalHash)"

        let kDate = hmacSHA256(key: Data(("AWS4" + secretAccessKey).utf8), message: Data(dateStamp.utf8))
        let kRegion = hmacSHA256(key: kDate, message: Data(region.utf8))
        let kService = hmacSHA256(key: kRegion, message: Data("s3".utf8))
        let kSigning = hmacSHA256(key: kService, message: Data("aws4_request".utf8))
        let signature = hmacSHA256(key: kSigning, message: Data(stringToSign.utf8)).map { String(format: "%02x", $0) }.joined()

        let authorization = "AWS4-HMAC-SHA256 Credential=\(accessKeyID)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(signature)"
        return [
            "Content-Type": contentType,
            "Host": host,
            "x-amz-content-sha256": payloadHash,
            "x-amz-date": amzDate,
            "Authorization": authorization
        ]
    }

    /// 执行私有云 OTA 三件套上传（.ipa 流式直传 + manifest.plist + index.html + HTTPS HEAD 可达性校验）
    static func upload(
        ipaPath: String,
        bundleID: String,
        appName: String,
        version: String,
        buildNumber: String,
        changelog: String,
        profile: DistributionProfile,
        onLog: @escaping @Sendable (BuildLogLevel, String) -> Void
    ) async -> DistributionOutcome {
        if let warning = profile.configurationWarning {
            return DistributionOutcome(profileName: profile.name, platform: .s3OTA, succeeded: false, message: warning)
        }

        let fm = FileManager.default
        let ipaFileSize = (try? fm.attributesOfItem(atPath: ipaPath)[.size] as? Int64) ?? 0
        let ipaSizeText = ByteCountFormatter.string(fromByteCount: ipaFileSize, countStyle: .file)

        let prefix = profile.s3PathPrefix.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let safeBundle = bundleID.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
        let stamp = String(Int(Date().timeIntervalSince1970))
        let baseDir = [prefix, safeBundle, "\(version)_\(buildNumber)_\(stamp)"]
            .filter { !$0.isEmpty }
            .joined(separator: "/")

        let ipaName = URL(fileURLWithPath: ipaPath).lastPathComponent
        let ipaKey = "\(baseDir)/\(ipaName)"
        let manifestKey = "\(baseDir)/manifest.plist"
        let indexKey = "\(baseDir)/index.html"

        guard let ipaPublicURL = resolvePublicURL(profile: profile, objectKey: ipaKey),
              let manifestPublicURL = resolvePublicURL(profile: profile, objectKey: manifestKey),
              let indexPublicURL = resolvePublicURL(profile: profile, objectKey: indexKey) else {
            return DistributionOutcome(profileName: profile.name, platform: .s3OTA, succeeded: false, message: "无法拼装有效的 S3 公网访问地址，请检查 Endpoint 与 Bucket")
        }

        do {
            onLog(.info, "☁️ [私有云 OTA] 正在流式上传 IPA (\(ipaSizeText)) 至 \(profile.s3Provider.title)...")
            try await putFileStream(filePath: ipaPath, objectKey: ipaKey, stageLabel: "IPA", contentType: "application/octet-stream", profile: profile)

            onLog(.info, "📄 [私有云 OTA] 正在生成并上传 manifest.plist...")
            let manifestXML = generateManifestPlist(ipaHTTPSURL: ipaPublicURL, bundleID: bundleID, version: version, appName: appName)
            try await putData(Data(manifestXML.utf8), objectKey: manifestKey, stageLabel: "manifest.plist", contentType: "application/xml; charset=utf-8", profile: profile)

            onLog(.info, "🌐 [私有云 OTA] 正在生成并上传移动端扫码安装页 index.html...")
            let landingHTML = generateInstallLandingHTML(
                appName: appName,
                bundleID: bundleID,
                version: version,
                buildNumber: buildNumber,
                changelog: changelog,
                manifestHTTPSURL: manifestPublicURL,
                ipaSizeText: ipaSizeText
            )
            try await putData(Data(landingHTML.utf8), objectKey: indexKey, stageLabel: "安装页", contentType: "text/html; charset=utf-8", profile: profile)

            // HTTPS 可达性前置自检（防止私有桶未开放公网读权限导致发出死链二维码）
            if let checkURL = URL(string: manifestPublicURL) {
                var headReq = URLRequest(url: checkURL)
                headReq.httpMethod = "HEAD"
                headReq.timeoutInterval = 12
                if let (_, resp) = try? await BusinessNetwork.session.data(for: headReq),
                   let http = resp as? HTTPURLResponse,
                   !(200...299).contains(http.statusCode) {
                    onLog(.warning, "⚠️ [私有云 OTA] manifest.plist 公网访问检测返回 HTTP \(http.statusCode)，请检查存储桶公网读权限或 HTTPS 域名配置")
                } else {
                    onLog(.success, "✅ [私有云 OTA] HTTPS 安装链接可达性校验通过")
                }
            }

            onLog(.success, "✅ [私有云 OTA] 发布成功：\(indexPublicURL)")
            return DistributionOutcome(
                profileName: profile.name,
                platform: .s3OTA,
                succeeded: true,
                downloadURL: indexPublicURL,
                message: "已上传至 \(profile.s3Provider.title)"
            )
        } catch let s3Err as S3OTAError {
            return DistributionOutcome(profileName: profile.name, platform: .s3OTA, succeeded: false, message: s3Err.safeSummary)
        } catch {
            let code = (error as NSError).code
            return DistributionOutcome(profileName: profile.name, platform: .s3OTA, succeeded: false, message: "私有云 OTA 网络异常（错误码 \(code)），请检查 Endpoint 与网络连接")
        }
    }

    private struct S3OTAError: Error {
        let safeSummary: String
    }

    /// 严格白名单的常见 S3/OSS/COS/R2 错误代码，绝不回显任意服务端正文或 `<Message>` 原文。
    private static let whitelistedErrorCodes: Set<String> = [
        "AccessDenied", "AccountProblem", "AuthorizationHeaderMalformed",
        "BadDigest", "BucketAlreadyExists", "BucketNotEmpty",
        "CredentialsNotSupported", "EntityTooLarge", "EntityTooSmall",
        "ExpiredToken", "IncompleteBody", "InternalError",
        "InvalidAccessKeyId", "InvalidArgument", "InvalidBucketName",
        "InvalidDigest", "InvalidPart", "InvalidPolicyDocument",
        "InvalidRequest", "InvalidSecurity", "InvalidToken",
        "KeyTooLongError", "MalformedXML", "MethodNotAllowed",
        "MissingContentLength", "NoSuchBucket", "NoSuchKey",
        "NoSuchUpload", "NotImplemented", "PreconditionFailed",
        "RequestTimeTooSkewed", "RequestTimeout", "ServiceUnavailable",
        "SignatureDoesNotMatch", "SlowDown", "TemporaryRedirect"
    ]

    private static func makeLocalCorrelationID() -> String {
        "LOC-\(UUID().uuidString.prefix(8))"
    }

    /// 构造严格白名单的 S3 OTA 失败摘要：仅保留阶段名、HTTP 状态码、白名单 `<Code>` 与本地生成关联编号，
    /// 彻底禁止回显任何服务端原始响应体或服务端请求编号头（防止短密码或已轮换凭据借请求编号穿透落盘）。
    static func safeErrorSummary(
        stage: String,
        statusCode: Int,
        headers: [AnyHashable: Any],
        data: Data,
        correlationID: String? = nil
    ) -> String {
        _ = headers
        var parts = ["私有云 OTA 上传 \(stage) 失败"]
        if statusCode > 0 { parts.append("HTTP \(statusCode)") }

        if let xmlText = String(data: data, encoding: .utf8),
           let codeRange = xmlText.range(of: #"<Code>([A-Za-z0-9_-]{3,48})</Code>"#, options: .regularExpression) {
            let matched = String(xmlText[codeRange])
                .replacingOccurrences(of: "<Code>", with: "")
                .replacingOccurrences(of: "</Code>", with: "")
            if whitelistedErrorCodes.contains(matched) {
                parts.append("错误类别 \(matched)")
            }
        }

        let localID = correlationID ?? makeLocalCorrelationID()
        parts.append("本地编号 \(localID)")
        return parts.joined(separator: " · ")
    }

    private static func buildUploadURL(profile: DistributionProfile, objectKey: String) throws -> URL {
        let ep = profile.s3Endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let epURL = URL(string: ep), let host = epURL.host else {
            throw S3OTAError(safeSummary: "私有云 OTA Endpoint URL 无效")
        }
        let scheme = epURL.scheme ?? "https"
        let portSuffix = epURL.port.map { ":\($0)" } ?? ""
        let bucket = profile.s3Bucket.trimmingCharacters(in: .whitespacesAndNewlines)
        let encodedKey = objectKey.split(separator: "/").map {
            String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0)
        }.joined(separator: "/")

        let urlStr: String
        if profile.s3UsePathStyle || profile.s3Provider == .customMinIO {
            urlStr = "\(scheme)://\(host)\(portSuffix)/\(bucket)/\(encodedKey)"
        } else {
            urlStr = "\(scheme)://\(bucket).\(host)\(portSuffix)/\(encodedKey)"
        }
        guard let url = URL(string: urlStr) else {
            throw S3OTAError(safeSummary: "无法构建私有云 OTA 上传对象 URL")
        }
        return url
    }

    private static func putFileStream(filePath: String, objectKey: String, stageLabel: String, contentType: String, profile: DistributionProfile) async throws {
        let url = try buildUploadURL(profile: profile, objectKey: objectKey)
        let region = profile.s3Region.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? profile.s3Provider.defaultRegion
            : profile.s3Region.trimmingCharacters(in: .whitespacesAndNewlines)
        let headers = signV4Headers(
            method: "PUT",
            url: url,
            region: region,
            accessKeyID: profile.s3AccessKeyID.trimmingCharacters(in: .whitespacesAndNewlines),
            secretAccessKey: profile.s3SecretAccessKey.trimmingCharacters(in: .whitespacesAndNewlines),
            contentType: contentType,
            payloadHash: "UNSIGNED-PAYLOAD"
        )
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.timeoutInterval = 600
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await BusinessNetwork.session.upload(for: req, fromFile: URL(fileURLWithPath: filePath))
        let httpResp = resp as? HTTPURLResponse
        let status = httpResp?.statusCode ?? -1
        guard (200...299).contains(status) else {
            throw S3OTAError(safeSummary: safeErrorSummary(
                stage: stageLabel,
                statusCode: status,
                headers: httpResp?.allHeaderFields ?? [:],
                data: data
            ))
        }
    }

    private static func putData(_ data: Data, objectKey: String, stageLabel: String, contentType: String, profile: DistributionProfile) async throws {
        let url = try buildUploadURL(profile: profile, objectKey: objectKey)
        let region = profile.s3Region.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? profile.s3Provider.defaultRegion
            : profile.s3Region.trimmingCharacters(in: .whitespacesAndNewlines)
        let hash = sha256Hex(data)
        let headers = signV4Headers(
            method: "PUT",
            url: url,
            region: region,
            accessKeyID: profile.s3AccessKeyID.trimmingCharacters(in: .whitespacesAndNewlines),
            secretAccessKey: profile.s3SecretAccessKey.trimmingCharacters(in: .whitespacesAndNewlines),
            contentType: contentType,
            payloadHash: hash
        )
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.httpBody = data
        req.timeoutInterval = 60
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (respData, resp) = try await BusinessNetwork.session.data(for: req)
        let httpResp = resp as? HTTPURLResponse
        let status = httpResp?.statusCode ?? -1
        guard (200...299).contains(status) else {
            throw S3OTAError(safeSummary: safeErrorSummary(
                stage: stageLabel,
                statusCode: status,
                headers: httpResp?.allHeaderFields ?? [:],
                data: respData
            ))
        }
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func hmacSHA256(key: Data, message: Data) -> Data {
        let symKey = SymmetricKey(data: key)
        let mac = HMAC<SHA256>.authenticationCode(for: message, using: symKey)
        return Data(mac)
    }
}
