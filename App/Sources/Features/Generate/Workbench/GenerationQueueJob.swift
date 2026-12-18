import Foundation
import NovelCore

/// 双配方对比单侧输入快照（脱离主工作台可变状态，确保入队后修改配方不影响已排队任务）。
nonisolated struct RecipeComparisonInput: Equatable, Sendable {
    let presetID: UUID
    let name: String
    let positivePrompt: String
    let negativePrompt: String
    let vibeAttachments: [StylePresetVibeAttachment]

    init(preset: StylePreset) {
        self.presetID = preset.id
        self.name = preset.name
        self.positivePrompt = preset.positivePrompt
        self.negativePrompt = preset.negativePrompt
        self.vibeAttachments = preset.vibeAttachments
    }

    init(
        presetID: UUID,
        name: String,
        positivePrompt: String,
        negativePrompt: String = "",
        vibeAttachments: [StylePresetVibeAttachment] = []
    ) {
        self.presetID = presetID
        self.name = name
        self.positivePrompt = positivePrompt
        self.negativePrompt = negativePrompt
        self.vibeAttachments = vibeAttachments
    }
}

/// 提交瞬间捕获的参考图上下文快照，彻底隔离排队任务与工作台实时草稿。
nonisolated struct QueueReferenceSnapshot: Equatable, Sendable {
    let manualVibeItems: [VibeSourceItem]
    let normalizeVibeStrength: Bool
    let hasEnabledPreciseReferences: Bool

    static let empty = QueueReferenceSnapshot(
        manualVibeItems: [],
        normalizeVibeStrength: false,
        hasEnabledPreciseReferences: false
    )
}

/// 生成队列任务的负载种类：普通单/多张生成或双配方同种并发 A/B 对比。
nonisolated enum GenerationJobPayload: Sendable {
    case standard(
        params: ImageGenerationParams,
        seedMode: SeedMode,
        startAtBaseSeed: Bool,
        stylePresetID: UUID?,
        stylePresetName: String?,
        stylePresetPrompt: String?,
        recipeVibeAttachments: [StylePresetVibeAttachment],
        referenceSnapshot: QueueReferenceSnapshot,
        focusedInpaintContext: FocusedInpaintContext?,
        useStreaming: Bool
    )
    case recipeComparison(
        baseParams: ImageGenerationParams,
        seedMode: SeedMode,
        startAtBaseSeed: Bool,
        recipeA: RecipeComparisonInput,
        recipeB: RecipeComparisonInput,
        referenceSnapshot: QueueReferenceSnapshot
    )
}

/// 不可变的单次生成队列快照（提交瞬间定格全部参数与提示词，后续改动工作台不会污染排队任务）。
nonisolated struct GenerationQueueJob: Identifiable, Sendable {
    let id: UUID
    let createdAt: Date
    let promptPreview: String
    let expectedImageCount: Int
    let payload: GenerationJobPayload

    init(
        id: UUID = UUID(),
        createdAt: Date = .now,
        promptPreview: String,
        expectedImageCount: Int,
        payload: GenerationJobPayload
    ) {
        self.id = id
        self.createdAt = createdAt
        self.promptPreview = promptPreview
        self.expectedImageCount = max(1, expectedImageCount)
        self.payload = payload
    }

    var isComparison: Bool {
        if case .recipeComparison = payload {
            return true
        }
        return false
    }

    var recipeBadgeText: String? {
        switch payload {
        case .standard(_, _, _, _, let presetName, _, _, _, _, _):
            return presetName
        case .recipeComparison(_, _, _, let recipeA, let recipeB, _):
            return "\(recipeA.name) vs \(recipeB.name)"
        }
    }

    var model: NovelImageModel {
        switch payload {
        case .standard(let params, _, _, _, _, _, _, _, _, _):
            return params.model
        case .recipeComparison(let baseParams, _, _, _, _, _):
            return baseParams.model
        }
    }
}
