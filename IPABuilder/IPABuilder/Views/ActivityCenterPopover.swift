import SwiftUI

/// 全局活动中心弹层（最多保留最近 200 条会话级构建、分发、真机、签名与抓包动态，支持一键重试）
struct ActivityCenterPopover: View {
    @Bindable var store: AppStore
    @State private var selectedCategory: ActivityEventCategory? = nil

    private var activity: ActivityCenterStore { store.activityCenter }

    private var filteredEvents: [ActivityEvent] {
        guard let cat = selectedCategory else { return activity.events }
        return activity.events.filter { $0.category == cat }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("活动中心")
                    .font(AppFont.sectionTitle)
                if activity.unreadCount > 0 {
                    StatusPill(text: "\(activity.unreadCount) 条未读", tint: .blue)
                }
                Spacer()
                if !activity.events.isEmpty {
                    Button("全部已读") {
                        activity.markAllRead()
                    }
                    .buttonStyle(.link)
                    .font(AppFont.caption)

                    Button("清空") {
                        activity.clearCompleted()
                    }
                    .buttonStyle(.link)
                    .font(AppFont.caption)
                }
            }

            // 分类筛选胶囊（自动换行完整展示，避免横向裁切）
            AppFlowLayout(spacing: 6) {
                categoryChip(title: "全部", category: nil)
                ForEach(ActivityEventCategory.allCases, id: \.self) { cat in
                    categoryChip(title: cat.title, category: cat)
                }
            }

            AppDivider()

            if filteredEvents.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "bell.slash")
                        .font(.system(size: 24))
                        .foregroundStyle(.tertiary)
                    Text("暂无相关活动动态")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                    Text("构建、分发、真机授权、网络抓包与体检动态将按时间汇总于此，便于回溯与重试。")
                        .font(AppFont.micro)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                    Spacer()
                }
                .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                ScrollView {
                    LazyVStack(spacing: 7) {
                        ForEach(filteredEvents) { event in
                            eventRow(event)
                        }
                    }
                }
                .frame(maxHeight: 340)
            }
        }
        .padding(14)
        .frame(width: 400)
        .onAppear {
            activity.isPresented = true
            activity.markAllRead()
        }
        .onDisappear {
            activity.isPresented = false
        }
    }

    private func categoryChip(title: String, category: ActivityEventCategory?) -> some View {
        let selected = selectedCategory == category
        return Button {
            selectedCategory = category
        } label: {
            Text(title)
                .font(AppFont.micro)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    selected ? store.accentPalette.color.opacity(0.16) : Color.primary.opacity(0.045),
                    in: RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous)
                )
                .foregroundStyle(selected ? store.accentPalette.color : .secondary)
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    private func eventRow(_ event: ActivityEvent) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: event.status.iconName)
                .font(.system(size: 13))
                .foregroundStyle(event.status.tint)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(event.title)
                        .font(AppFont.bodyMedium)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Text(AppDateFormat.formatTimeSeconds(event.timestamp))
                        .font(AppFont.code(10.5))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
                if !event.detail.isEmpty {
                    Text(event.detail)
                        .font(AppFont.micro)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 6) {
                    Text(event.category.title)
                        .font(AppFont.micro)
                        .foregroundStyle(.tertiary)
                    if activity.canRetry(event) {
                        Button("立即重试") {
                            activity.triggerRetry(for: event)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(9)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
    }
}
