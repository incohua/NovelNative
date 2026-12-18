import NovelCore
import SwiftUI
import Translation

struct RootView: View {
    @Bindable var app: AppModel
    @State private var tabTransitionCoordinator = TabSwitchTransitionCoordinator()
    @State private var pendingAfterPresetEditorDismiss: (() -> Void)?
    @State private var pendingImg2PromptOutcome:
        (outcome: Img2PromptSheetOutcome, origin: Img2PromptRequestContext.Origin)?
    @State private var deferredRootModalTask: Task<Void, Never>?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func minimizesTabBarOnScrollDown(for tab: AppTab) -> Bool {
        tab == .gallery
    }

    var body: some View {
        TabView(selection: $app.selectedTab) {
            Tab(value: AppTab.generate) {
                GenerateView(
                    model: app.generate,
                    gallery: app.gallery,
                    onSaveStylePreset: app.presentSaveStylePreset,
                    onPresentImg2Prompt: app.presentImg2Prompt(imageData:origin:isPreNormalized:),
                    onPresentLocalUpscale: app.presentLocalUpscaleFromGenerate
                )
                .background {
                    TabSwitchTransitionInstaller(coordinator: tabTransitionCoordinator)
                        .frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .toolbarVisibility(
                    app.generate.isPromptEditing ? .hidden : .automatic,
                    for: .tabBar
                )
            } label: {
                GenerateTabLabel(generate: app.generate)
            }

            Tab("图库", systemImage: AppSymbols.gallery, value: AppTab.gallery) {
                GalleryView(
                    model: app.gallery,
                    isActiveTab: app.selectedTab == .gallery,
                    supportsImg2Img: app.generate.supportsImg2ImgForActiveServer,
                    supportsImageTools: app.generate.supportsImageToolsForActiveServer,
                    onApplySameStyle: app.applySameStyleFromGallery,
                    onOpenRefine: app.openRefineFromGallery,
                    onOpenArtworkAction: app.openArtworkFromGallery,
                    onSaveStylePreset: app.presentSaveStylePreset,
                    onImg2Prompt: app.presentImg2Prompt(from:),
                    onLocalUpscale: app.presentLocalUpscale(from:)
                )
                .toolbarVisibility(
                    (app.gallery.isSelecting || app.gallery.isViewerPresented) ? .hidden : .automatic,
                    for: .tabBar
                )
            }

            Tab("配方", systemImage: AppSymbols.stylePreset, value: AppTab.recipe) {
                RecipeView(
                    model: app.generate,
                    onApplyAndGoToGenerate: app.applyStylePresetAndGoToGenerate,
                    onSelectionModeChanged: { isSelecting in
                        if app.isRecipeSelecting != isSelecting {
                            app.isRecipeSelecting = isSelecting
                        }
                    }
                )
                .toolbarVisibility(app.isRecipeSelecting ? .hidden : .automatic, for: .tabBar)
            }

            Tab("设置", systemImage: AppSymbols.settings, value: AppTab.settings) {
                SettingsView(model: app.settings)
            }
        }
        .tabViewStyle(.tabBarOnly)
        .tabBarMinimizeBehavior(Self.minimizesTabBarOnScrollDown(for: app.selectedTab) ? .onScrollDown : .never)
        .onAppear {
            app.onWillChangeTab = { [weak tabTransitionCoordinator] previous, next in
                tabTransitionCoordinator?.prepareProgrammaticTransition(from: previous, to: next)
            }
        }
        .task {
            if app.settings.supportsSubscriptionForActiveProfile,
                app.settings.subscription == nil,
                app.settings.hasConfiguredActiveToken
            {
                await app.settings.refreshSubscription(silent: true)
            }
        }
        .onChange(of: app.selectedTab) { previous, next in
            tabTransitionCoordinator.performTransition(
                from: previous,
                to: next,
                reduceMotion: reduceMotion
            )
        }
        .translationTask(app.settings.translation.applePackDownloadConfiguration) { @Sendable session in
            let generation = await app.settings.translation.beginApplePackPreparation()
            do {
                try await session.prepareTranslation()
            } catch is CancellationError {
                Log.network.debug("Apple 离线语言包准备任务已取消")
            } catch {
                Log.network.debug(
                    "Apple 离线语言包准备未完成: \(String(describing: type(of: error)), privacy: .public)"
                )
            }
            await app.settings.translation.finishApplePackPreparation(generation: generation)
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                guard app.settings.translation.applePackStatus != .installed else { return }
                Task {
                    await app.settings.translation.refreshApplePackStatus()
                }
            case .background:
                // 退入后台时立刻提交 5 秒撤销删除窗口与防抖参数落盘，防止被系统杀进程留下孤儿原图或丢失最近调参
                app.gallery.commitPendingDeletion()
                app.generate.commitPendingRecipeDeletion()
                app.generate.flushPendingParameterPersistence()
            default:
                break
            }
        }
        .sheet(isPresented: $app.isOnboardingPresented) {
            OnboardingView(model: app.settings, onFinish: app.dismissOnboarding)
        }
        .sheet(
            item: $app.activeRootModal,
            onDismiss: handlePostRootModalDismiss
        ) { modal in
            switch modal {
            case .stylePreset(let draft):
                StylePresetEditorSheet(
                    draft: draft,
                    context: app.stylePresetEditorContext,
                    onOpenLLMSettings: {
                        pendingAfterPresetEditorDismiss = {
                            app.openLLMSettings()
                        }
                    },
                    onOpenAIPromptSettings: {
                        pendingAfterPresetEditorDismiss = {
                            app.openAIPromptSettings()
                        }
                    },
                    onSave: app.saveStylePresetFromGallery
                )
            case .img2Prompt(let context):
                Img2PromptSheet(
                    context: context,
                    llm: app.settings.llm,
                    tagCatalog: app.generate.tagCatalog,
                    onSelectOutcome: { outcome in
                        pendingImg2PromptOutcome = (outcome, context.origin)
                    }
                )
            case .localUpscale(let session, let origin):
                LocalUpscaleSheet(model: session) { output in
                    app.handleLocalUpscaleCompleted(output, origin: origin)
                }
            }
        }
        .onDisappear {
            deferredRootModalTask?.cancel()
            deferredRootModalTask = nil
        }
        .sensoryFeedback(.success, trigger: app.localUpscaleCompletionFeedbackCount)
        .onOpenURL { url in
            app.handleIncomingFileURL(url)
        }
        .alert(
            "导入风格参考文件",
            isPresented: Binding(
                get: { app.pendingOpenedVibeDocument != nil },
                set: { isPresented in
                    if !isPresented {
                        app.pendingOpenedVibeDocument = nil
                    }
                }
            )
        ) {
            Button("加入当前参考图") {
                app.importPendingVibeToReferences()
            }
            Button("新建配方") {
                app.importPendingVibeAsNewRecipe()
            }
            Button("取消", role: .cancel) {
                app.pendingOpenedVibeDocument = nil
            }
        }
        .alert(
            "导入失败",
            isPresented: Binding(
                get: { app.incomingURLAlertMessage != nil },
                set: { isPresented in
                    if !isPresented {
                        app.incomingURLAlertMessage = nil
                    }
                }
            )
        ) {
            Button("好", role: .cancel) {
                app.incomingURLAlertMessage = nil
            }
        } message: {
            if let message = app.incomingURLAlertMessage {
                Text(message)
            }
        }
    }

