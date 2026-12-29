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

    // MARK: - TestFlight Release Cockpit & Pre-Build Conflict Check

    static func fetchRecentBuilds(
        bundleID: String,
        credentials: ASCCredentials,
        limit: Int = 10
    ) async -> (succeeded: Bool, appID: String?, builds: [ASCBuildSummaryItem], message: String) {
        let token: String
        do {
            token = try makeAuthorizationToken(credentials: credentials)
        } catch {
            return (false, nil, [], error.localizedDescription)
        }
        guard let appID = await findAppID(bundleID: bundleID, token: token) else {
            return (false, nil, [], "未在 App Store Connect 中找到 Bundle ID「\(bundleID)」对应的应用")
        }
        var comps = URLComponents(string: "\(baseURL)/builds")
        comps?.queryItems = [
            URLQueryItem(name: "filter[app]", value: appID),
            URLQueryItem(name: "include", value: "preReleaseVersion,betaBuildLocalizations,betaGroups,buildBetaDetail"),
            URLQueryItem(name: "sort", value: "-uploadedDate"),
            URLQueryItem(name: "limit", value: String(max(1, min(limit, 20))))
        ]
        guard let url = comps?.url else {
            return (false, appID, [], "构造 TestFlight 查询请求失败")
        }
        guard let (data, status) = await performRequest(url: url, method: "GET", token: token),
              (200...299).contains(status) else {
            return (false, appID, [], "拉取 TestFlight 构建列表失败，请检查网络连接与 API Key 权限")
        }
        let builds = parseRecentBuildsJSON(data)
        return (true, appID, builds, "已拉取最近 \(builds.count) 条云端构建记录")
    }

    static func fetchLatestBuildNumber(bundleID: String, credentials: ASCCredentials) async -> Int? {
        let res = await fetchRecentBuilds(bundleID: bundleID, credentials: credentials, limit: 10)
        guard res.succeeded else { return nil }
        return res.builds.compactMap { Int($0.buildNumber.trimmingCharacters(in: .whitespacesAndNewlines)) }.max()
    }

    static func submitBuildForExternalBetaReview(
        buildID: String,
        credentials: ASCCredentials
    ) async -> (succeeded: Bool, message: String) {
        let token: String
        do {
            token = try makeAuthorizationToken(credentials: credentials)
        } catch {
            return (false, error.localizedDescription)
        }
        guard let url = URL(string: "\(baseURL)/betaAppReviewSubmissions") else {
            return (false, "构造外测提交请求失败")
        }
        let body: [String: Any] = [
            "data": [
                "type": "betaAppReviewSubmissions",
                "relationships": [
                    "build": [
                        "data": ["type": "builds", "id": buildID]
                    ]
                ]
            ]
        ]
        guard let (data, status) = await performRequest(url: url, method: "POST", token: token, jsonBody: body) else {
            return (false, "连接 App Store Connect 失败")
        }
        if (200...299).contains(status) {
            return (true, "已成功提交 TestFlight 外部测试审核")
        }
        if status == 409 {
            guard let readURL = URL(string: "\(baseURL)/builds/\(buildID)/betaAppReviewSubmission"),
                  let (observed, code) = await performRequest(url: readURL, method: "GET", token: token), code == 200 else {
                return (false, "审核请求冲突，无法核对审核资源")
            }
            return (false, await reviewObservation(observed))
        }
        let detail = parseFirstASCErrorDetail(data) ?? "HTTP \(status)"
        return (false, "提交外测审核失败：\(detail)")
    }

    static func fetchBetaGroupNames(appID: String, credentials: ASCCredentials) async -> [String] {
        guard let token = try? makeAuthorizationToken(credentials: credentials),
              let url = URL(string: "\(baseURL)/apps/\(appID)/betaGroups?limit=50"),
              let (data, status) = await performRequest(url: url, method: "GET", token: token),
              (200...299).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let groups = json["data"] as? [[String: Any]] else {
            return []
        }
        return groups.compactMap { ($0["attributes"] as? [String: Any])?["name"] as? String }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    // MARK: - One-Click Real Device UDID Authorization & Safe Profile Update

    static func fetchProfilesForBundleID(
        bundleID: String,
        credentials: ASCCredentials
    ) async -> (succeeded: Bool, candidates: [ASCProfileCandidate], message: String) {
        let token: String
        do {
            token = try makeAuthorizationToken(credentials: credentials)
        } catch {
            return (false, [], error.localizedDescription)
        }
        var comps = URLComponents(string: "\(baseURL)/profiles")
        comps?.queryItems = [
            URLQueryItem(name: "filter[profileState]", value: "ACTIVE"),
            URLQueryItem(name: "include", value: "bundleId,certificates,devices"),
            URLQueryItem(name: "limit", value: "100")
        ]
        guard let url = comps?.url,
              let (data, status) = await performRequest(url: url, method: "GET", token: token),
              (200...299).contains(status) else {
            return (false, [], "拉取云端描述文件列表失败，请检查 API Key 是否具备管理描述文件权限")
        }
        let candidates = parseProfileCandidatesJSON(data, targetBundleID: bundleID)
        if candidates.isEmpty {
            return (true, [], "云端暂未找到匹配「\(bundleID)」的 Development 或 Ad-Hoc 描述文件")
        }
        return (true, candidates, "已匹配 \(candidates.count) 份可授权描述文件")
    }

    static func findDeviceResourceID(udid: String, token: String) async -> String? {
        var comps = URLComponents(string: "\(baseURL)/devices")
        comps?.queryItems = [URLQueryItem(name: "filter[udid]", value: udid.trimmingCharacters(in: .whitespacesAndNewlines))]
        guard let url = comps?.url,
              let (data, status) = await performRequest(url: url, method: "GET", token: token),
              (200...299).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]],
              let first = list.first,
              let id = first["id"] as? String else {
            return nil
        }
        return id
    }

    /// 安全授权真机并同步描述文件：
    /// - `.createNewSafe`（默认）：新增包含此设备的新描述文件并写入本机 Xcode 目录，绝不删除原件。
    /// - `.replaceAfterVerify`：先创建并验证下载写盘成功，再清理云端与本地旧件，杜绝误删失活。
    static func authorizeDeviceAndSyncProfile(
        deviceName: String,
        udid: String,
        candidate: ASCProfileCandidate,
        strategy: ASCProfileUpdateStrategy,
        credentials: ASCCredentials
    ) async -> (succeeded: Bool, installedProfilePath: String?, message: String) {
        let token: String
        do {
            token = try makeAuthorizationToken(credentials: credentials)
        } catch {
            return (false, nil, error.localizedDescription)
        }

        // Step 1: 注册或查询设备 Resource ID
        let cleanUDID = udid.trimmingCharacters(in: .whitespacesAndNewlines)
        var deviceResourceID: String?
        let regResult = await registerDeviceUDID(name: deviceName, udid: cleanUDID, credentials: credentials)
        if !regResult.succeeded {
            return (false, nil, regResult.message)
        }
        deviceResourceID = regResult.deviceID
        if deviceResourceID == nil {
            deviceResourceID = await findDeviceResourceID(udid: cleanUDID, token: token)
        }
        guard let resolvedDeviceID = deviceResourceID else {
            return (false, nil, "设备已注册，但未能获取 Apple 设备资源 ID，请稍后重试")
        }

        var mergedDeviceIDs = candidate.deviceIDs
        if !mergedDeviceIDs.contains(resolvedDeviceID) {
            mergedDeviceIDs.append(resolvedDeviceID)
        }
        guard !candidate.certificateIDs.isEmpty else {
            return (false, nil, "源描述文件未包含有效签名证书，无法自动生成新描述文件")
        }

        // Step 2: 始终先创建新描述文件（先建后验），名称严格符合 Apple <= 96 字符且无非法符号限制
        let stamp = Self.shortTimestampTag()
        let newProfileName = Self.makeSafeProfileName(base: candidate.name, strategy: strategy, stamp: stamp)

        guard let createURL = URL(string: "\(baseURL)/profiles") else {
            return (false, nil, "构造创建描述文件请求失败")
        }

        let createBody: [String: Any] = [
            "data": [
                "type": "profiles",
                "attributes": [
                    "name": newProfileName,
                    "profileType": candidate.profileType
                ],
                "relationships": [
                    "bundleId": [
                        "data": ["type": "bundleIds", "id": candidate.bundleIDResourceID]
                    ],
                    "certificates": [
                        "data": candidate.certificateIDs.map { ["type": "certificates", "id": $0] }
                    ],
                    "devices": [
                        "data": mergedDeviceIDs.map { ["type": "devices", "id": $0] }
                    ]
                ]
            ]
        ]

        guard let (createData, createStatus) = await performRequest(url: createURL, method: "POST", token: token, jsonBody: createBody) else {
            return (false, nil, "创建新描述文件时网络请求失败（原描述文件未受影响）")
        }
        guard (200...299).contains(createStatus),
              let createdJSON = try? JSONSerialization.jsonObject(with: createData) as? [String: Any],
              let createdItem = createdJSON["data"] as? [String: Any],
              let attrs = createdItem["attributes"] as? [String: Any],
              let newUUID = attrs["uuid"] as? String,
              let b64 = attrs["profileContent"] as? String,
              let rawData = Data(base64Encoded: b64),
              !rawData.isEmpty else {
            let detail = parseFirstASCErrorDetail(createData) ?? "HTTP \(createStatus)"
            return (false, nil, "生成新描述文件失败（原件已完整保留）：\(detail)")
        }

        // Step 3: 原子写入 Xcode Provisioning Profiles 目录并校验落盘
        let fm = FileManager.default
        let targetDir = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Developer/Xcode/UserData/Provisioning Profiles")
        do {
            try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
            let destURL = targetDir.appendingPathComponent("\(newUUID).mobileprovision")
            try rawData.write(to: destURL, options: .atomic)
            guard fm.fileExists(atPath: destURL.path),
                  let writtenSize = (try? fm.attributesOfItem(atPath: destURL.path)[.size] as? NSNumber)?.intValue,
                  writtenSize > 256 else {
                return (false, nil, "新描述文件校验失败（原件已完整保留）")
            }

            // Step 4: 仅当用户明确选择「先建后清」且新件已校验落盘后，再清理旧件
            if strategy == .replaceAfterVerify, !candidate.id.isEmpty,
               let deleteURL = URL(string: "\(baseURL)/profiles/\(candidate.id)") {
                _ = await performRequest(url: deleteURL, method: "DELETE", token: token)
                let oldLocal = targetDir.appendingPathComponent("\(candidate.uuid).mobileprovision")
                if fm.fileExists(atPath: oldLocal.path) {
                    try? fm.removeItem(at: oldLocal)
                }
                return (true, destURL.path, "已注册设备并安全替换描述文件「\(newProfileName)」，本地 Xcode 已同步")
            }

            return (true, destURL.path, "已注册设备并新增描述文件「\(newProfileName)」（原描述文件已完整保留）")
        } catch {
            return (false, nil, "写入本机描述文件失败（原件已保留）：\(error.localizedDescription)")
        }
    }

    /// 构造符合 Apple Developer 约束的安全描述文件名称（去除旧后缀、清理方括号、总长严格 <= 96 字符）
    static func makeSafeProfileName(base: String, strategy: ASCProfileUpdateStrategy, stamp: String) -> String {
        var cleaned = base.trimmingCharacters(in: .whitespacesAndNewlines)
        // 剥离历史追加的后缀，防止重复授权导致名称无限拉长
        if let range = cleaned.range(of: #"\s*[\(\[](?:UDID|Updated)\s+[0-9\-]+[\)\]]$"#, options: .regularExpression) {
            cleaned.removeSubrange(range)
        }
        cleaned = cleaned
            .replacingOccurrences(of: "[", with: "(")
            .replacingOccurrences(of: "]", with: ")")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty { cleaned = "IPA Builder Profile" }
        let suffix = strategy == .createNewSafe ? " (UDID \(stamp))" : " (Updated \(stamp))"
        let maxBaseLen = max(12, 96 - suffix.count)
        let prefix = cleaned.count > maxBaseLen ? String(cleaned.prefix(maxBaseLen)).trimmingCharacters(in: .whitespaces) : cleaned
        return "\(prefix)\(suffix)"
    }

    private static func shortTimestampTag() -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "MMdd-HHmm"
        return df.string(from: Date())
    }

    private static func parseFirstASCErrorDetail(_ data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let errors = json["errors"] as? [[String: Any]],
              let first = errors.first else { return nil }
        return (first["detail"] as? String) ?? (first["title"] as? String)
    }

    // MARK: - Pure JSON Parsers (Unit Testable)

    static func parseRecentBuildsJSON(_ data: Data) -> [ASCBuildSummaryItem] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]] else { return [] }

        let included = (json["included"] as? [[String: Any]]) ?? []
        var preReleaseMap: [String: String] = [:]
        var betaDetailMap: [String: String] = [:]
        var localizationMap: [String: String] = [:]
        var betaGroupMap: [String: String] = [:]

        for inc in included {
            guard let id = inc["id"] as? String,
                  let type = inc["type"] as? String,
                  let attrs = inc["attributes"] as? [String: Any] else { continue }
            switch type {
            case "preReleaseVersions":
                if let v = attrs["version"] as? String { preReleaseMap[id] = v }
            case "buildBetaDetails":
                if let st = (attrs["externalBuildState"] as? String) ?? (attrs["internalBuildState"] as? String) {
                    betaDetailMap[id] = st
                }
            case "betaBuildLocalizations":
                if let wn = attrs["whatsNew"] as? String, !wn.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    localizationMap[id] = wn
                }
            case "betaGroups":
                if let name = attrs["name"] as? String { betaGroupMap[id] = name }
            default:
                break
            }
        }

        let isoWithFrac = ISO8601DateFormatter()
        isoWithFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoBasic = ISO8601DateFormatter()
        isoBasic.formatOptions = [.withInternetDateTime]

        return list.compactMap { item -> ASCBuildSummaryItem? in
            guard let id = item["id"] as? String,
                  let attrs = item["attributes"] as? [String: Any] else { return nil }
            let buildNumber = (attrs["version"] as? String) ?? ""
            let rawState = ((attrs["processingState"] as? String) ?? "").uppercased()
            let state: ASCBuildProcessingState
            switch rawState {
            case "PROCESSING": state = .processing
            case "VALID": state = .valid
            case "FAILED": state = .failed
            case "INVALID": state = .invalid
            default: state = .uploaded
            }
            let uploadedDate: Date? = {
                guard let raw = attrs["uploadedDate"] as? String else { return nil }
                return isoWithFrac.date(from: raw) ?? isoBasic.date(from: raw)
            }()
            let usesEncryption = attrs["usesNonExemptEncryption"] as? Bool

            let rels = item["relationships"] as? [String: Any]
            let preRelID = ((rels?["preReleaseVersion"] as? [String: Any])?["data"] as? [String: Any])?["id"] as? String
            let version = preRelID.flatMap { preReleaseMap[$0] } ?? ""

            let betaDetailID = ((rels?["buildBetaDetail"] as? [String: Any])?["data"] as? [String: Any])?["id"] as? String
            let betaReviewState = betaDetailID.flatMap { betaDetailMap[$0] }

            let locData = ((rels?["betaBuildLocalizations"] as? [String: Any])?["data"] as? [[String: Any]]) ?? []
            let whatsNew = locData.compactMap { ($0["id"] as? String).flatMap { localizationMap[$0] } }.first

            let grpData = ((rels?["betaGroups"] as? [String: Any])?["data"] as? [[String: Any]]) ?? []
            let groups = grpData.compactMap { ($0["id"] as? String).flatMap { betaGroupMap[$0] } }

            return ASCBuildSummaryItem(
                id: id,
                version: version,
                buildNumber: buildNumber,
                uploadedDate: uploadedDate,
                processingState: state,
                usesNonExemptEncryption: usesEncryption,
                betaReviewState: betaReviewState,
                whatsNew: whatsNew,
                assignedBetaGroups: groups
            )
        }
    }

    static func parseProfileCandidatesJSON(_ data: Data, targetBundleID: String) -> [ASCProfileCandidate] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]] else { return [] }
        let included = (json["included"] as? [[String: Any]]) ?? []
        var bundleIdentifierByID: [String: String] = [:]
        for inc in included {
            if (inc["type"] as? String) == "bundleIds",
               let id = inc["id"] as? String,
               let attrs = inc["attributes"] as? [String: Any],
               let identifier = attrs["identifier"] as? String {
                bundleIdentifierByID[id] = identifier
            }
        }

        let isoWithFrac = ISO8601DateFormatter()
        isoWithFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoBasic = ISO8601DateFormatter()
        isoBasic.formatOptions = [.withInternetDateTime]

        let cleanTarget = targetBundleID.trimmingCharacters(in: .whitespacesAndNewlines)

        return list.compactMap { item -> ASCProfileCandidate? in
            guard let id = item["id"] as? String,
                  let attrs = item["attributes"] as? [String: Any],
                  let name = attrs["name"] as? String,
                  let uuid = attrs["uuid"] as? String,
                  let pType = attrs["profileType"] as? String else { return nil }
            guard pType == "IOS_APP_DEVELOPMENT" || pType == "IOS_APP_ADHOC" else { return nil }

            let rels = item["relationships"] as? [String: Any]
            guard let bundleRelID = ((rels?["bundleId"] as? [String: Any])?["data"] as? [String: Any])?["id"] as? String else {
                return nil
            }
            if !cleanTarget.isEmpty, let pattern = bundleIdentifierByID[bundleRelID] {
                let matches: Bool = {
                    if pattern == "*" { return true }
                    if pattern == cleanTarget { return true }
                    if pattern.hasSuffix(".*") {
                        let prefix = String(pattern.dropLast(1))
                        return cleanTarget.hasPrefix(prefix)
                    }
                    return false
                }()
                if !matches { return nil }
            }

            let certData = ((rels?["certificates"] as? [String: Any])?["data"] as? [[String: Any]]) ?? []
            let certIDs = certData.compactMap { $0["id"] as? String }
            let devData = ((rels?["devices"] as? [String: Any])?["data"] as? [[String: Any]]) ?? []
            let devIDs = devData.compactMap { $0["id"] as? String }
            let expDate: Date? = {
                guard let raw = attrs["expirationDate"] as? String else { return nil }
                return isoWithFrac.date(from: raw) ?? isoBasic.date(from: raw)
            }()

            return ASCProfileCandidate(
                id: id,
                name: name,
                uuid: uuid,
                profileType: pType,
                bundleIDResourceID: bundleRelID,
                certificateIDs: certIDs,
                deviceIDs: devIDs,
                expirationDate: expDate
            )
        }
    }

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
        jsonBody: [String: Any]? = nil,
        encoded: Data? = nil
    ) async -> (Data, Int)? {
        var req = URLRequest(url: url, timeoutInterval: 25)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let encoded {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = encoded
        } else if let jsonBody {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: jsonBody)
        }
        do {
            let (data, resp) = try await BusinessNetwork.session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            return (data, code)
        } catch {
            return nil
        }
    }
}

