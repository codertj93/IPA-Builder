import SwiftUI

/// 沙盒产物库智能清理弹窗：实时预览将清理的记录数与释放磁盘空间，确认后再安全删除旧 IPA / dSYM
struct VaultPruneSheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var selectedPolicy: VaultPrunePolicy = .keepLatestPerProject(5)
    @State private var alsoDeleteFiles: Bool = true

    private let policies: [VaultPrunePolicy] = [
        .keepLatestPerProject(5),
        .keepLatestPerProject(10),
        .failedAndCancelledOnly
    ]

    var body: some View {
        let preview = store.previewVaultPrune(policy: selectedPolicy)
        let reclaimStr = ByteCountFormatter.string(fromByteCount: preview.reclaimableBytes, countStyle: .file)

        VStack(alignment: .leading, spacing: 15) {
            VStack(alignment: .leading, spacing: 3) {
                Text("智能清理沙盒产物库")
                    .font(AppFont.pageTitle)
                Text("按策略自动清理过期 IPA 与 dSYM 符号表，释放本机磁盘空间。")
                    .font(AppFont.secondary)
                    .foregroundStyle(.secondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("选择清理策略")
                    .font(AppFont.bodySemibold)

                ForEach(policies, id: \.self) { policy in
                    let isSelected = selectedPolicy == policy
                    Button {
                        selectedPolicy = policy
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                            Text(policy.title)
                                .font(AppFont.bodyMedium)
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            Toggle("同时删除沙盒目录中的 .ipa 与 .dSYM.zip 文件", isOn: $alsoDeleteFiles)
                .toggleStyle(.checkbox)
                .font(AppFont.body)

            HStack(spacing: 10) {
                Image(systemName: preview.recordsToRemove.isEmpty ? "checkmark.circle.fill" : "internaldrive.fill")
                    .foregroundStyle(preview.recordsToRemove.isEmpty ? .green : .orange)
                if preview.recordsToRemove.isEmpty {
                    Text("当前策略下暂无需要清理的旧产物，存储库很整洁。")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                } else {
                    Text("预计移除 \(preview.recordsToRemove.count) 条历史记录" + (alsoDeleteFiles && preview.reclaimableBytes > 0 ? "，释放约 \(reclaimStr) 磁盘空间。" : "。"))
                        .font(AppFont.bodyMedium)
                }
                Spacer()
            }
            .padding(11)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))

            Divider()

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(role: .destructive) {
                    store.pruneVault(policy: selectedPolicy, deleteFiles: alsoDeleteFiles)
                    dismiss()
                } label: {
                    Label("确认清理", systemImage: "trash")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(preview.recordsToRemove.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 460)
    }
}
