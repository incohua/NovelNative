import Foundation
import NovelCore
import Observation

/// 队列会话内连续递增/递减种子的推进游标：
/// 连点排队时各任务快照到同一初始 `originSeed`，前一条任务成功出图后推进 `lastCommittedSeed`，
/// 下一条同源同模式任务出队时从此游标继续顺推，既防止重复出同图扣费，又保持失败重试不跳号。
struct QueueSeedCursor: Equatable {
    let originSeed: UInt32
    let mode: SeedMode
    var lastCommittedSeed: UInt32
}

/// 独立的非阻塞生成队列子域 Model：
/// 隔离高频排队/步数进度状态，供右下角电池风状态指示器与队列管理面板细粒度订阅，避免重绘外层页面。
@MainActor
@Observable
final class GenerationQueueModel {
    private(set) var activeJob: GenerationQueueJob?
    private(set) var queuedJobs: [GenerationQueueJob] = []
    private(set) var sessionCompletedImages = 0
    private(set) var activeJobCompletedImages = 0
    private(set) var activeJobStepProgress: Double?
    @ObservationIgnored var seedCursor: QueueSeedCursor?

    /// 当前是否存在运行中或排队中的生成任务。
    var isActive: Bool {
        activeJob != nil || !queuedJobs.isEmpty
    }

    /// 尚未完成的总张数（包含正在生成任务的剩余张数 + 排队中全部任务张数）。
    var remainingImageCount: Int {
        let activeRemaining = max(0, (activeJob?.expectedImageCount ?? 0) - activeJobCompletedImages)
        let queuedTotal = queuedJobs.reduce(0) { $0 + $1.expectedImageCount }
        return activeRemaining + queuedTotal
    }

    /// 本轮队列会话的总张数（已完成 + 剩余待出）。
    var totalSessionImageCount: Int {
        sessionCompletedImages + remainingImageCount
    }

    /// 当前正在生成的张序（从 1 开始，如 `2/4` 中的 `2`）。
    var currentImageOrdinal: Int {
        let total = totalSessionImageCount
        guard total > 0 else { return 0 }
        return min(total, sessionCompletedImages + 1)
    }

    /// 供右下角紧凑圆环指示器渲染的当前张/当前任务进度（`0.06...0.97`，未知步数阶段返回 `nil` 以播放不定态旋转弧）。
    var indicatorProgress: Double? {
        guard let activeJob else { return nil }
        let expected = max(1, activeJob.expectedImageCount)
        let completed = min(activeJobCompletedImages, expected)
        if completed == 0, activeJobStepProgress == nil {
            return nil
        }
        let stepFraction = completed < expected ? min(0.95, max(0.0, activeJobStepProgress ?? 0.0)) : 0.0
        let raw = (Double(completed) + stepFraction) / Double(expected)
        return min(0.97, max(0.06, raw))
    }

    /// 将任务加入队列；若当前空闲且未指定 `forceQueued`（例如画布正在跑放大/精修等非队列加工工具），
    /// 则直接设为活跃任务并返回 `true`（调用方立即启动执行），否则排入等待队列尾部并返回 `false`。
    @discardableResult
    func enqueue(_ job: GenerationQueueJob, forceQueued: Bool = false) -> Bool {
        if !forceQueued && activeJob == nil {
            sessionCompletedImages = 0
            activeJob = job
            activeJobCompletedImages = 0
            activeJobStepProgress = nil
            return true
        }
        queuedJobs.append(job)
        return false
    }

    /// 记录当前活跃任务已完成一张成图。
    func recordActiveSampleCompleted() {
        sessionCompletedImages += 1
        activeJobCompletedImages += 1
        activeJobStepProgress = nil
    }

    /// 更新当前活跃任务单张内的步数进度比例（`0...1`）。
    func updateActiveStepProgress(_ fraction: Double?) {
        activeJobStepProgress = fraction
    }

    /// 取消等待队列中指定 ID 的单条任务。
    @discardableResult
    func cancelQueued(id: UUID) -> Bool {
        guard let index = queuedJobs.firstIndex(where: { $0.id == id }) else {
            return false
        }
        queuedJobs.remove(at: index)
        return true
    }

    /// 结束当前活跃任务并尝试取出下一条排队任务；若队列已空则返回 `nil` 并重置本轮会话统计。
    func finishActiveAndDequeueNext() -> GenerationQueueJob? {
        activeJob = nil
        activeJobCompletedImages = 0
        activeJobStepProgress = nil

        guard !queuedJobs.isEmpty else {
            sessionCompletedImages = 0
            seedCursor = nil
            return nil
        }
        let next = queuedJobs.removeFirst()
        activeJob = next
        return next
    }

    /// 停止全部任务并彻底清空队列与本轮统计。
    func resetAll() {
        activeJob = nil
        queuedJobs.removeAll()
        sessionCompletedImages = 0
        activeJobCompletedImages = 0
        activeJobStepProgress = nil
        seedCursor = nil
    }
}
