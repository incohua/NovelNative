import Foundation

/// Director Tools（`/ai/augment-image`）支持的操作类型。
public enum DirectorToolKind: String, Codable, CaseIterable, Sendable {
    case lineart
    case sketch
    case backgroundRemoval = "bg-removal"
    case emotion
    case declutter
    /// 去杂物与文字但保留漫画对话框气泡。
    case declutterKeepBubbles = "declutter-keep-bubbles"
    case colorize
}
