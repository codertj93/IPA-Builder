import SwiftUI

/// 沙盒产物库智能清理弹窗：实时预览将清理的记录数与释放磁盘空间，确认后再安全删除旧 IPA / dSYM
struct VaultPruneSheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var selectedPolicy: VaultPrunePolicy = .keepLatestPerProject(1)
    @State private var alsoDeleteFiles: Bool = true

    private let policies: [VaultPrunePolicy] = [
        .keepLatestPerProject(1),
        .keepLatestPerProject(3),
        .keepLatestPerProject(5),
        .failedAndCancelledOnly,
        .orphanedSandboxFilesOnly
    ]

    var body: some View {
        let preview = store.previewVaultPrune(policy: selectedPolicy)
        let reclaimStr = FormatHelper.bytes(preview.reclaimableBytes)
        let targetCount = selectedPolicy == .orphanedSandboxFilesOnly
            ? preview.orphanFilesToRemove.count
            : preview.recordsToRemove.count
        let canPrune = targetCount > 0

        VStack(alignment: .leading, spacing: 15) {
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
                    let pPreview = store.previewVaultPrune(policy: policy)
                    let pCount = policy == .orphanedSandboxFilesOnly
                        ? pPreview.orphanFilesToRemove.count
                        : pPreview.recordsToRemove.count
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
                                let sizeNote = pPreview.reclaimableBytes > 0 ? " · \(FormatHelper.bytes(pPreview.reclaimableBytes))" : ""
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

            if selectedPolicy != .orphanedSandboxFilesOnly {
                Toggle("同时删除沙盒目录中的 .ipa 与 .dSYM.zip 文件", isOn: $alsoDeleteFiles)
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
                    Text("预计移除 \(targetCount) 条历史记录" + (alsoDeleteFiles && preview.reclaimableBytes > 0 ? "，释放约 \(reclaimStr) 磁盘空间。" : "（保留沙盒文件）。"))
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
                        store.pruneVault(policy: selectedPolicy, deleteFiles: selectedPolicy == .orphanedSandboxFilesOnly ? true : alsoDeleteFiles)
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
        .onAppear {
            // 智能默认选中首个「确实有可清理内容」的策略，避免一打开就落在 0 项死胡同
            if let actionable = policies.first(where: { policy in
                let p = store.previewVaultPrune(policy: policy)
                return policy == .orphanedSandboxFilesOnly ? !p.orphanFilesToRemove.isEmpty : !p.recordsToRemove.isEmpty
            }) {
                selectedPolicy = actionable
            }
        }
    }
}
