import Foundation
import CryptoKit

nonisolated enum ProjectScannerError: LocalizedError, Sendable {
    case inspectionTimedOut
    case unresolvedExtensions([String])
    case invalidPath(String)
    case noXcodeProjectFound(String)

    var errorDescription: String? {
        switch self {
        case .unresolvedExtensions(let names):
            return "无法确定嵌入扩展的 Bundle ID，请检查对应配置并重扫：" + names.joined(separator: "、")
        case .inspectionTimedOut:
            return "读取工程配置超时。请在 Xcode 确认依赖包已解析后重新扫描。"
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

    static func managedProjectArchiveDirectory(projectName: String, projectID: UUID? = nil) -> String {
        let safeSlug = projectName
            .replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "._-"))
        let folderName = projectID?.uuidString ?? (safeSlug.isEmpty ? "iOSApp" : safeSlug)
        let dir = URL(fileURLWithPath: managedArchivesRootDirectory()).appendingPathComponent(folderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.path
    }

    /// 全面扫描 iOS / Flutter 混编 / React Native 混编工程（携带三态签名资产结果与双层内容摘要热扫描缓存）。
    static func scanProjectWithSigningSnapshot(
        at inputPath: String,
        preferredScheme: String? = nil,
        preferredConfiguration: String? = nil,
        preferredContainerPath: String? = nil,
        developerDir: String = "",
        bypassScanCache: Bool = false,
        signingSnapshotLoader: (@Sendable () async -> SigningAssetLoadSnapshot)? = nil
    ) async throws -> (scan: ProjectScanResult, signingSnapshot: SigningAssetLoadSnapshot) {
        let fm = FileManager.default
        var rootPath = normalizeProjectRoot(from: inputPath)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: rootPath, isDirectory: &isDir), isDir.boolValue else {
            throw ProjectScannerError.invalidPath(rootPath)
        }

        // 若用户直接拖入了真正混编工程（Flutter / RN / Capacitor / Cordova）的 ios/ 子目录，自动向上识别仓库根目录
        // 纯原生 iOS 仓库若仅在根目录放了 commitlint/husky 的 package.json，绝不误判为混编工程
        let parentURL = URL(fileURLWithPath: rootPath).deletingLastPathComponent()
        if URL(fileURLWithPath: rootPath).lastPathComponent.lowercased() == "ios" {
            if isHybridManifestDirectory(parentURL) {
                rootPath = parentURL.path
            }
        }

        let resolvedRootPath = rootPath
        try Task.checkCancellation()
        let container = try await discoverWithDeadline(root: resolvedRootPath, preferred: preferredContainerPath)
        try Task.checkCancellation()
        guard container.workspace != nil || container.xcodeproj != nil else {
            throw ProjectScannerError.noXcodeProjectFound(resolvedRootPath)
        }
        let iosDir = container.iosDirectory
        let generatorKind = detectProjectGenerator(repoRoot: resolvedRootPath, iosDir: iosDir)

        // 先取生效工具链标识，用于构建双层内容摘要缓存键（不依赖 mtime）
        let trimmedDevDir = developerDir.trimmingCharacters(in: .whitespacesAndNewlines)
        let xcodeEnv: [String: String] = trimmedDevDir.isEmpty ? [:] : ["DEVELOPER_DIR": trimmedDevDir]
        async let xcodeCheckTask = ShellRunner.run(executable: "/usr/bin/xcodebuild", arguments: ["-version"], extraEnv: xcodeEnv)
        async let gitTask = inspectGitRepository(at: resolvedRootPath)
        async let depTask = inspectDependencies(repoRoot: resolvedRootPath, iosDir: iosDir)
        async let signingSnapshotTask: SigningAssetLoadSnapshot = {
            if let customLoader = signingSnapshotLoader {
                return await customLoader()
            }
            async let profiles = loadAllProvisioningProfilesResult()
            async let identities = loadSigningIdentitiesResult()
            let teams = loadXcodeDeveloperTeamsResult()
            return await SigningAssetLoadSnapshot(
                profiles: profiles,
                identities: identities,
                teams: teams
            )
        }()

        let xcodeCheckResult = await xcodeCheckTask
        let xcodeVersionBanner = xcodeCheckResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines)

        // 第一层热扫描缓存：xcodebuild -list（xcodeproj 与 xcworkspace 各自按真实内容 SHA-256 键缓存）
        async let projListTask = fetchXcodeList(
            projectPath: container.xcodeproj,
            workspacePath: nil,
            developerDir: trimmedDevDir,
            xcodeVersionBanner: xcodeVersionBanner,
            bypassCache: bypassScanCache
        )
        async let wsListTask = fetchXcodeList(
            projectPath: nil,
            workspacePath: container.workspace,
            associatedProjectPath: container.xcodeproj,
            developerDir: trimmedDevDir,
            xcodeVersionBanner: xcodeVersionBanner,
            bypassCache: bypassScanCache
        )

        let projList = await projListTask
        let wsList = await wsListTask
        try Task.checkCancellation()
        if (projList.timedOut || wsList.timedOut) && projList.schemes.isEmpty && wsList.schemes.isEmpty {
            throw ProjectScannerError.inspectionTimedOut
        }
        let gitInfo = await gitTask
        let depStatus = await depTask
        let signingSnapshot = await signingSnapshotTask
        let allProfiles = signingSnapshot.profiles.items
        let identities = signingSnapshot.identities.items
        let xcodeTeams = signingSnapshot.teams.items
        let hasXcodebuild = xcodeCheckResult.succeeded
        let xcodeIssueHint: String? = {
            guard !hasXcodebuild else { return nil }
            let out = xcodeCheckResult.combinedOutput.lowercased()
            if out.contains("license") {
                return "检测到尚未同意 Xcode 许可协议，请在终端执行：sudo xcodebuild -license accept"
            }
            if out.contains("commandlinetools") || out.contains("requires xcode") {
                if fm.fileExists(atPath: "/Applications/Xcode.app") {
                    return "当前 xcode-select 指向 CommandLineTools 而非 Xcode.app，请在终端执行：sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
                }
                return "当前仅安装了 CommandLineTools，请先从 App Store 安装完整版 Xcode"
            }
            return "未检测到可用的 xcodebuild，请确认已安装 Xcode 并完成 xcode-select 配置"
        }()

        let projectName = projList.name
            ?? wsList.name
            ?? URL(fileURLWithPath: container.xcodeproj ?? container.workspace ?? rootPath).deletingPathExtension().lastPathComponent

        let configurations = projList.configurations.isEmpty ? ["Debug", "Release"] : projList.configurations
        let targets = projList.targets

        // 兼容未勾选 Shared Scheme 的新建工程：若 xcodebuild -list 未返回任何 Scheme，自动从非测试 Target 推导候选 Scheme
        var allSchemes = wsList.schemes.isEmpty ? projList.schemes : wsList.schemes
        if allSchemes.isEmpty && !targets.isEmpty {
            let nonTestTargets = targets.filter { !$0.hasSuffix("Tests") && !$0.hasSuffix("UITests") }
            allSchemes = nonTestTargets.isEmpty ? targets : nonTestTargets
        }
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

        let parsedSettings = await fetchBuildSettings(
            repoRootPath: resolvedRootPath,
            iosDirectory: iosDir,
            workspacePath: container.workspace,
            xcodeprojPath: container.xcodeproj,
            scheme: activeScheme,
            configuration: activeConfig,
            preferredTargetName: activeScheme,
            developerDir: trimmedDevDir,
            xcodeVersionBanner: xcodeVersionBanner,
            bypassCache: bypassScanCache
        )
        try Task.checkCancellation()
        if parsedSettings.timedOut { throw ProjectScannerError.inspectionTimedOut }
        if !parsedSettings.unresolvedExtensions.isEmpty {
            throw ProjectScannerError.unresolvedExtensions(parsedSettings.unresolvedExtensions)
        }
        let buildSettings = parsedSettings.appSettings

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
        let usesGeneratedInfoPlist = (buildSettings["GENERATE_INFOPLIST_FILE"]?.uppercased() == "YES")
        let supportedPlatforms = buildSettings["SUPPORTED_PLATFORMS"] ?? ""
        let sdkRoot = buildSettings["SDKROOT"] ?? buildSettings["SDK_NAME"] ?? ""
        let debugInformationFormat = buildSettings["DEBUG_INFORMATION_FORMAT"] ?? ""

        let infoPlist = parseInfoPlist(
            iosDir: iosDir,
            relativePath: infoPlistRelPath,
            fallbackProductName: productName,
            buildSettings: buildSettings
        )

        if marketingVersion.isEmpty {
            marketingVersion = readInfoPlistRawString(iosDir: iosDir, relativePath: infoPlistRelPath, key: "CFBundleShortVersionString") ?? "1.0.0"
        }
        if buildNumber.isEmpty {
            buildNumber = readInfoPlistRawString(iosDir: iosDir, relativePath: infoPlistRelPath, key: "CFBundleVersion") ?? "1"
        }

        let versionStorageSource = detectVersionStorageSource(
            xcodeprojPath: container.xcodeproj,
            infoPlistFullPath: infoPlist.path,
            techStack: depStatus.techStack
        )

        let entitlements = parseEntitlements(iosDir: iosDir, relativePath: entitlementsRelPath)
        let hydratedExtensions = hydrateExtensionEntitlements(parsedSettings.extensionTargets, baseDirectory: iosDir)
        let appIconPath = findAppIconPath(in: iosDir, iconSetName: appIconName)

        let matchedProfiles = matchProfiles(allProfiles, bundleID: bundleID, developmentTeam: developmentTeam)
        let matchedXcodeTeam = xcodeTeams.first(where: { !$0.teamID.isEmpty && $0.teamID == developmentTeam })
        let discoveredP8 = discoverP8Keys(in: resolvedRootPath)
        let podNames = extractPodNames(in: iosDir)
        let detectedCrashSDKs = detectCrashSDKs(
            podNames: podNames,
            spmNames: depStatus.spmPackageNames,
            frameworkNames: depStatus.localFrameworks
        )
        let discoveredGoogleServicePlist = discoverGoogleServicePlist(in: iosDir, rootPath: resolvedRootPath)
        let discoveredFirebaseUploadSymbols = discoverFirebaseUploadSymbols(in: iosDir, rootPath: resolvedRootPath)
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
            diagnostics: [],
            activeScheme: activeScheme,
            activeConfiguration: activeConfig,
            appTargetName: parsedSettings.appTargetName,
            extensionTargets: hydratedExtensions,
            availableContainers: container.availableContainers,
            usesGeneratedInfoPlist: usesGeneratedInfoPlist,
            versionStorageSource: versionStorageSource,
            projectGeneratorKind: generatorKind,
            supportedPlatforms: supportedPlatforms,
            sdkRoot: sdkRoot,
            detectedCrashSDKs: detectedCrashSDKs,
            discoveredGoogleServicePlistPath: discoveredGoogleServicePlist,
            discoveredFirebaseUploadSymbolsPath: discoveredFirebaseUploadSymbols,
            debugInformationFormat: debugInformationFormat
        )

        let readiness = evaluateReadiness(
            scan: scan,
            packagingType: availableTypes.first(where: \.canPackage)?.type ?? .development,
            signingMode: .projectDefault,
            manualIdentity: "",
            manualProfileUUID: "",
            hasXcodebuild: hasXcodebuild,
            xcodeIssueHint: xcodeIssueHint
        )
        scan.readinessReport = readiness
        scan.diagnostics = readiness.items
            .filter { $0.severity != .passed }
            .map { "\($0.title)：\($0.detail)" }

        return (scan, signingSnapshot)
    }

    /// 兼容入口：全面扫描 iOS / Flutter 混编 / React Native 混编工程。
    static func scanProject(
        at inputPath: String,
        preferredScheme: String? = nil,
        preferredConfiguration: String? = nil,
        preferredContainerPath: String? = nil
    ) async throws -> ProjectScanResult {
        try await scanProjectWithSigningSnapshot(
            at: inputPath,
            preferredScheme: preferredScheme,
            preferredConfiguration: preferredConfiguration,
            preferredContainerPath: preferredContainerPath
        ).scan
    }

    /// 轻量热刷新：仅针对切换后的 Scheme 与 Configuration 重新拉取 BuildSettings（命中双层内容摘要缓存时免子进程，同时始终实时重读 Info.plist 与 Entitlements）
    static func refreshBuildContext(
        for existing: ProjectScanResult,
        scheme: String,
        configuration: String,
        developerDir: String = "",
        bypassScanCache: Bool = false
    ) async -> ProjectScanResult? {
        let trimmedDevDir = developerDir.trimmingCharacters(in: .whitespacesAndNewlines)
        let xcodeEnv: [String: String] = trimmedDevDir.isEmpty ? [:] : ["DEVELOPER_DIR": trimmedDevDir]
        let verRes = await ShellRunner.run(executable: "/usr/bin/xcodebuild", arguments: ["-version"], extraEnv: xcodeEnv)
        let xcodeVersionBanner = verRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)

        let parsedSettings = await fetchBuildSettings(
            repoRootPath: existing.projectRootPath,
            iosDirectory: existing.iosProjectDirectory,
            workspacePath: existing.workspacePath,
            xcodeprojPath: existing.xcodeprojPath,
            scheme: scheme,
            configuration: configuration,
            preferredTargetName: scheme,
            developerDir: trimmedDevDir,
            xcodeVersionBanner: xcodeVersionBanner,
            bypassCache: bypassScanCache
        )
        let buildSettings = parsedSettings.appSettings
        // 新配置不可读时不能给旧签名信息换上新 Scheme 标签。
        guard !Task.isCancelled, !parsedSettings.timedOut, parsedSettings.unresolvedExtensions.isEmpty, !buildSettings.isEmpty else { return nil }

        let iosDir = existing.iosProjectDirectory
        let bundleID = buildSettings["PRODUCT_BUNDLE_IDENTIFIER"] ?? existing.bundleIdentifier
        var marketingVersion = buildSettings["MARKETING_VERSION"] ?? ""
        var buildNumber = buildSettings["CURRENT_PROJECT_VERSION"] ?? ""
        let deploymentTarget = buildSettings["IPHONEOS_DEPLOYMENT_TARGET"] ?? existing.deploymentTarget
        let swiftVersion = buildSettings["SWIFT_VERSION"] ?? existing.swiftVersion
        let developmentTeam = buildSettings["DEVELOPMENT_TEAM"] ?? existing.developmentTeam
        let codeSignStyle = buildSettings["CODE_SIGN_STYLE"] ?? existing.codeSignStyle
        let codeSignIdentity = buildSettings["CODE_SIGN_IDENTITY"] ?? existing.codeSignIdentity
        let provisioningProfileSpecifier = buildSettings["PROVISIONING_PROFILE_SPECIFIER"] ?? existing.provisioningProfileSpecifier
        let productName = buildSettings["PRODUCT_NAME"] ?? existing.projectName
        let appIconName = buildSettings["ASSETCATALOG_COMPILER_APPICON_NAME"] ?? "AppIcon"
        let infoPlistRelPath = buildSettings["INFOPLIST_FILE"] ?? ""
        let entitlementsRelPath = buildSettings["CODE_SIGN_ENTITLEMENTS"] ?? ""
        let usesGeneratedInfoPlist = (buildSettings["GENERATE_INFOPLIST_FILE"]?.uppercased() == "YES")
        let supportedPlatforms = buildSettings["SUPPORTED_PLATFORMS"] ?? ""
        let sdkRoot = buildSettings["SDKROOT"] ?? buildSettings["SDK_NAME"] ?? ""
        let debugInformationFormat = buildSettings["DEBUG_INFORMATION_FORMAT"] ?? ""

        let infoPlist = parseInfoPlist(
            iosDir: iosDir,
            relativePath: infoPlistRelPath,
            fallbackProductName: productName,
            buildSettings: buildSettings
        )

        if marketingVersion.isEmpty {
            marketingVersion = readInfoPlistRawString(iosDir: iosDir, relativePath: infoPlistRelPath, key: "CFBundleShortVersionString") ?? existing.marketingVersion
        }
        if buildNumber.isEmpty {
            buildNumber = readInfoPlistRawString(iosDir: iosDir, relativePath: infoPlistRelPath, key: "CFBundleVersion") ?? existing.buildNumber
        }

        let versionStorageSource = detectVersionStorageSource(
            xcodeprojPath: existing.xcodeprojPath,
            infoPlistFullPath: infoPlist.path,
            techStack: existing.dependencyStatus.techStack
        )
        let entitlements = parseEntitlements(iosDir: iosDir, relativePath: entitlementsRelPath)
        let hydratedExtensions = hydrateExtensionEntitlements(parsedSettings.extensionTargets, baseDirectory: iosDir)
        let appIconPath = findAppIconPath(in: iosDir, iconSetName: appIconName) ?? existing.appIconPath
        let matchedProfiles = matchProfiles(existing.allLocalProfiles, bundleID: bundleID, developmentTeam: developmentTeam)
        let matchedXcodeTeam = existing.xcodeDeveloperTeams.first(where: { !$0.teamID.isEmpty && $0.teamID == developmentTeam })
        let availableTypes = computePackagingAvailability(
            configurations: existing.configurations,
            codeSignStyle: codeSignStyle,
            developmentTeam: developmentTeam,
            matchedProfiles: matchedProfiles,
            identities: existing.signingIdentities,
            matchedXcodeTeam: matchedXcodeTeam
        )

        var updated = existing
        updated.scannedAt = Date()
        updated.activeScheme = scheme
        updated.activeConfiguration = configuration
        updated.appTargetName = parsedSettings.appTargetName
        updated.extensionTargets = hydratedExtensions
        updated.displayName = infoPlist.displayName.isEmpty ? productName : infoPlist.displayName
        updated.bundleIdentifier = bundleID
        updated.marketingVersion = marketingVersion
        updated.buildNumber = buildNumber
        updated.deploymentTarget = deploymentTarget
        updated.swiftVersion = swiftVersion
        updated.developmentTeam = developmentTeam
        updated.codeSignStyle = codeSignStyle
        updated.codeSignIdentity = codeSignIdentity
        updated.provisioningProfileSpecifier = provisioningProfileSpecifier
        updated.infoPlist = infoPlist
        updated.entitlements = entitlements
        updated.appIconPath = appIconPath
        updated.matchedProfiles = matchedProfiles
        updated.matchedXcodeTeam = matchedXcodeTeam
        updated.availablePackagingTypes = availableTypes
        updated.usesGeneratedInfoPlist = usesGeneratedInfoPlist
        updated.versionStorageSource = versionStorageSource
        updated.supportedPlatforms = supportedPlatforms.isEmpty ? existing.supportedPlatforms : supportedPlatforms
        updated.sdkRoot = sdkRoot.isEmpty ? existing.sdkRoot : sdkRoot
        if !debugInformationFormat.isEmpty {
            updated.debugInformationFormat = debugInformationFormat
        }
        return updated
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
        extensionManualProfileUUIDs: [String: String] = [:],
        hasXcodebuild: Bool = true,
        xcodeIssueHint: String? = nil
    ) -> BuildReadinessReport {
        var items: [BuildReadinessItem] = []

        // 1. Xcode 工具链检查（精准区分未安装 Xcode、xcode-select 指向 CommandLineTools 或未同意协议）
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
                title: "Xcode 命令行环境未就绪",
                detail: xcodeIssueHint ?? "未检测到可用的 xcodebuild，无法执行 iOS 编译归档",
                severity: .blocker,
                suggestion: xcodeIssueHint ?? "请安装 Xcode 并在终端执行 sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
            ))
        }

        // 2. 工程容器 & Scheme & iOS 平台校验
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
                suggestion: "请确认导入的是包含有效 iOS 工程的目录，或先在 Xcode 中打开一次生成 Scheme",
                quickAction: (scan.workspacePath != nil || scan.xcodeprojPath != nil) ? .openInXcode : nil
            ))
        }

        if scan.isNonIOSTarget {
            let platformName = scan.sdkRoot.isEmpty ? scan.supportedPlatforms : scan.sdkRoot
            items.append(BuildReadinessItem(
                id: "platform",
                title: "当前 Scheme 目标平台非 iOS",
                detail: "检测到当前选中 Scheme 的编译目标为 \(platformName)，不支持导出 iOS .ipa 安装包",
                severity: .blocker,
                suggestion: "请在打包页切换为 iOS App Scheme，或在 Xcode 中检查该 Target 的 Supported Platforms",
                quickAction: .openInXcode
            ))
        } else if scan.bundleIdentifier.isEmpty && hasXcodebuild {
            items.append(BuildReadinessItem(
                id: "bundle-id",
                title: "未读取到主 App 的 Bundle Identifier",
                detail: "当前 Scheme 可能指向静态库/测试 Target，或首次拉取 SPM 依赖尚未完成",
                severity: .warning,
                suggestion: "请核对当前 Scheme 是否指向主 App Target，或先在 Xcode 打开同步依赖后点击重新扫描",
                quickAction: .openInXcode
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
            if scan.workspacePath == nil {
                items.append(BuildReadinessItem(
                    id: "pods-workspace",
                    title: "检测到 Podfile 但尚未生成 .xcworkspace",
                    detail: "CocoaPods 工程必须通过 .xcworkspace 编译，直接编译 .xcodeproj 会导致第三方 Pod 头文件缺失",
                    severity: .blocker,
                    suggestion: "点击一键执行 pod install 生成 .xcworkspace 并重新扫描工程",
                    quickAction: .podInstall
                ))
            } else if dep.cocoaPodsHealth == .healthy {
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
                let teamMatch = scan.developmentTeam.isEmpty || prof.teamID == scan.developmentTeam
                let bundleMatch = !scan.bundleIdentifier.isEmpty && prof.matches(bundleIdentifier: scan.bundleIdentifier)
                    && !prof.teamID.isEmpty && teamMatch
                    && (packagingType == nil || prof.profileType == packagingType?.matchingProfileType)
                items.append(BuildReadinessItem(
                    id: "signing",
                    title: bundleMatch ? "手动签名已就绪" : "手动签名与工程、团队或打包类型不匹配",
                    detail: "证书与描述文件「\(prof.name)」(\(prof.profileType.rawValue)) 已配置" + (bundleMatch ? "" : "（请核对 App ID、Team 与打包类型）"),
                    severity: bundleMatch ? .passed : .blocker
                ))
            }

            if !scan.extensionTargets.isEmpty {
                let unconfiguredExts = scan.extensionTargets.filter { ext in
                    guard let uuid = extensionManualProfileUUIDs[ext.bundleIdentifier], !uuid.isEmpty,
                          let p = scan.allLocalProfiles.first(where: { $0.uuid == uuid }) else {
                        return true
                    }
                    return p.isExpired || p.teamID.isEmpty || p.teamID != selectedProfile?.teamID
                        || p.profileType != selectedProfile?.profileType || ext.bundleIdentifier.isEmpty
                        || !p.matches(bundleIdentifier: ext.bundleIdentifier)
                }
                if !unconfiguredExts.isEmpty {
                    let names = unconfiguredExts.map(\.name).joined(separator: "、")
                    items.append(BuildReadinessItem(
                        id: "signing-extensions",
                        title: "App Extension 尚未配置手动描述文件",
                        detail: "检测到 \(unconfiguredExts.count) 个扩展 Target（\(names)）未匹配有效的手动 .mobileprovision，请核对团队、类型与 Bundle ID",
                        severity: .blocker,
                        suggestion: "请在下方「手动签名 -> 扩展 Target 描述文件」为每个扩展选择对应描述文件，或切换为 Automatic 自动签名",
                        quickAction: .importProvisioningProfile
                    ))
                }
            }
        } else {
            // 工程默认或 Automatic 模式
            let isManualInProject = scan.codeSignStyle.lowercased() == "manual"
            let isAutomaticEffective = (signingMode == .automatic) || (!isManualInProject)
            let validMatchedProfiles = scan.matchedProfiles.filter { !$0.isExpired }
            let hasXcodeCloudAccount = isAutomaticEffective && !scan.developmentTeam.isEmpty && (scan.matchedXcodeTeam != nil)

            if !hasValidCert && !hasXcodeCloudAccount {
                items.append(BuildReadinessItem(
                    id: "signing",
                    title: "本机缺少有效代码签名证书",
                    detail: "钥匙串中未发现任何有效的 iOS 签名证书，且未检测到与该 Team 匹配的 Xcode 开发者账号",
                    severity: .blocker,
                    suggestion: "请在 Xcode -> Settings -> Accounts 登录开发者账号，或双击导入 .p12 证书后切换「手动签名」",
                    quickAction: .switchToManualSigning
                ))
            } else if !hasValidCert && hasXcodeCloudAccount {
                let teamName = scan.matchedXcodeTeam?.teamName ?? scan.developmentTeam
                items.append(BuildReadinessItem(
                    id: "signing",
                    title: "Xcode 自动云端托管签名",
                    detail: "已匹配 Xcode 开发者团队「\(teamName)」，打包时将由 Xcode 自动拉取签名证书与描述文件",
                    severity: .warning,
                    suggestion: "请确保本机网络可访问 Apple 开发者服务，并已勾选自动更新描述文件"
                ))
            } else if scan.developmentTeam.isEmpty && validMatchedProfiles.isEmpty {
                items.append(BuildReadinessItem(
                    id: "signing",
                    title: "未配置签名团队 (DEVELOPMENT_TEAM)",
                    detail: "工程未在 Signing & Capabilities 设置开发团队，且本机未匹配到描述文件",
                    severity: .blocker,
                    suggestion: "可在 Xcode 中为工程选择 Team，或直接切换下方「手动签名」选择本地证书与 .mobileprovision",
                    quickAction: .openInXcode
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

            if !scan.extensionTargets.isEmpty {
                let mismatchedExts = scan.extensionTargets.filter { ext in
                    let teamMismatch = !scan.developmentTeam.isEmpty && !ext.developmentTeam.isEmpty && ext.developmentTeam != scan.developmentTeam
                    let styleMismatch = isAutomaticEffective && ext.codeSignStyle.lowercased() == "manual"
                    return teamMismatch || styleMismatch
                }
                if !mismatchedExts.isEmpty {
                    let names = mismatchedExts.map(\.name).joined(separator: "、")
                    items.append(BuildReadinessItem(
                        id: "signing-extensions-team",
                        title: "App Extension 签名团队或方式与主应用不一致",
                        detail: "检测到 \(mismatchedExts.count) 个扩展 Target（\(names)）的 Team 或签名方式与主应用不匹配",
                        severity: .blocker,
                        suggestion: "请在 Xcode 中统一主应用与扩展的 Development Team 和签名方式，或切换手动签名逐一绑定",
                        quickAction: .openInXcode
                    ))
                }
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
    private struct CachedToolchainBinaries: Sendable {
        var xcodeVersion: String
        var xcodePath: String
        var hasXcodebuild: Bool
        var hasAltool: Bool
        var hasGit: Bool
        var hasCocoaPods: Bool
        var cocoaPodsVersion: String
        var hasFlutter: Bool
        var flutterVersion: String
        var hasNode: Bool
        var nodeVersion: String
    }

    private final class ToolchainCacheBox: @unchecked Sendable {
        private let lock = NSLock()
        private var cached: CachedToolchainBinaries?

        func get() -> CachedToolchainBinaries? {
            lock.lock()
            defer { lock.unlock() }
            return cached
        }

        func set(_ val: CachedToolchainBinaries) {
            lock.lock()
            cached = val
            lock.unlock()
        }
    }

    private static let toolchainCache = ToolchainCacheBox()

    static func inspectToolchainEnvironment(forceRefresh: Bool = false) async -> ToolchainEnvironmentInfo {
        let binaries: CachedToolchainBinaries
        if !forceRefresh, let hit = toolchainCache.get() {
            binaries = hit
        } else {
            async let xcodeVerRes = ShellRunner.run(executable: "/usr/bin/xcodebuild", arguments: ["-version"])
            async let xcodePathRes = ShellRunner.run(executable: "/usr/bin/xcode-select", arguments: ["-p"])
            async let altoolRes = ShellRunner.run(executable: "/usr/bin/xcrun", arguments: ["--find", "altool"])
            async let gitRes = ShellRunner.run(executable: "/usr/bin/which", arguments: ["git"])
            async let podRes = ShellRunner.runShell("pod --version")
            async let flutterRes = ShellRunner.runShell("flutter --version 2>/dev/null | head -n 1")
            async let nodeRes = ShellRunner.runShell("node -v 2>/dev/null")

            let xcodeVer = await xcodeVerRes
            let xcodePath = await xcodePathRes
            let altool = await altoolRes
            let git = await gitRes
            let pod = await podRes
            let flutter = await flutterRes
            let node = await nodeRes

            let cleanedXcode = xcodeVer.stdout
                .split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .joined(separator: " · ")

            let fresh = CachedToolchainBinaries(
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
                nodeVersion: node.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            toolchainCache.set(fresh)
            binaries = fresh
        }

        async let identitiesRes = loadSigningIdentities()
        async let profilesRes = loadAllProvisioningProfiles()
        let identities = await identitiesRes
        let profiles = await profilesRes

        let vaultPath = managedArchivesRootDirectory()
        let vaultSize = computeDirectorySize(atPath: vaultPath)

        return ToolchainEnvironmentInfo(
            xcodeVersion: binaries.xcodeVersion,
            xcodePath: binaries.xcodePath,
            hasXcodebuild: binaries.hasXcodebuild,
            hasAltool: binaries.hasAltool,
            hasGit: binaries.hasGit,
            hasCocoaPods: binaries.hasCocoaPods,
            cocoaPodsVersion: binaries.cocoaPodsVersion,
            hasFlutter: binaries.hasFlutter,
            flutterVersion: binaries.flutterVersion,
            hasNode: binaries.hasNode,
            nodeVersion: binaries.nodeVersion,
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

    struct VersionUpdateOutcome: Sendable {
        var succeeded: Bool
        var message: String
        var storageSource: String
        var resultingInputs: String?
    }

    struct ParsedBuildSettingsResult: Sendable {
        var timedOut = false
        var unresolvedExtensions: [String] = []
        var appTargetName: String = ""
        var appSettings: [String: String] = [:]
        var extensionTargets: [AppExtensionTargetInfo] = []
    }

    static func updateVersionAndBuild(
        projectRoot: String,
        xcodeprojPath: String?,
        newVersion: String?,
        newBuild: String?
    ) async -> Bool {
        let outcome = await updateVersionAndBuildDetailed(
            projectRoot: projectRoot,
            xcodeprojPath: xcodeprojPath,
            infoPlistPath: nil,
            newVersion: newVersion,
            newBuild: newBuild
        )
        return outcome.succeeded
    }

    /// 通用版本号/Build 写回：依次兼容经典 project.pbxproj、Xcode 新格式 project.xcproj、以及物理 Info.plist 字面量；若受 .xcconfig / pubspec.yaml 托管则给出明确提示而非静默失败
    static func updateVersionAndBuildDetailed(
        projectRoot: String,
        xcodeprojPath: String?,
        infoPlistPath: String? = nil,
        newVersion: String?,
        newBuild: String?,
        approvedInputs: String? = nil
    ) async -> VersionUpdateOutcome {
        /// 先预测合法结果再写入，不能事后将同时发生的未知修改收编为已批准输入。
        func writeVersion(_ bytes: Data, at path: String, original: Data) async throws -> String? {
            let file = URL(fileURLWithPath: path)
            let attrs = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            let resolvedFile = file.resolvingSymlinksInPath().path
            let resolvedRoot = URL(fileURLWithPath: projectRoot).resolvingSymlinksInPath().path
            guard attrs.isSymbolicLink == false, attrs.isRegularFile == true,
                  resolvedFile == resolvedRoot || resolvedFile.hasPrefix(resolvedRoot + "/"),
                  try Data(contentsOf: file) == original else { throw RepositoryIssue("版本文件已变化或存在外链") }
            var predicted: String?
            if let approvedInputs {
                let update = RepositorySession.VersionReplacement(path: resolvedFile, content: bytes)
                predicted = try await RepositorySession.buildInputs(resolvedRoot, replacing: update)
                guard try await RepositorySession.buildInputs(resolvedRoot) == approvedInputs,
                      try Data(contentsOf: file) == original else { throw RepositoryIssue("版本写入前输入已变化") }
            }
            try Task.checkCancellation()
            try bytes.write(to: file, options: .atomic)
            if let predicted, try await RepositorySession.buildInputs(resolvedRoot) != predicted {
                throw RepositoryIssue("版本文件已写入，但工程存在额外变更，请复核")
            }
            return predicted
        }
        let cleanVer = newVersion?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanBld = newBuild?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let escapedVer = NSRegularExpression.escapedTemplate(for: cleanVer)
        let escapedBld = NSRegularExpression.escapedTemplate(for: cleanBld)
        guard !cleanVer.isEmpty || !cleanBld.isEmpty else {
            return VersionUpdateOutcome(succeeded: false, message: "版本号和 Build 号不能同时为空。", storageSource: "")
        }

        let fm = FileManager.default

        // 1. 尝试经典 Xcode project.pbxproj
        if let xcodeprojPath {
            let pbxPath = URL(fileURLWithPath: xcodeprojPath).appendingPathComponent("project.pbxproj").path
            if fm.fileExists(atPath: pbxPath),
               var content = try? String(contentsOfFile: pbxPath, encoding: .utf8) {
                let original = Data(content.utf8)
                var modified = false
                if !cleanVer.isEmpty {
                    let regex = try? NSRegularExpression(pattern: #"(MARKETING_VERSION\s*=\s*)([^;]+)(;)"#)
                    let range = NSRange(content.startIndex..., in: content)
                    let updated = regex?.stringByReplacingMatches(in: content, options: [], range: range, withTemplate: "$1\(escapedVer)$3")
                    if let updated, updated != content {
                        content = updated
                        modified = true
                    }
                }
                if !cleanBld.isEmpty {
                    let regex = try? NSRegularExpression(pattern: #"(CURRENT_PROJECT_VERSION\s*=\s*)([^;]+)(;)"#)
                    let range = NSRange(content.startIndex..., in: content)
                    let updated = regex?.stringByReplacingMatches(in: content, options: [], range: range, withTemplate: "$1\(escapedBld)$3")
                    if let updated, updated != content {
                        content = updated
                        modified = true
                    }
                }
                if modified {
                    do {
                        let expected = try await writeVersion(Data(content.utf8), at: pbxPath, original: original)
                        return VersionUpdateOutcome(
                            succeeded: true,
                            message: "已写回 project.pbxproj（v\(cleanVer.isEmpty ? "保持原值" : cleanVer) / Build \(cleanBld.isEmpty ? "保持原值" : cleanBld)）",
                            storageSource: "project.pbxproj", resultingInputs: expected
                        )
                    } catch {
                        return VersionUpdateOutcome(succeeded: false, message: "写入 project.pbxproj 失败：\(error.localizedDescription)", storageSource: "project.pbxproj")
                    }
                }
            }

            // 2. 尝试 Xcode 27 新格式 project.xcproj (JSON)
            let xcprojPath = URL(fileURLWithPath: xcodeprojPath).appendingPathComponent("project.xcproj").path
            if fm.fileExists(atPath: xcprojPath),
               var content = try? String(contentsOfFile: xcprojPath, encoding: .utf8) {
                let original = Data(content.utf8)
                var modified = false
                if !cleanVer.isEmpty {
                    let regex = try? NSRegularExpression(pattern: #"("MARKETING_VERSION"\s*:\s*")([^"]*)(")"#)
                    let range = NSRange(content.startIndex..., in: content)
                    let updated = regex?.stringByReplacingMatches(in: content, options: [], range: range, withTemplate: "$1\(escapedVer)$3")
                    if let updated, updated != content {
                        content = updated
                        modified = true
                    }
                }
                if !cleanBld.isEmpty {
                    let regex = try? NSRegularExpression(pattern: #"("CURRENT_PROJECT_VERSION"\s*:\s*")([^"]*)(")"#)
                    let range = NSRange(content.startIndex..., in: content)
                    let updated = regex?.stringByReplacingMatches(in: content, options: [], range: range, withTemplate: "$1\(escapedBld)$3")
                    if let updated, updated != content {
                        content = updated
                        modified = true
                    }
                }
                if modified {
                    do {
                        let expected = try await writeVersion(Data(content.utf8), at: xcprojPath, original: original)
                        return VersionUpdateOutcome(
                            succeeded: true,
                            message: "已写回 project.xcproj（v\(cleanVer.isEmpty ? "保持原值" : cleanVer) / Build \(cleanBld.isEmpty ? "保持原值" : cleanBld)）",
                            storageSource: "project.xcproj", resultingInputs: expected
                        )
                    } catch {
                        return VersionUpdateOutcome(succeeded: false, message: "写入 project.xcproj 失败：\(error.localizedDescription)", storageSource: "project.xcproj")
                    }
                }
            }
        }

        // 3. 回退尝试物理 Info.plist（仅当值为字面量而非 $(MARKETING_VERSION) 变量引用时修改，杜绝破坏宏引用）
        if let plistPath = infoPlistPath, !plistPath.isEmpty, fm.fileExists(atPath: plistPath),
           let data = try? Data(contentsOf: URL(fileURLWithPath: plistPath)),
           var plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            var modified = false
            var blockedByVariable = false

            if !cleanVer.isEmpty {
                if let current = plist["CFBundleShortVersionString"] as? String {
                    if current.contains("$(") || current.contains("${") {
                        blockedByVariable = true
                    } else if current != cleanVer {
                        plist["CFBundleShortVersionString"] = cleanVer
                        modified = true
                    }
                }
            }
            if !cleanBld.isEmpty {
                if let current = plist["CFBundleVersion"] as? String {
                    if current.contains("$(") || current.contains("${") {
                        blockedByVariable = true
                    } else if current != cleanBld {
                        plist["CFBundleVersion"] = cleanBld
                        modified = true
                    }
                }
            }

            if modified {
                do {
                    let outData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                    let expected = try await writeVersion(outData, at: plistPath, original: data)
                    return VersionUpdateOutcome(
                        succeeded: true,
                        message: "已写回 Info.plist（v\(cleanVer.isEmpty ? "保持原值" : cleanVer) / Build \(cleanBld.isEmpty ? "保持原值" : cleanBld)）",
                        storageSource: "Info.plist", resultingInputs: expected
                    )
                } catch {
                    return VersionUpdateOutcome(succeeded: false, message: "写入 Info.plist 失败：\(error.localizedDescription)", storageSource: "Info.plist")
                }
            } else if blockedByVariable {
                return VersionUpdateOutcome(
                    succeeded: false,
                    message: "当前 Info.plist 使用构建变量引用（如 $(MARKETING_VERSION)），且未在工程主文件中找到直接定义，版本号可能由 .xcconfig 或 pubspec.yaml 托管，请在对应配置文件中修改。",
                    storageSource: "xcconfig / 外部配置"
                )
            }
        }

        return VersionUpdateOutcome(
            succeeded: false,
            message: "未在工程文件或 Info.plist 中发现可直接写回的版本号字段（可能与当前值一致，或由 .xcconfig / pubspec.yaml 外部托管）。",
            storageSource: "外部配置"
        )
    }

    // MARK: - Discovery & Pure Parsers

    private struct ContainerDiscovery {
        var iosDirectory: String
        var workspace: String?
        var xcodeproj: String?
        var availableContainers: [ProjectContainerCandidate] = []
    }

    /// 严格判断指定目录是否为真实跨端混编仓库根目录（纯原生工程放 commitlint/husky 的 package.json 不算混编）
    static func isHybridManifestDirectory(_ dirURL: URL) -> Bool {
        let fm = FileManager.default
        let pubspecPath = dirURL.appendingPathComponent("pubspec.yaml").path
        if fm.fileExists(atPath: pubspecPath),
           let pubspec = try? String(contentsOfFile: pubspecPath, encoding: .utf8),
           pubspec.contains("flutter:") {
            return true
        }
        let packageJSONPath = dirURL.appendingPathComponent("package.json").path
        if fm.fileExists(atPath: packageJSONPath),
           let data = try? Data(contentsOf: URL(fileURLWithPath: packageJSONPath)),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let deps = (json["dependencies"] as? [String: Any]) ?? [:]
            let devDeps = (json["devDependencies"] as? [String: Any]) ?? [:]
            let allKeys = Set(deps.keys).union(devDeps.keys)
            if allKeys.contains("react-native") || allKeys.contains("expo") || allKeys.contains("@capacitor/core") {
                return true
            }
        }
        if fm.fileExists(atPath: dirURL.appendingPathComponent("config.xml").path) {
            return true
        }
        return false
    }

    private static func detectProjectGenerator(repoRoot: String, iosDir: String) -> String? {
        let fm = FileManager.default
        let dirs = Array(Set([repoRoot, iosDir]))
        for dir in dirs {
            let url = URL(fileURLWithPath: dir)
            if fm.fileExists(atPath: url.appendingPathComponent("Project.swift").path) ||
                fm.fileExists(atPath: url.appendingPathComponent("Workspace.swift").path) {
                return "Tuist"
            }
            if fm.fileExists(atPath: url.appendingPathComponent("project.yml").path) ||
                fm.fileExists(atPath: url.appendingPathComponent("project.yaml").path) {
                return "XcodeGen"
            }
        }
        return nil
    }

    private static func detectVersionStorageSource(
        xcodeprojPath: String?,
        infoPlistFullPath: String,
        techStack: ProjectTechStack
    ) -> String {
        let fm = FileManager.default
        if let xcodeprojPath {
            let pbxPath = URL(fileURLWithPath: xcodeprojPath).appendingPathComponent("project.pbxproj").path
            if fm.fileExists(atPath: pbxPath),
               let content = try? String(contentsOfFile: pbxPath, encoding: .utf8),
               content.contains("MARKETING_VERSION") || content.contains("CURRENT_PROJECT_VERSION") {
                return "project.pbxproj"
            }
            let xcprojPath = URL(fileURLWithPath: xcodeprojPath).appendingPathComponent("project.xcproj").path
            if fm.fileExists(atPath: xcprojPath),
               let content = try? String(contentsOfFile: xcprojPath, encoding: .utf8),
               content.contains("MARKETING_VERSION") || content.contains("CURRENT_PROJECT_VERSION") {
                return "project.xcproj"
            }
        }
        if !infoPlistFullPath.isEmpty,
           let data = try? Data(contentsOf: URL(fileURLWithPath: infoPlistFullPath)),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let ver = plist["CFBundleShortVersionString"] as? String,
           !ver.contains("$(") && !ver.contains("${") {
            return "Info.plist"
        }
        if techStack == .flutter {
            return "pubspec.yaml"
        }
        return "xcconfig / 外部配置"
    }

    static func matchProfiles(
        _ allProfiles: [ProvisioningProfileInfo],
        bundleID: String,
        developmentTeam: String
    ) -> [ProvisioningProfileInfo] {
        allProfiles.filter { profile in
            let bundleMatch = profile.matches(bundleIdentifier: bundleID)
            if !developmentTeam.isEmpty {
                return bundleMatch && (profile.teamID == developmentTeam || profile.teamID.isEmpty)
            }
            return bundleMatch
        }.sorted { lhs, rhs in
            if lhs.isExpired != rhs.isExpired { return !lhs.isExpired }
            return (lhs.expirationDate ?? .distantPast) > (rhs.expirationDate ?? .distantPast)
        }
    }

    /// 文件系统调用可能卡在挂载卷上，超时后丢弃迟到结果，避免等待不可取消的系统调用。
    /// - Parameters:
    ///   - root: 用户选择的工程根目录。
    ///   - preferred: 上次选择的容器。
    /// - Returns: 候选工程与工作区。
    /// - Throws: 查询超时或调用方取消。
    private static func discoverWithDeadline(root: String, preferred: String?) async throws -> ContainerDiscovery {
        let (stream, continuation) = AsyncStream<ContainerDiscovery>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let worker = Task.detached(priority: .userInitiated) {
            let result = discoverContainers(in: root, preferredContainerPath: preferred)
            continuation.yield(result)
            continuation.finish()
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(12))
            continuation.finish()
        }
        defer {
            worker.cancel()
            timeout.cancel()
            continuation.finish()
        }
        for await result in stream { return result }
        try Task.checkCancellation()
        throw ProjectScannerError.inspectionTimedOut
    }

    /// 在导入前只枚举容器，不启动构建工具或自动选择同名工程。
    /// - Parameter directory: 已经确认信任的仓库。
    /// - Returns: 不通过符号链接跳到仓库外的容器。
    /// - Throws: 枚举超时、取消或发现外部引用。
    static func importCandidates(in directory: URL) async throws -> [ProjectContainerCandidate] {
        let root = directory.resolvingSymlinksInPath().path
        let candidates = try await discoverWithDeadline(root: root, preferred: nil).availableContainers
        try Task.checkCancellation()
        guard candidates.allSatisfy({ URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path.hasPrefix(root + "/") }) else {
            throw RepositoryIssue("候选工程链接指向仓库外，请手动核对后导入")
        }
        return candidates
    }

    private static func discoverContainers(in rootPath: String, preferredContainerPath: String? = nil) -> ContainerDiscovery {
        let fm = FileManager.default
        let rootURL = URL(fileURLWithPath: rootPath)

        // 收集所有候选工程容器（根目录、ios/、iOS/、platforms/ios/ 及一级子目录）
        var searchDirs: [String] = [
            rootPath,
            rootURL.appendingPathComponent("ios").path,
            rootURL.appendingPathComponent("iOS").path,
            rootURL.appendingPathComponent("platforms/ios").path
        ]
        if let topEntries = try? fm.contentsOfDirectory(atPath: rootPath) {
            for entry in topEntries.sorted() where !entry.hasPrefix(".") && entry != "Pods" && entry != "build" && entry != "node_modules" && entry != ".git" {
                let subPath = rootURL.appendingPathComponent(entry).path
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: subPath, isDirectory: &isDir), isDir.boolValue, !searchDirs.contains(subPath) {
                    searchDirs.append(subPath)
                }
            }
        }

        var allCandidates: [ProjectContainerCandidate] = []
        var firstFoundDir: String?
        var firstWorkspace: String?
        var firstProject: String?

        for dir in searchDirs {
            if Task.isCancelled { break }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue,
                  let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            let workspaces = entries.filter { $0.hasSuffix(".xcworkspace") && $0 != "project.xcworkspace" }.sorted()
            let projects = entries.filter { $0.hasSuffix(".xcodeproj") && $0 != "Pods.xcodeproj" }.sorted()
            guard !workspaces.isEmpty || !projects.isEmpty else { continue }

            for ws in workspaces {
                let full = URL(fileURLWithPath: dir).appendingPathComponent(ws).path
                allCandidates.append(ProjectContainerCandidate(path: full, name: ws, isWorkspace: true))
            }
            for proj in projects {
                let full = URL(fileURLWithPath: dir).appendingPathComponent(proj).path
                allCandidates.append(ProjectContainerCandidate(path: full, name: proj, isWorkspace: false))
            }

            if firstFoundDir == nil {
                firstFoundDir = dir
                firstWorkspace = workspaces.first.map { URL(fileURLWithPath: dir).appendingPathComponent($0).path }
                firstProject = projects.first.map { URL(fileURLWithPath: dir).appendingPathComponent($0).path }
            }
        }

        // 若用户显式指定了首选容器且文件存在，优先锁定该容器
        if let pref = preferredContainerPath, !pref.isEmpty, fm.fileExists(atPath: pref) {
            let prefURL = URL(fileURLWithPath: pref)
            let prefDir = prefURL.deletingLastPathComponent().path
            if pref.hasSuffix(".xcworkspace") {
                let siblingProj = allCandidates.first(where: { !$0.isWorkspace && URL(fileURLWithPath: $0.path).deletingLastPathComponent().path == prefDir })?.path
                return ContainerDiscovery(
                    iosDirectory: prefDir,
                    workspace: pref,
                    xcodeproj: siblingProj ?? firstProject,
                    availableContainers: allCandidates
                )
            } else if pref.hasSuffix(".xcodeproj") {
                return ContainerDiscovery(
                    iosDirectory: prefDir,
                    workspace: nil,
                    xcodeproj: pref,
                    availableContainers: allCandidates
                )
            }
        }

        return ContainerDiscovery(
            iosDirectory: firstFoundDir ?? rootPath,
            workspace: firstWorkspace,
            xcodeproj: firstProject,
            availableContainers: allCandidates
        )
    }

    private struct XcodeListOutput: Sendable {
        var timedOut = false
        var name: String?
        var schemes: [String] = []
        var configurations: [String] = []
        var targets: [String] = []
    }

    private static func fetchXcodeList(
        projectPath: String?,
        workspacePath: String?,
        associatedProjectPath: String? = nil,
        developerDir: String = "",
        xcodeVersionBanner: String = "",
        bypassCache: Bool = false
    ) async -> XcodeListOutput {
        guard projectPath != nil || workspacePath != nil else { return XcodeListOutput() }

        let cacheKey = ProjectScanCache.computeListDigest(
            projectPath: projectPath ?? associatedProjectPath,
            workspacePath: workspacePath,
            developerDir: developerDir,
            xcodeVersionBanner: xcodeVersionBanner
        )
        if !bypassCache, let cached = ProjectScanCache.shared.cachedList(forDigest: cacheKey) {
            return XcodeListOutput(
                name: cached.name,
                schemes: cached.schemes,
                configurations: cached.configurations,
                targets: cached.targets
            )
        }

        var args = ["-list", "-json"]
        if let ws = workspacePath {
            args += ["-workspace", ws]
        } else if let proj = projectPath {
            args += ["-project", proj]
        } else {
            return XcodeListOutput()
        }

        // 工程列表尚无可用的 Scheme，Xcode 不接受 -derivedDataPath 与无 Scheme 的 -list 组合。
        args += ["-skipPackageUpdates", "-disableAutomaticPackageResolution"]
        let extraEnv: [String: String] = developerDir.isEmpty ? [:] : ["DEVELOPER_DIR": developerDir]
        let res = await ShellRunner.inspect(executable: "/usr/bin/xcodebuild", arguments: args, extraEnv: extraEnv, timeout: .seconds(15))
        guard res.succeeded else { return XcodeListOutput(timedOut: res.exitCode == 124) }
        guard let data = res.stdout.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return XcodeListOutput()
        }

        let output: XcodeListOutput
        if let wsDict = json["workspace"] as? [String: Any] {
            output = XcodeListOutput(
                name: wsDict["name"] as? String,
                schemes: wsDict["schemes"] as? [String] ?? []
            )
        } else if let projDict = json["project"] as? [String: Any] {
            output = XcodeListOutput(
                name: projDict["name"] as? String,
                schemes: projDict["schemes"] as? [String] ?? [],
                configurations: projDict["configurations"] as? [String] ?? [],
                targets: projDict["targets"] as? [String] ?? []
            )
        } else {
            output = XcodeListOutput()
        }

        if !output.timedOut && (!output.schemes.isEmpty || !output.targets.isEmpty || !output.configurations.isEmpty) {
            ProjectScanCache.shared.storeList(
                ProjectScanCache.CachedXcodeListEntry(
                    name: output.name,
                    schemes: output.schemes,
                    configurations: output.configurations,
                    targets: output.targets
                ),
                forDigest: cacheKey
            )
        }
        return output
    }

    /// 纯函数：按 Target 分块解析 `xcodebuild -showBuildSettings` 输出，精准锁定主 Application Target 并分离所有 App Extension / Watch / AppClip Target
    static func parseBuildSettingsOutput(
        _ stdout: String,
        preferredTargetName: String? = nil,
        extensionsOnly: Bool = false
    ) -> ParsedBuildSettingsResult {
        struct TargetBlock {
            var targetName: String
            var settings: [String: String]
        }

        var blocks: [TargetBlock] = []
        var currentName = ""
        var currentSettings: [String: String] = [:]
        var hasSeenHeader = false

        let headerRegex = try? NSRegularExpression(pattern: #"^Build settings for action .+ and target (.+):$"#)

        for rawLine in stdout.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            let range = NSRange(trimmed.startIndex..., in: trimmed)
            if let match = headerRegex?.firstMatch(in: trimmed, options: [], range: range),
               let nameRange = Range(match.range(at: 1), in: trimmed) {
                if hasSeenHeader || !currentSettings.isEmpty {
                    blocks.append(TargetBlock(targetName: currentName, settings: currentSettings))
                }
                hasSeenHeader = true
                currentName = String(trimmed[nameRange])
                currentSettings = [:]
                continue
            }

            guard let eqRange = trimmed.range(of: " = ") else { continue }
            let key = String(trimmed[..<eqRange.lowerBound])
            let val = String(trimmed[eqRange.upperBound...])
            if currentSettings[key] == nil {
                currentSettings[key] = val
            }
        }
        if hasSeenHeader || !currentSettings.isEmpty {
            blocks.append(TargetBlock(targetName: currentName, settings: currentSettings))
        }

        guard !blocks.isEmpty else {
            return ParsedBuildSettingsResult()
        }

        func isMainApplicationBlock(_ block: TargetBlock) -> Bool {
            let pt = block.settings["PRODUCT_TYPE"] ?? ""
            let ext = block.settings["WRAPPER_EXTENSION"] ?? ""
            if pt == "com.apple.product-type.application" {
                return true
            }
            if ext == "app" && !pt.contains("watchapp") && !pt.contains("on-demand-install-capable") {
                return true
            }
            return false
        }

        func isExtensionOrCompanionBlock(_ block: TargetBlock) -> Bool {
            let pt = block.settings["PRODUCT_TYPE"] ?? ""
            let ext = block.settings["WRAPPER_EXTENSION"] ?? ""
            return pt.contains("app-extension")
                || ext == "appex"
                || pt == "com.apple.product-type.application.on-demand-install-capable"
                || pt == "com.apple.product-type.application.watchapp2"
                || pt == "com.apple.product-type.application.watchapp"
                || pt == "com.apple.product-type.watchkit2-extension"
        }

        let chosenIndex: Int = {
            if let pref = preferredTargetName, !pref.isEmpty,
               let idx = blocks.firstIndex(where: { isMainApplicationBlock($0) && $0.targetName == pref }) {
                return idx
            }
            if let idx = blocks.firstIndex(where: { isMainApplicationBlock($0) }) {
                return idx
            }
            if let pref = preferredTargetName, !pref.isEmpty,
               let idx = blocks.firstIndex(where: { $0.targetName == pref }) {
                return idx
            }
            if let idx = blocks.firstIndex(where: { !($0.settings["PRODUCT_BUNDLE_IDENTIFIER"] ?? "").isEmpty }) {
                return idx
            }
            return 0
        }()

        let mainBlock = blocks[chosenIndex]
        let mainBundleID = mainBlock.settings["PRODUCT_BUNDLE_IDENTIFIER"] ?? ""

        var extensions: [AppExtensionTargetInfo] = []
        var seenExtBundleIDs: Set<String> = []
        for (idx, block) in blocks.enumerated() where extensionsOnly || idx != chosenIndex {
            guard isExtensionOrCompanionBlock(block) else { continue }
            let extBundleID = block.settings["PRODUCT_BUNDLE_IDENTIFIER"] ?? ""
            guard !extBundleID.isEmpty, !extBundleID.contains("$"), extensionsOnly || extBundleID != mainBundleID, !seenExtBundleIDs.contains(extBundleID) else {
                continue
            }
            seenExtBundleIDs.insert(extBundleID)
            let rawEntPath = (block.settings["CODE_SIGN_ENTITLEMENTS"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let extSrcRoot = (block.settings["SRCROOT"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedEntPath: String
            if !rawEntPath.isEmpty, !rawEntPath.hasPrefix("/"), !extSrcRoot.isEmpty {
                resolvedEntPath = URL(fileURLWithPath: extSrcRoot).appendingPathComponent(rawEntPath).path
            } else {
                resolvedEntPath = rawEntPath
            }
            let parsedExtEnt = parseEntitlementsIfPresent(baseDir: extSrcRoot, relativePath: rawEntPath)
            extensions.append(AppExtensionTargetInfo(
                name: block.targetName.isEmpty ? (block.settings["PRODUCT_NAME"] ?? extBundleID) : block.targetName,
                bundleIdentifier: extBundleID,
                productType: block.settings["PRODUCT_TYPE"] ?? "com.apple.product-type.app-extension",
                developmentTeam: block.settings["DEVELOPMENT_TEAM"] ?? "",
                codeSignStyle: block.settings["CODE_SIGN_STYLE"] ?? "Automatic",
                entitlementsPath: resolvedEntPath,
                entitlements: parsedExtEnt
            ))
        }

        return ParsedBuildSettingsResult(
            appTargetName: mainBlock.targetName,
            appSettings: mainBlock.settings,
            extensionTargets: extensions
        )
    }

    private static func fetchBuildSettings(
        repoRootPath: String,
        iosDirectory: String,
        workspacePath: String?,
        xcodeprojPath: String?,
        scheme: String,
        configuration: String,
        preferredTargetName: String? = nil,
        developerDir: String = "",
        xcodeVersionBanner: String = "",
        bypassCache: Bool = false
    ) async -> ParsedBuildSettingsResult {
        let cacheKey = ProjectScanCache.computeBuildSettingsDigest(
            repoRootPath: repoRootPath,
            iosDirectory: iosDirectory,
            projectPath: xcodeprojPath,
            workspacePath: workspacePath,
            scheme: scheme,
            configuration: configuration,
            developerDir: developerDir,
            xcodeVersionBanner: xcodeVersionBanner
        )
        if !bypassCache, let cached = ProjectScanCache.shared.cachedSettings(forDigest: cacheKey) {
            return ParsedBuildSettingsResult(
                timedOut: false,
                appTargetName: cached.appTargetName,
                appSettings: cached.appSettings,
                extensionTargets: cached.extensionTargets
            )
        }

        let extraEnv: [String: String] = developerDir.isEmpty ? [:] : ["DEVELOPER_DIR": developerDir]
        func runQuery(useWorkspace: Bool) async -> ParsedBuildSettingsResult {
            var args = ["-showBuildSettings"]
            if useWorkspace, let ws = workspacePath {
                args += ["-workspace", ws]
            } else if let proj = xcodeprojPath {
                args += ["-project", proj]
            } else {
                return ParsedBuildSettingsResult()
            }
            args += ["-scheme", scheme, "-configuration", configuration]
            args += ["-skipPackageUpdates", "-disableAutomaticPackageResolution"]
            let res = await ShellRunner.inspect(executable: "/usr/bin/xcodebuild", arguments: args, extraEnv: extraEnv, timeout: .seconds(20))
            guard res.succeeded else { return ParsedBuildSettingsResult(timedOut: res.exitCode == 124) }
            return parseBuildSettingsOutput(res.stdout, preferredTargetName: preferredTargetName)
        }

        var finalResult: ParsedBuildSettingsResult
        if workspacePath != nil {
            let wsResult = await runQuery(useWorkspace: true)
            if wsResult.timedOut || !wsResult.appSettings.isEmpty {
                finalResult = wsResult
            } else if xcodeprojPath != nil {
                // 容错回退：若 .xcworkspace 因 Pods/Scheme 尚未同步导致读取为空，自动回退用 .xcodeproj 读取基础配置
                finalResult = await runQuery(useWorkspace: false)
            } else {
                finalResult = wsResult
            }
        } else {
            finalResult = await runQuery(useWorkspace: false)
        }

        if !finalResult.timedOut && !finalResult.appSettings.isEmpty {
            if let path = finalResult.appSettings["PROJECT_FILE_PATH"] ?? xcodeprojPath {
                var seen = Set(finalResult.extensionTargets.map(\.bundleIdentifier))
                let embedded = EmbeddedTargetResolver.targets(path: path, application: finalResult.appTargetName, configuration: configuration)
                let known = Set(finalResult.extensionTargets.map(\.name))
                let missing = embedded.filter { !known.contains($0.name) }
                for target in missing where !target.bundleIdentifier.isEmpty && seen.insert(target.bundleIdentifier).inserted {
                    finalResult.extensionTargets.append(target)
                }
                // 仅为依赖变量或 xcconfig 的目标合并发起一次查询，避免逐个 Target 启动 Xcode。
                let names = missing.filter { $0.bundleIdentifier.isEmpty }.map(\.name)
                if !names.isEmpty {
                    let args = ["-showBuildSettings", "-project", path, "-configuration", configuration,
                                "-skipPackageUpdates", "-disableAutomaticPackageResolution"] + names.flatMap { ["-target", $0] }
                    let result = await ShellRunner.inspect(executable: "/usr/bin/xcodebuild", arguments: args,
                                                           extraEnv: extraEnv, timeout: .seconds(20))
                    let requested = Set(names)
                    var resolved = Set<String>()
                    if result.succeeded {
                        for target in parseBuildSettingsOutput(result.stdout, extensionsOnly: true).extensionTargets
                            where requested.contains(target.name) && seen.insert(target.bundleIdentifier).inserted {
                            finalResult.extensionTargets.append(target)
                            resolved.insert(target.name)
                        }
                    }
                    if resolved != requested {
                        finalResult.timedOut = result.exitCode == 124
                        finalResult.unresolvedExtensions = requested.subtracting(resolved).sorted()
                        return finalResult
                    }
                }
            }
            finalResult.extensionTargets = hydrateExtensionEntitlements(finalResult.extensionTargets, baseDirectory: iosDirectory)
            ProjectScanCache.shared.storeSettings(
                ProjectScanCache.CachedBuildSettingsEntry(
                    appTargetName: finalResult.appTargetName,
                    appSettings: finalResult.appSettings,
                    extensionTargets: finalResult.extensionTargets
                ),
                forDigest: cacheKey
            )
        }
        return finalResult
    }

    private static func inspectGitRepository(at rootPath: String) async -> GitRepositoryInfo {
        let wtStatus = await GitService.inspectWorkingTree(at: rootPath)
        guard wtStatus.isGitRepo else {
            return GitRepositoryInfo(isGitRepo: false)
        }

        async let remoteTask = GitService.read(["-C", rootPath, "remote", "get-url", "origin"])
        async let tagTask = GitService.read(["-C", rootPath, "describe", "--tags", "--abbrev=0"])
        async let historyTask = GitService.read(["-C", rootPath, "log", "-15", "--pretty=format:%h\u{1F}%s\u{1F}%an\u{1F}%ar\u{1F}%ad", "--date=short"])

        let remoteURL = GitRepositoryInfo.sanitizeRemoteURL(
            (await remoteTask).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        )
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

    static func inspectDependencies(repoRoot: String, iosDir: String) async -> DependencyStatus {
        let fm = FileManager.default
        let repoURL = URL(fileURLWithPath: repoRoot)
        let iosURL = URL(fileURLWithPath: iosDir)
        var status = DependencyStatus()

        // 1. 混编技术栈识别：Flutter / React Native (含 Expo) / Capacitor / Cordova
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
            if let rnVer = (deps["react-native"] as? String) ?? (devDeps["react-native"] as? String) ?? (deps["expo"] as? String) {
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
                let expoNodeModulesPath = repoURL.appendingPathComponent("node_modules/expo").path
                status.nodeModulesReady = fm.fileExists(atPath: nodeModulesPath) || fm.fileExists(atPath: expoNodeModulesPath)
                if !status.nodeModulesReady {
                    status.hybridIssueSummary = "未检测到 node_modules/react-native，请先安装 JS 依赖"
                }
            } else if deps["@capacitor/core"] != nil || devDeps["@capacitor/core"] != nil || fm.fileExists(atPath: repoURL.appendingPathComponent("config.xml").path) {
                status.techStack = .hybridOther
            }
        } else if fm.fileExists(atPath: repoURL.appendingPathComponent("config.xml").path) {
            status.techStack = .hybridOther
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

        // 3. Swift Package Manager（与 DeliveryToolchain.packageLock 共用候选集合，同时检测 Package.swift 与工程远端包引用以防缺失 Package.resolved 漏检）
        let spmCandidateURLs = DeliveryToolchain.spmLockCandidateURLs(
            projectRoot: repoRoot,
            iosProjectDirectory: iosDir,
            workspacePath: nil,
            xcodeprojPath: nil
        )
        let resolvedPath = spmCandidateURLs.map(\.path).first(where: { fm.fileExists(atPath: $0) })
        let hasPackageSwift = fm.fileExists(atPath: iosURL.appendingPathComponent("Package.swift").path)
            || fm.fileExists(atPath: repoURL.appendingPathComponent("Package.swift").path)
        var hasRemoteSPMRef = false
        if let entries = try? fm.contentsOfDirectory(atPath: iosDir) {
            for e in entries where e.hasSuffix(".xcodeproj") {
                for manifest in ["project.pbxproj", "project.xcproj"] {
                    let filePath = iosURL.appendingPathComponent(e).appendingPathComponent(manifest).path
                    if let text = try? String(contentsOfFile: filePath, encoding: .utf8),
                       text.contains("XCRemoteSwiftPackageReference") {
                        hasRemoteSPMRef = true
                        break
                    }
                }
                if hasRemoteSPMRef { break }
            }
        }
        if resolvedPath != nil || hasPackageSwift || hasRemoteSPMRef { status.usesSPM = true }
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
        if status.usesSPM {
            status.spmLockDigest = try? DeliveryToolchain.packageLock(spmCandidateURLs)
            status.spmLockValidated = true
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

    static func parseInfoPlist(
        iosDir: String,
        relativePath: String,
        fallbackProductName: String,
        buildSettings: [String: String] = [:]
    ) -> InfoPlistSummary {
        var summary = InfoPlistSummary()
        var plist: [String: Any] = [:]

        if !relativePath.isEmpty {
            let fullPath = relativePath.hasPrefix("/")
                ? relativePath
                : URL(fileURLWithPath: iosDir).appendingPathComponent(relativePath).path
            summary.path = fullPath
            if let data = try? Data(contentsOf: URL(fileURLWithPath: fullPath)),
               let parsed = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                plist = parsed
            }
        }

        if let disp = plist["CFBundleDisplayName"] as? String, !disp.isEmpty, !disp.contains("$(") {
            summary.displayName = disp
        } else if let keyDisp = buildSettings["INFOPLIST_KEY_CFBundleDisplayName"], !keyDisp.isEmpty, !keyDisp.contains("$(") {
            summary.displayName = keyDisp
        } else if let name = plist["CFBundleName"] as? String, !name.isEmpty, !name.contains("$(") {
            summary.displayName = name
        } else {
            summary.displayName = fallbackProductName
        }

        if let region = plist["CFBundleDevelopmentRegion"] as? String, !region.isEmpty, !region.contains("$(") {
            summary.developmentRegion = region
        } else if let bsRegion = buildSettings["DEVELOPMENT_LANGUAGE"], !bsRegion.isEmpty, !bsRegion.contains("$(") {
            summary.developmentRegion = bsRegion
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

        // 动态发现 Info.plist 与现代 Xcode INFOPLIST_KEY_* 中配置的所有隐私权限声明 (NS*UsageDescription)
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
        var detectedPermKeys: Set<String> = Set(plist.keys.filter { $0.hasSuffix("UsageDescription") })
        for (bsKey, bsVal) in buildSettings where bsKey.hasPrefix("INFOPLIST_KEY_") && bsKey.hasSuffix("UsageDescription") && !bsVal.isEmpty {
            let stripped = String(bsKey.dropFirst("INFOPLIST_KEY_".count))
            detectedPermKeys.insert(stripped)
        }
        var detectedPerms: [String] = []
        for key in detectedPermKeys.sorted() {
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

        // 屏幕方向（兼容物理 Info.plist 与现代 INFOPLIST_KEY_UISupportedInterfaceOrientations）
        let orientationMap: [String: String] = [
            "UIInterfaceOrientationPortrait": "竖屏",
            "UIInterfaceOrientationPortraitUpsideDown": "倒置竖屏",
            "UIInterfaceOrientationLandscapeLeft": "左横屏",
            "UIInterfaceOrientationLandscapeRight": "右横屏"
        ]
        if let orientations = plist["UISupportedInterfaceOrientations"] as? [String], !orientations.isEmpty {
            summary.supportedOrientations = orientations.map { orientationMap[$0] ?? $0.replacingOccurrences(of: "UIInterfaceOrientation", with: "") }
        } else if let bsOrient = buildSettings["INFOPLIST_KEY_UISupportedInterfaceOrientations"] ?? buildSettings["INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone"], !bsOrient.isEmpty {
            let tokens = bsOrient.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            summary.supportedOrientations = tokens.map { orientationMap[$0] ?? $0.replacingOccurrences(of: "UIInterfaceOrientation", with: "") }
        }

        // 设备能力要求
        if let caps = plist["UIRequiredDeviceCapabilities"] as? [String], !caps.isEmpty {
            summary.requiredDeviceCapabilities = caps
        }

        // 强制外观模式
        if let style = plist["UIUserInterfaceStyle"] as? String, !style.isEmpty {
            summary.userInterfaceStyle = style
        } else if let bsStyle = buildSettings["INFOPLIST_KEY_UIUserInterfaceStyle"], !bsStyle.isEmpty {
            summary.userInterfaceStyle = bsStyle
        }

        // 出口合规声明
        if let enc = plist["ITSAppUsesNonExemptEncryption"] as? Bool {
            summary.usesNonExemptEncryption = enc
        } else if let bsEnc = buildSettings["INFOPLIST_KEY_ITSAppUsesNonExemptEncryption"]?.lowercased(), !bsEnc.isEmpty {
            if bsEnc == "yes" || bsEnc == "true" || bsEnc == "1" {
                summary.usesNonExemptEncryption = true
            } else if bsEnc == "no" || bsEnc == "false" || bsEnc == "0" {
                summary.usesNonExemptEncryption = false
            }
        }

        // Scene 多窗口支持
        summary.supportsSceneManifest = (plist["UIApplicationSceneManifest"] != nil)
            || (buildSettings["INFOPLIST_KEY_UIApplicationSceneManifest_Generation"]?.uppercased() == "YES")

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

    /// 按目标配置的 CODE_SIGN_ENTITLEMENTS 精确解析能力清单（禁止回退扫描主工程首个 .entitlements 造成误归属）。
    nonisolated static func parseEntitlementsIfPresent(baseDir: String, relativePath: String) -> EntitlementSummary? {
        let clean = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !clean.contains("$") else { return nil }
        let dir = baseDir.isEmpty ? "/" : baseDir
        let summary = parseEntitlements(iosDir: dir, relativePath: clean, allowFallbackDiscovery: false)
        return summary.path.isEmpty ? nil : summary
    }

    /// 扫描期与上下文刷新期统一回填各扩展目标的实际 .entitlements 能力摘要（实时读取磁盘，避免缓存陈旧）。
    nonisolated static func hydrateExtensionEntitlements(_ extensions: [AppExtensionTargetInfo], baseDirectory: String) -> [AppExtensionTargetInfo] {
        extensions.map { ext in
            var copy = ext
            if !copy.entitlementsPath.isEmpty,
               let parsed = parseEntitlementsIfPresent(baseDir: baseDirectory, relativePath: copy.entitlementsPath) {
                copy.entitlements = parsed
            }
            return copy
        }
    }

    private static func parseEntitlements(iosDir: String, relativePath: String, allowFallbackDiscovery: Bool = true) -> EntitlementSummary {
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
        if targetPath == nil, allowFallbackDiscovery, let enumerator = FileManager.default.enumerator(atPath: iosDir) {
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

    private struct ProfileCacheEntry: Sendable {
        let modifiedAt: Date
        let fileSize: Int64
        let inode: UInt64
        let contentHash: Data
        let info: ProvisioningProfileInfo
    }

    private final class ProfileCacheBox: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: ProfileCacheEntry] = [:]

        func lookup(path: String, modifiedAt: Date, fileSize: Int64, inode: UInt64, contentHash: Data) -> ProvisioningProfileInfo? {
            lock.lock()
            defer { lock.unlock() }
            guard let item = entries[path],
                  item.modifiedAt == modifiedAt,
                  item.fileSize == fileSize,
                  item.inode == inode,
                  item.contentHash == contentHash else { return nil }
            return item.info
        }

        func store(path: String, modifiedAt: Date, fileSize: Int64, inode: UInt64, contentHash: Data, info: ProvisioningProfileInfo) {
            lock.lock()
            entries[path] = ProfileCacheEntry(modifiedAt: modifiedAt, fileSize: fileSize, inode: inode, contentHash: contentHash, info: info)
            lock.unlock()
        }
    }

    private static let profileCache = ProfileCacheBox()
    private static let xmlStartMarker = Data("<?xml".utf8)
    private static let plistStartMarker = Data("<plist".utf8)
    private static let plistEndMarker = Data("</plist>".utf8)

    /// 零子进程极速解析 .mobileprovision：直接从 CMS 二进制信封中切片提取明文 XML Plist（比派生 security cms -D 快 50x-100x）
    static func extractEmbeddedPlistDictionary(fromMobileProvisionData data: Data) -> [String: Any]? {
        let startRange = data.range(of: xmlStartMarker) ?? data.range(of: plistStartMarker)
        guard let start = startRange?.lowerBound,
              let endRange = data.range(of: plistEndMarker, options: [], in: start..<data.endIndex) else {
            return nil
        }
        let xmlSlice = data[start..<endRange.upperBound]
        return (try? PropertyListSerialization.propertyList(from: Data(xmlSlice), options: [], format: nil)) as? [String: Any]
    }

    /// 优先零子进程内存解码 .mobileprovision，仅在极端非标格式时回退调用 `/usr/bin/security cms -D`
    static func decodeProvisioningProfilePlist(at path: String) async -> [String: Any]? {
        if let rawData = try? Data(contentsOf: URL(fileURLWithPath: path), options: [.mappedIfSafe]),
           let fastDict = extractEmbeddedPlistDictionary(fromMobileProvisionData: rawData) {
            return fastDict
        }
        let res = await ShellRunner.run(executable: "/usr/bin/security", arguments: ["cms", "-D", "-i", path])
        guard res.succeeded, let data = res.stdout.data(using: .utf8) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }

    static func loadAllProvisioningProfiles() async -> [ProvisioningProfileInfo] {
        await loadAllProvisioningProfilesResult().items
    }

    /// 数据源级加载本地描述文件：严格区分「目录缺失」、「目录正常为空」、「部分解析失败」与「权限/全部损坏失败」。
    static func loadAllProvisioningProfilesResult(
        directories customDirectories: [String]? = nil
    ) async -> SigningAssetLoadOutcome<ProvisioningProfileInfo> {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let dirs = customDirectories ?? [
            "\(home)/Library/Developer/Xcode/UserData/Provisioning Profiles",
            "\(home)/Library/MobileDevice/Provisioning Profiles"
        ]

        var files: [String] = []
        var existingDirCount = 0
        var directoryReadErrors: [String] = []

        for dir in dirs {
            do {
                let attrs = try fm.attributesOfItem(atPath: dir)
                let fileType = attrs[.type] as? FileAttributeType
                guard fileType == .typeDirectory else {
                    directoryReadErrors.append("路径不是目录：\(URL(fileURLWithPath: dir).lastPathComponent)")
                    continue
                }
                existingDirCount += 1
                let entries = try fm.contentsOfDirectory(atPath: dir)
                for entry in entries where entry.hasSuffix(".mobileprovision") {
                    files.append(URL(fileURLWithPath: dir).appendingPathComponent(entry).path)
                }
            } catch let nsErr as NSError where nsErr.domain == NSCocoaErrorDomain && nsErr.code == CocoaError.fileReadNoSuchFile.rawValue {
                // 明确目录不存在才计为缺失；上级目录无权限等错误走 catch 分支计为失败
                continue
            } catch let nsErr as NSError where nsErr.domain == NSPOSIXErrorDomain && nsErr.code == Int(ENOENT) {
                continue
            } catch {
                directoryReadErrors.append(error.localizedDescription)
            }
        }

        if existingDirCount == 0 {
            if let firstErr = directoryReadErrors.first {
                return .failed(reason: "无法访问描述文件目录：\(firstErr)")
            }
            return .sourceMissing
        }

        if files.isEmpty {
            if let firstErr = directoryReadErrors.first {
                return .failed(reason: "读取描述文件目录失败：\(firstErr)")
            }
            return .loaded(items: [], partialFailures: 0)
        }

        let parseResults: [(path: String, info: ProvisioningProfileInfo?)] = await withTaskGroup(
            of: (String, ProvisioningProfileInfo?).self
        ) { group in
            for file in files {
                group.addTask {
                    let info = await parseProvisioningProfile(at: file)
                    return (file, info)
                }
            }
            var collected: [(String, ProvisioningProfileInfo?)] = []
            collected.reserveCapacity(files.count)
            for await item in group {
                collected.append(item)
            }
            return collected
        }

        var profiles: [ProvisioningProfileInfo] = []
        var seenUUIDs: Set<String> = []
        var parseFailureCount = 0
        for result in parseResults {
            guard let info = result.info else {
                parseFailureCount += 1
                continue
            }
            if seenUUIDs.insert(info.uuid).inserted {
                profiles.append(info)
            }
        }

        let totalFailures = parseFailureCount + directoryReadErrors.count
        let sorted = profiles.sorted { ($0.expirationDate ?? .distantPast) > ($1.expirationDate ?? .distantPast) }
        return SigningAssetLoadOutcome.normalized(
            items: sorted,
            partialFailures: totalFailures,
            allFailedReason: "本机描述文件全部解析失败（共 \(parseFailureCount) 份损坏或不可读）"
        )
    }

    private static func parseProvisioningProfile(at path: String) async -> ProvisioningProfileInfo? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let modDate = (attrs?[.modificationDate] as? Date) ?? .distantPast
        let fileSize = (attrs?[.size] as? Int64) ?? -1
        let inode = (attrs?[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        let rawBytes = try? Data(contentsOf: URL(fileURLWithPath: path), options: [.mappedIfSafe])
        let contentHash = rawBytes.map { Data(SHA256.hash(data: $0)) } ?? Data()

        if fileSize >= 0, !contentHash.isEmpty,
           let cached = profileCache.lookup(path: path, modifiedAt: modDate, fileSize: fileSize, inode: inode, contentHash: contentHash) {
            return cached
        }

        guard let plist = await decodeProvisioningProfilePlist(at: path),
              let rawUUID = plist["UUID"] as? String else {
            return nil
        }
        let uuid = rawUUID.trimmingCharacters(in: .whitespacesAndNewlines)
        let teamIDs = (plist["TeamIdentifier"] as? [String] ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !uuid.isEmpty,
              let expirationDate = plist["ExpirationDate"] as? Date,
              let primaryTeamID = teamIDs.first else {
            return nil
        }

        let name = plist["Name"] as? String ?? uuid
        let teamName = plist["TeamName"] as? String ?? ""
        let creationDate = plist["CreationDate"] as? Date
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

        let info = ProvisioningProfileInfo(
            uuid: uuid,
            name: name,
            teamID: primaryTeamID,
            teamName: teamName,
            appIDPattern: appID,
            creationDate: creationDate,
            expirationDate: expirationDate,
            profileType: profileType,
            provisionedDeviceCount: devices.count,
            provisionedDeviceUDIDs: devices,
            filePath: path
        )
        if fileSize >= 0, !contentHash.isEmpty {
            profileCache.store(path: path, modifiedAt: modDate, fileSize: fileSize, inode: inode, contentHash: contentHash, info: info)
        }
        return info
    }

    static func loadSigningIdentities() async -> [SigningIdentityInfo] {
        await loadSigningIdentitiesResult().items
    }

    /// 纯函数解析 `security find-identity -v -p codesigning` 标准输出（便于离线测试各类格式与残缺输出）。
    static func parseSigningIdentitiesOutput(_ stdout: String) -> SigningAssetLoadOutcome<SigningIdentityInfo> {
        let regex = try? NSRegularExpression(pattern: #"\d+\)\s+([A-F0-9]{40})\s+"([^"]+)""#)
        let countRegex = try? NSRegularExpression(pattern: #"(\d+)\s+valid identit(?:y|ies) found"#)
        var items: [SigningIdentityInfo] = []
        var reportedValidCount: Int? = nil

        for line in stdout.split(separator: "\n") {
            let str = String(line)
            let range = NSRange(str.startIndex..., in: str)
            if let match = regex?.firstMatch(in: str, options: [], range: range),
               let r1 = Range(match.range(at: 1), in: str),
               let r2 = Range(match.range(at: 2), in: str) {
                items.append(SigningIdentityInfo(sha1: String(str[r1]), name: String(str[r2])))
            } else if let cMatch = countRegex?.firstMatch(in: str, options: [], range: range),
                      let cr = Range(cMatch.range(at: 1), in: str),
                      let parsed = Int(str[cr]) {
                reportedValidCount = parsed
            }
        }

        guard let expected = reportedValidCount else {
            return .failed(reason: "钥匙串证书输出缺少汇总计数行，格式无法确认")
        }
        if expected == 0 && items.isEmpty {
            return .loaded(items: [], partialFailures: 0)
        }
        if expected != items.count {
            let diff = abs(expected - items.count)
            return SigningAssetLoadOutcome.normalized(
                items: items,
                partialFailures: diff,
                allFailedReason: "钥匙串证书输出计数（\(expected)）与已解析数量（\(items.count)）不一致"
            )
        }
        return .loaded(items: items, partialFailures: 0)
    }

    /// 数据源级加载钥匙串代码签名证书：严格区分「命令失败/超时/输出损坏」与「钥匙串正常无有效证书」。
    static func loadSigningIdentitiesResult() async -> SigningAssetLoadOutcome<SigningIdentityInfo> {
        let res = await ShellRunner.inspect(
            executable: "/usr/bin/security",
            arguments: ["find-identity", "-v", "-p", "codesigning"],
            timeout: .seconds(15)
        )
        if res.exitCode == 124 {
            return .failed(reason: "读取本机钥匙串签名证书超时")
        }
        if res.exitCode == 130 {
            return .failed(reason: "读取本机钥匙串签名证书已取消")
        }
        guard res.succeeded else {
            let detail = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failed(reason: detail.isEmpty ? "security find-identity 执行失败（退出码 \(res.exitCode)）" : "读取钥匙串证书失败：\(detail)")
        }
        return parseSigningIdentitiesOutput(res.stdout)
    }

    /// 读取本机 Xcode 已登录的 Apple 开发者账号团队列表（用于精准判断 Automatic 云端自动托管签名能力）
    static func loadXcodeDeveloperTeams() -> [XcodeDeveloperTeamInfo] {
        loadXcodeDeveloperTeamsResult().items
    }

    /// 数据源级加载 Xcode 开发者账号团队：严格区分「偏好文件明确不存在（未配置）」、「权限/读取/plist 损坏失败」与「部分条目异常」。
    static func loadXcodeDeveloperTeamsResult(
        plistPath customPlistPath: String? = nil
    ) -> SigningAssetLoadOutcome<XcodeDeveloperTeamInfo> {
        let fm = FileManager.default
        let plistPath = customPlistPath ?? fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/com.apple.dt.Xcode.plist").path
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: plistPath))
        } catch let nsErr as NSError where nsErr.domain == NSCocoaErrorDomain && nsErr.code == CocoaError.fileReadNoSuchFile.rawValue {
            return .sourceMissing
        } catch let nsErr as NSError where nsErr.domain == NSPOSIXErrorDomain && nsErr.code == Int(ENOENT) {
            return .sourceMissing
        } catch {
            return .failed(reason: "无法读取 Xcode 开发者账号偏好文件：\(error.localizedDescription)")
        }

        let plistObj: Any
        do {
            plistObj = try PropertyListSerialization.propertyList(from: data, format: nil)
        } catch {
            return .failed(reason: "Xcode 开发者账号偏好文件解析失败：\(error.localizedDescription)")
        }
        guard let plist = plistObj as? [String: Any] else {
            return .failed(reason: "Xcode 开发者账号偏好文件结构无效")
        }

        var teamsByID: [String: (info: XcodeDeveloperTeamInfo, verifiedEligibility: Bool)] = [:]
        var malformedCount = 0
        let rawSources: [Any?] = [
            plist["IDEProvisioningTeamByIdentifier"],
            plist["IDEProvisioningTeams"]
        ]

        for rawSource in rawSources {
            guard let rawSource else { continue }
            guard let dict = rawSource as? [String: Any] else {
                malformedCount += 1
                continue
            }
            for (_, value) in dict {
                guard let teamArray = value as? [[String: Any]] else {
                    malformedCount += 1
                    continue
                }
                for item in teamArray {
                    guard let teamID = item["teamID"] as? String, !teamID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        malformedCount += 1
                        continue
                    }
                    let teamName = (item["teamName"] as? String) ?? teamID
                    let teamType = (item["teamType"] as? String) ?? ""
                    let lowerType = teamType.lowercased()
                    let isFree: Bool
                    let verifiedEligibility: Bool
                    if let b = item["isFreeProvisioningTeam"] as? Bool {
                        isFree = b
                        verifiedEligibility = true
                    } else if let n = item["isFreeProvisioningTeam"] as? NSNumber {
                        isFree = n.boolValue
                        verifiedEligibility = true
                    } else if !lowerType.isEmpty {
                        if lowerType.contains("personal") || lowerType.contains("free") {
                            isFree = true
                            verifiedEligibility = true
                        } else if lowerType.contains("company") || lowerType.contains("organization") || lowerType.contains("enterprise") || lowerType.contains("individual") || lowerType.contains("in-house") {
                            isFree = false
                            verifiedEligibility = true
                        } else {
                            // 未知团队类型不误判为付费，按未验证保守处理
                            isFree = true
                            verifiedEligibility = false
                        }
                    } else {
                        // 同时缺少免费标记与团队类型：严禁误判为付费账号
                        isFree = true
                        verifiedEligibility = false
                    }
                    let info = XcodeDeveloperTeamInfo(
                        teamID: teamID,
                        teamName: teamName,
                        teamType: teamType,
                        isFreeProvisioningTeam: isFree
                    )
                    if let existing = teamsByID[teamID] {
                        // 仅允许已验证的付费记录覆盖旧记录，绝不让未验证记录覆盖已验证记录
                        if verifiedEligibility && (!existing.verifiedEligibility || (existing.info.isFreeProvisioningTeam && !info.isFreeProvisioningTeam)) {
                            teamsByID[teamID] = (info, true)
                        }
                    } else {
                        teamsByID[teamID] = (info, verifiedEligibility)
                    }
                }
            }
        }
        let sorted = teamsByID.values.map(\.info).sorted { $0.teamName < $1.teamName }
        return SigningAssetLoadOutcome.normalized(
            items: sorted,
            partialFailures: malformedCount,
            allFailedReason: "Xcode 开发者团队条目全部解析失败"
        )
    }

    // MARK: - Crash SDK 与 dSYM 工具自动探测

    /// 根据工程已接入的 CocoaPods / SwiftPM / 本地 Framework 自动识别主流 Crash / APM 平台
    static func detectCrashSDKs(
        podNames: [String],
        spmNames: [String],
        frameworkNames: [String]
    ) -> [DSYMUploadPlatform] {
        let combined = (podNames + spmNames + frameworkNames).map { $0.lowercased() }
        var detected: [DSYMUploadPlatform] = []

        if combined.contains(where: { $0 == "bugly" || $0.contains("bugly") }) {
            detected.append(.bugly)
        }
        if combined.contains(where: { $0.contains("firebasecrashlytics") || $0.contains("firebase-ios-sdk") || $0 == "crashlytics" }) {
            detected.append(.firebase)
        }
        if combined.contains(where: { $0 == "sentry" || $0.hasPrefix("sentry-") || $0.hasPrefix("sentry/") || $0.contains("sentrycocoa") }) {
            detected.append(.sentry)
        }
        if combined.contains(where: { $0.contains("umapm") || $0 == "umeng" || $0.hasPrefix("umeng") || $0 == "umcommon" }) {
            detected.append(.umeng)
        }
        return detected
    }

    /// 从 Podfile.lock / Podfile 中提取依赖名称用于崩溃 SDK 识别
    static func extractPodNames(in iosDir: String) -> [String] {
        let iosURL = URL(fileURLWithPath: iosDir)
        var names: Set<String> = []

        let lockPath = iosURL.appendingPathComponent("Podfile.lock").path
        if let lockStr = try? String(contentsOfFile: lockPath, encoding: .utf8) {
            var inPodsSection = false
            for rawLine in lockStr.components(separatedBy: "\n") {
                if rawLine == "PODS:" {
                    inPodsSection = true
                    continue
                }
                if inPodsSection {
                    if !rawLine.hasPrefix(" ") && !rawLine.isEmpty {
                        break
                    }
                    if rawLine.hasPrefix("  - ") {
                        let rest = String(rawLine.dropFirst(4))
                        let token = rest.split(whereSeparator: { $0 == " " || $0 == "(" || $0 == ":" }).first.map(String.init) ?? ""
                        let base = token.split(separator: "/").first.map(String.init) ?? token
                        if !base.isEmpty {
                            names.insert(base)
                        }
                    }
                }
            }
        }

        let podfilePath = iosURL.appendingPathComponent("Podfile").path
        if let podfileStr = try? String(contentsOfFile: podfilePath, encoding: .utf8) {
            let regex = try? NSRegularExpression(pattern: #"^\s*pod\s+['"]([^'"]+)['"]"#, options: .anchorsMatchLines)
            let range = NSRange(podfileStr.startIndex..., in: podfileStr)
            for match in regex?.matches(in: podfileStr, options: [], range: range) ?? [] {
                if let r = Range(match.range(at: 1), in: podfileStr) {
                    let base = String(podfileStr[r]).split(separator: "/").first.map(String.init) ?? String(podfileStr[r])
                    if !base.isEmpty {
                        names.insert(base)
                    }
                }
            }
        }
        return Array(names)
    }

    /// 自动探测工程目录中的 GoogleService-Info.plist（Firebase Crashlytics 必需）
    static func discoverGoogleServicePlist(in iosDir: String, rootPath: String) -> String? {
        let fm = FileManager.default
        let searchRoots = Array(NSOrderedSet(array: [iosDir, rootPath]).compactMap { $0 as? String })
        let skipDirs: Set<String> = ["Pods", "build", "DerivedData", ".git", "node_modules", ".dart_tool", "Carthage", ".build"]

        for base in searchRoots {
            let direct = URL(fileURLWithPath: base).appendingPathComponent("GoogleService-Info.plist").path
            if fm.fileExists(atPath: direct) {
                return direct
            }
            let baseURL = URL(fileURLWithPath: base)
            let baseDepth = baseURL.pathComponents.count
            guard let enumerator = fm.enumerator(
                at: baseURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }

            for case let fileURL as URL in enumerator {
                let name = fileURL.lastPathComponent
                let depth = fileURL.pathComponents.count - baseDepth
                let isDir = (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDir {
                    if skipDirs.contains(name) || depth >= 4 {
                        enumerator.skipDescendants()
                    }
                    continue
                }
                if name == "GoogleService-Info.plist" {
                    return fileURL.path
                }
            }
        }
        return nil
    }

    /// 自动探测 Firebase Crashlytics 官方 upload-symbols 可执行文件
    static func discoverFirebaseUploadSymbols(in iosDir: String, rootPath: String) -> String? {
        let fm = FileManager.default
        let candidates = [
            URL(fileURLWithPath: iosDir).appendingPathComponent("Pods/FirebaseCrashlytics/upload-symbols").path,
            URL(fileURLWithPath: rootPath).appendingPathComponent("Pods/FirebaseCrashlytics/upload-symbols").path,
            URL(fileURLWithPath: iosDir).appendingPathComponent("Pods/Fabric/upload-symbols").path,
            "/opt/homebrew/bin/upload-symbols",
            "/usr/local/bin/upload-symbols"
        ]
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    static func computePackagingAvailability(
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


extension ProjectScanner {
    /// 真实 Apple `.mobileprovision` 中 `com.apple.developer.associated-domains` 既可能为 `"*"` 通配字符串，也可能为 `[String]` 列表。
    enum AssociatedDomainsGrant: Decodable, Sendable, Equatable {
        case single(String)
        case list([String])

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let scalar = try? container.decode(String.self) {
                self = .single(scalar)
            } else {
                self = .list(try container.decode([String].self))
            }
        }

        private static func pattern(_ granted: String, matches required: String) -> Bool {
            let g = granted.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let r = required.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !g.isEmpty, !r.isEmpty else { return false }
            if g == "*" || g == r { return true }
            if let gColon = g.firstIndex(of: ":"), let rColon = r.firstIndex(of: ":") {
                let gService = g[..<gColon]
                let rService = r[..<rColon]
                guard gService == rService else { return false }
                let gHost = g[g.index(after: gColon)...]
                let rHost = r[r.index(after: rColon)...]
                if gHost == "*" { return !rHost.isEmpty }
                if gHost.hasPrefix("*.") {
                    let suffix = gHost.dropFirst(1)
                    return rHost.count > suffix.count && rHost.hasSuffix(suffix)
                }
                return gHost == rHost
            }
            if g.hasSuffix(".*") {
                return r.hasPrefix(String(g.dropLast()))
            }
            if g.hasPrefix("*.") {
                let suffix = g.dropFirst(1)
                return r.count > suffix.count && r.hasSuffix(suffix)
            }
            return false
        }

        func allows(_ requiredDomains: [String]) -> Bool {
            guard !requiredDomains.isEmpty else { return true }
            let patterns: [String]
            switch self {
            case .single(let s): patterns = [s]
            case .list(let items): patterns = items
            }
            guard !patterns.isEmpty else { return false }
            return requiredDomains.allSatisfy { req in
                patterns.contains { Self.pattern($0, matches: req) }
            }
        }
    }

    /// 仅提取预检需要的权限，避免将整份签名资产纳入审批记录。
    struct SigningGrants: Decodable, Sendable {
        let application: String
        let groups: [String]?
        let push: String?
        let domains: AssociatedDomainsGrant?
        let debug: Bool?
        enum CodingKeys: String, CodingKey {
            case debug = "get-task-allow"
            case application = "application-identifier"
            case groups = "com.apple.security.application-groups"
            case push = "aps-environment"
            case domains = "com.apple.developer.associated-domains"
        }
    }

    /// 从系统解码结果读取本次有效授权，不信任扫描时缓存的 XML 片段。
    struct SigningEnvelope: Decodable, Sendable {
        let uuid: String
        let expires: Date
        let teams: [String]
        let certificates: [Data]
        let grants: SigningGrants
        let devices: [String]?
        let allDevices: Bool?
        enum CodingKeys: String, CodingKey {
            case uuid = "UUID", expires = "ExpirationDate", teams = "TeamIdentifier"
            case certificates = "DeveloperCertificates", grants = "Entitlements"
            case devices = "ProvisionedDevices", allDevices = "ProvisionsAllDevices"
        }
        var type: ProvisioningProfileType {
            if allDevices == true { return .enterprise }
            if let devices, !devices.isEmpty { return grants.debug == true ? .development : .adHoc }
            return .appStore
        }
    }

    static func decodeSigningEnvelope(from plistData: Data) throws -> SigningEnvelope {
        try PropertyListDecoder().decode(SigningEnvelope.self, from: plistData)
    }

    static func validateCapabilities(required: EntitlementSummary, grants: SigningGrants) -> Bool {
        let groups = Set(grants.groups ?? [])
        let groupsOK = Set(required.appGroups).isSubset(of: groups)
        let pushOK = required.apsEnvironment == nil || !(grants.push?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let domainsOK = required.associatedDomains.isEmpty || (grants.domains?.allows(required.associatedDomains) == true)
        return groupsOK && pushOK && domainsOK
    }

    static func verifyTargetCapabilities(bundle: String, request: BuildRequest, grants: SigningGrants) throws {
        if bundle == request.bundleIdentifier, let required = request.requiredCapabilities {
            guard validateCapabilities(required: required, grants: grants) else {
                throw RepositoryIssue("主应用描述文件缺少所需的应用组、推送或关联域名能力")
            }
        } else if let extRequired = request.extensionRequiredCapabilities[bundle] {
            guard validateCapabilities(required: extRequired, grants: grants) else {
                throw RepositoryIssue("扩展描述文件缺少所需能力：\(bundle)")
            }
        }
    }

    /// 执行前重新解析本机描述文件，不能仅凭缓存的 UUID、文件时间和名称判断授权。
    /// - Parameter request: 冻结的主应用、扩展和签名选择。
    /// - Throws: 证书与私钥不再可用、团队或扩展授权不一致、设备范围无交集时拒绝。
    static func verifyManualSigning(_ request: BuildRequest) async throws {
        let isEffectiveManual = request.signingMode == .manual
            || (request.signingMode == .projectDefault && request.projectDefaultSignStyle.lowercased() == "manual")
        guard isEffectiveManual else { return }
        guard let main = request.manualProfile, let fingerprint = request.signingFingerprint,
              !main.teamID.isEmpty, request.developmentTeam.isEmpty || request.developmentTeam == main.teamID,
              request.expectedExtensionIDs.isSubset(of: Set(request.extensionManualProfiles.keys)),
              await loadSigningIdentities().contains(where: { $0.sha1 == fingerprint && $0.name == request.manualSigningIdentityName }) else {
            throw RepositoryIssue("签名证书、私钥、团队或扩展配置已失效")
        }
        var targets = request.extensionManualProfiles
        targets[request.bundleIdentifier] = main
        var devices: Set<String>?
        for (bundle, profile) in targets {
            try Task.checkCancellation()
            let result = await ShellRunner.inspect(executable: "/usr/bin/security", arguments: ["cms", "-D", "-i", profile.filePath],
                                                   timeout: .seconds(10))
            guard !profile.isExpired, profile.teamID == main.teamID, profile.matches(bundleIdentifier: bundle),
                  profile.profileType == request.packagingType.matchingProfileType, result.succeeded,
                  let envelope = try? decodeSigningEnvelope(from: Data(result.stdout.utf8)),
                  envelope.uuid == profile.uuid, envelope.expires > Date(), envelope.teams.first == main.teamID,
                  envelope.type == profile.profileType, envelope.certificates.contains(where: { certificate in
                      // 钥匙串的 find-identity 使用 SHA-1 作为既有证书标识，此处仅做身份映射。
                      Insecure.SHA1.hash(data: certificate).map { String(format: "%02X", $0) }.joined() == fingerprint
                  }),
                  envelope.grants.application == profile.appIDPattern else {
                throw RepositoryIssue("描述文件与已选证书或应用不匹配：" + bundle)
            }
            if profile.profileType == .development || profile.profileType == .adHoc {
                let allowed = Set((envelope.devices ?? []).map { $0.lowercased() })
                devices = devices?.intersection(allowed) ?? allowed
                guard devices?.isEmpty == false else { throw RepositoryIssue("应用与扩展无共同授权设备") }
            }
            try verifyTargetCapabilities(bundle: bundle, request: request, grants: envelope.grants)
        }
    }
}
