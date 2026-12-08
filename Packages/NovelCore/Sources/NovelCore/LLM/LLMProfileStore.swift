import Foundation

/// AI 大模型配置列表、主力激活项与可选视觉反推模型的持久化协议（不含 API Key）。
public protocol LLMProfileStore: Sendable {
    func profiles() throws -> [LLMProfile]
    func saveProfiles(_ profiles: [LLMProfile]) throws
    func activeProfileID() -> UUID?
    func setActiveProfileID(_ id: UUID?)
    func visionProfileID() -> UUID?
    func setVisionProfileID(_ id: UUID?)
}

extension LLMProfileStore {
    public func visionProfileID() -> UUID? {
        nil
    }

    public func setVisionProfileID(_ id: UUID?) {}

    /// 返回当前激活的 AI 模型配置；若未指定或已被删除，则返回首个可用配置。
    public func activeProfile() throws -> LLMProfile? {
        let all = try profiles()
        if let activeID = activeProfileID(), let matched = all.first(where: { $0.id == activeID }) {
            return matched
        }
        return all.first
    }

    /// 返回视觉反推实际生效的 AI 模型配置；未单独指定或配置已删除时自动回退至主力激活模型。
    public func resolvedVisionProfile() throws -> LLMProfile? {
        let all = try profiles()
        if let visionID = visionProfileID(), let matched = all.first(where: { $0.id == visionID }) {
            return matched
        }
        return try activeProfile()
    }
}
