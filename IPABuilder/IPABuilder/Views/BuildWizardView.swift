import SwiftUI
import AppKit

/// v1.2.0 新手 / 非 iOS 开发者 3 步场景向导模式（白话交互、零专业术语门槛、绿灯自检一键修复、模拟器免签名体验）
struct BuildWizardView: View {
    @Bindable var store: AppStore
    let project: IOSProjectRecord
    let readiness: BuildReadinessReport
    let availabilities: [PackagingTypeAvailability]
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedAudience: ReleaseNotesAudience = .teamQA
    @State private var showGlossaryPopover: Bool = false

    private var scan: ProjectScanResult? { project.lastScan }

    private struct ScenarioOption: Identifiable, Hashable {
        let id: String
        let title: String
        let subtitle: String
        let icon: String
        let tint: Color
        let packagingType: PackagingType
    }

    private var scenarios: [ScenarioOption] {
        [
            ScenarioOption(
                id: "dev",
                title: "装到我自己的测试 iPhone",
                subtitle: "USB 或 Wi-Fi 直装到已连接真机，速度最快，适合联调自测",
                icon: "iphone.and.arrow.forward",
                tint: .blue,
                packagingType: .development
            ),
            ScenarioOption(
                id: "adhoc",
                title: "发给同事 / 测试团队体验",
                subtitle: "生成正式优化测试包，支持蒲公英 / 私有云 S3 生成扫码安装页",
                icon: "person.2.wave.2.fill",
                tint: .green,
                packagingType: .adHoc
            ),
            ScenarioOption(
                id: "tf",
                title: "提交 TestFlight / App Store",
                subtitle: "面向苹果官方审核与公开测试，自动关闭内测角标防拒审",
                icon: "airplane.departure",
                tint: .indigo,
                packagingType: .testFlight
            ),
            ScenarioOption(
                id: "enterprise",
                title: "企业内部全员分发包",
                subtitle: "不限测试机 UDID 数量，适合拥有 299 美元企业开发者账号的团队",
                icon: "building.2.fill",
                tint: .orange,
                packagingType: .enterprise
            )
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            step1ScenarioCard
            step2GreenLightCheckCard
            step3DeliveryAndNotesCard
        }
    }

    // MARK: - Step 1: Plain-Language Scenario Selection

    private var step1ScenarioCard: some View {
        SurfaceCard(padding: 15) {
            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    Label("第 1 步 · 这次打包准备发给谁？", systemImage: "1.circle.fill")
                        .font(AppFont.bodySemibold)
                    Spacer()
                    Button {
                        showGlossaryPopover.toggle()
                    } label: {
                        Label("术语白话百科", systemImage: "questionmark.circle")
                            .font(AppFont.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .popover(isPresented: $showGlossaryPopover) {
                        microGlossaryPopover
                            .environment(\.colorScheme, store.resolvedColorScheme)
                            .preferredColorScheme(store.resolvedColorScheme)
                    }
                }

                VStack(spacing: 8) {
                    ForEach(scenarios) { opt in
                        scenarioRow(opt)
                    }
                }
            }
        }
    }

    // MARK: - Step 2: Plain-Language Green-Light Check & 1-Click Fix

    private var step2GreenLightCheckCard: some View {
        let blockers = readiness.blockers
        let allGreen = blockers.isEmpty

        return SurfaceCard(padding: 15) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("第 2 步 · 环境与签名预检", systemImage: "2.circle.fill")
                        .font(AppFont.bodySemibold)
                    Spacer()
                    StatusPill(
                        text: allGreen ? "预检通过 · 可以开始打包" : "需先处理 \(blockers.count) 项",
                        icon: allGreen ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                        tint: allGreen ? .green : .orange
                    )
                }

