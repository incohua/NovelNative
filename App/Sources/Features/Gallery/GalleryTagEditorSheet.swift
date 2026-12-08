import SwiftUI

/// 图库单张/多选批量标签编辑面板（参考 Pixcall：支持实时搜索建标、三态非破坏性切换与引用计数）。
struct GalleryTagEditorSheet: View {
    @Bindable var model: GalleryModel
    let targetIDs: Set<UUID>

    @State private var draftTag = ""
    @State private var pasteFeedbackCount = 0
    @State private var selectedDetent: PresentationDetent = .medium
    @FocusState private var isDraftFieldFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: GalleryModel, targetIDs: Set<UUID>) {
        self.model = model
        self.targetIDs = targetIDs
    }

    init(model: GalleryModel, record: GalleryRecord) {
        self.model = model
        self.targetIDs = [record.id]
    }

    private var normalizedDraft: String {
        draftTag
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var summaries: [GalleryTagSummary] {
        model.tagSummaries(for: targetIDs, matching: normalizedDraft)
    }

    private var showsCreateRow: Bool {
        guard !normalizedDraft.isEmpty else { return false }
        return !model.allCustomTags.contains { $0.caseInsensitiveCompare(normalizedDraft) == .orderedSame }
    }

    private var navigationTitleText: String {
        if targetIDs.count > 1 {
            return String(localized: "批量标签（\(targetIDs.count.formatted()) 项）")
        }
        return String(localized: "标签")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: AppSymbols.tag)
                            .foregroundStyle(.secondary)
                        TextField("搜索或新建标签…", text: $draftTag)
                            .submitLabel(.done)
                            .onSubmit(submitDraftTag)
                            .focused($isDraftFieldFocused)
                            .accessibilityLabel("搜索或新建标签")
                        if !normalizedDraft.isEmpty {
                            Button("添加", action: submitDraftTag)
                                .fontWeight(.semibold)
                                .transition(.opacity)
                        }
                    }

                    if showsCreateRow {
                        Button(action: submitDraftTag) {
                            Label("新建并打上 #\(normalizedDraft)", systemImage: AppSymbols.add)
                        }
                        .transition(.opacity)
                    }

                    if !model.copiedTags.isEmpty {
                        Button {
                            withAnimation(AppMotion.snappy(reduceMotion: reduceMotion)) {
                                model.pasteCopiedTags(to: targetIDs)
                            }
                            pasteFeedbackCount += 1
                        } label: {
                            Label("粘贴已复制的标签", systemImage: AppSymbols.pasteboard)
                        }
                    }
                }

                if !summaries.isEmpty {
                    Section("全部标签") {
                        ForEach(summaries) { item in
                            Button {
                                withAnimation(AppMotion.snappy(reduceMotion: reduceMotion)) {
                                    model.toggleBatchTag(item.name, for: targetIDs)
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    selectionIcon(for: item.selectionState)
                                        .font(.title3)

                                    Text("#\(item.name)")
                                        .foregroundStyle(.primary)

                                    Spacer()

                                    Text(item.totalCount.formatted())
                                        .font(.footnote)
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
                        }
                    }
                } else if normalizedDraft.isEmpty {
                    Section {
                        ContentUnavailableView("输入关键词创建首个标签", systemImage: AppSymbols.tag)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .transition(.opacity)
                    }
                }
            }
            .animation(AppMotion.smooth(reduceMotion: reduceMotion), value: summaries)
            .animation(AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.2), value: showsCreateRow)
            .animation(AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.2), value: normalizedDraft.isEmpty)
            .navigationTitle(navigationTitleText)
            .navigationBarTitleDisplayMode(.inline)
            .sensoryFeedback(.success, trigger: pasteFeedbackCount)
            .onChange(of: isDraftFieldFocused) { _, focused in
                if focused && selectedDetent != .large {
                    selectedDetent = .large
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", action: closeSheet)
                }
            }
        }
        .presentationSizing(.form)
        .presentationDetents([.medium, .large], selection: $selectedDetent)
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder
    private func selectionIcon(for state: GalleryTagSelectionState) -> some View {
        switch state {
        case .all:
            Image(systemName: AppSymbols.selectedFilled)
                .foregroundStyle(.tint)
                .transition(.opacity)
        case .partial:
            Image(systemName: AppSymbols.partialSelectedFilled)
                .foregroundStyle(.tint)
                .transition(.opacity)
        case .none:
            Image(systemName: AppSymbols.unselectedCircle)
                .foregroundStyle(.tertiary)
                .transition(.opacity)
        }
    }

    private func submitDraftTag() {
        let tag = normalizedDraft
        guard !tag.isEmpty else { return }
        withAnimation(AppMotion.snappy(reduceMotion: reduceMotion)) {
            model.addBatchTag(tag, to: targetIDs)
            draftTag = ""
        }
    }

    private func closeSheet() {
        isDraftFieldFocused = false
        dismiss()
    }
}

#if DEBUG
    #Preview {
        let app = AppModel(dependencies: .preview())
        let sample = GalleryRecord(
            fileName: "preview.png",
            formatRawValue: "png",
            width: 832,
            height: 1216,
            modelIdentifier: "nai-diffusion-4-5-full",
            prompt: "1girl",
            negativePrompt: "",
            customTags: ["夜景", "厚涂"],
            snapshotData: Data()
        )
        GalleryTagEditorSheet(model: app.gallery, record: sample)
    }
#endif
