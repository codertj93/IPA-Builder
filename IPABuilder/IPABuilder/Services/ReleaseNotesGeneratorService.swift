import Foundation

/// 本地离线 Git 智能分众发版日志生成器（零外部 API，100% 确定性规则）
/// 自动过滤 Merge / WIP / chore / typo / format 等噪音提交，按语义归类生成 3 套不同受众文案：
/// - 研发技术版（含短 Hash 与模块归类）
/// - 测试 / 业务群版（精简验收清单，适配飞书 / 钉钉 / TestFlight What to Test）
/// - App Store 对外版（自动剔除内部重构与技术黑话，仅保留用户可感知的新增与修复）
nonisolated enum ReleaseNotesGeneratorService {
    struct ParsedCommit: Sendable, Hashable {
        var shortHash: String
        var rawSubject: String
        var cleanMessage: String
        var category: Category
    }

    enum Category: Int, CaseIterable, Sendable {
        case feature = 0
        case fix = 1
        case perfAndUX = 2
        case engineering = 3

        var title: String {
            switch self {
            case .feature: return "新增功能"
            case .fix: return "问题修复"
            case .perfAndUX: return "体验优化"
            case .engineering: return "工程与维护"
            }
        }

        var icon: String {
            switch self {
            case .feature: return "✨"
            case .fix: return "🐛"
            case .perfAndUX: return "⚡"
            case .engineering: return "🔧"
            }
        }
    }

    /// 从本地 Git 仓库读取自上次构建 Commit（或最近 Tag）以来的提交并生成三版文案
    static func generateFromGit(
        repoPath: String,
        sinceCommit: String,
        appName: String,
        version: String,
        buildNumber: String
    ) async -> GeneratedReleaseNotesBundle {
        let trimmedSince = sinceCommit.trimmingCharacters(in: .whitespacesAndNewlines)
        var rangeArg = "-n 30"
        var rangeLabel = "最近 30 条提交"

        if !trimmedSince.isEmpty {
            let verify = await ShellRunner.inspect(
                executable: "/usr/bin/git",
                arguments: ["-C", repoPath, "cat-file", "-e", "\(trimmedSince)^{commit}"],
                timeout: .seconds(6)
            )
            if verify.succeeded {
                rangeArg = "\(trimmedSince)..HEAD"
                rangeLabel = "自 \(String(trimmedSince.prefix(7))) 以来"
            }
        } else {
            let tagRes = await ShellRunner.inspect(
                executable: "/usr/bin/git",
                arguments: ["-C", repoPath, "describe", "--tags", "--abbrev=0"],
                timeout: .seconds(6)
            )
            let latestTag = tagRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if tagRes.succeeded, !latestTag.isEmpty {
                rangeArg = "\(latestTag)..HEAD"
                rangeLabel = "自 \(latestTag) 以来"
            }
        }

        var args = ["-C", repoPath, "log", "--no-merges", "--pretty=format:%h|%s"]
        if rangeArg.hasPrefix("-n ") {
            args += ["-n", "30"]
        } else {
            args += [rangeArg, "-n", "60"]
        }

        let logRes = await ShellRunner.inspect(
            executable: "/usr/bin/git",
            arguments: args,
            timeout: .seconds(10)
        )

        var rawLines = logRes.succeeded
            ? logRes.stdout.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            : []

        // 若 sinceCommit 恰好等于当前 HEAD（例如刚打包完立刻点击生成发版日志），自动回退到最近 20 条提交，避免产出空文案
        if rawLines.isEmpty && !rangeArg.hasPrefix("-n ") {
            let fallbackRes = await ShellRunner.inspect(
                executable: "/usr/bin/git",
                arguments: ["-C", repoPath, "log", "--no-merges", "--pretty=format:%h|%s", "-n", "20"],
                timeout: .seconds(10)
            )
            if fallbackRes.succeeded {
                rawLines = fallbackRes.stdout
                    .components(separatedBy: .newlines)
                    .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                if !rawLines.isEmpty {
                    rangeLabel = "最近 \(rawLines.count) 条提交"
                }
            }
        }

        return generate(
            fromCommitLines: rawLines,
            appName: appName,
            version: version,
            buildNumber: buildNumber,
            rangeLabel: rangeLabel
        )
    }

    /// 纯函数核心：从 `shortHash|subject`（或纯 subject）行数组生成去噪后的三版受众文案（100% 可单测）
    static func generate(
        fromCommitLines rawLines: [String],
        appName: String,
        version: String,
        buildNumber: String,
        rangeLabel: String = "本次迭代"
    ) -> GeneratedReleaseNotesBundle {
        var parsed: [ParsedCommit] = []
        var noiseCount = 0
        var seenClean = Set<String>()

        for raw in rawLines {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let hash: String
            let subject: String
            if let sep = trimmed.firstIndex(of: "|") {
                hash = String(trimmed[..<sep]).trimmingCharacters(in: .whitespaces)
                subject = String(trimmed[trimmed.index(after: sep)...]).trimmingCharacters(in: .whitespaces)
            } else {
                hash = ""
                subject = trimmed
            }

            if isNoiseCommit(subject) {
                noiseCount += 1
                continue
            }

            let (category, clean) = classifyAndClean(subject)
            guard !clean.isEmpty else {
                noiseCount += 1
                continue
            }

            let dedupKey = clean.lowercased()
            guard seenClean.insert(dedupKey).inserted else { continue }
            parsed.append(ParsedCommit(shortHash: hash, rawSubject: subject, cleanMessage: clean, category: category))
        }

        guard !parsed.isEmpty else {
            return GeneratedReleaseNotesBundle(
                commitCount: 0,
                filteredNoiseCount: noiseCount,
                rangeLabel: rangeLabel,
                engineeringText: "[\(appName) v\(version) (\(buildNumber))]\n- 常规构建与稳定性更新",
                teamQAText: "📱 \(appName) v\(version) (\(buildNumber)) 提测说明（\(rangeLabel)）\n1. 常规功能优化与问题修复\n👉 请重点回归核心业务主流程。",
                appStoreReviewText: "本次更新优化了整体性能与使用体验，并修复了若干已知问题。"
            )
        }

        let grouped = Dictionary(grouping: parsed, by: \.category)

        // 1. 研发技术版（按类别分组 + 短 Hash）
        var engSections: [String] = ["[\(appName) v\(version) (Build \(buildNumber)) · \(rangeLabel)]"]
        for cat in Category.allCases {
            guard let items = grouped[cat], !items.isEmpty else { continue }
            engSections.append("\n\(cat.icon) \(cat.title) (\(items.count))")
            for item in items {
                let hashSuffix = item.shortHash.isEmpty ? "" : " (\(item.shortHash))"
                engSections.append("- \(item.cleanMessage)\(hashSuffix)")
            }
        }

        // 2. QA 验收 / 团队群版（重点突出新增、修复与优化，省去纯工程琐碎项）
        let qaPrimary = parsed.filter { $0.category != .engineering }
        let qaList = qaPrimary.isEmpty ? parsed : qaPrimary
        var qaLines: [String] = ["📱 \(appName) v\(version) (\(buildNumber)) 验收清单（\(rangeLabel)）"]
        for (idx, item) in qaList.prefix(15).enumerated() {
            let hashSuffix = item.shortHash.isEmpty ? "" : " [\(item.shortHash)]"
            qaLines.append("\(idx + 1). [\(item.category.title)] \(item.cleanMessage)\(hashSuffix)")
        }
        if qaList.count > 15 {
            qaLines.append("… 其余 \(qaList.count - 15) 项细微调整已合并")
        }
        qaLines.append("👉 请测试同学按以上清单重点回归验证。")

        // 3. App Store 对外版（仅保留用户可感知的新增 / 修复 / 优化，去除工程黑话与 Hash）
        let publicItems = parsed.filter { $0.category != .engineering && !isInternalTechnicalJargon($0.cleanMessage) }
        var storeLines: [String] = ["本次更新内容："]
        if publicItems.isEmpty {
            storeLines.append("• 优化了应用流畅度与整体稳定性")
            storeLines.append("• 修复了若干已知问题，提升使用体验")
        } else {
            for item in publicItems.prefix(10) {
                storeLines.append("• \(item.cleanMessage)")
            }
        }

        return GeneratedReleaseNotesBundle(
            commitCount: parsed.count,
            filteredNoiseCount: noiseCount,
            rangeLabel: rangeLabel,
            engineeringText: engSections.joined(separator: "\n"),
            teamQAText: qaLines.joined(separator: "\n"),
            appStoreReviewText: storeLines.joined(separator: "\n")
        )
    }

    // MARK: - Classification & Noise Filters

    static func isNoiseCommit(_ subject: String) -> Bool {
        let lower = subject.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return true }
        let noisePrefixes = [
            "merge branch", "merge pull request", "merge remote-tracking",
            "wip", "fixup!", "squash!", "revert \"",
            "chore:", "chore(", "ci:", "ci(", "style:", "style(", "docs:", "docs(",
            "test:", "test(", "build:", "build(", "release:", "bump version", "update readme"
        ]
        if noisePrefixes.contains(where: { lower.hasPrefix($0) }) {
            return true
        }
        let exactNoise: Set<String> = ["wip", "tmp", "temp", "fix typo", "typo", "format", "lint", "update", "merge", "1", "test"]
        return exactNoise.contains(lower)
    }

    static func classifyAndClean(_ subject: String) -> (Category, String) {
        var s = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = s.lowercased()

        // Strip Conventional Commit scope prefix e.g. "feat(auth): xxx"
        let conventionalRegex = try? NSRegularExpression(pattern: #"^(feat|fix|perf|refactor|ui|ux|opt|chore|docs|style)(?:\([^)]+\))?!?:\s*"#, options: [.caseInsensitive])
        var detectedPrefix = ""
        if let regex = conventionalRegex,
           let match = regex.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)),
           match.numberOfRanges >= 2 {
            detectedPrefix = (s as NSString).substring(with: match.range(at: 1)).lowercased()
            s = (s as NSString).substring(from: match.range.upperBound).trimmingCharacters(in: .whitespaces)
        }

        let category: Category
        if detectedPrefix == "feat" || lower.hasPrefix("新增") || lower.hasPrefix("支持") || lower.hasPrefix("增加") || lower.hasPrefix("实现") {
            category = .feature
        } else if detectedPrefix == "fix" || lower.hasPrefix("修复") || lower.hasPrefix("解决") || lower.hasPrefix("修正") || lower.contains("bug") || lower.contains("崩溃") {
            category = .fix
        } else if detectedPrefix == "perf" || detectedPrefix == "ui" || detectedPrefix == "ux" || detectedPrefix == "opt"
                    || lower.hasPrefix("优化") || lower.hasPrefix("提升") || lower.hasPrefix("改进") || lower.hasPrefix("美化") {
            category = .perfAndUX
        } else if detectedPrefix == "refactor" || lower.hasPrefix("重构") || lower.hasPrefix("清理") || lower.hasPrefix("调整") {
            category = .engineering
        } else {
            category = .perfAndUX
        }

        return (category, s)
    }

    private static func isInternalTechnicalJargon(_ text: String) -> Bool {
        let lower = text.lowercased()
        let jargon = ["podfile", "xcodeproj", "xcproj", "deriveddata", "swiftlint", "github actions", "ci/cd", "重构", "单测", "单元测试", "注释", "日志打印"]
        return jargon.contains(where: { lower.contains($0) })
    }
}
