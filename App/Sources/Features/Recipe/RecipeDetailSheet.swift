import NovelCore
import SwiftUI
import UIKit

/// 配方半屏悬浮详情面板（对齐 Apple HIG `sheets.md` 与全应用原生 `Form` + `.safeAreaBar` 底部胶囊栏范式）：
/// 顶部干净呈现封面、配方名与一行状态摘要，正文以可扫读标签胶囊呈现画风/负向词与参考图，
/// 底部安全区统一承载「编辑 + 应用并去生成」双胶囊主操作条。
struct RecipeDetailSheet: View {
    private enum CopyTarget: Hashable {
        case positive
        case negative
    }

    let preset: StylePreset
    let isActive: Bool
    let galleryImageFiles: any GalleryImageFileStore
    let recipeImageFiles: any GalleryImageFileStore
    let onApplyAndGoToGenerate: () -> Void
    let onToggleActive: () -> Void
    let onEdit: () -> Void
    let onToggleFavorite: () -> Void
    let onToggleArchive: () -> Void
    let onDuplicate: () -> Void
    let onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedDetent: PresentationDetent = .medium
    @State private var copiedTarget: CopyTarget?
    @State private var copyFeedbackCount = 0

    private var positiveTags: [String] {
        PromptTagHelper.splitTokens(from: preset.positivePrompt)
    }

    private var negativeTags: [String] {
        PromptTagHelper.splitTokens(from: preset.negativePrompt)
    }

