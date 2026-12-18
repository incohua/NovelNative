import Foundation

/// 付费生图或精修任务发起前落盘的轻量恢复元数据，用于在 App 后台被系统回收后补录成图。
public struct PendingGenerationMetadata: Codable, Sendable, Equatable {
    public var taskID: String
    public var params: ImageGenerationParams
    public var stylePresetID: UUID?
    public var stylePresetName: String?
    public var stylePresetPrompt: String?
    public var isStreaming: Bool
    public var serverID: UUID?
    public var createdAt: Date

    public init(
        taskID: String,
        params: ImageGenerationParams,
        stylePresetID: UUID? = nil,
        stylePresetName: String? = nil,
        stylePresetPrompt: String? = nil,
        isStreaming: Bool,
        serverID: UUID? = nil,
        createdAt: Date = Date.now
    ) {
        self.taskID = taskID
        self.params = params
        self.stylePresetID = stylePresetID
        self.stylePresetName = stylePresetName
        self.stylePresetPrompt = stylePresetPrompt
        self.isStreaming = isStreaming
        self.serverID = serverID
        self.createdAt = createdAt
    }
}
