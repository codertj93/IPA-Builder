import XCTest
import SwiftUI
import AppKit
@testable import IPABuilder

/// 代码仓库（Git）工作台全链路测试与打包分发闭环回归验证。
final class GitWorkbenchTests: XCTestCase {
    private func makeTempDir(_ prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func git(at dir: URL, _ args: [String]) async {
        let res = await ShellRunner.run(executable: "/usr/bin/git", arguments: args, workingDirectory: dir.path, extraEnv: ["GIT_TERMINAL_PROMPT": "0"])
        XCTAssertTrue(res.succeeded, "git \(args.joined(separator: " ")) failed: \(res.stderr)")
    }

    // MARK: - 1. 纯函数解析单测（Porcelain v1 + Unified Diff + Hunk Patch）

    func testParsePorcelainV1ChangesCoversStagedUnstagedUntrackedRenamedAndConflict() {
        let raw = [
            "M  Sources/App.swift",
            " M Sources/View.swift",
            "MM Sources/Both.swift",
            "A  Sources/New.swift",
            "?? Notes.md",
            "UU Conflict.swift",
            "R  Sources/Renamed.swift\0Sources/OldName.swift"
        ].joined(separator: "\0") + "\0"

        let changes = GitService.parsePorcelainV1Changes(raw)
        XCTAssertEqual(changes.conflicts.map(\.path), ["Conflict.swift"])
        XCTAssertEqual(changes.staged.map(\.path), ["Sources/App.swift", "Sources/Both.swift", "Sources/New.swift", "Sources/Renamed.swift"])
        XCTAssertEqual(changes.unstaged.map(\.path), ["Notes.md", "Sources/Both.swift", "Sources/View.swift"])
        XCTAssertEqual(changes.staged.first(where: { $0.path == "Sources/Renamed.swift" })?.oldPath, "Sources/OldName.swift")
        XCTAssertEqual(changes.unstaged.first(where: { $0.path == "Notes.md" })?.kind, .untracked)
    }

    func testParseUnifiedDiffAndGenerateSingleHunkPatch() {
        let rawDiff = """
        diff --git a/Demo.swift b/Demo.swift
        index 1111111..2222222 100644
        --- a/Demo.swift
        +++ b/Demo.swift
        @@ -1,3 +1,4 @@
         let a = 1
        -let b = 2
        +let b = 20
        +let c = 30
         let d = 4
        @@ -20,2 +21,3 @@
         func hello() {}
        +func world() {}
        """

        let doc = GitService.parseUnifiedDiff(rawDiff, filePath: "Demo.swift", isStaged: false)
        XCTAssertFalse(doc.isBinary)
        XCTAssertEqual(doc.hunks.count, 2)
        XCTAssertEqual(doc.additionsCount, 3)
        XCTAssertEqual(doc.deletionsCount, 1)

        let patch0 = doc.makePatch(forHunkIndex: 0)
        XCTAssertNotNil(patch0)
        XCTAssertTrue(patch0?.contains("@@ -1,3 +1,4 @@") == true)
        XCTAssertFalse(patch0?.contains("func world()") == true)
    }

    // MARK: - 2. 真实临时仓库交互闭环（暂存、Hunk 块级暂存、提交、分支、Stash、Tag、远端 Push/Pull）

    func testFullGitWorkbenchWorkflowAgainstRealBareRemote() async throws {
        let bare = try makeTempDir("git-bare")
        let repo = try makeTempDir("git-repo")
        let peer = try makeTempDir("git-peer")

        await git(at: bare, ["init", "--bare", "-b", "main"])

        // 1. 初始化本地仓库
        let initRes = await GitService.initRepository(at: repo.path, defaultBranch: "main")
        XCTAssertTrue(initRes.succeeded, initRes.message)
        await git(at: repo, ["config", "user.name", "Tester"])
        await git(at: repo, ["config", "user.email", "tester@example.com"])

        // 2. 添加并读取远端
        let addRemoteRes = await GitService.addRemote(at: repo.path, name: "origin", url: bare.path)
        XCTAssertTrue(addRemoteRes.succeeded, addRemoteRes.message)
        let remotes = await GitService.listRemotes(at: repo.path)
        XCTAssertEqual(remotes.count, 1)
        XCTAssertEqual(remotes.first?.name, "origin")

        // 3. 写入文件 → 识别未跟踪 → 暂存 → 提交 → 首次自动绑定上游推送
        let fileA = repo.appendingPathComponent("App.swift")
        let baseLines = (1...30).map { "let line\($0) = \($0)" }.joined(separator: "\n") + "\n"
        try Data(baseLines.utf8).write(to: fileA)

        var changes = await GitService.inspectChanges(at: repo.path)
        XCTAssertEqual(changes.unstaged.count, 1)
        XCTAssertEqual(changes.unstaged.first?.kind, .untracked)

        let stageRes = await GitService.stageFile(at: repo.path, path: "App.swift")
        XCTAssertTrue(stageRes.succeeded)
        let commitRes = await GitService.commit(at: repo.path, summary: "feat: initial app file")
        XCTAssertTrue(commitRes.succeeded, commitRes.message)

        let pushRes = await GitService.pushCurrentBranch(at: repo.path)
        XCTAssertTrue(pushRes.succeeded, pushRes.message)

        // 4. 修改两处相隔较远的行 → 验证 Hunk 块级暂存
        var modifiedLines = (1...30).map { "let line\($0) = \($0)" }
        modifiedLines[1] = "let line2 = 200"
        modifiedLines[27] = "let line28 = 2800"
        try Data((modifiedLines.joined(separator: "\n") + "\n").utf8).write(to: fileA)

        changes = await GitService.inspectChanges(at: repo.path)
        let unstagedItem = try XCTUnwrap(changes.unstaged.first)
        let diffDoc = await GitService.loadFileDiff(at: repo.path, item: unstagedItem)
        XCTAssertEqual(diffDoc.hunks.count, 2)

        let hunk0Patch = try XCTUnwrap(diffDoc.makePatch(forHunkIndex: 0))
        let hunkStageRes = await GitService.applyHunkPatch(at: repo.path, patch: hunk0Patch, reverse: false)
        XCTAssertTrue(hunkStageRes.succeeded, hunkStageRes.message)

        // 仅第 1 个块已暂存，第 2 个块仍在工作区
        let afterHunk = await GitService.inspectChanges(at: repo.path)
        XCTAssertEqual(afterHunk.staged.count, 1)
        XCTAssertEqual(afterHunk.unstaged.count, 1)

        // 5. 创建 Stash 并恢复
        let stashRes = await GitService.createStash(at: repo.path, message: "WIP partial edit", includeUntracked: true)
        XCTAssertTrue(stashRes.succeeded, stashRes.message)
        let stashes = await GitService.listStashes(at: repo.path)
        XCTAssertEqual(stashes.count, 1)
        let popRes = await GitService.applyStash(at: repo.path, ref: stashes[0].ref, pop: true)
        XCTAssertTrue(popRes.succeeded, popRes.message)

        // 提交全部更改并推送
        _ = await GitService.stageAll(at: repo.path)
        let commit2 = await GitService.commit(at: repo.path, summary: "fix: update constants")
        XCTAssertTrue(commit2.succeeded, commit2.message)
        let push2 = await GitService.pushCurrentBranch(at: repo.path)
        XCTAssertTrue(push2.succeeded, push2.message)

        // 6. 新建分支、重命名、合并、删除分支
        let branchRes = await GitService.createBranch(at: repo.path, name: "feature/draft", checkout: true)
        XCTAssertTrue(branchRes.succeeded, branchRes.message)
        let badRename = await GitService.renameCurrentBranch(at: repo.path, to: "bad..name")
        XCTAssertFalse(badRename.succeeded)
        let renameRes = await GitService.renameCurrentBranch(at: repo.path, to: "feature/demo")
        XCTAssertTrue(renameRes.succeeded, renameRes.message)
        let extraFile = repo.appendingPathComponent("Feature.swift")
        try Data("struct Feature {}\n".utf8).write(to: extraFile)
        _ = await GitService.stageAll(at: repo.path)
        _ = await GitService.commit(at: repo.path, summary: "feat: add Feature module")

        let branches = await GitService.listBranches(at: repo.path)
        let mainBranch = try XCTUnwrap(branches.first(where: { !$0.isRemote && $0.name == "main" }))
        let switchBack = await GitService.switchBranch(at: repo.path, target: mainBranch)
        XCTAssertTrue(switchBack.succeeded, switchBack.message)

        let mergeRes = await GitService.mergeBranch(at: repo.path, sourceBranch: "feature/demo")
        XCTAssertTrue(mergeRes.succeeded, mergeRes.message)
        let delRes = await GitService.deleteLocalBranch(at: repo.path, name: "feature/demo")
        XCTAssertTrue(delRes.succeeded, delRes.message)

        // 7. Tag 创建与推送
        let tagRes = await GitService.createTag(at: repo.path, name: "v1.9.0", message: "Release v1.9.0")
        XCTAssertTrue(tagRes.succeeded, tagRes.message)
        let tags = await GitService.listTags(at: repo.path)
        XCTAssertEqual(tags.first?.name, "v1.9.0")
        let pushTagRes = await GitService.pushTag(at: repo.path, name: "v1.9.0")
        XCTAssertTrue(pushTagRes.succeeded, pushTagRes.message)

        // 8. 提交历史 + 详情 + 单文件提交差异 + Amend 预填读取
        let commits = await GitService.listCommits(at: repo.path, limit: 20)
        XCTAssertGreaterThanOrEqual(commits.count, 3)
        let detail = await GitService.loadCommitDetail(at: repo.path, commit: commits[0])
        XCTAssertFalse(detail.files.isEmpty)
        let firstFilePath = try XCTUnwrap(detail.files.first?.path)
        let singleFileDiff = await GitService.loadCommitFileDiff(at: repo.path, commitHash: commits[0].hash, filePath: firstFilePath)
        XCTAssertFalse(singleFileDiff.isEmpty)
        let lastMsg = await GitService.lastCommitMessage(at: repo.path)
        XCTAssertEqual(lastMsg?.summary, commits[0].subject)

        // 9. 另一克隆推送更新，验证安全快进拉取
        let cloneRes = await ShellRunner.run(executable: "/usr/bin/git", arguments: ["clone", "-b", "main", bare.path, peer.path])
        XCTAssertTrue(cloneRes.succeeded)
        await git(at: peer, ["config", "user.name", "Peer"])
        await git(at: peer, ["config", "user.email", "peer@example.com"])
        let peerPush = await GitService.pushCurrentBranch(at: repo.path)
        XCTAssertTrue(peerPush.succeeded)
        let peerPull = await GitService.pullLatest(at: peer.path)
        XCTAssertTrue(peerPull.succeeded, peerPull.message)
    }

    func testUnbornRepositoryAndMergeConflictResolutionWorkflow() async throws {
        let repo = try makeTempDir("git-unborn-conflict")
        let initRes = await GitService.initRepository(at: repo.path, defaultBranch: "main")
        XCTAssertTrue(initRes.succeeded)
        await git(at: repo, ["config", "user.name", "Tester"])
        await git(at: repo, ["config", "user.email", "tester@example.com"])

        // 1. 0 提交仓库（unborn HEAD）：hasCommits == false，且暂存后撤回暂存不因无 HEAD 失败
        let file = repo.appendingPathComponent("Shared.swift")
        try Data("let value = 1\n".utf8).write(to: file)
        let snap0 = await GitService.loadWorkbenchSnapshot(at: repo.path)
        XCTAssertFalse(snap0.hasCommits)

        let stage0 = await GitService.stageFile(at: repo.path, path: "Shared.swift")
        XCTAssertTrue(stage0.succeeded)
        let unstage0 = await GitService.unstageFile(at: repo.path, path: "Shared.swift")
        XCTAssertTrue(unstage0.succeeded, unstage0.message)

        _ = await GitService.stageAll(at: repo.path)
        let firstCommit = await GitService.commit(at: repo.path, summary: "chore: initial")
        XCTAssertTrue(firstCommit.succeeded)
        let snap1 = await GitService.loadWorkbenchSnapshot(at: repo.path)
        XCTAssertTrue(snap1.hasCommits)

        // 2. 构造真实合并冲突并验证 resolveConflict(.theirs)
        let bRes = await GitService.createBranch(at: repo.path, name: "feature/conflict", checkout: true)
        XCTAssertTrue(bRes.succeeded)
        try Data("let value = 200\n".utf8).write(to: file)
        _ = await GitService.stageAll(at: repo.path)
        _ = await GitService.commit(at: repo.path, summary: "feat: branch value 200")

        let branches = await GitService.listBranches(at: repo.path)
        let mainBranch = try XCTUnwrap(branches.first(where: { !$0.isRemote && $0.name == "main" }))
        _ = await GitService.switchBranch(at: repo.path, target: mainBranch)
        try Data("let value = 100\n".utf8).write(to: file)
        _ = await GitService.stageAll(at: repo.path)
        _ = await GitService.commit(at: repo.path, summary: "feat: main value 100")

        let mergeRes = await GitService.mergeBranch(at: repo.path, sourceBranch: "feature/conflict")
        XCTAssertFalse(mergeRes.succeeded)
        let conflictSnap = await GitService.loadWorkbenchSnapshot(at: repo.path)
        XCTAssertTrue(conflictSnap.status.hasOngoingGitOperation)
        XCTAssertEqual(conflictSnap.changes.conflicts.map(\.path), ["Shared.swift"])

        let resolveRes = await GitService.resolveConflict(at: repo.path, path: "Shared.swift", strategy: .theirs)
        XCTAssertTrue(resolveRes.succeeded, resolveRes.message)
        let resolvedText = try String(contentsOf: file, encoding: .utf8)
        XCTAssertEqual(resolvedText, "let value = 200\n")
        let commitResolved = await GitService.commit(at: repo.path, summary: "merge: resolve conflict using theirs")
        XCTAssertTrue(commitResolved.succeeded, commitResolved.message)
    }

    // MARK: - 3. 回归验证：一键打包自动携带勾选的分发渠道、群机器人、邮件与 dSYM（杜绝 v1.8.0 阉割回潮）

    @MainActor
    func testBuildRequestPreservesSelectedDistributionBotsEmailsAndDSYM() {
        let store = AppStore(inMemoryOnly: true)
        store.toolchainInfo.hasXcodebuild = true
        let dist = DistributionProfile(name: "蒲公英内测", platform: .pgyer, isEnabled: true, pgyerAPIKey: "test-key-123456")
        let bot = BotConfig(name: "飞书测试群", platform: .feishu, webhookURL: "https://open.feishu.cn/open-apis/bot/v2/hook/test", isEnabled: true)
        var email = EmailNotificationConfig(name: "测试通知邮件")
        email.isEnabled = true
        email.smtpHost = "smtp.example.com"
        email.smtpPort = 465
        email.securityMode = .sslTLS
        email.senderAddress = "ci@example.com"
        email.smtpUsername = "ci@example.com"
        email.smtpPassword = "secret"
        email.recipients = "qa@example.com"
        store.distributionProfiles = [dist]
        store.botConfigs = [bot]
        store.emailConfigs = [email]

        var proj = IOSProjectRecord(rootPath: "/tmp/demo-app")
        var dsym = DSYMUploadConfig(name: "Bugly", platform: .bugly)
        dsym.isEnabled = true
        dsym.boundProjectID = proj.id
        dsym.boundBundleID = "com.example.demo"
        dsym.buglyAppID = "app-id"
        dsym.buglyAppKey = "app-key"
        store.dsymUploadConfigs = [dsym]

        let team = XcodeDeveloperTeamInfo(teamID: "TEAM123456", teamName: "Demo Team", teamType: "Company/Organization", isFreeProvisioningTeam: false)
        store.localXcodeDeveloperTeams = [team]

        let scan = ProjectScanResult(
            projectRootPath: "/tmp/demo-app",
            iosProjectDirectory: "/tmp/demo-app",
            workspacePath: nil,
            xcodeprojPath: "/tmp/demo-app/DemoApp.xcodeproj",
            projectName: "DemoApp",
            displayName: "DemoApp",
            bundleIdentifier: "com.example.demo",
            marketingVersion: "1.9.0",
            buildNumber: "1",
            deploymentTarget: "16.0",
            swiftVersion: "5.0",
            developmentTeam: "TEAM123456",
            codeSignStyle: "Automatic",
            codeSignIdentity: "",
            provisioningProfileSpecifier: "",
            primarySchemes: ["DemoApp"],
            allSchemes: ["DemoApp"],
            configurations: ["Release"],
            targets: ["DemoApp"],
            matchedXcodeTeam: team,
            xcodeDeveloperTeams: [team],
            availablePackagingTypes: [
                PackagingTypeAvailability(type: .adHoc, recommendedConfiguration: "Release", canPackage: true, isRecommended: true, hasMatchingProfile: true, statusHint: "就绪")
            ],
            activeScheme: "DemoApp",
            activeConfiguration: "Release"
        )
        proj.lastScan = scan
        proj.selectedPackagingType = .adHoc
        proj.selectedScheme = "DemoApp"
        proj.selectedConfiguration = "Release"
        proj.selectedDistributionID = dist.id
        proj.selectedBotIDs = [bot.id]
        proj.selectedEmailIDs = [email.id]
        proj.selectedDSYMUploadIDs = [dsym.id]
        store.projects = [proj]

        var capturedRequest: BuildRequest?
        store.buildRequestInterceptor = { req in
            capturedRequest = req
            return true
        }

        store.startBuild(for: proj.id)

        XCTAssertNotNil(capturedRequest)
        XCTAssertEqual(capturedRequest?.distributions.map(\.id), [dist.id])
        XCTAssertEqual(capturedRequest?.bots.map(\.id), [bot.id])
        XCTAssertEqual(capturedRequest?.emails.map(\.id), [email.id])
        XCTAssertEqual(capturedRequest?.dsymUploadConfigs.map(\.id), [dsym.id])
    }

    // MARK: - 4. 代码仓库视图无崩溃渲染测试

    @MainActor
    func testGitWorkbenchViewRendersWithoutCrashing() {
        let store = AppStore(inMemoryOnly: true)
        var proj = IOSProjectRecord(rootPath: "/tmp/non-git-preview")
        let scan = ProjectScanResult(
            projectRootPath: "/tmp/non-git-preview",
            iosProjectDirectory: "/tmp/non-git-preview",
            workspacePath: nil,
            xcodeprojPath: nil,
            projectName: "DemoApp",
            displayName: "DemoApp",
            bundleIdentifier: "com.example.demo",
            marketingVersion: "1.9.0",
            buildNumber: "1",
            deploymentTarget: "16.0",
            swiftVersion: "5.0",
            developmentTeam: "",
            codeSignStyle: "Automatic",
            codeSignIdentity: "",
            provisioningProfileSpecifier: ""
        )
        proj.lastScan = scan
        store.projects = [proj]
        store.selectedProjectID = proj.id

        let view = GitWorkbenchView(store: store, project: proj)
            .frame(width: 1000, height: 700)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.bounds.width, 1000)
    }

