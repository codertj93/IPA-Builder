import SwiftUI

struct DeviceInstallTarget: Identifiable, Hashable {
    var id: String { ipaPath }
    var ipaPath: String
    var displayName: String
    var isAppStoreBuild: Bool
}

/// 已连接 iPhone / iPad 一键安装弹窗（基于 Xcode 原生 xcrun devicectl）
struct DeviceInstallSheet: View {
    @Bindable var store: AppStore
    let target: DeviceInstallTarget
    @Environment(\.dismiss) private var dismiss

    @State private var installingDeviceID: String?
    @State private var lastResultMessage: String?
    @State private var lastResultSucceeded: Bool = false
    @State private var installPolicy: IPAInstallPolicy? = nil
    @State private var isReadingPolicy: Bool = false

    private var effectiveIsAppStore: Bool {
        (installPolicy?.isAppStoreBuild ?? false) || target.isAppStoreBuild
    }

    private var eligibleDevices: [ConnectedIOSDevice] {
        store.connectedDevices.filter { dev in
            DeviceInstallService.evaluateEligibility(
                device: dev,
                policy: installPolicy,
                fallbackIsAppStore: target.isAppStoreBuild
            ).canInstall
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("安装 IPA 到已连接真机")
                        .font(AppFont.pageTitle)
                    Text(target.displayName)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button {
                    Task { await store.refreshConnectedDevices() }
                } label: {
                    if store.isScanningDevices {
                        ProgressView().controlSize(.mini)
                    } else {
                        Label("刷新设备", systemImage: "arrow.clockwise")
                            .font(AppFont.caption)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.isScanningDevices)
            }

            if effectiveIsAppStore {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("该 IPA 为 App Store / TestFlight 签名包，iOS 系统禁止直接侧载安装，请使用 Development 或 Ad-Hoc 包进行真机直装。")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.22), lineWidth: AppStroke.hairline)
                )
            } else if let policy = installPolicy, policy.isProfileExpired {
                HStack(spacing: 8) {
                    Image(systemName: "xmark.octagon.fill")
                        .foregroundStyle(.red)
                    Text("该 IPA 内嵌描述文件已过期，安装到真机也无法正常启动，请更新描述文件后重新打包。")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                        .strokeBorder(Color.red.opacity(0.22), lineWidth: AppStroke.hairline)
                )
            } else if let policy = installPolicy {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.green)
                    let scopeLabel = policy.isEnterpriseAllDevices
                        ? "企业全设备签名"
                        : "描述文件白名单含 \(policy.provisionedUDIDs.count) 台设备"
                    let osLabel = policy.minimumOSVersion.isEmpty ? "" : " · 需 iOS \(policy.minimumOSVersion)+"
                    Text("已校验安装包准入条件：\(scopeLabel)\(osLabel)（仅列出物理真机，自动排除模拟器）")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.07), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                        .strokeBorder(Color.green.opacity(0.20), lineWidth: AppStroke.hairline)
                )
            }

            Divider()

            if (store.isScanningDevices || isReadingPolicy) && store.connectedDevices.isEmpty {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在扫描已连接的物理 iPhone / iPad 并校验安装准入条件...")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 150)
            } else if store.connectedDevices.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "iphone.slash")
                        .font(.system(size: 32))
                        .foregroundStyle(.tertiary)
                    Text("未检测到已配对的物理 iOS 真机")
                        .font(AppFont.bodySemibold)
                    Text("真机打包的 IPA 无法在 Xcode 模拟器上运行，列表已自动过滤模拟器。请通过 USB 连接物理 iPhone / iPad，解锁并信任此电脑后点击「刷新设备」。")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
                .padding(.horizontal, 16)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(store.connectedDevices) { device in
                            let eligibility = DeviceInstallService.evaluateEligibility(
                                device: device,
                                policy: installPolicy,
                                fallbackIsAppStore: target.isAppStoreBuild
                            )
                            let pillTint: Color = eligibility.canInstall ? .green : (device.isAvailableNow ? .orange : .secondary)

                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 12) {
                                    Image(systemName: device.resolvedHandheldFamily.symbolName)
                                        .font(.system(size: 22))
                                        .foregroundStyle(eligibility.canInstall ? Color.accentColor : Color.secondary)
                                        .frame(width: 30)

                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(DeviceHubService.displayName(for: device, privacyMode: store.presentationPrivacyMode))
                                                .font(AppFont.bodySemibold)
                                            if isReadingPolicy {
                                                StatusPill(text: "校验准入中...", tint: .secondary)
                                            } else if let batchState = store.deviceHub.batchInstallStatuses[device.id], store.deviceHub.isBatchInstalling {
                                                StatusPill(text: batchState, tint: .accentColor)
                                            } else {
                                                StatusPill(text: eligibility.badgeText, tint: pillTint)
                                            }
                                        }
                                        if !device.displaySubtitle.isEmpty {
                                            Text(device.displaySubtitle)
                                                .font(AppFont.captionRegular)
                                                .foregroundStyle(.secondary)
                                        }
                                        HStack(spacing: 6) {
                                            Text("UDID: \(DeviceHubService.displayUDID(for: device, privacyMode: store.presentationPrivacyMode))")
                                                .font(.system(size: 11, design: .monospaced))
                                                .foregroundStyle(.tertiary)
                                                .textSelection(.enabled)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                            Button {
                                                ClipboardHelper.copy(device.udid)
                                                store.showToast("已复制完整设备 UDID")
                                            } label: {
                                                Image(systemName: "doc.on.doc")
                                                    .font(.system(size: 10))
                                            }
                                            .buttonStyle(.plain)
                                            .foregroundStyle(.secondary)
                                            .help("复制完整设备 UDID")
                                        }
                                    }

                                    Spacer()

                                    if eligibility.allowCopyUDID {
                                        HStack(spacing: 6) {
                                            if store.activeASCCredentials != nil {
                                                Button {
                                                    Task {
                                                        let res = await store.registerDeviceUDIDToASC(device: device)
                                                        lastResultSucceeded = res.0
                                                        lastResultMessage = res.1
                                                    }
                                                } label: {
                                                    Label("登记到 Apple", systemImage: "icloud.and.arrow.up")
                                                        .font(AppFont.caption)
                                                }
                                                .buttonStyle(.borderedProminent)
                                                .controlSize(.small)
                                            }
                                            Button {
                                                ClipboardHelper.copy(device.udid)
                                                store.showToast("已复制设备 UDID，可前往开发者后台添加到描述文件")
                                            } label: {
                                                Label("复制 UDID", systemImage: "doc.on.doc")
                                                    .font(AppFont.caption)
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                        }
                                    } else {
                                        Button {
                                            installingDeviceID = device.id
                                            lastResultMessage = nil
                                            Task {
                                                let res = await store.installIPA(target.ipaPath, to: device)
                                                lastResultSucceeded = res.0
                                                lastResultMessage = res.1
                                                installingDeviceID = nil
                                            }
                                        } label: {
                                            if installingDeviceID == device.id {
                                                HStack(spacing: 5) {
                                                    ProgressView().controlSize(.mini)
                                                    Text("安装中...")
                                                }
                                            } else {
                                                Text(eligibility.canInstall ? "立即安装" : "不可安装")
                                            }
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                        .disabled(!eligibility.canInstall || isReadingPolicy || store.isInstallingToDevice || store.deviceHub.isBatchInstalling)
                                    }
                                }

                                if let reason = eligibility.blockingReason {
                                    Text(reason)
                                        .font(AppFont.captionRegular)
                                        .foregroundStyle(device.isAvailableNow ? .orange : .secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .padding(.leading, 42)
                                }
                            }
                            .padding(11)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: AppStroke.hairline)
                            )
                            .opacity(eligibility.canInstall ? 1.0 : 0.78)
                        }
                    }
                }
                .frame(maxHeight: 260)
            }

            if let msg = lastResultMessage {
                HStack(spacing: 8) {
                    Image(systemName: lastResultSucceeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(lastResultSucceeded ? .green : .red)
                    Text(msg)
                        .font(AppFont.secondary)
                        .foregroundStyle(lastResultSucceeded ? .green : .red)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background((lastResultSucceeded ? Color.green : Color.red).opacity(0.09), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                        .strokeBorder((lastResultSucceeded ? Color.green : Color.red).opacity(0.22), lineWidth: AppStroke.hairline)
                )
            }

            Divider()

            HStack {
                if eligibleDevices.count >= 2 {
                    Button {
                        lastResultMessage = nil
                        let targets = eligibleDevices
                        Task {
                            let outcomes = await store.batchInstallIPA(target.ipaPath, to: targets)
                            guard !outcomes.isEmpty else {
                                lastResultSucceeded = false
                                lastResultMessage = "未开始安装，请确认设备和当前任务状态"
                                return
                            }
                            let ok = outcomes.filter(\.succeeded).count
                            lastResultSucceeded = ok == outcomes.count
                            lastResultMessage = "并发安装完成：\(ok)/\(outcomes.count) 台设备安装成功"
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if store.deviceHub.isBatchInstalling {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "square.stack.3d.up.fill")
                            }
                            Text("一键并发装机（全部 \(eligibleDevices.count) 台可用真机）")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(isReadingPolicy || store.isInstallingToDevice || store.deviceHub.isBatchInstalling)
                }
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.bordered)
            }
        }
        .padding(22)
        .frame(width: 550)
        .environment(\.colorScheme, store.resolvedColorScheme)
        .preferredColorScheme(store.resolvedColorScheme)
        .task {
            isReadingPolicy = true
            async let devicesTask: Void = store.refreshConnectedDevices()
            async let policyTask = DeviceInstallService.readInstallPolicy(forIPAAt: target.ipaPath)
            _ = await devicesTask
            installPolicy = await policyTask
            isReadingPolicy = false
        }
    }
}
