import NovelCore
import SwiftUI
import UIKit

/// 原图元数据预览与一键套用面板：支持复制提示词、检查多角色坐标、一键回填生成参数或另存为配方。
struct ImportedMetadataSheet: View {
    private enum CopyTarget: Hashable {
        case positive
        case negative
        case seed
    }

    let payload: ImportedImageMetadataPayload
    var supportsReferences = true
    var supportsVibe = true
    var supportsPreciseReference = true
    let onApply: (NovelImageMetadata, Bool) -> Void
    let onSaveAsRecipe: (ImportedImageMetadataPayload, Bool) -> Void
    var onUseAsReference: ((Data, ReferenceMode, Bool) -> Void)? = nil

    @State private var copiedTarget: CopyTarget?
    @State private var copyFeedbackCount = 0
    @State private var includeArtistTagsWhenReplicatingStyle = false
    @State private var selectedDetent: PresentationDetent = .medium
    @Environment(\.dismiss) private var dismiss

    private var metadata: NovelImageMetadata {
        payload.metadata
    }

    private var hasArtistTags: Bool {
        !PromptTagHelper.extractArtistTags(from: metadata.prompt).isEmpty
    }

    private var hasEmbeddedStyleReference: Bool {
        !metadata.vibeReferences.isEmpty
    }

    private var showsArtistTagOptInToggle: Bool {
        hasArtistTags
            && (hasEmbeddedStyleReference
                || (supportsReferences && payload.previewData != nil && onUseAsReference != nil))
    }

    private var sourceTitle: String {
        switch metadata.source {
        case .pngTextChunk:
            return String(localized: "PNG 元数据")
        case .exif:
            return String(localized: "EXIF 元数据")
        case .stealthAlpha:
            return String(localized: "Alpha 隐写")
        }
    }

    private var dimensionsText: String {
        let dims = metadata.resolution.dimensions
        let width = metadata.width ?? dims.width
        let height = metadata.height ?? dims.height
        return "\(width) × \(height)"
    }

    private var samplerAndScheduleText: String {
        let sampler = NovelParameterLabels.samplerTitle(metadata.sampler)
        let schedule = NovelParameterLabels.scheduleTitle(metadata.noiseSchedule)
        return "\(sampler) · \(schedule)"
    }

