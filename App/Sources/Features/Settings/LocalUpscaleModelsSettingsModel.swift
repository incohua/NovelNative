import Foundation
import NovelCore
import Observation

/// 设置 -> 本地放大模型二级页子域 Model，与 `CatalogPacksSettingsModel` 同构管理按需下载模型资产。
@MainActor
@Observable
final class LocalUpscaleModelsSettingsModel {
    private(set) var statuses: [LocalUpscalerModelID: LocalUpscalerModelStatus] = [:]
    private(set) var totalInstalledBytes: Int64 = 0
    private(set) var errorMessage: String?

    var onErrorChanged: ((String?) -> Void)?

    private let modelStore: any LocalUpscalerModelManaging
    private var downloadTasks: [LocalUpscalerModelID: Task<Void, Never>] = [:]
    private var operationGenerations: [LocalUpscalerModelID: UInt64] = [:]

    init(modelStore: any LocalUpscalerModelManaging) {
        self.modelStore = modelStore
    }

    func status(for id: LocalUpscalerModelID) -> LocalUpscalerModelStatus {
        statuses[id] ?? .notInstalled
    }

    func spec(for id: LocalUpscalerModelID) -> LocalUpscalerModelSpec {
        modelStore.spec(for: id)
    }

    var installedCount: Int {
        statuses.values.filter(\.isInstalled).count
    }

    var hasAnyInstalledModel: Bool {
        installedCount > 0
    }

    var summary: String {
        if statuses.values.contains(where: {
            if case .downloading = $0 { return true }
            return false
        }) {
            return String(localized: "下载中…")
        }
        if statuses.values.contains(where: {
            if case .verifying = $0 { return true }
            return false
        }) {
            return String(localized: "校验中…")
        }
        let count = installedCount
        if count > 0 {
            return String(localized: "已装 \(count) 项")
        }
        return String(localized: "按需下载")
    }

    func load() {
        Task { [weak self] in
            await self?.refreshStatuses()
        }
    }

    func refreshStatuses() async {
        let fetched = await modelStore.allStatuses()
        statuses = fetched
        totalInstalledBytes = fetched.values.reduce(0) { sum, status in
            if case .installed(let bytes) = status {
                return sum + bytes
            }
            return sum
        }
    }

    func download(_ id: LocalUpscalerModelID) {
        clearError()
        let generation = nextGeneration(for: id)
        downloadTasks[id]?.cancel()
        downloadTasks[id] = Task { [weak self] in
            guard let self else { return }
            do {
                let finalStatus = try await self.modelStore.install(id) { [weak self] progressStatus in
                    Task { @MainActor [weak self] in
                        guard let self, self.operationGenerations[id] == generation else { return }
                        self.statuses[id] = progressStatus
                    }
                }
                guard self.operationGenerations[id] == generation else { return }
                self.statuses[id] = finalStatus
                self.recomputeTotalBytes()
            } catch LocalUpscalerModelError.cancelled {
                guard self.operationGenerations[id] == generation else { return }
                await self.refreshStatuses()
            } catch let error as LocalUpscalerModelError {
                guard self.operationGenerations[id] == generation else { return }
                self.statuses[id] = .failed(error)
                self.setError(LocalUpscaleLabels.errorMessage(for: error))
            } catch {
                guard self.operationGenerations[id] == generation else { return }
                self.statuses[id] = .failed(.ioFailed)
                self.setError(LocalUpscaleLabels.errorMessage(for: .ioFailed))
            }
            if self.operationGenerations[id] == generation {
                self.downloadTasks.removeValue(forKey: id)
            }
        }
    }

    func cancelDownload(_ id: LocalUpscalerModelID) {
        _ = nextGeneration(for: id)
        downloadTasks.removeValue(forKey: id)?.cancel()
        Task { [weak self] in
            guard let self else { return }
            await self.modelStore.cancelDownload(for: id)
            await self.refreshStatuses()
        }
    }

    func remove(_ id: LocalUpscalerModelID) async {
        clearError()
        _ = nextGeneration(for: id)
        downloadTasks.removeValue(forKey: id)?.cancel()
        do {
            try await modelStore.remove(id)
            await refreshStatuses()
        } catch {
            Log.storage.error("删除本地超分模型失败: \(String(describing: error))")
            setError(String(localized: "删除模型失败"))
        }
    }

    func removeAll() async {
        clearError()
        for id in LocalUpscalerModelID.allCases {
            _ = nextGeneration(for: id)
            downloadTasks.removeValue(forKey: id)?.cancel()
        }
        do {
            try await modelStore.removeAll()
            await refreshStatuses()
        } catch {
            Log.storage.error("清空本地超分模型失败: \(String(describing: error))")
            setError(String(localized: "清空本地模型失败"))
        }
    }

    // MARK: - Private

    private func nextGeneration(for id: LocalUpscalerModelID) -> UInt64 {
        let next = (operationGenerations[id] ?? 0) &+ 1
        operationGenerations[id] = next
        return next
    }

    private func recomputeTotalBytes() {
        totalInstalledBytes = statuses.values.reduce(0) { sum, status in
            if case .installed(let bytes) = status {
                return sum + bytes
            }
            return sum
        }
    }

    private func setError(_ message: String) {
        errorMessage = message
        onErrorChanged?(message)
    }

    private func clearError() {
        errorMessage = nil
        onErrorChanged?(nil)
    }
}