                if allGreen {
                    VStack(alignment: .leading, spacing: 6) {
                        greenCheckRow("工程与版本", detail: "\(project.displayTitle) v\(scan?.marketingVersion ?? "--") (\(scan?.buildNumber ?? "--")) · Scheme: \(project.selectedScheme)")
                        greenCheckRow("签名凭证", detail: project.signingMode == .manual ? "已绑定本地证书与描述文件" : "已启用自动签名管理")
                        greenCheckRow("Build 自增", detail: project.buildIncrementStrategy.shortTitle)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(blockers.prefix(4)) { item in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "xmark.octagon.fill")
                                    .foregroundStyle(.red)
                                    .padding(.top, 1)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(AppFont.bodyMedium)
                                    Text(item.detail)
                                        .font(AppFont.captionRegular)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer()
                            }
                            .padding(9)
                            .background(Color.red.opacity(0.07), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                        }

                        let depNeedsRepair = (scan?.dependencyStatus.cocoaPodsHealth == .needsRepair)
                            || (scan?.dependencyStatus.flutterGeneratedReady == false)
                            || (scan?.dependencyStatus.nodeModulesReady == false)
                        FlowLayout(spacing: 8) {
                            if depNeedsRepair {
                                Button("修复工程依赖") {
                                    Task {
                                        if scan?.dependencyStatus.flutterGeneratedReady == false {
                                            await store.runFlutterPubGet(for: project.id)
                                        } else if scan?.dependencyStatus.nodeModulesReady == false {
                                            await store.runNodeInstall(for: project.id)
                                        } else {
                                            await store.runPodInstall(for: project.id)
                                        }
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                            Button("前往证书与描述文件中心") {
                                store.navigate(to: .signingAssets)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            Button("打开真机复制 UDID") {
                                store.openDeviceHub()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }

                // 若选择「装到我自己的测试 iPhone」，实时联动校验物理真机连接状态，形成直观闭环
                if project.selectedPackagingType == .development {
                    Divider()
                    if let dev = store.deviceHub.primaryDevice {
                        HStack(spacing: 8) {
                            Image(systemName: "iphone.and.arrow.forward")
                                .foregroundStyle(.green)
                            Text("已连接真机「\(dev.name)」(\(dev.transport == "wired" ? "USB" : "Wi-Fi"))，打包完成后可一键直装。")
                                .font(AppFont.caption)
                                .foregroundStyle(.green)
                            Spacer()
                            Button("复制 UDID") {
                                ClipboardHelper.copy(dev.udid)
                                store.showToast("已复制完整设备 UDID")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    } else {
                        HStack(spacing: 8) {
                            Image(systemName: "iphone.slash")
                                .foregroundStyle(.orange)
                            Text("尚未检测到在线物理真机，建议先插上 USB 线并在手机点信任。")
                                .font(AppFont.caption)
                                .foregroundStyle(.orange)
                            Spacer()
                            Button("刷新真机") {
                                Task { await store.deviceHub.refreshDevices(force: true) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Step 3: Release Notes Audience Formatter & Install Guide

    private var step3DeliveryAndNotesCard: some View {
        let compatibleProfiles = store.compatibleDistributions(for: project.selectedPackagingType)

        return SurfaceCard(padding: 15) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("第 3 步 · 自动交付渠道与更新说明", systemImage: "3.circle.fill")
                        .font(AppFont.bodySemibold)
                    Spacer()
                    Picker("", selection: $selectedAudience) {
                        ForEach(ReleaseNotesAudience.allCases) { aud in
                            Text(aud.title).tag(aud)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }

                // 自动交付渠道一键选择（无需切回专家模式）
                HStack(spacing: 10) {
                    Text("分发偏好（另行审批）")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                    if compatibleProfiles.isEmpty {
                        Text("仅本地归档")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("去配置分发渠道") {
                            store.navigateToConfigureDistribution(for: project.selectedPackagingType)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } else {
                        Picker("", selection: Binding<UUID?>(
                            get: { store.effectiveSelectedDistribution(for: project)?.id },
                            set: { val in
                                store.selectDistribution(val, for: project.id)
                            }
                        )) {
                            Text("仅本地归档（不自动上传）").tag(UUID?.none)
                            ForEach(compatibleProfiles) { prof in
                                Text("\(prof.name) (\(prof.platform.shortTitle))").tag(UUID?.some(prof.id))
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))

                HStack(spacing: 8) {
                    Button {
                        Task { await store.generateSmartChangelog(for: project.id) }
                    } label: {
                        Label("从 Git 提取记录", systemImage: "sparkles")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.isGeneratingChangelog)

                    Button {
                        let original = store.effectiveChangelog(for: project.id)
                        guard !original.isEmpty else {
                            store.showToast("更新说明为空，请先手写或从 Git 提取记录后再润色", isError: true)
                            return
                        }
                        let formatted = BuildGovernanceService.formatReleaseNotes(
                            rawChangelog: original,
                            audience: selectedAudience,
                            appName: project.displayTitle,
                            version: scan?.marketingVersion ?? "1.0.0",
                            buildNumber: scan?.buildNumber ?? "1"
                        )
                        guard !formatted.isEmpty else {
                            store.showToast("当前内容无面向「\(selectedAudience.title)」的有效变更，已保留原稿，请核对后手写", isError: true)
                            return
                        }
                        guard formatted != original else { return }
                        guard AppStore.review("润色并替换更新说明", "原稿\n\(original)\n\n润色稿（\(selectedAudience.title)）\n\(formatted)"),
                              store.effectiveChangelog(for: project.id) == original else { return }
                        store.setChangelogDraft(formatted, for: project.id)
                        store.showToast("已按「\(selectedAudience.title)」润色更新说明")
                    } label: {
                        Label("润色更新说明", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.changelogDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                TextEditor(text: $store.changelogDraft)
                    .font(AppFont.secondary)
                    .scrollContentBackground(.hidden)
                    .frame(height: 68)
                    .padding(6)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text("真机安装说明：")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                    Text("• iOS 16+ 首次装测试包需在手机「设置 → 隐私与安全性 → 开发者模式」开启开关；企业包首次打开如提示未受信任，请在「设置 → 通用 → VPN 与设备管理」点信任。")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func scenarioRow(_ opt: ScenarioOption) -> some View {
        let isSelected = opt.packagingType == project.selectedPackagingType
        let avail = availabilities.first { $0.type == opt.packagingType }
        let enabled = avail?.canPackage ?? true

        return Button {
            store.updatePackagingType(for: project.id, to: opt.packagingType)
        } label: {
            HStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(opt.tint.opacity(isSelected ? 0.22 : 0.11))
                        .frame(width: 34, height: 34)
                    Image(systemName: opt.icon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(opt.tint)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(opt.title)
                            .font(AppFont.bodySemibold)
                            .foregroundStyle(.primary)
                        if isSelected {
                            StatusPill(text: "已选择", tint: opt.tint)
                        } else if !enabled {
                            StatusPill(text: "缺少证书", tint: .secondary)
                        }
                    }
                    Text(opt.subtitle)
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? opt.tint : Color.secondary.opacity(0.4))
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                    .fill(isSelected ? opt.tint.opacity(colorScheme == .dark ? 0.14 : 0.08) : Color.primary.opacity(0.035))
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                    .strokeBorder(isSelected ? opt.tint.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: isSelected ? 1.2 : AppStroke.hairline)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled || isSelected ? 1.0 : 0.65)
    }

    private func greenCheckRow(_ title: String, detail: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(.green)
            Text(title)
                .font(AppFont.caption)
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .leading)
            Text(detail)
                .font(AppFont.captionRegular)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private var microGlossaryPopover: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("iOS 打包术语白话速查")
                .font(AppFont.bodySemibold)
            Divider()
            glossaryRow("Scheme / Configuration", "决定打哪个目标 App 以及使用调试(Debug)还是正式发布(Release)优化。")
            glossaryRow("证书 (.p12) 与描述文件", "证书代表开发者身份，描述文件规定了这个包能装在哪些 iPhone 上以及能用哪些权限。")
            glossaryRow("UDID", "每台 iPhone 的唯一身份证号。开发包与 Ad-Hoc 包必须先登记测试机的 UDID 才能安装。")
            glossaryRow("dSYM 符号表", "崩溃日志翻译字典，用于把线上乱码内存地址还原成具体的源码文件名和行号。")
        }
        .padding(16)
        .frame(width: 340)
    }

    private func glossaryRow(_ term: String, _ desc: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(term).font(AppFont.caption).foregroundStyle(Color.accentColor)
            Text(desc).font(AppFont.captionRegular).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
