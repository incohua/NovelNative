import Foundation

/// 统一画风配方（支持画师串/画风提示词、独立示例封面图，以及最多 4 张可选的 Vibe 风格参考图）。
nonisolated struct StylePreset: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    var positivePrompt: String
    var negativePrompt: String
    /// 配方独立示例图文件名（存储于 `recipeImageFiles`，优先级高于旧版图库缩略图与首张 Vibe 图）。
    var coverImageFileName: String?
    /// 旧版从图库创建时关联的图库文件名（存储于 `galleryImageFiles`）。
    var thumbnailFileName: String?
    var createdAt: Date
    var vibeAttachments: [StylePresetVibeAttachment]
    var isFavorite: Bool
    var isArchived: Bool

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case positivePrompt
        case negativePrompt
        case coverImageFileName
        case thumbnailFileName
        case createdAt
        case vibeAttachments
        case isFavorite
        case isArchived
    }

    init(
        id: UUID = UUID(),
        name: String,
        positivePrompt: String = "",
        negativePrompt: String = "",
        coverImageFileName: String? = nil,
        thumbnailFileName: String? = nil,
        createdAt: Date = .now,
        vibeAttachments: [StylePresetVibeAttachment] = [],
        isFavorite: Bool = false,
        isArchived: Bool = false
    ) {
        self.id = id
        self.name = name
        self.positivePrompt = positivePrompt
        self.negativePrompt = negativePrompt
        self.coverImageFileName = coverImageFileName
        self.thumbnailFileName = thumbnailFileName
        self.createdAt = createdAt
        self.vibeAttachments = vibeAttachments
        self.isFavorite = isFavorite
        self.isArchived = isArchived
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        positivePrompt = try container.decode(String.self, forKey: .positivePrompt)
        negativePrompt = try container.decodeIfPresent(String.self, forKey: .negativePrompt) ?? ""
        coverImageFileName = try container.decodeIfPresent(String.self, forKey: .coverImageFileName)
        thumbnailFileName = try container.decodeIfPresent(String.self, forKey: .thumbnailFileName)
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? .now
        vibeAttachments =
            try container.decodeIfPresent([StylePresetVibeAttachment].self, forKey: .vibeAttachments) ?? []
        isFavorite = try container.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        isArchived = try container.decodeIfPresent(Bool.self, forKey: .isArchived) ?? false
    }

    var hasPositivePrompt: Bool {
        !positivePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasVibeAttachments: Bool {
        !vibeAttachments.isEmpty
    }

    var vibeCount: Int {
        vibeAttachments.count
    }

    var hasPreencodedVibes: Bool {
        vibeAttachments.contains { attachment in
            if let fileName = attachment.preencodedFileName, !fileName.isEmpty {
                return true
            }
            return false
        }
    }

    /// 本配方在 `recipeImageFiles` 目录中引用的全部文件名（示例封面图 + Vibe 参考图 + 预编码 `.naiv4vibe` 文件）。
    var referencedRecipeImageFileNames: [String] {
        var names: [String] = []
        for attachment in vibeAttachments {
            if !attachment.imageFileName.isEmpty {
                names.append(attachment.imageFileName)
            }
            if let preencodedFileName = attachment.preencodedFileName, !preencodedFileName.isEmpty {
                names.append(preencodedFileName)
            }
        }
        if let coverImageFileName, !coverImageFileName.isEmpty {
            names.append(coverImageFileName)
        }
        return names
    }
}
