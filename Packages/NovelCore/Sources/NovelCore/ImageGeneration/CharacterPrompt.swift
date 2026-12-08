import Foundation

/// V4 / V4.5 / V5 多角色提示词条目，可为每个角色单独设置正负面描述与画布坐标。
public struct CharacterPrompt: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var prompt: String
    public var negativePrompt: String
    public var center: PromptCoordinates
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        prompt: String,
        negativePrompt: String = "",
        center: PromptCoordinates = .center,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.prompt = prompt
        self.negativePrompt = negativePrompt
        self.center = center
        self.isEnabled = isEnabled
    }
}
