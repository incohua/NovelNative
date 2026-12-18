import NovelCore
import SwiftUI

/// 双配方对比画布视图：支持生成中双槽实时显现、完成后「并排 / 滑杆」对比切换，以及一键合成并排对比图保存/分享。
struct RecipeComparisonStageView: View {
    @Bindable var model: GenerateModel
    let result: RecipeComparisonResult
    let lightboxRegistry: GenerateLightboxTransitionRegistry
    let onOpenLightboxAtIndex: (Int) -> Void

    @State private var splitRatio: CGFloat = 0.5
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var modeAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.24)
    }

    private var singleAspectRatio: CGFloat {
        let dims =
            model.completedImageDimensions.first
            ?? DataImageView.pixelDimensions(from: result.sideA.image.data)
            ?? model.params.resolution.dimensions
        guard dims.height > 0 else { return 2.0 / 3.0 }
        return CGFloat(dims.width) / CGFloat(dims.height)
    }

    var body: some View {
        VStack(spacing: 10) {
            controlHeader

            Group {
                switch model.comparisonDisplayMode {
                case .sideBySide:
                    sideBySideCanvas
                        .transition(.opacity)
                case .slider:
                    sliderCanvas
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(modeAnimation, value: model.comparisonDisplayMode)
        }
        .frame(maxWidth: horizontalSizeClass == .regular ? .infinity : 580, maxHeight: .infinity)
    }

    private var controlHeader: some View {
        HStack(spacing: 10) {
            Picker("对比方式", selection: $model.comparisonDisplayMode) {
                Text("并排").tag(RecipeComparisonDisplayMode.sideBySide)
                Text("滑杆").tag(RecipeComparisonDisplayMode.slider)
            }
            .pickerStyle(.segmented)
            .frame(width: 132)
            .accessibilityIdentifier(AccessibilityID.Generate.comparisonModePicker)

            Spacer(minLength: 8)

            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    Button {
                        Task {
                            await model.saveComparisonCompositeToPhotos(result)
                        }
                    } label: {
                        Group {
                            if model.isSavingComparisonComposite {
                                ProgressView()
                                    .controlSize(.mini)
                            } else {
                                Image(systemName: AppSymbols.save)
                                    .font(.subheadline.weight(.semibold))
                            }
                        }
                        .foregroundStyle(.primary)
                        .frame(width: 36, height: 36)
                        .contentShape(.rect.inset(by: -4))
                        .glassEffect(
                            model.isSavingComparisonComposite ? .regular : .regular.interactive(),
                            in: .circle
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isSavingComparisonComposite)
                    .accessibilityLabel("保存合成对比图")
                    .accessibilityIdentifier(AccessibilityID.Generate.comparisonSaveCompositeButton)

                    ShareLink(
                        item: RecipeComparisonShareItem(result: result),
                        preview: SharePreview("\(result.sideA.presetName) vs \(result.sideB.presetName)")
                    ) {
                        Image(systemName: AppSymbols.share)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 36, height: 36)
                            .contentShape(.rect.inset(by: -4))
                            .glassEffect(.regular.interactive(), in: .circle)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("分享合成对比图")
                    .accessibilityIdentifier(AccessibilityID.Generate.comparisonShareCompositeButton)
                }
            }
        }
    }

    private var sideBySideCanvas: some View {
        HStack(spacing: 8) {
            sideCard(side: result.sideA, index: 0)
            sideCard(side: result.sideB, index: 1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func sideCard(side: RecipeComparisonSide, index: Int) -> some View {
        ZStack(alignment: .topLeading) {
            DataImageView(
                data: side.image.data,
                contentMode: .fit,
                maxPixelSize: GalleryImagePipeline.defaultFullImageMaxPixelSize
            )
            .clipShape(.rect(cornerRadius: 16, style: .continuous))
            .contentShape(.rect)
            .onTapGesture {
                onOpenLightboxAtIndex(index)
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("\(side.slotLabel)，\(side.presetName)")
            .accessibilityHint("轻点全屏放大查看")

            slotBadge("\(side.slotLabel) · \(side.presetName)")
                .padding(8)
        }
        .aspectRatio(singleAspectRatio, contentMode: .fit)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZoomTransitionSourceAnchor(
                key: GenerateLightboxTransitionRegistry.comparisonSlotKey(for: index),
                registry: lightboxRegistry
            )
        }
    }

    private var sliderCanvas: some View {
        RecipeComparisonSliderView(
            sideAData: result.sideA.image.data,
            sideBData: result.sideB.image.data,
            sideALabel: "\(result.sideA.slotLabel) · \(result.sideA.presetName)",
            sideBLabel: "\(result.sideB.slotLabel) · \(result.sideB.presetName)",
            sideAPresetName: result.sideA.presetName,
            sideBPresetName: result.sideB.presetName,
            splitRatio: $splitRatio
        )
        .aspectRatio(singleAspectRatio, contentMode: .fit)
        .clipShape(.rect(cornerRadius: 22, style: .continuous))
        .background {
            ZoomTransitionSourceAnchor(
                key: GenerateLightboxTransitionRegistry.singleStageKey,
                registry: lightboxRegistry
            )
        }
    }

    private func slotBadge(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.black.opacity(0.55), in: .capsule)
            .allowsHitTesting(false)
    }
}

/// 双配方并发生成进行中的左右双槽加载视图（先完成的一侧立刻清晰显现，另一侧持续云雾加载）。
struct RecipeComparisonLoadingStageView: View {
    let progress: ComparisonGenerationProgress
    let aspectRatio: Double
    let expectedSteps: Int

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            loadingSlot(label: "A · \(progress.recipeAName)", image: progress.imageA, id: "compare-slot-a")
            loadingSlot(label: "B · \(progress.recipeBName)", image: progress.imageB, id: "compare-slot-b")
        }
        .frame(maxWidth: horizontalSizeClass == .regular ? .infinity : 580, maxHeight: .infinity)
    }

    private func loadingSlot(label: String, image: GeneratedImage?, id: String) -> some View {
        ZStack(alignment: .topLeading) {
            ZStack {
                if let image {
                    DataImageView(
                        data: image.data,
                        contentMode: .fit,
                        maxPixelSize: GalleryImagePipeline.defaultFullImageMaxPixelSize
                    )
                    .transition(.opacity)
                } else {
                    GenerateCloudAnimationView(
                        previewData: nil,
                        completedSteps: 0,
                        totalSteps: expectedSteps,
                        isCompleting: false,
                        isQueued: false
                    )
                    .id(id)
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.36), value: image != nil)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(.rect(cornerRadius: 16, style: .continuous))

            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.black.opacity(0.55), in: .capsule)
                .padding(8)
                .allowsHitTesting(false)
        }
        .aspectRatio(aspectRatio, contentMode: .fit)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
