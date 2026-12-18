import Foundation

/// 待提交的配方删除快照（支持在超时落盘前无损撤销恢复原位、激活态及关联封面/Vibe 文件）。
nonisolated struct StylePresetUndoDeletion: Identifiable, Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        let preset: StylePreset
        let originalIndex: Int
    }

    let id: UUID
    let entries: [Entry]
    let previousActiveStylePresetID: UUID?
    let previousComparisonStylePresetID: UUID?

    init(
        id: UUID = UUID(),
        entries: [Entry],
        previousActiveStylePresetID: UUID?,
        previousComparisonStylePresetID: UUID? = nil
    ) {
        self.id = id
        self.entries = entries
        self.previousActiveStylePresetID = previousActiveStylePresetID
        self.previousComparisonStylePresetID = previousComparisonStylePresetID
    }

    var referencedRecipeImageFileNames: [String] {
        entries.flatMap { $0.preset.referencedRecipeImageFileNames }
    }

    @MainActor
    var bannerMessage: String {
        if entries.count == 1, let single = entries.first {
            return String(localized: "已删除「\(single.preset.name)」")
        }
        return String(localized: "已删除 \(entries.count.formatted()) 个配方")
    }
}
