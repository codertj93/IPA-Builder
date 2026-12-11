import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// v1.2.0 提审与安全防线页签（提审清单、合规审计、PrivacyInfo 隐私清单、敏感密钥防泄露）
struct IPAInspectorSecurityTab: View {
    let result: IPAInspectionResult
    private var deep: IPADeepAnalysisReport { result.deepAnalysis }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            preSubmissionChecklistCard
            privacyManifestCard
            secretLeakFirewallCard
        }
    }

    private var preSubmissionChecklistCard: some View {
        SurfaceCard(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                let passedCount = deep.preSubmissionChecklist.filter(\.passed).count
                SectionHeaderRow(
                    title: "App Store 提审前自检清单",
                    subtitle: "对照 Apple 常见审核规范（ITMS / Guideline 4.8 / 5.1.1 / Security）自动逐项核验",
                    icon: "checklist.checked"
                ) {
                    StatusPill(
                        text: "\(passedCount) / \(deep.preSubmissionChecklist.count) 项达标",
                        tint: passedCount == deep.preSubmissionChecklist.count ? .green : .orange
                    )
                }

                Divider()

                VStack(spacing: 7) {
                    ForEach(deep.preSubmissionChecklist) { item in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: item.passed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(item.passed ? .green : .orange)
                                .padding(.top, 1.5)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 7) {
                                    Text(item.title)
                                        .font(AppFont.bodyMedium)
                                    Text(item.guidelineRef)
                                        .font(AppFont.code(10.5))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Color.primary.opacity(0.06), in: Capsule())
                                }
                                Text(item.detail)
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            StatusPill(text: item.passed ? "通过" : "待处理", tint: item.passed ? .green : .orange)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background((item.passed ? Color.green : Color.orange).opacity(0.06), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                    }
                }
            }
        }
    }

    private var privacyManifestCard: some View {
        let pm = deep.privacyManifest
        return SurfaceCard(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeaderRow(
                    title: "PrivacyInfo.xcprivacy 隐私清单解析",
                    subtitle: "深度解析 Required Reason API 声明、跟踪开关与内嵌第三方 SDK 隐私清单覆盖情况",
                    icon: "hand.raised.square.fill"
                ) {
                    StatusPill(text: pm.hasMainManifest ? "主包已配置" : "主包缺失", tint: pm.hasMainManifest ? .green : .orange)
                }

                Divider()

                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                    GridRow {
                        Text("跨 App 跟踪").foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
                        Text(pm.declaredTracking ? "NSPrivacyTracking = YES" : "NSPrivacyTracking = NO（未开启跨应用跟踪）")
                            .font(AppFont.bodyMedium)
                    }
                    GridRow {
                        Text("受限 API 声明").foregroundStyle(.secondary)
                        if pm.accessedAPITypes.isEmpty {
                            Text("无声明条目").foregroundStyle(.secondary)
                        } else {
                            FlowLayout(spacing: 6) {
                                ForEach(pm.accessedAPITypes, id: \.self) { api in
                                    StatusPill(text: api, tint: .blue)
                                }
                            }
                        }
                    }
                    GridRow {
                        Text("含清单 SDK").foregroundStyle(.secondary)
                        if pm.sdkManifestNames.isEmpty {
                            Text("Frameworks 中未发现独立 PrivacyInfo.xcprivacy").foregroundStyle(.secondary)
                        } else {
                            FlowLayout(spacing: 6) {
                                ForEach(pm.sdkManifestNames, id: \.self) { name in
                                    StatusPill(text: name, tint: .teal)
                                }
                            }
                        }
                    }
                }
                .font(AppFont.body)
            }
        }
    }

    private var secretLeakFirewallCard: some View {
        SurfaceCard(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeaderRow(
                    title: "敏感密钥与内网地址防泄露扫描",
                    subtitle: "自动扫描 Info.plist 与包内配置文件中的私钥、云厂商 AccessKey 及测试内网 HTTP 接口（命中值自动脱敏）",
                    icon: "shield.lefthalf.filled"
                ) {
                    StatusPill(
                        text: deep.secretLeakFindings.isEmpty ? "安全通过" : "命中 \(deep.secretLeakFindings.count) 处",
                        tint: deep.secretLeakFindings.isEmpty ? .green : .red
                    )
                }

                if !deep.secretLeakFindings.isEmpty {
                    Divider()
                    VStack(spacing: 8) {
                        ForEach(deep.secretLeakFindings) { item in
                            let tint: Color = item.severity == .blocker ? .red : .orange
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(item.category)
                                        .font(AppFont.bodySemibold)
                                        .foregroundStyle(tint)
                                    Text(item.filePath)
                                        .font(AppFont.code(11))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer()
                                    Text(item.maskedSnippet)
                                        .font(AppFont.code(11, weight: .semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                }
                                Text(item.suggestion)
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(10)
                            .background(tint.opacity(0.06), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                        }
                    }
                }
            }
        }
    }
}

