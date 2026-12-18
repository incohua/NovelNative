import Foundation
import NovelCore

/// `GenerateModel` 的官方 `.naiv4vibe` 导入、模型兼容性预检与分享辅助扩展。
extension GenerateModel {
    /// 将导入的 `.naiv4vibe` / `.naiv4vibebundle` 文件追加至当前参考图面板（最多保留 16 张），并切换为风格参考模式。
    func importVibeDocumentToReferences(_ document: VibeTransferDocument) {
        guard settings.activeProfile.supportsVibeTransfer else {
            presentActionAlert(String(localized: "当前服务不支持风格参考"))
            return
        }
        guard !params.model.isV5Family else {
            presentActionAlert(String(localized: "当前模型暂不支持风格参考，请先切换至 V4.5 / V4 模型"))
            return
        }
        var nextDraft = referenceDraft
        if nextDraft.mode != .vibe {
            nextDraft.mode = .vibe
        }
        let remaining = max(0, VibeReference.maxCount - nextDraft.vibeItems.count)
        guard remaining > 0 else {
            presentActionAlert(String(localized: "风格参考图已达 16 张上限"))
            return
        }
        let importedItems = document.files.prefix(remaining).map {
            VibeSourceItem.fromVibeTransferFile($0)
        }
        nextDraft.vibeItems.append(contentsOf: importedItems)
        applyReferenceDraft(nextDraft)
    }

    /// 检查本次生图生效的纯 `encoding`（无源图）Vibe 是否全部支持目标模型。
    func hasIncompatibleEncodingOnlyVibes(
        for model: NovelImageModel,
        recipeAttachments: [StylePresetVibeAttachment]
    ) -> Bool {
        referenceCanvas.hasIncompatibleEncodingOnlyVibes(
            for: model,
            baseParams: params,
            recipeAttachments: recipeAttachments
        )
    }

    /// 基于当前手动 Vibe 草稿组装可导出的官方 `.naiv4vibe` / `.naiv4vibebundle` 分享项（仅包含已有预编码的条目）。
    func makeManualVibeExportFiles(from items: [VibeSourceItem]) -> [VibeTransferFile] {
        referenceCanvas.makeManualVibeExportFiles(from: items)
    }
}
