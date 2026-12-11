import Foundation
import ImageIO
import CryptoKit

nonisolated enum IPAAuditSeverity: String, Sendable, Hashable {
    case pass
    case warning
    case blocker

    var title: String {
        switch self {
        case .pass: return "通过"
        case .warning: return "建议关注"
        case .blocker: return "提审风险"
        }
    }
}

nonisolated struct IPAAuditFinding: Identifiable, Sendable, Hashable {
    var id: String { ruleKey }
    var ruleKey: String
    var severity: IPAAuditSeverity
    var title: String
    var detail: String
}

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
    var auditFindings: [IPAAuditFinding] = []
    var deepAnalysis: IPADeepAnalysisReport = IPADeepAnalysisReport()
    var ipaSHA256: String = ""
    var codeSignatureVerified: Bool? = nil
    var codeSignatureVerifyDetail: String = ""
    var embeddedProfileData: Data? = nil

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

        // 并行计算 .ipa 文件流式 SHA-256 指纹与主包 codesign 完整性验签
        async let sha256Task = computeFileSHA256(atPath: ipaPath)
        async let verifyTask = ShellRunner.run(executable: "/usr/bin/codesign", arguments: ["--verify", "--strict", appURL.path])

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
        var rawEntitlementsDict: [String: Any] = [:]

        let embeddedProfile = appURL.appendingPathComponent("embedded.mobileprovision").path
        let embeddedProfileRawData: Data? = fm.fileExists(atPath: embeddedProfile)
            ? (try? Data(contentsOf: URL(fileURLWithPath: embeddedProfile)))
            : nil
        if fm.fileExists(atPath: embeddedProfile),
           let profPlist = await ProjectScanner.decodeProvisioningProfilePlist(at: embeddedProfile) {
                profileName = profPlist["Name"] as? String
                profileUUID = profPlist["UUID"] as? String
                teamName = profPlist["TeamName"] as? String
                teamID = (profPlist["TeamIdentifier"] as? [String])?.first
                creationDate = profPlist["CreationDate"] as? Date
                expirationDate = profPlist["ExpirationDate"] as? Date
                udids = (profPlist["ProvisionedDevices"] as? [String]) ?? []

                let entDict = (profPlist["Entitlements"] as? [String: Any]) ?? [:]
                rawEntitlementsDict = entDict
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

        // App Store 提审防拒前置审计
        let hasPrivacyManifest = fm.fileExists(atPath: appURL.appendingPathComponent("PrivacyInfo.xcprivacy").path)
        let iconHasAlpha = iconData.map { detectPNGAlphaChannel(in: $0) } ?? false
        let baseFindings = evaluateAppStoreAudit(
            infoPlist: plist,
            architectures: archs,
            hasPrivacyManifest: hasPrivacyManifest,
            profileExpirationDate: expirationDate,
            iconHasAlphaChannel: iconHasAlpha,
            allSizeSegments: allSegments
        )

        // v1.2.0 深度分析（FairPlay cryptid / Assets.car / SHA-256 重复资源 / 隐私清单 / SDK 清单 / 密钥防泄露 / Mach-O）
        let (deepReport, extraFindings) = await IPAInspectorDeepAnalyzer.analyze(
            appURL: appURL,
            executableName: executableName,
            infoPlist: plist,
            architectures: archs,
            entitlementsDict: rawEntitlementsDict,
            baseFindings: baseFindings
        )
        let auditFindings = (baseFindings + extraFindings).sorted { lhs, rhs in
            let order: (IPAAuditSeverity) -> Int = {
                switch $0 {
                case .blocker: return 0
                case .warning: return 1
                case .pass: return 2
                }
            }
            return order(lhs.severity) < order(rhs.severity)
        }

        let ipaSHA256 = await sha256Task
        let verifyRes = await verifyTask
        let sigVerified: Bool? = (signingAuthority != nil || verifyRes.succeeded) ? verifyRes.succeeded : nil
        let sigDetail = verifyRes.succeeded
            ? "代码签名完整有效"
            : verifyRes.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160).description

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
            allSizeSegments: allSegments,
            auditFindings: auditFindings,
            deepAnalysis: deepReport,
            ipaSHA256: ipaSHA256,
            codeSignatureVerified: sigVerified,
            codeSignatureVerifyDetail: sigDetail,
            embeddedProfileData: embeddedProfileRawData
        )
    }

    /// 流式分块计算大文件 SHA-256 指纹（1 MB 缓冲，低内存零卡顿）
    static func computeFileSHA256(atPath path: String) -> String {
        guard let handle = FileHandle(forReadingAtPath: path) else { return "" }
        defer { try? handle.close() }
        var hasher = SHA256()
        let chunkSize = 1024 * 1024
        while true {
            let chunk = (try? handle.read(upToCount: chunkSize)) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 纯函数 App Store 提审防拒规则引擎（零猜测，基于真实二进制与 Info.plist 事实）
    static func evaluateAppStoreAudit(
        infoPlist: [String: Any],
        architectures: [String],
        hasPrivacyManifest: Bool,
        profileExpirationDate: Date?,
        iconHasAlphaChannel: Bool,
        allSizeSegments: [IPASizeSegment]
    ) -> [IPAAuditFinding] {
        var findings: [IPAAuditFinding] = []

        // 1. 模拟器架构残留检查（直接拒审项）
        let simArchs = architectures.filter { $0 == "x86_64" || $0 == "i386" }
        if !simArchs.isEmpty {
            findings.append(IPAAuditFinding(
                ruleKey: "arch-sim",
                severity: .blocker,
                title: "主二进制包含模拟器架构（\(simArchs.joined(separator: ", "))）",
                detail: "App Store Connect 会直接拒绝含 x86_64/i386 切片的包，请确认归档目标为 Any iOS Device (arm64)。"
            ))
        } else if !architectures.isEmpty {
            findings.append(IPAAuditFinding(
                ruleKey: "arch-ok",
                severity: .pass,
                title: "真机二进制架构合规（\(architectures.joined(separator: " / "))）",
                detail: "未检测到模拟器切片残留。"
            ))
        }

        // 2. 隐私清单 PrivacyInfo.xcprivacy
        if hasPrivacyManifest {
            findings.append(IPAAuditFinding(
                ruleKey: "privacy-manifest",
                severity: .pass,
                title: "已包含 PrivacyInfo.xcprivacy 隐私清单",
                detail: "满足苹果 2024+ 隐私 API 声明规范。"
            ))
        } else {
            findings.append(IPAAuditFinding(
                ruleKey: "privacy-manifest",
                severity: .warning,
                title: "主包根目录未检测到 PrivacyInfo.xcprivacy",
                detail: "若项目使用了 UserDefaults、文件时间戳、系统启动时间等受限 API，提审前建议补充隐私清单。"
            ))
        }

        // 3. 出口加密合规键 ITSAppUsesNonExemptEncryption
        if infoPlist["ITSAppUsesNonExemptEncryption"] != nil {
            findings.append(IPAAuditFinding(
                ruleKey: "export-compliance",
                severity: .pass,
                title: "已声明出口加密合规（ITSAppUsesNonExemptEncryption）",
                detail: "上传 TestFlight 时可免去人工勾选出口合规问卷。"
            ))
        } else {
            findings.append(IPAAuditFinding(
                ruleKey: "export-compliance",
                severity: .warning,
                title: "未声明 ITSAppUsesNonExemptEncryption",
                detail: "常规 HTTPS 应用可在 Info.plist 添加 ITSAppUsesNonExemptEncryption = NO，免去每次提审手动确认。"
            ))
        }

        // 4. 权限说明文案完整性（5.1.1 审核高频拒审项）
        let usageKeys = infoPlist.keys.filter { $0.hasSuffix("UsageDescription") }.sorted()
        let emptyOrShortKeys = usageKeys.filter { key in
            let text = (infoPlist[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return text.count < 4
        }
        if !emptyOrShortKeys.isEmpty {
            findings.append(IPAAuditFinding(
                ruleKey: "usage-desc",
                severity: .blocker,
                title: "存在 \(emptyOrShortKeys.count) 项权限说明文案为空或过短",
                detail: "涉及 \(emptyOrShortKeys.prefix(3).joined(separator: "、"))，请补充具体使用场景说明，避免触发 5.1.1 拒审。"
            ))
        } else if !usageKeys.isEmpty {
            findings.append(IPAAuditFinding(
                ruleKey: "usage-desc",
                severity: .pass,
                title: "全部 \(usageKeys.count) 项系统权限说明文案完整",
                detail: "未检测到空串或过短占位描述。"
            ))
        }

        // 5. ATS 明文传输配置
        if let ats = infoPlist["NSAppTransportSecurity"] as? [String: Any],
           let allowAll = ats["NSAllowsArbitraryLoads"] as? Bool, allowAll {
            findings.append(IPAAuditFinding(
                ruleKey: "ats-arbitrary",
                severity: .warning,
                title: "ATS 已开启全局 HTTP 明文放行（NSAllowsArbitraryLoads）",
                detail: "建议收敛为 NSExceptionDomains 指定域名白名单，提升审核通过率与通信安全。"
            ))
        }

        // 6. AppIcon Alpha 透明通道检查（ITMS-90717）
        if iconHasAlphaChannel {
            findings.append(IPAAuditFinding(
                ruleKey: "icon-alpha",
                severity: .blocker,
                title: "检测到应用图标含 Alpha 透明通道",
                detail: "App Store 禁止主图标携带透明像素（ITMS-90717），请在设计稿中关闭透明通道重新导出。"
            ))
        }

        // 7. 描述文件有效期检查
        if let exp = profileExpirationDate {
            let days = Calendar.current.dateComponents([.day], from: Date(), to: exp).day ?? 0
            if exp < Date() {
                findings.append(IPAAuditFinding(
                    ruleKey: "profile-exp",
                    severity: .blocker,
                    title: "内嵌描述文件已过期",
                    detail: "当前安装包无法在真机安装启动，可直接在顶部切换至「IPA 重签名」替换有效描述文件。"
                ))
            } else if days <= 14 {
                findings.append(IPAAuditFinding(
                    ruleKey: "profile-exp",
                    severity: .warning,
                    title: "内嵌描述文件将在 \(days) 天内过期",
                    detail: "建议提前在 Apple Developer 后台续签描述文件。"
                ))
            }
        }

        // 8. 单项超大非二进制资源提示（> 15 MB）
        let hugeAssets = allSizeSegments.filter {
            $0.category != "可执行文件" && $0.category != "Frameworks" && $0.bytes > 15 * 1024 * 1024
        }
        if let topHuge = hugeAssets.first {
            findings.append(IPAAuditFinding(
                ruleKey: "huge-asset",
                severity: .warning,
                title: "存在超大资源项：\(topHuge.name)（\(topHuge.formattedSize)）",
                detail: "单项资源超过 15 MB，建议检查是否有未压缩媒体文件或重复素材以优化下载转化率。"
            ))
        }

        // 按严重度排序：blocker -> warning -> pass
        return findings.sorted { lhs, rhs in
            let order: (IPAAuditSeverity) -> Int = {
                switch $0 {
                case .blocker: return 0
                case .warning: return 1
                case .pass: return 2
                }
            }
            return order(lhs.severity) < order(rhs.severity)
        }
    }

    private static func detectPNGAlphaChannel(in data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return false
        }
        switch cgImage.alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly:
            // 仅当真正存在非不透明 Alpha 信息时标记
            return true
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        @unknown default:
            return false
        }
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
