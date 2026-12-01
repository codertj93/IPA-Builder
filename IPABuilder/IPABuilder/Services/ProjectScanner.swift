import Foundation

nonisolated enum ProjectScannerError: LocalizedError, Sendable {
    case invalidPath(String)
    case noXcodeProjectFound(String)

    var errorDescription: String? {
        switch self {
        case .invalidPath(let path):
            return "路径不存在或无法访问：\(path)"
        case .noXcodeProjectFound(let path):
            return "在目录及其 ios 子目录中均未发现 .xcworkspace 或 .xcodeproj 工程文件：\(path)"
        }
    }
}

nonisolated enum ProjectScanner {
    /// 标准化用户输入路径（支持目录、.xcworkspace、.xcodeproj）
    static func normalizeProjectRoot(from inputPath: String) -> String {
        let url = URL(fileURLWithPath: inputPath).standardizedFileURL
        let ext = url.pathExtension.lowercased()
        if ext == "xcworkspace" || ext == "xcodeproj" {
            return url.deletingLastPathComponent().path
        }
        return url.path
    }

    /// 软件专属沙盒 IPA 存储目录（应用内独立管理，可访问与导出）
    static func managedArchivesRootDirectory() -> String {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("IPABuilder/Archives", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.path
    }

    static func managedProjectArchiveDirectory(projectName: String) -> String {
        let safeSlug = projectName
            .replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "._-"))
        let folderName = safeSlug.isEmpty ? "iOSApp" : safeSlug
        let dir = URL(fileURLWithPath: managedArchivesRootDirectory()).appendingPathComponent(folderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.path
    }

    /// 全面扫描 iOS / Flutter 混编 / React Native 混编工程
    static func scanProject(
        at inputPath: String,
        preferredScheme: String? = nil,
        preferredConfiguration: String? = nil
    ) async throws -> ProjectScanResult {
        let fm = FileManager.default
        var rootPath = normalizeProjectRoot(from: inputPath)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: rootPath, isDirectory: &isDir), isDir.boolValue else {
            throw ProjectScannerError.invalidPath(rootPath)
        }

        // 若用户直接拖入了混编工程的 ios/ 子目录，自动向上识别仓库根目录
        let parentURL = URL(fileURLWithPath: rootPath).deletingLastPathComponent()
        if URL(fileURLWithPath: rootPath).lastPathComponent.lowercased() == "ios" {
            let parentHasPubspec = fm.fileExists(atPath: parentURL.appendingPathComponent("pubspec.yaml").path)
            let parentHasPackageJSON = fm.fileExists(atPath: parentURL.appendingPathComponent("package.json").path)
            if parentHasPubspec || parentHasPackageJSON {
                rootPath = parentURL.path
            }
        }

        let resolvedRootPath = rootPath
        let container = discoverContainers(in: resolvedRootPath)
        guard container.workspace != nil || container.xcodeproj != nil else {
            throw ProjectScannerError.noXcodeProjectFound(resolvedRootPath)
        }
        let iosDir = container.iosDirectory

        // 并行扫描工程结构、Git 记录、混编与 Pods 依赖、本地描述文件、钥匙串签名证书
        async let projListTask = fetchXcodeList(projectPath: container.xcodeproj, workspacePath: nil)
        async let wsListTask = fetchXcodeList(projectPath: nil, workspacePath: container.workspace)
        async let gitTask = inspectGitRepository(at: resolvedRootPath)
        async let depTask = inspectDependencies(repoRoot: resolvedRootPath, iosDir: iosDir)
        async let profilesTask = loadAllProvisioningProfiles()
        async let identitiesTask = loadSigningIdentities()
        async let xcodeCheckTask = ShellRunner.run(executable: "/usr/bin/xcodebuild", arguments: ["-version"])

        let projList = await projListTask
        let wsList = await wsListTask
        let gitInfo = await gitTask
        let depStatus = await depTask
        let allProfiles = await profilesTask
        let identities = await identitiesTask
        let hasXcodebuild = (await xcodeCheckTask).succeeded
        let xcodeTeams = loadXcodeDeveloperTeams()

        let projectName = projList.name
            ?? wsList.name
            ?? URL(fileURLWithPath: container.xcodeproj ?? container.workspace ?? rootPath).deletingPathExtension().lastPathComponent

        let configurations = projList.configurations.isEmpty ? ["Debug", "Release"] : projList.configurations
        let targets = projList.targets

        let allSchemes = wsList.schemes.isEmpty ? projList.schemes : wsList.schemes
        var primarySchemes = projList.schemes
        if primarySchemes.isEmpty {
            primarySchemes = allSchemes.filter { scheme in
                !scheme.hasPrefix("Pods-") && (targets.isEmpty || targets.contains(scheme))
            }
        }
        if primarySchemes.isEmpty {
            primarySchemes = allSchemes.isEmpty ? [projectName] : [allSchemes[0]]
        }

        let activeScheme: String = {
            if let pref = preferredScheme, !pref.isEmpty, allSchemes.contains(pref) {
                return pref
            }
            return primarySchemes.first ?? allSchemes.first ?? projectName
        }()

        let activeConfig: String = {
            if let pref = preferredConfiguration, !pref.isEmpty, configurations.contains(pref) {
                return pref
            }
            return configurations.first(where: { $0.lowercased() == "release" }) ?? configurations.first ?? "Release"
        }()

        let buildSettings = await fetchBuildSettings(
            workspacePath: container.workspace,
            xcodeprojPath: container.xcodeproj,
            scheme: activeScheme,
            configuration: activeConfig
        )

        let bundleID = buildSettings["PRODUCT_BUNDLE_IDENTIFIER"] ?? ""
        var marketingVersion = buildSettings["MARKETING_VERSION"] ?? ""
        var buildNumber = buildSettings["CURRENT_PROJECT_VERSION"] ?? ""
        let deploymentTarget = buildSettings["IPHONEOS_DEPLOYMENT_TARGET"] ?? ""
        let swiftVersion = buildSettings["SWIFT_VERSION"] ?? ""
        let developmentTeam = buildSettings["DEVELOPMENT_TEAM"] ?? ""
        let codeSignStyle = buildSettings["CODE_SIGN_STYLE"] ?? "Automatic"
        let codeSignIdentity = buildSettings["CODE_SIGN_IDENTITY"] ?? ""
        let provisioningProfileSpecifier = buildSettings["PROVISIONING_PROFILE_SPECIFIER"] ?? ""
        let productName = buildSettings["PRODUCT_NAME"] ?? projectName
        let appIconName = buildSettings["ASSETCATALOG_COMPILER_APPICON_NAME"] ?? "AppIcon"
        let infoPlistRelPath = buildSettings["INFOPLIST_FILE"] ?? ""
        let entitlementsRelPath = buildSettings["CODE_SIGN_ENTITLEMENTS"] ?? ""

        let infoPlist = parseInfoPlist(
            iosDir: iosDir,
            relativePath: infoPlistRelPath,
            fallbackProductName: productName
        )

        if marketingVersion.isEmpty {
            marketingVersion = readInfoPlistRawString(iosDir: iosDir, relativePath: infoPlistRelPath, key: "CFBundleShortVersionString") ?? "1.0.0"
        }
        if buildNumber.isEmpty {
            buildNumber = readInfoPlistRawString(iosDir: iosDir, relativePath: infoPlistRelPath, key: "CFBundleVersion") ?? "1"
        }

        let entitlements = parseEntitlements(iosDir: iosDir, relativePath: entitlementsRelPath)
        let appIconPath = findAppIconPath(in: iosDir, iconSetName: appIconName)

        let matchedProfiles = allProfiles.filter { profile in
            let bundleMatch = profile.matches(bundleIdentifier: bundleID)
            if !developmentTeam.isEmpty {
                return bundleMatch && (profile.teamID == developmentTeam || profile.teamID.isEmpty)
            }
            return bundleMatch
        }.sorted { lhs, rhs in
            if lhs.isExpired != rhs.isExpired { return !lhs.isExpired }
            return (lhs.expirationDate ?? .distantPast) > (rhs.expirationDate ?? .distantPast)
        }

        let matchedXcodeTeam = xcodeTeams.first(where: { !$0.teamID.isEmpty && $0.teamID == developmentTeam })
        let discoveredP8 = discoverP8Keys(in: resolvedRootPath)
        let availableTypes = computePackagingAvailability(
            configurations: configurations,
            codeSignStyle: codeSignStyle,
            developmentTeam: developmentTeam,
            matchedProfiles: matchedProfiles,
            identities: identities,
            matchedXcodeTeam: matchedXcodeTeam
        )

        var scan = ProjectScanResult(
            scannedAt: Date(),
            projectRootPath: resolvedRootPath,
            iosProjectDirectory: iosDir,
            workspacePath: container.workspace,
            xcodeprojPath: container.xcodeproj,
            projectName: projectName,
            displayName: infoPlist.displayName.isEmpty ? productName : infoPlist.displayName,
            bundleIdentifier: bundleID,
            marketingVersion: marketingVersion,
            buildNumber: buildNumber,
            deploymentTarget: deploymentTarget,
            swiftVersion: swiftVersion,
            developmentTeam: developmentTeam,
            codeSignStyle: codeSignStyle,
            codeSignIdentity: codeSignIdentity,
            provisioningProfileSpecifier: provisioningProfileSpecifier,
            primarySchemes: primarySchemes,
            allSchemes: allSchemes,
            configurations: configurations,
            targets: targets,
            appIconPath: appIconPath,
            dependencyStatus: depStatus,
            gitInfo: gitInfo,
            infoPlist: infoPlist,
            entitlements: entitlements,
            matchedProfiles: matchedProfiles,
            allLocalProfiles: allProfiles,
            signingIdentities: identities,
            matchedXcodeTeam: matchedXcodeTeam,
            xcodeDeveloperTeams: xcodeTeams,
            discoveredP8Paths: discoveredP8,
            availablePackagingTypes: availableTypes,
            readinessReport: BuildReadinessReport(),
            diagnostics: []
        )

        let readiness = evaluateReadiness(
            scan: scan,
            packagingType: availableTypes.first(where: \.canPackage)?.type ?? .development,
            signingMode: .projectDefault,
            manualIdentity: "",
            manualProfileUUID: "",
            hasXcodebuild: hasXcodebuild
        )
        scan.readinessReport = readiness
        scan.diagnostics = readiness.items
            .filter { $0.severity != .passed }
            .map { "\($0.title)：\($0.detail)" }

        return scan
    }

    /// 结合工程配置、当前签名模式、本机证书与描述文件，动态评估 4 种打包类型各自是否真正可执行
    static func evaluatePackagingTypes(
        scan: ProjectScanResult,
        signingMode: SigningMode,
        manualIdentity: String,
        manualProfileUUID: String
    ) -> [PackagingTypeAvailability] {
        let configurations = scan.configurations
        let isAutomatic = signingMode == .automatic || (signingMode == .projectDefault && scan.codeSignStyle.lowercased() == "automatic")
        let hasTeam = !scan.developmentTeam.isEmpty
        let hasDevIdentity = scan.signingIdentities.contains { !$0.isDistribution }
        let hasDistIdentity = scan.signingIdentities.contains { $0.isDistribution }

        let manualCertIsDist = manualIdentity.contains("Distribution")
        let manualCertIsDev = !manualIdentity.isEmpty && !manualCertIsDist
        let selectedManualProfile = scan.allLocalProfiles.first(where: { $0.uuid == manualProfileUUID })

        return PackagingType.allCases.map { type in
            let matchedConfig = configurations.first { cfg in
                let lower = cfg.lowercased()
                return type.preferredConfigurationKeywords.contains { lower.contains($0) }
            } ?? (type == .development ? (configurations.first ?? "Debug") : (configurations.last ?? "Release"))

            let validProfiles = scan.matchedProfiles.filter { !$0.isExpired && $0.profileType == type.matchingProfileType }
            let hasMatchedProfile = !validProfiles.isEmpty

            if signingMode == .manual {
                // 手动签名模式：严格校验手动选中的证书与描述文件是否与所选打包类型匹配
                if manualIdentity.isEmpty {
                    return PackagingTypeAvailability(
                        type: type,
                        recommendedConfiguration: matchedConfig,
                        canPackage: false,
                        isRecommended: false,
                        hasMatchingProfile: hasMatchedProfile,
                        statusHint: "需先选择本地签名证书",
                        blockingReason: "手动签名模式下尚未选择代码签名证书，请先在下方选择本地证书。"
                    )
                }
                guard let prof = selectedManualProfile else {
                    return PackagingTypeAvailability(
                        type: type,
                        recommendedConfiguration: matchedConfig,
                        canPackage: false,
                        isRecommended: false,
                        hasMatchingProfile: hasMatchedProfile,
                        statusHint: "需选择或导入描述文件",
                        blockingReason: "手动签名模式下尚未选择描述文件，请选择或导入 \(type.matchingProfileType.rawValue) 类型的 .mobileprovision。"
                    )
                }
                if prof.isExpired {
                    return PackagingTypeAvailability(
                        type: type,
                        recommendedConfiguration: matchedConfig,
                        canPackage: false,
                        isRecommended: false,
                        hasMatchingProfile: false,
                        statusHint: "所选描述文件已过期",
                        blockingReason: "当前选中的描述文件「\(prof.name)」已过期，请重新导入有效描述文件。"
                    )
                }
                if prof.profileType != type.matchingProfileType {
                    return PackagingTypeAvailability(
                        type: type,
                        recommendedConfiguration: matchedConfig,
                        canPackage: false,
                        isRecommended: false,
                        hasMatchingProfile: false,
                        statusHint: "描述文件类型不匹配 (\(prof.profileType.rawValue))",
                        blockingReason: "「\(type.title)」需要 \(type.matchingProfileType.rawValue) 类型描述文件，但当前手动选中的是 \(prof.profileType.rawValue) 类型（\(prof.name)）。"
                    )
                }
                if type == .development && !manualCertIsDev {
                    return PackagingTypeAvailability(
                        type: type,
                        recommendedConfiguration: matchedConfig,
                        canPackage: false,
                        isRecommended: false,
                        hasMatchingProfile: true,
                        statusHint: "需搭配 Apple Development 证书",
                        blockingReason: "Development 打包需选用 Apple Development 开发证书，当前选中的是发布证书。"
                    )
                }
                if type != .development && !manualCertIsDist {
                    return PackagingTypeAvailability(
                        type: type,
                        recommendedConfiguration: matchedConfig,
                        canPackage: false,
                        isRecommended: false,
                        hasMatchingProfile: true,
                        statusHint: "需搭配 Distribution 发布证书",
                        blockingReason: "「\(type.title)」打包需选用 Apple Distribution / iPhone Distribution 发布证书，当前选中的是开发证书。"
                    )
                }
                return PackagingTypeAvailability(
                    type: type,
                    recommendedConfiguration: matchedConfig,
                    canPackage: true,
                    isRecommended: true,
                    hasMatchingProfile: true,
                    statusHint: "手动签名已匹配（\(prof.name)）",
                    blockingReason: nil
                )
            }

            // 跟随工程默认 / 自动签名模式
            // 关键：Xcode 13+ 已登录付费 Apple 开发者账号且开启 Automatic 签名时，
            // Xcode 支持云端自动托管证书（Cloud Managed Signing），无需本机钥匙串提前存在 Apple Distribution 私钥即可导出 Ad-Hoc 与 TestFlight！
            let xcodeTeam = scan.matchedXcodeTeam
            let hasPaidXcodeCloudSigning = isAutomatic && hasTeam && (xcodeTeam?.isPaidDeveloperAccount == true)
            let isFreePersonalAccount = isAutomatic && hasTeam && (xcodeTeam?.isFreeProvisioningTeam == true)
            let hasEnterpriseCloudAccount = isAutomatic && hasTeam && (xcodeTeam?.isEnterpriseTeam == true)

            switch type {
            case .development:
                if hasPaidXcodeCloudSigning || isFreePersonalAccount {
                    let hint = hasMatchedProfile
                        ? "已匹配开发描述文件 · 支持极速封装"
                        : "Xcode 自动托管签名就绪 · 支持极速封装"
                    return PackagingTypeAvailability(
                        type: type,
                        recommendedConfiguration: matchedConfig,
                        canPackage: true,
                        isRecommended: true,
                        hasMatchingProfile: hasMatchedProfile,
                        statusHint: hint,
                        blockingReason: nil
                    )
                }
                if !hasDevIdentity {
                    return PackagingTypeAvailability(
                        type: type,
                        recommendedConfiguration: matchedConfig,
                        canPackage: false,
                        isRecommended: false,
                        hasMatchingProfile: hasMatchedProfile,
                        statusHint: "缺少 Development 开发证书",
                        blockingReason: "未检测到已登录的 Xcode 开发者账号，且本机钥匙串缺少有效的 Apple Development 开发证书。"
                    )
                }
                if hasMatchedProfile || (isAutomatic && hasTeam) {
                    return PackagingTypeAvailability(
                        type: type,
                        recommendedConfiguration: matchedConfig,
                        canPackage: true,
                        isRecommended: true,
                        hasMatchingProfile: hasMatchedProfile,
                        statusHint: hasMatchedProfile ? "已匹配开发描述文件 · 支持极速封装" : "自动签名就绪 · 支持极速封装",
                        blockingReason: nil
                    )
                }
                return PackagingTypeAvailability(
                    type: type,
                    recommendedConfiguration: matchedConfig,
                    canPackage: false,
                    isRecommended: false,
                    hasMatchingProfile: false,
                    statusHint: "缺少 Team ID 或开发描述文件",
                    blockingReason: "未配置 DEVELOPMENT_TEAM 且未匹配到 Development 描述文件，建议切换为手动签名导入。"
                )

            case .adHoc:
                if isFreePersonalAccount {
                    return PackagingTypeAvailability(
                        type: type,
                        recommendedConfiguration: matchedConfig,
                        canPackage: false,
                        isRecommended: false,
                        hasMatchingProfile: false,
                        statusHint: "免费个人账号不支持 Ad-Hoc",
                        blockingReason: "当前绑定的 Team（\(xcodeTeam?.teamName ?? scan.developmentTeam)）为个人免费调试账号，需付费 Apple Developer 账号才能签发 Ad-Hoc 内测包。"
                    )
                }
                if hasPaidXcodeCloudSigning {
                    let hint = hasMatchedProfile
                        ? "已匹配 Ad-Hoc 描述文件 · 自动托管"
                        : "Xcode 开发者账号自动托管云端签名"
                    return PackagingTypeAvailability(
                        type: type,
                        recommendedConfiguration: matchedConfig,
                        canPackage: true,
                        isRecommended: true,
                        hasMatchingProfile: hasMatchedProfile,
                        statusHint: hint,
                        blockingReason: nil
                    )
                }
                if !hasDistIdentity {
                    return PackagingTypeAvailability(
                        type: type,
                        recommendedConfiguration: matchedConfig,
                        canPackage: false,
                        isRecommended: false,
                        hasMatchingProfile: hasMatchedProfile,
                        statusHint: "缺少 Distribution 发布证书",
                        blockingReason: "未检测到与该 Team 匹配的 Xcode 付费开发者账号，且本机钥匙串缺少 Apple Distribution 发布证书。"
                    )
                }
                if hasMatchedProfile || (isAutomatic && hasTeam) {
                    let countStr = validProfiles.first.map { "（\($0.provisionedDeviceCount) 台设备）" } ?? ""
                    return PackagingTypeAvailability(
                        type: type,
                        recommendedConfiguration: matchedConfig,
                        canPackage: true,
                        isRecommended: hasMatchedProfile,
                        hasMatchingProfile: hasMatchedProfile,
                        statusHint: hasMatchedProfile ? "已匹配 Ad-Hoc 描述文件\(countStr)" : "自动签名就绪 · 适合内测分发",
                        blockingReason: nil
                    )
                }
                return PackagingTypeAvailability(
                    type: type,
                    recommendedConfiguration: matchedConfig,
                    canPackage: false,
                    isRecommended: false,
                    hasMatchingProfile: false,
                    statusHint: "缺少 Ad-Hoc 描述文件",
                    blockingReason: "未找到匹配当前 Bundle ID 的 Ad-Hoc 描述文件，请先导入 .mobileprovision 或在 Xcode 开启自动签名。"
                )

            case .testFlight:
                if isFreePersonalAccount {
                    return PackagingTypeAvailability(
                        type: type,
                        recommendedConfiguration: matchedConfig,
                        canPackage: false,
                        isRecommended: false,
                        hasMatchingProfile: false,
                        statusHint: "免费个人账号不支持 TestFlight",
                        blockingReason: "当前绑定的 Team（\(xcodeTeam?.teamName ?? scan.developmentTeam)）为个人免费账号，无法导出或上传 TestFlight / App Store。"
                    )
                }
                if hasPaidXcodeCloudSigning {
                    let teamLabel = (xcodeTeam?.teamType).flatMap { $0.isEmpty ? nil : " (\($0))" } ?? ""
                    let hint = hasMatchedProfile
                        ? "已匹配 App Store 描述文件 · 支持直传"
                        : "Xcode 账号自动托管签名\(teamLabel) · 支持直传"
                    return PackagingTypeAvailability(
                        type: type,
                        recommendedConfiguration: matchedConfig,
                        canPackage: true,
                        isRecommended: true,
                        hasMatchingProfile: hasMatchedProfile,
                        statusHint: hint,
                        blockingReason: nil
                    )
                }
                if !hasDistIdentity {
                    return PackagingTypeAvailability(
                        type: type,
                        recommendedConfiguration: matchedConfig,
                        canPackage: false,
                        isRecommended: false,
                        hasMatchingProfile: hasMatchedProfile,
                        statusHint: "缺少 Distribution 发布证书",
                        blockingReason: "未检测到与该 Team 匹配的 Xcode 付费开发者账号，且本机钥匙串缺少 Apple Distribution 发布证书。"
                    )
                }
                if hasMatchedProfile || (isAutomatic && hasTeam) {
                    return PackagingTypeAvailability(
                        type: type,
                        recommendedConfiguration: matchedConfig,
                        canPackage: true,
                        isRecommended: hasMatchedProfile,
                        hasMatchingProfile: hasMatchedProfile,
                        statusHint: hasMatchedProfile ? "已匹配 App Store 描述文件" : "自动签名就绪 · 可直传 TestFlight",
                        blockingReason: nil
                    )
                }
                return PackagingTypeAvailability(
                    type: type,
                    recommendedConfiguration: matchedConfig,
                    canPackage: false,
                    isRecommended: false,
                    hasMatchingProfile: false,
                    statusHint: "缺少 App Store 描述文件",
                    blockingReason: "未找到 App Store 发布描述文件且未启用自动签名，请先配置签名后再导出 TestFlight 包。"
                )

            case .enterprise:
                if hasEnterpriseCloudAccount || (hasDistIdentity && hasMatchedProfile) {
                    return PackagingTypeAvailability(
                        type: type,
                        recommendedConfiguration: matchedConfig,
                        canPackage: true,
                        isRecommended: true,
                        hasMatchingProfile: hasMatchedProfile,
                        statusHint: hasMatchedProfile ? "已匹配企业级 In-House 描述文件" : "Enterprise 企业账号自动托管就绪",
                        blockingReason: nil
                    )
                }
                let accountHint = xcodeTeam.map { "当前 Team 为 \($0.teamType) 类型，非 Enterprise 企业账号。" } ?? "未检测到企业级 In-House 描述文件。"
                return PackagingTypeAvailability(
                    type: type,
                    recommendedConfiguration: matchedConfig,
                    canPackage: false,
                    isRecommended: false,
                    hasMatchingProfile: false,
                    statusHint: "仅限 Enterprise 企业账号",
                    blockingReason: "\(accountHint) 仅 Apple Developer Enterprise Program (In-House) 账号支持企业包导出。"
                )
            }
        }
    }

    /// 动态评估当前工程 + 当前签名配置 + 所选打包类型是否具备完整打包能力
    static func evaluateReadiness(
        scan: ProjectScanResult,
        packagingType: PackagingType? = nil,
        signingMode: SigningMode,
        manualIdentity: String,
        manualProfileUUID: String,
        hasXcodebuild: Bool = true
    ) -> BuildReadinessReport {
        var items: [BuildReadinessItem] = []

        // 1. Xcode 工具链检查
        if hasXcodebuild {
            items.append(BuildReadinessItem(
                id: "xcode",
                title: "Xcode 编译环境",
                detail: "xcodebuild 已就绪",
                severity: .passed
            ))
        } else {
            items.append(BuildReadinessItem(
                id: "xcode",
                title: "缺少 Xcode 工具链",
                detail: "未检测到可用的 xcodebuild，无法执行 iOS 编译归档",
                severity: .blocker,
                suggestion: "请安装 Xcode 并在终端执行 xcode-select --switch 指向 Xcode.app"
            ))
        }

        // 2. 工程容器 & Scheme
        if (scan.workspacePath != nil || scan.xcodeprojPath != nil) && !scan.primarySchemes.isEmpty {
            items.append(BuildReadinessItem(
                id: "container",
                title: "工程结构与 Scheme",
                detail: "\(scan.buildContainerDescription) · \(scan.primarySchemes.count) 个主 Scheme",
                severity: .passed
            ))
        } else {
            items.append(BuildReadinessItem(
                id: "container",
                title: "工程结构不完整",
                detail: "未检测到有效的 .xcworkspace / .xcodeproj 或可编译 Scheme",
                severity: .blocker,
                suggestion: "请确认导入的是包含有效 iOS 工程的目录"
            ))
        }

        // 3. 混编项目前置依赖检查（Flutter / React Native）
        let dep = scan.dependencyStatus
        switch dep.techStack {
        case .flutter:
            if dep.flutterGeneratedReady {
                items.append(BuildReadinessItem(
                    id: "flutter",
                    title: "Flutter 混编环境",
                    detail: "ios/Flutter/Generated.xcconfig 已生成",
                    severity: .passed
                ))
            } else {
                items.append(BuildReadinessItem(
                    id: "flutter",
                    title: "Flutter 依赖未初始化",
                    detail: dep.hybridIssueSummary ?? "缺少 ios/Flutter/Generated.xcconfig",
                    severity: .blocker,
                    suggestion: "请先执行 flutter pub get 生成 iOS 混编配置",
                    quickAction: .flutterPubGet
                ))
            }
        case .reactNative:
            if dep.nodeModulesReady {
                items.append(BuildReadinessItem(
                    id: "rn",
                    title: "React Native 混编依赖",
                    detail: "node_modules 已就绪（\(dep.reactNativeVersion ?? "RN")）",
                    severity: .passed
                ))
            } else {
                items.append(BuildReadinessItem(
                    id: "rn",
                    title: "缺少 node_modules 依赖",
                    detail: dep.hybridIssueSummary ?? "未检测到 node_modules，React Native 无法打包 JS Bundle 与原生模块",
                    severity: .blocker,
                    suggestion: "请先执行 \(dep.reactNativePackageManager ?? "npm") install 安装依赖",
                    quickAction: .nodeInstall
                ))
            }
        case .nativeIOS, .hybridOther:
            break
        }

        // 4. CocoaPods 完整性检查
        if dep.usesCocoaPods {
            if dep.cocoaPodsHealth == .healthy {
                items.append(BuildReadinessItem(
                    id: "pods",
                    title: "CocoaPods 依赖",
                    detail: "\(dep.podCount) 个 Pod 依赖完整且锁文件一致",
                    severity: .passed
                ))
            } else {
                items.append(BuildReadinessItem(
                    id: "pods",
                    title: "CocoaPods 依赖不完整",
                    detail: dep.cocoaPodsIssueSummary ?? "Pods 未安装或锁文件不一致",
                    severity: .warning,
                    suggestion: "点击一键执行 pod install 修复，或打包时自动修复",
                    quickAction: .podInstall
                ))
            }
        }

        // 5. 签名证书与描述文件能力评估（区分手动签名与自动签名）
        let hasValidCert = !scan.signingIdentities.isEmpty
        if signingMode == .manual {
            let selectedProfile = scan.allLocalProfiles.first(where: { $0.uuid == manualProfileUUID })
            let hasCert = !manualIdentity.isEmpty && scan.signingIdentities.contains(where: { $0.name == manualIdentity })

            if !hasCert {
                items.append(BuildReadinessItem(
                    id: "signing",
                    title: "未选择有效的本地签名证书",
                    detail: hasValidCert ? "请在「手动签名」中选择钥匙串中的代码签名证书" : "本机钥匙串未检测到任何有效的代码签名证书 (.p12)",
                    severity: .blocker,
                    suggestion: "在打包页选择本地证书，或先双击安装 .p12 证书到钥匙串"
                ))
            } else if selectedProfile == nil {
                items.append(BuildReadinessItem(
                    id: "signing",
                    title: "未选择描述文件 (.mobileprovision)",
                    detail: "手动签名模式必须指定有效的本地描述文件",
                    severity: .blocker,
                    suggestion: "请选择本机描述文件或点击「导入 .mobileprovision」"
                ))
            } else if let prof = selectedProfile, prof.isExpired {
                items.append(BuildReadinessItem(
                    id: "signing",
                    title: "所选描述文件已过期",
                    detail: "描述文件「\(prof.name)」已超过有效期",
                    severity: .blocker,
                    suggestion: "请导入或切换为未过期的描述文件"
                ))
            } else if let prof = selectedProfile {
                let bundleMatch = scan.bundleIdentifier.isEmpty || prof.matches(bundleIdentifier: scan.bundleIdentifier)
                items.append(BuildReadinessItem(
                    id: "signing",
                    title: "手动签名已就绪",
                    detail: "证书与描述文件「\(prof.name)」(\(prof.profileType.rawValue)) 已配置" + (bundleMatch ? "" : "（注意：App ID 与当前 Bundle ID 不完全一致）"),
                    severity: bundleMatch ? .passed : .warning
                ))
            }
        } else {
            // 工程默认或 Automatic 模式
            let isManualInProject = scan.codeSignStyle.lowercased() == "manual"
            let validMatchedProfiles = scan.matchedProfiles.filter { !$0.isExpired }

            if !hasValidCert {
                items.append(BuildReadinessItem(
                    id: "signing",
                    title: "本机缺少有效代码签名证书",
                    detail: "钥匙串中未发现任何有效的 iOS 签名证书，无法生成真机可安装的 IPA",
                    severity: .blocker,
                    suggestion: "请在 Xcode 登录开发者账号下载证书，或双击导入团队提供的 .p12 证书后切换「手动签名」",
                    quickAction: .switchToManualSigning
                ))
            } else if scan.developmentTeam.isEmpty && validMatchedProfiles.isEmpty {
                items.append(BuildReadinessItem(
                    id: "signing",
                    title: "未配置签名团队或描述文件",
                    detail: "工程未设置 DEVELOPMENT_TEAM 且未匹配到本地描述文件",
                    severity: .blocker,
                    suggestion: "若未登录 Apple 开发者账号，建议切换为「手动签名」并选择本地证书与 .mobileprovision",
                    quickAction: .switchToManualSigning
                ))
            } else if isManualInProject && validMatchedProfiles.isEmpty {
                items.append(BuildReadinessItem(
                    id: "signing",
                    title: "手动签名工程缺少匹配描述文件",
                    detail: "工程配置为 Manual 签名，但本机未找到匹配 \(scan.bundleIdentifier) 的有效描述文件",
                    severity: .blocker,
                    suggestion: "请切换为「手动签名」并导入对应的 .mobileprovision 文件",
                    quickAction: .switchToManualSigning
                ))
            } else {
                let summary = validMatchedProfiles.isEmpty
                    ? "自动签名（Team: \(scan.developmentTeam)）· 若未在 Xcode 登录 Apple 账号可随时切换手动签名"
                    : "已检测到 \(scan.signingIdentities.count) 个签名证书与 \(validMatchedProfiles.count) 个有效描述文件"
                items.append(BuildReadinessItem(
                    id: "signing",
                    title: "签名与描述文件",
                    detail: summary,
                    severity: validMatchedProfiles.isEmpty ? .warning : .passed,
                    suggestion: validMatchedProfiles.isEmpty ? "如果未在 Xcode 登录 Apple 账号，建议改用「手动签名」" : nil,
                    quickAction: validMatchedProfiles.isEmpty ? .switchToManualSigning : nil
                ))
            }
        }

        // 6. 所选打包类型的专项兼容性校验（提前拦截，杜绝点击打包后中途失败）
        if let targetType = packagingType {
            let typeEvaluations = evaluatePackagingTypes(
                scan: scan,
                signingMode: signingMode,
                manualIdentity: manualIdentity,
                manualProfileUUID: manualProfileUUID
            )
            if let currentEval = typeEvaluations.first(where: { $0.type == targetType }), !currentEval.canPackage {
                let hasAnyOtherSupported = typeEvaluations.contains(where: \.canPackage)
                items.append(BuildReadinessItem(
                    id: "packaging-type-\(targetType.rawValue)",
                    title: "不支持当前打包类型：\(targetType.title)",
                    detail: currentEval.blockingReason ?? currentEval.statusHint,
                    severity: .blocker,
                    suggestion: hasAnyOtherSupported
                        ? "请切换为本机已支持的打包类型，或导入对应的发布证书与描述文件。"
                        : "请先在钥匙串安装有效签名证书并配置对应的描述文件。",
                    quickAction: hasAnyOtherSupported ? .switchToSupportedPackagingType : .importProvisioningProfile
                ))
            }
        }

        // 7. Git 工作区与远端同步提示（未提交 / 未拉取提醒）
        if scan.gitInfo.isGitRepo {
            if scan.gitInfo.hasOngoingGitOperation {
                items.append(BuildReadinessItem(
                    id: "git-ongoing-op",
                    title: "Git 处于 Merge / Rebase 中间状态",
                    detail: "检测到当前仓库存在未完成的合并或变基操作，直接编译可能包含冲突标记",
                    severity: .warning
                ))
            }
            if scan.gitInfo.behindCount > 0 {
                let upstreamLabel = scan.gitInfo.upstreamBranch.isEmpty ? "远端分支" : scan.gitInfo.upstreamBranch
                items.append(BuildReadinessItem(
                    id: "git-behind",
                    title: "有 \(scan.gitInfo.behindCount) 个远端提交未拉取",
                    detail: "当前分支落后 \(upstreamLabel) 共 \(scan.gitInfo.behindCount) 个提交，建议先拉取最新代码再打包",
                    severity: .warning
                ))
            }
            if scan.gitInfo.hasUncommittedChanges {
                items.append(BuildReadinessItem(
                    id: "git-dirty",
                    title: "Git 工作区有未提交修改",
                    detail: "检测到 \(scan.gitInfo.modifiedFileCount) 处本地变更（\(scan.gitInfo.stagedOrModifiedCount) 处已修改、\(scan.gitInfo.untrackedCount) 个未跟踪）",
                    severity: .warning
                ))
            }
        }

        let status: BuildReadinessStatus
        if items.contains(where: { $0.severity == .blocker }) {
            status = .blocked
        } else if items.contains(where: { $0.severity == .warning }) {
            status = .readyWithWarnings
        } else {
            status = .ready
        }

        return BuildReadinessReport(status: status, items: items)
    }

    /// 导入本地 .mobileprovision 描述文件到 Xcode 目录并解析返回详情
    static func importProvisioningProfile(from sourcePath: String) async -> ProvisioningProfileInfo? {
        guard let parsed = await parseProvisioningProfile(at: sourcePath) else {
            return nil
        }
        let fm = FileManager.default
        let destDir = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Developer/Xcode/UserData/Provisioning Profiles", isDirectory: true)
        try? fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        let destURL = destDir.appendingPathComponent("\(parsed.uuid).mobileprovision")
        if destURL.path != sourcePath {
            try? fm.removeItem(at: destURL)
            try? fm.copyItem(atPath: sourcePath, toPath: destURL.path)
        }
        var updated = parsed
        updated.filePath = destURL.path
        return updated
    }

    /// 扫描系统工具链环境状态（含 Xcode、CocoaPods、Flutter、Node 及软件专属存储目录占用）
    static func inspectToolchainEnvironment() async -> ToolchainEnvironmentInfo {
        async let xcodeVerRes = ShellRunner.run(executable: "/usr/bin/xcodebuild", arguments: ["-version"])
        async let xcodePathRes = ShellRunner.run(executable: "/usr/bin/xcode-select", arguments: ["-p"])
        async let altoolRes = ShellRunner.run(executable: "/usr/bin/xcrun", arguments: ["--find", "altool"])
        async let gitRes = ShellRunner.run(executable: "/usr/bin/which", arguments: ["git"])
        async let podRes = ShellRunner.runShell("pod --version")
        async let flutterRes = ShellRunner.runShell("flutter --version 2>/dev/null | head -n 1")
        async let nodeRes = ShellRunner.runShell("node -v 2>/dev/null")
        async let identitiesRes = loadSigningIdentities()
        async let profilesRes = loadAllProvisioningProfiles()

        let xcodeVer = await xcodeVerRes
        let xcodePath = await xcodePathRes
        let altool = await altoolRes
        let git = await gitRes
        let pod = await podRes
        let flutter = await flutterRes
        let node = await nodeRes
        let identities = await identitiesRes
        let profiles = await profilesRes

        let cleanedXcode = xcodeVer.stdout
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: " · ")

        let vaultPath = managedArchivesRootDirectory()
        let vaultSize = computeDirectorySize(atPath: vaultPath)

        return ToolchainEnvironmentInfo(
            xcodeVersion: cleanedXcode.isEmpty ? "未检测到 Xcode" : cleanedXcode,
            xcodePath: xcodePath.stdout.trimmingCharacters(in: .whitespacesAndNewlines),
            hasXcodebuild: xcodeVer.succeeded,
            hasAltool: altool.succeeded,
            hasGit: git.succeeded,
            hasCocoaPods: pod.succeeded && !pod.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            cocoaPodsVersion: pod.stdout.trimmingCharacters(in: .whitespacesAndNewlines),
            hasFlutter: flutter.succeeded && !flutter.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            flutterVersion: flutter.stdout.trimmingCharacters(in: .whitespacesAndNewlines),
            hasNode: node.succeeded && !node.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            nodeVersion: node.stdout.trimmingCharacters(in: .whitespacesAndNewlines),
            signingIdentityCount: identities.count,
            provisioningProfileCount: profiles.count,
            managedVaultPath: vaultPath,
            managedVaultSizeBytes: vaultSize
        )
    }

    static func computeDirectorySize(atPath path: String) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(atPath: path) else { return 0 }
        var total: Int64 = 0
        while let item = enumerator.nextObject() as? String {
            let full = URL(fileURLWithPath: path).appendingPathComponent(item).path
            if let attrs = try? fm.attributesOfItem(atPath: full),
               let size = attrs[.size] as? Int64 {
                total += size
            }
        }
        return total
    }

    static func updateVersionAndBuild(
        projectRoot: String,
        xcodeprojPath: String?,
        newVersion: String?,
        newBuild: String?
    ) async -> Bool {
        guard let xcodeprojPath else { return false }
        let pbxPath = URL(fileURLWithPath: xcodeprojPath).appendingPathComponent("project.pbxproj").path
        guard FileManager.default.fileExists(atPath: pbxPath),
              var content = try? String(contentsOfFile: pbxPath, encoding: .utf8) else {
            return false
        }

        var modified = false
        if let ver = newVersion?.trimmingCharacters(in: .whitespacesAndNewlines), !ver.isEmpty {
            let regex = try? NSRegularExpression(pattern: #"(MARKETING_VERSION\s*=\s*)([^;]+)(;)"#)
            let range = NSRange(content.startIndex..., in: content)
            let updated = regex?.stringByReplacingMatches(in: content, options: [], range: range, withTemplate: "$1\(ver)$3")
            if let updated, updated != content {
                content = updated
                modified = true
            }
        }
        if let bld = newBuild?.trimmingCharacters(in: .whitespacesAndNewlines), !bld.isEmpty {
            let regex = try? NSRegularExpression(pattern: #"(CURRENT_PROJECT_VERSION\s*=\s*)([^;]+)(;)"#)
            let range = NSRange(content.startIndex..., in: content)
            let updated = regex?.stringByReplacingMatches(in: content, options: [], range: range, withTemplate: "$1\(bld)$3")
            if let updated, updated != content {
                content = updated
                modified = true
            }
        }

        if modified {
            do {
                try content.write(toFile: pbxPath, atomically: true, encoding: .utf8)
                return true
            } catch {
                return false
            }
        }
        return false
    }

    // MARK: - Private Discovery & Parsers

    private struct ContainerDiscovery {
        var iosDirectory: String
        var workspace: String?
        var xcodeproj: String?
    }

    private static func discoverContainers(in rootPath: String) -> ContainerDiscovery {
        let fm = FileManager.default
        let rootURL = URL(fileURLWithPath: rootPath)

        // 优先检查常见 iOS 工程位置：根目录、ios/、iOS/、platforms/ios/
        let candidateDirs = [
            rootPath,
            rootURL.appendingPathComponent("ios").path,
            rootURL.appendingPathComponent("iOS").path,
            rootURL.appendingPathComponent("platforms/ios").path
        ]

        for dir in candidateDirs {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue,
                  let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            let workspaces = entries.filter { $0.hasSuffix(".xcworkspace") && $0 != "project.xcworkspace" }.sorted()
            let projects = entries.filter { $0.hasSuffix(".xcodeproj") && $0 != "Pods.xcodeproj" }.sorted()
            if !workspaces.isEmpty || !projects.isEmpty {
                return ContainerDiscovery(
                    iosDirectory: dir,
                    workspace: workspaces.first.map { URL(fileURLWithPath: dir).appendingPathComponent($0).path },
                    xcodeproj: projects.first.map { URL(fileURLWithPath: dir).appendingPathComponent($0).path }
                )
            }
        }

        // 回退扫描一级子目录
        if let entries = try? fm.contentsOfDirectory(atPath: rootPath) {
            for entry in entries where !entry.hasPrefix(".") && entry != "Pods" && entry != "build" && entry != "node_modules" {
                let subPath = rootURL.appendingPathComponent(entry).path
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: subPath, isDirectory: &isDir), isDir.boolValue,
                   let subEntries = try? fm.contentsOfDirectory(atPath: subPath) {
                    let subWs = subEntries.first(where: { $0.hasSuffix(".xcworkspace") && $0 != "project.xcworkspace" })
                    let subProj = subEntries.first(where: { $0.hasSuffix(".xcodeproj") && $0 != "Pods.xcodeproj" })
                    if subWs != nil || subProj != nil {
                        return ContainerDiscovery(
                            iosDirectory: subPath,
                            workspace: subWs.map { URL(fileURLWithPath: subPath).appendingPathComponent($0).path },
                            xcodeproj: subProj.map { URL(fileURLWithPath: subPath).appendingPathComponent($0).path }
                        )
                    }
                }
            }
        }

        return ContainerDiscovery(iosDirectory: rootPath, workspace: nil, xcodeproj: nil)
    }

    private struct XcodeListOutput: Sendable {
        var name: String?
        var schemes: [String] = []
        var configurations: [String] = []
        var targets: [String] = []
    }

    private static func fetchXcodeList(projectPath: String?, workspacePath: String?) async -> XcodeListOutput {
        var args = ["-list", "-json"]
        if let ws = workspacePath {
            args += ["-workspace", ws]
        } else if let proj = projectPath {
            args += ["-project", proj]
        } else {
            return XcodeListOutput()
        }

        let res = await ShellRunner.run(executable: "/usr/bin/xcodebuild", arguments: args)
        guard let data = res.stdout.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return XcodeListOutput()
        }

        if let wsDict = json["workspace"] as? [String: Any] {
            return XcodeListOutput(
                name: wsDict["name"] as? String,
                schemes: wsDict["schemes"] as? [String] ?? []
            )
        }
        if let projDict = json["project"] as? [String: Any] {
            return XcodeListOutput(
                name: projDict["name"] as? String,
                schemes: projDict["schemes"] as? [String] ?? [],
                configurations: projDict["configurations"] as? [String] ?? [],
                targets: projDict["targets"] as? [String] ?? []
            )
        }
        return XcodeListOutput()
    }

    private static func fetchBuildSettings(
        workspacePath: String?,
        xcodeprojPath: String?,
        scheme: String,
        configuration: String
    ) async -> [String: String] {
        var args = ["-showBuildSettings"]
        if let ws = workspacePath {
            args += ["-workspace", ws]
        } else if let proj = xcodeprojPath {
            args += ["-project", proj]
        }
        args += ["-scheme", scheme, "-configuration", configuration]

        let res = await ShellRunner.run(executable: "/usr/bin/xcodebuild", arguments: args)
        var dict: [String: String] = [:]
        for line in res.stdout.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let eqRange = trimmed.range(of: " = ") else { continue }
            let key = String(trimmed[..<eqRange.lowerBound])
            let val = String(trimmed[eqRange.upperBound...])
            if dict[key] == nil {
                dict[key] = val
            }
        }
        return dict
    }

    private static func inspectGitRepository(at rootPath: String) async -> GitRepositoryInfo {
        let wtStatus = await GitService.inspectWorkingTree(at: rootPath)
        guard wtStatus.isGitRepo else {
            return GitRepositoryInfo(isGitRepo: false)
        }

        async let remoteTask = ShellRunner.run(executable: "/usr/bin/git", arguments: ["-C", rootPath, "remote", "get-url", "origin"])
        async let tagTask = ShellRunner.run(executable: "/usr/bin/git", arguments: ["-C", rootPath, "describe", "--tags", "--abbrev=0"])
        async let historyTask = ShellRunner.run(executable: "/usr/bin/git", arguments: ["-C", rootPath, "log", "-15", "--pretty=format:%h\u{1F}%s\u{1F}%an\u{1F}%ar\u{1F}%ad", "--date=short"])

        let remoteURL = (await remoteTask).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let latestTag = (await tagTask).succeeded ? (await tagTask).stdout.trimmingCharacters(in: .whitespacesAndNewlines) : ""

        var commitItems: [GitCommitItem] = []
        let historyOutput = (await historyTask).stdout
        for line in historyOutput.split(separator: "\n") {
            let parts = String(line).split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
            if parts.count >= 5 {
                commitItems.append(GitCommitItem(
                    hash: parts[0],
                    message: parts[1],
                    author: parts[2],
                    relativeDate: parts[3],
                    isoDate: parts[4]
                ))
            }
        }

        let latest = commitItems.first
        let recentBulletLines = commitItems.prefix(10).map { "- \($0.message) (\($0.hash))" }

        return GitRepositoryInfo(
            isGitRepo: true,
            currentBranch: wtStatus.currentBranch,
            shortCommitHash: latest?.hash ?? "",
            latestCommitMessage: latest?.message ?? "",
            latestCommitAuthor: latest?.author ?? "",
            latestCommitDate: latest?.relativeDate ?? "",
            hasUncommittedChanges: wtStatus.hasUncommittedChanges,
            modifiedFileCount: wtStatus.totalDirtyCount,
            stagedOrModifiedCount: wtStatus.stagedOrModifiedCount,
            untrackedCount: wtStatus.untrackedCount,
            changedFiles: wtStatus.changedFiles,
            upstreamBranch: wtStatus.upstreamBranch,
            behindCount: wtStatus.behindCount,
            aheadCount: wtStatus.aheadCount,
            hasOngoingGitOperation: wtStatus.hasOngoingGitOperation,
            remoteURL: remoteURL,
            latestTag: latestTag,
            recentCommits: recentBulletLines,
            commitHistory: commitItems
        )
    }

    private static func inspectDependencies(repoRoot: String, iosDir: String) async -> DependencyStatus {
        let fm = FileManager.default
        let repoURL = URL(fileURLWithPath: repoRoot)
        let iosURL = URL(fileURLWithPath: iosDir)
        var status = DependencyStatus()

        // 1. 混编技术栈识别：Flutter / React Native / Capacitor / Cordova
        let pubspecPath = repoURL.appendingPathComponent("pubspec.yaml").path
        let packageJSONPath = repoURL.appendingPathComponent("package.json").path

        if fm.fileExists(atPath: pubspecPath),
           let pubspec = try? String(contentsOfFile: pubspecPath, encoding: .utf8),
           pubspec.contains("flutter:") {
            status.techStack = .flutter
            let generatedXcconfig = iosURL.appendingPathComponent("Flutter/Generated.xcconfig").path
            if fm.fileExists(atPath: generatedXcconfig) {
                status.flutterGeneratedReady = true
                if let genStr = try? String(contentsOfFile: generatedXcconfig, encoding: .utf8),
                   let verLine = genStr.split(separator: "\n").first(where: { $0.contains("FLUTTER_BUILD_NAME=") }) {
                    status.flutterVersionHint = String(verLine.replacingOccurrences(of: "FLUTTER_BUILD_NAME=", with: ""))
                }
            } else {
                status.flutterGeneratedReady = false
                status.hybridIssueSummary = "缺少 ios/Flutter/Generated.xcconfig，请先执行 flutter pub get"
            }
        } else if fm.fileExists(atPath: packageJSONPath),
                  let data = try? Data(contentsOf: URL(fileURLWithPath: packageJSONPath)),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let deps = (json["dependencies"] as? [String: Any]) ?? [:]
            let devDeps = (json["devDependencies"] as? [String: Any]) ?? [:]
            if let rnVer = (deps["react-native"] as? String) ?? (devDeps["react-native"] as? String) {
                status.techStack = .reactNative
                status.reactNativeVersion = rnVer
                if fm.fileExists(atPath: repoURL.appendingPathComponent("yarn.lock").path) {
                    status.reactNativePackageManager = "yarn"
                } else if fm.fileExists(atPath: repoURL.appendingPathComponent("pnpm-lock.yaml").path) {
                    status.reactNativePackageManager = "pnpm"
                } else {
                    status.reactNativePackageManager = "npm"
                }
                let nodeModulesPath = repoURL.appendingPathComponent("node_modules/react-native").path
                status.nodeModulesReady = fm.fileExists(atPath: nodeModulesPath)
                if !status.nodeModulesReady {
                    status.hybridIssueSummary = "未检测到 node_modules/react-native，请先安装 JS 依赖"
                }
            } else if deps["@capacitor/core"] != nil || fm.fileExists(atPath: repoURL.appendingPathComponent("config.xml").path) {
                status.techStack = .hybridOther
            }
        }

        // 2. CocoaPods 检测（在 iosDir 下查找 Podfile 与 Pods）
        let podfile = iosURL.appendingPathComponent("Podfile").path
        if fm.fileExists(atPath: podfile) {
            status.usesCocoaPods = true
            let podsDir = iosURL.appendingPathComponent("Pods")
            let podsPbx = podsDir.appendingPathComponent("Pods.xcodeproj/project.pbxproj").path
            let podfileLock = iosURL.appendingPathComponent("Podfile.lock").path
            let manifestLock = podsDir.appendingPathComponent("Manifest.lock").path

            if let lockStr = try? String(contentsOfFile: podfileLock, encoding: .utf8) {
                let podLines = lockStr.components(separatedBy: "\n").filter { $0.hasPrefix("  - ") && !$0.contains("/") }
                status.podCount = podLines.count
            }

            if !fm.fileExists(atPath: podsPbx) {
                status.cocoaPodsHealth = .needsRepair
                status.cocoaPodsIssueSummary = "缺少 Pods/Pods.xcodeproj，尚未安装依赖"
            } else if !fm.fileExists(atPath: manifestLock) {
                status.cocoaPodsHealth = .needsRepair
                status.cocoaPodsIssueSummary = "缺少 Pods/Manifest.lock"
            } else if let a = try? String(contentsOfFile: podfileLock, encoding: .utf8),
                      let b = try? String(contentsOfFile: manifestLock, encoding: .utf8),
                      a != b {
                status.cocoaPodsHealth = .needsRepair
                status.cocoaPodsIssueSummary = "Podfile.lock 与 Pods/Manifest.lock 不一致"
            } else {
                let supportFilesDir = podsDir.appendingPathComponent("Target Support Files")
                if let contents = try? fm.contentsOfDirectory(atPath: supportFilesDir.path), !contents.isEmpty {
                    status.cocoaPodsHealth = .healthy
                } else {
                    status.cocoaPodsHealth = .needsRepair
                    status.cocoaPodsIssueSummary = "Pods/Target Support Files 缺失"
                }
            }
        }

        // 3. Swift Package Manager
        var resolvedPath: String? = [
            iosURL.appendingPathComponent("Package.resolved").path,
            repoURL.appendingPathComponent("Package.resolved").path
        ].first(where: { fm.fileExists(atPath: $0) })

        if resolvedPath == nil, let entries = try? fm.contentsOfDirectory(atPath: iosDir) {
            for e in entries where e.hasSuffix(".xcworkspace") || e.hasSuffix(".xcodeproj") {
                let c1 = iosURL.appendingPathComponent(e).appendingPathComponent("xcshareddata/swiftpm/Package.resolved").path
                let c2 = iosURL.appendingPathComponent(e).appendingPathComponent("project.xcworkspace/xcshareddata/swiftpm/Package.resolved").path
                if fm.fileExists(atPath: c1) { resolvedPath = c1; break }
                if fm.fileExists(atPath: c2) { resolvedPath = c2; break }
            }
        }
        if let resolvedPath,
           let data = try? Data(contentsOf: URL(fileURLWithPath: resolvedPath)),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            status.usesSPM = true
            if let pins = json["pins"] as? [[String: Any]] {
                status.spmPackageNames = pins.compactMap { $0["identity"] as? String }
            } else if let obj = json["object"] as? [String: Any], let pins = obj["pins"] as? [[String: Any]] {
                status.spmPackageNames = pins.compactMap { $0["package"] as? String }
            }
        }

        // 4. Carthage & Fastlane & 本地嵌入 Frameworks/SDKs
        status.usesCarthage = fm.fileExists(atPath: iosURL.appendingPathComponent("Cartfile").path)
        let fastfilePaths = [
            repoURL.appendingPathComponent("fastlane/Fastfile").path,
            iosURL.appendingPathComponent("fastlane/Fastfile").path
        ]
        if let fastfile = fastfilePaths.first(where: { fm.fileExists(atPath: $0) }),
           let content = try? String(contentsOfFile: fastfile, encoding: .utf8) {
            status.usesFastlane = true
            let regex = try? NSRegularExpression(pattern: #"lane\s+:([A-Za-z0-9_]+)"#)
            let range = NSRange(content.startIndex..., in: content)
            let matches = regex?.matches(in: content, options: [], range: range) ?? []
            status.fastlaneLanes = matches.compactMap { match in
                Range(match.range(at: 1), in: content).map { String(content[$0]) }
            }
        }

        status.localFrameworks = discoverLocalFrameworks(in: iosDir)

        return status
    }

    private static func discoverLocalFrameworks(in iosDir: String) -> [String] {
        let fm = FileManager.default
        let iosURL = URL(fileURLWithPath: iosDir)
        var discovered: Set<String> = []

        // 扫描常见的本地 Framework / Frameworks / SDKs 目录及 .framework / .xcframework
        let commonDirs = ["Framework", "Frameworks", "SDK", "SDKs", "Vendor", "Libs"]
        for dirName in commonDirs {
            let dirPath = iosURL.appendingPathComponent(dirName).path
            guard let entries = try? fm.contentsOfDirectory(atPath: dirPath) else { continue }
            for entry in entries where !entry.hasPrefix(".") {
                let clean = entry
                    .replacingOccurrences(of: ".xcframework", with: "")
                    .replacingOccurrences(of: ".framework", with: "")
                if !clean.isEmpty {
                    discovered.insert(clean)
                }
            }
        }

        // 同时扫描工程根目录下直接放置的 .framework / .xcframework
        if let rootEntries = try? fm.contentsOfDirectory(atPath: iosDir) {
            for entry in rootEntries where entry.hasSuffix(".framework") || entry.hasSuffix(".xcframework") {
                let clean = entry
                    .replacingOccurrences(of: ".xcframework", with: "")
                    .replacingOccurrences(of: ".framework", with: "")
                if !clean.isEmpty { discovered.insert(clean) }
            }
        }

        return discovered.sorted()
    }

    private static func parseInfoPlist(iosDir: String, relativePath: String, fallbackProductName: String) -> InfoPlistSummary {
        var summary = InfoPlistSummary()
        guard !relativePath.isEmpty else { return summary }
        let fullPath = relativePath.hasPrefix("/")
            ? relativePath
            : URL(fileURLWithPath: iosDir).appendingPathComponent(relativePath).path
        summary.path = fullPath

        guard let data = try? Data(contentsOf: URL(fileURLWithPath: fullPath)),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return summary
        }

        if let disp = plist["CFBundleDisplayName"] as? String, !disp.contains("$(") {
            summary.displayName = disp
        } else if let name = plist["CFBundleName"] as? String, !name.contains("$(") {
            summary.displayName = name
        } else {
            summary.displayName = fallbackProductName
        }

        if let region = plist["CFBundleDevelopmentRegion"] as? String, !region.isEmpty, !region.contains("$(") {
            summary.developmentRegion = region
        }

        if let urlTypes = plist["CFBundleURLTypes"] as? [[String: Any]] {
            var schemes: [String] = []
            for item in urlTypes {
                if let list = item["CFBundleURLSchemes"] as? [String] {
                    schemes.append(contentsOf: list.filter { !$0.isEmpty })
                }
            }
            summary.urlSchemes = Array(Set(schemes)).sorted()
        }

        if let querySchemes = plist["LSApplicationQueriesSchemes"] as? [String] {
            let unique = Array(Set(querySchemes.filter { !$0.isEmpty })).sorted()
            summary.applicationQueriesSchemes = unique
        }

        // 动态发现 Info.plist 中配置的所有隐私权限声明 (NS*UsageDescription)
        let knownPermissionLabels: [String: String] = [
            "NSCameraUsageDescription": "相机",
            "NSMicrophoneUsageDescription": "麦克风",
            "NSPhotoLibraryUsageDescription": "相册读取",
            "NSPhotoLibraryAddUsageDescription": "相册写入",
            "NSLocationWhenInUseUsageDescription": "使用期间定位",
            "NSLocationAlwaysAndWhenInUseUsageDescription": "始终定位",
            "NSLocationAlwaysUsageDescription": "后台定位",
            "NSUserTrackingUsageDescription": "ATT 广告追踪",
            "NSBluetoothAlwaysUsageDescription": "蓝牙",
            "NSBluetoothPeripheralUsageDescription": "蓝牙外设",
            "NSContactsUsageDescription": "通讯录",
            "NSCalendarsUsageDescription": "日历",
            "NSRemindersUsageDescription": "提醒事项",
            "NSFaceIDUsageDescription": "Face ID",
            "NSLocalNetworkUsageDescription": "本地网络",
            "NSAppleMusicUsageDescription": "媒体资料库",
            "NSSpeechRecognitionUsageDescription": "语音识别",
            "NSMotionUsageDescription": "运动与健身",
            "NSHealthShareUsageDescription": "健康数据读取",
            "NSHealthUpdateUsageDescription": "健康数据写入",
            "NFCReaderUsageDescription": "NFC 读写",
            "NSSiriUsageDescription": "Siri",
            "NSHomeKitUsageDescription": "HomeKit"
        ]
        var detectedPerms: [String] = []
        for key in plist.keys.sorted() where key.hasSuffix("UsageDescription") {
            if let label = knownPermissionLabels[key] {
                detectedPerms.append(label)
            } else {
                let fallback = key
                    .replacingOccurrences(of: "UsageDescription", with: "")
                    .replacingOccurrences(of: "^NS", with: "", options: .regularExpression)
                detectedPerms.append(fallback.isEmpty ? key : fallback)
            }
        }
        summary.privacyPermissions = detectedPerms

        // 后台模式 (UIBackgroundModes)
        if let bgModes = plist["UIBackgroundModes"] as? [String], !bgModes.isEmpty {
            let bgLabels: [String: String] = [
                "audio": "后台音频",
                "location": "后台定位",
                "voip": "VoIP 通话",
                "remote-notification": "静默推送",
                "fetch": "后台拉取",
                "processing": "后台任务处理",
                "bluetooth-central": "蓝牙中心",
                "bluetooth-peripheral": "蓝牙外设",
                "nearby-interaction": "近场交互"
            ]
            summary.backgroundModes = bgModes.map { bgLabels[$0] ?? $0 }
        }

        // ATS 仅在 Info.plist 显式配置了 NSAppTransportSecurity 时展示
        if let ats = plist["NSAppTransportSecurity"] as? [String: Any] {
            if let allow = ats["NSAllowsArbitraryLoads"] as? Bool {
                summary.allowsArbitraryLoads = allow
            } else if !ats.isEmpty {
                summary.allowsArbitraryLoads = false
            }
        }

        // 屏幕方向
        if let orientations = plist["UISupportedInterfaceOrientations"] as? [String], !orientations.isEmpty {
            let map: [String: String] = [
                "UIInterfaceOrientationPortrait": "竖屏",
                "UIInterfaceOrientationPortraitUpsideDown": "倒置竖屏",
                "UIInterfaceOrientationLandscapeLeft": "左横屏",
                "UIInterfaceOrientationLandscapeRight": "右横屏"
            ]
            summary.supportedOrientations = orientations.map { map[$0] ?? $0.replacingOccurrences(of: "UIInterfaceOrientation", with: "") }
        }

        // 设备能力要求
        if let caps = plist["UIRequiredDeviceCapabilities"] as? [String], !caps.isEmpty {
            summary.requiredDeviceCapabilities = caps
        }

        // 强制外观模式
        if let style = plist["UIUserInterfaceStyle"] as? String, !style.isEmpty {
            summary.userInterfaceStyle = style
        }

        // 出口合规声明
        if let enc = plist["ITSAppUsesNonExemptEncryption"] as? Bool {
            summary.usesNonExemptEncryption = enc
        }

        // Scene 多窗口支持
        summary.supportsSceneManifest = plist["UIApplicationSceneManifest"] != nil

        return summary
    }

    private static func readInfoPlistRawString(iosDir: String, relativePath: String, key: String) -> String? {
        guard !relativePath.isEmpty else { return nil }
        let fullPath = relativePath.hasPrefix("/")
            ? relativePath
            : URL(fileURLWithPath: iosDir).appendingPathComponent(relativePath).path
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: fullPath)),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let val = plist[key] as? String,
              !val.contains("$(") else {
            return nil
        }
        return val
    }

    private static func parseEntitlements(iosDir: String, relativePath: String) -> EntitlementSummary {
        var summary = EntitlementSummary()
        var targetPath: String?
        if !relativePath.isEmpty {
            let full = relativePath.hasPrefix("/")
                ? relativePath
                : URL(fileURLWithPath: iosDir).appendingPathComponent(relativePath).path
            if FileManager.default.fileExists(atPath: full) {
                targetPath = full
            }
        }
        if targetPath == nil, let enumerator = FileManager.default.enumerator(atPath: iosDir) {
            while let item = enumerator.nextObject() as? String {
                if item.hasPrefix("Pods/") || item.hasPrefix("build/") || item.hasPrefix(".git/") {
                    enumerator.skipDescendants()
                    continue
                }
                if item.hasSuffix(".entitlements") {
                    targetPath = URL(fileURLWithPath: iosDir).appendingPathComponent(item).path
                    break
                }
            }
        }

        guard let path = targetPath,
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return summary
        }
        summary.path = path

        // 动态遍历 .entitlements 中实际配置的全部能力键，有则展示、无则不展示
        let knownEntitlementLabels: [String: String] = [
            "com.apple.developer.applesignin": "Sign in with Apple",
            "com.apple.developer.icloud-container-identifiers": "iCloud Container",
            "com.apple.developer.icloud-services": "iCloud Services",
            "com.apple.developer.in-app-payments": "Apple Pay",
            "com.apple.developer.networking.wifi-info": "Access Wi-Fi Info",
            "com.apple.developer.healthkit": "HealthKit",
            "com.apple.developer.homekit": "HomeKit",
            "com.apple.developer.siri": "SiriKit",
            "com.apple.developer.nfc.readersession.formats": "NFC Tag Reading",
            "com.apple.developer.networking.networkextension": "Network Extension",
            "com.apple.developer.networking.HotspotConfiguration": "Hotspot Configuration",
            "com.apple.developer.game-center": "Game Center",
            "com.apple.developer.default-data-protection": "Data Protection",
            "com.apple.developer.usernotifications.time-sensitive": "Time Sensitive Notifications",
            "com.apple.developer.usernotifications.communication": "Communication Notifications"
        ]

        var caps: [String] = []
        for key in plist.keys.sorted() {
            switch key {
            case "aps-environment":
                if let aps = plist[key] as? String {
                    summary.apsEnvironment = aps
                    caps.append("Push Notifications (\(aps))")
                }
            case "com.apple.developer.associated-domains":
                if let domains = plist[key] as? [String], !domains.isEmpty {
                    summary.associatedDomains = domains
                    caps.append("Associated Domains (\(domains.count))")
                }
            case "com.apple.security.application-groups":
                if let groups = plist[key] as? [String], !groups.isEmpty {
                    summary.appGroups = groups
                    caps.append("App Groups (\(groups.count))")
                }
            case "keychain-access-groups":
                if let groups = plist[key] as? [String], !groups.isEmpty {
                    summary.keychainAccessGroups = groups
                    caps.append("Keychain Sharing (\(groups.count))")
                }
            default:
                if let label = knownEntitlementLabels[key] {
                    caps.append(label)
                } else {
                    let cleanKey = key
                        .replacingOccurrences(of: "com.apple.developer.", with: "")
                        .replacingOccurrences(of: "com.apple.security.", with: "")
                    caps.append(cleanKey)
                }
            }
        }
        summary.capabilities = caps
        return summary
    }

    private static func findAppIconPath(in iosDir: String, iconSetName: String) -> String? {
        let fm = FileManager.default
        let targetDirName = "\(iconSetName).appiconset"
        guard let enumerator = fm.enumerator(atPath: iosDir) else { return nil }

        var iconSetFullPath: String?
        while let item = enumerator.nextObject() as? String {
            if item.hasPrefix("Pods/") || item.hasPrefix("build/") || item.hasPrefix(".git/") || item.hasPrefix("Framework/") {
                enumerator.skipDescendants()
                continue
            }
            if item.hasSuffix(targetDirName) || item.hasSuffix("AppIcon.appiconset") {
                iconSetFullPath = URL(fileURLWithPath: iosDir).appendingPathComponent(item).path
                break
            }
        }

        guard let iconDir = iconSetFullPath,
              let files = try? fm.contentsOfDirectory(atPath: iconDir) else {
            return nil
        }

        let pngs = files.filter { $0.lowercased().hasSuffix(".png") }
            .map { URL(fileURLWithPath: iconDir).appendingPathComponent($0) }
        return pngs.max { lhs, rhs in
            let s1 = (try? lhs.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let s2 = (try? rhs.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return s1 < s2
        }?.path
    }

    private static func discoverP8Keys(in rootPath: String) -> [String] {
        let fm = FileManager.default
        var results: [String] = []
        let candidateSubdirs = ["scripts", "script", "fastlane", "keys", "Keys", "ios/fastlane", ""]
        for sub in candidateSubdirs {
            let dir = sub.isEmpty ? rootPath : URL(fileURLWithPath: rootPath).appendingPathComponent(sub).path
            guard let enumerator = fm.enumerator(atPath: dir) else { continue }
            while let item = enumerator.nextObject() as? String {
                if item.hasPrefix("Pods/") || item.hasPrefix(".git/") || item.hasPrefix("build/") || item.hasPrefix("node_modules/") {
                    enumerator.skipDescendants()
                    continue
                }
                if item.lowercased().hasSuffix(".p8") {
                    let full = URL(fileURLWithPath: dir).appendingPathComponent(item).path
                    if !results.contains(full) {
                        results.append(full)
                    }
                }
                if item.components(separatedBy: "/").count > 3 {
                    enumerator.skipDescendants()
                }
            }
        }
        return results
    }

    static func loadAllProvisioningProfiles() async -> [ProvisioningProfileInfo] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dirs = [
            "\(home)/Library/Developer/Xcode/UserData/Provisioning Profiles",
            "\(home)/Library/MobileDevice/Provisioning Profiles"
        ]

        var files: [String] = []
        for dir in dirs {
            if let entries = try? FileManager.default.contentsOfDirectory(atPath: dir) {
                for entry in entries where entry.hasSuffix(".mobileprovision") {
                    files.append(URL(fileURLWithPath: dir).appendingPathComponent(entry).path)
                }
            }
        }

        var profiles: [ProvisioningProfileInfo] = []
        var seenUUIDs: Set<String> = []
        for file in files {
            if let info = await parseProvisioningProfile(at: file), !seenUUIDs.contains(info.uuid) {
                seenUUIDs.insert(info.uuid)
                profiles.append(info)
            }
        }
        return profiles.sorted { ($0.expirationDate ?? .distantPast) > ($1.expirationDate ?? .distantPast) }
    }

    private static func parseProvisioningProfile(at path: String) async -> ProvisioningProfileInfo? {
        let res = await ShellRunner.run(executable: "/usr/bin/security", arguments: ["cms", "-D", "-i", path])
        guard res.succeeded,
              let data = res.stdout.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let uuid = plist["UUID"] as? String else {
            return nil
        }

        let name = plist["Name"] as? String ?? uuid
        let teamIDs = plist["TeamIdentifier"] as? [String] ?? []
        let teamName = plist["TeamName"] as? String ?? ""
        let creationDate = plist["CreationDate"] as? Date
        let expirationDate = plist["ExpirationDate"] as? Date
        let entitlements = plist["Entitlements"] as? [String: Any] ?? [:]
        let appID = entitlements["application-identifier"] as? String ?? ""
        let getTaskAllow = entitlements["get-task-allow"] as? Bool ?? false
        let devices = plist["ProvisionedDevices"] as? [String] ?? []
        let provisionsAll = plist["ProvisionsAllDevices"] as? Bool ?? false

        let profileType: ProvisioningProfileType
        if provisionsAll {
            profileType = .enterprise
        } else if !devices.isEmpty {
            profileType = getTaskAllow ? .development : .adHoc
        } else {
            profileType = .appStore
        }

        return ProvisioningProfileInfo(
            uuid: uuid,
            name: name,
            teamID: teamIDs.first ?? "",
            teamName: teamName,
            appIDPattern: appID,
            creationDate: creationDate,
            expirationDate: expirationDate,
            profileType: profileType,
            provisionedDeviceCount: devices.count,
            filePath: path
        )
    }

    static func loadSigningIdentities() async -> [SigningIdentityInfo] {
        let res = await ShellRunner.run(executable: "/usr/bin/security", arguments: ["find-identity", "-v", "-p", "codesigning"])
        guard res.succeeded else { return [] }
        let regex = try? NSRegularExpression(pattern: #"\d+\)\s+([A-F0-9]{40})\s+"([^"]+)""#)
        var items: [SigningIdentityInfo] = []
        for line in res.stdout.split(separator: "\n") {
            let str = String(line)
            let range = NSRange(str.startIndex..., in: str)
            if let match = regex?.firstMatch(in: str, options: [], range: range),
               let r1 = Range(match.range(at: 1), in: str),
               let r2 = Range(match.range(at: 2), in: str) {
                items.append(SigningIdentityInfo(sha1: String(str[r1]), name: String(str[r2])))
            }
        }
        return items
    }

    /// 读取本机 Xcode 已登录的 Apple 开发者账号团队列表（用于精准判断 Automatic 云端自动托管签名能力）
    static func loadXcodeDeveloperTeams() -> [XcodeDeveloperTeamInfo] {
        let plistPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/com.apple.dt.Xcode.plist").path
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: plistPath)),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return []
        }

        var teamsByID: [String: XcodeDeveloperTeamInfo] = [:]
        let sources = [
            plist["IDEProvisioningTeamByIdentifier"] as? [String: Any],
            plist["IDEProvisioningTeams"] as? [String: Any]
        ]

        for source in sources {
            guard let dict = source else { continue }
            for (_, value) in dict {
                guard let teamArray = value as? [[String: Any]] else { continue }
                for item in teamArray {
                    guard let teamID = item["teamID"] as? String, !teamID.isEmpty else { continue }
                    let teamName = (item["teamName"] as? String) ?? teamID
                    let teamType = (item["teamType"] as? String) ?? ""
                    let isFree: Bool
                    if let b = item["isFreeProvisioningTeam"] as? Bool {
                        isFree = b
                    } else if let n = item["isFreeProvisioningTeam"] as? NSNumber {
                        isFree = n.boolValue
                    } else {
                        isFree = teamType.lowercased().contains("personal")
                    }
                    let info = XcodeDeveloperTeamInfo(
                        teamID: teamID,
                        teamName: teamName,
                        teamType: teamType,
                        isFreeProvisioningTeam: isFree
                    )
                    // 优先保留付费团队记录
                    if let existing = teamsByID[teamID] {
                        if existing.isFreeProvisioningTeam && !info.isFreeProvisioningTeam {
                            teamsByID[teamID] = info
                        }
                    } else {
                        teamsByID[teamID] = info
                    }
                }
            }
        }
        return Array(teamsByID.values).sorted { $0.teamName < $1.teamName }
    }

    private static func computePackagingAvailability(
        configurations: [String],
        codeSignStyle: String,
        developmentTeam: String,
        matchedProfiles: [ProvisioningProfileInfo],
        identities: [SigningIdentityInfo],
        matchedXcodeTeam: XcodeDeveloperTeamInfo?
    ) -> [PackagingTypeAvailability] {
        let isAutomatic = codeSignStyle.lowercased() == "automatic"
        let hasTeam = !developmentTeam.isEmpty
        let hasDevIdentity = identities.contains { !$0.isDistribution }
        let hasDistIdentity = identities.contains { $0.isDistribution }
        let hasPaidCloudSigning = isAutomatic && hasTeam && (matchedXcodeTeam?.isPaidDeveloperAccount == true)
        let isFreePersonal = isAutomatic && hasTeam && (matchedXcodeTeam?.isFreeProvisioningTeam == true)
        let isEnterpriseAccount = isAutomatic && hasTeam && (matchedXcodeTeam?.isEnterpriseTeam == true)

        return PackagingType.allCases.map { type in
            let matchedConfig = configurations.first { cfg in
                let lower = cfg.lowercased()
                return type.preferredConfigurationKeywords.contains { lower.contains($0) }
            } ?? (type == .development ? (configurations.first ?? "Debug") : (configurations.last ?? "Release"))

            let validProfiles = matchedProfiles.filter { !$0.isExpired && $0.profileType == type.matchingProfileType }
            let hasProfile = !validProfiles.isEmpty

            let canPackage: Bool
            let hint: String
            let blockingReason: String?

            switch type {
            case .development:
                canPackage = hasPaidCloudSigning || isFreePersonal || (hasDevIdentity && (hasProfile || (isAutomatic && hasTeam)))
                hint = canPackage ? (hasProfile ? "已匹配开发描述文件 · 支持极速封装" : "Xcode 自动托管签名 · 支持极速封装") : "缺少开发证书或 Team ID"
                blockingReason = canPackage ? nil : "缺少有效 Apple Development 证书或描述文件"
            case .adHoc:
                canPackage = !isFreePersonal && (hasPaidCloudSigning || (hasDistIdentity && (hasProfile || (isAutomatic && hasTeam))))
                hint = canPackage ? (hasProfile ? "已匹配 Ad-Hoc 描述文件" : "Xcode 账号自动托管云端签名") : (isFreePersonal ? "免费个人账号不支持 Ad-Hoc" : "缺少 Distribution 发布证书")
                blockingReason = canPackage ? nil : (isFreePersonal ? "免费个人 Apple ID 不支持 Ad-Hoc 内测分发" : "未检测到付费 Xcode 开发者账号或本机 Distribution 证书")
            case .testFlight:
                canPackage = !isFreePersonal && (hasPaidCloudSigning || (hasDistIdentity && (hasProfile || (isAutomatic && hasTeam))))
                hint = canPackage ? (hasProfile ? "已匹配 App Store 描述文件" : "Xcode 账号自动托管签名 · 支持直传") : (isFreePersonal ? "免费个人账号不支持 TestFlight" : "缺少 Distribution 发布证书")
                blockingReason = canPackage ? nil : (isFreePersonal ? "免费个人 Apple ID 不支持 TestFlight 发布" : "未检测到付费 Xcode 开发者账号或本机 Distribution 证书")
            case .enterprise:
                canPackage = isEnterpriseAccount || (hasDistIdentity && hasProfile)
                hint = canPackage ? "已匹配企业级描述文件" : "仅限 Enterprise 企业账号"
                blockingReason = canPackage ? nil : "当前账号不支持 Enterprise 企业包导出"
            }

            return PackagingTypeAvailability(
                type: type,
                recommendedConfiguration: matchedConfig,
                canPackage: canPackage,
                isRecommended: canPackage && (hasProfile || hasPaidCloudSigning),
                hasMatchingProfile: hasProfile,
                statusHint: hint,
                blockingReason: blockingReason
            )
        }
    }
}
