import Foundation
import Observation

/// 独立承载 SSE 流式生图高频中间帧预览状态：
/// 仅由画布生成槽位的最小云雾叶子视图订阅，避免每步中间帧覆写 `GenerateModel.phase` 导致整页与分页容器重绘。
@MainActor
@Observable
final class LiveStreamPreviewModel {
    private(set) var activeSampleIndex: Int = 0
    private(set) var previewData: Data?
    private(set) var previewFingerprint: String?
    private(set) var completedSteps: Int?
    private(set) var hasStreamedCurrentSlot = false

    /// 按槽位记录当前批次哪些张图接收过流式中间帧，供揭幕收束无观察依赖地判断 `.streamedCurtain` / `.softFocusSettle`。
    @ObservationIgnored private var streamedSlotIndices: Set<Int> = []

    /// 启动新一轮生图或画布加工批次：清空历史流式标记并初始化首槽位状态。
    func beginBatch(
        initialSlotIndex: Int = 0,
        initialPreviewData: Data? = nil,
        completedSteps: Int? = 0
    ) {
        streamedSlotIndices.removeAll(keepingCapacity: true)
        beginSlot(
            index: initialSlotIndex,
            initialPreviewData: initialPreviewData,
            completedSteps: completedSteps
        )
    }

    /// 切换至批次内的下一个生成槽位（保留同批次已完工槽位的流式记录，防多图切页揭幕误判）。
    func beginSlot(
        index: Int,
        initialPreviewData: Data? = nil,
        completedSteps: Int? = 0
    ) {
        activeSampleIndex = max(0, index)
        previewData = initialPreviewData
        previewFingerprint = initialPreviewData.flatMap {
            $0.isEmpty ? nil : DataImageView.fingerprint(for: $0)
        }
        self.completedSteps = completedSteps
        hasStreamedCurrentSlot = false
    }

    /// 接收 SSE `.intermediate` 预览帧：仅更新本子域高频字段，不触碰 `GenerateModel.phase`。
    func updateIntermediate(sampleIndex: Int, imageData: Data, completedSteps: Int?) {
        let clampedIndex = max(0, sampleIndex)
        activeSampleIndex = clampedIndex
        previewData = imageData
        previewFingerprint = imageData.isEmpty ? nil : DataImageView.fingerprint(for: imageData)
        self.completedSteps = completedSteps
        hasStreamedCurrentSlot = true
        streamedSlotIndices.insert(clampedIndex)
    }

    /// 接收 SSE `.final` 终帧：同步最终预览与满步数，不篡改当前槽位是否曾经历流式中间帧的标记。
    func markFinal(sampleIndex: Int, imageData: Data, completedSteps: Int) {
        activeSampleIndex = max(0, sampleIndex)
        previewData = imageData
        previewFingerprint = imageData.isEmpty ? nil : DataImageView.fingerprint(for: imageData)
        self.completedSteps = completedSteps
    }

    /// 批次落定后立即释放暂存的预览图像字节以压低内存峰值，同时保留流式记录供紧随其后的揭幕收束读取。
    func clearPreviewPayload() {
        previewData = nil
        previewFingerprint = nil
        completedSteps = nil
    }

    /// 取消或失败回退时彻底复位全部流式预览状态。
    func reset() {
        activeSampleIndex = 0
        previewData = nil
        previewFingerprint = nil
        completedSteps = nil
        hasStreamedCurrentSlot = false
        streamedSlotIndices.removeAll(keepingCapacity: true)
    }

    /// 无 `@Observable` 追踪开销地查询指定槽位在本轮批次中是否收到过 SSE 中间帧。
    func didStream(slotIndex: Int) -> Bool {
        streamedSlotIndices.contains(slotIndex)
    }
}
