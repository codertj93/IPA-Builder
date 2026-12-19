import SwiftUI

/// 真机 UDID 一键授权与描述文件安全更新面板
struct DeviceUDIDAuthorizeSheet: View {
    @Bindable var store: AppStore
    let device: ConnectedIOSDevice
    let projectID: UUID
    let projectName: String
    let bundleID: String
    let localIPAPath: String?
    @Environment(\.dismiss) private var dismiss

    @State private var isLoadingCandidates = true
    @State private var candidates: [ASCProfileCandidate] = []
    @State private var selectedCandidateID: String? = nil
    @State private var strategy: ASCProfileUpdateStrategy = .createNewSafe
    @State private var isAuthorizing = false
    @State private var statusMessage: String? = nil
    @State private var isError = false
    @State private var succeededProfilePath: String? = nil

    private var credentials: ASCCredentials? {
        store.activeASCCredentials(for: projectID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                QuietGlyphBadge(icon: "checkmark.seal.fill", tint: .blue, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text("一键授权此真机至工程白名单")
                        .font(AppFont.sectionTitle)
                    Text("\(device.name) · \(projectName) (\(bundleID))")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
            }

            HStack(spacing: 8) {
                Text("目标 UDID")
                    .font(AppFont.caption)
                    .foregroundStyle(.secondary)
                Text(device.udid)
                    .font(AppFont.monoSmall)
                    .textSelection(.enabled)
                Spacer(minLength: 4)
                Button("复制") {
                    ClipboardHelper.copy(device.udid)
                    store.showToast("已复制设备 UDID")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(10)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))

            AppDivider()

            if credentials == nil {
                VStack(alignment: .leading, spacing: 10) {
                    Label("尚未配置 App Store Connect API Key（.p8）", systemImage: "key.slash")
                        .font(AppFont.bodySemibold)
                        .foregroundStyle(.orange)
                    Text("一键注册真机 UDID 并拉取新描述文件需要 Apple 官方 App Store Connect API Key。前往「分发与通知 → TestFlight」配置 Key ID、Issuer ID 与 .p8 密钥即可永久复用。")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("前往配置 TestFlight API Key") {
                            dismiss()
                            store.navigate(to: .distribute)
                        }
                        .buttonStyle(.borderedProminent)
                        Button("仅复制 UDID 手动登记") {
                            ClipboardHelper.copy(device.udid)
                            store.showToast("已复制 UDID")
                            dismiss()
                        }
                        .buttonStyle(.bordered)
                    }
                }
            } else if isLoadingCandidates {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在从 Apple Developer 匹配「\(bundleID)」的可授权描述文件...")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 110)
            } else if candidates.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(statusMessage ?? "未在云端找到匹配此 Bundle ID 的 Development / Ad-Hoc 描述文件。")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                    Button("重新拉取") {
                        Task { await loadCandidates() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, minHeight: 90, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("1. 选择要加入此设备的描述文件模板")
                        .font(AppFont.bodySemibold)
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(candidates) { cand in
                                let selected = selectedCandidateID == cand.id
                                Button {
                                    selectedCandidateID = cand.id
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(selected ? Color.accentColor : .secondary)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(cand.name)
                                                .font(AppFont.bodyMedium)
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text("\(cand.profileType == "IOS_APP_ADHOC" ? "Ad-Hoc" : "Development") · 已授权 \(cand.deviceIDs.count) 台设备 · \(cand.certificateIDs.count) 张证书")
                                                .font(AppFont.micro)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer(minLength: 4)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(
                                        selected ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.03),
                                        in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                            .strokeBorder(selected ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.07), lineWidth: AppStroke.hairline)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 150)

                    Text("2. 安全更新策略（防止误删团队正在使用的原件）")
                        .font(AppFont.bodySemibold)
                        .padding(.top, 4)

                    ForEach(ASCProfileUpdateStrategy.allCases) { option in
                        let isSel = strategy == option
                        Button {
                            strategy = option
                        } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: isSel ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(isSel ? Color.accentColor : .secondary)
                                    .padding(.top, 1)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(option.title)
                                        .font(AppFont.bodyMedium)
                                        .foregroundStyle(.primary)
                                    Text(option.detail)
                                        .font(AppFont.micro)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(9)
                            .background(
                                isSel ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.025),
                                in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if let msg = statusMessage {
                HStack(spacing: 7) {
                    Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(isError ? .orange : .green)
                    Text(msg)
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background((isError ? Color.orange : Color.green).opacity(0.08), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
            }

            AppDivider()

            HStack {
                if succeededProfilePath != nil, let ipaPath = localIPAPath {
                    Button {
                        dismiss()
                        store.openResignWorkbench(forIPAPath: ipaPath)
                    } label: {
                        Label("立即重签并直装", systemImage: "signature")
                    }
                    .buttonStyle(.borderedProminent)
                }
                Spacer()
                Button("关闭") { dismiss() }
                    .buttonStyle(.bordered)
                if credentials != nil, !candidates.isEmpty, succeededProfilePath == nil {
                    Button {
                        Task { await runAuthorize() }
                    } label: {
                        if isAuthorizing {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.mini)
                                Text("正在授权并同步...")
                            }
                        } else {
                            Label("一键注册 UDID 并同步描述文件", systemImage: "checkmark.seal")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isAuthorizing || selectedCandidateID == nil)
                }
            }
        }
        .padding(18)
        .frame(width: 540)
        .task {
            await loadCandidates()
        }
    }

    private func loadCandidates() async {
        guard let creds = credentials else {
            isLoadingCandidates = false
            return
        }
        isLoadingCandidates = true
        let res = await AppStoreConnectAPIService.fetchProfilesForBundleID(
            bundleID: bundleID,
            credentials: creds
        )
        isLoadingCandidates = false
        candidates = res.candidates
        selectedCandidateID = res.candidates.first(where: { $0.profileType == "IOS_APP_ADHOC" })?.id ?? res.candidates.first?.id
        if !res.succeeded || res.candidates.isEmpty {
            statusMessage = res.message
            isError = !res.succeeded
        }
    }

    private func runAuthorize() async {
        guard let creds = credentials,
              let cand = candidates.first(where: { $0.id == selectedCandidateID }) else { return }
        isAuthorizing = true
        statusMessage = nil
        let res = await store.authorizeRealDeviceAndSyncProfile(
            device: device,
            projectID: projectID,
            candidate: cand,
            strategy: strategy,
            credentials: creds
        )
        isAuthorizing = false
        statusMessage = res.message
        isError = !res.succeeded
        succeededProfilePath = res.installedProfilePath
    }
}
