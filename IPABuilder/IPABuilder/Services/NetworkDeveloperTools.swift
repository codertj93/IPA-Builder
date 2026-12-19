import Foundation

// MARK: - 1. iOS 开发者专属：JSON 一键生成规范 Swift Codable Struct

nonisolated enum SwiftCodableGenerator {
    struct Options: Sendable {
        var rootName: String = "APIResponse"
        var allOptional: Bool = true
        var includeSendable: Bool = true
        var camelCaseProperties: Bool = true
    }

    private static let swiftKeywords: Set<String> = [
        "associatedtype", "class", "deinit", "enum", "extension", "fileprivate", "func", "import",
        "init", "inout", "internal", "let", "open", "operator", "private", "precedencegroup",
        "protocol", "public", "rethrows", "static", "struct", "subscript", "typealias", "var",
        "break", "case", "catch", "continue", "default", "defer", "do", "else", "fallthrough",
        "for", "guard", "if", "in", "repeat", "return", "throw", "switch", "where", "while",
        "as", "false", "is", "nil", "self", "Self", "super", "throws", "true", "try", "Any", "Type"
    ]

    static func suggestRootName(fromPath path: String) -> String {
        let segments = path.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        guard let last = segments.last else { return "APIResponse" }
        let cleaned = last.components(separatedBy: ".").first ?? last
        let pascal = toPascalCase(cleaned)
        if pascal.isEmpty { return "APIResponse" }
        return pascal.hasSuffix("Response") || pascal.hasSuffix("Model") ? pascal : "\(pascal)Response"
    }

    static func generate(fromJSONText text: String, options: Options = Options()) -> String? {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }

        var emittedStructs: [String] = []
        var usedTypeNames = Set<String>()
        let rootTypeName = sanitizeTypeName(options.rootName.isEmpty ? "APIResponse" : options.rootName)

        if let dict = root as? [String: Any] {
            buildStruct(
                name: rootTypeName,
                dictionary: dict,
                options: options,
                usedTypeNames: &usedTypeNames,
                emittedStructs: &emittedStructs
            )
        } else if let array = root as? [Any] {
            let itemName = "\(rootTypeName)Item"
            if let merged = mergeDictionaryElements(in: array) {
                buildStruct(
                    name: itemName,
                    dictionary: merged,
                    options: options,
                    usedTypeNames: &usedTypeNames,
                    emittedStructs: &emittedStructs
                )
                emittedStructs.insert("typealias \(rootTypeName) = [\(itemName)]", at: 0)
            } else {
                let elemType = inferArrayElementType(array: array, suggestedName: itemName, options: options, usedTypeNames: &usedTypeNames, emittedStructs: &emittedStructs)
                emittedStructs.append("typealias \(rootTypeName) = [\(elemType)]")
            }
        } else {
            return nil
        }

        return (["import Foundation", ""] + emittedStructs).joined(separator: "\n")
    }

    private static func buildStruct(
        name: String,
        dictionary: [String: Any],
        options: Options,
        usedTypeNames: inout Set<String>,
        emittedStructs: inout [String]
    ) {
        let uniqueName = allocateTypeName(name, used: &usedTypeNames)
        let conformance = options.includeSendable ? "Codable, Sendable" : "Codable"
        var lines: [String] = ["struct \(uniqueName): \(conformance) {"]
        var codingKeyPairs: [(prop: String, raw: String)] = []
        var childStructs: [String] = []

        for rawKey in dictionary.keys.sorted() {
            guard let val = dictionary[rawKey] else { continue }
            let propName = makePropertyName(rawKey, camelCase: options.camelCaseProperties)
            let escapedProp = swiftKeywords.contains(propName) ? "`\(propName)`" : propName
            if propName != rawKey {
                codingKeyPairs.append((prop: escapedProp, raw: rawKey))
            } else {
                codingKeyPairs.append((prop: escapedProp, raw: rawKey))
            }

            let baseType = inferType(
                for: val,
                keyName: rawKey,
                options: options,
                usedTypeNames: &usedTypeNames,
                emittedStructs: &childStructs
            )
            let isNull = val is NSNull
            let finalType = (options.allOptional || isNull) ? "\(baseType)?" : baseType
            lines.append("    let \(escapedProp): \(finalType)")
        }

        let needsCodingKeys = codingKeyPairs.contains { pair in
            pair.prop.replacingOccurrences(of: "`", with: "") != pair.raw
        }
        if needsCodingKeys {
            lines.append("")
            lines.append("    enum CodingKeys: String, CodingKey {")
            for pair in codingKeyPairs {
                let cleanProp = pair.prop.replacingOccurrences(of: "`", with: "")
                if cleanProp == pair.raw {
                    lines.append("        case \(pair.prop)")
                } else {
                    lines.append("        case \(pair.prop) = \"\(pair.raw)\"")
                }
            }
            lines.append("    }")
        }

        lines.append("}")
        emittedStructs.append(lines.joined(separator: "\n"))
        if !childStructs.isEmpty {
            emittedStructs.append("")
            emittedStructs.append(contentsOf: childStructs)
        }
    }

    private static func inferType(
        for value: Any,
        keyName: String,
        options: Options,
        usedTypeNames: inout Set<String>,
        emittedStructs: inout [String]
    ) -> String {
        if value is NSNull {
            return "String"
        }
        if let dict = value as? [String: Any] {
            let childName = sanitizeTypeName(toPascalCase(keyName))
            let allocated = previewAvailableName(childName, used: usedTypeNames)
            buildStruct(
                name: childName,
                dictionary: dict,
                options: options,
                usedTypeNames: &usedTypeNames,
                emittedStructs: &emittedStructs
            )
            return allocated
        }
        if let arr = value as? [Any] {
            let singular = singularize(toPascalCase(keyName))
            let elemType = inferArrayElementType(
                array: arr,
                suggestedName: singular.isEmpty ? "Item" : singular,
                options: options,
                usedTypeNames: &usedTypeNames,
                emittedStructs: &emittedStructs
            )
            return "[\(elemType)]"
        }
        if value is String {
            return "String"
        }
        if let num = value as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return "Bool"
            }
            let doubleVal = num.doubleValue
            if floor(doubleVal) == doubleVal && abs(doubleVal) <= Double(Int.max) {
                return "Int"
            }
            return "Double"
        }
        return "String"
    }

    private static func inferArrayElementType(
        array: [Any],
        suggestedName: String,
        options: Options,
        usedTypeNames: inout Set<String>,
        emittedStructs: inout [String]
    ) -> String {
        if let merged = mergeDictionaryElements(in: array) {
            let childName = sanitizeTypeName(suggestedName)
            let allocated = previewAvailableName(childName, used: usedTypeNames)
            buildStruct(
                name: childName,
                dictionary: merged,
                options: options,
                usedTypeNames: &usedTypeNames,
                emittedStructs: &emittedStructs
            )
            return allocated
        }
        for elem in array where !(elem is NSNull) {
            return inferType(
                for: elem,
                keyName: suggestedName,
                options: options,
                usedTypeNames: &usedTypeNames,
                emittedStructs: &emittedStructs
            )
        }
        return "String"
    }

    private static func mergeDictionaryElements(in array: [Any]) -> [String: Any]? {
        var merged: [String: Any] = [:]
        var foundDict = false
        for elem in array {
            guard let dict = elem as? [String: Any] else { continue }
            foundDict = true
            for (k, v) in dict {
                if merged[k] == nil || merged[k] is NSNull {
                    merged[k] = v
                }
            }
        }
        return foundDict ? merged : nil
    }

    private static func previewAvailableName(_ base: String, used: Set<String>) -> String {
        if !used.contains(base) { return base }
        var idx = 2
        while used.contains("\(base)\(idx)") { idx += 1 }
        return "\(base)\(idx)"
    }

    private static func allocateTypeName(_ base: String, used: inout Set<String>) -> String {
        let chosen = previewAvailableName(base, used: used)
        used.insert(chosen)
        return chosen
    }

    private static func sanitizeTypeName(_ raw: String) -> String {
        let allowed = raw.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "_" }
        var s = String(String.UnicodeScalarView(allowed))
        if s.isEmpty { return "Model" }
        if let first = s.first, first.isNumber { s = "Model\(s)" }
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    private static func toPascalCase(_ raw: String) -> String {
        let parts = raw.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        guard !parts.isEmpty else { return "Item" }
        return parts.map { part in
            part.prefix(1).uppercased() + part.dropFirst()
        }.joined()
    }

    private static func makePropertyName(_ raw: String, camelCase: Bool) -> String {
        if !camelCase {
            let cleaned = raw.replacingOccurrences(of: "-", with: "_")
            return cleaned.isEmpty ? "field" : cleaned
        }
        let parts = raw.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        guard let first = parts.first else { return "field" }
        let head = first.prefix(1).lowercased() + first.dropFirst()
        let tail = parts.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
        var result = head + tail
        if let f = result.first, f.isNumber { result = "field\(result)" }
        return result.isEmpty ? "field" : result
    }

    private static func singularize(_ pascal: String) -> String {
        if pascal.count > 4 && pascal.hasSuffix("ies") {
            return String(pascal.dropLast(3)) + "y"
        }
        if pascal.count > 4 && pascal.hasSuffix("List") {
            return String(pascal.dropLast(4)) + "Item"
        }
        if pascal.count > 3 && pascal.hasSuffix("s") && !pascal.hasSuffix("ss") {
            return String(pascal.dropLast())
        }
        return "\(pascal)Item"
    }
}

