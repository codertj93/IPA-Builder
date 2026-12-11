import SwiftUI

/// 左侧边栏物理真机实时状态卡片（独立观测 `store.deviceHub`，插拔/切换设备零主导航重绘）
/// - 单台在线：醒目绿卡 + 型号/系统 + 一键复制完整 UDID + 点击直达「真机工作台」
/// - 多台在线（2+ 台）：独立列出每台已连接真机，高亮当前选中项，支持任意一台一键秒切并直达工作台，以及每台独立复制 UDID
/// - 刚刚断开：醒目橙色提示 + 手动刷新
/// - 未连接：克制灰态提示 + 手动刷新（依赖 IOKit 硬件热插拔自动唤醒，零后台轮询闪烁）
struct SidebarDeviceStatusCard: View {
    @Bindable var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    private var hub: DeviceHubStore { store.deviceHub }
    private var onlineDevices: [ConnectedIOSDevice] { hub.availableDevices }
    private var primaryOnline: ConnectedIOSDevice? {
        if let sel = hub.selectedDeviceID, let found = onlineDevices.first(where: { $0.id == sel }) {
            return found
        }
        return onlineDevices.first
    }

    var body: some View {
        Group {
            if onlineDevices.count > 1 {
                multiConnectedCard(devices: onlineDevices)
            } else if let dev = primaryOnline {
                singleConnectedCard(dev)
            } else if let lostName = hub.lastDisconnectedDeviceName {
                disconnectedCard(lastName: lostName)
            } else {
                idleUnconnectedCard
            }
        }
        .onHover { isHovering = $0 }
    }

    // MARK: - 1A. 单台真机在线