/// v1.2.0 签名能力与 SDK 清单页签（Entitlements 中文释义 + Frameworks SDK 资产表）
struct IPAInspectorSigningSDKTab: View {
    let result: IPAInspectionResult
    private var deep: IPADeepAnalysisReport { result.deepAnalysis }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !deep.embeddedExtensions.isEmpty {
                SurfaceCard(padding: 18) {
                    VStack(alignment: .leading, spacing: 12) {
                        let mismatchCount = deep.embeddedExtensions.filter { !$0.versionMatchesMain || !$0.bundlePrefixMatchesMain }.count
                        SectionHeaderRow(
                            title: "内嵌 App Extensions / PlugIns 审计（\(deep.embeddedExtensions.count)）",
                            subtitle: "逐项核验扩展版本号与 Bundle ID 前缀是否与主包一致，避免触发 ITMS-90347 提审拦截",
                            icon: "puzzlepiece.extension.fill"
                        ) {
                            StatusPill(
                                text: mismatchCount == 0 ? "全部合规" : "\(mismatchCount) 项待处理",
                                tint: mismatchCount == 0 ? .green : .orange
                            )
                        }
                        Divider()
                        LazyVGrid(
                            columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                            spacing: 8
                        ) {
                            ForEach(deep.embeddedExtensions) { ext in
                                let ok = ext.versionMatchesMain && ext.bundlePrefixMatchesMain
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(ext.name)
                                            .font(AppFont.bodyMedium)
                                            .lineLimit(1)
                                        StatusPill(text: ext.kindLabel, tint: .blue)
                                        Spacer(minLength: 4)
                                        Text(ext.formattedSize)
                                            .font(AppFont.code(10.5))
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(ext.bundleID)
                                        .font(AppFont.code(10.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    HStack(spacing: 6) {
                                        if !ext.version.isEmpty {
                                            Text("v\(ext.version)\(ext.buildNumber.isEmpty ? "" : " (\(ext.buildNumber))")")
                                                .font(AppFont.code(10))
                                                .foregroundStyle(.secondary)
                                        }
                                        if !ext.minimumOSVersion.isEmpty {
                                            Text("· iOS \(ext.minimumOSVersion)+")
                                                .font(AppFont.code(10))
                                                .foregroundStyle(.tertiary)
                                        }
                                        Spacer()
                                        StatusPill(
                                            text: !ext.bundlePrefixMatchesMain ? "Bundle ID 前缀异常" : (!ext.versionMatchesMain ? "版本号不一致" : "版本一致"),
                                            tint: ok ? .green : (!ext.bundlePrefixMatchesMain ? .red : .orange)
                                        )
                                    }
                                }
                                .padding(10)
                                .background((ok ? Color.primary : Color.orange).opacity(ok ? 0.035 : 0.075), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                            }
                        }
                    }
                }
            }

            if !deep.entitlementGlosses.isEmpty {
                SurfaceCard(padding: 18) {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeaderRow(
                            title: "Entitlements 权限中文释义（\(deep.entitlementGlosses.count) 项）",
                            subtitle: "直接翻译 embedded.mobileprovision 内嵌签名授权键，一眼辨别 Push、App Groups、Apple Pay 与调试权",
                            icon: "key.fill"
                        )
                        Divider()
                        VStack(spacing: 6) {
                            ForEach(deep.entitlementGlosses) { item in
                                HStack(alignment: .top, spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.chineseTitle)
                                            .font(AppFont.bodyMedium)
                                        Text(item.key)
                                            .font(AppFont.code(10.5))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 10)
                                    Text(item.valueSummary)
                                        .font(AppFont.code(11))
                                        .foregroundStyle(.primary)
                                        .multilineTextAlignment(.trailing)
                                        .textSelection(.enabled)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                            }
                        }
                    }
                }
            }

