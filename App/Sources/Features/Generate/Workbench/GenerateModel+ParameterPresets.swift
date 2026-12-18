import Foundation
import NovelCore

/// 首页自定义参数预设管理扩展：支持另存、套用、重命名、覆盖更新、保序重排与删除，始终严格保持预设与参数组织顺序。
extension GenerateModel {
    /// 当前参数快照。
    var currentParameterSnapshot: GenerationParameterSnapshot {
        GenerationParameterSnapshot(from: params)
    }

    /// 若当前生成参数与某个已存自定义预设完全一致，返回首个匹配预设的 ID。
    var matchingParameterPresetID: UUID? {
        let current = currentParameterSnapshot
        return parameterPresets.first { $0.parameters == current }?.id
    }

    /// 当前命中的自定义参数预设（用于参数面板顶行展示）。
    var matchingParameterPreset: GenerationParameterPreset? {
        guard let id = matchingParameterPresetID else { return nil }
        return parameterPresets.first { $0.id == id }
    }

    /// 将当前生成参数另存为新的自定义预设（按追加顺序排在末尾，不打乱已有预设顺序）。
    @discardableResult
    func saveCurrentParametersAsPreset(name rawName: String) -> GenerationParameterPreset? {
        saveParameterPreset(
            id: nil,
            name: rawName,
            parameters: currentParameterSnapshot,
            applyImmediately: false
        )
    }

    /// 新建或原地更新自定义参数预设（支持通过独立编辑页直接调整质量词/负面词预设与全部采样参数，并可选同步套用至当前工作台）。
    @discardableResult
    func saveParameterPreset(
        id: UUID?,
        name rawName: String,
        parameters: GenerationParameterSnapshot,
        applyImmediately: Bool = false
    ) -> GenerationParameterPreset? {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var updated = parameterPresets
        let saved: GenerationParameterPreset
        if let id, let index = updated.firstIndex(where: { $0.id == id }) {
            updated[index].name = trimmed
            updated[index].parameters = parameters
            saved = updated[index]
        } else {
            let created = GenerationParameterPreset(
                name: trimmed,
                parameters: parameters
            )
            updated.append(created)
            saved = created
        }
        replaceParameterPresets(updated)
        if applyImmediately {
            applyParameterSnapshot(parameters)
        }
        flushPendingParameterPersistence()
        return saved
    }

    /// 套用指定自定义参数预设，保留当前提示词、多角色、种子、参考图与已选画风配方，并自动更新上次记忆参数。
    @discardableResult
    func applyParameterPreset(id: UUID) -> Bool {
        guard let preset = parameterPresets.first(where: { $0.id == id }) else {
            return false
        }
        applyParameterSnapshot(preset.parameters)
        flushPendingParameterPersistence()
        return true
    }

    /// 原地重命名自定义参数预设，严格保持原有排列顺序不变。
    @discardableResult
    func renameParameterPreset(id: UUID, to rawName: String) -> Bool {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard let index = parameterPresets.firstIndex(where: { $0.id == id }) else {
            return false
        }
        var updated = parameterPresets
        updated[index].name = trimmed
        replaceParameterPresets(updated)
        return true
    }

    /// 使用当前工作台参数原地覆盖更新指定预设，严格保持原有排列顺序不变。
    @discardableResult
    func overwriteParameterPresetWithCurrentParameters(id: UUID) -> Bool {
        guard let index = parameterPresets.firstIndex(where: { $0.id == id }) else {
            return false
        }
        var updated = parameterPresets
        updated[index].parameters = currentParameterSnapshot
        replaceParameterPresets(updated)
        flushPendingParameterPersistence()
        return true
    }

    /// 拖拽重排自定义参数预设并持久化最新顺序。
    func moveParameterPresets(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        var updated = parameterPresets
        updated.move(fromOffsets: offsets, toOffset: destination)
        replaceParameterPresets(updated)
    }

    /// 删除指定自定义参数预设。
    func deleteParameterPreset(id: UUID) {
        var updated = parameterPresets
        let originalCount = updated.count
        updated.removeAll { $0.id == id }
        guard updated.count != originalCount else { return }
        replaceParameterPresets(updated)
    }

    /// 批量按索引删除自定义参数预设。
    func deleteParameterPresets(at offsets: IndexSet) {
        var updated = parameterPresets
        updated.remove(atOffsets: offsets)
        replaceParameterPresets(updated)
    }
}
