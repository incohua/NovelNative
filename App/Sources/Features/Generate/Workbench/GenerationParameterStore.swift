import Foundation
import NovelCore

/// 首页生成参数自动记忆与自定义参数预设持久化存储：
/// 正式包写入注入的 `UserDefaults`，预览与单测使用内存隔离；预设列表严格按数组顺序保序存储与容错解码。
@MainActor
final class GenerationParameterStore {
    private let lastParametersKey = "com.incohua.novelnative.generate.lastParameters.v1"
    private let presetsKey = "com.incohua.novelnative.generate.parameterPresets.v1"
    private let userDefaults: UserDefaults?
    private var memoryLastParameters: GenerationParameterSnapshot?
    private var memoryPresets: [GenerationParameterPreset] = []

    init(userDefaults: UserDefaults?) {
        self.userDefaults = userDefaults
    }

    #if DEBUG
        static func inMemory(
            lastParameters: GenerationParameterSnapshot? = nil,
            presets: [GenerationParameterPreset] = []
        ) -> GenerationParameterStore {
            let store = GenerationParameterStore(userDefaults: nil)
            store.memoryLastParameters = lastParameters
            store.memoryPresets = presets
            return store
        }
    #endif

    func loadLastParameters() -> GenerationParameterSnapshot? {
        guard let userDefaults else {
            return memoryLastParameters
        }
        guard let data = userDefaults.data(forKey: lastParametersKey) else {
            return nil
        }
        do {
            return try JSONDecoder().decode(GenerationParameterSnapshot.self, from: data)
        } catch {
            Log.storage.error("读取上次生成参数失败: \(String(describing: error))")
            return nil
        }
    }

    func saveLastParameters(_ snapshot: GenerationParameterSnapshot) {
        guard let userDefaults else {
            memoryLastParameters = snapshot
            return
        }
        do {
            let data = try JSONEncoder().encode(snapshot)
            userDefaults.set(data, forKey: lastParametersKey)
        } catch {
            Log.storage.error("保存上次生成参数失败: \(String(describing: error))")
        }
    }

    func loadPresets() -> [GenerationParameterPreset] {
        guard let userDefaults else {
            return memoryPresets
        }
        guard let data = userDefaults.data(forKey: presetsKey) else {
            return []
        }
        do {
            let decoded = try JSONDecoder().decode(LossyDecodableArray<GenerationParameterPreset>.self, from: data)
            if decoded.droppedCount > 0 {
                Log.storage.error("读取参数预设时跳过 \(decoded.droppedCount, privacy: .public) 条损坏记录")
            }
            return decoded.elements
        } catch {
            Log.storage.error("读取参数预设失败: \(String(describing: error))")
            return []
        }
    }

    func savePresets(_ presets: [GenerationParameterPreset]) {
        guard let userDefaults else {
            memoryPresets = presets
            return
        }
        do {
            let data = try JSONEncoder().encode(presets)
            userDefaults.set(data, forKey: presetsKey)
        } catch {
            Log.storage.error("保存参数预设失败: \(String(describing: error))")
        }
    }
}
