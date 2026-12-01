import Foundation

nonisolated struct IPASizeSegment: Identifiable, Sendable, Hashable {
    var id: String { name }
    var name: String
    var category: String
    var bytes: Int64
    var ratio: Double

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

nonisolated struct IPAInspectionResult: Sendable, Hashable {
    var ipaPath: String
    var fileName: String
    var ipaFileSizeBytes: Int64
    var uncompressedAppBytes: Int64

    var appName: String
    var bundleIdentifier: String
    var version: String
    var buildNumber: String
    var minimumOSVersion: String
    var executableName: String
    var architectures: [String]
    var extractedIconData: Data?

    // 签名与内嵌描述文件信息
    var signingAuthority: String?
    var profileName: String?
    var profileUUID: String?
    var profileType: ProvisioningProfileType?
    var teamName: String?
    var teamID: String?
    var profileCreationDate: Date?
    var profileExpirationDate: Date?
    var provisionedUDIDs: [String]

    // 能力与包体积分析
    var entitlements: [String]
    var urlSchemes: [String]
    var privacyPermissions: [String]
    var topSizeSegments: [IPASizeSegment]
    var allSizeSegments: [IPASizeSegment] = []

    var formattedIPASize: String {
        ByteCountFormatter.string(fromByteCount: ipaFileSizeBytes, countStyle: .file)
    }

    var formattedUncompressedSize: String {
        ByteCountFormatter.string(fromByteCount: uncompressedAppBytes, countStyle: .file)
    }

    var isProfileExpired: Bool {
        guard let exp = profileExpirationDate else { return false }
        return exp < Date()
    }

    var daysUntilExpiration: Int? {
        guard let exp = profileExpirationDate else { return nil }
        return Calendar.current.dateComponents([.day], from: Date(), to: exp).day
    }
}

nonisolated struct IPASegmentDiff: Identifiable, Sendable, Hashable {
    var id: String { "\(category)::\(name)" }
    var name: String
    var category: String
    var baselineBytes: Int64
    var currentBytes: Int64

    var deltaBytes: Int64 { currentBytes - baselineBytes }
    var isAdded: Bool { baselineBytes == 0 && currentBytes > 0 }
    var isRemoved: Bool { baselineBytes > 0 && currentBytes == 0 }

    var formattedDelta: String {
        Self.formatSignedBytes(deltaBytes)
    }

    static func formatSignedBytes(_ delta: Int64) -> String {
        if delta == 0 { return "0 B" }
        let prefix = delta > 0 ? "+" : "-"
        let magnitude = ByteCountFormatter.string(fromByteCount: abs(delta), countStyle: .file)
        return "\(prefix)\(magnitude)"
    }
}

nonisolated struct IPADiffReport: Sendable, Hashable {
    var baseline: IPAInspectionResult
    var current: IPAInspectionResult

    var ipaSizeDeltaBytes: Int64
    var ipaSizeDeltaPercent: Double
    var uncompressedDeltaBytes: Int64
    var uncompressedDeltaPercent: Double

    var segmentDiffs: [IPASegmentDiff]
    var addedEntitlements: [String]
    var removedEntitlements: [String]
    var addedPermissions: [String]
    var removedPermissions: [String]
    var addedURLSchemes: [String]
    var removedURLSchemes: [String]
    var metadataNotes: [String]

    var formattedIPADelta: String { IPASegmentDiff.formatSignedBytes(ipaSizeDeltaBytes) }
    var formattedUncompressedDelta: String { IPASegmentDiff.formatSignedBytes(uncompressedDeltaBytes) }
    var formattedIPAPercent: String {
        let sign = ipaSizeDeltaPercent > 0 ? "+" : ""
        return String(format: "%@%.1f%%", sign, ipaSizeDeltaPercent)
    }
    var formattedUncompressedPercent: String {
        let sign = uncompressedDeltaPercent > 0 ? "+" : ""
        return String(format: "%@%.1f%%", sign, uncompressedDeltaPercent)
    }
    var hasConfigChanges: Bool {
        !addedEntitlements.isEmpty || !removedEntitlements.isEmpty
            || !addedPermissions.isEmpty || !removedPermissions.isEmpty
            || !addedURLSchemes.isEmpty || !removedURLSchemes.isEmpty
            || !metadataNotes.isEmpty
    }
}

nonisolated enum IPAInspectorError: LocalizedError, Sendable {
    case fileNotFound(String)
    case invalidIPA(String)

    var errorDescription: String? {
        switch self {
        case .fileNotFound(let p): return "找不到 IPA 文件：\(p)"
        case .invalidIPA(let msg): return "无法解析该 IPA 安装包：\(msg)"
        }
    }
}

nonisolated enum IPAInspectorService {
    /// 静态深度体检任意 .ipa 文件（签名、描述文件、测试设备 UDID 列表、二进制架构、包体积占比与权限）
    static func inspect(ipaPath: String) async throws -> IPAInspectionResult {
        let fm = FileManager.default
        guard fm.fileExists(atPath: ipaPath) else {
            throw IPAInspectorError.fileNotFound(ipaPath)
        }

        let fileURL = URL(fileURLWithPath: ipaPath)
        let ipaFileSize = (try? fm.attributesOfItem(atPath: ipaPath)[.size] as? Int64) ?? 0

        let tempDir = fm.temporaryDirectory.appendingPathComponent("IPAInspect-\(UUID().uuidString)")
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let unzipRes = await ShellRunner.run(
            executable: "/usr/bin/unzip",
            arguments: ["-qq", ipaPath, "-d", tempDir.path]
        )
        guard unzipRes.succeeded else {
            throw IPAInspectorError.invalidIPA("解压失败（请确认是标准 IPA 压缩包）")
        }

        let payloadDir = tempDir.appendingPathComponent("Payload")
        guard let payloadItems = try? fm.contentsOfDirectory(atPath: payloadDir.path),
              let appFolderName = payloadItems.first(where: { $0.hasSuffix(".app") }) else {
            throw IPAInspectorError.invalidIPA("未在 Payload 目录中找到 .app 主程序包")
        }

        let appURL = payloadDir.appendingPathComponent(appFolderName)
        let infoPlistURL = appURL.appendingPathComponent("Info.plist")

        var plist: [String: Any] = [:]
        if let data = try? Data(contentsOf: infoPlistURL),
           let parsed = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            plist = parsed
        }

        let appName = (plist["CFBundleDisplayName"] as? String)
            ?? (plist["CFBundleName"] as? String)
            ?? appFolderName.replacingOccurrences(of: ".app", with: "")
        let bundleID = (plist["CFBundleIdentifier"] as? String) ?? ""
        let version = (plist["CFBundleShortVersionString"] as? String) ?? ""
        let buildNumber = (plist["CFBundleVersion"] as? String) ?? ""
        let minOS = (plist["MinimumOSVersion"] as? String) ?? ""
        let executableName = (plist["CFBundleExecutable"] as? String) ?? ""

        // 提取架构 (lipo -archs)
        var archs: [String] = []
        if !executableName.isEmpty {
            let execPath = appURL.appendingPathComponent(executableName).path
            if fm.fileExists(atPath: execPath) {
                let lipo = await ShellRunner.run(executable: "/usr/bin/lipo", arguments: ["-archs", execPath])
                if lipo.succeeded {
                    archs = lipo.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                        .split(whereSeparator: { $0.isWhitespace })
                        .map(String.init)
                }
            }
        }

        // 解析代码签名权威机构 (codesign -dvvv)
        var signingAuthority: String? = nil
        let csRes = await ShellRunner.run(executable: "/usr/bin/codesign", arguments: ["-dvvv", appURL.path])
        let csText = csRes.combinedOutput
        for line in csText.split(separator: "\n") {
            let str = String(line)
            if str.hasPrefix("Authority=") {
                signingAuthority = str.replacingOccurrences(of: "Authority=", with: "")
                break
            }
        }

        // 解析内嵌描述文件 embedded.mobileprovision
        var profileName: String? = nil
        var profileUUID: String? = nil
        var profileType: ProvisioningProfileType? = nil
        var teamName: String? = nil
        var teamID: String? = nil
        var creationDate: Date? = nil
        var expirationDate: Date? = nil
        var udids: [String] = []
        var entitlements: [String] = []

        let embeddedProfile = appURL.appendingPathComponent("embedded.mobileprovision").path
        if fm.fileExists(atPath: embeddedProfile) {
            let cms = await ShellRunner.run(executable: "/usr/bin/security", arguments: ["cms", "-D", "-i", embeddedProfile])
            if cms.succeeded,
               let data = cms.stdout.data(using: .utf8),
               let profPlist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                profileName = profPlist["Name"] as? String
                profileUUID = profPlist["UUID"] as? String
                teamName = profPlist["TeamName"] as? String
                teamID = (profPlist["TeamIdentifier"] as? [String])?.first
                creationDate = profPlist["CreationDate"] as? Date
                expirationDate = profPlist["ExpirationDate"] as? Date
                udids = (profPlist["ProvisionedDevices"] as? [String]) ?? []

                let entDict = (profPlist["Entitlements"] as? [String: Any]) ?? [:]
                let getTaskAllow = (entDict["get-task-allow"] as? Bool) ?? false
                let provisionsAll = (profPlist["ProvisionsAllDevices"] as? Bool) ?? false

                if provisionsAll {
                    profileType = .enterprise
                } else if !udids.isEmpty {
                    profileType = getTaskAllow ? .development : .adHoc
                } else {
                    profileType = .appStore
                }

                for key in entDict.keys.sorted() {
                    if key == "aps-environment", let aps = entDict[key] as? String {
                        entitlements.append("Push Notifications (\(aps))")
                    } else if key == "com.apple.developer.associated-domains", let arr = entDict[key] as? [String], !arr.isEmpty {
                        entitlements.append("Associated Domains (\(arr.count))")
                    } else if key == "com.apple.security.application-groups", let arr = entDict[key] as? [String], !arr.isEmpty {
                        entitlements.append("App Groups (\(arr.count))")
                    } else if key == "com.apple.developer.applesignin" {
                        entitlements.append("Sign in with Apple")
                    } else if key == "com.apple.developer.in-app-payments" {
                        entitlements.append("Apple Pay")
                    }
                }
            }
        }

        // URL Schemes & 隐私权限
        var urlSchemes: [String] = []
        if let urlTypes = plist["CFBundleURLTypes"] as? [[String: Any]] {
            for item in urlTypes {
                if let list = item["CFBundleURLSchemes"] as? [String] {
                    urlSchemes.append(contentsOf: list.filter { !$0.isEmpty })
                }
            }
        }
        urlSchemes = Array(Set(urlSchemes)).sorted()

        let knownPerms: [String: String] = [
            "NSCameraUsageDescription": "相机",
            "NSMicrophoneUsageDescription": "麦克风",
            "NSPhotoLibraryUsageDescription": "相册读取",
            "NSPhotoLibraryAddUsageDescription": "相册写入",
            "NSLocationWhenInUseUsageDescription": "使用期间定位",
            "NSLocationAlwaysAndWhenInUseUsageDescription": "始终定位",
            "NSUserTrackingUsageDescription": "ATT 广告追踪",
            "NSBluetoothAlwaysUsageDescription": "蓝牙",
            "NSContactsUsageDescription": "通讯录",
            "NSFaceIDUsageDescription": "Face ID",
            "NSAppleMusicUsageDescription": "媒体资料库",
            "NSLocalNetworkUsageDescription": "本地网络"
        ]
        let perms = plist.keys.sorted().filter { $0.hasSuffix("UsageDescription") }.map { key in
            knownPerms[key] ?? key.replacingOccurrences(of: "UsageDescription", with: "").replacingOccurrences(of: "^NS", with: "", options: .regularExpression)
        }

        // 提取包内真实 AppIcon（优先尝试标准 PNG）
        let iconData = extractIconData(fromAppDir: appURL)

        // 包体积 Top 分布分析（主二进制、Frameworks、PlugIns、资源文件等）
        let (uncompressedBytes, segments, allSegments) = analyzeBundleSizeBreakdown(appURL: appURL, executableName: executableName)

        return IPAInspectionResult(
            ipaPath: ipaPath,
            fileName: fileURL.lastPathComponent,
            ipaFileSizeBytes: ipaFileSize,
            uncompressedAppBytes: uncompressedBytes,
            appName: appName,
            bundleIdentifier: bundleID,
            version: version,
            buildNumber: buildNumber,
            minimumOSVersion: minOS,
            executableName: executableName,
            architectures: archs,
            extractedIconData: iconData,
            signingAuthority: signingAuthority,
            profileName: profileName,
            profileUUID: profileUUID,
            profileType: profileType,
            teamName: teamName,
            teamID: teamID,
            profileCreationDate: creationDate,
            profileExpirationDate: expirationDate,
            provisionedUDIDs: udids,
            entitlements: entitlements,
            urlSchemes: urlSchemes,
            privacyPermissions: perms,
            topSizeSegments: segments,
            allSizeSegments: allSegments
        )
    }

    /// 对比两版 IPA 的体积增减、模块变化、权限与签名差异（baseline -> current）
    static func diff(baseline: IPAInspectionResult, current: IPAInspectionResult) -> IPADiffReport {
        let ipaDelta = current.ipaFileSizeBytes - baseline.ipaFileSizeBytes
        let ipaPct = baseline.ipaFileSizeBytes > 0
            ? (Double(ipaDelta) / Double(baseline.ipaFileSizeBytes)) * 100.0
            : 0.0

        let rawDelta = current.uncompressedAppBytes - baseline.uncompressedAppBytes
        let rawPct = baseline.uncompressedAppBytes > 0
            ? (Double(rawDelta) / Double(baseline.uncompressedAppBytes)) * 100.0
            : 0.0

        let baseSegs = baseline.allSizeSegments.isEmpty ? baseline.topSizeSegments : baseline.allSizeSegments
        let currSegs = current.allSizeSegments.isEmpty ? current.topSizeSegments : current.allSizeSegments

        var baseMap: [String: IPASizeSegment] = [:]
        for seg in baseSegs { baseMap["\(seg.category)::\(seg.name)"] = seg }
        var currMap: [String: IPASizeSegment] = [:]
        for seg in currSegs { currMap["\(seg.category)::\(seg.name)"] = seg }

        let allKeys = Set(baseMap.keys).union(currMap.keys)
        var diffs: [IPASegmentDiff] = []
        for key in allKeys {
            let b = baseMap[key]
            let c = currMap[key]
            let name = c?.name ?? b?.name ?? ""
            let cat = c?.category ?? b?.category ?? "其他文件"
            let d = IPASegmentDiff(
                name: name,
                category: cat,
                baselineBytes: b?.bytes ?? 0,
                currentBytes: c?.bytes ?? 0
            )
            // 过滤掉极微小的 1KB 以内噪点波动，聚焦真实体积变化
            if abs(d.deltaBytes) >= 1024 || d.isAdded || d.isRemoved {
                diffs.append(d)
            }
        }
        diffs.sort { abs($0.deltaBytes) > abs($1.deltaBytes) }

        let baseEnt = Set(baseline.entitlements)
        let currEnt = Set(current.entitlements)
        let basePerm = Set(baseline.privacyPermissions)
        let currPerm = Set(current.privacyPermissions)
        let baseSchemes = Set(baseline.urlSchemes)
        let currSchemes = Set(current.urlSchemes)

        var notes: [String] = []
        if baseline.version != current.version || baseline.buildNumber != current.buildNumber {
            notes.append("版本：v\(baseline.version) (\(baseline.buildNumber)) → v\(current.version) (\(current.buildNumber))")
        }
        if baseline.minimumOSVersion != current.minimumOSVersion {
            notes.append("最低系统：iOS \(baseline.minimumOSVersion) → iOS \(current.minimumOSVersion)")
        }
        if baseline.architectures != current.architectures {
            notes.append("CPU 架构：\(baseline.architectures.joined(separator: "/")) → \(current.architectures.joined(separator: "/"))")
        }
        if baseline.profileType != current.profileType {
            notes.append("签名类型：\(baseline.profileType?.rawValue ?? "未知") → \(current.profileType?.rawValue ?? "未知")")
        }
        if baseline.bundleIdentifier != current.bundleIdentifier {
            notes.append("Bundle ID：\(baseline.bundleIdentifier) → \(current.bundleIdentifier)")
        }

        return IPADiffReport(
            baseline: baseline,
            current: current,
            ipaSizeDeltaBytes: ipaDelta,
            ipaSizeDeltaPercent: ipaPct,
            uncompressedDeltaBytes: rawDelta,
            uncompressedDeltaPercent: rawPct,
            segmentDiffs: Array(diffs.prefix(12)),
            addedEntitlements: Array(currEnt.subtracting(baseEnt)).sorted(),
            removedEntitlements: Array(baseEnt.subtracting(currEnt)).sorted(),
            addedPermissions: Array(currPerm.subtracting(basePerm)).sorted(),
            removedPermissions: Array(basePerm.subtracting(currPerm)).sorted(),
            addedURLSchemes: Array(currSchemes.subtracting(baseSchemes)).sorted(),
            removedURLSchemes: Array(baseSchemes.subtracting(currSchemes)).sorted(),
            metadataNotes: notes
        )
    }

    private static func extractIconData(fromAppDir appURL: URL) -> Data? {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(atPath: appURL.path) else { return nil }
        let iconCandidates = items
            .filter { $0.lowercased().contains("appicon") && $0.lowercased().hasSuffix(".png") }
            .map { appURL.appendingPathComponent($0) }
        guard let largest = iconCandidates.max(by: { lhs, rhs in
            let s1 = (try? lhs.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let s2 = (try? rhs.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return s1 < s2
        }) else {
            return nil
        }
        return try? Data(contentsOf: largest)
    }

    private static func analyzeBundleSizeBreakdown(appURL: URL, executableName: String) -> (Int64, [IPASizeSegment], [IPASizeSegment]) {
        let fm = FileManager.default
        guard let topEntries = try? fm.contentsOfDirectory(atPath: appURL.path) else {
            return (0, [], [])
        }

        var rawItems: [(name: String, category: String, bytes: Int64)] = []
        var totalBytes: Int64 = 0

        for entry in topEntries {
            let itemURL = appURL.appendingPathComponent(entry)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: itemURL.path, isDirectory: &isDir) else { continue }

            if entry == "Frameworks" && isDir.boolValue {
                if let fws = try? fm.contentsOfDirectory(atPath: itemURL.path) {
                    for fw in fws {
                        let fwSize = directoryOrFileSize(itemURL.appendingPathComponent(fw).path)
                        totalBytes += fwSize
                        rawItems.append((fw, "Framework", fwSize))
                    }
                }
            } else {
                let sz = directoryOrFileSize(itemURL.path)
                totalBytes += sz
                let cat: String
                if entry == executableName {
                    cat = "主程序二进制"
                } else if entry == "Assets.car" {
                    cat = "图片资源包"
                } else if entry == "PlugIns" {
                    cat = "App Extensions"
                } else if entry.hasSuffix(".bundle") {
                    cat = "资源 Bundle"
                } else {
                    cat = "其他文件"
                }
                rawItems.append((entry, cat, sz))
            }
        }

        let sorted = rawItems.sorted { $0.bytes > $1.bytes }
        let safeTotal = max(1, totalBytes)
        let all = sorted.map { item in
            IPASizeSegment(
                name: item.name,
                category: item.category,
                bytes: item.bytes,
                ratio: Double(item.bytes) / Double(safeTotal)
            )
        }
        return (totalBytes, Array(all.prefix(8)), all)
    }

    private static func directoryOrFileSize(_ path: String) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return (try? fm.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0
        }
        return ProjectScanner.computeDirectorySize(atPath: path)
    }
}
