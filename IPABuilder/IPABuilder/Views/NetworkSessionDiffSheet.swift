import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 纯内存会话快照管理与批量接口 Diff 对比面板（最多 5 份 / 总预算 ≤ 32 MiB；HAR 严格仅元数据对比）。
struct NetworkSessionDiffSheet: View {
    @Bindable var store: AppStore
    @Bindable var capture: NetworkCaptureStore
    let onClose: () -> Void

    @State private var snapshotNameInput: String = ""
    @State private var baselineID: UUID? = nil
    @State private var comparisonID: UUID? = nil
    @Environment(\.colorScheme) private var colorScheme

    private var snapshots: [NetworkSessionSnapshot] {
        capture.sessionSnapshots.snapshots
    }

    private var diffReport: NetworkSessionDiffReport? {
        guard let bID = baselineID, let cID = comparisonID, bID != cID,
              let base = snapshots.first(where: { $0.id == bID }),
              let comp = snapshots.first(where: { $0.id == cID }) else { return nil }
        return NetworkSessionDiffEngine.compare(baseline: base, comparison: comp)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                QuietGlyphBadge(icon: "arrow.left.arrow.right.square", tint: .purple, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text("会话快照与批量接口 Diff")
                        .font(AppFont.sectionTitle)
                    Text("纯内存最多 5 份快照（总上限 32 MiB），按映射前逻辑接口聚合；HAR 仅对比元数据")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                let usedText = FormatHelper.bytes(Int64(capture.sessionSnapshots.totalEstimatedBytes))
                StatusPill(
                    text: "\(snapshots.count)/\(NetworkSessionSnapshotVault.maxSnapshots) · \(usedText) / 32 MB",
                    tint: .secondary
                )
            }

            // 快照保存与 HAR 导入条
            HStack(spacing: 8) {
                TextField("快照名称（例如：改前基线 / 升级后回归）", text: $snapshotNameInput)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                Button {
                    saveCurrentSession()
                } label: {
                    Label("保存当前会话", systemImage: "camera.aperture")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(capture.entries.filter({ !$0.isMarker }).isEmpty)

                Button {
                    importHARAsSnapshot()
                } label: {
                    Label("导入 HAR（仅元数据）", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if snapshots.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "rectangle.stack.badge.plus")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text("暂无内存会话快照")
                        .font(AppFont.bodySemibold)
                    Text("先在抓包中走一遍核心业务流程并点击「保存当前会话」，切换版本或环境后再保存第二份即可批量对比接口增删、状态回归、耗时变化与 JSON Schema 差异。")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 480)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
            } else {
                // 已存快照胶囊条
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(snapshots) { snap in
                            HStack(spacing: 6) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(snap.name)
                                        .font(AppFont.caption)
                                        .lineLimit(1)
                                    Text("\(snap.source.badgeText) · \(snap.entries.count) 条")
                                        .font(AppFont.micro)
                                        .foregroundStyle(.secondary)
                                }
                                Button {
                                    capture.sessionSnapshots.removeSnapshot(id: snap.id)
                                    syncDefaultSelections()
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                                    .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                            )
                        }
                    }
                }