extension AppStoreConnectAPIService {
    /// 组名仅供展示，写入和回读均以服务端资源标识为准。
    struct BetaGroup: Decodable, Sendable, Equatable {
        /// 自动通知或全量分组都会扩大审批范围。
        struct Attributes: Decodable, Sendable, Equatable {
            let name: String
            let isInternalGroup: Bool
            let hasAccessToAllBuilds: Bool?
            let publicLinkEnabled: Bool?
            let feedbackEnabled: Bool?
            let autoNotifyEnabled: Bool?
        }
        let id: String
        let attributes: Attributes
    }

    /// 资源现状只用于人工核对，不能据此归因本次冲突请求。
    static func reviewObservation(_ data: Data) -> String {
        /// 审核资源与构建分开返回。
        struct Review: Decodable {
            /// 仅展示经过校验的资源标识。
            struct Resource: Decodable { let type: String; let id: UUID }
            let data: Resource
        }
        guard let review = try? JSONDecoder().decode(Review.self, from: data),
              review.data.type == "betaAppReviewSubmissions" else { return "审核请求冲突，审核资源未知" }
        return "审核请求冲突，已有审核资源 \(review.data.id)，本次提交待核对"
    }

    /// 分页链接必须留在原资源，避免携带令牌跳向其他服务或跨组查询。
    private struct Page<Element: Decodable>: Decodable {
        let data: [Element]
        let links: Links
        /// 末页没有下一页地址。
        struct Links: Decodable { let next: URL? }
    }

