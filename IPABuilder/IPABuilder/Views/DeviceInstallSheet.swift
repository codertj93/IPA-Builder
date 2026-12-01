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

            if target.isAppStoreBuild {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("该 IPA 为 App Store / TestFlight 签名包，iOS 系统禁止直接侧载安装，请使用 Development 或 Ad-Hoc 包进行真机直装。")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
            }

            Divider()

            if store.isScanningDevices && store.connectedDevices.isEmpty {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在通过 xcrun devicectl 扫描已连接的 iPhone / iPad...")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 150)
            } else if store.connectedDevices.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "iphone.slash")
                        .font(.system(size: 32))
                        .foregroundStyle(.tertiary)
                    Text("未检测到已配对的 iOS 真机")
                        .font(AppFont.bodySemibold)
                    Text("请通过 USB 连接 iPhone / iPad，解锁屏幕并在手机上点击「信任此电脑」，然后点击右上角「刷新设备」。")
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
                            HStack(spacing: 12) {
                                Image(systemName: device.model.lowercased().contains("ipad") ? "ipad" : "iphone")
                                    .font(.system(size: 22))
                                    .foregroundStyle(device.isAvailableNow ? Color.accentColor : Color.secondary)
                                    .frame(width: 30)

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(device.name)
                                            .font(AppFont.bodySemibold)
                                        StatusPill(
                                            text: device.isAvailableNow ? "已连接" : "离线/待唤醒",
                                            tint: device.isAvailableNow ? .green : .secondary
                                        )
                                    }
                                    if !device.displaySubtitle.isEmpty {
                                        Text(device.displaySubtitle)
                                            .font(AppFont.captionRegular)
                                            .foregroundStyle(.secondary)
                                    }
                                    Text("UDID: \(device.udid)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                }

                                Spacer()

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
                                        Text("立即安装")
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(store.isInstallingToDevice || target.isAppStoreBuild)
                            }
                            .padding(11)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                }
                .frame(maxHeight: 240)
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
                .background((lastResultSucceeded ? Color.green : Color.red).opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
            }

            Divider()

            HStack {
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.bordered)
            }
        }
        .padding(22)
        .frame(width: 520)
        .task {
            await store.refreshConnectedDevices()
        }
    }
}
