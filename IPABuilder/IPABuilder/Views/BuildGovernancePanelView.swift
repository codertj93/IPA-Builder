import SwiftUI

/// v1.2.0 专家模式工程治理与发版增强面板（环境色标、零污染 Build 注入、图标角标水印、多 Xcode 绑定、Flutter 参数、单测门禁、DerivedData 清理与 .ipabuilder.json 模板）
struct BuildGovernancePanelView: View {
    @Bindable var store: AppStore
    let project: IOSProjectRecord
    @State private var derivedDataSizeText: String = ""
    @State private var showCleanCacheConfirm: Bool = false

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

            // 6. 质量门禁与持久化隔离构建缓存
            SettingRowDivider()

            SettingsToggleRow(
                icon: "testtube.2",
                title: "打包前单元测试编译校验",
                subtitle: "执行 build-for-testing 仅编译测试目标（不执行断言），失败即阻断发版",
                isOn: Binding(
                    get: { project.runUnitTestsBeforeBuild },
                    set: { val in store.updateProject(project.id) { $0.runUnitTestsBeforeBuild = val } }
                ),
                compact: true,
                iconStyle: .quiet
            )

            SettingRowDivider()

            SettingFormRow(label: "构建隔离缓存") {
                Picker("", selection: Binding(
                    get: { project.derivedDataPolicy },
                    set: { val in store.updateProject(project.id) { $0.derivedDataPolicy = val } }
                )) {
                    ForEach(BuildDerivedDataPolicy.allCases) { policy in
                        Text(policy.title).tag(policy)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            Text(project.derivedDataPolicy.shortSubtitle + "（绝不清理 Xcode 共享 DerivedData）")
                .font(AppFont.micro)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)

            SettingRowDivider()

            SettingsToggleRow(
                icon: "externaldrive.badge.icloud",
                title: "独立持久化 SwiftPM 缓存",
                subtitle: "将 SourcePackages 存入隔离目录并持独立租约，Clean 不清除已拉取依赖",
                isOn: Binding(
                    get: { [.persistentIsolated, .freshDelivery].contains(project.derivedDataPolicy) || project.useIsolatedSPMCache },
                    set: { val in store.updateProject(project.id) { $0.useIsolatedSPMCache = val } }
                ),
                compact: true,
                iconStyle: .quiet
            )
            .disabled([.persistentIsolated, .freshDelivery].contains(project.derivedDataPolicy))

            // 6.5 R3.1 编完即装 + 聚焦抓包开发联调快捷流（默认关闭，TestFlight 硬性禁用）
            SettingRowDivider()

            SettingsToggleRow(
                icon: "iphone.and.arrow.right.inward",
                title: "编完即装到指定真机",
                subtitle: isTestFlight
                    ? "TestFlight / App Store 签名包不可直接侧载安装，已自动禁用"
                    : "仅单次打包生效（队列与重导默认关闭），中途拔线绝不改投其他设备",
                isOn: Binding(
                    get: { !isTestFlight && project.postBuildAutoInstallEnabled },
                    set: { val in store.updateProject(project.id) { $0.postBuildAutoInstallEnabled = val } }
                ),
                compact: true,
                iconStyle: .quiet
            )
            .disabled(isTestFlight)

            if !isTestFlight && project.postBuildAutoInstallEnabled {
                SettingFormRow(label: "绑定目标真机") {
                    Picker("", selection: Binding(
                        get: { project.postBuildAutoInstallDeviceID },
                        set: { val in store.updateProject(project.id) { $0.postBuildAutoInstallDeviceID = val } }
                    )) {
                        Text("请选择已连接真机…").tag("")
                        ForEach(store.deviceHub.availableDevices) { dev in
                            Text("\(dev.name) (iOS \(dev.osVersion))").tag(dev.identifier)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                }
            }

            SettingsToggleRow(
                icon: "antenna.radiowaves.left.and.right",
                title: "完成后聚焦本工程抓包",
                subtitle: "自动切至网络抓包工作台并按本工程关注域名过滤",
                isOn: Binding(
                    get: { project.postBuildFocusNetworkCapture },
                    set: { val in store.updateProject(project.id) { $0.postBuildFocusNetworkCapture = val } }
                ),
                compact: true,
                iconStyle: .quiet
            )

            // 7. 本工程专属隔离缓存治理与团队配方模板
            SettingRowDivider()

            VStack(spacing: 8) {
                Button {
                    showCleanCacheConfirm = true
                } label: {
                    Label(derivedDataSizeText.isEmpty ? "清理本工程专属隔离缓存" : "清理专属隔离缓存 (\(derivedDataSizeText))", systemImage: "trash")
                        .font(AppFont.bodyMedium)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .help("仅清理本应用为该工程管理的闲置隔离缓存（~/Library/Caches/IPABuilder），绝不触碰 Xcode 共享 DerivedData")
                .confirmationDialog(
                    "清理本工程专属隔离缓存？",
                    isPresented: $showCleanCacheConfirm,
                    titleVisibility: .visible
                ) {
                    Button("仅清理编译产物（保留 SwiftPM 依赖）", role: .destructive) {
                        cleanProjectManagedCache(includeSPM: false)
                    }
                    Button("清理编译产物与 SwiftPM 缓存", role: .destructive) {
                        cleanProjectManagedCache(includeSPM: true)
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("仅清理本应用受管隔离目录中当前未在编译的闲置缓存，绝不会触碰 Xcode 共享 DerivedData。")
                }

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
            await refreshManagedCacheSize()
        }
    }

    private func refreshManagedCacheSize() async {
        let projectID = project.id
        let bytes = await Task.detached(priority: .utility) {
            let overview = BuildCacheManager.inspectCacheOverview()
            return overview.partitions
                .filter { $0.projectID == projectID }
                .reduce(Int64(0)) { $0 + $1.sizeBytes }
        }.value
        derivedDataSizeText = bytes > 0 ? ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) : ""
    }

    private func cleanProjectManagedCache(includeSPM: Bool) {
        let projectID = project.id
        Task {
            let res = await Task.detached(priority: .userInitiated) {
                BuildCacheManager.cleanProjectCache(projectID: projectID, includeSourcePackages: includeSPM)
            }.value
            if res.removedCount > 0 {
                let freed = ByteCountFormatter.string(fromByteCount: res.reclaimedBytes, countStyle: .file)
                let skipNote = res.skippedInUseCount > 0 ? "（跳过 \(res.skippedInUseCount) 个编译中分区）" : ""
                store.showToast("已清理本工程 \(res.removedCount) 处隔离缓存，释放 \(freed)\(skipNote)")
            } else if res.skippedInUseCount > 0 {
                store.showToast("该工程缓存正被编译任务占用，已保护跳过", isError: true)
            } else {
                store.showToast("当前未发现该工程的专属隔离缓存")
            }
            await refreshManagedCacheSize()
        }
    }
}