    /// - Parameters:
    ///   - first: 已验证的首个资源地址。
    ///   - read: 仅返回成功响应正文。
    /// - Returns: 完整且无循环的分页结果。
    /// - Throws: 分页断裂、响应错误、超限或任务取消。
    private static func pages<Element: Decodable>(_ first: URL, read: (URL) async -> Data?) async throws -> [Element] {
        var next: URL? = first
        var visited = Set<URL>()
        var rows = [Element]()
        while let url = next {
            try Task.checkCancellation()
            guard url.scheme == first.scheme, url.host == first.host, url.port == first.port,
                  url.user == nil, url.password == nil, url.fragment == nil,
                  url.path(percentEncoded: true) == first.path(percentEncoded: true),
                  visited.count < 100, visited.insert(url).inserted,
                  let bytes = await read(url) else { throw RepositoryIssue("分页核对未完成") }
            let page = try JSONDecoder().decode(Page<Element>.self, from: bytes)
            rows.append(contentsOf: page.data)
            next = page.links.next
        }
        return rows
    }

    static func reviewedGroups(appID: String, token: String) async throws -> [BetaGroup] {
        guard appID.allSatisfy(\.isNumber), !appID.isEmpty,
              let url = URL(string: "\(baseURL)/apps/\(appID)/betaGroups?limit=200") else { throw RepositoryIssue("应用标识无效") }
        let groups: [BetaGroup] = try await pages(url) { page in
            guard let (data, status) = await performRequest(url: page, method: "GET", token: token), status == 200 else { return nil }
            return data
        }
        guard Set(groups.map(\.id)).count == groups.count, groups.allSatisfy({ UUID(uuidString: $0.id) != nil }) else {
            throw RepositoryIssue("测试组标识无效或重复")
        }
        return groups
    }

