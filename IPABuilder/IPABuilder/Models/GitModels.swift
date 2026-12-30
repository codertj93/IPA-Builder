import Foundation

/// 工作区单个文件的 Git 变更状态
nonisolated enum GitChangeKind: String, Sendable, Hashable, Codable {
    case modified
    case added
    case deleted
    case renamed
    case copied
    case untracked
    case unmerged

    var badge: String {
        switch self {
        case .modified: return "M"
        case .added: return "A"
        case .deleted: return "D"
        case .renamed: return "R"
        case .copied: return "C"
        case .untracked: return "?"
        case .unmerged: return "U"
        }
    }

    var label: String {
        switch self {
        case .modified: return "已修改"
        case .added: return "新增"
        case .deleted: return "已删除"
        case .renamed: return "重命名"
        case .copied: return "复制"
        case .untracked: return "未跟踪"
        case .unmerged: return "冲突"
        }
    }

    static func from(code: Character) -> GitChangeKind {
        switch code {
        case "A": return .added
        case "D": return .deleted
        case "R": return .renamed
        case "C": return .copied
        case "?": return .untracked
        case "U": return .unmerged
        default: return .modified
        }
    }
}

/// 工作区 / 暂存区单条文件变更
nonisolated struct GitFileChangeItem: Identifiable, Sendable, Hashable {
    var id: String { "\(isStaged ? "staged" : "unstaged")::\(path)" }
    var path: String
    var oldPath: String? = nil
    var kind: GitChangeKind
    var isStaged: Bool

    var fileName: String {
        URL(fileURLWithPath: path).lastPathComponent
    }

    var directoryPath: String {
        let dir = (path as NSString).deletingLastPathComponent
        return dir == "." ? "" : dir
    }

    var displayPath: String {
        if let oldPath, !oldPath.isEmpty, oldPath != path {
            return "\(oldPath) → \(path)"
        }
        return path
    }
}

/// 结构化 Diff 行类型
nonisolated enum GitDiffLineKind: Sendable, Hashable {
    case meta
    case hunkHeader
    case context
    case addition
    case deletion
}

/// 结构化 Diff 单行（含旧/新行号，用于红绿高亮渲染）
nonisolated struct GitDiffLine: Identifiable, Sendable, Hashable {
    var id: Int
    var kind: GitDiffLineKind
    var oldLineNumber: Int?
    var newLineNumber: Int?
    var text: String
}

/// 单个 Diff 代码块（支持块级暂存与撤回）
nonisolated struct GitDiffHunk: Identifiable, Sendable, Hashable {
    var id: Int
    var header: String
    var oldStart: Int
    var oldCount: Int
    var newStart: Int
    var newCount: Int
    var lines: [GitDiffLine]
    /// 原始 unified diff hunk 文本（含 @@ 头及随后 +/-/空格行，用于生成块级 patch）
    var rawLines: [String]
}

