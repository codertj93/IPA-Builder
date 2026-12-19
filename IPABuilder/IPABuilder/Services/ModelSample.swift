import Foundation

/// 统一独立文件、粘贴内容和抓包副本的输入边界。原文仅停留在当前草稿。
nonisolated struct ModelSample: Sendable {
    enum Format: String, CaseIterable, Sendable {
        case automatic = "自动识别"
        case json = "JSON"
        case xml = "XML"
        case plist = "Plist"
    }

    /// 路径按段保存，避免带点、斜杠或数字的原始键名被拆开。
    enum Step: Hashable, Sendable {
        case key(String)
        case index(Int)

        var title: String {
            switch self {
            case .key(let name): return name.isEmpty ? "空键名" : name
            case .index(let index): return "[\(index)]"
            }
        }
    }

    /// 将解析失败与生成器不支持的字段结构分开提示。
    struct Failure: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
        init(_ reason: String) { self.reason = reason }
    }

    static let limit = 8 * 1024 * 1024
    let format: Format
    let json: String
    let children: [Step]

    /// - Parameter url: 用户选择或拖入的常规文件。
    /// - Returns: 可编辑的 UTF-8 文本，二进制属性列表转成 XML。
    /// - Throws: 非常规文件、过大样本、解码错误或文件读取错误。
    static func read(_ url: URL) throws -> String {
        guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw Failure("请选择本地 JSON、XML 或 Plist 文件")
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: limit + 1) ?? Data()
        return try text(data)
    }

    static func text(_ data: Data) throws -> String {
        guard !data.isEmpty, data.count <= limit else { throw Failure("请提供非空且不超过 8 MiB 的样本") }
        var bytes = data
        if data.starts(with: "bplist00".utf8) {
            let value = try PropertyListSerialization.propertyList(from: data, format: nil)
            bytes = try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
        }
        guard bytes.count <= limit, let source = String(data: bytes, encoding: .utf8) else {
            throw Failure("请使用不超过 8 MiB 的 UTF-8 文本或二进制 Plist")
        }
        return source
    }

    /// - Parameters:
    ///   - source: 原始样本，保持不变以便切换节点。
    ///   - format: 用户指定的格式或自动识别。
    ///   - path: 从根开始的对象键与数组下标。
    /// - Returns: 当前节点的推导输入和下一层可选节点。
    /// - Throws: 解析失败、路径失效或资源超限。
    static func parse(_ source: String, format: Format = .automatic, path: [Step] = []) throws -> Self {
        guard source.utf8.count <= limit else { throw Failure("样本超过 8 MiB，请缩小输入范围") }
        let raw = source.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        guard !raw.isEmpty else { throw Failure("请粘贴或打开数据文件") }
        let detected: Format
        if raw.hasPrefix("<") {
            let plistRoot = raw.range(of: #"^(?:<\?xml[^>]*>\s*)?(?:<!DOCTYPE\s+plist[^>]*>\s*)?<plist(?:\s|>)"#, options: .regularExpression)
            detected = plistRoot == nil ? .xml : .plist
        } else {
            detected = .json
        }
        let actual = format == .automatic ? detected : format
        let data: Data
        switch actual {
        case .automatic, .json:
            data = Data(JSONModelGenerator.preprocessJSONText(raw).utf8)
        case .xml:
            data = try ModelXMLReader().decode(raw)
        case .plist:
            guard !raw.contains("<!ENTITY") else { throw Failure("不支持自定义 XML 实体") }
            let plist = try PropertyListSerialization.propertyList(from: Data(raw.utf8), format: nil)
            guard JSONSerialization.isValidJSONObject(plist) else {
                throw Failure("Plist 需要字典或数组，请先将日期和二进制字段转换为字符串")
            }
            data = try JSONSerialization.data(withJSONObject: plist, options: [.prettyPrinted, .sortedKeys])
        }
        try Task.checkCancellation()
        guard data.count <= limit else { throw Failure("转换后超过 8 MiB，请缩小样本") }
        var value = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        for step in path {
            switch step {
            case .key(let key):
                guard let next = (value as? NSDictionary)?[key] else { throw Failure("节点已变化，请返回根节点") }
                value = next
            case .index(let index):
                guard let items = value as? NSArray, index >= 0, index < items.count else { throw Failure("数组已变化，请返回根节点") }
                value = items[index]
            }
        }
        let children: [Step]
        if let dict = value as? NSDictionary {
            children = dict.allKeys.compactMap { $0 as? String }.sorted().compactMap { key in
                dict[key] is NSDictionary || dict[key] is NSArray ? Step.key(key) : nil
            }
        } else if let list = value as? NSArray {
            children = list.enumerated().compactMap { index, item in
                item is NSDictionary || item is NSArray ? Step.index(index) : nil
            }
        } else {
            throw Failure("请选择对象或数组作为模型根节点")
        }
        let selected = path.isEmpty ? data : try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        return Self(format: actual, json: String(decoding: selected, as: UTF8.self), children: children)
    }

    /// - Parameter addition: 同一接口的另一份样本。
    /// - Returns: 合并为对象数组，复用生成引擎对缺失字段和空值的可选性推断。
    /// - Throws: 标量数组、类型冲突或组合超限时保持原草稿。
    func merging(_ addition: Self) throws -> String {
        var rows: [NSDictionary] = []
        var kinds: [String: String] = [:]
        for sample in [self, addition] {
            let object = try JSONSerialization.jsonObject(with: Data(sample.json.utf8))
            if let row = object as? NSDictionary { rows.append(row) }
            else if let objects = object as? [NSDictionary] { rows.append(contentsOf: objects) }
            else { throw Failure("只能合并对象或对象数组") }
        }
        for row in rows {
            try Task.checkCancellation()
            for (key, value) in row {
                guard let key = key as? String, !(value is NSNull) else { continue }
                let kind: String
                if value is NSDictionary { kind = "对象" }
                else if value is NSArray { kind = "数组" }
                else if let number = value as? NSNumber { kind = CFGetTypeID(number) == CFBooleanGetTypeID() ? "布尔" : "数字" }
                else { kind = "字符串" }
                if let previous = kinds[key], previous != kind {
                    throw Failure("字段「\(key)」同时出现\(previous)和\(kind)，请先统一类型")
                }
                kinds[key] = kind
            }
        }
        guard !rows.isEmpty else { throw Failure("请提供至少一个对象") }
        let data = try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys])
        guard data.count <= Self.limit else { throw Failure("合并后超过 8 MiB") }
        return String(decoding: data, as: UTF8.self)
    }
}

