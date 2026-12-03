import SwiftUI
import Charts

/// 原生 Apple Charts 驱动的「IPA 体积与构建耗时趋势看板」：
/// 零第三方图表依赖，直接洞察近 12 次成功构建的包体膨胀拐点与编译效率波动。
struct BuildTrendChartsCard: View {
    let records: [BuildRecord]
    var accent: Color = .accentColor
    var secondaryAccent: Color = .teal

    private struct BuildSample: Identifiable {
        let id: UUID
        let index: Int
        let label: String
        let sizeMB: Double
        let durationSeconds: Double
        let version: String
    }

    /// 第一性原理校验：只有同属单一工程的成功构建记录才有包体增减与耗时趋势可比性，杜绝跨工程混算产生假膨胀曲线
    private var isSingleProjectComparable: Bool {
        let succeeded = records.filter { $0.status == .succeeded && (($0.ipaSizeBytes ?? 0) > 0 || $0.durationSeconds > 0) }
        return Set(succeeded.map(\.projectID)).count == 1
    }

    private var scopedProjectTitle: String {
        records.first(where: { $0.status == .succeeded })?.projectName ?? ""
    }

    private var samples: [BuildSample] {
        guard isSingleProjectComparable else { return [] }
        let succeeded = records
            .filter { $0.status == .succeeded && (($0.ipaSizeBytes ?? 0) > 0 || $0.durationSeconds > 0) }
            .prefix(12)
            .reversed()
        return Array(succeeded.enumerated()).map { offset, rec in
            let mb = Double(rec.ipaSizeBytes ?? 0) / (1024.0 * 1024.0)
            let shortVer: String
            if rec.version.isEmpty {
                shortVer = "#\(offset + 1)"
            } else if !rec.buildNumber.isEmpty {
                shortVer = "v\(rec.version)(\(rec.buildNumber))"
            } else {
                shortVer = "v\(rec.version) #\(offset + 1)"
            }
            return BuildSample(
                id: rec.id,
                index: offset + 1,
                label: shortVer,
                sizeMB: max(0, mb),
                durationSeconds: max(0, rec.durationSeconds),
                version: rec.version
            )
        }
    }

    private var sizeDeltaText: (text: String, tint: Color)? {
        let valid = samples.filter { $0.sizeMB > 0 }
        guard valid.count >= 2,
              let latest = valid.last,
              let prev = valid.dropLast().last else { return nil }
        let delta = latest.sizeMB - prev.sizeMB
        if abs(delta) < 0.05 { return ("包体持平", .secondary) }
        return delta > 0
            ? (String(format: "+%.1f MB", delta), .orange)
            : (String(format: "%.1f MB", delta), .green)
    }

    private var averageDurationText: String {
        let valid = samples.map(\.durationSeconds).filter { $0 > 0 }
        guard !valid.isEmpty else { return "--" }
        let avg = Int(valid.reduce(0, +) / Double(valid.count))
        let mins = avg / 60
        let secs = avg % 60
        return mins > 0 ? "均耗 \(mins)m \(secs)s" : "均耗 \(secs)s"
    }

    var body: some View {
        let data = samples
        if data.count >= 2 {
            SurfaceCard(padding: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: "chart.xyaxis.line")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(accent)
                        Text(scopedProjectTitle.isEmpty ? "近期构建效率与 IPA 包体趋势" : "「\(scopedProjectTitle)」构建效率与包体趋势")
                            .font(AppFont.sectionTitle)
                        StatusPill(text: "近 \(data.count) 次成功", tint: accent)
                        Spacer()
                        if let delta = sizeDeltaText {
                            StatusPill(text: "较上次 \(delta.text)", tint: delta.tint)
                        }
                        StatusPill(text: averageDurationText, icon: "timer", tint: .secondary)
                    }

                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: 16),
                            GridItem(.flexible(), spacing: 16)
                        ],
                        spacing: 12
                    ) {
                        // 左图：IPA 体积趋势（MB）
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("IPA 包体体积 (MB)")
                                    .font(AppFont.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if let latest = data.last, latest.sizeMB > 0 {
                                    Text(String(format: "最新 %.1f MB", latest.sizeMB))
                                        .font(AppFont.code(11.5, weight: .semibold))
                                        .foregroundStyle(accent)
                                }
                            }
                            Chart(data) { item in
                                AreaMark(
                                    x: .value("版本", item.label),
                                    y: .value("体积", item.sizeMB)
                                )
                                .interpolationMethod(.catmullRom)
                                .foregroundStyle(
                                    LinearGradient(
                                        colors: [accent.opacity(0.28), accent.opacity(0.02)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )

                                LineMark(
                                    x: .value("版本", item.label),
                                    y: .value("体积", item.sizeMB)
                                )
                                .interpolationMethod(.catmullRom)
                                .lineStyle(StrokeStyle(lineWidth: 2.2))
                                .foregroundStyle(accent)

                                PointMark(
                                    x: .value("版本", item.label),
                                    y: .value("体积", item.sizeMB)
                                )
                                .symbolSize(26)
                                .foregroundStyle(accent)
                            }
                            .chartXAxis {
                                AxisMarks {
                                    AxisValueLabel()
                                        .font(.system(size: 10))
                                }
                            }
                            .chartYAxis {
                                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) {
                                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                                    AxisValueLabel()
                                        .font(.system(size: 10))
                                }
                            }
                            .frame(height: 108)
                        }
                        .padding(11)
                        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                        // 右图：构建耗时趋势（秒）
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("单次构建耗时 (秒)")
                                    .font(AppFont.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if let latest = data.last {
                                    Text("最新 \(Int(latest.durationSeconds))s")
                                        .font(AppFont.code(11.5, weight: .semibold))
                                        .foregroundStyle(secondaryAccent)
                                }
                            }
                            Chart(data) { item in
                                BarMark(
                                    x: .value("版本", item.label),
                                    y: .value("耗时", item.durationSeconds),
                                    width: .ratio(0.38)
                                )
                                .cornerRadius(5)
                                .foregroundStyle(
                                    LinearGradient(
                                        colors: [secondaryAccent, accent.opacity(0.78)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                            }
                            .chartXAxis {
                                AxisMarks {
                                    AxisValueLabel()
                                        .font(.system(size: 10))
                                }
                            }
                            .chartYAxis {
                                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) {
                                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                                    AxisValueLabel()
                                        .font(.system(size: 10))
                                }
                            }
                            .frame(height: 108)
                        }
                        .padding(11)
                        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }
        }
    }
}
