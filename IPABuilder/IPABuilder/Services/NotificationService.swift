import Foundation
import AppKit
import UserNotifications

/// 原生 macOS 系统通知与 Dock 提醒服务（打包完成/失败时即时触达，支持切回 Xcode 后台等待）
enum NotificationService {
    /// 仅在标准 .app Bundle 环境下访问 UNUserNotificationCenter，防止非 Bundle/无签名运行环境下触发 NSInternalInconsistencyException 闪退
    private static var canUseUserNotifications: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    static func requestAuthorizationIfNeeded() {
        guard canUseUserNotifications else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    static func notifyBuildFinished(record: BuildRecord) {
        if let app = NSApp {
            if record.status == .succeeded {
                app.requestUserAttention(.informationalRequest)
            } else if record.status == .failed {
                app.requestUserAttention(.criticalRequest)
            }
        }

        guard canUseUserNotifications else { return }

        let content = UNMutableNotificationContent()
        switch record.status {
        case .succeeded:
            content.title = "🎉 \(record.projectName) 打包成功"
            var body = "\(record.ipaFileName) (\(record.formattedFileSize)) · 耗时 \(record.formattedDuration)"
            if let url = record.primaryDownloadURL {
                body += "\n分发链接：\(url)"
            }
            content.body = body
            content.sound = .default
        case .failed:
            content.title = "❌ \(record.projectName) 打包失败"
            content.body = record.errorSummary ?? "请切回 IPA Builder 查看构建日志与智能错误诊断"
            content.sound = .default
        default:
            return
        }

        let req = UNNotificationRequest(identifier: record.id.uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }
}

/// 智能构建错误诊断引擎：将晦涩的 xcodebuild 原始报错转译为可读的中文根因与修复建议
nonisolated enum BuildErrorAdvisor {
    struct Diagnosis: Sendable {
        let title: String
        let suggestion: String
        var quickAction: ReadinessQuickAction? = nil
        var suggestCleanRetry: Bool = false
    }

    static func diagnose(errorText: String) -> Diagnosis? {
        let lower = errorText.lowercased()

        if lower.contains("requires xcode") && lower.contains("commandlinetools") {
            return Diagnosis(
                title: "xcode-select 指向了 CommandLineTools 而非完整版 Xcode",
                suggestion: "请在终端执行：sudo xcode-select -s /Applications/Xcode.app/Contents/Developer，然后重新扫描并打包。"
            )
        }
        if lower.contains("agreeing to the xcode") || (lower.contains("xcode") && lower.contains("license")) {
            return Diagnosis(
                title: "尚未同意 Xcode 许可协议",
                suggestion: "请在终端执行：sudo xcodebuild -license accept，或先打开一次 Xcode 点击同意协议后再试。",
                quickAction: .openInXcode
            )
        }
        if lower.contains("requires a development team") {
            return Diagnosis(
                title: "工程未配置签名开发团队 (Development Team)",
                suggestion: "请点击「打开 Xcode」在 Signing & Capabilities 中选择 Team，或在左侧切换为「手动签名」并指定本地证书与描述文件。",
                quickAction: .openInXcode
            )
        }
        if lower.contains("no accounts") || lower.contains("add a new account in accounts settings") {
            return Diagnosis(
                title: "未在 Xcode 登录 Apple 开发者账号",
                suggestion: "可在「编译与签名配置」中直接切换为「手动签名」，选择本机证书并导入 .mobileprovision 即可绕过 Apple 账号登录打包。",
                quickAction: .switchToManualSigning
            )
        }
        if lower.contains("user interaction is not allowed") {
            return Diagnosis(
                title: "macOS 登录钥匙串已锁定，无法访问签名私钥",
                suggestion: "请打开「钥匙串访问」解锁登录钥匙串（或执行 security unlock-keychain），并确保证书允许 codesign 访问。"
            )
        }
        if lower.contains("doesn't include signing certificate") || lower.contains("no signing certificate") || lower.contains("errsecinternalcomponent") {
            return Diagnosis(
                title: "代码签名证书缺失或钥匙串未授权访问",
                suggestion: "请检查钥匙串中是否已安装对应的 .p12 开发/发布证书，并确认证书「访问控制」允许 codesign 始终访问。",
                quickAction: .switchToManualSigning
            )
        }
        if lower.contains("embedded binary") || (lower.contains("provisioning profile") && lower.contains(".appex")) {
            return Diagnosis(
                title: "App Extension 扩展 Target 签名或描述文件不匹配",
                suggestion: "请在「手动签名 -> 扩展 Target 描述文件」中为每个 Widget / 推送扩展选择对应的 .mobileprovision，或切换为 Automatic 自动签名。",
                quickAction: .importProvisioningProfile
            )
        }
        if lower.contains("provisioning profile") && (lower.contains("doesn't match") || lower.contains("expired") || lower.contains("no profiles for") || lower.contains("requires a provisioning profile")) {
            return Diagnosis(
                title: "描述文件缺失、已过期或与 Bundle ID 不匹配",
                suggestion: "请点击「导入 .mobileprovision」导入与当前 Bundle ID 和打包类型一致的最新描述文件，或切换自动签名。",
                quickAction: .importProvisioningProfile
            )
        }
        if lower.contains("unable to find a destination matching") || (lower.contains("ios") && lower.contains("is not installed")) {
            return Diagnosis(
                title: "未安装 iOS 平台编译 SDK 或当前 Scheme 非 iOS 目标",
                suggestion: "请确认在 Xcode -> Settings -> Components 已下载 iOS Platform SDK，并检查当前选中的 Scheme 是否为 iOS App。",
                quickAction: .openInXcode
            )
        }
        if lower.contains("could not resolve package dependencies") || lower.contains("package resolution failed") {
            return Diagnosis(
                title: "Swift Package Manager (SPM) 依赖拉取失败",
                suggestion: "请检查 GitHub/私有仓库网络与 SSH 权限，或先在 Xcode 中打开工程完成 File -> Packages -> Resolve Package Versions。",
                quickAction: .openInXcode
            )
        }
        if lower.contains("database is locked") || lower.contains("invalid reuse after initialization failure") {
            return Diagnosis(
                title: "Xcode 缓存目录 (DerivedData) 被占用冲突",
                suggestion: "建议先暂停 Xcode 中正在进行的编译任务，或直接点击「Clean 并重试」重新构建。",
                suggestCleanRetry: true
            )
        }
        if lower.contains("sandbox:") && lower.contains("deny") {
            return Diagnosis(
                title: "Xcode 脚本沙盒拦截（ENABLE_USER_SCRIPT_SANDBOXING）",
                suggestion: "这是 Xcode 15+ 常见于 CocoaPods 项目的报错。请在 Xcode 工程 Build Settings 中将 User Script Sandboxing (ENABLE_USER_SCRIPT_SANDBOXING) 设为 NO。",
                quickAction: .openInXcode
            )
        }
        if lower.contains("unable to load contents of file list") || lower.contains(".xcconfig") && lower.contains("not found") {
            return Diagnosis(
                title: "CocoaPods 配置文件或产物清单缺失",
                suggestion: "可能由于切换分支导致 Pods 未同步，建议点击「一键 pod install」并开启「编译前 Clean」重新打包。",
                quickAction: .podInstall,
                suggestCleanRetry: true
            )
        }
        if lower.contains("generated.xcconfig") || lower.contains("flutter_root") || lower.contains("flutter: command not found") {
            return Diagnosis(
                title: "Flutter 混编环境或配置文件缺失",
                suggestion: "请确认本机已安装 Flutter SDK 并在工程根目录执行 flutter pub get，确保 ios/Flutter/Generated.xcconfig 已生成。",
                quickAction: .flutterPubGet
            )
        }
        if lower.contains("node: command not found") {
            return Diagnosis(
                title: "编译脚本未找到 Node.js 可执行文件",
                suggestion: "请确认已安装 Node.js（支持 Homebrew / nvm / volta / fnm），或在工程的 ios/.xcode.env.local 中显式指定 NODE_BINARY 路径。"
            )
        }
        if lower.contains("command phasescriptexecution failed") {
            return Diagnosis(
                title: "自定义 Build Phase 脚本执行失败",
                suggestion: "请向上滚动构建日志查看触发脚本的具体报错行（常见于 Node/React Native 打包路径或 Pod 资源拷贝脚本）。",
                suggestCleanRetry: true
            )
        }
        return nil
    }
}
