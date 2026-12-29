import Foundation
import Darwin

// MARK: - 有界安全文本读取器（基于文件描述符非阻塞防跟随分块读取，防止 FIFO/符号链接/超限文件/短读隐患）

nonisolated enum SafeBoundedFileReadError: LocalizedError, Sendable {
    case notRegularFile
    case exceedsSizeLimit(maxBytes: Int)
    case invalidUTF8Encoding
    case invalidSizeLimit
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .notRegularFile:
            return "目标不是受允许的普通文件（拒绝目录、符号链接或特殊设备文件）"
        case .exceedsSizeLimit(let maxBytes):
            if maxBytes >= 1024 * 1024 {
                return "文件体积超过 \(max(1, maxBytes / (1024 * 1024))) MB 安全上限，已拒绝读取"
            }
            return "文件体积超过 \(maxBytes) 字节安全上限，已拒绝读取"
        case .invalidUTF8Encoding:
            return "文件不是有效的 UTF-8 文本编码，无法解析"
        case .invalidSizeLimit:
            return "读取上限参数无效"
        case .unreadable(let msg):
            return "无法读取文件：\(msg)"
        }
    }
}

nonisolated enum SafeBoundedTextReader {
    static let defaultCrashLogMaxBytes = 4 * 1024 * 1024

    /// 按「上限 + 1 字节」严格限量读取普通 UTF-8 文件：
    /// - 对已打开的文件描述符执行 `O_NONBLOCK | O_NOFOLLOW` + `fstat(S_ISREG)` 校验，消除检查与打开之间的 TOCTOU 及 FIFO 阻塞；
    /// - 分块循环读取直至 EOF 或达到 `maxBytes + 1`（防短读截断），每块响应 `Task.isCancelled`。
    static func readUTF8(at url: URL, maxBytes: Int = defaultCrashLogMaxBytes) throws -> String {
        guard maxBytes > 0, maxBytes < Int.max else {
            throw SafeBoundedFileReadError.invalidSizeLimit
        }
        let path = url.path
        let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            let err = errno
            if err == ELOOP || err == EISDIR {
                throw SafeBoundedFileReadError.notRegularFile
            }
            throw SafeBoundedFileReadError.unreadable(String(cString: strerror(err)))
        }
        defer { Darwin.close(fd) }
        return try readUTF8(fromOpenDescriptor: fd, maxBytes: maxBytes)
    }

    static func readUTF8(fromOpenDescriptor fd: Int32, maxBytes: Int) throws -> String {
        guard maxBytes > 0, maxBytes < Int.max else {
            throw SafeBoundedFileReadError.invalidSizeLimit
        }
        var st = stat()
        guard Darwin.fstat(fd, &st) == 0 else {
            throw SafeBoundedFileReadError.unreadable(String(cString: strerror(errno)))
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw SafeBoundedFileReadError.notRegularFile
        }
        if st.st_size > Int64(maxBytes) {
            throw SafeBoundedFileReadError.exceedsSizeLimit(maxBytes: maxBytes)
        }

        let targetCap = min(maxBytes + 1, max(1024, Int(max(0, st.st_size))))
        var buffer = Data()
        buffer.reserveCapacity(targetCap)

        let chunkSize = min(65_536, maxBytes + 1)
        var chunk = [UInt8](repeating: 0, count: chunkSize)
        var eagainRetries = 0

        while buffer.count <= maxBytes {
            if Task.isCancelled {
                throw CancellationError()
            }
            let remaining = (maxBytes + 1) - buffer.count
            let toRead = min(chunkSize, remaining)
            let bytesRead = chunk.withUnsafeMutableBytes { rawBuf -> Int in
                guard let base = rawBuf.baseAddress else { return -1 }
                return Darwin.read(fd, base, toRead)
            }
            if bytesRead > 0 {
                eagainRetries = 0
                buffer.append(chunk, count: bytesRead)
                if buffer.count > maxBytes {
                    throw SafeBoundedFileReadError.exceedsSizeLimit(maxBytes: maxBytes)
                }
            } else if bytesRead == 0 {
                break
            } else {
                let err = errno
                if err == EINTR {
                    continue
                }
                if err == EAGAIN || err == EWOULDBLOCK {
                    eagainRetries += 1
                    if eagainRetries > 5 {
                        throw SafeBoundedFileReadError.unreadable("文件读取阻塞超时")
                    }
                    continue
                }
                throw SafeBoundedFileReadError.unreadable(String(cString: strerror(err)))
            }
        }

        guard let text = String(data: buffer, encoding: .utf8) else {
            throw SafeBoundedFileReadError.invalidUTF8Encoding
        }
        return text
    }
}

