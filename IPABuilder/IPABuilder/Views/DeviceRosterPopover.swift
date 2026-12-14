import SwiftUI

/// 多真机规模化管理目录。
/// 5–10 台设备不再横向堆叠胶囊，而是按能力分组、搜索并保持当前设备上下文。
struct DeviceRosterPopover: View {
    @Bindable var store: AppStore
    let onSelect: (String) -> Void
    let onBatchInstall: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var searchText = ""

    private var hub: DeviceHubStore { store.deviceHub }
    private var onlineDevices: [ConnectedIOSDevice] { hub.availableDevices }
    private var installableDevices: [ConnectedIOSDevice] {
        filteredDevices.filter(\.supportsCoreDeviceCommands)
    }
    private var limitedDevices: [ConnectedIOSDevice] {
        filteredDevices.filter { !$0.supportsCoreDeviceCommands }
    }

    private var filteredDevices: [ConnectedIOSDevice] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return onlineDevices }
        return onlineDevices.filter { device in
            device.name.localizedCaseInsensitiveContains(query)
                || device.model.localizedCaseInsensitiveContains(query)
                || device.osVersion.localizedCaseInsensitiveContains(query)
                || device.udid.localizedCaseInsensitiveContains(query)
                || device.transportLabel.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            overviewMetrics

            AppGlassSearchField(
                placeholder: "搜索设备名、型号、iOS 或 UDID...",
                text: $searchText
            )

            Divider()

            if filteredDevices.isEmpty {
                emptySearchState
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if !installableDevices.isEmpty {
                            deviceSection(
                                title: "可直接安装与调试",
                                subtitle: "CoreDevice 已就绪",
                                devices: installableDevices
                            )
                        }

                        if !limitedDevices.isEmpty {
                            deviceSection(
                                title: "受限连接",
                                subtitle: "待信任或仅支持传统 USB",
                                devices: limitedDevices
                            )
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: .infinity)
            }

            Text("共 \(onlineDevices.count) 台在线设备 · 选择后在工作台聚焦该设备")
                .font(AppFont.captionRegular)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        HStack(spacing: 10) {
            StudioSectionBadge(
                icon: "rectangle.stack.fill",
                fallbackAccent: store.accentPalette.color
            )

            VStack(alignment: .leading, spacing: 2) {
                Text("设备目录")
                    .font(AppFont.pageTitle)
                Text("快速定位并切换当前真机")
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Button {
                onBatchInstall()
            } label: {
                Label("批量装机", systemImage: "square.stack.3d.down.forward.fill")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(hub.coreDeviceReadyDevices.isEmpty || hub.isBatchInstalling || store.isInstallingToDevice)
            .fixedSize()
        }
    }

    private var overviewMetrics: some View {
        HStack(spacing: 8) {
            metricPill(
                text: "在线 \(onlineDevices.count)",
                icon: "circle.fill",
                tint: .green
            )
            metricPill(
                text: "可直装 \(hub.coreDeviceReadyDevices.count)",
                icon: "checkmark.seal.fill",
                tint: .blue
            )
            if onlineDevices.count > hub.coreDeviceReadyDevices.count {
                metricPill(
                    text: "受限 \(onlineDevices.count - hub.coreDeviceReadyDevices.count)",
                    icon: "exclamationmark.triangle.fill",
                    tint: .orange
                )
            }
            Spacer(minLength: 0)
        }
    }

    private func metricPill(text: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
            Text(text)
                .font(AppFont.code(10.5, weight: .medium))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(tint.opacity(colorScheme == .dark ? 0.15 : 0.10), in: Capsule())
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func deviceSection(
        title: String,
        subtitle: String,
        devices: [ConnectedIOSDevice]
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Text(title)
                    .font(AppFont.bodySemibold)
                Text("\(devices.count)")
                    .font(AppFont.code(10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                Spacer()
                Text(subtitle)
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)

            VStack(spacing: 5) {
                ForEach(devices) { device in
                    deviceRow(device)
                }
            }
        }
    }

    private func deviceRow(_ device: ConnectedIOSDevice) -> some View {
        let isSelected = hub.selectedDeviceID == device.id
        let displayName = DeviceHubService.displayName(
            for: device,
            privacyMode: store.presentationPrivacyMode
        )
        let stateTint = connectionTint(device.effectiveConnectionState)

        return Button {
            onSelect(device.id)
        } label: {
            HStack(spacing: 10) {
                ZStack(alignment: .bottomTrailing) {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(stateTint.opacity(colorScheme == .dark ? 0.18 : 0.12))
                        .frame(width: 36, height: 36)
                    Image(systemName: device.resolvedHandheldFamily.symbolName)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(stateTint)
                        .frame(width: 36, height: 36)
                    Circle()
                        .fill(stateTint)
                        .frame(width: 8, height: 8)
                        .overlay(Circle().stroke(colorScheme == .dark ? Color.black : Color.white, lineWidth: 1.2))
                        .offset(x: 1.5, y: 1.5)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(displayName)
                            .font(AppFont.ui(12.5, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        if isSelected {
                            Text("当前")
                                .font(AppFont.code(10.5, weight: .semibold))
                                .foregroundStyle(store.accentPalette.readableForeground(for: colorScheme))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(
                                    store.accentPalette.color.opacity(colorScheme == .dark ? 0.20 : 0.12),
                                    in: Capsule()
                                )
                        }
                    }

                    HStack(spacing: 5) {
                        Text(deviceSubtitle(device))
                            .font(AppFont.code(10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text(device.effectiveConnectionState == .coreDeviceReady ? "可直装" : "受限")
                            .font(AppFont.code(10.5, weight: .medium))
                            .foregroundStyle(stateTint)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(store.accentPalette.readableForeground(for: colorScheme))
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                .fill(
                    isSelected
                        ? store.accentPalette.color.opacity(colorScheme == .dark ? 0.16 : 0.10)
                        : Color.primary.opacity(0.035)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                .strokeBorder(
                    isSelected
                        ? store.accentPalette.color.opacity(0.38)
                        : Color.primary.opacity(0.07),
                    lineWidth: isSelected ? 1.2 : AppStroke.hairline
                )
        )
        .hoverHighlight(
            cornerRadius: AppRadius.control,
            isSelected: isSelected,
            accent: store.accentPalette.color
        )
        .accessibilityLabel("\(displayName)，\(device.transportLabel)")
        .accessibilityValue(isSelected ? "当前设备" : "")
    }

    private func deviceSubtitle(_ device: ConnectedIOSDevice) -> String {
        var parts: [String] = []
        if !device.model.isEmpty { parts.append(device.model) }
        if !device.osVersion.isEmpty { parts.append("iOS \(device.osVersion)") }
        parts.append(device.transportLabel)
        return parts.joined(separator: " · ")
    }

    private func connectionTint(_ state: DeviceConnectionState) -> Color {
        switch state {
        case .coreDeviceReady: return .green
        case .usbLocked, .usbUnverified: return .yellow
        case .usbNeedsTrust: return .orange
        case .legacyUSBConnected: return .blue
        case .offline: return .secondary
        }
    }

    private var emptySearchState: some View {
        VStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(.tertiary)
            Text("未找到匹配设备")
                .font(AppFont.bodySemibold)
            Text("尝试设备名、型号、iOS 版本或 UDID 片段")
                .font(AppFont.captionRegular)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
