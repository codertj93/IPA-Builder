import Foundation

/// 打包前校验失败时保留用户原输入，避免静默改号或忽略参数。
nonisolated enum PackagingInputError: LocalizedError {
    case invalidBuild, invalidArguments, conflictingOption(String)

    var errorDescription: String? {
        switch self {
        case .invalidBuild: "无法安全递增 Build，请输入有效整数或选择“不自增”。"
        case .invalidArguments: "额外编译参数存在未闭合引号、无效转义或控制字符。"
        case .conflictingOption(let name): "额外编译参数与工作台配置冲突：\(name)"
        }
    }
}

extension BuildIncrementStrategy {
    /// 预览和执行使用同一规则，不能把无法解析的值当作零。
    /// - Parameter current: 扫描得到的原始构建号。
    /// - Returns: 本次构建的预期值。
    /// - Throws: 原值无法安全递增时返回输入错误。
    nonisolated func plannedBuild(_ current: String) throws -> String {
        guard self != .none else { return current }
        guard !current.isEmpty, current.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = Int(current), value < Int.max else { throw PackagingInputError.invalidBuild }
        return String(value + 1)
    }
}

/// 只生成进程参数，不调用命令解释器，不展开变量或通配符。
nonisolated enum BuildArguments {
    /// 保留成对引号内的空格、空值与参数顺序。
    /// - Parameter input: 高级选项中的额外参数。
    /// - Returns: 可传给进程的独立参数。
    /// - Throws: 引号、转义或工作台托管选项冲突。
    static func parse(_ input: String) throws -> [String] {
        var tokens: [String] = []
        var word = ""
        var quote: Character?
        var escaped = false
        var started = false
        for character in input {
            guard character != "\0", !character.isNewline else { throw PackagingInputError.invalidArguments }
            if escaped {
                word.append(character)
                escaped = false
            } else if character == "\\", quote != "'" {
                escaped = true
            } else if let delimiter = quote {
                if character == delimiter { quote = nil } else { word.append(character) }
            } else if character == "'" || character == "\"" {
                quote = character
            } else if character.isWhitespace {
                if started { tokens.append(word) }
                word = ""
                started = false
                continue
            } else {
                word.append(character)
            }
            started = true
        }
        guard !escaped, quote == nil else { throw PackagingInputError.invalidArguments }
        if started { tokens.append(word) }
        let managedOptions: Set<String> = [
            "-scheme", "-configuration", "-project", "-workspace", "-target", "-archivePath",
            "-derivedDataPath", "-destination", "-exportPath", "-exportOptionsPlist",
            "-clonedSourcePackagesDirPath", "-xcconfig", "-sdk", "-toolchain",
            "-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration", "-resultBundlePath"
        ]
        let managedSettings: Set<String> = [
            "PRODUCT_BUNDLE_IDENTIFIER", "CURRENT_PROJECT_VERSION", "MARKETING_VERSION",
            "DEVELOPMENT_TEAM", "CODE_SIGN_STYLE", "CODE_SIGN_IDENTITY",
            "PROVISIONING_PROFILE", "PROVISIONING_PROFILE_SPECIFIER",
            "CODE_SIGNING_ALLOWED", "CODE_SIGNING_REQUIRED", "CODE_SIGN_ENTITLEMENTS",
            "ENABLE_USER_SCRIPT_SANDBOXING", "SYMROOT", "OBJROOT", "DSTROOT",
            "SHARED_PRECOMPS_DIR", "CLANG_MODULE_CACHE_PATH", "SWIFT_MODULE_CACHE_PATH",
            "OTHER_CODE_SIGN_FLAGS", "CODE_SIGN_INJECT_BASE_ENTITLEMENTS"
        ]
        let managedActions: Set<String> = [
            "build", "build-for-testing", "analyze", "archive", "test",
            "test-without-building", "installsrc", "install", "clean", "docbuild"
        ]
        var expectsOptionValue = false
        for token in tokens {
            if token.hasPrefix("-") {
                let optionHead = String(token.prefix { $0 != "=" })
                if managedOptions.contains(token) || managedOptions.contains(optionHead) {
                    throw PackagingInputError.conflictingOption(token)
                }
                // 常见接受后续单值的非托管开关（如 -jobs 4 / -parallelizeTargets 无值）
                expectsOptionValue = !token.contains("=") && ["-jobs", "-maximum-concurrent-test-device-destinations", "-parallel-testing-worker-count"].contains(token)
                continue
            }
            if token.contains("=") {
                expectsOptionValue = false
                let rawKey = String(token.prefix { $0 != "=" })
                let baseKey = String(rawKey.prefix { $0 != "[" }).uppercased()
                if managedSettings.contains(baseKey) { throw PackagingInputError.conflictingOption(rawKey) }
                continue
            }
            if expectsOptionValue {
                expectsOptionValue = false
                continue
            }
            if managedActions.contains(token.lowercased()) {
                throw PackagingInputError.conflictingOption(token)
            }
        }
        return tokens
    }
}

