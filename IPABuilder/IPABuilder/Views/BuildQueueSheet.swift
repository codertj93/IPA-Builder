import SwiftUI

/// 多任务批量打包队列管理弹窗：
/// 支持一次连续排队构建多个打包类型（如 Development + Ad-Hoc）或多个工程，后台自动串行执行与通知。
struct BuildQueueSheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var templates = false
    @State private var selectedProjectID: UUID?
    @State private var selectedPackType: PackagingType = .development

    private var targetProject: IOSProjectRecord? {
        if let id = selectedProjectID, let found = store.projects.first(where: { $0.id == id }) {
            return found
        }
        return store.selectedProject ?? store.projects.first
    }

    private var hasCompletedItems: Bool {
        store.buildQueue.contains { $0.status == .succeeded || $0.status == .failed || $0.status == .cancelled }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // 顶部标题栏
            HStack(spacing: 12) {
                OriginalVectorBadge(
                    gradientColors: [store.accentPalette.color, store.accentPalette.secondaryGradientColor],
                    size: 40
                ) {
                    Image(systemName: "square.stack.3d.down.right.fill")
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("多任务批量打包队列")
                        .font(AppFont.pageTitle)
                    Text("逐项确认本地构建，分发和通知在历史中单独审批")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("有序模板") { templates = true }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .sheet(isPresented: $templates) { BuildTemplateSheet(store: store) }
                Button("关闭") { dismiss() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .keyboardShortcut(.cancelAction)
            }

            Divider()

            // 快速入队操作区
            if !store.projects.isEmpty {
                SurfaceCard(padding: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("快速添加排队任务")
                            .font(AppFont.bodySemibold)

                        HStack(spacing: 10) {
                            Picker("工程", selection: Binding(
                                get: { targetProject?.id ?? UUID() },
                                set: { newID in selectedProjectID = newID }
                            )) {
                                ForEach(store.sortedProjects) { proj in
                                    Text(proj.displayTitle).tag(proj.id)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(maxWidth: 250, alignment: .leading)
                            .help(targetProject?.displayTitle ?? "选择工程")

                            let avails = targetProject.map { store.packagingAvailabilities(for: $0) } ?? []
                            let selectedCanPackage = avails.first(where: { $0.type == selectedPackType })?.canPackage ?? true

                            Picker("打包类型", selection: $selectedPackType) {
                                ForEach(PackagingType.allCases) { t in
                                    let ok = avails.first(where: { $0.type == t })?.canPackage ?? true
                                    Text(ok ? t.title : "\(t.title)（不可用）").tag(t)
                                }
                            }
                            .labelsHidden()
                            .fixedSize()

                            Spacer(minLength: 0)

                            Button {
                                if let proj = targetProject {
                                    store.enqueueBuild(projectID: proj.id, packagingType: selectedPackType, autoStart: false)
                                }
                            } label: {
                                Label("加入队列", systemImage: "plus.circle.fill")
                                    .font(AppFont.bodyMedium)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.regular)
                            .disabled(!selectedCanPackage)
                            .fixedSize()
                        }

                        if let proj = targetProject, !proj.presets.isEmpty {
                            HStack(spacing: 8) {
                                Text("快捷方案入队：")
                                    .font(AppFont.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize()
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 6) {
                                        ForEach(proj.presets) { preset in
                                            Button {
                                                store.enqueuePreset(preset, for: proj.id, autoStart: false)
                                            } label: {
                                                Label(preset.name, systemImage: "plus")
                                                    .font(AppFont.caption)
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // 队列列表区
            if store.buildQueue.isEmpty {
                VStack(spacing: 10) {
                    Spacer(minLength: 20)
                    Image(systemName: "tray")
                        .font(.system(size: 32))
                        .foregroundStyle(.tertiary)
                    Text("当前打包队列为空")
                        .font(AppFont.sectionTitle)
                    Text("添加工程与打包类型，再点“开始执行队列”。已有任务运行时，新任务会接在后面。")
                        .font(AppFont.secondary)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                    Spacer(minLength: 20)
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(Array(store.buildQueue.enumerated()), id: \.element.id) { index, item in
                            queueRow(index: index + 1, item: item)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Divider()

            // 底部控制栏
            HStack(spacing: 10) {
                Text("共 \(store.buildQueue.count) 项 · 待执行 \(store.pendingQueueCount) 项")
                    .font(AppFont.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                if hasCompletedItems {
                    Button("清除已完成") {
                        store.clearCompletedQueueItems()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if store.pendingQueueCount > 0 {
                    Button("清空排队", role: .destructive) {
                        let frozen = store.buildQueue.filter { $0.status == .queued }
                        guard !frozen.isEmpty else { return }
                        let listText = frozen.enumerated().map { idx, item in
                            "\(idx + 1). \(item.projectName) · \(item.packagingType.title) · \(item.scheme) / \(item.configuration)"
                        }.joined(separator: "\n")
                        guard AppStore.review(
                            "清空 \(frozen.count) 个待执行任务",
                            "仅清理以下已确认快照内且仍处于待执行状态的任务（不影响运行中或后续新增任务）：\n\n" + listText
                        ) else { return }
                        store.clearPendingQueue(onlyIDs: Set(frozen.map(\.id)))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if !store.isBuilding {
                        Button {
                            store.dequeueAndStartNextBuildIfNeeded()
                            if let running = store.buildQueue.first(where: { $0.status == .running }) {
                                store.navigate(to: .build, projectID: running.projectID)
                                dismiss()
                            }
                        } label: {
                            Label("开始执行队列 (\(store.pendingQueueCount) 项)", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(22)
        .frame(minWidth: 660, idealWidth: 700, maxWidth: 740, minHeight: 500, idealHeight: 500, maxHeight: 520)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, store.resolvedColorScheme)
        .preferredColorScheme(store.resolvedColorScheme)
        .onAppear {
            selectedProjectID = store.selectedProjectID ?? store.projects.first?.id
            if let proj = targetProject {
                selectedPackType = proj.selectedPackagingType
            }
        }
        .onChange(of: selectedProjectID) { _, _ in
            if let proj = targetProject {
                selectedPackType = proj.selectedPackagingType
            }
        }
    }

    private func queueRow(index: Int, item: BuildQueueItem) -> some View {
        let tint: Color = {
            switch item.status {
            case .queued: return .secondary
            case .running: return store.accentPalette.color
            case .succeeded: return .green
            case .failed: return .red
            case .cancelled: return .orange
            }
        }()

        return HStack(spacing: 12) {
            Text("#\(index)")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(item.projectName)
                        .help(item.projectName)
                        .font(AppFont.bodySemibold)
                        .lineLimit(1)
                    StatusPill(text: item.packagingType.shortTitle, tint: store.accentPalette.color)
                    if let preset = item.presetName, !preset.isEmpty {
                        StatusPill(text: preset, icon: "bookmark.fill", tint: .purple).help(preset)
                    }
                }
                Text("\(item.scheme) / \(item.configuration)")
                    .font(AppFont.captionRegular)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if !item.note.isEmpty {
                    Text(item.note)
                        .font(AppFont.captionRegular)
                        .foregroundStyle(.orange)
                        .lineLimit(3)
                        .help(item.note)
                }
            }

            Spacer(minLength: 6)

            if item.status == .running {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("\(Int(store.buildProgress * 100))%")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(store.accentPalette.color)
                }
                .fixedSize()
            } else if item.status == .queued && store.isCapturingQueueInput(for: item.id) {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text("采集输入中")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                }
                .fixedSize()
            } else {
                StatusPill(text: item.status.title, tint: tint)
            }

            if item.status == .failed || item.status == .cancelled {
                Button("重新入队") {
                    if item.presetID != nil, let preset = item.queuedPreset {
                        _ = store.enqueuePreset(preset, for: item.projectID, autoStart: false)
                    } else {
                        _ = store.enqueueBuild(
                            projectID: item.projectID,
                            packagingType: item.packagingType,
                            scheme: item.scheme,
                            configuration: item.configuration,
                            autoStart: false
                        )
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .help("创建新尝试并重新进入待审队列，不会自动启动")
            }
            if item.status != .running {
                Button {
                    store.removeQueueItem(id: item.id)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("从队列移除")
                .help("从队列移除")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("队列第 \(index) 项，\(item.projectName)，\(item.packagingType.shortTitle)，状态 \(item.status.title)")
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .fill(item.status == .running ? store.accentPalette.color.opacity(0.08) : Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.innerCard, style: .continuous)
                .strokeBorder(item.status == .running ? store.accentPalette.color.opacity(0.34) : Color.primary.opacity(0.08), lineWidth: AppStroke.hairline)
        )
    }
}