    @MainActor
    func testRenderGitWorkbenchVisualAuditSnapshotsWhenRequested() async throws {
        let outDir = "/tmp/ipabuilder_ui_audit"
        guard FileManager.default.fileExists(atPath: outDir) else { return }

        let repo = try makeTempDir("git-ui-audit")
        _ = await GitService.initRepository(at: repo.path, defaultBranch: "main")
        await git(at: repo, ["config", "user.name", "Developer"])
        await git(at: repo, ["config", "user.email", "dev@example.com"])
        _ = await GitService.addRemote(at: repo.path, name: "origin", url: "https://github.com/example/demo-ios.git")
        try Data("import SwiftUI\n\nstruct AppView: View {\n    var body: some View {\n        Text(\"Hello\")\n    }\n}\n".utf8)
            .write(to: repo.appendingPathComponent("AppView.swift"))
        _ = await GitService.stageAll(at: repo.path)
        _ = await GitService.commit(at: repo.path, summary: "feat: initial iOS workbench")
        _ = await GitService.createBranch(at: repo.path, name: "feature/git-workbench", checkout: false)
        _ = await GitService.createTag(at: repo.path, name: "v1.9.0", message: "Release v1.9.0")

        // 创建一个真实 Stash 条目
        try Data("// Temporary draft\nlet draft = true\n".utf8)
            .write(to: repo.appendingPathComponent("Draft.swift"))
        _ = await GitService.createStash(at: repo.path, message: "登录页表单重构草稿", includeUntracked: true)

        // 制造暂存、未暂存与未跟踪变更，呈现真实丰富的 Diff 视图
        try Data("import SwiftUI\n\nstruct AppView: View {\n    var body: some View {\n        VStack {\n            Text(\"IPA Builder v1.9.0\")\n            Text(\"Native Git Workbench\")\n        }\n    }\n}\n".utf8)
            .write(to: repo.appendingPathComponent("AppView.swift"))
        try Data("// New helper\nstruct GitHelper {}\n".utf8)
            .write(to: repo.appendingPathComponent("GitHelper.swift"))
        try Data("// Staged file\nlet version = \"1.9.0\"\n".utf8)
            .write(to: repo.appendingPathComponent("Version.swift"))
        _ = await GitService.stageFile(at: repo.path, path: "Version.swift")

        let store = AppStore(inMemoryOnly: true)
        var proj = IOSProjectRecord(rootPath: repo.path)
        var scan = ProjectScanResult(
            projectRootPath: repo.path,
            iosProjectDirectory: repo.path,
            workspacePath: nil,
            xcodeprojPath: repo.appendingPathComponent("DemoApp.xcodeproj").path,
            projectName: "DemoApp",
            displayName: "DemoApp",
            bundleIdentifier: "com.example.demo",
            marketingVersion: "1.9.0",
            buildNumber: "19",
            deploymentTarget: "16.0",
            swiftVersion: "5.0",
            developmentTeam: "TEAM123456",
            codeSignStyle: "Automatic",
            codeSignIdentity: "",
            provisioningProfileSpecifier: ""
        )
        scan.gitInfo = GitRepositoryInfo(isGitRepo: true, currentBranch: "main", hasUncommittedChanges: true, modifiedFileCount: 3)
        proj.lastScan = scan
        store.projects = [proj]
        store.selectedProjectID = proj.id
        store.selectedTab = .gitRepository

        // 渲染全部 4 个 Git 子视图（分支与远端 / 提交历史 / 贮藏与标签 / 变更与提交）
        let subTabConfigs: [(String, GitWorkbenchView.SubTab, AppThemeMode, CGSize)] = [
            ("git_sub_changes_dark_1060", .changes, .dark, CGSize(width: 1060, height: 740)),
            ("git_sub_branches_dark_1280", .branches, .dark, CGSize(width: 1280, height: 820)),
            ("git_sub_history_light_1280", .history, .light, CGSize(width: 1280, height: 820)),
            ("git_sub_stash_tags_dark_1280", .stashAndTags, .dark, CGSize(width: 1280, height: 820))
        ]
        for (name, subTab, mode, size) in subTabConfigs {
            store.themeMode = mode
            let root = ZStack {
                WindowBackdropView(
                    style: store.backdropStyle,
                    intensity: store.glassIntensity,
                    accentPalette: store.accentPalette,
                    customImagePath: store.customBackdropPath,
                    isFlowAnimated: false,
                    resolvedColorScheme: mode == .dark ? .dark : .light
                )
                GitWorkbenchView(store: store, project: proj, initialSubTab: subTab)
            }
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, mode == .dark ? .dark : .light)
            let host = NSHostingView(rootView: root)
            host.appearance = NSAppearance(named: mode == .dark ? .darkAqua : .aqua)
            host.frame = NSRect(origin: .zero, size: size)
            let win = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            win.appearance = host.appearance
            win.contentView = host
            win.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(750))
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try png.write(to: URL(fileURLWithPath: "\(outDir)/\(name).png"))
                }
            }
            win.orderOut(nil)
        }
    }
}
