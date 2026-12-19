import Foundation

// MARK: - 多语言 JSON 模型代码生成引擎（协议化 Builder 架构 · 多目标输出 · 纯 Swift 零依赖）

nonisolated enum ModelLanguageGroup: String, CaseIterable, Identifiable, Sendable {
    case clientAndWeb
    case backendAndSchema

    var id: String { rawValue }

    var title: String {
        switch self {
        case .clientAndWeb: return "端侧与前端"
        case .backendAndSchema: return "服务端与协议"
        }
    }

    var languages: [ModelTargetLanguage] {
        ModelTargetLanguage.allCases.filter { $0.group == self }
    }
}

nonisolated enum ModelTargetLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    // 端侧与前端（7）
    case swift
    case objectiveC
    case kotlin
    case dart
    case arkTS
    case typeScript
    case javaScript
    // 服务端、系统与协议
    case java
    case go
    case python
    case rust
    case csharp
    case cpp
    case php
    case ruby
    case protobuf
    case jsonSchema
    case scala, graphQL, openAPI

    var id: String { rawValue }

    var group: ModelLanguageGroup {
        switch self {
        case .swift, .objectiveC, .kotlin, .dart, .arkTS, .typeScript, .javaScript:
            return .clientAndWeb
        case .java, .go, .python, .rust, .csharp, .cpp, .php, .ruby, .protobuf, .scala, .graphQL, .openAPI, .jsonSchema:
            return .backendAndSchema
        }
    }

    var displayName: String {
        switch self {
        case .swift: return "Swift"
        case .objectiveC: return "Objective-C"
        case .kotlin: return "Kotlin"
        case .dart: return "Dart / Flutter"
        case .arkTS: return "ArkTS (鸿蒙)"
        case .typeScript: return "TypeScript"
        case .javaScript: return "JavaScript"
        case .java: return "Java"
        case .go: return "Go"
        case .python: return "Python"
        case .rust: return "Rust"
        case .csharp: return "C#"
        case .cpp: return "C++"
        case .php: return "PHP"
        case .ruby: return "Ruby"
        case .protobuf: return "Protobuf"
        case .jsonSchema: return "JSON Schema"
        case .scala: return "Scala"
        case .graphQL: return "GraphQL"
        case .openAPI: return "OpenAPI"
        }
    }

    var shortTag: String {
        switch self {
        case .swift: return "Swift"
        case .objectiveC: return "OC"
        case .kotlin: return "Kotlin"
        case .dart: return "Flutter"
        case .arkTS: return "ArkTS"
        case .typeScript: return "TS"
        case .javaScript: return "JS"
        case .java: return "Java"
        case .go: return "Go"
        case .python: return "Python"
        case .rust: return "Rust"
        case .csharp: return "C#"
        case .cpp: return "C++"
        case .php: return "PHP"
        case .ruby: return "Ruby"
        case .protobuf: return "Proto3"
        case .jsonSchema: return "Schema"
        case .scala: return "Scala"
        case .graphQL: return "GQL"
        case .openAPI: return "OAS"
        }
    }

    var fileExtension: String {
        switch self {
        case .swift: return "swift"
        case .objectiveC: return "h"
        case .kotlin: return "kt"
        case .dart: return "dart"
        case .arkTS: return "ets"
        case .typeScript: return "ts"
        case .javaScript: return "js"
        case .java: return "java"
        case .go: return "go"
        case .python: return "py"
        case .rust: return "rs"
        case .csharp: return "cs"
        case .cpp: return "hpp"
        case .php: return "php"
        case .ruby: return "rb"
        case .protobuf: return "proto"
        case .jsonSchema: return "schema.json"
        case .scala: return "scala"
        case .graphQL: return "graphql"
        case .openAPI: return "openapi.json"
        }
    }

    var secondaryFileExtension: String? {
        self == .objectiveC ? "m" : nil
    }

    var supportsParentClass: Bool {
        switch self {
        case .protobuf, .scala, .graphQL, .openAPI, .jsonSchema, .rust, .cpp:
            return false
        default:
            return true
        }
    }

    var supportsPublicAccess: Bool {
        switch self {
        case .swift, .kotlin, .csharp:
            return true
        default:
            return false
        }
    }

    var availableFrameworks: [ModelSerializationStyle] {
        switch self {
        case .swift:
            return [
                .swiftCodableStruct,
                .swiftCodableClass,
                .swiftSmartCodable,
                .swiftHandyJSON,
                .swiftKakaJSON,
                .swiftObjectMapper,
                .swiftSwiftyJSON
            ]
        case .objectiveC:
            return [.objcYYModel, .objcMJExtension, .objcJSONModel, .objcFoundation]
        case .kotlin:
            return [.kotlinGson, .kotlinSerialization, .kotlinMoshi]
        case .dart:
            return [.dartManualFromJson, .dartJsonSerializable, .dartFreezed]
        case .arkTS:
            return [.arkTSInterface, .arkTSObservedClass]
        case .typeScript:
            return [.tsInterface, .tsTypeAlias, .tsZodSchema]
        case .javaScript:
            return [.jsES6Class, .jsJSDocTypedef]
        case .java:
            return [.javaGson, .javaJackson, .javaLombokGson, .javaFastJSON2, .javaRecordJackson]
        case .go:
            return [.goStandardJson]
        case .python:
            return [.pythonPydanticV2, .pythonDataclass]
        case .rust:
            return [.rustSerde]
        case .csharp:
            return [.csharpSystemTextJson, .csharpNewtonsoftJson]
        case .cpp:
            return [.cppNlohmannJson]
        case .php:
            return [.phpReadonlyClass]
        case .ruby:
            return [.rubyClass]
        case .protobuf:
            return [.protobufV3]
        case .jsonSchema:
            return [.jsonSchemaDraft2020]
        case .scala: return [.scalaClass, .scalaCirce]
        case .graphQL: return [.graphObject, .graphInput]
        case .openAPI: return [.openAPIComponents]
        }
    }

    var defaultFramework: ModelSerializationStyle {
        availableFrameworks.first ?? .swiftCodableStruct
    }

    static var totalFrameworkCount: Int {
        allCases.reduce(0) { $0 + $1.availableFrameworks.count }
    }
}

nonisolated enum ModelSerializationStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    // Swift (7)
    case swiftCodableStruct = "Codable Struct"
    case swiftCodableClass = "Codable Class"
    case swiftSmartCodable = "SmartCodable"
    case swiftHandyJSON = "HandyJSON"
    case swiftKakaJSON = "KakaJSON"
    case swiftObjectMapper = "ObjectMapper"
    case swiftSwiftyJSON = "SwiftyJSON"
    // Objective-C (4)
    case objcYYModel = "YYModel"
    case objcMJExtension = "MJExtension"
    case objcJSONModel = "JSONModel"
    case objcFoundation = "原生 NSObject"
    // Kotlin (3)
    case kotlinGson = "Gson (@SerializedName)"
    case kotlinSerialization = "kotlinx.serialization"
    case kotlinMoshi = "Moshi (@Json)"
    // Dart / Flutter (3)
    case dartManualFromJson = "标准 fromJson / toJson"
    case dartJsonSerializable = "json_serializable"
    case dartFreezed = "Freezed (@freezed)"
    // ArkTS / HarmonyOS (2)
    case arkTSInterface = "ArkTS Interface"
    case arkTSObservedClass = "@Observed Class"
    // TypeScript (3)
    case tsInterface = "Interface"
    case tsTypeAlias = "Type Alias"
    case tsZodSchema = "Zod Schema"
    // JavaScript (2)
    case jsES6Class = "ES6 Class + JSDoc"
    case jsJSDocTypedef = "纯 JSDoc @typedef"
    // Java (5)
    case javaGson = "Gson POJO"
    case javaJackson = "Jackson POJO"
    case javaLombokGson = "Lombok + Gson"
    case javaFastJSON2 = "FastJSON2 (@JSONField)"
    case javaRecordJackson = "Java Record (Jackson)"
    // Go (1)
    case goStandardJson = "encoding/json"
    // Python (2)
    case pythonPydanticV2 = "Pydantic v2"
    case pythonDataclass = "Dataclass"
    // Rust (1)
    case rustSerde = "Serde (Serialize/Deserialize)"
    // C# (2)
    case csharpSystemTextJson = "System.Text.Json"
    case csharpNewtonsoftJson = "Newtonsoft.Json"
    // C++ (1)
    case cppNlohmannJson = "nlohmann/json"
    // PHP (1)
    case phpReadonlyClass = "PHP 8.2 Readonly Class"
    // Ruby (1)
    case rubyClass = "Ruby Class + from_hash"
    // Protobuf (1)
    case protobufV3 = "Proto3 Message"
    // JSON Schema (1)
    case scalaClass = "Case Class"
    case scalaCirce = "Circe Codec"
    case graphObject = "Object Type（草稿）"
    case graphInput = "Input Type（草稿）"
    case openAPIComponents = "3.1 Components（草稿）"
    case jsonSchemaDraft2020 = "Draft 2020-12"

    var id: String { rawValue }

    var supportsSwiftClassToggle: Bool {
        switch self {
        case .swiftHandyJSON, .swiftKakaJSON, .swiftObjectMapper, .swiftSwiftyJSON, .swiftSmartCodable:
            return true
        default:
            return false
        }
    }
}

nonisolated struct GeneratedModelFile: Identifiable, Sendable, Equatable {
    var id: String { fileName }
    var fileName: String
    var label: String
    var content: String {
        didSet { lineCount = Self.lines(in: content) }
    }
    private(set) var lineCount: Int

    init(fileName: String, label: String, content: String) {
        self.fileName = fileName
        self.label = label
        self.content = content
        lineCount = Self.lines(in: content)
    }

    private static func lines(in text: String) -> Int {
        text.utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 }
    }
}

/// 模型名和原始键分开保存，避免键中的点或方括号造成冲突。
nonisolated struct ModelFieldKey: Hashable, Sendable {
    let entity: String
    let rawKey: String
}

/// 修正保留在当前草稿，避免把样本字段写入共享偏好。
nonisolated struct ModelFieldEdit: Equatable, Sendable {
    enum Scalar: String, CaseIterable, Sendable {
        case inferred = "自动"
        case string = "字符串"
        case integer = "整数"
        case decimal = "浮点数"
        case boolean = "布尔值"
    }

    var name = ""
    var scalar = Scalar.inferred
    var nullable: Bool?
    var ignored = false
}

/// 结构面板展示推导基线，以便逐字段恢复。
nonisolated struct ModelFieldSummary: Identifiable, Equatable, Sendable {
    let id: ModelFieldKey
    let property: String
    let inferred: String
    let nullable: Bool
    let container: Bool
}

nonisolated struct GeneratedModelOutput: Sendable, Equatable {
    var files: [GeneratedModelFile]
    var entityCount: Int
    var propertyCount: Int
    var fields: [ModelFieldSummary] = []

    /// - Parameter index: 当前选中的头文件或实现文件索引。
    /// - Returns: 只匹配同一模型，生成顺序和拆分文件数量均不影响配对。
    func objectiveCPair(at index: Int) -> (header: GeneratedModelFile, implementation: GeneratedModelFile)? {
        guard files.indices.contains(index) else { return nil }
        let name = files[index].fileName
        guard name.hasSuffix(".h") || name.hasSuffix(".m") else { return nil }
        let stem = String(name.dropLast(2))
        guard let header = files.first(where: { $0.fileName == stem + ".h" }),
              let implementation = files.first(where: { $0.fileName == stem + ".m" }) else { return nil }
        return (header, implementation)
    }

    var primaryCode: String { files.first?.content ?? "" }
    var secondaryCode: String? { files.count > 1 ? files[1].content : nil }
}

// MARK: - 协议化语言构建器（参考 JSONConverter Builder 模式，新增语言零耦合扩展）

private nonisolated protocol ModelCodeEmitter: Sendable {
    var language: ModelTargetLanguage { get }
    func emit(schema: JSONModelGenerator.RootSchema, options: JSONModelGenerator.Options) -> [GeneratedModelFile]
    func splitImportLine(for dependencyName: String, options: JSONModelGenerator.Options) -> String?
}

nonisolated extension ModelCodeEmitter {
    func splitImportLine(for dependencyName: String, options: JSONModelGenerator.Options) -> String? { nil }
}

