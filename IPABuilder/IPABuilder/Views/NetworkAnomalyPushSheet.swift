import SwiftUI

/// 抓包异常一键直推办公群预览与确认弹窗（严格白名单脱敏，展示最终外发全文由用户确认后投递）。
struct NetworkAnomalyPushSheet: View {
    @Bindable var store: AppStore
    let entry: NetworkCaptureEntry
    let onClose: () -> Void

    @State private var selectedBotID: UUID? = nil
    @State private var isSending: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    private var report: NetworkAnomalyReport {
        NetworkAnomalyReport.from(entry: entry)
    }

    private var renderedMessage: (title: String, markdownBody: String) {
        report.renderOutgoingMessage()
    }

    private var availableBots: [BotConfig] {
        store.botConfigs.filter { !$0.webhookURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                QuietGlyphBadge(icon: "paperplane.circle.fill", tint: .orange, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text("推送脱敏异常摘要至办公群")
                        .font(AppFont.sectionTitle)
                    Text("独立复用群机器人加签投递通道，不依赖发版云端分发渠道；发送前请核对最终外发全文")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                StatusPill(text: "严格白名单脱敏", icon: "lock.shield.fill", tint: .green)
            }

            if availableBots.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "bubble.left.and.exclamationmark.bubble.right")
                        .font(.system(size: 26))
                        .foregroundStyle(.tertiary)
                    Text("尚未配置可用的办公群机器人")
                        .font(AppFont.bodySemibold)
                    Text("请先前往「分发与通知」页面添加飞书、钉钉、企业微信或 Slack 群机器人 Webhook，即可在此一键推送脱敏后的接口异常摘要。")
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
                .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
            } else {
                HStack(spacing: 10) {
                    Text("目标群机器人")
                        .font(AppFont.bodyMedium)
                    Picker("目标群机器人", selection: $selectedBotID) {
                        Text("请选择目标群机器人").tag(UUID?.none)
                        ForEach(availableBots) { bot in
                            Text("\(bot.name)（\(bot.platform.title)）").tag(Optional(bot.id))
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    Spacer()
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("最终外发全文预览（只读 · 绝不含正文、Cookie、鉴权头、Query、本机路径及原始错误堆栈）")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)

                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(renderedMessage.title)
                                .font(AppFont.bodySemibold)
                            Text(renderedMessage.markdownBody)
                                .font(AppFont.code(11.5))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(12)
                    }
                    .frame(height: 200)
                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                            .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                    )
                }
            }

            AppDivider()
            HStack {
                Button("取消") { onClose() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if !availableBots.isEmpty {
                    Button {
                        sendNow()
                    } label: {
                        if isSending {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("确认发送至办公群", systemImage: "paperplane.fill")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                    .disabled(isSending || selectedBotID == nil)
                }
            }
        }
        .padding(18)
        .frame(width: 580)
        .onAppear {
            if selectedBotID == nil {
                selectedBotID = availableBots.first?.id
            }
        }
    }

    private func sendNow() {
        guard let botID = selectedBotID,
              let bot = availableBots.first(where: { $0.id == botID }) else { return }
        let msg = renderedMessage
        isSending = true
        Task {
            let outcome = await BotNotifierService.sendSanitizedAlert(
                bot: bot,
                title: msg.title,
                markdownBody: msg.markdownBody
            )
            await MainActor.run {
                isSending = false
                store.showToast(outcome.message, isError: !outcome.succeeded)
                if outcome.succeeded {
                    onClose()
                }
            }
        }
    }
}
