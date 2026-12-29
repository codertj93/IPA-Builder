import SwiftUI

/// 用户手选的历史区间仅用于草稿，不能将其提升为归档来源证据。
nonisolated struct ReviewedRange: Sendable {
    static let rule = 2
    let start: String
    let end: String
    let notes: String
    let evidence: String

    static func read(root: String, start: String, end: String) async throws -> Self {
        guard [start, end].allSatisfy({ $0.range(of: #"^([0-9a-f]{40}|[0-9a-f]{64})$"#, options: .regularExpression) != nil }) else {
            throw RepositoryIssue("请输入两个完整对象号")
        }
        let session = try await RepositorySession.open(root)
        guard try await session.git(["rev-parse", "--is-shallow-repository"]) == "false" else { throw RepositoryIssue("浅仓库无法确认完整范围") }
        _ = try await session.git(["merge-base", "--is-ancestor", start, end])
        guard start != end else { return Self(start: start, end: end, notes: "", evidence: "相同提交，请单独核对配置和产物差异") }
        let relative = try await RepositorySession.run(root, ["rev-parse", "--show-prefix"])
        // 控制字符在 Git 的路径输出中会被转义，无法冒充提交分隔符。
        let log = try await session.git(["log", "--format=%x1f%H%x1f%P%x1f%s", "--name-only", "-201", start + ".." + end])
        let rows = ("\n" + log).components(separatedBy: "\n\u{1f}").dropFirst()
        guard !rows.isEmpty else { throw RepositoryIssue("区间缺少完整提交证据") }
        var seen = Set<String>()
        var entries = [String]()
        var evidence = ["手选范围 \(start)..\(end)"]
        for row in rows.prefix(200) {
            let parts = row.components(separatedBy: "\n")
            let fields = parts[0].components(separatedBy: "\u{1f}")
            let paths = parts.dropFirst().filter { !$0.isEmpty }
            let locks = ["Package.resolved", "Podfile.lock", "yarn.lock", "package-lock.json", "pubspec.lock"]
            let dependency = paths.contains { locks.contains(String($0.split(separator: "/").last ?? "")) }
            let shared = paths.contains { path in
                path.split(separator: "/").contains { ["shared", "common", "modules", "packages"].contains($0.lowercased()) }
            }
            let direct = paths.contains { !$0.hasPrefix("\"") && (relative.isEmpty || $0.hasPrefix(relative)) }
            let scope = [direct ? "工程" : "", shared ? "共享模块候选" : "", dependency ? "依赖锁" : ""]
                .filter { !$0.isEmpty }.joined(separator: "、")
            guard fields.count == 3 else { throw RepositoryIssue("提交字段解析失败") }
            let (category, text) = ReleaseNotesGeneratorService.classifyAndClean(fields[2])
            let reason: String
            if fields[1].contains(" ") { reason = "合并" }
            else if !direct { reason = "归属待核对，未自动选入" }
            else if ReleaseNotesGeneratorService.isNoiseCommit(fields[2]) || text.isEmpty { reason = "非发布变更" }
            else if !seen.insert(text).inserted { reason = "重复" }
            else {
                entries.append("• \(category.title) · \(text)")
                reason = "选入"
            }
            evidence.append("\(fields[0]) · \(scope.isEmpty ? "范围外" : scope) · \(reason) · \(fields[2])")
        }
        if rows.count > 200 { evidence.append("已截断，仅展示最新 200 条") }
        return Self(start: start, end: end, notes: entries.joined(separator: "\n"), evidence: evidence.joined(separator: "\n"))
    }
}

/// 预览与编辑分开，异步结果不能覆盖后来输入的正文。
struct RangeDraftEditor: View {
    let root: String
    let key: String
    let store: AppStore
    @Binding var text: String
    @State private var start = ""
    @State private var end = ""
    private var revision: DeliveryState.DraftRevision? { store.deliveryState.rangeDrafts?[key] }
    @State private var busy = false
    @State private var failure = ""
    @State private var request: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading) {
            HStack(spacing: 8) {
                TextField("起点完整 OID", text: $start)
                    .textFieldStyle(.roundedBorder)
                TextField("终点完整 OID", text: $end)
                    .textFieldStyle(.roundedBorder)
                Button("比较草稿") {
                    busy = true
                    failure = ""
                    request = Task { [original = text, start, end, expected = revision] in
                        defer { busy = false }
                        do {
                            let result = try await ReviewedRange.read(root: root, start: start, end: end)
                            guard !Task.isCancelled, original == text else { failure = "正文已变化，请重新比较"; return }
                            let details = result.evidence + "\n\n原稿\n" + text + "\n\n生成稿\n" + result.notes
                            if result.notes.isEmpty { failure = "没有可选变更，保留原稿。" + result.evidence; return }
                            guard AppStore.review("替换手写稿", details), original == text else { return }
                            try store.deliveryState.saveRange(key: key, expected: expected, original: original, result: result)
                            store.persist()
                            text = result.notes
                        } catch { failure = error.localizedDescription }
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                if let revision {
                    Button("恢复原稿") {
                        let current = text
                        guard AppStore.review("恢复比较前原稿", "当前稿\n" + current + "\n原稿\n" + revision.previous),
                              current == text, self.revision == revision else { return }
                        text = revision.previous
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(text == revision.previous)
                }
            }.disabled(busy)
            if let revision {
                Text("手选范围 · 规则 \(revision.rule) · 第 \(revision.revision) 版" + (text == revision.generated ? " · 生成稿" : " · 已编辑"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !failure.isEmpty { Text(failure).lineLimit(2).help(failure).foregroundStyle(.orange) }
        }.onAppear {
            start = revision?.start ?? ""
            end = revision?.end ?? ""
        }.onDisappear { request?.cancel() }
    }
}
