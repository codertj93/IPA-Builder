import SwiftUI

/// v1.2.0 专家模式工程治理与发版增强面板（环境色标、零污染 Build 注入、图标角标水印、多 Xcode 绑定、Flutter 参数、单测门禁、DerivedData 清理与 .ipabuilder.json 模板）
struct BuildGovernancePanelView: View {
    @Bindable var store: AppStore
    let project: IOSProjectRecord
    @State private var derivedDataSizeText: String = ""

    private var isTestFlight: Bool { project.selectedPackagingType == .testFlight }
    private var techStack: ProjectTechStack { project.lastScan?.dependencyStatus.techStack ?? .nativeIOS }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            // 1. 环境防错色标 & Build 零污染自增策略
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("发版环境色标")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                    Picker("", selection: Binding(
                        get: { project.environmentTag },
                        set: { val in store.updateProject(project.id) { $0.environmentTag = val } }
                    )) {
                        ForEach(ReleaseEnvironmentTag.allCases) { tag in
                            Text(tag.title).tag(tag)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Build 号自增策略")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                    Picker("", selection: Binding(
                        get: { project.buildIncrementStrategy },
                        set: { val in
                            store.updateProject(project.id) {
                                $0.buildIncrementStrategy = val
                                $0.autoIncrementBuild = (val == .writeToSource)
                            }
                        }
                    )) {
                        ForEach(BuildIncrementStrategy.allCases) { st in
                            Text(st.shortTitle).tag(st)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            // 2. 多版本 Xcode 绑定（仅在扫描到多个 Xcode 或已自定义时展示）
            if store.toolchainInfo.installedXcodes.count > 1 || !project.preferredXcodeDeveloperDir.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("指定编译用 Xcode 版本（DEVELOPER_DIR）")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                    Picker("", selection: Binding(
                        get: { project.preferredXcodeDeveloperDir },
                        set: { val in
                            store.updateProject(project.id) {
                                $0.preferredXcodeDeveloperDir = val
                            }
                        }
                    )) {
                        Text("跟随系统默认 Xcode").tag("")
                        ForEach(store.toolchainInfo.installedXcodes) { xc in
                            Text(xc.pickerLabel).tag(xc.developerDir)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            // 3. 动态图标角标水印（TestFlight 物理硬锁禁用）
            VStack(alignment: .leading, spacing: 6) {
                SettingsToggleRow(
                    title: "内测包自动叠加图标角标水印（零触碰源码）",
                    subtitle: isTestFlight
                        ? "TestFlight / App Store 提审包已物理锁定禁用角标，防止触发审核拒审"
                        : "仅在归档产物内自动叠加环境与 Build 号角标，测试机桌面一眼分辨版本",
                    isOn: Binding(
                        get: { !isTestFlight && project.iconBadge.enabled },
                        set: { on in
                            guard !isTestFlight else { return }
                            store.updateProject(project.id) { $0.iconBadge.enabled = on }
                        }
                    )
                )
                .disabled(isTestFlight)

                if !isTestFlight && project.iconBadge.enabled {
                    HStack(spacing: 8) {
                        TextField("自定义角标文案（留空自动生成如 TEST 108）", text: Binding(
                            get: { project.iconBadge.customText },
                            set: { val in store.updateProject(project.id) { $0.iconBadge.customText = val } }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(AppFont.captionRegular)
                    }
                }
            }

            // 4. Flutter 深度混编参数（仅 Flutter 工程展示）
            if techStack == .flutter {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Flutter 深度混编参数")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        TextField("--flavor（如 dev / prod）", text: Binding(
                            get: { project.flutterFlavor },
                            set: { val in store.updateProject(project.id) { $0.flutterFlavor = val } }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(AppFont.monoSmall)

                        TextField("--dart-define-from-file（如 env.json）", text: Binding(
                            get: { project.flutterDartDefineFile },
                            set: { val in store.updateProject(project.id) { $0.flutterDartDefineFile = val } }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(AppFont.monoSmall)
                    }
                    SettingsToggleRow(
                        title: "开启 Dart 代码混淆并归档符号表",
                        subtitle: "自动传入 --obfuscate --split-debug-info 并随产物归档",
                        isOn: Binding(
                            get: { project.flutterObfuscate },
                            set: { val in store.updateProject(project.id) { $0.flutterObfuscate = val } }
                        )
                    )
                }
            }

            Divider()

            // 5. 质量门禁与缓存隔离
            SettingsToggleRow(
                title: "打包前运行单元测试门禁",
                subtitle: "归档前自动执行 build-for-testing 校验，失败则提前阻断发版",
                isOn: Binding(
                    get: { project.runUnitTestsBeforeBuild },
                    set: { val in store.updateProject(project.id) { $0.runUnitTestsBeforeBuild = val } }
                )
            )

            SettingsToggleRow(
                title: "启用隔离 SwiftPM 缓存",
                subtitle: "防止与正在运行的 Xcode IDE 抢占 Package.resolved 导致编译锁死",
                isOn: Binding(
                    get: { project.useIsolatedSPMCache },
                    set: { val in store.updateProject(project.id) { $0.useIsolatedSPMCache = val } }
                )
            )

            // 6. DerivedData 精准治理与 .ipabuilder.json 团队模板
            FlowLayout(spacing: 8) {
                Button {
                    let projName = project.lastScan?.projectName ?? project.displayTitle
                    let res = BuildGovernanceService.cleanProjectDerivedData(forProjectName: projName)
                    if res.removedCount > 0 {
                        let freed = ByteCountFormatter.string(fromByteCount: res.reclaimedBytes, countStyle: .file)
                        store.showToast("已清理本工程 \(res.removedCount) 处 DerivedData，释放 \(freed)")
                        derivedDataSizeText = "0 KB"
                    } else {
                        store.showToast("当前未发现该工程的残留 DerivedData 目录")
                    }
                } label: {
                    Label(derivedDataSizeText.isEmpty ? "清理本工程 DerivedData" : "清理 DerivedData (\(derivedDataSizeText))", systemImage: "trash")
                        .font(AppFont.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    store.exportRepoTeamTemplate(for: project.id)
                } label: {
                    Label("导出工程构建配方 (.ipabuilder.json)", systemImage: "square.and.arrow.up")
                        .font(AppFont.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    store.importRepoTeamTemplate(for: project.id)
                } label: {
                    Label("导入构建配方", systemImage: "square.and.arrow.down")
                        .font(AppFont.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .task(id: project.id) {
            let projName = project.lastScan?.projectName ?? project.displayTitle
            let bytes = await Task.detached(priority: .utility) {
                BuildGovernanceService.derivedDataBytes(forProjectName: projName)
            }.value
            if bytes > 0 {
                derivedDataSizeText = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            }
        }
    }
}
