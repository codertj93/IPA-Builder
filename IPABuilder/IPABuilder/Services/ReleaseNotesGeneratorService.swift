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
        let env = ["GIT_TERMINAL_PROMPT": "0"]
        var rangeExpr = ""
        var rangeLabel = "最近提交"

        let cleanSince = sinceCommit.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanSince.isEmpty {
            let check = await ShellRunner.run(
                executable: "/usr/bin/git",
                arguments: ["cat-file", "-e", "\(cleanSince)^{commit}"],
                workingDirectory: repoPath,
                extraEnv: env
            )
            if check.succeeded {
                rangeExpr = "\(cleanSince)..HEAD"
                rangeLabel = "自 \(cleanSince.prefix(7)) 以来"
            }
        }

        if rangeExpr.isEmpty {
            let tagRes = await ShellRunner.run(
                executable: "/usr/bin/git",
                arguments: ["describe", "--tags", "--abbrev=0"],
                workingDirectory: repoPath,
                extraEnv: env
            )
            let latestTag = tagRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if tagRes.succeeded, !latestTag.isEmpty {
                rangeExpr = "\(latestTag)..HEAD"
                rangeLabel = "自 \(latestTag) 以来"
            }
        }

        var args = ["log", "--no-merges", "--pretty=format:%h|%s", "-n", rangeExpr.isEmpty ? "20" : "60"]
        if !rangeExpr.isEmpty {
            args.append(rangeExpr)
        }
        let logRes = await ShellRunner.run(
            executable: "/usr/bin/git",
            arguments: args,
            workingDirectory: repoPath,
            extraEnv: env
        )
        var rawLines = logRes.succeeded
            ? logRes.stdout.split(separator: "\n").map(String.init)
            : []

        // 若上次提交/标签后尚无新提交，回退读取最近 15 条供参考
        if rawLines.isEmpty && !rangeExpr.isEmpty {
            let fallbackRes = await ShellRunner.run(
                executable: "/usr/bin/git",
                arguments: ["log", "--no-merges", "--pretty=format:%h|%s", "-n", "15"],
                workingDirectory: repoPath,
                extraEnv: env
            )
            if fallbackRes.succeeded {
                rawLines = fallbackRes.stdout.split(separator: "\n").map(String.init)
                rangeLabel = "最近 15 条提交"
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

    /// 从指定的起止提交区间生成三版发版文案（供代码仓库提交历史一键选用）
    static func generateFromGitRange(
        repoPath: String,
        sinceCommit: String,
        untilCommit: String = "HEAD",
        appName: String,
        version: String,
        buildNumber: String
    ) async -> GeneratedReleaseNotesBundle {
        let env = ["GIT_TERMINAL_PROMPT": "0"]
        let expr = "\(sinceCommit)..\(untilCommit)"
        let logRes = await ShellRunner.run(
            executable: "/usr/bin/git",
            arguments: ["log", "--no-merges", "--pretty=format:%h|%s", "-n", "120", expr],
            workingDirectory: repoPath,
            extraEnv: env
        )
        let rawLines = logRes.succeeded
            ? logRes.stdout.split(separator: "\n").map(String.init)
            : []
        let label = "\(sinceCommit.prefix(7))..\(untilCommit == "HEAD" ? "HEAD" : String(untilCommit.prefix(7)))"
        return generate(
            fromCommitLines: rawLines,
            appName: appName,
            version: version,
            buildNumber: buildNumber,
            rangeLabel: label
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
                engineeringText: "",
                teamQAText: "",
                appStoreReviewText: ""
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

        // 3. App Store 对外版（仅保留用户可感知的新增 / 修复 / 优化，无面向用户变更时绝不虚构默认文案）
        let publicItems = parsed.filter { $0.category != .engineering && !isInternalTechnicalJargon($0.cleanMessage) }
        let appStoreText: String
        if publicItems.isEmpty {
            appStoreText = ""
        } else {
            var storeLines: [String] = ["本次更新内容："]
            for item in publicItems.prefix(10) {
                storeLines.append("• \(item.cleanMessage)")
            }
            appStoreText = storeLines.joined(separator: "\n")
        }

        return GeneratedReleaseNotesBundle(
            commitCount: parsed.count,
            filteredNoiseCount: noiseCount,
            rangeLabel: rangeLabel,
            engineeringText: engSections.joined(separator: "\n"),
            teamQAText: qaLines.joined(separator: "\n"),
            appStoreReviewText: appStoreText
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
