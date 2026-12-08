import Foundation

/// 生成页种子演进模式：每次随机、锁定固定、逐张递增（+1）或逐张递减（-1）。
enum SeedMode: CaseIterable, Equatable, Sendable {
    case random
    case locked
    case increment
    case decrement

    var next: SeedMode {
        switch self {
        case .random:
            return .locked
        case .locked:
            return .increment
        case .increment:
            return .decrement
        case .decrement:
            return .random
        }
    }

    /// 原地输入条内仅在非随机态间循环：固定 → 递增 → 递减 → 固定。
    var nextNonRandom: SeedMode {
        switch self {
        case .random, .decrement:
            return .locked
        case .locked:
            return .increment
        case .increment:
            return .decrement
        }
    }
}
