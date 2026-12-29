import Foundation
import os

nonisolated enum DistributionService {
    static func distribute(
        ipaPath: String,
        bundleID: String,
        appName: String,
        version: String,
        buildNumber: String,
        changelog: String,
        profile: DistributionProfile,
        onLog: @escaping @Sendable (BuildLogLevel, String) -> Void
    ) async -> DistributionOutcome {
        guard FileManager.default.fileExists(atPath: ipaPath) else {
            return DistributionOutcome(
                profileName: profile.name,
                platform: profile.platform,
                succeeded: false,
                message: "IPA 文件不存在：\(ipaPath)"
            )
        }

        switch profile.platform {
        case .pgyer:
            return await uploadToPgyer(
                ipaPath: ipaPath,
                changelog: changelog,
                profile: profile,
                onLog: onLog
            )
        case .firIm:
            return await uploadToFir(
                ipaPath: ipaPath,
                bundleID: bundleID,
                appName: appName,
                version: version,
                buildNumber: buildNumber,
                changelog: changelog,
                profile: profile,
                onLog: onLog
            )
        case .testFlight:
            return await uploadToTestFlight(
                ipaPath: ipaPath,
                profile: profile,
                onLog: onLog
            )
        case .s3OTA:
            return await S3OTADistributionService.upload(
                ipaPath: ipaPath,
                bundleID: bundleID,
                appName: appName,
                version: version,
                buildNumber: buildNumber,
                changelog: changelog,
                profile: profile,
                onLog: onLog
            )
        case .customHTTP:
            return await uploadToCustomHTTP(
                ipaPath: ipaPath,
                changelog: changelog,
                profile: profile,
                onLog: onLog
            )
        }
    }

    // MARK: - 蒲公英 API v2 (getCOSToken -> COS Upload -> buildInfo)

    static func uploadToPgyer(
        ipaPath: String,
        changelog: String,
        profile: DistributionProfile,
        apiBaseURL: String = "https://www.pgyer.com",
        onLog: @escaping @Sendable (BuildLogLevel, String) -> Void
    ) async -> DistributionOutcome {
        let apiKey = profile.pgyerAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else {
            return DistributionOutcome(profileName: profile.name, platform: .pgyer, succeeded: false, message: "未配置蒲公英 API Key")
        }

        onLog(.info, "☁️ [蒲公英] 正在向 Pgyer API v2 申请 COS 上传凭证...")

        let trimmedBase = apiBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        // Step 1: getCOSToken
        guard let tokenURL = URL(string: "\(trimmedBase)/apiv2/app/getCOSToken") else {
            return DistributionOutcome(profileName: profile.name, platform: .pgyer, succeeded: false, message: "无效的蒲公英接口地址")
        }

        var formPairs: [(String, String)] = [
            ("_api_key", apiKey),
            ("buildType", "ios"),
            ("buildInstallType", "\(profile.pgyerInstallType.rawValue)"),
            ("buildUpdateDescription", changelog.isEmpty ? "IPA Builder 自动上传" : changelog)
        ]
        if profile.pgyerInstallType == .passwordInstall && !profile.pgyerPassword.isEmpty {
            formPairs.append(("buildPassword", profile.pgyerPassword))
        }

        var tokenReq = URLRequest(url: tokenURL)
        tokenReq.httpMethod = "POST"
        tokenReq.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        tokenReq.httpBody = formURLEncoded(formPairs).data(using: .utf8)

        do {
            let (tokenData, tokenResp) = try await BusinessNetwork.session.data(for: tokenReq)
            let tokenHTTP = tokenResp as? HTTPURLResponse
            let tokenStatus = tokenHTTP?.statusCode ?? -1
            guard let json = try JSONSerialization.jsonObject(with: tokenData) as? [String: Any] else {
                return DistributionOutcome(
                    profileName: profile.name,
                    platform: .pgyer,
                    succeeded: false,
                    message: Self.safePgyerErrorSummary(
                        stage: "获取上传凭证",
                        statusCode: tokenStatus,
                        json: nil,
                        headers: tokenHTTP?.allHeaderFields ?? [:]
                    )
                )
            }
            let code = json["code"] as? Int ?? -1
            guard code == 0,
                  let dataObj = json["data"] as? [String: Any],
                  let endpoint = dataObj["endpoint"] as? String,
                  let uploadKey = dataObj["key"] as? String,
                  let params = dataObj["params"] as? [String: Any],
                  let uploadURL = URL(string: endpoint) else {
                let errMsg = Self.safePgyerErrorSummary(
                    stage: "获取上传凭证",
                    statusCode: tokenStatus,
                    json: json,
                    headers: tokenHTTP?.allHeaderFields ?? [:]
                )
                return DistributionOutcome(profileName: profile.name, platform: .pgyer, succeeded: false, message: errMsg)
            }

            // Step 2: Upload IPA to COS endpoint via multipart/form-data
            onLog(.info, "⬆️ [蒲公英] 正在上传 IPA 至对象存储...")
            var fields: [(String, String)] = []
            for (k, v) in params {
                fields.append((k, "\(v)"))
            }
            if !fields.contains(where: { $0.0 == "key" }) {
                fields.append(("key", uploadKey))
            }

            let (uploadStatus, _) = try await uploadMultipartFile(
                to: uploadURL,
                fields: fields,
                fileFieldName: "file",
                filePath: ipaPath,
                headers: [:]
            )

            guard (200...299).contains(uploadStatus) else {
                return DistributionOutcome(profileName: profile.name, platform: .pgyer, succeeded: false, message: "COS 文件上传失败 (HTTP \(uploadStatus))")
            }

            // Step 3: Poll buildInfo to get final download URL & QR code
            onLog(.info, "⏳ [蒲公英] IPA 上传完成，正在等待云端解析安装包...")
            for attempt in 1...15 {
                try await Task.sleep(for: .seconds(2))
                guard var comps = URLComponents(string: "\(trimmedBase)/apiv2/app/buildInfo") else { continue }
                comps.queryItems = [
                    URLQueryItem(name: "_api_key", value: apiKey),
                    URLQueryItem(name: "buildKey", value: uploadKey)
                ]
                guard let pollURL = comps.url else { continue }
                let (infoData, infoResp) = try await BusinessNetwork.session.data(from: pollURL)
                let infoHTTP = infoResp as? HTTPURLResponse
                if let infoJson = try? JSONSerialization.jsonObject(with: infoData) as? [String: Any],
                   let infoCode = infoJson["code"] as? Int {
                    if infoCode == 0, let buildData = infoJson["data"] as? [String: Any] {
                        let shortcut = buildData["buildShortcutUrl"] as? String ?? ""
                        let buildKey = buildData["buildKey"] as? String ?? uploadKey
                        let downloadURL = shortcut.isEmpty ? "https://www.pgyer.com/\(buildKey)" : "https://www.pgyer.com/\(shortcut)"
                        let qrURL = buildData["buildQRCodeURL"] as? String
                        onLog(.success, "✅ [蒲公英] 发布成功：\(downloadURL)")
                        return DistributionOutcome(
                            profileName: profile.name,
                            platform: .pgyer,
                            succeeded: true,
                            downloadURL: downloadURL,
                            qrCodeURL: qrURL,
                            message: "上传成功"
                        )
                    } else if infoCode == 1246 || infoCode == 1247 {
                        if attempt % 3 == 0 {
                            onLog(.info, "⏳ [蒲公英] 云端仍在解析中 (\(attempt)/15)...")
                        }
                        continue
                    } else {
                        let msg = Self.safePgyerErrorSummary(
                            stage: "云端解析",
                            statusCode: infoHTTP?.statusCode ?? -1,
                            json: infoJson,
                            headers: infoHTTP?.allHeaderFields ?? [:]
                        )
                        return DistributionOutcome(profileName: profile.name, platform: .pgyer, succeeded: false, message: msg)
                    }
                }
            }

            let fallbackURL = "https://www.pgyer.com/\(uploadKey)"
            onLog(.success, "✅ [蒲公英] 已上传，云端仍在后台处理：\(fallbackURL)")
            return DistributionOutcome(
                profileName: profile.name,
                platform: .pgyer,
                succeeded: true,
                downloadURL: fallbackURL,
                message: "已上传（云端处理中）"
            )
        } catch {
            let errCode = (error as NSError).code
            return DistributionOutcome(profileName: profile.name, platform: .pgyer, succeeded: false, message: "蒲公英上传网络异常（错误码 \(errCode)），请检查网络连接")
        }
    }

    // MARK: - fir.im API

    private static func uploadToFir(
        ipaPath: String,
        bundleID: String,
        appName: String,
        version: String,
        buildNumber: String,
        changelog: String,
        profile: DistributionProfile,
        onLog: @escaping @Sendable (BuildLogLevel, String) -> Void
    ) async -> DistributionOutcome {
        let token = profile.firAPIToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            return DistributionOutcome(profileName: profile.name, platform: .firIm, succeeded: false, message: "未配置 fir.im API Token")
        }

        onLog(.info, "🔥 [fir.im] 正在获取上传凭证...")
        guard let certURL = URL(string: "http://api.bq04.com/apps") else {
            return DistributionOutcome(profileName: profile.name, platform: .firIm, succeeded: false, message: "无效的 fir.im 接口地址")
        }

        var certReq = URLRequest(url: certURL)
        certReq.httpMethod = "POST"
        certReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let certPayload: [String: Any] = [
            "type": "ios",
            "bundle_id": bundleID,
            "api_token": token
        ]
        certReq.httpBody = try? JSONSerialization.data(withJSONObject: certPayload)

        do {
            let (certData, certResp) = try await BusinessNetwork.session.data(for: certReq)
            let certHTTPStatus = (certResp as? HTTPURLResponse)?.statusCode ?? -1
            guard let json = try JSONSerialization.jsonObject(with: certData) as? [String: Any],
                  let cert = json["cert"] as? [String: Any],
                  let binary = cert["binary"] as? [String: Any],
                  let uploadURLStr = binary["upload_url"] as? String,
                  let uploadKey = binary["key"] as? String,
                  let uploadToken = binary["token"] as? String,
                  let uploadURL = URL(string: uploadURLStr) else {
                let safeMessage = Self.safeFirErrorSummary(data: certData, statusCode: certHTTPStatus)
                return DistributionOutcome(profileName: profile.name, platform: .firIm, succeeded: false, message: safeMessage)
            }

            let shortCode = json["short"] as? String ?? ""
            onLog(.info, "⬆️ [fir.im] 正在上传 IPA 文件...")
            let fields: [(String, String)] = [
                ("key", uploadKey),
                ("token", uploadToken),
                ("x:name", appName),
                ("x:version", version),
                ("x:build", buildNumber),
                ("x:changelog", changelog)
            ]

            let (status, _) = try await uploadMultipartFile(
                to: uploadURL,
                fields: fields,
                fileFieldName: "file",
                filePath: ipaPath,
                headers: [:]
            )

            guard (200...299).contains(status) else {
                return DistributionOutcome(profileName: profile.name, platform: .firIm, succeeded: false, message: "fir.im 上传失败 (HTTP \(status))")
            }

            let downloadURL = shortCode.isEmpty ? nil : "https://fir.xcxwo.com/\(shortCode)"
            onLog(.success, "✅ [fir.im] 上传成功\(downloadURL.map { "：\($0)" } ?? "")")
            return DistributionOutcome(
                profileName: profile.name,
                platform: .firIm,
                succeeded: true,
                downloadURL: downloadURL,
                message: "上传成功"
            )
        } catch {
            let errCode = (error as NSError).code
            return DistributionOutcome(profileName: profile.name, platform: .firIm, succeeded: false, message: "fir.im 上传网络异常（错误码 \(errCode)），请检查网络连接")
        }
    }

    // MARK: - TestFlight (原生 xcrun altool + .p8 API Key)

    private static func uploadToTestFlight(
        ipaPath: String,
        profile: DistributionProfile,
        onLog: @escaping @Sendable (BuildLogLevel, String) -> Void
    ) async -> DistributionOutcome {
        let keyID = profile.ascKeyID.trimmingCharacters(in: .whitespacesAndNewlines)
        let issuerID = profile.ascIssuerID.trimmingCharacters(in: .whitespacesAndNewlines)
        let p8Path = profile.ascP8FilePath.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !keyID.isEmpty, !issuerID.isEmpty, FileManager.default.fileExists(atPath: p8Path) else {
            return DistributionOutcome(
                profileName: profile.name,
                platform: .testFlight,
                succeeded: false,
                message: "请完整配置 App Store Connect 的 Key ID、Issuer ID 与有效的 .p8 密钥文件路径"
            )
        }

        // 使用隔离 0700 临时私钥目录并通过 API_PRIVATE_KEYS_DIR 传入，绝不复制 .p8 残留到 ~/.appstoreconnect/private_keys
        let fm = FileManager.default
        let tempKeyDir = fm.temporaryDirectory.appendingPathComponent("ipabuilder-asc-key-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: tempKeyDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch {
            return DistributionOutcome(
                profileName: profile.name,
                platform: .testFlight,
                succeeded: false,
                message: "无法创建隔离私钥目录：\(error.localizedDescription)"
            )
        }
        defer { try? fm.removeItem(at: tempKeyDir) }

        let ephemeralKeyURL = tempKeyDir.appendingPathComponent("AuthKey_\(keyID).p8")
        do {
            let p8Data = try Data(contentsOf: URL(fileURLWithPath: p8Path))
            let fd = Darwin.open(ephemeralKeyURL.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else {
                throw RepositoryIssue("无法独占写入隔离私钥文件")
            }
            defer { Darwin.close(fd) }
            guard Darwin.fchmod(fd, 0o600) == 0 else {
                throw RepositoryIssue("无法设置隔离私钥文件 0600 权限")
            }
            try p8Data.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                var written = 0
                while written < p8Data.count {
                    let n = Darwin.write(fd, base.advanced(by: written), p8Data.count - written)
                    if n > 0 { written += n }
                    else if n < 0 && errno == EINTR { continue }
                    else { throw RepositoryIssue("写入隔离私钥文件失败") }
                }
            }
        } catch {
            return DistributionOutcome(
                profileName: profile.name,
                platform: .testFlight,
                succeeded: false,
                message: "准备隔离 .p8 私钥失败：\(error.localizedDescription)"
            )
        }

        onLog(.info, "✈️ [TestFlight] 正在通过 xcrun altool 上传至 App Store Connect...")
        let args = [
            "altool", "--upload-app",
            "--type", "ios",
            "-f", ipaPath,
            "--apiKey", keyID,
            "--apiIssuer", issuerID
        ]
        // 严禁把完整 Key ID / Issuer ID 参数命令落入日志
        onLog(.command, "$ xcrun altool --upload-app --type ios -f <ipa> --apiKey <REDACTED> --apiIssuer <REDACTED>")

        let res = await ShellRunner.stream(
            executable: "/usr/bin/xcrun",
            arguments: args,
            extraEnv: ["API_PRIVATE_KEYS_DIR": tempKeyDir.path]
        ) { line, isErr in
            let scrubbed = BuildLogArchiveStore.sanitize(line, knownSecrets: [keyID, issuerID])
            let level: BuildLogLevel = isErr && scrubbed.lowercased().contains("error") ? .error : .info
            onLog(level, "[altool] \(scrubbed)")
        }

        if res.succeeded {
            onLog(.success, "✅ [TestFlight] IPA 已成功提交至 App Store Connect！")
            return DistributionOutcome(
                profileName: profile.name,
                platform: .testFlight,
                succeeded: true,
                downloadURL: nil,
                message: "已上传至 TestFlight / App Store Connect"
            )
        } else {
            return DistributionOutcome(
                profileName: profile.name,
                platform: .testFlight,
                succeeded: false,
                message: "altool 上传失败（退出码 \(res.exitCode)），请核对 ASC 凭据、包体签名与网络状态"
            )
        }
    }

    // MARK: - 自定义 HTTP Multipart 上传

    private static func uploadToCustomHTTP(
        ipaPath: String,
        changelog: String,
        profile: DistributionProfile,
        onLog: @escaping @Sendable (BuildLogLevel, String) -> Void
    ) async -> DistributionOutcome {
        let trimmedURL = profile.customUploadURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if let warning = DistributionProfile.validateCustomUploadURL(trimmedURL) {
            return DistributionOutcome(profileName: profile.name, platform: .customHTTP, succeeded: false, message: warning)
        }
        guard let url = URL(string: trimmedURL) else {
            return DistributionOutcome(profileName: profile.name, platform: .customHTTP, succeeded: false, message: "自定义上传 URL 无效")
        }

        onLog(.info, "🌐 [自定义分发] 正在上传至 \(url.host ?? profile.name)...")
        var headers: [String: String] = [:]
        if !profile.customAuthHeaderName.isEmpty && !profile.customAuthHeaderValue.isEmpty {
            headers[profile.customAuthHeaderName] = profile.customAuthHeaderValue
        }

        do {
            let (status, respData, respHeaders) = try await uploadMultipartFileWithHeaders(
                to: url,
                fields: [("changelog", changelog)],
                fileFieldName: profile.customFileFieldName.isEmpty ? "file" : profile.customFileFieldName,
                filePath: ipaPath,
                headers: headers
            )
            guard (200...299).contains(status) else {
                let safeMessage = Self.safeCustomHTTPErrorSummary(statusCode: status, headers: respHeaders, data: respData)
                return DistributionOutcome(profileName: profile.name, platform: .customHTTP, succeeded: false, message: safeMessage)
            }

            var downloadURL: String? = nil
            if let json = try? JSONSerialization.jsonObject(with: respData) as? [String: Any] {
                downloadURL = extractNestedString(from: json, keyPath: profile.customDownloadURLJSONKey)
            }
            onLog(.success, "✅ [自定义分发] 上传成功")
            return DistributionOutcome(
                profileName: profile.name,
                platform: .customHTTP,
                succeeded: true,
                downloadURL: downloadURL,
                message: "上传成功 (HTTP \(status))"
            )
        } catch {
            return DistributionOutcome(profileName: profile.name, platform: .customHTTP, succeeded: false, message: "自定义上传网络异常，请检查连接后重试")
        }
    }

    // MARK: - 严格白名单脱敏错误摘要（彻底禁止回显任何服务端原始响应体、message 或服务端请求编号，仅保留本地生成关联编号）

    private static func makeLocalCorrelationID() -> String {
        "LOC-\(UUID().uuidString.prefix(8))"
    }

    static func safePgyerErrorSummary(
        stage: String,
        statusCode: Int,
        json: [String: Any]?,
        headers: [AnyHashable: Any],
        correlationID: String? = nil
    ) -> String {
        _ = headers
        var parts = ["蒲公英\(stage)失败"]
        if statusCode > 0 { parts.append("HTTP \(statusCode)") }
        if let json {
            if let code = json["code"] as? Int {
                parts.append("错误码 \(code)")
            }
        } else {
            parts.append("响应格式异常")
        }
        parts.append("本地编号 \(correlationID ?? makeLocalCorrelationID())")
        return parts.joined(separator: " · ")
    }

    static func safeFirErrorSummary(data: Data, statusCode: Int, correlationID: String? = nil) -> String {
        var parts = ["获取 fir.im 上传凭证失败"]
        if statusCode > 0 { parts.append("HTTP \(statusCode)") }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let code = json["code"] as? Int {
                parts.append("错误码 \(code)")
            }
            if json["cert"] != nil {
                parts.append("凭证字段不完整")
            }
        } else {
            parts.append("响应格式异常")
        }
        parts.append("本地编号 \(correlationID ?? makeLocalCorrelationID())")
        return parts.joined(separator: " · ")
    }

    static func safeCustomHTTPErrorSummary(
        statusCode: Int,
        headers: [AnyHashable: Any],
        data: Data,
        correlationID: String? = nil
    ) -> String {
        _ = headers
        var parts = ["自定义上传失败"]
        if statusCode > 0 { parts.append("HTTP \(statusCode)") }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let code = json["code"] as? Int {
                parts.append("错误码 \(code)")
            }
        }
        parts.append("本地编号 \(correlationID ?? makeLocalCorrelationID())")
        return parts.joined(separator: " · ")
    }

    // MARK: - 内存流式 Multipart 上传（令牌与表单字段仅驻留内存管道，绝不以明文临时文件落盘）

    static func uploadMultipartFile(
        to url: URL,
        fields: [(String, String)],
        fileFieldName: String,
        filePath: String,
        headers: [String: String]
    ) async throws -> (Int, Data) {
        let (status, data, _) = try await uploadMultipartFileWithHeaders(
            to: url,
            fields: fields,
            fileFieldName: fileFieldName,
            filePath: filePath,
            headers: headers
        )
        return (status, data)
    }

    private static func uploadMultipartFileWithHeaders(
        to url: URL,
        fields: [(String, String)],
        fileFieldName: String,
        filePath: String,
        headers: [String: String]
    ) async throws -> (Int, Data, [AnyHashable: Any]) {
        let boundary = "IPABuilderBoundary-\(UUID().uuidString)"
        let fileURL = URL(fileURLWithPath: filePath)
        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        guard let fileSize = (attrs[.size] as? NSNumber)?.int64Value, fileSize >= 0 else {
            throw RepositoryIssue("无法获取上传文件大小")
        }

        var prefixData = Data()
        for (name, value) in fields {
            prefixData.append(Data("--\(boundary)\r\n".utf8))
            prefixData.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            prefixData.append(Data("\(value)\r\n".utf8))
        }
        let fileName = fileURL.lastPathComponent
            .replacingOccurrences(of: "\"", with: "_")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
        prefixData.append(Data("--\(boundary)\r\n".utf8))
        prefixData.append(Data("Content-Disposition: form-data; name=\"\(fileFieldName)\"; filename=\"\(fileName)\"\r\n".utf8))
        prefixData.append(Data("Content-Type: application/octet-stream\r\n\r\n".utf8))
        let suffixData = Data("\r\n--\(boundary)--\r\n".utf8)
        let totalLength = Int64(prefixData.count) + fileSize + Int64(suffixData.count)

        var inputStream: InputStream?
        var outputStream: OutputStream?
        Stream.getBoundStreams(withBufferSize: 65_536, inputStream: &inputStream, outputStream: &outputStream)
        guard let bodyStream = inputStream, let outStream = outputStream else {
            throw RepositoryIssue("无法初始化内存上传流")
        }

        let producerPrefix = prefixData
        let producerSuffix = suffixData
        let producerPath = fileURL.path
        let cancelledFlag = OSAllocatedUnfairLock(initialState: false)
        let streamBox = UncheckedOutputStreamBox(outStream)
        // 使用独立 DispatchQueue 执行阻塞式 OutputStream 写入，绝不在 Swift Concurrency 协作线程池调用 Thread.sleep
        DispatchQueue.global(qos: .utility).async {
            Self.pumpMultipartStream(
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
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("\(totalLength)", forHTTPHeaderField: "Content-Length")
        request.timeoutInterval = 600
        for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        request.httpBodyStream = bodyStream

        try Task.checkCancellation()
        let (data, response) = try await BusinessNetwork.session.data(for: request)
        let httpResp = response as? HTTPURLResponse
        let statusCode = httpResp?.statusCode ?? -1
        return (statusCode, data, httpResp?.allHeaderFields ?? [:])
    }

    private static func formURLEncoded(_ pairs: [(String, String)]) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?")
        return pairs.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
    }

    private static func extractNestedString(from dict: [String: Any], keyPath: String) -> String? {
        let keys = keyPath.split(separator: ".").map(String.init)
        var current: Any = dict
        for key in keys {
            guard let map = current as? [String: Any], let next = map[key] else { return nil }
            current = next
        }
        return current as? String
    }

    static func pumpMultipartStream(
        stream: OutputStream,
        prefix: Data,
        filePath: String,
        suffix: Data,
        cancelledFlag: OSAllocatedUnfairLock<Bool>
    ) {
        stream.open()
        defer { stream.close() }
        func writeAll(_ chunk: Data) -> Bool {
            chunk.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return true }
                var offset = 0
                while offset < chunk.count {
                    if cancelledFlag.withLock({ $0 }) { return false }
                    let n = stream.write(base.advanced(by: offset), maxLength: chunk.count - offset)
                    if n > 0 {
                        offset += n
                    } else if n == 0 {
                        return false
                    } else {
                        if stream.streamStatus == .closed || stream.streamStatus == .error {
                            return false
                        }
                        Thread.sleep(forTimeInterval: 0.002)
                    }
                }
                return true
            }
        }
        guard writeAll(prefix) else { return }
        guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: filePath)) else { return }
        defer { try? handle.close() }
        while !cancelledFlag.withLock({ $0 }) {
            guard let chunk = try? handle.read(upToCount: 65_536), !chunk.isEmpty else { break }
            if !writeAll(chunk) { return }
        }
        _ = writeAll(suffix)
    }
}

/// 专用于将单生产者独占的 `OutputStream` 移交至独立 DispatchQueue 写入线程（生产端全程独占访问）。
nonisolated final class UncheckedOutputStreamBox: @unchecked Sendable {
    let stream: OutputStream
    init(_ stream: OutputStream) { self.stream = stream }
}
