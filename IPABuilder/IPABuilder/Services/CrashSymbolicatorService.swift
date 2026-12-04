import Foundation

nonisolated enum CrashLogFormat: String, Sendable, Hashable {
    case ipsJSON = "iOS .ips (JSON)"
    case legacyCrash = "Apple .crash"
    case manualAddresses = "手动堆栈地址"
}

nonisolated struct ParsedCrashImage: Identifiable, Sendable, Hashable {
    var id: String { "\(name)-\(uuid)-\(loadAddress)" }
    var name: String
    var uuid: String
    var arch: String
    var loadAddress: String
    var isMainApp: Bool
}

nonisolated struct ParsedCrashFrame: Identifiable, Sendable, Hashable {
    var id: Int { index }
    var index: Int
    var imageName: String
    var address: String
    var loadAddress: String
    var offset: UInt64
    var rawText: String
    var symbolicatedText: String? = nil
    var isAppFrame: Bool
}

nonisolated struct ParsedCrashLog: Sendable, Hashable {
    var format: CrashLogFormat
    var processName: String
    var bundleID: String
    var appVersion: String
    var osVersion: String
    var exceptionSummary: String
    var architecture: String
    var mainImage: ParsedCrashImage?
    var images: [ParsedCrashImage]
    var frames: [ParsedCrashFrame]
}

nonisolated struct DSYMVaultMatch: Sendable, Hashable {
    var recordID: UUID?
    var displayTitle: String
    var dsymPath: String
    var matchedUUID: String
}

nonisolated enum CrashSymbolicatorError: LocalizedError, Sendable {
    case invalidInput(String)
    case dsymNotFound(String)
    case dwarfBinaryMissing(String)
    case atosFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidInput(let msg): return msg
        case .dsymNotFound(let msg): return msg
        case .dwarfBinaryMissing(let msg): return msg
        case .atosFailed(let msg): return msg
        }
    }
}

