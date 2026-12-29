import Foundation

nonisolated struct BuildEngineCallbacks: Sendable {
    var onStageChange: @Sendable (BuildStage, String) -> Void
    var onProgress: @Sendable (Double) -> Void
    var onLog: @Sendable (BuildLogLevel, String) -> Void
    var onStageTimings: (@Sendable ([BuildStageTiming]) -> Void)? = nil
    var onPromoteLegacyDerivedData: (@Sendable () -> Void)? = nil
}

nonisolated enum BuildEngine {
    /// 仅解码导出校验需要的标识，兼容不同版本 Xcode 添加的其他元数据。
    private nonisolated struct ApplicationInfo: Decodable {
        let CFBundleIdentifier: String
    }

    /// 归档顶层标识必须取自应用属性，避免误读其他嵌套包。
    private nonisolated struct ArchiveInfo: Decodable {
        let ApplicationProperties: ApplicationInfo
    }

    /// 归档目录与实际应用必须同时属于当前工程，避免用另一份包沿用当前工程的分发配置。
    /// - Parameters:
    ///   - path: 源归档或复制后的工作目录。
    ///   - expected: 当前 Scheme 解析出的主应用标识。
    /// - Returns: 可展示的阻止原因，通过时返回空值。
    static func archiveIssue(at path: String, expected: String) -> String? {
        let root = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        func readInfo<Info: Decodable>(_ directory: URL, as type: Info.Type) -> Info? {
            let file = directory.appendingPathComponent("Info.plist").resolvingSymlinksInPath()
            guard file.path.hasPrefix(root.path + "/"),
                  let attrs = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  attrs.isRegularFile == true, let size = attrs.fileSize, size <= 4 * 1024 * 1024,
                  let data = try? Data(contentsOf: file) else { return nil }
            return try? PropertyListDecoder().decode(type, from: data)
        }
        guard !expected.isEmpty else { return "无法确认当前工程的 Bundle ID，请重新扫描工程" }
        guard let identifier = readInfo(root, as: ArchiveInfo.self)?.ApplicationProperties.CFBundleIdentifier, !identifier.isEmpty else {
            return "无法读取归档 Info.plist 中的 Bundle ID，请选择有效的应用归档"
        }
        guard identifier == expected else { return "归档的 Bundle ID（\(identifier)）与当前工程（\(expected)）不一致，请切换工程或选择其他归档" }
        let apps = root.appendingPathComponent("Products/Applications")
        guard let children = try? FileManager.default.contentsOfDirectory(at: apps, includingPropertiesForKeys: nil),
              case let bundles = children.filter({ $0.pathExtension == "app" }), bundles.count == 1,
              let app = bundles.first, readInfo(app, as: ApplicationInfo.self)?.CFBundleIdentifier == expected else {
            return "归档中的主应用缺失、存在多个主应用或 Bundle ID 与归档不一致"
        }
        return nil
    }

    /// 执行完整的 5 阶段 iOS 打包流水线（支持混编前置校验、自动/手动证书签名、沙盒归档、分阶段耗时与结构化诊断）
    @concurrent static func execute(
        request original: BuildRequest,
        cancellationBox: ProcessCancellationBox,
        callbacks rawCallbacks: BuildEngineCallbacks
    ) async -> BuildRecord {
        #if DEBUG
        RepositorySession.recordExecutionThread("buildExecute")
        #endif
        var evidence = original.parentEvidence
        var request = original
        let startedAt = Date()
        let buildID = UUID()
        var savedRetainedArchivePath: String?
        var packagingWarning: String?
        var effectiveBuildNumber = request.buildNumber
        var didTriggerCleanInRun = request.cleanBeforeBuild
        let effectiveDeveloperDir = request.customDeveloperDir.trimmingCharacters(in: .whitespacesAndNewlines)
        let isArchiveReexportRun = !(request.existingArchivePath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let collectedErrors = ErrorCollector()
        let logSnippetCollector = SnippetCollector()
        let stageTracker = StageTimingTracker()

        let callbacks = BuildEngineCallbacks(
            onStageChange: { stage, subtitle in
                if let snapshot = stageTracker.enter(stage) {
                    rawCallbacks.onStageTimings?(snapshot)
                }
                rawCallbacks.onStageChange(stage, subtitle)
            },
            onProgress: rawCallbacks.onProgress,
            onLog: rawCallbacks.onLog,
            onStageTimings: rawCallbacks.onStageTimings,
            onPromoteLegacyDerivedData: rawCallbacks.onPromoteLegacyDerivedData
        )

        let emit: @Sendable (BuildLogLevel, String) -> Void = { level, text in
            if level == .error {
                collectedErrors.append(text)
            }
            logSnippetCollector.append(text)
            callbacks.onLog(level, text)
        }

        var delivery = BuildDeliveryReport()
        if !request.postBuildScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { delivery.script = .skipped }
        if request.distributions.contains(where: { $0.isEnabled && $0.isConfigured }) { delivery.distribution = .skipped }
        if request.dsymUploadConfigs.contains(where: { $0.isEnabled && $0.isConfigured }) { delivery.symbols = .skipped }
        if request.bots.contains(where: { $0.isEnabled && $0.isConfigured })
            || request.emails.contains(where: { $0.isEnabled && $0.isConfigured }) { delivery.notifications = .skipped }
        var embedded = Set<String>()

        func finishRecord(
            status: BuildStatus,
            ipaPath: String? = nil,
            ipaSize: Int64? = nil,
            dsymZipPath: String? = nil,
            dsymSize: Int64? = nil,
            dsymUUIDs: [String] = [],
            errorSummary: String? = nil,
            distOutcomes: [DistributionOutcome] = [],
            botOutcomes: [BotNotificationOutcome] = [],
            emailOutcomes: [EmailNotificationOutcome] = [],
            dsymUploadOutcomes: [DSYMUploadOutcome] = [],
            timingTopTasks: [BuildTimingTaskEntry] = [],
            dartSymbolsPath: String? = nil,
            iconBadged: Bool = false,
            retainedArchivePath: String? = nil
        ) -> BuildRecord {
            let status: BuildStatus = cancellationBox.isCancelled ? .cancelled : status
            let lastStage = stageTracker.currentStage
            let finalTimings = stageTracker.finish(finalStatus: status)
            rawCallbacks.onStageTimings?(finalTimings)
            let fullSnapshot = logSnippetCollector.snapshot()
            let shouldAnalyze = status == .failed
                || distOutcomes.contains(where: { !$0.succeeded })
                || dsymUploadOutcomes.contains(where: { !$0.succeeded })
            let persistedSnippet = shouldAnalyze ? fullSnapshot : logSnippetCollector.tailSnapshot(maxLines: 60)
            let diagnostics = shouldAnalyze
                ? BuildDiagnosticService.analyze(
                    errorSummary: errorSummary,
                    logText: fullSnapshot,
                    failedStage: lastStage
                )
                : []

            var record = BuildRecord(
                id: buildID,
                projectID: request.projectID,
                projectName: request.appDisplayName,
                bundleIdentifier: request.bundleIdentifier,
                scheme: request.scheme,
                configuration: request.configuration,
                packagingType: request.packagingType,
                version: request.marketingVersion,
                buildNumber: effectiveBuildNumber,
                gitBranch: request.gitBranch,
                changelog: request.changelog,
                startedAt: startedAt,
                finishedAt: Date(),
                status: status,
                ipaPath: ipaPath,
                ipaSizeBytes: ipaSize,
                dsymZipPath: dsymZipPath,
                dsymSizeBytes: dsymSize,
                errorSummary: errorSummary,
                distributionOutcomes: distOutcomes,
                botOutcomes: botOutcomes,
                emailOutcomes: emailOutcomes,
                logSnippet: persistedSnippet,
                stageTimings: finalTimings,
                diagnostics: diagnostics,
                dsymUUIDs: dsymUUIDs,
                dsymUploadOutcomes: dsymUploadOutcomes,
                buildTimingTopTasks: timingTopTasks,
                dartSymbolsPath: dartSymbolsPath,
                environmentTag: request.environmentTag,
                iconBadged: iconBadged,
                retainedArchivePath: retainedArchivePath ?? savedRetainedArchivePath,
                usedCleanBuild: didTriggerCleanInRun,
                developerDirUsed: effectiveDeveloperDir,
                isArchiveReexport: isArchiveReexportRun
            )
            delivery.finish(status: status, stage: lastStage)
            record.deliveryReport = delivery
            if var source = evidence {
                source.checkProducts(ipa: record.ipaPath, symbols: record.dsymZipPath,
                                     archive: isArchiveReexportRun ? nil : record.retainedArchivePath)
                record.evidence = source
                record.gitBranch = source.branch ?? ""
            }
            record.embeddedIdentifiers = delivery.archive == .succeeded ? embedded : nil
            record.didWriteBuild = request.reusesWrittenBuild || (request.buildIncrementStrategy == .writeToSource && effectiveBuildNumber != request.buildNumber)
            return record
        }

        let repository = try? await RepositorySession.open(request.projectRootPath)
        let lease: RepositoryLease
        do { lease = try RepositoryLease(directory: repository?.common ?? request.projectRootPath, operation: "\(request.projectName) · \(isArchiveReexportRun ? "本地重导" : "本地构建")") }
        catch { return finishRecord(status: .failed, errorSummary: error.localizedDescription) }
        defer { withExtendedLifetime(lease) {} }
        let isEffectiveManualSigning = request.signingMode == .manual
            || (request.signingMode == .projectDefault && request.projectDefaultSignStyle.lowercased() == "manual")
        if isEffectiveManualSigning && (request.approvedInputs != nil || request.parentRecordID != nil) {
            do { try await ProjectScanner.verifyManualSigning(request) }
            catch { return finishRecord(status: .failed, errorSummary: error.localizedDescription) }
        }
        if let expected = request.approvedToolchain, (try? await DeliveryToolchain.capture(request.customDeveloperDir)) != expected {
            return finishRecord(status: .failed, errorSummary: "工具链或 SDK 已变化，请重新预检")
        }
        if let expected = request.approvedInputs, (try? await RepositorySession.buildInputs(request.projectRootPath)) != expected {
            return finishRecord(status: .failed, errorSummary: "批准后工程输入已变化，请重新核对")
        }
        if let archive = request.existingArchivePath {
            if evidence == nil {
                // 旧归档没有提交证据，仅绑定本次人工选定的文件，禁止从当前工作树推断历史。
                evidence = ArchiveEvidence(head: nil, branch: nil, inputs: nil)
                evidence?.archiveDigest = try? RepositorySession.digest(archive, excludeGit: false)
            }
            do {
                guard let parent = evidence else { throw RepositoryIssue("原归档证据缺失") }
                evidence = try parent.reexport(path: archive, recordID: request.parentRecordID)
            } catch { return finishRecord(status: .failed, errorSummary: error.localizedDescription) }
        }

        if let path = request.existingArchivePath,
           let issue = archiveIssue(at: path, expected: request.bundleIdentifier) {
            return finishRecord(status: .failed, errorSummary: issue)
        }

        if let path = request.existingArchivePath {
            guard let app = findAppBundle(inArchive: path),
                  let identity = try? BuildArtifactValidator.identity(in: app),
                  identity.identifier == request.bundleIdentifier, !identity.build.isEmpty, !identity.version.isEmpty else {
                return finishRecord(status: .failed, errorSummary: "归档缺少可验证的版本与 Build，已停止重导")
            }
            request.marketingVersion = identity.version
            effectiveBuildNumber = identity.build
            request.gitBranch = ""
            request.buildIncrementStrategy = .none
            request.extraXcodebuildArgs = ""
            request.preBuildScript = ""
            request.runUnitTestsBeforeBuild = false
            didTriggerCleanInRun = false
        }
        if !effectiveDeveloperDir.isEmpty,
           !FileManager.default.isExecutableFile(atPath: URL(fileURLWithPath: effectiveDeveloperDir).appendingPathComponent("usr/bin/xcodebuild").path) {
            return finishRecord(status: .failed, errorSummary: "指定的 Xcode 工具链不可用，请重新选择")
        }

        let fresh = !isArchiveReexportRun && request.derivedDataPolicy == .freshDelivery
        if fresh {
            guard request.approvedToolchain != nil, request.approvedInputs != nil, request.techStack == .nativeIOS,
                  request.extraXcodebuildArgs.isEmpty, request.preBuildScript.isEmpty, request.postBuildScript.isEmpty,
                  !request.injectDisableUserScriptSandboxing, request.buildIncrementStrategy != .writeToSource else {
                return finishRecord(status: .failed, errorSummary: "交付核验需要已预检的原生工程、启用脚本沙盒、关闭额外参数与前后脚本。请改用编译期注入版本号")
            }
        }

        // MARK: - Stage 1: 环境与依赖检查
        callbacks.onStageChange(.prepare, "正在检查工程环境与依赖完整性...")
        callbacks.onProgress(0.05)
        emit(.info, "🚀 开始打包：\(request.appDisplayName) [\(request.packagingType.title) / \(request.configuration)] · 技术栈：\(request.techStack.title)")
        emit(.info, "📂 工程路径：\(request.iosProjectDirectory)")

        if cancellationBox.isCancelled {
            return finishRecord(status: .cancelled, errorSummary: "用户已取消任务")
        }

        let fm = FileManager.default
        var buildEnv: [String: String] = [:]
        let devDir = request.customDeveloperDir.trimmingCharacters(in: .whitespacesAndNewlines)
        if !devDir.isEmpty {
            buildEnv["DEVELOPER_DIR"] = devDir
            emit(.info, "🛠️ 已绑定指定 Xcode 版本：\(devDir)")
        }
        // React Native 混编环境自愈：显式注入 NODE_BINARY，杜绝 Finder/DMG 启动下 Xcode 脚本找不到 node
        if !isArchiveReexportRun && request.techStack == .reactNative {
            let nodeRes = await ShellRunner.runShell("command -v node")
            let nodePath = nodeRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !nodePath.isEmpty {
                buildEnv["NODE_BINARY"] = nodePath
                emit(.info, "⚛️ React Native 已自动注入 NODE_BINARY=\(nodePath)")
            }
        }

        // 混编前置校验：Flutter（纯参数数组直接调用可执行文件，严禁经过 /bin/zsh -c 拼接字符串）
        var archivedDartSymbolsPath: String? = nil
        if !isArchiveReexportRun && request.techStack == .flutter {
            guard let flutterBinary = resolveExecutable(named: "flutter", extraEnv: buildEnv) else {
                emit(.error, "❌ 未在 PATH 中找到可执行的 flutter 工具")
                return finishRecord(status: .failed, errorSummary: "未找到 flutter 可执行文件")
            }
            let genXcconfig = URL(fileURLWithPath: request.iosProjectDirectory).appendingPathComponent("Flutter/Generated.xcconfig").path
            if !fm.fileExists(atPath: genXcconfig) {
                callbacks.onStageChange(.prepare, "正在执行 flutter pub get 初始化混编配置...")
                emit(.warning, "⚠️ 未检测到 ios/Flutter/Generated.xcconfig，自动执行 flutter pub get...")
                let res = await ShellRunner.stream(
                    executable: flutterBinary,
                    arguments: ["pub", "get"],
                    workingDirectory: request.projectRootPath,
                    extraEnv: buildEnv,
                    cancellationBox: cancellationBox
                ) { line, isErr in
                    emit(isErr ? .warning : .info, "[flutter] \(line)")
                }
                if !res.succeeded {
                    emit(.error, "❌ flutter pub get 失败，无法继续编译")
                    return finishRecord(status: .failed, errorSummary: "Flutter 依赖初始化失败")
                }
            }

            let flavor = request.flutterFlavor.trimmingCharacters(in: .whitespacesAndNewlines)
            let defineFile = request.flutterDartDefineFile.trimmingCharacters(in: .whitespacesAndNewlines)
            if !flavor.isEmpty || !defineFile.isEmpty || request.flutterObfuscate {
                let symDir: String?
                if request.flutterObfuscate {
                    let path = URL(fileURLWithPath: request.managedVaultDirectory)
                        .appendingPathComponent("dart-symbols-\(Int(Date().timeIntervalSince1970))").path
                    try? fm.createDirectory(atPath: path, withIntermediateDirectories: true)
                    symDir = path
                    archivedDartSymbolsPath = path
                } else {
                    symDir = nil
                }
                let flutterArgs: [String]
                do {
                    flutterArgs = try Self.buildFlutterPrebuildArguments(
                        configuration: request.configuration,
                        flavor: flavor,
                        dartDefineFile: defineFile,
                        obfuscate: request.flutterObfuscate,
                        symbolsDir: symDir,
                        projectRoot: request.projectRootPath
                    )
                } catch {
                    emit(.error, "❌ Flutter 混编参数校验失败：\(error.localizedDescription)")
                    return finishRecord(status: .failed, errorSummary: error.localizedDescription)
                }
                callbacks.onStageChange(.prepare, "正在同步 Flutter 混编参数与混淆符号...")
                emit(.command, "$ flutter \(flutterArgs.joined(separator: " "))")
                let flRes = await ShellRunner.stream(
                    executable: flutterBinary,
                    arguments: flutterArgs,
                    workingDirectory: request.projectRootPath,
                    extraEnv: buildEnv,
                    cancellationBox: cancellationBox
                ) { line, isErr in
                    emit(isErr ? .warning : .info, "[flutter] \(line)")
                }
                if !flRes.succeeded {
                    emit(.error, "❌ Flutter 配置预处理失败 (exit=\(flRes.exitCode))")
                    return finishRecord(status: .failed, errorSummary: "Flutter 混编参数预处理失败")
                }
            }
        }

        // CocoaPods 完整性校验与自动修复（位于 iosProjectDirectory 下）
        var didRepairPods = false
        let podfilePath = URL(fileURLWithPath: request.iosProjectDirectory).appendingPathComponent("Podfile").path
        if !isArchiveReexportRun && fm.fileExists(atPath: podfilePath) {
            let podsPbx = URL(fileURLWithPath: request.iosProjectDirectory).appendingPathComponent("Pods/Pods.xcodeproj/project.pbxproj").path
            let podLock = URL(fileURLWithPath: request.iosProjectDirectory).appendingPathComponent("Podfile.lock").path
            let manifestLock = URL(fileURLWithPath: request.iosProjectDirectory).appendingPathComponent("Pods/Manifest.lock").path

            let lockMismatch: Bool = {
                guard let a = try? String(contentsOfFile: podLock, encoding: .utf8),
                      let b = try? String(contentsOfFile: manifestLock, encoding: .utf8) else {
                    return true
                }
                return a != b
            }()

            if !fm.fileExists(atPath: podsPbx) || lockMismatch {
                if fresh { return finishRecord(status: .failed, errorSummary: "请先核对并准备锁定的 Pods 依赖，再重新预检") }
                callbacks.onStageChange(.prepare, "检测到 CocoaPods 不完整，正在执行 pod install...")
                emit(.warning, "⚠️ 检测到 CocoaPods 依赖不完整或锁文件不一致，正在自动执行 pod install...")
                let podCmd = "if command -v pod >/dev/null 2>&1; then env -u BUNDLE_GEMFILE -u RUBYOPT pod install; elif [ -f Gemfile ] || [ -f ../Gemfile ]; then bundle exec pod install; else pod install; fi"
                let podRes = await ShellRunner.stream(
                    executable: "/bin/zsh",
                    arguments: ["-c", podCmd],
                    workingDirectory: request.iosProjectDirectory,
                    cancellationBox: cancellationBox
                ) { line, isErr in
                    emit(isErr ? .warning : .info, "[pod] \(line)")
                }
                if cancellationBox.isCancelled {
                    return finishRecord(status: .cancelled, errorSummary: "在 pod install 阶段被取消")
                }
                if podRes.succeeded {
                    didRepairPods = true
                    didTriggerCleanInRun = true
                    emit(.success, "✅ CocoaPods 依赖修复完成")
                } else {
                    emit(.error, "❌ pod install 执行失败 (exit=\(podRes.exitCode))")
                    return finishRecord(status: .failed, errorSummary: "CocoaPods 依赖修复失败")
                }
            } else {
                emit(.success, "✅ CocoaPods 依赖完整性校验通过")
            }
        }

        callbacks.onProgress(0.14)

        // 可选：Build 号自增策略（支持零污染 Git 的编译期注入模式，彻底消除改写源码触发脏工作区的矛盾）
        var injectedBuildNumber: String? = nil
        let nextStr: String
        let additionalArguments: [String]
        do {
            nextStr = try request.buildIncrementStrategy.plannedBuild(effectiveBuildNumber)
            additionalArguments = try BuildArguments.parse(request.extraXcodebuildArgs)
        } catch {
            return finishRecord(status: .failed, errorSummary: error.localizedDescription)
        }
        guard !cancellationBox.isCancelled else { return finishRecord(status: .cancelled) }
        var expectedInputs = request.approvedInputs
        if let expectedInputs, (try? await RepositorySession.buildInputs(request.projectRootPath)) != expectedInputs {
            return finishRecord(status: .failed, errorSummary: "准备阶段输入有变动，请复核依赖及源码")
        }
        switch request.buildIncrementStrategy {
        case .injectOnly:
            effectiveBuildNumber = nextStr
            injectedBuildNumber = nextStr
            emit(.success, "本次编译注入 Build \(nextStr)，未修改源码")
        case .writeToSource:
            let outcome = await ProjectScanner.updateVersionAndBuildDetailed(
                projectRoot: request.projectRootPath,
                xcodeprojPath: request.xcodeprojPath,
                infoPlistPath: request.infoPlistPath,
                newVersion: nil,
                newBuild: nextStr, approvedInputs: expectedInputs
            )
            if outcome.succeeded {
                effectiveBuildNumber = nextStr
                if expectedInputs != nil {
                    guard let updated = outcome.resultingInputs else {
                        return finishRecord(status: .failed, errorSummary: "版本写入后无法确认工程状态，请复验")
                    }
                    expectedInputs = updated
                }
                emit(.success, "🔢 Build 号已自动自增并写回源码：\(effectiveBuildNumber)（\(outcome.storageSource)）")
            } else {
                return finishRecord(status: .failed, errorSummary: "Build 写回失败：\(outcome.message)")
            }
        case .none:
            break
        }

        // 准备软件专属沙盒 IPA 存储目录
        do {
            try fm.createDirectory(atPath: request.managedVaultDirectory, withIntermediateDirectories: true)
        } catch {
            emit(.error, "❌ 无法创建软件产物目录：\(error.localizedDescription)")
            return finishRecord(status: .failed, errorSummary: "创建软件存储目录失败")
        }

        let workTempDir = fm.temporaryDirectory.appendingPathComponent("IPABuilder-\(UUID().uuidString)")
        try? fm.createDirectory(at: workTempDir, withIntermediateDirectories: true)
        defer { DeliveryWorkspace.removeReadOnlyTree(at: workTempDir) }

        let archivePath = workTempDir.appendingPathComponent("Application.xcarchive").path

        // 可选：打包前自定义 Shell 钩子脚本
        let hookBaseEnv: [String: String] = [
            "IPA_BUILDER_PROJECT_ROOT": request.projectRootPath,
            "IPA_BUILDER_IOS_DIR": request.iosProjectDirectory,
            "IPA_BUILDER_APP_NAME": request.appDisplayName,
            "IPA_BUILDER_BUNDLE_ID": request.bundleIdentifier,
            "IPA_BUILDER_SCHEME": request.scheme,
            "IPA_BUILDER_CONFIGURATION": request.configuration,
            "IPA_BUILDER_PACKAGING_TYPE": request.packagingType.rawValue,
            "IPA_BUILDER_VERSION": request.marketingVersion,
            "IPA_BUILDER_BUILD_NUMBER": effectiveBuildNumber,
            "IPA_BUILDER_GIT_BRANCH": request.gitBranch
        ]
        let trimmedPreScript = request.preBuildScript.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPreScript.isEmpty {
            callbacks.onStageChange(.prepare, "正在执行打包前自定义脚本...")
            emit(.command, "执行打包前脚本")
            let hookRes = await ShellRunner.stream(
                executable: "/bin/zsh",
                arguments: ["-c", trimmedPreScript],
                workingDirectory: request.projectRootPath,
                extraEnv: hookBaseEnv,
                cancellationBox: cancellationBox
            ) { line, isErr in
                emit(isErr ? .warning : .info, "[pre-hook] \(line)")
            }
            if cancellationBox.isCancelled {
                return finishRecord(status: .cancelled, errorSummary: "在打包前脚本阶段被取消")
            }
            if !hookRes.succeeded {
                emit(.error, "❌ 打包前脚本执行失败 (exit=\(hookRes.exitCode))")
                return finishRecord(status: .failed, errorSummary: "打包前自定义脚本执行失败 (exit=\(hookRes.exitCode))")
            }
            emit(.success, "✅ 打包前自定义脚本执行完成")
        }

        // 准备持久化隔离 DerivedData 与独立 SourcePackages 租约锁（绝不触碰或清理 Xcode 共享 DerivedData）
        let containerForCache = request.workspacePath ?? request.xcodeprojPath ?? request.iosProjectDirectory
        let toolchainTag = request.customDeveloperDir.isEmpty ? "default-xcode" : request.customDeveloperDir
        let persistentDDURL = BuildCacheManager.derivedDataPartitionURL(
            projectID: request.projectID,
            containerPath: containerForCache,
            toolchainIdentifier: toolchainTag,
            platform: "iphoneos",
            cacheRoot: request.cacheRootOverride
        )
        let persistentSPMURL = BuildCacheManager.sourcePackagesDirectoryURL(
            projectID: request.projectID,
            cacheRoot: request.cacheRootOverride
        )

        var activeDDLease: BuildCacheLease? = nil
        var activeSPMLease: BuildCacheLease? = nil
        var activeDerivedDataPath: String? = nil
        var activeSPMCachePath: String? = nil
        defer {
            activeDDLease?.release()
            activeSPMLease?.release()
        }

        if !isArchiveReexportRun && !fresh && request.derivedDataPolicy == .persistentIsolated {
            if let lease = BuildCacheManager.acquireDerivedDataLease(at: persistentDDURL) {
                activeDDLease = lease
                activeDerivedDataPath = persistentDDURL.path
                emit(.info, "🗂️ 已启用持久化隔离构建缓存分区（与 Xcode IDE 零锁冲突）")
            } else {
                // 另一构建进程正在使用该分区：严禁自动删缓存，改用一次性临时目录兜底
                let fallbackDD = workTempDir.appendingPathComponent("LeaseBusyDerivedData").path
                activeDerivedDataPath = fallbackDD
                emit(.warning, "⚠️ 持久化隔离构建缓存分区正被其他构建进程占用，本次自动改用临时隔离目录（不会删除现有缓存）")
            }
        }

        if !isArchiveReexportRun && !fresh && (request.derivedDataPolicy == .persistentIsolated || request.useIsolatedSPMCache) {
            if let spmLease = BuildCacheManager.acquireSourcePackagesLease(at: persistentSPMURL) {
                activeSPMLease = spmLease
                activeSPMCachePath = persistentSPMURL.path
                emit(.info, "📦 已启用独立持久化 SwiftPM 包缓存（Clean 不清除已拉取依赖）")
            } else {
                let fallbackSPM = workTempDir.appendingPathComponent("IsolatedSPM").path
                activeSPMCachePath = fallbackSPM
                emit(.warning, "⚠️ 持久化 SwiftPM 缓存正被其他进程占用，本次临时使用独立目录")
            }
        }

        // 可选：打包前单元测试编译校验（build-for-testing，仅编译测试目标不执行断言）
        if request.runUnitTestsBeforeBuild {
            callbacks.onStageChange(.prepare, "正在运行打包前单元测试编译校验（build-for-testing）...")
            var testArgs: [String] = []
            var testDirectory = request.iosProjectDirectory
            let testInputs: DeliveryWorkspace?
            do {
                testInputs = fresh ? try DeliveryWorkspace(root: URL(fileURLWithPath: request.projectRootPath),
                                                          directory: workTempDir.appendingPathComponent("TestOnly")) : nil
                if let testInputs {
                    testArgs += testInputs.arguments
                    testDirectory = try testInputs.mapped(request.iosProjectDirectory)
                }
                if let ws = request.workspacePath, !ws.isEmpty {
                    testArgs += ["-workspace", try testInputs?.mapped(ws) ?? ws]
                } else if let proj = request.xcodeprojPath, !proj.isEmpty {
                    testArgs += ["-project", try testInputs?.mapped(proj) ?? proj]
                }
            } catch { return finishRecord(status: .failed, errorSummary: error.localizedDescription) }
            testArgs += ["-scheme", request.scheme, "-destination", "generic/platform=iOS Simulator"]
            if let ddPath = activeDerivedDataPath {
                testArgs += ["-derivedDataPath", ddPath]
            }
            if let spmPath = activeSPMCachePath {
                testArgs += ["-clonedSourcePackagesDirPath", spmPath]
            }
            testArgs.append("build-for-testing")
            emit(.command, "$ xcodebuild \(testArgs.joined(separator: " "))")
            var testRes = await ShellRunner.stream(
                executable: "/usr/bin/xcodebuild",
                arguments: testArgs,
                workingDirectory: testDirectory,
                extraEnv: buildEnv,
                cancellationBox: cancellationBox
            ) { line, isErr in
                emit(classifyXcodebuildLine(line, isStdErr: isErr), "[test] \(line)")
            }

            if let testInputs, (try? testInputs.changed()) != false {
                return finishRecord(status: .failed, errorSummary: "测试编译期间输入已变化，请检查生成脚本后重新预检")
            }
            // 老工程或非隔离态若在 build-for-testing 先撞 Xcode DerivedData 锁，一次性临时隔离重试，避免未到 archive 即失败
            if !cancellationBox.isCancelled && !testRes.succeeded
                && !testArgs.contains("-derivedDataPath")
                && BuildCacheManager.isConfirmedDerivedDataLockConflict(output: testRes.combinedOutput) {
                let tempTestDD = workTempDir.appendingPathComponent("IsolatedTestDerivedData").path
                var retryTestArgs = testArgs
                if let actionIdx = retryTestArgs.lastIndex(of: "build-for-testing") {
                    retryTestArgs.insert(contentsOf: ["-derivedDataPath", tempTestDD], at: actionIdx)
                } else {
                    retryTestArgs += ["-derivedDataPath", tempTestDD]
                }
                emit(.warning, "⚠️ 单元测试编译校验检测到 Xcode DerivedData 占锁，正在以临时隔离目录重试一次...")
                emit(.command, "$ xcodebuild \(retryTestArgs.joined(separator: " "))")
                testRes = await ShellRunner.stream(
                    executable: "/usr/bin/xcodebuild",
                    arguments: retryTestArgs,
                    workingDirectory: request.iosProjectDirectory,
                    extraEnv: buildEnv,
                    cancellationBox: cancellationBox
                ) { line, isErr in
                    emit(classifyXcodebuildLine(line, isStdErr: isErr), "[test] \(line)")
                }
            }

            if cancellationBox.isCancelled {
                return finishRecord(status: .cancelled, errorSummary: "在单元测试编译校验阶段被取消")
            }
            if !testRes.succeeded {
                emit(.error, "❌ 打包前单元测试编译校验未通过，已按质量门禁阻断发版")
                return finishRecord(status: .failed, errorSummary: "打包前单元测试编译校验未通过")
            }
            emit(.success, "✅ 单元测试编译校验通过（仅编译测试目标，不执行断言）")
        }

        // MARK: - Stage 2: 编译归档 (xcodebuild archive) 或复用已有 .xcarchive 免编译极速再导出
        let enabledDSYMUploads = request.dsymUploadConfigs.filter { $0.isEnabled && $0.isConfigured }
        var timingTopTasks: [BuildTimingTaskEntry] = []
        let reusedExistingArchive: Bool

        if let existing = request.existingArchivePath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !existing.isEmpty {
            reusedExistingArchive = true
            callbacks.onStageChange(.archive, "复用已有 .xcarchive（免编译极速再导出）...")
            callbacks.onProgress(0.58)
            emit(.info, "⚡ 复用已有归档：\(URL(fileURLWithPath: existing).lastPathComponent)，跳过源码编译直达封装与分发")
            let cpRes = await ShellRunner.run(
                executable: "/bin/cp",
                arguments: ["-a", existing, archivePath], cancellationBox: cancellationBox
            )
            guard cpRes.succeeded, fm.fileExists(atPath: archivePath) else {
                emit(.error, "❌ 复制复用 .xcarchive 失败：\(cpRes.stderr)")
                return finishRecord(status: .failed, errorSummary: "复用 .xcarchive 失败")
            }
            guard let expected = evidence?.archiveDigest,
                  (try? RepositorySession.digest(archivePath, excludeGit: false)) == expected else {
                return finishRecord(status: .failed, errorSummary: "归档复制后摘要不符")
            }
            let appsDir = URL(fileURLWithPath: archivePath).appendingPathComponent("Products/Applications")
            let appItems = (try? fm.contentsOfDirectory(atPath: appsDir.path))?.filter { $0.hasSuffix(".app") } ?? []
            guard !appItems.isEmpty else {
                emit(.error, "❌ 指定的 .xcarchive 中未找到 Products/Applications/*.app，归档已损坏或不是有效的 iOS 应用归档")
                return finishRecord(status: .failed, errorSummary: "无效的 .xcarchive 归档")
            }
            callbacks.onProgress(0.66)
            if let issue = archiveIssue(at: archivePath, expected: request.bundleIdentifier) {
                return finishRecord(status: .failed, errorSummary: issue)
            }
            emit(.success, "✅ 已加载复用的 .xcarchive 归档")
        } else {
            reusedExistingArchive = false
            callbacks.onStageChange(.archive, "正在执行 xcodebuild archive 编译源码...")
            callbacks.onProgress(0.20)

            let isolated: DeliveryWorkspace?
            var archiveDirectory = request.iosProjectDirectory
            var archiveArgs: [String] = []
            do {
                isolated = fresh ? try DeliveryWorkspace(root: URL(fileURLWithPath: request.projectRootPath),
                                                        directory: workTempDir.appendingPathComponent("Delivery")) : nil
                if let isolated, let tool = request.approvedToolchain {
                    archiveDirectory = try isolated.mapped(request.iosProjectDirectory)
                    archiveArgs += isolated.arguments
                    buildEnv["DEVELOPER_DIR"] = tool.developer
                    archiveArgs += ["-sdk", tool.sdk]
                    emit(.info, "交付核验已使用本轮副本、独立生成目录与全新缓存。仍需核对脚本与资源读取范围")
                } else {
                    emit(.warning, "日常增量可能复用过期脚本结果，不可作为自动交付依据")
                }
                if let ws = request.workspacePath, !ws.isEmpty {
                    archiveArgs += ["-workspace", try isolated?.mapped(ws) ?? ws]
                } else if let proj = request.xcodeprojPath, !proj.isEmpty {
                    archiveArgs += ["-project", try isolated?.mapped(proj) ?? proj]
                } else {
                    emit(.error, "❌ 缺少 .xcworkspace 或 .xcodeproj 路径")
                    return finishRecord(status: .failed, errorSummary: "缺少有效工程容器")
                }
            } catch {
                return finishRecord(status: .failed, errorSummary: error.localizedDescription)
            }
            archiveArgs += [
                "-scheme", request.scheme,
                "-configuration", request.configuration,
                "-destination", "generic/platform=iOS",
                "-archivePath", archivePath,
                "-showBuildTimingSummary"
            ]
            if let injectedBuild = injectedBuildNumber {
                archiveArgs.append("CURRENT_PROJECT_VERSION=\(injectedBuild)")
            }
            if request.injectDisableUserScriptSandboxing {
                archiveArgs.append("ENABLE_USER_SCRIPT_SANDBOXING=NO")
                emit(.info, "🛡️ 已临时注入 ENABLE_USER_SCRIPT_SANDBOXING=NO（零源码修改，绕过脚本沙盒拦截）")
            }
            if let ddPath = activeDerivedDataPath, !archiveArgs.contains("-derivedDataPath") {
                archiveArgs += ["-derivedDataPath", ddPath]
            }
            var usedOfflinePackageResolution = false
            if let spmPath = activeSPMCachePath, !archiveArgs.contains("-clonedSourcePackagesDirPath") {
                archiveArgs += ["-clonedSourcePackagesDirPath", spmPath]
                if activeSPMLease != nil,
                   BuildCacheManager.canUseOfflinePackageResolution(
                       iosDirectory: request.iosProjectDirectory,
                       xcodeprojPath: request.xcodeprojPath,
                       workspacePath: request.workspacePath,
                       sourcePackagesDir: persistentSPMURL
                   ) {
                    archiveArgs.append("-disableAutomaticPackageResolution")
                    usedOfflinePackageResolution = true
                    emit(.info, "⚡ SwiftPM 锁文件与本地检出完备，已启用免重复联网解析加速")
                }
            }

            // 签名模式参数注入：支持无 Apple 账号登录的手动证书与描述文件签名（并安全兼容含 App Extensions 的多 Target 工程）
            let isManualSigning = request.signingMode == .manual
            if isManualSigning {
                if !request.hasExtensionTargets {
                    archiveArgs.append("CODE_SIGN_STYLE=Manual")
                    if !request.manualSigningIdentityName.isEmpty {
                        archiveArgs.append("CODE_SIGN_IDENTITY=\(request.manualSigningIdentityName)")
                    }
                    if let profile = request.manualProfile {
                        archiveArgs.append("PROVISIONING_PROFILE_SPECIFIER=\(profile.name)")
                        if !profile.teamID.isEmpty {
                            archiveArgs.append("DEVELOPMENT_TEAM=\(profile.teamID)")
                        }
                        emit(.info, "🔐 使用手动签名：证书「\(request.manualSigningIdentityName)」+ 描述文件「\(profile.name)」")
                    }
                } else {
                    if !request.manualSigningIdentityName.isEmpty {
                        archiveArgs.append("CODE_SIGN_IDENTITY=\(request.manualSigningIdentityName)")
                    }
                    if let profile = request.manualProfile, !profile.teamID.isEmpty {
                        archiveArgs.append("DEVELOPMENT_TEAM=\(profile.teamID)")
                    }
                    emit(.info, "🔐 多 Target 工程手动签名：Archive 保留各 Target 自身配置，Export 阶段按 Bundle ID 精准映射主 App 与 \(request.extensionManualProfiles.count) 个扩展描述文件")
                }
            } else {
                if request.signingMode == .automatic {
                    archiveArgs.append("CODE_SIGN_STYLE=Automatic")
                }
                if request.allowProvisioningUpdates {
                    archiveArgs.append("-allowProvisioningUpdates")
                }
            }

            archiveArgs += additionalArguments

            // 若勾选了 dSYM 自动上传，确保 Debug/自定义 Configuration 也强制生成 .dSYM 符号表
            if (request.forceDwarfWithDSYM || !enabledDSYMUploads.isEmpty),
               !archiveArgs.contains(where: { $0.hasPrefix("DEBUG_INFORMATION_FORMAT=") }) {
                archiveArgs.append("DEBUG_INFORMATION_FORMAT=dwarf-with-dsym")
                emit(.info, "🧩 已启用 dSYM 自动上传：本次编译自动注入 DEBUG_INFORMATION_FORMAT=dwarf-with-dsym")
            }

            if request.cleanBeforeBuild || didRepairPods {
                archiveArgs.append("clean")
            }
            archiveArgs.append("archive")

            let progressTracker = ArchiveProgressTracker(onUpdate: { progress, subtitle in
                callbacks.onProgress(progress)
                if let subtitle {
                    callbacks.onStageChange(.archive, subtitle)
                }
            })

            emit(.command, "$ xcodebuild \(archiveArgs.joined(separator: " "))")
            if let expectedInputs, (try? await RepositorySession.buildInputs(request.projectRootPath)) != expectedInputs {
                return finishRecord(status: .failed, errorSummary: "脚本执行或归档前发生未批准的输入变更，已保留现场")
            }
            if let approved = request.approvedToolchain, (try? await DeliveryToolchain.capture(request.customDeveloperDir)) != approved {
                return finishRecord(status: .failed, errorSummary: "归档前工具链已变化，请重新核对")
            }
            let monitor = ArchiveInputMonitor(root: repository?.root ?? request.projectRootPath)
            evidence = await ArchiveEvidence.capture(request.projectRootPath)
            evidence?.frozenInputs = isolated?.frozenDigest
            evidence?.hasGenerators = isolated?.hasGenerators
            evidence?.toolchain = request.approvedToolchain
            evidence?.approvedInputs = request.approvedInputs
            evidence?.effectiveInputs = expectedInputs
            evidence?.buildSettingsDigest = try? DeliveryState.fingerprint([request.scheme, request.configuration, request.bundleIdentifier,
                request.extraXcodebuildArgs, request.preBuildScript, request.postBuildScript, request.developmentTeam,
                request.manualProfile?.uuid ?? "", effectiveBuildNumber, request.buildIncrementStrategy.rawValue])
            var archiveRes = await ShellRunner.stream(
                executable: "/usr/bin/xcodebuild",
                arguments: archiveArgs,
                workingDirectory: archiveDirectory,
                extraEnv: buildEnv,
                cancellationBox: cancellationBox
            ) { line, isErr in
                progressTracker.observe(line: line)
                emit(classifyXcodebuildLine(line, isStdErr: isErr), line)
            }

            // 受控自愈容错：
            // 1) 若启用了 -disableAutomaticPackageResolution 但包依赖发生变动失败，自动撤掉该参数补跑一次（绝不修改源码锁文件）；
            if !cancellationBox.isCancelled && !archiveRes.succeeded && usedOfflinePackageResolution {
                let lowerOut = archiveRes.combinedOutput.lowercased()
                if lowerOut.contains("package") || lowerOut.contains("resolved") || lowerOut.contains("checkout") {
                    let onlineArgs = archiveArgs.filter { $0 != "-disableAutomaticPackageResolution" }
                    archiveArgs = onlineArgs
                    emit(.warning, "⚠️ 本地 SwiftPM 离线校验未命中，正在允许自动依赖解析重试一次...")
                    emit(.command, "$ xcodebuild \(onlineArgs.joined(separator: " "))")
                    archiveRes = await ShellRunner.stream(
                        executable: "/usr/bin/xcodebuild",
                        arguments: onlineArgs,
                        workingDirectory: request.iosProjectDirectory,
                        extraEnv: buildEnv,
                        cancellationBox: cancellationBox
                    ) { line, isErr in
                        progressTracker.observe(line: line)
                        emit(classifyXcodebuildLine(line, isStdErr: isErr), line)
                    }
                }
            }

            // 2) 严格 DerivedData 锁冲突重试（仅重跑 archive 最多 1 次，绝不重跑 Pre-Build Hook / Build 自增 / Pods / 分发）：
            //    - `.legacyUnset`：用持久化隔离分区重试，成功后通知升级记忆为 `.persistentIsolated`；
            //    - `.explicitlyDisabled`：仅用一次性临时隔离目录兜底，绝不改写用户显式关闭策略；
            //    - `.persistentIsolated`：已处于隔离模式则绝不自动删缓存。
            if !cancellationBox.isCancelled && !archiveRes.succeeded
                && !archiveArgs.contains("-derivedDataPath")
                && BuildCacheManager.isConfirmedDerivedDataLockConflict(output: archiveRes.combinedOutput) {
                let shouldPromoteLegacy: Bool
                let retryDDPath: String
                if request.derivedDataPolicy == .legacyUnset,
                   let promotedLease = BuildCacheManager.acquireDerivedDataLease(at: persistentDDURL) {
                    activeDDLease = promotedLease
                    retryDDPath = persistentDDURL.path
                    shouldPromoteLegacy = true
                } else {
                    retryDDPath = workTempDir.appendingPathComponent("IsolatedDerivedData").path
                    shouldPromoteLegacy = false
                }
                var retryArgs = archiveArgs
                let insertIdx = retryArgs.firstIndex(where: { $0 == "clean" || $0 == "archive" }) ?? retryArgs.endIndex
                retryArgs.insert(contentsOf: ["-derivedDataPath", retryDDPath], at: insertIdx)
                if activeSPMLease == nil,
                   request.derivedDataPolicy == .legacyUnset,
                   let spmLease = BuildCacheManager.acquireSourcePackagesLease(at: persistentSPMURL),
                   !retryArgs.contains("-clonedSourcePackagesDirPath") {
                    activeSPMLease = spmLease
                    let spmInsertIdx = retryArgs.firstIndex(where: { $0 == "clean" || $0 == "archive" }) ?? retryArgs.endIndex
                    retryArgs.insert(contentsOf: ["-clonedSourcePackagesDirPath", persistentSPMURL.path], at: spmInsertIdx)
                }
                callbacks.onStageChange(.archive, "检测到 Xcode DerivedData 占锁，已自动切换隔离目录重试编译...")
                emit(.warning, "⚠️ 检测到 Xcode IDE 正在占用共享 DerivedData，自动切换至隔离目录重试 archive（不重跑前置脚本与版本号自增）...")
                emit(.command, "$ xcodebuild \(retryArgs.joined(separator: " "))")
                archiveRes = await ShellRunner.stream(
                    executable: "/usr/bin/xcodebuild",
                    arguments: retryArgs,
                    workingDirectory: request.iosProjectDirectory,
                    extraEnv: buildEnv,
                    cancellationBox: cancellationBox
                ) { line, isErr in
                    progressTracker.observe(line: line)
                    emit(classifyXcodebuildLine(line, isStdErr: isErr), line)
                }
                if archiveRes.succeeded && shouldPromoteLegacy {
                    callbacks.onPromoteLegacyDerivedData?()
                }
            }

            if cancellationBox.isCancelled {
                emit(.warning, "🛑 打包任务已被用户取消")
                return finishRecord(status: .cancelled, errorSummary: "用户已取消编译任务")
            }

            let finalInputs = await ArchiveEvidence.capture(request.projectRootPath)
            let drift = evidence?.inputs != finalInputs.inputs || evidence?.head != finalInputs.head
                || evidence?.branch != finalInputs.branch || evidence?.sourceStatusDigest != finalInputs.sourceStatusDigest
                || evidence?.repositoryIdentity != finalInputs.repositoryIdentity
            evidence?.drifted = monitor.changed() || drift
            if let isolated {
                evidence?.buildReceipts = try? isolated.receipts()
                let altered = (try? isolated.changed()) != false
                let actual = try? await DeliveryToolchain.capture(request.customDeveloperDir)
                evidence?.frozenMonitorComplete = isolated.monitor.complete
                if altered || actual != request.approvedToolchain {
                    evidence?.drifted = true
                    emit(.warning, "冻结输入或工具链发生变化，保留本地归档，请核对脚本、生成区和 Xcode 后重新预检")
                }
                emit(.warning, "尚未证明全部脚本、插件、编译链接及资源读取范围。仅本地保留，请核对历史记录中的证据")
            }
            evidence?.monitoredPaths = monitor.count
            evidence?.monitorComplete = monitor.complete
            timingTopTasks = BuildGovernanceService.parseBuildTimingSummary(logText: archiveRes.combinedOutput)

            guard archiveRes.succeeded, fm.fileExists(atPath: archivePath) else {
                let summary = collectedErrors.summary() ?? "xcodebuild archive 编译失败 (exit=\(archiveRes.exitCode))"
                emit(.error, "❌ Archive 编译归档失败：\(summary)")
                return finishRecord(status: .failed, errorSummary: summary, timingTopTasks: timingTopTasks)
            }
            if activeSPMLease != nil {
                BuildCacheManager.recordSuccessfulPackageResolution(
                    iosDirectory: request.iosProjectDirectory,
                    xcodeprojPath: request.xcodeprojPath,
                    workspacePath: request.workspacePath,
                    sourcePackagesDir: persistentSPMURL
                )
            }
            if !fresh { _ = BuildCacheManager.evictLRUIfExceeding(cacheRoot: request.cacheRootOverride) }
            callbacks.onProgress(0.66)
            emit(.success, "✅ Archive 编译归档成功")
        }

        guard !cancellationBox.isCancelled else { return finishRecord(status: .cancelled) }
        let expected = BuildArtifactIdentity(identifier: request.bundleIdentifier, version: request.marketingVersion, build: effectiveBuildNumber)
        guard let mainApp = findAppBundle(inArchive: archivePath) else {
            return finishRecord(status: .failed, errorSummary: "归档缺少主应用")
        }
        do {
            let actual = try BuildArtifactValidator.identity(in: mainApp)
            guard actual == expected else { throw ArtifactValidationError.mismatch(expected, actual) }
            let plugins = mainApp.appendingPathComponent("PlugIns")
            if fm.fileExists(atPath: plugins.path) {
                for url in try fm.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil) where url.pathExtension == "appex" {
                    let ext = try BuildArtifactValidator.identity(in: url)
                    guard ext.identifier.hasPrefix(actual.identifier + "."), embedded.insert(ext.identifier).inserted else {
                        throw ArtifactValidationError.extensions
                    }
                }
            }
            if !reusedExistingArchive && embedded != request.expectedExtensionIDs {
                throw ArtifactValidationError.extensions
            }
            if request.signingMode == .manual && !embedded.isSubset(of: Set(request.extensionManualProfiles.keys)) {
                throw ArtifactValidationError.extensions
            }
        } catch {
            return finishRecord(status: .failed, errorSummary: error.localizedDescription)
        }
        delivery.archive = .succeeded
        if (request.retainLatestXCArchive || fresh || evidence?.drifted == true) && !reusedExistingArchive {
            let retainedDir = URL(fileURLWithPath: request.managedVaultDirectory).appendingPathComponent("RetainedArchives")
            let destination = retainedDir.appendingPathComponent("\(buildID.uuidString).xcarchive")
            let temporary = retainedDir.appendingPathComponent(".\(UUID().uuidString).tmp")
            defer { try? fm.removeItem(at: temporary) }
            do {
                try fm.createDirectory(at: retainedDir, withIntermediateDirectories: true)
                let originalDigest = try RepositorySession.digest(archivePath, excludeGit: false)
                let copy = await ShellRunner.run(executable: "/bin/cp", arguments: ["-a", archivePath, temporary.path], cancellationBox: cancellationBox)
                guard copy.succeeded, !cancellationBox.isCancelled,
                      try RepositorySession.digest(temporary.path, excludeGit: false) == originalDigest,
                      try RepositorySession.digest(archivePath, excludeGit: false) == originalDigest,
                      archiveIssue(at: temporary.path, expected: expected.identifier) == nil else { throw ArtifactValidationError.malformed }
                try fm.moveItem(at: temporary, to: destination)
                evidence?.archiveDigest = originalDigest
                savedRetainedArchivePath = destination.path
            } catch {
                packagingWarning = "归档副本保存失败，无法从历史重导"
                emit(.warning, "归档副本保存失败：\(error.localizedDescription)")
            }
        }

        if evidence?.drifted == true {
            let retained = savedRetainedArchivePath == nil ? "未能保存独立归档副本" : "已保留本地归档供核对"
            return finishRecord(status: .failed, errorSummary: "检测到输入或工具链漂移，已停止导出。\(retained)，请重新预检")
        }
        var didStampIconBadge = false
        if let appURL = findAppBundle(inArchive: archivePath) {
            if request.iconBadge.enabled && request.packagingType != .testFlight {
                didStampIconBadge = BuildGovernanceService.stampIconBadgeIfAllowed(
                    inArchiveAppURL: appURL,
                    packagingType: request.packagingType,
                    badgeConfig: request.iconBadge,
                    envTag: request.environmentTag,
                    buildNumber: effectiveBuildNumber
                )
                if didStampIconBadge {
                    let badgeText = request.iconBadge.resolvedLabel(
                        packagingType: request.packagingType,
                        envTag: request.environmentTag,
                        buildNumber: effectiveBuildNumber
                    )
                    emit(.info, "🏷️ 已为归档内测包无损叠加图标角标「\(badgeText)」（源码零触碰）")
                }
            }
        }

        // MARK: - Stage 3: 导出封装 IPA 到软件沙盒产物目录
        callbacks.onStageChange(.exportIPA, "正在封装并签名 IPA 安装包...")
        callbacks.onProgress(0.70)

        let baseFileName = request.namingRule.resolveFileName(
            appName: request.projectName,
            version: request.marketingVersion,
            build: effectiveBuildNumber,
            branch: request.gitBranch,
            packType: request.packagingType
        )
        let output = URL(fileURLWithPath: request.managedVaultDirectory)
        let staging = output.appendingPathComponent(".\(buildID.uuidString).partial")
        do { try fm.createDirectory(at: staging, withIntermediateDirectories: false) }
        catch { return finishRecord(status: .failed, errorSummary: "产物暂存目录不可写：\(error.localizedDescription)") }
        defer { try? fm.removeItem(at: staging) }
        let stagedIPA = staging.appendingPathComponent("Package.ipa")
        let finalIPAPath: String

        var exportedSuccessfully = false

        // Dev 包极速封装模式（若叠加了图标角标则必须走标准 exportArchive 重新密封代码签名）
        if request.packagingType == .development && request.fastPackForDev && !didStampIconBadge {
            if let appURL = findAppBundle(inArchive: archivePath) {
                let embeddedProfile = appURL.appendingPathComponent("embedded.mobileprovision").path
                let verifyRes = await ShellRunner.run(
                    executable: "/usr/bin/codesign",
                    arguments: ["--verify", "--deep", "--strict", appURL.path], cancellationBox: cancellationBox
                )
                if fm.fileExists(atPath: embeddedProfile) && verifyRes.succeeded {
                    callbacks.onStageChange(.exportIPA, "签名校验通过，正在极速封装 Dev IPA...")
                    emit(.info, "⚡ 签名与描述文件校验通过，启用极速 IPA 封装模式...")
                    let payloadRoot = workTempDir.appendingPathComponent("FastPayload")
                    let payloadDir = payloadRoot.appendingPathComponent("Payload")
                    try? fm.createDirectory(at: payloadDir, withIntermediateDirectories: true)

                    let cpRes = await ShellRunner.run(
                        executable: "/bin/cp",
                        arguments: ["-a", appURL.path, payloadDir.path + "/"], cancellationBox: cancellationBox
                    )
                    if cpRes.succeeded {
                        let zipRes = await ShellRunner.run(
                            executable: "/usr/bin/zip",
                            arguments: ["-qry", stagedIPA.path, "Payload"],
                            workingDirectory: payloadRoot.path, cancellationBox: cancellationBox
                        )
                        if zipRes.succeeded && fm.fileExists(atPath: stagedIPA.path) {
                            exportedSuccessfully = true
                            emit(.success, "⚡ 极速封装完成，正在校验安装包")
                        }
                    }
                } else {
                    emit(.warning, "⚠️ 极速封装签名条件未满足，自动回退至标准 xcodebuild -exportArchive...")
                }
            }
        }

        // 标准 xcodebuild -exportArchive
        guard !cancellationBox.isCancelled else { return finishRecord(status: .cancelled) }
        if !exportedSuccessfully {
            let exportOptionsURL = workTempDir.appendingPathComponent("ExportOptions.plist")
            let exportOutputDir = workTempDir.appendingPathComponent("Exported")
            try? fm.createDirectory(at: exportOutputDir, withIntermediateDirectories: true)

            do {
                try writeExportOptionsPlist(to: exportOptionsURL, request: request)
            } catch {
                emit(.error, "❌ 生成 ExportOptions.plist 失败：\(error.localizedDescription)")
                return finishRecord(status: .failed, errorSummary: "生成导出配置失败")
            }

            var exportArgs = [
                "-exportArchive",
                "-archivePath", archivePath,
                "-exportPath", exportOutputDir.path,
                "-exportOptionsPlist", exportOptionsURL.path
            ]
            if request.signingMode != .manual && request.allowProvisioningUpdates {
                exportArgs.append("-allowProvisioningUpdates")
            }

            callbacks.onStageChange(.exportIPA, "正在执行 xcodebuild -exportArchive...")
            emit(.command, "$ xcodebuild \(exportArgs.joined(separator: " "))")
            var exportRes = await ShellRunner.stream(
                executable: "/usr/bin/xcodebuild",
                arguments: exportArgs,
                workingDirectory: request.iosProjectDirectory,
                extraEnv: buildEnv,
                cancellationBox: cancellationBox
            ) { line, isErr in
                emit(classifyXcodebuildLine(line, isStdErr: isErr), line)
            }

            // 兼容旧版 Xcode (14 / 15.0-15.3)：若不识别 app-store-connect，自动回退为 app-store 重试导出
            if !cancellationBox.isCancelled && !exportRes.succeeded && request.packagingType == .testFlight {
                let lowerExport = exportRes.combinedOutput.lowercased()
                if lowerExport.contains("app-store-connect") || lowerExport.contains("invalid value") {
                    emit(.warning, "⚠️ 当前 Xcode 版本需使用旧版导出标识，自动切换 method=app-store 重试导出...")
                    if (try? writeExportOptionsPlist(to: exportOptionsURL, request: request, exportMethodOverride: "app-store")) != nil {
                        exportRes = await ShellRunner.stream(
                            executable: "/usr/bin/xcodebuild",
                            arguments: exportArgs,
                            workingDirectory: request.iosProjectDirectory,
                            extraEnv: buildEnv,
                            cancellationBox: cancellationBox
                        ) { line, isErr in
                            emit(classifyXcodebuildLine(line, isStdErr: isErr), line)
                        }
                    }
                }
            }

            if cancellationBox.isCancelled {
                return finishRecord(status: .cancelled, errorSummary: "在导出 IPA 阶段被取消")
            }

            guard exportRes.succeeded else {
                let summary = collectedErrors.summary() ?? "xcodebuild -exportArchive 导出失败 (exit=\(exportRes.exitCode))"
                emit(.error, "❌ 导出 IPA 失败：\(summary)")
                return finishRecord(status: .failed, errorSummary: summary)
            }

            do {
                let produced = try BuildArtifactValidator.uniqueIPA(in: exportOutputDir)
                if fm.fileExists(atPath: stagedIPA.path) { try fm.removeItem(at: stagedIPA) }
                try fm.moveItem(at: produced, to: stagedIPA)
            } catch {
                return finishRecord(status: .failed, errorSummary: "IPA 导出失败：\(error.localizedDescription)")
            }
        }
        callbacks.onProgress(0.82)
        var ipaSize: Int64
        do {
            ipaSize = try await BuildArtifactValidator.validate(stagedIPA, expected: expected, expectedExtensions: embedded, cancellation: cancellationBox)
            guard !cancellationBox.isCancelled else { return finishRecord(status: .cancelled) }
            let original = try RepositorySession.digest(stagedIPA.path, excludeGit: false)
            finalIPAPath = try ManagedArtifactExport.commit(stagedIPA, in: output, name: baseFileName).path
            evidence?.ipaDigest = original
        } catch {
            return finishRecord(status: .failed, errorSummary: "未提交 IPA：\(error.localizedDescription)")
        }
        delivery.package = .succeeded
        var formattedSize = ByteCountFormatter.string(fromByteCount: ipaSize, countStyle: .file)
        emit(.success, "🎉 IPA 已归档至软件沙盒目录：\(finalIPAPath) (\(formattedSize))")

        // 自动归档 .dSYM 符号表（与 IPA 同目录成对存放，并同步提取 DWARF UUID 供崩溃日志自动匹配符号化）
        var archivedDSYMPath: String? = nil
        var archivedDSYMSize: Int64? = nil
        var archivedDSYMUUIDs: [String] = []
        let dsymsDir = URL(fileURLWithPath: archivePath).appendingPathComponent("dSYMs")
        if let dsymEntries = try? fm.contentsOfDirectory(atPath: dsymsDir.path),
           dsymEntries.contains(where: { $0.hasSuffix(".dSYM") }) {
            archivedDSYMUUIDs = await BuildDiagnosticService.extractDSYMUUIDs(in: dsymsDir.path)
            let ipaStem = URL(fileURLWithPath: finalIPAPath).deletingPathExtension().lastPathComponent
            let targetDSYMZip = URL(fileURLWithPath: request.managedVaultDirectory)
                .appendingPathComponent("\(ipaStem).dSYM.zip").path
            let temporarySymbols = staging.appendingPathComponent("Symbols.zip")
            let dsymZipRes = await ShellRunner.run(
                executable: "/usr/bin/zip",
                arguments: ["-qry", temporarySymbols.path, "dSYMs"],
                workingDirectory: archivePath, cancellationBox: cancellationBox
            )
            if dsymZipRes.succeeded, !cancellationBox.isCancelled, let symbols = try? RepositorySession.digest(temporarySymbols.path, excludeGit: false), (try? fm.moveItem(atPath: temporarySymbols.path, toPath: targetDSYMZip)) != nil {
                evidence?.symbolsDigest = symbols
                archivedDSYMPath = targetDSYMZip
                archivedDSYMSize = (try? fm.attributesOfItem(atPath: targetDSYMZip)[.size] as? Int64) ?? 0
                let dsymSizeStr = ByteCountFormatter.string(fromByteCount: archivedDSYMSize ?? 0, countStyle: .file)
                let uuidHint = archivedDSYMUUIDs.first.map { " · UUID \($0.prefix(8))..." } ?? ""
                emit(.success, "🧩 dSYM 符号表已同步归档：\(URL(fileURLWithPath: targetDSYMZip).lastPathComponent) (\(dsymSizeStr)\(uuidHint))")
            }
        }

        // 可选：打包后自定义 Shell 钩子脚本（如自动上传 dSYM 到 Bugly / Sentry / Firebase）
        let trimmedPostScript = request.postBuildScript.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPostScript.isEmpty && !cancellationBox.isCancelled {
            callbacks.onStageChange(.exportIPA, "正在执行打包后自定义脚本...")
            var postEnv = hookBaseEnv
            postEnv["IPA_BUILDER_IPA_PATH"] = finalIPAPath
            postEnv["IPA_BUILDER_DSYM_PATH"] = archivedDSYMPath ?? ""
            emit(.command, "执行打包后脚本")
            let postRes = await ShellRunner.stream(
                executable: "/bin/zsh",
                arguments: ["-c", trimmedPostScript],
                workingDirectory: request.projectRootPath,
                extraEnv: postEnv,
                cancellationBox: cancellationBox
            ) { line, isErr in
                emit(isErr ? .warning : .info, "[post-hook] \(line)")
            }
            delivery.script = cancellationBox.isCancelled ? .cancelled : (postRes.succeeded ? .succeeded : .failed)
            if postRes.succeeded {
                emit(.success, "✅ 打包后自定义脚本执行完成")
            } else {
                packagingWarning = "打包后脚本失败，请检查日志"
                emit(.warning, "⚠️ 打包后自定义脚本执行失败 (exit=\(postRes.exitCode))，IPA 与 dSYM 产物已保留")
            }
        }

        if !trimmedPostScript.isEmpty && !cancellationBox.isCancelled {
            do {
                ipaSize = try await BuildArtifactValidator.validate(URL(fileURLWithPath: finalIPAPath), expected: expected, expectedExtensions: embedded, cancellation: cancellationBox)
                formattedSize = ByteCountFormatter.string(fromByteCount: ipaSize, countStyle: .file)
            } catch {
                delivery.package = .failed
                return finishRecord(status: .failed, errorSummary: "脚本执行后安装包校验失败：\(error.localizedDescription)")
            }
        }

        // MARK: - Stage 4: 云端分发与符号表上传
        var distOutcomes: [DistributionOutcome] = []
        let enabledDists = request.distributions.filter { $0.isEnabled && $0.isConfigured }

        if enabledDists.isEmpty {
            if !enabledDSYMUploads.isEmpty {
                callbacks.onStageChange(.distribute, "正在上传 dSYM 符号表...")
            } else {
                callbacks.onStageChange(.distribute, "仅本地归档，跳过云端分发")
            }
            emit(.info, "📁 未勾选云端分发渠道，IPA 已安全保存在软件产物库中（支持随时导出）")
        } else {
            callbacks.onStageChange(.distribute, "正在上传安装包至云端分发平台...")
            for (idx, dist) in enabledDists.enumerated() {
                if cancellationBox.isCancelled { break }
                callbacks.onStageChange(.distribute, "正在上传至 \(dist.name) (\(idx + 1)/\(enabledDists.count))...")
                delivery.distribution = .unknown
                let outcome = await DistributionService.distribute(
                    ipaPath: finalIPAPath,
                    bundleID: request.bundleIdentifier,
                    appName: request.appDisplayName,
                    version: request.marketingVersion,
                    buildNumber: effectiveBuildNumber,
                    changelog: request.changelog,
                    profile: dist,
                    onLog: emit
                )
                distOutcomes.append(outcome)
                if !outcome.succeeded {
                    emit(.error, "❌ [\(dist.name)] 分发失败：\(outcome.message)")
                }
            }
        }
        if !cancellationBox.isCancelled { delivery.distribution = .result(distOutcomes.map(\.succeeded)) }
        callbacks.onProgress(0.89)

        // MARK: - Stage 4.5: dSYM 符号表自动上传（与 IPA 云端分发完全解耦，上传失败绝不丢弃本地 IPA 与 dSYM）
        var dsymUploadOutcomes: [DSYMUploadOutcome] = []
        if !enabledDSYMUploads.isEmpty && !cancellationBox.isCancelled {
            if let dsymZipPath = archivedDSYMPath {
                let dsymContext = DSYMUploadContext(
                    dsymZipPath: dsymZipPath,
                    unzippedDSYMsDir: fm.fileExists(atPath: dsymsDir.path) ? dsymsDir.path : nil,
                    bundleID: request.bundleIdentifier,
                    version: request.marketingVersion,
                    buildNumber: effectiveBuildNumber,
                    dsymUUIDs: archivedDSYMUUIDs,
                    discoveredGoogleServicePlistPath: request.discoveredGoogleServicePlistPath,
                    discoveredFirebaseUploadSymbolsPath: request.discoveredFirebaseUploadSymbolsPath
                )
                for (idx, dsymConfig) in enabledDSYMUploads.enumerated() {
                    if cancellationBox.isCancelled { break }
                    callbacks.onStageChange(.distribute, "正在上传 dSYM 至 \(dsymConfig.name) (\(idx + 1)/\(enabledDSYMUploads.count))...")
                    delivery.symbols = .unknown
                    let outcome = await DSYMUploadService.upload(
                        config: dsymConfig,
                        context: dsymContext,
                        onLog: emit
                    )
                    dsymUploadOutcomes.append(outcome)
                    if outcome.succeeded {
                        emit(.success, "✅ [\(dsymConfig.name)] \(outcome.message)")
                    } else {
                        emit(.warning, "⚠️ [\(dsymConfig.name)] dSYM 上传失败：\(outcome.message)（IPA 与本地 .dSYM.zip 已保留，可在历史中一键补传）")
                    }
                }
            } else {
                emit(.warning, "⚠️ 本次 Archive 未产出 .dSYM 符号表，已跳过 \(enabledDSYMUploads.count) 项符号表上传")
                for dsymConfig in enabledDSYMUploads {
                    dsymUploadOutcomes.append(DSYMUploadOutcome(
                        configName: dsymConfig.name,
                        platform: dsymConfig.platform,
                        succeeded: false,
                        message: "本次 Archive 未产出 .dSYM 文件，请确认工程未禁用 DWARF with dSYM File"
                    ))
                }
            }
        }
        if !cancellationBox.isCancelled { delivery.symbols = .result(dsymUploadOutcomes.map(\.succeeded)) }
        callbacks.onProgress(0.92)

        // MARK: - Stage 5: 办公群机器人 & 邮件通知
        callbacks.onStageChange(.notify, "正在推送群机器人与邮件通知...")
        var botOutcomes: [BotNotificationOutcome] = []
        var emailOutcomes: [EmailNotificationOutcome] = []
        let enabledBots = request.bots.filter { $0.isEnabled && $0.isConfigured }
        let enabledEmails = request.emails.filter { $0.isEnabled && $0.isConfigured }

        let primaryLink = distOutcomes.lazy.compactMap(\.installationLink).first
        let canNotify = distOutcomes.contains(where: \.supportsNotification)
        if cancellationBox.isCancelled || !canNotify || (enabledBots.isEmpty && enabledEmails.isEmpty) {
            if !canNotify && (!enabledBots.isEmpty || !enabledEmails.isEmpty) {
                packagingWarning = "未获得有效安装链接，未发送通知"
            }
            if !enabledBots.isEmpty || !enabledEmails.isEmpty {
                delivery.notifications = cancellationBox.isCancelled ? .cancelled : .skipped
                emit(.warning, cancellationBox.isCancelled ? "已取消通知" : "未取得有效安装链接，跳过通知")
            }
        } else {
            let durationSec = Int(max(0, Date().timeIntervalSince(startedAt)))
            let mins = durationSec / 60
            let secs = durationSec % 60
            let durationText = mins > 0 ? "\(mins)分\(secs)秒" : "\(secs)秒"

            let context = BotMessageContext(
                appName: request.appDisplayName,
                bundleID: request.bundleIdentifier,
                version: request.marketingVersion,
                buildNumber: effectiveBuildNumber,
                branch: request.gitBranch,
                packType: request.packagingType.title,
                configuration: request.configuration,
                ipaSize: formattedSize,
                duration: durationText,
                changelog: request.changelog,
                downloadURL: primaryLink,
                succeeded: true,
                errorSummary: nil
            )

            for bot in enabledBots {
                if cancellationBox.isCancelled { break }
                emit(.info, "🔔 正在向「\(bot.name)」(\(bot.platform.shortTitle)) 发送打包通知...")
                delivery.notifications = .unknown
                let outcome = await BotNotifierService.send(bot: bot, context: context)
                botOutcomes.append(outcome)
                if outcome.succeeded {
                    emit(.success, "✅ \(outcome.message) (\(bot.name))")
                } else {
                    emit(.warning, "⚠️ \(outcome.message) (\(bot.name))")
                }
            }

            for email in enabledEmails {
                if cancellationBox.isCancelled { break }
                emit(.info, "✉️ 正在通过「\(email.name)」向 \(email.parsedRecipients.count) 位收件人发送发版邮件...")
                delivery.notifications = .unknown
                let outcome = await EmailNotifierService.send(config: email, context: context)
                emailOutcomes.append(outcome)
                if outcome.succeeded {
                    emit(.success, "✅ \(outcome.message) (\(email.name))")
                } else {
                    emit(.warning, "⚠️ 邮件「\(email.name)」发送失败：\(outcome.message)")
                }
            }
        }

        if !cancellationBox.isCancelled {
            if delivery.notifications != .skipped {
                delivery.notifications = .result(botOutcomes.map(\.succeeded) + emailOutcomes.map(\.succeeded))
            }
        }
        callbacks.onProgress(1.0)
        let anyDistFailed = distOutcomes.contains(where: { !$0.succeeded })
        let anyDSYMFailed = dsymUploadOutcomes.contains(where: { !$0.succeeded })
        let finalErrorSummary: String? = {
            if cancellationBox.isCancelled { return "已取消后续操作，IPA 已保留。请先核对在途上传结果。" }
            if anyDistFailed && anyDSYMFailed {
                return "IPA 已生成，但部分分发与 dSYM 符号表上传失败"
            } else if anyDistFailed {
                return "IPA 已生成，但部分分发上传失败"
            } else if anyDSYMFailed {
                return "IPA 已生成，但部分 dSYM 符号表上传失败（可在产物历史中一键补传）"
            }
            if botOutcomes.contains(where: { !$0.succeeded }) || emailOutcomes.contains(where: { !$0.succeeded }) {
                return "IPA 已生成，但部分通知发送失败"
            }
            return packagingWarning
        }()
        emit(
            finalErrorSummary != nil ? .warning : .success,
            finalErrorSummary.map { "⚠️ \($0)" } ?? "✨ 全部打包与分发流程已顺利完成！"
        )

        return finishRecord(
            status: .succeeded,
            ipaPath: finalIPAPath,
            ipaSize: ipaSize,
            dsymZipPath: archivedDSYMPath,
            dsymSize: archivedDSYMSize,
            dsymUUIDs: archivedDSYMUUIDs,
            errorSummary: finalErrorSummary,
            distOutcomes: distOutcomes,
            botOutcomes: botOutcomes,
            emailOutcomes: emailOutcomes,
            dsymUploadOutcomes: dsymUploadOutcomes,
            timingTopTasks: timingTopTasks,
            dartSymbolsPath: archivedDartSymbolsPath,
            iconBadged: didStampIconBadge,
            retainedArchivePath: savedRetainedArchivePath
        )
    }

    // MARK: - Helpers

    static func buildExportOptionsDictionary(
        for request: BuildRequest,
        exportMethodOverride: String? = nil
    ) -> [String: Any] {
        let isManual = request.signingMode == .manual || (request.signingMode == .projectDefault && request.projectDefaultSignStyle.lowercased() == "manual")
        var dict: [String: Any] = [
            "method": exportMethodOverride ?? request.packagingType.exportMethod,
            "signingStyle": isManual ? "manual" : "automatic",
            "compileBitcode": false,
            "stripSwiftSymbols": true,
            "uploadSymbols": request.includeSymbols
        ]
        let effectiveTeam: String = {
            if let profTeam = request.manualProfile?.teamID, !profTeam.isEmpty {
                return profTeam
            }
            return request.developmentTeam
        }()
        if !effectiveTeam.isEmpty {
            dict["teamID"] = effectiveTeam
        }
        if request.packagingType == .testFlight {
            dict["manageAppVersionAndBuildNumber"] = false
        }
        if isManual {
            if !request.manualSigningIdentityName.isEmpty {
                dict["signingCertificate"] = request.manualSigningIdentityName
            }
            var profilesMap: [String: String] = [:]
            if let prof = request.manualProfile, !request.bundleIdentifier.isEmpty {
                profilesMap[request.bundleIdentifier] = prof.name
            }
            for (extBundleID, extProf) in request.extensionManualProfiles where !extBundleID.isEmpty {
                profilesMap[extBundleID] = extProf.name
            }
            if !profilesMap.isEmpty {
                dict["provisioningProfiles"] = profilesMap
            }
        }
        return dict
    }

    private static func writeExportOptionsPlist(
        to url: URL,
        request: BuildRequest,
        exportMethodOverride: String? = nil
    ) throws {
        let dict = buildExportOptionsDictionary(for: request, exportMethodOverride: exportMethodOverride)
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        try data.write(to: url)
    }

    private static func findAppBundle(inArchive archivePath: String) -> URL? {
        let appsDir = URL(fileURLWithPath: archivePath).appendingPathComponent("Products/Applications")
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: appsDir.path) else {
            return nil
        }
        guard let appName = entries.first(where: { $0.hasSuffix(".app") }) else { return nil }
        return appsDir.appendingPathComponent(appName)
    }

    private static func classifyXcodebuildLine(_ line: String, isStdErr: Bool) -> BuildLogLevel {
        let lower = line.lowercased()
        if lower.contains(" error:") || lower.hasPrefix("error:") || lower.contains("** archive failed **") || lower.contains("** export failed **") || lower.contains("fatal error:") {
            return .error
        }
        if lower.contains(" warning:") || lower.hasPrefix("warning:") {
            return .warning
        }
        if lower.contains("** archive succeeded **") || lower.contains("** export succeeded **") {
            return .success
        }
        return isStdErr && lower.contains("failed") ? .error : .info
    }
}