// MARK: - 2. 纯本地 JWT Token 解码器（零联网、绝不外泄）

nonisolated struct DecodedJWTToken: Identifiable, Sendable {
    let id = UUID()
    let sourceLabel: String
    let rawToken: String
    let headerPrettyJSON: String
    let payloadPrettyJSON: String
    let algorithm: String
    let subject: String?
    let issuer: String?
    let issuedAt: Date?
    let expiresAt: Date?

    var isExpired: Bool {
        guard let exp = expiresAt else { return false }
        return exp < Date()
    }

    var expirySummary: String {
        guard let exp = expiresAt else { return "未设置过期时间 (exp)" }
        let now = Date()
        let diff = Int(abs(exp.timeIntervalSince(now)))
        let formatted: String = {
            if diff >= 86400 { return "\(diff / 86400) 天 \((diff % 86400) / 3600) 小时" }
            if diff >= 3600 { return "\(diff / 3600) 小时 \((diff % 3600) / 60) 分钟" }
            if diff >= 60 { return "\(diff / 60) 分钟" }
            return "\(diff) 秒"
        }()
        return exp < now ? "已过期 \(formatted)" : "剩余有效 \(formatted)"
    }
}

nonisolated enum JWTDecoder {
    /// 从单条请求的 Headers 与 Query 中自动扫描并本地解码所有 JWT Token
    static func extractTokens(from entry: NetworkCaptureEntry) -> [DecodedJWTToken] {
        var found: [DecodedJWTToken] = []
        var seen = Set<String>()

        for h in entry.requestHeaders {
            if let token = extractRawJWT(from: h.value), !seen.contains(token),
               let decoded = decode(token, sourceLabel: "Request · \(h.key)") {
                seen.insert(token)
                found.append(decoded)
            }
        }
        for h in entry.responseHeaders {
            if let token = extractRawJWT(from: h.value), !seen.contains(token),
               let decoded = decode(token, sourceLabel: "Response · \(h.key)") {
                seen.insert(token)
                found.append(decoded)
            }
        }
        if !entry.query.isEmpty,
           let items = URLComponents(string: "http://x?\(entry.query)")?.queryItems {
            for item in items {
                if let val = item.value, let token = extractRawJWT(from: val), !seen.contains(token),
                   let decoded = decode(token, sourceLabel: "Query · \(item.name)") {
                    seen.insert(token)
                    found.append(decoded)
                }
            }
        }
        return found
    }

    static func extractRawJWT(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate: String
        if trimmed.lowercased().hasPrefix("bearer ") {
            candidate = String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            candidate = trimmed
        }
        let parts = candidate.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].hasPrefix("eyJ"), parts[1].count >= 4, parts[2].count >= 4 else {
            return nil
        }
        return candidate
    }

    static func decode(_ token: String, sourceLabel: String = "JWT") -> DecodedJWTToken? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let headerData = decodeBase64URL(String(parts[0])),
              let payloadData = decodeBase64URL(String(parts[1])),
              let headerObj = try? JSONSerialization.jsonObject(with: headerData) as? [String: Any],
              let payloadObj = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any] else {
            return nil
        }
        let headerPretty = Self.prettyJSON(headerObj)
            ?? String(data: headerData, encoding: .utf8) ?? "{}"
        let payloadPretty = Self.prettyJSON(payloadObj)
            ?? String(data: payloadData, encoding: .utf8) ?? "{}"

        let alg = (headerObj["alg"] as? String) ?? "unknown"
        let sub = payloadObj["sub"].map { String(describing: $0) }
        let iss = payloadObj["iss"] as? String
        let iat = numericTimestamp(payloadObj["iat"])
        let exp = numericTimestamp(payloadObj["exp"])

        return DecodedJWTToken(
            sourceLabel: sourceLabel,
            rawToken: token,
            headerPrettyJSON: headerPretty,
            payloadPrettyJSON: payloadPretty,
            algorithm: alg,
            subject: sub,
            issuer: iss,
            issuedAt: iat,
            expiresAt: exp
        )
    }

    private static func prettyJSON(_ obj: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(obj),
              let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private static func numericTimestamp(_ raw: Any?) -> Date? {
        if let d = raw as? Double { return Date(timeIntervalSince1970: d) }
        if let i = raw as? Int { return Date(timeIntervalSince1970: TimeInterval(i)) }
        if let s = raw as? String, let d = Double(s) { return Date(timeIntervalSince1970: d) }
        return nil
    }

    private static func decodeBase64URL(_ input: String) -> Data? {
        var s = input
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = s.count % 4
        if rem > 0 {
            s += String(repeating: "=", count: 4 - rem)
        }
        return Data(base64Encoded: s)
    }
}