    private var headerMetadataLine: String? {
        var parts: [String] = []
        if isActive {
            parts.append(String(localized: "当前已应用"))
        }
        if preset.isArchived {
            parts.append(String(localized: "已归档"))
        }
        if !positiveTags.isEmpty {
            parts.append(String(localized: "\(positiveTags.count.formatted()) 个标签"))
        }
        if preset.hasVibeAttachments {
            parts.append(String(localized: "\(preset.vibeCount.formatted()) 张风格参考"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        NavigationStack {
            Form {
                headerSection

                if preset.hasPositivePrompt {
                    promptSection(
                        title: "画风提示词",
                        text: preset.positivePrompt,
                        tags: positiveTags,
                        target: .positive
                    )
                }

                if !preset.negativePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    promptSection(
                        title: "配套负向词",
                        text: preset.negativePrompt,
                        tags: negativeTags,
                        target: .negative
                    )
                }

                if preset.hasVibeAttachments {
                    vibeAttachmentsSection
                }
            }
            .navigationTitle("配方详情")
            .navigationBarTitleDisplayMode(.inline)
            .sensoryFeedback(.success, trigger: copyFeedbackCount)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        dismiss()
                    }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button(
                        preset.isFavorite ? "取消收藏" : "收藏",
                        systemImage: preset.isFavorite ? AppSymbols.favoriteFilled : AppSymbols.favorite,
                        action: onToggleFavorite
                    )
                    .tint(preset.isFavorite ? .red : .primary)

                    Menu {
                        if !preset.isArchived {
                            Button(
                                isActive ? "取消套用配方" : "仅套用配方",
                                systemImage: isActive ? AppSymbols.close : AppSymbols.copied
                            ) {
                                onToggleActive()
                            }
                        }

                        Button("创建副本", systemImage: AppSymbols.duplicate) {
                            dismiss()
                            onDuplicate()
                        }

                        ShareLink(
                            item: RecipeCardShareItem(
                                preset: preset,
                                galleryImageFiles: galleryImageFiles,
                                recipeImageFiles: recipeImageFiles
                            ),
                            preview: SharePreview(preset.name)
                        ) {
                            Label("分享配方卡", systemImage: AppSymbols.share)
                        }

                        if preset.hasPreencodedVibes {
                            ShareLink(
                                item: VibeDocumentShareItem(
                                    preset: preset,
                                    recipeImageFiles: recipeImageFiles
                                ),
                                preview: SharePreview(preset.name)
                            ) {
                                Label("导出 Vibe 文件", systemImage: AppSymbols.share)
                            }
                        }

                        Divider()

                        Button(
                            preset.isArchived ? "取消归档" : "归档",
                            systemImage: preset.isArchived ? AppSymbols.unarchive : AppSymbols.archive
                        ) {
                            dismiss()
                            onToggleArchive()
                        }

                        Button("删除", systemImage: AppSymbols.delete, role: .destructive) {
                            dismiss()
                            onDelete()
                        }
                    } label: {
                        Label("更多操作", systemImage: AppSymbols.more)
                    }
                    .menuOrder(.fixed)
                }
            }
            .safeAreaBar(edge: .bottom) {
                bottomActionBar
            }
        }
        .presentationSizing(.form)
        .presentationDetents([.medium, .large], selection: $selectedDetent)
        .presentationDragIndicator(.visible)
    }

    private var headerSection: some View {
        Section {
            HStack(alignment: .center, spacing: 14) {
                RecipeCoverThumbnailView(
                    preset: preset,
                    galleryImageFiles: galleryImageFiles,
                    recipeImageFiles: recipeImageFiles,
                    maxPixelSize: 320
                )
                .frame(width: 72, height: 94)
                .clipShape(.rect(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color(.separator).opacity(0.45), lineWidth: 0.5)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(preset.name)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(Color.primary)
                        .lineLimit(2)

                    if let headerMetadataLine {
                        Text(headerMetadataLine)
                            .font(.subheadline)
                            .foregroundStyle(isActive ? Color.accentColor : Color(.secondaryLabel))
                            .monospacedDigit()
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .listRowInsets(EdgeInsets(top: 6, leading: 4, bottom: 2, trailing: 4))
            .listRowBackground(Color.clear)
        }
    }

    private var bottomActionBar: some View {
        HStack(spacing: 10) {
            Button {
                dismiss()
                onEdit()
            } label: {
                Label("编辑", systemImage: AppSymbols.edit)
                    .font(.headline)
                    .frame(minWidth: 88)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .accessibilityIdentifier(AccessibilityID.Recipe.detailEditButton)

            if preset.isArchived {
                Button {
                    dismiss()
                    onToggleArchive()
                } label: {
                    Label("取消归档", systemImage: AppSymbols.unarchive)
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .accessibilityIdentifier(AccessibilityID.Recipe.detailApplyButton)
            } else {
                Button {
                    dismiss()
                    onApplyAndGoToGenerate()
                } label: {
                    Label(isActive ? "去生成" : "应用并去生成", systemImage: AppSymbols.sparkles)
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .accessibilityIdentifier(AccessibilityID.Recipe.detailApplyButton)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func promptSection(
        title: LocalizedStringKey,
        text: String,
        tags: [String],
        target: CopyTarget
    ) -> some View {
        Section {
            if tags.count > 1 {
                FlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                    ForEach(Array(tags.enumerated()), id: \.offset) { _, tag in
                        Text(tag)
                            .font(.footnote)
                            .foregroundStyle(target == .negative ? Color(.secondaryLabel) : Color.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color(.tertiarySystemFill), in: .capsule)
                    }
                }
                .padding(.vertical, 4)
            } else {
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(target == .negative ? Color(.secondaryLabel) : Color.primary)
                    .textSelection(.enabled)
                    .padding(.vertical, 2)
            }
        } header: {
            HStack {
                Text(title)
                Spacer()
                FormCopyPillButton(isCopied: copiedTarget == target) {
                    UIPasteboard.general.string = text
                    copiedTarget = target
                    copyFeedbackCount += 1
                }
                .textCase(nil)
            }
        }
    }

    private var vibeAttachmentsSection: some View {
        Section("风格参考图（\(preset.vibeCount.formatted())）") {
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(preset.vibeAttachments) { attachment in
                        vibeAttachmentTile(attachment)
                    }
                }
                .padding(.vertical, 4)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func vibeAttachmentTile(_ attachment: StylePresetVibeAttachment) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if !attachment.imageFileName.isEmpty {
                GalleryThumbnailView(
                    fileName: attachment.imageFileName,
                    imageFiles: recipeImageFiles,
                    maxPixelSize: 220
                )
                .frame(width: 78, height: 102)
                .clipShape(.rect(cornerRadius: 12, style: .continuous))
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(.tertiarySystemFill))
                    Image(systemName: AppSymbols.photo)
                        .foregroundStyle(.secondary)
                }
                .frame(width: 78, height: 102)
            }

            Text(
                "\(Int((attachment.strength * 100).rounded()))% · \(Int((attachment.informationExtracted * 100).rounded()))%"
            )
            .font(.caption2)
            .monospacedDigit()
            .foregroundStyle(Color(.secondaryLabel))
            .lineLimit(1)
        }
        .frame(width: 78)
    }
}

#if DEBUG
    #Preview {
        RecipeDetailSheet(
            preset: StylePreset(
                name: "赛博厚涂夜景",
                positivePrompt: "artist:wlop, painterly, cinematic lighting, neon reflections, masterpiece",
                negativePrompt: "lowres, flat colors, blurry",
                isFavorite: true
            ),
            isActive: true,
            galleryImageFiles: InMemoryImageFileStore(),
            recipeImageFiles: InMemoryImageFileStore(),
            onApplyAndGoToGenerate: {},
            onToggleActive: {},
            onEdit: {},
            onToggleFavorite: {},
            onToggleArchive: {},
            onDuplicate: {},
            onDelete: {}
        )
    }
#endif
