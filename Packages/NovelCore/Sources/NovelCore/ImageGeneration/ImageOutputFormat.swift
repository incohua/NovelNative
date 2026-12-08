import Foundation

/// 图像输出封装格式。
public enum ImageOutputFormat: String, Codable, CaseIterable, Sendable {
    case png
    case webp
    case jpeg
}