/// 根据 xcodebuild 编译阶段实时估算平滑进度（0.20 -> 0.65）
nonisolated private final class ArchiveProgressTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var progress: Double = 0.20
    private var lastSubtitle: String = ""
    private let onUpdate: @Sendable (Double, String?) -> Void

    init(onUpdate: @escaping @Sendable (Double, String?) -> Void) {
        self.onUpdate = onUpdate
    }

    func observe(line: String) {
        var newProgress: Double?
        var newSubtitle: String?

        lock.lock()
        if line.contains("CompileSwift") || line.contains("CompileC") {
            progress = min(0.54, progress + 0.004)
            newProgress = progress
            if lastSubtitle != "正在编译源码..." {
                lastSubtitle = "正在编译源码..."
                newSubtitle = lastSubtitle
            }
        } else if line.contains("Ld ") || line.contains("LinkStoryboards") {
            if progress < 0.56 { progress = 0.56 }
            newProgress = progress
            if lastSubtitle != "正在链接二进制目标..." {
                lastSubtitle = "正在链接二进制目标..."
                newSubtitle = lastSubtitle
            }
        } else if line.contains("CodeSign ") || line.contains("ProcessProductPackaging") {
            if progress < 0.61 { progress = 0.61 }
            newProgress = progress
            if lastSubtitle != "正在执行代码签名与描述文件嵌入..." {
                lastSubtitle = "正在执行代码签名与描述文件嵌入..."
                newSubtitle = lastSubtitle
            }
        } else if line.contains("Touch ") || line.contains("Validate ") {
            if progress < 0.64 { progress = 0.64 }
            newProgress = progress
            if lastSubtitle != "正在验证归档产物..." {
                lastSubtitle = "正在验证归档产物..."
                newSubtitle = lastSubtitle
            }
        }
        lock.unlock()

        if let p = newProgress {
            onUpdate(p, newSubtitle)
        }
    }
}

