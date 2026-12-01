import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct IPAInspectorView: View {
    @Bindable var store: AppStore

    @State private var udidSearchText = ""
    @State private var isDropTargeted = false
    @State private var installTarget: DeviceInstallTarget? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if store.isInspectingIPA {
                    SurfaceCard(padding: 44) {
                        VStack(spacing: 14) {
                            ProgressView().controlSize(.large)
                            Text("正在深度解包并体检 IPA 安装包...")
                                .font(AppFont.sectionTitle)
                            Text("正在解析签名证书、内嵌描述文件、测试设备 UDID 与包体积分布")
                                .font(AppFont.secondary)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else if let result = store.ipaInspection {
                    inspectionHeaderCard(result: result)

                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: 18, alignment: .top),
                            GridItem(.flexible(), spacing: 18, alignment: .top)
                        ],
                        spacing: 18
                    ) {
                        signingAndProfileCard(result: result)
                        sizeBreakdownCard(result: result)
                    }

                    // 测试设备 UDID 检索器（仅当内嵌描述文件含设备白名单时展示）
                    if !result.provisionedUDIDs.isEmpty {
                        udidVerifierCard(result: result)
                    }

                    // 权限与能力（有就展示，没有就不展示）
                    if !result.entitlements.isEmpty || !result.privacyPermissions.isEmpty || !result.urlSchemes.isEmpty {
                        capabilitiesCard(result: result)
                    }
                } else {
                    emptyDropCard
                }
            }
            .padding(22)
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedIPA(providers)
        }
        .sheet(item: $installTarget) { target in
            DeviceInstallSheet(store: store, target: target)
        }
    }

    // MARK: - Empty Drop Zone

    private var emptyDropCard: some View {
        SurfaceCard(padding: 42) {
            VStack(spacing: 16) {
                Image(systemName: "magnifyingglass.circle.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(Color.accentColor)

                Text("IPA 静态体检仪")
                    .font(AppFont.heroTitle)

                Text("拖入任意 .ipa 文件，秒级透视签名证书、描述文件有效期、测试设备 UDID 白名单、CPU 架构与包体积分布")
                    .font(AppFont.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 520)

                HStack(spacing: 12) {
                    Button {
                        store.presentOpenIPAPanel()
                    } label: {
                        Label("选择本地 IPA 文件", systemImage: "doc.badge.plus")
                            .font(.system(size: 14, weight: .semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    if let latestIPA = store.buildHistory.first(where: { rec in
                        guard let path = rec.ipaPath else { return false }
                        return FileManager.default.fileExists(atPath: path)
                    }),
                       let path = latestIPA.ipaPath {
                        Button {
                            store.inspectIPA(at: path)
                        } label: {
                            Label("体检最近产物：\(latestIPA.ipaFileName)", systemImage: "clock.arrow.circlepath")
                                .font(AppFont.bodyMedium)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }
                }

                if let err = store.ipaInspectionError {
                    Text(err)
                        .font(AppFont.secondary)
                        .foregroundStyle(.red)
                        .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isDropTargeted ? Color.accentColor : Color.primary.opacity(0.14),
                        style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1.2, dash: [8, 5])
                    )
            )
        }
    }

    // MARK: - Header Summary

    private func inspectionHeaderCard(result: IPAInspectionResult) -> some View {
        SurfaceCard(padding: 20) {
            HStack(alignment: .center, spacing: 18) {
                Group {
                    if let data = result.extractedIconData, let nsImg = NSImage(data: data) {
                        Image(nsImage: nsImg)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFill()
                    } else {
                        ProjectAppIconView(iconPath: nil, fallbackTitle: result.appName, size: 68)
                    }
                }
                .frame(width: 68, height: 68)
                .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                )

                VStack(alignment: .leading, spacing: 7) {
                    Text(result.appName)
                        .font(AppFont.heroTitle)
                        .lineLimit(1)

                    FlowLayout(spacing: 7) {
                        if !result.version.isEmpty {
                            StatusPill(text: "v\(result.version) (\(result.buildNumber))", icon: "tag.fill", tint: .accentColor)
                        }
                        StatusPill(text: "IPA \(result.formattedIPASize)", icon: "internaldrive", tint: .indigo)
                        StatusPill(text: "解包 \(result.formattedUncompressedSize)", icon: "archivebox", tint: .secondary)
                        if !result.minimumOSVersion.isEmpty {
                            StatusPill(text: "iOS \(result.minimumOSVersion)+", icon: "iphone", tint: .teal)
                        }
                        if !result.architectures.isEmpty {
                            StatusPill(text: result.architectures.joined(separator: " / "), icon: "cpu", tint: .purple)
                        }
                    }

                    if !result.bundleIdentifier.isEmpty {
                        Button {
                            ClipboardHelper.copy(result.bundleIdentifier)
                            store.showToast("已复制 Bundle ID：\(result.bundleIdentifier)")
                        } label: {
                            Label(result.bundleIdentifier, systemImage: "doc.on.doc")
                                .font(AppFont.mono)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 8) {
                    Button {
                        installTarget = DeviceInstallTarget(
                            ipaPath: result.ipaPath,
                            displayName: result.fileName,
                            isAppStoreBuild: result.profileType == .appStore
                        )
                    } label: {
                        Label("安装到已连接真机", systemImage: "iphone.and.arrow.forward")
                            .font(AppFont.bodyMedium)
                    }
                    .buttonStyle(.borderedProminent)

                    HStack(spacing: 8) {
                        Button {
                            store.presentOpenIPAPanel()
                        } label: {
                            Label("更换 IPA", systemImage: "arrow.triangle.2.circlepath")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: result.ipaPath)])
                        } label: {
                            Label("Finder", systemImage: "folder")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    // MARK: - Signing & Embedded Profile Card

    private func signingAndProfileCard(result: IPAInspectionResult) -> some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 13) {
                SectionHeaderRow(
                    title: "签名证书与内嵌描述文件",
                    subtitle: "直接解析自 IPA 内的 codesign 与 embedded.mobileprovision",
                    icon: "checkmark.seal.fill"
                ) {
                    if let type = result.profileType {
                        StatusPill(text: type.rawValue, tint: .accentColor)
                    }
                }

                Divider()

                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 9) {
                    if let auth = result.signingAuthority, !auth.isEmpty {
                        GridRow {
                            Text("签名证书").foregroundStyle(.secondary).frame(width: 90, alignment: .leading)
                            Text(auth).font(AppFont.bodyMedium).textSelection(.enabled)
                        }
                    }
                    if let name = result.profileName, !name.isEmpty {
                        GridRow {
                            Text("描述文件").foregroundStyle(.secondary)
                            Text(name).font(AppFont.bodyMedium)
                        }
                    }
                    if let teamName = result.teamName, !teamName.isEmpty {
                        GridRow {
                            Text("开发团队").foregroundStyle(.secondary)
                            Text("\(teamName) (\(result.teamID ?? ""))").font(AppFont.body)
                        }
                    }
                    if let exp = result.profileExpirationDate {
                        GridRow {
                            Text("过期时间").foregroundStyle(.secondary)
                            HStack(spacing: 6) {
                                Text(exp.formatted(date: .abbreviated, time: .shortened))
                                if let days = result.daysUntilExpiration {
                                    StatusPill(
                                        text: result.isProfileExpired ? "已过期" : "剩 \(days) 天",
                                        tint: result.isProfileExpired ? .red : (days <= 14 ? .orange : .green)
                                    )
                                }
                            }
                        }
                    }
                    if let uuid = result.profileUUID, !uuid.isEmpty {
                        GridRow {
                            Text("Profile UUID").foregroundStyle(.secondary)
                            Text(uuid).font(AppFont.monoSmall).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }
                .font(AppFont.body)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    // MARK: - Bundle Size Breakdown Card

    private func sizeBreakdownCard(result: IPAInspectionResult) -> some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 13) {
                SectionHeaderRow(
                    title: "包体积 Top 分布分析",
                    subtitle: "精准定位最占空间的二进制、Frameworks 与资源包",
                    icon: "chart.bar.xaxis"
                )

                Divider()

                VStack(spacing: 9) {
                    ForEach(result.topSizeSegments) { seg in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(seg.name)
                                    .font(AppFont.bodyMedium)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(seg.category)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Color.primary.opacity(0.06), in: Capsule())
                                Spacer()
                                Text("\(seg.formattedSize) (\(Int(round(seg.ratio * 100)))%)")
                                    .font(AppFont.monoSmall)
                                    .foregroundStyle(.secondary)
                            }

                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(Color.primary.opacity(0.07))
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(Color.accentColor.opacity(0.85))
                                        .frame(width: max(4, geo.size.width * min(1.0, seg.ratio)))
                                }
                            }
                            .frame(height: 6)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    // MARK: - UDID Device Whitelist Verifier

    private func udidVerifierCard(result: IPAInspectionResult) -> some View {
        let query = udidSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = query.isEmpty
            ? result.provisionedUDIDs
            : result.provisionedUDIDs.filter { $0.localizedCaseInsensitiveContains(query) }
        let exactMatched = !query.isEmpty && result.provisionedUDIDs.contains { $0.caseInsensitiveCompare(query) == .orderedSame }

        return SurfaceCard {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeaderRow(
                    title: "注册测试设备 UDID 核验（共 \(result.provisionedUDIDs.count) 台）",
                    subtitle: "粘贴测试同学的设备 UDID，一秒确认该安装包能否直接安装",
                    icon: "iphone.gen3.radiowaves.left.and.right"
                ) {
                    TextField("输入或粘贴 UDID 检索...", text: $udidSearchText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 260)
                }

                if !query.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: (exactMatched || !filtered.isEmpty) ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle((exactMatched || !filtered.isEmpty) ? .green : .red)
                        Text(exactMatched
                             ? "完全匹配！该设备 UDID 已包含在此 IPA 的描述文件白名单中，可直接安装。"
                             : (!filtered.isEmpty
                                ? "找到 \(filtered.count) 条匹配的设备 UDID。"
                                : "未在当前描述文件中找到「\(query)」，该设备无法直接安装此包。"))
                            .font(AppFont.bodyMedium)
                            .foregroundStyle((exactMatched || !filtered.isEmpty) ? .green : .red)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(((exactMatched || !filtered.isEmpty) ? Color.green : Color.red).opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
                }

                Divider()

                FlowChipWrap(items: Array(filtered.prefix(24))) { udid in
                    Button {
                        ClipboardHelper.copy(udid)
                        store.showToast("已复制 UDID：\(udid)")
                    } label: {
                        Text(udid)
                            .font(AppFont.monoSmall)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                }

                if filtered.count > 24 {
                    Text("以及其余 \(filtered.count - 24) 台设备，可通过上方搜索框精准检索。")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Capabilities & Permissions

    private func capabilitiesCard(result: IPAInspectionResult) -> some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeaderRow(
                    title: "内嵌权限与能力声明",
                    subtitle: "按 IPA 包内实际解析结果展示",
                    icon: "lock.shield.fill"
                )
                Divider()

                if !result.entitlements.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Entitlements")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                        FlowChipWrap(items: result.entitlements) { cap in
                            StatusPill(text: cap, icon: "checkmark.seal", tint: .green)
                        }
                    }
                }
                if !result.privacyPermissions.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("隐私权限 (\(result.privacyPermissions.count))")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                        FlowChipWrap(items: result.privacyPermissions) { perm in
                            StatusPill(text: perm, icon: "hand.raised.fill", tint: .blue)
                        }
                    }
                }
                if !result.urlSchemes.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("URL Schemes")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                        FlowChipWrap(items: result.urlSchemes) { scheme in
                            StatusPill(text: "\(scheme)://", tint: .indigo)
                        }
                    }
                }
            }
        }
    }

    private func handleDroppedIPA(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else if let u = item as? URL {
                url = u
            } else {
                url = nil
            }
            if let path = url?.path, path.lowercased().hasSuffix(".ipa") {
                Task { @MainActor in
                    store.inspectIPA(at: path)
                }
            }
        }
        return true
    }
}