/// 崩溃日志解析、沙盒 dSYM UUID 自动匹配与原生 `atos` 批量符号化引擎
nonisolated enum CrashSymbolicatorService {
    /// 规范化 UUID 为大写带连字符格式（兼容 32 位无连字符与 36 位标准格式）
    static func normalizeUUID(_ raw: String) -> String {
        let hex = raw.uppercased().filter { $0.isHexDigit }
        guard hex.count == 32 else { return raw.uppercased() }
        let idx1 = hex.index(hex.startIndex, offsetBy: 8)
        let idx2 = hex.index(idx1, offsetBy: 4)
        let idx3 = hex.index(idx2, offsetBy: 4)
        let idx4 = hex.index(idx3, offsetBy: 4)
        return "\(hex[..<idx1])-\(hex[idx1..<idx2])-\(hex[idx2..<idx3])-\(hex[idx3..<idx4])-\(hex[idx4...])"
    }

    /// 自动识别并解析 iOS 15+ `.ips` JSON 日志或传统 `.crash` 文本日志
    static func parseCrashLog(_ rawText: String) -> ParsedCrashLog? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("{") {
            if let ips = parseIPSJSON(trimmed) {
                return ips
            }
        }
        if let legacy = parseLegacyCrash(trimmed) {
            return legacy
        }
        return nil
    }

    /// 构造手动堆栈地址输入（用户直接粘贴 0x... 地址与加载基址）
    static func makeManualCrashLog(
        addressesText: String,
        loadAddress: String,
        arch: String = "arm64",
        processName: String = "App"
    ) -> ParsedCrashLog? {
        let hexPattern = #"0x[0-9A-Fa-f]+"#
        guard let regex = try? NSRegularExpression(pattern: hexPattern) else { return nil }
        let ns = addressesText as NSString
        let matches = regex.matches(in: addressesText, range: NSRange(location: 0, length: ns.length))
        let addrs = matches.map { ns.substring(with: $0.range) }
        guard !addrs.isEmpty else { return nil }

        let normLoad = normalizeHexAddress(loadAddress) ?? "0x100000000"
        let loadVal = parseHexUInt64(normLoad) ?? 0
        let frames: [ParsedCrashFrame] = addrs.enumerated().map { idx, addr in
            let addrVal = parseHexUInt64(addr) ?? loadVal
            let offset = addrVal >= loadVal ? (addrVal - loadVal) : 0
            return ParsedCrashFrame(
                index: idx,
                imageName: processName,
                address: addr,
                loadAddress: normLoad,
                offset: offset,
                rawText: "\(idx)  \(processName)  \(addr) (\(normLoad) + \(offset))",
                symbolicatedText: nil,
                isAppFrame: true
            )
        }

        let mainImg = ParsedCrashImage(
            name: processName,
            uuid: "",
            arch: arch,
            loadAddress: normLoad,
            isMainApp: true
        )
        return ParsedCrashLog(
            format: .manualAddresses,
            processName: processName,
            bundleID: "",
            appVersion: "",
            osVersion: "",
            exceptionSummary: "手动堆栈地址符号化（\(frames.count) 帧）",
            architecture: arch,
            mainImage: mainImg,
            images: [mainImg],
            frames: frames
        )
    }

    /// 按崩溃日志主镜像 UUID 在沙盒历史记录中自动反查匹配的 `.dSYM.zip`
    static func findMatchingDSYM(
        for targetUUID: String,
        in history: [BuildRecord]
    ) async -> DSYMVaultMatch? {
        let normalizedTarget = normalizeUUID(targetUUID)
        guard !normalizedTarget.isEmpty else { return nil }
        let fm = FileManager.default

        // 1. 优先 O(1) 命中已建立 UUID 索引的历史记录
        for rec in history {
            guard let dsymPath = rec.dsymZipPath, fm.fileExists(atPath: dsymPath) else { continue }
            if rec.dsymUUIDs.contains(where: { normalizeUUID($0) == normalizedTarget }) {
                return DSYMVaultMatch(
                    recordID: rec.id,
                    displayTitle: "\(rec.projectName) v\(rec.version) (\(rec.buildNumber))",
                    dsymPath: dsymPath,
                    matchedUUID: normalizedTarget
                )
            }
        }

        // 2. 兼容 v1.0.6 及更早未建索引的归档 `.dSYM.zip`（最多扫描最近 12 条有 dSYM 的历史记录）
        var scanned = 0
        for rec in history where rec.dsymUUIDs.isEmpty {
            guard let dsymPath = rec.dsymZipPath, fm.fileExists(atPath: dsymPath) else { continue }
            scanned += 1
            if scanned > 12 { break }
            let uuids = await extractUUIDsFromDSYM(at: dsymPath)
            if uuids.contains(normalizedTarget) {
                return DSYMVaultMatch(
                    recordID: rec.id,
                    displayTitle: "\(rec.projectName) v\(rec.version) (\(rec.buildNumber))",
                    dsymPath: dsymPath,
                    matchedUUID: normalizedTarget
                )
            }
        }
        return nil
    }

    /// 提取单个 `.dSYM` 目录或 `.dSYM.zip` 压缩包内的所有 DWARF UUID
    static func extractUUIDsFromDSYM(at path: String) async -> [String] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else { return [] }

        if path.lowercased().hasSuffix(".zip") {
            let tmpDir = fm.temporaryDirectory.appendingPathComponent("ipabuilder-uuid-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: tmpDir) }
            try? fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
            let unzip = await ShellRunner.run(
                executable: "/usr/bin/ditto",
                arguments: ["-x", "-k", path, tmpDir.path]
            )
            guard unzip.succeeded else { return [] }
            let dsymPaths = discoverDSYMBundles(in: tmpDir)
            var out: [String] = []
            for dsym in dsymPaths {
                let res = await ShellRunner.run(executable: "/usr/bin/dwarfdump", arguments: ["--uuid", dsym.path])
                if res.succeeded {
                    for u in BuildDiagnosticService.parseDwarfdumpUUIDs(from: res.stdout) where !out.contains(u) {
                        out.append(u)
                    }
                }
            }
            return out
        } else {
            let res = await ShellRunner.run(executable: "/usr/bin/dwarfdump", arguments: ["--uuid", path])
            guard res.succeeded else { return [] }
            return BuildDiagnosticService.parseDwarfdumpUUIDs(from: res.stdout)
        }
    }

    /// 调用 macOS 原生 `/usr/bin/atos` 批量还原崩溃日志中所有业务帧的源码文件名与行号
    static func symbolicate(
        log: ParsedCrashLog,
        dsymPath: String,
        archOverride: String? = nil,
        loadAddressOverride: String? = nil
    ) async throws -> ParsedCrashLog {
        let fm = FileManager.default
        guard fm.fileExists(atPath: dsymPath) else {
            throw CrashSymbolicatorError.dsymNotFound("指定的 dSYM 文件不存在：\(dsymPath)")
        }

        let workDir = fm.temporaryDirectory.appendingPathComponent("ipabuilder-sym-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: workDir) }

        let dsymBundles: [URL]
        if dsymPath.lowercased().hasSuffix(".zip") {
            try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
            let unzip = await ShellRunner.run(
                executable: "/usr/bin/ditto",
                arguments: ["-x", "-k", dsymPath, workDir.path]
            )
            guard unzip.succeeded else {
                throw CrashSymbolicatorError.dsymNotFound("解压 dSYM 压缩包失败：\(unzip.stderr)")
            }
            dsymBundles = discoverDSYMBundles(in: workDir)
        } else {
            dsymBundles = [URL(fileURLWithPath: dsymPath)]
        }

        guard !dsymBundles.isEmpty else {
            throw CrashSymbolicatorError.dwarfBinaryMissing("压缩包内未找到有效的 .dSYM 符号表")
        }

        let targetUUID = log.mainImage?.uuid ?? ""
        guard let dwarfBinary = await locateMatchingDWARFBinary(
            in: dsymBundles,
            preferredUUID: targetUUID,
            preferredName: log.processName
        ) else {
            throw CrashSymbolicatorError.dwarfBinaryMissing("未在 .dSYM 中找到可解析的 DWARF 符号二进制文件")
        }

        let arch = (archOverride?.isEmpty == false ? archOverride! : log.architecture)
        let effectiveArch = arch.isEmpty ? "arm64" : arch
        let appFrameIndices = log.frames.indices.filter { log.frames[$0].isAppFrame }
        guard !appFrameIndices.isEmpty else {
            return log
        }

        let loadAddr = normalizeHexAddress(loadAddressOverride)
            ?? normalizeHexAddress(log.mainImage?.loadAddress)
            ?? log.frames[appFrameIndices[0]].loadAddress

        let addresses = appFrameIndices.map { log.frames[$0].address }
        var args = ["-arch", effectiveArch, "-o", dwarfBinary.path, "-l", loadAddr]
        args.append(contentsOf: addresses)

        let res = await ShellRunner.run(executable: "/usr/bin/atos", arguments: args)
        guard res.succeeded else {
            throw CrashSymbolicatorError.atosFailed("atos 符号化执行失败：\(res.combinedOutput)")
        }

        let lines = res.stdout
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var updated = log
        for (offset, frameIdx) in appFrameIndices.enumerated() {
            guard offset < lines.count else { break }
            updated.frames[frameIdx].symbolicatedText = lines[offset]
        }
        return updated
    }

    // MARK: - iOS 15+ .ips JSON Parser

    private static func parseIPSJSON(_ text: String) -> ParsedCrashLog? {
        let lines = text.components(separatedBy: .newlines)
        guard lines.count >= 2 else { return nil }

        let headerLine = lines[0].trimmingCharacters(in: .whitespacesAndNewlines)
        let bodyString = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)

        let headerObj = (headerLine.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any]
        guard let bodyData = bodyString.data(using: .utf8),
              let body = (try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Any] else {
            return nil
        }

        let procName = (body["procName"] as? String)
            ?? (headerObj?["app_name"] as? String)
            ?? "App"
        let bundleID = (headerObj?["bundleID"] as? String)
            ?? ((body["coalitionName"] as? String) ?? "")
        let appVersion = (headerObj?["app_version"] as? String) ?? ""
        let osObj = body["osVersion"] as? [String: Any]
        let osVersion = (osObj?["train"] as? String)
            ?? (headerObj?["os_version"] as? String)
            ?? ""

        let exc = body["exception"] as? [String: Any]
        let excType = (exc?["type"] as? String) ?? ""
        let excSignal = (exc?["signal"] as? String) ?? ""
        let excSub = (exc?["subtype"] as? String) ?? ""
        let excSummary = [excType, excSignal, excSub].filter { !$0.isEmpty }.joined(separator: " · ")

        let rawImages = (body["usedImages"] as? [[String: Any]]) ?? []
        var images: [ParsedCrashImage] = []
        for img in rawImages {
            let name = (img["name"] as? String) ?? ""
            let uuidRaw = (img["uuid"] as? String) ?? ""
            let arch = (img["arch"] as? String) ?? "arm64"
            let base = (img["base"] as? NSNumber)?.uint64Value ?? 0
            let source = (img["source"] as? String) ?? ""
            let isMain = (source == "P") || (!name.isEmpty && name == procName)
            images.append(ParsedCrashImage(
                name: name.isEmpty ? "Unknown" : name,
                uuid: normalizeUUID(uuidRaw),
                arch: arch,
                loadAddress: String(format: "0x%llx", base),
                isMainApp: isMain
            ))
        }

        let mainImage = images.first(where: \.isMainApp) ?? images.first
        let faultingIndex = (body["faultingThread"] as? Int) ?? 0
        let threads = (body["threads"] as? [[String: Any]]) ?? []
        let targetThread = (faultingIndex >= 0 && faultingIndex < threads.count) ? threads[faultingIndex] : threads.first
        let rawFrames = (targetThread?["frames"] as? [[String: Any]]) ?? []

        var frames: [ParsedCrashFrame] = []
        for (idx, f) in rawFrames.enumerated() {
            let imgIdx = (f["imageIndex"] as? Int) ?? -1
            let imgOffset = (f["imageOffset"] as? NSNumber)?.uint64Value ?? 0
            let symbol = f["symbol"] as? String
            let image = (imgIdx >= 0 && imgIdx < images.count) ? images[imgIdx] : nil
            let base = parseHexUInt64(image?.loadAddress ?? "0x0") ?? 0
            let runtimeAddr = String(format: "0x%llx", base &+ imgOffset)
            let imgName = image?.name ?? "Unknown"
            let isApp = (image?.isMainApp == true) || (imgName == procName)
            let symLabel = symbol.map { " \($0)" } ?? ""
            frames.append(ParsedCrashFrame(
                index: idx,
                imageName: imgName,
                address: runtimeAddr,
                loadAddress: image?.loadAddress ?? "0x0",
                offset: imgOffset,
                rawText: "\(idx)  \(imgName)  \(runtimeAddr) (\(image?.loadAddress ?? "0x0") + \(imgOffset))\(symLabel)",
                symbolicatedText: isApp ? nil : symbol,
                isAppFrame: isApp
            ))
        }

        return ParsedCrashLog(
            format: .ipsJSON,
            processName: procName,
            bundleID: bundleID,
            appVersion: appVersion,
            osVersion: osVersion,
            exceptionSummary: excSummary.isEmpty ? "Thread \(faultingIndex) Crashed" : excSummary,
            architecture: mainImage?.arch ?? "arm64",
            mainImage: mainImage,
            images: images,
            frames: frames
        )
    }

    // MARK: - Legacy Apple .crash Parser

    private static func parseLegacyCrash(_ text: String) -> ParsedCrashLog? {
        guard text.contains("Binary Images:") || text.contains("Crashed:") || text.contains("Exception Type:") else {
            return nil
        }

        func headerValue(_ prefix: String) -> String {
            for line in text.components(separatedBy: .newlines) {
                if line.hasPrefix(prefix) {
                    return line.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            return ""
        }

        let procRaw = headerValue("Process:")
        let processName = procRaw.components(separatedBy: " [").first?.trimmingCharacters(in: .whitespaces) ?? "App"
        let bundleID = headerValue("Identifier:")
        let version = headerValue("Version:")
        let osVersion = headerValue("OS Version:")
        let excType = headerValue("Exception Type:")
        let codeType = headerValue("Code Type:").lowercased()
        let arch = codeType.contains("arm-64") || codeType.contains("arm64") ? "arm64" : "arm64"

        // 解析 Binary Images
        var images: [ParsedCrashImage] = []
        let imgPattern = #"^\s*(0x[0-9A-Fa-f]+)\s*-\s*0x[0-9A-Fa-f]+\s+\+?(\S+)\s+(\S+)\s+<([0-9A-Fa-f-]+)>"#
        if let regex = try? NSRegularExpression(pattern: imgPattern, options: [.anchorsMatchLines]) {
            let ns = text as NSString
            for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                guard m.numberOfRanges >= 5 else { continue }
                let load = ns.substring(with: m.range(at: 1))
                let name = ns.substring(with: m.range(at: 2))
                let imgArch = ns.substring(with: m.range(at: 3))
                let uuid = normalizeUUID(ns.substring(with: m.range(at: 4)))
                images.append(ParsedCrashImage(
                    name: name,
                    uuid: uuid,
                    arch: imgArch,
                    loadAddress: load,
                    isMainApp: name == processName
                ))
            }
        }
        let mainImage = images.first(where: \.isMainApp) ?? images.first

        // 解析崩溃线程栈帧
        var frames: [ParsedCrashFrame] = []
        let lines = text.components(separatedBy: .newlines)
        var inCrashedThread = false
        let framePattern = #"^\s*(\d+)\s+(\S+)\s+(0x[0-9A-Fa-f]+)\s+(0x[0-9A-Fa-f]+)\s*\+\s*(\d+)"#
        let frameRegex = try? NSRegularExpression(pattern: framePattern)

        for line in lines {
            if line.contains("Thread ") && line.contains("Crashed:") {
                inCrashedThread = true
                continue
            }
            if inCrashedThread {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("Thread ") || trimmed.hasPrefix("Binary Images:") {
                    if !frames.isEmpty { break }
                    continue
                }
                let nsLine = line as NSString
                if let regex = frameRegex,
                   let m = regex.firstMatch(in: line, range: NSRange(location: 0, length: nsLine.length)),
                   m.numberOfRanges >= 6 {
                    let idx = Int(nsLine.substring(with: m.range(at: 1))) ?? frames.count
                    let imgName = nsLine.substring(with: m.range(at: 2))
                    let addr = nsLine.substring(with: m.range(at: 3))
                    let load = nsLine.substring(with: m.range(at: 4))
                    let offset = UInt64(nsLine.substring(with: m.range(at: 5))) ?? 0
                    let isApp = (imgName == processName) || (imgName == mainImage?.name)
                    frames.append(ParsedCrashFrame(
                        index: idx,
                        imageName: imgName,
                        address: addr,
                        loadAddress: load,
                        offset: offset,
                        rawText: trimmed,
                        symbolicatedText: nil,
                        isAppFrame: isApp
                    ))
                }
            }
        }

        guard !images.isEmpty || !frames.isEmpty else { return nil }
        return ParsedCrashLog(
            format: .legacyCrash,
            processName: processName,
            bundleID: bundleID,
            appVersion: version,
            osVersion: osVersion,
            exceptionSummary: excType.isEmpty ? "Crash Report" : excType,
            architecture: mainImage?.arch ?? arch,
            mainImage: mainImage,
            images: images,
            frames: frames
        )
    }

    // MARK: - Helpers

    private static func discoverDSYMBundles(in dirURL: URL) -> [URL] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: dirURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var bundles: [URL] = []
        for case let url as URL in enumerator {
            if url.pathExtension == "dSYM" {
                bundles.append(url)
                enumerator.skipDescendants()
            }
        }
        return bundles.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func locateMatchingDWARFBinary(
        in dsymBundles: [URL],
        preferredUUID: String,
        preferredName: String
    ) async -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        for bundle in dsymBundles {
            let dwarfDir = bundle.appendingPathComponent("Contents/Resources/DWARF")
            if let files = try? fm.contentsOfDirectory(atPath: dwarfDir.path) {
                for f in files where !f.hasPrefix(".") {
                    candidates.append(dwarfDir.appendingPathComponent(f))
                }
            }
        }
        guard !candidates.isEmpty else { return nil }

        let normPreferred = normalizeUUID(preferredUUID)
        if !normPreferred.isEmpty {
            for bin in candidates {
                let res = await ShellRunner.run(executable: "/usr/bin/dwarfdump", arguments: ["--uuid", bin.path])
                if res.succeeded {
                    let uuids = BuildDiagnosticService.parseDwarfdumpUUIDs(from: res.stdout)
                    if uuids.contains(normPreferred) {
                        return bin
                    }
                }
            }
        }
        if let named = candidates.first(where: { $0.lastPathComponent == preferredName }) {
            return named
        }
        return candidates.first
    }

    private static func normalizeHexAddress(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.lowercased().hasPrefix("0x") { return trimmed }
        if trimmed.allSatisfy(\.isHexDigit) { return "0x\(trimmed)" }
        return nil
    }

    private static func parseHexUInt64(_ raw: String) -> UInt64? {
        let clean = raw.lowercased().hasPrefix("0x") ? String(raw.dropFirst(2)) : raw
        return UInt64(clean, radix: 16)
    }
}