nonisolated enum JSONModelGenerator {
    struct Options: Sendable, Equatable {
        var language: ModelTargetLanguage = .swift
        var framework: ModelSerializationStyle = .swiftCodableStruct
        var rootName: String = "APIResponse"
        var classPrefix: String = ""
        var parentClassName: String = ""
        var allOptional: Bool = true
        var camelCaseProperties: Bool = true
        var includePublicAccess: Bool = false
        var includeFileHeader: Bool = true
        // Swift 专项
        var swiftIncludeSendable: Bool = true
        var swiftMutableVar: Bool = false
        var swiftUseClass: Bool = false
        // Go 专项
        var goOmitEmpty: Bool = true
        var goUsePointersForOptional: Bool = false
        // 结构优化与分文件
        var reuseNestedTypes: Bool = false
        var splitByType: Bool = false
        var edits: [ModelFieldKey: ModelFieldEdit] = [:]
    }

    // MARK: - 统一 Schema 中间表示（AST）

    fileprivate indirect enum FieldType: Sendable, Hashable {
        case string
        case int
        case double
        case bool
        case anyObject
        case object(String)
        case array(FieldType)
    }

    fileprivate struct FieldSchema: Sendable, Hashable {
        var rawKey: String
        var propertyName: String
        var type: FieldType
        var isNullable: Bool
    }

    fileprivate struct EntitySchema: Sendable {
        var name: String
        var fields: [FieldSchema]
    }

    fileprivate struct RootSchema: Sendable {
        var rootName: String
        var isRootArray: Bool
        var rootArrayElementType: FieldType?
        var entities: [EntitySchema]
    }

    // MARK: - 语言构建器注册表

    private static let emitters: [ModelTargetLanguage: any ModelCodeEmitter] = {
        let list: [any ModelCodeEmitter] = [
            SwiftModelEmitter(),
            ObjectiveCModelEmitter(),
            KotlinModelEmitter(),
            DartModelEmitter(),
            ArkTSModelEmitter(),
            TypeScriptModelEmitter(),
            JavaScriptModelEmitter(),
            JavaModelEmitter(),
            GoModelEmitter(),
            PythonModelEmitter(),
            RustModelEmitter(),
            CSharpModelEmitter(),
            CppModelEmitter(),
            PHPModelEmitter(),
            RubyModelEmitter(),
            ProtobufModelEmitter(),
            ScalaEmitter(),
            GraphEmitter(),
            OpenAPIEmitter(),
            JSONSchemaModelEmitter()
        ]
        var map: [ModelTargetLanguage: any ModelCodeEmitter] = [:]
        for item in list {
            map[item.language] = item
        }
        return map
    }()

    // MARK: - 公开入口

    /// 在同一卷内完整写入后再移动目录，防止覆盖用户文件或留下不完整的导出。
    static func export(_ output: GeneratedModelOutput, to directory: URL) throws -> URL {
        let manager = FileManager.default
        let destination = directory.appendingPathComponent("Models", isDirectory: true)
        let staging = directory.appendingPathComponent(".models-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { if manager.fileExists(atPath: staging.path) { try? manager.removeItem(at: staging) } }
        var names = Set<String>()
        for file in output.files {
            let canonical = file.fileName.precomposedStringWithCanonicalMapping.lowercased()
            guard names.insert(canonical).inserted, !file.fileName.contains("\\"), !file.fileName.contains(":"),
                  !file.fileName.hasPrefix("."), !file.fileName.contains("/"), !file.fileName.isEmpty else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            try Data(file.content.utf8).write(to: staging.appendingPathComponent(file.fileName), options: .withoutOverwriting)
        }
        try manager.moveItem(at: staging, to: destination)
        return destination
    }

    static func suggestRootName(fromPath path: String) -> String {
        let segments = path.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        guard let last = segments.last else { return "APIResponse" }
        let cleaned = last.components(separatedBy: ".").first ?? last
        let pascal = toPascalCase(cleaned)
        if pascal.isEmpty { return "APIResponse" }
        return pascal.hasSuffix("Response") || pascal.hasSuffix("Model") ? pascal : "\(pascal)Response"
    }

    static func generate(fromJSONText text: String, options: Options) -> GeneratedModelOutput? {
        guard !Task.isCancelled else { return nil }
        let cleaned = preprocessJSONText(text)
        guard let data = cleaned.data(using: .utf8),
              let jsonObject = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }

        let effectiveStyle = options.language.availableFrameworks.contains(options.framework)
            ? options.framework
            : options.language.defaultFramework
        var normalizedOptions = options
        normalizedOptions.framework = effectiveStyle

        guard var schema = buildSchema(from: jsonObject, options: normalizedOptions) else {
            return nil
        }

        guard !Task.isCancelled else { return nil }
        let fields = applyEdits(to: &schema, options: normalizedOptions)
        if normalizedOptions.reuseNestedTypes {
            schema = reuseEntities(schema)
        }

        let files = normalizedOptions.splitByType && !schema.entities.isEmpty
            ? splitFiles(schema, options: normalizedOptions)
            : emit(schema: schema, options: normalizedOptions)

        let propCount = schema.entities.reduce(0) { $0 + $1.fields.count }
        return GeneratedModelOutput(
            files: files,
            entityCount: schema.entities.count,
            propertyCount: propCount, fields: fields
        )
    }

    /// 字段修正先于同构复用，避免相同结构的另一处引用被连带修改。
    /// - Parameters:
    ///   - schema: 本次生成独享的推导树。
    ///   - options: 当前语言及草稿修正。
    /// - Returns: 原始字段列表，含被忽略字段。
    private static func applyEdits(to schema: inout RootSchema, options: Options) -> [ModelFieldSummary] {
        var summaries: [ModelFieldSummary] = []
        for index in schema.entities.indices {
            let entity = schema.entities[index]
            var used = Set<String>()
            var fields = [FieldSchema]()
            for var field in entity.fields {
                let key = ModelFieldKey(entity: entity.name, rawKey: field.rawKey)
                let inferred: String
                var container = false
                switch field.type {
                case .string: inferred = "字符串"
                case .int: inferred = "整数"
                case .bool: inferred = "布尔值"
                case .double: inferred = "浮点数"
                case .anyObject: inferred = "待确认"
                case .object(let name): inferred = name; container = true
                case .array: inferred = "数组"; container = true
                }
                summaries.append(ModelFieldSummary(id: key, property: field.propertyName, inferred: inferred,
                                                   nullable: field.isNullable, container: container))
                if let edit = options.edits[key] {
                    if edit.ignored { continue }
                    if !edit.name.isEmpty {
                        field.propertyName = normalizedPropertyName(for: edit.name, options: options)
                    }
                    if let nullable = edit.nullable { field.isNullable = nullable }
                    if !container {
                        switch edit.scalar {
                        case .inferred: break
                        case .string: field.type = .string
                        case .integer: field.type = .int
                        case .decimal: field.type = .double
                        case .boolean: field.type = .bool
                        }
                    }
                }
                let base = field.propertyName
                var suffix = 2
                while !used.insert(field.propertyName).inserted {
                    field.propertyName = base + String(suffix)
                    suffix += 1
                }
                fields.append(field)
            }
            schema.entities[index].fields = fields
        }
        if !options.edits.isEmpty {
            var reachable = Set([schema.entities.first?.name ?? schema.rootName])
            func visit(_ type: FieldType) {
                switch type {
                case .object(let name): reachable.insert(name)
                case .array(let element): visit(element)
                default: break
                }
            }
            for entity in schema.entities where reachable.contains(entity.name) {
                for field in entity.fields { visit(field.type) }
            }
            schema.entities.removeAll { !reachable.contains($0.name) }
        }
        return summaries
    }

    private static func emit(schema: RootSchema, options: Options) -> [GeneratedModelFile] {
        guard let emitter = emitters[options.language] else { return [] }
        return emitter.emit(schema: schema, options: options)
    }

    /// 自叶节点向根节点归一化，字段名、嵌套类型和可空性均一致时才允许共享声明。
    private static func reuseEntities(_ source: RootSchema) -> RootSchema {
        var canonical: [[FieldSchema]: String] = [:]
        var aliases: [String: String] = [:]
        func resolved(_ type: FieldType) -> FieldType {
            switch type {
            case .object(let name): return .object(aliases[name] ?? name)
            case .array(let element): return .array(resolved(element))
            default: return type
            }
        }
        var output = source
        output.entities = []
        for var entity in source.entities.reversed() {
            for index in entity.fields.indices {
                entity.fields[index].type = resolved(entity.fields[index].type)
            }
            if entity.name != source.rootName, let name = canonical[entity.fields] {
                aliases[entity.name] = name
            } else {
                canonical[entity.fields] = entity.name
                output.entities.append(entity)
            }
        }
        output.entities.reverse()
        output.rootArrayElementType = source.rootArrayElementType.map(resolved)
        return output
    }

    /// 分文件时由各语言构建器独立生成每个声明，并按直接依赖补齐导入语句。
    private static func splitFiles(_ schema: RootSchema, options: Options) -> [GeneratedModelFile] {
        func dependency(_ type: FieldType) -> String? {
            switch type {
            case .object(let name): return name
            case .array(let element): return dependency(element)
            default: return nil
            }
        }
        let emitter = emitters[options.language]
        var files: [GeneratedModelFile] = []
        for (index, entity) in schema.entities.enumerated() {
            let arrayRoot = index == 0 && schema.isRootArray
            let preserveRoot = arrayRoot && [.swift, .typeScript, .go, .arkTS].contains(options.language)
            let unit = RootSchema(
                rootName: preserveRoot ? schema.rootName : entity.name,
                isRootArray: arrayRoot,
                rootArrayElementType: schema.rootArrayElementType,
                entities: [entity]
            )
            let names = Set(entity.fields.compactMap { dependency($0.type) })
                .filter { $0 != entity.name }
                .sorted()
            var items = emit(schema: unit, options: options)
            let imports = names.compactMap { emitter?.splitImportLine(for: $0, options: options) }
            if !imports.isEmpty, !items.isEmpty {
                let block = imports.joined(separator: "\n") + "\n"
                items[0].content = injectSplitImports(block, into: items[0].content, language: options.language)
            }
            files += items
        }
        if options.language == .rust {
            let modules = schema.entities.map { "pub mod " + toSnakeCase($0.name) + ";" }.joined(separator: "\n")
            files.append(GeneratedModelFile(fileName: "mod.rs", label: "mod.rs", content: modules))
        }
        return files
    }

    private static func injectSplitImports(_ block: String, into content: String, language: ModelTargetLanguage) -> String {
        switch language {
        case .python:
            let anchor = "from __future__ import annotations\n"
            if content.contains(anchor) {
                return content.replacingOccurrences(of: anchor, with: anchor + block)
            }
        case .cpp:
            let anchor = "#pragma once\n"
            if content.contains(anchor) {
                return content.replacingOccurrences(of: anchor, with: anchor + "\n" + block)
            }
        case .protobuf:
            let anchor = "syntax = \"proto3\";\n"
            if content.contains(anchor) {
                return content.replacingOccurrences(of: anchor, with: anchor + "\n" + block)
            }
        case .ruby:
            let anchor = "# frozen_string_literal: true\n"
            if content.contains(anchor) {
                return content.replacingOccurrences(of: anchor, with: anchor + "\n" + block)
            }
        case .objectiveC:
            let anchor = "#import <Foundation/Foundation.h>\n"
            if content.contains(anchor) {
                return content.replacingOccurrences(of: anchor, with: anchor + block)
            }
        default:
            break
        }
        return block + content
    }

    /// JSON 键只在写入目标语言字面量时转义，标识符冲突判断仍使用原始值。
    fileprivate static func literal(_ key: String, _ language: ModelTargetLanguage) -> String {
        var output = ""
        for scalar in key.unicodeScalars {
            switch scalar {
            case "\\": output += "\\\\"
            case "\"": output += "\\\""
            case "\n": output += "\\n"
            case "\r": output += "\\r"
            case "\t": output += "\\t"
            case "'" where language == .dart || language == .php || language == .ruby:
                output += "\\'"
            case "$" where language == .dart || language == .kotlin || language == .php:
                output += "\\$"
            case "`" where language == .go:
                output += "\\x60"
            default:
                if scalar.value < 32 {
                    let hex = String(scalar.value, radix: 16)
                    if language == .swift || language == .rust {
                        output += "\\u{" + hex + "}"
                    } else if language == .objectiveC {
                        output += String(format: "\\%03o", scalar.value)
                    } else {
                        output += String(format: "\\u%04x", scalar.value)
                    }
                } else {
                    output.unicodeScalars.append(scalar)
                }
            }
        }
        return output
    }

    // MARK: - 统一 Schema 构建与数组多元素完整性合并

    /// 清洗真实抓包场景中常见的 UTF-8 BOM、首尾空白与 JSONP 回调壳（如 `callback({...});`）
    static func preprocessJSONText(_ raw: String) -> String {
        var s = raw
        if s.hasPrefix("\u{FEFF}") {
            s.removeFirst()
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return s }
        if !s.hasPrefix("{") && !s.hasPrefix("[") {
            if let openParen = s.firstIndex(of: "("),
               let closeParen = s.lastIndex(of: ")"),
               openParen < closeParen {
                let inner = String(s[s.index(after: openParen)..<closeParen])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if inner.hasPrefix("{") || inner.hasPrefix("[") {
                    return inner
                }
            }
        }
        return s
    }

    private static func buildSchema(from root: Any, options: Options) -> RootSchema? {
        let prefix = sanitizePrefix(options.classPrefix)
        let rawRoot = sanitizeTypeName(options.rootName.isEmpty ? "APIResponse" : options.rootName)
        let rootName = sanitizeTypeName(applyPrefix(prefix, to: rawRoot))

        var usedNames = Set<String>()
        var entities: [EntitySchema] = []

        if let dict = root as? [String: Any] {
            let actualRoot = allocateTypeName(rootName, used: &usedNames)
            buildEntity(
                name: actualRoot,
                dictionary: dict,
                optionalKeys: [],
                prefix: prefix,
                options: options,
                usedNames: &usedNames,
                entities: &entities
            )
            return RootSchema(rootName: actualRoot, isRootArray: false, rootArrayElementType: nil, entities: entities)
        } else if let array = root as? [Any] {
            let itemBase = applyPrefix(prefix, to: "\(rawRoot)Item")
            let elemType = inferArrayElementType(
                array: array,
                suggestedBaseName: itemBase,
                prefix: prefix,
                options: options,
                usedNames: &usedNames,
                entities: &entities
            )
            return RootSchema(rootName: rootName, isRootArray: true, rootArrayElementType: elemType, entities: entities)
        }
        return nil
    }

    private static func buildEntity(
        name: String,
        dictionary: [String: Any],
        optionalKeys: Set<String>,
        prefix: String,
        options: Options,
        usedNames: inout Set<String>,
        entities: inout [EntitySchema]
    ) {
        let entityIndex = entities.count
        entities.append(EntitySchema(name: name, fields: []))

        var fields: [FieldSchema] = []
        var usedPropNames = Set<String>()

        for rawKey in dictionary.keys.sorted() {
            guard let val = dictionary[rawKey] else { continue }
            var propName = normalizedPropertyName(for: rawKey, options: options)

            if usedPropNames.contains(propName) {
                var suffix = 2
                while usedPropNames.contains("\(propName)\(suffix)") { suffix += 1 }
                propName = "\(propName)\(suffix)"
            }
            usedPropNames.insert(propName)

            let fieldType = inferFieldType(
                for: val,
                keyName: rawKey,
                prefix: prefix,
                options: options,
                usedNames: &usedNames,
                entities: &entities
            )
            let isNull = (val is NSNull) || optionalKeys.contains(rawKey)
            fields.append(FieldSchema(
                rawKey: rawKey,
                propertyName: propName,
                type: fieldType,
                isNullable: options.allOptional || isNull
            ))
        }

        entities[entityIndex] = EntitySchema(name: name, fields: fields)
    }

    private static func normalizedPropertyName(for rawKey: String, options: Options) -> String {
        var propName = makePropertyName(rawKey, camelCase: options.camelCaseProperties)
        switch options.language {
        case .go:
            propName = toGoExportedName(rawKey)
            if propName.first?.isUppercase != true { propName = "Field" + propName }
        case .rust:
            propName = toSnakeCase(rawKey)
            if ["self", "super", "crate"].contains(propName) { propName += "_value" }
        case .python:
            if !options.camelCaseProperties { propName = toSnakeCase(rawKey) }
            if PythonModelEmitter.keywords.contains(propName) { propName += "_" }
            if propName.hasPrefix("_") { propName = "field" + propName }
        case .objectiveC:
            if ObjectiveCModelEmitter.keywords.contains(propName) { propName += "Value" }
        case .java:
            if JavaModelEmitter.keywords.contains(propName) { propName += "Value" }
        case .dart:
            if DartModelEmitter.keywords.contains(propName) || propName == "toJson" { propName += "Value" }
        case .javaScript:
            if ["constructor", "__proto__"].contains(propName) { propName += "Value" }
        case .arkTS:
            if ArkTSModelEmitter.keywords.contains(propName) { propName += "Value" }
        case .csharp:
            propName = toASCIIPascalCase(rawKey)
            if CSharpModelEmitter.keywords.contains(propName.lowercased()) || propName == "Equals" || propName == "GetHashCode" || propName == "ToString" {
                propName += "Value"
            }
        case .cpp:
            propName = options.camelCaseProperties ? toASCIICamelCase(rawKey) : toASCIISnakeCase(rawKey)
            if CppModelEmitter.keywords.contains(propName) { propName += "_value" }
        case .php:
            propName = options.camelCaseProperties ? toASCIICamelCase(rawKey) : toASCIISnakeCase(rawKey)
            if PHPModelEmitter.keywords.contains(propName.lowercased()) { propName += "Value" }
        case .ruby:
            propName = toASCIISnakeCase(rawKey)
            if RubyModelEmitter.keywords.contains(propName) { propName += "_value" }
        case .graphQL, .scala:
            propName = toASCIICamelCase(rawKey)
            if ["toString", "hashCode", "getClass", "copy", "equals", "wait", "notify", "notifyAll", "clone", "finalize", "productPrefix", "productArity"].contains(propName) {
                propName += "Value"
            }
        case .protobuf:
            propName = toASCIISnakeCase(rawKey)
            if ProtobufModelEmitter.keywords.contains(propName) { propName += "_value" }
        default:
            break
        }
        return propName
    }

    private static func inferFieldType(
        for value: Any,
        keyName: String,
        prefix: String,
        options: Options,
        usedNames: inout Set<String>,
        entities: inout [EntitySchema]
    ) -> FieldType {
        if value is NSNull { return .anyObject }
        if let dict = value as? [String: Any] {
            let childBase = applyPrefix(prefix, to: sanitizeTypeName(toPascalCase(keyName)))
            let allocated = allocateTypeName(childBase, used: &usedNames)
            buildEntity(
                name: allocated,
                dictionary: dict,
                optionalKeys: [],
                prefix: prefix,
                options: options,
                usedNames: &usedNames,
                entities: &entities
            )
            return .object(allocated)
        }
        if let arr = value as? [Any] {
            let singular = singularize(toPascalCase(keyName))
            let elemBase = applyPrefix(prefix, to: sanitizeTypeName(singular.isEmpty ? "Item" : singular))
            let elemType = inferArrayElementType(
                array: arr,
                suggestedBaseName: elemBase,
                prefix: prefix,
                options: options,
                usedNames: &usedNames,
                entities: &entities
            )
            return .array(elemType)
        }
        if value is String { return .string }
        if let num = value as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return .bool
            }
            let doubleVal = num.doubleValue
            if floor(doubleVal) == doubleVal && abs(doubleVal) <= Double(Int.max) {
                return .int
            }
            return .double
        }
        return .anyObject
    }

    private static func inferArrayElementType(
        array: [Any],
        suggestedBaseName: String,
        prefix: String,
        options: Options,
        usedNames: inout Set<String>,
        entities: inout [EntitySchema]
    ) -> FieldType {
        if let merged = mergeDictionaryElements(in: array) {
            let allocated = allocateTypeName(suggestedBaseName, used: &usedNames)
            buildEntity(
                name: allocated,
                dictionary: merged.mergedDict,
                optionalKeys: merged.partialKeys,
                prefix: prefix,
                options: options,
                usedNames: &usedNames,
                entities: &entities
            )
            return .object(allocated)
        }
        guard let firstNonNull = array.first(where: { !($0 is NSNull) }) else {
            return .anyObject
        }
        if firstNonNull is NSNumber && CFGetTypeID(firstNonNull as AnyObject) != CFBooleanGetTypeID() {
            let hasDouble = array.contains { item in
                guard let n = item as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return false }
                return floor(n.doubleValue) != n.doubleValue
            }
            return hasDouble ? .double : .int
        }
        return inferFieldType(
            for: firstNonNull,
            keyName: suggestedBaseName,
            prefix: prefix,
            options: options,
            usedNames: &usedNames,
            entities: &entities
        )
    }

    /// 合并数组中多个字典元素的所有字段，并标记仅在部分元素中出现或为 null 的字段为可选，同时保留高精度浮点类型
    private static func mergeDictionaryElements(in array: [Any]) -> (mergedDict: [String: Any], partialKeys: Set<String>)? {
        let dicts = array.compactMap { $0 as? [String: Any] }
        guard !dicts.isEmpty else { return nil }

        var merged: [String: Any] = [:]
        var keyOccurrenceCounts: [String: Int] = [:]
        var arraySamples: [String: [Any]] = [:]
        var partialKeys = Set<String>()

        for d in dicts {
            for (k, v) in d {
                keyOccurrenceCounts[k, default: 0] += 1
                if v is NSNull {
                    partialKeys.insert(k)
                    if merged[k] == nil { merged[k] = v }
                    continue
                }
                // 分页数据的首批列表可能为空，保留后续元素用于字段与可选性推断。
                if let items = v as? [Any] {
                    arraySamples[k, default: []].append(contentsOf: items)
                    continue
                }
                if let existing = merged[k] {
                    if existing is NSNull {
                        merged[k] = v
                    } else if let existingDict = existing as? [String: Any], let newDict = v as? [String: Any] {
                        var combined = existingDict
                        for (nk, nv) in newDict where combined[nk] == nil || combined[nk] is NSNull {
                            combined[nk] = nv
                        }
                        merged[k] = combined
                    } else if let existingNum = existing as? NSNumber, let newNum = v as? NSNumber,
                              CFGetTypeID(existingNum) != CFBooleanGetTypeID(),
                              CFGetTypeID(newNum) != CFBooleanGetTypeID() {
                        if floor(existingNum.doubleValue) == existingNum.doubleValue && floor(newNum.doubleValue) != newNum.doubleValue {
                            merged[k] = newNum
                        }
                    }
                } else {
                    merged[k] = v
                }
            }
        }
        for (key, items) in arraySamples where merged[key] == nil || merged[key] is NSNull {
            merged[key] = items
        }
        for (k, count) in keyOccurrenceCounts where count < dicts.count {
            partialKeys.insert(k)
        }
        return (merged, partialKeys)
    }

    // MARK: - 命名、去重与头文件公共工具

    fileprivate static func makeCStyleHeader(fileName: String, language: String) -> String {
        """
        //
        //  \(fileName)
        //  Generated by IPA Builder · \(language)
        //
        """
    }

    fileprivate static func makeHashHeader(fileName: String, language: String) -> String {
        """
        #
        #  \(fileName)
        #  Generated by IPA Builder · \(language)
        #
        """
    }

    private static func sanitizePrefix(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = trimmed.filter { $0.isLetter || $0.isNumber || $0 == "_" }
        guard let first = allowed.first, first.isLetter || first == "_" else { return "" }
        return allowed
    }

    private static func applyPrefix(_ prefix: String, to name: String) -> String {
        guard !prefix.isEmpty else { return name }
        return name.hasPrefix(prefix) ? name : "\(prefix)\(name)"
    }

    private static func allocateTypeName(_ base: String, used: inout Set<String>) -> String {
        let candidate = sanitizeTypeName(base)
        if !used.contains(toSnakeCase(candidate)) {
            used.insert(toSnakeCase(candidate))
            return candidate
        }
        var idx = 2
        while used.contains(toSnakeCase("\(candidate)\(idx)")) { idx += 1 }
        let unique = "\(candidate)\(idx)"
        used.insert(toSnakeCase(unique))
        return unique
    }

    private static func sanitizeTypeName(_ raw: String) -> String {
        let filtered = raw.filter { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "_" }
        if filtered.isEmpty { return "ModelItem" }
        if let first = filtered.first, first.isNumber {
            return "Model\(filtered)"
        }
        return filtered.prefix(1).uppercased() + filtered.dropFirst()
    }

    fileprivate static func splitIdentifierTokens(_ raw: String) -> [String] {
        let coarse = raw.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !$0.isEmpty }
        var tokens: [String] = []
        for seg in coarse {
            var current = ""
            let chars = Array(seg)
            for i in chars.indices {
                let ch = chars[i]
                if i > 0 && ch.isUppercase && chars[i - 1].isLowercase {
                    tokens.append(current)
                    current = String(ch)
                } else {
                    current.append(ch)
                }
            }
            if !current.isEmpty { tokens.append(current) }
        }
        return tokens
    }

    private static func splitASCIIIdentifierTokens(_ raw: String) -> [String] {
        let coarse = raw.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.map(String.init).filter { !$0.isEmpty }
        var tokens: [String] = []
        for seg in coarse {
            var current = ""
            let chars = Array(seg)
            for i in chars.indices {
                let ch = chars[i]
                if i > 0 && ch.isUppercase && chars[i - 1].isLowercase {
                    tokens.append(current)
                    current = String(ch)
                } else {
                    current.append(ch)
                }
            }
            if !current.isEmpty { tokens.append(current) }
        }
        return tokens
    }

    fileprivate static func toPascalCase(_ raw: String) -> String {
        let tokens = splitIdentifierTokens(raw)
        return tokens.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
    }

    fileprivate static func toSnakeCase(_ raw: String) -> String {
        let tokens = splitIdentifierTokens(raw)
        guard !tokens.isEmpty else { return "field" }
        let joined = tokens.map { $0.lowercased() }.joined(separator: "_")
        if let first = joined.first, first.isNumber { return "field_\(joined)" }
        return joined
    }

    fileprivate static func toASCIIPascalCase(_ raw: String) -> String {
        let tokens = splitASCIIIdentifierTokens(raw)
        guard !tokens.isEmpty else { return "Field" }
        let joined = tokens.map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }.joined()
        if let first = joined.first, first.isNumber { return "Field\(joined)" }
        return joined
    }

    fileprivate static func toASCIICamelCase(_ raw: String) -> String {
        let tokens = splitASCIIIdentifierTokens(raw)
        guard let first = tokens.first else { return "field" }
        let head = first.lowercased()
        let tail = tokens.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }.joined()
        let joined = head + tail
        if let ch = joined.first, ch.isNumber { return "field_\(joined)" }
        return joined
    }

    fileprivate static func toASCIISnakeCase(_ raw: String) -> String {
        let tokens = splitASCIIIdentifierTokens(raw)
        guard !tokens.isEmpty else { return "field" }
        let joined = tokens.map { $0.lowercased() }.joined(separator: "_")
        if let first = joined.first, first.isNumber { return "field_\(joined)" }
        return joined
    }

    fileprivate static func toGoExportedName(_ raw: String) -> String {
        let acronyms: Set<String> = ["id", "url", "uri", "http", "https", "ip", "api", "json", "xml", "uid", "uuid", "sdk", "os", "ios"]
        let parts = splitIdentifierTokens(raw)
        if parts.isEmpty { return "Field" }
        let joined = parts.map { token -> String in
            let lower = token.lowercased()
            if acronyms.contains(lower) { return lower.uppercased() }
            return lower.prefix(1).uppercased() + lower.dropFirst()
        }.joined()
        if let first = joined.first, first.isNumber { return "Field\(joined)" }
        return joined
    }

    private static func makePropertyName(_ rawKey: String, camelCase: Bool) -> String {
        let cleaned = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "field" }
        var result: String
        if camelCase && (cleaned.contains("_") || cleaned.contains("-") || cleaned.contains(" ")) {
            let parts = cleaned.split { $0 == "_" || $0 == "-" || $0 == " " }.map(String.init).filter { !$0.isEmpty }
            if let first = parts.first {
                let head = first.prefix(1).lowercased() + first.dropFirst()
                let tail = parts.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
                result = head + tail
            } else {
                result = cleaned
            }
        } else {
            result = cleaned.filter { $0.isLetter || $0.isNumber || $0 == "_" }
        }
        result = result.filter { $0.isLetter || $0.isNumber || $0 == "_" }
        if result.isEmpty || result == "_" { return "field" }
        if let first = result.first, first.isNumber { return "field_\(result)" }
        return result
    }

    private static func singularize(_ name: String) -> String {
        if name.hasSuffix("ies"), name.count > 3 {
            return String(name.dropLast(3)) + "y"
        }
        if name.hasSuffix("ses"), name.count > 3 {
            return String(name.dropLast(2))
        }
        if name.hasSuffix("s"), !name.hasSuffix("ss"), name.count > 2 {
            return String(name.dropLast())
        }
        return name
    }

    fileprivate static func isValidJSIdentifier(_ key: String) -> Bool {
        guard let first = key.first, first.isLetter || first == "_" || first == "$" else { return false }
        return key.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" }
    }
}

