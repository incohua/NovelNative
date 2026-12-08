import Foundation

/// 噪声调度表。
public enum NoiseSchedule: String, Codable, CaseIterable, Sendable {
    case native
    case karras
    case exponential
    case polyexponential
}
