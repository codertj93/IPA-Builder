import Foundation
import CryptoKit

nonisolated struct IPAResignExtensionTarget: Identifiable, Sendable, Hashable {
    var id: String { relativePath }
    var name: String
    var relativePath: String
    var bundleIdentifier: String
}

nonisolated struct IPAResignBundleSummary: Sendable, Hashable {
    var sourceIPAPath: String
    var fileName: String
    var fileSizeBytes: Int64
    var appName: String
    var bundleIdentifier: String
    var version: String
    var buildNumber: String
    var extensions: [IPAResignExtensionTarget]
    var frameworkCount: Int
    var dylibCount: Int

    var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }
}

nonisolated struct IPAResignPreflightResult: Sendable, Hashable {
    var canResign: Bool
    var blockingReason: String?
    var warnings: [String]
    var profileCertificateSHA1s: Set<String>
    var exactProfileBundleID: String?
    var entitlementKeys: [String]
}

nonisolated struct IPAResignRequest: Sendable {
    var sourceIPAPath: String
    var outputIPAPath: String
    var signingIdentity: SigningIdentityInfo
    var mainProfile: ProvisioningProfileInfo
    var extensionProfiles: [String: ProvisioningProfileInfo] = [:]
    var overrideBundleID: String? = nil
    var overrideDisplayName: String? = nil
    var overrideVersion: String? = nil
    var overrideBuildNumber: String? = nil
}

nonisolated struct IPAResignResult: Sendable, Hashable {
    var outputIPAPath: String
    var fileSizeBytes: Int64
    var signedComponentCount: Int
    var verifiedStrict: Bool
    var finalBundleIdentifier: String
    var finalAppName: String
    var profileName: String
    var durationSeconds: Double

    var fileName: String {
        URL(fileURLWithPath: outputIPAPath).lastPathComponent
    }

    var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }
}

nonisolated enum IPAResignError: LocalizedError, Sendable {
    case invalidIPA(String)
    case preflightBlocked(String)
    case signingFailed(String)
    case verificationFailed(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .invalidIPA(let msg): return msg
        case .preflightBlocked(let msg): return msg
        case .signingFailed(let msg): return msg
        case .verificationFailed(let msg): return msg
        case .cancelled: return "重签任务已取消"
        }
    }
}