nonisolated private final class ErrorCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var errors: [String] = []

    func append(_ line: String) {
        lock.lock()
        if errors.count < 12 { errors.append(line) }
        lock.unlock()
    }

    func summary() -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard !errors.isEmpty else { return nil }
        return errors.prefix(3).joined(separator: "\n")
    }
}

nonisolated private final class SnippetCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    private let maxLines = 240

    func append(_ line: String) {
        lock.lock()
        lines.append(line)
        if lines.count > maxLines { lines.removeFirst(lines.count - maxLines) }
        lock.unlock()
    }

    func snapshot() -> String {
        lock.lock()
        defer { lock.unlock() }
        return lines.joined(separator: "\n")
    }

    func tailSnapshot(maxLines limit: Int) -> String {
        lock.lock()
        defer { lock.unlock() }
        guard lines.count > limit else { return lines.joined(separator: "\n") }
        return lines.suffix(limit).joined(separator: "\n")
    }
}

/// 线程安全记录 5 个打包阶段的起止耗时（毫秒级精度）
nonisolated private final class StageTimingTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var activeStage: BuildStage? = nil
    private var activeStartedAt: Date? = nil
    private var completed: [BuildStageTiming] = []

    var currentStage: BuildStage? {
        lock.lock()
        defer { lock.unlock() }
        return activeStage
    }

    /// 切换阶段时结算上一阶段耗时，若仍处于同一阶段则忽略
    func enter(_ stage: BuildStage) -> [BuildStageTiming]? {
        lock.lock()
        defer { lock.unlock() }
        if activeStage == stage { return nil }
        let now = Date()
        if let prev = activeStage, let prevStart = activeStartedAt {
            let elapsed = max(0, now.timeIntervalSince(prevStart))
            upsertLocked(BuildStageTiming(stage: prev, durationSeconds: elapsed, succeeded: true))
        }
        activeStage = stage
        activeStartedAt = now
        return completed.sorted { $0.stage.rawValue < $1.stage.rawValue }
    }

    func finish(finalStatus: BuildStatus) -> [BuildStageTiming] {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        if let active = activeStage, let start = activeStartedAt {
            let elapsed = max(0, now.timeIntervalSince(start))
            upsertLocked(BuildStageTiming(
                stage: active,
                durationSeconds: elapsed,
                succeeded: finalStatus == .succeeded
            ))
            activeStage = nil
            activeStartedAt = nil
        }
        return completed.sorted { $0.stage.rawValue < $1.stage.rawValue }
    }

    private func upsertLocked(_ item: BuildStageTiming) {
        if let idx = completed.firstIndex(where: { $0.stage == item.stage }) {
            completed[idx].durationSeconds += item.durationSeconds
            completed[idx].succeeded = item.succeeded
        } else {
            completed.append(item)
        }
    }
}