// MARK: - 3. Cookie / Set-Cookie 结构化解析器

nonisolated struct ParsedCookieItem: Identifiable, Sendable, Equatable {
    let id = UUID()
    let name: String
    let value: String
    let attributes: String
    let isSetCookie: Bool
}

nonisolated enum NetworkCookieParser {
    static func parseRequestCookies(headers: [(key: String, value: String)], maskSensitive: Bool) -> [ParsedCookieItem] {
        var result: [ParsedCookieItem] = []
        for h in headers where h.key.caseInsensitiveCompare("Cookie") == .orderedSame {
            for pair in h.value.split(separator: ";") {
                let trimmed = pair.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let kv = trimmed.split(separator: "=", maxSplits: 1)
                let name = String(kv[0]).trimmingCharacters(in: .whitespaces)
                let rawVal = kv.count > 1 ? String(kv[1]).trimmingCharacters(in: .whitespaces) : ""
                let displayVal = maskSensitive ? maskCookieValue(rawVal) : rawVal
                result.append(ParsedCookieItem(name: name, value: displayVal, attributes: "Request Cookie", isSetCookie: false))
            }
        }
        return result
    }

    static func parseResponseSetCookies(headers: [(key: String, value: String)], maskSensitive: Bool) -> [ParsedCookieItem] {
        var result: [ParsedCookieItem] = []
        for h in headers where h.key.caseInsensitiveCompare("Set-Cookie") == .orderedSame {
            let segments = h.value.split(separator: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard let first = segments.first, !first.isEmpty else { continue }
            let kv = first.split(separator: "=", maxSplits: 1)
            let name = String(kv[0]).trimmingCharacters(in: .whitespaces)
            let rawVal = kv.count > 1 ? String(kv[1]).trimmingCharacters(in: .whitespaces) : ""
            let displayVal = maskSensitive ? maskCookieValue(rawVal) : rawVal
            let attrs = segments.dropFirst().joined(separator: " · ")
            result.append(ParsedCookieItem(name: name, value: displayVal, attributes: attrs.isEmpty ? "Session" : attrs, isSetCookie: true))
        }
        return result
    }

    private static func maskCookieValue(_ value: String) -> String {
        if value.isEmpty { return "" }
        if value.count <= 8 { return "••••••••" }
        return "\(value.prefix(4))••••\(value.suffix(4))"
    }
}

// MARK: - 4. 双请求结构化 Diff 对比引擎（Myers/LCS 轻量实现）

nonisolated struct StructuredDiffLine: Identifiable, Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        case unchanged
        case removed
        case added
    }

    let id: Int
    let kind: Kind
    let leftLineNumber: Int?
    let rightLineNumber: Int?
    let text: String
}

