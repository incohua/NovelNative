import Foundation
import NovelCore

/// 生成画布所处的状态阶段（对应 A1 初始态、A3 生成中、A4 结果态）。
enum GenerationPhase: Equatable {
    case idle
    case generating(BatchGenerationState)
    case completed(images: [GeneratedImage], selectedIndex: Int)
    case completedComparison(result: RecipeComparisonResult, selectedIndex: Int)

    var isGenerating: Bool {
        if case .generating = self {
            return true
        }
        return false
    }

    var comparisonResult: RecipeComparisonResult? {
        if case .completedComparison(let result, _) = self {
            return result
        }
        return nil
    }

    var isComparison: Bool {
        switch self {
        case .completedComparison:
            return true
        case .generating(let batch):
            return batch.comparison != nil
        case .idle, .completed:
            return false
        }
    }

    /// 当前选中槽位若已有成图则返回（支持多图生成途中与双配方对比对已完成的槽位放大查看、保存与分享）。
    var selectedImage: GeneratedImage? {
        switch self {
        case .idle:
            return nil
        case .generating(let batch):
            guard batch.completedImages.indices.contains(batch.selectedIndex) else {
                return nil
            }
            return batch.completedImages[batch.selectedIndex]
        case .completed(let images, let selectedIndex):
            guard images.indices.contains(selectedIndex) else {
                return nil
            }
            return images[selectedIndex]
        case .completedComparison(let result, let selectedIndex):
            let images = result.images
            guard images.indices.contains(selectedIndex) else {
                return images.first
            }
            return images[selectedIndex]
        }
    }

    /// 当前阶段所有已产出的成图列表（用于分页灯箱与计数）。
    var availableImages: [GeneratedImage] {
        switch self {
        case .idle:
            return []
        case .generating(let batch):
            return batch.completedImages
        case .completed(let images, _):
            return images
        case .completedComparison(let result, _):
            return result.images
        }
    }

    /// 当前选中的画布页下标。
    var selectedPageIndex: Int {
        switch self {
        case .idle:
            return 0
        case .generating(let batch):
            return batch.selectedIndex
        case .completed(_, let selectedIndex):
            return selectedIndex
        case .completedComparison(_, let selectedIndex):
            return selectedIndex
        }
    }

    /// 当前画布总槽位数（空闲态为 0，生成中为本轮总张数，完成后为成图张数，对比态固定为 2）。
    var totalSlotCount: Int {
        switch self {
        case .idle:
            return 0
        case .generating(let batch):
            return batch.totalCount
        case .completed(let images, _):
            return images.count
        case .completedComparison:
            return 2
        }
    }
}
