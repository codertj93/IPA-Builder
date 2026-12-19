import Foundation
import CryptoKit

nonisolated enum IPACryptStatus: String, Sendable, Hashable {
    case decrypted
    case fairPlayEncrypted
    case unknown

    var title: String {
        switch self {
        case .decrypted: return "未加密 / 可重签 (cryptid=0)"
        case .fairPlayEncrypted: return "App Store FairPlay 加密 (cryptid=1)"
        case .unknown: return "未知加密状态"
        }
    }

    var isResignable: Bool {
        self != .fairPlayEncrypted
    }
}

nonisolated struct IPAAssetCatalogItem: Identifiable, Sendable, Hashable {
    var id: String { "\(name)-\(idiom)-\(scale)-\(sizeBytes)" }
    var name: String
    var assetType: String
    var idiom: String
    var scale: Int
    var sizeBytes: Int64

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}

nonisolated struct IPADuplicateAssetGroup: Identifiable, Sendable, Hashable {
    var id: String { sha256 }
    var sha256: String
    var fileSizeBytes: Int64
    var relativePaths: [String]

    var wastedBytes: Int64 {
        guard relativePaths.count > 1 else { return 0 }
        return fileSizeBytes * Int64(relativePaths.count - 1)
    }

    var formattedWasted: String {
        ByteCountFormatter.string(fromByteCount: wastedBytes, countStyle: .file)
    }
}

nonisolated struct IPAPrivacyManifestReport: Sendable, Hashable {
    var hasMainManifest: Bool = false
    var declaredTracking: Bool = false
    var trackingDomains: [String] = []
    var accessedAPITypes: [String] = []
    var collectedDataTypes: [String] = []
    var sdkManifestNames: [String] = []
}

nonisolated struct IPASDKInventoryItem: Identifiable, Sendable, Hashable {
    var id: String { "\(name)-\(bundleID)" }
    var name: String
    var bundleID: String
    var version: String
    var sizeBytes: Int64
    var hasPrivacyManifest: Bool
    var architectures: [String]

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}

nonisolated struct IPASecretLeakFinding: Identifiable, Sendable, Hashable {
    var id: String { "\(category)-\(filePath)-\(maskedSnippet)" }
    var severity: IPAAuditSeverity
    var category: String
    var filePath: String
    var maskedSnippet: String
    var suggestion: String
}

nonisolated struct IPABinaryAuditInfo: Sendable, Hashable {
    var cryptStatus: IPACryptStatus = .unknown
    var linkedSystemDylibCount: Int = 0
    var linkedThirdPartyDylibs: [String] = []
    var containsSimulatorSlice: Bool = false
    var bitcodeDetected: Bool = false
}

nonisolated struct IPABundleFileEntry: Identifiable, Sendable, Hashable {
    var id: String { relativePath }
    var relativePath: String
    var category: String
    var sizeBytes: Int64

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}

nonisolated struct IPAInfoPlistEntry: Identifiable, Sendable, Hashable {
    var id: String { key }
    var key: String
    var value: String
}

nonisolated struct IPAEntitlementGloss: Identifiable, Sendable, Hashable {
    var id: String { key }
    var key: String
    var chineseTitle: String
    var valueSummary: String
}

nonisolated struct IPAPreSubmissionCheckItem: Identifiable, Sendable, Hashable {
    var id: String { key }
    var key: String
    var title: String
    var guidelineRef: String
    var passed: Bool
    var detail: String
}

nonisolated struct IPASlimmingRecommendation: Identifiable, Sendable, Hashable {
    var id: String
    var title: String
    var detail: String
    var estimatedSavingsBytes: Int64
    var severity: IPAAuditSeverity

    var formattedSavings: String {
        guard estimatedSavingsBytes > 0 else { return "" }
        return ByteCountFormatter.string(fromByteCount: estimatedSavingsBytes, countStyle: .file)
    }
}

nonisolated struct IPAExtensionBundleItem: Identifiable, Sendable, Hashable {
    var id: String { "\(name)-\(bundleID)" }
    var name: String
    var bundleID: String
    var version: String
    var buildNumber: String
    var minimumOSVersion: String
    var extensionPoint: String
    var kindLabel: String
    var sizeBytes: Int64
    var versionMatchesMain: Bool
    var bundlePrefixMatchesMain: Bool

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}

nonisolated struct IPADeepAnalysisReport: Sendable, Hashable {
    var healthScore: Int = 100
    var binaryAudit: IPABinaryAuditInfo = IPABinaryAuditInfo()
    var privacyManifest: IPAPrivacyManifestReport = IPAPrivacyManifestReport()
    var sdkInventory: [IPASDKInventoryItem] = []
    var embeddedExtensions: [IPAExtensionBundleItem] = []
    var assetCatalogTopItems: [IPAAssetCatalogItem] = []
    var assetCatalogTotalItems: Int = 0
    var duplicateAssets: [IPADuplicateAssetGroup] = []
    var secretLeakFindings: [IPASecretLeakFinding] = []
    var bundleFilesTop: [IPABundleFileEntry] = []
    var infoPlistEntries: [IPAInfoPlistEntry] = []
    var entitlementGlosses: [IPAEntitlementGloss] = []
    var preSubmissionChecklist: [IPAPreSubmissionCheckItem] = []
    var supportedOrientations: [String] = []
    var backgroundModes: [String] = []
    var lsApplicationQueriesSchemes: [String] = []
    var associatedDomains: [String] = []
    var atsAllowsArbitraryLoads: Bool = false

    var totalDuplicateWastedBytes: Int64 {
        duplicateAssets.reduce(0) { $0 + $1.wastedBytes }
    }
}

