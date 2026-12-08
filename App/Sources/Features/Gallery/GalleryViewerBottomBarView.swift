import SwiftUI

/// 大图浏览页底部悬浮操作栏：存在标签时上层展示可编辑 `#标签` 胶囊条，下层采用原生 Liquid Glass 胶囊操作条。
struct GalleryViewerBottomBarView: View {
    let item: GalleryItem
    let shareItem: GeneratedImageShareItem?
    var isSavingPhoto = false
    var isMetadataActive = false
    var canEditGalleryMetadata = true
    let onToggleFavorite: () -> Void
    let onSaveToPhotos: () -> Void
    let onEditTags: () -> Void
    let onRemoveTag: (String) -> Void
    let onShowMetadata: () -> Void
    let onApplySameStyle: () -> Void
    let onConfirmDelete: () -> Void

    @State private var saveBounceCount = 0
    @State private var isConfirmingDelete = false
    @Namespace private var glassNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var tagStripAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.22, extraBounce: 0)
    }

    var body: some View {
        VStack(spacing: 10) {
            if !item.customTags.isEmpty {
                tagStrip
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .scale(scale: 0.96, anchor: .bottom))
                    )
            }
            actionRail
                .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity)
        .animation(tagStripAnimation, value: item.customTags)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .environment(\.colorScheme, .dark)
        .onChange(of: item.id) { _, _ in
            isConfirmingDelete = false
        }
    }

    private var tagStrip: some View {
        ViewThatFits(in: .horizontal) {
            tagStripContent
            ScrollView(.horizontal) {
                tagStripContent
                    .padding(.horizontal, 4)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
        }
    }

    private var tagStripContent: some View {
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 6) {
                ForEach(item.customTags, id: \.self) { tag in
                    Button {
                        onEditTags()
                    } label: {
                        Text("#\(tag)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .contextMenu {
                        Button("移除此标签", systemImage: AppSymbols.delete, role: .destructive) {
                            onRemoveTag(tag)
                        }
                    }
                }
            }
        }
    }

    private var actionRail: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Group {
                    if let shareItem {
                        ShareLink(item: shareItem, preview: SharePreview("NovelNative")) {
                            Image(systemName: AppSymbols.share)
                                .font(.body.weight(.medium))
                                .foregroundStyle(.primary)
                                .frame(width: 44, height: 44)
                                .contentShape(.circle)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("分享")
                    } else {
                        Image(systemName: AppSymbols.share)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.tertiary)
                            .frame(width: 44, height: 44)
                    }
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .glassEffectID("viewer-share-action", in: glassNamespace)

                HStack(spacing: 2) {
                    Button(action: onToggleFavorite) {
                        Image(systemName: item.isFavorite ? AppSymbols.favoriteFilled : AppSymbols.favorite)
                            .font(.body.weight(.medium))
                            .foregroundStyle(
                                !canEditGalleryMetadata
                                    ? Color.secondary.opacity(0.45)
                                    : (item.isFavorite ? Color.red : Color.primary)
                            )
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(ViewerBarButtonStyle(reduceMotion: reduceMotion))
                    .disabled(!canEditGalleryMetadata)
                    .accessibilityLabel(item.isFavorite ? "取消收藏" : "收藏")

                    Button {
                        saveBounceCount += 1
                        onSaveToPhotos()
                    } label: {
                        Image(systemName: AppSymbols.save)
                            .font(.body.weight(.medium))
                            .symbolEffect(.bounce, value: saveBounceCount)
                            .foregroundStyle(isSavingPhoto ? Color.secondary : Color.primary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(ViewerBarButtonStyle(reduceMotion: reduceMotion))
                    .disabled(isSavingPhoto)
                    .accessibilityLabel("保存到相册")

                    Button(action: onEditTags) {
                        Image(systemName: AppSymbols.tag)
                            .font(.body.weight(.medium))
                            .foregroundStyle(
                                !canEditGalleryMetadata
                                    ? AnyShapeStyle(.tertiary)
                                    : (item.customTags.isEmpty ? AnyShapeStyle(.primary) : AnyShapeStyle(.tint))
                            )
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(ViewerBarButtonStyle(reduceMotion: reduceMotion))
                    .disabled(!canEditGalleryMetadata)
                    .accessibilityLabel("编辑标签")

                    Button(action: onShowMetadata) {
                        Image(systemName: AppSymbols.info)
                            .font(.body.weight(.medium))
                            .foregroundStyle(isMetadataActive ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(ViewerBarButtonStyle(reduceMotion: reduceMotion))
                    .accessibilityLabel("生成信息")
                    .accessibilityAddTraits(isMetadataActive ? .isSelected : [])

                    Button(action: onApplySameStyle) {
                        Image(systemName: AppSymbols.sparkles)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(ViewerBarButtonStyle(reduceMotion: reduceMotion))
                    .accessibilityLabel("同款生成")
                }
                .padding(.horizontal, 6)
                .glassEffect(.regular.interactive(), in: .capsule)
                .glassEffectID("viewer-primary-actions", in: glassNamespace)

                Button {
                    isConfirmingDelete = true
                } label: {
                    Image(systemName: AppSymbols.delete)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.red)
                        .frame(width: 44, height: 44)
                        .contentShape(.circle)
                }
                .buttonStyle(ViewerBarButtonStyle(reduceMotion: reduceMotion))
                .glassEffect(.regular.interactive(), in: .circle)
                .glassEffectID("viewer-delete-action", in: glassNamespace)
                .anchoredDestructiveActionSheet(
                    isPresented: $isConfirmingDelete,
                    title: String(localized: "删除这张作品？"),
                    confirmTitle: String(localized: "删除作品"),
                    overrideInterfaceStyle: .dark,
                    onConfirm: onConfirmDelete
                )
                .accessibilityLabel("删除作品")
            }
        }
    }
}

private struct ViewerBarButtonStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1.0 : (configuration.isPressed ? 0.88 : 1.0))
            .opacity(configuration.isPressed ? 0.72 : 1.0)
            .animation(
                reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.16),
                value: configuration.isPressed
            )
    }
}

#if DEBUG
    #Preview {
        let app = AppModel(dependencies: .preview())
        let sampleRecord = GalleryRecord(
            fileName: "preview.png",
            formatRawValue: "png",
            width: 832,
            height: 1216,
            modelIdentifier: "nai-diffusion-4-5-full",
            prompt: "1girl, silver hair",
            negativePrompt: "",
            isFavorite: true,
            customTags: ["夜景", "厚涂"],
            snapshotData: Data()
        )
        let sampleItem = GalleryItem(record: sampleRecord)
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            GalleryViewerBottomBarView(
                item: sampleItem,
                shareItem: app.gallery.shareItem(for: sampleItem),
                onToggleFavorite: {},
                onSaveToPhotos: {},
                onEditTags: {},
                onRemoveTag: { _ in },
                onShowMetadata: {},
                onApplySameStyle: {},
                onConfirmDelete: {}
            )
        }
    }
#endif
