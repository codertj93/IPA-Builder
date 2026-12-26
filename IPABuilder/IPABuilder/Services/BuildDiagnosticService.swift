import Foundation

/// 结构化构建失败诊断引擎与 dSYM UUID 提取服务
nonisolated enum BuildDiagnosticService {
    /// 从原始错误摘要与构建日志中提取最多 6 条去重、结构化的根因诊断建议
    static func analyze(
        errorSummary: String?,
        logText: String,
        failedStage: BuildStage? = nil
    ) -> [BuildDiagnosticItem] {
        let combined = [errorSummary ?? "", logText]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        guard !combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }

        let lower = combined.lowercased()
        var results: [BuildDiagnosticItem] = []
        var seenKeys: Set<String> = []

        func appendUnique(_ item: BuildDiagnosticItem) {
            let key = "\(item.category.rawValue)|\(item.title)|\(item.sourceFilePath ?? "")|\(item.sourceLine ?? 0)"
            guard !seenKeys.contains(key), results.count < 6 else { return }
            seenKeys.insert(key)
            results.append(item)
        }

        // 1. 优先提取精确到源码文件与行号的 Swift / Objective-C / C++ 编译报错
        for compilerItem in extractCompilerSourceErrors(from: combined) {
            appendUnique(compilerItem)
        }

        // 2. 高频签名、沙盒、依赖、链接器、TestFlight 与环境规则匹配
        if (lower.contains("requires xcode") || lower.contains("xcode-select: error")) && lower.contains("commandlinetools") {
            appendUnique(BuildDiagnosticItem(
                category: .environment,
                title: "xcode-select 指向 CommandLineTools 而非完整版 Xcode",
                suggestion: "在终端执行 sudo xcode-select -s /Applications/Xcode.app/Contents/Developer 后重新扫描打包。",
                rawDetail: firstMatchingLine(in: combined, containingAny: ["requires xcode", "commandlinetools"]),
                suggestCopyXcodeSelectFix: true
            ))
        }

        if lower.contains("agreeing to the xcode") || (lower.contains("xcode") && lower.contains("license")) {
            appendUnique(BuildDiagnosticItem(
                category: .environment,
                title: "尚未同意 Xcode 许可协议",
                suggestion: "在终端执行 sudo xcodebuild -license accept，或打开一次 Xcode 同意协议后重试。",
                rawDetail: firstMatchingLine(in: combined, containingAny: ["license"]),
                quickAction: .openInXcode
            ))
        }

        if lower.contains("no space left on device") {
            appendUnique(BuildDiagnosticItem(
                category: .environment,
                title: "本机磁盘可用空间不足",
                suggestion: "请释放至少 5 GB 磁盘空间（可在「产物与历史 -> 智能清理」清理旧归档或清理 Xcode DerivedData）后重试。",
                rawDetail: firstMatchingLine(in: combined, containingAny: ["no space left on device"])
            ))
        }

        if lower.contains("sandbox:") && lower.contains("deny") {
            appendUnique(BuildDiagnosticItem(
                category: .sandbox,
                title: "Xcode 脚本沙盒拦截（ENABLE_USER_SCRIPT_SANDBOXING）",
                suggestion: "Xcode 15+ 默认开启用户脚本沙盒常导致 CocoaPods 脚本报错。可直接点击下方「临时关闭脚本沙盒并重试」（零源码修改），或在工程 Build Settings 关闭。",
                rawDetail: firstMatchingLine(in: combined, containingAny: ["sandbox:"]),
                quickAction: .openInXcode,
                suggestDisableUserScriptSandboxingRetry: true
            ))
        }

        if lower.contains("requires a development team") {
            appendUnique(BuildDiagnosticItem(
                category: .signing,
                title: "工程未配置开发团队（Development Team）",
                suggestion: "在 Xcode 的 Signing & Capabilities 选择 Team，或切换为「手动签名」并指定本机证书与描述文件。",
                rawDetail: firstMatchingLine(in: combined, containingAny: ["development team"]),
                quickAction: .openInXcode,
                suggestOpenSigningAssets: true
            ))
        }

        if lower.contains("no accounts") || lower.contains("add a new account in accounts settings") {
            appendUnique(BuildDiagnosticItem(
                category: .signing,
                title: "Xcode 未登录 Apple 开发者账号",
                suggestion: "可直接在左侧切换为「手动签名」并选用本机证书与 .mobileprovision，无需登录 Xcode 账号即可打包。",
                rawDetail: firstMatchingLine(in: combined, containingAny: ["no accounts", "accounts settings"]),
                quickAction: .switchToManualSigning,
                suggestOpenSigningAssets: true
            ))
        }

        if lower.contains("user interaction is not allowed") {
            appendUnique(BuildDiagnosticItem(
                category: .signing,
                title: "macOS 登录钥匙串已锁定，无法访问签名私钥",
                suggestion: "点击下方「打开钥匙串访问」解锁登录钥匙串（或执行 security unlock-keychain），并允许 codesign 访问对应证书私钥。",
                rawDetail: firstMatchingLine(in: combined, containingAny: ["user interaction is not allowed"]),
                suggestUnlockKeychain: true
            ))
        }

        if lower.contains("doesn't include signing certificate") || lower.contains("no signing certificate") || lower.contains("errsecinternalcomponent") {
            appendUnique(BuildDiagnosticItem(
                category: .signing,
                title: "签名证书缺失或钥匙串未授权访问",
                suggestion: "检查「证书与描述文件」确认已安装匹配的 .p12 私钥证书，且证书访问控制允许 codesign 始终访问。",
                rawDetail: firstMatchingLine(in: combined, containingAny: ["signing certificate", "errsecinternalcomponent"]),
                quickAction: .switchToManualSigning,
                suggestOpenSigningAssets: true
            ))
        }

        if lower.contains("embedded binary") || (lower.contains("provisioning profile") && lower.contains(".appex")) {
            appendUnique(BuildDiagnosticItem(
                category: .signing,
                title: "App Extension 扩展 Target 描述文件不匹配",
                suggestion: "在「手动签名 -> 扩展 Target 描述文件」为每个 Widget/推送扩展绑定对应 .mobileprovision，或改用自动签名。",
                rawDetail: firstMatchingLine(in: combined, containingAny: ["embedded binary", ".appex"]),
                quickAction: .importProvisioningProfile,
                suggestOpenSigningAssets: true
            ))
        }

        if lower.contains("provisioning profile") && (lower.contains("doesn't match") || lower.contains("expired") || lower.contains("no profiles for") || lower.contains("requires a provisioning profile")) {
            appendUnique(BuildDiagnosticItem(
                category: .signing,
                title: "描述文件缺失、已过期或与 Bundle ID 不匹配",
                suggestion: "前往「证书与描述文件」清理过期项，或导入与当前 Bundle ID 及打包类型一致的最新 .mobileprovision。",
                rawDetail: firstMatchingLine(in: combined, containingAny: ["provisioning profile", "no profiles for"]),
                quickAction: .importProvisioningProfile,
                suggestOpenSigningAssets: true
            ))
        }

        if lower.contains("undefined symbols for architecture") || lower.contains("duplicate symbol") {
            appendUnique(BuildDiagnosticItem(
                category: .linker,
                title: "二进制链接失败（缺失符号或重复符号）",
                suggestion: "检查 Link Binary With Libraries、CocoaPods 依赖同步状态，或尝试 Clean 并重新执行 pod install。",
                rawDetail: firstMatchingLine(in: combined, containingAny: ["undefined symbols", "duplicate symbol"]),
                suggestCleanRetry: true
            ))
        }

        if lower.contains("built for ios simulator") || lower.contains("building for ios, but the linked") {
            appendUnique(BuildDiagnosticItem(
                category: .linker,
                title: "依赖库包含不兼容的模拟器架构",
                suggestion: "目标三方 Framework 仅包含模拟器 Slice，请替换为支持真机 arm64 的 XCFramework。",
                rawDetail: firstMatchingLine(in: combined, containingAny: ["built for ios simulator", "linked"])
            ))
        }

        if BuildCacheManager.isConfirmedDerivedDataLockConflict(output: combined) {
            appendUnique(BuildDiagnosticItem(
                category: .environment,
                title: "Xcode 构建缓存（DerivedData）被占用冲突",
                suggestion: "可点击下方「清理隔离缓存并重试」（仅清理本应用专属隔离目录，绝不触碰 Xcode 共享 DerivedData）或开启持久化隔离缓存。",
                rawDetail: firstMatchingLine(in: combined, containingAny: ["database is locked", "invalid reuse", "unable to attach db", "sqlite_busy"]),
                suggestCleanRetry: true,
                suggestCleanIsolatedCacheRetry: true
            ))
        }

        if lower.contains("unable to load contents of file list") || (lower.contains(".xcconfig") && lower.contains("not found")) {
            appendUnique(BuildDiagnosticItem(
                category: .dependency,
                title: "CocoaPods 配置文件或产物清单缺失",
                suggestion: "切分支后 Pods 可能未同步，建议点击「一键 pod install」并开启「编译前 Clean」后重试。",
                rawDetail: firstMatchingLine(in: combined, containingAny: ["file list", ".xcconfig"]),
                quickAction: .podInstall,
                suggestCleanRetry: true
            ))
        }

        if lower.contains("could not resolve package dependencies")
            || lower.contains("package resolution failed")
            || (lower.contains("swiftpm") && (lower.contains("checksum mismatch") || lower.contains("package manifest")))
            || lower.contains("failed retrieving the 'swiftpm'") {
            appendUnique(BuildDiagnosticItem(
                category: .dependency,
                title: "Swift Package Manager（SPM）依赖解析失败",
                suggestion: "可尝试点击下方「隔离 SPM 缓存并重试」规避 Xcode 依赖锁冲突，或检查网络与 Git SSH 凭证。",
                rawDetail: firstMatchingLine(in: combined, containingAny: ["package dependencies", "package resolution", "package manifest", "checksum mismatch"]),
                quickAction: .openInXcode,
                suggestIsolatedSPMRetry: true
            ))
        }

        if lower.contains("generated.xcconfig") || lower.contains("flutter_root") || lower.contains("flutter: command not found") {
            appendUnique(BuildDiagnosticItem(
                category: .dependency,
                title: "Flutter 混编环境或配置文件缺失",
                suggestion: "确认本机已安装 Flutter SDK 并执行 flutter pub get，确保 ios/Flutter/Generated.xcconfig 已生成。",
                rawDetail: firstMatchingLine(in: combined, containingAny: ["generated.xcconfig", "flutter_root", "flutter:"]),
                quickAction: .flutterPubGet
            ))
        }

        if lower.contains("node: command not found") {
            appendUnique(BuildDiagnosticItem(
                category: .dependency,
                title: "React Native 构建阶段未找到 Node.js",
                suggestion: "请通过 Homebrew / nvm 安装 Node.js 并确认 .xcode.env.local 指向正确的 node 可执行路径。",
                rawDetail: firstMatchingLine(in: combined, containingAny: ["node: command not found"])
            ))
        }

        if lower.contains("unable to find a destination matching") || (lower.contains("ios") && lower.contains("is not installed")) {
            appendUnique(BuildDiagnosticItem(
                category: .environment,
                title: "缺少 iOS 平台编译 SDK 或当前 Scheme 非 iOS 目标",
                suggestion: "前往 Xcode -> Settings -> Components 下载 iOS Platform SDK，并确认所选 Scheme 为 iOS App。",
                rawDetail: firstMatchingLine(in: combined, containingAny: ["destination matching", "is not installed"]),
                quickAction: .openInXcode
            ))
        }

        // TestFlight / App Store Connect 上传高频失败规则
        if lower.contains("redundant binary upload")
            || lower.contains("bundle version must be higher")
            || (lower.contains("cfbundleversion") && lower.contains("already"))
            || lower.contains("itms-90189")
            || lower.contains("itms-4238") {
            appendUnique(BuildDiagnosticItem(
                category: .distribution,
                title: "TestFlight Build 号已存在（重复上传）",
                suggestion: "App Store Connect 要求同一版本号下的 Build 号严格递增。可点击下方「递增 Build 并重试」直接重新打包上传。",
                rawDetail: firstMatchingLine(in: combined, containingAny: ["redundant binary", "itms-90189", "itms-4238", "must be higher"]),
                suggestIncrementBuildRetry: true
            ))
        }

        if lower.contains("itms-90717") || (lower.contains("app icon") && lower.contains("alpha")) {
            appendUnique(BuildDiagnosticItem(
                category: .distribution,
                title: "App Store 图标包含 Alpha 透明通道（ITMS-90717）",
                suggestion: "App Store 禁止 1024×1024 主图标包含透明像素，请在设计稿中关闭透明通道并重新导出 PNG。",
                rawDetail: firstMatchingLine(in: combined, containingAny: ["itms-90717", "alpha"])
            ))
        }

        if lower.contains("itms-91053") || lower.contains("itms-91056") || lower.contains("privacyinfo.xcprivacy") {
            appendUnique(BuildDiagnosticItem(
                category: .distribution,
                title: "缺少必需隐私清单（PrivacyInfo.xcprivacy）",
                suggestion: "苹果审核要求声明受限 API 原因，请在主工程或对应 SDK 中补充 PrivacyInfo.xcprivacy 后重新打包。",
                rawDetail: firstMatchingLine(in: combined, containingAny: ["itms-91053", "itms-91056", "privacyinfo"]),
                quickAction: .openInXcode
            ))
        }

        if results.isEmpty, let summary = errorSummary, !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let stageHint = failedStage.map { "在「\($0.title)」阶段中断" } ?? "构建过程中断"
            appendUnique(BuildDiagnosticItem(
                category: failedStage == .distribute ? .distribution : .general,
                title: stageHint,
                suggestion: "请展开下方构建日志定位首条红色错误，或尝试「Clean 并重试」。",
                rawDetail: summary,
                suggestCleanRetry: failedStage == .archive || failedStage == .exportIPA
            ))
        }

        return results
    }

    /// 提取带精确源码文件路径与行号的编译报错（最多 3 条，避免淹没其他诊断）
    static func extractCompilerSourceErrors(from text: String) -> [BuildDiagnosticItem] {
        let pattern = #"(/[^:\n]+\.(?:swift|m|mm|h|c|cc|cpp|hpp)):(\d+):(?:\d+:)?\s*(?:fatal\s+)?error:\s*(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else {
            return []
        }

        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        var items: [BuildDiagnosticItem] = []
        var seen: Set<String> = []

        for match in matches {
            guard match.numberOfRanges >= 4 else { continue }
            let path = nsText.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            let lineStr = nsText.substring(with: match.range(at: 2))
            let message = nsText.substring(with: match.range(at: 3)).trimmingCharacters(in: .whitespacesAndNewlines)
            let lineNo = Int(lineStr) ?? 1

            let dedupKey = "\(path):\(lineNo):\(message)"
            guard !seen.contains(dedupKey) else { continue }
            seen.insert(dedupKey)

            let fileName = URL(fileURLWithPath: path).lastPathComponent
            items.append(BuildDiagnosticItem(
                category: .compiler,
                title: "源码编译错误（\(fileName)）",
                suggestion: message,
                rawDetail: "\(path):\(lineNo): error: \(message)",
                sourceFilePath: path,
                sourceLine: lineNo
            ))
            if items.count >= 3 { break }
        }
        return items
    }

    /// 扫描归档 dSYMs 目录提取所有主二进制与扩展的 DWARF UUID（规范化大写带连字符）
    static func extractDSYMUUIDs(in dsymsDirectoryPath: String) async -> [String] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: dsymsDirectoryPath) else {
            return []
        }
        let dsymBundles = entries.filter { $0.hasSuffix(".dSYM") }.sorted()
        guard !dsymBundles.isEmpty else { return [] }

        var uuids: [String] = []
        var seen: Set<String> = []
        for bundle in dsymBundles {
            let fullPath = URL(fileURLWithPath: dsymsDirectoryPath).appendingPathComponent(bundle).path
            let res = await ShellRunner.run(
                executable: "/usr/bin/dwarfdump",
                arguments: ["--uuid", fullPath]
            )
            guard res.succeeded else { continue }
            for parsed in parseDwarfdumpUUIDs(from: res.stdout) {
                if !seen.contains(parsed) {
                    seen.insert(parsed)
                    uuids.append(parsed)
                }
            }
        }
        return uuids
    }

    /// 纯函数解析 `dwarfdump --uuid` 输出中的 UUID 列表
    static func parseDwarfdumpUUIDs(from output: String) -> [String] {
        let pattern = #"UUID:\s*([0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12})"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = output as NSString
        var out: [String] = []
        var seen: Set<String> = []
        for match in regex.matches(in: output, range: NSRange(location: 0, length: ns.length)) {
            guard match.numberOfRanges >= 2 else { continue }
            let uuid = ns.substring(with: match.range(at: 1)).uppercased()
            if !seen.contains(uuid) {
                seen.insert(uuid)
                out.append(uuid)
            }
        }
        return out
    }

    private static func firstMatchingLine(in text: String, containingAny needles: [String]) -> String {
        let lowerNeedles = needles.map { $0.lowercased() }
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lowerLine = trimmed.lowercased()
            if lowerNeedles.contains(where: { lowerLine.contains($0) }) {
                return String(trimmed.prefix(240))
            }
        }
        return ""
    }
}