/// v1.2.0 IPA 体检仪 2.0 深度分析引擎（FairPlay cryptid 探测、Assets.car 穿透、SHA-256 重复资源、隐私清单、SDK 清单、密钥防泄露、Mach-O 审计与报告导出）
nonisolated enum IPAInspectorDeepAnalyzer {
    // MARK: - Orchestrator (Called inside IPAInspectorService while Payload/*.app is unpacked)

    static func analyze(
        appURL: URL,
        executableName: String,
        infoPlist: [String: Any],
        architectures: [String],
        entitlementsDict: [String: Any],
        baseFindings: [IPAAuditFinding]
    ) async -> (deep: IPADeepAnalysisReport, extraFindings: [IPAAuditFinding]) {
        let fm = FileManager.default
        var report = IPADeepAnalysisReport()

        // 1. Mach-O Binary Audit (cryptid + otool -L + bitcode)
        if !executableName.isEmpty {
            let execPath = appURL.appendingPathComponent(executableName).path
            if fm.fileExists(atPath: execPath) {
                async let loadCmds = ShellRunner.run(executable: "/usr/bin/otool", arguments: ["-l", execPath])
                async let linkedLibs = ShellRunner.run(executable: "/usr/bin/otool", arguments: ["-L", execPath])
                let lcRes = await loadCmds
                let llRes = await linkedLibs

                report.binaryAudit.cryptStatus = parseOtoolCryptID(stdout: lcRes.stdout)
                report.binaryAudit.bitcodeDetected = lcRes.stdout.contains("__LLVM")
                let dylibs = parseOtoolLinkedLibraries(stdout: llRes.stdout)
                report.binaryAudit.linkedSystemDylibCount = dylibs.systemCount
                report.binaryAudit.linkedThirdPartyDylibs = dylibs.thirdParty
            }
        }
        report.binaryAudit.containsSimulatorSlice = architectures.contains { $0 == "x86_64" || $0 == "i386" }

        // 2. Assets.car Drill-Down (xcrun assetutil --info)
        let assetsCarPath = appURL.appendingPathComponent("Assets.car").path
        if fm.fileExists(atPath: assetsCarPath) {
            let assetRes = await ShellRunner.run(executable: "/usr/bin/xcrun", arguments: ["assetutil", "--info", assetsCarPath])
            if assetRes.succeeded, let data = assetRes.stdout.data(using: .utf8) {
                let parsedAssets = parseAssetUtilJSON(data)
                report.assetCatalogTotalItems = parsedAssets.totalCount
                report.assetCatalogTopItems = Array(parsedAssets.items.prefix(25))
            }
        }

        // 3. SDK Inventory (Frameworks/*.framework + *.dylib) & PlugIns/*.appex Extension Audit
        report.sdkInventory = await scanSDKInventory(in: appURL)
        let mainBundleID = (infoPlist["CFBundleIdentifier"] as? String) ?? ""
        let mainVersion = (infoPlist["CFBundleShortVersionString"] as? String) ?? ""
        let mainBuild = (infoPlist["CFBundleVersion"] as? String) ?? ""
        report.embeddedExtensions = scanEmbeddedExtensions(
            in: appURL,
            mainBundleID: mainBundleID,
            mainVersion: mainVersion,
            mainBuild: mainBuild
        )

        // 4. PrivacyInfo.xcprivacy Deep Analysis
        report.privacyManifest = analyzePrivacyManifest(in: appURL, sdkInventory: report.sdkInventory)

        // 5. SHA-256 Duplicate Asset Finder (size-grouped first for O(1) fast path)
        report.duplicateAssets = findDuplicateAssets(in: appURL)

        // 6. Secret & Intranet Endpoint Leak Firewall
        report.secretLeakFindings = scanSecretLeaks(in: appURL, infoPlist: infoPlist)

        // 7. Bundle Explorer Top Files & Info.plist Searchable Entries
        report.bundleFilesTop = collectTopBundleFiles(in: appURL, limit: 80)
        report.infoPlistEntries = flattenInfoPlist(infoPlist)
        report.entitlementGlosses = glossEntitlements(entitlementsDict)
        report.associatedDomains = (entitlementsDict["com.apple.developer.associated-domains"] as? [String]) ?? []

        // 8. Additional Info.plist Structured Metadata
        report.supportedOrientations = (infoPlist["UISupportedInterfaceOrientations"] as? [String]) ?? []
        report.backgroundModes = (infoPlist["UIBackgroundModes"] as? [String]) ?? []
        report.lsApplicationQueriesSchemes = (infoPlist["LSApplicationQueriesSchemes"] as? [String]) ?? []
        if let ats = infoPlist["NSAppTransportSecurity"] as? [String: Any],
           let allowAll = ats["NSAllowsArbitraryLoads"] as? Bool {
            report.atsAllowsArbitraryLoads = allowAll
        }

        // 9. Extra Guideline / Security / Binary Findings & Pre-Submission Checklist
        let extraFindings = buildExtraAuditFindings(
            report: report,
            infoPlist: infoPlist,
            entitlementsDict: entitlementsDict
        )
        let allFindings = baseFindings + extraFindings
        report.preSubmissionChecklist = buildPreSubmissionChecklist(
            report: report,
            infoPlist: infoPlist,
            allFindings: allFindings
        )
        report.healthScore = computeHealthScore(findings: allFindings, leakCount: report.secretLeakFindings.count)

        return (report, extraFindings)
    }

    // MARK: - Pure Parsers & Rules (100% Unit-Testable)

    static func parseOtoolCryptID(stdout: String) -> IPACryptStatus {
        for line in stdout.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("cryptid") {
                let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
                if parts.count >= 2 {
                    if parts[1] == "1" { return .fairPlayEncrypted }
                    if parts[1] == "0" { return .decrypted }
                }
            }
        }
        return .unknown
    }

    static func parseOtoolLinkedLibraries(stdout: String) -> (systemCount: Int, thirdParty: [String]) {
        var systemCount = 0
        var thirdParty: [String] = []
        let lines = stdout.split(separator: "\n").dropFirst()
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let firstToken = trimmed.split(whereSeparator: { $0.isWhitespace }).first else { continue }
            let path = String(firstToken)
            if path.hasPrefix("/System/") || path.hasPrefix("/usr/lib/") {
                systemCount += 1
            } else if path.hasPrefix("@rpath/") || path.hasPrefix("@executable_path/") || path.hasPrefix("@loader_path/") {
                let clean = path
                    .replacingOccurrences(of: "@rpath/", with: "")
                    .replacingOccurrences(of: "@executable_path/Frameworks/", with: "")
                if !thirdParty.contains(clean) {
                    thirdParty.append(clean)
                }
            }
        }
        return (systemCount, thirdParty.sorted())
    }

    static func parseAssetUtilJSON(_ data: Data) -> (totalCount: Int, items: [IPAAssetCatalogItem]) {
        guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return (0, [])
        }
        var items: [IPAAssetCatalogItem] = []
        for entry in arr {
            guard let name = entry["Name"] as? String, !name.isEmpty else { continue }
            let size = (entry["SizeOnDisk"] as? Int64)
                ?? Int64((entry["SizeOnDisk"] as? Int) ?? 0)
            guard size > 0 else { continue }
            let assetType = (entry["AssetType"] as? String) ?? "Asset"
            let idiom = (entry["Idiom"] as? String) ?? "universal"
            let scale = (entry["Scale"] as? Int) ?? 1
            items.append(IPAAssetCatalogItem(
                name: name,
                assetType: assetType,
                idiom: idiom,
                scale: scale,
                sizeBytes: size
            ))
        }
        items.sort { $0.sizeBytes > $1.sizeBytes }
        return (items.count, items)
    }

    static func findDuplicateAssets(in appURL: URL, minimumBytes: Int64 = 4096) -> [IPADuplicateAssetGroup] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: appURL,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var bySize: [Int64: [URL]] = [:]
        let basePrefix = appURL.path.hasSuffix("/") ? appURL.path : appURL.path + "/"

        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize,
                  Int64(size) >= minimumBytes else { continue }
            let rel = fileURL.path.replacingOccurrences(of: basePrefix, with: "")
            if rel.hasPrefix("_CodeSignature/") || rel.hasPrefix("SC_Info/") { continue }
            bySize[Int64(size), default: []].append(fileURL)
        }

        var groups: [IPADuplicateAssetGroup] = []
        for (size, urls) in bySize where urls.count > 1 {
            var byHash: [String: [String]] = [:]
            for url in urls {
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { continue }
                let digest = SHA256.hash(data: data)
                let hex = digest.map { String(format: "%02x", $0) }.joined()
                let rel = url.path.replacingOccurrences(of: basePrefix, with: "")
                byHash[hex, default: []].append(rel)
            }
            for (hash, paths) in byHash where paths.count > 1 {
                groups.append(IPADuplicateAssetGroup(
                    sha256: hash,
                    fileSizeBytes: size,
                    relativePaths: paths.sorted()
                ))
            }
        }
        return groups.sorted { $0.wastedBytes > $1.wastedBytes }
    }

    static func scanSecretLeaks(in appURL: URL, infoPlist: [String: Any]) -> [IPASecretLeakFinding] {
        var findings: [IPASecretLeakFinding] = []
        var seen: Set<String> = []

        func record(severity: IPAAuditSeverity, category: String, file: String, raw: String, suggestion: String) {
            let masked = maskSecret(raw)
            let dedup = "\(category)|\(file)|\(masked)"
            guard seen.insert(dedup).inserted else { return }
            findings.append(IPASecretLeakFinding(
                severity: severity,
                category: category,
                filePath: file,
                maskedSnippet: masked,
                suggestion: suggestion
            ))
        }

        // Scan flattened Info.plist values first
        for entry in flattenInfoPlist(infoPlist) {
            scanTextForLeaks(entry.value, filePath: "Info.plist (\(entry.key))", record: record)
        }

        // Scan small config/json/plist files in bundle (bounded to 60 files, <= 1.5MB each)
        let fm = FileManager.default
        let basePrefix = appURL.path.hasSuffix("/") ? appURL.path : appURL.path + "/"
        let textExts: Set<String> = ["json", "plist", "txt", "cfg", "conf", "env", "yaml", "yml"]
        var scannedCount = 0

        if let enumerator = fm.enumerator(
            at: appURL,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let fileURL as URL in enumerator {
                if scannedCount >= 60 { break }
                let ext = fileURL.pathExtension.lowercased()
                guard textExts.contains(ext) else { continue }
                let rel = fileURL.path.replacingOccurrences(of: basePrefix, with: "")
                if rel == "Info.plist" || rel.hasPrefix("_CodeSignature/") || rel.hasSuffix("PrivacyInfo.xcprivacy") { continue }
                guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      vals.isRegularFile == true,
                      let sz = vals.fileSize, sz > 0, sz <= 1_500_000 else { continue }

                scannedCount += 1
                if let str = try? String(contentsOf: fileURL, encoding: .utf8) {
                    scanTextForLeaks(str, filePath: rel, record: record)
                }
            }
        }

        return findings.sorted { lhs, rhs in
            if lhs.severity != rhs.severity { return lhs.severity == .blocker }
            return lhs.filePath < rhs.filePath
        }
    }

    static func scanTextForLeaks(
        _ text: String,
        filePath: String,
        record: (IPAAuditSeverity, String, String, String, String) -> Void
    ) {
        let rules: [(IPAAuditSeverity, String, String, String)] = [
            (.blocker, "私钥明文泄露", "-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----", "严禁将私钥打入客户端包，请立即移除并吊销轮换该密钥。"),
            (.blocker, "AWS AccessKey 泄露", "AKIA[0-9A-Z]{16}", "检测到疑似 AWS Access Key ID，客户端严禁硬编码云厂商访问密钥。"),
            (.blocker, "GitHub Token 泄露", "ghp_[A-Za-z0-9]{20,}", "检测到 GitHub Personal Access Token，请立即移除并轮换。"),
            (.warning, "内网/测试 HTTP 地址残留", "http://(?:10\\.[0-9]{1,3}\\.[0-9]{1,3}\\.[0-9]{1,3}|192\\.168\\.[0-9]{1,3}\\.[0-9]{1,3}|172\\.(?:1[6-9]|2[0-9]|3[01])\\.[0-9]{1,3}\\.[0-9]{1,3}|localhost|127\\.0\\.0\\.1)(?::[0-9]+)?", "正式包建议移除内网测试接口或 localhost 调试地址，避免审核或线上请求异常。")
        ]

        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        for (sev, cat, pattern, suggestion) in rules {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let matches = regex.matches(in: text, range: range)
            for m in matches.prefix(3) {
                let raw = nsText.substring(with: m.range)
                record(sev, cat, filePath, raw, suggestion)
            }
        }
    }

    static func maskSecret(_ raw: String) -> String {
        if raw.hasPrefix("http://") { return raw }
        guard raw.count > 10 else { return "••••••" }
        return "\(raw.prefix(5))••••\(raw.suffix(4))"
    }

    static func glossEntitlements(_ entDict: [String: Any]) -> [IPAEntitlementGloss] {
        let glossMap: [String: String] = [
            "application-identifier": "应用唯一标识 (TeamID.BundleID)",
            "com.apple.developer.team-identifier": "开发团队标识 (Team ID)",
            "get-task-allow": "允许 Xcode 真机调试 (仅开发包)",
            "aps-environment": "APNs 推送通知环境",
            "com.apple.developer.associated-domains": "Universal Links / 关联域名",
            "com.apple.security.application-groups": "App Groups 跨扩展共享容器",
            "keychain-access-groups": "Keychain 钥匙串共享组",
            "com.apple.developer.applesignin": "Sign in with Apple 苹果登录",
            "com.apple.developer.in-app-payments": "Apple Pay 支付商户能力",
            "com.apple.developer.icloud-container-identifiers": "iCloud / CloudKit 容器",
            "com.apple.developer.healthkit": "HealthKit 健康数据访问",
            "com.apple.developer.nfc.readersession.formats": "NFC 近场通信读取",
            "com.apple.developer.networking.wifi-info": "获取 Wi-Fi SSID 信息",
            "com.apple.developer.networking.vpn.api": "个人 VPN / Network Extension",
            "beta-reports-active": "TestFlight 内测分发标记"
        ]

        return entDict.keys.sorted().map { key in
            let title = glossMap[key] ?? "系统能力键"
            let val = entDict[key]
            let summary: String
            if let b = val as? Bool {
                summary = b ? "true（已开启）" : "false（未开启）"
            } else if let s = val as? String {
                summary = s
            } else if let arr = val as? [Any] {
                summary = arr.map { "\($0)" }.joined(separator: ", ")
            } else {
                summary = String(describing: val ?? "")
            }
            return IPAEntitlementGloss(key: key, chineseTitle: title, valueSummary: summary)
        }
    }

    // MARK: - Sub-Scanners

    private static func scanSDKInventory(in appURL: URL) async -> [IPASDKInventoryItem] {
        let fm = FileManager.default
        let fwDir = appURL.appendingPathComponent("Frameworks")
        guard let entries = try? fm.contentsOfDirectory(atPath: fwDir.path) else { return [] }

        var items: [IPASDKInventoryItem] = []
        for entry in entries.sorted() {
            let itemURL = fwDir.appendingPathComponent(entry)
            let size = ProjectScanner.computeDirectorySize(atPath: itemURL.path)
            if entry.hasSuffix(".framework") {
                let infoURL = itemURL.appendingPathComponent("Info.plist")
                let plist = (try? Data(contentsOf: infoURL)).flatMap {
                    try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
                } ?? [:]
                let bid = (plist["CFBundleIdentifier"] as? String) ?? ""
                let ver = (plist["CFBundleShortVersionString"] as? String)
                    ?? (plist["CFBundleVersion"] as? String) ?? ""
                let exec = (plist["CFBundleExecutable"] as? String)
                    ?? entry.replacingOccurrences(of: ".framework", with: "")
                let hasManifest = fm.fileExists(atPath: itemURL.appendingPathComponent("PrivacyInfo.xcprivacy").path)

                var archs: [String] = []
                let binPath = itemURL.appendingPathComponent(exec).path
                if fm.fileExists(atPath: binPath) {
                    let lipo = await ShellRunner.run(executable: "/usr/bin/lipo", arguments: ["-archs", binPath])
                    if lipo.succeeded {
                        archs = lipo.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                            .split(whereSeparator: { $0.isWhitespace }).map(String.init)
                    }
                }
                items.append(IPASDKInventoryItem(
                    name: entry.replacingOccurrences(of: ".framework", with: ""),
                    bundleID: bid,
                    version: ver,
                    sizeBytes: size,
                    hasPrivacyManifest: hasManifest,
                    architectures: archs
                ))
            } else if entry.hasSuffix(".dylib") {
                items.append(IPASDKInventoryItem(
                    name: entry,
                    bundleID: "dylib",
                    version: "",
                    sizeBytes: (try? fm.attributesOfItem(atPath: itemURL.path)[.size] as? Int64) ?? 0,
                    hasPrivacyManifest: false,
                    architectures: []
                ))
            }
        }
        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    private static func analyzePrivacyManifest(in appURL: URL, sdkInventory: [IPASDKInventoryItem]) -> IPAPrivacyManifestReport {
        let fm = FileManager.default
        var report = IPAPrivacyManifestReport()
        report.sdkManifestNames = sdkInventory.filter(\.hasPrivacyManifest).map(\.name)

        let manifestURL = appURL.appendingPathComponent("PrivacyInfo.xcprivacy")
        guard fm.fileExists(atPath: manifestURL.path),
              let data = try? Data(contentsOf: manifestURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return report
        }

        report.hasMainManifest = true
        report.declaredTracking = (plist["NSPrivacyTracking"] as? Bool) ?? false
        report.trackingDomains = (plist["NSPrivacyTrackingDomains"] as? [String]) ?? []

        let apiGloss: [String: String] = [
            "NSPrivacyAccessedAPICategoryFileTimestamp": "文件时间戳 (FileTimestamp)",
            "NSPrivacyAccessedAPICategorySystemBootTime": "系统启动时间 (SystemBootTime)",
            "NSPrivacyAccessedAPICategoryDiskSpace": "磁盘空间查询 (DiskSpace)",
            "NSPrivacyAccessedAPICategoryActiveKeyboards": "活跃输入法 (ActiveKeyboards)",
            "NSPrivacyAccessedAPICategoryUserDefaults": "偏好存储 (UserDefaults)"
        ]

        if let apis = plist["NSPrivacyAccessedAPITypes"] as? [[String: Any]] {
            report.accessedAPITypes = apis.compactMap { dict in
                guard let raw = dict["NSPrivacyAccessedAPIType"] as? String else { return nil }
                let reasons = (dict["NSPrivacyAccessedAPITypeReasons"] as? [String]) ?? []
                let label = apiGloss[raw] ?? raw
                return reasons.isEmpty ? label : "\(label) [\(reasons.joined(separator: ", "))]"
            }
        }

        if let collected = plist["NSPrivacyCollectedDataTypes"] as? [[String: Any]] {
            report.collectedDataTypes = collected.compactMap {
                ($0["NSPrivacyCollectedDataType"] as? String)?
                    .replacingOccurrences(of: "NSPrivacyCollectedDataType", with: "")
            }
        }

        return report
    }

    private static func collectTopBundleFiles(in appURL: URL, limit: Int) -> [IPABundleFileEntry] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: appURL,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let basePrefix = appURL.path.hasSuffix("/") ? appURL.path : appURL.path + "/"
        var entries: [IPABundleFileEntry] = []
        for case let fileURL as URL in enumerator {
            guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  vals.isRegularFile == true,
                  let sz = vals.fileSize, sz > 0 else { continue }
            let rel = fileURL.path.replacingOccurrences(of: basePrefix, with: "")
            let ext = fileURL.pathExtension.lowercased()
            let cat: String
            if rel.hasPrefix("Frameworks/") {
                cat = "Framework"
            } else if rel.hasPrefix("PlugIns/") {
                cat = "Extension"
            } else if ["png", "jpg", "jpeg", "webp", "heic", "pdf", "car", "svg"].contains(ext) {
                cat = "图片资源"
            } else if ["mp4", "mov", "mp3", "wav", "m4a", "aac", "lottie", "svga"].contains(ext) {
                cat = "音视频/动效"
            } else if ["ttf", "otf", "ttc"].contains(ext) {
                cat = "字体"
            } else if ["nib", "storyboardc", "strings", "plist"].contains(ext) {
                cat = "配置/界面"
            } else {
                cat = "代码/其他"
            }
            entries.append(IPABundleFileEntry(relativePath: rel, category: cat, sizeBytes: Int64(sz)))
        }
        entries.sort { $0.sizeBytes > $1.sizeBytes }
        return Array(entries.prefix(limit))
    }

    private static func flattenInfoPlist(_ plist: [String: Any]) -> [IPAInfoPlistEntry] {
        plist.keys.sorted().map { key in
            let val = plist[key]
            let rendered: String
            if let s = val as? String {
                rendered = s
            } else if let b = val as? Bool {
                rendered = b ? "true" : "false"
            } else if let n = val as? NSNumber {
                rendered = n.stringValue
            } else if let arr = val as? [Any] {
                rendered = "[\(arr.count) 项] " + arr.prefix(4).map { "\($0)" }.joined(separator: ", ")
            } else if let dict = val as? [String: Any] {
                rendered = "{\(dict.count) 键} " + dict.keys.sorted().prefix(4).joined(separator: ", ")
            } else {
                rendered = String(describing: val ?? "")
            }
            return IPAInfoPlistEntry(key: key, value: rendered)
        }
    }

    private static func buildExtraAuditFindings(
        report: IPADeepAnalysisReport,
        infoPlist: [String: Any],
        entitlementsDict: [String: Any]
    ) -> [IPAAuditFinding] {
        var extra: [IPAAuditFinding] = []

        // FairPlay encrypted binary info
        if report.binaryAudit.cryptStatus == .fairPlayEncrypted {
            extra.append(IPAAuditFinding(
                ruleKey: "fairplay-cryptid",
                severity: .warning,
                title: "主二进制含 App Store FairPlay 加密 (cryptid=1)",
                detail: "该包为商店加密分发产物，无法直接用于第三方证书重签侧载（需源码打包或合法未加密内测包）。"
            ))
        }

        // Guideline 4.8: Third-party social login without Sign in with Apple
        let queries = Set(report.lsApplicationQueriesSchemes.map { $0.lowercased() })
        let socialSchemes: Set<String> = ["weixin", "wechat", "weixinulapi", "mqq", "mqqapi", "fbapi", "googlechromes", "line"]
        let hasThirdPartyLogin = !queries.isDisjoint(with: socialSchemes)
        let hasAppleSignIn = entitlementsDict["com.apple.developer.applesignin"] != nil
        if hasThirdPartyLogin && !hasAppleSignIn {
            extra.append(IPAAuditFinding(
                ruleKey: "guideline-4-8",
                severity: .warning,
                title: "疑似集成第三方社交登录但未检测到 Sign in with Apple（Guideline 4.8）",
                detail: "Info.plist 声明了微信/QQ/Facebook 等社交 Scheme，若包含第三方账号登录功能，提审必须同等提供「通过 Apple 登录」。"
            ))
        }

        // Third-party dynamic library startup impact (> 25 dylibs)
        let thirdPartyCount = report.binaryAudit.linkedThirdPartyDylibs.count
        if thirdPartyCount > 25 {
            extra.append(IPAAuditFinding(
                ruleKey: "dyld-count",
                severity: .warning,
                title: "链接了 \(thirdPartyCount) 个非系统动态库，可能拖慢 App 冷启动耗时",
                detail: "建议将部分动态库转为静态库或启用 Mergeable Libraries 以降低 dyld 启动加载开销。"
            ))
        }

        // Secret leak findings escalated to audit
        let blockerLeaks = report.secretLeakFindings.filter { $0.severity == .blocker }
        if !blockerLeaks.isEmpty {
            extra.append(IPAAuditFinding(
                ruleKey: "secret-leak",
                severity: .blocker,
                title: "敏感信息扫描发现 \(blockerLeaks.count) 处疑似明文密钥或私钥",
                detail: "请前往「提审与安全」页签查看具体脱敏定位，移除敏感凭据后再分发或提审。"
            ))
        }

        // Duplicate assets > 1 MB
        if report.totalDuplicateWastedBytes > 1024 * 1024 {
            let wasted = ByteCountFormatter.string(fromByteCount: report.totalDuplicateWastedBytes, countStyle: .file)
            extra.append(IPAAuditFinding(
                ruleKey: "dup-assets",
                severity: .warning,
                title: "检测到 \(report.duplicateAssets.count) 组重复资源文件，可瘦身约 \(wasted)",
                detail: "多份内容完全一致（SHA-256 相同）的素材被重复打包，建议前往「包体分析」页签清理冗余副本。"
            ))
        }

        // Bitcode deprecated check
        if report.binaryAudit.bitcodeDetected {
            extra.append(IPAAuditFinding(
                ruleKey: "bitcode-legacy",
                severity: .warning,
                title: "主二进制包含已废弃的 Bitcode (__LLVM) 段",
                detail: "Xcode 14+ 与 App Store Connect 已弃用 Bitcode，关闭 ENABLE_BITCODE 可显著减小包体。"
            ))
        }

        // 10. PlugIns / App Extensions 版本号与 Bundle ID 前缀一致性核验（高频 ITMS-90347 拒审项）
        let versionMismatchedExts = report.embeddedExtensions.filter { !$0.versionMatchesMain }
        if !versionMismatchedExts.isEmpty {
            let names = versionMismatchedExts.map { "\($0.name) (v\($0.version)/\($0.buildNumber))" }.joined(separator: "、")
            extra.append(IPAAuditFinding(
                ruleKey: "ext-version-mismatch",
                severity: .warning,
                title: "\(versionMismatchedExts.count) 个内嵌扩展版本号与主包不一致",
                detail: "涉及 \(names)。App Store 审核要求 PlugIns 扩展的 CFBundleShortVersionString / CFBundleVersion 与主 App 保持一致（ITMS-90347）。"
            ))
        }
        let prefixMismatchedExts = report.embeddedExtensions.filter { !$0.bundlePrefixMatchesMain }
        if !prefixMismatchedExts.isEmpty {
            let names = prefixMismatchedExts.map { "\($0.name) (\($0.bundleID))" }.joined(separator: "、")
            extra.append(IPAAuditFinding(
                ruleKey: "ext-bundle-prefix-mismatch",
                severity: .blocker,
                title: "\(prefixMismatchedExts.count) 个内嵌扩展 Bundle ID 前缀与主包不匹配",
                detail: "涉及 \(names)。苹果强制要求扩展的 Bundle ID 必须以「主包 Bundle ID + .」为前缀，否则上传会被直接拒绝。"
            ))
        }

        return extra
    }

    static func scanEmbeddedExtensions(
        in appURL: URL,
        mainBundleID: String,
        mainVersion: String,
        mainBuild: String
    ) -> [IPAExtensionBundleItem] {
        let fm = FileManager.default
        let pluginsURL = appURL.appendingPathComponent("PlugIns")
        guard let entries = try? fm.contentsOfDirectory(at: pluginsURL, includingPropertiesForKeys: nil) else {
            return []
        }

        var items: [IPAExtensionBundleItem] = []
        for entry in entries where entry.pathExtension.lowercased() == "appex" {
            let plistURL = entry.appendingPathComponent("Info.plist")
            guard let data = try? Data(contentsOf: plistURL),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
                continue
            }
            let name = (plist["CFBundleDisplayName"] as? String)
                ?? (plist["CFBundleName"] as? String)
                ?? entry.deletingPathExtension().lastPathComponent
            let bundleID = (plist["CFBundleIdentifier"] as? String) ?? ""
            let version = (plist["CFBundleShortVersionString"] as? String) ?? ""
            let buildNumber = (plist["CFBundleVersion"] as? String) ?? ""
            let minOS = (plist["MinimumOSVersion"] as? String) ?? ""
            let extDict = plist["NSExtension"] as? [String: Any]
            let extPoint = (extDict?["NSExtensionPointIdentifier"] as? String) ?? ""
            let kindLabel = friendlyExtensionKind(for: extPoint)
            let size = directorySizeBytes(entry)

            let verOK = (mainVersion.isEmpty || version.isEmpty || version == mainVersion)
                && (mainBuild.isEmpty || buildNumber.isEmpty || buildNumber == mainBuild)
            let prefixOK = mainBundleID.isEmpty || bundleID.isEmpty || bundleID.hasPrefix(mainBundleID + ".")

            items.append(IPAExtensionBundleItem(
                name: name,
                bundleID: bundleID,
                version: version,
                buildNumber: buildNumber,
                minimumOSVersion: minOS,
                extensionPoint: extPoint,
                kindLabel: kindLabel,
                sizeBytes: size,
                versionMatchesMain: verOK,
                bundlePrefixMatchesMain: prefixOK
            ))
        }
        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    static func friendlyExtensionKind(for point: String) -> String {
        switch point {
        case "com.apple.widgetkit-extension": return "Widget 小组件"
        case "com.apple.usernotifications.service": return "推送服务扩展"
        case "com.apple.usernotifications.content-extension": return "推送内容扩展"
        case "com.apple.share-services": return "分享扩展"
        case "com.apple.ui-services": return "操作扩展"
        case "com.apple.intents-service": return "Siri Intents"
        case "com.apple.intents-ui-service": return "Siri Intents UI"
        case "com.apple.broadcast-services-upload": return "录屏直播扩展"
        case "com.apple.keyboard-service": return "自定义键盘"
        case "com.apple.fileprovider-nonui": return "文件提供扩展"
        case "com.apple.networkextension.packet-tunnel": return "网络隧道扩展"
        case "com.apple.Safari.web-extension": return "Safari 扩展"
        case "com.apple.callkit.call-directory": return "来电识别扩展"
        default:
            if point.isEmpty { return "App Extension" }
            return point.components(separatedBy: ".").last ?? "App Extension"
        }
    }

    private static func directorySizeBytes(_ url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let vals = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               vals.isRegularFile == true,
               let size = vals.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    private static func buildPreSubmissionChecklist(
        report: IPADeepAnalysisReport,
        infoPlist: [String: Any],
        allFindings: [IPAAuditFinding]
    ) -> [IPAPreSubmissionCheckItem] {
        let hasBlocker = { (key: String) in allFindings.contains { $0.ruleKey == key && $0.severity == .blocker } }
        return [
            IPAPreSubmissionCheckItem(
                key: "chk-arch",
                title: "二进制架构纯净（仅真机 arm64）",
                guidelineRef: "ITMS-90087",
                passed: !report.binaryAudit.containsSimulatorSlice,
                detail: report.binaryAudit.containsSimulatorSlice ? "检测到 x86_64/i386 模拟器切片，提审必拒" : "未发现模拟器切片残留"
            ),
            IPAPreSubmissionCheckItem(
                key: "chk-privacy",
                title: "隐私清单 PrivacyInfo.xcprivacy 就绪",
                guidelineRef: "ITMS-91053",
                passed: report.privacyManifest.hasMainManifest,
                detail: report.privacyManifest.hasMainManifest ? "已声明 \(report.privacyManifest.accessedAPITypes.count) 项受限 API 原因" : "主包缺少 PrivacyInfo.xcprivacy"
            ),
            IPAPreSubmissionCheckItem(
                key: "chk-usage",
                title: "系统权限说明文案完整",
                guidelineRef: "Guideline 5.1.1",
                passed: !hasBlocker("usage-desc"),
                detail: hasBlocker("usage-desc") ? "存在空或过短的 UsageDescription 文案" : "全部权限说明均符合最小描述长度"
            ),
            IPAPreSubmissionCheckItem(
                key: "chk-export",
                title: "出口加密合规已声明",
                guidelineRef: "ITSAppUsesNonExemptEncryption",
                passed: infoPlist["ITSAppUsesNonExemptEncryption"] != nil,
                detail: infoPlist["ITSAppUsesNonExemptEncryption"] != nil ? "已声明，可免人工问卷" : "建议在 Info.plist 添加 ITSAppUsesNonExemptEncryption"
            ),
            IPAPreSubmissionCheckItem(
                key: "chk-icon",
                title: "AppIcon 无透明通道",
                guidelineRef: "ITMS-90717",
                passed: !hasBlocker("icon-alpha"),
                detail: hasBlocker("icon-alpha") ? "检测到透明 Alpha 通道，提审会被拦截" : "图标通道合规"
            ),
            IPAPreSubmissionCheckItem(
                key: "chk-secrets",
                title: "客户端零明文私钥/高危密钥",
                guidelineRef: "Security Guard",
                passed: !hasBlocker("secret-leak"),
                detail: hasBlocker("secret-leak") ? "发现高危明文密钥，请立即清理" : "未扫描到明文私钥或高危 AccessKey"
            )
        ]
    }

    private static func computeHealthScore(findings: [IPAAuditFinding], leakCount: Int) -> Int {
        var score = 100
        for f in findings {
            switch f.severity {
            case .blocker: score -= 22
            case .warning: score -= 7
            case .pass: break
            }
        }
        score -= min(15, leakCount * 4)
        return max(15, min(100, score))
    }

    // MARK: - Report Export (Markdown & Self-Contained HTML)

    static func exportMarkdownReport(result: IPAInspectionResult) -> String {
        let deep = result.deepAnalysis
        var lines: [String] = []
        lines.append("# IPA 分析与体检报告 · \(result.appName)")
        lines.append("")
        lines.append("- **文件**：`\(result.fileName)`（IPA \(result.formattedIPASize) / 解包 \(result.formattedUncompressedSize)）")
        lines.append("- **Bundle ID**：`\(result.bundleIdentifier)`")
        lines.append("- **版本**：`v\(result.version) (\(result.buildNumber))` · 最低系统 `iOS \(result.minimumOSVersion)+`")
        lines.append("- **CPU 架构**：`\(result.architectures.joined(separator: " / "))` · 加密态：\(deep.binaryAudit.cryptStatus.title)")
        lines.append("- **签名类型**：\(result.profileType?.rawValue ?? "未知") · 团队：\(result.teamName ?? "--") (\(result.teamID ?? "--"))")
        lines.append("- **健康综合评分**：**\(deep.healthScore) / 100**")
        lines.append("")
        lines.append("## 提审与合规体检项")
        for f in result.auditFindings {
            let icon = f.severity == .blocker ? "❌" : (f.severity == .warning ? "⚠️" : "✅")
            lines.append("- \(icon) **\(f.title)**：\(f.detail)")
        }
        if !deep.sdkInventory.isEmpty {
            lines.append("")
            lines.append("## 第三方框架与 SDK 清单（共 \(deep.sdkInventory.count) 项）")
            for sdk in deep.sdkInventory.prefix(20) {
                let priv = sdk.hasPrivacyManifest ? "含隐私清单" : "无独立清单"
                lines.append("- `\(sdk.name)` \(sdk.version) · \(sdk.formattedSize) · \(priv)")
            }
        }
        if !deep.duplicateAssets.isEmpty {
            let wasted = ByteCountFormatter.string(fromByteCount: deep.totalDuplicateWastedBytes, countStyle: .file)
            lines.append("")
            lines.append("## 重复冗余资源（预计可瘦身 \(wasted)）")
            for dup in deep.duplicateAssets.prefix(10) {
                lines.append("- 浪费 \(dup.formattedWasted)：\(dup.relativePaths.joined(separator: " , "))")
            }
        }
        return lines.joined(separator: "\n")
    }

    static func exportHTMLReport(result: IPAInspectionResult) -> String {
        let md = exportMarkdownReport(result: result)
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return """
        <!doctype html>
        <html lang="zh-CN">
        <head>
        <meta charset="utf-8" />
        <title>IPA 体检报告 - \(result.appName)</title>
        <style>
          body { font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif; max-width: 880px; margin: 36px auto; padding: 0 24px; color: #1d1d1f; background: #f5f5f7; line-height: 1.65; }
          .card { background: #fff; border-radius: 16px; padding: 28px; box-shadow: 0 4px 20px rgba(0,0,0,.06); }
          h1 { margin-top: 0; font-size: 24px; }
          .score { display: inline-block; padding: 4px 12px; border-radius: 999px; background: #e8f5e9; color: #1b5e20; font-weight: 700; }
          pre { white-space: pre-wrap; word-break: break-word; font-family: "SF Mono", Menlo, monospace; font-size: 13px; background: #f8f9fa; padding: 18px; border-radius: 12px; border: 1px solid #e5e7eb; }
        </style>
        </head>
        <body>
          <div class="card">
            <h1>\(result.appName) · IPA 分析与体检报告 <span class="score">\(result.deepAnalysis.healthScore) / 100</span></h1>
            <pre>\(md)</pre>
          </div>
        </body>
        </html>
        """
    }

    // MARK: - Quantified Bundle Slimming Recommendations

    static func slimmingRecommendations(for result: IPAInspectionResult) -> [IPASlimmingRecommendation] {
        let deep = result.deepAnalysis
        var recs: [IPASlimmingRecommendation] = []

        if deep.totalDuplicateWastedBytes >= 32 * 1024 {
            let wasted = ByteCountFormatter.string(fromByteCount: deep.totalDuplicateWastedBytes, countStyle: .file)
            recs.append(IPASlimmingRecommendation(
                id: "dup-assets",
                title: "清理 \(deep.duplicateAssets.count) 组重复打包素材",
                detail: "检测到多份 SHA-256 完全一致的文件被重复打入包内，合并去重后预计直接减少约 \(wasted)。",
                estimatedSavingsBytes: deep.totalDuplicateWastedBytes,
                severity: deep.totalDuplicateWastedBytes > 1024 * 1024 ? .warning : .pass
            ))
        }

        let largeCatalogAssets = deep.assetCatalogTopItems.filter { $0.sizeBytes >= 512 * 1024 }
        if !largeCatalogAssets.isEmpty {
            let totalLarge = largeCatalogAssets.reduce(Int64(0)) { $0 + $1.sizeBytes }
            let topNames = largeCatalogAssets.prefix(3).map(\.name).joined(separator: "、")
            recs.append(IPASlimmingRecommendation(
                id: "large-assets-car",
                title: "压缩 Assets.car 中的 \(largeCatalogAssets.count) 张大图素材（≥ 512 KB）",
                detail: "重点关注：\(topNames)。建议转为 HEIF / WebP 或按实际渲染尺寸裁切，避免大图无损直出。",
                estimatedSavingsBytes: totalLarge / 2,
                severity: .warning
            ))
        }

        let largeMediaOrFonts = deep.bundleFilesTop.filter { entry in
            let lower = entry.relativePath.lowercased()
            let isMedia = lower.hasSuffix(".png") || lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg")
                || lower.hasSuffix(".mp4") || lower.hasSuffix(".mov") || lower.hasSuffix(".wav")
                || lower.hasSuffix(".ttf") || lower.hasSuffix(".otf") || lower.hasSuffix(".json")
            return isMedia && entry.sizeBytes >= 1024 * 1024
        }
        if !largeMediaOrFonts.isEmpty {
            let totalMedia = largeMediaOrFonts.reduce(Int64(0)) { $0 + $1.sizeBytes }
            let topFiles = largeMediaOrFonts.prefix(3).map { URL(fileURLWithPath: $0.relativePath).lastPathComponent }.joined(separator: "、")
            recs.append(IPASlimmingRecommendation(
                id: "large-loose-media",
                title: "优化包内 \(largeMediaOrFonts.count) 个超过 1 MB 的散落媒体/字体文件",
                detail: "包含 \(topFiles)。字体可做按需子集化，视频/大图建议下发 CDN 或使用有损压缩。",
                estimatedSavingsBytes: totalMedia / 2,
                severity: .warning
            ))
        }

        if deep.binaryAudit.containsSimulatorSlice {
            recs.append(IPASlimmingRecommendation(
                id: "sim-slice",
                title: "剥离包内模拟器架构切片（x86_64 / i386）",
                detail: "检测到主程序或动态库含非真机架构切片，不仅显著增大包体，且会导致 App Store 提审被拒。",
                estimatedSavingsBytes: 0,
                severity: .blocker
            ))
        }

        if deep.binaryAudit.bitcodeDetected {
            recs.append(IPASlimmingRecommendation(
                id: "bitcode",
                title: "关闭 ENABLE_BITCODE 移除多余 LLVM Bitcode 段",
                detail: "Xcode 14+ 已废弃 Bitcode，关闭后可显著减小二进制与动态库体积。",
                estimatedSavingsBytes: 0,
                severity: .warning
            ))
        }

        return recs
    }

    static func exportSlimmingChecklistMarkdown(for result: IPAInspectionResult) -> String {
        let recs = slimmingRecommendations(for: result)
        var lines: [String] = [
            "# 包体瘦身排查清单 · \(result.appName) v\(result.version) (\(result.buildNumber))",
            "",
            "- **IPA 压缩体积**：\(result.formattedIPASize)",
            "- **解包后体积**：\(result.formattedUncompressedSize)",
            ""
        ]
        if recs.isEmpty {
            lines.append("- ✅ 当前未发现明显重复资源、超大单图或异常架构切片，包体结构健康。")
        } else {
            lines.append("## 优先优化建议")
            for (idx, item) in recs.enumerated() {
                let save = item.formattedSavings.isEmpty ? "" : "（预计可省约 \(item.formattedSavings)）"
                lines.append("\(idx + 1). **\(item.title)**\(save)\n   - \(item.detail)")
            }
        }
        return lines.joined(separator: "\n")
    }
}
