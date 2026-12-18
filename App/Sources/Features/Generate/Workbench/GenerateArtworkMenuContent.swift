import NovelCore
import SwiftUI

/// 生成页成图操作菜单单源内容（顶栏 `⋯`、画布长按菜单、生成灯箱 `⋯` 共用同一三段式骨架）：
/// 1. 创作与二创（画面增强… / 局部重绘… / 涂鸦与扩图… / 生成变体 / 精修工具…）
/// 2. 提取与复用（存为配方… / 看图反推… / 锁定此图种子或恢复随机种子）
/// 3. 基础与信息（保存到相册 [可选] / 标签… [可选] / 生成信息 [可选]）
struct GenerateArtworkMenuContent: View {
    let model: GenerateModel
    let onOpenEnhance: () -> Void
    let onOpenInpaint: () -> Void
    let onOpenSketchCanvas: () -> Void
    let onGenerateVariations: () -> Void
    let onOpenRefine: () -> Void
    var onLocalUpscale: (() -> Void)? = nil
    var onSaveStylePreset: (() -> Void)? = nil
    var onImg2Prompt: (() -> Void)? = nil
    var onSaveToPhotos: (() -> Void)? = nil
    var onEditTags: (() -> Void)? = nil
    var onShowMetadata: (() -> Void)? = nil

    private var hasCreationActions: Bool {
        model.supportsImg2ImgForActiveServer || model.supportsImageToolsForActiveServer || onLocalUpscale != nil
    }

    private var hasExtractionActions: Bool {
        onSaveStylePreset != nil || onImg2Prompt != nil || model.currentStageImageSeed != nil
    }

    private var hasUtilityActions: Bool {
        onSaveToPhotos != nil || onEditTags != nil || onShowMetadata != nil
    }

    var body: some View {
        if hasCreationActions {
            Section {
                if model.supportsImg2ImgForActiveServer {
                    Button("画面增强…", systemImage: AppSymbols.enhance, action: onOpenEnhance)
                        .disabled(model.isGenerating)
                        .accessibilityIdentifier(AccessibilityID.Generate.openEnhanceMenuItem)
                    Button("局部重绘…", systemImage: AppSymbols.inpaint, action: onOpenInpaint)
                        .disabled(model.isGenerating)
                        .accessibilityIdentifier(AccessibilityID.Generate.openInpaintMenuItem)
                    Button("涂鸦与扩图…", systemImage: AppSymbols.sketchCanvas, action: onOpenSketchCanvas)
                        .disabled(model.isGenerating)
                        .accessibilityIdentifier(AccessibilityID.Generate.openSketchCanvasMenuItem)
                    Button("生成变体", systemImage: AppSymbols.variations, action: onGenerateVariations)
                        .disabled(model.isGenerating)
                }

                if model.supportsImageToolsForActiveServer {
                    Button("精修工具…", systemImage: AppSymbols.refine, action: onOpenRefine)
                        .disabled(model.isGenerating)
                        .accessibilityIdentifier(AccessibilityID.Generate.openRefineMenuItem)
                }

                if let onLocalUpscale {
                    Button("本地放大…", systemImage: AppSymbols.upscale, action: onLocalUpscale)
                        .disabled(model.isGenerating)
                        .accessibilityIdentifier(AccessibilityID.Generate.openLocalUpscaleMenuItem)
                }
            }
        }

        if hasExtractionActions {
            Section {
                if let onSaveStylePreset {
                    Button("存为配方…", systemImage: AppSymbols.stylePreset, action: onSaveStylePreset)
                }

                if let onImg2Prompt {
                    Button("看图反推…", systemImage: AppSymbols.img2Prompt, action: onImg2Prompt)
                }

                if model.currentStageImageSeed != nil {
                    Button(
                        model.isCurrentStageImageSeedLocked ? "恢复随机种子" : "锁定此图种子",
                        systemImage: model.isCurrentStageImageSeedLocked
                            ? AppSymbols.seedUnlock : AppSymbols.seedLocked,
                        action: model.toggleStageImageSeedLock
                    )
                }
            }
        }

        if hasUtilityActions {
            Section {
                if let onSaveToPhotos {
                    Button("保存到相册", systemImage: AppSymbols.save, action: onSaveToPhotos)
                        .disabled(model.isSavingPhoto)
                }

                if let onEditTags {
                    Button("标签…", systemImage: AppSymbols.tag, action: onEditTags)
                }

                if let onShowMetadata {
                    Button("生成信息", systemImage: AppSymbols.info, action: onShowMetadata)
                }
            }
        }
    }
}
