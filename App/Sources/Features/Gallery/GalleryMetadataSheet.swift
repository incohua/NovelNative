import NovelCore
import SwiftUI
import UIKit

struct GalleryMetadataSheet: View {
    private enum CopyTarget: Hashable {
        case positive
        case negative
        case seed
    }

    let record: GalleryRecord
    let snapshot: GalleryGenerationSnapshot
    var presentationMode: PanelPresentationMode = .sheet
    var recipeAttribution: GalleryRecipeFilter? = nil
    let onApplySameStyle: (GalleryRecord) -> Void
    var onReplicateStyle: ((GalleryRecord, Bool) -> Void)? = nil
    var onFilterByRecipe: ((GalleryRecipeFilter) -> Void)? = nil
    var onEditTags: (() -> Void)? = nil
    var onRemoveTag: ((String) -> Void)? = nil
    var onClose: (() -> Void)? = nil

    @State private var copiedTarget: CopyTarget?
    @State private var copyFeedbackCount = 0
    @State private var includeArtistTagsOnStyleCopy = false
    @State private var selectedDetent: PresentationDetent = .medium
    @Environment(\.dismiss) private var dismiss

    private var hasArtistTags: Bool {
        !PromptTagHelper.extractArtistTags(from: snapshot.prompt).isEmpty
    }

    private var samplerAndScheduleText: String {
        let sampler = NovelParameterLabels.samplerTitle(snapshot.sampler)
        let schedule = NovelParameterLabels.scheduleTitle(snapshot.noiseSchedule)
        return "\(sampler) · \(schedule)"
    }

