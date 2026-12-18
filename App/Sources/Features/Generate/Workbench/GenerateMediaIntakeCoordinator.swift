import Foundation
import NovelCore
import Observation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 生成页外部媒体导入、剪贴板识别与看图反推预处理协调器：
/// 将相册选图、安全作用域文件导入、系统选择器退场防吞弹等待与剪贴板多类型分流从 `GenerateView` 剥离，
/// 保持视图层纯粹声明式，同时支持无 UIKit 弹窗依赖的单元测试。
@MainActor
@Observable
final class GenerateMediaIntakeCoordinator {
    enum PendingPostImportAction: Equatable {
        case saveRecipe(StylePresetDraft)
        case openReference(Data, ReferenceMode, sourcePrompt: String?, includeArtistTags: Bool)
    }

    enum MediaPickerIntent: Equatable {
        case generateIntake
        case img2Prompt
    }

    var activeMediaPickerIntent: MediaPickerIntent = .generateIntake
    var isMetadataPhotoPickerPresented = false
    var selectedMetadataPhotoItem: PhotosPickerItem?
    var isMetadataFileImporterPresented = false
    var importedMetadataPayload: ImportedImageMetadataPayload?
    var pendingPostImportAction: PendingPostImportAction?
    private(set) var pasteFeedbackCount = 0

    @ObservationIgnored private var metadataImportTask: Task<Void, Never>?
    @ObservationIgnored private let settleDuration: Duration

    init(settleDuration: Duration = .milliseconds(320)) {
        self.settleDuration = settleDuration
    }

    var fileImporterAllowedTypes: [UTType] {
        activeMediaPickerIntent == .img2Prompt
            ? [.image]
            : NovelUTTypes.recipeImportTypes
    }

    func triggerMetadataImport(_ source: MetadataImportSource) {
        activeMediaPickerIntent = .generateIntake
        presentSystemPicker(for: source)
    }

    func triggerImg2PromptImport(_ source: MetadataImportSource) {
        activeMediaPickerIntent = .img2Prompt
        presentSystemPicker(for: source)
    }

    private func presentSystemPicker(for source: MetadataImportSource) {
        switch source {
        case .photoLibrary:
            isMetadataPhotoPickerPresented = true
        case .files:
            isMetadataFileImporterPresented = true
        }
    }

    func cancelPendingTasks() {
        metadataImportTask?.cancel()
        metadataImportTask = nil
    }

    func presentNormalizedImg2Prompt(
        from rawData: Data,
        onPresentImg2Prompt: ((Data, Img2PromptRequestContext.Origin, Bool) -> Void)?
    ) {
        guard !rawData.isEmpty else { return }
        metadataImportTask?.cancel()
        metadataImportTask = Task { [weak self] in
            let normalized = await ReferenceImageNormalizer.normalizePickedImageData(
                rawData,
                maxPixelDimension: Img2PromptModel.maxImagePixelDimension
            )
            guard !Task.isCancelled else { return }
            if let normalized, !normalized.isEmpty {
                onPresentImg2Prompt?(normalized, .generate, true)
            } else {
                onPresentImg2Prompt?(rawData, .generate, false)
            }
            self?.metadataImportTask = nil
        }
    }