// MARK: - 1. Swift 构建器（Codable Struct/Class · SmartCodable · HandyJSON · KakaJSON · ObjectMapper · SwiftyJSON）

private nonisolated struct SwiftModelEmitter: ModelCodeEmitter {
    let language: ModelTargetLanguage = .swift

    private static let keywords: Set<String> = [
        "associatedtype", "class", "deinit", "enum", "extension", "fileprivate", "func", "import",
        "init", "inout", "internal", "let", "open", "operator", "private", "precedencegroup",
        "protocol", "public", "rethrows", "static", "struct", "subscript", "typealias", "var",
        "break", "case", "catch", "continue", "default", "defer", "do", "else", "fallthrough",
        "for", "guard", "if", "in", "repeat", "return", "throw", "switch", "where", "while",
        "as", "false", "is", "nil", "self", "Self", "super", "throws", "true", "try", "Any", "Type"
    ]

    func emit(schema: JSONModelGenerator.RootSchema, options: JSONModelGenerator.Options) -> [GeneratedModelFile] {
        let fileName = "\(schema.rootName).swift"
        let access = options.includePublicAccess ? "public " : ""
        let fw = options.framework
        let isClass: Bool = {
            switch fw {
            case .swiftCodableClass: return true
            case .swiftCodableStruct: return false
            default: return options.swiftUseClass
            }
        }()
        let forceVar = fw == .swiftSmartCodable || fw == .swiftHandyJSON || fw == .swiftKakaJSON || fw == .swiftObjectMapper || isClass
        let propKeyword = (options.swiftMutableVar || forceVar) ? "var" : "let"

        var out: [String] = []
        if options.includeFileHeader {
            out.append(JSONModelGenerator.makeCStyleHeader(fileName: fileName, language: "Swift (\(fw.rawValue))"))
        }
        out.append("import Foundation")
        switch fw {
        case .swiftSmartCodable: out.append("import SmartCodable")
        case .swiftHandyJSON: out.append("import HandyJSON")
        case .swiftKakaJSON: out.append("import KakaJSON")
        case .swiftObjectMapper: out.append("import ObjectMapper")
        case .swiftSwiftyJSON: out.append("import SwiftyJSON")
        default: break
        }
        out.append("")

        if schema.isRootArray, let elem = schema.rootArrayElementType {
            out.append("\(access)typealias \(schema.rootName) = [\(swiftTypeName(elem, framework: fw))]")
            out.append("")
        }

        let parent = options.parentClassName.trimmingCharacters(in: .whitespacesAndNewlines)
        for (idx, entity) in schema.entities.enumerated() {
            var conformances: [String] = []
            if isClass && !parent.isEmpty {
                conformances.append(parent)
            }
            switch fw {
            case .swiftCodableStruct:
                conformances.append("Codable")
                if options.swiftIncludeSendable { conformances.append("Sendable") }
            case .swiftCodableClass:
                conformances.append("Codable")
            case .swiftSmartCodable:
                conformances.append("SmartCodable")
                if !isClass && options.swiftIncludeSendable { conformances.append("Sendable") }
            case .swiftHandyJSON:
                conformances.append("HandyJSON")
            case .swiftKakaJSON:
                conformances.append("Convertible")
            case .swiftObjectMapper:
                conformances.append("Mappable")
            case .swiftSwiftyJSON:
                if !isClass && options.swiftIncludeSendable { conformances.append("Sendable") }
            default:
                conformances.append("Codable")
            }

            let kindDecl = isClass ? "class" : "struct"
            let conformanceClause = conformances.isEmpty ? "" : ": \(conformances.joined(separator: ", "))"
            out.append("\(access)\(kindDecl) \(entity.name)\(conformanceClause) {")

            var codingKeys: [(escaped: String, clean: String, raw: String)] = []
            for field in entity.fields {
                let clean = field.propertyName
                let escaped = Self.keywords.contains(clean) ? "`\(clean)`" : clean
                codingKeys.append((escaped, clean, field.rawKey))

                let base = swiftTypeName(field.type, framework: fw)
                let finalType = field.isNullable ? "\(base)?" : base
                let needsDefault = !field.isNullable && (fw == .swiftSmartCodable || fw == .swiftHandyJSON || fw == .swiftKakaJSON || fw == .swiftObjectMapper)
                if fw == .swiftObjectMapper, !field.isNullable, case .object = field.type {
                    out.append("    \(access)\(propKeyword) \(escaped): \(base)!")
                } else if needsDefault {
                    out.append("    \(access)\(propKeyword) \(escaped): \(finalType) = \(swiftDefaultValue(field.type, framework: fw))")
                } else {
                    out.append("    \(access)\(propKeyword) \(escaped): \(finalType)")
                }
            }

            let mappedKeys = codingKeys.filter { $0.clean != $0.raw }
            let initPrefix = isClass ? "required \(access)init" : "\(access)init"

            switch fw {
            case .swiftSmartCodable:
                out.append("")
                out.append("    \(initPrefix)() {}")
                if !mappedKeys.isEmpty {
                    out.append("")
                    out.append("    \(access)static func mappingForKey() -> [SmartKeyTransformer]? {")
                    out.append("        [")
                    for pair in mappedKeys {
                        out.append("            CodingKeys.\(pair.escaped) <--- \"\(JSONModelGenerator.literal(pair.raw, .swift))\",")
                    }
                    out.append("        ]")
                    out.append("    }")
                }

            case .swiftHandyJSON:
                out.append("")
                out.append("    \(initPrefix)() {}")
                if !mappedKeys.isEmpty {
                    out.append("")
                    let mut = isClass ? "" : "mutating "
                    out.append("    \(access)\(mut)func mapping(mapper: HelpingMapper) {")
                    for pair in mappedKeys {
                        out.append("        mapper <<< self.\(pair.escaped) <-- \"\(JSONModelGenerator.literal(pair.raw, .swift))\"")
                    }
                    out.append("    }")
                }

            case .swiftKakaJSON:
                out.append("")
                out.append("    \(initPrefix)() {}")
                if !mappedKeys.isEmpty {
                    out.append("")
                    out.append("    \(access)func kj_modelKey(from property: Property) -> ModelPropertyKey {")
                    out.append("        switch property.name {")
                    for pair in mappedKeys {
                        out.append("        case \"\(pair.clean)\": return \"\(JSONModelGenerator.literal(pair.raw, .swift))\"")
                    }
                    out.append("        default: return property.name")
                    out.append("        }")
                    out.append("    }")
                }

            case .swiftObjectMapper:
                out.append("")
                out.append("    \(initPrefix)?(map: Map) {}")
                out.append("")
                let mut = isClass ? "" : "mutating "
                out.append("    \(access)\(mut)func mapping(map: Map) {")
                for pair in codingKeys {
                    out.append("        \(pair.escaped) <- map[\"\(JSONModelGenerator.literal(pair.raw, .swift))\"]")
                }
                out.append("    }")

            case .swiftSwiftyJSON:
                out.append("")
                out.append("    \(initPrefix)(json: JSON) {")
                for field in entity.fields {
                    let clean = field.propertyName
                    let escaped = Self.keywords.contains(clean) ? "`\(clean)`" : clean
                    let raw = JSONModelGenerator.literal(field.rawKey, .swift)
                    let expr = swiftyJSONExpr(for: field.type, rawKey: raw, nullable: field.isNullable)
                    out.append("        self.\(escaped) = \(expr)")
                }
                out.append("    }")

            default:
                if !mappedKeys.isEmpty {
                    out.append("")
                    out.append("    enum CodingKeys: String, CodingKey {")
                    for pair in codingKeys {
                        if pair.clean == pair.raw {
                            out.append("        case \(pair.escaped)")
                        } else {
                            out.append("        case \(pair.escaped) = \"\(JSONModelGenerator.literal(pair.raw, .swift))\"")
                        }
                    }
                    out.append("    }")
                }
            }

            out.append("}")
            if idx < schema.entities.count - 1 { out.append("") }
        }

        return [GeneratedModelFile(fileName: fileName, label: fileName, content: out.joined(separator: "\n"))]
    }

    private func swiftTypeName(_ type: JSONModelGenerator.FieldType, framework: ModelSerializationStyle) -> String {
        switch type {
        case .string: return "String"
        case .int: return "Int"
        case .double: return "Double"
        case .bool: return "Bool"
        case .anyObject:
            switch framework {
            case .swiftSwiftyJSON: return "JSON"
            case .swiftHandyJSON, .swiftKakaJSON, .swiftObjectMapper: return "Any"
            default: return "String"
            }
        case .object(let name): return name
        case .array(let elem): return "[\(swiftTypeName(elem, framework: framework))]"
        }
    }

    private func swiftDefaultValue(_ type: JSONModelGenerator.FieldType, framework: ModelSerializationStyle) -> String {
        switch type {
        case .string: return "\"\""
        case .anyObject:
            switch framework {
            case .swiftSwiftyJSON: return "JSON.null"
            case .swiftHandyJSON, .swiftKakaJSON, .swiftObjectMapper: return "\"\""
            default: return "\"\""
            }
        case .int: return "0"
        case .double: return "0.0"
        case .bool: return "false"
        case .object(let name): return "\(name)()"
        case .array: return "[]"
        }
    }

    private func swiftyJSONExpr(for type: JSONModelGenerator.FieldType, rawKey: String, nullable: Bool) -> String {
        let sub = "json[\"\(rawKey)\"]"
        switch type {
        case .string: return nullable ? "\(sub).string" : "\(sub).stringValue"
        case .int: return nullable ? "\(sub).int" : "\(sub).intValue"
        case .double: return nullable ? "\(sub).double" : "\(sub).doubleValue"
        case .bool: return nullable ? "\(sub).bool" : "\(sub).boolValue"
        case .anyObject: return sub
        case .object(let name):
            return nullable ? "\(sub).exists() ? \(name)(json: \(sub)) : nil" : "\(name)(json: \(sub))"
        case .array(let elem):
            let mapped: String
            switch elem {
            case .object(let child): mapped = "\(sub).arrayValue.map { \(child)(json: $0) }"
            case .string: mapped = "\(sub).arrayValue.map(\\.stringValue)"
            case .int: mapped = "\(sub).arrayValue.map(\\.intValue)"
            case .double: mapped = "\(sub).arrayValue.map(\\.doubleValue)"
            case .bool: mapped = "\(sub).arrayValue.map(\\.boolValue)"
            default: mapped = "\(sub).arrayValue"
            }
            return nullable ? "\(sub).array != nil ? \(mapped) : nil" : mapped
        }
    }
}

