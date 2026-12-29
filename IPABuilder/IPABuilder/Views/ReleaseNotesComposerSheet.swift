import SwiftUI

/// Git 智能分众发版日志工作台弹窗
/// 1 次解析 Git 提交记录，自动过滤 Merge / WIP / chore 等噪音，一键切换三套受众文案并填入打包更新说明或复制。
struct ReleaseNotesComposerSheet: View {
    @Bindable var store: AppStore
    let project: IOSProjectRecord
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedAudience: ReleaseNotesAudience = .teamQA
    @State private var bundle: GeneratedReleaseNotesBundle? = nil
    @State private var editableText: String = ""
    @State private var editedByAudience: [ReleaseNotesAudience: String] = [:]
    @State private var isLoading: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                QuietGlyphBadge(icon: "sparkles", tint: store.accentPalette.color, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("智能分众发版日志")
                        .font(AppFont.sectionTitle)
                    if let bundle {
                        Text("\(bundle.rangeLabel) · 提取 \(bundle.commitCount) 条有效提交，已自动过滤 \(bundle.filteredNoiseCount) 条合并/杂项噪音")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("正在离线分析 Git 提交历史并归类...")
                            .font(AppFont.captionRegular)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
                .keyboardShortcut(.escape, modifiers: [])
            }

            AppDivider(style: .subtleFade)

            // 受众三键切换
            HStack(spacing: 8) {
                ForEach(ReleaseNotesAudience.allCases) { audience in
                    let active = selectedAudience == audience
                    Button {
                        editedByAudience[selectedAudience] = editableText
                        selectedAudience = audience
                        if let cached = editedByAudience[audience] {
                            editableText = cached
                        } else if let bundle {
                            editableText = bundle.text(for: audience)
                        }
                    } label: {
                        Text(audience.title)
                            .font(active ? AppFont.bodySemibold : AppFont.bodyMedium)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                active
                                    ? store.accentPalette.color.opacity(colorScheme == .light ? 0.14 : 0.22)
                                    : Color.primary.opacity(0.04),
                                in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                                    .strokeBorder(
                                        active
                                            ? AppBorder.controlSelected(store.accentPalette.color, for: colorScheme)
                                            : AppBorder.controlIdle(for: colorScheme),
                                        lineWidth: active ? AppStroke.selected : AppStroke.hairline
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }

            // 预览与微调编辑框
            Group {
                if isLoading {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("正在读取 Git 提交并生成三版受众文案...")
                            .font(AppFont.secondary)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 220)
                } else {
                    ZStack(alignment: .topLeading) {
                        if editableText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(selectedAudience == .appStoreReview
                                 ? "当前提交区间无面向用户的可感知变更，请核对后直接手写对外更新说明…"
                                 : "暂未提取到自上次打包以来的有效新提交，可直接在此编辑发版说明，或点击左下角「重新提取」...")
                                .font(AppFont.secondary)
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 15)
                                .padding(.vertical, 14)
                                .allowsHitTesting(false)
                        }
                        TextEditor(text: $editableText)
                            .onChange(of: editableText) { _, newValue in
                                editedByAudience[selectedAudience] = newValue
                            }
                            .font(AppFont.body)
                            .lineSpacing(3)
                            .padding(10)
                            .scrollContentBackground(.hidden)
                    }
                    .frame(minHeight: 220, maxHeight: 300)
                    .background(
                        colorScheme == .light ? Color.white.opacity(0.82) : Color.black.opacity(0.24),
                        in: RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous)
                            .strokeBorder(AppBorder.innerWell(for: colorScheme), lineWidth: AppStroke.hairline)
                    )
                }
            }

            HStack(spacing: 10) {
                Button {
                    Task { await reloadNotes() }
                } label: {
                    Label("重新提取", systemImage: "arrow.clockwise")
                        .font(AppFont.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isLoading)

                Spacer()

                Button {
                    ClipboardHelper.copy(editableText)
                    store.showToast("已复制「\(selectedAudience.title)」发版日志")
                } label: {
                    Label("复制文案", systemImage: "doc.on.doc")
                        .font(AppFont.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(editableText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button {
                    let previous = store.effectiveChangelog(for: project.id)
                    if !previous.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && previous != editableText {
                        guard AppStore.review("覆盖工作台更新说明", "原稿\n\(previous)\n\n新稿\n\(editableText)"),
                              store.effectiveChangelog(for: project.id) == previous else { return }
                    }
                    store.setChangelogDraft(editableText, for: project.id)
                    store.showToast("已将「\(selectedAudience.title)」填入本次更新说明")
                    dismiss()
                } label: {
                    Label("填入更新说明", systemImage: "checkmark.circle.fill")
                        .font(AppFont.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                }
                .buttonStyle(TactilePrimaryButtonStyle(accent: store.accentPalette.color, cornerRadius: AppRadius.input))
                .disabled(editableText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(AppSpacing.pagePadding)
        .frame(width: 600)
        .environment(\.colorScheme, store.resolvedColorScheme)
        .preferredColorScheme(store.resolvedColorScheme)
        .task {
            await reloadNotes()
        }
    }

    private func reloadNotes() async {
        isLoading = true
        let generated = await store.generateSmartReleaseNotesBundle(for: project.id)
        let incoming = generated.text(for: selectedAudience)
        if let previous = editedByAudience[selectedAudience],
           !previous.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           previous != bundle?.text(for: selectedAudience),
           previous != incoming {
            if !AppStore.review("覆盖已编辑的受众草稿", "当前编辑稿（\(selectedAudience.title)）\n\(previous)\n\n重新提取稿\n\(incoming)") {
                bundle = generated
                isLoading = false
                return
            }
        }
        bundle = generated
        editedByAudience.removeAll()
        editableText = incoming
        editedByAudience[selectedAudience] = incoming
        isLoading = false
    }
}