/// 单个文件的结构化 Diff 文档
nonisolated struct GitDiffDocument: Sendable, Hashable {
    var filePath: String
    var isStaged: Bool
    var isBinary: Bool = false
    var isUntrackedPreview: Bool = false
    var fileHeaderLines: [String] = []
    var hunks: [GitDiffHunk] = []
    var rawText: String = ""

    var additionsCount: Int {
        hunks.reduce(0) { acc, hunk in
            acc + hunk.lines.filter { $0.kind == .addition }.count
        }
    }

    var deletionsCount: Int {
        hunks.reduce(0) { acc, hunk in
            acc + hunk.lines.filter { $0.kind == .deletion }.count
        }
    }

    var isEmpty: Bool {
        !isBinary && hunks.isEmpty && rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 构造仅包含单个 Hunk 的合法 Unified Patch（供 `git apply --cached` 按块暂存/撤回）
    func makePatch(forHunkIndex index: Int) -> String? {
        guard hunks.indices.contains(index), !isBinary, !isUntrackedPreview else { return nil }
        let header: [String]
        if fileHeaderLines.contains(where: { $0.hasPrefix("--- ") })
            && fileHeaderLines.contains(where: { $0.hasPrefix("+++ ") }) {
            header = fileHeaderLines
        } else {
            header = [
                "diff --git a/\(filePath) b/\(filePath)",
                "--- a/\(filePath)",
                "+++ b/\(filePath)"
            ]
        }
        let body = hunks[index].rawLines
        guard !body.isEmpty else { return nil }
        return (header + body).joined(separator: "\n") + "\n"
    }
}

/// 提交历史单条记录
nonisolated struct GitCommitRecord: Identifiable, Sendable, Hashable {
    var id: String { hash }
    var hash: String
    var shortHash: String
    var authorName: String
    var authorEmail: String
    var relativeDate: String
    var isoDate: String
    var subject: String
    var body: String = ""
    var decorations: [String] = []
}

/// 单次提交中的文件变动统计
nonisolated struct GitCommitFileStat: Identifiable, Sendable, Hashable {
    var id: String { path }
    var status: GitChangeKind
    var path: String
    var additions: Int?
    var deletions: Int?
}

/// 单次提交完整详情（元信息 + 变动文件 + 结构化 Diff）
nonisolated struct GitCommitDetail: Sendable, Hashable {
    var commit: GitCommitRecord
    var files: [GitCommitFileStat]
    var diffText: String
    var diffDocument: GitDiffDocument
}

/// 远程仓库配置项
nonisolated struct GitRemoteItem: Identifiable, Sendable, Hashable {
    var id: String { name }
    var name: String
    var fetchURL: String
    var pushURL: String

    var protocolLabel: String {
        let lower = fetchURL.lowercased()
        if lower.hasPrefix("https://") { return "HTTPS" }
        if lower.hasPrefix("http://") { return "HTTP" }
        if lower.hasPrefix("ssh://") || fetchURL.contains("@") { return "SSH" }
        return "Local"
    }
}

/// 贮藏（Stash）条目
nonisolated struct GitStashItem: Identifiable, Sendable, Hashable {
    var id: String { ref }
    var index: Int
    var ref: String          // e.g. "stash@{0}"
    var branch: String
    var message: String
    var relativeDate: String
}

/// 标签（Tag）条目
nonisolated struct GitTagItem: Identifiable, Sendable, Hashable {
    var id: String { name }
    var name: String
    var shortHash: String
    var subject: String
    var relativeDate: String
    var isAnnotated: Bool
}

/// 工作区实时文件分组快照
nonisolated struct GitChangesSnapshot: Sendable, Hashable {
    var staged: [GitFileChangeItem] = []
    var unstaged: [GitFileChangeItem] = []
    var conflicts: [GitFileChangeItem] = []

    var totalCount: Int { staged.count + unstaged.count + conflicts.count }
    var isClean: Bool { staged.isEmpty && unstaged.isEmpty && conflicts.isEmpty }
}

/// 合并冲突快速解决策略
nonisolated enum GitConflictResolutionStrategy: Sendable {
    case ours
    case theirs

    var title: String {
        switch self {
        case .ours: return "当前分支版本 (Ours)"
        case .theirs: return "传入分支版本 (Theirs)"
        }
    }
}

/// 代码仓库工作台聚合状态快照
nonisolated struct GitWorkbenchSnapshot: Sendable, Hashable {
    var status: GitWorkingTreeStatus = GitWorkingTreeStatus()
    var changes: GitChangesSnapshot = GitChangesSnapshot()
    var branches: [GitBranchItem] = []
    var remotes: [GitRemoteItem] = []
    var stashes: [GitStashItem] = []
    var tags: [GitTagItem] = []
    var hasCommits: Bool = false
}

/// 通用 Git 操作执行结果
nonisolated struct GitOperationResult: Sendable, Hashable {
    var succeeded: Bool
    var message: String
    var detail: String = ""

    static func ok(_ message: String, detail: String = "") -> GitOperationResult {
        GitOperationResult(succeeded: true, message: message, detail: detail)
    }

    static func fail(_ message: String, detail: String = "") -> GitOperationResult {
        GitOperationResult(succeeded: false, message: message, detail: detail)
    }
}