                // 基线 vs 对比选择器
                HStack(spacing: 10) {
                    Text("基线").font(AppFont.caption).foregroundStyle(.secondary)
                    Picker("基线", selection: $baselineID) {
                        Text("请选择基线").tag(UUID?.none)
                        ForEach(snapshots) { snap in
                            Text("\(snap.name) (\(snap.entries.count) 条)").tag(Optional(snap.id))
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)

                    Image(systemName: "arrow.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)

                    Text("对比").font(AppFont.caption).foregroundStyle(.secondary)
                    Picker("对比", selection: $comparisonID) {
                        Text("请选择对比").tag(UUID?.none)
                        ForEach(snapshots) { snap in
                            Text("\(snap.name) (\(snap.entries.count) 条)").tag(Optional(snap.id))
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    Spacer()
                }

                if let report = diffReport {
                    HStack(spacing: 8) {
                        StatusPill(text: "共 \(report.rows.count) 个逻辑接口", tint: .secondary)
                        if report.addedCount > 0 {
                            StatusPill(text: "新增 \(report.addedCount)", tint: .green)
                        }
                        if report.removedCount > 0 {
                            StatusPill(text: "消失 \(report.removedCount)", tint: .orange)
                        }
                        if report.statusRegressionCount > 0 {
                            StatusPill(text: "状态回归 \(report.statusRegressionCount)", tint: .red)
                        }
                        if report.schemaChangedCount > 0 {
                            StatusPill(text: "Schema 变更 \(report.schemaChangedCount)", tint: .purple)
                        }
                        if report.isMetadataOnly {
                            StatusPill(text: "含 HAR · 仅元数据对比", icon: "info.circle", tint: .orange)
                        }
                        Spacer()
                    }

                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(report.rows) { row in
                                diffRowCard(row)
                            }
                        }
                    }
                } else {
                    VStack(spacing: 6) {
                        Spacer()
                        Text(snapshots.count < 2 ? "请再保存或导入至少 1 份快照以开启批量对比" : "请选择两份不同的快照进行对比")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            AppDivider()
            HStack {
                if !snapshots.isEmpty {
                    Button("清空全部快照") {
                        capture.sessionSnapshots.clearAll()
                        baselineID = nil
                        comparisonID = nil
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Spacer()
                Button("完成") { onClose() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .frame(width: 780, height: 560)
        .onAppear { syncDefaultSelections() }
    }

    private func diffRowCard(_ row: EndpointDiffRow) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                StatusPill(text: row.key.method, tint: .blue)
                Text("\(row.key.host)\(row.key.normalizedPath)")
                    .font(AppFont.code(11.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                let presenceTint: Color = {
                    switch row.presence {
                    case .both: return .secondary
                    case .onlyInBaseline: return .orange
                    case .onlyInComparison: return .green
                    }
                }()
                StatusPill(text: row.presence.badgeText, tint: presenceTint)
                if row.statusRegressed {
                    StatusPill(text: "状态回归", tint: .red)
                }
            }

            HStack(spacing: 14) {
                Text("状态：\(row.baselineStatusSummary) → \(row.comparisonStatusSummary)")
                    .font(AppFont.micro)
                    .foregroundStyle(row.statusRegressed ? .red : .secondary)
                Text("耗时：\(row.timingDiff.summaryText)")
                    .font(AppFont.micro)
                    .foregroundStyle(.secondary)
                Text("Schema：\(row.schemaDiff.summaryText)")
                    .font(AppFont.micro)
                    .foregroundStyle(schemaTint(row.schemaDiff))
                Spacer()
                Text("样本 \(row.baselineCount) vs \(row.comparisonCount)")
                    .font(AppFont.micro)
                    .foregroundStyle(.tertiary)
            }

            if case .changed(let added, let removed, let types) = row.schemaDiff {
                let details = [
                    added.isEmpty ? nil : "新增: \(added.prefix(4).joined(separator: ", "))",
                    removed.isEmpty ? nil : "移除: \(removed.prefix(4).joined(separator: ", "))",
                    types.isEmpty ? nil : "类型: \(types.prefix(3).joined(separator: "; "))"
                ].compactMap { $0 }.joined(separator: "  |  ")
                Text(details)
                    .font(AppFont.code(10.5))
                    .foregroundStyle(.purple)
                    .lineLimit(2)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder(row.statusRegressed ? Color.red.opacity(0.45) : AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
        )
    }

    private func schemaTint(_ status: EndpointSchemaDiffStatus) -> Color {
        switch status {
        case .changed: return .purple
        case .identical: return .green
        case .metadataOnlyHAR, .unknown: return .secondary
        }
    }

    private func saveCurrentSession() {
        let name = snapshotNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = capture.sessionSnapshots.saveLiveSnapshot(name: name, entries: capture.entries)
        snapshotNameInput = ""
        syncDefaultSelections(preferNewest: result.snapshot.id)
        var msg = "已保存纯内存快照「\(result.snapshot.name)」（\(result.snapshot.entries.count) 条）"
        if !result.evictedNames.isEmpty {
            msg += "，超限已自动淘汰最旧快照"
        }
        store.showToast(msg)
    }

    private func importHARAsSnapshot() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "har") ?? .json, .json]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let defaultName = url.deletingPathExtension().lastPathComponent
        let maxHARBytes = 64 * 1024 * 1024
        Task {
            let outcome: Result<Data, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                    if let fileSize = (attrs[.size] as? NSNumber)?.intValue, fileSize > maxHARBytes {
                        return .failure(NSError(
                            domain: "IPABuilder.HAR",
                            code: 413,
                            userInfo: [NSLocalizedDescriptionKey: "HAR 文件超过 64 MB 安全上限，已中止导入"]
                        ))
                    }
                    let data = try Data(contentsOf: url, options: [.mappedIfSafe])
                    return .success(data)
                } catch {
                    return .failure(error)
                }
            }.value

            await MainActor.run {
                switch outcome {
                case .failure(let err):
                    store.showToast("导入 HAR 失败：\(err.localizedDescription)", isError: true)
                case .success(let data):
                    if let res = capture.sessionSnapshots.importHARSnapshot(name: defaultName, harData: data) {
                        syncDefaultSelections(preferNewest: res.snapshot.id)
                        store.showToast("已导入 HAR 元数据快照「\(res.snapshot.name)」（\(res.snapshot.entries.count) 条，仅元数据对比）")
                    } else {
                        store.showToast("无法解析所选 HAR 文件或其中不包含有效请求", isError: true)
                    }
                }
            }
        }
    }

    private func syncDefaultSelections(preferNewest: UUID? = nil) {
        let list = snapshots
        guard !list.isEmpty else {
            baselineID = nil
            comparisonID = nil
            return
        }
        if let newest = preferNewest {
            if let currentComp = comparisonID, currentComp != newest, list.contains(where: { $0.id == currentComp }) {
                baselineID = currentComp
                comparisonID = newest
            } else {
                comparisonID = newest
                baselineID = list.first(where: { $0.id != newest })?.id
            }
            return
        }
        if baselineID == nil || !list.contains(where: { $0.id == baselineID }) {
            baselineID = list.count >= 2 ? list[1].id : list[0].id
        }
        if comparisonID == nil || !list.contains(where: { $0.id == comparisonID }) {
            comparisonID = list[0].id
        }
    }
}
