import Foundation
import NovelCore
import Testing
import UIKit
import UniformTypeIdentifiers

@testable import NovelNative

@MainActor
struct GenerateMediaIntakeCoordinatorTests {
    @Test("触发导入与看图反推分别切换 Picker 意图与允许的 UTType")
    func triggersPickerIntentsAndAllowedTypes() {
        let coordinator = GenerateMediaIntakeCoordinator()

        coordinator.triggerMetadataImport(.photoLibrary)
        #expect(coordinator.activeMediaPickerIntent == .generateIntake)
        #expect(coordinator.isMetadataPhotoPickerPresented)
        #expect(!coordinator.isMetadataFileImporterPresented)
        #expect(coordinator.fileImporterAllowedTypes == NovelUTTypes.recipeImportTypes)

        coordinator.isMetadataPhotoPickerPresented = false
        coordinator.triggerImg2PromptImport(.files)
        #expect(coordinator.activeMediaPickerIntent == .img2Prompt)
        #expect(coordinator.isMetadataFileImporterPresented)
        #expect(coordinator.fileImporterAllowedTypes == [.image])
    }

    @Test("剪贴板纯文本粘贴追加至当前提示词并递增触觉计数，空剪贴板弹出提示")
    func pastesTextOrAlertsWhenEmpty() {
        let settings = TestModelFactory.makeSettingsModel()
        let model = TestModelFactory.makeGenerateModel(settings: settings)
        let coordinator = GenerateMediaIntakeCoordinator()
        var finishCalls = 0

        coordinator.pasteClipboardContent(
            clipboardString: nil,
            clipboardImageData: nil,
            model: model,
            onFinishPromptEditing: { finishCalls += 1 }
        )
        #expect(coordinator.pasteFeedbackCount == 0)
        #expect(model.actionAlertMessage != nil)
        #expect(finishCalls == 0)

        model.dismissActionAlert()
        model.positivePrompt = "1girl"
        coordinator.pasteClipboardContent(
            clipboardString: "silver hair, moonlit night",
            clipboardImageData: nil,
            model: model,
            onFinishPromptEditing: { finishCalls += 1 }
        )
        #expect(model.positivePrompt == "1girl, silver hair, moonlit night")
        #expect(coordinator.pasteFeedbackCount == 1)
        #expect(model.actionAlertMessage == nil)
    }

    @Test("导入结果四路分流与弹窗关闭后衔接动作正确触发")
    func routesIntakeOutcomesAndPostImportActions() throws {
        let settings = TestModelFactory.makeSettingsModel()
        let model = TestModelFactory.makeGenerateModel(settings: settings)
        let coordinator = GenerateMediaIntakeCoordinator()
        let samplePNG = makeTinyPNG()

        var capturedRecipeDraft: StylePresetDraft?
        model.onSaveImportedAsRecipe = { draft in
            capturedRecipeDraft = draft
        }

        // 1. 普通图片：暂存至参考图并打开参考图面板
        coordinator.routeGenerateIntakeOutcome(.plainImage(normalizedData: samplePNG), model: model)
        #expect(model.activeSheet == .references)
        #expect(model.referenceDraft.vibeItems.count == 1 || model.referenceDraft.preciseItems.count == 1)

        // 2. 含元数据原图：打开元数据审阅面板，并衔接关闭后保存配方动作
        let metadata = NovelImageMetadata(
            source: .pngTextChunk,
            model: .v5Full,
            prompt: "1girl, neon",
            negativePrompt: ""
        )
        coordinator.routeGenerateIntakeOutcome(
            .imageWithMetadata(metadata, normalizedData: samplePNG),
            model: model
        )
        #expect(coordinator.importedMetadataPayload?.metadata.prompt == "1girl, neon")

        let expectedDraft = StylePresetDraft.fromImportedMetadata(metadata, coverImageData: samplePNG)
        coordinator.pendingPostImportAction = .saveRecipe(expectedDraft)
        coordinator.handlePostImportDismiss(model: model)
        #expect(coordinator.pendingPostImportAction == nil)
        #expect(capturedRecipeDraft?.positivePrompt == expectedDraft.positivePrompt)
    }

    @Test("waitForSystemPickerDismissal 会等到系统选择器关闭后才继续执行")
    func waitsUntilSystemPickerDismisses() async {
        let coordinator = GenerateMediaIntakeCoordinator(settleDuration: .milliseconds(20))
        coordinator.isMetadataPhotoPickerPresented = true

        let dismissTask = Task {
            try? await Task.sleep(for: .milliseconds(50))
            coordinator.isMetadataPhotoPickerPresented = false
        }

        let startedAt = ContinuousClock.now
        await coordinator.waitForSystemPickerDismissal(since: startedAt)
        await dismissTask.value
        #expect(!coordinator.isMetadataPhotoPickerPresented)
    }

    private func makeTinyPNG() -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16))
        return renderer.pngData { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
    }
}
