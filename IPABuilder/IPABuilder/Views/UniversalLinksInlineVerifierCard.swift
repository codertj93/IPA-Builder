import SwiftUI

/// 通用链接（Universal Links）服务端在线核验卡片
/// 用于在工程概览与 IPA 体检仪中一键校验 `https://<domain>/.well-known/apple-app-site-association`：
/// 自动检查 HTTP 200、严禁重定向、JSON 结构合法性与 `TeamID.BundleID` 匹配度。
struct UniversalLinksInlineVerifierCard: View {
    let associatedDomains: [String]
    let expectedAppID: String

    @State private var isChecking = false
    @State private var results: [UniversalLinksCheckItem] = []

    private var applinksDomains: [String] {
        UniversalLinksVerifierService.extractApplinksDomains(from: associatedDomains)
    }

    var body: some View {
        if !applinksDomains.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                AppDivider()

                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("通用链接在线核验（Universal Links · \(applinksDomains.count) 个域名）")
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
                        Text("校验服务端配置文件是否直接返回 200 且包含「\(expectedAppID.isEmpty ? "当前应用" : expectedAppID)」")
                            .font(AppFont.micro)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 6)
                    Button {
                        Task { await runVerification() }
                    } label: {
                        if isChecking {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text("核验中...")
                            }
                        } else {
                            Label(results.isEmpty ? "在线核验" : "重新核验", systemImage: "network.badge.shield.half.filled")
                                .font(AppFont.caption)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isChecking)
                    .fixedSize()
                }

                if results.isEmpty {
                    AppFlowLayout(spacing: 6) {
                        ForEach(applinksDomains, id: \.self) { domain in
                            StatusPill(text: domain, icon: "link", tint: .teal)
                        }
                    }
                } else {
                    VStack(spacing: 6) {
                        ForEach(results) { item in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: item.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                    .foregroundStyle(item.succeeded ? .green : .red)
                                    .padding(.top, 1.5)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(item.domain)
                                            .font(AppFont.code(11.5, weight: .semibold))
                                        if let status = item.httpStatus {
                                            StatusPill(text: "HTTP \(status)", tint: item.succeeded ? .green : .orange)
                                        }
                                        if item.redirected {
                                            StatusPill(text: "存在重定向", tint: .red)
                                        }
                                    }
                                    Text(item.summary)
                                        .font(AppFont.micro)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(8)
                            .background(
                                (item.succeeded ? Color.green : Color.red).opacity(0.07),
                                in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                            )
                        }
                    }
                }
            }
        }
    }

    private func runVerification() async {
        isChecking = true
        results = await UniversalLinksVerifierService.verifyAll(
            domains: applinksDomains,
            expectedAppID: expectedAppID
        )
        isChecking = false
    }
}
