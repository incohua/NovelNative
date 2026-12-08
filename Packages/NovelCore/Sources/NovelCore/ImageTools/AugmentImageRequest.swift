import Foundation

/// 对应 OpenAPI `image.AugmentImageRequest`（`/ai/augment-image`）。
public struct AugmentImageRequest: Codable, Equatable, Sendable {
    public var reqType: DirectorToolKind
    public var width: Int
    public var height: Int
    public var image: String
    public var prompt: String?
    public var defry: Int?

    enum CodingKeys: String, CodingKey {
        case reqType = "req_type"
        case width
        case height
        case image
        case prompt
        case defry
    }

    public init(
        reqType: DirectorToolKind,
        width: Int,
        height: Int,
        imageData: Data,
        prompt: String? = nil,
        defry: Int? = nil
    ) {
        self.reqType = reqType
        self.width = width
        self.height = height
        self.image = imageData.base64EncodedString()
        self.prompt = prompt
        self.defry = defry.map { min(max($0, 0), 5) }
    }

    /// 将直观的改动强度（`0` 最弱…`5` 最强）映射为官方反向 `defry` 值（`5` 最弱…`0` 最强）。
    public static func defry(fromEffectStrength strength: Int) -> Int {
        min(max(5 - strength, 0), 5)
    }

    /// 构造调整人物表情的 Director 请求（`prompt` 自动格式化为 `<emotion>;;<extraPrompt>`）。
    public static func emotion(
        _ emotion: DirectorEmotion,
        prompt: String = "",
        intensityReduction: Int = 0,
        width: Int,
        height: Int,
        imageData: Data
    ) -> AugmentImageRequest {
        let trimmedExtra = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let formattedPrompt = trimmedExtra.isEmpty ? "\(emotion.rawValue);;" : "\(emotion.rawValue);;\(trimmedExtra)"
        return AugmentImageRequest(
            reqType: .emotion,
            width: width,
            height: height,
            imageData: imageData,
            prompt: formattedPrompt,
            defry: intensityReduction
        )
    }

    /// 构造线稿上色请求。
    public static func colorize(
        prompt: String = "",
        defry: Int = 0,
        width: Int,
        height: Int,
        imageData: Data
    ) -> AugmentImageRequest {
        AugmentImageRequest(
            reqType: .colorize,
            width: width,
            height: height,
            imageData: imageData,
            prompt: prompt,
            defry: defry
        )
    }
}
