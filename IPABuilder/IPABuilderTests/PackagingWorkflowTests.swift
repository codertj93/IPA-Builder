import XCTest
@testable import IPABuilder

/// 验证用户选择的构建配置不会被历史字段或其他工程覆盖。
final class PackagingWorkflowTests: XCTestCase {
    @MainActor
    func testPresetRestoresEffectiveConfiguration() throws {
        let store = AppStore(inMemoryOnly: true)
        var project = IOSProjectRecord(rootPath: "/tmp/demo")
        project.buildIncrementStrategy = .injectOnly
        project.extraXcodebuildArgs = "SETTING=\"A B\""
        project.preferredXcodeDeveloperDir = "/tmp/DemoXcode"
        project.runUnitTestsBeforeBuild = true
        store.projects = [project]
        store.saveCurrentConfigAsPreset(name: "日常", for: project.id)
        let preset = try XCTUnwrap(store.projects.first?.presets.first)
        store.updateProject(project.id) {
            $0.buildIncrementStrategy = .writeToSource
            $0.preferredXcodeDeveloperDir = ""
            $0.extraXcodebuildArgs = ""
            $0.runUnitTestsBeforeBuild = false
        }
        store.applyPreset(preset, for: project.id)
        let restored = try XCTUnwrap(store.projects.first)
        XCTAssertEqual(restored.buildIncrementStrategy, .injectOnly)
        XCTAssertEqual(restored.extraXcodebuildArgs, project.extraXcodebuildArgs)
        XCTAssertEqual(restored.preferredXcodeDeveloperDir, project.preferredXcodeDeveloperDir)
        XCTAssertTrue(restored.runUnitTestsBeforeBuild)
    }
}

