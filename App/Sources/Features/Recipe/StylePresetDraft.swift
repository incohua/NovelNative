import Foundation
import NovelCore

/// 统一画风配方编辑表单草稿（支持从图库作品挑词提取、独立示例图、空白新建或编辑已有配方与 Vibe 参考图）。
nonisolated struct StylePresetDraft: Identifiable, Equatable, Sendable {
    static let maxVibeAttachmentCount = VibeReference.maxCount

    var id: UUID
    var name: String
    var positivePrompt: String
    var negativePrompt: String
    /// 已落盘于 `recipeImageFiles` 的示例图文件名。
    var coverImageFileName: String?
    /// 新选取并经 `ReferenceImageNormalizer` 规整后的示例图字节。
    var coverImageData: Data?
    /// 旧版关联的图库缩略图文件名（存储于 `galleryImageFiles`）。
    var thumbnailFileName: String?
    var vibeItems: [RecipeVibeDraftItem]
    var sourceTags: [String]
    var selectedSourceTags: Set<String>
    var activateAfterSave: Bool
    var createdAt: Date
    var isEditingExisting: Bool

    var canSave: Bool {
        let hasName = !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasPositive = !positivePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasName && (hasPositive || !vibeItems.isEmpty)
    }

    var hasExplicitCoverImage: Bool {
        if let coverImageData, !coverImageData.isEmpty {
            return true
        }
        if let coverImageFileName, !coverImageFileName.isEmpty {
            return true
        }
        if let thumbnailFileName, !thumbnailFileName.isEmpty {
            return true
        }
        return false
    }

    mutating func clearCoverImage() {
        coverImageData = nil
        coverImageFileName = nil
        thumbnailFileName = nil
    }

    mutating func setPickedCoverImageData(_ data: Data) {
        coverImageData = data
        coverImageFileName = nil
        thumbnailFileName = nil
    }

    static func newBlank() -> StylePresetDraft {
        StylePresetDraft(
            id: UUID(),
            name: "",
            positivePrompt: "",
            negativePrompt: "",
            coverImageFileName: nil,
            coverImageData: nil,
            thumbnailFileName: nil,
            vibeItems: [],
            sourceTags: [],
            selectedSourceTags: [],
            activateAfterSave: true,
            createdAt: .now,
            isEditingExisting: false
        )
    }

    /// 从当前生成页上下文新建配方：默认全量保留当前正向标签（同时提供 Tag 点选芯片供一键仅筛画风或剔除人物词），
    /// 自动承接负向提示词、已挂载的风格参考图（含强度与预编码向量），并优先取当前成图或参考图作为封面。
    @MainActor
    static func fromCurrentGeneration(
        model: GenerateModel,
        includeArtistTagsWhenHasVibe: Bool = false
    ) -> StylePresetDraft {
        let rawTokens = PromptTagHelper.splitTokens(from: model.positivePrompt)
        var seen = Set<String>()
        let uniqueTags = rawTokens.filter { seen.insert($0).inserted }

        let vibes = model.referenceDraft.vibeItems
            .prefix(maxVibeAttachmentCount)
            .map { source in
                // 已挂载局部遮罩时，原先无遮罩预编码不再匹配，须剥离以免套用配方时串用全图向量
                let usablePreencoded = source.hasMask ? nil : source.preencodedFile
                return RecipeVibeDraftItem(
                    existingFileName: nil,
                    imageData: source.sourceImageData ?? source.thumbnailData,
                    displayName: source.displayName,
                    existingPreencodedFileName: nil,
                    preencodedFile: usablePreencoded,
                    preencodedModelKeys: usablePreencoded?.supportedModelKeys ?? [],
                    preencodedSignatures: usablePreencoded?.supportedEncodingSignatures,
                    isEncodingOnly: source.isEncodingOnly,
                    strength: source.strength,
                    informationExtracted: source.informationExtracted
                )
            }

        let defaultSelectedTags: Set<String> =
            if !vibes.isEmpty && !includeArtistTagsWhenHasVibe {
                Set(uniqueTags.filter { !PromptTagHelper.isArtistTag($0) })
            } else {
                Set(uniqueTags)
            }

        let coverData: Data? = {
            if let stageData = model.phase.selectedImage?.data, !stageData.isEmpty {
                return stageData
            }
            if let refData = model.activeReferenceThumbnailData, !refData.isEmpty {
                return refData
            }
            if let img2imgData = model.referenceDraft.img2imgSourceData, !img2imgData.isEmpty {
                return img2imgData
            }
            return nil
        }()

        var draft = StylePresetDraft(
            id: UUID(),
            name: "",
            positivePrompt: "",
            negativePrompt: model.negativePrompt,
            coverImageFileName: nil,
            coverImageData: coverData,
            thumbnailFileName: nil,
            vibeItems: vibes,
            sourceTags: uniqueTags,
            selectedSourceTags: defaultSelectedTags,
            activateAfterSave: true,
            createdAt: .now,
            isEditingExisting: false
        )
        if !defaultSelectedTags.isEmpty {
            draft.syncPromptFromSelectedTags()
        }
        return draft
    }

    static func fromExisting(_ preset: StylePreset) -> StylePresetDraft {
        StylePresetDraft(
            id: preset.id,
            name: preset.name,
            positivePrompt: preset.positivePrompt,
            negativePrompt: preset.negativePrompt,
            coverImageFileName: preset.coverImageFileName,
            coverImageData: nil,
            thumbnailFileName: preset.thumbnailFileName,
            vibeItems: preset.vibeAttachments.map(RecipeVibeDraftItem.init(attachment:)),
            sourceTags: [],
            selectedSourceTags: [],
            activateAfterSave: false,
            createdAt: preset.createdAt,
            isEditingExisting: true
        )
    }

    @MainActor
    static func fromGalleryRecord(
        _ record: GalleryRecord,
        snapshot: GalleryGenerationSnapshot? = nil,
        coverImageData: Data? = nil
    ) -> StylePresetDraft {
        let allTags = PromptTagHelper.splitTokens(from: record.prompt)
        let preselected: Set<String>

        if let knownStyle = snapshot?.stylePresetPrompt,
            !knownStyle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            let knownSet = Set(PromptTagHelper.splitTokens(from: knownStyle).map { $0.lowercased() })
            preselected = Set(allTags.filter { knownSet.contains($0.lowercased()) })
        } else {
            preselected = Set(
                allTags.filter { token in
                    let category = PromptTagHelper.classifyTag(token)
                    return category == .style || category == .quality
                }
            )
        }

        let hasIndependentCover = coverImageData.map { !$0.isEmpty } ?? false
        var draft = StylePresetDraft(
            id: UUID(),
            name: "",
            positivePrompt: "",
            negativePrompt: record.negativePrompt,
            coverImageFileName: nil,
            coverImageData: hasIndependentCover ? coverImageData : nil,
            thumbnailFileName: hasIndependentCover ? nil : record.fileName,
            vibeItems: [],
            sourceTags: allTags,
            selectedSourceTags: preselected,
            activateAfterSave: false,
            createdAt: .now,
            isEditingExisting: false
        )
        draft.syncPromptFromSelectedTags()
        return draft
    }

    static func fromImportedMetadata(
        _ metadata: NovelImageMetadata,
        coverImageData: Data?,
        includeArtistTagsWhenHasVibe: Bool = false
    ) -> StylePresetDraft {
        let allTags = PromptTagHelper.splitTokens(from: metadata.prompt)
        let resolvedModel = metadata.model ?? .v45Full
        let embeddedVibes: [RecipeVibeDraftItem] = metadata.vibeReferences
            .prefix(maxVibeAttachmentCount)
            .enumerated()
            .map { index, reference in
                let sourceItem = VibeSourceItem.fromEmbeddedVibeReference(
                    reference,
                    model: resolvedModel,
                    index: index
                )
                return RecipeVibeDraftItem(
                    existingFileName: nil,
                    imageData: nil,
                    displayName: sourceItem.displayName,
                    existingPreencodedFileName: nil,
                    preencodedFile: sourceItem.preencodedFile,
                    preencodedModelKeys: sourceItem.preencodedFile?.supportedModelKeys ?? [],
                    preencodedSignatures: sourceItem.preencodedFile?.supportedEncodingSignatures,
                    isEncodingOnly: true,
                    strength: reference.strength,
                    informationExtracted: reference.informationExtracted
                )
            }
        let preselected: Set<String>
        if !embeddedVibes.isEmpty && !includeArtistTagsWhenHasVibe {
            // 原图已自带风格参考图时，默认不自动混入显式画师词，避免参考画风与画师串叠加失控
            preselected = Set(
                allTags.filter { token in
                    guard !PromptTagHelper.isArtistTag(token) else { return false }
                    let category = PromptTagHelper.classifyTag(token)
                    return category == .style || category == .quality
                }
            )
        } else {
            let heuristicSelected = Set(
                allTags.filter { token in
                    let category = PromptTagHelper.classifyTag(token)
                    return category == .style || category == .quality
                }
            )
            preselected = heuristicSelected.isEmpty ? Set(allTags) : heuristicSelected
        }

        var draft = StylePresetDraft(
            id: UUID(),
            name: "",
            positivePrompt: "",
            negativePrompt: metadata.negativePrompt,
            coverImageFileName: nil,
            coverImageData: coverImageData,
            thumbnailFileName: nil,
            vibeItems: embeddedVibes,
            sourceTags: allTags,
            selectedSourceTags: preselected,
            activateAfterSave: true,
            createdAt: .now,
            isEditingExisting: false
        )
        draft.syncPromptFromSelectedTags()
        return draft
    }

    static func fromImg2Prompt(
        tags: [String],
        coverImageData: Data?
    ) -> StylePresetDraft {
        var seen = Set<String>()
        let uniqueTags =
            tags
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }

        let hasCover = coverImageData.map { !$0.isEmpty } ?? false
        var draft = StylePresetDraft(
            id: UUID(),
            name: "",
            positivePrompt: "",
            negativePrompt: "",
            coverImageFileName: nil,
            coverImageData: hasCover ? coverImageData : nil,
            thumbnailFileName: nil,
            vibeItems: [],
            sourceTags: uniqueTags,
            selectedSourceTags: Set(uniqueTags),
            activateAfterSave: true,
            createdAt: .now,
            isEditingExisting: false
        )
        if !uniqueTags.isEmpty {
            draft.syncPromptFromSelectedTags()
        }
        return draft
    }

    static func fromRecipeCardPayload(_ payload: RecipeCardPayload) -> StylePresetDraft {
        let vibes: [RecipeVibeDraftItem] = payload.vibes
            .prefix(maxVibeAttachmentCount)
            .compactMap { entry in
                guard let vibeFile = entry.vibeFile else { return nil }
                return RecipeVibeDraftItem.fromVibeTransferFile(
                    vibeFile,
                    strength: entry.strength,
                    informationExtracted: entry.informationExtracted
                )
            }
        return StylePresetDraft(
            id: UUID(),
            name: payload.name.trimmingCharacters(in: .whitespacesAndNewlines),
            positivePrompt: payload.positivePrompt,
            negativePrompt: payload.negativePrompt,
            coverImageFileName: nil,
            coverImageData: payload.decodedCoverImageData(),
            thumbnailFileName: nil,
            vibeItems: vibes,
            sourceTags: [],
            selectedSourceTags: [],
            activateAfterSave: true,
            createdAt: .now,
            isEditingExisting: false
        )
    }

    static func fromVibeDocument(
        _ document: VibeTransferDocument,
        suggestedName: String? = nil
    ) -> StylePresetDraft {
        let vibes = document.files
            .prefix(maxVibeAttachmentCount)
            .map { RecipeVibeDraftItem.fromVibeTransferFile($0) }
        let resolvedName: String = {
            if let firstFileName = document.files.first?.name?.trimmingCharacters(in: .whitespacesAndNewlines),
                !firstFileName.isEmpty
            {
                return firstFileName
            }
            if let suggestedName = suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines),
                !suggestedName.isEmpty
            {
                return suggestedName
            }
            return ""
        }()
        return StylePresetDraft(
            id: UUID(),
            name: resolvedName,
            positivePrompt: "",
            negativePrompt: "",
            coverImageFileName: nil,
            coverImageData: nil,
            thumbnailFileName: nil,
            vibeItems: vibes,
            sourceTags: [],
            selectedSourceTags: [],
            activateAfterSave: true,
            createdAt: .now,
            isEditingExisting: false
        )
    }

    mutating func toggleSourceTag(_ tag: String) {
        if selectedSourceTags.contains(tag) {
            selectedSourceTags.remove(tag)
        } else {
            selectedSourceTags.insert(tag)
        }
        syncPromptFromSelectedTags()
    }

    mutating func selectAllSourceTags() {
        selectedSourceTags = Set(sourceTags)
        syncPromptFromSelectedTags()
    }

    mutating func selectHeuristicStyleTags() {
        selectedSourceTags = Set(
            sourceTags.filter { token in
                let category = PromptTagHelper.classifyTag(token)
                return category == .style || category == .quality
            }
        )
        syncPromptFromSelectedTags()
    }

    mutating func clearSelectedSourceTags() {
        selectedSourceTags.removeAll()
        syncPromptFromSelectedTags()
    }

    mutating func syncPromptFromSelectedTags() {
        positivePrompt =
            sourceTags
            .filter { selectedSourceTags.contains($0) }
            .joined(separator: ", ")
    }

    func toPreset(
        vibeAttachments: [StylePresetVibeAttachment] = [],
        coverImageFileName: String? = nil,
        clearLegacyThumbnail: Bool = false
    ) -> StylePreset {
        let resolvedCover = coverImageFileName ?? self.coverImageFileName
        return StylePreset(
            id: id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            positivePrompt: PromptTagHelper.formatPrompt(positivePrompt),
            negativePrompt: negativePrompt.trimmingCharacters(in: .whitespacesAndNewlines),
            coverImageFileName: resolvedCover,
            thumbnailFileName: (clearLegacyThumbnail && resolvedCover != nil) ? nil : thumbnailFileName,
            createdAt: createdAt,
            vibeAttachments: vibeAttachments
        )
    }
}