    private func handlePostRootModalDismiss() {
        if let pending = pendingImg2PromptOutcome {
            pendingImg2PromptOutcome = nil
            if case .saveAsRecipe = pending.outcome {
                // 连续切换根级 Sheet 时等待 UIKit 真实退场完成，避免真机吞掉新 Sheet
                deferredRootModalTask?.cancel()
                deferredRootModalTask = ModalPresentationCoordinator.scheduleAfterDismissal {
                    guard app.activeRootModal == nil else { return }
                    app.handleImg2PromptOutcome(pending.outcome, origin: pending.origin)
                    deferredRootModalTask = nil
                }
                return
            }
            app.handleImg2PromptOutcome(pending.outcome, origin: pending.origin)
            return
        }
        if let action = pendingAfterPresetEditorDismiss {
            pendingAfterPresetEditorDismiss = nil
            deferredRootModalTask?.cancel()
            deferredRootModalTask = ModalPresentationCoordinator.scheduleAfterDismissal {
                action()
                deferredRootModalTask = nil
            }
        }
    }
}

/// 隔离「生成」Tab 图标对 `isGenerating` 与 `completionFeedbackCount` 的观察，
/// 避免每次生图开始与完成都触发整个 `RootView.body` 重算。
private struct GenerateTabLabel: View {
    let generate: GenerateModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func minimizesTabBarOnScrollDown(for tab: AppTab) -> Bool {
        tab == .gallery
    }

    var body: some View {
        Label {
            Text("生成")
        } icon: {
            Image(systemName: AppSymbols.sparkles)
                .symbolEffect(
                    .variableColor.iterative,
                    options: .repeating,
                    isActive: generate.isGenerating && !reduceMotion
                )
                .symbolEffect(
                    .bounce,
                    value: reduceMotion ? 0 : generate.completionFeedbackCount
                )
        }
    }
}

#if DEBUG
    #Preview {
        RootView(app: AppModel(dependencies: .preview()))
    }
#endif
