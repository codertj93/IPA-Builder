import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 原生深度 IPA 重签工作台（挂载于 IPA 体检仪顶部第三标签，零侧边栏膨胀）
struct IPAResignWorkbenchView: View {
    @Bindable var store: AppStore
    @Binding var installTarget: DeviceInstallTarget?

    @State private var sourceIPAPath: String = ""
    @State private var summary: IPAResignBundleSummary? = nil
    @State private var isScanningSource = false
    @State private var scanError: String? = nil

    @State private var selectedIdentitySHA1: String = ""
    @State private var selectedProfileUUID: String = ""
    @State private var extensionProfileUUIDs: [String: String] = [:]

    @State private var overrideBundleID: String = ""
    @State private var overrideDisplayName: String = ""
    @State private var overrideVersion: String = ""
    @State private var overrideBuildNumber: String = ""
    @State private var showMetadataOverrides = false

    @State private var preflight: IPAResignPreflightResult? = nil
    @State private var preflightTask: Task<Void, Never>? = nil
    @State private var isResigning = false
    @State private var resignLogs: [String] = []
    @State private var resignResult: IPAResignResult? = nil
    @State private var resignError: String? = nil
    @State private var isDropTargeted = false

    @Environment(\.colorScheme) private var colorScheme

    private var selectedIdentity: SigningIdentityInfo? {
        store.localSigningIdentities.first { $0.sha1 == selectedIdentitySHA1 }
    }

    private var selectedProfile: ProvisioningProfileInfo? {
        store.localProvisioningProfiles.first { $0.uuid == selectedProfileUUID }
    }