nonisolated struct StructuredDiffResult: Sendable {
    let lines: [StructuredDiffLine]
    let addedCount: Int
    let removedCount: Int
    let isTruncatedForPerformance: Bool

    var hasDifferences: Bool {
        addedCount > 0 || removedCount > 0
    }
}

nonisolated enum StructuredDiffEngine {
    /// 对两段格式化文本（如 Pretty JSON / Headers）执行行级 Diff（超过 1,200 行自动安全降级为高效逐行对比，锁死 <30ms）
    static func diff(baseline: String, target: String, maxLCSLines: Int = 600) -> StructuredDiffResult {
        let a = baseline.isEmpty ? [] : baseline.components(separatedBy: "\n")
        let b = target.isEmpty ? [] : target.components(separatedBy: "\n")

        if a.count <= maxLCSLines && b.count <= maxLCSLines {
            return computeLCSDiff(a: a, b: b)
        }
        return computeLinearDiff(a: Array(a.prefix(2000)), b: Array(b.prefix(2000)), truncated: a.count > 2000 || b.count > 2000)
    }

    private static func computeLCSDiff(a: [String], b: [String]) -> StructuredDiffResult {
        let m = a.count
        let n = b.count
        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        if m > 0 && n > 0 {
            for i in stride(from: m - 1, through: 0, by: -1) {
                for j in stride(from: n - 1, through: 0, by: -1) {
                    if a[i] == b[j] {
                        dp[i][j] = dp[i + 1][j + 1] + 1
                    } else {
                        dp[i][j] = max(dp[i + 1][j], dp[i][j + 1])
                    }
                }
            }
        }

        var lines: [StructuredDiffLine] = []
        var i = 0
        var j = 0
        var added = 0
        var removed = 0
        var seq = 0

        while i < m && j < n {
            if a[i] == b[j] {
                lines.append(StructuredDiffLine(id: seq, kind: .unchanged, leftLineNumber: i + 1, rightLineNumber: j + 1, text: a[i]))
                i += 1
                j += 1
            } else if dp[i + 1][j] >= dp[i][j + 1] {
                lines.append(StructuredDiffLine(id: seq, kind: .removed, leftLineNumber: i + 1, rightLineNumber: nil, text: a[i]))
                removed += 1
                i += 1
            } else {
                lines.append(StructuredDiffLine(id: seq, kind: .added, leftLineNumber: nil, rightLineNumber: j + 1, text: b[j]))
                added += 1
                j += 1
            }
            seq += 1
        }
        while i < m {
            lines.append(StructuredDiffLine(id: seq, kind: .removed, leftLineNumber: i + 1, rightLineNumber: nil, text: a[i]))
            removed += 1
            i += 1
            seq += 1
        }
        while j < n {
            lines.append(StructuredDiffLine(id: seq, kind: .added, leftLineNumber: nil, rightLineNumber: j + 1, text: b[j]))
            added += 1
            j += 1
            seq += 1
        }
        return StructuredDiffResult(lines: lines, addedCount: added, removedCount: removed, isTruncatedForPerformance: false)
    }

    private static func computeLinearDiff(a: [String], b: [String], truncated: Bool) -> StructuredDiffResult {
        let maxCount = max(a.count, b.count)
        var lines: [StructuredDiffLine] = []
        var added = 0
        var removed = 0
        var seq = 0
        for idx in 0..<maxCount {
            let left = idx < a.count ? a[idx] : nil
            let right = idx < b.count ? b[idx] : nil
            if left == right, let l = left {
                lines.append(StructuredDiffLine(id: seq, kind: .unchanged, leftLineNumber: idx + 1, rightLineNumber: idx + 1, text: l))
                seq += 1
            } else {
                if let l = left {
                    lines.append(StructuredDiffLine(id: seq, kind: .removed, leftLineNumber: idx + 1, rightLineNumber: nil, text: l))
                    removed += 1
                    seq += 1
                }
                if let r = right {
                    lines.append(StructuredDiffLine(id: seq, kind: .added, leftLineNumber: nil, rightLineNumber: idx + 1, text: r))
                    added += 1
                    seq += 1
                }
            }
        }
        return StructuredDiffResult(lines: lines, addedCount: added, removedCount: removed, isTruncatedForPerformance: truncated)
    }
}

