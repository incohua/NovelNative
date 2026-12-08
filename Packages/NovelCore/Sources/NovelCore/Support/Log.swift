import OSLog

/// 统一的日志入口。按 category 分类，在 Console.app 里用 subsystem 过滤。
///
/// token、提示词原文、图片数据一律不进日志；动态值默认是 private，只有确定不敏感的才标 `.public`。
public enum Log {
    public static let subsystem = "com.incohua.novelnative"

    public static let network = Logger(subsystem: subsystem, category: "network")
    public static let storage = Logger(subsystem: subsystem, category: "storage")
    public static let ui = Logger(subsystem: subsystem, category: "ui")
}