    private var validProfiles: [ProvisioningProfileInfo] {
        store.localProvisioningProfiles.sorted { lhs, rhs in
            if lhs.isExpired != rhs.isExpired { return !lhs.isExpired }
            if let s = summary {
                let lMatch = lhs.matches(bundleIdentifier: s.bundleIdentifier)
                let rMatch = rhs.matches(bundleIdentifier: s.bundleIdentifier)
                if lMatch != rMatch { return lMatch }
            }
            return lhs.name < rhs.name
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            sourceSelectionCard

            if let summary {
                signingConfigCard(summary: summary)
                metadataOverridesCard(summary: summary)
                executionAndResultCard(summary: summary)
            }
        }
        .onAppear {
            bootstrapInitialState()
        }
        .onChange(of: store.pendingResignIPAPath) { _, newPath in
            if let path = newPath, !path.isEmpty {
                store.pendingResignIPAPath = nil
                loadSourceIPA(at: path)
            }
        }
        .onChange(of: selectedIdentitySHA1) { _, _ in runPreflight() }
        .onChange(of: selectedProfileUUID) { _, _ in runPreflight() }
        .onChange(of: overrideBundleID) { _, _ in runPreflight() }
        .onChange(of: extensionProfileUUIDs) { _, _ in runPreflight() }
        .onChange(of: store.localProvisioningProfiles) { _, _ in
            autoSelectBestDefaults()
        }
        .onChange(of: store.localSigningIdentities) { _, _ in
            autoSelectBestDefaults()
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
    }

    // MARK: - 1. Source IPA Selection

    private var sourceSelectionCard: some View {
        SurfaceCard(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeaderRow(
                    title: "第一步 · 选择待重签的 IPA 安装包",
                    subtitle: "支持拖入任意 .ipa，或直接选取当前体检包 / 最近历史产物，5 秒原生重签免重编",
                    icon: "signature"
                ) {
                    HStack(spacing: 8) {
                        Button {
                            chooseLocalIPA()
                        } label: {
                            Label("选择 IPA", systemImage: "doc.badge.plus")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        if let inspected = store.ipaInspection, inspected.ipaPath != sourceIPAPath {
                            Button("带入当前体检包") {
                                loadSourceIPA(at: inspected.ipaPath)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }

                if isScanningSource {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("正在解包剖析主应用、Frameworks 与 PlugIns 结构...")
                            .font(AppFont.secondary)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8)
                } else if let summary {
                    HStack(spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(store.accentPalette.color.opacity(0.14))
                                .frame(width: 46, height: 46)
                            Image(systemName: "shippingbox.fill")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(store.accentPalette.color)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(summary.appName)
                                    .font(AppFont.sectionTitle)
                                StatusPill(text: "v\(summary.version) (\(summary.buildNumber))", tint: .secondary)
                                StatusPill(text: summary.formattedFileSize, tint: .blue)
                                if !summary.extensions.isEmpty {
                                    StatusPill(text: "\(summary.extensions.count) 个扩展", tint: .purple)
                                }
                                if summary.frameworkCount + summary.dylibCount > 0 {
                                    StatusPill(text: "\(summary.frameworkCount + summary.dylibCount) 个动态库", tint: .teal)
                                }
                            }
                            Text("\(summary.bundleIdentifier) · \(summary.fileName)")
                                .font(AppFont.code(11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 8)
                    }
                    .padding(12)
                    .background(
                        colorScheme == .light ? Color.white.opacity(0.66) : Color.primary.opacity(0.04),
                        in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.09), lineWidth: AppStroke.hairline)
                    )
                } else {
                    VStack(spacing: 10) {
                        Text("将 .ipa 拖放到此处，或从最近构建产物一键选择")
                            .font(AppFont.secondary)
                            .foregroundStyle(.secondary)

                        let recentIPAs = store.buildHistory.filter {
                            store.fileAvailability.exists(atPath: $0.ipaPath)
                        }.prefix(3)
                        if !recentIPAs.isEmpty {
                            FlowLayout(spacing: 8) {
                                ForEach(Array(recentIPAs)) { rec in
                                    if let path = rec.ipaPath {
                                        Button {
                                            loadSourceIPA(at: path)
                                        } label: {
                                            Label("\(rec.ipaFileName) (\(rec.packagingType.shortTitle))", systemImage: "clock.arrow.circlepath")
                                                .font(AppFont.caption)
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                    }
                                }
                            }
                        }

                        if let err = scanError {
                            Text(err)
                                .font(AppFont.caption)
                                .foregroundStyle(.red)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                    .background(
                        RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                            .strokeBorder(
                                isDropTargeted ? Color.accentColor : Color.primary.opacity(0.14),
                                style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1, dash: [7, 5])
                            )
                    )
                }
            }
        }
    }

    // MARK: - 2. Certificate & Provisioning Profile Selection + Cryptographic Preflight

    private func signingConfigCard(summary: IPAResignBundleSummary) -> some View {
        SurfaceCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeaderRow(
                    title: "第二步 · 指定签名证书与描述文件",
                    subtitle: "自动核验证书 SHA-1 指纹是否包含在描述文件授权列表中，杜绝重签后无法安装",
                    icon: "checkmark.seal.fill"
                ) {
                    HStack(spacing: 8) {
                        Button {
                            Task { await store.refreshSigningAssets() }
                        } label: {
                            Label("刷新资产", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(store.isLoadingSigningAssets)

                        Button {
                            store.importGlobalProvisioningProfile()
                        } label: {
                            Label("导入描述文件", systemImage: "doc.badge.plus")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        Text("签名证书")
                            .font(AppFont.bodyMedium)
                            .frame(width: 82, alignment: .leading)
                        Picker("", selection: $selectedIdentitySHA1) {
                            Text("请选择本机有效代码签名证书...").tag("")
                            ForEach(store.localSigningIdentities) { cert in
                                Text("\(cert.name) (\(cert.sha1.prefix(8)))").tag(cert.sha1)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    HStack(spacing: 12) {
                        Text("主描述文件")
                            .font(AppFont.bodyMedium)
                            .frame(width: 82, alignment: .leading)
                        Picker("", selection: $selectedProfileUUID) {
                            Text("请选择目标 .mobileprovision...").tag("")
                            ForEach(validProfiles) { prof in
                                let badge = prof.isExpired ? "[已过期] " : "[\(prof.profileType.rawValue)] "
                                Text("\(badge)\(prof.name) · \(prof.appIDPattern)").tag(prof.uuid)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if !summary.extensions.isEmpty {
                        Divider()
                        VStack(alignment: .leading, spacing: 8) {
                            Text("嵌套扩展描述文件（\(summary.extensions.count) 个 .appex）")
                                .font(AppFont.caption)
                                .foregroundStyle(.secondary)
                            ForEach(summary.extensions) { ext in
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(ext.name)
                                            .font(AppFont.caption)
                                            .lineLimit(1)
                                        Text(ext.bundleIdentifier)
                                            .font(AppFont.code(10.5))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    .frame(width: 170, alignment: .leading)

                                    Picker("", selection: Binding(
                                        get: { extensionProfileUUIDs[ext.relativePath] ?? "" },
                                        set: { val in
                                            if val.isEmpty {
                                                extensionProfileUUIDs.removeValue(forKey: ext.relativePath)
                                            } else {
                                                extensionProfileUUIDs[ext.relativePath] = val
                                            }
                                        }
                                    )) {
                                        Text("回退使用主描述文件...").tag("")
                                        ForEach(validProfiles) { prof in
                                            Text("[\(prof.profileType.rawValue)] \(prof.name)").tag(prof.uuid)
                                        }
                                    }
                                    .labelsHidden()
                                    .pickerStyle(.menu)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                    }
                }

                // 实时前置合法性校验横幅
                if let preflight {
                    if let blocker = preflight.blockingReason {
                        HStack(alignment: .top, spacing: 9) {
                            Image(systemName: "xmark.octagon.fill")
                                .foregroundStyle(.red)
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(blocker)
                                    .font(AppFont.secondary)
                                    .foregroundStyle(.red)
                                    .fixedSize(horizontal: false, vertical: true)
                                if let exactBID = preflight.exactProfileBundleID,
                                   overrideBundleID != exactBID,
                                   exactBID != summary.bundleIdentifier {
                                    Button("一键填入描述文件 Bundle ID：\(exactBID)") {
                                        overrideBundleID = exactBID
                                        showMetadataOverrides = true
                                    }
                                    .buttonStyle(.link)
                                    .font(AppFont.caption)
                                }
                            }
                            Spacer()
                        }
                        .padding(10)
                        .background(Color.red.opacity(0.09), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                .strokeBorder(Color.red.opacity(0.24), lineWidth: AppStroke.hairline)
                        )
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark.shield.fill")
                                    .foregroundStyle(.green)
                                Text("证书公钥与描述文件密码学校验通过，可安全执行深度重签。")
                                    .font(AppFont.secondary)
                                    .foregroundStyle(.green)
                                Spacer()
                                if !preflight.entitlementKeys.isEmpty {
                                    StatusPill(text: "\(preflight.entitlementKeys.count) 项权限", tint: .green)
                                }
                            }
                            ForEach(preflight.warnings, id: \.self) { warn in
                                HStack(alignment: .top, spacing: 6) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.orange)
                                        .padding(.top, 2)
                                    Text(warn)
                                        .font(AppFont.captionRegular)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .padding(10)
                        .background(Color.green.opacity(0.09), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                .strokeBorder(Color.green.opacity(0.24), lineWidth: AppStroke.hairline)
                        )
                    }
                }
            }
        }
    }

    // MARK: - 3. Optional Metadata Overrides

    private func metadataOverridesCard(summary: IPAResignBundleSummary) -> some View {
        SurfaceCard(padding: 16) {
            DisclosureGroup(isExpanded: $showMetadataOverrides) {
                VStack(alignment: .leading, spacing: 10) {
                    Divider().padding(.top, 6)
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("覆写 Bundle ID（留空保持原值）")
                                .font(AppFont.caption)
                                .foregroundStyle(.secondary)
                            TextField(summary.bundleIdentifier, text: $overrideBundleID)
                                .textFieldStyle(.roundedBorder)
                                .font(AppFont.monoSmall)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("覆写应用显示名称")
                                .font(AppFont.caption)
                                .foregroundStyle(.secondary)
                            TextField(summary.appName, text: $overrideDisplayName)
                                .textFieldStyle(.roundedBorder)
                        }
                    }

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("覆写版本号（CFBundleShortVersionString）")
                                .font(AppFont.caption)
                                .foregroundStyle(.secondary)
                            TextField(summary.version, text: $overrideVersion)
                                .textFieldStyle(.roundedBorder)
                                .font(AppFont.monoSmall)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("覆写 Build 号（CFBundleVersion）")
                                .font(AppFont.caption)
                                .foregroundStyle(.secondary)
                            TextField(summary.buildNumber, text: $overrideBuildNumber)
                                .textFieldStyle(.roundedBorder)
                                .font(AppFont.monoSmall)
                        }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "slider.horizontal.3")
                        .foregroundStyle(store.accentPalette.color)
                    Text("可选：覆写 Bundle ID / 应用名称 / 版本号")
                        .font(AppFont.bodyMedium)
                    Spacer()
                    if !overrideBundleID.isEmpty || !overrideDisplayName.isEmpty || !overrideVersion.isEmpty || !overrideBuildNumber.isEmpty {
                        StatusPill(text: "已启用覆写", tint: .accentColor)
                    }
                }
            }
        }
    }

    // MARK: - 4. Execute & Result

    private func executionAndResultCard(summary: IPAResignBundleSummary) -> some View {
        SurfaceCard(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Button {
                        startResign(summary: summary)
                    } label: {
                        HStack(spacing: 7) {
                            if isResigning {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "checkmark.seal.fill")
                            }
                            Text(isResigning ? "正在递归重签并严格验签..." : "开始深度重签")
                                .font(AppFont.ui(13.5, weight: .semibold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(isResigning || preflight?.canResign != true)

                    Text("产物自动输出至沙盒目录 Resigned/，绝不覆盖原始 IPA")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                    Spacer()
                }

                if let err = resignError {
                    Text(err)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(.red)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
                }

                if let result = resignResult {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 18))
                                .foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("重签成功并已通过 codesign --verify --deep --strict 严格验签")
                                    .font(AppFont.bodySemibold)
                                    .foregroundStyle(.green)
                                Text("\(result.fileName) · \(result.formattedFileSize) · 已签 \(result.signedComponentCount) 个组件 · 耗时 \(String(format: "%.1f", result.durationSeconds))s")
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }

                        FlowLayout(spacing: 8) {
                            if selectedProfile?.profileType != .appStore {
                                Button {
                                    installTarget = DeviceInstallTarget(
                                        ipaPath: result.outputIPAPath,
                                        displayName: result.fileName,
                                        isAppStoreBuild: false
                                    )
                                } label: {
                                    Label("安装真机", systemImage: "iphone.and.arrow.forward")
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }

                            Button {
                                store.inspectIPA(at: result.outputIPAPath)
                            } label: {
                                Label("体检复查", systemImage: "magnifyingglass.circle")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button {
                                store.exportIPA(at: result.outputIPAPath)
                            } label: {
                                Label("导出 IPA", systemImage: "square.and.arrow.up")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: result.outputIPAPath)])
                            } label: {
                                Label("在 Finder 中显示", systemImage: "folder")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .padding(12)
                    .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                            .strokeBorder(Color.green.opacity(0.24), lineWidth: AppStroke.hairline)
                    )
                }

                if !resignLogs.isEmpty {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(resignLogs.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(AppFont.monoSmall)
                                    .foregroundStyle(line.hasPrefix("✅") ? Color.green : Color.secondary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(10)
                    }
                    .frame(maxHeight: 160)
                    .background(
                        colorScheme == .light ? Color.white.opacity(0.65) : Color.primary.opacity(0.04),
                        in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: AppStroke.hairline)
                    )
                }
            }
        }
    }

    // MARK: - Actions

    private func bootstrapInitialState() {
        if store.localSigningIdentities.isEmpty || store.localProvisioningProfiles.isEmpty {
            Task {
                await store.refreshSigningAssets()
                autoSelectBestDefaults()
            }
        } else {
            autoSelectBestDefaults()
        }

        if let pending = store.pendingResignIPAPath, !pending.isEmpty {
            store.pendingResignIPAPath = nil
            loadSourceIPA(at: pending)
        } else if sourceIPAPath.isEmpty, let inspected = store.ipaInspection {
            loadSourceIPA(at: inspected.ipaPath)
        }
    }

    private func autoSelectBestDefaults() {
        if selectedIdentitySHA1.isEmpty, let firstCert = store.localSigningIdentities.first {
            selectedIdentitySHA1 = firstCert.sha1
        }
        if selectedProfileUUID.isEmpty, let bestProf = validProfiles.first(where: { !$0.isExpired }) {
            selectedProfileUUID = bestProf.uuid
        }
        runPreflight()
    }

    private func loadSourceIPA(at path: String) {
        sourceIPAPath = path
        isScanningSource = true
        scanError = nil
        resignResult = nil
        resignError = nil
        resignLogs = []
        extensionProfileUUIDs = [:]

        Task {
            do {
                let parsed = try await IPAResignService.inspectBundle(at: path)
                self.summary = parsed
                self.isScanningSource = false
                if let matched = self.validProfiles.first(where: { !$0.isExpired && $0.matches(bundleIdentifier: parsed.bundleIdentifier) }) {
                    self.selectedProfileUUID = matched.uuid
                }
                self.autoSelectBestDefaults()
                self.runPreflight()
            } catch {
                self.isScanningSource = false
                self.scanError = error.localizedDescription
            }
        }
    }

    private func runPreflight() {
        preflightTask?.cancel()
        guard let summary else {
            preflight = nil
            return
        }
        var extMap: [String: ProvisioningProfileInfo] = [:]
        for (relPath, uuid) in extensionProfileUUIDs {
            if let prof = store.localProvisioningProfiles.first(where: { $0.uuid == uuid }) {
                extMap[relPath] = prof
            }
        }
        let identity = selectedIdentity
        let profile = selectedProfile
        let bid = overrideBundleID

        preflightTask = Task {
            let result = await IPAResignService.preflightCheck(
                summary: summary,
                signingIdentity: identity,
                mainProfile: profile,
                overrideBundleID: bid,
                extensionProfiles: extMap
            )
            guard !Task.isCancelled else { return }
            self.preflight = result
        }
    }

    private func startResign(summary: IPAResignBundleSummary) {
        guard let identity = selectedIdentity, let profile = selectedProfile else { return }
        isResigning = true
        resignError = nil
        resignResult = nil
        resignLogs = []

        var extMap: [String: ProvisioningProfileInfo] = [:]
        for (relPath, uuid) in extensionProfileUUIDs {
            if let prof = store.localProvisioningProfiles.first(where: { $0.uuid == uuid }) {
                extMap[relPath] = prof
            }
        }

        let stem = URL(fileURLWithPath: summary.sourceIPAPath).deletingPathExtension().lastPathComponent
        let stamp = Int(Date().timeIntervalSince1970)
        let resignedDir = URL(fileURLWithPath: ProjectScanner.managedArchivesRootDirectory())
            .appendingPathComponent("Resigned")
        let outPath = resignedDir.appendingPathComponent("\(stem)_resigned_\(stamp).ipa").path

        let req = IPAResignRequest(
            sourceIPAPath: summary.sourceIPAPath,
            outputIPAPath: outPath,
            signingIdentity: identity,
            mainProfile: profile,
            extensionProfiles: extMap,
            overrideBundleID: overrideBundleID,
            overrideDisplayName: overrideDisplayName,
            overrideVersion: overrideVersion,
            overrideBuildNumber: overrideBuildNumber
        )

        Task {
            do {
                let res = try await IPAResignService.resign(request: req) { line in
                    Task { @MainActor in
                        resignLogs.append(line)
                    }
                }
                self.isResigning = false
                self.resignResult = res
                self.store.fileAvailability.setKnown(true, forPath: res.outputIPAPath)
                self.store.showToast("✅ 重签成功：\(res.fileName)")
            } catch {
                self.isResigning = false
                self.resignError = error.localizedDescription
                self.store.showToast("重签失败：\(error.localizedDescription)", isError: true)
            }
        }
    }

    private func chooseLocalIPA() {
        let panel = NSOpenPanel()
        panel.title = "选择待重签的 IPA 安装包"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "ipa") ?? .archive]
        if panel.runModal() == .OK, let url = panel.url {
            loadSourceIPA(at: url.path)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    guard let data = item as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil),
                          url.pathExtension.lowercased() == "ipa" else { return }
                    Task { @MainActor in
                        loadSourceIPA(at: url.path)
                    }
                }
                return true
            }
        }
        return false
    }
}