extension PackagingWorkflowTests {
    func testBuildAndArgumentBoundaries() throws {
        XCTAssertEqual(try BuildIncrementStrategy.injectOnly.plannedBuild("108"), "109")
        XCTAssertEqual(try BuildIncrementStrategy.none.plannedBuild("12.3"), "12.3")
        for value in ["", "-1", "12.3", "$(BUILD)", String(Int.max)] {
            XCTAssertThrowsError(try BuildIncrementStrategy.writeToSource.plannedBuild(value))
        }
        XCTAssertEqual(try BuildArguments.parse(#"CONFIG="My Files/App" -flag -flag '' A\ B"#),
                       ["CONFIG=My Files/App", "-flag", "-flag", "", "A B"])
        for option in ["-scheme Other", "CODE_SIGN_STYLE=Manual", "A=\"", "A=\\"] {
            XCTAssertThrowsError(try BuildArguments.parse(option))
        }
    }

    func testImplicitExtensionFollowsEmbeddingPhase() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let graph = """
        {objects={
        A={isa=PBXNativeTarget;name=Demo;buildPhases=(B,);};
        B={isa=PBXCopyFilesBuildPhase;files=(C,);};
        C={isa=PBXBuildFile;fileRef=D;};
        E={isa=PBXNativeTarget;name=Share;productReference=D;productType=com.apple.product-type.app-extension;buildConfigurationList=F;};
        F={isa=XCConfigurationList;buildConfigurations=(G,);};
        G={isa=XCBuildConfiguration;name=Release;buildSettings={PRODUCT_BUNDLE_IDENTIFIER=org.example.share;};};
        H={isa=PBXNativeTarget;name=Other;productReference=I;productType=com.apple.product-type.app-extension;buildConfigurationList=F;};
        };}
        """
        let file = dir.appendingPathComponent("project.pbxproj")
        try Data(graph.utf8).write(to: file)
        XCTAssertEqual(EmbeddedTargetResolver.targets(path: dir.path, application: "Demo", configuration: "Release").map(\.name), ["Share"])
        try Data(graph.replacingOccurrences(of: "org.example.share", with: #""$(BASE_ID).share""#).utf8).write(to: file)
        XCTAssertEqual(EmbeddedTargetResolver.targets(path: dir.path, application: "Demo", configuration: "Release").map(\.bundleIdentifier), [""])
        let output = """
        Build settings for action build and target Share:
            PRODUCT_TYPE = com.apple.product-type.app-extension
            PRODUCT_BUNDLE_IDENTIFIER = org.example.share
        """
        XCTAssertEqual(ProjectScanner.parseBuildSettingsOutput(output, extensionsOnly: true).extensionTargets.map(\.bundleIdentifier), ["org.example.share"])
        try Data(graph.replacingOccurrences(of: "files=(C,)", with: "files=()").utf8).write(to: file)
        XCTAssertTrue(EmbeddedTargetResolver.targets(path: dir.path, application: "Demo", configuration: "Release").isEmpty)
    }
}

extension PackagingWorkflowTests {
    @MainActor
    func testRealIPAValidationRejectsWrongBuildCorruptionAndDuplicates() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = root.appendingPathComponent("Payload/Demo.app")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try Data("demo".utf8).write(to: app.appendingPathComponent("Demo"))
        let info = ["CFBundleExecutable": "Demo", "CFBundleIdentifier": "org.example.demo", "CFBundleShortVersionString": "1.2", "CFBundleVersion": "108"]
        let content = try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
        try content.write(to: app.appendingPathComponent("Info.plist"))
        let zip = await ShellRunner.run(executable: "/usr/bin/zip", arguments: ["-qr", "Demo.ipa", "Payload"], workingDirectory: root.path)
        XCTAssertTrue(zip.succeeded)
        let file = try BuildArtifactValidator.uniqueIPA(in: root)
        let expected = BuildArtifactIdentity(identifier: "org.example.demo", version: "1.2", build: "108")
        let token = ProcessCancellationBox()
        let size = try await BuildArtifactValidator.validate(file, expected: expected, cancellation: token)
        XCTAssertGreaterThan(size, 0)
        do {
            let other = BuildArtifactIdentity(identifier: expected.identifier, version: expected.version, build: "109")
            _ = try await BuildArtifactValidator.validate(file, expected: other, cancellation: token)
            XCTFail("不应接受其他版本")
        } catch ArtifactValidationError.mismatch(let requested, let actual) {
            XCTAssertEqual(requested.build, "109")
            XCTAssertEqual(actual, expected)
        }
        do {
            _ = try await BuildArtifactValidator.validate(file, expected: expected, expectedExtensions: ["org.example.demo.widget"], cancellation: token)
            XCTFail("不应接受缺少扩展的安装包")
        } catch ArtifactValidationError.extensions {
            XCTAssertFalse(token.isCancelled)
        }
        let unexpected = root.appendingPathComponent("Payload/Other.app")
        try fm.createDirectory(at: unexpected, withIntermediateDirectories: false)
        try Data("unexpected".utf8).write(to: unexpected.appendingPathComponent("Other"))
        let extra = await ShellRunner.run(executable: "/usr/bin/zip", arguments: ["-qr", "Demo.ipa", "Payload/Other.app"], workingDirectory: root.path)
        XCTAssertTrue(extra.succeeded)
        do {
            _ = try await BuildArtifactValidator.validate(file, expected: expected, cancellation: token)
            XCTFail("不得接受夹带第二个应用目录的安装包")
        } catch ArtifactValidationError.malformed {
            XCTAssertFalse(token.isCancelled)
        }
        try fm.copyItem(at: file, to: root.appendingPathComponent("Other.ipa"))
        XCTAssertThrowsError(try BuildArtifactValidator.uniqueIPA(in: root))
        try Data("invalid".utf8).write(to: file)
        do {
            _ = try await BuildArtifactValidator.validate(file, expected: expected, cancellation: token)
            XCTFail("不应接受损坏的归档")
        } catch ArtifactValidationError.malformed {
            XCTAssertFalse(token.isCancelled)
        }
        try Data().write(to: file)
        XCTAssertThrowsError(try BuildArtifactValidator.size(of: file))
    }

    @MainActor
    func testRepeatedCancellationAndLogPressure() async throws {
        let store = BuildLogStore()
        for round in 0..<10 {
            store.clear()
            let token = ProcessCancellationBox()
            let job = Task {
                await ShellRunner.run(executable: "/bin/sleep", arguments: ["3"], cancellationBox: token)
            }
            try await Task.sleep(for: .milliseconds(30))
            for index in 0..<10_000 {
                store.enqueueFromBackground(level: .info, text: "任务 \(round) 日志 \(index)")
                if index.isMultiple(of: 1000) {
                    store.flushBufferedLines()
                    _ = store.filteredLines(onlyErrorsAndWarnings: false, searchText: "日志")
                }
            }
            token.cancel()
            let result = await job.value
            XCTAssertFalse(result.succeeded)
            store.flushBufferedLines()
            XCTAssertLessThanOrEqual(store.lines.count, BuildLogStore.maxRetainedLines)
            XCTAssertEqual(store.lines.last?.text, "任务 \(round) 日志 9999")
            XCTAssertTrue(store.lines.allSatisfy { $0.text.hasPrefix("任务 \(round) ") })
        }
    }

    @MainActor
    func testReexportPreparationDoesNotMutateSourceOrRunHooks() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let archive = root.appendingPathComponent("Demo.xcarchive")
        let app = archive.appendingPathComponent("Products/Applications/Demo.app")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let info = ["CFBundleIdentifier": "org.example.demo", "CFBundleShortVersionString": "1.2", "CFBundleVersion": "108"]
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
        try data.write(to: app.appendingPathComponent("Info.plist"))
        let metadata = try PropertyListSerialization.data(fromPropertyList: ["ApplicationProperties": info], format: .binary, options: 0)
        try metadata.write(to: archive.appendingPathComponent("Info.plist"))
        let request = BuildRequest(
            projectID: UUID(), projectRootPath: root.path, iosProjectDirectory: root.path, techStack: .nativeIOS,
            workspacePath: nil, xcodeprojPath: nil, appDisplayName: "Demo", projectName: "Demo",
            bundleIdentifier: "org.example.demo", scheme: "Demo", configuration: "Release", packagingType: .adHoc,
            signingMode: .automatic, projectDefaultSignStyle: "Automatic", developmentTeam: "", manualSigningIdentityName: "",
            manualProfile: nil, fastPackForDev: false, cleanBeforeBuild: true, autoIncrementBuild: true,
            allowProvisioningUpdates: false, includeSymbols: false, extraXcodebuildArgs: "-scheme Wrong",
            preBuildScript: "touch unexpected", managedVaultDirectory: root.path, namingRule: .appVersionChannel,
            marketingVersion: "2.0", buildNumber: "110", gitBranch: "current", changelog: "", distributions: [], bots: [],
            buildIncrementStrategy: .writeToSource, runUnitTestsBeforeBuild: true, existingArchivePath: archive.path
        )
        let cancel = ProcessCancellationBox()
        let callbacks = BuildEngineCallbacks(onStageChange: { stage, _ in
            if stage == .archive { cancel.cancel() }
        }, onProgress: { _ in }, onLog: { _, _ in })
        let record = await BuildEngine.execute(request: request, cancellationBox: cancel, callbacks: callbacks)
        XCTAssertEqual(record.status, .cancelled)
        XCTAssertEqual(record.deliveryReport?.archive, .cancelled)
        XCTAssertEqual(record.didWriteBuild, false)
        let restored = try JSONDecoder().decode(BuildRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(restored.deliveryReport, record.deliveryReport)
        XCTAssertEqual(record.buildNumber, "108")
        XCTAssertEqual(record.version, "1.2")
        XCTAssertEqual(record.gitBranch, "")
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("unexpected").path))
        XCTAssertEqual(try Data(contentsOf: app.appendingPathComponent("Info.plist")), data)
    }
}

