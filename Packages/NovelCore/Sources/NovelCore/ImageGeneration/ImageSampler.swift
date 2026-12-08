import Foundation

/// 图像采样器。
public enum ImageSampler: String, Codable, CaseIterable, Sendable {
    case euler = "k_euler"
    case eulerAncestral = "k_euler_ancestral"
    case dpmpp2SAncestral = "k_dpmpp_2s_ancestral"
    case dpmpp2M = "k_dpmpp_2m"
    case dpmppSDE = "k_dpmpp_sde"
    case dpmpp2MSDE = "k_dpmpp_2m_sde"
    /// V3 时代遗留采样器，仅保留用于历史图库快照与原图元数据解码兼容，不在 V4.5/V5 选择器中暴露。
    case ddimV3 = "ddim_v3"

    /// 供 V4.5 / V5 界面选择器展示的现代采样器列表（排除已废弃的 `ddim_v3`）。
    public static let selectableSamplers: [ImageSampler] = [
        .euler,
        .eulerAncestral,
        .dpmpp2SAncestral,
        .dpmpp2M,
        .dpmppSDE,
        .dpmpp2MSDE,
    ]
}