            SurfaceCard(padding: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeaderRow(
                        title: "内嵌 Frameworks 与第三方 SDK 清单（\(deep.sdkInventory.count)）",
                        subtitle: "展示每个动态框架的版本、体积、CPU 架构以及是否自带 PrivacyInfo.xcprivacy",
                        icon: "shippingbox.and.arrow.backward.fill"
                    )
                    if deep.sdkInventory.isEmpty {
                        Text("未在 Payload/*.app/Frameworks 中发现动态框架（可能全部采用静态链接）。")
                            .font(AppFont.secondary)
                            .foregroundStyle(.secondary)
                    } else {
                        Divider()
                        VStack(spacing: 6) {
                            ForEach(deep.sdkInventory) { sdk in
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(sdk.name)
                                                .font(AppFont.bodyMedium)
                                            if !sdk.version.isEmpty {
                                                StatusPill(text: "v\(sdk.version)", tint: .secondary)
                                            }
                                            if sdk.hasPrivacyManifest {
                                                StatusPill(text: "含隐私清单", tint: .green)
                                            }
                                        }
                                        if !sdk.bundleID.isEmpty {
                                            Text("\(sdk.bundleID)\(sdk.architectures.isEmpty ? "" : " · " + sdk.architectures.joined(separator: "/"))")
                                                .font(AppFont.code(10.5))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    Text(sdk.formattedSize)
                                        .font(AppFont.monoSmall)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                            }
                        }
                    }
                }
            }
        }
    }
}

/// v1.2.0 包内探索页签（Mach-O 二进制审计 + 可检索 Info.plist + Top 大文件清单）
struct IPAInspectorBundleExplorerTab: View {
    let result: IPAInspectionResult
    @State private var plistQuery: String = ""
    @State private var fileQuery: String = ""
    @State private var extractFeedback: String? = nil

    private var deep: IPADeepAnalysisReport { result.deepAnalysis }

