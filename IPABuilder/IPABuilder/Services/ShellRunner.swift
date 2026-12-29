import Foundation
import Darwin
import os

nonisolated struct ShellResult: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
    let isValidUTF8: Bool

    init(exitCode: Int32, stdout: String, stderr: String, isValidUTF8: Bool = true) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.isValidUTF8 = isValidUTF8
    }

    var combinedOutput: String {
        if stderr.isEmpty { return stdout }
        if stdout.isEmpty { return stderr }
        return stdout + "\n" + stderr
    }

    var succeeded: Bool { exitCode == 0 }
}

nonisolated final class ProcessCancellationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var isCancelledFlag = false

    func attach(_ proc: Process) {
        lock.lock()
        defer { lock.unlock() }
        if isCancelledFlag {
            Self.stop(proc)
        } else {
            process = proc
        }
    }

    func detach() {
        lock.lock()
        defer { lock.unlock() }
        process = nil
    }

    func cancel() {
        lock.lock()
        isCancelledFlag = true
        let proc = process
        lock.unlock()
        if let proc { Self.stop(proc) }
    }

    /// 绑定进程号与内核启动时间戳，防止父进程退出后孙进程过继逃逸或 PID 复用误杀。
    private struct ProcessIdentity: Hashable, Sendable {
        let pid: pid_t
        let startSec: UInt64
        let startUsec: UInt64
    }

    private static func processIdentity(for pid: pid_t) -> ProcessIdentity? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return ProcessIdentity(pid: pid, startSec: info.pbi_start_tvsec, startUsec: info.pbi_start_tvusec)
    }

    /// 收集当前子进程树中的所有后代进程，按自底向上顺序返回以便先结束子进程再结束父进程。
    private static func descendantPIDs(of root: pid_t) -> [pid_t] {
        guard root > 0 else { return [] }
        var seen: Set<pid_t> = [root]
        var queue: [pid_t] = [root]
        var ordered: [pid_t] = []
        var cursor = 0
        while cursor < queue.count && ordered.count < 256 {
            let parent = queue[cursor]
            cursor += 1
            var buffer = [pid_t](repeating: 0, count: 128)
            let count = proc_listchildpids(parent, &buffer, Int32(buffer.count * MemoryLayout<pid_t>.size))
            guard count > 0 else { continue }
            for idx in 0..<Int(min(count, Int32(buffer.count))) {
                let child = buffer[idx]
                if child > 0, seen.insert(child).inserted {
                    queue.append(child)
                    ordered.append(child)
                }
            }
        }
        return ordered.reversed()
    }

    /// 在发送 SIGTERM 前快照整棵进程树的身份，宽限期后即便父进程已退出也能精准 SIGKILL 存活原后代。
    /// - Parameter process: 当前任务实际启动的子进程。
    static func stop(_ process: Process) {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        let descendants = descendantPIDs(of: pid)
        var snapshot = descendants.compactMap(processIdentity(for:))
        if let rootIdentity = processIdentity(for: pid) {
            snapshot.append(rootIdentity)
        }
        for child in descendants {
            kill(child, SIGTERM)
        }
        process.terminate()
        Task.detached(priority: .utility) {
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            var targets = snapshot
            var seen = Set(targets)
            if pid > 0, process.isRunning, process.processIdentifier == pid {
                for child in descendantPIDs(of: pid) {
                    if let identity = processIdentity(for: child), seen.insert(identity).inserted {
                        targets.insert(identity, at: 0)
                    }
                }
            }
            for entry in targets {
                if let current = processIdentity(for: entry.pid), current == entry {
                    kill(entry.pid, SIGKILL)
                }
            }
        }
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isCancelledFlag
    }
}

