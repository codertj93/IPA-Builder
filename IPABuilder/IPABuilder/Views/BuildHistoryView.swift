import SwiftUI
import AppKit

struct BuildHistoryView: View {
    @Bindable var store: AppStore
    let project: IOSProjectRecord?

    @State private var searchText = ""
    @State private var inspectingLogRecord: BuildRecord?
    @State private var qrPreviewURL: String?

    private var records: [BuildRecord] {
        let base = project != nil ? store.historyForSelectedProject() : store.buildHistory
        if searchText.isEmpty { return base }
        return base.filter { rec in
            rec.projectName.localizedCaseInsensitiveContains(searchText) ||
            rec.ipaFileName.localizedCaseInsensitiveContains(searchText) ||
            rec.version.localizedCaseInsensitiveContains(searchText) ||
            rec.gitBranch.localizedCaseInsensitiveContains(searchText) ||
            rec.changelog.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // 软件沙盒 IPA 产物库顶部概览条
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("IPA 产物库与构建历史 (\(records.count))")
                        .font(AppFont.pageTitle)
                    let vaultSize = ByteCountFormatter.string(fromByteCount: store.toolchainInfo.managedVaultSizeBytes, countStyle: .file)
                    Text("软件沙盒目录统一归档 · 当前占用 \(vaultSize) · 支持随时访问与导出")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                TextField("搜索文件名、版本或分支...", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 210)

                Button {
                    store.openManagedVaultFolder()
                } label: {
                    Label("打开产物目录", systemImage: "folder")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if !records.isEmpty {
                    Button("清空记录", role: .destructive) {
                        store.clearHistoryForSelectedProject()
                    }
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            Divider()

            if records.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "archivebox")
                        .font(.system(size: 34))
                        .foregroundStyle(.tertiary)
                    Text("暂无归档的 IPA 产物")
                        .font(.system(size: 15, weight: .semibold))
                    Text("打包完成后，规范命名的 IPA 会自动归档至软件专属沙盒目录，支持随时导出、查看日志或扫码分发。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(records) { record in
                            historyRowCard(record: record)
                        }
                    }
                    .padding(18)
                }
            }
        }
        .sheet(item: $inspectingLogRecord) { rec in
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("构建日志 · \(rec.ipaFileName)")
                        .font(.system(size: 15, weight: .bold))
                    Spacer()
                    Button("复制日志") {
                        ClipboardHelper.copy(rec.logSnippet)
                        store.showToast("已复制日志片段")
                    }
                    Button("关闭") { inspectingLogRecord = nil }
                        .keyboardShortcut(.cancelAction)
                }
                Divider()
                ScrollView {
                    Text(rec.logSnippet.isEmpty ? "无日志内容" : rec.logSnippet)
                        .font(.system(size: 11.5, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(10)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            }
            .padding(20)
            .frame(width: 720, height: 500)
        }
        .sheet(isPresented: Binding(
            get: { qrPreviewURL != nil },
            set: { if !$0 { qrPreviewURL = nil } }
        )) {
            if let link = qrPreviewURL {
                VStack(spacing: 14) {
                    Text("扫码安装测试包")
                        .font(.system(size: 16, weight: .bold))
                    QRCodeImageView(content: link, size: 190)
                    Text(link)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    HStack {
                        Button("复制链接") {
                            ClipboardHelper.copy(link)
                            store.showToast("已复制下载链接")
                        }
                        Button("浏览器打开") {
                            if let u = URL(string: link) { NSWorkspace.shared.open(u) }
                        }
                        Button("关闭") { qrPreviewURL = nil }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .padding(24)
                .frame(width: 340)
            }
        }
    }

    private func historyRowCard(record: BuildRecord) -> some View {
        let statusTint: Color = {
            switch record.status {
            case .succeeded: return .green
            case .failed: return .red
            case .cancelled: return .orange
            default: return .secondary
            }
        }()
        let fileExists = record.ipaPath.map { FileManager.default.fileExists(atPath: $0) } ?? false

        return SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    StatusPill(text: record.status.title, tint: statusTint)
                    Text(record.ipaPath != nil ? record.ipaFileName : "\(record.projectName) v\(record.version)")
                        .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    StatusPill(text: "v\(record.version) (\(record.buildNumber))", tint: .secondary)
                    StatusPill(text: record.packagingType.shortTitle, tint: .accentColor)
                    if !record.gitBranch.isEmpty {
                        StatusPill(text: record.gitBranch, icon: "arrow.triangle.branch", tint: .teal)
                    }
                    Spacer(minLength: 8)
                    Text(record.finishedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }

                HStack(spacing: 16) {
                    Label("体积：\(record.formattedFileSize)", systemImage: "internaldrive")
                    Label("耗时：\(record.formattedDuration)", systemImage: "timer")
                    Label("配置：\(record.scheme) / \(record.configuration)", systemImage: "hammer")
                    Spacer()
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

                if !record.changelog.isEmpty {
                    Text(record.changelog)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 7))
                }

                if let err = record.errorSummary, !err.isEmpty {
                    Text(err)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.red)
                        .lineLimit(3)
                }

                if !record.distributionOutcomes.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(record.distributionOutcomes) { out in
                            HStack(spacing: 4) {
                                Image(systemName: out.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(out.succeeded ? .green : .red)
                                Text(out.profileName)
                                if let link = out.downloadURL, !link.isEmpty {
                                    Button("复制链接") {
                                        ClipboardHelper.copy(link)
                                        store.showToast("已复制分发链接")
                                    }
                                    .buttonStyle(.link)
                                    Button {
                                        qrPreviewURL = link
                                    } label: {
                                        Image(systemName: "qrcode")
                                    }
                                    .buttonStyle(.borderless)
                                    .help("查看二维码")
                                }
                            }
                            .font(.system(size: 11.5))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                }

                Divider()

                HStack(spacing: 8) {
                    if let ipa = record.ipaPath, fileExists {
                        Button {
                            store.exportIPA(at: ipa)
                        } label: {
                            Label("导出 IPA...", systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: ipa)])
                        } label: {
                            Label("Finder 访问", systemImage: "folder")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            store.inspectIPA(at: ipa)
                        } label: {
                            Label("体检 IPA", systemImage: "magnifyingglass.circle")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    Button {
                        Task { await store.resendBotNotifications(for: record) }
                    } label: {
                        Label("推送群通知", systemImage: "paperplane")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        inspectingLogRecord = record
                    } label: {
                        Label("查看日志", systemImage: "doc.plaintext")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Spacer()

                    Menu {
                        Button("仅移除历史记录") {
                            store.deleteHistoryRecord(id: record.id, deleteFile: false)
                        }
                        if fileExists {
                            Button("删除记录并清理 IPA 文件", role: .destructive) {
                                store.deleteHistoryRecord(id: record.id, deleteFile: true)
                            }
                        }
                    } label: {
                        Image(systemName: "trash")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }
        }
    }
}
