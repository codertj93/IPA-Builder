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
        let queryMap: [String: String] = Dictionary(
            uniqueKeysWithValues: (comps?.queryItems ?? []).compactMap { item in
                guard let val = item.value else { return nil }
                return (item.name.lowercased(), val)
            }
        )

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
                --project|-p) project="${2:-}"; shift 2 ;;
                --preset|-l) preset="${2:-}"; shift 2 ;;
                *) shift ;;
              esac
            done
            url="ipabuilder://build?"
            [[ -n "$project" ]] && url="${url}project=$(urlencode "$project")&"
            [[ -n "$preset" ]] && url="${url}preset=$(urlencode "$preset")&"
            open "$url"
            ;;
          inspect)
            target="${1:-}"
            [[ -z "$target" ]] && { echo "Usage: ipabuilder inspect <path/to/app.ipa>"; exit 1; }
            abs="$(cd "$(dirname "$target")" && pwd)/$(basename "$target")"
            open "ipabuilder://inspect?path=$(urlencode "$abs")"
            ;;
          resign)
            target="${1:-}"
            [[ -z "$target" ]] && { echo "Usage: ipabuilder resign <path/to/app.ipa>"; exit 1; }
            abs="$(cd "$(dirname "$target")" && pwd)/$(basename "$target")"
            open "ipabuilder://resign?path=$(urlencode "$abs")"
            ;;
          devices)
            open "ipabuilder://device-hub"
            ;;
          theme)
            mode="${1:-system}"
            open "ipabuilder://theme?mode=${mode}"
            ;;
          *)
            echo "IPA Builder CLI Bridge"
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
