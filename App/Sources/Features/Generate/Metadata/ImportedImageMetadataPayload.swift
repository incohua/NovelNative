import Foundation
import NovelCore

/// 生图页展示原图解析结果面板的轻量载体（持有归一化后的预览封面图与完整元数据）。
struct ImportedImageMetadataPayload: Identifiable, Equatable {
    let id: UUID
    let previewData: Data?
    let metadata: NovelImageMetadata

    init(
        id: UUID = UUID(),
        previewData: Data?,
        metadata: NovelImageMetadata
    ) {
        self.id = id
        self.previewData = previewData
        self.metadata = metadata
    }
}
