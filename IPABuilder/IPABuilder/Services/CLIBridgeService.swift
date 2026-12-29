import Foundation

nonisolated enum CLIBridgeAction: Sendable, Equatable {
    case build(projectQuery: String?, presetName: String?)
    case inspect(ipaPath: String)
    case resign(ipaPath: String)
    case openDeviceHub
    case setTheme(AppThemeMode)
    case openTab(WorkspaceTab)
}

/// v1.2.0 本地命令行工具 (`ipabuilder`) 与 `ipabuilder://` URL Scheme 解析与安装桥接
nonisolated enum CLIBridgeService {
    static let urlScheme = "ipabuilder"

    static func parseURL(_ url: URL) -> CLIBridgeAction? {
        guard url.scheme?.lowercased() == urlScheme else { return nil }
        let host = (url.host ?? "").lowercased()
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        guard let comps, comps.fragment == nil, comps.user == nil, comps.password == nil,
              comps.port == nil, comps.path.isEmpty || comps.path == "/" else { return nil }
        var queryMap = [String: String]()
        let fields: [String: Set<String>] = ["build": ["project", "preset"], "inspect": ["path"], "resign": ["path"], "theme": ["mode"], "tab": ["name"]]
        for item in comps.queryItems ?? [] {
            let key = item.name.lowercased()
            if key.isEmpty && item.value == nil { continue }
            guard fields[host]?.contains(key) == true, queryMap[key] == nil,
                  let value = item.value, !value.isEmpty, value.utf8.count <= 4096,
                  value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            queryMap[key] = value
        }

        switch host {
        case "build":
            return .build(projectQuery: queryMap["project"], presetName: queryMap["preset"])
        case "inspect":
            guard let path = queryMap["path"], !path.isEmpty else { return nil }
            return .inspect(ipaPath: path)
        case "resign":
            guard let path = queryMap["path"], !path.isEmpty else { return nil }
            return .resign(ipaPath: path)
        case "device-hub", "devices":
            return .openDeviceHub
        case "theme":
            if let modeStr = queryMap["mode"], let mode = AppThemeMode(rawValue: modeStr.lowercased()) {
                return .setTheme(mode)
            }
            return nil
        case "tab":
            if let name = queryMap["name"], let tab = WorkspaceTab(rawValue: name) {
                return .openTab(tab)
            }
            return nil
        default:
            return nil
        }
    }

    static func wrapperScriptContent() -> String {
        """
        #!/bin/zsh
        set -euo pipefail

        cmd="${1:-help}"
        shift || true

        urlencode() {
          python3 -c 'import urllib.parse, sys; print(urllib.parse.quote(sys.argv[1], safe=""))' "$1"
        }

        case "$cmd" in
          build)
            project=""
            preset=""
            while [[ $# -gt 0 ]]; do
              case "$1" in
                --project|-p) [[ $# -ge 2 && -z "$project" && -n "$2" && "$2" != -* ]] || exit 2; project="$2"; shift 2 ;;
                --preset|-l) [[ $# -ge 2 && -z "$preset" && -n "$2" && "$2" != -* ]] || exit 2; preset="$2"; shift 2 ;;
                *) echo "未知参数"; exit 2 ;;
              esac
            done
            url="ipabuilder://build?"
            [[ -n "$project" ]] && url="${url}project=$(urlencode "$project")&"
            [[ -n "$preset" ]] && url="${url}preset=$(urlencode "$preset")&"
            open "$url"
            ;;
          inspect)
            target="${1:-}"
            [[ -n "$target" && -f "$target" ]] || { echo "Usage: ipabuilder inspect <existing/path/to/app.ipa>"; exit 1; }
            dir="$(cd -- "$(dirname -- "$target")" && pwd)" || exit 1
            abs="${dir}/$(basename -- "$target")"
            open "ipabuilder://inspect?path=$(urlencode "$abs")"
            ;;
          resign)
            target="${1:-}"
            [[ -n "$target" && -f "$target" ]] || { echo "Usage: ipabuilder resign <existing/path/to/app.ipa>"; exit 1; }
            dir="$(cd -- "$(dirname -- "$target")" && pwd)" || exit 1
            abs="${dir}/$(basename -- "$target")"
            open "ipabuilder://resign?path=$(urlencode "$abs")"
            ;;
          devices)
            open "ipabuilder://device-hub"
            ;;
          theme)
            mode="${1:-system}"
            case "$mode" in
              system|light|dark) ;;
              *) echo "Usage: ipabuilder theme <system|light|dark>"; exit 2 ;;
            esac
            open "ipabuilder://theme?mode=$(urlencode "$mode")"
            ;;
          *)
            echo "IPA Builder CLI Bridge · 构建仅创建桌面待审请求，分发与通知需要分别确认"
            echo "  ipabuilder build [--project <name>] [--preset <lane>]"
            echo "  ipabuilder inspect <file.ipa>"
            echo "  ipabuilder resign <file.ipa>"
            echo "  ipabuilder devices"
            echo "  ipabuilder theme <system|light|dark>"
            ;;
        esac
        """
    }

    static func installCLIWrapper(at directory: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = directory.appendingPathComponent("ipabuilder")
        let content = wrapperScriptContent()
        try content.write(to: target, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
        return target
    }
}
