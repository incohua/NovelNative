import Foundation

/// 待提交的图库删图快照（延迟物理删除原图文件，在撤销窗口内可无损重建 SwiftData 记录与标签状态）。
nonisolated struct GalleryUndoDeletion: Identifiable, Equatable, Sendable {
    struct RecordSnapshot: Equatable, Sendable {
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
        let snapshotData: Data

        @MainActor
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
            self.snapshotData = record.snapshotData
        }

        private init(
            id: UUID,
            createdAt: Date,
            fileName: String,
            formatRawValue: String,
            width: Int,
            height: Int,
            modelIdentifier: String,
            prompt: String,
            negativePrompt: String,
            isFavorite: Bool,
            customTags: [String],
            stylePresetID: UUID?,
            stylePresetName: String?,
            snapshotData: Data
        ) {
            self.id = id
            self.createdAt = createdAt
            self.fileName = fileName
            self.formatRawValue = formatRawValue
            self.width = width
            self.height = height
            self.modelIdentifier = modelIdentifier
            self.prompt = prompt
            self.negativePrompt = negativePrompt
            self.isFavorite = isFavorite
            self.customTags = customTags
            self.stylePresetID = stylePresetID
            self.stylePresetName = stylePresetName
            self.snapshotData = snapshotData
        }

        func withRecipeAttribution(
            stylePresetID: UUID?,
            stylePresetName: String?,
            snapshotData: Data
        ) -> RecordSnapshot {
            RecordSnapshot(
                id: id,
                createdAt: createdAt,
                fileName: fileName,
                formatRawValue: formatRawValue,
                width: width,
                height: height,
                modelIdentifier: modelIdentifier,
                prompt: prompt,
                negativePrompt: negativePrompt,
                isFavorite: isFavorite,
                customTags: customTags,
                stylePresetID: stylePresetID,
                stylePresetName: stylePresetName,
                snapshotData: snapshotData
            )
        }

        func makeRecord() -> GalleryRecord {
            GalleryRecord(
                id: id,
                createdAt: createdAt,
                fileName: fileName,
                formatRawValue: formatRawValue,
                width: width,
                height: height,
                modelIdentifier: modelIdentifier,
                prompt: prompt,
                negativePrompt: negativePrompt,
                isFavorite: isFavorite,
                customTags: customTags,
                stylePresetID: stylePresetID,
                stylePresetName: stylePresetName,
                snapshotData: snapshotData
            )
        }
    }

    let id: UUID
    let snapshots: [RecordSnapshot]

    init(id: UUID = UUID(), snapshots: [RecordSnapshot]) {
        self.id = id
        self.snapshots = snapshots
    }

    var fileNames: [String] {
        snapshots.map(\.fileName)
    }

    @MainActor
    var bannerMessage: String {
        if snapshots.count == 1 {
            return String(localized: "已删除 1 张作品")
        }
        return String(localized: "已删除 \(snapshots.count.formatted()) 张作品")
    }
}
