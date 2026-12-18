import NovelCore
import PhotosUI
import SwiftUI
import UIKit

/// 生成主页：画布态与独立提示词编辑态分层隔离，键盘弹出不再挤压或重排画布。
struct GenerateView: View {
    @Bindable var model: GenerateModel
    var gallery: GalleryModel?
    var onSaveStylePreset: ((GalleryRecord) -> Void)?
    var onPresentImg2Prompt: ((Data, Img2PromptRequestContext.Origin, Bool) -> Void)?
    var onPresentLocalUpscale: (() -> Void)?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var focusedField: PromptEditorField?
    @AccessibilityFocusState private var promptAccessibilityFocus: GeneratePromptSurfaceView.AccessibilityFocusTarget?
    @State private var mediaIntake = GenerateMediaIntakeCoordinator()
    @State private var lightboxRegistry = GenerateLightboxTransitionRegistry()
    @State private var lightboxBridge = GenerateLightboxSessionBridge()
    @State private var composerHeight: CGFloat = 100
    @State private var promptSurfaceContainerHeight: CGFloat = 0
    @State private var showsEditorToolbar = false
    @State private var isWorkbenchPresented = true
    @State private var activeWorkbenchPanel: GenerateWorkbenchPanel = .prompt
    @State private var parametersFocusSeedTrigger: UUID?
    @State private var parametersScrollCustomTrigger: UUID?
    @State private var editorToolbarTask: Task<Void, Never>?
    @State private var segmentResetTask: Task<Void, Never>?
    @State private var accessibilityFocusTask: Task<Void, Never>?
    @State private var pendingSaveStylePresetRecordAfterLightboxDismiss: GalleryRecord?
    @State private var pendingImg2PromptDataAfterLightboxDismiss: Data?
    @State private var pendingLocalUpscaleAfterLightboxDismiss = false
    @State private var pendingAfterActiveSheetDismiss: (() -> Void)?
    @State private var deferredModalTask: Task<Void, Never>?

