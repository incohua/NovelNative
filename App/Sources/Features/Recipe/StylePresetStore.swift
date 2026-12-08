import Foundation
import NovelCore

/// 画风预设持久化存储（默认使用 UserDefaults，预览与测试使用内存隔离）。
@MainActor
final class StylePresetStore {
    private let storageKey = "com.incohua.novelnative.stylePresets.v1"
    private let userDefaults: UserDefaults?
    private var memoryPresets: [StylePreset] = []

    init(userDefaults: UserDefaults?) {
        self.userDefaults = userDefaults
    }

    #if DEBUG
        static func inMemory(_ initial: [StylePreset] = []) -> StylePresetStore {
            let store = StylePresetStore(userDefaults: nil)
            store.memoryPresets = initial
            return store
        }
    #endif

    func loadAll() -> [StylePreset] {
        guard let userDefaults else {
            return memoryPresets
        }
        guard let data = userDefaults.data(forKey: storageKey) else {
            return []
        }
        do {
            let decoded = try JSONDecoder().decode(LossyDecodableArray<StylePreset>.self, from: data)
            if decoded.droppedCount > 0 {
                Log.storage.error("读取画风预设时跳过 \(decoded.droppedCount, privacy: .public) 条损坏记录")
            }
            return decoded.elements
        } catch {
            Log.storage.error("读取画风预设失败: \(String(describing: error))")
            return []
        }
    }

    func saveAll(_ presets: [StylePreset]) {
        guard let userDefaults else {
            memoryPresets = presets
            return
        }
        do {
            let data = try JSONEncoder().encode(presets)
            userDefaults.set(data, forKey: storageKey)
        } catch {
            Log.storage.error("保存画风预设失败: \(String(describing: error))")
        }
    }
}