// MARK: - 2. Objective-C 双文件构建器（.h + .m，支持 YYModel / MJExtension / JSONModel / 原生 NSObject）

private nonisolated struct ObjectiveCModelEmitter: ModelCodeEmitter {
    let language: ModelTargetLanguage = .objectiveC

    static let keywords: Set<String> = [
        "id", "description", "hash", "superclass", "class", "self", "super", "new", "copy", "mutableCopy",
        "auto", "break", "case", "char", "const", "continue", "default", "do", "double", "else", "enum",
        "extern", "float", "for", "goto", "if", "int", "long", "register", "return", "short", "signed",
        "sizeof", "static", "struct", "switch", "typedef", "union", "unsigned", "void", "volatile", "while",
        "inline", "bool", "YES", "NO", "nil", "Nil", "NULL", "operator", "template", "delete"
    ]

    func splitImportLine(for dependencyName: String, options: JSONModelGenerator.Options) -> String? {
        "#import \"\(dependencyName).h\""
    }

    func emit(schema: JSONModelGenerator.RootSchema, options: JSONModelGenerator.Options) -> [GeneratedModelFile] {
        let hName = "\(schema.rootName).h"
        let mName = "\(schema.rootName).m"
        let parent = options.parentClassName.trimmingCharacters(in: .whitespacesAndNewlines)
        let isJSONModel = options.framework == .objcJSONModel
        let superClass = parent.isEmpty ? (isJSONModel ? "JSONModel" : "NSObject") : parent

        var hLines: [String] = []
        var mLines: [String] = []

        if options.includeFileHeader {
            hLines.append(JSONModelGenerator.makeCStyleHeader(fileName: hName, language: "Objective-C (\(options.framework.rawValue))"))
            mLines.append(JSONModelGenerator.makeCStyleHeader(fileName: mName, language: "Objective-C (\(options.framework.rawValue))"))
        }

        hLines.append("#import <Foundation/Foundation.h>")
        switch options.framework {
        case .objcYYModel:
            hLines.append("// 依赖 YYModel: #import <YYModel/YYModel.h>")
        case .objcMJExtension:
            hLines.append("// 依赖 MJExtension: #import <MJExtension/MJExtension.h>")
        case .objcJSONModel:
            hLines.append("#import <JSONModel/JSONModel.h>")
        default:
            break
        }
        hLines.append("")

        if schema.entities.count > 1 {
            let forwards = schema.entities.dropFirst().map(\.name).joined(separator: ", ")
            hLines.append("@class \(forwards);")
            if isJSONModel {
                let protocols = schema.entities.dropFirst().map { "@protocol \($0.name);" }.joined(separator: "\n")
                hLines.append(protocols)
            }
            hLines.append("")
        }
        hLines.append("NS_ASSUME_NONNULL_BEGIN")
        hLines.append("")

        mLines.append("#import \"\(hName)\"")
        mLines.append("")

        for (idx, entity) in schema.entities.enumerated() {
            if isJSONModel {
                hLines.append("@protocol \(entity.name);")
            }
            hLines.append("@interface \(entity.name) : \(superClass)")
            hLines.append("")

            var mappedKeys: [(prop: String, raw: String)] = []
            var arrayClassMappings: [(prop: String, elemClass: String)] = []

            for field in entity.fields {
                let prop = Self.keywords.contains(field.propertyName) ? "\(field.propertyName)Value" : field.propertyName
                if prop != field.rawKey {
                    mappedKeys.append((prop, field.rawKey))
                }
                let nullability = field.isNullable ? ", nullable" : ""
                let jmOpt = (isJSONModel && field.isNullable) ? " <Optional>" : ""
                switch field.type {
                case .string:
                    hLines.append("@property (nonatomic, copy\(nullability)) NSString\(jmOpt) *\(prop);")
                case .int:
                    hLines.append("@property (nonatomic, assign) NSInteger \(prop);")
                case .double:
                    hLines.append("@property (nonatomic, assign) double \(prop);")
                case .bool:
                    hLines.append("@property (nonatomic, assign) BOOL \(prop);")
                case .anyObject:
                    hLines.append("@property (nonatomic, strong\(nullability)) id\(jmOpt) \(prop);")
                case .object(let childName):
                    hLines.append("@property (nonatomic, strong\(nullability)) \(childName)\(jmOpt) *\(prop);")
                case .array(let elem):
                    if isJSONModel, case .object(let elemClass) = elem {
                        let proto = field.isNullable ? "<\(elemClass), Optional>" : "<\(elemClass)>"
                        hLines.append("@property (nonatomic, copy\(nullability)) NSArray\(proto) *\(prop);")
                        arrayClassMappings.append((prop, elemClass))
                    } else {
                        let generic = objcGenericType(elem)
                        hLines.append("@property (nonatomic, copy\(nullability)) NSArray<\(generic)>\(jmOpt) *\(prop);")
                        if case .object(let elemClass) = elem {
                            arrayClassMappings.append((prop, elemClass))
                        }
                    }
                }
            }

            if options.framework == .objcFoundation {
                hLines.append("")
                hLines.append("- (instancetype)initWithDictionary:(NSDictionary *)dict;")
            }

            hLines.append("")
            hLines.append("@end")
            if idx < schema.entities.count - 1 { hLines.append("") }

            mLines.append("@implementation \(entity.name)")
            switch options.framework {
            case .objcYYModel:
                if !mappedKeys.isEmpty {
                    mLines.append("")
                    mLines.append("+ (NSDictionary<NSString *, id> *)modelCustomPropertyMapper {")
                    mLines.append("    return @{")
                    for pair in mappedKeys {
                        mLines.append("        @\"\(pair.prop)\": @\"\(JSONModelGenerator.literal(pair.raw, .objectiveC))\",")
                    }
                    mLines.append("    };")
                    mLines.append("}")
                }
                if !arrayClassMappings.isEmpty {
                    mLines.append("")
                    mLines.append("+ (NSDictionary<NSString *, id> *)modelContainerPropertyGenericClass {")
                    mLines.append("    return @{")
                    for pair in arrayClassMappings {
                        mLines.append("        @\"\(pair.prop)\": [\(pair.elemClass) class],")
                    }
                    mLines.append("    };")
                    mLines.append("}")
                }
            case .objcMJExtension:
                if !mappedKeys.isEmpty {
                    mLines.append("")
                    mLines.append("+ (NSDictionary *)mj_replacedKeyFromPropertyName {")
                    mLines.append("    return @{")
                    for pair in mappedKeys {
                        mLines.append("        @\"\(pair.prop)\": @\"\(JSONModelGenerator.literal(pair.raw, .objectiveC))\",")
                    }
                    mLines.append("    };")
                    mLines.append("}")
                }
                if !arrayClassMappings.isEmpty {
                    mLines.append("")
                    mLines.append("+ (NSDictionary *)mj_objectClassInArray {")
                    mLines.append("    return @{")
                    for pair in arrayClassMappings {
                        mLines.append("        @\"\(pair.prop)\": [\(pair.elemClass) class],")
                    }
                    mLines.append("    };")
                    mLines.append("}")
                }
            case .objcJSONModel:
                if !mappedKeys.isEmpty {
                    mLines.append("")
                    mLines.append("+ (JSONKeyMapper *)keyMapper {")
                    mLines.append("    return [[JSONKeyMapper alloc] initWithModelToJSONDictionary:@{")
                    for pair in mappedKeys {
                        mLines.append("        @\"\(pair.prop)\": @\"\(JSONModelGenerator.literal(pair.raw, .objectiveC))\",")
                    }
                    mLines.append("    }];")
                    mLines.append("}")
                }
                if options.allOptional {
                    mLines.append("")
                    mLines.append("+ (BOOL)propertyIsOptional:(NSString *)propertyName {")
                    mLines.append("    return YES;")
                    mLines.append("}")
                }
            default:
                mLines.append("")
                mLines.append("- (instancetype)initWithDictionary:(NSDictionary *)dict {")
                mLines.append("    self = [super init];")
                mLines.append("    if (self && [dict isKindOfClass:[NSDictionary class]]) {")
                for field in entity.fields {
                    let prop = Self.keywords.contains(field.propertyName) ? "\(field.propertyName)Value" : field.propertyName
                    let raw = JSONModelGenerator.literal(field.rawKey, .objectiveC)
                    switch field.type {
                    case .string:
                        mLines.append("        id v_\(prop) = dict[@\"\(raw)\"];")
                        mLines.append("        if ([v_\(prop) isKindOfClass:[NSString class]]) { _\(prop) = [v_\(prop) copy]; }")
                    case .int:
                        mLines.append("        if ([dict[@\"\(raw)\"] respondsToSelector:@selector(integerValue)]) { _\(prop) = [dict[@\"\(raw)\"] integerValue]; }")
                    case .double:
                        mLines.append("        if ([dict[@\"\(raw)\"] respondsToSelector:@selector(doubleValue)]) { _\(prop) = [dict[@\"\(raw)\"] doubleValue]; }")
                    case .bool:
                        mLines.append("        if ([dict[@\"\(raw)\"] respondsToSelector:@selector(boolValue)]) { _\(prop) = [dict[@\"\(raw)\"] boolValue]; }")
                    case .anyObject:
                        mLines.append("        if (dict[@\"\(raw)\"] != [NSNull null]) { _\(prop) = dict[@\"\(raw)\"]; }")
                    case .object(let child):
                        mLines.append("        if ([dict[@\"\(raw)\"] isKindOfClass:[NSDictionary class]]) { _\(prop) = [[\(child) alloc] initWithDictionary:dict[@\"\(raw)\"]]; }")
                    case .array(let elem):
                        if case .object(let elemClass) = elem {
                            mLines.append("        if ([dict[@\"\(raw)\"] isKindOfClass:[NSArray class]]) {")
                            mLines.append("            NSMutableArray<\(elemClass) *> *arr = [NSMutableArray array];")
                            mLines.append("            for (id item in dict[@\"\(raw)\"]) {")
                            mLines.append("                if ([item isKindOfClass:[NSDictionary class]]) { [arr addObject:[[\(elemClass) alloc] initWithDictionary:item]]; }")
                            mLines.append("            }")
                            mLines.append("            _\(prop) = [arr copy];")
                            mLines.append("        }")
                        } else {
                            mLines.append("        if ([dict[@\"\(raw)\"] isKindOfClass:[NSArray class]]) { _\(prop) = [dict[@\"\(raw)\"] copy]; }")
                        }
                    }
                }
                mLines.append("    }")
                mLines.append("    return self;")
                mLines.append("}")
            }
            mLines.append("")
            mLines.append("@end")
            if idx < schema.entities.count - 1 { mLines.append("") }
        }

        hLines.append("")
        hLines.append("NS_ASSUME_NONNULL_END")

        return [
            GeneratedModelFile(fileName: hName, label: "\(hName)（头文件）", content: hLines.joined(separator: "\n")),
            GeneratedModelFile(fileName: mName, label: "\(mName)（实现文件）", content: mLines.joined(separator: "\n"))
        ]
    }

    private func objcGenericType(_ type: JSONModelGenerator.FieldType) -> String {
        switch type {
        case .string: return "NSString *"
        case .int, .double, .bool: return "NSNumber *"
        case .anyObject: return "id"
        case .object(let name): return "\(name) *"
        case .array(let inner): return "NSArray<\(objcGenericType(inner))> *"
        }
    }
}

// MARK: - 3. Kotlin (Android) 构建器（Gson / kotlinx.serialization / Moshi）

private nonisolated struct KotlinModelEmitter: ModelCodeEmitter {
    let language: ModelTargetLanguage = .kotlin

    private static let keywords: Set<String> = [
        "as", "break", "class", "continue", "do", "else", "false", "for", "fun", "if", "in", "interface",
        "is", "null", "object", "package", "return", "super", "this", "throw", "true", "try", "typealias",
        "typeof", "val", "var", "when", "while"
    ]

    func emit(schema: JSONModelGenerator.RootSchema, options: JSONModelGenerator.Options) -> [GeneratedModelFile] {
        let fileName = "\(schema.rootName).kt"
        let access = options.includePublicAccess ? "public " : ""
        let parent = options.parentClassName.trimmingCharacters(in: .whitespacesAndNewlines)

        var out: [String] = []
        if options.includeFileHeader {
            out.append(JSONModelGenerator.makeCStyleHeader(fileName: fileName, language: "Kotlin (\(options.framework.rawValue))"))
        }
        switch options.framework {
        case .kotlinSerialization:
            out.append("import kotlinx.serialization.SerialName")
            out.append("import kotlinx.serialization.Serializable")
        case .kotlinMoshi:
            out.append("import com.squareup.moshi.Json")
            out.append("import com.squareup.moshi.JsonClass")
        default:
            out.append("import com.google.gson.annotations.SerializedName")
        }
        out.append("")

        for (idx, entity) in schema.entities.enumerated() {
            if options.framework == .kotlinSerialization {
                out.append("@Serializable")
            } else if options.framework == .kotlinMoshi {
                out.append("@JsonClass(generateAdapter = true)")
            }
            let parentClause = parent.isEmpty ? "" : " : \(parent)()"
            if entity.fields.isEmpty {
                out.append("\(access)class \(entity.name)\(parentClause)")
            } else {
                out.append("\(access)data class \(entity.name)(")
                for (fIdx, field) in entity.fields.enumerated() {
                    let prop = Self.keywords.contains(field.propertyName) ? "`\(field.propertyName)`" : field.propertyName
                    let base = kotlinTypeName(field.type)
                    let finalType = field.isNullable ? "\(base)? = null" : base
                    let comma = fIdx < entity.fields.count - 1 ? "," : ""
                    if field.propertyName != field.rawKey || options.framework == .kotlinGson {
                        switch options.framework {
                        case .kotlinSerialization:
                            out.append("    @SerialName(\"\(JSONModelGenerator.literal(field.rawKey, .kotlin))\")")
                        case .kotlinMoshi:
                            out.append("    @Json(name = \"\(JSONModelGenerator.literal(field.rawKey, .kotlin))\")")
                        default:
                            out.append("    @SerializedName(\"\(JSONModelGenerator.literal(field.rawKey, .kotlin))\")")
                        }
                    }
                    out.append("    val \(prop): \(finalType)\(comma)")
                }
                out.append(")\(parentClause)")
            }
            if idx < schema.entities.count - 1 { out.append("") }
        }

        return [GeneratedModelFile(fileName: fileName, label: fileName, content: out.joined(separator: "\n"))]
    }

    private func kotlinTypeName(_ type: JSONModelGenerator.FieldType) -> String {
        switch type {
        case .string: return "String"
        case .int: return "Long"
        case .double: return "Double"
        case .bool: return "Boolean"
        case .anyObject: return "Any"
        case .object(let name): return name
        case .array(let elem): return "List<\(kotlinTypeName(elem))>"
        }
    }
}