    static func belongsToApp(buildID: String, appID: String, token: String) async -> Bool {
        /// 校验构建的应用归属，防止跨应用沿用旧选择。
        struct AppResponse: Decodable {
            /// 关系标识独立于展示名称。
            struct Resource: Decodable { let id: String; let type: String }
            let data: Resource
        }
        guard UUID(uuidString: buildID) != nil,
              let url = URL(string: "\(baseURL)/builds/\(buildID)/app"),
              let (bytes, code) = await performRequest(url: url, method: "GET", token: token), code == 200,
              let app = try? JSONDecoder().decode(AppResponse.self, from: bytes) else { return false }
        return app.data.type == "apps" && app.data.id == appID
    }

    /// 未发出请求可重新预览；一旦进入传输，超时和失联均保留未知状态。
    struct AssociationResult {
        let sent: Bool
        let code: Int?
        let linked: Bool
    }

    /// - Parameters:
    ///   - observe: 查询完整关系，第一次在审批后执行，第二次只在受理后执行。
    ///   - write: 已冻结目标的一次写入。
    /// - Returns: 是否已发出、响应码和回读的关系。
    static func checkedAssociation(observe: () async -> Membership, write: () async -> Int?) async -> AssociationResult {
        guard await observe() == .absent, !Task.isCancelled else { return .init(sent: false, code: nil, linked: false) }
        guard let code = await write() else { return .init(sent: true, code: nil, linked: false) }
        guard (200...299).contains(code) else { return .init(sent: true, code: code, linked: false) }
        return .init(sent: true, code: code, linked: await observe() == .present)
    }

