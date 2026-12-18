import SwiftUI

/// 图库一级标签面板：支持直接新建标签、点击快速筛选、重命名合并与左滑全局移除。
struct GalleryTagManagerSheet: View {
    @Bindable var model: GalleryModel

    @State private var newTagDraft = ""
    @State private var renamingTag: String?
    @State private var renameDraft = ""
    @FocusState private var isNewTagFieldFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var normalizedNewTag: String {
        newTagDraft
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var summaries: [GalleryTagSummary] {
        model.tagSummaries(for: [])
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: AppSymbols.tag)
                            .foregroundStyle(.secondary)
                        TextField("新建标签…", text: $newTagDraft)
                            .submitLabel(.done)
                            .onSubmit(submitNewTag)
                            .focused($isNewTagFieldFocused)
                            .accessibilityLabel("新建标签")
                        if !normalizedNewTag.isEmpty {
                            Button("添加", action: submitNewTag)
                                .fontWeight(.semibold)
                                .transition(.opacity)
                        }
                    }
                }

                if !summaries.isEmpty {
                    Section {
                        ForEach(summaries) { item in
                            let isFiltered = model.selectedCustomTags.contains(item.name)
                            HStack(spacing: 12) {
                                Button {
                                    withAnimation(AppMotion.snappy(reduceMotion: reduceMotion)) {
                                        model.toggleCustomTagFilter(item.name)
                                    }
                                } label: {
                                    HStack(spacing: 8) {
                                        Text("#\(item.name)")
                                            .foregroundStyle(.primary)

                                        if isFiltered {
                                            Image(systemName: AppSymbols.copied)
                                                .font(.footnote.weight(.semibold))
                                                .foregroundStyle(.tint)
                                                .transition(.opacity)
                                        }

                                        Spacer()

                                        Text(item.totalCount.formatted())
                                            .font(.subheadline)
                                            .monospacedDigit()
                                            .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                                            .animation(
                                                AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.2),
                                                value: item.totalCount
                                            )
                                            .foregroundStyle(.secondary)
                                    }
                                    .contentShape(.rect)
                                }
                                .buttonStyle(.plain)

                                Button("重命名 \(item.name)", systemImage: AppSymbols.edit) {
                                    beginRenaming(item.name)
                                }
                                .labelStyle(.iconOnly)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle().inset(by: -6))
                                .buttonStyle(.borderless)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button("删除", systemImage: AppSymbols.delete, role: .destructive) {
                                    withAnimation(AppMotion.snappy(reduceMotion: reduceMotion)) {
                                        model.deleteCustomTagGlobally(item.name)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .animation(AppMotion.smooth(reduceMotion: reduceMotion), value: summaries)
            .animation(AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.2), value: model.selectedCustomTags)
            .animation(AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.2), value: normalizedNewTag.isEmpty)
            .navigationTitle("标签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", action: closeSheet)
                }
            }
            .alert(
                "重命名或合并标签",
                isPresented: Binding(
                    get: { renamingTag != nil },
                    set: { isPresented in
                        if !isPresented {
                            renamingTag = nil
                        }
                    }
                )
            ) {
                TextField("新标签名（同名将自动合并）", text: $renameDraft)
                Button("取消", role: .cancel) {
                    renamingTag = nil
                }
                Button("保存", action: commitRename)
                    .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .presentationSizing(.form)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func submitNewTag() {
        let tag = normalizedNewTag
        guard !tag.isEmpty else { return }
        withAnimation(AppMotion.snappy(reduceMotion: reduceMotion)) {
            model.createCustomTag(tag)
            newTagDraft = ""
        }
    }

    private func beginRenaming(_ tag: String) {
        isNewTagFieldFocused = false
        renamingTag = tag
        renameDraft = tag
    }

    private func commitRename() {
        guard let oldName = renamingTag else { return }
        withAnimation(AppMotion.snappy(reduceMotion: reduceMotion)) {
            model.renameOrMergeCustomTag(from: oldName, to: renameDraft)
            renamingTag = nil
            renameDraft = ""
        }
    }

    private func closeSheet() {
        isNewTagFieldFocused = false
        dismiss()
    }
}

#if DEBUG
    #Preview {
        let app = AppModel(dependencies: .preview())
        GalleryTagManagerSheet(model: app.gallery)
    }
#endif
