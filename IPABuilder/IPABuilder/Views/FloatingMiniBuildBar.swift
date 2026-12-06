import SwiftUI
import AppKit

/// 类 QQ 音乐 / 网易云音乐底部播放条风格的「全局悬浮迷你构建控制条」：
/// 无论用户切换到 IPA 体检仪、产物历史、分发配置还是设置页，
/// 只要有打包任务正在执行或队列中有待执行任务，底部始终丝滑悬浮展示实时进度、阶段、剩余时间与快捷控制。
struct FloatingMiniBuildBar: View {
    @Bindable var store: AppStore
    var onOpenQueue: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var activeProject: IOSProjectRecord? {
        if let activeID = store.activeBuildProjectID {
            return store.projects.first(where: { $0.id == activeID })
        }
        if let firstQueued = store.buildQueue.first(where: { $0.status == .queued }) {
            return store.projects.first(where: { $0.id == firstQueued.projectID })
        }
        return nil
    }

    private var pendingQueueCount: Int {
        store.buildQueue.filter { $0.status == .queued }.count
    }

    private var etaText: String? {
        guard store.isBuilding,
              let proj = activeProject,
              let started = store.buildStartedAt,
              let estimated = store.estimatedBuildDuration(for: proj) else {
            return nil
        }
        let elapsed = Date().timeIntervalSince(started)
        let remaining = max(0, estimated - elapsed)
        if remaining < 5 {
            return "即将完成"
        }
        let mins = Int(remaining) / 60
        let secs = Int(remaining) % 60
        return mins > 0 ? "约剩 \(mins)m \(secs)s" : "约剩 \(secs)s"
    }

    var body: some View {
        HStack(spacing: 13) {
            // 1. 工程图标 + 动态构建脉冲环
            ZStack {
                if store.isBuilding {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [store.accentPalette.color, store.accentPalette.secondaryGradientColor],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1.8
                        )
                        .frame(width: 40, height: 40)
                }
                ProjectAppIconView(
                    iconPath: activeProject?.lastScan?.appIconPath,
                    fallbackTitle: activeProject?.displayTitle ?? "IPA",
                    size: 34
                )
            }

            // 2. 任务名称、阶段与流光进度条
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Text(activeProject?.displayTitle ?? "正在打包")
                        .font(AppFont.bodySemibold)
                        .lineLimit(1)

                    if let proj = activeProject {
                        StatusPill(
                            text: proj.selectedPackagingType.shortTitle,
                            tint: store.accentPalette.color
                        )
                    }

                    if !store.currentStageSubtitle.isEmpty && store.isBuilding {
                        Text(store.currentStageSubtitle)
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } else if pendingQueueCount > 0 {
                        Text("队列等待中：还有 \(pendingQueueCount) 项任务")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 6)

                    if let eta = etaText {
                        Text(eta)
                            .font(AppFont.code(11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }

                    if store.isBuilding {
                        Text("\(Int(store.buildProgress * 100))%")
                            .font(AppFont.code(12, weight: .bold))
                            .foregroundStyle(store.accentPalette.color)
                            .fixedSize()
                    }
                }

                ShimmerProgressBar(
                    progress: store.isBuilding ? store.buildProgress : 0,
                    accent: store.accentPalette.color,
                    secondaryAccent: store.accentPalette.secondaryGradientColor,
                    isAnimating: store.isBuilding
                )
                .frame(height: 5.5)
            }

            // 3. 快捷控制按钮
            HStack(spacing: 7) {
                if pendingQueueCount > 0 || !store.buildQueue.isEmpty {
                    Button {
                        onOpenQueue()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "list.bullet.rectangle.portrait")
                                .font(.system(size: 11.5, weight: .semibold))
                            Text("队列 \(pendingQueueCount)")
                                .font(AppFont.caption)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                }

                Button {
                    if let activeID = store.activeBuildProjectID {
                        store.navigate(to: .build, projectID: activeID)
                    } else {
                        store.navigate(to: .build)
                    }
                } label: {
                    Label("查看日志", systemImage: "terminal")
                        .font(AppFont.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                }
                .buttonStyle(TactilePrimaryButtonStyle(accent: store.accentPalette.color, cornerRadius: 7))
                .fixedSize()

                if store.isBuilding {
                    Button {
                        store.cancelActiveBuild()
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.red)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("中止当前打包任务")
                }
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 10)
        .frame(maxWidth: 780)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: AppRadius.floatingBar, style: .continuous)
                    .fill(.ultraThinMaterial)
                if colorScheme == .dark {
                    RoundedRectangle(cornerRadius: AppRadius.floatingBar, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(0.16))
                } else {
                    RoundedRectangle(cornerRadius: AppRadius.floatingBar, style: .continuous)
                        .fill(Color.white.opacity(0.62))
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.floatingBar, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [store.accentPalette.color.opacity(0.50), Color.white.opacity(0.28), Color.primary.opacity(0.10)]
                            : [store.accentPalette.color.opacity(0.55), Color(red: 0.08, green: 0.15, blue: 0.30).opacity(0.16), store.accentPalette.secondaryGradientColor.opacity(0.32)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: AppStroke.hairline
                )
        )
    }
}