nonisolated enum ShellRunner {
    /// 补充常见 macOS 开发者工具 PATH（含 Homebrew / nvm / volta / fnm / fvm / flutter / rbenv / rvm / asdf / mise），
    /// 避免从 Finder/DMG 启动 App 时 Xcode Build Phase 找不到 node / flutter / pod / ruby 工具
    static func enrichedEnvironment(extra: [String: String] = [:]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path

        var dynamicPaths: [String] = []
        // 1. 自动发现 nvm 最新 Node 版本目录（React Native / Capacitor 开发者最常用）
        let nvmDir = "\(home)/.nvm/versions/node"
        if let versions = try? fm.contentsOfDirectory(atPath: nvmDir) {
            let sorted = versions.filter { !$0.hasPrefix(".") }.sorted {
                $0.compare($1, options: .numeric) == .orderedDescending
            }
            if let latest = sorted.first {
                dynamicPaths.append("\(nvmDir)/\(latest)/bin")
            }
        }
        // 2. 自动发现系统/用户自定义安装的常见工具链目录（仅加入实际存在的目录以保持 PATH 干净）
        let candidateOptionalPaths = [
            "\(home)/.volta/bin",
            "\(home)/.fnm/current/bin",
            "\(home)/.nodenv/shims",
            "\(home)/.asdf/shims",
            "\(home)/.local/share/mise/shims",
            "\(home)/fvm/default/bin",
            "\(home)/development/flutter/bin",
            "\(home)/flutter/bin",
            "\(home)/.pub-cache/bin",
            "/opt/homebrew/opt/ruby/bin",
            "/usr/local/opt/ruby/bin",
            "\(home)/.rbenv/shims",
            "\(home)/.rvm/bin",
            "\(home)/.mint/bin"
        ]
        for p in candidateOptionalPaths where fm.fileExists(atPath: p) {
            dynamicPaths.append(p)
        }

        let corePaths = [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin",
            "/Applications/Xcode.app/Contents/Developer/usr/bin"
        ]

        let existing = env["PATH"] ?? ""
        let existingParts = existing.split(separator: ":").map(String.init)
        var merged: [String] = []
        for p in dynamicPaths + corePaths + existingParts {
            if !p.isEmpty && !merged.contains(p) {
                merged.append(p)
            }
        }
        env["PATH"] = merged.joined(separator: ":")
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        env["LC_ALL"] = env["LC_ALL"] ?? "en_US.UTF-8"
        env["FASTLANE_OPT_OUT_USAGE"] = "1"
        for (k, v) in extra {
            env[k] = v
        }
        env["GIT_NO_LAZY_FETCH"] = "1"
        env["GIT_NO_REPLACE_OBJECTS"] = "1"
        env["GIT_GRAFT_FILE"] = "/dev/null"
        env["GIT_OPTIONAL_LOCKS"] = "0"
        return env
    }

    /// 为只读工程查询限定等待时间。子进程可能继承输出句柄，使用匿名临时文件避免等待管道结束。
    /// - Parameters:
    ///   - executable: 本地可执行文件的绝对路径。
    ///   - arguments: 直接传递给工具的参数。
    ///   - timeout: 查询时间上限。
    /// - Returns: 完成时返回标准输出，超时和取消分别返回 124 和 130，丢弃不完整数据。
    static func inspect(executable: String, arguments: [String], extraEnv: [String: String] = [:], timeout: Duration) async -> ShellResult {
        let cancelled = ShellResult(exitCode: 130, stdout: "", stderr: "查询已取消")
        guard !Task.isCancelled else { return cancelled }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var env = extraEnv
        env["GIT_TERMINAL_PROMPT"] = "0"
        var environment = enrichedEnvironment(extra: env)
        if executable == "/usr/bin/git" {
            // 父进程的临时索引、配置注入或对象目录不能改变已确认的操作目标。
            for key in environment.keys where key.hasPrefix("GIT_") && env[key] == nil &&
                !["GIT_CONFIG_GLOBAL", "GIT_CONFIG_NOSYSTEM", "GIT_ALLOW_PROTOCOL"].contains(key) {
                environment.removeValue(forKey: key)
            }
        }
        if executable == "/usr/bin/git" {
            environment["GIT_NO_REPLACE_OBJECTS"] = "1"
            environment["GIT_NO_LAZY_FETCH"] = "1"
            environment["GIT_GRAFT_FILE"] = "/dev/null"
            environment["GIT_OPTIONAL_LOCKS"] = "0"
        }
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard let file = tmpfile() else {
            return ShellResult(exitCode: 1, stdout: "", stderr: "无法创建临时查询文件")
        }
        defer { fclose(file) }
        let handle = FileHandle(fileDescriptor: fileno(file), closeOnDealloc: false)
        process.standardOutput = handle
        let exitSignal = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
        let hasExited = OSAllocatedUnfairLock<Bool>(initialState: false)
        process.terminationHandler = { _ in
            hasExited.withLock { $0 = true }
            let cont = exitSignal.withLock { c -> CheckedContinuation<Void, Never>? in
                let saved = c; c = nil; return saved
            }
            cont?.resume()
        }
        func awaitExit() async {
            if hasExited.withLock({ $0 }) || !process.isRunning { return }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let alreadyDone = hasExited.withLock { $0 }
                if alreadyDone || !process.isRunning {
                    continuation.resume()
                    return
                }
                exitSignal.withLock { $0 = continuation }
                if hasExited.withLock({ $0 }) || !process.isRunning {
                    if let saved = exitSignal.withLock({ c -> CheckedContinuation<Void, Never>? in
                        let s = c; c = nil; return s
                    }) {
                        saved.resume()
                    }
                }
            }
        }
        do {
            try process.run()
            let deadline = ContinuousClock.now.advanced(by: timeout)
            while process.isRunning && !hasExited.withLock({ $0 }) {
                if Task.isCancelled || ContinuousClock.now >= deadline {
                    ProcessCancellationBox.stop(process)
                    await awaitExit()
                    return Task.isCancelled ? cancelled : ShellResult(exitCode: 124, stdout: "", stderr: "查询超时")
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
            await awaitExit()
            guard !Task.isCancelled else { return cancelled }
            // Git 的结构化结果不能被静默截断，否则缺失引用可能被当作可安全写入。
            let limit = 32 * 1024 * 1024
            try handle.seek(toOffset: 0)
            let data = try handle.read(upToCount: limit + 1) ?? Data()
            guard data.count <= limit else { return ShellResult(exitCode: 1, stdout: "", stderr: "查询结果超过 32 MiB，请缩小范围") }
            if let validText = String(data: data, encoding: .utf8) {
                return ShellResult(exitCode: process.terminationStatus, stdout: validText, stderr: "", isValidUTF8: true)
            }
            return ShellResult(exitCode: process.terminationStatus, stdout: String(decoding: data, as: UTF8.self), stderr: "", isValidUTF8: false)
        } catch {
            return ShellResult(exitCode: 1, stdout: "", stderr: error.localizedDescription)
        }
    }

    static func run(
        executable: String,
        arguments: [String],
        workingDirectory: String? = nil,
        extraEnv: [String: String] = [:],
        stdinData: Data? = nil,
        cancellationBox: ProcessCancellationBox? = nil
    ) async -> ShellResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = arguments
                proc.environment = enrichedEnvironment(extra: extraEnv)
                if let workingDirectory, !workingDirectory.isEmpty {
                    proc.currentDirectoryURL = URL(fileURLWithPath: workingDirectory)
                }

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                let stdinPipe: Pipe? = stdinData != nil ? Pipe() : nil
                proc.standardInput = stdinPipe ?? FileHandle.nullDevice
                proc.standardOutput = stdoutPipe
                proc.standardError = stderrPipe

                let outBuffer = DataCollector()
                let errBuffer = DataCollector()

                do {
                    if cancellationBox?.isCancelled == true { throw CancellationError() }
                    try proc.run()
                    cancellationBox?.attach(proc)
                    defer { cancellationBox?.detach() }
                    if let stdinPipe, let stdinData {
                        try? stdinPipe.fileHandleForReading.close()
                        DispatchQueue.global(qos: .userInitiated).async {
                            try? stdinPipe.fileHandleForWriting.write(contentsOf: stdinData)
                            try? stdinPipe.fileHandleForWriting.close()
                        }
                    }
                    // 每条管道只有一个读取者；等两个读取者都收到 EOF 后才能快照，
                    // 避免短命令结束时与尚未追加数据的 readabilityHandler 竞态。
                    let readers = DispatchGroup()
                    for (pipe, buffer) in [(stdoutPipe, outBuffer), (stderrPipe, errBuffer)] {
                        DispatchQueue.global(qos: .userInitiated).async(group: readers) {
                            if let data = try? pipe.fileHandleForReading.readToEnd() {
                                buffer.append(data)
                            }
                        }
                    }
                    try? stdoutPipe.fileHandleForWriting.close()
                    try? stderrPipe.fileHandleForWriting.close()
                    proc.waitUntilExit()
                    if cancellationBox?.isCancelled == true {
                        // 取消时等待子进程树 SIGKILL 宽限期结束并收尾，避免孤儿继承写端引发永久死等。
                        _ = readers.wait(timeout: .now() + .milliseconds(1200))
                    } else {
                        readers.wait()
                    }
                    try? stdoutPipe.fileHandleForReading.close()
                    try? stderrPipe.fileHandleForReading.close()

                    let outStr = String(data: outBuffer.snapshot(), encoding: .utf8) ?? ""
                    let errStr = String(data: errBuffer.snapshot(), encoding: .utf8) ?? ""
                    continuation.resume(returning: ShellResult(exitCode: proc.terminationStatus, stdout: outStr, stderr: errStr))
                } catch {
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    try? stdoutPipe.fileHandleForReading.close()
                    try? stderrPipe.fileHandleForReading.close()
                    try? stdoutPipe.fileHandleForWriting.close()
                    try? stderrPipe.fileHandleForWriting.close()
                    continuation.resume(returning: ShellResult(exitCode: -1, stdout: "", stderr: error.localizedDescription))
                }
            }
        }
    }

    static func runShell(
        _ command: String,
        workingDirectory: String? = nil,
        extraEnv: [String: String] = [:]
    ) async -> ShellResult {
        await run(
            executable: "/bin/zsh",
            arguments: ["-c", command],
            workingDirectory: workingDirectory,
            extraEnv: extraEnv
        )
    }

    /// 流式执行命令，实时按行回调日志，支持取消
    static func stream(
        executable: String,
        arguments: [String],
        workingDirectory: String? = nil,
        extraEnv: [String: String] = [:],
        cancellationBox: ProcessCancellationBox? = nil,
        onLine: @escaping @Sendable (String, Bool) -> Void
    ) async -> ShellResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = arguments
                proc.environment = enrichedEnvironment(extra: extraEnv)
                if let workingDirectory, !workingDirectory.isEmpty {
                    proc.currentDirectoryURL = URL(fileURLWithPath: workingDirectory)
                }

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                proc.standardInput = FileHandle.nullDevice
                proc.standardOutput = stdoutPipe
                proc.standardError = stderrPipe

                let outStreamer = LineStreamer { line in onLine(line, false) }
                let errStreamer = LineStreamer { line in onLine(line, true) }

                stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    if !data.isEmpty { outStreamer.feed(data) }
                }
                stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    if !data.isEmpty { errStreamer.feed(data) }
                }

                do {
                    if cancellationBox?.isCancelled == true { throw CancellationError() }
                    try proc.run()
                    try? stdoutPipe.fileHandleForWriting.close()
                    try? stderrPipe.fileHandleForWriting.close()
                    cancellationBox?.attach(proc)
                    proc.waitUntilExit()
                    cancellationBox?.detach()

                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil

                    if cancellationBox?.isCancelled == true {
                        let drain = DispatchGroup()
                        for (pipe, streamer) in [(stdoutPipe, outStreamer), (stderrPipe, errStreamer)] {
                            DispatchQueue.global(qos: .utility).async(group: drain) {
                                if let rem = try? pipe.fileHandleForReading.readToEnd(), !rem.isEmpty {
                                    streamer.feed(rem)
                                }
                            }
                        }
                        _ = drain.wait(timeout: .now() + .milliseconds(1200))
                    } else {
                        if let remOut = try? stdoutPipe.fileHandleForReading.readToEnd(), !remOut.isEmpty {
                            outStreamer.feed(remOut)
                        }
                        if let remErr = try? stderrPipe.fileHandleForReading.readToEnd(), !remErr.isEmpty {
                            errStreamer.feed(remErr)
                        }
                    }
                    try? stdoutPipe.fileHandleForReading.close()
                    try? stderrPipe.fileHandleForReading.close()
                    try? stdoutPipe.fileHandleForWriting.close()
                    try? stderrPipe.fileHandleForWriting.close()
                    outStreamer.flush()
                    errStreamer.flush()

                    continuation.resume(returning: ShellResult(
                        exitCode: proc.terminationStatus,
                        stdout: outStreamer.allText(),
                        stderr: errStreamer.allText()
                    ))
                } catch {
                    cancellationBox?.detach()
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    try? stdoutPipe.fileHandleForReading.close()
                    try? stderrPipe.fileHandleForReading.close()
                    try? stdoutPipe.fileHandleForWriting.close()
                    try? stderrPipe.fileHandleForWriting.close()
                    continuation.resume(returning: ShellResult(exitCode: -1, stdout: "", stderr: error.localizedDescription))
                }
            }
        }
    }
}