extension PackagingWorkflowTests {
    func testUnavailableExportDirectoryPreservesSourceAndAllowsRetry() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("original.ipa")
        let folder = root.appendingPathComponent("离线卷")
        let target = folder.appendingPathComponent("export.ipa")
        let bytes = Data("original".utf8)
        try bytes.write(to: source)
        XCTAssertThrowsError(try ManagedArtifactExport.copy(from: source, to: target)) { error in
            XCTAssertEqual(error as? ManagedArtifactExport.ExportError, .destinationUnavailable)
        }
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try ManagedArtifactExport.copy(from: source, to: target)
        XCTAssertEqual(try Data(contentsOf: target), bytes)
        try fm.removeItem(at: source)
        XCTAssertThrowsError(try ManagedArtifactExport.copy(from: source, to: target)) { error in
            XCTAssertFalse(error is ManagedArtifactExport.ExportError)
        }
    }

    func testManualExportPreservesOriginalOnFailureAndSamePath() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Source.ipa")
        let destination = root.appendingPathComponent("Destination.ipa")
        let original = Data("original".utf8)
        try original.write(to: destination)
        XCTAssertThrowsError(try ManagedArtifactExport.copy(from: source, to: destination))
        try ManagedArtifactExport.copy(from: destination, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination), original)
        let replacement = Data("replacement".utf8)
        try replacement.write(to: source)
        try ManagedArtifactExport.copy(from: source, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination), replacement)
        XCTAssertEqual(try Data(contentsOf: source), replacement)
    }
}

