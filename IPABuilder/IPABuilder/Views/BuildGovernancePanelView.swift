import SwiftUI

/// v1.2.0 专家模式工程治理与发版增强面板（环境色标、零污染 Build 注入、图标角标水印、多 Xcode 绑定、Flutter 参数、单测门禁、DerivedData 清理与 .ipabuilder.json 模板）
struct BuildGovernancePanelView: View {
    @Bindable var store: AppStore
    let project: IOSProjectRecord
    @State private var derivedDataSizeText: String = ""

    private var isTestFlight: Bool { project.selectedPackagingType == .testFlight }
    private var techStack: ProjectTechStack { project.lastScan?.dependencyStatus.techStack ?? .nativeIOS }

    var body: some View {
        VStack(spacing: 0) {
            // 1. 环境防错色标
            SettingFormRow(label: "发版环境色标") {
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
            }

            SettingRowDivider()

            // 2. Build 号自增策略
            SettingFormRow(label: "Build 自增策略") {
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
            }

            // 3. 多版本 Xcode 绑定（仅在扫描到多个 Xcode 或已自定义时展示）
            if store.toolchainInfo.installedXcodes.count > 1 || !project.preferredXcodeDeveloperDir.isEmpty {
                SettingRowDivider()
                SettingStackedFieldRow(
                    label: "指定编译用 Xcode 版本",
                    hint: "通过 DEVELOPER_DIR 固定工具链，避免多版本 Xcode 混用导致产物异常"
                ) {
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

            // 4. 动态图标角标水印（TestFlight 物理硬锁禁用）
            SettingRowDivider()
            SettingsToggleRow(
                icon: "app.badge",
                title: "内测包角标水印",
                subtitle: isTestFlight
                    ? "TestFlight / App Store 提审包已物理锁定禁用角标，防止触发审核拒审"
                    : "归档产物内叠加环境与 Build 角标，测试机桌面一眼可辨",
                isOn: Binding(
                    get: { !isTestFlight && project.iconBadge.enabled },
                    set: { on in
                        guard !isTestFlight else { return }
                        store.updateProject(project.id) { $0.iconBadge.enabled = on }
                    }
                ),
                compact: true,
                iconStyle: .quiet
            )
            .disabled(isTestFlight)

            if !isTestFlight && project.iconBadge.enabled {
                SettingStackedFieldRow(
                    label: "角标文案",
                    hint: "留空则自动生成，例如 TEST 108"
                ) {
                    TextField("例如 TEST 108", text: Binding(
                        get: { project.iconBadge.customText },
                        set: { val in store.updateProject(project.id) { $0.iconBadge.customText = val } }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(AppFont.monoSmall)
                }
            }

            // 5. Flutter 深度混编参数（仅 Flutter 工程展示）
            if techStack == .flutter {
                SettingRowDivider()
                SettingFormRow(label: "Flutter --flavor") {
                    TextField("如 dev / prod", text: Binding(
                        get: { project.flutterFlavor },
                        set: { val in store.updateProject(project.id) { $0.flutterFlavor = val } }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(AppFont.monoSmall)
                }

                SettingRowDivider()

                SettingFormRow(label: "Dart 参数文件") {
                    TextField("如 env.json", text: Binding(
                        get: { project.flutterDartDefineFile },
                        set: { val in store.updateProject(project.id) { $0.flutterDartDefineFile = val } }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(AppFont.monoSmall)
                }

                SettingRowDivider()

                SettingsToggleRow(
                    icon: "lock.doc.fill",
                    title: "Dart 代码混淆",
                    subtitle: "自动传入 --obfuscate --split-debug-info 并随产物归档符号表",
                    isOn: Binding(
                        get: { project.flutterObfuscate },
                        set: { val in store.updateProject(project.id) { $0.flutterObfuscate = val } }
                    ),
                    compact: true,
                    iconStyle: .quiet
                )
            }

            // 6. 质量门禁与缓存隔离
            SettingRowDivider()

            SettingsToggleRow(
                icon: "testtube.2",
                title: "打包前单元测试门禁",
                subtitle: "归档前执行 build-for-testing 校验，失败即阻断发版",
                isOn: Binding(
                    get: { project.runUnitTestsBeforeBuild },
                    set: { val in store.updateProject(project.id) { $0.runUnitTestsBeforeBuild = val } }
                ),
                compact: true,
                iconStyle: .quiet
            )

            SettingRowDivider()

            SettingsToggleRow(
                icon: "externaldrive.badge.icloud",
                title: "隔离 SwiftPM 缓存",
                subtitle: "防止 Xcode 抢占 Package.resolved 导致编译锁死",
                isOn: Binding(
                    get: { project.useIsolatedSPMCache },
                    set: { val in store.updateProject(project.id) { $0.useIsolatedSPMCache = val } }
                ),
                compact: true,
                iconStyle: .quiet
            )

            // 7. DerivedData 精准治理与团队配方模板
            SettingRowDivider()

            VStack(spacing: 8) {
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
                        .font(AppFont.bodyMedium)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .help("只清理该工程对应的 DerivedData 目录，不影响其他工程")

                HStack(spacing: 8) {
                    Button {
                        store.exportRepoTeamTemplate(for: project.id)
                    } label: {
                        Label("导出构建配方", systemImage: "square.and.arrow.up")
                            .font(AppFont.bodyMedium)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .help("导出 .ipabuilder.json，团队内共享同一套构建配置")

                    Button {
                        store.importRepoTeamTemplate(for: project.id)
                    } label: {
                        Label("导入构建配方", systemImage: "square.and.arrow.down")
                            .font(AppFont.bodyMedium)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .help("导入 .ipabuilder.json，一键还原团队构建配置")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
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
