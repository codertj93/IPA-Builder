import SwiftUI
import AppKit

/// v1.2.0 本地命令行 CLI (`ipabuilder`) 与 URL Scheme 集成卡片（挂载于「环境与设置」）
struct CLIIntegrationSettingsCard: View {
    @Bindable var store: AppStore
    @State private var cliInstallStatus: String? = nil

    var body: some View {
        SurfaceCard(padding: 18) {
            VStack(alignment: .leading, spacing: 11) {
                SectionHeaderRow(
                    title: "本地命令行工具 (ipabuilder) 与 URL Scheme",
                    subtitle: "支持在终端、Raycast、Alfred 或脚本中通过 ipabuilder:// 一键触发打包、IPA 体检、重签或打开真机工作台",
                    icon: "terminal.fill"
                ) {
                    Button {
                        installCLI()
                    } label: {
                        Label("安装 ipabuilder 命令", systemImage: "arrow.down.to.line")
                            .font(AppFont.caption)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    Text("示例指令：")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                    Text("ipabuilder build --project MyApp   ·   ipabuilder inspect ./MyApp.ipa   ·   ipabuilder devices")
                        .font(AppFont.monoSmall)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                }

                if let status = cliInstallStatus {
                    Text(status)
                        .font(AppFont.caption)
                        .foregroundStyle(.green)
                }
            }
        }
    }

    private func installCLI() {
        let localBin = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin")
        do {
            let installed = try CLIBridgeService.installCLIWrapper(at: localBin)
            cliInstallStatus = "✅ 已安装至 \(installed.path)（如终端未识别，请将 ~/.local/bin 加入 PATH）"
            store.showToast("已安装 CLI 命令至 ~/.local/bin/ipabuilder")
        } catch {
            store.showToast("安装 CLI 失败：\(error.localizedDescription)", isError: true)
        }
    }
}
