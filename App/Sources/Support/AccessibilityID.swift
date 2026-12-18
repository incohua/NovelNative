import Foundation

/// 供 XCUITest / Maestro 与无障碍树稳态定位使用的语义化 `accessibilityIdentifier` 常量。
enum AccessibilityID {
    enum Onboarding {
        static let modePicker = "onboarding.modePicker"
        static let tokenField = "onboarding.tokenField"
        static let continueButton = "onboarding.continueButton"
        static let skipButton = "onboarding.skipButton"
    }

    enum Generate {
        static let positivePromptButton = "generate.positivePromptButton"
        static let negativePromptButton = "generate.negativePromptButton"
        static let submitButton = "generate.submitButton"
        static let stopButton = "generate.stopButton"
        static let queueStatusButton = "generate.queueStatusButton"
        static let queueStopAllButton = "generate.queue.stopAllButton"
        static let comparisonModePicker = "generate.comparison.modePicker"
        static let comparisonSaveCompositeButton = "generate.comparison.saveCompositeButton"
        static let comparisonShareCompositeButton = "generate.comparison.shareCompositeButton"
        static let styleComparisonModePicker = "generate.stylePresets.comparisonModePicker"
        static let magicDiffStrip = "generate.prompt.magicDiffStrip"
        static let importIncludeArtistTagsToggle = "generate.import.includeArtistTagsToggle"
        static let attachmentsMenu = "generate.attachmentsMenu"
        static let aspectRatioMenu = "generate.aspectRatioMenu"
        static let stylePresetsButton = "generate.stylePresetsButton"
        static let parametersButton = "generate.parametersButton"
        static let parameterPresetsMenu = "generate.parameterPresetsMenu"
        static let saveParameterPresetButton = "generate.saveParameterPresetButton"
        static let parameterPresetNameField = "generate.parameterPreset.nameField"
        static let parameterPresetSaveButton = "generate.parameterPreset.saveButton"
        static let doneEditingButton = "generate.doneEditingButton"
        static let editorModeToggleButton = "generate.editorModeToggleButton"
        static let serverMenu = "generate.serverMenu"
        static let modelMenu = "generate.modelMenu"
        static let shareButton = "generate.shareButton"
        static let moreActionsMenu = "generate.moreActionsMenu"
        static let pasteFromClipboardButton = "generate.pasteFromClipboardButton"
        static let seedModePicker = "generate.seedModePicker"
        static let seedTextField = "generate.seedTextField"
        static let seedRandomizeButton = "generate.seedRandomizeButton"
        static let seedCopyButton = "generate.seedCopyButton"
        static let workbenchToggleButton = "generate.workbenchToggleButton"
        static let workbenchPanelPicker = "generate.workbenchPanelPicker"
        static let openReferencesMenuItem = "generate.menu.references"
        static let openMultiCharacterMenuItem = "generate.menu.multiCharacter"
        static let openSketchCanvasMenuItem = "generate.menu.sketchCanvas"
        static let openEnhanceMenuItem = "generate.menu.enhance"
        static let openInpaintMenuItem = "generate.menu.inpaint"
        static let openRefineMenuItem = "generate.menu.refine"
        static let openLocalUpscaleMenuItem = "generate.menu.localUpscale"
    }

    enum Settings {
        static let serverSection = "settings.serverSection"
        static let llmSection = "settings.llmSection"
        static let translationSection = "settings.translationSection"
    }

    enum Gallery {
        static let selectButton = "gallery.selectButton"
        static let selectAllButton = "gallery.selectAllButton"
        static let doneButton = "gallery.doneButton"
        static let searchButton = "gallery.searchButton"
        static let moreMenu = "gallery.moreMenu"
        static let undoDeleteButton = "gallery.undoDeleteButton"
        static let metadataRecipeButton = "gallery.metadata.recipeButton"
        static let activeRecipeFilterChip = "gallery.activeRecipeFilterChip"
    }

    enum Recipe {
        static let addMenu = "recipe.addMenu"
        static let moreMenu = "recipe.moreMenu"
        static let rowEditButton = "recipe.rowEditButton"
        static let detailEditButton = "recipe.detailEditButton"
        static let detailApplyButton = "recipe.detailApplyButton"
        static let undoDeleteButton = "recipe.undoDeleteButton"
    }

    enum References {
        static let modePicker = "references.modePicker"
        static let cancelButton = "references.cancelButton"
        static let doneButton = "references.doneButton"
        static let normalizeStrengthToggle = "references.normalizeStrengthToggle"
        static let importVibeFileButton = "references.importVibeFileButton"
        static let exportVibeFileButton = "references.exportVibeFileButton"
        static let importPreciseBundleButton = "references.importPreciseBundleButton"
        static let exportPreciseBundleButton = "references.exportPreciseBundleButton"
    }

    enum MultiCharacter {
        static let autoPositionsToggle = "multiCharacter.autoPositionsToggle"
        static let addCharacterButton = "multiCharacter.addCharacterButton"
        static let cancelButton = "multiCharacter.cancelButton"
        static let doneButton = "multiCharacter.doneButton"
    }

    enum Enhance {
        static let scalePicker = "enhance.scalePicker"
        static let customStrengthToggle = "enhance.customStrengthToggle"
        static let closeButton = "enhance.closeButton"
        static let submitButton = "enhance.submitButton"
    }

    enum Refine {
        static let modePicker = "refine.modePicker"
        static let toolPicker = "refine.toolPicker"
        static let closeButton = "refine.closeButton"
        static let submitButton = "refine.submitButton"
    }

    enum LocalUpscale {
        static let scalePicker = "localUpscale.scalePicker"
        static let presetPicker = "localUpscale.presetPicker"
        static let denoisePicker = "localUpscale.denoisePicker"
        static let closeButton = "localUpscale.closeButton"
        static let submitButton = "localUpscale.submitButton"
        static let cancelButton = "localUpscale.cancelButton"
    }

    enum Inpaint {
        static let closeButton = "inpaint.closeButton"
        static let moreMenu = "inpaint.moreMenu"
        static let doneButton = "inpaint.doneButton"
        static let toolPicker = "inpaint.toolPicker"
    }

    enum VibeMask {
        static let closeButton = "vibeMask.closeButton"
        static let moreMenu = "vibeMask.moreMenu"
        static let doneButton = "vibeMask.doneButton"
        static let toolPicker = "vibeMask.toolPicker"
        static let cropToMaskToggle = "vibeMask.cropToMaskToggle"
    }

    enum Sketch {
        static let closeButton = "sketch.closeButton"
        static let modePicker = "sketch.modePicker"
        static let moreMenu = "sketch.moreMenu"
        static let doneButton = "sketch.doneButton"
    }

    enum Img2Prompt {
        static let templateMenu = "img2prompt.templateMenu"
        static let modelMenu = "img2prompt.modelMenu"
        static let retryButton = "img2prompt.retryButton"
        static let applyPrimaryButton = "img2prompt.applyPrimaryButton"
        static let replaceButton = "img2prompt.replaceButton"
        static let saveAsRecipeButton = "img2prompt.saveAsRecipeButton"
        static let copyButton = "img2prompt.copyButton"
    }
}
