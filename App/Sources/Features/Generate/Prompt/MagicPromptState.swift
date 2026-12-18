import Foundation

/// 提示词 AI 魔法整理状态机：将「空闲 / 运行中 / 可撤销」与分段和原文备份绑定为单一真相。
enum MagicPromptState: Equatable, Sendable {
    case idle
    case running(PromptSegment)
    case canUndo(PromptSegment, previousText: String)

    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    func isRunning(for segment: PromptSegment) -> Bool {
        if case .running(let active) = self { return active == segment }
        return false
    }

    func canUndo(for segment: PromptSegment) -> Bool {
        if case .canUndo(let savedSegment, _) = self { return savedSegment == segment }
        return false
    }

    func previousText(for segment: PromptSegment) -> String? {
        if case .canUndo(let savedSegment, let previousText) = self, savedSegment == segment {
            return previousText
        }
        return nil
    }

    var undoPayload: (segment: PromptSegment, previousText: String)? {
        if case .canUndo(let segment, let previousText) = self {
            return (segment, previousText)
        }
        return nil
    }
}
