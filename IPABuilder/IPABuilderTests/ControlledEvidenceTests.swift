import XCTest
@testable import IPABuilder

@MainActor
final class ControlledEvidenceTests: XCTestCase {
    func testReexportBindsOriginalEvenAfterReplacement() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("original")
        let copy = root.appendingPathComponent("copy")
        try Data("A".utf8).write(to: original)
        try FileManager.default.copyItem(at: original, to: copy)
        let parent = ArchiveEvidence(head: nil, branch: nil, inputs: nil,
                                     archiveDigest: try RepositorySession.digest(original.path, excludeGit: false), ipaDigest: "old")
        let record = UUID()
        let child = try parent.reexport(path: original.path, recordID: record)
        try Data("B".utf8).write(to: original)
        XCTAssertEqual(child.parentRecordID, record)
        XCTAssertEqual(child.parentID, parent.id)
        XCTAssertNil(child.ipaDigest)
        XCTAssertEqual(child.archiveDigest, try RepositorySession.digest(copy.path, excludeGit: false))
        XCTAssertThrowsError(try parent.reexport(path: original.path, recordID: record))
        XCTAssertThrowsError(try child.reexport(path: original.path, recordID: record))
        var changed = child
        changed.ipaDigest = child.archiveDigest
        changed.checkProducts(ipa: original.path, symbols: nil, archive: nil)
        XCTAssertTrue(changed.drifted)
        XCTAssertEqual(changed.ipaDigest, parent.archiveDigest)
        let staged = root.appendingPathComponent("staged/file")
        let frozen = try FrozenDeliveryFile(source: copy.path, destination: staged, expected: parent.archiveDigest)
        XCTAssertEqual(try Data(contentsOf: frozen.url), Data("A".utf8))
        XCTAssertThrowsError(try FrozenDeliveryFile(source: original.path, destination: root.appendingPathComponent("swap/file"), expected: parent.archiveDigest))
        let destination = root.appendingPathComponent("destination")
        try ManagedArtifactExport.copy(from: copy, to: destination, expected: child.archiveDigest)
        XCTAssertThrowsError(try ManagedArtifactExport.copy(from: original, to: destination, expected: child.archiveDigest))
        XCTAssertEqual(try Data(contentsOf: destination), Data("A".utf8))
    }

    func testVersionWriteOnlyApprovesExpectedFile() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("project.pbxproj")
        try Data("CURRENT_PROJECT_VERSION = 1;".utf8).write(to: file)
        let initial = try await RepositorySession.buildInputs(root.path)
        let ok = await ProjectScanner.updateVersionAndBuildDetailed(projectRoot: root.path, xcodeprojPath: root.path, newVersion: nil, newBuild: "2", approvedInputs: initial)
        XCTAssertTrue(ok.succeeded, ok.message)
        let after = try await RepositorySession.buildInputs(root.path)
        XCTAssertEqual(ok.resultingInputs, after)
        try Data("change".utf8).write(to: root.appendingPathComponent("other"))
        let stale = await ProjectScanner.updateVersionAndBuildDetailed(projectRoot: root.path, xcodeprojPath: root.path, newVersion: nil, newBuild: "3", approvedInputs: after)
        XCTAssertFalse(stale.succeeded)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "CURRENT_PROJECT_VERSION = 2;")
    }

    func testLocalToolchainAndMissingLock() async throws {
        let stamp = try await DeliveryToolchain.capture("")
        let pinned = try await DeliveryToolchain.capture(stamp.developer)
        XCTAssertEqual(pinned, stamp)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let lock = root.appendingPathComponent("Package.resolved")
        XCTAssertThrowsError(try DeliveryToolchain.packageLock([lock]))
        try Data(#"{"pins":[{"identity":"fixture","state":{"revision":"1111111111111111111111111111111111111111"}}]}"#.utf8).write(to: lock)
        XCTAssertFalse(try DeliveryToolchain.packageLock([lock]).isEmpty)
        try Data("{}".utf8).write(to: lock)
        XCTAssertThrowsError(try DeliveryToolchain.packageLock([lock]))
    }

    func testWrapperRejectsRepeatedOptions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("wrapper")
        try Data(CLIBridgeService.wrapperScriptContent().utf8).write(to: script)
        for arguments in [["-p", "A", "--project", "B"], ["--preset", "A", "-l", "B"], ["--project"]] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-f", script.path, "build"] + arguments
            process.environment = ["HOME": root.path, "PATH": root.path]
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 2)
        }
    }

    func testMembershipPaginationAndConflicts() async throws {
        typealias API = AppStoreConnectAPIService
        let url = try XCTUnwrap(URL(string: "https://example.invalid/groups/1?page=1"))
        let id = UUID()
        let next = "https://example.invalid/groups/1?page=2"
        let empty = Data(#"{"data":[],"links":{}}"#.utf8)
        let page = Data(#"{"data":[],"links":{"next":"\#(next)"}}"#.utf8)
        let last = Data(#"{"data":[{"id":"\#(id)","type":"builds"}],"links":{}}"#.utf8)
        let linked = await API.membership(first: url, buildID: id) { $0 == url ? page : last }
        XCTAssertEqual(linked, .present)
        let absent = await API.membership(first: url, buildID: id) { _ in empty }
        XCTAssertEqual(absent, .absent)
        for broken in [nil, page, Data("{}".utf8), Data(#"{"data":[],"links":{"next":"https://other.invalid/groups/1"}}"#.utf8)] {
            let result = await API.membership(first: url, buildID: id) { $0 == url ? page : broken }
            XCTAssertEqual(result, .unknown)
        }
        XCTAssertTrue(API.reviewObservation(empty).contains("未知"))
        XCTAssertTrue(API.reviewObservation(Data(#"{"data":{"id":"\#(id)","type":"betaAppReviewSubmissions"}}"#.utf8)).contains("待核对"))
    }

    func testHiddenScriptInputAndResourceOnlyChanges() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let root = base.appendingPathComponent("Project")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let hidden = root.appendingPathComponent("hidden.txt")
        let resource = root.appendingPathComponent("Localizable.strings")
        try Data("5".utf8).write(to: hidden)
        try Data("2".utf8).write(to: root.appendingPathComponent("declared.txt"))
        try Data("alpha".utf8).write(to: resource)
        try Data("PBXShellScriptBuildPhase".utf8).write(to: root.appendingPathComponent("project.pbxproj"))
        try Data("#include \"generated.h\"\nint result = BASE + HIDDEN;".utf8).write(to: root.appendingPathComponent("unit.c"))
        let tool = await ShellRunner.inspect(executable: "/usr/bin/xcrun", arguments: ["-f", "clang"], timeout: .seconds(10))
        XCTAssertTrue(tool.succeeded)
        func compile(_ workspace: DeliveryWorkspace) throws -> String {
            let header = workspace.generated.appendingPathComponent("generated.h")
            if !fm.fileExists(atPath: header.path) {
                let script = Process()
                script.executableURL = URL(fileURLWithPath: "/bin/sh")
                script.environment = ["PATH": "/usr/bin:/bin", "HOME": base.path]
                script.currentDirectoryURL = workspace.frozen
                script.arguments = ["-c", #"printf '#define BASE %s\n#define HIDDEN %s\n' "$(cat declared.txt)" "$(cat hidden.txt)" > "$1""#, "fixture", header.path]
                try script.run()
                script.waitUntilExit()
                XCTAssertEqual(script.terminationStatus, 0)
            }
            let result = workspace.generated.appendingPathComponent("unit.ll")
            let compiler = Process()
            compiler.executableURL = URL(fileURLWithPath: tool.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
            compiler.environment = ["HOME": base.path, "TMPDIR": workspace.derived.path]
            compiler.currentDirectoryURL = workspace.frozen
            compiler.arguments = ["-nostdinc", "-fno-modules", "-I", workspace.generated.path, "-MD", "-MF",
                                  workspace.generated.appendingPathComponent("unit.d").path, "-S", "-emit-llvm", "unit.c", "-o", result.path]
            try compiler.run()
            compiler.waitUntilExit()
            XCTAssertEqual(compiler.terminationStatus, 0)
            return try String(contentsOf: result, encoding: .utf8)
        }
        let first = try DeliveryWorkspace(root: root, directory: base.appendingPathComponent("one"))
        XCTAssertEqual(try first.mapped(root.path), first.frozen.path)
        XCTAssertThrowsError(try first.mapped(base.path))
        XCTAssertTrue(first.hasGenerators)
        XCTAssertTrue(first.arguments.contains(first.derived.path))
        XCTAssertTrue(try compile(first).contains("global i32 7"))
        XCTAssertFalse(try first.changed())
        try Data("9".utf8).write(to: hidden)
        XCTAssertTrue(try first.changed())
        XCTAssertTrue(try compile(first).contains("global i32 7"))
        XCTAssertThrowsError(try DeliveryWorkspace(root: root, directory: base.appendingPathComponent("one")))
        let stale = try DeliveryWorkspace(root: root, directory: base.appendingPathComponent("reused"))
        try fm.copyItem(at: first.generated.appendingPathComponent("generated.h"),
                        to: stale.generated.appendingPathComponent("generated.h"))
        XCTAssertEqual(try String(contentsOf: stale.frozen.appendingPathComponent("hidden.txt"), encoding: .utf8), "9")
        XCTAssertTrue(try compile(stale).contains("global i32 7"))
        let second = try DeliveryWorkspace(root: root, directory: base.appendingPathComponent("two"))
        XCTAssertNotEqual(first.derived, second.derived)
        let current = try compile(second)
        XCTAssertTrue(current.contains("global i32 11"))
        XCTAssertNotNil(try second.receipts()["编译依赖"])
        XCTAssertNil(try second.receipts()["链接清单"])
        XCTAssertNil(try second.receipts()["生成资源"])
        try Data("beta".utf8).write(to: resource)
        XCTAssertTrue(try second.changed())
        let third = try DeliveryWorkspace(root: root, directory: base.appendingPathComponent("three"))
        XCTAssertNotEqual(third.frozenDigest, second.frozenDigest)
        XCTAssertEqual(try compile(third), current)
        try fm.copyItem(at: third.frozen.appendingPathComponent(resource.lastPathComponent),
                        to: third.generated.appendingPathComponent(resource.lastPathComponent))
        XCTAssertNotNil(try third.receipts()["生成资源"])
        try fm.createSymbolicLink(at: root.appendingPathComponent("external"), withDestinationURL: first.generated)
        XCTAssertThrowsError(try DeliveryWorkspace(root: root, directory: base.appendingPathComponent("four")))
    }

    func testFrozenClangDependenciesAndTampering() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = base.appendingPathComponent("source")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let header = source.appendingPathComponent("generated.h")
        try Data("#define N 1\n".utf8).write(to: header)
        try Data("#include \"generated.h\"\nint readValue(void){ return N; }\n".utf8).write(to: source.appendingPathComponent("unit.c"))
        let approved: Set<String> = ["unit.c", "generated.h"]
        let work = base.appendingPathComponent("work")
        let frozen = try FrozenCompileInputs(source: source, destination: work, approved: approved)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: frozen.root.path) }
        try Data("#define N 2\n".utf8).write(to: header)
        let tool = await ShellRunner.inspect(executable: "/usr/bin/xcrun", arguments: ["-f", "clang"], timeout: .seconds(10))
        let clang = tool.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(tool.succeeded)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: clang)
        process.currentDirectoryURL = frozen.root
        process.environment = ["HOME": base.path, "TMPDIR": frozen.cache.path, "CLANG_MODULE_CACHE_PATH": frozen.cache.path]
        let dependencies = frozen.output.appendingPathComponent("unit.d")
        process.arguments = ["-nostdinc", "-fno-modules", "-MD", "-MF", dependencies.path, "-MT", "unit.o", "-c", "unit.c", "-o", frozen.output.appendingPathComponent("unit.o").path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(try frozen.verify(dependencies), approved)
        try Data("unit.o: unit.c ../external.h\n".utf8).write(to: dependencies)
        XCTAssertThrowsError(try frozen.verify(dependencies))
        let target = frozen.root.appendingPathComponent("generated.h")
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        try Data("#define N 2\n".utf8).write(to: target)
        try Data("#define N 1\n".utf8).write(to: target)
        XCTAssertThrowsError(try frozen.validate())
        XCTAssertThrowsError(try frozen.validate())
        XCTAssertThrowsError(try FrozenCompileInputs(source: source, destination: work, approved: approved))
        XCTAssertThrowsError(try FrozenCompileInputs(source: source, destination: base.appendingPathComponent("failed"), approved: approved, limit: 0))
        try Data().write(to: source.appendingPathComponent("pre.sh"))
        XCTAssertThrowsError(try FrozenCompileInputs(source: source, destination: base.appendingPathComponent("script"), approved: approved.union(["pre.sh"])))
        try fm.removeItem(at: source.appendingPathComponent("pre.sh"))
        try fm.createSymbolicLink(at: source.appendingPathComponent("external.h"), withDestinationURL: dependencies)
        XCTAssertThrowsError(try FrozenCompileInputs(source: source, destination: base.appendingPathComponent("link"), approved: approved.union(["external.h"])))
    }

    func testLoopbackOnlyRejectedTargetMayRetry() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let marker = root.appendingPathComponent("port")
        let server = Process()
        // 从测试包取出固定样本，子进程无需访问用户文稿目录或依赖源码树布局。
        let resource = try XCTUnwrap(Bundle(for: ControlledEvidenceTests.self).url(forResource: "delivery-loopback", withExtension: "py"))
        let fixture = root.appendingPathComponent("delivery-loopback.py")
        try Data(contentsOf: resource).write(to: fixture, options: .withoutOverwriting)
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = ["-I", "-B", fixture.path, marker.path]
        server.environment = ["HOME": root.path, "TMPDIR": root.path]
        try server.run()
        defer {
            if server.isRunning { server.terminate() }
            server.waitUntilExit()
        }
        // 首次加载系统 Python 可能与双架构编译竞争资源，子进程退出时直接报告原因。
        let deadline = ContinuousClock.now + .seconds(20)
        while !fm.fileExists(atPath: marker.path) {
            guard server.isRunning else { return XCTFail("回环服务提前退出，状态码 \(server.terminationStatus)") }
            guard ContinuousClock.now < deadline else { return XCTFail("回环服务启动超时") }
            try await Task.sleep(for: .milliseconds(50))
        }
        let port = try XCTUnwrap(UInt16(String(contentsOf: marker, encoding: .ascii)))
        let base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = 3
        let client = URLSession(configuration: configuration)
        defer { client.invalidateAndCancel() }
        func send(_ group: String) async throws -> Int? {
            var request = URLRequest(url: base.appendingPathComponent(group))
            request.httpMethod = "POST"
            do {
                let (_, response) = try await client.data(for: request)
                return (response as? HTTPURLResponse)?.statusCode
            } catch let error as URLError where group == "c" {
                XCTAssertNotEqual(error.code, .unsupportedURL)
                return nil
            }
        }
        var state = DeliveryState()
        let a = try state.reserve(recordID: nil, target: "a", action: "关联测试组", body: "fixture")
        let b = try state.reserve(recordID: nil, target: "b", action: "关联测试组", body: "fixture")
        let c = try state.reserve(recordID: nil, target: "c", action: "关联测试组", body: "fixture")
        let success = try await send("a")
        let refused = try await send("b")
        let lost = try await send("c")
        XCTAssertEqual(success, 204)
        XCTAssertEqual(refused, 403)
        XCTAssertNil(lost)
        state.recordGroupResponse(id: c, code: lost, membership: false)
        state.recordGroupResponse(id: b, code: refused, membership: false)
        state.recordGroupResponse(id: a, code: success, membership: true)
        state = try JSONDecoder().decode(DeliveryState.self, from: JSONEncoder().encode(state))
        for name in ["a", "c"] {
            XCTAssertThrowsError(try state.reserve(recordID: nil, target: name, action: "关联测试组", body: "fixture"))
        }
        let retry = try state.reserve(recordID: nil, target: "b", action: "关联测试组", body: "fixture")
        state.recordGroupResponse(id: retry, code: try await send("b"), membership: true)
        state.recordGroupResponse(id: b, code: 403, membership: false)
        typealias API = AppStoreConnectAPIService
        let build = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        for name in ["unknown", "existing", "new"] {
            let response = await API.checkedAssociation {
                await API.membership(first: base.appendingPathComponent(name), buildID: build) { url in
                    guard let (bytes, response) = try? await client.data(from: url),
                          (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
                    return bytes
                }
            } write: { try? await send(name) }
            XCTAssertEqual(response.sent, name == "new")
            XCTAssertEqual(response.linked, name == "new")
        }
        let reviewCode = try await send("review")
        XCTAssertEqual(reviewCode, 409)
        let (counts, _) = try await client.data(from: base.appendingPathComponent("counts"))
        XCTAssertEqual(try JSONDecoder().decode([String: Int].self, from: counts), ["/a": 1, "/b": 2, "/c": 1, "/new": 1, "/review": 1])
        XCTAssertEqual(state.attempts.filter(\.confirmed).count, 2)
    }
}
