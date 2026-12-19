import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct IPAInspectorView: View {
    @Bindable var store: AppStore

    @State private var udidSearchText = ""
    @State private var isDropTargeted = false
    @State private var installTarget: DeviceInstallTarget? = nil
    @State private var inspectorDetailTab: Int = 0 // 0 总览 / 1 包体分析 / 2 提审与安全 / 3 签名与 SDK / 4 包内探索

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                toolboxSectionBar

                if store.ipaToolboxSection == 2 {
                    IPAResignWorkbenchView(store: store, installTarget: $installTarget)
                } else if store.ipaToolboxSection == 1 {
                    diffWorkspaceContent
                } else {
                    inspectWorkspaceContent
                }
            }
            .padding(22)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            store.refreshHistoryFileAvailability()
        }
        .onChange(of: store.ipaInspection?.ipaPath) { _, _ in
            udidSearchText = ""
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedIPA(providers)
        }
        .sheet(item: $installTarget) { target in
            DeviceInstallSheet(store: store, target: target)
        }
    }

    private var toolboxSectionBar: some View {
        HStack(spacing: 12) {
            Picker("", selection: $store.ipaToolboxSection) {
                Text("体检与提审审计").tag(0)
                Text("双版本 Diff").tag(1)
                Text("IPA 重签名").tag(2)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()

            Spacer(minLength: 8)

            if store.ipaToolboxSection == 0, let result = store.ipaInspection {
                Button {
                    store.openResignWorkbench(forIPAPath: result.ipaPath)
                } label: {
                    Label("重签此 IPA", systemImage: "signature")
                        .font(AppFont.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private var inspectWorkspaceContent: some View {
        if store.isInspectingIPA {
            IPAInspectSkeletonView()
        } else if let result = store.ipaInspection {
            inspectionHeaderCard(result: result)

            // 5-Tab 分层导航（彻底避免垂直信息堆叠墙，保持界面清爽通透）
            HStack(spacing: 12) {
                Picker("", selection: $inspectorDetailTab) {
                    Text("总览").tag(0)
                    Text("包体分析").tag(1)
                    Text("提审与安全").tag(2)
                    Text("签名与 SDK").tag(3)
                    Text("包内探索").tag(4)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()

                Spacer(minLength: 8)

                Menu {
                    Button {
                        exportInspectionReport(result: result, asHTML: false)
                    } label: {
                        Label("导出 Markdown 体检报告 (.md)…", systemImage: "doc.plaintext")
                    }
                    Button {
                        exportInspectionReport(result: result, asHTML: true)
                    } label: {
                        Label("导出独立 HTML 验收报告 (.html)…", systemImage: "globe")
                    }
                    Divider()
                    Button {
                        ClipboardHelper.copy(IPAInspectorDeepAnalyzer.exportMarkdownReport(result: result))
                        store.showToast("已复制 Markdown 体检报告")
                    } label: {
                        Label("复制 Markdown 摘要到剪贴板", systemImage: "doc.on.doc")
                    }
                } label: {
                    Label("导出报告", systemImage: "square.and.arrow.up")
                        .font(AppFont.caption)
                }
                .menuStyle(.borderedButton)
                .controlSize(.small)
                .fixedSize()
            }

            switch inspectorDetailTab {
            case 1:
                IPAInspectorTreemapView(result: result)
            case 2:
                VStack(alignment: .leading, spacing: 16) {
                    if result.auditFindings.contains(where: { $0.severity != .pass }) {
                        appStoreAuditCard(result: result)
                    }
                    IPAInspectorSecurityTab(result: result)
                }
            case 3:
                VStack(alignment: .leading, spacing: 16) {
                    if !result.provisionedUDIDs.isEmpty {
                        udidVerifierCard(result: result)
                    }
                    IPAInspectorSigningSDKTab(result: result)
                }
            case 4:
                IPAInspectorBundleExplorerTab(result: result)
            default:
                overviewInspectorSubTab(result: result)
            }
        } else {
            emptyDropCard
        }
    }

    @ViewBuilder
    private func overviewInspectorSubTab(result: IPAInspectionResult) -> some View {
        let auditBlockers = result.auditFindings.filter { $0.severity == .blocker }.count
        let auditWarnings = result.auditFindings.filter { $0.severity == .warning }.count
        let secretHits = result.deepAnalysis.secretLeakFindings.count
        let checklistPassed = result.deepAnalysis.preSubmissionChecklist.filter(\.passed).count
        let checklistTotal = result.deepAnalysis.preSubmissionChecklist.count
        let hasIssues = auditBlockers > 0 || secretHits > 0 || checklistPassed < checklistTotal

        // 一眼体检结论摘要条（不与「提审与安全」页签重复渲染大清单，点击直接跳转排查）
        SurfaceCard(padding: 14) {
            HStack(spacing: 12) {
                Image(systemName: hasIssues ? "exclamationmark.shield.fill" : "checkmark.shield.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(auditBlockers > 0 || secretHits > 0 ? .red : (hasIssues ? .orange : .green))

                VStack(alignment: .leading, spacing: 2) {
                    Text(hasIssues ? "发现待确认的提审或安全项" : "核心提审与安全自检已通过")
                        .font(AppFont.bodySemibold)
                    Text("提审清单 \(checklistPassed)/\(checklistTotal) 达标 · 二进制/图标风险 \(auditBlockers) 项、建议 \(auditWarnings) 项 · 敏感密钥命中 \(secretHits) 处")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                Button {
                    inspectorDetailTab = 2
                } label: {
                    Label("查看提审与安全详情", systemImage: "arrow.right")
                        .font(AppFont.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }

        // 已连接物理真机实时安装兼容性预检闭环（直接回答“我手里的 iPhone 能不能装这个包？”）
        if !store.deviceHub.availableDevices.isEmpty {
            connectedDeviceCompatibilityCard(result: result)
        }

        // 全宽对称堆叠，杜绝左右两列动态内容高度不一致造成的底部留白空缺
        signingAndProfileCard(result: result)
        sizeBreakdownCard(result: result)

        if !result.entitlements.isEmpty || !result.privacyPermissions.isEmpty || !result.urlSchemes.isEmpty {
            capabilitiesCard(result: result)
        }
    }

    private func connectedDeviceCompatibilityCard(result: IPAInspectionResult) -> some View {
        let policy = IPAInstallPolicy(
            isAppStoreBuild: result.profileType == .appStore,
            isEnterpriseAllDevices: result.profileType == .enterprise,
            isProfileExpired: result.isProfileExpired,
            hasEmbeddedProfile: result.profileUUID != nil || result.profileType != nil,
            provisionedUDIDs: Set(result.provisionedUDIDs.map { $0.uppercased() }),
            minimumOSVersion: result.minimumOSVersion,
            profileName: result.profileName ?? ""
        )
        let onlineDevices = store.deviceHub.availableDevices

        return SurfaceCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeaderRow(
                    title: "已连接真机安装兼容性预检（\(onlineDevices.count) 台在线）",
                    subtitle: "结合白名单、有效期与最低系统版本，判定真机能否直接安装",
                    icon: "iphone.and.arrow.forward"
                )

                Divider()

                VStack(spacing: 7) {
                    ForEach(onlineDevices) { dev in
                        let elig = DeviceInstallService.evaluateEligibility(device: dev, policy: policy, fallbackIsAppStore: result.profileType == .appStore)
                        HStack(spacing: 10) {
                            Image(systemName: elig.canInstall ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(elig.canInstall ? .green : .orange)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(DeviceHubService.displayName(for: dev, privacyMode: store.presentationPrivacyMode))
                                        .font(AppFont.bodyMedium)
                                    StatusPill(text: elig.badgeText, tint: elig.canInstall ? .green : .orange)
                                    if !dev.osVersion.isEmpty {
                                        Text("iOS \(dev.osVersion)")
                                            .font(AppFont.code(10.5))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                if let reason = elig.blockingReason {
                                    Text(reason)
                                        .font(AppFont.captionRegular)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            Spacer(minLength: 8)
                            if elig.canInstall {
                                Button {
                                    Task {
                                        let res = await store.installIPA(result.ipaPath, to: dev)
                                        store.showToast(res.1, isError: !res.0)
                                    }
                                } label: {
                                    Label("直装到此机", systemImage: "iphone.and.arrow.forward")
                                        .font(AppFont.caption)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            } else {
                                HStack(spacing: 6) {
                                    if elig.allowCopyUDID {
                                        Button {
                                            ClipboardHelper.copy(dev.udid)
                                            store.showToast("已复制完整设备 UDID")
                                        } label: {
                                            Label("复制 UDID", systemImage: "doc.on.doc")
                                                .font(AppFont.caption)
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                    }
                                    if result.deepAnalysis.binaryAudit.cryptStatus.isResignable {
                                        Button {
                                            store.openResignWorkbench(forIPAPath: result.ipaPath)
                                        } label: {
                                            Label("去重签名", systemImage: "signature")
                                                .font(AppFont.caption)
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .background((elig.canInstall ? Color.green : Color.orange).opacity(0.065), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                    }
                }
            }
        }
    }

    private func appStoreAuditCard(result: IPAInspectionResult) -> some View {
        let blockers = result.auditFindings.filter { $0.severity == .blocker }.count
        let warnings = result.auditFindings.filter { $0.severity == .warning }.count
        let passes = result.auditFindings.filter { $0.severity == .pass }.count

        return SurfaceCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeaderRow(
                    title: "包体二进制与图标专项核查",
                    subtitle: "检测到需重点关注的二进制架构、图标通道或基础配置问题",
                    icon: "exclamationmark.shield.fill"
                ) {
                    HStack(spacing: 6) {
                        if blockers > 0 {
                            StatusPill(text: "\(blockers) 项风险", icon: "xmark.octagon.fill", tint: .red)
                        }
                        if warnings > 0 {
                            StatusPill(text: "\(warnings) 项建议", icon: "exclamationmark.triangle.fill", tint: .orange)
                        }
                        if passes > 0 {
                            StatusPill(text: "\(passes) 项通过", icon: "checkmark.circle.fill", tint: .green)
                        }
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 7) {
                    ForEach(result.auditFindings) { item in
                        let tint: Color = {
                            switch item.severity {
                            case .blocker: return .red
                            case .warning: return .orange
                            case .pass: return .green
                            }
                        }()
                        let icon: String = {
                            switch item.severity {
                            case .blocker: return "xmark.octagon.fill"
                            case .warning: return "exclamationmark.triangle.fill"
                            case .pass: return "checkmark.circle.fill"
                            }
                        }()
                        HStack(alignment: .top, spacing: 9) {
                            Image(systemName: icon)
                                .font(.system(size: 13))
                                .foregroundStyle(tint)
                                .padding(.top, 1.5)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(AppFont.bodyMedium)
                                    .foregroundStyle(.primary)
                                Text(item.detail)
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 4)
                            StatusPill(text: item.severity.title, tint: tint)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(tint.opacity(0.06), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                .strokeBorder(tint.opacity(0.18), lineWidth: AppStroke.hairline)
                        )
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var diffWorkspaceContent: some View {
        if store.isInspectingIPA || store.isComparingIPA {
            SurfaceCard(padding: 36) {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text("正在解包对比两个 IPA 的包体分布、权限与签名差异…")
                        .font(AppFont.bodyMedium)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
        } else if let diff = store.ipaDiffReport {
            ipaDiffReportCard(diff: diff)
        } else if let result = store.ipaInspection {
            SurfaceCard(padding: 26) {
                VStack(alignment: .leading, spacing: 14) {
                    SectionHeaderRow(
                        title: "双版本 IPA 差异对比",
                        subtitle: "当前主包 v\(result.version) · \(result.formattedIPASize)；选择基线版本对比体积与权限",
                        icon: "arrow.left.arrow.right"
                    ) {
                        Button {
                            store.presentCompareIPAPanel()
                        } label: {
                            Label("选择本地基线 IPA", systemImage: "doc.badge.plus")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }

                    let comparableHistory = store.buildHistory.filter { rec in
                        guard let p = rec.ipaPath, p != result.ipaPath else { return false }
                        return store.fileAvailability.exists(atPath: p)
                    }
                    if !comparableHistory.isEmpty {
                        Divider()
                        Text("从历史产物选择对比基线")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                        FlowLayout(spacing: 8) {
                            ForEach(comparableHistory.prefix(6)) { rec in
                                if let p = rec.ipaPath {
                                    Button {
                                        store.compareCurrentIPA(withBaselineAt: p)
                                    } label: {
                                        Label("\(rec.ipaFileName) (\(rec.formattedFileSize))", systemImage: "clock.arrow.circlepath")
                                            .font(AppFont.caption)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                }
            }
        } else {
            emptyDropCard
        }
    }

    // MARK: - Empty Drop Zone

    private var emptyDropCard: some View {
        SurfaceCard(padding: 42) {
            VStack(spacing: 16) {
                IPADropZoneArtwork(isTargeted: isDropTargeted, accent: store.accentPalette.color)

                Text("IPA 静态体检仪")
                    .font(AppFont.heroTitle)

                Text("拖入 .ipa 文件，快速查看签名证书、描述文件、设备白名单、架构与包体分布")
                    .font(AppFont.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 520)

                HStack(spacing: 12) {
                    Button {
                        store.presentOpenIPAPanel()
                    } label: {
                        Label("选择本地 IPA 文件", systemImage: "doc.badge.plus")
                            .font(AppFont.ui(13.5, weight: .semibold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                    }
                    .buttonStyle(TactilePrimaryButtonStyle(accent: store.accentPalette.color))
                    .fixedSize()

                    if let latestIPA = store.buildHistory.first(where: { rec in
                        store.fileAvailability.exists(atPath: rec.ipaPath)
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
                Color.clear
                    .overlay {
                        if let data = result.extractedIconData,
                           let nsImg = MediaCacheService.shared.ipaExtractedIcon(data: data, cacheKey: result.ipaPath) {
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
                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: AppStroke.hairline)
                    )
                    .allowsHitTesting(false)

                VStack(alignment: .leading, spacing: 7) {
                    Text(result.appName)
                        .font(AppFont.heroTitle)
                        .lineLimit(1)

                    FlowLayout(spacing: 7) {
                        let score = result.deepAnalysis.healthScore
                        StatusPill(
                            text: "健康分 \(score)",
                            icon: "heart.text.square.fill",
                            tint: score >= 85 ? .green : (score >= 65 ? .orange : .red)
                        )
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
                        if result.deepAnalysis.binaryAudit.cryptStatus != .unknown {
                            StatusPill(
                                text: result.deepAnalysis.binaryAudit.cryptStatus == .fairPlayEncrypted ? "FairPlay 加密" : "未加密 (cryptid=0)",
                                tint: result.deepAnalysis.binaryAudit.cryptStatus == .fairPlayEncrypted ? .orange : .green
                            )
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

                Spacer(minLength: 10)

                VStack(alignment: .trailing, spacing: 8) {
                    if result.profileType == .appStore {
                        Button {} label: {
                            Label("App Store 包不可侧载", systemImage: "nosign")
                                .font(AppFont.bodyMedium)
                        }
                        .buttonStyle(.bordered)
                        .disabled(true)
                        .fixedSize()
                        .help("App Store / TestFlight 签名包受苹果系统限制无法直接安装到真机，请通过 TestFlight 分发")
                    } else {
                        Button {
                            installTarget = DeviceInstallTarget(
                                ipaPath: result.ipaPath,
                                displayName: result.fileName,
                                isAppStoreBuild: false
                            )
                        } label: {
                            Label("安装到已连接真机", systemImage: "iphone.and.arrow.forward")
                                .font(AppFont.bodyMedium)
                        }
                        .buttonStyle(.borderedProminent)
                        .fixedSize()
                    }

                    HStack(spacing: 6) {
                        let comparableHistory = store.buildHistory.filter { rec in
                            guard let p = rec.ipaPath, p != result.ipaPath else { return false }
                            return store.fileAvailability.exists(atPath: p)
                        }
                        Menu {
                            Button {
                                store.presentCompareIPAPanel()
                            } label: {
                                Label("选择本地 .ipa 文件作为基线…", systemImage: "doc.badge.plus")
                            }
                            if !comparableHistory.isEmpty {
                                Divider()
                                ForEach(comparableHistory.prefix(8)) { rec in
                                    Button {
                                        if let p = rec.ipaPath {
                                            store.compareCurrentIPA(withBaselineAt: p)
                                        }
                                    } label: {
                                        Text("\(rec.ipaFileName) (v\(rec.version) · \(rec.formattedFileSize))")
                                    }
                                }
                            }
                        } label: {
                            Label("版本对比", systemImage: "arrow.left.arrow.right")
                                .font(AppFont.caption)
                        }
                        .menuStyle(.borderedButton)
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(store.isComparingIPA)

                        Button {
                            store.presentOpenIPAPanel()
                        } label: {
                            Label("更换 IPA", systemImage: "arrow.triangle.2.circlepath")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()

                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: result.ipaPath)])
                        } label: {
                            Label("Finder", systemImage: "folder")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()

                        Button {
                            udidSearchText = ""
                            store.clearIPAInspection()
                        } label: {
                            Label("清空", systemImage: "xmark.circle")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                        .help("清空当前体检结果并返回拖入页面（不会删除原 IPA 文件）")
                    }
                }
                .layoutPriority(1)
            }
        }
    }

    // MARK: - IPA Two-Version Diff Report Card

    private func ipaDiffReportCard(diff: IPADiffReport) -> some View {
        let ipaTint: Color = diff.ipaSizeDeltaBytes > 512 * 1024 ? .red : (diff.ipaSizeDeltaBytes > 0 ? .orange : (diff.ipaSizeDeltaBytes < 0 ? .green : .secondary))
        let rawTint: Color = diff.uncompressedDeltaBytes > 1024 * 1024 ? .red : (diff.uncompressedDeltaBytes > 0 ? .orange : (diff.uncompressedDeltaBytes < 0 ? .green : .secondary))

        return SurfaceCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeaderRow(
                    title: "双版本 IPA 体积与配置对比",
                    subtitle: "基线 v\(diff.baseline.version) → 当前 v\(diff.current.version)，逐项对比体积与权限",
                    icon: "arrow.left.arrow.right.circle.fill"
                ) {
                    HStack(spacing: 6) {
                        Button {
                            let report = VersionDeltaReportService.buildAttributionReport(old: diff.baseline, new: diff.current)
                            ClipboardHelper.copy(VersionDeltaReportService.exportMarkdownReport(report))
                            store.showToast("已复制 Markdown 双版本归因报告")
                        } label: {
                            Label("复制 Markdown", systemImage: "doc.on.doc")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            let report = VersionDeltaReportService.buildAttributionReport(old: diff.baseline, new: diff.current)
                            let html = VersionDeltaReportService.exportHTMLReport(report)
                            let panel = NSSavePanel()
                            panel.nameFieldStringValue = "\(diff.current.appName)-v\(diff.baseline.version)-to-v\(diff.current.version)-diff.html"
                            if panel.runModal() == .OK, let url = panel.url {
                                try? html.write(to: url, atomically: true, encoding: .utf8)
                                store.showToast("已导出离线 HTML 归因报告")
                            }
                        } label: {
                            Label("导出 HTML 报告", systemImage: "doc.richtext")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            store.clearIPADiff()
                        } label: {
                            Label("关闭对比", systemImage: "xmark")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                AppDivider()

                // 体积变化总览卡片
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("IPA 压缩包体积变化")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(diff.formattedIPADelta)
                                .font(AppFont.code(18, weight: .bold))
                                .foregroundStyle(ipaTint)
                            StatusPill(text: diff.formattedIPAPercent, tint: ipaTint)
                        }
                        Text("\(diff.baseline.formattedIPASize) → \(diff.current.formattedIPASize)")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ipaTint.opacity(0.08), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                            .strokeBorder(ipaTint.opacity(0.20), lineWidth: AppStroke.hairline)
                    )

                    VStack(alignment: .leading, spacing: 4) {
                        Text("解包后 .app 体积变化")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(diff.formattedUncompressedDelta)
                                .font(AppFont.code(18, weight: .bold))
                                .foregroundStyle(rawTint)
                            StatusPill(text: diff.formattedUncompressedPercent, tint: rawTint)
                        }
                        Text("\(diff.baseline.formattedUncompressedSize) → \(diff.current.formattedUncompressedSize)")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(rawTint.opacity(0.08), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                            .strokeBorder(rawTint.opacity(0.20), lineWidth: AppStroke.hairline)
                    )
                }

                // 模块体积增减 Top 榜
                if !diff.segmentDiffs.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("模块体积变化 Top \(diff.segmentDiffs.count)")
                            .font(AppFont.bodySemibold)

                        ForEach(diff.segmentDiffs.prefix(8)) { seg in
                            let deltaColor: Color = seg.deltaBytes > 0 ? .orange : (seg.deltaBytes < 0 ? .green : .secondary)
                            HStack(spacing: 8) {
                                Text(seg.name)
                                    .font(AppFont.bodyMedium)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(seg.category)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Color.primary.opacity(0.06), in: Capsule())
                                if seg.isAdded {
                                    StatusPill(text: "新增", tint: .orange)
                                } else if seg.isRemoved {
                                    StatusPill(text: "已移除", tint: .green)
                                }
                                Spacer()
                                Text(seg.formattedDelta)
                                    .font(AppFont.monoSmall)
                                    .foregroundStyle(deltaColor)
                            }
                            .padding(.vertical, 3)
                        }
                    }
                } else {
                    Text("两版 IPA 的各模块体积无明显变化（差异均小于 1 KB）。")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                }

                // 元信息与权限变更
                if diff.hasConfigChanges {
                    Divider()
                    VStack(alignment: .leading, spacing: 7) {
                        Text("元信息与权限变更")
                            .font(AppFont.bodySemibold)
                        FlowLayout(spacing: 6) {
                            ForEach(diff.metadataNotes, id: \.self) { note in
                                StatusPill(text: note, icon: "info.circle", tint: .accentColor)
                            }
                            ForEach(diff.addedPermissions, id: \.self) { p in
                                StatusPill(text: "+ 隐私权限：\(p)", tint: .orange)
                            }
                            ForEach(diff.removedPermissions, id: \.self) { p in
                                StatusPill(text: "- 隐私权限：\(p)", tint: .green)
                            }
                            ForEach(diff.addedEntitlements, id: \.self) { e in
                                StatusPill(text: "+ 能力：\(e)", tint: .orange)
                            }
                            ForEach(diff.removedEntitlements, id: \.self) { e in
                                StatusPill(text: "- 能力：\(e)", tint: .green)
                            }
                            ForEach(diff.addedURLSchemes, id: \.self) { s in
                                StatusPill(text: "+ Scheme: \(s)://", tint: .indigo)
                            }
                            ForEach(diff.removedURLSchemes, id: \.self) { s in
                                StatusPill(text: "- Scheme: \(s)://", tint: .secondary)
                            }
                        }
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
                    title: "签名与描述文件",
                    subtitle: "解析自 codesign 与 embedded.mobileprovision",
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
                            Text("签名证书").foregroundStyle(.secondary).frame(width: AppSpacing.compactFormLabelWidth, alignment: .leading)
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
                                Text(AppDateFormat.formatDateTime(exp))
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
                            Button {
                                ClipboardHelper.copy(uuid)
                                store.showToast("已复制 Profile UUID")
                            } label: {
                                Text(uuid)
                                    .font(AppFont.monoSmall)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .buttonStyle(.plain)
                            .help("点击复制完整的 Profile UUID：\(uuid)")
                        }
                    }
                    if let verified = result.codeSignatureVerified {
                        GridRow {
                            Text("签名完整性").foregroundStyle(.secondary)
                            HStack(spacing: 6) {
                                StatusPill(
                                    text: verified ? "codesign 验签通过" : "签名异常或已损坏",
                                    icon: verified ? "checkmark.seal.fill" : "xmark.octagon.fill",
                                    tint: verified ? .green : .red
                                )
                                if !verified && !result.codeSignatureVerifyDetail.isEmpty {
                                    Text(result.codeSignatureVerifyDetail)
                                        .font(AppFont.captionRegular)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                            }
                        }
                    }
                    if !result.ipaSHA256.isEmpty {
                        GridRow {
                            Text("文件 SHA-256").foregroundStyle(.secondary)
                            HStack(spacing: 6) {
                                Text(result.ipaSHA256)
                                    .font(AppFont.monoSmall)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .textSelection(.enabled)
                                Button {
                                    ClipboardHelper.copy(result.ipaSHA256)
                                    store.showToast("已复制 IPA 文件 SHA-256 校验值")
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                        .font(.system(size: 10.5))
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                .help("复制完整 SHA-256 校验值")
                            }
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
                                    Capsule(style: .continuous)
                                        .fill(Color.primary.opacity(0.07))
                                    Capsule(style: .continuous)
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
                    subtitle: "粘贴 UDID 检索，或一键核验 USB / Wi-Fi 连接的真机，支持批量导出白名单",
                    icon: "iphone.gen3.radiowaves.left.and.right"
                ) {
                    HStack(spacing: 7) {
                        Button {
                            ClipboardHelper.copy(result.provisionedUDIDs.joined(separator: "\n"))
                            store.showToast("已复制全部 \(result.provisionedUDIDs.count) 条设备 UDID")
                        } label: {
                            Label("复制全部", systemImage: "doc.on.doc")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            exportProvisionedUDIDsFile(result: result)
                        } label: {
                            Label("导出清单", systemImage: "square.and.arrow.up")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                HStack(spacing: 10) {
                    TextField("输入或粘贴测试设备的 UDID 检索…", text: $udidSearchText)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 360)

                    Button {
                        Task { await store.refreshConnectedDevices() }
                    } label: {
                        if store.isScanningDevices {
                            ProgressView().controlSize(.mini)
                        } else {
                            Label("核验已连接真机", systemImage: "iphone.radiowaves.left.and.right")
                                .font(AppFont.caption)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(store.isScanningDevices)

                    Spacer()
                }

                // 已连接真机一键白名单核验结果
                if !store.connectedDevices.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(store.connectedDevices) { dev in
                            let included = result.provisionedUDIDs.contains {
                                $0.caseInsensitiveCompare(dev.udid) == .orderedSame
                            }
                            HStack(spacing: 8) {
                                Image(systemName: included ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                    .foregroundStyle(included ? .green : .red)
                                Text(dev.name)
                                    .font(AppFont.bodyMedium)
                                StatusPill(
                                    text: dev.isAvailableNow ? "在线" : "离线",
                                    tint: dev.isAvailableNow ? .green : .secondary
                                )
                                StatusPill(
                                    text: included ? "白名单已包含 · 可直装" : "未在白名单中",
                                    tint: included ? .green : .red
                                )
                                Text(dev.udid)
                                    .font(AppFont.monoSmall)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Button("复制 UDID") {
                                    ClipboardHelper.copy(dev.udid)
                                    store.showToast("已复制「\(dev.name)」的 UDID")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background((included ? Color.green : Color.red).opacity(0.07), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                    .strokeBorder((included ? Color.green : Color.red).opacity(0.20), lineWidth: AppStroke.hairline)
                            )
                        }
                    }
                }

                if !query.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: (exactMatched || !filtered.isEmpty) ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle((exactMatched || !filtered.isEmpty) ? .green : .red)
                        Text(exactMatched
                             ? "设备 UDID 已包含在该 IPA 的描述文件白名单中，可直接安装。"
                             : (!filtered.isEmpty
                                ? "找到 \(filtered.count) 条匹配的设备 UDID。"
                                : "未在当前描述文件中找到「\(query)」，该设备无法直接安装此包。"))
                            .font(AppFont.bodyMedium)
                            .foregroundStyle((exactMatched || !filtered.isEmpty) ? .green : .red)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(((exactMatched || !filtered.isEmpty) ? Color.green : Color.red).opacity(0.09), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                            .strokeBorder(((exactMatched || !filtered.isEmpty) ? Color.green : Color.red).opacity(0.22), lineWidth: AppStroke.hairline)
                    )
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
                            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous))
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
                    subtitle: "包内权限声明、系统能力与 URL Schemes",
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

                UniversalLinksInlineVerifierCard(
                    associatedDomains: result.deepAnalysis.associatedDomains,
                    expectedAppID: {
                        if let team = result.teamID, !team.isEmpty, !result.bundleIdentifier.isEmpty {
                            return "\(team).\(result.bundleIdentifier)"
                        }
                        return result.bundleIdentifier
                    }()
                )
            }
        }
    }

    private func exportInspectionReport(result: IPAInspectionResult, asHTML: Bool) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(result.appName)-v\(result.version)-体检报告.\(asHTML ? "html" : "md")"
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        let content = asHTML
            ? IPAInspectorDeepAnalyzer.exportHTMLReport(result: result)
            : IPAInspectorDeepAnalyzer.exportMarkdownReport(result: result)
        do {
            try content.write(to: dest, atomically: true, encoding: .utf8)
            store.showToast("已导出体检报告至 \(dest.lastPathComponent)")
        } catch {
            store.showToast("导出失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func exportProvisionedUDIDsFile(result: IPAInspectionResult) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(result.appName)-UDIDs.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var lines = ["Device ID\tDevice Name\tDevice Platform"]
        for (idx, udid) in result.provisionedUDIDs.enumerated() {
            lines.append("\(udid)\tTestDevice-\(idx + 1)\tios")
        }
        do {
            try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            store.showToast("已导出 \(result.provisionedUDIDs.count) 条 UDID 清单（兼容 Apple 后台批量导入）")
        } catch {
            store.showToast("导出失败：\(error.localizedDescription)", isError: true)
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
