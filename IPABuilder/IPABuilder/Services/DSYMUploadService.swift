import CryptoKit
import Foundation
import os

nonisolated struct DSYMUploadContext: Sendable {
    var dsymZipPath: String
    var unzippedDSYMsDir: String? = nil
    var bundleID: String
    var version: String
    var buildNumber: String
    var dsymUUIDs: [String] = []
    var discoveredGoogleServicePlistPath: String? = nil
    var discoveredFirebaseUploadSymbolsPath: String? = nil
}

/// 主流 Crash / APM 平台 dSYM 符号表上传引擎（Bugly / Firebase Crashlytics / Sentry / 友盟+ U-APM / 自定义 HTTP）
nonisolated enum DSYMUploadService {
    /// 统一上传入口：根据平台分发至对应原生协议或官方 CLI，且绝不泄露任何密钥到日志
    static func upload(
        config: DSYMUploadConfig,
        context: DSYMUploadContext,
        onLog: @escaping @Sendable (BuildLogLevel, String) -> Void
    ) async -> DSYMUploadOutcome {
        let startedAt = Date()
        let fm = FileManager.default

        func makeOutcome(succeeded: Bool, message: String) -> DSYMUploadOutcome {
            DSYMUploadOutcome(
                configName: config.name,
                platform: config.platform,
                succeeded: succeeded,
                message: message,
                uploadedUUIDs: succeeded ? context.dsymUUIDs : [],
                durationSeconds: max(0, Date().timeIntervalSince(startedAt))
            )
        }

        guard !context.dsymZipPath.isEmpty, fm.fileExists(atPath: context.dsymZipPath) else {
            return makeOutcome(succeeded: false, message: "找不到本地 .dSYM.zip 符号表文件，无法上传")
        }

        if let warning = config.configurationWarning {
            return makeOutcome(succeeded: false, message: "配置未完成：\(warning)")
        }

        // 硬性安全门禁：严禁把 A 应用的 .dSYM 错传到绑定了 B 应用的符号表平台（防御性纵深拦截）
        if !config.matches(bundleID: context.bundleID) {
            let expected = config.normalizedBoundBundleID.isEmpty ? "未绑定" : config.normalizedBoundBundleID
            let actual = context.bundleID.isEmpty ? "未知 Bundle ID" : context.bundleID
            let msg = "安全拦截：配置「\(config.name)」绑定于 \(expected)，与当前产物 Bundle ID (\(actual)) 不匹配，已中止上传以防污染符号表"
            onLog(.error, "🛡️ \(msg)")
            return makeOutcome(succeeded: false, message: msg)
        }

        let uuidSummary = context.dsymUUIDs.isEmpty
            ? "未读取到 UUID"
            : context.dsymUUIDs.prefix(2).map { String($0.prefix(8)) }.joined(separator: ", ")
        onLog(.info, "🧩 正在上传 dSYM 至「\(config.name)」(\(config.platform.title)) · v\(context.version) (\(context.buildNumber)) · UUID: \(uuidSummary)")

        switch config.platform {
        case .bugly:
            let result = await uploadToBugly(config: config, context: context, onLog: onLog)
            return makeOutcome(succeeded: result.succeeded, message: result.message)
        case .firebase:
            let result = await uploadToFirebase(config: config, context: context, onLog: onLog)
            return makeOutcome(succeeded: result.succeeded, message: result.message)
        case .sentry:
            let result = await uploadToSentry(config: config, context: context, onLog: onLog)
            return makeOutcome(succeeded: result.succeeded, message: result.message)
        case .umeng:
            let result = await uploadToUmeng(config: config, context: context, onLog: onLog)
            return makeOutcome(succeeded: result.succeeded, message: result.message)
        case .customHTTP:
            let result = await uploadToCustomHTTP(config: config, context: context, onLog: onLog)
            return makeOutcome(succeeded: result.succeeded, message: result.message)
        }
    }

    // MARK: - 1. Tencent Bugly（原生 HTTP OpenAPI + 官方 JAR 双模式）

    private static func uploadToBugly(
        config: DSYMUploadConfig,
        context: DSYMUploadContext,
        onLog: @escaping @Sendable (BuildLogLevel, String) -> Void
    ) async -> (succeeded: Bool, message: String) {
        switch config.buglyUploadMode {
        case .openAPI:
            return await uploadToBuglyOpenAPI(config: config, context: context, onLog: onLog)
        case .officialJar:
            return await uploadToBuglyJAR(config: config, context: context, onLog: onLog)
        }
    }

    private static func uploadToBuglyOpenAPI(
        config: DSYMUploadConfig,
        context: DSYMUploadContext,
        onLog: @escaping @Sendable (BuildLogLevel, String) -> Void
    ) async -> (succeeded: Bool, message: String) {
        let appID = config.buglyAppID.trimmingCharacters(in: .whitespacesAndNewlines)
        let appKey = config.buglyAppKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let channel = config.buglyChannel.trimmingCharacters(in: .whitespacesAndNewlines)
        let zipURL = URL(fileURLWithPath: context.dsymZipPath)

        var components = URLComponents(string: "https://api.bugly.qq.com/openapi/file/upload/symbol")
        components?.queryItems = [
            URLQueryItem(name: "app_id", value: appID),
            URLQueryItem(name: "app_key", value: appKey)
        ]
        guard let url = components?.url else {
            return (false, "无法构造 Bugly OpenAPI 上传地址")
        }

        var fields: [(String, String)] = [
            ("api_version", "1"),
            ("app_id", appID),
            ("app_key", appKey),
            ("symbolType", "2"), // 2 = iOS dSYM
            ("bundleId", context.bundleID),
            ("productVersion", context.version),
            ("fileName", zipURL.lastPathComponent)
        ]
        if !channel.isEmpty {
            fields.append(("channel", channel))
        }

        onLog(.info, "📡 Bugly OpenAPI 直传模式：POST https://api.bugly.qq.com/openapi/file/upload/symbol (symbolType=2)")

        do {
            let (data, httpResp) = try await performStreamingMultipartUpload(
                to: url,
                headers: [:],
                fields: fields,
                fileFieldName: "file",
                fileURL: zipURL,
                mimeType: "application/zip"
            )
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let rtcode = (json["rtcode"] as? Int) ?? Int(json["rtcode"] as? String ?? "")
                if rtcode == 0 || (httpResp.statusCode == 200 && rtcode == nil && ((json["msg"] as? String) ?? "").isEmpty) {
                    return (true, "Bugly OpenAPI 符号表上传成功 (HTTP \(httpResp.statusCode))")
                }
                return (false, "Bugly OpenAPI 上传失败（HTTP \(httpResp.statusCode)，rtcode=\(rtcode ?? -1)）")
            }
            if (200...299).contains(httpResp.statusCode) {
                return (true, "Bugly OpenAPI 符号表上传成功 (HTTP \(httpResp.statusCode))")
            }
            return (false, "Bugly OpenAPI 上传失败（HTTP \(httpResp.statusCode)）")
        } catch {
            return (false, "Bugly 网络上传失败，请检查网络连接后重试")
        }
    }

    static func buildBuglyJARArguments(
        jarPath: String,
        appID: String,
        appKey: String,
        bundleID: String,
        version: String,
        channel: String,
        dsymDir: String
    ) -> [String] {
        var args = [
            "-jar", jarPath,
            "-appid", appID,
            "-appkey", appKey,
            "-bundleid", bundleID,
            "-version", version,
            "-platform", "IOS",
            "-inputSymbol", dsymDir
        ]
        if !channel.isEmpty {
            args += ["-channel", channel]
        }
        return args
    }

    private static func uploadToBuglyJAR(
        config: DSYMUploadConfig,
        context: DSYMUploadContext,
        onLog: @escaping @Sendable (BuildLogLevel, String) -> Void
    ) async -> (succeeded: Bool, message: String) {
        let jarPath = config.buglyJarPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard FileManager.default.fileExists(atPath: jarPath) else {
            return (false, "找不到 Bugly JAR 文件：\(jarPath)")
        }
        guard let javaBin = await resolveExecutable("java") else {
            return (false, "未检测到 Java 运行环境，请安装 JDK 或改用 Bugly 原生 HTTP OpenAPI 模式")
        }

        return await withPreparedDSYMDirectory(context: context) { dsymDir in
            let args = buildBuglyJARArguments(
                jarPath: jarPath,
                appID: config.buglyAppID.trimmingCharacters(in: .whitespacesAndNewlines),
                appKey: config.buglyAppKey.trimmingCharacters(in: .whitespacesAndNewlines),
                bundleID: context.bundleID,
                version: context.version,
                channel: config.buglyChannel.trimmingCharacters(in: .whitespacesAndNewlines),
                dsymDir: dsymDir
            )
            onLog(.command, "$ java -jar \(URL(fileURLWithPath: jarPath).lastPathComponent) -appid \(config.buglyAppID) -appkey *** -bundleid \(context.bundleID) -version \(context.version) -platform IOS -inputSymbol <dSYMs>")
            let res = await ShellRunner.run(executable: javaBin, arguments: args)
            let out = res.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            if res.succeeded && !out.lowercased().contains("upload failed") {
                return (true, "Bugly 官方 JAR 符号表上传成功")
            }
            let tail = out.split(separator: "\n").suffix(3).joined(separator: " | ")
            return (false, "Bugly JAR 执行失败 (exit=\(res.exitCode))：\(tail.isEmpty ? "请检查 App ID / App Key 与 JDK 版本" : tail)")
        }
    }

    // MARK: - 2. Firebase Crashlytics

    static func buildFirebaseArguments(gspPath: String, dsymsDir: String) -> [String] {
        ["-gsp", gspPath, "-p", "ios", dsymsDir]
    }

    private static func uploadToFirebase(
        config: DSYMUploadConfig,
        context: DSYMUploadContext,
        onLog: @escaping @Sendable (BuildLogLevel, String) -> Void
    ) async -> (succeeded: Bool, message: String) {
        let fm = FileManager.default
        let configuredGSP = config.firebaseGoogleServicePlistPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let configuredBin = config.firebaseUploadSymbolsPath.trimmingCharacters(in: .whitespacesAndNewlines)

        let gspPath = !configuredGSP.isEmpty ? configuredGSP : (context.discoveredGoogleServicePlistPath ?? "")
        let uploadBin = !configuredBin.isEmpty ? configuredBin : (context.discoveredFirebaseUploadSymbolsPath ?? "")

        guard !gspPath.isEmpty, fm.fileExists(atPath: gspPath) else {
            return (false, "未找到 GoogleService-Info.plist，请在配置中手动指定文件路径")
        }
        // 二次纵深校验：解析 GoogleService-Info.plist 内真实的 BUNDLE_ID，防止多 Flavor / 误放文件导致跨应用上传
        if let plistBundleID = DSYMUploadConfig.extractBundleID(fromGoogleServicePlistPath: gspPath),
           !context.bundleID.isEmpty,
           plistBundleID.caseInsensitiveCompare(context.bundleID) != .orderedSame {
            return (false, "安全拦截：GoogleService-Info.plist 中的 BUNDLE_ID (\(plistBundleID)) 与当前产物 (\(context.bundleID)) 不一致，已中止上传")
        }
        guard !uploadBin.isEmpty, fm.isExecutableFile(atPath: uploadBin) else {
            return (false, "未找到可执行的 Firebase upload-symbols 工具（常见路径：Pods/FirebaseCrashlytics/upload-symbols），请在配置中手动指定")
        }

        return await withPreparedDSYMDirectory(context: context) { dsymDir in
            let args = buildFirebaseArguments(gspPath: gspPath, dsymsDir: dsymDir)
            onLog(.command, "$ \(URL(fileURLWithPath: uploadBin).lastPathComponent) -gsp \(URL(fileURLWithPath: gspPath).lastPathComponent) -p ios <dSYMs>")
            let res = await ShellRunner.run(executable: uploadBin, arguments: args)
            let out = res.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            if res.succeeded {
                return (true, "Firebase Crashlytics dSYM 上传成功")
            }
            let tail = out.split(separator: "\n").suffix(3).joined(separator: " | ")
            return (false, "Firebase upload-symbols 失败 (exit=\(res.exitCode))：\(tail.isEmpty ? "请检查 GoogleService-Info.plist 与网络连通性" : tail)")
        }
    }

    // MARK: - 3. Sentry (sentry-cli)

    /// 构造 sentry-cli 参数（SENTRY_AUTH_TOKEN 严禁出现在命令行参数中，只通过环境变量注入）
    static func buildSentryCLIArguments(config: DSYMUploadConfig, dsymsDir: String) -> [String] {
        var args: [String] = []
        let serverURL = config.sentryServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !serverURL.isEmpty {
            args += ["--url", serverURL]
        }
        args += [
            "debug-files", "upload",
            "--org", config.sentryOrgSlug.trimmingCharacters(in: .whitespacesAndNewlines),
            "--project", config.sentryProjectSlug.trimmingCharacters(in: .whitespacesAndNewlines)
        ]
        if config.sentryIncludeSources {
            args.append("--include-sources")
        }
        if config.sentryWait {
            args.append("--wait")
        }
        args.append(dsymsDir)
        return args
    }

    private static func uploadToSentry(
        config: DSYMUploadConfig,
        context: DSYMUploadContext,
        onLog: @escaping @Sendable (BuildLogLevel, String) -> Void
    ) async -> (succeeded: Bool, message: String) {
        guard let sentryBin = await resolveExecutable("sentry-cli") else {
            return (false, "未检测到 sentry-cli，请先在终端执行：brew install getsentry/tools/sentry-cli")
        }

        return await withPreparedDSYMDirectory(context: context) { dsymDir in
            let args = buildSentryCLIArguments(config: config, dsymsDir: dsymDir)
            onLog(.command, "$ SENTRY_AUTH_TOKEN=*** sentry-cli \(args.dropLast().joined(separator: " ")) <dSYMs>")
            let res = await ShellRunner.run(
                executable: sentryBin,
                arguments: args,
                extraEnv: [
                    "SENTRY_AUTH_TOKEN": config.sentryAuthToken.trimmingCharacters(in: .whitespacesAndNewlines)
                ]
            )
            let out = res.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            if res.succeeded {
                return (true, "Sentry debug-files 符号表上传成功")
            }
            let tail = out.split(separator: "\n").suffix(3).joined(separator: " | ")
            return (false, "sentry-cli 上传失败 (exit=\(res.exitCode))：\(tail.isEmpty ? "请检查 Auth Token、Org 与 Project Slug" : tail)")
        }
    }

    // MARK: - 4. 友盟+ U-APM（原生两步 OpenAPI：AOP HMAC-SHA1 签名 + 阿里云 OSS 直传）

    /// 计算友盟 OpenAPI 标准 AOP HMAC-SHA1 签名（大写十六进制）
    static func umengAOPSignature(
        urlPath: String,
        params: [String: String],
        apiSecurity: String
    ) -> String {
        let sortedPairs = params.keys.sorted().map { "\($0)\(params[$0] ?? "")" }.joined()
        let signSource = urlPath + sortedPairs
        let key = SymmetricKey(data: Data(apiSecurity.utf8))
        let mac = HMAC<Insecure.SHA1>.authenticationCode(for: Data(signSource.utf8), using: key)
        return mac.map { String(format: "%02X", $0) }.joined()
    }

    private static func uploadToUmeng(
        config: DSYMUploadConfig,
        context: DSYMUploadContext,
        onLog: @escaping @Sendable (BuildLogLevel, String) -> Void
    ) async -> (succeeded: Bool, message: String) {
        let appKey = config.umengAppKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let apiKey = config.umengOpenAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let apiSecret = config.umengOpenAPISecret.trimmingCharacters(in: .whitespacesAndNewlines)
        let zipURL = URL(fileURLWithPath: context.dsymZipPath)

        // Step 1: 向友盟 OpenAPI 申请 OSS 临时上传凭证（fileType = 3 代表 iOS dSYM 压缩包）
        let urlPath = "param2/1/com.umeng.uapm/umeng.uapm.getSymUploadParam/\(apiKey)"
        let params: [String: String] = [
            "dataSourceId": appKey,
            "appVersion": context.version,
            "fileName": zipURL.lastPathComponent,
            "fileType": "3"
        ]
        let signature = umengAOPSignature(urlPath: urlPath, params: params, apiSecurity: apiSecret)

        var components = URLComponents(string: "https://gateway.open.umeng.com/openapi/\(urlPath)")
        var queryItems = params.keys.sorted().map { URLQueryItem(name: $0, value: params[$0]) }
        queryItems.append(URLQueryItem(name: "_aop_signature", value: signature))
        components?.queryItems = queryItems

        guard let tokenURL = components?.url else {
            return (false, "无法构造友盟 U-APM OpenAPI 请求地址")
        }

        onLog(.info, "📡 友盟 U-APM Step 1/2：申请阿里云 OSS 临时上传凭证 (fileType=3)...")

        do {
            var tokenReq = URLRequest(url: tokenURL)
            tokenReq.httpMethod = "GET"
            tokenReq.timeoutInterval = 30

            let (tokenData, tokenResp) = try await BusinessNetwork.session.data(for: tokenReq)
            guard let httpResp = tokenResp as? HTTPURLResponse else {
                return (false, "友盟 OpenAPI 响应异常")
            }
            guard let json = try? JSONSerialization.jsonObject(with: tokenData) as? [String: Any] else {
                return (false, "友盟 OpenAPI 响应格式异常（HTTP \(httpResp.statusCode)）")
            }

            let payload = (json["data"] as? [String: Any]) ?? json
            let uploadAddress = (payload["uploadAddress"] as? String) ?? ""
            let ossKey = (payload["key"] as? String) ?? ""
            let policy = (payload["policy"] as? String) ?? ""
            let accessKeyId = (payload["accessKeyId"] as? String) ?? (payload["OSSAccessKeyId"] as? String) ?? ""
            let ossSignature = (payload["signature"] as? String) ?? ""
            let callback = (payload["callback"] as? String) ?? ""

            guard !uploadAddress.isEmpty,
                  let ossURL = URL(string: uploadAddress),
                  !ossKey.isEmpty, !policy.isEmpty, !accessKeyId.isEmpty, !ossSignature.isEmpty else {
                return (false, "友盟 OpenAPI 鉴权失败（HTTP \(httpResp.statusCode)），请核对 AppKey、OpenAPI Key 与 Secret")
            }

            // Step 2: 按阿里云 OSS PostObject 规范直传 .dSYM.zip（file 字段必须在末尾）
            onLog(.info, "☁️ 友盟 U-APM Step 2/2：直传 .dSYM.zip 至阿里云 OSS...")
            var ossFields: [(String, String)] = [
                ("key", ossKey),
                ("policy", policy),
                ("OSSAccessKeyId", accessKeyId),
                ("signature", ossSignature)
            ]
            if !callback.isEmpty {
                ossFields.append(("callback", callback))
            }

            let (_, ossResp) = try await performStreamingMultipartUpload(
                to: ossURL,
                headers: [:],
                fields: ossFields,
                fileFieldName: "file",
                fileURL: zipURL,
                mimeType: "application/zip"
            )
            if (200...299).contains(ossResp.statusCode) {
                return (true, "友盟+ U-APM dSYM 符号表上传成功 (HTTP \(ossResp.statusCode))")
            }
            return (false, "友盟 OSS 上传失败（HTTP \(ossResp.statusCode)）")
        } catch {
            return (false, "友盟 U-APM 网络请求失败，请检查网络连接后重试")
        }
    }

    // MARK: - 5. 自定义 HTTP Multipart

    private static func uploadToCustomHTTP(
        config: DSYMUploadConfig,
        context: DSYMUploadContext,
        onLog: @escaping @Sendable (BuildLogLevel, String) -> Void
    ) async -> (succeeded: Bool, message: String) {
        let urlStr = config.customUploadURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if let warning = DistributionProfile.validateCustomUploadURL(urlStr) {
            return (false, warning)
        }
        guard let url = URL(string: urlStr) else {
            return (false, "自定义上传 URL 无效")
        }

        let fieldName = config.customFileFieldName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "file"
            : config.customFileFieldName.trimmingCharacters(in: .whitespacesAndNewlines)

        var headers: [String: String] = [:]
        let authHeader = config.customAuthHeaderName.trimmingCharacters(in: .whitespacesAndNewlines)
        let authValue = config.customAuthHeaderValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !authHeader.isEmpty && !authValue.isEmpty {
            headers[authHeader] = authValue
        }

        let fields: [(String, String)] = [
            ("bundleId", context.bundleID),
            ("version", context.version),
            ("buildNumber", context.buildNumber),
            ("uuids", context.dsymUUIDs.joined(separator: ","))
        ]
        let zipURL = URL(fileURLWithPath: context.dsymZipPath)
        onLog(.info, "📡 自定义 HTTP 上传：POST \(url.host ?? config.name) (field=\(fieldName))")

        do {
            let (data, httpResp) = try await performStreamingMultipartUpload(
                to: url,
                headers: headers,
                fields: fields,
                fileFieldName: fieldName,
                fileURL: zipURL,
                mimeType: "application/zip"
            )
            if (200...299).contains(httpResp.statusCode) {
                return (true, "自定义接口 dSYM 上传成功 (HTTP \(httpResp.statusCode))")
            }
            return (false, DistributionService.safeCustomHTTPErrorSummary(
                statusCode: httpResp.statusCode,
                headers: httpResp.allHeaderFields,
                data: data
            ))
        } catch {
            return (false, "自定义 HTTP 上传网络异常，请检查连接后重试")
        }
    }

    // MARK: - Helpers（磁盘流式 Multipart + 按需解压 dSYM + 工具发现）

    /// 若上下文已提供解压好的 .dSYM 目录则直接复用；否则临时解压 .dSYM.zip 并在结束后自动清理
    private static func withPreparedDSYMDirectory(
        context: DSYMUploadContext,
        body: (String) async -> (succeeded: Bool, message: String)
    ) async -> (succeeded: Bool, message: String) {
        let fm = FileManager.default
        if let existingDir = context.unzippedDSYMsDir, !existingDir.isEmpty, fm.fileExists(atPath: existingDir) {
            return await body(existingDir)
        }

        let tempDir = fm.temporaryDirectory.appendingPathComponent("IPABuilder-dSYM-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: tempDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch {
            return (false, "无法创建临时解压目录：\(error.localizedDescription)")
        }
        defer { try? fm.removeItem(at: tempDir) }

        let unzipRes = await ShellRunner.run(
            executable: "/usr/bin/unzip",
            arguments: ["-oq", context.dsymZipPath, "-d", tempDir.path]
        )
        guard unzipRes.succeeded else {
            return (false, "解压 .dSYM.zip 失败 (exit=\(unzipRes.exitCode))")
        }

        let nestedDSYMs = tempDir.appendingPathComponent("dSYMs").path
        let targetDir = fm.fileExists(atPath: nestedDSYMs) ? nestedDSYMs : tempDir.path
        return await body(targetDir)
    }

    private static func resolveExecutable(_ name: String) async -> String? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let candidates = [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "\(home)/.local/bin/\(name)",
            "/usr/bin/\(name)"
        ]
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        let whichRes = await ShellRunner.run(executable: "/usr/bin/which", arguments: [name])
        if whichRes.succeeded {
            let resolved = whichRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !resolved.isEmpty && fm.isExecutableFile(atPath: resolved) {
                return resolved
            }
        }
        return nil
    }

    /// 内存管道流式构造 multipart/form-data 并附精确 Content-Length，避免将凭据字段写入明文临时文件
    private static func performStreamingMultipartUpload(
        to url: URL,
        headers: [String: String],
        fields: [(String, String)],
        fileFieldName: String,
        fileURL: URL,
        mimeType: String
    ) async throws -> (Data, HTTPURLResponse) {
        let boundary = "IPABuilder-dSYM-\(UUID().uuidString)"
        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        guard let fileSize = (attrs[.size] as? NSNumber)?.int64Value, fileSize >= 0 else {
            throw RepositoryIssue("无法读取 dSYM 压缩包体积")
        }

        var prefixData = Data()
        for (key, value) in fields {
            prefixData.append(Data("--\(boundary)\r\n".utf8))
            prefixData.append(Data("Content-Disposition: form-data; name=\"\(key)\"\r\n\r\n".utf8))
            prefixData.append(Data("\(value)\r\n".utf8))
        }
        let safeFilename = fileURL.lastPathComponent
            .replacingOccurrences(of: "\"", with: "_")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
        prefixData.append(Data("--\(boundary)\r\n".utf8))
        prefixData.append(Data("Content-Disposition: form-data; name=\"\(fileFieldName)\"; filename=\"\(safeFilename)\"\r\n".utf8))
        prefixData.append(Data("Content-Type: \(mimeType)\r\n\r\n".utf8))
        let suffixData = Data("\r\n--\(boundary)--\r\n".utf8)
        let totalLength = Int64(prefixData.count) + fileSize + Int64(suffixData.count)

        var inputStream: InputStream?
        var outputStream: OutputStream?
        Stream.getBoundStreams(withBufferSize: 65_536, inputStream: &inputStream, outputStream: &outputStream)
        guard let bodyStream = inputStream, let outStream = outputStream else {
            throw RepositoryIssue("无法初始化 dSYM 内存上传流")
        }

        let producerPrefix = prefixData
        let producerSuffix = suffixData
        let producerPath = fileURL.path
        let cancelledFlag = OSAllocatedUnfairLock(initialState: false)
        let streamBox = UncheckedOutputStreamBox(outStream)
        // 使用独立 DispatchQueue 执行阻塞式 OutputStream 写入，绝不在 Swift Concurrency 协作线程池调用 Thread.sleep
        DispatchQueue.global(qos: .utility).async {
            DistributionService.pumpMultipartStream(
                stream: streamBox.stream,
                prefix: producerPrefix,
                filePath: producerPath,
                suffix: producerSuffix,
                cancelledFlag: cancelledFlag
            )
        }
        defer { cancelledFlag.withLock { $0 = true } }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("\(totalLength)", forHTTPHeaderField: "Content-Length")
        for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        request.httpBodyStream = bodyStream

        let (data, response) = try await BusinessNetwork.session.data(for: request)
        guard let httpResp = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, httpResp)
    }
}
