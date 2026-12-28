import SwiftUI

/// 多段式打包阶段耗时瀑布条（在工作台与历史记录中共用）
struct BuildStageTimelineBar: View {
    let timings: [BuildStageTiming]
    var compact: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    private var totalSeconds: Double {
        max(0.1, timings.reduce(0) { $0 + max(0.05, $1.durationSeconds) })
    }

    var body: some View {
        if !timings.isEmpty {
            VStack(alignment: .leading, spacing: compact ? 5 : 7) {
                GeometryReader { geo in
                    let usableWidth = max(1, geo.size.width - CGFloat(max(0, timings.count - 1)) * 2.5)
                    let rawWeights = timings.map { max(0.06, $0.durationSeconds / totalSeconds) }
                    let weightSum = max(0.01, rawWeights.reduce(0, +))
                    HStack(spacing: 2.5) {
                        ForEach(Array(timings.enumerated()), id: \.element.id) { idx, item in
                            let segWidth = max(4, usableWidth * CGFloat(rawWeights[idx] / weightSum))
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(color(for: item))
                                .frame(width: segWidth)
                                .help("\(item.stage.title)：\(item.formattedDuration)")
                        }
                    }
                }
                .frame(height: compact ? 5 : 6.5)
                .clipShape(Capsule(style: .continuous))

                FlowLayout(spacing: compact ? 8 : 10) {
                    ForEach(timings) { item in
                        HStack(spacing: 4) {
                            Circle()
                                .fill(color(for: item))
                                .frame(width: 6, height: 6)
                            Text(item.stage.title)
                                .font(AppFont.ui(compact ? 10.5 : 11, weight: .medium))
                                .foregroundStyle(.secondary)
                            Text(item.formattedDuration)
                                .font(AppFont.code(compact ? 10.5 : 11, weight: .semibold))
                                .foregroundStyle(item.succeeded ? Color.primary : Color.red)
                                .monospacedDigit()
                        }
                    }
                }
            }
            .padding(.horizontal, compact ? 9 : 11)
            .padding(.vertical, compact ? 7 : 9)
            .background(
                colorScheme == .light ? Color.white.opacity(0.62) : Color.primary.opacity(0.04),
                in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                    .strokeBorder(
                        colorScheme == .light
                            ? Color(red: 0.08, green: 0.15, blue: 0.30).opacity(0.10)
                            : Color.primary.opacity(0.07),
                        lineWidth: AppStroke.hairline
                    )
            )
        }
    }

    private func color(for item: BuildStageTiming) -> Color {
        if !item.succeeded { return .red }
        switch item.stage {
        case .prepare: return .cyan
        case .archive: return .blue
        case .exportIPA: return .purple
        case .distribute: return .orange
        case .notify: return .green
        }
    }
}