/// 原生深度 IPA 重签引擎：证书公钥前置密码学校验 + Frameworks/Dylibs/PlugIns 递归由内向外重签 + codesign --verify --deep --strict
nonisolated enum IPAResignService {
    /// 快速剖析目标 .ipa 内部结构（主 App 元数据、嵌套 Extensions、Frameworks 与 Dylibs 数量）
    static func inspectBundle(at ipaPath: String) async throws -> IPAResignBundleSummary {
        let fm = FileManager.default
        guard fm.fileExists(atPath: ipaPath) else {
            throw IPAResignError.invalidIPA("目标 IPA 文件不存在")
        }
        let fileSize = (try? fm.attributesOfItem(atPath: ipaPath)[.size] as? Int64) ?? 0
        let tmpDir = fm.temporaryDirectory.appendingPathComponent("ipabuilder-resign-scan-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmpDir) }
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let unzip = await ShellRunner.run(
            executable: "/usr/bin/ditto",
            arguments: ["-x", "-k", ipaPath, tmpDir.path]
        )
        guard unzip.succeeded else {
            throw IPAResignError.invalidIPA("无法解压 IPA 文件：\(unzip.stderr)")
        }

        guard let appURL = findMainAppBundle(in: tmpDir) else {
            throw IPAResignError.invalidIPA("IPA 内部未找到有效的 Payload/*.app")
        }

        let plistURL = appURL.appendingPathComponent("Info.plist")
        let plist = readPlistDictionary(at: plistURL) ?? [:]
        let appName = (plist["CFBundleDisplayName"] as? String)
            ?? (plist["CFBundleName"] as? String)
            ?? appURL.deletingPathExtension().lastPathComponent
        let bundleID = (plist["CFBundleIdentifier"] as? String) ?? ""
        let version = (plist["CFBundleShortVersionString"] as? String) ?? ""
        let buildNum = (plist["CFBundleVersion"] as? String) ?? ""

        let extensions = discoverExtensions(in: appURL)
        let fwCount = countBundles(in: appURL.appendingPathComponent("Frameworks"), suffix: ".framework")
        let dylibCount = countFiles(in: appURL.appendingPathComponent("Frameworks"), suffix: ".dylib")

        return IPAResignBundleSummary(
            sourceIPAPath: ipaPath,
            fileName: URL(fileURLWithPath: ipaPath).lastPathComponent,
            fileSizeBytes: fileSize,
            appName: appName,
            bundleIdentifier: bundleID,
            version: version,
            buildNumber: buildNum,
            extensions: extensions,
            frameworkCount: fwCount,
            dylibCount: dylibCount
        )
    }

    /// 前置密码学校验：确认所选证书 SHA-1 真实存在于目标 .mobileprovision 的 DeveloperCertificates 中，且未过期
    static func preflightCheck(
        summary: IPAResignBundleSummary,
        signingIdentity: SigningIdentityInfo?,
        mainProfile: ProvisioningProfileInfo?,
        overrideBundleID: String?,
        extensionProfiles: [String: ProvisioningProfileInfo]
    ) async -> IPAResignPreflightResult {
        guard let identity = signingIdentity else {
            return IPAResignPreflightResult(
                canResign: false,
                blockingReason: "请先选择本机可用的签名证书",
                warnings: [],
                profileCertificateSHA1s: [],
                exactProfileBundleID: nil,
                entitlementKeys: []
            )
        }
        guard let profile = mainProfile else {
            return IPAResignPreflightResult(
                canResign: false,
                blockingReason: "请先选择目标描述文件（.mobileprovision）",
                warnings: [],
                profileCertificateSHA1s: [],
                exactProfileBundleID: nil,
                entitlementKeys: []
            )
        }
        guard FileManager.default.fileExists(atPath: profile.filePath) else {
            return IPAResignPreflightResult(
                canResign: false,
                blockingReason: "所选描述文件在磁盘中已不存在，请刷新签名资产",
                warnings: [],
                profileCertificateSHA1s: [],
                exactProfileBundleID: nil,
                entitlementKeys: []
            )
        }
        if profile.isExpired {
            return IPAResignPreflightResult(
                canResign: false,
                blockingReason: "所选描述文件「\(profile.name)」已过期，无法用于重签",
                warnings: [],
                profileCertificateSHA1s: [],
                exactProfileBundleID: nil,
                entitlementKeys: []
            )
        }

        guard let parsed = await decodeProvisioningProfilePlist(at: profile.filePath) else {
            return IPAResignPreflightResult(
                canResign: false,
                blockingReason: "无法解码描述文件 CMS 签名内容",
                warnings: [],
                profileCertificateSHA1s: [],
                exactProfileBundleID: nil,
                entitlementKeys: []
            )
        }

        let certSHA1s = extractCertificateSHA1s(from: parsed)
        let entDict = (parsed["Entitlements"] as? [String: Any]) ?? [:]
        let entKeys = entDict.keys.sorted()
        let exactBundleID = extractExactBundleID(fromAppIDPattern: profile.appIDPattern)

        let targetIdentitySHA1 = identity.sha1.uppercased().replacingOccurrences(of: " ", with: "")
        if !certSHA1s.isEmpty && !certSHA1s.contains(targetIdentitySHA1) {
            return IPAResignPreflightResult(
                canResign: false,
                blockingReason: "证书不匹配：所选证书未包含在「\(profile.name)」授权证书列表中（重签后真机将拒绝安装）",
                warnings: [],
                profileCertificateSHA1s: certSHA1s,
                exactProfileBundleID: exactBundleID,
                entitlementKeys: entKeys
            )
        }

        var warnings: [String] = []
        let effectiveBundleID = {
            let trimmed = (overrideBundleID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? summary.bundleIdentifier : trimmed
        }()

        if !effectiveBundleID.isEmpty && !profile.matches(bundleIdentifier: effectiveBundleID) {
            if let exact = exactBundleID {
                return IPAResignPreflightResult(
                    canResign: false,
                    blockingReason: "Bundle ID 不匹配：当前为 \(effectiveBundleID)，描述文件仅授权 \(exact)。请在下方修改 Bundle ID 或更换匹配描述文件。",
                    warnings: [],
                    profileCertificateSHA1s: certSHA1s,
                    exactProfileBundleID: exactBundleID,
                    entitlementKeys: entKeys
                )
            } else {
                warnings.append("目标 Bundle ID (\(effectiveBundleID)) 与描述文件通配规则 (\(profile.appIDPattern)) 可能存在差异。")
            }
        }

        if profile.profileType == .appStore {
            warnings.append("目标描述文件为 App Store / TestFlight 类型，重签产物仅可用于提交审核，无法直接侧载到真机。")
        }

        for ext in summary.extensions {
            if let extProf = extensionProfiles[ext.relativePath] {
                if extProf.isExpired {
                    return IPAResignPreflightResult(
                        canResign: false,
                        blockingReason: "扩展「\(ext.name)」绑定的描述文件已过期",
                        warnings: warnings,
                        profileCertificateSHA1s: certSHA1s,
                        exactProfileBundleID: exactBundleID,
                        entitlementKeys: entKeys
                    )
                }
            } else {
                warnings.append("检测到扩展「\(ext.name)」(\(ext.bundleIdentifier)) 未单独指定描述文件，将回退使用主描述文件签名（若非通配符 Profile 可能导致安装失败）。")
            }
        }

        return IPAResignPreflightResult(
            canResign: true,
            blockingReason: nil,
            warnings: warnings,
            profileCertificateSHA1s: certSHA1s,
            exactProfileBundleID: exactBundleID,
            entitlementKeys: entKeys
        )
    }

    /// 执行深度递归重签与严格验签
    static func resign(
        request: IPAResignRequest,
        cancellationBox: ProcessCancellationBox = ProcessCancellationBox(),
        onLog: @escaping @Sendable (String) -> Void
    ) async throws -> IPAResignResult {
        let start = Date()
        let fm = FileManager.default

        onLog("🔍 正在剖析目标 IPA 与核验签名合法性...")
        let summary = try await inspectBundle(at: request.sourceIPAPath)
        let preflight = await preflightCheck(
            summary: summary,
            signingIdentity: request.signingIdentity,
            mainProfile: request.mainProfile,
            overrideBundleID: request.overrideBundleID,
            extensionProfiles: request.extensionProfiles
        )
        if !preflight.canResign {
            throw IPAResignError.preflightBlocked(preflight.blockingReason ?? "签名配置校验未通过")
        }
        if cancellationBox.isCancelled { throw IPAResignError.cancelled }

        let workDir = fm.temporaryDirectory.appendingPathComponent("ipabuilder-resign-work-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: workDir) }
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)

        onLog("📦 正在解包源 IPA：\(summary.fileName)...")
        let unpackRes = await ShellRunner.run(
            executable: "/usr/bin/ditto",
            arguments: ["-x", "-k", request.sourceIPAPath, workDir.path]
        )
        guard unpackRes.succeeded else {
            throw IPAResignError.invalidIPA("解包失败：\(unpackRes.stderr)")
        }
        guard let appURL = findMainAppBundle(in: workDir) else {
            throw IPAResignError.invalidIPA("未在解包目录中找到 Payload/*.app")
        }
        if cancellationBox.isCancelled { throw IPAResignError.cancelled }

        // 应用主 App Info.plist 可选覆写
        let mainPlistURL = appURL.appendingPathComponent("Info.plist")
        var mainPlist = readPlistDictionary(at: mainPlistURL) ?? [:]
        var finalBundleID = (mainPlist["CFBundleIdentifier"] as? String) ?? summary.bundleIdentifier
        var finalAppName = summary.appName
        let originalBundleID = finalBundleID

        let trimmedNewBundleID = (request.overrideBundleID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedNewBundleID.isEmpty && trimmedNewBundleID != finalBundleID {
            mainPlist["CFBundleIdentifier"] = trimmedNewBundleID
            finalBundleID = trimmedNewBundleID
            onLog("✏️ 更新主 App Bundle ID → \(trimmedNewBundleID)")
        }
        let trimmedDisplayName = (request.overrideDisplayName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedDisplayName.isEmpty {
            mainPlist["CFBundleDisplayName"] = trimmedDisplayName
            finalAppName = trimmedDisplayName
            onLog("✏️ 更新应用显示名称 → \(trimmedDisplayName)")
        }
        let trimmedVersion = (request.overrideVersion ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedVersion.isEmpty {
            mainPlist["CFBundleShortVersionString"] = trimmedVersion
            onLog("✏️ 更新版本号 → \(trimmedVersion)")
        }
        let trimmedBuild = (request.overrideBuildNumber ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBuild.isEmpty {
            mainPlist["CFBundleVersion"] = trimmedBuild
            onLog("✏️ 更新 Build 号 → \(trimmedBuild)")
        }
        try writePlistDictionary(mainPlist, to: mainPlistURL)

        // 替换主 App embedded.mobileprovision 并导出合法 Entitlements
        let embeddedProfileURL = appURL.appendingPathComponent("embedded.mobileprovision")
        try? fm.removeItem(at: embeddedProfileURL)
        try fm.copyItem(at: URL(fileURLWithPath: request.mainProfile.filePath), to: embeddedProfileURL)

        let mainEntitlementsURL = workDir.appendingPathComponent("main.entitlements.plist")
        guard let mainProfilePlist = await decodeProvisioningProfilePlist(at: request.mainProfile.filePath),
              let mainEntDict = mainProfilePlist["Entitlements"] as? [String: Any] else {
            throw IPAResignError.signingFailed("无法从主描述文件提取 Entitlements")
        }
        try writePlistDictionary(mainEntDict, to: mainEntitlementsURL)

        var signedCount = 0
        let signIdentity = request.signingIdentity.sha1

        // 1. 递归签名所有嵌套 .dylib 与 .framework（含 PlugIns 内部嵌套库）
        let nestedLibraries = discoverNestedSignables(in: appURL)
        for libURL in nestedLibraries {
            if cancellationBox.isCancelled { throw IPAResignError.cancelled }
            removeOldCodeSignature(in: libURL)
            onLog("🔏 签名依赖库：\(libURL.lastPathComponent)")
            let res = await runCodesign(targetPath: libURL.path, identity: signIdentity, entitlementsPath: nil)
            guard res.succeeded else {
                throw IPAResignError.signingFailed("签名依赖库 \(libURL.lastPathComponent) 失败：\(res.combinedOutput)")
            }
            signedCount += 1
        }

        // 2. 签名所有 PlugIns/*.appex 扩展
        for ext in summary.extensions {
            if cancellationBox.isCancelled { throw IPAResignError.cancelled }
            let extURL = appURL.appendingPathComponent(ext.relativePath)
            guard fm.fileExists(atPath: extURL.path) else { continue }
            removeOldCodeSignature(in: extURL)

            // 若主 Bundle ID 已修改且扩展原 Bundle ID 继承自旧前缀，自动同步更新扩展前缀
            if !trimmedNewBundleID.isEmpty,
               !originalBundleID.isEmpty,
               ext.bundleIdentifier.hasPrefix(originalBundleID + ".") {
                let suffix = String(ext.bundleIdentifier.dropFirst(originalBundleID.count))
                let extPlistURL = extURL.appendingPathComponent("Info.plist")
                if var extPlist = readPlistDictionary(at: extPlistURL) {
                    extPlist["CFBundleIdentifier"] = trimmedNewBundleID + suffix
                    try writePlistDictionary(extPlist, to: extPlistURL)
                }
            }

            let chosenExtProfile = request.extensionProfiles[ext.relativePath] ?? request.mainProfile
            let extEmbedded = extURL.appendingPathComponent("embedded.mobileprovision")
            try? fm.removeItem(at: extEmbedded)
            try fm.copyItem(at: URL(fileURLWithPath: chosenExtProfile.filePath), to: extEmbedded)

            let extEntURL = workDir.appendingPathComponent("ext-\(UUID().uuidString).entitlements.plist")
            if let extProfPlist = await decodeProvisioningProfilePlist(at: chosenExtProfile.filePath),
               let extEntDict = extProfPlist["Entitlements"] as? [String: Any] {
                try writePlistDictionary(extEntDict, to: extEntURL)
            } else {
                try writePlistDictionary(mainEntDict, to: extEntURL)
            }

            onLog("🔏 签名扩展 Target：\(ext.name)")
            let res = await runCodesign(targetPath: extURL.path, identity: signIdentity, entitlementsPath: extEntURL.path)
            guard res.succeeded else {
                throw IPAResignError.signingFailed("签名扩展 \(ext.name) 失败：\(res.combinedOutput)")
            }
            signedCount += 1
        }

        // 3. 签名主 .app
        if cancellationBox.isCancelled { throw IPAResignError.cancelled }
        removeOldCodeSignature(in: appURL)
        onLog("🔏 签名主应用：\(appURL.lastPathComponent)...")
        let mainSignRes = await runCodesign(
            targetPath: appURL.path,
            identity: signIdentity,
            entitlementsPath: mainEntitlementsURL.path
        )
        guard mainSignRes.succeeded else {
            throw IPAResignError.signingFailed("主应用签名失败：\(mainSignRes.combinedOutput)")
        }
        signedCount += 1

        // 4. 严格验签 codesign --verify --deep --strict
        onLog("🛡️ 正在执行 codesign --verify --deep --strict 完整性验签...")
        let verifyRes = await ShellRunner.run(
            executable: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", "--verbose=2", appURL.path]
        )
        guard verifyRes.succeeded else {
            throw IPAResignError.verificationFailed("重签后验签未通过：\(verifyRes.combinedOutput)")
        }

        // 5. 原生 ditto 封装输出新 .ipa
        let outputURL = URL(fileURLWithPath: request.outputIPAPath)
        try fm.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: outputURL)

        onLog("📦 正在封装重签 IPA：\(outputURL.lastPathComponent)...")
        let packRes = await ShellRunner.run(
            executable: "/usr/bin/ditto",
            arguments: ["-c", "-k", "--sequesterRsrc", "--keepParent", "Payload", outputURL.path],
            workingDirectory: workDir.path
        )
        guard packRes.succeeded, fm.fileExists(atPath: outputURL.path) else {
            throw IPAResignError.signingFailed("封装输出 IPA 失败：\(packRes.combinedOutput)")
        }

        let outSize = (try? fm.attributesOfItem(atPath: outputURL.path)[.size] as? Int64) ?? 0
        let elapsed = max(0.1, Date().timeIntervalSince(start))
        onLog("✅ 重签并严格验签完成（共签 \(signedCount) 个组件，耗时 \(String(format: "%.1f", elapsed))s）")

        return IPAResignResult(
            outputIPAPath: outputURL.path,
            fileSizeBytes: outSize,
            signedComponentCount: signedCount,
            verifiedStrict: true,
            finalBundleIdentifier: finalBundleID,
            finalAppName: finalAppName,
            profileName: request.mainProfile.name,
            durationSeconds: elapsed
        )
    }

    // MARK: - Pure Parsing & Cryptography Helpers

    /// 从解码后的 .mobileprovision Plist 中提取所有授权证书的 SHA-1 指纹（大写 40 位十六进制）
    static func extractCertificateSHA1s(from profilePlist: [String: Any]) -> Set<String> {
        guard let certs = profilePlist["DeveloperCertificates"] as? [Data] else { return [] }
        var hashes: Set<String> = []
        for der in certs {
            let digest = Insecure.SHA1.hash(data: der)
            let hex = digest.map { String(format: "%02X", $0) }.joined()
            hashes.insert(hex)
        }
        return hashes
    }

    /// 若描述文件为显式 App ID（非通配符），提取去掉 Team 前缀后的精确 Bundle ID
    static func extractExactBundleID(fromAppIDPattern pattern: String) -> String? {
        let stripped: String
        if let dot = pattern.firstIndex(of: ".") {
            stripped = String(pattern[pattern.index(after: dot)...])
        } else {
            stripped = pattern
        }
        guard !stripped.isEmpty, !stripped.contains("*") else { return nil }
        return stripped
    }

    private static func decodeProvisioningProfilePlist(at path: String) async -> [String: Any]? {
        await ProjectScanner.decodeProvisioningProfilePlist(at: path)
    }

    private static func runCodesign(
        targetPath: String,
        identity: String,
        entitlementsPath: String?
    ) async -> ShellResult {
        var args = ["--force", "--sign", identity, "--timestamp=none"]
        if let entitlementsPath {
            args.append(contentsOf: ["--entitlements", entitlementsPath])
        }
        args.append(targetPath)
        return await ShellRunner.run(executable: "/usr/bin/codesign", arguments: args)
    }

    private static func removeOldCodeSignature(in bundleURL: URL) {
        let sigURL = bundleURL.appendingPathComponent("_CodeSignature")
        if FileManager.default.fileExists(atPath: sigURL.path) {
            try? FileManager.default.removeItem(at: sigURL)
        }
    }

    private static func findMainAppBundle(in rootURL: URL) -> URL? {
        let payloadDir = rootURL.appendingPathComponent("Payload")
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: payloadDir.path) else {
            return nil
        }
        guard let appName = items.first(where: { $0.hasSuffix(".app") }) else { return nil }
        return payloadDir.appendingPathComponent(appName)
    }

    private static func discoverExtensions(in appURL: URL) -> [IPAResignExtensionTarget] {
        let pluginsURL = appURL.appendingPathComponent("PlugIns")
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: pluginsURL.path) else {
            return []
        }
        return items.filter { $0.hasSuffix(".appex") }.sorted().map { name in
            let extURL = pluginsURL.appendingPathComponent(name)
            let plist = readPlistDictionary(at: extURL.appendingPathComponent("Info.plist")) ?? [:]
            let bid = (plist["CFBundleIdentifier"] as? String) ?? ""
            return IPAResignExtensionTarget(
                name: name.replacingOccurrences(of: ".appex", with: ""),
                relativePath: "PlugIns/\(name)",
                bundleIdentifier: bid
            )
        }
    }

    /// 收集所有嵌套 .dylib 与 .framework（按路径深度倒序，确保最内层优先签名）
    private static func discoverNestedSignables(in appURL: URL) -> [URL] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: appURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var urls: [URL] = []
        for case let itemURL as URL in enumerator {
            let ext = itemURL.pathExtension.lowercased()
            if ext == "dylib" || ext == "framework" {
                urls.append(itemURL)
            }
        }
        return urls.sorted { $0.pathComponents.count > $1.pathComponents.count }
    }

    private static func countBundles(in dirURL: URL, suffix: String) -> Int {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: dirURL.path) else { return 0 }
        return entries.filter { $0.hasSuffix(suffix) }.count
    }

    private static func countFiles(in dirURL: URL, suffix: String) -> Int {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: dirURL.path) else { return 0 }
        return entries.filter { $0.hasSuffix(suffix) }.count
    }

    private static func readPlistDictionary(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }

    private static func writePlistDictionary(_ dict: [String: Any], to url: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        try data.write(to: url, options: .atomic)
    }
}
