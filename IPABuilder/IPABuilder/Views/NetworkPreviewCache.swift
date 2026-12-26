import Foundation
import SwiftUI

/// 网络抓包检查器轻量预览缓存（隔离高频 60ms 抓包刷帧时的重复正文解码、JSON 树解析与 Hex 格式化）。
@MainActor
final class NetworkJSONPreviewCache {
    static let shared = NetworkJSONPreviewCache()

    // 抓包列表的增量刷新不应反复格式化当前正文。仅保留上一次预览，避免扩大历史缓存。
    private var lastHex: (id: UUID, request: Bool, bytes: Int, text: String)?
    private var lastLines: (text: String, count: Int)?

    func hex(for id: UUID, request: Bool, data: Data) -> String {
        if let lastHex, lastHex.id == id, lastHex.request == request, lastHex.bytes == data.count {
            return lastHex.text
        }
        let text = NetworkCaptureStore.formatHexDump(data)
        lastHex = (id, request, data.count, text)
        return text
    }

    func lineCount(for text: String) -> Int {
        if let lastLines, lastLines.text == text { return lastLines.count }
        let count = text.isEmpty ? 0 : text.utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 }
        lastLines = (text, count)
        return count
    }

    private var decodedCache: [String: NetworkCaptureStore.DecodedBodyPayload] = [:]
    private var decodedOrder: [String] = []
    private var treeCache: [String: [JSONTreeNode]] = [:]
    private var treeOrder: [String] = []
    private let capacity = 24

    func decodedPayload(for entryID: UUID, slot: String, data: Data, contentType: String) -> NetworkCaptureStore.DecodedBodyPayload {
        let key = "\(entryID.uuidString)-\(slot)-\(data.count)-\(contentType)"
        if let cached = decodedCache[key] {
            return cached
        }
        let item = NetworkCaptureStore.decodeBodyPayload(data: data, contentType: contentType)
        decodedCache[key] = item
        decodedOrder.append(key)
        if decodedOrder.count > capacity {
            let evicted = decodedOrder.removeFirst()
            decodedCache.removeValue(forKey: evicted)
        }
        return item
    }

    func jsonTree(for entryID: UUID, text: String) -> [JSONTreeNode]? {
        let key = "\(entryID.uuidString)-\(text.utf8.count)"
        if let cached = treeCache[key] {
            return cached
        }
        guard let nodes = JSONTreeNode.parse(fromJSONText: text) else { return nil }
        treeCache[key] = nodes
        treeOrder.append(key)
        if treeOrder.count > capacity {
            let evicted = treeOrder.removeFirst()
            treeCache.removeValue(forKey: evicted)
        }
        return nodes
    }
}

struct CopyableKeyValueRow: View {
    let key: String
    let value: String
    let isStriped: Bool
    let onCopy: (String, String) -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(key)
                .font(AppFont.code(11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 124, alignment: .leading)
                .lineLimit(1)
            Text(value)
                .font(AppFont.code(11))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if isHovered && !value.isEmpty {
                Button {
                    onCopy(value, key)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("复制「\(key)」的值")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(isHovered ? Color.primary.opacity(0.05) : (isStriped ? Color.primary.opacity(0.025) : Color.clear))
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("复制值") { onCopy(value, key) }
            Button("复制 Key: Value") { onCopy("\(key): \(value)", "\(key): \(value)") }
        }
    }
}
