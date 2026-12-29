import Foundation

/// 只沿主应用的复制阶段追踪嵌入产品，避免把其他 Scheme 的扩展加入签名配置。
nonisolated enum EmbeddedTargetResolver {
    /// 仅解析工程图中的引用，忽略文件内容与脚本。
    private struct Graph: Decodable {
        let objects: [String: Node]
    }

    /// 不同类型的工程对象共享引用字段，缺失字段不代表空字符串。
    private struct Node: Decodable {
        let isa: String
        let name, productReference, productType, buildConfigurationList, fileRef: String?
        let buildPhases, files, buildConfigurations: [String]?
        let buildSettings: Settings?
    }

    /// 仅使用当前配置的确定值，不猜测尚未展开的变量。
    private struct Settings: Decodable {
        let PRODUCT_BUNDLE_IDENTIFIER, DEVELOPMENT_TEAM, CODE_SIGN_STYLE, CODE_SIGN_ENTITLEMENTS: String?
    }

    /// 从实际主应用工程读取同配置下的隐式与递归嵌套扩展（兼容 project.pbxproj 与 project.xcproj）。
    /// - Parameters:
    ///   - path: Xcode 返回的工程路径。
    ///   - application: 主应用目标名称。
    ///   - configuration: 本次构建配置。
    /// - Returns: 已确认嵌入关系的扩展，标识为空时须交给 Xcode 解析。
    static func targets(path: String, application: String, configuration: String) -> [AppExtensionTargetInfo] {
        let baseURL = URL(fileURLWithPath: path)
        let pbxURL = baseURL.appendingPathComponent("project.pbxproj")
        let xcprojURL = baseURL.appendingPathComponent("project.xcproj")
        let graph: Graph
        if let decoded = decodeGraph(at: pbxURL, isJSON: false) {
            graph = decoded
        } else if let decoded = decodeGraph(at: xcprojURL, isJSON: true) {
            graph = decoded
        } else {
            return []
        }
        let nodes = graph.objects
        let targets = nodes.values.filter { $0.isa == "PBXNativeTarget" }
        guard let main = targets.first(where: { $0.name == application }) else { return [] }
        var targetByProduct: [String: Node] = [:]
        for target in targets {
            if let product = target.productReference { targetByProduct[product] = target }
        }
        // BFS 递归追踪嵌套嵌入产品（如 App -> Watch App -> Watch Extension）
        var queue: [Node] = [main]
        var visitedTargets = Set<String>([main.name ?? application])
        var embeddedProducts = Set<String>()
        var cursor = 0
        while cursor < queue.count && cursor < 128 {
            let current = queue[cursor]
            cursor += 1
            for phaseID in current.buildPhases ?? [] {
                guard let phase = nodes[phaseID], phase.isa == "PBXCopyFilesBuildPhase" else { continue }
                for file in phase.files ?? [] {
                    guard let product = nodes[file]?.fileRef else { continue }
                    if embeddedProducts.insert(product).inserted,
                       let nested = targetByProduct[product],
                       let nestedName = nested.name,
                       visitedTargets.insert(nestedName).inserted {
                        queue.append(nested)
                    }
                }
            }
        }
        return targets.compactMap { target -> AppExtensionTargetInfo? in
            guard let product = target.productReference, embeddedProducts.contains(product),
                  let type = target.productType, type.contains("app-extension") || type.contains("watchkit") || type.contains("on-demand-install-capable"),
                  let name = target.name, let list = target.buildConfigurationList,
                  let config = nodes[list]?.buildConfigurations?.compactMap({ nodes[$0] }).first(where: { $0.name == configuration }),
                  !name.isEmpty, !name.hasPrefix("-") else { return nil }
            let settings = config.buildSettings
            let raw = settings?.PRODUCT_BUNDLE_IDENTIFIER ?? ""
            let identifier = raw.contains("$") ? "" : raw
            let rawEnt = settings?.CODE_SIGN_ENTITLEMENTS ?? ""
            let entPath = rawEnt.contains("$") ? "" : rawEnt
            let parsedEnt = ProjectScanner.parseEntitlementsIfPresent(
                baseDir: baseURL.deletingLastPathComponent().path,
                relativePath: entPath
            )
            return AppExtensionTargetInfo(name: name, bundleIdentifier: identifier, productType: type,
                                          developmentTeam: settings?.DEVELOPMENT_TEAM ?? "",
                                          codeSignStyle: settings?.CODE_SIGN_STYLE ?? "",
                                          entitlementsPath: entPath,
                                          entitlements: parsedEnt)
        }.sorted { $0.name < $1.name }
    }

    private static func decodeGraph(at url: URL, isJSON: Bool) -> Graph? {
        guard let attributes = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              attributes.isRegularFile == true, let size = attributes.fileSize, size <= 32 * 1024 * 1024,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        if isJSON {
            return try? JSONDecoder().decode(Graph.self, from: data)
        }
        return try? PropertyListDecoder().decode(Graph.self, from: data)
    }
}