/// 保留限定名，属性使用 @ 前缀，混合内容使用 #text，避免覆盖同名子元素。
nonisolated private final class ModelXMLReader: NSObject, XMLParserDelegate {
    private enum Value: Encodable {
        case string(String)
        case object([String: Value])
        case list([Value])

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .string(let string): try container.encode(string)
            case .object(let object): try container.encode(object)
            case .list(let array): try container.encode(array)
            }
        }
    }

    /// 每个元素只在闭合时折叠一次，重复子节点按原始顺序累积。
    private final class Element {
        var text = ""
        var fields: [String: [Value]] = [:]
    }
    private var stack = [Element()]
    private var count = 0
    private var failure: String?

    func decode(_ source: String) throws -> Data {
        guard !source.contains("<!DOCTYPE"), !source.contains("<!ENTITY") else {
            throw ModelSample.Failure("XML 不支持 DTD 或自定义实体")
        }
        let parser = XMLParser(data: Data(source.utf8))
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = self
        guard parser.parse(), failure == nil, stack.count == 1, let root = stack.first, !root.fields.isEmpty else {
            throw ModelSample.Failure(failure ?? "XML 格式错误，请检查第 \(parser.lineNumber) 行、第 \(parser.columnNumber) 列")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(root.fields.compactMapValues { $0.first })
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        count += 1 + attributeDict.count
        guard stack.count <= 64, count <= 100_000, !Task.isCancelled else {
            failure = "XML 层级或节点数量过多，请缩小样本"
            parser.abortParsing()
            return
        }
        let node = Element()
        for (key, value) in attributeDict where key != "xmlns" && !key.hasPrefix("xmlns:") {
            node.fields["@" + key] = [.string(value)]
        }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text.append(string) }
    func parser(_ parser: XMLParser, foundCDATA data: Data) { stack.last?.text.append(String(decoding: data, as: UTF8.self)) }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
        guard stack.count > 1, let node = stack.popLast() else { return }
        let text = node.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { node.fields["#text"] = [.string(text)] }
        let value: Value = node.fields.isEmpty || (node.fields.count == 1 && node.fields["#text"] != nil)
            ? .string(text) : .object(node.fields.mapValues { $0.count == 1 ? $0[0] : .list($0) })
        stack.last?.fields[name, default: []].append(value)
    }
}