    static func associate(_ group: BetaGroup, appID: String, buildID: String, token: String) async -> AssociationResult {
        guard UUID(uuidString: group.id) != nil, UUID(uuidString: buildID) != nil,
              group.attributes.hasAccessToAllBuilds == false, group.attributes.autoNotifyEnabled == false,
              group.attributes.publicLinkEnabled == false,
              await belongsToApp(buildID: buildID, appID: appID, token: token),
              let refreshed = try? await reviewedGroups(appID: appID, token: token),
              refreshed.filter({ $0.attributes.name == group.attributes.name }) == [group],
              !Task.isCancelled, let url = URL(string: "\(baseURL)/betaGroups/\(group.id)/relationships/builds") else {
            return .init(sent: false, code: nil, linked: false)
        }
        return await checkedAssociation {
            await associated(groupID: group.id, buildID: buildID, token: token)
        } write: {
            let body = ["data": [["type": "builds", "id": buildID]]]
            return await performRequest(url: url, method: "POST", token: token, jsonBody: body)?.1
        }
    }

    /// 只有完整查询证实缺失才允许新增关联。
    enum Membership { case present, absent, unknown }

    static func membership(first: URL, buildID: UUID, read: (URL) async -> Data?) async -> Membership {
        /// 仅接受构建资源，其他类型不能证明关系缺失。
        struct Resource: Decodable { let type: String; let id: UUID }
        guard let rows: [Resource] = try? await pages(first, read: read),
              rows.allSatisfy({ $0.type == "builds" }), Set(rows.map(\.id)).count == rows.count else { return .unknown }
        return rows.contains { $0.id == buildID } ? .present : .absent
    }