    private var promptCardAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.38)
    }

    private var canvasOpacityAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .easeOut(duration: 0.18)
    }

    private var subtleControlAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.2)
    }

    private var workbenchAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.24)
    }

    private var isRegularLayout: Bool {
        horizontalSizeClass == .regular
    }

    private var isInspectorPresentedBinding: Binding<Bool> {
        Binding(
            get: { isRegularLayout && isWorkbenchPresented },
            set: { newValue in
                guard isRegularLayout else { return }
                if !newValue {
                    model.commitTagDraft()
                    model.cancelMagicPrompt()
                    focusedField = nil
                }
                isWorkbenchPresented = newValue
            }
        )
    }

    private var isShowingActionAlert: Binding<Bool> {
        Binding(
            get: { model.actionAlertMessage != nil && !model.isLightboxPresented },
            set: { isPresented in
                if !isPresented {
                    model.dismissActionAlert()
                }
            }
        )
    }

    var body: some View {
        NavigationStack {
            Group {
                if isRegularLayout {
                    GenerateStageView(
                        model: model,
                        gallery: gallery,
                        lightboxRegistry: lightboxRegistry,
                        onLocalUpscale: onPresentLocalUpscale,
                        onSaveStylePreset: saveCurrentStageAsStylePresetHandler,
                        onImg2Prompt: img2PromptStageImageHandler,
                        onActivateEmptyCanvas: activateRegularEmptyCanvas
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea(.keyboard, edges: .bottom)
                    .scrollEdgeEffectHidden(true, for: .all)
                } else {
                    compactLayout
                }
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                toolbarContent
            }
        }
        .inspector(isPresented: isInspectorPresentedBinding) {
            GenerateRegularWorkbenchView(
                model: model,
                activePanel: $activeWorkbenchPanel,
                parametersFocusSeedTrigger: $parametersFocusSeedTrigger,
                parametersScrollCustomTrigger: $parametersScrollCustomTrigger,
                focus: $focusedField,
                onTriggerMetadataImport: mediaIntake.triggerMetadataImport,
                onTriggerImg2Prompt: img2PromptImportHandler,
                onPasteFromClipboard: pasteIntoPromptOrImportClipboard,
                onRequestImg2Prompt: img2PromptPhotoRequestHandler,
                onOpenWorkbenchPanel: openWorkbenchPanel,
                onOpenSeedEditor: openRegularSeedEditor,
                onOpenCustomResolution: openRegularCustomResolution,
                onPrepareForGeneration: prepareForRegularGeneration,
                onTriggerGeneration: triggerRegularGeneration
            )
            .inspectorColumnWidth(min: 330, ideal: 360, max: 400)
        }
        .onAppear {
            if isRegularLayout {
                model.isPromptEditing = false
                showsEditorToolbar = false
            } else {
                showsEditorToolbar = model.isPromptEditing
            }
        }
        .onChange(of: horizontalSizeClass) { _, newSizeClass in
            if newSizeClass == .regular {
                cancelPendingPromptTasks()
                model.commitTagDraft()
                focusedField = nil
                showsEditorToolbar = false
                model.isPromptEditing = false
                if let currentSheet = model.activeSheet {
                    switch currentSheet {
                    case .parameters:
                        model.activeSheet = nil
                        openWorkbenchPanel(.parameters)
                    case .seedEditor:
                        model.activeSheet = nil
                        openRegularSeedEditor()
                    case .customResolution:
                        model.activeSheet = nil
                        openRegularCustomResolution()
                    case .stylePresets, .styleComparison:
                        model.activeSheet = nil
                        openWorkbenchPanel(.stylePresets)
                    case .multiCharacter, .references, .queue, .refine, .enhance:
                        break
                    }
                }
            }
        }
        .onChange(of: activeWorkbenchPanel) { _, newPanel in
            if newPanel != .prompt {
                model.commitTagDraft()
                model.cancelMagicPrompt()
                focusedField = nil
            }
        }
        .onDisappear {
            cancelPendingPromptTasks()
            mediaIntake.cancelPendingTasks()
        }
        .sensoryFeedback(.impact(weight: .light, intensity: 0.75), trigger: model.submitFeedbackCount)
        .sensoryFeedback(.success, trigger: model.completionFeedbackCount)
        .sensoryFeedback(.success, trigger: model.photoSaveSuccessFeedbackCount)
        .sensoryFeedback(.error, trigger: model.photoSaveErrorFeedbackCount)
        .sensoryFeedback(.success, trigger: mediaIntake.pasteFeedbackCount)
        .sheet(
            item: $model.activeSheet,
            onDismiss: handlePostActiveSheetDismiss
        ) { destination in
            sheetView(for: destination)
        }
        .sheet(
            item: $mediaIntake.importedMetadataPayload,
            onDismiss: { mediaIntake.handlePostImportDismiss(model: model) }
        ) { payload in
            ImportedMetadataSheet(
                payload: payload,
                supportsReferences: model.supportsReferenceImagesForActiveServer,
                supportsVibe: model.supportsVibeTransferForActiveContext,
                supportsPreciseReference: model.supportsDirectorReferencesForActiveContext,
                onApply: { metadata, includeArtistTags in
                    model.applyImportedMetadata(metadata, includeArtistTags: includeArtistTags)
                },
                onSaveAsRecipe: { selectedPayload, includeArtistTags in
                    mediaIntake.pendingPostImportAction = .saveRecipe(
                        StylePresetDraft.fromImportedMetadata(
                            selectedPayload.metadata,
                            coverImageData: selectedPayload.previewData,
                            includeArtistTagsWhenHasVibe: includeArtistTags
                        )
                    )
                },
                onUseAsReference: { data, mode, includeArtistTags in
                    mediaIntake.pendingPostImportAction = .openReference(
                        data,
                        mode,
                        sourcePrompt: payload.metadata.prompt,
                        includeArtistTags: includeArtistTags
                    )
                }
            )
        }
        .photosPicker(
            isPresented: $mediaIntake.isMetadataPhotoPickerPresented,
            selection: $mediaIntake.selectedMetadataPhotoItem,
            matching: .images
        )
        .onChange(of: mediaIntake.selectedMetadataPhotoItem) { _, newItem in
            guard let newItem else { return }
            mediaIntake.selectedMetadataPhotoItem = nil
            mediaIntake.importMediaFromPhotoItem(
                newItem,
                model: model,
                onPresentImg2Prompt: onPresentImg2Prompt
            )
        }
        .fileImporter(
            isPresented: $mediaIntake.isMetadataFileImporterPresented,
            allowedContentTypes: mediaIntake.fileImporterAllowedTypes
        ) { result in
            mediaIntake.handleMediaFileImportResult(
                result,
                model: model,
                onPresentImg2Prompt: onPresentImg2Prompt
            )
        }
        .background {
            GenerateLightboxPresenter(
                isPresented: $model.isLightboxPresented,
                registry: lightboxRegistry,
                bridge: lightboxBridge,
                onDismiss: handleLightboxDismiss
            ) {
                GenerateImageLightboxView(
                    model: model,
                    gallery: gallery,
                    lightboxBridge: lightboxBridge,
                    onSaveStylePreset: lightboxSaveStylePresetHandler,
                    onImg2Prompt: lightboxImg2PromptHandler,
                    onLocalUpscale: lightboxLocalUpscaleHandler
                )
            }
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        }
        .fullScreenCover(item: $model.activeInpaintSession) { session in
            InpaintCanvasView(model: model, sourceImageData: session.sourceImageData)
        }
        .fullScreenCover(item: $model.activeSketchSession) { session in
            SketchCanvasView(
                model: model,
                sourceImageData: session.sourceImageData,
                initialMode: session.initialMode
            )
        }
        .alert("提示", isPresented: isShowingActionAlert) {
            Button("好", role: .cancel) {
                model.dismissActionAlert()
            }
        } message: {
            if let message = model.actionAlertMessage {
                Text(message)
            }
        }
    }

    private var compactLayout: some View {
        ZStack {
            canvasLayer
                .ignoresSafeArea(.keyboard, edges: .bottom)
                .opacity(model.isPromptEditing ? 0 : 1)
                .animation(canvasOpacityAnimation, value: model.isPromptEditing)
                .allowsHitTesting(!model.isPromptEditing)
                .accessibilityHidden(model.isPromptEditing)

            promptSurfaceLayer
                .zIndex(model.isPromptEditing ? 1 : 0)
        }
        .animation(subtleControlAnimation, value: model.hasAnyFloatingAttachment)
    }

    private var canvasLayer: some View {
        VStack(spacing: 0) {
            GenerateStageView(
                model: model,
                gallery: gallery,
                lightboxRegistry: lightboxRegistry,
                onLocalUpscale: onPresentLocalUpscale,
                onSaveStylePreset: saveCurrentStageAsStylePresetHandler,
                onImg2Prompt: img2PromptStageImageHandler,
                onActivateEmptyCanvas: {
                    openPromptEditing(segment: .positive)
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if model.hasAnyFloatingAttachment {
                GenerateAttachmentRailView(model: model)
                    .frame(maxWidth: 640)
                    .padding(.bottom, 6)
                    .transition(.opacity)
            }

            Color.clear
                .frame(maxWidth: 640)
                .frame(height: composerHeight)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .scrollEdgeEffectHidden(true, for: .all)
    }

    /// 提示词卡片层：随键盘与底栏变化的安全区内，卡片贴底，展开时撑满可用高度。
    private var promptSurfaceLayer: some View {
        GeometryReader { proxy in
            GeneratePromptSurfaceView(
                model: model,
                focus: $focusedField,
                accessibilityFocus: $promptAccessibilityFocus,
                composerHeight: $composerHeight,
                expandedHeight: proxy.size.height - 16,
                onOpenPromptEditor: openPromptEditing,
                onTriggerMetadataImport: mediaIntake.triggerMetadataImport,
                onTriggerImg2Prompt: img2PromptImportHandler,
                onPasteFromClipboard: pasteIntoPromptOrImportClipboard,
                onRequestImg2Prompt: img2PromptPhotoRequestHandler,
                onFinish: finishPromptEditing,
                onSend: sendAndFinishEditing
            )
            .frame(maxWidth: 640)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if showsKeyboardAccessory {
                GenerateKeyboardAccessoryView(
                    model: model,
                    maxExpandedHeight: suggestionMaxExpandedHeight
                )
                .transition(.opacity.animation(.easeOut(duration: 0.1)))
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            promptSurfaceContainerHeight = height
        }
    }

    private var suggestionMaxExpandedHeight: CGFloat {
        guard promptSurfaceContainerHeight > 0 else { return 200 }
        let budget = promptSurfaceContainerHeight - 132
        return min(220, max(120, min(budget, (promptSurfaceContainerHeight * 0.45).rounded())))
    }

    private var showsKeyboardAccessory: Bool {
        model.isPromptEditing && (model.promptEditorMode == .text || focusedField == .draft)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if !isRegularLayout && showsEditorToolbar {
            ToolbarItem(placement: .topBarLeading) {
                GeneratePromptModeToggleButton(model: model)
            }

            ToolbarItem(placement: .principal) {
                GeneratePromptSegmentPicker(model: model)
                    .frame(width: 176)
            }

            ToolbarItem(placement: .confirmationAction) {
                Button("完成", action: finishPromptEditing)
                    .fontWeight(.semibold)
                    .accessibilityIdentifier(AccessibilityID.Generate.doneEditingButton)
            }
        } else {
            ToolbarItemGroup(placement: .topBarLeading) {
                GenerateServerMenu(model: model) { model.onOpenServerManagement?() }
                if isRegularLayout {
                    GenerateModelMenu(model: model)
                }
            }

            if !isRegularLayout {
                ToolbarItem(placement: .principal) {
                    GenerateModelMenu(model: model)
                }
            }

            let showsQueueStatus = model.isGenerating || model.queue.isActive
            let showsArtworkActions = model.hasCompletedArtwork && model.errorState == nil

            if showsQueueStatus {
                ToolbarItem(placement: .topBarTrailing) {
                    GenerateQueueStatusIndicatorView(
                        queue: model.queue,
                        style: .toolbar,
                        onTap: { model.activeSheet = .queue },
                        onStopCurrent: { model.stopCurrentGeneration() },
                        onStopAll: { model.stopGeneration() }
                    )
                }

                if showsArtworkActions || isRegularLayout {
                    ToolbarSpacer(.fixed, placement: .topBarTrailing)
                }
            }

            if showsArtworkActions {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    GenerateShareToolbarButton(model: model)

                    GenerateMoreActionsMenuButton(
                        model: model,
                        onOpenEnhance: { model.activeSheet = .enhance },
                        onOpenInpaint: { model.openInpaintSession() },
                        onOpenSketchCanvas: { model.openSketchCanvasForSelectedImage() },
                        onGenerateVariations: { model.generateVariationsForSelectedImage() },
                        onOpenRefine: { model.activeSheet = .refine },
                        onLocalUpscale: onPresentLocalUpscale,
                        onSaveStylePreset: saveCurrentStageAsStylePresetHandler,
                        onImg2Prompt: img2PromptStageImageHandler,
                        onSaveToPhotos: { Task { await model.saveSelectedImageToPhotos() } }
                    )
                }
            }

            if isRegularLayout {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(
                        isWorkbenchPresented ? "隐藏编辑栏" : "显示编辑栏",
                        systemImage: AppSymbols.sidebarRight,
                        action: toggleWorkbench
                    )
                    .labelStyle(.iconOnly)
                    .accessibilityIdentifier(AccessibilityID.Generate.workbenchToggleButton)
                }
            }
        }
    }

    @ViewBuilder
    private func sheetView(for destination: GenerateSheetDestination) -> some View {
        switch destination {
        case .parameters:
            GenerateParametersSheet(model: model, initialDetent: .medium)
        case .seedEditor:
            GenerateParametersSheet(
                model: model,
                initialDetent: .large,
                focusSeedOnAppear: true
            )
        case .customResolution:
            GenerateParametersSheet(
                model: model,
                initialDetent: .large,
                scrollToCustomDimensions: true
            )
        case .multiCharacter:
            MultiCharacterSheet(model: model)
        case .references:
            ReferenceImagesSheet(
                model: model,
                onRequestImg2Prompt: onPresentImg2Prompt != nil
                    ? { data in
                        pendingAfterActiveSheetDismiss = {
                            mediaIntake.presentNormalizedImg2Prompt(
                                from: data,
                                onPresentImg2Prompt: onPresentImg2Prompt
                            )
                        }
                    }
                    : nil
            )
        case .stylePresets:
            StylePresetPickerSheet(
                model: model,
                onSchedulePostSheetAction: { action in
                    pendingAfterActiveSheetDismiss = action
                }
            )
        case .styleComparison:
            StylePresetPickerSheet(
                model: model,
                initialComparisonMode: true,
                onSchedulePostSheetAction: { action in
                    pendingAfterActiveSheetDismiss = action
                }
            )
        case .queue:
            GenerateQueueSheet(model: model)
        case .refine:
            RefineToolsSheet(model: model)
        case .enhance:
            EnhanceSheet(model: model)
        }
    }

    private func toggleWorkbench() {
        if isWorkbenchPresented {
            model.commitTagDraft()
            model.cancelMagicPrompt()
            focusedField = nil
        }
        withAnimation(workbenchAnimation) {
            isWorkbenchPresented.toggle()
        }
    }

    private func openWorkbenchPanel(_ panel: GenerateWorkbenchPanel) {
        if !isWorkbenchPresented {
            withAnimation(workbenchAnimation) {
                isWorkbenchPresented = true
                activeWorkbenchPanel = panel
            }
        } else {
            activeWorkbenchPanel = panel
        }
    }

    private func activateRegularEmptyCanvas() {
        model.activePromptSegment = .positive
        openWorkbenchPanel(.prompt)
        focusedField = model.promptEditorMode == .tags ? .draft : .text
    }

    private func openRegularSeedEditor() {
        if model.seedMode == .random {
            model.lockSeed()
        }
        parametersFocusSeedTrigger = UUID()
        openWorkbenchPanel(.parameters)
    }

    private func openRegularCustomResolution() {
        if case .custom = model.params.resolution {
        } else {
            let dims = model.params.resolution.dimensions
            model.params.resolution = .custom(width: dims.width, height: dims.height)
        }
        parametersScrollCustomTrigger = UUID()
        openWorkbenchPanel(.parameters)
    }

    private func prepareForRegularGeneration() {
        model.commitTagDraft()
        focusedField = nil
    }

    private func triggerRegularGeneration() {
        prepareForRegularGeneration()
        model.startGeneration()
    }

    private func openPromptEditing(segment: PromptSegment) {
        cancelPendingPromptTasks()
        model.activePromptSegment = segment
        withAnimation(promptCardAnimation) {
            model.isPromptEditing = true
        }
        if reduceMotion {
            showsEditorToolbar = true
        } else {
            // 顶栏晚于卡片开始展开再换成编辑态按钮，避免顶栏抢先变化。
            editorToolbarTask = Task {
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled, model.isPromptEditing else { return }
                showsEditorToolbar = true
                editorToolbarTask = nil
            }
        }
        scheduleAccessibilityFocus(
            .editor,
            delayMilliseconds: reduceMotion ? 160 : 380,
            expectsEditing: true
        )
    }

    private func finishPromptEditing() {
        if isRegularLayout {
            model.commitTagDraft()
            focusedField = nil
            return
        }
        cancelPendingPromptTasks()
        // 没按回车的草稿也算输入，收起前先并入提示词，避免静默丢失。
        model.commitTagDraft()
        model.cancelMagicPrompt()
        model.clearMagicPromptUndo()
        focusedField = nil
        showsEditorToolbar = false
        withAnimation(promptCardAnimation) {
            model.isPromptEditing = false
        }
        // 等编辑内容淡出后再把分段复位，避免淡出途中闪一下正向文本。
        segmentResetTask = Task {
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 160 : 400))
            guard !Task.isCancelled, !model.isPromptEditing else { return }
            model.activePromptSegment = .positive
            segmentResetTask = nil
        }
        scheduleAccessibilityFocus(
            .composer,
            delayMilliseconds: reduceMotion ? 160 : 340,
            expectsEditing: false
        )
    }

    private func scheduleAccessibilityFocus(
        _ target: GeneratePromptSurfaceView.AccessibilityFocusTarget,
        delayMilliseconds: Int,
        expectsEditing: Bool
    ) {
        accessibilityFocusTask?.cancel()
        accessibilityFocusTask = Task {
            try? await Task.sleep(for: .milliseconds(delayMilliseconds))
            guard !Task.isCancelled, model.isPromptEditing == expectsEditing else { return }
            promptAccessibilityFocus = target
            accessibilityFocusTask = nil
        }
    }

    private func cancelPendingPromptTasks() {
        editorToolbarTask?.cancel()
        editorToolbarTask = nil
        segmentResetTask?.cancel()
        segmentResetTask = nil
        accessibilityFocusTask?.cancel()
        accessibilityFocusTask = nil
        deferredModalTask?.cancel()
        deferredModalTask = nil
    }

    private var img2PromptImportHandler: ((MetadataImportSource) -> Void)? {
        guard onPresentImg2Prompt != nil else { return nil }
        return { source in
            mediaIntake.triggerImg2PromptImport(source)
        }
    }

    private var img2PromptPhotoRequestHandler: (() -> Void)? {
        guard onPresentImg2Prompt != nil else { return nil }
        return {
            mediaIntake.triggerImg2PromptImport(.photoLibrary)
        }
    }

    private var img2PromptStageImageHandler: (() -> Void)? {
        guard onPresentImg2Prompt != nil else { return nil }
        return {
            guard let imageData = model.phase.selectedImage?.data, !imageData.isEmpty else { return }
            mediaIntake.presentNormalizedImg2Prompt(
                from: imageData,
                onPresentImg2Prompt: onPresentImg2Prompt
            )
        }
    }

    private func pasteIntoPromptOrImportClipboard() {
        mediaIntake.pasteIntoPromptOrImportClipboard(
            model: model,
            onFinishPromptEditing: finishPromptEditing
        )
    }

    private func handlePostActiveSheetDismiss() {
        guard let action = pendingAfterActiveSheetDismiss else { return }
        pendingAfterActiveSheetDismiss = nil
        deferredModalTask?.cancel()
        deferredModalTask = ModalPresentationCoordinator.scheduleAfterDismissal {
            action()
            deferredModalTask = nil
        }
    }

    private var lightboxSaveStylePresetHandler: ((GalleryRecord) -> Void)? {
        guard onSaveStylePreset != nil else { return nil }
        return { record in
            pendingSaveStylePresetRecordAfterLightboxDismiss = record
        }
    }

    private var lightboxImg2PromptHandler: ((Data) -> Void)? {
        guard onPresentImg2Prompt != nil else { return nil }
        return { data in
            pendingImg2PromptDataAfterLightboxDismiss = data
        }
    }

    private var lightboxLocalUpscaleHandler: (() -> Void)? {
        guard onPresentLocalUpscale != nil else { return nil }
        return {
            pendingLocalUpscaleAfterLightboxDismiss = true
        }
    }

    private func handleLightboxDismiss() {
        let saveRecord = pendingSaveStylePresetRecordAfterLightboxDismiss
        pendingSaveStylePresetRecordAfterLightboxDismiss = nil
        let img2PromptData = pendingImg2PromptDataAfterLightboxDismiss
        pendingImg2PromptDataAfterLightboxDismiss = nil
        let openLocalUpscale = pendingLocalUpscaleAfterLightboxDismiss
        pendingLocalUpscaleAfterLightboxDismiss = false

        deferredModalTask?.cancel()
        deferredModalTask = ModalPresentationCoordinator.scheduleAfterDismissal {
            model.performPendingPostLightboxAction()
            if let saveRecord {
                onSaveStylePreset?(saveRecord)
            }
            if let img2PromptData {
                mediaIntake.presentNormalizedImg2Prompt(
                    from: img2PromptData,
                    onPresentImg2Prompt: onPresentImg2Prompt
                )
            }
            if openLocalUpscale {
                onPresentLocalUpscale?()
            }
            deferredModalTask = nil
        }
    }

    private func sendAndFinishEditing() {
        finishPromptEditing()
        model.startGeneration()
    }

    private var saveCurrentStageAsStylePresetHandler: (() -> Void)? {
        guard onSaveStylePreset != nil else { return nil }
        return {
            let images = model.phase.availableImages
            guard !images.isEmpty else { return }
            let safeIndex = min(max(model.phase.selectedPageIndex, 0), images.count - 1)
            let current = images[safeIndex]
            if let gallery, let matched = GenerateImageLightboxView.matchGalleryRecord(for: current, in: gallery) {
                onSaveStylePreset?(matched)
                return
            }
            let fallback = GenerateImageLightboxView.makeFallbackRecordAndSnapshot(
                for: current,
                at: safeIndex,
                model: model
            )
            onSaveStylePreset?(fallback.record)
        }
    }
}

#if DEBUG
    #Preview {
        GenerateView(model: GenerateModel.preview())
    }
#endif