// MARK: - 外置构建日志归档仓库（目录描述符校验 + 0600 独占原子落盘 + 提交后仅回收受管普通文件）

nonisolated enum BuildLogArchiveStore {
    static let directoryName = "BuildLogs"
    static let maxPersistedLogBytes = 512 * 1024 // 512 KiB
    static let maxInlinePreviewBytes = 1024      // 1 KiB
    private static let truncationNotice = "\n... [日志超过上限，已按安全边界截断]"

    private static let userPathRegex = try? NSRegularExpression(pattern: #"/Users/[^/\s"'`}\]]+/"#)
    private static let urlUserinfoRegex = try? NSRegularExpression(
        pattern: #"([a-zA-Z][a-zA-Z0-9+.-]*://)[^\s/@"'`<>]+@"#
    )
    private static let urlSensitiveQueryRegex = try? NSRegularExpression(
        pattern: #"(?i)([?&](?:access[_-]?token|token|api[_-]?key|apikey|key|secret|password|passwd|pwd|sig|signature|auth|authorization|credential|x-amz-credential|x-amz-signature|x-amz-security-token)=)[^&\s"'`<>#]+"#
    )
    private static let webhookPathTokenRegex = try? NSRegularExpression(
        pattern: #"(?i)(https?://[^\s"'`<>]+/(?:open-apis/bot/v\d+/hook|services/[A-Za-z0-9]+/[A-Za-z0-9]+|api/webhooks/[0-9]+|webhooks?|hooks?)/)[^\s/?#"'`<>]+"#
    )
    private static let wholeLineSensitiveHeaderRegex = try? NSRegularExpression(
        pattern: #"(?im)(\b(?:authorization|proxy-authorization|cookie|set-cookie|x-[a-z0-9_-]*(?:token|key|secret|auth|api|company|signature)[a-z0-9_-]*)\s*:\s*)[^\r\n]*"#
    )
    private static let authHeaderRegex = try? NSRegularExpression(
        pattern: #"(?i)\b(Bearer|Basic)\s+[^\s"'`,;}\]]+"#
    )
    private static let providerTokenRegex = try? NSRegularExpression(
        pattern: #"\b(?:AKIA[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9]{12,}|github_pat_[A-Za-z0-9_]{20,}|xox[baprs]-[A-Za-z0-9\-]{10,}|sk-[A-Za-z0-9]{16,})\b"#
    )
    private static let keyValueSecretRegex = try? NSRegularExpression(
        pattern: #"(?i)("?(?:password|passwd|pwd|api[_-]?key|access[_-]?token|refresh[_-]?token|id[_-]?token|token|secret|signing[_-]?secret|client[_-]?secret|auth[_-]?key|authorization|cookie|set-cookie|private[_-]?key|session[_-]?id)"?\s*[:=]\s*)(?:"(?:\\.|[^"\\\r\n])*"|'(?:\\.|[^'\\\r\n])*'|[^\s,;'"`}\]]+)"#
    )
    private static let sensitiveJSONKeyRegex = try? NSRegularExpression(
        pattern: #"(?i)^(?:password|passwd|pwd|api[_-]?key|access[_-]?token|refresh[_-]?token|id[_-]?token|token|secret|signing[_-]?secret|client[_-]?secret|auth[_-]?key|authorization|cookie|set-cookie|private[_-]?key|session[_-]?id)$"#
    )

    static func logsDirectory(in storageDirectory: URL) -> URL {
        storageDirectory.appendingPathComponent(directoryName, isDirectory: true)
    }

    static func logFileURL(for recordID: UUID, in storageDirectory: URL) -> URL {
        logsDirectory(in: storageDirectory).appendingPathComponent("\(recordID.uuidString).log")
    }

    private static func isSensitiveJSONKey(_ key: String) -> Bool {
        guard let regex = sensitiveJSONKeyRegex else { return false }
        let range = NSRange(key.startIndex..., in: key)
        return regex.firstMatch(in: key, range: range) != nil
    }

    private static func redactJSONValue(_ value: Any) -> Any {
        if let dict = value as? [String: Any] {
            var updated: [String: Any] = [:]
            updated.reserveCapacity(dict.count)
            for (k, v) in dict {
                if isSensitiveJSONKey(k) {
                    updated[k] = "<REDACTED>"
                } else {
                    updated[k] = redactJSONValue(v)
                }
            }
            return updated
        }
        if let array = value as? [Any] {
            return array.map { redactJSONValue($0) }
        }
        return value
    }

    private static func redactStructuredJSONIfValid(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (trimmed.hasPrefix("{") && trimmed.hasSuffix("}"))
                || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")),
              let data = trimmed.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data, options: []) else {
            return nil
        }
        let scrubbed = redactJSONValue(parsed)
        guard JSONSerialization.isValidJSONObject(scrubbed),
              let outData = try? JSONSerialization.data(withJSONObject: scrubbed, options: [.sortedKeys]),
              let outText = String(data: outData, encoding: .utf8) else {
            return nil
        }
        return outText
    }

    /// 脱敏构建日志中的本机用户名路径、URL 凭据/查询令牌/Webhook 路径、整行 Cookie/自定义鉴权头、平台令牌、键值/结构化 JSON 及当前已配置的全部秘密值。
    /// - Parameter exactSecrets: 本次外发前冻结的敏感凭据（含可能短于 4 字符的安装密码），不受普通构建日志 4 字符阈值限制。
    static func sanitize(
        _ raw: String,
        knownSecrets: [String] = [],
        exactSecrets: [String] = [],
        customHeaderNames: [String] = []
    ) -> String {
        guard !raw.isEmpty else { return "" }
        var result: String
        if let scrubbedWholeJSON = redactStructuredJSONIfValid(raw) {
            result = scrubbedWholeJSON
        } else if raw.contains("{") || raw.contains("[") {
            let lines = raw.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            var rebuilt: [String] = []
            rebuilt.reserveCapacity(lines.count)
            for lineSub in lines {
                let line = String(lineSub)
                if let scrubbedLine = redactStructuredJSONIfValid(line) {
                    rebuilt.append(scrubbedLine)
                } else {
                    rebuilt.append(line)
                }
            }
            result = rebuilt.joined(separator: "\n")
        } else {
            result = raw
        }

        // 先按已配置的真实秘密值精确脱敏（按长度降序，覆盖原始值与百分号编码形式；exactSecrets 不跳过短密码）
        if !knownSecrets.isEmpty || !exactSecrets.isEmpty {
            var expanded = Set<String>()
            for rawSecret in knownSecrets {
                let trimmed = rawSecret.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.count >= 4 else { continue }
                expanded.insert(trimmed)
                if let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                   encoded != trimmed, encoded.count >= 4 {
                    expanded.insert(encoded)
                }
            }
            for rawSecret in exactSecrets {
                let trimmed = rawSecret.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                expanded.insert(trimmed)
                if let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                   encoded != trimmed, !encoded.isEmpty {
                    expanded.insert(encoded)
                }
            }
            for secret in expanded.sorted(by: { $0.count > $1.count }) {
                if result.contains(secret) {
                    result = result.replacingOccurrences(of: secret, with: "<REDACTED>")
                }
            }
        }
        // 按已配置的自定义鉴权请求头名称脱敏整行头值
        for headerName in Set(customHeaderNames.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !headerName.isEmpty {
            let escaped = NSRegularExpression.escapedPattern(for: headerName)
            if let regex = try? NSRegularExpression(pattern: "(?im)(\\b\(escaped)\\s*:\\s*)[^\\r\\n]*") {
                let range = NSRange(result.startIndex..., in: result)
                result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "$1<REDACTED>")
            }
        }

        if let regex = userPathRegex {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "/Users/<user>/")
        }
        if let regex = urlUserinfoRegex {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "$1<REDACTED>@")
        }
        if let regex = urlSensitiveQueryRegex {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "$1<REDACTED>")
        }
        if let regex = webhookPathTokenRegex {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "$1<REDACTED>")
        }
        if let regex = wholeLineSensitiveHeaderRegex {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "$1<REDACTED>")
        }
        if let regex = authHeaderRegex {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "$1 <REDACTED>")
        }
        if let regex = providerTokenRegex {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "<REDACTED>")
        }
        if let regex = keyValueSecretRegex {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "$1<REDACTED>")
        }
        return result
    }

    /// 严格按 UTF-8 标量边界安全截断文本，杜绝多字节中文或表情被腰斩导致非法编码。
    static func truncateUTF8(_ text: String, maxBytes: Int, appendNotice: String? = nil) -> (text: String, wasTruncated: Bool) {
        guard maxBytes > 0 else { return ("", !text.isEmpty) }
        if text.utf8.count <= maxBytes {
            return (text, false)
        }
        let notice = appendNotice ?? ""
        let noticeBytes = notice.utf8.count
        let budget = max(0, maxBytes - noticeBytes)
        var consumed = 0
        var endIndex = text.startIndex
        for idx in text.unicodeScalars.indices {
            let scalarLen = text.unicodeScalars[idx].utf8.count
            if consumed + scalarLen > budget { break }
            consumed += scalarLen
            endIndex = text.unicodeScalars.index(after: idx)
        }
        let prefix = String(text[..<endIndex])
        if noticeBytes <= maxBytes {
            return (prefix + notice, true)
        }
        return (prefix, true)
    }

    /// 为 state.json 生成 ≤ 1 KiB 的脱敏内联摘要：
    /// - `externalized == true`：成功外置后的摘要（可带外置标识）；
    /// - `includeWriteFailureNotice == true`：外置失败降级摘要（绝不同时宣称“已外置归档”）；
    /// - 短日志内联模式：直接脱敏并按字节上限安全截断。
    static func inlinePreview(
        from rawText: String,
        externalized: Bool = true,
        includeWriteFailureNotice: Bool = false,
        knownSecrets: [String] = [],
        customHeaderNames: [String] = []
    ) -> String {
        let sanitized = sanitize(rawText, knownSecrets: knownSecrets, customHeaderNames: customHeaderNames)
        let maxBytes = maxInlinePreviewBytes

        if !externalized && !includeWriteFailureNotice {
            return truncateUTF8(sanitized, maxBytes: maxBytes).text
        }

        let prefixTag = includeWriteFailureNotice
            ? "[外置日志写入失败，仅保留脱敏摘要]\n"
            : "[完整日志已外置归档] …\n"

        if !includeWriteFailureNotice && sanitized.utf8.count <= maxBytes {
            return sanitized
        }
        if includeWriteFailureNotice && prefixTag.utf8.count + sanitized.utf8.count <= maxBytes {
            return prefixTag + sanitized
        }

        let tailBudget = max(64, maxBytes - prefixTag.utf8.count)
        var tailScalars: [Unicode.Scalar] = []
        var consumed = 0
        for scalar in sanitized.unicodeScalars.reversed() {
            let len = scalar.utf8.count
            if consumed + len > tailBudget { break }
            consumed += len
            tailScalars.append(scalar)
        }
        let tail = String(String.UnicodeScalarView(tailScalars.reversed()))
        return prefixTag + tail
    }

    /// 打开并验证受管 `BuildLogs` 真实目录描述符（拒绝符号链接与非目录，绝不越界到受管根之外）。
    private static func openVerifiedLogsDirectory(
        in storageDirectory: URL,
        createIfMissing: Bool
    ) throws -> Int32 {
        let resolvedRoot = storageDirectory.resolvingSymlinksInPath()
        let rootFD = Darwin.open(resolvedRoot.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard rootFD >= 0 else {
            throw SafeBoundedFileReadError.unreadable("无法访问配置根目录：\(String(cString: strerror(errno)))")
        }
        defer { Darwin.close(rootFD) }

        var dirFD = Darwin.openat(rootFD, directoryName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if dirFD < 0 {
            let err = errno
            if err == ENOENT && createIfMissing {
                guard Darwin.mkdirat(rootFD, directoryName, 0o700) == 0 || errno == EEXIST else {
                    throw SafeBoundedFileReadError.unreadable("无法创建 BuildLogs 目录：\(String(cString: strerror(errno)))")
                }
                dirFD = Darwin.openat(rootFD, directoryName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            if dirFD < 0 {
                let finalErr = errno
                if finalErr == ELOOP || finalErr == ENOTDIR {
                    throw SafeBoundedFileReadError.notRegularFile
                }
                throw SafeBoundedFileReadError.unreadable("无法打开受管 BuildLogs 目录：\(String(cString: strerror(finalErr)))")
            }
        }
        return dirFD
    }

    /// 先脱敏并按 UTF-8 安全字节截断，再在已验证的 `BuildLogs` 目录描述符内以 `O_CREAT | O_EXCL | O_NOFOLLOW` 创建 0600 临时文件并原子替换。
    @discardableResult
    static func writeLog(
        _ rawText: String,
        for recordID: UUID,
        in storageDirectory: URL,
        knownSecrets: [String] = [],
        customHeaderNames: [String] = [],
        closeOp: (Int32) -> Int32 = { Darwin.close($0) },
        renameOp: (Int32, String, Int32, String) -> Int32 = { fromDir, fromName, toDir, toName in
            Darwin.renameat(fromDir, fromName, toDir, toName)
        }
    ) throws -> String {
        let dirFD = try openVerifiedLogsDirectory(in: storageDirectory, createIfMissing: true)
        defer { Darwin.close(dirFD) }

        let sanitized = sanitize(rawText, knownSecrets: knownSecrets, customHeaderNames: customHeaderNames)
        let bounded = truncateUTF8(sanitized, maxBytes: maxPersistedLogBytes, appendNotice: truncationNotice).text
        let payload = Data(bounded.utf8)

        let destName = "\(recordID.uuidString).log"
        // 若目标路径已存在，必须校验它是真实普通文件，绝不替换符号链接或目录
        var existingStat = stat()
        if Darwin.fstatat(dirFD, destName, &existingStat, AT_SYMLINK_NOFOLLOW) == 0 {
            guard (existingStat.st_mode & S_IFMT) == S_IFREG else {
                throw SafeBoundedFileReadError.notRegularFile
            }
        } else if errno != ENOENT {
            throw SafeBoundedFileReadError.unreadable(String(cString: strerror(errno)))
        }

        let tempName = ".\(recordID.uuidString).\(UUID().uuidString).tmp"
        var tmpFD = Darwin.openat(dirFD, tempName, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard tmpFD >= 0 else {
            throw SafeBoundedFileReadError.unreadable("无法独占创建临时日志文件：\(String(cString: strerror(errno)))")
        }
        var needsTempCleanup = true
        defer {
            if tmpFD >= 0 {
                _ = closeOp(tmpFD)
                tmpFD = -1
            }
            if needsTempCleanup {
                _ = Darwin.unlinkat(dirFD, tempName, 0)
            }
        }

        guard Darwin.fchmod(tmpFD, 0o600) == 0 else {
            throw SafeBoundedFileReadError.unreadable("无法设置日志文件 0600 权限：\(String(cString: strerror(errno)))")
        }
        try payload.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var written = 0
            while written < payload.count {
                let n = Darwin.write(tmpFD, base.advanced(by: written), payload.count - written)
                if n > 0 {
                    written += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    throw SafeBoundedFileReadError.unreadable("写入日志文件失败：\(String(cString: strerror(errno)))")
                }
            }
        }
        guard Darwin.fsync(tmpFD) == 0 else {
            throw SafeBoundedFileReadError.unreadable("刷盘日志文件失败：\(String(cString: strerror(errno)))")
        }
        var tmpStat = stat()
        guard Darwin.fstat(tmpFD, &tmpStat) == 0, (tmpStat.st_mode & 0o777) == 0o600 else {
            throw SafeBoundedFileReadError.unreadable("日志文件权限校验未满足 0600")
        }

        // 单一描述符所有权：在 renameat 前仅关闭一次并立刻清零句柄，避免 rename 失败后二次关闭已被复用的 FD
        let fdToClose = tmpFD
        tmpFD = -1
        guard closeOp(fdToClose) == 0 else {
            throw SafeBoundedFileReadError.unreadable("关闭临时日志文件失败：\(String(cString: strerror(errno)))")
        }

        guard renameOp(dirFD, tempName, dirFD, destName) == 0 else {
            let err = errno
            throw SafeBoundedFileReadError.unreadable("原子替换日志文件失败：\(String(cString: strerror(err)))")
        }
        needsTempCleanup = false

        return inlinePreview(from: bounded, externalized: true, includeWriteFailureNotice: false)
    }

    /// 按需读取单条构建记录的外置日志（基于受管目录描述符 + `O_NOFOLLOW | O_NONBLOCK` + 普通文件校验）。
    static func readLog(for recordID: UUID, in storageDirectory: URL) -> String? {
        guard let dirFD = try? openVerifiedLogsDirectory(in: storageDirectory, createIfMissing: false) else {
            return nil
        }
        defer { Darwin.close(dirFD) }
        let fileName = "\(recordID.uuidString).log"
        let fd = Darwin.openat(dirFD, fileName, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        return try? SafeBoundedTextReader.readUTF8(fromOpenDescriptor: fd, maxBytes: maxPersistedLogBytes + 4096)
    }

    /// 仅在 `state.json` 成功提交后调用：
    /// - 严格在已验证的真实 `BuildLogs` 目录描述符内枚举；
    /// - 仅对确认是普通文件（`S_ISREG`、非符号链接、非同名目录）且不在 `activeRecordIDs` 中的受管 `<UUID>.log` 调用 `unlinkat`，绝不递归删目录。
    @discardableResult
    static func reclaimOrphanedLogs(
        keeping activeRecordIDs: Set<UUID>,
        in storageDirectory: URL
    ) -> Int {
        guard let dirFD = try? openVerifiedLogsDirectory(in: storageDirectory, createIfMissing: false) else {
            return 0
        }
        defer { Darwin.close(dirFD) }

        let dupFD = Darwin.dup(dirFD)
        guard dupFD >= 0, let dirPtr = Darwin.fdopendir(dupFD) else {
            if dupFD >= 0 { Darwin.close(dupFD) }
            return 0
        }
        defer { Darwin.closedir(dirPtr) }

        var removed = 0
        while let entry = Darwin.readdir(dirPtr) {
            let name = withUnsafePointer(to: entry.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { cStr in
                    String(cString: cStr)
                }
            }
            guard name.hasSuffix(".log"), !name.hasPrefix(".") else { continue }
            let stem = String(name.dropLast(4))
            guard let id = UUID(uuidString: stem) else { continue }
            guard !activeRecordIDs.contains(id) else { continue }

            var st = stat()
            guard Darwin.fstatat(dirFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            // 仅删除受管普通文件，严禁删除符号链接或同名目录
            guard (st.st_mode & S_IFMT) == S_IFREG else { continue }

            if Darwin.unlinkat(dirFD, name, 0) == 0 {
                removed += 1
            }
        }
        return removed
    }
}