    static func associated(groupID: String, buildID: String, token: String) async -> Membership {
        guard UUID(uuidString: groupID) != nil, let id = UUID(uuidString: buildID),
              let url = URL(string: "\(baseURL)/betaGroups/\(groupID)/relationships/builds?limit=200") else { return .unknown }
        return await membership(first: url, buildID: id) { page in
            guard let (data, status) = await performRequest(url: page, method: "GET", token: token), status == 200 else { return nil }
            return data
        }
    }
}

extension AppStoreConnectAPIService {
    /// 构建状态与组关系分别读取，防止把关联成功当成已经可测。
    struct GroupBuildResponse: Decodable, Sendable {
        /// 构建资源及有效期。
        struct Resource: Decodable, Sendable {
            let id: String
            let attributes: Attributes
            /// 出口合规采用明确声明，缺字段不推测。
            struct Attributes: Decodable, Sendable {
                let processingState: String
                let expired: Bool?
                let expirationDate: String?
                let usesNonExemptEncryption: Bool?
            }
        }
        /// 单一构建的内外测状态。
        struct Detail: Decodable, Sendable {
            let type: String
            let attributes: Attributes
            /// 内部状态不能替代外部审核。
            struct Attributes: Decodable, Sendable {
                let internalBuildState: String?
                let externalBuildState: String?
            }
        }
        let data: Resource
        let included: [Detail]?