extension PackagingWorkflowTests {
    func testConcurrentArtifactCommitNeverOverwrites() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("测试.ipa")
        try Data("original".utf8).write(to: original)
        let results = try await withThrowingTaskGroup(of: URL.self) { group in
            for index in 0..<12 {
                group.addTask {
                    let file = root.appendingPathComponent(UUID().uuidString)
                    try Data([UInt8(index)]).write(to: file)
                    return try ManagedArtifactExport.commit(file, in: root, name: "测试.ipa")
                }
            }
            var files = Set<URL>()
            for try await result in group { files.insert(result) }
            return files
        }
        XCTAssertEqual(results.count, 12)
        XCTAssertEqual(try Set(results.map { try Data(contentsOf: $0) }).count, 12)
        XCTAssertEqual(try Data(contentsOf: original), Data("original".utf8))
        XCTAssertThrowsError(try ManagedArtifactExport.commit(original, in: root, name: "../外部.ipa"))
    }

    func testDeliveryKeepsUnconfirmedRequestsSeparateFromFailure() {
        var report = BuildDeliveryReport()
        report.archive = .succeeded
        report.package = .succeeded
        report.distribution = .unknown
        report.finish(status: .cancelled, stage: .distribute)
        XCTAssertEqual(report.distribution, .unknown)
        XCTAssertEqual(report.package, .succeeded)
        XCTAssertEqual(BuildDeliveryReport.State.result([true, false]), .failed)
        var outcome = DistributionOutcome(profileName: "测试", platform: .pgyer, succeeded: true, message: "")
        for value in ["file:///tmp/a", "https://", "https://user@example.org", "  ", "javascript:alert(0)"] {
            outcome.downloadURL = value
            XCTAssertNil(outcome.installationLink)
        }
        outcome.downloadURL = "https://example.org/app"
        XCTAssertEqual(outcome.installationLink, outcome.downloadURL)
        outcome.succeeded = false
        XCTAssertNil(outcome.installationLink)
    }
}

extension PackagingWorkflowTests {
    func testCancellationStopsScriptIgnoringTermination() async throws {
        let token = ProcessCancellationBox()
        let start = ContinuousClock.now
        let result = await ShellRunner.stream(
            executable: "/bin/zsh",
            arguments: ["-fc", "trap '' TERM; echo ready; SECONDS=0; while (( SECONDS < 8 )); do :; done"],
            cancellationBox: token
        ) { line, _ in
            if line == "ready" { token.cancel() }
        }
        XCTAssertTrue(token.isCancelled)
        XCTAssertFalse(result.succeeded)
        XCTAssertLessThan(start.duration(to: .now), .seconds(5))
    }

    func testReadOnlyDestinationPreservesExistingIPAAndStagingFile() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let destination = root.appendingPathComponent("只读目录")
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)
            try? fm.removeItem(at: root)
        }
        let old = destination.appendingPathComponent("Demo.ipa")
        let staged = root.appendingPathComponent("New.ipa")
        try Data("old".utf8).write(to: old)
        try Data("new".utf8).write(to: staged)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: destination.path)
        XCTAssertThrowsError(try ManagedArtifactExport.commit(staged, in: destination, name: "Demo.ipa"))
        XCTAssertThrowsError(try ManagedArtifactExport.copy(from: staged, to: old))
        XCTAssertEqual(try Data(contentsOf: old), Data("old".utf8))
        XCTAssertEqual(try Data(contentsOf: staged), Data("new".utf8))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: destination.path), ["Demo.ipa"])
    }
}
