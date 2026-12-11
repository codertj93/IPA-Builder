import SwiftUI

/// v1.2.0 体积 X 光视图：原生 Canvas 矩形树图（Treemap）+ Assets.car 穿透 + SHA-256 重复资源扫描
struct IPAInspectorTreemapView: View {
    let result: IPAInspectionResult
    @Environment(\.colorScheme) private var colorScheme

    private struct TreemapRect: Identifiable {
        let id: String
        let segment: IPASizeSegment
        let rect: CGRect
        let color: Color
    }

    @State private var copiedChecklistHint: Bool = false

    private var deep: IPADeepAnalysisReport { result.deepAnalysis }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            slimmingRecommendationsCard
            treemapCard
            assetsCarCard
            duplicateAssetsCard
        }
    }

    // MARK: - 0. Quantified Bundle Slimming Recommendations

    private var slimmingRecommendationsCard: some View {
        let recs = IPAInspectorDeepAnalyzer.slimmingRecommendations(for: result)
        let totalSavings = recs.reduce(Int64(0)) { $0 + $1.estimatedSavingsBytes }
        return SurfaceCard(padding: 16) {
            VStack(alignment: .leading, spacing: 11) {
                SectionHeaderRow(
                    title: "可量化包体瘦身建议",
                    subtitle: recs.isEmpty
                        ? "未发现显著重复资源、超大单图或冗余架构切片，包体结构良好"
                        : (totalSavings > 0
                           ? "综合重复资源与大图分析，预计具备约 \(ByteCountFormatter.string(fromByteCount: totalSavings, countStyle: .file)) 的可优化空间"
                           : "检测到影响包体体积或审核的二进制配置项，建议优先排查"),
                    icon: "scalemass.fill"
                ) {
                    Button {
                        ClipboardHelper.copy(IPAInspectorDeepAnalyzer.exportSlimmingChecklistMarkdown(for: result))
                        copiedChecklistHint = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                            copiedChecklistHint = false
                        }
                    } label: {
                        Label(copiedChecklistHint ? "已复制清单" : "复制优化清单", systemImage: copiedChecklistHint ? "checkmark" : "doc.on.doc")
                            .font(AppFont.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if !recs.isEmpty {
                    Divider()
                    VStack(spacing: 7) {
                        ForEach(recs) { rec in
                            let tint: Color = rec.severity == .blocker ? .red : (rec.severity == .warning ? .orange : .green)
                            HStack(alignment: .top, spacing: 9) {
                                Image(systemName: rec.severity == .blocker ? "xmark.octagon.fill" : "lightbulb.fill")
                                    .foregroundStyle(tint)
                                    .padding(.top, 1.5)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(rec.title)
                                        .font(AppFont.bodyMedium)
                                    Text(rec.detail)
                                        .font(AppFont.captionRegular)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 6)
                                if !rec.formattedSavings.isEmpty {
                                    StatusPill(text: "可省约 \(rec.formattedSavings)", tint: tint)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(tint.opacity(0.065), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                        }
                    }
                }
            }
        }
    }

    // MARK: - 1. Canvas Treemap + Top Segments

    private var treemapCard: some View {
        SurfaceCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeaderRow(
                    title: "包体构成与体积分布（Treemap）",
                    subtitle: "按解包后真实字节占比可视化展示各模块体积分布（总解包体积 \(result.formattedUncompressedSize)）",
                    icon: "square.grid.2x2.fill"
                ) {
                    StatusPill(text: "压缩率 \(compressionPercent)%", tint: .indigo)
                }

                // Category legend
                FlowLayout(spacing: 10) {
                    legendDot("主程序二进制", color: .blue)
                    legendDot("Framework", color: .purple)
                    legendDot("图片资源包", color: .orange)
                    legendDot("App Extensions", color: .teal)
                    legendDot("资源 Bundle", color: .green)
                    legendDot("其他文件", color: .gray)
                }

                let segments = Array((result.allSizeSegments.isEmpty ? result.topSizeSegments : result.allSizeSegments).prefix(14))
                if !segments.isEmpty {
                    GeometryReader { geo in
                        let rects = layoutTreemap(segments: segments, in: CGRect(origin: .zero, size: geo.size))
                        Canvas { ctx, _ in
                            for item in rects {
                                let insetRect = item.rect.insetBy(dx: 1.5, dy: 1.5)
                                guard insetRect.width > 2 && insetRect.height > 2 else { continue }
                                let path = Path(roundedRect: insetRect, cornerRadius: 7, style: .continuous)
                                ctx.fill(path, with: .color(item.color.opacity(colorScheme == .dark ? 0.72 : 0.80)))
                                ctx.stroke(path, with: .color(Color.white.opacity(colorScheme == .dark ? 0.14 : 0.35)), lineWidth: 1)

                                if insetRect.width > 68 && insetRect.height > 34 {
                                    let title = Text(item.segment.name)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundColor(.white)
                                    let sizeStr = Text(item.segment.formattedSize)
                                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                                        .foregroundColor(.white.opacity(0.88))
                                    ctx.draw(title, in: CGRect(x: insetRect.minX + 7, y: insetRect.minY + 6, width: insetRect.width - 14, height: 15))
                                    if insetRect.height > 44 {
                                        ctx.draw(sizeStr, in: CGRect(x: insetRect.minX + 7, y: insetRect.minY + 22, width: insetRect.width - 14, height: 14))
                                    }
                                }
                            }
                        }
                    }
                    .frame(height: 196)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                Divider()

                VStack(spacing: 8) {
                    ForEach(result.topSizeSegments) { seg in
                        HStack(spacing: 10) {
                            Circle()
                                .fill(colorForCategory(seg.category))
                                .frame(width: 8, height: 8)
                            Text(seg.name)
                                .font(AppFont.bodyMedium)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(seg.category)
                                .font(AppFont.captionRegular)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(seg.formattedSize) · \(String(format: "%.1f%%", seg.ratio * 100))")
                                .font(AppFont.monoSmall)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 2. Assets.car Drill-Down

    private var assetsCarCard: some View {
        SurfaceCard(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeaderRow(
                    title: "Assets.car 图集深度穿透（assetutil）",
                    subtitle: deep.assetCatalogTotalItems > 0
                        ? "共解析 \(deep.assetCatalogTotalItems) 项编译资源，以下展示占用体积 Top \(deep.assetCatalogTopItems.count)"
                        : "未在主包中检测到 Assets.car 或无可解析项",
                    icon: "photo.stack.fill"
                )

                if !deep.assetCatalogTopItems.isEmpty {
                    Divider()
                    VStack(spacing: 6) {
                        ForEach(deep.assetCatalogTopItems.prefix(15)) { item in
                            HStack(spacing: 10) {
                                Text(item.name)
                                    .font(AppFont.bodyMedium)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                StatusPill(text: "@\(item.scale)x · \(item.idiom)", tint: .secondary)
                                Spacer()
                                Text(item.formattedSize)
                                    .font(AppFont.monoSmall)
                                    .foregroundStyle(item.sizeBytes > 512 * 1024 ? .orange : .secondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                        }
                    }
                }
            }
        }
    }

    // MARK: - 3. SHA-256 Duplicate Asset Finder

    private var duplicateAssetsCard: some View {
        SurfaceCard(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                let wastedStr = ByteCountFormatter.string(fromByteCount: deep.totalDuplicateWastedBytes, countStyle: .file)
                SectionHeaderRow(
                    title: "SHA-256 重复冗余文件扫描",
                    subtitle: deep.duplicateAssets.isEmpty
                        ? "未发现字节完全一致的冗余资源文件（扫描阈值 ≥ 4 KB）"
                        : "命中 \(deep.duplicateAssets.count) 组重复副本，清理后预计可立省约 \(wastedStr)",
                    icon: "doc.on.doc.fill"
                ) {
                    StatusPill(
                        text: deep.duplicateAssets.isEmpty ? "零冗余" : "可瘦身 \(wastedStr)",
                        tint: deep.duplicateAssets.isEmpty ? .green : .orange
                    )
                }

                if !deep.duplicateAssets.isEmpty {
                    Divider()
                    VStack(spacing: 8) {
                        ForEach(deep.duplicateAssets.prefix(12)) { grp in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("\(grp.relativePaths.count) 份相同文件 · 单份 \(ByteCountFormatter.string(fromByteCount: grp.fileSizeBytes, countStyle: .file))")
                                        .font(AppFont.bodyMedium)
                                    Spacer()
                                    StatusPill(text: "浪费 \(grp.formattedWasted)", tint: .orange)
                                }
                                ForEach(grp.relativePaths, id: \.self) { path in
                                    Text("• \(path)")
                                        .font(AppFont.code(11))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                            .padding(10)
                            .background(Color.orange.opacity(0.06), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                        }
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private var compressionPercent: Int {
        guard result.uncompressedAppBytes > 0 else { return 0 }
        let ratio = 1.0 - (Double(result.ipaFileSizeBytes) / Double(result.uncompressedAppBytes))
        return max(0, min(99, Int(round(ratio * 100))))
    }

    private func legendDot(_ label: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).font(AppFont.captionRegular).foregroundStyle(.secondary)
        }
    }

    private func colorForCategory(_ category: String) -> Color {
        switch category {
        case "主程序二进制": return .blue
        case "Framework": return .purple
        case "图片资源包": return .orange
        case "App Extensions": return .teal
        case "资源 Bundle": return .green
        default: return .gray
        }
    }

    /// 递归二分矩形树图（Binary Partition Treemap）：稳定、零重叠、无需第三方图表库
    private func layoutTreemap(segments: [IPASizeSegment], in bounds: CGRect) -> [TreemapRect] {
        var output: [TreemapRect] = []
        partition(ArraySlice(segments), in: bounds, into: &output)
        return output
    }

    private func partition(_ slice: ArraySlice<IPASizeSegment>, in rect: CGRect, into output: inout [TreemapRect]) {
        guard !slice.isEmpty, rect.width > 1, rect.height > 1 else { return }
        if slice.count == 1, let only = slice.first {
            output.append(TreemapRect(id: only.id, segment: only, rect: rect, color: colorForCategory(only.category)))
            return
        }
        let total = slice.reduce(Int64(0)) { $0 + max(1, $1.bytes) }
        guard total > 0 else { return }

        var accum: Int64 = 0
        var splitIdx = slice.startIndex
        let half = total / 2
        for idx in slice.indices {
            accum += max(1, slice[idx].bytes)
            splitIdx = idx
            if accum >= half { break }
        }
        let nextIdx = slice.index(after: splitIdx)
        let leftSlice = slice[slice.startIndex..<min(nextIdx, slice.endIndex)]
        let rightSlice = nextIdx < slice.endIndex ? slice[nextIdx..<slice.endIndex] : ArraySlice()
        let leftWeight = CGFloat(leftSlice.reduce(Int64(0)) { $0 + max(1, $1.bytes) }) / CGFloat(total)

        if rect.width >= rect.height {
            let leftW = rect.width * leftWeight
            let r1 = CGRect(x: rect.minX, y: rect.minY, width: leftW, height: rect.height)
            let r2 = CGRect(x: rect.minX + leftW, y: rect.minY, width: rect.width - leftW, height: rect.height)
            partition(leftSlice, in: r1, into: &output)
            partition(rightSlice, in: r2, into: &output)
        } else {
            let topH = rect.height * leftWeight
            let r1 = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: topH)
            let r2 = CGRect(x: rect.minX, y: rect.minY + topH, width: rect.width, height: rect.height - topH)
            partition(leftSlice, in: r1, into: &output)
            partition(rightSlice, in: r2, into: &output)
        }
    }
}
