import SwiftUI

/// 编辑草稿与已持久化模板分离，避免修改已展开的队列行。
struct BuildTemplateSheet: View {
    @Bindable var store: AppStore
    @State private var draft: BuildTemplate
    @Environment(\.dismiss) private var dismiss

    init(store: AppStore, initialDraft: BuildTemplate? = nil) {
        self.store = store
        self._draft = State(initialValue: initialDraft ?? BuildTemplate(name: "新模板"))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Menu("打开模板") {
                    Button("新建") { draft = BuildTemplate(name: "新模板") }
                    ForEach(store.deliveryState.templates) { template in
                        Button(template.name) { draft = template }
                    }
                }
                TextField("模板名称", text: $draft.name)
                    .textFieldStyle(.roundedBorder)
                Button("复制") {
                    draft.id = UUID()
                    draft.name += " 副本"
                    draft.revision = 0
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .disabled(draft.rows.isEmpty)
                Button("删除", role: .destructive) {
                    guard let saved = store.deliveryState.templates.first(where: { $0.id == draft.id }) else { return }
                    let unsavedRenameNote = saved.name == draft.name ? "" : "\n当前未保存草稿名称：\(draft.name)（仅删除已保存模板）"
                    let confirmBody = "已保存名称：\(saved.name)\n修订：#\(saved.revision) · 共 \(saved.rows.count) 个步骤\(unsavedRenameNote)"
                    guard AppStore.review("删除模板", confirmBody) else { return }
                    if store.deleteSavedTemplate(id: saved.id, expectedRevision: saved.revision) {
                        draft = BuildTemplate(name: "新模板")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .disabled(!store.deliveryState.templates.contains(where: { $0.id == draft.id }))
            }
            Text("按序绑定工程和方案。可逐行或按序入队，启动时再次核对。").foregroundStyle(.secondary)
            List {
                ForEach(draft.rows) { row in
                    let project = store.projects.first { $0.id == row.projectID }
                    let rowTitle = project?.displayTitle ?? "工程已移除"
                    let preview = store.templatePreview(row)
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rowTitle)
                                .font(.headline)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .help(rowTitle)
                            Text(preview.summary)
                                .font(.caption)
                                .foregroundStyle(preview.ready ? Color.secondary : Color.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(rowTitle)，\(preview.ready ? "就绪" : "待处理")，\(preview.summary)")
                        Spacer()
                        choices(replacing: row.id, rowLabel: rowTitle)
                        Button("入队") { store.enqueueTemplateRow(row) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize()
                            .disabled(!preview.ready)
                            .accessibilityLabel("将「\(rowTitle)」加入构建队列")
                        Button("移除") { draft.rows.removeAll { $0.id == row.id } }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize()
                            .accessibilityLabel("从模板移除「\(rowTitle)」")
                    }
                    .accessibilityElement(children: .contain)
                }.onMove { draft.rows.move(fromOffsets: $0, toOffset: $1) }
            }
            .listStyle(.bordered)
            .accessibilityLabel("模板步骤列表")
            .overlay {
                if draft.rows.isEmpty {
                    ContentUnavailableView("尚未添加构建步骤", systemImage: "list.number",
                        description: Text(store.projects.contains(where: { !$0.presets.isEmpty }) ?
                            "从下方添加方案，拖动行可调整执行顺序。" : "请先在打包工作台为工程保存方案。"))
                }
            }
            HStack {
                choices(replacing: nil, rowLabel: nil).disabled(!store.projects.contains(where: { !$0.presets.isEmpty }))
                Spacer()
                Button("按序入队") { store.enqueueTemplate(draft) }
                    .buttonStyle(.bordered)
                    .fixedSize()
                    .disabled(draft.rows.isEmpty)
                Button("保存模板") {
                    if case .success(let saved) = store.saveTemplateAndPersist(draft) {
                        draft = saved
                    }
                }
                .buttonStyle(.borderedProminent)
                .fixedSize()
                .disabled(draft.rows.isEmpty || draft.name.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("关闭") { dismiss() }
                    .buttonStyle(.bordered)
                    .fixedSize()
                    .keyboardShortcut(.cancelAction)
            }
        }.padding().frame(minWidth: 660, idealWidth: 740, minHeight: 460, idealHeight: 520)
        .environment(\.colorScheme, store.resolvedColorScheme)
        .preferredColorScheme(store.resolvedColorScheme)
    }

    private func choices(replacing id: UUID?, rowLabel: String?) -> some View {
        Menu(id == nil ? "添加方案" : "重绑") {
            ForEach(store.projects) { project in
                Menu(project.displayTitle) {
                    ForEach(project.presets) { preset in
                        Button(preset.name) {
                            do {
                                var row = try BuildTemplate.Row(projectID: project.id, preset: preset)
                                if draft.rows.contains(where: { $0.id != id && $0.projectID == project.id && $0.presetID == preset.id }),
                                   !AppStore.review("添加重复行", project.displayTitle + " · " + preset.name) { return }
                                if let id, let index = draft.rows.firstIndex(where: { $0.id == id }) {
                                    row.id = id
                                    draft.rows[index] = row
                                } else {
                                    draft.rows.append(row)
                                }
                            } catch { store.showToast(error.localizedDescription, isError: true) }
                        }
                    }
                }
            }
        }
        .fixedSize()
        .accessibilityLabel(id == nil ? "向模板添加工程方案" : "重绑「\(rowLabel ?? "当前步骤")」方案")
    }
}
