import SwiftUI
import AppKit

/// 发现新版本更新弹窗（展示 GitHub Releases 更新说明并提供直链下载）
struct UpdateAvailableSheet: View {
    let release: AppReleaseInfo
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text("发现新版本：\(release.title)")
                        .font(AppFont.pageTitle)
                    Text("当前版本 v\(UpdateCheckService.currentAppVersion()) → 最新版本 v\(release.version)")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Divider()

            ScrollView {
                Text(release.releaseNotes.isEmpty ? "请前往 GitHub Releases 页面查看本版本完整更新内容与校验和。" : release.releaseNotes)
                    .font(AppFont.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 260)
            .padding(12)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: AppStroke.hairline)
            )

            HStack {
                Button("查看 GitHub Release") {
                    if let url = URL(string: release.htmlURL) {
                        NSWorkspace.shared.open(url)
                    }
                    dismiss()
                }
                .buttonStyle(.bordered)

                Spacer()

                Button("稍后") { dismiss() }
                    .keyboardShortcut(.cancelAction)

                if let dmgStr = release.dmgDownloadURL, let dmgURL = URL(string: dmgStr) {
                    Button {
                        NSWorkspace.shared.open(dmgURL)
                        dismiss()
                    } label: {
                        Label("下载 .dmg 安装包", systemImage: "arrow.down.to.line")
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        .frame(width: 520)
    }
}