    private func singleConnectedCard(_ dev: ConnectedIOSDevice) -> some View {
        let isDark = colorScheme == .dark
        let displayName = DeviceHubService.displayName(for: dev, privacyMode: store.presentationPrivacyMode)
        let modeText = dev.transport == "wired" ? "USB" : (dev.transport == "localNetwork" ? "Wi-Fi" : "已连接")
        let subParts = [dev.osVersion.isEmpty ? nil : "iOS \(dev.osVersion)", modeText].compactMap { $0 }

        return HStack(spacing: 8) {
            Button {
                hub.selectDevice(dev.id)
                store.openDeviceHub()
            } label: {
                HStack(spacing: 8) {
                    ZStack(alignment: .bottomTrailing) {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.green.opacity(isDark ? 0.22 : 0.15))
                            .frame(width: 28, height: 28)
                        Image(systemName: dev.model.lowercased().contains("ipad") ? "ipad" : "iphone")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(isDark ? Color(red: 0.36, green: 0.92, blue: 0.62) : Color(red: 0.05, green: 0.56, blue: 0.32))
                            .frame(width: 28, height: 28)
                        Circle()
                            .fill(Color.green)
                            .frame(width: 7.5, height: 7.5)
                            .overlay(Circle().stroke(isDark ? Color.black : Color.white, lineWidth: 1.2))
                            .offset(x: 2, y: 2)
                    }

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(displayName)
                            .font(AppFont.ui(12, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(subParts.joined(separator: " · "))
                            .font(AppFont.code(10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("打开「真机工作台」(⌘⇧D) · UDID: \(dev.udid)")

            copyUDIDMiniButton(udid: dev.udid, isDark: isDark)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .fill(Color.green.opacity(isHovering ? (isDark ? 0.18 : 0.13) : (isDark ? 0.12 : 0.085)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder(Color.green.opacity(isDark ? 0.34 : 0.28), lineWidth: AppStroke.hairline)
        )
    }

    // MARK: - 1B. 多台真机同时在线（清晰列出每台设备，点击任意一台秒切工作台，每台支持独立复制 UDID）

    private func multiConnectedCard(devices: [ConnectedIOSDevice]) -> some View {
        let isDark = colorScheme == .dark
        let activeID = primaryOnline?.id

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.green)
                    .frame(width: 7, height: 7)
                Text("已连接 \(devices.count) 台真机")
                    .font(AppFont.ui(11.5, weight: .semibold))
                    .foregroundStyle(isDark ? Color(red: 0.36, green: 0.92, blue: 0.62) : Color(red: 0.05, green: 0.56, blue: 0.32))
                Spacer()
                Button {
                    store.openDeviceHub()
                } label: {
                    Text("全部管理")
                        .font(AppFont.ui(10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 2)

            VStack(spacing: 4) {
                ForEach(devices.prefix(3)) { dev in
                    let isSelected = (dev.id == activeID)
                    let displayName = DeviceHubService.displayName(for: dev, privacyMode: store.presentationPrivacyMode)
                    let modeText = dev.transport == "wired" ? "USB" : (dev.transport == "localNetwork" ? "Wi-Fi" : "在线")
                    let subText = dev.osVersion.isEmpty ? modeText : "iOS \(dev.osVersion) · \(modeText)"

                    HStack(spacing: 6) {
                        Button {
                            hub.selectDevice(dev.id)
                            store.openDeviceHub()
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: dev.model.lowercased().contains("ipad") ? "ipad" : "iphone")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(isSelected ? Color.green : Color.secondary)
                                    .frame(width: 15)
                                VStack(alignment: .leading, spacing: 0.5) {
                                    Text(displayName)
                                        .font(AppFont.ui(11.5, weight: isSelected ? .semibold : .medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Text(subText)
                                        .font(AppFont.code(9.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("切换至「\(displayName)」并打开真机工作台")

                        copyUDIDMiniButton(udid: dev.udid, isDark: isDark)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(isSelected ? Color.green.opacity(isDark ? 0.22 : 0.16) : Color.primary.opacity(isDark ? 0.05 : 0.035))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(isSelected ? Color.green.opacity(0.42) : Color.clear, lineWidth: AppStroke.hairline)
                    )
                }

                if devices.count > 3 {
                    Button {
                        store.openDeviceHub()
                    } label: {
                        Text("还有 \(devices.count - 3) 台已连接真机，点击查看全部 →")
                            .font(AppFont.code(9.5))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .fill(Color.green.opacity(isDark ? 0.10 : 0.07))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder(Color.green.opacity(isDark ? 0.30 : 0.24), lineWidth: AppStroke.hairline)
        )
    }

    // MARK: - 2. 刚刚断开连接状态（橙色显眼警示）

    private func disconnectedCard(lastName: String) -> some View {
        let isDark = colorScheme == .dark
        return HStack(spacing: 8) {
            Button {
                store.openDeviceHub()
            } label: {
                HStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.orange.opacity(isDark ? 0.22 : 0.15))
                            .frame(width: 28, height: 28)
                        Image(systemName: "iphone.slash")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.orange)
                    }
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text("真机已断开连接")
                            .font(AppFont.ui(12, weight: .semibold))
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                        Text("\(lastName) 已拔出或离线")
                            .font(AppFont.code(10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("打开真机工作台 (⌘⇧D)")

            refreshMiniButton(isDark: isDark)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .fill(Color.orange.opacity(isDark ? 0.14 : 0.095))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder(Color.orange.opacity(isDark ? 0.38 : 0.32), lineWidth: AppStroke.hairline)
        )
    }

    // MARK: - 3. 未连接物理真机状态（清晰可读、不藏匿）

    private var idleUnconnectedCard: some View {
        let isDark = colorScheme == .dark
        return HStack(spacing: 8) {
            Button {
                store.openDeviceHub()
            } label: {
                HStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(isDark ? 0.10 : 0.06))
                            .frame(width: 28, height: 28)
                        Image(systemName: "iphone.slash")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text("未连接物理真机")
                            .font(AppFont.ui(12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text("插上 USB 自动感应连接")
                            .font(AppFont.code(10))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("打开真机工作台 (⌘⇧D)")

            refreshMiniButton(isDark: isDark)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .fill(isDark ? Color.white.opacity(isHovering ? 0.075 : 0.045) : Color.black.opacity(isHovering ? 0.055 : 0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder(Color.primary.opacity(isDark ? 0.10 : 0.08), lineWidth: AppStroke.hairline)
        )
    }

    private func copyUDIDMiniButton(udid: String, isDark: Bool) -> some View {
        Button {
            ClipboardHelper.copy(udid)
            store.showToast("已复制完整设备 UDID：\(udid)")
        } label: {
            Image(systemName: "doc.on.doc")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(isDark ? Color.white.opacity(0.82) : Color.black.opacity(0.70))
                .frame(width: 22, height: 22)
                .background(Color.primary.opacity(isDark ? 0.10 : 0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("一键复制完整 UDID（\(udid)）")
    }

    private func refreshMiniButton(isDark: Bool) -> some View {
        Button {
            Task { await hub.refreshDevices(force: true, silent: false) }
        } label: {
            Group {
                if hub.isScanning {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(isDark ? Color.white.opacity(0.80) : Color.black.opacity(0.68))
                }
            }
            .frame(width: 24, height: 24)
            .background(Color.primary.opacity(isDark ? 0.10 : 0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(hub.isScanning)
        .help("手动检测物理 iPhone / iPad")
    }
}