// MARK: - 4. Dart / Flutter 构建器（标准 fromJson / json_serializable / Freezed）

private nonisolated struct DartModelEmitter: ModelCodeEmitter {
    let language: ModelTargetLanguage = .dart

    static let keywords: Set<String> = [
        "abstract", "as", "assert", "async", "await", "break", "case", "catch", "class", "const",
        "continue", "default", "deferred", "do", "dynamic", "else", "enum", "export", "extends",
        "extension", "external", "factory", "false", "final", "finally", "for", "get", "if", "implements",
        "import", "in", "interface", "is", "late", "library", "mixin", "new", "null", "operator", "part",
        "required", "rethrow", "return", "set", "static", "super", "switch", "this", "throw", "true",
        "try", "typedef", "var", "void", "while", "with", "yield"
    ]

    func splitImportLine(for dependencyName: String, options: JSONModelGenerator.Options) -> String? {
        "import '\(JSONModelGenerator.toSnakeCase(dependencyName)).dart';"
    }

    func emit(schema: JSONModelGenerator.RootSchema, options: JSONModelGenerator.Options) -> [GeneratedModelFile] {
        let snakeFile = JSONModelGenerator.toSnakeCase(schema.rootName)
        let fileName = "\(snakeFile).dart"
        let fw = options.framework

        var out: [String] = []
        if options.includeFileHeader {
            out.append(JSONModelGenerator.makeCStyleHeader(fileName: fileName, language: "Dart / Flutter (\(fw.rawValue))"))
        }
        if fw == .dartJsonSerializable {
            out.append("import 'package:json_annotation/json_annotation.dart';")
            out.append("")
            out.append("part '\(snakeFile).g.dart';")
            out.append("")
        } else if fw == .dartFreezed {
            out.append("import 'package:freezed_annotation/freezed_annotation.dart';")
            out.append("")
            out.append("part '\(snakeFile).freezed.dart';")
            out.append("part '\(snakeFile).g.dart';")
            out.append("")
        }

        for (idx, entity) in schema.entities.enumerated() {
            if fw == .dartFreezed {
                out.append("@freezed")
                out.append("class \(entity.name) with _$\(entity.name) {")
                if entity.fields.isEmpty {
                    out.append("  const factory \(entity.name)() = _\(entity.name);")
                } else {
                    out.append("  const factory \(entity.name)({")
                    for field in entity.fields {
                        let prop = Self.keywords.contains(field.propertyName) ? "\(field.propertyName)Value" : field.propertyName
                        let typeStr = dartTypeName(field.type) + (field.isNullable ? "?" : "")
                        let req = field.isNullable ? "" : "required "
                        let keyAnno = prop != field.rawKey ? "@JsonKey(name: '\(JSONModelGenerator.literal(field.rawKey, .dart))') " : ""
                        out.append("    \(keyAnno)\(req)\(typeStr) \(prop),")
                    }
                    out.append("  }) = _\(entity.name);")
                }
                out.append("")
                out.append("  factory \(entity.name).fromJson(Map<String, dynamic> json) => _$\(entity.name)FromJson(json);")
                out.append("}")
            } else {
                if fw == .dartJsonSerializable {
                    out.append("@JsonSerializable()")
                }
                out.append("class \(entity.name) {")
                for field in entity.fields {
                    let prop = Self.keywords.contains(field.propertyName) ? "\(field.propertyName)Value" : field.propertyName
                    let typeStr = dartTypeName(field.type) + (field.isNullable ? "?" : "")
                    if fw == .dartJsonSerializable && prop != field.rawKey {
                        out.append("  @JsonKey(name: '\(JSONModelGenerator.literal(field.rawKey, .dart))')")
                    }
                    out.append("  final \(typeStr) \(prop);")
                }

                out.append("")
                if entity.fields.isEmpty {
                    out.append("  const \(entity.name)();")
                } else {
                    out.append("  const \(entity.name)({")
                    for field in entity.fields {
                        let prop = Self.keywords.contains(field.propertyName) ? "\(field.propertyName)Value" : field.propertyName
                        let req = field.isNullable ? "" : "required "
                        out.append("    \(req)this.\(prop),")
                    }
                    out.append("  });")
                }

                out.append("")
                if fw == .dartJsonSerializable {
                    out.append("  factory \(entity.name).fromJson(Map<String, dynamic> json) => _$\(entity.name)FromJson(json);")
                    out.append("  Map<String, dynamic> toJson() => _$\(entity.name)ToJson(this);")
                } else {
                    out.append("  factory \(entity.name).fromJson(Map<String, dynamic> json) {")
                    out.append("    return \(entity.name)(")
                    for field in entity.fields {
                        let prop = Self.keywords.contains(field.propertyName) ? "\(field.propertyName)Value" : field.propertyName
                        let expr = dartFromJsonExpr(type: field.type, rawKey: field.rawKey, nullable: field.isNullable)
                        out.append("      \(prop): \(expr),")
                    }
                    out.append("    );")
                    out.append("  }")
                    out.append("")
                    out.append("  Map<String, dynamic> toJson() {")
                    out.append("    return {")
                    for field in entity.fields {
                        let prop = Self.keywords.contains(field.propertyName) ? "\(field.propertyName)Value" : field.propertyName
                        let valExpr = dartToJsonExpr(type: field.type, prop: prop, nullable: field.isNullable)
                        out.append("      '\(JSONModelGenerator.literal(field.rawKey, .dart))': \(valExpr),")
                    }
                    out.append("    };")
                    out.append("  }")
                }
                out.append("}")
            }
            if idx < schema.entities.count - 1 { out.append("") }
        }

        return [GeneratedModelFile(fileName: fileName, label: fileName, content: out.joined(separator: "\n"))]
    }

    private func dartTypeName(_ type: JSONModelGenerator.FieldType) -> String {
        switch type {
        case .string: return "String"
        case .int: return "int"
        case .double: return "double"
        case .bool: return "bool"
        case .anyObject: return "dynamic"
        case .object(let name): return name
        case .array(let elem): return "List<\(dartTypeName(elem))>"
        }
    }

    private func dartFromJsonExpr(type: JSONModelGenerator.FieldType, rawKey: String, nullable: Bool) -> String {
        let raw = "json['\(JSONModelGenerator.literal(rawKey, .dart))']"
        switch type {
        case .string:
            return nullable ? "\(raw)?.toString()" : "(\(raw)?.toString() ?? '')"
        case .int:
            return nullable ? "(\(raw) as num?)?.toInt()" : "(\(raw) as num?)?.toInt() ?? 0"
        case .double:
            return nullable ? "(\(raw) as num?)?.toDouble()" : "(\(raw) as num?)?.toDouble() ?? 0.0"
        case .bool:
            return nullable ? "\(raw) as bool?" : "(\(raw) as bool?) ?? false"
        case .anyObject:
            return raw
        case .object(let name):
            if nullable {
                return "\(raw) is Map<String, dynamic> ? \(name).fromJson(\(raw) as Map<String, dynamic>) : null"
            }
            return "\(name).fromJson((\(raw) as Map<String, dynamic>?) ?? const {})"
        case .array(let elem):
            switch elem {
            case .object(let elemClass):
                let mapped = "(\(raw) as List<dynamic>?)?.whereType<Map<String, dynamic>>().map(\(elemClass).fromJson).toList()"
                return nullable ? mapped : "(\(mapped) ?? const [])"
            case .string:
                let mapped = "(\(raw) as List<dynamic>?)?.map((e) => e.toString()).toList()"
                return nullable ? mapped : "(\(mapped) ?? const [])"
            case .int:
                let mapped = "(\(raw) as List<dynamic>?)?.map((e) => (e as num).toInt()).toList()"
                return nullable ? mapped : "(\(mapped) ?? const [])"
            case .double:
                let mapped = "(\(raw) as List<dynamic>?)?.map((e) => (e as num).toDouble()).toList()"
                return nullable ? mapped : "(\(mapped) ?? const [])"
            default:
                let mapped = "(\(raw) as List<dynamic>?)"
                return nullable ? mapped : "(\(mapped) ?? const [])"
            }
        }
    }

    private func dartToJsonExpr(type: JSONModelGenerator.FieldType, prop: String, nullable: Bool) -> String {
        switch type {
        case .object:
            return nullable ? "\(prop)?.toJson()" : "\(prop).toJson()"
        case .array(let elem):
            if case .object = elem {
                return nullable ? "\(prop)?.map((e) => e.toJson()).toList()" : "\(prop).map((e) => e.toJson()).toList()"
            }
            return prop
        default:
            return prop
        }
    }
}

// MARK: - 5. ArkTS (HarmonyOS 鸿蒙 NEXT) 构建器（Interface / @Observed Class）

private nonisolated struct ArkTSModelEmitter: ModelCodeEmitter {
    let language: ModelTargetLanguage = .arkTS

    static let keywords: Set<String> = [
        "break", "case", "catch", "class", "const", "continue", "debugger", "default", "delete", "do",
        "else", "enum", "export", "extends", "false", "finally", "for", "function", "if", "import", "in",
        "instanceof", "interface", "let", "new", "null", "package", "private", "protected", "public",
        "return", "static", "super", "switch", "this", "throw", "true", "try", "typeof", "var", "void",
        "while", "with", "yield", "implements", "type"
    ]

    func splitImportLine(for dependencyName: String, options: JSONModelGenerator.Options) -> String? {
        "import { \(dependencyName) } from './\(dependencyName)';"
    }

    func emit(schema: JSONModelGenerator.RootSchema, options: JSONModelGenerator.Options) -> [GeneratedModelFile] {
        let fileName = "\(schema.rootName).ets"
        let parent = options.parentClassName.trimmingCharacters(in: .whitespacesAndNewlines)
        let ext = parent.isEmpty ? "" : " extends \(parent)"
        let useObserved = options.framework == .arkTSObservedClass

        var out: [String] = []
        if options.includeFileHeader {
            out.append(JSONModelGenerator.makeCStyleHeader(fileName: fileName, language: "ArkTS / HarmonyOS (\(options.framework.rawValue))"))
        }
        if schema.isRootArray, let elem = schema.rootArrayElementType {
            out.append("export type \(schema.rootName) = \(arkTypeName(elem))[];")
            out.append("")
        }

        for (idx, entity) in schema.entities.enumerated() {
            if useObserved {
                out.append("@Observed")
                out.append("export class \(entity.name)\(ext) {")
                for field in entity.fields {
                    let typeName = arkTypeName(field.type)
                    if field.isNullable {
                        out.append("  \(field.propertyName)?: \(typeName);")
                    } else {
                        out.append("  \(field.propertyName): \(typeName) = \(arkDefaultValue(field.type));")
                    }
                }
                out.append("")
                out.append("  static fromJSON(json: Record<string, Object>): \(entity.name) {")
                out.append("    const model = new \(entity.name)();")
                for field in entity.fields {
                    let raw = JSONModelGenerator.literal(field.rawKey, .arkTS)
                    switch field.type {
                    case .object(let child):
                        out.append("    if (json[\"\(raw)\"]) { model.\(field.propertyName) = \(child).fromJSON(json[\"\(raw)\"] as Record<string, Object>); }")
                    case .array(let elem):
                        if case .object(let child) = elem {
                            out.append("    if (Array.isArray(json[\"\(raw)\"])) { model.\(field.propertyName) = (json[\"\(raw)\"] as Object[]).map((item) => \(child).fromJSON(item as Record<string, Object>)); }")
                        } else {
                            out.append("    if (Array.isArray(json[\"\(raw)\"])) { model.\(field.propertyName) = json[\"\(raw)\"] as \(arkTypeName(field.type)); }")
                        }
                    default:
                        out.append("    if (json[\"\(raw)\"] !== undefined) { model.\(field.propertyName) = json[\"\(raw)\"] as \(arkTypeName(field.type)); }")
                    }
                }
                out.append("    return model;")
                out.append("  }")
                out.append("}")
            } else {
                out.append("export interface \(entity.name)\(ext) {")
                for field in entity.fields {
                    let key = options.camelCaseProperties ? field.propertyName : field.rawKey
                    let formattedKey = JSONModelGenerator.isValidJSIdentifier(key) ? key : "\"\(JSONModelGenerator.literal(key, .arkTS))\""
                    let opt = field.isNullable ? "?" : ""
                    if options.camelCaseProperties && key != field.rawKey {
                        out.append("  // JSON key: \"\(JSONModelGenerator.literal(field.rawKey, .arkTS))\"")
                    }
                    out.append("  \(formattedKey)\(opt): \(arkTypeName(field.type));")
                }
                out.append("}")
            }
            if idx < schema.entities.count - 1 { out.append("") }
        }

        return [GeneratedModelFile(fileName: fileName, label: fileName, content: out.joined(separator: "\n"))]
    }

    private func arkTypeName(_ type: JSONModelGenerator.FieldType) -> String {
        switch type {
        case .string: return "string"
        case .int, .double: return "number"
        case .bool: return "boolean"
        case .anyObject: return "Object"
        case .object(let name): return name
        case .array(let elem): return "\(arkTypeName(elem))[]"
        }
    }

    private func arkDefaultValue(_ type: JSONModelGenerator.FieldType) -> String {
        switch type {
        case .string: return "''"
        case .int, .double: return "0"
        case .bool: return "false"
        case .anyObject: return "new Object()"
        case .object(let name): return "new \(name)()"
        case .array: return "[]"
        }
    }
}

// MARK: - 6. TypeScript 构建器（Interface / Type Alias / Zod Schema）

private nonisolated struct TypeScriptModelEmitter: ModelCodeEmitter {
    let language: ModelTargetLanguage = .typeScript

    func splitImportLine(for dependencyName: String, options: JSONModelGenerator.Options) -> String? {
        if options.framework == .tsZodSchema {
            return "import { \(dependencyName)Schema } from './\(dependencyName)';"
        }
        return "import type { \(dependencyName) } from './\(dependencyName)';"
    }

    func emit(schema: JSONModelGenerator.RootSchema, options: JSONModelGenerator.Options) -> [GeneratedModelFile] {
        let fileName = "\(schema.rootName).ts"
        let parent = options.parentClassName.trimmingCharacters(in: .whitespacesAndNewlines)

        var out: [String] = []
        if options.includeFileHeader {
            out.append(JSONModelGenerator.makeCStyleHeader(fileName: fileName, language: "TypeScript (\(options.framework.rawValue))"))
        }

        if options.framework == .tsZodSchema {
            out.append("import { z } from 'zod';")
            out.append("")
            // 子 Schema 在前，避免运行时 TDZ 引用错误
            let ordered = Array(schema.entities.reversed())
            for (idx, entity) in ordered.enumerated() {
                out.append("export const \(entity.name)Schema = z.object({")
                for field in entity.fields {
                    let escapedKey = JSONModelGenerator.literal(field.rawKey, .typeScript)
                    let keyToken = JSONModelGenerator.isValidJSIdentifier(field.rawKey) ? field.rawKey : "\"\(escapedKey)\""
                    var zod = zodTypeExpr(field.type)
                    if field.isNullable { zod += ".nullish()" }
                    out.append("  \(keyToken): \(zod),")
                }
                out.append("});")
                out.append("export type \(entity.name) = z.infer<typeof \(entity.name)Schema>;")
                if idx < ordered.count - 1 { out.append("") }
            }
            if schema.isRootArray, let elem = schema.rootArrayElementType {
                out.append("")
                out.append("export const \(schema.rootName)Schema = z.array(\(zodTypeExpr(elem)));")
                out.append("export type \(schema.rootName) = z.infer<typeof \(schema.rootName)Schema>;")
            }
            return [GeneratedModelFile(fileName: fileName, label: fileName, content: out.joined(separator: "\n"))]
        }

        if schema.isRootArray, let elem = schema.rootArrayElementType {
            out.append("export type \(schema.rootName) = \(tsTypeName(elem))[];")
            out.append("")
        }

        for (idx, entity) in schema.entities.enumerated() {
            if options.framework == .tsTypeAlias {
                let parentJoin = parent.isEmpty ? "" : "\(parent) & "
                out.append("export type \(entity.name) = \(parentJoin){")
            } else {
                let ext = parent.isEmpty ? "" : " extends \(parent)"
                out.append("export interface \(entity.name)\(ext) {")
            }
            for field in entity.fields {
                let key = options.camelCaseProperties ? field.propertyName : field.rawKey
                let formattedKey = JSONModelGenerator.isValidJSIdentifier(key) ? key : "\"\(JSONModelGenerator.literal(key, .typeScript))\""
                let opt = field.isNullable ? "?" : ""
                out.append("    \(formattedKey)\(opt): \(tsTypeName(field.type));")
            }
            out.append(options.framework == .tsTypeAlias ? "};" : "}")
            if idx < schema.entities.count - 1 { out.append("") }
        }

        return [GeneratedModelFile(fileName: fileName, label: fileName, content: out.joined(separator: "\n"))]
    }

    private func tsTypeName(_ type: JSONModelGenerator.FieldType) -> String {
        switch type {
        case .string: return "string"
        case .int, .double: return "number"
        case .bool: return "boolean"
        case .anyObject: return "unknown"
        case .object(let name): return name
        case .array(let elem):
            let inner = tsTypeName(elem)
            return inner.contains(" ") ? "Array<\(inner)>" : "\(inner)[]"
        }
    }

    private func zodTypeExpr(_ type: JSONModelGenerator.FieldType) -> String {
        switch type {
        case .string: return "z.string()"
        case .int: return "z.number().int()"
        case .double: return "z.number()"
        case .bool: return "z.boolean()"
        case .anyObject: return "z.unknown()"
        case .object(let name): return "\(name)Schema"
        case .array(let elem): return "z.array(\(zodTypeExpr(elem)))"
        }
    }
}

