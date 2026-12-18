import Foundation
import NovelCore

/// 双配方对比画布的展示模式。
nonisolated enum RecipeComparisonDisplayMode: String, CaseIterable, Hashable, Sendable {
    case sideBySide
    case slider
}

/// 双配方并发生成过程中的双槽实时状态（哪一侧先回来即先呈现）。
nonisolated struct ComparisonGenerationProgress: Equatable, Sendable {
    let recipeAName: String
    let recipeBName: String
    var imageA: GeneratedImage?
    var imageB: GeneratedImage?

    var completedCount: Int {
        (imageA == nil ? 0 : 1) + (imageB == nil ? 0 : 1)
    }
}

/// 双配方对比完成态的单侧成图与配方元数据。
nonisolated struct RecipeComparisonSide: Equatable, Sendable {
    let slotLabel: String
    let presetID: UUID
    let presetName: String
    let presetPrompt: String
    let image: GeneratedImage
}

/// 双配方同提示词 + 同种子并发对比结果。
nonisolated struct RecipeComparisonResult: Equatable, Identifiable, Sendable {
    let id: UUID
    let sharedSeed: UInt32
    let sideA: RecipeComparisonSide
    let sideB: RecipeComparisonSide

    init(
        id: UUID = UUID(),
        sharedSeed: UInt32,
        sideA: RecipeComparisonSide,
        sideB: RecipeComparisonSide
    ) {
        self.id = id
        self.sharedSeed = sharedSeed
        self.sideA = sideA
        self.sideB = sideB
    }

    var images: [GeneratedImage] {
        [sideA.image, sideB.image]
    }
}
