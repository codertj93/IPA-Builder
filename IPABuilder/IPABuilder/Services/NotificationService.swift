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
    }

    static func diagnose(errorText: String) -> Diagnosis? {
        let lower = errorText.lowercased()

        if lower.contains("no accounts") || lower.contains("add a new account in accounts settings") {
            return Diagnosis(
                title: "未在 Xcode 登录 Apple 开发者账号",
                suggestion: "可在「编译与签名配置」中直接切换为「手动签名」，选择本机证书并导入 .mobileprovision 即可绕过 Apple 账号登录打包。"
            )
        }
        if lower.contains("doesn't include signing certificate") || lower.contains("no signing certificate") || lower.contains("errsecinternalcomponent") {
            return Diagnosis(
                title: "代码签名证书缺失或钥匙串未授权访问",
                suggestion: "请检查钥匙串中是否已安装对应的 .p12 开发/发布证书，并确认证书「访问控制」允许 codesign 始终访问。"
            )
        }
        if lower.contains("provisioning profile") && (lower.contains("doesn't match") || lower.contains("expired") || lower.contains("no profiles for")) {
            return Diagnosis(
                title: "描述文件缺失、已过期或与 Bundle ID 不匹配",
                suggestion: "请点击「导入 .mobileprovision」导入与当前 Bundle ID 和打包类型一致的最新描述文件。"
            )
        }
        if lower.contains("sandbox:") && lower.contains("deny") {
            return Diagnosis(
                title: "Xcode 脚本沙盒拦截（ENABLE_USER_SCRIPT_SANDBOXING）",
                suggestion: "这是 Xcode 15+ 常见于 CocoaPods 项目的报错。请在 Xcode 工程 Build Settings 中将 User Script Sandboxing (ENABLE_USER_SCRIPT_SANDBOXING) 设为 NO。"
            )
        }
        if lower.contains("unable to load contents of file list") || lower.contains(".xcconfig") && lower.contains("not found") {
            return Diagnosis(
                title: "CocoaPods 配置文件或产物清单缺失",
                suggestion: "可能由于切换分支导致 Pods 未同步，建议点击「一键 pod install」并开启「编译前 Clean」重新打包。"
            )
        }
        if lower.contains("generated.xcconfig") || lower.contains("flutter_root") {
            return Diagnosis(
                title: "Flutter 混编配置文件缺失",
                suggestion: "请先在工程根目录执行 flutter pub get，确保 ios/Flutter/Generated.xcconfig 已生成。"
            )
        }
        if lower.contains("command phasescriptexecution failed") {
            return Diagnosis(
                title: "自定义 Build Phase 脚本执行失败",
                suggestion: "请向上滚动构建日志查看触发脚本的具体报错行（常见于 Node/React Native 打包路径或 Pod 资源拷贝脚本）。"
            )
        }
        return nil
    }
}
