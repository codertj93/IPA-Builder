import Foundation

/// 零配置构建异动预警 + 双版本包体归因 Diff 报告服务（纯函数 + 单文件离线 HTML/Markdown 导出）
nonisolated enum VersionDeltaReportService {
    /// 零配置异动预警：自动对比本次构建与同工程同渠道上一次成功构建
    static func evaluateBuildRiskAlerts(
        record: BuildRecord,
        previousRecord: BuildRecord?
    ) -> [BuildRiskAlert] {
        var alerts: [BuildRiskAlert] = []
        guard record.status == .succeeded else { return alerts }

        // 1. 包体暴涨预警（较上次 +15% 且至少 +2 MB，或绝对增幅 >= +5 MB）
        if let prev = previousRecord,
           let prevBytes = prev.ipaSizeBytes,
           let currBytes = record.ipaSizeBytes,
           prevBytes > 0, currBytes > 0 {
            let delta = currBytes - prevBytes
            let ratio = Double(delta) / Double(prevBytes)
            let deltaMB = Double(delta) / (1024 * 1024)
            if delta >= 5 * 1024 * 1024 || (ratio >= 0.15 && delta >= 2 * 1024 * 1024) {
                let pctText = String(format: "+%.1f%%", ratio * 100)
                let mbText = String(format: "+%.2f MB", deltaMB)
                alerts.append(BuildRiskAlert(
                    id: "size-spike-\(record.id.uuidString)",
                    severity: (ratio >= 0.30 || delta >= 15 * 1024 * 1024) ? .critical : .warning,
                    title: "包体显著增长 \(mbText)（\(pctText)）",
                    detail: "较上次 v\(prev.version) (\(prev.buildNumber)) 体积明显增加，建议点击「与上次对比」排查新增大图、动态库或资源目录。",
                    category: "包体健康"
                ))
            }
        }

        // 2. 蜂窝网络下载阈值提醒（> 200 MB）
        if let currBytes = record.ipaSizeBytes, currBytes > 200 * 1024 * 1024 {
            let mb = String(format: "%.1f MB", Double(currBytes) / (1024 * 1024))
            alerts.append(BuildRiskAlert(
                id: "cellular-threshold-\(record.id.uuidString)",
                severity: .warning,
                title: "包体已超过 200 MB（当前 \(mb)）",
                detail: "超过 Apple 移动网络默认下载提示阈值，建议清理无用架构或压缩大体积静态资源。",
                category: "分发体验"
            ))
        }

        // 3. TestFlight / App Store 缺失 dSYM 预警
        if record.packagingType == .testFlight && (record.dsymZipPath == nil || record.dsymZipPath?.isEmpty == true) {
            alerts.append(BuildRiskAlert(
                id: "missing-dsym-\(record.id.uuidString)",
                severity: .warning,
                title: "未归档 dSYM 符号表",
                detail: "本次 TestFlight 构建未生成 dSYM 压缩包，线上崩溃将无法还原代码行号。",
                category: "崩溃排障"
            ))
        }

        return alerts
    }

    /// 构造双版本结构化归因 Diff 报告（按分类 + Top-20 变化项 + 权限/能力变更）
    static func buildAttributionReport(
        old: IPAInspectionResult,
        new: IPAInspectionResult
    ) -> VersionDeltaAttributionReport {
        let oldLabel = "\(old.appName) v\(old.version) (\(old.buildNumber))"
        let newLabel = "\(new.appName) v\(new.version) (\(new.buildNumber))"

        let oldSegments = old.allSizeSegments.isEmpty ? old.topSizeSegments : old.allSizeSegments
        let newSegments = new.allSizeSegments.isEmpty ? new.topSizeSegments : new.allSizeSegments

        var oldCatTotals: [String: Int64] = [:]
        for seg in oldSegments { oldCatTotals[seg.category, default: 0] += seg.bytes }
        var newCatTotals: [String: Int64] = [:]
        for seg in newSegments { newCatTotals[seg.category, default: 0] += seg.bytes }

        let allCatNames = Set(oldCatTotals.keys).union(newCatTotals.keys)
        let catDeltas = allCatNames.map { name in
            VersionCategoryDelta(
                category: name,
                oldBytes: oldCatTotals[name] ?? 0,
                newBytes: newCatTotals[name] ?? 0
            )
        }
        .filter { $0.deltaBytes != 0 || $0.newBytes > 0 }
        .sorted { abs($0.deltaBytes) > abs($1.deltaBytes) }

        var oldFiles: [String: Int64] = [:]
        for seg in oldSegments { oldFiles[seg.name, default: 0] += seg.bytes }
        var newFiles: [String: Int64] = [:]
        for seg in newSegments { newFiles[seg.name, default: 0] += seg.bytes }

        let allFilePaths = Set(oldFiles.keys).union(newFiles.keys)
        let topChanged = allFilePaths.map { path in
            VersionFileDelta(
                path: path,
                oldBytes: oldFiles[path] ?? 0,
                newBytes: newFiles[path] ?? 0
            )
        }
        .filter { $0.deltaBytes != 0 }
        .sorted { abs($0.deltaBytes) > abs($1.deltaBytes) }
        .prefix(20)

        let oldPermSet = Set(old.privacyPermissions)
        let newPermSet = Set(new.privacyPermissions)
        let addedPerms = Array(newPermSet.subtracting(oldPermSet)).sorted()
        let removedPerms = Array(oldPermSet.subtracting(newPermSet)).sorted()

        let oldEntSet = Set(old.entitlements)
        let newEntSet = Set(new.entitlements)
        let addedEnts = Array(newEntSet.subtracting(oldEntSet)).sorted()
        let removedEnts = Array(oldEntSet.subtracting(newEntSet)).sorted()

        return VersionDeltaAttributionReport(
            oldLabel: oldLabel,
            newLabel: newLabel,
            oldTotalBytes: old.ipaFileSizeBytes,
            newTotalBytes: new.ipaFileSizeBytes,
            categoryDeltas: catDeltas,
            topChangedFiles: Array(topChanged),
            addedPermissions: addedPerms,
            removedPermissions: removedPerms,
            addedEntitlements: addedEnts,
            removedEntitlements: removedEnts
        )
    }

    /// 导出可直接粘贴至飞书 / 钉钉 / PR / 邮件的 Markdown 归因报告
    static func exportMarkdownReport(_ report: VersionDeltaAttributionReport) -> String {
        let sign = report.totalDeltaBytes >= 0 ? "+" : "-"
        let deltaStr = "\(sign)\(formatBytes(abs(report.totalDeltaBytes)))"
        let pctStr: String = {
            guard report.oldTotalBytes > 0 else { return "" }
            let pct = Double(report.totalDeltaBytes) / Double(report.oldTotalBytes) * 100
            return String(format: " (%+.1f%%)", pct)
        }()

        var lines: [String] = [
            "# IPA 双版本体积与配置归因报告",
            "",
            "- **基准版本**：\(report.oldLabel) (`\(formatBytes(report.oldTotalBytes))`)",
            "- **当前版本**：\(report.newLabel) (`\(formatBytes(report.newTotalBytes))`)",
            "- **总体变化**：`\(deltaStr)\(pctStr)`",
            "",
            "## 一、按模块分类体积变化",
            "",
            "| 资源分类 | 旧版本 | 新版本 | 净变化 |",
            "| :--- | ---: | ---: | ---: |"
        ]
        for cat in report.categoryDeltas {
            let cs = cat.deltaBytes >= 0 ? "+" : "-"
            lines.append("| \(cat.category) | \(formatBytes(cat.oldBytes)) | \(formatBytes(cat.newBytes)) | `\(cs)\(formatBytes(abs(cat.deltaBytes)))` |")
        }

        if !report.topChangedFiles.isEmpty {
            lines.append("")
            lines.append("## 二、体积变化 Top 文件明细")
            lines.append("")
            lines.append("| 文件路径 | 旧大小 | 新大小 | 净变化 |")
            lines.append("| :--- | ---: | ---: | ---: |")
            for f in report.topChangedFiles {
                let fs = f.deltaBytes >= 0 ? "+" : "-"
                lines.append("| `\(f.path)` | \(formatBytes(f.oldBytes)) | \(formatBytes(f.newBytes)) | `\(fs)\(formatBytes(abs(f.deltaBytes)))` |")
            }
        }

        if !report.addedPermissions.isEmpty || !report.removedPermissions.isEmpty {
            lines.append("")
            lines.append("## 三、隐私权限（Info.plist）变更")
            for p in report.addedPermissions { lines.append("- ➕ 新增：`\(p)`") }
            for p in report.removedPermissions { lines.append("- ➖ 移除：`\(p)`") }
        }

        if !report.addedEntitlements.isEmpty || !report.removedEntitlements.isEmpty {
            lines.append("")
            lines.append("## 四、签名能力（Entitlements）变更")
            for e in report.addedEntitlements { lines.append("- ➕ 新增：`\(e)`") }
            for e in report.removedEntitlements { lines.append("- ➖ 移除：`\(e)`") }
        }
        return lines.joined(separator: "\n")
    }

    /// 导出单文件离线自包含 HTML 归因报告（零外链依赖，直接浏览器打开或作为发版附件）
    static func exportHTMLReport(_ report: VersionDeltaAttributionReport) -> String {
        let sign = report.totalDeltaBytes >= 0 ? "+" : "-"
        let deltaStr = "\(sign)\(formatBytes(abs(report.totalDeltaBytes)))"
        let deltaClass = report.totalDeltaBytes > 0 ? "inc" : (report.totalDeltaBytes < 0 ? "dec" : "flat")

        let catRows = report.categoryDeltas.map { cat in
            let s = cat.deltaBytes >= 0 ? "+" : "-"
            let cls = cat.deltaBytes > 0 ? "inc" : (cat.deltaBytes < 0 ? "dec" : "flat")
            return "<tr><td>\(escapeHTML(cat.category))</td><td class='num'>\(formatBytes(cat.oldBytes))</td><td class='num'>\(formatBytes(cat.newBytes))</td><td class='num \(cls)'>\(s)\(formatBytes(abs(cat.deltaBytes)))</td></tr>"
        }.joined(separator: "\n")

        let fileRows = report.topChangedFiles.map { f in
            let s = f.deltaBytes >= 0 ? "+" : "-"
            let cls = f.deltaBytes > 0 ? "inc" : (f.deltaBytes < 0 ? "dec" : "flat")
            return "<tr><td class='mono'>\(escapeHTML(f.path))</td><td class='num'>\(formatBytes(f.oldBytes))</td><td class='num'>\(formatBytes(f.newBytes))</td><td class='num \(cls)'>\(s)\(formatBytes(abs(f.deltaBytes)))</td></tr>"
        }.joined(separator: "\n")

        let permSection: String = {
            guard !report.addedPermissions.isEmpty || !report.removedPermissions.isEmpty else { return "" }
            let items = report.addedPermissions.map { "<li class='inc'>➕ 新增：<code>\(escapeHTML($0))</code></li>" }
                + report.removedPermissions.map { "<li class='dec'>➖ 移除：<code>\(escapeHTML($0))</code></li>" }
            return "<h2>三、隐私权限（Info.plist）变更</h2><ul class='diff-list'>\(items.joined(separator: "\n"))</ul>"
        }()

        let entSection: String = {
            guard !report.addedEntitlements.isEmpty || !report.removedEntitlements.isEmpty else { return "" }
            let items = report.addedEntitlements.map { "<li class='inc'>➕ 新增：<code>\(escapeHTML($0))</code></li>" }
                + report.removedEntitlements.map { "<li class='dec'>➖ 移除：<code>\(escapeHTML($0))</code></li>" }
            return "<h2>四、签名能力（Entitlements）变更</h2><ul class='diff-list'>\(items.joined(separator: "\n"))</ul>"
        }()

        return """
        <!doctype html>
        <html lang="zh-CN">
        <head>
          <meta charset="utf-8" />
          <title>IPA 双版本体积归因报告 - \(escapeHTML(report.newLabel))</title>
          <style>
            body { font-family: -apple-system, BlinkMacSystemFont, sans-serif; margin: 0; padding: 32px; background: #f5f6f8; color: #1d1d1f; }
            .wrap { max-width: 960px; margin: 0 auto; background: #fff; border-radius: 16px; padding: 28px 32px; box-shadow: 0 8px 30px rgba(0,0,0,0.06); }
            h1 { font-size: 22px; margin: 0 0 8px; }
            h2 { font-size: 16px; margin: 24px 0 10px; }
            .meta { display: grid; grid-template-columns: repeat(3, 1fr); gap: 12px; margin: 16px 0 24px; }
            .kpi { background: #f7f8fa; border-radius: 12px; padding: 14px; }
            .kpi small { color: #6e6e73; display: block; font-size: 12px; margin-bottom: 4px; }
            .kpi strong { font-size: 17px; font-variant-numeric: tabular-nums; }
            table { width: 100%; border-collapse: collapse; font-size: 13px; }
            th, td { padding: 9px 10px; border-bottom: 1px solid #eceef2; text-align: left; }
            th { color: #6e6e73; font-weight: 600; background: #fafbfc; }
            .num { text-align: right; font-variant-numeric: tabular-nums; white-space: nowrap; }
            .mono, code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12px; word-break: break-all; }
            .diff-list { margin: 8px 0 0; padding-left: 20px; line-height: 1.8; font-size: 13px; }
            .inc { color: #d93025; font-weight: 600; }
            .dec { color: #137333; font-weight: 600; }
            .flat { color: #6e6e73; }
            @media (prefers-color-scheme: dark) {
              body { background: #0e1015; color: #f2f4f8; }
              .wrap { background: #181b22; box-shadow: 0 8px 30px rgba(0,0,0,0.45); }
              .kpi, th { background: #20242e; }
              .kpi small, th, .flat { color: #a5adbd; }
              th, td { border-bottom-color: #2b303c; }
              .inc { color: #ff6b6b; }
              .dec { color: #4cd964; }
            }
          </style>
        </head>
        <body>
          <div class="wrap">
            <h1>IPA 双版本体积与配置归因报告</h1>
            <div class="meta">
              <div class="kpi"><small>基准版本</small><strong>\(escapeHTML(report.oldLabel))</strong><div>\(formatBytes(report.oldTotalBytes))</div></div>
              <div class="kpi"><small>当前版本</small><strong>\(escapeHTML(report.newLabel))</strong><div>\(formatBytes(report.newTotalBytes))</div></div>
              <div class="kpi"><small>总体积变化</small><strong class="\(deltaClass)">\(deltaStr)</strong></div>
            </div>
            <h2>一、按模块分类体积变化</h2>
            <table><thead><tr><th>分类</th><th class="num">旧版本</th><th class="num">新版本</th><th class="num">净变化</th></tr></thead><tbody>\(catRows)</tbody></table>
            <h2>二、Top 变化文件明细</h2>
            <table><thead><tr><th>文件路径</th><th class="num">旧大小</th><th class="num">新大小</th><th class="num">净变化</th></tr></thead><tbody>\(fileRows)</tbody></table>
            \(permSection)
            \(entSection)
          </div>
        </body>
        </html>
        """
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
