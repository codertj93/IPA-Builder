import Foundation

nonisolated struct ASCCredentials: Sendable, Equatable {
    var keyID: String
    var issuerID: String
    var p8KeyPath: String

    var isValid: Bool {
        !keyID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !issuerID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !p8KeyPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

nonisolated struct ASCBuildLookupResult: Sendable, Equatable {
    var buildID: String
    var version: String
    var processingState: ASCBuildProcessingState
}

nonisolated struct ASCDeviceRegistrationResult: Sendable, Equatable {
    var succeeded: Bool
    var deviceID: String?
    var message: String
}

/// v1.2.0 App Store Connect 原生 API 服务（纯 Swift CryptoKit ES256 JWT，零 Fastlane/Ruby 依赖）
/// 覆盖：TestFlight 云端处理态追踪、免手动出口合规、What to Test 同步、测试群组分发、一键注册真机 UDID 与同步描述文件
nonisolated enum AppStoreConnectAPIService {
    private static let baseURL = "https://api.appstoreconnect.apple.com/v1"

    static func makeAuthorizationToken(credentials: ASCCredentials) throws -> String {
        let fm = FileManager.default
        let path = credentials.p8KeyPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard fm.fileExists(atPath: path),
              let pem = try? String(contentsOfFile: path, encoding: .utf8) else {
            throw AppleES256JWTBuilder.JWTError.missingCredentials
        }
        return try AppleES256JWTBuilder.makeToken(
            keyID: credentials.keyID,
            issuerID: credentials.issuerID,
            audience: "appstoreconnect-v1",
            privateKeyPEM: pem,
            ttlSeconds: 600
        )
    }

    // MARK: - App & Build Processing Lookup

    static func findAppID(bundleID: String, token: String) async -> String? {
        var comps = URLComponents(string: "\(baseURL)/apps")
        comps?.queryItems = [URLQueryItem(name: "filter[bundleId]", value: bundleID)]
        guard let url = comps?.url else { return nil }
        guard let (data, status) = await performRequest(url: url, method: "GET", token: token),
              (200...299).contains(status) else { return nil }
        return parseAppIDJSON(data)
    }

    static func fetchBuildState(appID: String, buildNumber: String, token: String) async -> ASCBuildLookupResult? {
        var comps = URLComponents(string: "\(baseURL)/builds")
        comps?.queryItems = [
            URLQueryItem(name: "filter[app]", value: appID),
            URLQueryItem(name: "filter[version]", value: buildNumber),
            URLQueryItem(name: "sort", value: "-uploadedDate"),
            URLQueryItem(name: "limit", value: "5")
        ]
        guard let url = comps?.url else { return nil }
        guard let (data, status) = await performRequest(url: url, method: "GET", token: token),
              (200...299).contains(status) else { return nil }
        return parseBuildStateJSON(data)
    }

    // MARK: - Post-Processing Automation (Export Compliance + What to Test + Beta Groups)

    static func setExportCompliance(buildID: String, usesNonExemptEncryption: Bool, token: String) async -> Bool {
        guard let url = URL(string: "\(baseURL)/builds/\(buildID)") else { return false }
        let body: [String: Any] = [
            "data": [
                "id": buildID,
                "type": "builds",
                "attributes": ["usesNonExemptEncryption": usesNonExemptEncryption]
            ]
        ]
        guard let (_, status) = await performRequest(url: url, method: "PATCH", token: token, jsonBody: body) else {
            return false
        }
        return (200...299).contains(status)
    }

    static func syncWhatToTest(buildID: String, locale: String = "zh-Hans", whatsNew: String, token: String) async -> Bool {
        let trimmed = whatsNew.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let postURL = URL(string: "\(baseURL)/betaBuildLocalizations") else { return false }
        let body: [String: Any] = [
            "data": [
                "type": "betaBuildLocalizations",
                "attributes": [
                    "locale": locale,
                    "whatsNew": String(trimmed.prefix(4000))
                ],
                "relationships": [
                    "build": [
                        "data": ["type": "builds", "id": buildID]
                    ]
                ]
            ]
        ]
        guard let (_, status) = await performRequest(url: postURL, method: "POST", token: token, jsonBody: body) else {
            return false
        }
        return (200...299).contains(status) || status == 409
    }

    static func dispatchToBetaGroups(buildID: String, appID: String, groupNames: [String], token: String) async -> Int {
        let targetNames = Set(groupNames.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
        guard !targetNames.isEmpty, let listURL = URL(string: "\(baseURL)/apps/\(appID)/betaGroups?limit=50") else { return 0 }
        guard let (data, status) = await performRequest(url: listURL, method: "GET", token: token),
              (200...299).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let groups = json["data"] as? [[String: Any]] else { return 0 }

        var dispatched = 0
        for grp in groups {
            guard let gid = grp["id"] as? String,
                  let attrs = grp["attributes"] as? [String: Any],
                  let name = attrs["name"] as? String,
                  targetNames.contains(name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()),
                  let relURL = URL(string: "\(baseURL)/betaGroups/\(gid)/relationships/builds") else { continue }
            let body: [String: Any] = ["data": [["type": "builds", "id": buildID]]]
            if let (_, st) = await performRequest(url: relURL, method: "POST", token: token, jsonBody: body),
               (200...299).contains(st) {
                dispatched += 1
            }
        }
        return dispatched
    }

    // MARK: - One-Click Device UDID Registration & Active Profiles Sync

    static func registerDeviceUDID(name: String, udid: String, credentials: ASCCredentials) async -> ASCDeviceRegistrationResult {
        let token: String
        do {
            token = try makeAuthorizationToken(credentials: credentials)
        } catch {
            return ASCDeviceRegistrationResult(succeeded: false, deviceID: nil, message: error.localizedDescription)
        }
        guard let url = URL(string: "\(baseURL)/devices") else {
            return ASCDeviceRegistrationResult(succeeded: false, deviceID: nil, message: "无效请求地址")
        }
        let body: [String: Any] = [
            "data": [
                "type": "devices",
                "attributes": [
                    "name": name.isEmpty ? "iOS Test Device" : name,
                    "udid": udid.trimmingCharacters(in: .whitespacesAndNewlines),
                    "platform": "IOS"
                ]
            ]
        ]
        guard let (data, status) = await performRequest(url: url, method: "POST", token: token, jsonBody: body) else {
            return ASCDeviceRegistrationResult(succeeded: false, deviceID: nil, message: "连接 App Store Connect 失败")
        }
        return parseDeviceRegistrationResponse(data: data, statusCode: status, udid: udid)
    }

    static func syncActiveProfilesToLocalXcode(credentials: ASCCredentials) async -> (succeeded: Bool, count: Int, message: String) {
        let token: String
        do {
            token = try makeAuthorizationToken(credentials: credentials)
        } catch {
            return (false, 0, error.localizedDescription)
        }
        guard let url = URL(string: "\(baseURL)/profiles?filter[profileState]=ACTIVE&limit=100") else {
            return (false, 0, "请求构造失败")
        }
        guard let (data, status) = await performRequest(url: url, method: "GET", token: token),
              (200...299).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = json["data"] as? [[String: Any]] else {
            return (false, 0, "拉取云端活跃描述文件失败，请核对 API Key 权限")
        }

        let fm = FileManager.default
        let targetDir = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Developer/Xcode/UserData/Provisioning Profiles")
        try? fm.createDirectory(at: targetDir, withIntermediateDirectories: true)

        var saved = 0
        for item in entries {
            guard let attrs = item["attributes"] as? [String: Any],
                  let uuid = attrs["uuid"] as? String,
                  let b64 = attrs["profileContent"] as? String,
                  let rawData = Data(base64Encoded: b64) else { continue }
            let dest = targetDir.appendingPathComponent("\(uuid).mobileprovision")
            if (try? rawData.write(to: dest, options: .atomic)) != nil {
                saved += 1
            }
        }
        return (true, saved, "已同步 \(saved) 个云端活跃描述文件至本机 Xcode 目录")
    }

    // MARK: - Pure JSON Parsers (Unit Testable)

    static func parseAppIDJSON(_ data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]],
              let first = list.first,
              let id = first["id"] as? String else { return nil }
        return id
    }

    static func parseBuildStateJSON(_ data: Data) -> ASCBuildLookupResult? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]],
              let first = list.first,
              let id = first["id"] as? String,
              let attrs = first["attributes"] as? [String: Any] else { return nil }
        let ver = (attrs["version"] as? String) ?? ""
        let rawState = ((attrs["processingState"] as? String) ?? "").uppercased()
        let state: ASCBuildProcessingState
        switch rawState {
        case "PROCESSING": state = .processing
        case "VALID": state = .valid
        case "FAILED": state = .failed
        case "INVALID": state = .invalid
        default: state = .uploaded
        }
        return ASCBuildLookupResult(buildID: id, version: ver, processingState: state)
    }

    static func parseDeviceRegistrationResponse(data: Data, statusCode: Int, udid: String) -> ASCDeviceRegistrationResult {
        if (200...299).contains(statusCode) {
            let id = ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["data"] as? [String: Any])?["id"] as? String
            return ASCDeviceRegistrationResult(succeeded: true, deviceID: id, message: "已成功将设备 UDID (\(udid)) 注册至 Apple Developer 后台")
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let errors = json["errors"] as? [[String: Any]],
           let first = errors.first {
            let detail = (first["detail"] as? String) ?? (first["title"] as? String) ?? "HTTP \(statusCode)"
            if detail.lowercased().contains("already exists") || detail.lowercased().contains("duplicate") {
                return ASCDeviceRegistrationResult(succeeded: true, deviceID: nil, message: "该设备 UDID 已存在于 Apple Developer 设备列表中，可直接同步描述文件")
            }
            return ASCDeviceRegistrationResult(succeeded: false, deviceID: nil, message: "注册失败：\(detail)")
        }
        return ASCDeviceRegistrationResult(succeeded: false, deviceID: nil, message: "App Store Connect 返回错误 HTTP \(statusCode)")
    }

    // MARK: - HTTP Helper

    private static func performRequest(
        url: URL,
        method: String,
        token: String,
        jsonBody: [String: Any]? = nil
    ) async -> (Data, Int)? {
        var req = URLRequest(url: url, timeoutInterval: 25)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let jsonBody {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: jsonBody)
        }
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            return (data, code)
        } catch {
            return nil
        }
    }
}