extension BuildEngine {
    /// 纯参数数组构造 Flutter 预处理参数，严格白名单校验 flavor 与 dart-define 文件路径，杜绝任何 Shell 注入。
    nonisolated static func buildFlutterPrebuildArguments(
        configuration: String,
        flavor: String,
        dartDefineFile: String,
        obfuscate: Bool,
        symbolsDir: String?,
        projectRoot: String
    ) throws -> [String] {
        var args = ["build", "ios", "--config-only", "--no-codesign"]
        args.append(configuration.lowercased().contains("debug") ? "--debug" : "--release")
        let cleanFlavor = flavor.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanFlavor.isEmpty {
            guard !cleanFlavor.hasPrefix("-"),
                  cleanFlavor.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil else {
                throw RepositoryIssue("Flutter Flavor 包含非法字符，仅允许字母、数字、点、下划线与短横线")
            }
            args += ["--flavor", cleanFlavor]
        }
        let cleanDefine = dartDefineFile.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanDefine.isEmpty {
            guard !cleanDefine.hasPrefix("-"),
                  cleanDefine.rangeOfCharacter(from: .controlCharacters) == nil,
                  !cleanDefine.contains("\0") else {
                throw RepositoryIssue("Flutter Dart Define 文件路径无效")
            }
            let resolvedURL: URL = cleanDefine.hasPrefix("/")
                ? URL(fileURLWithPath: cleanDefine)
                : URL(fileURLWithPath: projectRoot).appendingPathComponent(cleanDefine)
            let canonicalRoot = URL(fileURLWithPath: projectRoot).resolvingSymlinksInPath().path
            let rootPrefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
            let attrs = try? resolvedURL.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            let canonicalFile = resolvedURL.resolvingSymlinksInPath().path
            guard attrs?.isSymbolicLink == false,
                  attrs?.isRegularFile == true,
                  canonicalFile.hasPrefix(rootPrefix) else {
                throw RepositoryIssue("Flutter Dart Define 文件必须为工程目录内的普通文件且禁止符号链接或越界路径：\(cleanDefine)")
            }
            args += ["--dart-define-from-file", canonicalFile]
        }
        if obfuscate {
            guard let symbolsDir, !symbolsDir.isEmpty,
                  symbolsDir.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw RepositoryIssue("缺少有效的 Dart 混淆符号输出目录")
            }
            args += ["--obfuscate", "--split-debug-info=\(symbolsDir)"]
        }
        return args
    }

    /// 按 enriched PATH 直接定位可执行文件绝对路径，避免通过 /bin/zsh -c 启动工具。
    nonisolated static func resolveExecutable(named name: String, extraEnv: [String: String] = [:]) -> String? {
        let env = ShellRunner.enrichedEnvironment(extra: extraEnv)
        let pathValue = env["PATH"] ?? ""
        let fm = FileManager.default
        for dir in pathValue.split(separator: ":") {
            let candidate = URL(fileURLWithPath: String(dir)).appendingPathComponent(name).path
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }
}
