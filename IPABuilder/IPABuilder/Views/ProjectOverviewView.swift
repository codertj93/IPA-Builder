import SwiftUI
import AppKit

struct ProjectOverviewView: View {
    @Bindable var store: AppStore
    let project: IOSProjectRecord
    @Environment(\.colorScheme) private var colorScheme

    @State private var versionDraft: SheetDraft<VersionFields>?

    private struct VersionFields {
        let projectID: UUID
        var version: String
        var build: String
    }
    @State private var showAllQuerySchemes = false
    @State private var inspectingProfile: ProvisioningProfileInfo?
    @State private var showBranchSwitcher = false

    private var readiness: BuildReadinessReport {
        store.readinessReport(for: project)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let scan = project.lastScan {
                    heroHeaderCard(scan: scan)
                    overviewMetricsStripCard(scan: scan)
                    readinessAndSigningCard(scan: scan)
                    projectStructureAndEcosystemCard(scan: scan)

                    if scan.entitlements.hasAnyDiscoverableConfig || scan.infoPlist.hasAnyDiscoverableConfig {
                        dynamicCapabilitiesAndPlistCard(scan: scan)
                    }

                    if scan.gitInfo.isGitRepo {
                        gitHistoryCard(scan: scan)
                    }
                } else {
                    ProjectScanSkeletonView(projectPath: project.rootPath)
                }
            }
            .padding(22)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(item: $versionDraft) { draft in
            versionEditorSheet(draft)
                .environment(\.colorScheme, store.resolvedColorScheme)
                .preferredColorScheme(store.resolvedColorScheme)
        }
        .sheet(item: $inspectingProfile) { profile in
            profileDetailSheet(profile)
                .environment(\.colorScheme, store.resolvedColorScheme)
                .preferredColorScheme(store.resolvedColorScheme)
        }
        .sheet(isPresented: $showBranchSwitcher) {
            GitBranchSwitcherSheet(store: store, project: project)
        }
    }

    // MARK: - Hero Header Card

    private func heroHeaderCard(scan: ProjectScanResult) -> some View {
        let readinessTint: Color = {
            switch readiness.status {
            case .ready: return .green
            case .readyWithWarnings: return .orange
            case .blocked: return .red
            }
        }()

        return SurfaceCard(padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 18) {
                    ProjectAppIconView(
                        iconPath: scan.appIconPath,
                        fallbackTitle: scan.effectiveDisplayName,
                        size: 68
                    )

                    VStack(alignment: .leading, spacing: 7) {
                        Text(scan.effectiveDisplayName)
                            .font(AppFont.heroTitle)
                            .lineLimit(1)
                            .help(scan.effectiveDisplayName)

                        FlowLayout(spacing: 7) {
                            StatusPill(text: scan.dependencyStatus.techStack.title, icon: scan.dependencyStatus.techStack.iconName, tint: .indigo)
                            if !scan.marketingVersion.isEmpty {
                                StatusPill(text: "v\(scan.marketingVersion) (\(scan.buildNumber))", icon: "tag.fill", tint: .accentColor)
                            }
                            StatusPill(
                                text: readiness.status.title,
                                icon: readiness.canBuild ? "checkmark.shield.fill" : "exclamationmark.shield.fill",
                                tint: readinessTint
                            )
                            if !scan.deploymentTarget.isEmpty {
                                StatusPill(text: "iOS \(scan.deploymentTarget)+", icon: "iphone", tint: .teal)
                            }
                            if !scan.swiftVersion.isEmpty {
                                StatusPill(text: "Swift \(scan.swiftVersion)", icon: "swift", tint: .orange)
                            }
                            if let gen = scan.projectGeneratorKind, !gen.isEmpty {
                                StatusPill(text: gen, icon: "wand.and.stars", tint: .purple)
                            }
                            if !scan.extensionTargets.isEmpty {
                                StatusPill(text: "\(scan.extensionTargets.count) 个扩展", icon: "puzzlepiece.extension.fill", tint: .blue)
                            }
                        }

                        HStack(spacing: 10) {
                            if !scan.bundleIdentifier.isEmpty {
                                Button {
                                    ClipboardHelper.copy(scan.bundleIdentifier)
                                    store.showToast("已复制 Bundle ID：\(scan.bundleIdentifier)")
                                } label: {
                                    Label(scan.bundleIdentifier, systemImage: "doc.on.doc")
                                        .font(AppFont.mono)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("点击复制 Bundle ID")
                            }

                            if !scan.buildContainerDescription.isEmpty {
                                if !scan.bundleIdentifier.isEmpty { Text("·").foregroundStyle(.tertiary) }
                                Text(scan.buildContainerDescription)
                                    .font(AppFont.secondary)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Spacer(minLength: 12)

                    Button {
                        store.navigate(to: .build)
                    } label: {
                        Label("前往打包", systemImage: "shippingbox.fill")
                            .font(AppFont.ui(13.5, weight: .semibold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                    }
                    .buttonStyle(TactilePrimaryButtonStyle(accent: store.accentPalette.color))
                    .fixedSize()
                }

                Divider()

                // 开发者高频快捷操作栏（路径 + Xcode / 终端 / Finder / 版本修改）
                HStack(spacing: 10) {
                    Text(scan.projectRootPath)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer()

                    Button {
                        store.openInXcode(project: project)
                    } label: {
                        Label("Xcode", systemImage: "hammer")
                            .font(AppFont.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        store.openInTerminal(path: scan.projectRootPath)
                    } label: {
                        Label("终端", systemImage: "terminal")
                            .font(AppFont.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: scan.projectRootPath)
                    } label: {
                        Label("Finder", systemImage: "folder")
                            .font(AppFont.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if scan.availableContainers.count > 1 {
                        Menu {
                            ForEach(scan.availableContainers) { candidate in
                                let isActive = (candidate.path == scan.workspacePath) || (scan.workspacePath == nil && candidate.path == scan.xcodeprojPath)
                                Button {
                                    Task { await store.selectContainer(for: project.id, containerPath: candidate.path) }
                                } label: {
                                    Label(
                                        candidate.name,
                                        systemImage: isActive ? "checkmark" : (candidate.isWorkspace ? "square.stack.3d.up" : "hammer")
                                    )
                                }
                            }
                        } label: {
                            Label("切换容器", systemImage: "square.stack.3d.up")
                                .font(AppFont.caption)
                        }
                        .menuStyle(.borderedButton)
                        .controlSize(.small)
                        .help("该仓库包含 \(scan.availableContainers.count) 个工程容器，点击可切换扫描与编译目标")
                    }

                    if scan.gitInfo.isGitRepo {
                        Button {
                            showBranchSwitcher = true
                        } label: {
                            Label("切换分支", systemImage: "arrow.triangle.branch")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("当前分支：\(scan.gitInfo.currentBranch) · 点击切换 Git 分支")
                    }

                    if scan.xcodeprojPath != nil || !scan.infoPlist.path.isEmpty {
                        Button {
                            versionDraft = SheetDraft(VersionFields(projectID: project.id, version: scan.marketingVersion, build: scan.buildNumber))
                        } label: {
                            Label("修改版本", systemImage: "pencil")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
            .background {
                AppIconAmbientGlow(iconPath: scan.appIconPath, fallbackAccent: store.accentPalette.color)
                    .padding(-20)
            }
        }
    }

    // MARK: - 4-Column Symmetrical KPI Strip

    private func overviewMetricsStripCard(scan: ProjectScanResult) -> some View {
        let dep = scan.dependencyStatus
        return LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: 14),
                GridItem(.flexible(), spacing: 14),
                GridItem(.flexible(), spacing: 14),
                GridItem(.flexible(), spacing: 14)
            ],
            spacing: 14
        ) {
            overviewBentoMetricTile(
                label: "Schemes",
                value: "\(scan.primarySchemes.count)",
                badge: scan.configurations.contains(where: { $0.lowercased().contains("release") }) ? "Release 就绪" : "\(scan.configurations.count) 配置",
                tint: store.accentPalette.readableForeground(for: colorScheme)
            )
            overviewBentoMetricTile(
                label: "Targets",
                value: "\(max(1, scan.targets.count))",
                badge: !scan.extensionTargets.isEmpty ? "含 \(scan.extensionTargets.count) 扩展" : (scan.targets.count > 1 ? "多 Target" : "主应用"),
                tint: colorScheme == .dark ? Color(red: 0.72, green: 0.62, blue: 1.0) : .indigo
            )
            overviewBentoMetricTile(
                label: "CocoaPods",
                value: dep.usesCocoaPods ? "\(dep.podCount)" : "—",
                badge: dep.usesCocoaPods ? (dep.cocoaPodsHealth == .healthy ? "已同步" : "待更新") : "未集成",
                tint: dep.usesCocoaPods ? (dep.cocoaPodsHealth == .healthy ? .green : .orange) : .secondary
            )
            overviewBentoMetricTile(
                label: "SwiftPM",
                value: dep.usesSPM ? "\(max(1, dep.spmPackageNames.count))" : "—",
                badge: dep.usesSPM ? "Package.resolved" : "未集成",
                tint: dep.usesSPM ? .orange : .secondary
            )
        }
    }

    // MARK: - Card 1: 动态就绪度诊断与签名详情（全宽对称布局，零空缺留白）

    private func readinessAndSigningCard(scan: ProjectScanResult) -> some View {
        let validProfiles = scan.matchedProfiles.filter { !$0.isExpired }

        return SurfaceCard {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeaderRow(
                    title: "打包就绪度与签名状态",
                    subtitle: "依赖与签名环境体检，点击描述文件可查看详情",
                    icon: "checkmark.seal.fill"
                ) {
                    StatusPill(text: project.signingMode.shortTitle, tint: .accentColor)
                }

                Divider()

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 10),
                        GridItem(.flexible(), spacing: 10)
                    ],
                    spacing: 10
                ) {
                    ForEach(readiness.items) { item in
                        HStack(alignment: .top, spacing: 10) {
                            StudioStatusMedallion(severity: item.severity, size: 22)
                                .padding(.top, 1)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title)
                                    .font(AppFont.bodySemibold)
                                Text(item.detail)
                                    .font(AppFont.secondary)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            Spacer(minLength: 6)

                            if let action = item.quickAction {
                                Button(labelForQuickAction(action)) {
                                    store.performQuickAction(action, for: project.id)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(store.repairingProjectIDs.contains(project.id))
                            }
                        }
                        .padding(11)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background {
                            ZStack {
                                if colorScheme == .light {
                                    RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                                        .fill(Color.white.opacity(0.56))
                                }
                                RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                                    .fill(colorForSeverity(item.severity).opacity(item.severity == .passed ? (colorScheme == .light ? 0.075 : 0.045) : (colorScheme == .light ? 0.11 : 0.085)))
                            }
                        }
                        .overlay(
                            RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                                .strokeBorder(colorForSeverity(item.severity).opacity(item.severity == .passed ? (colorScheme == .light ? 0.22 : 0.12) : (colorScheme == .light ? 0.28 : 0.22)), lineWidth: AppStroke.hairline)
                        )
                    }
                }

                if let team = scan.matchedXcodeTeam {
                    HStack(spacing: 8) {
                        Image(systemName: "person.badge.shield.checkmark.fill")
                            .foregroundStyle(team.isPaidDeveloperAccount ? .green : .orange)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Xcode 已登录开发者团队：\(team.teamName)")
                                .font(AppFont.bodyMedium)
                                .lineLimit(1)
                                .help(team.teamName)
                            Text("\(team.teamType) · \(team.isPaidDeveloperAccount ? "支持自动托管云端签名 (Dev / Ad-Hoc / TestFlight)" : "个人免费调试账号（仅支持 Development）")")
                                .font(AppFont.captionRegular)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(10)
                    .background((team.isPaidDeveloperAccount ? Color.green : Color.orange).opacity(0.08), in: RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                            .strokeBorder((team.isPaidDeveloperAccount ? Color.green : Color.orange).opacity(0.20), lineWidth: AppStroke.hairline)
                    )
                }

                if !scan.developmentTeam.isEmpty || !scan.signingIdentities.isEmpty || !scan.matchedProfiles.isEmpty {
                    Divider()
                    HStack(alignment: .top, spacing: 18) {
                        if !scan.developmentTeam.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Team ID").font(AppFont.captionRegular).foregroundStyle(.secondary).lineLimit(1)
                                Text(scan.developmentTeam).font(AppFont.mono).lineLimit(1)
                            }
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        if !scan.codeSignStyle.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("签名模式").font(AppFont.captionRegular).foregroundStyle(.secondary).lineLimit(1)
                                Text(scan.codeSignStyle).font(AppFont.bodySemibold).lineLimit(1)
                            }
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        if !scan.signingIdentities.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("本机证书").font(AppFont.captionRegular).foregroundStyle(.secondary).lineLimit(1)
                                Text("\(scan.signingIdentities.count) 个有效").font(AppFont.bodySemibold).lineLimit(1)
                            }
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        if !validProfiles.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("描述文件").font(AppFont.captionRegular).foregroundStyle(.secondary).lineLimit(1)
                                Text("\(validProfiles.count) 个有效").font(AppFont.bodySemibold).lineLimit(1)
                            }
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        Spacer(minLength: 0)
                    }
                }

                if !scan.matchedProfiles.isEmpty {
                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: 10),
                            GridItem(.flexible(), spacing: 10)
                        ],
                        spacing: 8
                    ) {
                        ForEach(scan.matchedProfiles.prefix(6)) { prof in
                            Button {
                                inspectingProfile = prof
                            } label: {
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(prof.isExpired ? Color.red : Color.green)
                                        .frame(width: 7, height: 7)
                                    Text(prof.name)
                                        .font(AppFont.bodyMedium)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(prof.profileType.rawValue)
                                        .font(AppFont.caption)
                                        .foregroundStyle(Color.accentColor)
                                    if let days = prof.daysUntilExpiration {
                                        Text(prof.isExpired ? "已过期" : "剩 \(days) 天")
                                            .font(AppFont.captionRegular)
                                            .foregroundStyle(prof.isExpired ? .red : (days <= 14 ? .orange : .secondary))
                                    }
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7.5)
                                .hoverHighlight(cornerRadius: AppRadius.input)
                                .background(
                                    ElevatedInnerWellBackground(cornerRadius: AppRadius.input)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                        .strokeBorder(colorScheme == .light ? Color(red: 0.08, green: 0.15, blue: 0.30).opacity(0.11) : Color.primary.opacity(0.07), lineWidth: AppStroke.hairline)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    // MARK: - Card 2: 工程编译结构与已集成生态（全宽对称排布，彻底消除右侧空洞）

    /// 结构信息的分组行：一行标题 + 一行可换行的 chip。
    ///
    /// 每组独占整行宽度，标题永远单行，chip 在该行内自由换行。
    @ViewBuilder
    private func structureChipGroup<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(AppFont.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func projectStructureAndEcosystemCard(scan: ProjectScanResult) -> some View {
        let dep = scan.dependencyStatus

        return SurfaceCard {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeaderRow(
                    title: "工程结构与已集成生态",
                    subtitle: "Schemes、构建配置、依赖管理与扩展组件明细",
                    icon: "square.stack.3d.up.fill"
                )

                Divider()

                // 结构信息统一纵向分组：Schemes / 构建配置 / Targets 各占一行。
                // 并排双列会让固定标签因列宽不足折行，也让下方的分组标签被上方 chip 行挤压，
                // 纵向排列后每组都拿到完整可用宽度，节奏与下方「依赖与集成组件」一致。
                if !scan.primarySchemes.isEmpty {
                    structureChipGroup("主工程 Schemes") {
                        FlowChipWrap(items: scan.primarySchemes) { s in
                            StatusPill(text: s, icon: "hammer", tint: .teal)
                        }
                    }
                }

                if !scan.configurations.isEmpty {
                    structureChipGroup("Build Configurations") {
                        FlowChipWrap(items: scan.configurations) { cfg in
                            StatusPill(
                                text: cfg,
                                icon: "gearshape",
                                tint: cfg.lowercased().contains("release") ? .indigo : .blue
                            )
                        }
                    }
                }

                if scan.targets.count > 1 {
                    structureChipGroup("Targets / Extensions (\(scan.targets.count))") {
                        FlowChipWrap(items: scan.targets) { t in
                            StatusPill(text: t, icon: "target", tint: .purple)
                        }
                    }
                }

                if scan.iosProjectDirectory != scan.projectRootPath {
                    HStack(spacing: 6) {
                        Image(systemName: "folder")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Text("iOS 子目录：\(scan.iosProjectDirectory)")
                            .font(AppFont.monoSmall)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                if dep.hasAnyEcosystemIntegration || !scan.discoveredP8Paths.isEmpty {
                    Divider()

                    VStack(alignment: .leading, spacing: 10) {
                        Text("已识别依赖与集成组件")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)

                        FlowLayout(spacing: 7) {
                            if dep.techStack == .flutter {
                                StatusPill(
                                    text: dep.flutterVersionHint.map { "Flutter (\($0))" } ?? "Flutter",
                                    icon: "wind",
                                    tint: .cyan
                                )
                            }
                            if dep.techStack == .reactNative {
                                StatusPill(
                                    text: dep.reactNativeVersion.map { "React Native \($0)" } ?? "React Native",
                                    icon: "atom",
                                    tint: .blue
                                )
                            }
                            if dep.usesCocoaPods {
                                StatusPill(
                                    text: "CocoaPods · \(dep.podCount) Pods",
                                    icon: "cube.fill",
                                    tint: dep.cocoaPodsHealth == .healthy ? .green : .orange
                                )
                            }
                            if dep.usesSPM {
                                StatusPill(
                                    text: dep.spmPackageNames.isEmpty ? "SwiftPM" : "SwiftPM · \(dep.spmPackageNames.count)",
                                    icon: "swift",
                                    tint: .orange
                                )
                            }
                            if dep.usesCarthage {
                                StatusPill(text: "Carthage", icon: "shippingbox", tint: .brown)
                            }
                            if dep.usesFastlane {
                                StatusPill(
                                    text: dep.fastlaneLanes.isEmpty ? "Fastlane" : "Fastlane · \(dep.fastlaneLanes.count) Lanes",
                                    icon: "bolt.fill",
                                    tint: .purple
                                )
                            }
                            if !scan.discoveredP8Paths.isEmpty {
                                StatusPill(
                                    text: "ASC API Key (.p8 ×\(scan.discoveredP8Paths.count))",
                                    icon: "key.fill",
                                    tint: .indigo
                                )
                            }
                        }

                        if !dep.fastlaneLanes.isEmpty {
                            HStack(spacing: 6) {
                                Text("Fastlane Lanes:")
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.secondary)
                                Text(dep.fastlaneLanes.joined(separator: ", "))
                                    .font(AppFont.monoSmall)
                                    .lineLimit(1)
                            }
                        }

                        if !dep.spmPackageNames.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Swift Packages (\(dep.spmPackageNames.count))")
                                    .font(AppFont.caption)
                                    .foregroundStyle(.secondary)
                                FlowChipWrap(items: Array(dep.spmPackageNames.prefix(16))) { pkg in
                                    StatusPill(text: pkg, tint: .blue)
                                }
                            }
                        }

                        if !dep.localFrameworks.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("本地嵌入 Frameworks / SDKs (\(dep.localFrameworks.count))")
                                    .font(AppFont.caption)
                                    .foregroundStyle(.secondary)
                                FlowChipWrap(items: Array(dep.localFrameworks.prefix(16))) { fw in
                                    StatusPill(text: fw, tint: .secondary)
                                }
                            }
                        }
                    }
                }

                if !scan.extensionTargets.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        Text("App Extensions / 伴生 Target (\(scan.extensionTargets.count))")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)

                        LazyVGrid(
                            columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                            spacing: 8
                        ) {
                            ForEach(scan.extensionTargets) { ext in
                                HStack(spacing: 8) {
                                    Image(systemName: "puzzlepiece.extension.fill")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.blue)
                                    VStack(alignment: .leading, spacing: 1.5) {
                                        HStack(spacing: 6) {
                                            Text(ext.name)
                                                .font(AppFont.bodyMedium)
                                                .lineLimit(1)
                                            StatusPill(text: ext.kindLabel, tint: .blue)
                                        }
                                        Text(ext.bundleIdentifier)
                                            .font(AppFont.monoSmall)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(ElevatedInnerWellBackground(cornerRadius: AppRadius.input))
                                .overlay(
                                    RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                        .strokeBorder(colorScheme == .light ? Color(red: 0.08, green: 0.15, blue: 0.30).opacity(0.11) : Color.primary.opacity(0.07), lineWidth: AppStroke.hairline)
                                )
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    // MARK: - Card 3: 动态应用能力与 Info.plist 配置

    private func dynamicCapabilitiesAndPlistCard(scan: ProjectScanResult) -> some View {
        let info = scan.infoPlist
        let ent = scan.entitlements

        return SurfaceCard {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeaderRow(
                    title: "已配置系统能力与 Info.plist 明细",
                    subtitle: scan.usesGeneratedInfoPlist
                        ? "已自动兼容现代 Xcode 生成式 Info.plist（INFOPLIST_KEY_*）"
                        : "动态呈现该工程实际声明的权限、能力、路由与运行策略",
                    icon: "lock.shield.fill"
                ) {
                    if scan.usesGeneratedInfoPlist {
                        StatusPill(text: "生成式 Info.plist", tint: .teal)
                    }
                }

                Divider()

                let policyBadges = buildPolicyBadges(info: info)
                if !policyBadges.isEmpty {
                    FlowLayout(spacing: 7) {
                        ForEach(policyBadges, id: \.text) { badge in
                            StatusPill(text: badge.text, icon: badge.icon, tint: badge.tint)
                        }
                    }
                }

                if ent.hasAnyDiscoverableConfig {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Entitlements 系统能力")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                        FlowChipWrap(items: ent.capabilities) { cap in
                            StatusPill(text: cap, icon: "checkmark.seal", tint: .green)
                        }
                        if !ent.associatedDomains.isEmpty {
                            FlowChipWrap(items: ent.associatedDomains) { domain in
                                StatusPill(text: domain, icon: "link", tint: .indigo)
                            }
                            UniversalLinksInlineVerifierCard(
                                associatedDomains: ent.associatedDomains,
                                expectedAppID: {
                                    if !scan.developmentTeam.isEmpty && !scan.bundleIdentifier.isEmpty {
                                        return "\(scan.developmentTeam).\(scan.bundleIdentifier)"
                                    }
                                    return scan.bundleIdentifier
                                }()
                            )
                        }
                        if !ent.appGroups.isEmpty {
                            FlowChipWrap(items: ent.appGroups) { group in
                                StatusPill(text: group, icon: "square.grid.2x2", tint: .teal)
                            }
                        }
                    }
                }

                if !info.privacyPermissions.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("隐私权限声明 (\(info.privacyPermissions.count))")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                        FlowChipWrap(items: info.privacyPermissions) { perm in
                            StatusPill(text: perm, icon: "hand.raised.fill", tint: .blue)
                        }
                    }
                }

                if !info.backgroundModes.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("后台运行模式 (\(info.backgroundModes.count))")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                        FlowChipWrap(items: info.backgroundModes) { mode in
                            StatusPill(text: mode, icon: "waveform.path.ecg", tint: .purple)
                        }
                    }
                }

                if !info.urlSchemes.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("注册 URL Schemes (\(info.urlSchemes.count))")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                        FlowChipWrap(items: info.urlSchemes) { scheme in
                            StatusPill(text: "\(scheme)://", tint: .indigo)
                        }
                    }
                }

                if !info.applicationQueriesSchemes.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text("白名单跳转 Schemes (\(info.applicationQueriesSchemes.count))")
                                .font(AppFont.caption)
                                .foregroundStyle(.secondary)
                            if info.applicationQueriesSchemes.count > 12 {
                                Button(showAllQuerySchemes ? "收起" : "展开全部") {
                                    showAllQuerySchemes.toggle()
                                }
                                .buttonStyle(.link)
                                .font(AppFont.caption)
                            }
                        }
                        let shown = showAllQuerySchemes ? info.applicationQueriesSchemes : Array(info.applicationQueriesSchemes.prefix(12))
                        FlowChipWrap(items: shown) { qs in
                            StatusPill(text: qs, tint: .secondary)
                        }
                    }
                }

                if !info.supportedOrientations.isEmpty || !info.requiredDeviceCapabilities.isEmpty {
                    HStack(alignment: .top, spacing: 24) {
                        if !info.supportedOrientations.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("支持屏幕方向")
                                    .font(AppFont.caption)
                                    .foregroundStyle(.secondary)
                                FlowChipWrap(items: info.supportedOrientations) { ori in
                                    StatusPill(text: ori, icon: "rotate.right", tint: .teal)
                                }
                            }
                        }
                        if !info.requiredDeviceCapabilities.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("设备能力要求")
                                    .font(AppFont.caption)
                                    .foregroundStyle(.secondary)
                                FlowChipWrap(items: info.requiredDeviceCapabilities) { cap in
                                    StatusPill(text: cap, icon: "cpu", tint: .secondary)
                                }
                            }
                        }
                        Spacer()
                    }
                }
            }
        }
    }

    private struct PolicyBadge {
        let text: String
        let icon: String
        let tint: Color
    }

    private func buildPolicyBadges(info: InfoPlistSummary) -> [PolicyBadge] {
        var badges: [PolicyBadge] = []
        if let allowHTTP = info.allowsArbitraryLoads {
            badges.append(PolicyBadge(
                text: allowHTTP ? "ATS 允许 HTTP 明文" : "ATS 严格 HTTPS",
                icon: allowHTTP ? "network.badge.shield.half.filled" : "lock.fill",
                tint: allowHTTP ? .orange : .green
            ))
        }
        if let style = info.userInterfaceStyle {
            badges.append(PolicyBadge(text: "界面模式：\(style)", icon: "circle.lefthalf.filled", tint: .indigo))
        }
        if let enc = info.usesNonExemptEncryption {
            badges.append(PolicyBadge(
                text: enc ? "含非豁免加密" : "免出口合规加密声明",
                icon: "checkmark.shield",
                tint: enc ? .orange : .green
            ))
        }
        if info.supportsSceneManifest {
            badges.append(PolicyBadge(text: "Scene 生命周期", icon: "macwindow.on.rectangle", tint: .blue))
        }
        if let region = info.developmentRegion {
            badges.append(PolicyBadge(text: "默认语言区：\(region)", icon: "globe", tint: .secondary))
        }
        return badges
    }

    // MARK: - Card 4: Git 仓库与近期提交记录

    private func gitHistoryCard(scan: ProjectScanResult) -> some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 13) {
                SectionHeaderRow(
                    title: "Git 仓库与近期提交记录",
                    subtitle: scan.gitInfo.remoteURL.isEmpty ? nil : scan.gitInfo.remoteURL,
                    icon: "arrow.triangle.branch"
                ) {
                    HStack(spacing: 7) {
                        Button {
                            showBranchSwitcher = true
                        } label: {
                            Label("切换分支", systemImage: "arrow.triangle.branch")
                                .font(AppFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            Task { _ = await store.refreshGitStatus(for: project.id, fetchRemote: true) }
                        } label: {
                            if store.isOperatingGit {
                                ProgressView().controlSize(.mini)
                            } else {
                                Label("检查远程", systemImage: "arrow.triangle.2.circlepath")
                                    .font(AppFont.caption)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(store.isOperatingGit)

                        if scan.gitInfo.behindCount > 0 {
                            Button {
                                Task { _ = await store.pullLatestGit(for: project.id) }
                            } label: {
                                Label("拉取 (\(scan.gitInfo.behindCount))", systemImage: "arrow.down.to.line")
                                    .font(AppFont.caption)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(store.isOperatingGit || scan.gitInfo.hasUncommittedChanges)
                            .help(scan.gitInfo.hasUncommittedChanges ? "工作区有未提交修改，请先提交或暂存后再拉取" : "安全快进拉取远端最新代码")
                        }

                        if !scan.gitInfo.recentCommits.isEmpty {
                            Button("生成日志") {
                                store.changelogDraft = scan.gitInfo.recentCommits.prefix(5).joined(separator: "\n")
                                store.navigate(to: .build)
                                store.showToast("已将最近 5 条提交填入打包更新日志")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .fixedSize()
                }

                FlowLayout(spacing: 7) {
                    if !scan.gitInfo.currentBranch.isEmpty {
                        StatusPill(text: scan.gitInfo.currentBranch, icon: "arrow.triangle.branch", tint: .accentColor)
                    }
                    if !scan.gitInfo.latestTag.isEmpty {
                        StatusPill(text: scan.gitInfo.latestTag, icon: "tag", tint: .purple)
                    }
                    if scan.gitInfo.hasUncommittedChanges {
                        StatusPill(text: "\(scan.gitInfo.modifiedFileCount) 处未提交", icon: "pencil.circle", tint: .orange)
                    } else {
                        StatusPill(text: "工作区干净", icon: "checkmark.circle", tint: .green)
                    }
                    if scan.gitInfo.behindCount > 0 {
                        StatusPill(text: "落后远端 \(scan.gitInfo.behindCount) 提交（未拉取）", icon: "arrow.down.circle.fill", tint: .red)
                    }
                    if scan.gitInfo.aheadCount > 0 {
                        StatusPill(text: "领先 \(scan.gitInfo.aheadCount) 提交", icon: "arrow.up.circle", tint: .teal)
                    }
                }

                if !scan.gitInfo.commitHistory.isEmpty {
                    Divider()
                    VStack(spacing: 2) {
                        ForEach(Array(scan.gitInfo.commitHistory.prefix(10).enumerated()), id: \.element.id) { idx, commit in
                            HStack(spacing: 12) {
                                Button {
                                    ClipboardHelper.copy(commit.hash)
                                    store.showToast("已复制 Commit Hash：\(commit.hash)")
                                } label: {
                                    Text(commit.hash)
                                        .font(AppFont.code(11.8, weight: .semibold))
                                        .foregroundStyle(Color.accentColor)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(Color.accentColor.opacity(0.11), in: RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .help("点击复制提交哈希")

                                Text(commit.message)
                                    .font(AppFont.body)
                                    .lineLimit(1)

                                Spacer(minLength: 8)

                                Text(commit.author)
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 96, alignment: .trailing)
                                    .lineLimit(1)

                                Text(commit.relativeDate)
                                    .font(AppFont.captionRegular)
                                    .foregroundStyle(.tertiary)
                                    .frame(width: 96, alignment: .trailing)
                                    .lineLimit(1)
                            }
                            .padding(.vertical, 7)
                            .padding(.horizontal, 8)
                            .hoverHighlight(cornerRadius: 7)

                            if idx < min(9, scan.gitInfo.commitHistory.count - 1) {
                                Divider().opacity(0.45)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Provisioning Profile Inspector Sheet

    private func profileDetailSheet(_ profile: ProvisioningProfileInfo) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(profile.name)
                        .font(AppFont.pageTitle)
                    Text("\(profile.profileType.rawValue) · Team \(profile.teamName) (\(profile.teamID))")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                StatusPill(
                    text: profile.isExpired ? "已过期" : "有效",
                    tint: profile.isExpired ? .red : .green
                )
            }

            Divider()

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 9) {
                GridRow {
                    Text("UUID").foregroundStyle(.secondary)
                    Text(profile.uuid).font(AppFont.monoSmall).textSelection(.enabled)
                }
                GridRow {
                    Text("App ID 模式").foregroundStyle(.secondary)
                    Text(profile.appIDPattern).font(AppFont.monoSmall).textSelection(.enabled)
                }
                if let created = profile.creationDate {
                    GridRow {
                        Text("创建时间").foregroundStyle(.secondary)
                        Text(AppDateFormat.formatDateTime(created))
                    }
                }
                if let exp = profile.expirationDate {
                    GridRow {
                        Text("过期时间").foregroundStyle(.secondary)
                        Text(AppDateFormat.formatDateTime(exp))
                            .foregroundStyle(profile.isExpired ? .red : .primary)
                    }
                }
                if profile.provisionedDeviceCount > 0 {
                    GridRow {
                        Text("包含测试设备").foregroundStyle(.secondary)
                        Text("\(profile.provisionedDeviceCount) 台注册设备")
                    }
                }
                GridRow {
                    Text("本地路径").foregroundStyle(.secondary)
                    Text(profile.filePath)
                        .font(AppFont.monoSmall)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
            }
            .font(AppFont.body)

            Divider()

            HStack {
                if !profile.filePath.isEmpty {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: profile.filePath)])
                    } label: {
                        Label("在 Finder 中定位", systemImage: "folder")
                    }
                    .buttonStyle(.bordered)
                }
                Spacer()
                Button("关闭") { inspectingProfile = nil }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 500)
    }

    // MARK: - Version Editor Sheet

    private func versionEditorSheet(_ draft: SheetDraft<VersionFields>) -> some View {
        @Bindable var input = draft
        let storageHint = project.lastScan?.versionStorageSource ?? ""
        return VStack(alignment: .leading, spacing: 16) {
            Text("修改应用版本号")
                .font(AppFont.pageTitle)
            Text(
                storageHint.isEmpty
                    ? "将自动兼容 project.pbxproj、project.xcproj 或物理 Info.plist 安全写回版本号。"
                    : "检测到当前版本号存储来源：\(storageHint)，保存后将自动安全写回并重新扫描工程。"
            )
            .font(AppFont.secondary)
            .foregroundStyle(.secondary)

            Form {
                TextField("Version (如 1.2.0)", text: $input.value.version)
                TextField("Build (如 15)", text: $input.value.build)
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("取消") { versionDraft = nil }
                    .keyboardShortcut(.cancelAction)
                Button("保存更新") {
                    versionDraft = nil
                    Task {
                        await store.saveVersionAndBuild(for: draft.value.projectID, version: draft.value.version, build: draft.value.build)
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 400)
    }

    // MARK: - Helpers

    private func iconForSeverity(_ severity: ReadinessSeverity) -> String {
        switch severity {
        case .passed: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .blocker: return "xmark.octagon.fill"
        }
    }

    private func colorForSeverity(_ severity: ReadinessSeverity) -> Color {
        switch severity {
        case .passed: return .green
        case .warning: return .orange
        case .blocker: return .red
        }
    }

    private func labelForQuickAction(_ action: ReadinessQuickAction) -> String {
        switch action {
        case .podInstall: return "pod install"
        case .flutterPubGet: return "flutter pub get"
        case .nodeInstall: return "安装依赖"
        case .switchToManualSigning: return "切换手动签名"
        case .switchToSupportedPackagingType: return "切回可用类型"
        case .importProvisioningProfile: return "导入描述文件"
        case .openInXcode: return "打开 Xcode"
        case .rescan: return "重新扫描"
        }
    }

    private func overviewBentoMetricTile(label: String, value: String, badge: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label)
                .font(AppFont.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value)
                    .font(AppFont.display(22, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(badge)
                    .font(AppFont.ui(11, weight: .semibold))
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ElevatedInnerWellBackground(
                cornerRadius: AppRadius.innerCard,
                isSelected: false,
                accent: store.accentPalette.color
            )
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder(
                    colorScheme == .light
                        ? Color(red: 0.08, green: 0.14, blue: 0.26).opacity(0.09)
                        : Color.white.opacity(0.09),
                    lineWidth: AppStroke.hairline
                )
        )
    }
}

struct FlowChipWrap<Content: View>: View {
    let items: [String]
    @ViewBuilder let content: (String) -> Content

    var body: some View {
        FlowLayout(spacing: 7) {
            ForEach(items, id: \.self) { item in
                content(item)
            }
        }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    struct CacheData {
        var subviewSizes: [CGSize] = []
    }

    func makeCache(subviews: Subviews) -> CacheData {
        CacheData(subviewSizes: subviews.map { $0.sizeThatFits(.unspecified) })
    }

    func updateCache(_ cache: inout CacheData, subviews: Subviews) {
        cache.subviewSizes = subviews.map { $0.sizeThatFits(.unspecified) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout CacheData) -> CGSize {
        if cache.subviewSizes.count != subviews.count {
            cache.subviewSizes = subviews.map { $0.sizeThatFits(.unspecified) }
        }
        let maxWidth = proposal.width ?? 600
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var lineHeight: CGFloat = 0

        for size in cache.subviewSizes {
            if currentX + size.width > maxWidth && currentX > 0 {
                currentX = 0
                currentY += lineHeight + spacing
                lineHeight = 0
            }
            currentX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: maxWidth, height: currentY + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout CacheData) {
        if cache.subviewSizes.count != subviews.count {
            cache.subviewSizes = subviews.map { $0.sizeThatFits(.unspecified) }
        }
        var currentX = bounds.minX
        var currentY = bounds.minY
        var lineHeight: CGFloat = 0

        for (index, subview) in subviews.enumerated() {
            let size = cache.subviewSizes[index]
            if currentX + size.width > bounds.maxX && currentX > bounds.minX {
                currentX = bounds.minX
                currentY += lineHeight + spacing
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: currentX, y: currentY), proposal: .unspecified)
            currentX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
