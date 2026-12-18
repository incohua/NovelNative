import NovelCore
import SwiftUI
import UIKit

/// 输入卡片外上方的轻量悬浮状态条（承载画风配方、非随机锁定种子、参考图、多角色与以图生图）。
struct GenerateAttachmentRailView: View {
    @Bindable var model: GenerateModel
    var horizontalPadding: CGFloat = 16
    var onOpenStylePresets: (() -> Void)? = nil
    var onOpenParameters: (() -> Void)? = nil
    var onOpenSeedEditor: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var seedCopyFeedbackCount = 0

    private var chipAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.24)
    }

    private var chipTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .scale(scale: 0.88).combined(with: .opacity)
    }

    private var chipLayoutSignature: ChipLayoutSignature {
        ChipLayoutSignature(
            stylePresetID: model.activeStylePreset?.id,
            comparisonStylePresetID: model.comparisonStylePreset?.id,
            stylePresetVibeCount: model.activeStylePreset?.vibeCount ?? 0,
            seedMode: model.seedMode,
            hasReferenceImages: model.hasActiveReferenceImages,
            referenceCount: model.activeReferenceCount,
            hasImg2Img: model.hasActiveImg2Img,
            characterCount: model.activeCharacterCount,
            hasTransparentBackground: model.hasActiveTransparentBackground
        )
    }

    private var seedModeBinding: Binding<SeedMode> {
        Binding(
            get: { model.seedMode },
            set: { newMode in
                withAnimation(chipAnimation) {
                    if newMode == .random {
                        model.setSeedModeRandom()
                    } else {
                        model.setSeedMode(newMode)
                    }
                }
            }
        )
    }

    var body: some View {
        ScrollView(.horizontal) {
            GlassEffectContainer(spacing: 7) {
                HStack(spacing: 7) {
                    if let presetA = model.activeStylePreset, let presetB = model.comparisonStylePreset {
                        attachmentChip(
                            title: "\(presetA.name) vs \(presetB.name)",
                            thumbnailFileName: nil,
                            thumbnailImageFiles: nil,
                            thumbnailData: nil,
                            leadingSymbol: AppSymbols.compare,
                            removeAccessibilityLabel: "关闭双配方对比",
                            onTap: openStyleComparison,
                            onRemove: { model.clearStyleComparison(clearAll: true) }
                        )
                        .contextMenu {
                            Button("调整对比配方…", systemImage: AppSymbols.compare, action: openStyleComparison)
                            Button("互换 A / B", systemImage: AppSymbols.swapDimensions) {
                                withAnimation(chipAnimation) {
                                    model.swapStyleComparisonRecipes()
                                }
                            }
                            Button("退出对比（保留 A）", systemImage: AppSymbols.stylePreset) {
                                withAnimation(chipAnimation) {
                                    model.clearStyleComparison(clearAll: false)
                                }
                            }
                        }
                        .id(AttachmentChipID.stylePreset)
                        .transition(chipTransition)
                    } else if let preset = model.activeStylePreset {
                        let cover = stylePresetCover(for: preset)
                        attachmentChip(
                            title: stylePresetChipTitle(for: preset),
                            thumbnailFileName: cover?.fileName,
                            thumbnailImageFiles: cover?.store,
                            thumbnailData: nil,
                            leadingSymbol: cover == nil ? AppSymbols.stylePreset : nil,
                            removeAccessibilityLabel: "移除配方",
                            onTap: openStylePresets,
                            onRemove: model.clearStylePreset
                        )
                        .id(AttachmentChipID.stylePreset)
                        .transition(chipTransition)
                    }

                    if model.seedMode != .random {
                        seedAttachmentChip
                            .id(AttachmentChipID.seed)
                            .transition(chipTransition)
                    }

                    if model.hasActiveReferenceImages {
                        attachmentChip(
                            title: referenceChipTitle,
                            thumbnailFileName: nil,
                            thumbnailImageFiles: nil,
                            thumbnailData: model.activeReferenceThumbnailData,
                            leadingSymbol: nil,
                            removeAccessibilityLabel: "移除参考图",
                            onTap: openReferenceImages,
                            onRemove: model.clearReferenceImages
                        )
                        .id(AttachmentChipID.referenceImages)
                        .transition(chipTransition)
                    }

                    if model.activeCharacterCount > 0 {
                        attachmentChip(
                            title: String(localized: "\(model.activeCharacterCount.formatted()) 角色"),
                            thumbnailFileName: nil,
                            thumbnailImageFiles: nil,
                            thumbnailData: nil,
                            leadingSymbol: AppSymbols.characters,
                            removeAccessibilityLabel: "清空角色",
                            onTap: openMultiCharacter,
                            onRemove: model.clearCharacters
                        )
                        .id(AttachmentChipID.characters)
                        .transition(chipTransition)
                    }

                    if model.hasActiveImg2Img {
                        attachmentChip(
                            title: String(localized: "图生图"),
                            thumbnailFileName: nil,
                            thumbnailImageFiles: nil,
                            thumbnailData: model.activeImg2ImgThumbnailData,
                            leadingSymbol: nil,
                            removeAccessibilityLabel: "移除图生图",
                            onTap: openImg2Img,
                            onRemove: model.clearImg2Img
                        )
                        .id(AttachmentChipID.img2img)
                        .transition(chipTransition)
                    }

                    if model.hasActiveTransparentBackground {
                        attachmentChip(
                            title: String(localized: "透明背景"),
                            thumbnailFileName: nil,
                            thumbnailImageFiles: nil,
                            thumbnailData: nil,
                            leadingSymbol: AppSymbols.transparentBackground,
                            removeAccessibilityLabel: "关闭透明背景",
                            onTap: openParametersSheet,
                            onRemove: disableTransparentBackground
                        )
                        .id(AttachmentChipID.transparentBackground)
                        .transition(chipTransition)
                    }
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, 2)
            .animation(chipAnimation, value: chipLayoutSignature)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .sensoryFeedback(.success, trigger: seedCopyFeedbackCount)
    }

    private func stylePresetChipTitle(for preset: StylePreset) -> String {
        if model.supportsVibeTransferForActiveContext && preset.hasVibeAttachments {
            return String(localized: "\(preset.name) · \(preset.vibeCount.formatted())图")
        }
        return preset.name
    }

    private func stylePresetCover(
        for preset: StylePreset
    ) -> (fileName: String, store: any GalleryImageFileStore)? {
        if let coverFileName = preset.coverImageFileName, !coverFileName.isEmpty {
            return (coverFileName, model.recipeImageFiles)
        }
        if let fileName = preset.thumbnailFileName, !fileName.isEmpty {
            return (fileName, model.imageFiles)
        }
        if let vibeFileName = preset.vibeAttachments.first?.imageFileName {
            return (vibeFileName, model.recipeImageFiles)
        }
        return nil
    }

    private var seedAttachmentChip: some View {
        HStack(spacing: 5) {
            Menu {
                Picker("种子模式", selection: seedModeBinding) {
                    Label("固定", systemImage: AppSymbols.seedLocked).tag(SeedMode.locked)
                    Label("+1", systemImage: AppSymbols.seedIncrement).tag(SeedMode.increment)
                    Label("−1", systemImage: AppSymbols.seedDecrement).tag(SeedMode.decrement)
                }
                .pickerStyle(.palette)
                .menuActionDismissBehavior(.disabled)

                Section {
                    Button("换一个种子", systemImage: AppSymbols.seedRandom, action: rollSeed)

                    if let seed = model.fixedSeed {
                        Button(action: copySeed) {
                            Text("复制种子")
                            Text(String(seed))
                            Image(systemName: AppSymbols.copy)
                        }
                    }

                    Button("编辑种子…", systemImage: AppSymbols.edit, action: openSeedEditor)
                }

                Section {
                    Button("恢复随机种子", systemImage: AppSymbols.seedUnlock) {
                        withAnimation(chipAnimation) {
                            model.setSeedModeRandom()
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(AppSymbols.seedSproutAsset)
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 14, height: 14)
                        .foregroundStyle(Color(.secondaryLabel))

                    Text(seedChipTitle)
                        .font(.footnote.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                        .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                }
            }
            .menuOrder(.fixed)
            .frame(height: 36)
            .contentShape(.rect)
            .accessibilityLabel(seedChipTitle)

            Button {
                withAnimation(chipAnimation) {
                    model.setSeedModeRandom()
                }
            } label: {
                Image(systemName: AppSymbols.close)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 36)
                    .contentShape(.rect.inset(by: -6))
            }
            .buttonStyle(AppPressButtonStyle.opacityOnly)
            .accessibilityLabel("恢复随机种子")
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .frame(height: 36)
        .glassEffect(.regular.interactive(), in: .capsule)
        .geometryGroup()
    }

    private var seedChipTitle: String {
        switch model.seedMode {
        case .random, .locked:
            return String(localized: "种子")
        case .increment:
            return String(localized: "种子 +1")
        case .decrement:
            return String(localized: "种子 −1")
        }
    }

    private var referenceChipTitle: String {
        if model.activeReferenceCount > 1 {
            return String(localized: "\(model.activeReferenceCount.formatted()) 张参考图")
        }
        return String(localized: "参考图")
    }

    private func attachmentChip(
        title: String,
        thumbnailFileName: String?,
        thumbnailImageFiles: (any GalleryImageFileStore)?,
        thumbnailData: Data?,
        leadingSymbol: String?,
        removeAccessibilityLabel: LocalizedStringKey,
        onTap: @escaping () -> Void,
        onRemove: @escaping () -> Void
    ) -> some View {
        let hasThumbnail = thumbnailFileName != nil || thumbnailData != nil
        return HStack(spacing: 5) {
            Button(action: onTap) {
                HStack(spacing: 5) {
                    if let thumbnailFileName {
                        GalleryThumbnailView(
                            fileName: thumbnailFileName,
                            imageFiles: thumbnailImageFiles ?? model.imageFiles,
                            maxPixelSize: 80
                        )
                        .frame(width: 20, height: 20)
                        .clipShape(.circle)
                    } else if let thumbnailData {
                        DataImageView(
                            data: thumbnailData,
                            contentMode: .fill,
                            maxPixelSize: GalleryImagePipeline.ThumbnailTier.micro.pixelSize
                        )
                        .frame(width: 20, height: 20)
                        .clipShape(.circle)
                    } else if let leadingSymbol {
                        Image(systemName: leadingSymbol)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    Text(title)
                        .font(.footnote.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .frame(height: 36)
                .contentShape(.rect)
            }
            .buttonStyle(AppPressButtonStyle.opacityOnly)

            Button {
                withAnimation(chipAnimation) {
                    onRemove()
                }
            } label: {
                Image(systemName: AppSymbols.close)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 36)
                    .contentShape(.rect.inset(by: -6))
            }
            .buttonStyle(AppPressButtonStyle.opacityOnly)
            .accessibilityLabel(removeAccessibilityLabel)
        }
        .padding(.leading, hasThumbnail ? 6 : 12)
        .padding(.trailing, 4)
        .frame(height: 36)
        .glassEffect(.regular.interactive(), in: .capsule)
        .geometryGroup()
    }

    private func openStylePresets() {
        if let onOpenStylePresets {
            onOpenStylePresets()
        } else {
            model.activeSheet = .stylePresets
        }
    }

    private func openStyleComparison() {
        if let onOpenStylePresets {
            onOpenStylePresets()
        } else {
            model.activeSheet = .styleComparison
        }
    }

    private func openSeedEditor() {
        if let onOpenSeedEditor {
            onOpenSeedEditor()
        } else {
            model.openSeedParameters()
        }
    }

    private func rollSeed() {
        model.randomizeFixedSeed()
    }

    private func copySeed() {
        guard let seed = model.fixedSeed else { return }
        UIPasteboard.general.string = String(seed)
        seedCopyFeedbackCount += 1
    }

    private func openReferenceImages() {
        let initial: ReferenceMode
        if !model.referenceDraft.preciseItems.isEmpty || !model.supportsVibeTransferForActiveContext {
            initial = .character
        } else if model.referenceDraft.mode == .img2img {
            initial = .vibe
        } else {
            initial = model.referenceDraft.mode
        }
        model.openReferences(initialMode: initial)
    }

    private func openImg2Img() {
        model.openReferences(initialMode: .img2img)
    }

    private func openMultiCharacter() {
        model.activeSheet = .multiCharacter
    }

    private func openParametersSheet() {
        if let onOpenParameters {
            onOpenParameters()
        } else {
            model.activeSheet = .parameters
        }
    }

    private func disableTransparentBackground() {
        model.params.transparentBackground = false
    }
}

private enum AttachmentChipID: Hashable {
    case stylePreset
    case seed
    case referenceImages
    case img2img
    case characters
    case transparentBackground
}

private struct ChipLayoutSignature: Equatable {
    let stylePresetID: UUID?
    let comparisonStylePresetID: UUID?
    let stylePresetVibeCount: Int
    let seedMode: SeedMode
    let hasReferenceImages: Bool
    let referenceCount: Int
    let hasImg2Img: Bool
    let characterCount: Int
    let hasTransparentBackground: Bool
}

#if DEBUG
    #Preview {
        let model = GenerateModel.preview()
        model.applyManualSeed(42_198_301, mode: .locked)
        model.params.characterPrompts = [
            .init(prompt: "1girl, silver hair"),
            .init(prompt: "1boy, dark coat"),
        ]
        return GenerateAttachmentRailView(model: model)
            .padding(.vertical)
            .background(Color(.systemGroupedBackground))
    }
#endif