extension IOSProjectRecord {
    /// 等待资产时允许系统更新证书匹配结果，用户选定的源码、签名方式与交付参数必须保持一致。
    /// - Parameter previous: 启动前的工程快照。
    /// - Returns: 是否仍可按原意继续构建。
    nonisolated func matchesBuildSelection(_ previous: Self) -> Bool {
        guard lastScan?.bundleIdentifier == previous.lastScan?.bundleIdentifier,
              lastScan?.developmentTeam == previous.lastScan?.developmentTeam,
              lastScan?.marketingVersion == previous.lastScan?.marketingVersion,
              lastScan?.buildNumber == previous.lastScan?.buildNumber,
              lastScan?.gitInfo.currentBranch == previous.lastScan?.gitInfo.currentBranch else { return false }
        var snapshot = previous
        snapshot.lastScan = lastScan
        snapshot.manualSigningIdentityName = manualSigningIdentityName
        snapshot.manualProfileUUID = manualProfileUUID
        snapshot.extensionManualProfileUUIDs = extensionManualProfileUUIDs
        return self == snapshot
    }

    /// 方案只还原构建参数，签名和分发引用由状态层按当前资产复核。
    /// - Parameter preset: 用户选择或入队时保存的方案。
    nonisolated mutating func restoreBuildOptions(_ preset: BuildPreset) {
        selectedPackagingType = preset.packagingType
        if !preset.scheme.isEmpty { selectedScheme = preset.scheme }
        if !preset.configuration.isEmpty { selectedConfiguration = preset.configuration }
        signingMode = preset.signingMode
        fastPackForDev = preset.fastPackForDev
        cleanBeforeBuild = preset.cleanBeforeBuild
        buildIncrementStrategy = preset.buildIncrementStrategy
        autoIncrementBuild = buildIncrementStrategy == .writeToSource
        namingRule = preset.namingRule
        environmentTag = preset.environmentTag
        preferredXcodeDeveloperDir = preset.customXcodeDeveloperDir
        extraXcodebuildArgs = preset.extraXcodebuildArgs
        flutterFlavor = preset.flutterFlavor
        flutterDartDefineFile = preset.flutterDartDefineFile
        flutterObfuscate = preset.flutterObfuscate
        iconBadge = preset.iconBadge
        if let policy = preset.derivedDataPolicy { derivedDataPolicy = policy }
        runUnitTestsBeforeBuild = preset.runUnitTestsBeforeBuild
    }
}

/// 重试只修改本次请求，取消或完成后不会改变工程默认设置。
nonisolated enum BuildRetryOption: Sendable, Hashable {
    case clean, increment, scriptPermission, packages, isolated

    /// - Parameter request: 已通过门禁的本次构建副本。
    func apply(to request: inout BuildRequest) {
        switch self {
        case .clean: request.cleanBeforeBuild = true
        case .increment: request.buildIncrementStrategy = .injectOnly
        case .scriptPermission: request.injectDisableUserScriptSandboxing = true
        case .packages: request.useIsolatedSPMCache = true
        case .isolated:
            if request.derivedDataPolicy != .freshDelivery { request.derivedDataPolicy = .persistentIsolated }
        }
    }
}
