import Foundation

/// 首次构建的交付结果独立于后续补传，避免补传覆盖当时的失败原因。
nonisolated struct BuildDeliveryReport: Hashable, Codable, Sendable {
    /// 已发出的请求可能在远端完成，取消时不能将其视作确定失败。
    enum State: String, Codable, Sendable {
        case notRequested, skipped, succeeded, failed, cancelled, unknown

        static func result(_ outcomes: [Bool]) -> Self {
            guard !outcomes.isEmpty else { return .notRequested }
            return outcomes.contains(false) ? .failed : .succeeded
        }

        var title: String {
            switch self {
            case .notRequested: "未请求"
            case .skipped: "已跳过"
            case .succeeded: "成功"
            case .failed: "失败"
            case .cancelled: "已取消"
            case .unknown: "待核实"
            }
        }
    }

    var archive = State.skipped
    var package = State.skipped
    var script = State.notRequested
    var symbols = State.notRequested
    var distribution = State.notRequested
    var notifications = State.notRequested

    mutating func finish(status: BuildStatus, stage: BuildStage?) {
        guard status == .failed || status == .cancelled else { return }
        let result: State = status == .cancelled ? .cancelled : .failed
        if archive == .skipped && (stage == .archive || stage == .exportIPA) {
            archive = result
        } else if archive == .succeeded && package == .skipped {
            package = result
        }
    }

    var summary: String {
        let stages = [("归档", archive), ("IPA", package), ("后置脚本", script),
                      ("符号表上传", symbols), ("分发", distribution), ("通知", notifications)]
        return "首次构建 · " + stages.filter { $0.1 != .notRequested }
            .map { $0.0 + $0.1.title }.joined(separator: " · ")
    }
}

extension DistributionOutcome {
    /// TestFlight 上传成功即可通知提交结果，控制台地址不能作为安装入口。
    nonisolated var supportsNotification: Bool {
        succeeded && (platform == .testFlight || installationLink != nil)
    }

    /// 安装通知仅允许使用成功渠道返回的有效网页地址。
    nonisolated var installationLink: String? {
        guard succeeded, platform != .testFlight, let downloadURL, let url = URLComponents(string: downloadURL),
              let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              url.user == nil, url.password == nil, url.host?.isEmpty == false else { return nil }
        return downloadURL
    }
}