    /// 等待系统相册/文件选择器完成退场动画后再呈现后续面板，避免真机 UIKit 退场窗口内吞弹。
    func waitForSystemPickerDismissal(since startedAt: ContinuousClock.Instant) async {
        while isMetadataPhotoPickerPresented || isMetadataFileImporterPresented {
            if Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(25))
        }
        await ModalPresentationCoordinator.waitUntilReadyToPresent(maxWait: max(settleDuration, .milliseconds(500)))
        guard !Task.isCancelled else { return }
        if settleDuration > .zero {
            let elapsed = ContinuousClock.now - startedAt
            let minimumFloor = min(settleDuration, .milliseconds(120))
            if elapsed < minimumFloor {
                try? await Task.sleep(for: minimumFloor - elapsed)
            }
        }
    }

    func importMediaFromPhotoItem(
        _ item: PhotosPickerItem,
        model: GenerateModel,
        onPresentImg2Prompt: ((Data, Img2PromptRequestContext.Origin, Bool) -> Void)?
    ) {
        let intent = activeMediaPickerIntent
        let startedAt = ContinuousClock.now
        metadataImportTask?.cancel()
        metadataImportTask = Task { [weak self] in
            guard let self else { return }
            do {
                guard let rawData = try await item.loadTransferable(type: Data.self), !rawData.isEmpty else {
                    guard !Task.isCancelled else { return }
                    model.presentActionAlert(String(localized: "无法读取所选图片文件"))
                    return
                }
                guard !Task.isCancelled else { return }
                await self.processLoadedImageData(
                    rawData,
                    intent: intent,
                    startedAt: startedAt,
                    model: model,
                    onPresentImg2Prompt: onPresentImg2Prompt
                )
            } catch {
                guard !Task.isCancelled else { return }
                model.presentActionAlert(String(localized: "无法读取所选图片文件"))
            }
        }
    }

    func processLoadedImageData(
        _ rawData: Data,
        intent: MediaPickerIntent,
        startedAt: ContinuousClock.Instant,
        model: GenerateModel,
        onPresentImg2Prompt: ((Data, Img2PromptRequestContext.Origin, Bool) -> Void)?
    ) async {
        do throws(ImageMetadataImportLoader.GenerateIntakeError) {
            switch intent {
            case .img2Prompt:
                guard
                    let normalizedData = await ReferenceImageNormalizer.normalizePickedImageData(
                        rawData,
                        maxPixelDimension: Img2PromptModel.maxImagePixelDimension
                    ),
                    !normalizedData.isEmpty
                else {
                    guard !Task.isCancelled else { return }
                    model.presentActionAlert(String(localized: "无法读取或转换所选图片文件"))
                    return
                }
                await waitForSystemPickerDismissal(since: startedAt)
                guard !Task.isCancelled else { return }
                onPresentImg2Prompt?(normalizedData, .generate, true)
            case .generateIntake:
                let outcome = try await ImageMetadataImportLoader.loadForGenerateIntake(from: rawData)
                guard !Task.isCancelled else { return }
                await waitForSystemPickerDismissal(since: startedAt)
                guard !Task.isCancelled else { return }
                routeGenerateIntakeOutcome(outcome, model: model)
            }
        } catch {
            guard !Task.isCancelled else { return }
            model.presentActionAlert(ImageMetadataImportLoader.userFacingMessage(for: error))
        }
    }

    func handleMediaFileImportResult(
        _ result: Result<URL, any Error>,
        model: GenerateModel,
        onPresentImg2Prompt: ((Data, Img2PromptRequestContext.Origin, Bool) -> Void)?
    ) {
        let intent = activeMediaPickerIntent
        let startedAt = ContinuousClock.now
        switch result {
        case .success(let url):
            metadataImportTask?.cancel()
            metadataImportTask = Task { [weak self] in
                guard let self else { return }
                do throws(ImageMetadataImportLoader.GenerateIntakeError) {
                    switch intent {
                    case .img2Prompt:
                        let rawData = try await ImageMetadataImportLoader.loadRawImageData(
                            fromSecurityScopedURL: url
                        )
                        guard !Task.isCancelled else { return }
                        guard
                            let normalizedData = await ReferenceImageNormalizer.normalizePickedImageData(
                                rawData,
                                maxPixelDimension: Img2PromptModel.maxImagePixelDimension
                            ),
                            !normalizedData.isEmpty
                        else {
                            guard !Task.isCancelled else { return }
                            model.presentActionAlert(String(localized: "无法读取或转换所选图片文件"))
                            return
                        }
                        await self.waitForSystemPickerDismissal(since: startedAt)
                        guard !Task.isCancelled else { return }
                        onPresentImg2Prompt?(normalizedData, .generate, true)
                    case .generateIntake:
                        let outcome = try await ImageMetadataImportLoader.loadForGenerateIntake(
                            fromSecurityScopedURL: url
                        )
                        guard !Task.isCancelled else { return }
                        await self.waitForSystemPickerDismissal(since: startedAt)
                        guard !Task.isCancelled else { return }
                        self.routeGenerateIntakeOutcome(outcome, model: model)
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    model.presentActionAlert(ImageMetadataImportLoader.userFacingMessage(for: error))
                }
            }
        case .failure:
            model.presentActionAlert(String(localized: "无法打开所选文件"))
        }
    }

    func routeGenerateIntakeOutcome(
        _ outcome: ImageMetadataImportLoader.GenerateIntakeResult,
        model: GenerateModel
    ) {
        switch outcome {
        case .recipeCard(let payload):
            model.onSaveImportedAsRecipe?(StylePresetDraft.fromRecipeCardPayload(payload))
        case .vibeDocument(let document):
            model.importVibeDocumentToReferences(document)
            model.activeSheet = .references
        case .imageWithMetadata(let metadata, let normalizedData):
            importedMetadataPayload = ImportedImageMetadataPayload(
                previewData: normalizedData,
                metadata: metadata
            )
        case .plainImage(let normalizedData):
            model.stagePickedReferenceImage(normalizedData)
        }
    }

    func pasteIntoPromptOrImportClipboard(
        model: GenerateModel,
        onFinishPromptEditing: @escaping () -> Void
    ) {
        let clipboardString = UIPasteboard.general.string
        let clipboardImageData = ImageMetadataImportLoader.extractPasteboardImageData()
        pasteClipboardContent(
            clipboardString: clipboardString,
            clipboardImageData: clipboardImageData,
            model: model,
            onFinishPromptEditing: onFinishPromptEditing
        )
    }

    /// 剪贴板文本/图片分流核心入口（不直接读 `UIPasteboard.general`，供单测直接注入内容验证）。
    func pasteClipboardContent(
        clipboardString: String?,
        clipboardImageData: Data?,
        model: GenerateModel,
        onFinishPromptEditing: @escaping () -> Void
    ) {
        if let rawImageData = clipboardImageData {
            metadataImportTask?.cancel()
            metadataImportTask = Task { [weak self] in
                guard let self else { return }
                await self.handleClipboardImageData(
                    rawImageData,
                    fallbackString: clipboardString,
                    model: model,
                    onFinishPromptEditing: onFinishPromptEditing
                )
            }
            return
        }

        if let clipboardString, model.pastePromptText(clipboardString) {
            pasteFeedbackCount += 1
        } else {
            model.presentActionAlert(String(localized: "剪贴板中没有可粘贴的提示词或原图"))
        }
    }

    func handleClipboardImageData(
        _ rawImageData: Data,
        fallbackString: String?,
        model: GenerateModel,
        onFinishPromptEditing: () -> Void
    ) async {
        do throws(ImageMetadataImportLoader.GenerateIntakeError) {
            let outcome = try await ImageMetadataImportLoader.loadForGenerateIntake(from: rawImageData)
            guard !Task.isCancelled else { return }
            switch outcome {
            case .imageWithMetadata(let metadata, let normalizedData):
                pasteFeedbackCount += 1
                onFinishPromptEditing()
                importedMetadataPayload = ImportedImageMetadataPayload(
                    previewData: normalizedData,
                    metadata: metadata
                )
            case .recipeCard(let payload):
                pasteFeedbackCount += 1
                onFinishPromptEditing()
                model.onSaveImportedAsRecipe?(StylePresetDraft.fromRecipeCardPayload(payload))
            case .vibeDocument(let document):
                pasteFeedbackCount += 1
                onFinishPromptEditing()
                model.importVibeDocumentToReferences(document)
                model.activeSheet = .references
            case .plainImage(let normalizedData):
                if let fallbackString, model.pastePromptText(fallbackString) {
                    pasteFeedbackCount += 1
                } else {
                    pasteFeedbackCount += 1
                    onFinishPromptEditing()
                    model.stagePickedReferenceImage(normalizedData)
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            if let fallbackString, model.pastePromptText(fallbackString) {
                pasteFeedbackCount += 1
            } else {
                model.presentActionAlert(ImageMetadataImportLoader.userFacingMessage(for: error))
            }
        }
    }

    func handlePostImportDismiss(model: GenerateModel) {
        guard let action = pendingPostImportAction else { return }
        pendingPostImportAction = nil
        let performAction: @MainActor () -> Void = {
            switch action {
            case .saveRecipe(let draft):
                model.onSaveImportedAsRecipe?(draft)
            case .openReference(let data, let mode, let sourcePrompt, let includeArtistTags):
                model.replicateStyleFromReferenceImage(
                    data,
                    mode: mode,
                    sourcePrompt: sourcePrompt,
                    includeArtistTags: includeArtistTags
                )
            }
        }
        if ModalPresentationCoordinator.activeTransitioningPresentedViewController() != nil {
            metadataImportTask?.cancel()
            metadataImportTask = ModalPresentationCoordinator.scheduleAfterDismissal { [weak self] in
                performAction()
                self?.metadataImportTask = nil
            }
        } else {
            performAction()
        }
    }
}