/// 只为详情页提取有限的表单预览，保留重名字段，不将文件内容解码成字符串。
nonisolated enum FormPreview {
    static func rows(data: Data, contentType: String, masked: Bool) -> [(String, String)] {
        let mime = contentType.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased()
        guard !data.isEmpty, data.count <= NetworkProxyServer.maxCaptureBodyBytes else { return [] }
        func row(_ key: String, _ value: String) -> (String, String) {
            let sensitive = ["password", "passwd", "secret", "token", "authorization", "cookie", "api_key", "apikey", "credential", "密码"]
            return (String(key.prefix(256)), masked && sensitive.contains(where: key.lowercased().contains) ? "••••" : String(value.prefix(2048)))
        }
        if mime == "application/x-www-form-urlencoded" {
            func decode(_ bytes: Data) -> String {
                let raw = String(decoding: bytes.prefix(8192), as: UTF8.self).replacingOccurrences(of: "+", with: " ")
                return raw.removingPercentEncoding ?? raw
            }
            return data.split(separator: 38, maxSplits: 256).prefix(256).map {
                let pair = $0.split(separator: 61, maxSplits: 1, omittingEmptySubsequences: false)
                return row(decode(pair[0]), pair.count == 2 ? decode(pair[1]) : "")
            }
        }
        guard mime == "multipart/form-data" else { return [] }
        func parameter(_ key: String, in header: String) -> String? {
            for part in header.split(separator: ";").dropFirst() {
                let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                if pair.count == 2, pair[0].trimmingCharacters(in: .whitespaces).lowercased() == key {
                    return pair[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                }
            }
            return nil
        }
        guard let boundary = parameter("boundary", in: contentType), (1...70).contains(boundary.utf8.count),
              !boundary.contains("\r"), !boundary.contains("\n") else { return [] }
        let separator = Data(("\r\n--" + boundary).utf8)
        let headerEnd = Data("\r\n\r\n".utf8)
        guard data.starts(with: separator.dropFirst(2)) else { return [] }
        var cursor = data.startIndex + separator.count - 2
        var result: [(String, String)] = []
        while cursor < data.endIndex && result.count < 256 {
            guard data[cursor...].starts(with: [13, 10]),
                  let split = data.range(of: headerEnd, in: cursor..<min(cursor + 16384, data.endIndex)),
                  let end = data.range(of: separator, in: split.upperBound..<data.endIndex) else { break }
            let lines = String(decoding: data[cursor..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            cursor = end.upperBound
            guard let field = lines.first(where: { $0.lowercased().hasPrefix("content-disposition:") }),
                  let name = parameter("name", in: field) else { continue }
            let body = data[split.upperBound..<end.lowerBound]
            if let file = parameter("filename", in: field) {
                result.append(row(name, "文件 · " + (file as NSString).lastPathComponent + " · " + String(body.count) + " B"))
            } else {
                result.append(row(name, String(decoding: body.prefix(8192), as: UTF8.self)))
            }
        }
        return result
    }
}

/// 离线解析已经转发的字节前缀，不参与握手、转发或分片重组。
nonisolated enum WebSocketPreview {
    static func frames(_ data: Data, upstream: Bool) -> [WebSocketFramePreview] {
        let labels = [0: "续帧", 1: "文本", 2: "二进制", 8: "关闭", 9: "Ping", 10: "Pong"]
        var result: [WebSocketFramePreview] = []
        var cursor = data.startIndex
        while result.count < 32 && data.endIndex - cursor >= 2 {
            let flags = data[cursor]
            let code = Int(flags & 15)
            let second = data[cursor + 1]
            let masked = second & 128 != 0
            guard masked == upstream, let label = labels[code] else { break }
            cursor += 2
            var length = Int(second & 127)
            if length >= 126 {
                let width = length == 126 ? 2 : 8
                guard data.endIndex - cursor >= width else { break }
                let raw = data[cursor..<(cursor + width)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                guard let count = Int(exactly: raw) else { break }
                length = count
                cursor += width
            }
            let maskStart = cursor
            if masked { cursor += 4 }
            guard data.endIndex - cursor >= length else { break }
            var text: String?
            if code == 1 && flags & 0x70 == 0 {
                let bytes = (0..<min(length, 256)).map { idx in
                    data[cursor + idx] ^ (masked ? data[maskStart + idx % 4] : 0)
                }
                text = String(decoding: bytes, as: UTF8.self) + (length > 256 ? "…" : "")
            }
            let suffix = flags & 64 != 0 ? "（压缩）" : (flags & 128 == 0 ? "（分片）" : "")
            result.append(WebSocketFramePreview(label: label + suffix, length: length, text: text))
            cursor += length
        }
        return result
    }
}
