import Foundation
import NovelCore

/// 单张或多张串行生图进行中的画布分页与实时进度状态。
struct BatchGenerationState: Equatable {
    var totalCount: Int
    var completedImages: [GeneratedImage]
    var previewData: Data?
    var completedSteps: Int?
    var selectedIndex: Int
    var comparison: ComparisonGenerationProgress?

    init(
        totalCount: Int = 1,
        completedImages: [GeneratedImage] = [],
        previewData: Data? = nil,
        completedSteps: Int? = nil,
        selectedIndex: Int = 0,
        comparison: ComparisonGenerationProgress? = nil
    ) {
        let clampedTotal = max(1, totalCount)
        self.totalCount = clampedTotal
        self.completedImages = completedImages
        self.previewData = previewData
        self.completedSteps = completedSteps
        self.selectedIndex = min(max(selectedIndex, 0), clampedTotal - 1)
        self.comparison = comparison
    }

    /// 当前正在生成的槽位下标（`0..<totalCount`）。
    var activeSampleIndex: Int {
        min(completedImages.count, totalCount - 1)
    }

    /// 综合已完成张数与当前张步数估算整体进度（`0.06...0.97`）；首张尚未收到步数时返回 `nil` 以保持不定态旋转。
    func estimatedProgress(totalSteps: Int) -> Double? {
        let currentSteps = max(0, completedSteps ?? 0)
        if completedImages.isEmpty && currentSteps <= 0 {
            return nil
        }
        let sampleFraction: Double =
            if completedImages.count < totalCount {
                min(0.95, Double(currentSteps) / Double(max(1, totalSteps)))
            } else {
                0.0
            }
        let raw = (Double(completedImages.count) + sampleFraction) / Double(totalCount)
        return min(0.97, max(0.06, raw))
    }
}
