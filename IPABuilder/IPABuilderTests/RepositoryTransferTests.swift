import XCTest
@testable import IPABuilder

@MainActor
final class RepositoryTransferTests: XCTestCase {
    func testTransientEditAndBaselineLock() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: base) }
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        let file = base.appendingPathComponent("input")
        try Data("A".utf8).write(to: file)
        let monitor = ArchiveInputMonitor(root: base.path)
        XCTAssertTrue(monitor.complete)
        try Data("B".utf8).write(to: file)
        try Data("A".utf8).write(to: file)
        XCTAssertTrue(monitor.changed())
        let first = UUID(), rollback = UUID(), last = UUID()
        var state = DeliveryBaseline()
        state.accept(record: first, sequence: 1, forward: nil, trusted: true)
        state.accept(record: rollback, sequence: 2, forward: false, trusted: true)
        state = try JSONDecoder().decode(DeliveryBaseline.self, from: JSONEncoder().encode(state))
        state.accept(record: last, sequence: 3, forward: true, trusted: true)
        state.accept(record: first, sequence: 1, forward: true, trusted: true)
        XCTAssertTrue(state.requiresReview)
        XCTAssertEqual(state.comparisonRecord, first)
        XCTAssertEqual(state.latestRecord, last)
        XCTAssertThrowsError(try state.review(record: last, expectedRevision: 2, trusted: true))
        try state.review(record: last, expectedRevision: 3, trusted: true)
        XCTAssertEqual(state.comparisonRecord, last)
    }

    func testGroupAvailabilityRequiresMembershipAndCorrectTrack() throws {
        let raw = """
        {"data":{"id":"fixture","attributes":{"processingState":"VALID","expired":false,"expirationDate":"2030-01-01T00:00:00Z","usesNonExemptEncryption":false}},"included":[{"type":"buildBetaDetails","attributes":{"internalBuildState":"IN_BETA_TESTING","externalBuildState":"WAITING_FOR_BETA_REVIEW"}}]}
        """
        let response = try JSONDecoder().decode(AppStoreConnectAPIService.GroupBuildResponse.self, from: Data(raw.utf8))
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(response.status(internalGroup: true, linked: true, now: date), "可测试")
        XCTAssertNotEqual(response.status(internalGroup: false, linked: true, now: date), "可测试")
        XCTAssertNotEqual(response.status(internalGroup: true, linked: false, now: date), "可测试")
        XCTAssertNotEqual(response.status(internalGroup: true, linked: true, now: .distantFuture), "可测试")
    }

    func testEmptyRemoteAndContainerSelection() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let source = base.appendingPathComponent("empty.git")
        let root = base.appendingPathComponent("clone")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        _ = try await RepositorySession.run(base.path, ["init", "--bare", "--template=", source.path])
        try await RepositorySession.initialize(root, name: "main", remote: source.path)
        let empty = try await ProjectScanner.importCandidates(in: root)
        XCTAssertTrue(empty.isEmpty)
        for name in ["App/App.xcodeproj", "Kit/Kit.xcworkspace"] {
            try fm.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let choices = try await ProjectScanner.importCandidates(in: root)
        XCTAssertEqual(Set(choices.map(\.name)), ["App.xcodeproj", "Kit.xcworkspace"])
        try fm.createSymbolicLink(at: root.appendingPathComponent("Outside.xcodeproj"), withDestinationURL: source)
        do {
            _ = try await ProjectScanner.importCandidates(in: root)
            XCTFail("不得导入仓库外的容器")
        } catch { XCTAssertTrue(error is RepositoryIssue) }
    }

    func testTransferAndConflict() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: base) }
        let root = base.appendingPathComponent("work")
        let remote = base.appendingPathComponent("bare")
        let file = root.appendingPathComponent("data")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try await RepositorySession.initialize(root, name: "main", remote: nil)
        let repo = try await RepositorySession.open(root.path)
        _ = try await repo.git(["init", "--bare", remote.path])
        _ = try await repo.perform(.localName, value: "Fixture") { _ in true }
        _ = try await repo.perform(.localEmail, value: "fixture@example.invalid") { _ in true }
        func commit(_ value: String) async throws -> String {
            try Data((value + "\n").utf8).write(to: file)
            _ = try await repo.git(["add", "data"])
            _ = try await repo.git(["commit", "-m", value])
            return try await repo.git(["rev-parse", "HEAD"])
        }
        let wrong = base.appendingPathComponent("wrong")
        _ = try await repo.git(["init", "--bare", wrong.path])
        let a = try await commit("base")
        let linkedPath = base.appendingPathComponent("linked")
        _ = try await repo.git(["worktree", "add", "-b", "linked", linkedPath.path])
        let linked = try await RepositorySession.open(linkedPath.path)
        let pending = PendingCommitReview(directory: repo.directory, branch: "refs/heads/main", plan: "fixture", observed: a)
        let marker = try repo.journal(base, category: "commit")
        try JSONEncoder().encode(pending).write(to: marker)
        do {
            _ = try await linked.perform(.inspectCommit, value: "", recovery: base) { _ in true }
            XCTFail("另一工作树不得解锁")
        } catch { XCTAssertTrue(fm.fileExists(atPath: marker.path)) }
        _ = try await repo.perform(.inspectCommit, value: "", recovery: base) { _ in true }
        XCTAssertFalse(fm.fileExists(atPath: marker.path))
        _ = try await linked.git(["switch", "--detach"])
        _ = try await linked.snapshot()
        _ = try await repo.perform(.annotatedTag, value: "v1 说明") { _ in true }
        _ = try await repo.perform(.deleteTag, value: "v1") { _ in true }
        _ = try await repo.perform(.addRemote, value: "origin " + remote.path) { _ in true }
        let heads = try await repo.perform(.testRemote, value: "origin") { _ in true }
        XCTAssertTrue(heads.isEmpty)
        _ = try await repo.perform(.addRemote, value: "temp " + remote.path) { _ in true }
        _ = try await repo.perform(.editRemote, value: "temp " + wrong.path) { _ in true }
        _ = try await repo.perform(.staleRemote, value: "temp") { _ in true }
        _ = try await repo.perform(.removeRemote, value: "temp") { _ in true }
        let remaining = try await repo.perform(.remotes, value: "") { _ in false }
        XCTAssertEqual(remaining, "origin")
        _ = try await repo.git(["remote", "set-url", "--push", "origin", remote.path])
        _ = try await repo.git(["config", "url." + wrong.path + ".pushInsteadOf", remote.path])
        let before = try await repo.git(["push", "--dry-run", "--porcelain", remote.path, "HEAD:refs/heads/main"])
        XCTAssertTrue(before.contains(wrong.path))
        let config = URL(fileURLWithPath: repo.common).appendingPathComponent("config")
        let savedConfig = try Data(contentsOf: config)
        do {
            _ = try await repo.perform(.firstPush, value: "origin", recovery: base) { details in
                if details.contains("受控 SSH") {
                    let extra = "\n[remote \"origin\"]\n\tpushurl = \(wrong.path)\n"
                    do { try (savedConfig + Data(extra.utf8)).write(to: config, options: .atomic) }
                    catch { XCTFail(error.localizedDescription); return false }
                }
                return true
            }
            XCTFail("审批后远端变化应拒绝")
        } catch { XCTAssertTrue(error is RepositoryIssue) }
        try savedConfig.write(to: config, options: .atomic)
        let unchanged = try await repo.remoteValue(remote.path, "refs/heads/main")
        XCTAssertNil(unchanged)
        _ = try await repo.perform(.firstPush, value: "origin", recovery: base) { _ in true }
        _ = try await repo.git(["config", "branch.main.remote", "origin"])
        _ = try await repo.git(["config", "branch.main.merge", "refs/heads/main"])
        _ = try await repo.perform(.push, value: "", recovery: base) { _ in true }
        let b = try await commit("second")
        _ = try await repo.perform(.push, value: "", recovery: base) { _ in true }
        let actual = try await repo.remoteValue(remote.path, "refs/heads/main")
        XCTAssertEqual(actual, b)
        let unintended = try await repo.remoteValue(wrong.path, "refs/heads/main")
        XCTAssertNil(unintended)
        let c = try await commit("third")
        for pair in [(a, c), (b, a)] {
            let attempt = RepositoryTransfer(id: UUID(), endpoint: remote.path, destination: "refs/heads/main", expected: pair.0, source: pair.1)
            do { _ = try await IsolatedGitTransport.run(endpoint: remote.path, arguments: attempt.arguments, source: repo); XCTFail("应拒绝旧值漂移或非快进") }
            catch { XCTAssertTrue(error is RepositoryIssue) }
        }
        let unknown = RepositoryTransfer(id: UUID(), endpoint: remote.path, destination: "refs/heads/main", expected: a, source: b)
        try JSONEncoder().encode(unknown).write(to: repo.journal(base, category: "push"))
        let check = try await repo.perform(.push, value: "", recovery: base) { _ in XCTFail("禁止重放"); return false }
        XCTAssertTrue(check.contains("目标已达"))
        let pendingPush = try JSONDecoder().decode(RepositoryTransfer.self, from: Data(contentsOf: repo.journal(base, category: "push")))
        XCTAssertEqual(pendingPush.id, unknown.id)
        XCTAssertEqual(pendingPush.latestCheck?.value, b)
        XCTAssertEqual(pendingPush.latestCheck?.readable, true)
        _ = try await repo.git(["checkout", "-b", "other", a])
        let other = try await commit("side")
        _ = try await repo.git(["checkout", "main"])
        do { _ = try await repo.perform(.merge, value: other, recovery: base) { _ in true }; XCTFail("预期冲突") }
        catch { XCTAssertTrue(error is RepositoryIssue) }
        let stages = try await repo.perform(.stages, value: "data") { _ in false }
        XCTAssertTrue(stages.contains("阶段 3"))
        let sequence = try repo.journal(base, category: "sequence" + repo.directory)
        let origin = try JSONDecoder().decode(ConflictOrigin.self, from: Data(contentsOf: sequence))
        XCTAssertEqual(try origin.currentGeneration(), origin.generation)
        let edits = Data("edited".utf8)
        try edits.write(to: file)
        _ = try await repo.git(["add", "data"])
        let result = try await repo.perform(.abort, value: "", recovery: base) { _ in true }
        let saved = try XCTUnwrap(result.components(separatedBy: "：").last)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: saved + "/work/data")), edits)
        XCTAssertEqual(try Data(contentsOf: file), Data("third\n".utf8))
        do {
            _ = try await repo.perform(.revert, value: b, recovery: base) { _ in true }
            XCTFail("预期反向应用冲突")
        } catch { XCTAssertTrue(error is RepositoryIssue) }
        try Data("resolved\n".utf8).write(to: file)
        _ = try await repo.perform(.add, value: "data", recovery: base) { _ in true }
        _ = try await repo.perform(.commit, value: "resolve revert", recovery: base) { _ in true }
        let message = try await repo.git(["log", "-1", "--format=%s"])
        XCTAssertEqual(message, "resolve revert")
        XCTAssertFalse(fm.fileExists(atPath: repo.directory + "/REVERT_HEAD"))
        try Data("first".utf8).write(to: file)
        _ = try await repo.perform(.stash, value: "first") { _ in true }
        let entry = try await repo.git(["rev-parse", "refs/stash"])
        try Data("second".utf8).write(to: file)
        _ = try await repo.perform(.stash, value: "second") { _ in true }
        let retained = try await repo.git(["rev-parse", "refs/stash"])
        _ = try await repo.perform(.dropStash, value: entry) { $0.contains("stash@{1}") }
        let list = try await repo.git(["stash", "list", "--format=%H"])
        XCTAssertEqual(list, retained)
        _ = try await repo.git(["merge", "--no-ff", "-s", "ours", "other", "-m", "merge"])
        let merge = try await repo.git(["rev-parse", "HEAD"])
        do {
            _ = try await repo.perform(.revert, value: merge, block: 3, recovery: base) { _ in true }
            XCTFail("不应接受第三父提交")
        } catch { XCTAssertTrue(error is RepositoryIssue) }
        _ = try await repo.perform(.revert, value: merge, block: 2, recovery: base) { $0.contains(other) }
        XCTAssertEqual(try Data(contentsOf: file), Data("side\n".utf8))
    }

    func testCloneNonEmptyRemoteLowSpaceAndRestrictedCleanup() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let originWork = base.appendingPathComponent("origin-work")
        let bare = base.appendingPathComponent("origin.git")
        let lowSpaceDir = base.appendingPathComponent("low-space")
        let declinedDir = base.appendingPathComponent("declined")
        let trustedDir = base.appendingPathComponent("trusted")
        for dir in [originWork, lowSpaceDir, declinedDir, trustedDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        defer { try? fm.removeItem(at: base) }
        try await RepositorySession.initialize(originWork, name: "main", remote: nil)
        let originRepo = try await RepositorySession.open(originWork.path)
        try Data("hello\n".utf8).write(to: originWork.appendingPathComponent("README.md"))
        _ = try await originRepo.git(["add", "README.md"])
        _ = try await originRepo.git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-m", "initial"])
        let headOID = try await originRepo.git(["rev-parse", "HEAD"])
        _ = try await RepositorySession.run(base.path, ["init", "--bare", "--template=", bare.path])
        _ = try await originRepo.git(["push", bare.path, "HEAD:refs/heads/main"])

        // 1. 低磁盘空间必须阻止初始化/克隆
        do {
            try await RepositorySession.initialize(lowSpaceDir, name: "main", remote: bare.path, capacity: 1024) { _ in true }
            XCTFail("低磁盘空间不应允许克隆")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("空间不足"))
        }

        // 2. 拒绝信任时不污染目标目录（克隆在独占 0700 暂存目录执行），且受限清理仅移除暂存目录，绝不触碰目标目录中并发新建的用户文件
        let cloneTracker = RepositoryImportTracker()
        let userFile = declinedDir.appendingPathComponent("user-note.txt")
        do {
            try await RepositorySession.initialize(declinedDir, name: "main", remote: bare.path, tracker: cloneTracker) { details in
                XCTAssertTrue(details.contains(headOID))
                // B1 反例 (a)：等待信任确认期间，用户在目标目录并发新建文件
                try? Data("keep-user-file".utf8).write(to: userFile)
                return false
            }
            XCTFail("拒绝信任不应检出")
        } catch {
            XCTAssertFalse(fm.fileExists(atPath: declinedDir.appendingPathComponent(".git").path), "克隆信任前绝不得向用户目标目录写入 .git")
            XCTAssertFalse(fm.fileExists(atPath: declinedDir.appendingPathComponent("README.md").path))
        }
        let stageEntry = try XCTUnwrap(cloneTracker.entries.first)
        XCTAssertEqual(stageEntry.scope, .exclusiveCloneStagingDirectory)
        let stageMode = (try fm.attributesOfItem(atPath: stageEntry.targetPath)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(stageMode, 0o700, "独占克隆暂存目录必须强制 0700 权限")
        XCTAssertTrue(fm.fileExists(atPath: URL(fileURLWithPath: stageEntry.targetPath).appendingPathComponent(".git").path))

        let removed = await AppStore.offerRestrictedImportCleanup(
            tracker: cloneTracker,
            confirm: { $0.contains(stageEntry.displayName) }
        )
        XCTAssertEqual(removed, [stageEntry.displayName])
        XCTAssertFalse(fm.fileExists(atPath: stageEntry.targetPath), "确认后应清理独占暂存目录")
        XCTAssertTrue(fm.fileExists(atPath: userFile.path), "B1: 受限清理绝不能误删导入期间用户在目标目录新建的文件")
        XCTAssertEqual(try String(contentsOf: userFile, encoding: .utf8), "keep-user-file")

        // 3. 确认信任后安全检出非空远端
        try await RepositorySession.initialize(trustedDir, name: "main", remote: bare.path) { details in
            details.contains(headOID)
        }
        XCTAssertEqual(try String(contentsOf: trustedDir.appendingPathComponent("README.md"), encoding: .utf8), "hello\n")

        // 4. B1 完整反例矩阵：
        // (a) git init 期间/之后目标目录出现用户文件 user-note.txt，受限清理仅清理本次创建的 .git，绝不误删 user-note.txt
        let initDir = base.appendingPathComponent("init-with-user-file")
        try fm.createDirectory(at: initDir, withIntermediateDirectories: true)
        let initTracker = RepositoryImportTracker()
        try await RepositorySession.initialize(initDir, name: "main", remote: nil, tracker: initTracker)
        let initUserFile = initDir.appendingPathComponent("user-note.txt")
        try Data("precious-notes".utf8).write(to: initUserFile)
        let initRemoved = await AppStore.offerRestrictedImportCleanup(
            tracker: initTracker,
            confirm: { $0.contains(".git") && !$0.contains("user-note.txt") }
        )
        XCTAssertEqual(initRemoved, [".git"])
        XCTAssertFalse(fm.fileExists(atPath: initDir.appendingPathComponent(".git").path))
        XCTAssertTrue(fm.fileExists(atPath: initUserFile.path))
        XCTAssertEqual(try String(contentsOf: initUserFile, encoding: .utf8), "precious-notes")

        // (b) 确认清理前用户修改了临时内容（如在 .git 或暂存目录写入编辑），必须拒绝删除并保留现场
        let editedDir = base.appendingPathComponent("init-edited")
        try fm.createDirectory(at: editedDir, withIntermediateDirectories: true)
        let editedTracker = RepositoryImportTracker()
        try await RepositorySession.initialize(editedDir, name: "main", remote: nil, tracker: editedTracker)
        let editedNote = editedDir.appendingPathComponent(".git/USER_EDIT")
        try Data("edited-before-confirm".utf8).write(to: editedNote)
        var confirmCalledForEdited = false
        let editedRemoved = await AppStore.offerRestrictedImportCleanup(
            tracker: editedTracker,
            confirm: { _ in confirmCalledForEdited = true; return true }
        )
        XCTAssertFalse(confirmCalledForEdited, "摘要已变化时不应再将其列入可清理清单")
        XCTAssertTrue(editedRemoved.isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: editedNote.path))

        // (b2) 确认回调期间用户修改了临时内容，二次复核必须中止删除并保留现场
        let raceEditDir = base.appendingPathComponent("init-race-edit")
        try fm.createDirectory(at: raceEditDir, withIntermediateDirectories: true)
        let raceTracker = RepositoryImportTracker()
        try await RepositorySession.initialize(raceEditDir, name: "main", remote: nil, tracker: raceTracker)
        let raceNote = raceEditDir.appendingPathComponent(".git/RACE_EDIT")
        do {
            _ = try await RepositorySession.cleanupUntouchedImport(entries: raceTracker.entries) { _ in
                try? Data("edited-during-confirm".utf8).write(to: raceNote)
                return true
            }
            XCTFail("确认后发现临时内容被修改必须拒绝删除")
        } catch {
            XCTAssertTrue(fm.fileExists(atPath: raceNote.path))
        }

        // (c) 首次目录枚举失败（目标目录不可读 chmod 000）必须 fail-closed 保留现场不误删
        let unreadableDir = base.appendingPathComponent("unreadable-dest")
        try fm.createDirectory(at: unreadableDir, withIntermediateDirectories: true)
        let hiddenFile = unreadableDir.appendingPathComponent("keep-inside.txt")
        try Data("secret-keep".utf8).write(to: hiddenFile)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadableDir.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: unreadableDir.path) }
        let failClosedTracker = RepositoryImportTracker()
        do {
            try await RepositorySession.initialize(unreadableDir, name: "main", remote: bare.path, tracker: failClosedTracker) { _ in true }
            XCTFail("目录无法枚举时必须 fail-closed 拒绝克隆")
        } catch {
            XCTAssertTrue(failClosedTracker.entries.isEmpty, "前置枚举失败绝不能记录任何清理条目")
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: unreadableDir.path)
        XCTAssertTrue(fm.fileExists(atPath: hiddenFile.path))

        // (d) 目标目录或 .git 条目被替换（不同 inode，即使内容一致）必须拒绝删除
        let replacedDir = base.appendingPathComponent("replaced-dest")
        let decoyDir = base.appendingPathComponent("replaced-decoy")
        try fm.createDirectory(at: replacedDir, withIntermediateDirectories: true)
        let replacedTracker = RepositoryImportTracker()
        try await RepositorySession.initialize(replacedDir, name: "main", remote: nil, tracker: replacedTracker)
        try fm.copyItem(at: replacedDir, to: decoyDir)
        let backupOrig = base.appendingPathComponent("replaced-orig")
        try fm.moveItem(at: replacedDir, to: backupOrig)
        try fm.moveItem(at: decoyDir, to: replacedDir)
        let replacedRemoved = await AppStore.offerRestrictedImportCleanup(
            tracker: replacedTracker,
            confirm: { _ in true }
        )
        XCTAssertTrue(replacedRemoved.isEmpty, "目标目录被替换为不同 inode 时必须拒绝删除")
        XCTAssertTrue(fm.fileExists(atPath: replacedDir.appendingPathComponent(".git").path))

        // (d2) .git 被替换为指向其他目录的符号链接时必须拒绝删除
        let symParent = base.appendingPathComponent("symlink-dest")
        let victimDir = base.appendingPathComponent("victim-dir")
        try fm.createDirectory(at: symParent, withIntermediateDirectories: true)
        try fm.createDirectory(at: victimDir, withIntermediateDirectories: true)
        let victimFile = victimDir.appendingPathComponent("important.txt")
        try Data("do-not-delete".utf8).write(to: victimFile)
        let symTracker = RepositoryImportTracker()
        try await RepositorySession.initialize(symParent, name: "main", remote: nil, tracker: symTracker)
        try fm.removeItem(at: symParent.appendingPathComponent(".git"))
        try fm.createSymbolicLink(at: symParent.appendingPathComponent(".git"), withDestinationURL: victimDir)
        let symRemoved = await AppStore.offerRestrictedImportCleanup(
            tracker: symTracker,
            confirm: { _ in true }
        )
        XCTAssertTrue(symRemoved.isEmpty, ".git 被替换为符号链接时必须拒绝删除")
        XCTAssertTrue(fm.fileExists(atPath: victimFile.path))

        // 5. B1 确定性同步点反例（零固定 sleep）：彻底验证 renameatx_np(..., RENAME_EXCL) 原子发布杜绝 TOCTOU 误删与越界写入
        // (e) 检查通过后、原子发布前，外部并发写入者插入独立 .git（含 independent-note 与 config.lock）
        let toctouDir = base.appendingPathComponent("toctou-git-race")
        try fm.createDirectory(at: toctouDir, withIntermediateDirectories: true)
        let toctouUserNote = toctouDir.appendingPathComponent("user-note.txt")
        let toctouGit = toctouDir.appendingPathComponent(".git")
        let toctouIndependent = toctouGit.appendingPathComponent("independent-note")
        let toctouLock = toctouGit.appendingPathComponent("config.lock")
        let toctouTracker = RepositoryImportTracker()
        RepositorySession.beforeAtomicPublishHook = { dest in
            guard dest.path == toctouDir.path else { return }
            try? FileManager.default.createDirectory(at: toctouGit, withIntermediateDirectories: true)
            try? Data("top-level-user".utf8).write(to: toctouUserNote)
            try? Data("independent-keep".utf8).write(to: toctouIndependent)
            try? Data("external-lock".utf8).write(to: toctouLock)
        }
        defer { RepositorySession.beforeAtomicPublishHook = nil }
        do {
            try await RepositorySession.initialize(toctouDir, name: "main", remote: nil, tracker: toctouTracker)
            XCTFail("并发插入 .git 后原子发布必须以 EEXIST 失败")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains(".git"))
        }
        RepositorySession.beforeAtomicPublishHook = nil
        let toctouStage = try XCTUnwrap(toctouTracker.entries.first)
        XCTAssertEqual(toctouStage.scope, .exclusiveCloneStagingDirectory, "失败后清理清单只能包含本次独占暂存目录，绝不能认领外部 .git")
        let toctouCleaned = await AppStore.offerRestrictedImportCleanup(tracker: toctouTracker, confirm: { _ in true })
        XCTAssertEqual(toctouCleaned, [toctouStage.displayName])
        XCTAssertFalse(fm.fileExists(atPath: toctouStage.targetPath))
        XCTAssertTrue(fm.fileExists(atPath: toctouUserNote.path))
        XCTAssertEqual(try String(contentsOf: toctouIndependent, encoding: .utf8), "independent-keep")
        XCTAssertEqual(try String(contentsOf: toctouLock, encoding: .utf8), "external-lock")

        // (f) 检查通过后、原子发布前，外部并发写入者插入 .git -> outsideDir 符号链接，必须原子拒绝且 outsideDir 零写入
        let symRaceDir = base.appendingPathComponent("toctou-symlink-race")
        let outsideDir = base.appendingPathComponent("outside-untouched")
        try fm.createDirectory(at: symRaceDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        let symRaceTracker = RepositoryImportTracker()
        RepositorySession.beforeAtomicPublishHook = { dest in
            guard dest.path == symRaceDir.path else { return }
            try? FileManager.default.createSymbolicLink(
                at: symRaceDir.appendingPathComponent(".git"),
                withDestinationURL: outsideDir
            )
        }
        do {
            try await RepositorySession.initialize(symRaceDir, name: "main", remote: nil, tracker: symRaceTracker)
            XCTFail("并发插入 .git 符号链接后原子发布必须失败")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains(".git"))
        }
        RepositorySession.beforeAtomicPublishHook = nil
        XCTAssertTrue((try fm.contentsOfDirectory(atPath: outsideDir.path)).isEmpty, "outsideDir 绝不能被写入任何 HEAD/config/objects/refs")
        let symRaceStage = try XCTUnwrap(symRaceTracker.entries.first)
        XCTAssertEqual(symRaceStage.scope, .exclusiveCloneStagingDirectory)
        let symRaceCleaned = await AppStore.offerRestrictedImportCleanup(tracker: symRaceTracker, confirm: { _ in true })
        XCTAssertEqual(symRaceCleaned, [symRaceStage.displayName])
        XCTAssertFalse(fm.fileExists(atPath: symRaceStage.targetPath))
        XCTAssertTrue((try fm.contentsOfDirectory(atPath: outsideDir.path)).isEmpty)

        // (g) 非空克隆中途冲突确定性反例（零固定 sleep）：首项 aaa/ 迁入目标后，用户在 target/aaa/ 新建 user-note.txt
        // 并原地修改 target/aaa/existing.txt，同时并发创建 target/.git 触发末项冲突；
        // 严禁把已暴露的 target/aaa/ 移回暂存区或清理，无论拒绝还是确认受限清理，用户文件与编辑均 100% 原位完好保留。
        let multiOrigin = base.appendingPathComponent("multi-origin")
        let multiBare = base.appendingPathComponent("multi-remote.git")
        let partialCloneDest = base.appendingPathComponent("partial-clone-dest")
        try fm.createDirectory(at: multiOrigin.appendingPathComponent("aaa"), withIntermediateDirectories: true)
        try fm.createDirectory(at: partialCloneDest, withIntermediateDirectories: true)
        try await RepositorySession.initialize(multiOrigin, name: "main", remote: nil)
        let multiRepo = try await RepositorySession.open(multiOrigin.path)
        try Data("original-content\n".utf8).write(to: multiOrigin.appendingPathComponent("aaa/existing.txt"))
        try Data("tail-file\n".utf8).write(to: multiOrigin.appendingPathComponent("zzz.txt"))
        _ = try await multiRepo.git(["add", "aaa/existing.txt", "zzz.txt"])
        _ = try await multiRepo.git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-m", "multi"])
        _ = try await RepositorySession.run(base.path, ["init", "--bare", "--template=", multiBare.path])
        _ = try await multiRepo.git(["push", multiBare.path, "HEAD:refs/heads/main"])

        let partialTracker = RepositoryImportTracker()
        let midUserNote = partialCloneDest.appendingPathComponent("aaa/user-note.txt")
        let midEditedFile = partialCloneDest.appendingPathComponent("aaa/existing.txt")
        let midExternalGit = partialCloneDest.appendingPathComponent(".git")
        let midExternalMarker = midExternalGit.appendingPathComponent("external-keep")
        RepositorySession.afterEachCloneItemPublishedHook = { dest, publishedItem in
            guard dest.path == partialCloneDest.path, publishedItem == "aaa" else { return }
            try? Data("user-created-mid-publish".utf8).write(to: midUserNote)
            try? Data("user-edited-in-place".utf8).write(to: midEditedFile)
            try? FileManager.default.createDirectory(at: midExternalGit, withIntermediateDirectories: true)
            try? Data("external-git-keep".utf8).write(to: midExternalMarker)
        }
        defer { RepositorySession.afterEachCloneItemPublishedHook = nil }

        do {
            try await RepositorySession.initialize(partialCloneDest, name: "main", remote: multiBare.path, tracker: partialTracker) { _ in true }
            XCTFail("末项 .git 冲突必须中止迁入")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("aaa"), "错误文案必须如实告知已迁入条目已保留")
            XCTAssertFalse(error.localizedDescription.contains("目标目录未改动"), "已有条目迁入后严禁误称目标目录未改动")
        }
        RepositorySession.afterEachCloneItemPublishedHook = nil

        let partialStage = try XCTUnwrap(partialTracker.entries.first)
        XCTAssertEqual(partialStage.scope, .exclusiveCloneStagingDirectory)
        XCTAssertTrue(partialStage.publishedToDestination.contains("aaa"))
        XCTAssertFalse(fm.fileExists(atPath: URL(fileURLWithPath: partialStage.targetPath).appendingPathComponent("aaa").path), "已暴露目录绝不能被移回暂存区")
        XCTAssertEqual(try String(contentsOf: midUserNote, encoding: .utf8), "user-created-mid-publish")
        XCTAssertEqual(try String(contentsOf: midEditedFile, encoding: .utf8), "user-edited-in-place")
        XCTAssertEqual(try String(contentsOf: midExternalMarker, encoding: .utf8), "external-git-keep")

        // 拒绝清理时：文案必须准确提示部分条目已原位保留（不含“目标目录未改动”），目标与暂存均保持原状
        var observedPrompt = ""
        let partialDeclined = await AppStore.offerRestrictedImportCleanup(tracker: partialTracker) { details in
            observedPrompt = details
            return false
        }
        XCTAssertTrue(partialDeclined.isEmpty)
        XCTAssertTrue(observedPrompt.contains("aaa"))
        XCTAssertTrue(observedPrompt.contains("不会清理"))
        XCTAssertFalse(observedPrompt.contains("目标目录未改动"))
        XCTAssertTrue(fm.fileExists(atPath: partialStage.targetPath))
        XCTAssertEqual(try String(contentsOf: midUserNote, encoding: .utf8), "user-created-mid-publish")
        XCTAssertEqual(try String(contentsOf: midEditedFile, encoding: .utf8), "user-edited-in-place")

        // 显式确认受限清理后：仅清理从未暴露的剩余暂存目录，target/aaa 下的用户新建与原地编辑及外部 .git 100% 原位完好
        let partialCleaned = await AppStore.offerRestrictedImportCleanup(tracker: partialTracker) { details in
            details.contains(partialStage.displayName) && !details.contains("目标目录未改动")
        }
        XCTAssertEqual(partialCleaned, [partialStage.displayName])
        XCTAssertFalse(fm.fileExists(atPath: partialStage.targetPath))
        XCTAssertEqual(try String(contentsOf: midUserNote, encoding: .utf8), "user-created-mid-publish")
        XCTAssertEqual(try String(contentsOf: midEditedFile, encoding: .utf8), "user-edited-in-place")
        XCTAssertEqual(try String(contentsOf: midExternalMarker, encoding: .utf8), "external-git-keep")
    }

    func testWorktreeOccupiedSwitchMirrorYesPushAndMissingIdentity() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let mainWork = base.appendingPathComponent("main")
        let linkedWork = base.appendingPathComponent("linked")
        let bare = base.appendingPathComponent("remote.git")
        try fm.createDirectory(at: mainWork, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        try await RepositorySession.initialize(mainWork, name: "main", remote: nil)
        let repo = try await RepositorySession.open(mainWork.path)
        let file = mainWork.appendingPathComponent("App.swift")
        try Data("v1\n".utf8).write(to: file)
        _ = try await repo.git(["add", "App.swift"])

        // 1. 缺提交身份时给出明确可操作提示（显式清空本仓身份，确保即使宿主存在 ~/.gitconfig 也确定性触发）
        _ = try await repo.git(["config", "--local", "user.name", ""])
        _ = try await repo.git(["config", "--local", "user.email", ""])
        do {
            _ = try await repo.perform(.commit, value: "no identity", recovery: base) { _ in true }
            XCTFail("缺少身份不应提交")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("提交身份"))
        }

        _ = try await repo.perform(.localName, value: "Fixture") { _ in true }
        _ = try await repo.perform(.localEmail, value: "fixture@example.invalid") { _ in true }
        _ = try await repo.perform(.commit, value: "base\n", recovery: base) { _ in true }
        let head = try await repo.git(["rev-parse", "HEAD"])
        _ = try await repo.git(["worktree", "add", "-b", "feature/occupied", linkedWork.path, head])

        // 2. 切换至另一工作树占用的分支必须被明确拒绝
        let branches = await GitService.listBranches(at: mainWork.path)
        let occupied = try XCTUnwrap(branches.first { $0.name == "feature/occupied" })
        let switchRes = await GitService.switchBranch(at: mainWork.path, target: occupied, stashFirst: false) { _ in true }
        XCTAssertFalse(switchRes.succeeded)
        XCTAssertTrue(switchRes.message.contains("工作树占用"))

        // 3. remote.origin.mirror = yes（非字面 true）必须被推送门禁拒绝
        _ = try await RepositorySession.run(base.path, ["init", "--bare", "--template=", bare.path])
        _ = try await repo.perform(.addRemote, value: "origin " + bare.path) { _ in true }
        _ = try await repo.git(["config", "remote.origin.mirror", "yes"])
        do {
            _ = try await repo.perform(.firstPush, value: "origin", recovery: base) { _ in true }
            XCTFail("mirror=yes 必须被拒绝")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("禁止镜像"))
        }

        // 4. 贮藏应用保持原贮藏不自动删除且恢复索引与工作树边界
        try Data("v2-staged\n".utf8).write(to: file)
        _ = try await repo.git(["add", "App.swift"])
        try Data("v3-worktree\n".utf8).write(to: file)
        _ = try await repo.perform(.stash, value: "boundary-check") { _ in true }
        let stashOID = try await repo.git(["rev-parse", "refs/stash"])
        _ = try await repo.perform(.apply, value: stashOID) { _ in true }
        let restoredIndex = try await repo.git(["show", ":App.swift"])
        XCTAssertEqual(restoredIndex, "v2-staged")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "v3-worktree\n")
        let remainingStashes = try await repo.git(["stash", "list", "--format=%H"])
        XCTAssertTrue(remainingStashes.contains(stashOID))
    }

    func testPushRejectionDoesNotDeadlockAndSettlePushUnlocksUnknown() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let workA = base.appendingPathComponent("workA")
        let workB = base.appendingPathComponent("workB")
        let bare = base.appendingPathComponent("remote.git")
        try fm.createDirectory(at: workA, withIntermediateDirectories: true)
        try fm.createDirectory(at: workB, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        _ = try await RepositorySession.run(base.path, ["init", "--bare", "--template=", bare.path])
        try await RepositorySession.initialize(workA, name: "main", remote: nil)
        let repoA = try await RepositorySession.open(workA.path)
        _ = try await repoA.perform(.localName, value: "Fixture") { _ in true }
        _ = try await repoA.perform(.localEmail, value: "fixture@example.invalid") { _ in true }
        _ = try await repoA.perform(.addRemote, value: "origin " + bare.path) { _ in true }
        try Data("v1\n".utf8).write(to: workA.appendingPathComponent("a.txt"))
        _ = try await repoA.git(["add", "a.txt"])
        _ = try await repoA.perform(.commit, value: "c1", recovery: base) { _ in true }
        _ = try await repoA.perform(.firstPush, value: "origin", recovery: base) { _ in true }
        _ = try await repoA.git(["config", "branch.main.remote", "origin"])
        _ = try await repoA.git(["config", "branch.main.merge", "refs/heads/main"])

        // 1. 远端被另一克隆推进导致明确拒绝时，必须归档为 .rejected 且不得永久锁死后续推送
        try await RepositorySession.initialize(workB, name: "main", remote: bare.path) { _ in true }
        let repoB = try await RepositorySession.open(workB.path)
        _ = try await repoB.perform(.localName, value: "Peer") { _ in true }
        _ = try await repoB.perform(.localEmail, value: "peer@example.invalid") { _ in true }
        try Data("peer\n".utf8).write(to: workB.appendingPathComponent("b.txt"))
        _ = try await repoB.git(["add", "b.txt"])
        _ = try await repoB.perform(.commit, value: "c2", recovery: base) { _ in true }
        _ = try await repoB.perform(.push, value: "", recovery: base) { _ in true }

        // 模拟 A 在批准后、发送前远端被推进（触发服务端 atomic stale info 拒绝）
        try Data("local\n".utf8).write(to: workA.appendingPathComponent("a.txt"))
        _ = try await repoA.git(["add", "a.txt"])
        _ = try await repoA.perform(.commit, value: "c3", recovery: base) { _ in true }
        let c1 = try await repoA.git(["rev-parse", "HEAD~1"])
        let c3 = try await repoA.git(["rev-parse", "HEAD"])
        let c2 = try await repoB.git(["rev-parse", "HEAD"])
        // 重置 bare 回 c1 让预览通过，再在第二次确认回调里把 bare 推进回 c2 触发明确拒绝
        _ = try await RepositorySession.run(bare.path, ["update-ref", "refs/heads/main", c1])
        do {
            _ = try await repoA.perform(.push, value: "", recovery: base) { details in
                if details.contains("受控 SSH") {
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
                    proc.arguments = ["-C", bare.path, "update-ref", "refs/heads/main", c2]
                    try? proc.run()
                    proc.waitUntilExit()
                }
                return true
            }
            XCTFail("远端推进后应被原子拒绝")
        } catch {
            // 明确拒绝后 push 锁文件不应滞留
            let pushJournal = try repoA.journal(base, category: "push")
            XCTAssertFalse(fm.fileExists(atPath: pushJournal.path), "明确远端拒绝不得锁死仓库")
        }

        // 2. 丢回执未知态：未核对写端前拒绝结案；核对后双确认人工结案归档为 .reconciled 且可恢复推送
        let unknown = RepositoryTransfer(id: UUID(), endpoint: bare.path, destination: "refs/heads/main", expected: c1, source: c3)
        let journalURL = try repoA.journal(base, category: "push")
        try JSONEncoder().encode(unknown).write(to: journalURL)
        do {
            _ = try await repoA.perform(.settlePush, value: "", recovery: base) { _ in true }
            XCTFail("未先核对写端不得结案")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("核对写端"))
        }
        _ = try await repoA.perform(.reconcile, value: "", recovery: base) { _ in false }
        var confirms = 0
        let settled = try await repoA.perform(.settlePush, value: "", recovery: base) { _ in
            confirms += 1
            return true
        }
        XCTAssertEqual(confirms, 2)
        XCTAssertTrue(settled.contains("已人工结案"))
        XCTAssertFalse(fm.fileExists(atPath: journalURL.path))
        XCTAssertTrue(fm.fileExists(atPath: journalURL.deletingLastPathComponent().appendingPathComponent(unknown.id.uuidString + ".reconciled").path))
    }

    func testUnbornCommitFailureDoubleSpaceNameFFFDAndBisectAndConfigErrors() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let root = base.appendingPathComponent("repo")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        try await RepositorySession.initialize(root, name: "main", remote: nil)
        let repo = try await RepositorySession.open(root.path)
        // M-4: user.name 含连续双空格
        _ = try await repo.perform(.localName, value: "Jane  Doe") { _ in true }
        _ = try await repo.perform(.localEmail, value: "jane@example.invalid") { _ in true }
        // m-2: 文件正文包含合法字面 U+FFFD
        let file = root.appendingPathComponent("notes.txt")
        try Data("literal replacement \u{fffd} ok\n".utf8).write(to: file)
        _ = try await repo.git(["add", "notes.txt"])

        // B-2: 未出生分支首次提交被 pre-commit 钩子拒绝时不得死锁，移除钩子后可直接重试成功
        let hook = URL(fileURLWithPath: repo.directory).appendingPathComponent("hooks/pre-commit")
        try fm.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: hook)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        do {
            _ = try await repo.perform(.commit, value: "first fail", recovery: base) { _ in true }
            XCTFail("pre-commit 失败应抛出")
        } catch {
            let marker = try repo.journal(base, category: "commit")
            XCTAssertFalse(fm.fileExists(atPath: marker.path), "未生成新提交时不得滞留 commit 标记")
        }
        try fm.removeItem(at: hook)
        let commitOut = try await repo.perform(.commit, value: "first ok \u{fffd}", recovery: base) { _ in true }
        XCTAssertTrue(commitOut.contains("main"))
        let logText = try await repo.perform(.history, value: "") { _ in false }
        XCTAssertTrue(logText.contains("Jane  Doe"))
        XCTAssertTrue(logText.contains("\u{fffd}"))

        // B-2 附加：若手动遗留 unborn PendingCommitReview，.inspectCommit 可正常人工解除
        let unbornMarker = try repo.journal(base, category: "commit")
        let unbornDir = base.appendingPathComponent("unborn2")
        try fm.createDirectory(at: unbornDir, withIntermediateDirectories: true)
        try await RepositorySession.initialize(unbornDir, name: "main", remote: nil)
        let unbornRepo = try await RepositorySession.open(unbornDir.path)
        let unbornJournal = try unbornRepo.journal(base, category: "commit")
        try JSONEncoder().encode(PendingCommitReview(directory: unbornRepo.directory, branch: "refs/heads/main", plan: "init", observed: nil, unborn: true)).write(to: unbornJournal)
        _ = try await unbornRepo.perform(.inspectCommit, value: "", recovery: base) { $0.contains("未出生分支") }
        XCTAssertFalse(fm.fileExists(atPath: unbornJournal.path))
        XCTAssertFalse(fm.fileExists(atPath: unbornMarker.path))

        // m-3: SCP 风格 SSH 地址校验
        XCTAssertTrue(RepositorySession.allowed("git@github.com:org/repo.git"))
        XCTAssertTrue(RepositorySession.allowed("deploy@git.example.com:team/app.git"))
        XCTAssertFalse(RepositorySession.allowed("git:secret@github.com:org/repo.git"))
        XCTAssertFalse(RepositorySession.allowed("-oProxyCommand=id@github.com:org/repo.git"))
        XCTAssertFalse(RepositorySession.allowed("git@github.com:../escape.git"))
        XCTAssertFalse(RepositorySession.allowed("git@github.com:org/bad repo.git"))

        // m-4: BISECT_START 序列拦截
        let bisectMarker = URL(fileURLWithPath: repo.directory).appendingPathComponent("BISECT_START")
        try Data("main\n".utf8).write(to: bisectMarker)
        defer { try? fm.removeItem(at: bisectMarker) }
        do {
            _ = try await repo.perform(.add, value: "notes.txt", recovery: base) { _ in true }
            XCTFail("BISECT_START 存在时必须拦截未知序列")
        } catch {
            XCTAssertTrue(error is RepositoryIssue)
        }
        try fm.removeItem(at: bisectMarker)

        // n-2: gitConfigAll 区分键不存在 (exit 1 -> []) 与配置文件损坏 (exit 128 -> throw)
        let missingValues = try await repo.gitConfigAll("remote.nonexistent.pushurl")
        XCTAssertTrue(missingValues.isEmpty)
        let configURL = URL(fileURLWithPath: repo.common).appendingPathComponent("config")
        let savedConfig = try Data(contentsOf: configURL)
        defer { try? savedConfig.write(to: configURL, options: .atomic) }
        try Data("[broken\n".utf8).write(to: configURL, options: .atomic)
        do {
            _ = try await repo.gitConfigAll("remote.origin.pushurl")
            XCTFail("配置文件损坏必须抛出，不得静默吞错")
        } catch {
            XCTAssertTrue(error is RepositoryIssue)
        }
    }

    func testExplicitRemoteRejectionParserAndCancelledImportRestrictedCleanup() async throws {
        // N-n1: 直接验证 isExplicitRemoteRejection 对各类 porcelain 输出的精确判定
        let ref = "refs/heads/main"
        let staleOut = "To /tmp/remote.git\n!\trefs/heads/main:refs/heads/main\t[rejected] (stale info)\nDone\n"
        XCTAssertTrue(RepositorySession.isExplicitRemoteRejection(
            ShellResult(exitCode: 1, stdout: staleOut, stderr: "", isValidUTF8: true),
            ref: ref
        ))
        let nonFFOut = "To /tmp/remote.git\n!\trefs/heads/main:refs/heads/main\t[rejected] (non-fast-forward)\nDone\n"
        XCTAssertTrue(RepositorySession.isExplicitRemoteRejection(
            ShellResult(exitCode: 1, stdout: nonFFOut, stderr: "", isValidUTF8: true),
            ref: ref
        ))
        let hookRejectedOut = "To /tmp/remote.git\n!\trefs/heads/main:refs/heads/main\t[remote rejected] (pre-receive hook declined)\nDone\n"
        XCTAssertTrue(RepositorySession.isExplicitRemoteRejection(
            ShellResult(exitCode: 1, stdout: hookRejectedOut, stderr: "", isValidUTF8: true),
            ref: ref
        ))
        // 空输出 / 断连 / 超时 (124) / 取消 (130) / 存在成功更新行混合输出均必须判 false（进入待核对未知态）
        XCTAssertFalse(RepositorySession.isExplicitRemoteRejection(
            ShellResult(exitCode: 128, stdout: "", stderr: "connection reset", isValidUTF8: true),
            ref: ref
        ))
        XCTAssertFalse(RepositorySession.isExplicitRemoteRejection(
            ShellResult(exitCode: 124, stdout: staleOut, stderr: "", isValidUTF8: true),
            ref: ref
        ))
        XCTAssertFalse(RepositorySession.isExplicitRemoteRejection(
            ShellResult(exitCode: 130, stdout: staleOut, stderr: "", isValidUTF8: true),
            ref: ref
        ))
        let mixedOut = "To /tmp/remote.git\n \trefs/heads/other:refs/heads/other\taaa..bbb\n!\trefs/heads/main:refs/heads/main\t[rejected] (stale info)\nDone\n"
        XCTAssertFalse(RepositorySession.isExplicitRemoteRejection(
            ShellResult(exitCode: 1, stdout: mixedOut, stderr: "", isValidUTF8: true),
            ref: ref
        ))

        // N-m1 & B1: 父导入任务被取消后，独立非取消任务仅按本次明确归属记录触发受限清理，绝不误删既有文件或并发新增用户文件
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let preexisting = dir.appendingPathComponent("KeepMe.txt")
        let concurrentUserFile = dir.appendingPathComponent("user-note.txt")
        try Data("keep\n".utf8).write(to: preexisting)
        let tracker = RepositoryImportTracker()
        try await RepositorySession.initialize(dir, name: "main", remote: nil, tracker: tracker)
        try Data("created-concurrently\n".utf8).write(to: concurrentUserFile)

        let parentTask = Task<([String], [String]), Never> {
            do {
                try Task.checkCancellation()
                return ([], [])
            } catch {
                // 确认父任务确实处于已取消状态，验证独立任务不受父取消影响
                XCTAssertTrue(Task.isCancelled)
                let declined = await Task { @MainActor in
                    await AppStore.offerRestrictedImportCleanup(
                        tracker: tracker,
                        confirm: { _ in false }
                    )
                }.value
                let accepted = await Task { @MainActor in
                    await AppStore.offerRestrictedImportCleanup(
                        tracker: tracker,
                        confirm: { details in details.contains(".git") && !details.contains("user-note.txt") }
                    )
                }.value
                return (declined, accepted)
            }
        }
        parentTask.cancel()
        let (declined, accepted) = await parentTask.value
        XCTAssertTrue(declined.isEmpty, "用户拒绝清理时必须保留全部内容")
        XCTAssertEqual(accepted, [".git"])
        XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent(".git").path))
        XCTAssertTrue(fm.fileExists(atPath: preexisting.path), "绝不能误删导入前既有文件")
        XCTAssertTrue(fm.fileExists(atPath: concurrentUserFile.path), "绝不能误删导入期间并发新增的用户文件")
    }

    func testOperationsDirectoryRejectsSymlinkAndEnforces0700And0600() async throws {
        // 8F: 预设 RepositoryOperations 为符号链接时必须彻底拒绝，正常账本目录与文件强制 0700 / 0600
        let fm = FileManager.default
        let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let repoDir = base.appendingPathComponent("repo")
        let poisonedBase = base.appendingPathComponent("poisoned")
        let otherDir = base.appendingPathComponent("other")
        let cleanBase = base.appendingPathComponent("clean")
        try fm.createDirectory(at: repoDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: poisonedBase, withIntermediateDirectories: true)
        try fm.createDirectory(at: otherDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cleanBase, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        try await RepositorySession.initialize(repoDir, name: "main", remote: nil)
        let repo = try await RepositorySession.open(repoDir.path)

        let symlinkOps = poisonedBase.appendingPathComponent("RepositoryOperations")
        try fm.createSymbolicLink(at: symlinkOps, withDestinationURL: otherDir)
        XCTAssertThrowsError(try repo.journal(poisonedBase, category: "push"))
        XCTAssertThrowsError(try repo.writeJournalData(Data("probe".utf8), fileName: "probe.json", inBase: poisonedBase, allowOverwrite: false))
        XCTAssertTrue((try fm.contentsOfDirectory(atPath: otherDir.path)).isEmpty, "符号链接目标目录绝不能被写入任何账本文件")

        let journalURL = try repo.journal(cleanBase, category: "push")
        try repo.writeJournalData(Data("{\"ok\":true}".utf8), fileName: journalURL.lastPathComponent, inBase: cleanBase, allowOverwrite: false)
        let dirMode = (try fm.attributesOfItem(atPath: journalURL.deletingLastPathComponent().path)[.posixPermissions] as? NSNumber)?.intValue
        let fileMode = (try fm.attributesOfItem(atPath: journalURL.path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(dirMode, 0o700)
        XCTAssertEqual(fileMode, 0o600)
    }
}
