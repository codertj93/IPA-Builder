import AppKit
import Observation

/// 将被选中的正文转换为可编辑文本，生命周期与当前抓包窗口一致。
@MainActor
final class ModelSampleConversion {
    private var conversion: Task<Void, Never>?

    /// 只允许最后一次操作提交结果，防止慢速 Plist 转换在用户返回后抢走焦点。
    func cancel() {
        conversion?.cancel()
        conversion = nil
    }

    /// - Parameters:
    ///   - payload: 当前选中的完整正文快照。
    ///   - store: 当前工作台，用于反馈转换错误。
    ///   - onReady: 仅在转换仍有效时进入生成器。
    func convert(_ payload: NetworkCaptureStore.DecodedBodyPayload, in store: AppStore,
                 onReady: @escaping @MainActor (String) -> Void) {
        cancel()
        conversion = Task { [weak store] in
            guard !Task.isCancelled else { return }
            let job = Task.detached(priority: .userInitiated) { try payload.modelText() }
            do {
                let text = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
                guard !Task.isCancelled else { return }
                onReady(text)
            } catch {
                if !Task.isCancelled { store?.showToast(error.localizedDescription, isError: true) }
            }
        }
    }
}

/// 抓包窗口独享的临时草稿。只保存切换正文所需的数据，不保留查询串、认证头或会话引用。
nonisolated struct CaptureModelDraft: Identifiable, Sendable {
    enum Origin: String, Sendable {
        case request = "请求体"
        case response = "响应体"
        case node = "JSON 节点"
        case manual = "手动输入"
    }

    let id = UUID()
    var text: String
    var root: String
    var origin: Origin
    private(set) var entry: NetworkCaptureEntry?
    var edits: [ModelFieldKey: ModelFieldEdit] = [:]
    var path: [ModelSample.Step] = []
    var format = ModelSample.Format.automatic
    var resumed = false

    init(text: String = "", root: String = "APIResponse", origin: Origin = .manual, entry: NetworkCaptureEntry? = nil) {
        self.text = text
        self.root = root
        self.origin = origin
        if let entry {
            let mime = entry.requestHeaders.filter { $0.key.lowercased() == "content-type" }
            self.entry = NetworkCaptureEntry(method: entry.method, scheme: entry.scheme, host: entry.host,
                port: entry.port, path: entry.path, statusCode: entry.statusCode, requestHeaders: mime,
                requestBodyData: entry.requestBodyData, requestBodyTruncated: entry.requestBodyTruncated,
                responseHeaders: [("Content-Type", entry.responseContentType)],
                responseBodyData: entry.responseBodyData, responseBodyTruncated: entry.responseBodyTruncated)
        }
    }

    /// 通用的列表和详情路径补上资源名，避免不同接口都叫 ListResponse。
    static func name(for path: String, request: Bool) -> String {
        let parts = path.split(separator: "/")
        var resource = path
        if let last = parts.last, ["list", "detail", "info"].contains(last.lowercased()),
           let parent = parts.dropLast().last, parent.allSatisfy({ $0.isLetter }) {
            resource = "\(parent)_\(last)"
        }
        let base = JSONModelGenerator.suggestRootName(fromPath: resource)
        guard request else { return base }
        return (base.hasSuffix("Response") ? String(base.dropLast(8)) : base) + "Request"
    }

    /// - Parameters:
    ///   - host: 宿主内容区域，包含主窗口侧栏。
    ///   - expanded: 是否最大化可用编辑空间。
    /// - Returns: 不超过宿主范围的浮层尺寸。
    static func size(in host: CGSize, expanded: Bool) -> CGSize {
        let width = max(0, host.width - (expanded ? 12 : host.width < 1200 ? 60 : 80))
        let height = max(0, host.height - (expanded ? 16 : host.height < 800 ? 60 : 70))
        return expanded ? CGSize(width: width, height: height)
            : CGSize(width: min(1740, width), height: min(980, height))
    }
}

/// 每个抓包视图持有自己的浮层状态，保留列表统计而不额外留存整份会话正文。
@MainActor
@Observable
final class CaptureModelPanel {
    var active: CaptureModelDraft?
    var saved: CaptureModelDraft?
    private(set) var bounds = CGSize(width: 1060, height: 740)
    private(set) var visibleCount: Int?
    private(set) var hadRows = false
    private(set) var domains: [(host: String, count: Int, errorCount: Int)]?

    /// - Parameters:
    ///   - draft: 当前窗口使用的样本。
    ///   - host: 打开时宿主内容区域。
    ///   - rows: 当前筛选后的列表，仅提取可见数量。
    ///   - capture: 抓包仍然运行，关闭浮层后重新读取最新记录。
    func open(_ draft: CaptureModelDraft, host: CGSize, rows: [NetworkCaptureEntry], capture: NetworkCaptureStore) {
        guard active == nil else { return }
        bounds = host
        hadRows = !rows.isEmpty
        visibleCount = rows.lazy.filter { !$0.isMarker }.count
        domains = capture.domainSummaries()
        active = draft
    }

    func resumeList() {
        visibleCount = nil
        domains = nil
        hadRows = false
    }
}