    var body: some View {
        switch presentationMode {
        case .sheet:
            NavigationStack {
                metadataList
                    .navigationTitle("生成信息")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") {
                                dismiss()
                            }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("同款生成") {
                                triggerApplySameStyle()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
            }
            .presentationSizing(.form)
            .presentationDetents([.medium, .large], selection: $selectedDetent)
            .presentationDragIndicator(.visible)
        case .embedded:
            metadataList
                .scrollContentBackground(.hidden)
                .background(Color(.secondarySystemBackground).ignoresSafeArea())
                .navigationTitle("生成信息")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if let onClose {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("关闭生成信息", systemImage: AppSymbols.close, action: onClose)
                                .labelStyle(.iconOnly)
                        }
                    }
                }
                .safeAreaBar(edge: .bottom) {
                    Button(action: triggerApplySameStyle) {
                        Text("同款生成")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 12)
                }
        }
    }

    private var metadataList: some View {
        List {
            if let recipeAttribution {
                Section {
                    if let onFilterByRecipe {
                        Button {
                            triggerFilterByRecipe(recipeAttribution, action: onFilterByRecipe)
                        } label: {
                            HStack(spacing: 10) {
                                Label("画风配方", systemImage: AppSymbols.stylePreset)
                                    .foregroundStyle(Color.primary)
                                Spacer(minLength: 8)
                                Text(recipeAttribution.name)
                                    .foregroundStyle(Color(.secondaryLabel))
                                    .lineLimit(1)
                                Image(systemName: AppSymbols.forward)
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(Color(.tertiaryLabel))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier(AccessibilityID.Gallery.metadataRecipeButton)
                    } else {
                        LabeledContent {
                            Text(recipeAttribution.name)
                                .lineLimit(1)
                        } label: {
                            Label("画风配方", systemImage: AppSymbols.stylePreset)
                        }
                    }
                }
            }

            if let onReplicateStyle {
                Section {
                    if hasArtistTags {
                        Toggle("复刻画风时附带画师词", isOn: $includeArtistTagsOnStyleCopy)
                    }

                    Button("参考图复刻画风", systemImage: AppSymbols.stylePreset) {
                        let keepArtistTags = includeArtistTagsOnStyleCopy
                        if presentationMode == .sheet {
                            dismiss()
                        }
                        onReplicateStyle(record, keepArtistTags)
                    }
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("正向提示词")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if !snapshot.prompt.isEmpty {
                            copyPillButton(text: snapshot.prompt, target: .positive)
                        }
                    }

                    Text(snapshot.prompt.isEmpty ? "—" : snapshot.prompt)
                        .font(.subheadline)
                        .foregroundStyle(snapshot.prompt.isEmpty ? .tertiary : .primary)
                        .textSelection(.enabled)
                }
                .padding(.vertical, 4)
            }

            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("负向提示词")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if !snapshot.negativePrompt.isEmpty {
                            copyPillButton(text: snapshot.negativePrompt, target: .negative)
                        }
                    }

                    Text(snapshot.negativePrompt.isEmpty ? "—" : snapshot.negativePrompt)
                        .font(.subheadline)
                        .foregroundStyle(snapshot.negativePrompt.isEmpty ? .tertiary : .secondary)
                        .textSelection(.enabled)
                }
                .padding(.vertical, 4)
            }

            if !record.customTags.isEmpty || onEditTags != nil {
                Section("标签") {
                    if !record.customTags.isEmpty {
                        FlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                            ForEach(record.customTags, id: \.self) { tag in
                                tagChip(tag)
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    if let onEditTags {
                        Button(
                            record.customTags.isEmpty ? "添加标签…" : "编辑标签…",
                            systemImage: AppSymbols.tag
                        ) {
                            triggerEditTags(onEditTags)
                        }
                    }
                }
            }

            Section {
                LabeledContent(
                    "模型",
                    value: NovelParameterLabels.fullModelTitle(
                        snapshot.model,
                        datasetMode: snapshot.resolvedDatasetMode
                    )
                )
                if snapshot.transparentBackground == true {
                    LabeledContent("透明背景", value: "开启")
                }
                LabeledContent("尺寸", value: "\(record.width) × \(record.height)")
                LabeledContent("步数", value: snapshot.steps.formatted())
                LabeledContent(
                    "引导系数",
                    value: snapshot.scale.formatted(.number.precision(.fractionLength(1)))
                )
                LabeledContent("采样器", value: samplerAndScheduleText)
                LabeledContent("种子") {
                    if let seed = snapshot.seed {
                        let seedText = String(seed)
                        HStack(spacing: 6) {
                            Text(seedText)
                                .monospacedDigit()
                                .textSelection(.enabled)
                            Button {
                                copyToPasteboard(seedText, target: .seed)
                            } label: {
                                Image(systemName: copiedTarget == .seed ? AppSymbols.copied : AppSymbols.copy)
                                    .font(.caption)
                                    .frame(width: 28, height: 28)
                                    .contentShape(Rectangle().inset(by: -8))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("复制种子")
                        }
                    } else {
                        Text("随机")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .sensoryFeedback(.success, trigger: copyFeedbackCount)
    }

    private func triggerApplySameStyle() {
        if presentationMode == .sheet {
            dismiss()
        }
        onApplySameStyle(record)
    }

    private func triggerEditTags(_ action: () -> Void) {
        if presentationMode == .sheet {
            dismiss()
        }
        action()
    }

    private func triggerFilterByRecipe(
        _ recipe: GalleryRecipeFilter,
        action: (GalleryRecipeFilter) -> Void
    ) {
        if presentationMode == .sheet {
            dismiss()
        }
        action(recipe)
    }

    private func tagChip(_ tag: String) -> some View {
        HStack(spacing: 4) {
            if let onEditTags {
                Button {
                    triggerEditTags(onEditTags)
                } label: {
                    Text("#\(tag)")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
            } else {
                Text("#\(tag)")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)
            }

            if let onRemoveTag {
                Button {
                    onRemoveTag(tag)
                } label: {
                    Image(systemName: AppSymbols.clearCircle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(.circle.inset(by: -10))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("移除标签 \(tag)")
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, onRemoveTag == nil ? 10 : 6)
        .padding(.vertical, 5)
        .background(Color(.tertiarySystemFill), in: .capsule)
        .contextMenu {
            if let onRemoveTag {
                Button("移除此标签", systemImage: AppSymbols.delete, role: .destructive) {
                    onRemoveTag(tag)
                }
            }
        }
    }

    private func copyPillButton(text: String, target: CopyTarget) -> some View {
        FormCopyPillButton(isCopied: copiedTarget == target) {
            copyToPasteboard(text, target: target)
        }
    }

    private func copyToPasteboard(_ text: String, target: CopyTarget) {
        UIPasteboard.general.string = text
        copiedTarget = target
        copyFeedbackCount += 1
    }
}

#Preview {
    let params = ImageGenerationParams(
        model: .v45Full,
        prompt: "1girl, silver hair, floating petals",
        negativePrompt: "lowres, blurry",
        seed: 3_849_201_944
    )
    let snapshot = GalleryGenerationSnapshot(params: params)
    let record = GalleryRecord(
        fileName: "preview.png",
        formatRawValue: "png",
        width: 832,
        height: 1216,
        modelIdentifier: params.model.rawIdentifier,
        prompt: params.prompt,
        negativePrompt: params.negativePrompt,
        snapshotData: (try? JSONEncoder().encode(snapshot)) ?? Data()
    )
    GalleryMetadataSheet(record: record, snapshot: snapshot, onApplySameStyle: { _ in })
}
