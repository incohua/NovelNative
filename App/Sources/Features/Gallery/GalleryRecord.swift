import Foundation
import SwiftData

/// 本地画廊作品记录（SwiftData 仅存轻量索引与参数快照，原图字节存 Application Support 文件）。
@Model
nonisolated final class GalleryRecord {
    var id: UUID = UUID()
    var createdAt: Date = Date.now
    var fileName: String = ""
    var formatRawValue: String = "png"
    var width: Int = 832
    var height: Int = 1216
    var modelIdentifier: String = "nai-diffusion-4-5-full"
    var prompt: String = ""
    var negativePrompt: String = ""
    var isFavorite: Bool = false
    var customTags: [String] = []
    var stylePresetID: UUID? = nil
    var stylePresetName: String? = nil
    var snapshotData: Data = Data()

    init(
        id: UUID = UUID(),
        createdAt: Date = .now,
        fileName: String,
        formatRawValue: String,
        width: Int,
        height: Int,
        modelIdentifier: String,
        prompt: String,
        negativePrompt: String,
        isFavorite: Bool = false,
        customTags: [String] = [],
        stylePresetID: UUID? = nil,
        stylePresetName: String? = nil,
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
}
