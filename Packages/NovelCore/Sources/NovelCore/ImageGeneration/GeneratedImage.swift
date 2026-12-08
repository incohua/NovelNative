import Foundation

/// Director Tools 多图结果（如抠图去背景返回的 3 个阶段图）的语义角色。
public enum GeneratedImageVariant: String, Codable, Equatable, Sendable {
    /// 背景抠除后的前景图（Masked）。
    case masked
    /// 纯背景补全图（Generated）。
    case generated
    /// 前景与透明/融合结果（Blend）。
    case blend
}

/// 单张生成或后处理输出的图像结果。
public struct GeneratedImage: Equatable, Sendable {
    /// 图片原始字节（通常为 PNG 或 WebP）。
    public var data: Data
    /// 同一批次中的序号。
    public var index: Int
    /// 服务端返回的实际种子（仅部分 JSON 或流式响应提供）。
    public var seed: Int?
    /// 识别出的图片格式，未能识别时为 nil。
    public var format: ImageOutputFormat?
    /// 预分配并关联到图库 `GalleryRecord.id` 的稳定主键（仅在入库绑定后非空）。
    public var galleryRecordID: UUID?
    /// Director Tools 多阶段输出时的语义角色标记（普通生图为 nil）。
    public var variant: GeneratedImageVariant?

    public init(
        data: Data,
        index: Int = 0,
        seed: Int? = nil,
        format: ImageOutputFormat? = nil,
        galleryRecordID: UUID? = nil,
        variant: GeneratedImageVariant? = nil
    ) {
        self.data = data
        self.index = index
        self.seed = seed
        self.format = format ?? ImagePayloadDecoder.detectImageFormat(in: data)
        self.galleryRecordID = galleryRecordID
        self.variant = variant
    }
}