    var body: some View {
        NavigationStack {
            List {
                headerSection
                positivePromptSection
                negativePromptSection
                if !metadata.characterPrompts.isEmpty {
                    characterPromptsSection
                }
                parametersSection
                routingActionsSection
            }
            .navigationTitle("原图参数")
            .navigationBarTitleDisplayMode(.inline)
            .sensoryFeedback(.success, trigger: copyFeedbackCount)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        dismiss()
                    }
                }
            }
            .safeAreaBar(edge: .bottom) {
                Button {
                    let keepArtistTags = hasEmbeddedStyleReference ? includeArtistTagsWhenReplicatingStyle : true
                    dismiss()
                    onApply(metadata, keepArtistTags)
                } label: {
                    Label("一键套用", systemImage: AppSymbols.sparkles)
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
        .presentationSizing(.form)
        .presentationDetents([.medium, .large], selection: $selectedDetent)
        .presentationDragIndicator(.visible)
    }

    private var headerSection: some View {
        Section {
            HStack(spacing: 12) {
                if let previewData = payload.previewData, !previewData.isEmpty {
                    DataImageView(data: previewData, contentMode: .fill, maxPixelSize: 240)
                        .frame(
                            width: FormAttachmentMetrics.thumbnailWidth,
                            height: FormAttachmentMetrics.thumbnailHeight
                        )
                        .clipShape(
                            .rect(
                                cornerRadius: FormAttachmentMetrics.thumbnailCornerRadius,
                                style: .continuous
                            )
                        )
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(
                        NovelParameterLabels.fullModelTitle(
                            metadata.model,
                            datasetMode: metadata.datasetMode
                        )
                    )
                    .font(.headline)

                    HStack(spacing: 8) {
                        Text(sourceTitle)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.14), in: .capsule)

                        Text(dimensionsText)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 2)
        }
    }

    private var positivePromptSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("正向提示词")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !metadata.prompt.isEmpty {
                        copyPillButton(text: metadata.prompt, target: .positive)
                    }
                }

                Text(metadata.prompt.isEmpty ? "—" : metadata.prompt)
                    .font(.subheadline)
                    .foregroundStyle(metadata.prompt.isEmpty ? .tertiary : .primary)
                    .textSelection(.enabled)
            }
            .padding(.vertical, 4)
        }
    }

    private var negativePromptSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("负向提示词")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !metadata.negativePrompt.isEmpty {
                        copyPillButton(text: metadata.negativePrompt, target: .negative)
                    }
                }

                Text(metadata.negativePrompt.isEmpty ? "—" : metadata.negativePrompt)
                    .font(.subheadline)
                    .foregroundStyle(metadata.negativePrompt.isEmpty ? .tertiary : .secondary)
                    .textSelection(.enabled)
            }
            .padding(.vertical, 4)
        }
    }

    private var characterPromptsSection: some View {
        Section("角色（\(metadata.characterPrompts.count.formatted())）") {
            ForEach(Array(metadata.characterPrompts.enumerated()), id: \.element.id) { index, character in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("角色 \((index + 1).formatted())")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(positionLabel(for: character.center))
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    if !character.prompt.isEmpty {
                        Text(character.prompt)
                            .font(.subheadline)
                            .textSelection(.enabled)
                    }

                    if !character.negativePrompt.isEmpty {
                        Text(character.negativePrompt)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var parametersSection: some View {
        Section {
            if metadata.transparentBackground {
                LabeledContent("透明背景", value: "开启")
            }
            if !metadata.vibeReferences.isEmpty {
                LabeledContent(
                    "内嵌风格参考",
                    value: metadata.normalizeVibeStrength
                        ? "\(metadata.vibeReferences.count.formatted()) 张 · 归一化"
                        : "\(metadata.vibeReferences.count.formatted()) 张"
                )
            }
            LabeledContent("步数", value: metadata.steps.formatted())
            LabeledContent(
                "引导系数",
                value: metadata.scale.formatted(.number.precision(.fractionLength(1)))
            )
            LabeledContent("采样器", value: samplerAndScheduleText)
            LabeledContent("种子") {
                if let seed = metadata.seed {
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

    private var routingActionsSection: some View {
        Section {
            if showsArtistTagOptInToggle {
                Toggle("参考复刻时附带画师词", isOn: $includeArtistTagsWhenReplicatingStyle)
                    .accessibilityIdentifier(AccessibilityID.Generate.importIncludeArtistTagsToggle)
            }

            Button("存为配方…", systemImage: AppSymbols.stylePreset) {
                dismiss()
                onSaveAsRecipe(payload, includeArtistTagsWhenReplicatingStyle)
            }

            if supportsReferences,
                let previewData = payload.previewData,
                !previewData.isEmpty,
                let onUseAsReference
            {
                if supportsVibe || supportsPreciseReference {
                    Menu {
                        if supportsVibe {
                            Button("风格参考", systemImage: AppSymbols.stylePreset) {
                                dismiss()
                                onUseAsReference(previewData, .vibe, includeArtistTagsWhenReplicatingStyle)
                            }
                        }
                        if supportsPreciseReference {
                            Button("精准参考", systemImage: AppSymbols.characters) {
                                dismiss()
                                onUseAsReference(previewData, .character, includeArtistTagsWhenReplicatingStyle)
                            }
                        }
                        Button("图生图", systemImage: AppSymbols.photo) {
                            dismiss()
                            onUseAsReference(previewData, .img2img, false)
                        }
                    } label: {
                        Label("用作参考图…", systemImage: AppSymbols.gallery)
                    }
                    .menuOrder(.fixed)
                } else {
                    Button("用作图生图", systemImage: AppSymbols.photo) {
                        dismiss()
                        onUseAsReference(previewData, .img2img, false)
                    }
                }
            }
        }
    }

    private func positionLabel(for coordinates: PromptCoordinates) -> String {
        if metadata.autoCharacterPositions {
            return String(localized: "自动站位")
        }
        let xText = coordinates.x.formatted(.number.precision(.fractionLength(2)))
        let yText = coordinates.y.formatted(.number.precision(.fractionLength(2)))
        return "(\(xText), \(yText))"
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

#if DEBUG
    #Preview {
        ImportedMetadataSheet(
            payload: ImportedImageMetadataPayload(
                previewData: nil,
                metadata: NovelImageMetadata(
                    source: .stealthAlpha,
                    width: 832,
                    height: 1216,
                    model: .v45Full,
                    prompt: "1girl, silver hair, neon night, rain",
                    negativePrompt: "extra fingers",
                    seed: 3_141_592_653,
                    characterPrompts: [
                        CharacterPrompt(prompt: "blue eyes, smiling", center: PromptCoordinates(x: 0.3, y: 0.5))
                    ]
                )
            ),
            onApply: { _, _ in },
            onSaveAsRecipe: { _, _ in }
        )
    }
#endif
