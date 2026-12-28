import Foundation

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

    private static func uploadToPgyer(
        ipaPath: String,
        changelog: String,
        profile: DistributionProfile,
        onLog: @escaping @Sendable (BuildLogLevel, String) -> Void
    ) async -> DistributionOutcome {
        let apiKey = profile.pgyerAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else {
            return DistributionOutcome(profileName: profile.name, platform: .pgyer, succeeded: false, message: "未配置蒲公英 API Key")
        }

        onLog(.info, "☁️ [蒲公英] 正在向 Pgyer API v2 申请 COS 上传凭证...")

        // Step 1: getCOSToken
        guard let tokenURL = URL(string: "https://www.pgyer.com/apiv2/app/getCOSToken") else {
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
            let (tokenData, _) = try await BusinessNetwork.session.data(for: tokenReq)
            guard let json = try JSONSerialization.jsonObject(with: tokenData) as? [String: Any] else {
                return DistributionOutcome(profileName: profile.name, platform: .pgyer, succeeded: false, message: "无法解析蒲公英凭证响应")
            }
            let code = json["code"] as? Int ?? -1
            guard code == 0,
                  let dataObj = json["data"] as? [String: Any],
                  let endpoint = dataObj["endpoint"] as? String,
                  let uploadKey = dataObj["key"] as? String,
                  let params = dataObj["params"] as? [String: Any],
                  let uploadURL = URL(string: endpoint) else {
                let errMsg = json["message"] as? String ?? "获取 COS Token 失败 (code=\(code))"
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
                guard var comps = URLComponents(string: "https://www.pgyer.com/apiv2/app/buildInfo") else { continue }
                comps.queryItems = [
                    URLQueryItem(name: "_api_key", value: apiKey),
                    URLQueryItem(name: "buildKey", value: uploadKey)
                ]
                guard let pollURL = comps.url else { continue }
                let (infoData, _) = try await BusinessNetwork.session.data(from: pollURL)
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
                        let msg = infoJson["message"] as? String ?? "云端解析失败 (code=\(infoCode))"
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
            return DistributionOutcome(profileName: profile.name, platform: .pgyer, succeeded: false, message: error.localizedDescription)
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
            let (certData, _) = try await BusinessNetwork.session.data(for: certReq)
            guard let json = try JSONSerialization.jsonObject(with: certData) as? [String: Any],
                  let cert = json["cert"] as? [String: Any],
                  let binary = cert["binary"] as? [String: Any],
                  let uploadURLStr = binary["upload_url"] as? String,
                  let uploadKey = binary["key"] as? String,
                  let uploadToken = binary["token"] as? String,
                  let uploadURL = URL(string: uploadURLStr) else {
                let errText = String(data: certData, encoding: .utf8) ?? "获取 fir.im 上传凭证失败"
                return DistributionOutcome(profileName: profile.name, platform: .firIm, succeeded: false, message: errText)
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
            return DistributionOutcome(profileName: profile.name, platform: .firIm, succeeded: false, message: error.localizedDescription)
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

        // xcrun altool 会自动从 ~/.appstoreconnect/private_keys/AuthKey_<KEYID>.p8 查找密钥
        let fm = FileManager.default
        let privateKeysDir = fm.homeDirectoryForCurrentUser.appendingPathComponent(".appstoreconnect/private_keys")
        let expectedKeyURL = privateKeysDir.appendingPathComponent("AuthKey_\(keyID).p8")
        do {
            try fm.createDirectory(at: privateKeysDir, withIntermediateDirectories: true)
            if !fm.fileExists(atPath: expectedKeyURL.path) {
                try fm.copyItem(at: URL(fileURLWithPath: p8Path), to: expectedKeyURL)
                onLog(.info, "🔑 [TestFlight] 已同步 API Key 至 ~/.appstoreconnect/private_keys/AuthKey_\(keyID).p8")
            }
        } catch {
            onLog(.warning, "⚠️ [TestFlight] 同步 .p8 密钥至默认目录失败：\(error.localizedDescription)")
        }

        onLog(.info, "✈️ [TestFlight] 正在通过 xcrun altool 上传至 App Store Connect...")
        let args = [
            "altool", "--upload-app",
            "--type", "ios",
            "-f", ipaPath,
            "--apiKey", keyID,
            "--apiIssuer", issuerID
        ]
        onLog(.command, "$ xcrun \(args.joined(separator: " "))")

        let res = await ShellRunner.stream(
            executable: "/usr/bin/xcrun",
            arguments: args
        ) { line, isErr in
            let level: BuildLogLevel = isErr && line.lowercased().contains("error") ? .error : .info
            onLog(level, "[altool] \(line)")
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
            let errDetail = res.combinedOutput.split(separator: "\n").suffix(4).joined(separator: " | ")
            return DistributionOutcome(
                profileName: profile.name,
                platform: .testFlight,
                succeeded: false,
                message: "altool 上传失败 (code=\(res.exitCode))：\(errDetail)"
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
        guard let url = URL(string: profile.customUploadURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return DistributionOutcome(profileName: profile.name, platform: .customHTTP, succeeded: false, message: "自定义上传 URL 无效")
        }

        onLog(.info, "🌐 [自定义分发] 正在上传至 \(url.host ?? profile.name)...")
        var headers: [String: String] = [:]
        if !profile.customAuthHeaderName.isEmpty && !profile.customAuthHeaderValue.isEmpty {
            headers[profile.customAuthHeaderName] = profile.customAuthHeaderValue
        }

        do {
            let (status, respData) = try await uploadMultipartFile(
                to: url,
                fields: [("changelog", changelog)],
                fileFieldName: profile.customFileFieldName.isEmpty ? "file" : profile.customFileFieldName,
                filePath: ipaPath,
                headers: headers
            )
            guard (200...299).contains(status) else {
                let bodyText = String(data: respData, encoding: .utf8) ?? ""
                return DistributionOutcome(profileName: profile.name, platform: .customHTTP, succeeded: false, message: "HTTP \(status): \(bodyText.prefix(200))")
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
            return DistributionOutcome(profileName: profile.name, platform: .customHTTP, succeeded: false, message: error.localizedDescription)
        }
    }

    // MARK: - Multipart File Upload Helper (Streamed via Temp File to Avoid RAM Bloat on Large IPAs)

    private static func uploadMultipartFile(
        to url: URL,
        fields: [(String, String)],
        fileFieldName: String,
        filePath: String,
        headers: [String: String]
    ) async throws -> (Int, Data) {
        let boundary = "IPABuilderBoundary-\(UUID().uuidString)"
        let tempBodyURL = FileManager.default.temporaryDirectory.appendingPathComponent("upload-\(UUID().uuidString).multipart")
        defer { try? FileManager.default.removeItem(at: tempBodyURL) }

        FileManager.default.createFile(atPath: tempBodyURL.path, contents: nil)
        let outHandle = try FileHandle(forWritingTo: tempBodyURL)
        defer { try? outHandle.close() }

        func writeString(_ str: String) throws {
            if let d = str.data(using: .utf8) {
                try outHandle.write(contentsOf: d)
            }
        }

        for (name, value) in fields {
            try writeString("--\(boundary)\r\n")
            try writeString("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            try writeString("\(value)\r\n")
        }

        let fileName = URL(fileURLWithPath: filePath).lastPathComponent
            .replacingOccurrences(of: "\"", with: "_")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
        try writeString("--\(boundary)\r\n")
        try writeString("Content-Disposition: form-data; name=\"\(fileFieldName)\"; filename=\"\(fileName)\"\r\n")
        try writeString("Content-Type: application/octet-stream\r\n\r\n")

        // 分块流式写入 IPA 文件，防止几百 MB 的安装包撑爆内存
        let inHandle = try FileHandle(forReadingFrom: URL(fileURLWithPath: filePath))
        defer { try? inHandle.close() }
        while true {
            try Task.checkCancellation()
            guard let chunk = try inHandle.read(upToCount: 1024 * 1024), !chunk.isEmpty else { break }
            try outHandle.write(contentsOf: chunk)
        }

        try writeString("\r\n--\(boundary)--\r\n")
        try outHandle.synchronize()

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 600
        for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
        }

        try Task.checkCancellation()
        let (data, response) = try await BusinessNetwork.session.upload(for: request, fromFile: tempBodyURL)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
        return (statusCode, data)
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
}