// MARK: - 7. JavaScript 构建器（ES6 Class + JSDoc / 纯 JSDoc @typedef）

private nonisolated struct JavaScriptModelEmitter: ModelCodeEmitter {
    let language: ModelTargetLanguage = .javaScript

    func splitImportLine(for dependencyName: String, options: JSONModelGenerator.Options) -> String? {
        options.framework == .jsJSDocTypedef ? nil : "import { \(dependencyName) } from './\(dependencyName).js';"
    }

    func emit(schema: JSONModelGenerator.RootSchema, options: JSONModelGenerator.Options) -> [GeneratedModelFile] {
        let fileName = "\(schema.rootName).js"
        let parent = options.parentClassName.trimmingCharacters(in: .whitespacesAndNewlines)

        var out: [String] = []
        if options.includeFileHeader {
            out.append(JSONModelGenerator.makeCStyleHeader(fileName: fileName, language: "JavaScript (\(options.framework.rawValue))"))
        }

        for (idx, entity) in schema.entities.enumerated() {
            if options.framework == .jsJSDocTypedef {
                out.append("/**")
                out.append(" * @typedef {Object} \(entity.name)")
                for field in entity.fields {
                    let key = field.propertyName
                    let namePart = field.isNullable ? "[\(key)]" : key
                    out.append(" * @property {\(jsDocTypeName(field.type))} \(namePart)")
                }
                out.append(" */")
            } else {
                let ext = parent.isEmpty ? "" : " extends \(parent)"
                out.append("export class \(entity.name)\(ext) {")
                out.append("    /**")
                out.append("     * @param {Record<string, any>} [json={}]")
                out.append("     */")
                out.append("    constructor(json = {}) {")
                if !parent.isEmpty {
                    out.append("        super(json);")
                }
                for field in entity.fields {
                    let prop = field.propertyName
                    let raw = JSONModelGenerator.literal(field.rawKey, .javaScript)
                    let accessExpr = JSONModelGenerator.isValidJSIdentifier(field.rawKey) ? "json.\(field.rawKey)" : "json[\"\(raw)\"]"
                    out.append("        /** @type {\(jsDocTypeName(field.type))\(field.isNullable ? " | null" : "")} */")
                    switch field.type {
                    case .object(let child):
                        out.append("        this.\(prop) = \(accessExpr) ? new \(child)(\(accessExpr)) : null;")
                    case .array(let elem):
                        if case .object(let elemClass) = elem {
                            out.append("        this.\(prop) = Array.isArray(\(accessExpr)) ? \(accessExpr).map((item) => new \(elemClass)(item)) : [];")
                        } else {
                            out.append("        this.\(prop) = Array.isArray(\(accessExpr)) ? \(accessExpr) : [];")
                        }
                    default:
                        out.append("        this.\(prop) = \(accessExpr) ?? \(jsDefaultValue(field.type, nullable: field.isNullable));")
                    }
                }
                out.append("    }")
                out.append("")
                out.append("    static fromJSON(json) {")
                out.append("        return new \(entity.name)(json);")
                out.append("    }")
                out.append("}")
            }
            if idx < schema.entities.count - 1 { out.append("") }
        }

        return [GeneratedModelFile(fileName: fileName, label: fileName, content: out.joined(separator: "\n"))]
    }

    private func jsDocTypeName(_ type: JSONModelGenerator.FieldType) -> String {
        switch type {
        case .string: return "string"
        case .int, .double: return "number"
        case .bool: return "boolean"
        case .anyObject: return "any"
        case .object(let name): return name
        case .array(let elem): return "\(jsDocTypeName(elem))[]"
        }
    }

    private func jsDefaultValue(_ type: JSONModelGenerator.FieldType, nullable: Bool) -> String {
        if nullable { return "null" }
        switch type {
        case .string: return "\"\""
        case .int, .double: return "0"
        case .bool: return "false"
        case .anyObject, .object: return "null"
        case .array: return "[]"
        }
    }
}

// MARK: - 8. Java 构建器（Gson / Jackson / Lombok + Gson / FastJSON2 / Java Record）