nonisolated private final class DataCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }

    func snapshot() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

nonisolated private final class LineStreamer: @unchecked Sendable {
    private let lock = NSLock()
    private var partial = Data()
    private var full = Data()
    private let onLine: @Sendable (String) -> Void

    init(onLine: @escaping @Sendable (String) -> Void) {
        self.onLine = onLine
    }

    func feed(_ chunk: Data) {
        var linesToEmit: [String] = []
        lock.lock()
        // 保留末尾诊断与时间摘要，避免长构建在内存中无限重复保存原始输出。
        full.append(chunk)
        if full.count > 8_388_608 { full = Data(full.suffix(4_194_304)) }
        partial.append(chunk)
        if partial.count > 1_048_576, !partial.contains(0x0A) {
            partial = Data(partial.suffix(524_288))
        }
        while let newlineIndex = partial.firstIndex(of: 0x0A) {
            let lineData = partial.subdata(in: partial.startIndex..<newlineIndex)
            partial.removeSubrange(partial.startIndex...newlineIndex)
            if var str = String(data: lineData, encoding: .utf8) {
                str = str.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
                if !str.isEmpty {
                    linesToEmit.append(str)
                }
            }
        }
        lock.unlock()

        for line in linesToEmit {
            onLine(line)
        }
    }

    func flush() {
        var remaining: String?
        lock.lock()
        if !partial.isEmpty, var str = String(data: partial, encoding: .utf8) {
            str = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if !str.isEmpty { remaining = str }
            partial.removeAll()
        }
        lock.unlock()
        if let remaining {
            onLine(remaining)
        }
    }

    func allText() -> String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: full, as: UTF8.self)
    }
}
