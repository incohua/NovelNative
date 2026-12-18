import Foundation

/// 按模型实测稳定性声明的 Core ML 计算单元策略（与 CoreML 框架解耦，由 App 层映射至 `MLComputeUnits`）。
public enum LocalUpscalerComputeUnits: String, Codable, Hashable, Sendable {
    /// 允许使用 Apple Neural Engine + GPU + CPU（适用于 SPAN、RCAN、FBCNN）。
    case all
    /// 限定使用 Metal GPU + CPU，绕开 ANE FP16 精度溢出与回退（适用于 RealPLKSR）。
    case cpuAndGPU
}
