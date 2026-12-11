import Foundation
import CoreGraphics
import ImageIO
import AppKit

nonisolated struct SizeRegressionAlert: Sendable, Equatable {
    var deltaBytes: Int64
    var deltaPercent: Double
    var isRegression: Bool
    var summary: String
}

/// v1.2.0 工程治理与双模式发版底层服务（多 Xcode 扫描、编译耗时剖析、零源码触碰图标角标、多受众更新日志、AI 排障脱敏包、5 件套交付包、.ipabuilder.json、DerivedData 精准治理）
nonisolated enum BuildGovernanceService {
    // MARK: - 1. Multi-Xcode Discovery

    static func discoverInstalledXcodes() async -> [InstalledXcodeInfo] {
        let fm = FileManager.default
        let activeRes = await ShellRunner.run(executable: "/usr/bin/xcode-select", arguments: ["-p"])
        let activeDevDir = activeRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let apps = try? fm.contentsOfDirectory(atPath: "/Applications") else { return [] }
        var found: [InstalledXcodeInfo] = []

        for entry in apps.sorted() where entry.hasPrefix("Xcode") && entry.hasSuffix(".app") {
            let appPath = "/Applications/\(entry)"
            let devDir = "\(appPath)/Contents/Developer"
            guard fm.fileExists(atPath: "\(devDir)/usr/bin/xcodebuild") else { continue }

            let infoPlistURL = URL(fileURLWithPath: "\(appPath)/Contents/Info.plist")
            let verPlistURL = URL(fileURLWithPath: "\(appPath)/Contents/version.plist")
            let info = (try? Data(contentsOf: infoPlistURL)).flatMap {
                try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
            } ?? [:]
            let verPlist = (try? Data(contentsOf: verPlistURL)).flatMap {
                try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
            } ?? [:]

            let version = (verPlist["CFBundleShortVersionString"] as? String)
                ?? (info["CFBundleShortVersionString"] as? String)
                ?? ""
            let buildVer = (verPlist["ProductBuildVersion"] as? String)
                ?? (info["CFBundleVersion"] as? String)
                ?? ""
            let displayName = entry.replacingOccurrences(of: ".app", with: "")
            let isDefault = (devDir == activeDevDir)

            found.append(InstalledXcodeInfo(
                appPath: appPath,
                developerDir: devDir,
                displayName: displayName,
                version: version,
                buildVersion: buildVer,
                isActiveDefault: isDefault
            ))
        }

        return found.sorted { lhs, rhs in
            if lhs.isActiveDefault != rhs.isActiveDefault { return lhs.isActiveDefault }
            return lhs.version.compare(rhs.version, options: .numeric) == .orderedDescending
        }
    }

    // MARK: - 2. Build Timing Summary Parser (-showBuildTimingSummary)

    static func parseBuildTimingSummary(logText: String, limit: Int = 10) -> [BuildTimingTaskEntry] {
        // Matches lines like: "CompileSwiftSources (14 tasks) | 18.420 seconds"
        guard let regex = try? NSRegularExpression(
            pattern: #"^\s*([A-Za-z0-9_.\- ]+?)\s+\((\d+)\s+tasks?\)\s*\|\s*([0-9]+(?:\.[0-9]+)?)\s+seconds?"#
        ) else { return [] }

        var entries: [BuildTimingTaskEntry] = []
        for rawLine in logText.split(separator: "\n") {
            let line = String(rawLine)
            let ns = line as NSString
            let range = NSRange(location: 0, length: ns.length)
            guard let m = regex.firstMatch(in: line, range: range), m.numberOfRanges >= 4 else { continue }
            let name = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
            let count = Int(ns.substring(with: m.range(at: 2))) ?? 1
            let seconds = Double(ns.substring(with: m.range(at: 3))) ?? 0
            guard !name.isEmpty, seconds > 0.05 else { continue }
            entries.append(BuildTimingTaskEntry(taskName: name, invocationCount: count, durationSeconds: seconds))
        }

        entries.sort { $0.durationSeconds > $1.durationSeconds }
        return Array(entries.prefix(limit))
    }

    // MARK: - 3. Zero-Source-Touch CoreGraphics Icon Badge Stamper (Hard-Blocked on TestFlight)

    @discardableResult
    static func stampIconBadgeIfAllowed(
        inArchiveAppURL appURL: URL,
        packagingType: PackagingType,
        badgeConfig: BuildIconBadgeConfig,
        envTag: ReleaseEnvironmentTag,
        buildNumber: String
    ) -> Bool {
        // 铁律：App Store / TestFlight 严禁叠加任何角标，物理阻断 ITMS 审核误伤
        guard packagingType != .testFlight, badgeConfig.enabled else { return false }

        let label = badgeConfig.resolvedLabel(packagingType: packagingType, envTag: envTag, buildNumber: buildNumber)
        guard !label.isEmpty else { return false }

        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: appURL.path) else { return false }
        let iconFiles = entries
            .filter { $0.lowercased().contains("appicon") && $0.lowercased().hasSuffix(".png") }
            .map { appURL.appendingPathComponent($0) }
        guard !iconFiles.isEmpty else { return false }

        let ribbonColor = resolveRibbonCGColor(tint: badgeConfig.ribbonTint, envTag: envTag)
        var stampedCount = 0
        for iconURL in iconFiles {
            if stampSinglePNG(at: iconURL, label: label, ribbonColor: ribbonColor) {
                stampedCount += 1
            }
        }
        return stampedCount > 0
    }

    private static func resolveRibbonCGColor(tint: String, envTag: ReleaseEnvironmentTag) -> CGColor {
        let key = tint.lowercased()
        switch key {
        case "blue": return CGColor(red: 0.08, green: 0.45, blue: 0.92, alpha: 0.92)
        case "green": return CGColor(red: 0.10, green: 0.66, blue: 0.36, alpha: 0.92)
        case "orange": return CGColor(red: 0.92, green: 0.48, blue: 0.08, alpha: 0.92)
        case "red": return CGColor(red: 0.85, green: 0.18, blue: 0.18, alpha: 0.92)
        case "purple": return CGColor(red: 0.52, green: 0.28, blue: 0.88, alpha: 0.92)
        default:
            switch envTag {
            case .development: return CGColor(red: 0.08, green: 0.45, blue: 0.92, alpha: 0.92)
            case .testing: return CGColor(red: 0.10, green: 0.66, blue: 0.36, alpha: 0.92)
            case .staging: return CGColor(red: 0.92, green: 0.48, blue: 0.08, alpha: 0.92)
            case .production: return CGColor(red: 0.85, green: 0.18, blue: 0.18, alpha: 0.92)
            case .none: return CGColor(red: 0.16, green: 0.42, blue: 0.88, alpha: 0.92)
            }
        }
    }

    static func stampSinglePNG(at url: URL, label: String, ribbonColor: CGColor) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return false
        }
        let width = cgImage.width
        let height = cgImage.height
        guard width >= 40, height >= 40 else { return false }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return false }

        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        // Draw crisp bottom ribbon bar
        let barHeight = max(16.0, CGFloat(height) * 0.28)
        let barRect = CGRect(x: 0, y: 0, width: CGFloat(width), height: barHeight)
        ctx.setFillColor(ribbonColor)
        ctx.fill(barRect)

        // Draw white centered text using NSGraphicsContext bridged to CGContext
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        let fontSize = max(9.0, barHeight * 0.56)
        let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white,
            .paragraphStyle: style
        ]
        let attributed = NSAttributedString(string: label.uppercased(), attributes: attrs)
        let textSize = attributed.size()
        let textRect = CGRect(
            x: 4,
            y: (barHeight - textSize.height) / 2.0,
            width: CGFloat(width) - 8,
            height: textSize.height
        )
        attributed.draw(in: textRect)
        NSGraphicsContext.restoreGraphicsState()

        guard let outImage = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            return false
        }
        CGImageDestinationAddImage(dest, outImage, nil)
        return CGImageDestinationFinalize(dest)
    }

    // MARK: - 4. Multi-Audience Release Notes Formatter

    static func formatReleaseNotes(
        rawChangelog: String,
        audience: ReleaseNotesAudience,
        appName: String,
        version: String,
        buildNumber: String
    ) -> String {
        let lines = rawChangelog
            .split(separator: "\n")
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !lines.isEmpty else {
            switch audience {
            case .engineering: return "v\(version) (\(buildNumber)) 常规构建更新"
            case .teamQA: return "【\(appName) v\(version) (\(buildNumber)) 内测提测包】常规功能优化与问题修复，请重点回归核心主流程。"
            case .appStoreReview: return "本次更新优化了应用性能与稳定性，修复了若干已知问题，带来更流畅的使用体验。"
            }
        }

        let cleanedItems: [String] = lines.map { line in
            var s = line
            for prefix in ["- ", "• ", "* ", "feat:", "fix:", "perf:", "refactor:", "chore:", "docs:"] {
                if s.lowercased().hasPrefix(prefix) {
                    s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                }
            }
            // Strip trailing commit hash like (a1b2c3d)
            if let regex = try? NSRegularExpression(pattern: #"\s*\([0-9a-fA-F]{7,10}\)$"#) {
                s = regex.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "")
            }
            return s.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }

        switch audience {
        case .engineering:
            return (["[\(appName) v\(version) Build \(buildNumber)]"] + lines.map { $0.hasPrefix("-") ? $0 : "- \($0)" })
                .joined(separator: "\n")

        case .teamQA:
            let header = "📱 \(appName) v\(version) (\(buildNumber)) 测试验收说明："
            let bullets = cleanedItems.enumerated().map { "\($0.offset + 1). \($0.element)" }
            return ([header] + bullets + ["👉 请测试同学重点回归上述改动及主链路体验。"]).joined(separator: "\n")

        case .appStoreReview:
            let userFacing = cleanedItems.filter { item in
                let lower = item.lowercased()
                return !lower.contains("merge branch") && !lower.contains("wip") && !lower.contains("debug")
            }
            let finalItems = userFacing.isEmpty ? ["优化了整体性能与交互流畅度", "修复了若干已知问题"] : userFacing
            return (["本次更新内容："] + finalItems.map { "• \($0)" }).joined(separator: "\n")
        }
    }

    // MARK: - 5. AI Diagnostic Copy Bundle (Privacy-Redacted)

    static func buildAIDiagnosticBundle(
        projectName: String,
        techStack: ProjectTechStack,
        stage: BuildStage,
        errorSummary: String?,
        diagnostics: [BuildDiagnosticItem],
        logTail: [String]
    ) -> String {
        let diagLines = diagnostics.map { "- [\($0.category.rawValue)] \($0.title)：\($0.suggestion)" }.joined(separator: "\n")
        let rawLogs = logTail.suffix(60).joined(separator: "\n")
        let redactedLogs = redactPersonalPathsAndSecrets(rawLogs)
        let redactedErr = redactPersonalPathsAndSecrets(errorSummary ?? "未知构建失败")

        return """
        我正在使用 Xcode 编译打包一个 iOS 工程，但在「\(stage.title)」阶段失败了，请帮我精准定位根因并给出修复命令：

        - **工程类型**：\(techStack.title)（\(projectName)）
        - **错误摘要**：\(redactedErr)
        \(diagLines.isEmpty ? "" : "- **本地规则初步诊断**：\n\(diagLines)")

        ### 关键构建日志片段（已自动脱敏本机路径与密钥）
        ```text
        \(redactedLogs)
        ```
        """
    }

    static func redactPersonalPathsAndSecrets(_ input: String) -> String {
        var out = input
        if let userRegex = try? NSRegularExpression(pattern: #"/Users/[^/\s]+/"#) {
            out = userRegex.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: (out as NSString).length), withTemplate: "~/")
        }
        if let tokenRegex = try? NSRegularExpression(pattern: #"(?:AKIA[0-9A-Z]{16}|ghp_[A-Za-z0-9]{20,}|Bearer\s+[A-Za-z0-9\-._~+/]+=*)"#) {
            out = tokenRegex.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: (out as NSString).length), withTemplate: "[REDACTED]")
        }
        return out
    }

    // MARK: - 6. Size Regression Auto-Alert

    static func evaluateSizeRegression(currentBytes: Int64, previousBytes: Int64?) -> SizeRegressionAlert? {
        guard let prev = previousBytes, prev > 0, currentBytes > 0 else { return nil }
        let delta = currentBytes - prev
        let pct = (Double(delta) / Double(prev)) * 100.0
        let isRegression = delta > 5 * 1024 * 1024 || pct >= 10.0
        let sign = delta >= 0 ? "+" : "-"
        let absStr = ByteCountFormatter.string(fromByteCount: abs(delta), countStyle: .file)
        let summary = isRegression
            ? "⚠️ 包体积显著增大 \(sign)\(absStr)（\(String(format: "+%.1f%%", pct))），建议前往「IPA 体检仪 → 包体分析」排查体积增量"
            : "包体积变化 \(sign)\(absStr)（\(String(format: "%+.1f%%", pct))）"
        return SizeRegressionAlert(deltaBytes: delta, deltaPercent: pct, isRegression: isRegression, summary: summary)
    }

    // MARK: - 7. 5-Piece Delivery Bundle (.zip)

    static func exportDeliveryBundle(record: BuildRecord, destinationZipURL: URL) async -> (Bool, String) {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("ipabuilder-bundle-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: staging) }

        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            let bundleDir = staging.appendingPathComponent("\(record.projectName)-v\(record.version)-b\(record.buildNumber)-Delivery")
            try fm.createDirectory(at: bundleDir, withIntermediateDirectories: true)

            if let ipa = record.ipaPath, fm.fileExists(atPath: ipa) {
                try fm.copyItem(atPath: ipa, toPath: bundleDir.appendingPathComponent(URL(fileURLWithPath: ipa).lastPathComponent).path)
            }
            if let dsym = record.dsymZipPath, fm.fileExists(atPath: dsym) {
                try fm.copyItem(atPath: dsym, toPath: bundleDir.appendingPathComponent(URL(fileURLWithPath: dsym).lastPathComponent).path)
            }

            let notes = formatReleaseNotes(
                rawChangelog: record.changelog,
                audience: .teamQA,
                appName: record.projectName,
                version: record.version,
                buildNumber: record.buildNumber
            )
            try notes.write(to: bundleDir.appendingPathComponent("RELEASE_NOTES.md"), atomically: true, encoding: .utf8)

            let manifest: [String: Any] = [
                "appName": record.projectName,
                "bundleIdentifier": record.bundleIdentifier,
                "version": record.version,
                "buildNumber": record.buildNumber,
                "packagingType": record.packagingType.rawValue,
                "scheme": record.scheme,
                "configuration": record.configuration,
                "gitBranch": record.gitBranch,
                "ipaSizeBytes": record.ipaSizeBytes ?? 0,
                "dsymUUIDs": record.dsymUUIDs,
                "createdAt": ISO8601DateFormatter().string(from: record.startedAt)
            ]
            if let manifestData = try? JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys]) {
                try manifestData.write(to: bundleDir.appendingPathComponent("BUILD_MANIFEST.json"))
            }

            let guide = """
            \(record.projectName) v\(record.version) (\(record.buildNumber)) 交付安装指南
            ========================================
            1. 打包类型：\(record.packagingType.title)
            2. Bundle ID：\(record.bundleIdentifier)
            3. 安装说明：
               - Development / Ad-Hoc：确保测试机 UDID 已登记在描述文件中，并在 iPhone「设置 → 隐私与安全性 → 开发者模式」开启开发者模式。
               - Enterprise 企业包：安装后首次点击如提示「未受信任的企业级开发者」，请前往「设置 → 通用 → VPN 与设备管理」信任证书。
               - TestFlight：请通过 Apple 官方 TestFlight App 接收测试邀请安装。
            """
            try guide.write(to: bundleDir.appendingPathComponent("INSTALL_GUIDE.txt"), atomically: true, encoding: .utf8)

            try? fm.removeItem(at: destinationZipURL)
            let zipRes = await ShellRunner.run(
                executable: "/usr/bin/ditto",
                arguments: ["-c", "-k", "--sequesterRsrc", "--keepParent", bundleDir.lastPathComponent, destinationZipURL.path],
                workingDirectory: staging.path
            )
            if zipRes.succeeded {
                return (true, "已导出 5 件套交付压缩包：\(destinationZipURL.lastPathComponent)")
            }
            return (false, "打包交付压缩包失败：\(zipRes.combinedOutput.prefix(160))")
        } catch {
            return (false, "导出交付包失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 8. Repo Team Template (.ipabuilder.json)

    static func loadRepoTemplate(atProjectRoot rootPath: String) -> RepoTeamTemplate? {
        let url = URL(fileURLWithPath: rootPath).appendingPathComponent(".ipabuilder.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(RepoTeamTemplate.self, from: data)
    }

    static func saveRepoTemplate(_ template: RepoTeamTemplate, toProjectRoot rootPath: String) throws -> URL {
        let url = URL(fileURLWithPath: rootPath).appendingPathComponent(".ipabuilder.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(template)
        try data.write(to: url, options: .atomic)
        return url
    }

    static func buildRepoTemplate(from project: IOSProjectRecord) -> RepoTeamTemplate {
        let lanes = project.presets.map { preset in
            RepoTeamLaneSpec(
                name: preset.name,
                packagingType: preset.packagingType,
                scheme: preset.scheme,
                configuration: preset.configuration,
                environmentTag: preset.environmentTag,
                buildIncrementStrategy: preset.buildIncrementStrategy,
                extraXcodebuildArgs: preset.extraXcodebuildArgs,
                flutterFlavor: preset.flutterFlavor,
                flutterDartDefineFile: preset.flutterDartDefineFile,
                flutterObfuscate: preset.flutterObfuscate,
                iconBadge: preset.iconBadge,
                runUnitTestsBeforeBuild: preset.runUnitTestsBeforeBuild
            )
        }
        return RepoTeamTemplate(
            schemaVersion: 1,
            projectHint: project.displayTitle,
            recommendedXcodeVersion: "",
            lanes: lanes,
            deepLinks: project.deepLinkTemplates
        )
    }

    // MARK: - 9. Per-Project DerivedData Size & Safe Cleanup

    static func projectDerivedDataDirectories(matching projectName: String) -> [URL] {
        let fm = FileManager.default
        let root = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Developer/Xcode/DerivedData")
        guard let entries = try? fm.contentsOfDirectory(atPath: root.path) else { return [] }
        let normalized = projectName.replacingOccurrences(of: " ", with: "_").lowercased()
        guard normalized.count >= 2 else { return [] }
        return entries.compactMap { entry in
            let lower = entry.lowercased()
            if lower.hasPrefix(normalized + "-") {
                return root.appendingPathComponent(entry)
            }
            return nil
        }
    }

    static func derivedDataBytes(forProjectName name: String) -> Int64 {
        projectDerivedDataDirectories(matching: name).reduce(0) { acc, url in
            acc + ProjectScanner.computeDirectorySize(atPath: url.path)
        }
    }

    static func cleanProjectDerivedData(forProjectName name: String) -> (removedCount: Int, reclaimedBytes: Int64) {
        let fm = FileManager.default
        let dirs = projectDerivedDataDirectories(matching: name)
        var removed = 0
        var reclaimed: Int64 = 0
        for dir in dirs {
            let sz = ProjectScanner.computeDirectorySize(atPath: dir.path)
            if (try? fm.removeItem(at: dir)) != nil {
                removed += 1
                reclaimed += sz
            }
        }
        return (removed, reclaimed)
    }
}
