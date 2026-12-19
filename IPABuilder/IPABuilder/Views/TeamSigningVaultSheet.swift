import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// v1.2.0 团队加密签名资产包导出 / 导入弹窗 (.ipabuilder-vault · AES-256-GCM)
struct TeamSigningVaultSheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var mode: Int = 0 // 0 = 导出加密包, 1 = 导入并安装
    @State private var selectedProfileIDs: Set<String> = []
    @State private var extraP12Paths: [String] = []
    @State private var passphrase: String = ""
    @State private var confirmPassphrase: String = ""
    @State private var vaultNote: String = ""

    @State private var importVaultPath: String = ""
    @State private var importPassphrase: String = ""
    @State private var feedback: (succeeded: Bool, text: String)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("团队加密签名资产包（.ipabuilder-vault）")
                        .font(AppFont.sectionTitle)
                    Text("采用 AES-256-GCM 与 100,000 次加盐密钥派生，帮助团队成员快速同步描述文件与签名环境")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .controlSize(.small)
            }

            Picker("", selection: $mode) {
                Text("导出加密签名包").tag(0)
                Text("导入并安装").tag(1)
            }
            .labelsHidden()
            .pickerStyle(.segmented)

            Divider()

            if mode == 0 {
                exportSection
            } else {
                importSection
            }

            if let fb = feedback {
                HStack(spacing: 8) {
                    Image(systemName: fb.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(fb.succeeded ? .green : .red)
                    Text(fb.text)
                        .font(AppFont.secondary)
                        .foregroundStyle(fb.succeeded ? .green : .red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background((fb.succeeded ? Color.green : Color.red).opacity(0.09), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
            }
        }
        .padding(20)
        .frame(width: 560)
        .environment(\.colorScheme, store.resolvedColorScheme)
        .preferredColorScheme(store.resolvedColorScheme)
        .onAppear {
            if selectedProfileIDs.isEmpty {
                selectedProfileIDs = Set(store.localProvisioningProfiles.filter { !$0.isExpired }.map(\.uuid))
            }
        }
    }

    private var exportSection: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("选择要打包的有效描述文件（已选 \(selectedProfileIDs.count) 个）")
                    .font(AppFont.bodyMedium)
                Spacer()
                Button("全选有效") {
                    selectedProfileIDs = Set(store.localProvisioningProfiles.filter { !$0.isExpired }.map(\.uuid))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            ScrollView {
                VStack(spacing: 5) {
                    ForEach(store.localProvisioningProfiles.filter { !$0.isExpired }) { prof in
                        let checked = selectedProfileIDs.contains(prof.uuid)
                        Toggle(isOn: Binding(
                            get: { checked },
                            set: { on in
                                if on { selectedProfileIDs.insert(prof.uuid) }
                                else { selectedProfileIDs.remove(prof.uuid) }
                            }
                        )) {
                            HStack {
                                Text(prof.name).font(AppFont.caption).lineLimit(1)
                                Spacer()
                                Text(prof.profileType.rawValue).font(AppFont.code(10)).foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.checkbox)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                    }
                }
            }
            .frame(height: 115)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))

            HStack {
                Text("附加 .p12 证书（可选，已添加 \(extraP12Paths.count) 个）")
                    .font(AppFont.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("添加 .p12 文件...") {
                    chooseP12Files()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            HStack(spacing: 10) {
                SecureField("设置加密口令（至少 6 位）", text: $passphrase)
                    .textFieldStyle(.roundedBorder)
                SecureField("再次确认口令", text: $confirmPassphrase)
                    .textFieldStyle(.roundedBorder)
            }

            TextField("可选备注（如：2026 Q4 iOS 团队 AdHoc 描述文件包）", text: $vaultNote)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button {
                    performExport()
                } label: {
                    Label("加密导出 .ipabuilder-vault...", systemImage: "lock.doc.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(passphrase.count < 6 || passphrase != confirmPassphrase || (selectedProfileIDs.isEmpty && extraP12Paths.isEmpty))
            }
        }
    }

    private var importSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                TextField("选择 .ipabuilder-vault 团队签名包文件...", text: $importVaultPath)
                    .textFieldStyle(.roundedBorder)
                    .font(AppFont.monoSmall)
                Button("选择文件") {
                    chooseVaultFile()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            SecureField("输入团队共享的解密口令", text: $importPassphrase)
                .textFieldStyle(.roundedBorder)

            Text("解密后将自动把所有 .mobileprovision 描述文件安装到本机 Xcode 目录并立即刷新；若包含 .p12 证书，将在桌面生成临时子目录供您双击导入钥匙串。")
                .font(AppFont.captionRegular)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button {
                    performImport()
                } label: {
                    Label("解密并一键安装描述文件", systemImage: "lock.open.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(importVaultPath.isEmpty || importPassphrase.isEmpty)
            }
        }
    }

    private func performExport() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Team-Signing-Assets.ipabuilder-vault"
        guard panel.runModal() == .OK, let dest = panel.url else { return }

        let profilePaths = store.localProvisioningProfiles
            .filter { selectedProfileIDs.contains($0.uuid) }
            .map(\.filePath)
        do {
            let count = try TeamSigningVaultService.exportVault(
                profilePaths: profilePaths,
                p12Paths: extraP12Paths,
                passphrase: passphrase,
                note: vaultNote,
                destinationURL: dest
            )
            feedback = (true, "已加密导出 \(count) 项签名资产至 \(dest.lastPathComponent)")
            store.showToast("已导出团队加密签名包（\(count) 项）")
        } catch {
            feedback = (false, error.localizedDescription)
        }
    }

    private func performImport() {
        let url = URL(fileURLWithPath: importVaultPath)
        let p12Out = FileManager.default.temporaryDirectory
            .appendingPathComponent("IPABuilder-Imported-P12-\(Int(Date().timeIntervalSince1970))")
        do {
            let res = try TeamSigningVaultService.installVault(
                at: url,
                passphrase: importPassphrase,
                p12ExportDir: p12Out
            )
            feedback = (true, "成功安装 \(res.profilesInstalled) 个描述文件至本机 Xcode\(res.p12Extracted > 0 ? "，并提取 \(res.p12Extracted) 个 .p12 证书" : "")")
            store.showToast("团队签名包导入完成（\(res.profilesInstalled) 个描述文件已就绪）")
            if res.p12Extracted > 0 {
                NSWorkspace.shared.open(p12Out)
            }
            Task { await store.refreshSigningAssets() }
        } catch {
            feedback = (false, error.localizedDescription)
        }
    }

    private func chooseP12Files() {
        let panel = NSOpenPanel()
        panel.title = "选择要打包的 .p12 证书文件"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            for u in panel.urls where !extraP12Paths.contains(u.path) {
                extraP12Paths.append(u.path)
            }
        }
    }

    private func chooseVaultFile() {
        let panel = NSOpenPanel()
        panel.title = "选择 .ipabuilder-vault 加密签名包"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if panel.runModal() == .OK, let url = panel.url {
            importVaultPath = url.path
        }
    }
}
