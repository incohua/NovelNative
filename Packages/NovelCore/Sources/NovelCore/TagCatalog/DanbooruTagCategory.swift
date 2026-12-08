import Foundation

/// Danbooru 标签分类枚举，兼容 e621 扩展分类码映射。
public enum DanbooruTagCategory: Int, Codable, CaseIterable, Sendable {
    case general = 0
    case artist = 1
    case copyright = 3
    case character = 4
    case meta = 5
    case other = -1

    /// 将数据库中的 Danbooru / e621 分类整数值归一化为标准分类。
    public init(rawCategoryCode: Int) {
        switch rawCategoryCode {
        case 0, 7, 12:
            self = .general
        case 1, 8:
            self = .artist
        case 3, 10:
            self = .copyright
        case 4, 11:
            self = .character
        case 5, 14:
            self = .meta
        default:
            self = .other
        }
    }

    /// 对应内置 / Aaalice 合并词库中的全部源分类码（含 Danbooru 与 e621 映射）。
    public var catalogCategoryCodes: [Int] {
        switch self {
        case .general:
            [0, 7, 12]
        case .artist:
            [1, 8]
        case .copyright:
            [3, 10]
        case .character:
            [4, 11]
        case .meta:
            [5, 14]
        case .other:
            []
        }
    }

    /// 对应 Danbooru 公开 API 的 `search[category]` 数值；扩展分类返回 `nil`。
    public var danbooruAPICode: Int? {
        switch self {
        case .general: 0
        case .artist: 1
        case .copyright: 3
        case .character: 4
        case .meta: 5
        case .other: nil
        }
    }
}
