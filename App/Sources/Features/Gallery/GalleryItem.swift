import Foundation

/// 供 `GalleryView` / `GalleryViewerView` 渲染与 diff 的轻量不可变值快照，避免 SwiftUI 持有已删除的 SwiftData `@Model` 游离对象。
struct GalleryItem: Identifiable, Hashable, Sendable {
    let id: UUID
    let createdAt: Date
    let fileName: String
    let formatRawValue: String
    let width: Int
    let height: Int
    let modelIdentifier: String
    let prompt: String
    let negativePrompt: String
    let isFavorite: Bool
    let customTags: [String]
    let stylePresetID: UUID?
    let stylePresetName: String?

    init(record: GalleryRecord) {
        self.id = record.id
        self.createdAt = record.createdAt
        self.fileName = record.fileName
        self.formatRawValue = record.formatRawValue
        self.width = record.width
        self.height = record.height
        self.modelIdentifier = record.modelIdentifier
        self.prompt = record.prompt
        self.negativePrompt = record.negativePrompt
        self.isFavorite = record.isFavorite
        self.customTags = record.customTags
        self.stylePresetID = record.stylePresetID
        self.stylePresetName = record.stylePresetName
    }
}