private nonisolated struct JavaModelEmitter: ModelCodeEmitter {
    let language: ModelTargetLanguage = .java

    static let keywords: Set<String> = [
        "abstract", "assert", "boolean", "break", "byte", "case", "catch", "char", "class", "const",
        "continue", "default", "do", "double", "else", "enum", "extends", "final", "finally", "float",
        "for", "goto", "if", "implements", "import", "instanceof", "int", "interface", "long", "native",
        "new", "package", "private", "protected", "public", "return", "short", "static", "strictfp",
        "super", "switch", "synchronized", "this", "throw", "throws", "transient", "try", "void",
        "volatile", "while", "true", "false", "null", "record"
    ]

    func emit(schema: JSONModelGenerator.RootSchema, options: JSONModelGenerator.Options) -> [GeneratedModelFile] {
        let fileName = "\(schema.rootName).java"
        let parent = options.parentClassName.trimmingCharacters(in: .whitespacesAndNewlines)
        let extendsClause = parent.isEmpty ? "" : " extends \(parent)"
        let fw = options.framework

        var out: [String] = []
        if options.includeFileHeader {
            out.append(JSONModelGenerator.makeCStyleHeader(fileName: fileName, language: "Java (\(fw.rawValue))"))
        }
        out.append("import java.io.Serializable;")
        out.append("import java.util.List;")
        switch fw {
        case .javaJackson, .javaRecordJackson:
            out.append("import com.fasterxml.jackson.annotation.JsonProperty;")
        case .javaFastJSON2:
            out.append("import com.alibaba.fastjson2.annotation.JSONField;")
        default:
            out.append("import com.google.gson.annotations.SerializedName;")
        }
        if fw == .javaLombokGson {
            out.append("import lombok.Data;")
        }
        out.append("")

        guard let rootEntity = schema.entities.first else {
            return [GeneratedModelFile(fileName: fileName, label: fileName, content: out.joined(separator: "\n"))]
        }

        if fw == .javaRecordJackson {
            emitJavaRecord(entity: rootEntity, nested: Array(schema.entities.dropFirst()), into: &out)
        } else {
            let useLombok = fw == .javaLombokGson
            if useLombok { out.append("@Data") }
            out.append("public class \(rootEntity.name)\(extendsClause) implements Serializable {")
            emitJavaFieldsAndMethods(for: rootEntity, indent: "    ", framework: fw, into: &out)
            if schema.entities.count > 1 {
                for child in schema.entities.dropFirst() {
                    out.append("")
                    if useLombok { out.append("    @Data") }
                    out.append("    public static class \(child.name) implements Serializable {")
                    emitJavaFieldsAndMethods(for: child, indent: "        ", framework: fw, into: &out)
                    out.append("    }")
                }
            }
            out.append("}")
        }

        return [GeneratedModelFile(fileName: fileName, label: fileName, content: out.joined(separator: "\n"))]
    }

    private func emitJavaRecord(entity: JSONModelGenerator.EntitySchema, nested: [JSONModelGenerator.EntitySchema], into out: inout [String]) {
        func renderRecord(_ target: JSONModelGenerator.EntitySchema, indent: String, hasBody: Bool) {
            if target.fields.isEmpty {
                out.append("\(indent)public record \(target.name)() implements Serializable \(hasBody ? "{" : "{}")")
            } else {
                out.append("\(indent)public record \(target.name)(")
                for (i, field) in target.fields.enumerated() {
                    let prop = Self.keywords.contains(field.propertyName) ? "\(field.propertyName)Value" : field.propertyName
                    let typeStr = javaTypeName(field.type, boxed: field.isNullable)
                    let comma = i < target.fields.count - 1 ? "," : ""
                    out.append("\(indent)    @JsonProperty(\"\(JSONModelGenerator.literal(field.rawKey, .java))\") \(typeStr) \(prop)\(comma)")
                }
                out.append("\(indent)) implements Serializable \(hasBody ? "{" : "{}")")
            }
        }
        renderRecord(entity, indent: "", hasBody: !nested.isEmpty)
        if !nested.isEmpty {
            for child in nested {
                out.append("")
                renderRecord(child, indent: "    ", hasBody: false)
            }
            out.append("}")
        }
    }

    private func emitJavaFieldsAndMethods(
        for entity: JSONModelGenerator.EntitySchema,
        indent: String,
        framework: ModelSerializationStyle,
        into out: inout [String]
    ) {
        let useLombok = framework == .javaLombokGson
        for field in entity.fields {
            let prop = Self.keywords.contains(field.propertyName) ? "\(field.propertyName)Value" : field.propertyName
            let typeStr = javaTypeName(field.type, boxed: field.isNullable)
            let escaped = JSONModelGenerator.literal(field.rawKey, .java)
            switch framework {
            case .javaJackson:
                out.append("\(indent)@JsonProperty(\"\(escaped)\")")
            case .javaFastJSON2:
                out.append("\(indent)@JSONField(name = \"\(escaped)\")")
            default:
                out.append("\(indent)@SerializedName(\"\(escaped)\")")
            }
            out.append("\(indent)private \(typeStr) \(prop);")
            out.append("")
        }
        if !useLombok {
            for field in entity.fields {
                let prop = Self.keywords.contains(field.propertyName) ? "\(field.propertyName)Value" : field.propertyName
                let typeStr = javaTypeName(field.type, boxed: field.isNullable)
                let cap = prop.prefix(1).uppercased() + prop.dropFirst()
                out.append("\(indent)public \(typeStr) get\(cap)() { return \(prop); }")
                out.append("\(indent)public void set\(cap)(\(typeStr) \(prop)) { this.\(prop) = \(prop); }")
            }
        }
    }

    private func javaTypeName(_ type: JSONModelGenerator.FieldType, boxed: Bool) -> String {
        switch type {
        case .string: return "String"
        case .int: return boxed ? "Long" : "long"
        case .double: return boxed ? "Double" : "double"
        case .bool: return boxed ? "Boolean" : "boolean"
        case .anyObject: return "Object"
        case .object(let name): return name
        case .array(let elem): return "List<\(javaTypeName(elem, boxed: true))>"
        }
    }
}

// MARK: - 9. Go 构建器（encoding/json）

private nonisolated struct GoModelEmitter: ModelCodeEmitter {
    let language: ModelTargetLanguage = .go

    func emit(schema: JSONModelGenerator.RootSchema, options: JSONModelGenerator.Options) -> [GeneratedModelFile] {
        let fileName = "\(JSONModelGenerator.toSnakeCase(schema.rootName)).go"
        var out: [String] = []
        if options.includeFileHeader {
            out.append(JSONModelGenerator.makeCStyleHeader(fileName: fileName, language: "Go (encoding/json)"))
        }
        out.append("package model")
        out.append("")

        if schema.isRootArray, let elem = schema.rootArrayElementType {
            out.append("type \(schema.rootName) []\(goTypeName(elem))")
            out.append("")
        }

        let parent = options.parentClassName.trimmingCharacters(in: .whitespacesAndNewlines)
        for (idx, entity) in schema.entities.enumerated() {
            out.append("type \(entity.name) struct {")
            if !parent.isEmpty {
                out.append("\t\(parent)")
            }
            for field in entity.fields {
                let goName = field.propertyName
                let baseType = goTypeName(field.type)
                let isPointer = options.goUsePointersForOptional && field.isNullable && !baseType.hasPrefix("[]") && baseType != "any"
                let finalType = isPointer ? "*\(baseType)" : baseType
                let tagSuffix = (options.goOmitEmpty && field.isNullable) ? ",omitempty" : ""
                out.append("\t\(goName) \(finalType) `json:\"\(JSONModelGenerator.literal(field.rawKey, .go))\(tagSuffix)\"`")
            }
            out.append("}")
            if idx < schema.entities.count - 1 { out.append("") }
        }

        return [GeneratedModelFile(fileName: fileName, label: fileName, content: out.joined(separator: "\n"))]
    }

    private func goTypeName(_ type: JSONModelGenerator.FieldType) -> String {
        switch type {
        case .string: return "string"
        case .int: return "int64"
        case .double: return "float64"
        case .bool: return "bool"
        case .anyObject: return "any"
        case .object(let name): return name
        case .array(let elem): return "[]\(goTypeName(elem))"
        }
    }
}

// MARK: - 10. Python 构建器（Pydantic v2 / Dataclass）

private nonisolated struct PythonModelEmitter: ModelCodeEmitter {
    let language: ModelTargetLanguage = .python

    static let keywords: Set<String> = [
        "False", "None", "True", "and", "as", "assert", "async", "await", "break", "class", "continue",
        "def", "del", "elif", "else", "except", "finally", "for", "from", "global", "if", "import",
        "in", "is", "lambda", "nonlocal", "not", "or", "pass", "raise", "return", "try", "while", "with", "yield"
    ]

    func splitImportLine(for dependencyName: String, options: JSONModelGenerator.Options) -> String? {
        "from .\(JSONModelGenerator.toSnakeCase(dependencyName)) import \(dependencyName)"
    }

    func emit(schema: JSONModelGenerator.RootSchema, options: JSONModelGenerator.Options) -> [GeneratedModelFile] {
        let fileName = "\(JSONModelGenerator.toSnakeCase(schema.rootName)).py"
        let usePydantic = options.framework == .pythonPydanticV2

        var out: [String] = []
        if options.includeFileHeader {
            out.append(JSONModelGenerator.makeHashHeader(fileName: fileName, language: "Python (\(options.framework.rawValue))"))
            out.append("")
        }
        out.append("from __future__ import annotations")
        out.append("from typing import Any, List, Optional")
        if usePydantic {
            out.append("from pydantic import BaseModel, Field")
        } else {
            out.append("from dataclasses import dataclass")
        }
        out.append("")

        let ordered = Array(schema.entities.reversed())
        let parent = options.parentClassName.trimmingCharacters(in: .whitespacesAndNewlines)

        for (idx, entity) in ordered.enumerated() {
            if usePydantic {
                let base = parent.isEmpty ? "BaseModel" : parent
                out.append("class \(entity.name)(\(base)):")
            } else {
                out.append("@dataclass")
                let base = parent.isEmpty ? "" : "(\(parent))"
                out.append("class \(entity.name)\(base):")
            }

            if entity.fields.isEmpty {
                out.append("    pass")
            } else {
                for field in entity.fields {
                    let prop = Self.keywords.contains(field.propertyName) ? "\(field.propertyName)_" : field.propertyName
                    let baseType = pythonTypeName(field.type)
                    let typeAnnot = field.isNullable ? "Optional[\(baseType)]" : baseType

                    if usePydantic {
                        if prop != field.rawKey {
                            let defaultArg = field.isNullable ? "default=None, " : ""
                            out.append("    \(prop): \(typeAnnot) = Field(\(defaultArg)alias=\"\(JSONModelGenerator.literal(field.rawKey, .python))\")")
                        } else if field.isNullable {
                            out.append("    \(prop): \(typeAnnot) = None")
                        } else {
                            out.append("    \(prop): \(typeAnnot)")
                        }
                    } else {
                        if field.isNullable {
                            out.append("    \(prop): \(typeAnnot) = None")
                        } else {
                            out.append("    \(prop): \(typeAnnot)")
                        }
                    }
                }
            }
            if idx < ordered.count - 1 {
                out.append("")
                out.append("")
            }
        }

        return [GeneratedModelFile(fileName: fileName, label: fileName, content: out.joined(separator: "\n"))]
    }

    private func pythonTypeName(_ type: JSONModelGenerator.FieldType) -> String {
        switch type {
        case .string: return "str"
        case .int: return "int"
        case .double: return "float"
        case .bool: return "bool"
        case .anyObject: return "Any"
        case .object(let name): return name
        case .array(let elem): return "List[\(pythonTypeName(elem))]"
        }
    }
}

// MARK: - 11. Rust 构建器（Serde）

private nonisolated struct RustModelEmitter: ModelCodeEmitter {
    let language: ModelTargetLanguage = .rust

    private static let keywords: Set<String> = [
        "as", "break", "const", "continue", "crate", "else", "enum", "extern", "false", "fn", "for",
        "if", "impl", "in", "let", "loop", "match", "mod", "move", "mut", "pub", "ref", "return",
        "self", "Self", "static", "struct", "super", "trait", "true", "type", "unsafe", "use", "where",
        "while", "async", "await", "dyn"
    ]

    func splitImportLine(for dependencyName: String, options: JSONModelGenerator.Options) -> String? {
        "use super::\(JSONModelGenerator.toSnakeCase(dependencyName))::\(dependencyName);"
    }

    func emit(schema: JSONModelGenerator.RootSchema, options: JSONModelGenerator.Options) -> [GeneratedModelFile] {
        let fileName = "\(JSONModelGenerator.toSnakeCase(schema.rootName)).rs"
        var out: [String] = []
        if options.includeFileHeader {
            out.append(JSONModelGenerator.makeCStyleHeader(fileName: fileName, language: "Rust (Serde)"))
        }
        out.append("use serde::{Deserialize, Serialize};")
        out.append("")

        for (idx, entity) in schema.entities.enumerated() {
            out.append("#[derive(Debug, Clone, Serialize, Deserialize)]")
            out.append("pub struct \(entity.name) {")
            for field in entity.fields {
                let snake = field.propertyName
                let prop = Self.keywords.contains(snake) ? "r#\(snake)" : snake
                if snake != field.rawKey {
                    out.append("    #[serde(rename = \"\(JSONModelGenerator.literal(field.rawKey, .rust))\")]")
                }
                let base = rustTypeName(field.type)
                let finalType = field.isNullable ? "Option<\(base)>" : base
                out.append("    pub \(prop): \(finalType),")
            }
            out.append("}")
            if idx < schema.entities.count - 1 { out.append("") }
        }

        return [GeneratedModelFile(fileName: fileName, label: fileName, content: out.joined(separator: "\n"))]
    }

    private func rustTypeName(_ type: JSONModelGenerator.FieldType) -> String {
        switch type {
        case .string: return "String"
        case .int: return "i64"
        case .double: return "f64"
        case .bool: return "bool"
        case .anyObject: return "serde_json::Value"
        case .object(let name): return name
        case .array(let elem): return "Vec<\(rustTypeName(elem))>"
        }
    }
}

// MARK: - 12. C# (.NET / Unity) 构建器（System.Text.Json / Newtonsoft.Json）

private nonisolated struct CSharpModelEmitter: ModelCodeEmitter {
    let language: ModelTargetLanguage = .csharp

    static let keywords: Set<String> = [
        "abstract", "as", "base", "bool", "break", "byte", "case", "catch", "char", "checked", "class",
        "const", "continue", "decimal", "default", "delegate", "do", "double", "else", "enum", "event",
        "explicit", "extern", "false", "finally", "fixed", "float", "for", "foreach", "goto", "if",
        "implicit", "in", "int", "interface", "internal", "is", "lock", "long", "namespace", "new", "null",
        "object", "operator", "out", "override", "params", "private", "protected", "public", "readonly",
        "ref", "return", "sbyte", "sealed", "short", "sizeof", "stackalloc", "static", "string", "struct",
        "switch", "this", "throw", "true", "try", "typeof", "uint", "ulong", "unchecked", "unsafe",
        "ushort", "using", "virtual", "void", "volatile", "while"
    ]

    func emit(schema: JSONModelGenerator.RootSchema, options: JSONModelGenerator.Options) -> [GeneratedModelFile] {
        let fileName = "\(schema.rootName).cs"
        let useNewtonsoft = options.framework == .csharpNewtonsoftJson
        let access = options.includePublicAccess ? "public" : "public"
        let parent = options.parentClassName.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseClause = parent.isEmpty ? "" : " : \(parent)"

        var out: [String] = []
        if options.includeFileHeader {
            out.append(JSONModelGenerator.makeCStyleHeader(fileName: fileName, language: "C# (\(options.framework.rawValue))"))
        }
        out.append("#nullable enable")
        out.append("using System.Collections.Generic;")
        out.append(useNewtonsoft ? "using Newtonsoft.Json;" : "using System.Text.Json.Serialization;")
        out.append("")
        out.append("namespace Models")
        out.append("{")

        for (idx, entity) in schema.entities.enumerated() {
            out.append("    \(access) partial class \(entity.name)\(baseClause)")
            out.append("    {")
            for field in entity.fields {
                let escaped = JSONModelGenerator.literal(field.rawKey, .csharp)
                let attr = useNewtonsoft
                    ? "[JsonProperty(\"\(escaped)\")]"
                    : "[JsonPropertyName(\"\(escaped)\")]"
                let typeStr = csharpTypeName(field.type, nullable: field.isNullable)
                let initializer = (!field.isNullable && isReferenceType(field.type)) ? " = default!;" : ""
                out.append("        \(attr)")
                out.append("        public \(typeStr) \(field.propertyName) { get; set; }\(initializer)")
                out.append("")
            }
            if out.last == "" { out.removeLast() }
            out.append("    }")
            if idx < schema.entities.count - 1 { out.append("") }
        }

        out.append("}")
        return [GeneratedModelFile(fileName: fileName, label: fileName, content: out.joined(separator: "\n"))]
    }

    private func isReferenceType(_ type: JSONModelGenerator.FieldType) -> Bool {
        switch type {
        case .string, .anyObject, .object, .array: return true
        case .int, .double, .bool: return false
        }
    }

    private func csharpTypeName(_ type: JSONModelGenerator.FieldType, nullable: Bool) -> String {
        let base: String
        switch type {
        case .string: base = "string"
        case .int: base = "long"
        case .double: base = "double"
        case .bool: base = "bool"
        case .anyObject: base = "object"
        case .object(let name): base = name
        case .array(let elem): base = "List<\(csharpTypeName(elem, nullable: false))>"
        }
        return nullable ? "\(base)?" : base
    }
}

// MARK: - 13. C++ 构建器（nlohmann/json · 零外部依赖现代 C++17）

private nonisolated struct CppModelEmitter: ModelCodeEmitter {
    let language: ModelTargetLanguage = .cpp

    static let keywords: Set<String> = [
        "alignas", "alignof", "and", "asm", "auto", "bool", "break", "case", "catch", "char", "class",
        "const", "constexpr", "continue", "default", "delete", "do", "double", "else", "enum", "explicit",
        "export", "extern", "false", "float", "for", "friend", "goto", "if", "inline", "int", "long",
        "mutable", "namespace", "new", "noexcept", "nullptr", "operator", "private", "protected", "public",
        "register", "return", "short", "signed", "sizeof", "static", "struct", "switch", "template", "this",
        "throw", "true", "try", "typedef", "typeid", "typename", "union", "unsigned", "using", "virtual",
        "void", "volatile", "while"
    ]

    func splitImportLine(for dependencyName: String, options: JSONModelGenerator.Options) -> String? {
        "#include \"\(dependencyName).hpp\""
    }

    func emit(schema: JSONModelGenerator.RootSchema, options: JSONModelGenerator.Options) -> [GeneratedModelFile] {
        let fileName = "\(schema.rootName).hpp"
        var out: [String] = []
        if options.includeFileHeader {
            out.append(JSONModelGenerator.makeCStyleHeader(fileName: fileName, language: "C++17 (nlohmann/json)"))
        }
        out.append("#pragma once")
        out.append("")
        out.append("#include <cstdint>")
        out.append("#include <optional>")
        out.append("#include <string>")
        out.append("#include <vector>")
        out.append("#include <nlohmann/json.hpp>")
        out.append("")
        out.append("namespace models {")
        out.append("")

        // C++ 要求被嵌套的 struct 先声明
        let ordered = Array(schema.entities.reversed())
        for (idx, entity) in ordered.enumerated() {
            out.append("struct \(entity.name) {")
            for field in entity.fields {
                let base = cppTypeName(field.type)
                let finalType = field.isNullable ? "std::optional<\(base)>" : base
                out.append("    \(finalType) \(field.propertyName){};")
            }
            out.append("};")
            out.append("")
            out.append("inline void to_json(nlohmann::json& j, const \(entity.name)& m) {")
            out.append("    j = nlohmann::json::object();")
            for field in entity.fields {
                let raw = JSONModelGenerator.literal(field.rawKey, .cpp)
                if field.isNullable {
                    out.append("    if (m.\(field.propertyName).has_value()) { j[\"\(raw)\"] = *m.\(field.propertyName); }")
                } else {
                    out.append("    j[\"\(raw)\"] = m.\(field.propertyName);")
                }
            }
            out.append("}")
            out.append("")
            out.append("inline void from_json(const nlohmann::json& j, \(entity.name)& m) {")
            for field in entity.fields {
                let raw = JSONModelGenerator.literal(field.rawKey, .cpp)
                let base = cppTypeName(field.type)
                out.append("    if (j.contains(\"\(raw)\") && !j.at(\"\(raw)\").is_null()) { m.\(field.propertyName) = j.at(\"\(raw)\").get<\(base)>(); }")
            }
            out.append("}")
            if idx < ordered.count - 1 { out.append("") }
        }

        out.append("")
        out.append("} // namespace models")
        return [GeneratedModelFile(fileName: fileName, label: fileName, content: out.joined(separator: "\n"))]
    }

    private func cppTypeName(_ type: JSONModelGenerator.FieldType) -> String {
        switch type {
        case .string: return "std::string"
        case .int: return "int64_t"
        case .double: return "double"
        case .bool: return "bool"
        case .anyObject: return "nlohmann::json"
        case .object(let name): return name
        case .array(let elem): return "std::vector<\(cppTypeName(elem))>"
        }
    }
}

// MARK: - 14. PHP 构建器（PHP 8.2 Readonly Class + fromArray / toArray）

private nonisolated struct PHPModelEmitter: ModelCodeEmitter {
    let language: ModelTargetLanguage = .php

    static let keywords: Set<String> = [
        "abstract", "and", "array", "as", "break", "callable", "case", "catch", "class", "clone", "const",
        "continue", "declare", "default", "die", "do", "echo", "else", "elseif", "empty", "enddeclare",
        "endfor", "endforeach", "endif", "endswitch", "endwhile", "eval", "exit", "extends", "final",
        "finally", "fn", "for", "foreach", "function", "global", "goto", "if", "implements", "include",
        "instanceof", "interface", "isset", "list", "match", "namespace", "new", "or", "print", "private",
        "protected", "public", "readonly", "require", "return", "static", "switch", "throw", "trait",
        "try", "unset", "use", "var", "while", "xor", "yield"
    ]

    func emit(schema: JSONModelGenerator.RootSchema, options: JSONModelGenerator.Options) -> [GeneratedModelFile] {
        let fileName = "\(schema.rootName).php"
        let parent = options.parentClassName.trimmingCharacters(in: .whitespacesAndNewlines)
        let ext = parent.isEmpty ? "" : " extends \(parent)"

        var out: [String] = []
        out.append("<?php")
        out.append("declare(strict_types=1);")
        out.append("")
        if options.includeFileHeader {
            out.append(JSONModelGenerator.makeCStyleHeader(fileName: fileName, language: "PHP 8.2 (Readonly Class)"))
            out.append("")
        }
        out.append("namespace App\\Models;")
        out.append("")

        for (idx, entity) in schema.entities.enumerated() {
            out.append("final readonly class \(entity.name)\(ext)")
            out.append("{")
            if entity.fields.isEmpty {
                out.append("    public function __construct() {}")
            } else {
                out.append("    public function __construct(")
                for (i, field) in entity.fields.enumerated() {
                    let typeStr = phpTypeName(field.type, nullable: field.isNullable)
                    let defaultPart = field.isNullable ? " = null" : ""
                    let comma = i < entity.fields.count - 1 ? "," : ""
                    out.append("        public \(typeStr) $\(field.propertyName)\(defaultPart)\(comma)")
                }
                out.append("    ) {}")
            }
            out.append("")
            out.append("    /** @param array<string, mixed> $data */")
            out.append("    public static function fromArray(array $data): self")
            out.append("    {")
            out.append("        return new self(")
            for (i, field) in entity.fields.enumerated() {
                let raw = JSONModelGenerator.literal(field.rawKey, .php)
                let expr = phpFromArrayExpr(type: field.type, rawKey: raw, nullable: field.isNullable)
                let comma = i < entity.fields.count - 1 ? "," : ""
                out.append("            \(field.propertyName): \(expr)\(comma)")
            }
            out.append("        );")
            out.append("    }")
            out.append("")
            out.append("    /** @return array<string, mixed> */")
            out.append("    public function toArray(): array")
            out.append("    {")
            out.append("        return [")
            for field in entity.fields {
                let raw = JSONModelGenerator.literal(field.rawKey, .php)
                let valExpr = phpToArrayExpr(type: field.type, prop: field.propertyName, nullable: field.isNullable)
                out.append("            '\(raw)' => \(valExpr),")
            }
            out.append("        ];")
            out.append("    }")
            out.append("}")
            if idx < schema.entities.count - 1 { out.append("") }
        }

        return [GeneratedModelFile(fileName: fileName, label: fileName, content: out.joined(separator: "\n"))]
    }

    private func phpTypeName(_ type: JSONModelGenerator.FieldType, nullable: Bool) -> String {
        let base: String
        switch type {
        case .string: base = "string"
        case .int: base = "int"
        case .double: base = "float"
        case .bool: base = "bool"
        case .anyObject: return "mixed"
        case .object(let name): base = name
        case .array: base = "array"
        }
        return nullable ? "?\(base)" : base
    }

    private func phpFromArrayExpr(type: JSONModelGenerator.FieldType, rawKey: String, nullable: Bool) -> String {
        let access = "$data['\(rawKey)']"
        switch type {
        case .string:
            return nullable ? "isset(\(access)) ? (string) \(access) : null" : "(string) (\(access) ?? '')"
        case .int:
            return nullable ? "isset(\(access)) ? (int) \(access) : null" : "(int) (\(access) ?? 0)"
        case .double:
            return nullable ? "isset(\(access)) ? (float) \(access) : null" : "(float) (\(access) ?? 0.0)"
        case .bool:
            return nullable ? "isset(\(access)) ? (bool) \(access) : null" : "(bool) (\(access) ?? false)"
        case .anyObject:
            return "\(access) ?? null"
        case .object(let name):
            return nullable
                ? "is_array(\(access) ?? null) ? \(name)::fromArray(\(access)) : null"
                : "\(name)::fromArray(is_array(\(access) ?? null) ? \(access) : [])"
        case .array(let elem):
            if case .object(let child) = elem {
                let mapped = "array_map(static fn (array $item): \(child) => \(child)::fromArray($item), \(access))"
                return nullable ? "is_array(\(access) ?? null) ? \(mapped) : null" : "is_array(\(access) ?? null) ? \(mapped) : []"
            }
            return nullable ? "is_array(\(access) ?? null) ? \(access) : null" : "is_array(\(access) ?? null) ? \(access) : []"
        }
    }

    private func phpToArrayExpr(type: JSONModelGenerator.FieldType, prop: String, nullable: Bool) -> String {
        switch type {
        case .object:
            return nullable ? "$this->\(prop)?->toArray()" : "$this->\(prop)->toArray()"
        case .array(let elem):
            if case .object = elem {
                return nullable
                    ? "$this->\(prop) !== null ? array_map(static fn ($item) => $item->toArray(), $this->\(prop)) : null"
                    : "array_map(static fn ($item) => $item->toArray(), $this->\(prop))"
            }
            return "$this->\(prop)"
        default:
            return "$this->\(prop)"
        }
    }
}

// MARK: - 15. Ruby 构建器（Ruby Class + from_hash / to_h）

private nonisolated struct RubyModelEmitter: ModelCodeEmitter {
    let language: ModelTargetLanguage = .ruby

    static let keywords: Set<String> = [
        "__ENCODING__", "__LINE__", "__FILE__", "BEGIN", "END", "alias", "and", "begin", "break", "case",
        "class", "def", "defined", "do", "else", "elsif", "end", "ensure", "false", "for", "if", "in",
        "module", "next", "nil", "not", "or", "redo", "rescue", "retry", "return", "self", "super", "then",
        "true", "undef", "unless", "until", "when", "while", "yield", "initialize", "object_id", "hash"
    ]

    func splitImportLine(for dependencyName: String, options: JSONModelGenerator.Options) -> String? {
        "require_relative '\(JSONModelGenerator.toSnakeCase(dependencyName))'"
    }

    func emit(schema: JSONModelGenerator.RootSchema, options: JSONModelGenerator.Options) -> [GeneratedModelFile] {
        let fileName = "\(JSONModelGenerator.toSnakeCase(schema.rootName)).rb"
        let parent = options.parentClassName.trimmingCharacters(in: .whitespacesAndNewlines)
        let superClause = parent.isEmpty ? "" : " < \(parent)"

        var out: [String] = []
        out.append("# frozen_string_literal: true")
        out.append("")
        if options.includeFileHeader {
            out.append(JSONModelGenerator.makeHashHeader(fileName: fileName, language: "Ruby (Class + from_hash)"))
            out.append("")
        }

        for (idx, entity) in schema.entities.enumerated() {
            out.append("class \(entity.name)\(superClause)")
            if !entity.fields.isEmpty {
                let attrs = entity.fields.map { ":\($0.propertyName)" }.joined(separator: ", ")
                out.append("  attr_reader \(attrs)")
                out.append("")
                let params = entity.fields.map { field in
                    field.isNullable ? "\(field.propertyName): nil" : "\(field.propertyName):"
                }.joined(separator: ", ")
                out.append("  def initialize(\(params))")
                for field in entity.fields {
                    out.append("    @\(field.propertyName) = \(field.propertyName)")
                }
                out.append("  end")
            }
            out.append("")
            out.append("  def self.from_hash(data)")
            out.append("    return nil unless data.is_a?(Hash)")
            if entity.fields.isEmpty {
                out.append("    new")
            } else {
                out.append("    new(")
                for (i, field) in entity.fields.enumerated() {
                    let raw = JSONModelGenerator.literal(field.rawKey, .ruby)
                    let expr: String
                    switch field.type {
                    case .object(let child):
                        expr = "\(child).from_hash(data['\(raw)'])"
                    case .array(let elem):
                        if case .object(let child) = elem {
                            expr = "Array(data['\(raw)']).map { |item| \(child).from_hash(item) }"
                        } else {
                            expr = "data['\(raw)']"
                        }
                    default:
                        expr = "data['\(raw)']"
                    }
                    let comma = i < entity.fields.count - 1 ? "," : ""
                    out.append("      \(field.propertyName): \(expr)\(comma)")
                }
                out.append("    )")
            }
            out.append("  end")
            out.append("")
            out.append("  def to_h")
            out.append("    {")
            for (i, field) in entity.fields.enumerated() {
                let raw = JSONModelGenerator.literal(field.rawKey, .ruby)
                let val: String
                switch field.type {
                case .object:
                    val = "@\(field.propertyName)&.to_h"
                case .array(let elem):
                    if case .object = elem {
                        val = "@\(field.propertyName)&.map(&:to_h)"
                    } else {
                        val = "@\(field.propertyName)"
                    }
                default:
                    val = "@\(field.propertyName)"
                }
                let comma = i < entity.fields.count - 1 ? "," : ""
                out.append("      '\(raw)' => \(val)\(comma)")
            }
            out.append("    }")
            out.append("  end")
            out.append("end")
            if idx < schema.entities.count - 1 { out.append("") }
        }

        return [GeneratedModelFile(fileName: fileName, label: fileName, content: out.joined(separator: "\n"))]
    }
}

// MARK: - 16. Protobuf v3 构建器（.proto 消息协议定义）

private nonisolated struct ProtobufModelEmitter: ModelCodeEmitter {
    let language: ModelTargetLanguage = .protobuf

    static let keywords: Set<String> = [
        "syntax", "edition", "import", "weak", "public", "package", "option", "inf", "repeated",
        "optional", "required", "message", "enum", "service", "rpc", "returns", "stream", "oneof",
        "map", "reserved", "extensions", "extend", "to", "max", "true", "false"
    ]

    func splitImportLine(for dependencyName: String, options: JSONModelGenerator.Options) -> String? {
        "import \"\(JSONModelGenerator.toSnakeCase(dependencyName)).proto\";"
    }

    func emit(schema: JSONModelGenerator.RootSchema, options: JSONModelGenerator.Options) -> [GeneratedModelFile] {
        let fileName = "\(JSONModelGenerator.toSnakeCase(schema.rootName)).proto"
        var out: [String] = []
        if options.includeFileHeader {
            out.append(JSONModelGenerator.makeCStyleHeader(fileName: fileName, language: "Protobuf (Proto3)"))
        }
        out.append("syntax = \"proto3\";")
        out.append("")
        out.append("package models;")
        out.append("")

        for (idx, entity) in schema.entities.enumerated() {
            out.append("message \(entity.name) {")
            for (fieldIdx, field) in entity.fields.enumerated() {
                let tag = fieldIdx + 1
                let (prefix, protoType) = protoFieldDecl(field.type, nullable: field.isNullable)
                let escapedRaw = JSONModelGenerator.literal(field.rawKey, .protobuf)
                let jsonOption = field.propertyName != field.rawKey ? " [json_name = \"\(escapedRaw)\"]" : ""
                out.append("  \(prefix)\(protoType) \(field.propertyName) = \(tag)\(jsonOption);")
            }
            out.append("}")
            if idx < schema.entities.count - 1 { out.append("") }
        }

        return [GeneratedModelFile(fileName: fileName, label: fileName, content: out.joined(separator: "\n"))]
    }

    private func protoFieldDecl(_ type: JSONModelGenerator.FieldType, nullable: Bool) -> (prefix: String, typeName: String) {
        switch type {
        case .array(let elem):
            return ("repeated ", protoScalarOrMessage(elem))
        default:
            return (nullable ? "optional " : "", protoScalarOrMessage(type))
        }
    }

    private func protoScalarOrMessage(_ type: JSONModelGenerator.FieldType) -> String {
        switch type {
        case .string: return "string"
        case .int: return "int64"
        case .double: return "double"
        case .bool: return "bool"
        case .anyObject: return "string"
        case .object(let name): return name
        case .array(let inner): return protoScalarOrMessage(inner)
        }
    }
}

// MARK: - 17. JSON Schema 构建器（Draft 2020-12 契约规范）

private nonisolated struct JSONSchemaModelEmitter: ModelCodeEmitter {
    let language: ModelTargetLanguage = .jsonSchema

    func emit(schema: JSONModelGenerator.RootSchema, options: JSONModelGenerator.Options) -> [GeneratedModelFile] {
        let fileName = "\(schema.rootName).schema.json"
        let isSplit = options.splitByType
        let rootEntity = schema.entities.first
        let extraDefs = schema.entities.dropFirst()

        var out: [String] = []
        out.append("{")
        out.append("  \"$schema\": \"https://json-schema.org/draft/2020-12/schema\",")
        out.append("  \"title\": \"\(JSONModelGenerator.literal(schema.rootName, .jsonSchema))\",")

        if schema.isRootArray, let elem = schema.rootArrayElementType {
            out.append("  \"type\": \"array\",")
            out.append("  \"items\": \(schemaTypeInline(elem, isSplit: isSplit))\(schema.entities.isEmpty ? "" : ",")")
            if !schema.entities.isEmpty {
                emitDefsSection(entities: schema.entities, isSplit: isSplit, into: &out)
            }
        } else if let root = rootEntity {
            emitObjectBody(entity: root, indent: "  ", isSplit: isSplit, hasFollowing: !extraDefs.isEmpty, into: &out)
            if !extraDefs.isEmpty {
                emitDefsSection(entities: Array(extraDefs), isSplit: isSplit, into: &out)
            }
        } else {
            out.append("  \"type\": \"object\"")
        }

        out.append("}")
        return [GeneratedModelFile(fileName: fileName, label: fileName, content: out.joined(separator: "\n"))]
    }

    private func emitDefsSection(entities: [JSONModelGenerator.EntitySchema], isSplit: Bool, into out: inout [String]) {
        out.append("  \"$defs\": {")
        for (idx, entity) in entities.enumerated() {
            let hasMore = idx < entities.count - 1
            out.append("    \"\(JSONModelGenerator.literal(entity.name, .jsonSchema))\": {")
            emitObjectBody(entity: entity, indent: "      ", isSplit: isSplit, hasFollowing: false, into: &out)
            out.append("    }\(hasMore ? "," : "")")
        }
        out.append("  }")
    }

    fileprivate func emitObjectBody(
        entity: JSONModelGenerator.EntitySchema,
        indent: String,
        isSplit: Bool,
        hasFollowing: Bool,
        into out: inout [String]
    ) {
        let requiredKeys = entity.fields.filter { !$0.isNullable }.map(\.rawKey)
        out.append("\(indent)\"type\": \"object\",")
        out.append("\(indent)\"properties\": {")
        for (idx, field) in entity.fields.enumerated() {
            let escapedKey = JSONModelGenerator.literal(field.rawKey, .jsonSchema)
            let schemaExpr = schemaFieldExpr(field.type, nullable: field.isNullable, isSplit: isSplit)
            let comma = idx < entity.fields.count - 1 ? "," : ""
            out.append("\(indent)  \"\(escapedKey)\": \(schemaExpr)\(comma)")
        }
        let hasRequired = !requiredKeys.isEmpty
        out.append("\(indent)}\(hasRequired || hasFollowing ? "," : "")")
        if hasRequired {
            let reqList = requiredKeys.map { "\"\(JSONModelGenerator.literal($0, .jsonSchema))\"" }.joined(separator: ", ")
            out.append("\(indent)\"required\": [\(reqList)]\(hasFollowing ? "," : "")")
        }
    }

    private func schemaFieldExpr(_ type: JSONModelGenerator.FieldType, nullable: Bool, isSplit: Bool) -> String {
        switch type {
        case .string:
            return nullable ? "{ \"type\": [\"string\", \"null\"] }" : "{ \"type\": \"string\" }"
        case .int:
            return nullable ? "{ \"type\": [\"integer\", \"null\"] }" : "{ \"type\": \"integer\" }"
        case .double:
            return nullable ? "{ \"type\": [\"number\", \"null\"] }" : "{ \"type\": \"number\" }"
        case .bool:
            return nullable ? "{ \"type\": [\"boolean\", \"null\"] }" : "{ \"type\": \"boolean\" }"
        case .anyObject:
            return "{}"
        case .object(let name):
            let ref = isSplit ? "./\(name).schema.json" : "#/$defs/\(name)"
            return nullable
                ? "{ \"anyOf\": [{ \"$ref\": \"\(ref)\" }, { \"type\": \"null\" }] }"
                : "{ \"$ref\": \"\(ref)\" }"
        case .array(let elem):
            let items = schemaTypeInline(elem, isSplit: isSplit)
            return nullable
                ? "{ \"type\": [\"array\", \"null\"], \"items\": \(items) }"
                : "{ \"type\": \"array\", \"items\": \(items) }"
        }
    }

    fileprivate func schemaTypeInline(_ type: JSONModelGenerator.FieldType, isSplit: Bool) -> String {
        schemaFieldExpr(type, nullable: false, isSplit: isSplit)
    }
}

/// Scala 3 数据类在伴生对象中保留字段与原始键的映射。
private nonisolated struct ScalaEmitter: ModelCodeEmitter {
    let language: ModelTargetLanguage = .scala

    func emit(schema: JSONModelGenerator.RootSchema, options: JSONModelGenerator.Options) -> [GeneratedModelFile] {
        let circe = options.framework == .scalaCirce
        func type(_ field: JSONModelGenerator.FieldType) -> String {
            switch field {
            case .int: return "BigInt"
            case .double: return "BigDecimal"
            case .bool: return "Boolean"
            case .string: return "String"
            case .anyObject: return circe ? "io.circe.Json" : "Matchable"
            case .object(let name): return name
            case .array(let item): return "List[\(type(item))]"
            }
        }
        var code = circe ? "import io.circe.derivation.{ConfiguredCodec, Configuration}\n\n" : ""
        for entity in schema.entities {
            let fields = entity.fields.map { field in
                let key = JSONModelGenerator.literal(field.rawKey, language)
                let alias = !circe && field.propertyName != field.rawKey ? "// JSON: \(key)\n  " : ""
                let value = type(field.type)
                let declared = field.isNullable ? "Option[\(value)]" : value
                return "  \(alias)`\(field.propertyName)`: \(declared)"
            }
            code += "final case class \(entity.name)(\n\(fields.joined(separator: ",\n"))\n)\n"
            if circe {
                let keys = entity.fields.filter { $0.rawKey != $0.propertyName }
                code += "object \(entity.name) {\n  private given Configuration = Configuration.default"
                if !keys.isEmpty {
                    code += ".withTransformMemberNames {\n"
                    for field in keys {
                        code += "    case \"\(field.propertyName)\" => \"\(JSONModelGenerator.literal(field.rawKey, language))\"\n"
                    }
                    code += "    case key => key\n  }"
                }
                code += "\n  given ConfiguredCodec[\(entity.name)] = ConfiguredCodec.derived\n}\n"
            }
        }
        if schema.isRootArray, let element = schema.rootArrayElementType {
            code += "type \(schema.rootName)List = List[\(type(element))]\n"
        }
        let file = schema.rootName + ".scala"
        return [GeneratedModelFile(fileName: file, label: file, content: code)]
    }
}

/// 仅生成类型片段，样本无法推断查询入口和服务器约束。
private nonisolated struct GraphEmitter: ModelCodeEmitter {
    let language: ModelTargetLanguage = .graphQL

    func emit(schema: JSONModelGenerator.RootSchema, options: JSONModelGenerator.Options) -> [GeneratedModelFile] {
        let input = options.framework == .graphInput
        func name(_ value: String) -> String {
            let safe = value.hasPrefix("_") || ["String", "Int", "Boolean", "Float", "ID"].contains(value) ? "Model" + value : value
            return safe + (input ? "Input" : "")
        }
        func type(_ field: JSONModelGenerator.FieldType) -> String {
            switch field {
            case .int: return "Int"
            case .double: return "Float"
            case .bool: return "Boolean"
            case .string: return "String"
            case .anyObject: return "JSON"
            case .object(let target): return name(target)
            case .array(let item): return "[\(type(item))]"
            }
        }
        var code = "# Schema draft\n"
        if schema.isRootArray, let element = schema.rootArrayElementType {
            code += "# Root: [\(type(element))]\n"
        }
        for entity in schema.entities {
            code += "\(input ? "input" : "type") \(name(entity.name))"
            if entity.fields.isEmpty { code += "\n"; continue }
            code += " {\n"
            for field in entity.fields {
                if field.propertyName != field.rawKey {
                    code += "  # JSON: \(JSONModelGenerator.literal(field.rawKey, language))\n"
                }
                code += "  \(field.propertyName): \(type(field.type))\(field.isNullable ? "" : "!")\n"
            }
            code += "}\n"
        }
        if code.contains(": JSON") || code.contains("[JSON") {
            code = (options.splitByType ? "# Requires scalar JSON\n" : "scalar JSON\n") + code
        }
        let file = name(schema.rootName) + ".graphql"
        return [GeneratedModelFile(fileName: file, label: file, content: code)]
    }
}

/// OpenAPI 3.1 组件复用 JSON Schema 类型表达式，只重写引用位置。
private nonisolated struct OpenAPIEmitter: ModelCodeEmitter {
    let language: ModelTargetLanguage = .openAPI

    func emit(schema: JSONModelGenerator.RootSchema, options: JSONModelGenerator.Options) -> [GeneratedModelFile] {
        let writer = JSONSchemaModelEmitter()
        var components: [String] = []
        for entity in schema.entities {
            var lines: [String] = []
            writer.emitObjectBody(entity: entity, indent: "      ", isSplit: false, hasFollowing: false, into: &lines)
            var body = lines.joined(separator: "\n")
            body = body.replacingOccurrences(of: "\"$ref\": \"#/$defs/", with: "\"$ref\": \"#/components/schemas/")
            if options.splitByType {
                for target in Set(entity.fields.compactMap({ dependency($0.type) })) {
                    let ref = "#/components/schemas/" + target
                    body = body.replacingOccurrences(of: "\"$ref\": \"\(ref)\"", with: "\"$ref\": \"./\(target).openapi.json\(ref)\"")
                }
            }
            components.append("    \"\(entity.name)\": {\n\(body)\n    }")
        }
        if schema.isRootArray, let element = schema.rootArrayElementType {
            let items = writer.schemaTypeInline(element, isSplit: false).replacingOccurrences(of: "#/$defs/", with: "#/components/schemas/")
            components.append("    \"\(schema.rootName)List\": { \"type\": \"array\", \"items\": \(items) }")
        }
        let code = "{\n  \"components\": { \"schemas\": {\n\(components.joined(separator: ",\n"))\n  } }\n}"
        let file = schema.rootName + ".openapi.json"
        return [GeneratedModelFile(fileName: file, label: file, content: code)]
    }

    private func dependency(_ field: JSONModelGenerator.FieldType) -> String? {
        switch field {
        case .object(let name): return name
        case .array(let item): return dependency(item)
        default: return nil
        }
    }
}
