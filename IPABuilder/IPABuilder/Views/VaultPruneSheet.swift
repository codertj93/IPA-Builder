import SwiftUI

/// 沙盒产物库智能清理弹窗：实时预览将清理的记录数与释放磁盘空间，确认后再安全删除旧 IPA / dSYM
struct VaultPruneSheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var selectedPolicy: VaultPrunePolicy = .keepLatestPerProject(1)
    @State private var didLoadPolicies = false
    @State private var previews: [VaultPrunePolicy: VaultPrunePreview] = [:]
    @State private var alsoDeleteFiles: Bool = true

    private let policies: [VaultPrunePolicy] = [
        .keepLatestPerProject(1),
        .keepLatestPerProject(3),
        .keepLatestPerProject(5),
        .failedAndCancelledOnly,
        .orphanedSandboxFilesOnly
    ]

    var body: some View {
        Group {
            if let preview = previews[selectedPolicy] {
                content(preview)
            } else {
                ProgressView("正在核对产物…").frame(width: 500, height: 480)
            }
        }
        .task(id: store.buildHistory) {
            previews = [:]
            let result = await store.vaultPreviews(for: policies)
            guard !Task.isCancelled else { return }
            // 打包完成可能更新历史，不能在用户确认删除前自动切换清理范围。
            if !didLoadPolicies {
                selectedPolicy = policies.first { (result[$0]?.count ?? 0) > 0 } ?? selectedPolicy
                didLoadPolicies = true
            }
            previews = result
        }
    }

    private func content(_ preview: VaultPrunePreview) -> some View {
        let reclaimStr = FormatHelper.bytes(preview.reclaimableBytes)
        let targetCount = selectedPolicy == .orphanedSandboxFilesOnly
            ? preview.orphanFilesToRemove.count
            : preview.recordsToRemove.count
        let canPrune = targetCount > 0

        return VStack(alignment: .leading, spacing: 15) {
            VStack(alignment: .leading, spacing: 3) {
                Text("智能清理沙盒产物库")
                    .font(AppFont.pageTitle)
                Text("按策略自动清理过期 IPA、dSYM 符号表及未关联记录的孤立文件，释放本机磁盘空间。")
                    .font(AppFont.secondary)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("选择清理策略")
                    .font(AppFont.bodySemibold)

                ForEach(policies, id: \.self) { policy in
                    let isSelected = selectedPolicy == policy
                    let pPreview = previews[policy]
                    let pCount = pPreview?.count ?? 0
                    let bytes = pPreview?.reclaimableBytes ?? 0
                    Button {
                        selectedPolicy = policy
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                            Text(policy.title)
                                .font(AppFont.bodyMedium)
                            Spacer()
                            if pCount > 0 {
                                let sizeNote = bytes > 0 ? " · \(FormatHelper.bytes(bytes))" : ""
                                let unit = policy == .orphanedSandboxFilesOnly ? "个文件" : "条"
                                Text("可清理 \(pCount) \(unit)\(sizeNote)")
                                    .font(AppFont.caption)
                                    .foregroundStyle(.orange)
                            } else {
                                Text("0 项")
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                                .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04))
                        )
                        .interactiveGlassBorder(isSelected: isSelected, cornerRadius: AppRadius.control)
                    }
                    .buttonStyle(.plain)
                }
            }

            if selectedPolicy != .orphanedSandboxFilesOnly && !preview.fileSizes.isEmpty {
                Toggle("同时删除未被保留记录引用的 IPA 与 dSYM 压缩包", isOn: $alsoDeleteFiles)
                    .toggleStyle(.checkbox)
                    .font(AppFont.body)
            }

            HStack(spacing: 10) {
                Image(systemName: canPrune ? "internaldrive.fill" : "checkmark.circle.fill")
                    .foregroundStyle(canPrune ? .orange : .green)
                if !canPrune {
                    Text("当前策略下暂无符合条件的旧产物，可切换上方其他清理策略。")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                } else if selectedPolicy == .orphanedSandboxFilesOnly {
                    Text("将彻底删除 \(targetCount) 个未关联历史记录的孤立沙盒文件，释放约 \(reclaimStr) 磁盘空间。")
                        .font(AppFont.bodyMedium)
                } else {
                    Text("预计移除 \(targetCount) 条历史记录" + (alsoDeleteFiles && !preview.fileSizes.isEmpty ? "，释放约 \(reclaimStr) 磁盘空间。" : "，不删除文件。"))
                        .font(AppFont.bodyMedium)
                }
                Spacer()
            }
            .padding(11)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: AppStroke.hairline)
            )

            Divider()

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if canPrune {
                    Button(role: .destructive) {
                        store.pruneVault(policy: selectedPolicy, deleteFiles: selectedPolicy == .orphanedSandboxFilesOnly ? true : alsoDeleteFiles, confirmed: preview)
                        dismiss()
                    } label: {
                        let suffix = ((selectedPolicy == .orphanedSandboxFilesOnly || alsoDeleteFiles) && preview.reclaimableBytes > 0)
                            ? "（释放 \(reclaimStr)）"
                            : ""
                        Label("确认清理\(suffix)", systemImage: "trash")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                } else {
                    Button {} label: {
                        Label("暂无可清理项", systemImage: "checkmark.circle")
                    }
                    .buttonStyle(.bordered)
                    .disabled(true)
                }
            }
        }
        .padding(22)
        .frame(width: 500)
        .environment(\.colorScheme, store.resolvedColorScheme)
        .preferredColorScheme(store.resolvedColorScheme)
    }
}