        private static func parseISO8601Date(_ raw: String) -> Date? {
            let withFractional = ISO8601DateFormatter()
            withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = withFractional.date(from: raw) { return date }
            let standard = ISO8601DateFormatter()
            standard.formatOptions = [.withInternetDateTime]
            return standard.date(from: raw)
        }

        func status(internalGroup: Bool, linked: Bool, now: Date) -> String {
            guard linked else { return "未确认关联" }
            let attributes = data.attributes
            guard attributes.processingState == "VALID" else { return "处理状态待核对" }
            guard attributes.usesNonExemptEncryption == false else { return "需核实出口合规" }
            guard attributes.expired == false, let raw = attributes.expirationDate,
                  let date = Self.parseISO8601Date(raw), date > now else { return "有效期不足或未知" }
            let details = (included ?? []).filter { $0.type == "buildBetaDetails" }
            guard details.count == 1, let detail = details.first?.attributes else { return "测试状态未知" }
            let state = internalGroup ? detail.internalBuildState : detail.externalBuildState
            return state == "IN_BETA_TESTING" ? "可测试" : "待核对 · \(state ?? "未知")"
        }
    }

    static func readGroupBuild(_ buildID: String, token: String) async throws -> GroupBuildResponse {
        guard UUID(uuidString: buildID) != nil,
              let url = URL(string: "\(baseURL)/builds/\(buildID)?include=buildBetaDetail"),
              let (data, code) = await performRequest(url: url, method: "GET", token: token), code == 200 else {
            throw RepositoryIssue("无法读取构建状态")
        }
        let result = try JSONDecoder().decode(GroupBuildResponse.self, from: data)
        guard result.data.id == buildID else { throw RepositoryIssue("服务端构建标识不符") }
        return result
    }
}


