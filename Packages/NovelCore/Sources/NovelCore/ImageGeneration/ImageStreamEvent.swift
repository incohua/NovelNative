import Foundation

/// SSE 流式图像生成接口返回的单步事件。
public struct ImageStreamEvent: Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case intermediate
        case final
    }

    public var kind: Kind
    public var sampleIndex: Int
    public var stepIndex: Int?
    public var generationID: String
    public var sigma: Double?
    public var imageData: Data
    public var format: ImageOutputFormat?

    public var isFinal: Bool { kind == .final }

    public init(
        kind: Kind,
        sampleIndex: Int,
        stepIndex: Int?,
        generationID: String,
        sigma: Double?,
        imageData: Data,
        format: ImageOutputFormat? = nil
    ) {
        self.kind = kind
        self.sampleIndex = sampleIndex
        self.stepIndex = stepIndex
        self.generationID = generationID
        self.sigma = sigma
        self.imageData = imageData
        self.format = format ?? ImagePayloadDecoder.detectImageFormat(in: imageData)
    }
}
