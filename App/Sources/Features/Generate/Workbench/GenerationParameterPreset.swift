import Foundation

/// 用户另存的命名生成参数预设（独立于画风配方，仅保存采样/模型/尺寸/默认增强等参数）。
nonisolated struct GenerationParameterPreset: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    var parameters: GenerationParameterSnapshot
    var createdAt: Date

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case parameters
        case createdAt
    }

    init(
        id: UUID = UUID(),
        name: String,
        parameters: GenerationParameterSnapshot,
        createdAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.parameters = parameters
        self.createdAt = createdAt
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        parameters = try container.decode(GenerationParameterSnapshot.self, forKey: .parameters)
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? .now
    }
}