/// 结构化编译/发布失败诊断与一键修复面板
struct BuildDiagnosticsPanel: View {
    let diagnostics: [BuildDiagnosticItem]
    let fallbackErrorText: String
    let project: IOSProjectRecord
    @Bindable var store: AppStore
    @State private var confirmScriptPermission = false
    let quickActionTitle: (ReadinessQuickAction) -> String

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "stethoscope")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.red)
                Text(diagnostics.count > 1 ? "检测到 \(diagnostics.count) 项关键报错诊断" : (diagnostics.first?.title ?? "关键报错诊断"))
                    .font(AppFont.bodySemibold)
                    .foregroundStyle(.red)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Button {
                    copyDiagnosticReport()
                } label: {
                    Label("复制诊断", systemImage: "doc.on.doc")
                        .font(AppFont.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if diagnostics.isEmpty {
                Text(fallbackErrorText)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(diagnostics) { item in
                        diagnosticRow(item)
                    }
                }
            }
        }
        .padding(12)
        .background(
            Color.red.opacity(colorScheme == .light ? 0.08 : 0.10),
            in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder(Color.red.opacity(0.24), lineWidth: AppStroke.hairline)
        )
        .confirmationDialog("仅本次关闭脚本沙盒？", isPresented: $confirmScriptPermission, titleVisibility: .visible) {
            Button("仅本次关闭并重试") { store.retryWithDisabledScriptSandboxing(for: project.id) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("构建脚本将能够访问声明范围之外的文件。请确认工程及脚本来源可信。")
        }
    }

    @ViewBuilder
    private func diagnosticRow(_ item: BuildDiagnosticItem) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 6) {
                StatusPill(text: item.category.title, icon: item.category.iconName, tint: .red)
                    .fixedSize(horizontal: true, vertical: false)
                if let loc = item.sourceLocationLabel {
                    Text(loc)
                        .font(AppFont.code(11, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else if diagnostics.count > 1 {
                    Text(item.title)
                        .font(AppFont.bodyMedium)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
            }

            Text(item.suggestion)
                .font(AppFont.secondary)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            if !item.rawDetail.isEmpty {
                Text(item.rawDetail)
                    .font(AppFont.monoSmall)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }

            if hasActions(item) {
                FlowLayout(spacing: 7) {
                    if let path = item.sourceFilePath, !path.isEmpty {
                        Button {
                            store.openSourceFileInXcode(path: path, line: item.sourceLine)
                        } label: {
                            Label(
                                item.sourceLine.map { "在 Xcode 中定位第 \($0) 行" } ?? "打开源文件",
                                systemImage: "arrow.up.forward.app"
                            )
                            .font(AppFont.caption)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }

                    if item.suggestIncrementBuildRetry {
                        Button {
                            store.incrementBuildAndRetry(for: project.id)
                        } label: {
                            Label("递增 Build 并重试", systemImage: "plus.circle.fill")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(store.isBuilding)
                    }

                    if let action = item.quickAction {
                        Button {
                            store.performQuickAction(action, for: project.id)
                        } label: {
                            Label(quickActionTitle(action), systemImage: "wrench.and.screwdriver.fill")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(store.repairingProjectIDs.contains(project.id))
                    }

                    if item.suggestOpenSigningAssets {
                        Button {
                            store.navigate(to: .signingAssets)
                        } label: {
                            Label("证书管家", systemImage: "checkmark.seal")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if item.suggestDisableUserScriptSandboxingRetry {
                        Button {
                            confirmScriptPermission = true
                        } label: {
                            Label("临时关闭脚本沙盒并重试", systemImage: "shield.slash.fill")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(store.isBuilding)
                    }

                    if item.suggestIsolatedSPMRetry {
                        Button {
                            store.retryWithIsolatedSPMCache(for: project.id)
                        } label: {
                            Label("隔离 SPM 缓存并重试", systemImage: "shippingbox.and.arrow.backward.fill")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(store.isBuilding)
                    }

                    if item.suggestUnlockKeychain {
                        Button {
                            store.openKeychainAccessApp()
                        } label: {
                            Label("打开钥匙串访问", systemImage: "key.fill")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }

                    if item.suggestCleanIsolatedCacheRetry {
                        Button {
                            store.retryAfterCleaningProjectIsolatedCache(for: project.id)
                        } label: {
                            Label("清理隔离缓存并重试", systemImage: "internaldrive.fill")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(store.isBuilding)
                    }

                    if item.suggestCopyXcodeSelectFix {
                        Button {
                            store.copyXcodeSelectFixCommand()
                        } label: {
                            Label("复制 xcode-select 修复命令", systemImage: "terminal.fill")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }

                    if item.suggestCleanRetry {
                        Button {
                            store.cleanAndRetryBuild(for: project.id)
                        } label: {
                            Label("Clean 并重试", systemImage: "arrow.clockwise")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(store.isBuilding)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            colorScheme == .light ? Color.white.opacity(0.68) : Color.primary.opacity(0.04),
            in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                .strokeBorder(Color.red.opacity(0.14), lineWidth: AppStroke.hairline)
        )
    }

    private func hasActions(_ item: BuildDiagnosticItem) -> Bool {
        (item.sourceFilePath?.isEmpty == false)
            || item.suggestIncrementBuildRetry
            || item.suggestDisableUserScriptSandboxingRetry
            || item.suggestIsolatedSPMRetry
            || item.suggestCleanIsolatedCacheRetry
            || item.suggestCopyXcodeSelectFix
            || item.suggestUnlockKeychain
            || item.quickAction != nil
            || item.suggestOpenSigningAssets
            || item.suggestCleanRetry
    }

    private func copyDiagnosticReport() {
        let diagLines = diagnostics.enumerated().map { idx, item in
            let loc = item.sourceLocationLabel.map { " [\($0)]" } ?? ""
            return "\(idx + 1). [\(item.category.title)] \(item.title)\(loc)\n   建议：\(item.suggestion)\(item.rawDetail.isEmpty ? "" : "\n   详情：\(item.rawDetail)")"
        }.joined(separator: "\n")

        let report = """
        [IPA Builder 构建错误诊断]
        工程：\(project.displayTitle) (\(project.selectedScheme) / \(project.selectedConfiguration))
        打包类型：\(project.selectedPackagingType.title)
        \(diagLines.isEmpty ? "报错详情：\n\(fallbackErrorText)" : diagLines)
        """
        ClipboardHelper.copy(report)
        store.showToast("已复制结构化诊断报告")
    }
}