    private var filteredPlistEntries: [IPAInfoPlistEntry] {
        let q = plistQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return deep.infoPlistEntries }
        return deep.infoPlistEntries.filter {
            $0.key.localizedCaseInsensitiveContains(q) || $0.value.localizedCaseInsensitiveContains(q)
        }
    }

    private var filteredFiles: [IPABundleFileEntry] {
        let q = fileQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return deep.bundleFilesTop }
        return deep.bundleFilesTop.filter {
            $0.relativePath.localizedCaseInsensitiveContains(q) || $0.category.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            quickAssetExtractionCard
            machOAuditCard
            infoPlistSearchCard
            bundleFilesCard
        }
        .onChange(of: result.ipaPath) { _, _ in
            plistQuery = ""
            fileQuery = ""
            extractFeedback = nil
        }
    }

    private var quickAssetExtractionCard: some View {
        SurfaceCard(padding: 14) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("包内常用资产快捷提取")
                        .font(AppFont.bodySemibold)
                    Text(extractFeedback ?? "无需手动解压改后缀，直接导出 AppIcon PNG、Info.plist JSON 或内嵌描述文件")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(extractFeedback != nil ? .green : .secondary)
                }
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    if result.extractedIconData != nil {
                        Button {
                            exportAppIconPNG()
                        } label: {
                            Label("导出 AppIcon (PNG)", systemImage: "photo.badge.arrow.down")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }

                    if result.embeddedProfileData != nil {
                        Button {
                            exportEmbeddedProfile()
                        } label: {
                            Label("提取描述文件", systemImage: "checkmark.seal")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if !deep.infoPlistEntries.isEmpty {
                        Button {
                            exportInfoPlistJSON()
                        } label: {
                            Label("导出 Info.plist (JSON)", systemImage: "doc.badge.arrow.up")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private func exportAppIconPNG() {
        guard let data = result.extractedIconData else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(result.appName)-AppIcon.png"
        panel.allowedContentTypes = [.png]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
            extractFeedback = "已导出 AppIcon 至 \(url.lastPathComponent)"
        } catch {
            extractFeedback = "导出失败：\(error.localizedDescription)"
        }
    }

    private func exportInfoPlistJSON() {
        let dict = Dictionary(
            deep.infoPlistEntries.map { ($0.key, $0.value) },
            uniquingKeysWith: { _, latest in latest }
        )
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(result.appName)-InfoPlist.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
            extractFeedback = "已导出 Info.plist JSON 至 \(url.lastPathComponent)"
        } catch {
            extractFeedback = "导出失败：\(error.localizedDescription)"
        }
    }

    private func exportEmbeddedProfile() {
        guard let data = result.embeddedProfileData else { return }
        let panel = NSSavePanel()
        let baseName = (result.profileName?.isEmpty == false ? result.profileName : result.appName) ?? "embedded"
        let safeBase = baseName.replacingOccurrences(of: "/", with: "-")
        panel.nameFieldStringValue = "\(safeBase).mobileprovision"
        panel.allowedContentTypes = [UTType(filenameExtension: "mobileprovision") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
            extractFeedback = "已提取描述文件至 \(url.lastPathComponent)"
        } catch {
            extractFeedback = "提取失败：\(error.localizedDescription)"
        }
    }

    private var machOAuditCard: some View {
        let bin = deep.binaryAudit
        return SurfaceCard(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeaderRow(
                    title: "Mach-O 主二进制与运行态配置审计",
                    subtitle: "基于原生 otool -l / -L 与 Info.plist 结构化解析",
                    icon: "cpu.fill"
                ) {
                    StatusPill(
                        text: bin.cryptStatus.title,
                        tint: bin.cryptStatus == .fairPlayEncrypted ? .orange : .green
                    )
                }
                Divider()
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow {
                        Text("主可执行文件").foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
                        Text("\(result.executableName) (\(result.architectures.joined(separator: " / ")))")
                            .font(AppFont.monoSmall)
                    }
                    GridRow {
                        Text("链接动态库").foregroundStyle(.secondary)
                        Text("系统库 \(bin.linkedSystemDylibCount) 个 · 非系统动态库 \(bin.linkedThirdPartyDylibs.count) 个")
                            .font(AppFont.bodyMedium)
                    }
                    GridRow {
                        Text("后台运行模式").foregroundStyle(.secondary)
                        Text(deep.backgroundModes.isEmpty ? "未声明 UIBackgroundModes" : deep.backgroundModes.joined(separator: ", "))
                            .font(AppFont.body)
                    }
                    GridRow {
                        Text("ATS 传输安全").foregroundStyle(.secondary)
                        Text(deep.atsAllowsArbitraryLoads ? "已开启 NSAllowsArbitraryLoads（允许 HTTP 明文）" : "遵循默认 HTTPS 强制加密")
                            .font(AppFont.body)
                    }
                }
            }
        }
    }

    private var infoPlistSearchCard: some View {
        SurfaceCard(padding: 18) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Info.plist 键值检索（共 \(deep.infoPlistEntries.count) 项）")
                        .font(AppFont.bodySemibold)
                    Spacer()
                    TextField("搜索键名或值...", text: $plistQuery)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                }
                Divider()
                VStack(spacing: 4) {
                    ForEach(filteredPlistEntries.prefix(40)) { entry in
                        HStack(alignment: .top, spacing: 12) {
                            Text(entry.key)
                                .font(AppFont.code(11, weight: .semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 230, alignment: .leading)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(entry.value)
                                .font(AppFont.code(11))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .lineLimit(2)
                            Button {
                                ClipboardHelper.copy("\(entry.key) = \(entry.value)")
                                extractFeedback = "已复制 \(entry.key)"
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 10))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.tertiary)
                            .help("复制此项键值")
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
            }
        }
    }

    private var bundleFilesCard: some View {
        SurfaceCard(padding: 18) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("包内大文件排行（Top \(deep.bundleFilesTop.count)）")
                        .font(AppFont.bodySemibold)
                    Spacer()
                    TextField("过滤路径或类别...", text: $fileQuery)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                }
                Divider()
                VStack(spacing: 4) {
                    ForEach(filteredFiles.prefix(30)) { f in
                        HStack(spacing: 10) {
                            Text(f.relativePath)
                                .font(AppFont.code(11))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Text(f.category)
                                .font(AppFont.captionRegular)
                                .foregroundStyle(.secondary)
                            Text(f.formattedSize)
                                .font(AppFont.monoSmall)
                                .foregroundStyle(.primary)
                                .frame(width: 78, alignment: .trailing)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
            }
        }
    }
}
