import Foundation

/// 跨 AI 模型全局共享的提示词指令配置：包含内置场景独立覆写、自定义预设列表与旧版迁移标记。
public struct AIPromptConfiguration: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var scenarioOverrides: [AIPromptScenario: String]
    public var presets: [AIPromptPreset]
    public var hasMigratedLegacyProfilePrompts: Bool

    public init(
        schemaVersion: Int = AIPromptConfiguration.currentSchemaVersion,
        scenarioOverrides: [AIPromptScenario: String] = [:],
        presets: [AIPromptPreset] = [],
        hasMigratedLegacyProfilePrompts: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.scenarioOverrides = Self.normalizedOverrides(scenarioOverrides)
        self.presets = presets
        self.hasMigratedLegacyProfilePrompts = hasMigratedLegacyProfilePrompts
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case scenarioOverrides
        case presets
        case hasMigratedLegacyProfilePrompts
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion)
        let rawOverrides = try container.decodeIfPresent([String: String].self, forKey: .scenarioOverrides) ?? [:]
        let decodedPresets =
            try container.decodeIfPresent(LossyDecodableArray<AIPromptPreset>.self, forKey: .presets)?.elements ?? []
        let migrated = try container.decodeIfPresent(Bool.self, forKey: .hasMigratedLegacyProfilePrompts) ?? false

        var mappedOverrides: [AIPromptScenario: String] = [:]
        for (rawKey, rawValue) in rawOverrides {
            guard let scenario = AIPromptScenario(rawValue: rawKey) else { continue }
            let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                mappedOverrides[scenario] = trimmed
            }
        }

        self.schemaVersion = decodedVersion ?? Self.currentSchemaVersion
        self.scenarioOverrides = mappedOverrides
        self.presets = decodedPresets
        self.hasMigratedLegacyProfilePrompts = migrated
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        var rawOverrides: [String: String] = [:]
        for (scenario, value) in Self.normalizedOverrides(scenarioOverrides) {
            rawOverrides[scenario.rawValue] = value
        }
        try container.encode(rawOverrides, forKey: .scenarioOverrides)
        try container.encode(presets, forKey: .presets)
        try container.encode(hasMigratedLegacyProfilePrompts, forKey: .hasMigratedLegacyProfilePrompts)
    }

    /// 解析指定内置场景最终生效的系统指令（存在非空覆写时优先使用覆写，否则回退内置默认指令）。
    public func effectiveSystemPrompt(for scenario: AIPromptScenario, isNegative: Bool = false) -> String {
        if let override = customOverride(for: scenario) {
            return override
        }
        return scenario.defaultSystemPrompt(isNegative: isNegative)
    }

    /// 读取指定场景的非空覆写正文；未覆写时返回 `nil`。
    public func customOverride(for scenario: AIPromptScenario) -> String? {
        guard let raw = scenarioOverrides[scenario] else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 判断指定内置场景是否已被用户自定义覆写。
    public func isOverridden(_ scenario: AIPromptScenario) -> Bool {
        customOverride(for: scenario) != nil
    }

    /// 设置或清除指定场景的覆写（传入空串等同恢复默认）。
    public mutating func setOverride(_ prompt: String?, for scenario: AIPromptScenario) {
        let trimmed = prompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            scenarioOverrides.removeValue(forKey: scenario)
        } else {
            scenarioOverrides[scenario] = trimmed
        }
    }

    /// 按分类筛选自定义预设并保留用户设定顺序。
    public func presets(for kind: AIPromptPresetKind) -> [AIPromptPreset] {
        presets.filter { $0.kind == kind }
    }

    /// 已覆写的内置场景数 + 自定义预设总数，用于设置页摘要展示。
    public var customizationCount: Int {
        overriddenScenarioCount + presets.count
    }

    /// 已覆写的内置场景数量。
    public var overriddenScenarioCount: Int {
        AIPromptScenario.allCases.count { isOverridden($0) }
    }

    private static func normalizedOverrides(_ raw: [AIPromptScenario: String]) -> [AIPromptScenario: String] {
        var result: [AIPromptScenario: String] = [:]
        for (scenario, value) in raw {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                result[scenario] = trimmed
            }
        }
        return result
    }
}
