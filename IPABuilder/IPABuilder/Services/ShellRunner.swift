import Foundation

nonisolated struct ShellResult: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String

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
            proc.terminate()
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
        if let proc, proc.isRunning {
            proc.terminate()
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
        return env
    }

    static func run(
        executable: String,
        arguments: [String],
        workingDirectory: String? = nil,
        extraEnv: [String: String] = [:]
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
                proc.standardOutput = stdoutPipe
                proc.standardError = stderrPipe

                let outBuffer = DataCollector()
                let errBuffer = DataCollector()

                stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    if !data.isEmpty { outBuffer.append(data) }
                }
                stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    if !data.isEmpty { errBuffer.append(data) }
                }

                do {
                    try proc.run()
                    proc.waitUntilExit()
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    if let remOut = try? stdoutPipe.fileHandleForReading.readToEnd(), !remOut.isEmpty {
                        outBuffer.append(remOut)
                    }
                    if let remErr = try? stderrPipe.fileHandleForReading.readToEnd(), !remErr.isEmpty {
                        errBuffer.append(remErr)
                    }
                    try? stdoutPipe.fileHandleForReading.close()
                    try? stderrPipe.fileHandleForReading.close()
                    try? stdoutPipe.fileHandleForWriting.close()
                    try? stderrPipe.fileHandleForWriting.close()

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

                cancellationBox?.attach(proc)
                do {
                    try proc.run()
                    proc.waitUntilExit()
                    cancellationBox?.detach()

                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil

                    if let remOut = try? stdoutPipe.fileHandleForReading.readToEnd(), !remOut.isEmpty {
                        outStreamer.feed(remOut)
                    }
                    if let remErr = try? stderrPipe.fileHandleForReading.readToEnd(), !remErr.isEmpty {
                        errStreamer.feed(remErr)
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
        full.append(chunk)
        partial.append(chunk)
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
        return String(data: full, encoding: .utf8) ?? ""
    }
}