extension AppStoreConnectAPIService {
    /// 语言、远端对象和旧正文共同限定一次审批。
    struct Localization: Decodable, Equatable, Sendable {
        /// 只核对可见说明，缺省正文与空字符串分开处理。
        struct Fields: Decodable, Equatable, Sendable {
            let locale: String
            let whatsNew: String?
        }
        let type: String
        let id: String
        let attributes: Fields
    }

    static func localization(buildID: String, locale: String, token: String) async throws -> Localization? {
        guard UUID(uuidString: buildID) != nil,
              let first = URL(string: "\(baseURL)/builds/\(buildID)/betaBuildLocalizations?limit=200") else {
            throw RepositoryIssue("构建标识无效")
        }
        let rows: [Localization] = try await pages(first) { url in
            guard let (data, status) = await performRequest(url: url, method: "GET", token: token), status == 200 else { return nil }
            return data
        }
        let matches = rows.filter { $0.attributes.locale.caseInsensitiveCompare(locale) == .orderedSame }
        guard matches.count <= 1, rows.allSatisfy({ $0.type == "betaBuildLocalizations" && UUID(uuidString: $0.id) != nil }) else {
            throw RepositoryIssue("测试说明归属不明确")
        }
        return matches.first
    }

    /// 变更前后按语言复读，发生冲突后不自动改用另一种写入。
    static func syncWhatToTest(buildID: String, locale: String, whatsNew: String, token: String, previous: Localization?) async -> Bool {
        /// 创建关联与覆盖正文使用不同字段，避免更改现有对象的语言。
        struct Request: Encodable {
            /// 关联的构建资源。
            struct Build: Encodable { let id: String; let type = "builds" }
            /// 写入时只发送本次审批的字段。
            struct Resource: Encodable {
                let id: String?
                let type = "betaBuildLocalizations"
                let attributes: [String: String]
                let relationships: [String: [String: Build]]?
            }
            let data: Resource
        }
        do {
            guard try await localization(buildID: buildID, locale: locale, token: token) == previous,
                  !Task.isCancelled, let url = URL(string: baseURL + "/betaBuildLocalizations" + (previous.map { "/" + $0.id } ?? "")) else { return false }
            let request = Request(data: .init(id: previous?.id,
                attributes: previous == nil ? ["locale": locale, "whatsNew": whatsNew] : ["whatsNew": whatsNew],
                relationships: previous == nil ? ["build": ["data": .init(id: buildID)]] : nil))
            guard let (_, code) = await performRequest(url: url, method: previous == nil ? "POST" : "PATCH",
                                                       token: token, encoded: try JSONEncoder().encode(request)),
                  (200...299).contains(code),
                  let observed = try await localization(buildID: buildID, locale: locale, token: token) else { return false }
            return observed.attributes.whatsNew == whatsNew && (previous == nil || observed.id == previous?.id)
        } catch { return false }
    }
}
