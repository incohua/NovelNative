import Foundation
import NovelCore
import Observation

/// 设置 -> 词库与预测二级页 Model：管理 Danbooru 在线补全开关与按需扩展离线数据包。
@MainActor
@Observable
final class CatalogPacksSettingsModel {
    private enum PreferenceKey {
        static let danbooruAutocompleteEnabled = "com.incohua.novelnative.preferences.danbooruAutocompleteEnabled"
    }

    private enum PackKind: Hashable, Sendable {
        case fullCatalog
        case zhDictionary
        case cooccurrence

        var failureLogPrefix: String {
            switch self {
            case .fullCatalog:
                "删除完整词库失败"
            case .zhDictionary:
                "删除中文词典失败"
            case .cooccurrence:
                "删除共现预测包失败"
            }
        }

        var failureMessage: String {
            switch self {
            case .fullCatalog:
                String(localized: "删除完整词库失败")
            case .zhDictionary:
                String(localized: "删除中文词典失败")
            case .cooccurrence:
                String(localized: "删除预测词包失败")
            }
        }
    }

    private(set) var fullCatalogPackStatus: CooccurrenceDataPackStatus = .notInstalled
    private(set) var zhDictionaryPackStatus: CooccurrenceDataPackStatus = .notInstalled
    private(set) var cooccurrencePackStatus: CooccurrenceDataPackStatus = .notInstalled
    private(set) var errorMessage: String?

    var danbooruAutocompleteEnabled = true {
        didSet {
            guard !isLoadingPreferences else { return }
            userDefaults.set(danbooruAutocompleteEnabled, forKey: PreferenceKey.danbooruAutocompleteEnabled)
        }
    }

    var onErrorChanged: ((String?) -> Void)?

    private let fullCatalogPack: any SQLiteDataPackManaging
    private let zhDictionaryPack: any SQLiteDataPackManaging
    private let cooccurrencePack: any CooccurrenceDataPackManaging
    private let userDefaults: UserDefaults
    private var isLoadingPreferences = false
    private var fullCatalogDownloadTask: Task<Void, Never>?
    private var zhDictionaryDownloadTask: Task<Void, Never>?
    private var cooccurrenceDownloadTask: Task<Void, Never>?
    private var operationGenerations: [PackKind: UInt64] = [:]

    init(
        fullCatalogPack: any SQLiteDataPackManaging,
        zhDictionaryPack: any SQLiteDataPackManaging,
        cooccurrencePack: any CooccurrenceDataPackManaging,
        userDefaults: UserDefaults
    ) {
        self.fullCatalogPack = fullCatalogPack
        self.zhDictionaryPack = zhDictionaryPack
        self.cooccurrencePack = cooccurrencePack
        self.userDefaults = userDefaults
    }

    var fullCatalogArchiveBytes: Int64 {
        fullCatalogPack.archiveSizeBytes
    }

    var zhDictionaryArchiveBytes: Int64 {
        zhDictionaryPack.archiveSizeBytes
    }

    var cooccurrenceArchiveBytes: Int64 {
        cooccurrencePack.archiveSizeBytes
    }

    var installedPackCount: Int {
        [fullCatalogPackStatus, zhDictionaryPackStatus, cooccurrencePackStatus]
            .filter(\.isInstalled)
            .count
    }

    var summary: String {
        let statuses = [fullCatalogPackStatus, zhDictionaryPackStatus, cooccurrencePackStatus]
        if statuses.contains(where: { status in
            if case .downloading = status { return true }
            return false
        }) {
            return String(localized: "下载中…")
        }
        if statuses.contains(where: { status in
            if case .verifying = status { return true }
            return false
        }) {
            return String(localized: "校验中…")
        }
        let installedCount = installedPackCount
        if installedCount > 0 {
            return String(localized: "已装 \(installedCount) 项")
        }
        return String(localized: "内置词库")
    }

    func load() {
        isLoadingPreferences = true
        if userDefaults.object(forKey: PreferenceKey.danbooruAutocompleteEnabled) != nil {
            danbooruAutocompleteEnabled = userDefaults.bool(forKey: PreferenceKey.danbooruAutocompleteEnabled)
        } else {
            danbooruAutocompleteEnabled = true
        }
        isLoadingPreferences = false

        Task { [weak self] in
            await self?.refreshStatuses()
        }
    }

    func refreshStatuses() async {
        async let fullStatus = fullCatalogPack.currentStatus()
        async let zhStatus = zhDictionaryPack.currentStatus()
        async let coocStatus = cooccurrencePack.currentStatus()
        fullCatalogPackStatus = await fullStatus
        zhDictionaryPackStatus = await zhStatus
        cooccurrencePackStatus = await coocStatus
    }

    func refreshCooccurrenceStatus() async {
        cooccurrencePackStatus = await cooccurrencePack.currentStatus()
    }

    func downloadFullCatalogPack() {
        startPackDownload(kind: .fullCatalog)
    }

    func cancelFullCatalogPackDownload() {
        cancelPackDownload(kind: .fullCatalog)
    }

    func removeFullCatalogPack() async {
        await removePack(kind: .fullCatalog)
    }

    func downloadZhDictionaryPack() {
        startPackDownload(kind: .zhDictionary)
    }

    func cancelZhDictionaryPackDownload() {
        cancelPackDownload(kind: .zhDictionary)
    }

    func removeZhDictionaryPack() async {
        await removePack(kind: .zhDictionary)
    }

    func downloadCooccurrencePack() {
        startPackDownload(kind: .cooccurrence)
    }

    func cancelCooccurrencePackDownload() {
        cancelPackDownload(kind: .cooccurrence)
    }

    func removeCooccurrencePack() async {
        await removePack(kind: .cooccurrence)
    }

    private func startPackDownload(kind: PackKind) {
        let current = status(for: kind)
        guard !current.isBusy && !current.isInstalled else { return }
        updateError(nil)
        let generation = bumpGeneration(for: kind)
        task(for: kind)?.cancel()
        setStatus(
            .downloading(progress: 0, receivedBytes: 0, totalBytes: archiveBytes(for: kind)),
            for: kind
        )
        let newTask = Task { [weak self] in
            guard let self else { return }
            do throws(CooccurrenceDataPackError) {
                let finalStatus = try await self.installPack(kind: kind) { [weak self] updated in
                    Task { @MainActor [weak self] in
                        guard let self, self.isCurrentGeneration(generation, for: kind) else { return }
                        self.setStatus(updated, for: kind)
                    }
                }
                guard self.isCurrentGeneration(generation, for: kind) else { return }
                self.setStatus(finalStatus, for: kind)
                self.updateError(nil)
            } catch .cancelled {
                guard self.isCurrentGeneration(generation, for: kind) else { return }
                let refreshed = await self.fetchStatus(for: kind)
                guard self.isCurrentGeneration(generation, for: kind) else { return }
                self.setStatus(refreshed, for: kind)
            } catch {
                guard self.isCurrentGeneration(generation, for: kind) else { return }
                let refreshed = await self.fetchStatus(for: kind)
                guard self.isCurrentGeneration(generation, for: kind) else { return }
                self.setStatus(refreshed, for: kind)
                let message: String
                if case .failed(let packError) = refreshed {
                    message = APIErrorMessage.message(for: packError)
                } else {
                    message = APIErrorMessage.message(for: error)
                }
                self.updateError(message)
            }
        }
        setTask(newTask, for: kind)
    }

    private func cancelPackDownload(kind: PackKind) {
        let generation = bumpGeneration(for: kind)
        task(for: kind)?.cancel()
        setTask(nil, for: kind)
        if !status(for: kind).isInstalled {
            setStatus(.notInstalled, for: kind)
        }
        Task { [weak self] in
            guard let self else { return }
            await self.cancelPackOperation(for: kind)
            let refreshed = await self.fetchStatus(for: kind)
            guard self.isCurrentGeneration(generation, for: kind) else { return }
            self.setStatus(refreshed, for: kind)
        }
    }

    private func removePack(kind: PackKind) async {
        let generation = bumpGeneration(for: kind)
        task(for: kind)?.cancel()
        setTask(nil, for: kind)
        do {
            try await uninstallPack(for: kind)
            guard isCurrentGeneration(generation, for: kind) else { return }
            setStatus(.notInstalled, for: kind)
            updateError(nil)
        } catch {
            guard isCurrentGeneration(generation, for: kind) else { return }
            Log.storage.error("\(kind.failureLogPrefix, privacy: .public): \(String(describing: error))")
            updateError(kind.failureMessage)
        }
    }

    private func bumpGeneration(for kind: PackKind) -> UInt64 {
        let next = (operationGenerations[kind] ?? 0) &+ 1
        operationGenerations[kind] = next
        return next
    }

    private func isCurrentGeneration(_ generation: UInt64, for kind: PackKind) -> Bool {
        operationGenerations[kind] == generation
    }

    private func archiveBytes(for kind: PackKind) -> Int64 {
        switch kind {
        case .fullCatalog:
            fullCatalogArchiveBytes
        case .zhDictionary:
            zhDictionaryArchiveBytes
        case .cooccurrence:
            cooccurrenceArchiveBytes
        }
    }

    private func status(for kind: PackKind) -> CooccurrenceDataPackStatus {
        switch kind {
        case .fullCatalog:
            fullCatalogPackStatus
        case .zhDictionary:
            zhDictionaryPackStatus
        case .cooccurrence:
            cooccurrencePackStatus
        }
    }

    private func setStatus(_ status: CooccurrenceDataPackStatus, for kind: PackKind) {
        switch kind {
        case .fullCatalog:
            fullCatalogPackStatus = status
        case .zhDictionary:
            zhDictionaryPackStatus = status
        case .cooccurrence:
            cooccurrencePackStatus = status
        }
    }

    private func task(for kind: PackKind) -> Task<Void, Never>? {
        switch kind {
        case .fullCatalog:
            fullCatalogDownloadTask
        case .zhDictionary:
            zhDictionaryDownloadTask
        case .cooccurrence:
            cooccurrenceDownloadTask
        }
    }

    private func setTask(_ task: Task<Void, Never>?, for kind: PackKind) {
        switch kind {
        case .fullCatalog:
            fullCatalogDownloadTask = task
        case .zhDictionary:
            zhDictionaryDownloadTask = task
        case .cooccurrence:
            cooccurrenceDownloadTask = task
        }
    }

    private func fetchStatus(for kind: PackKind) async -> CooccurrenceDataPackStatus {
        switch kind {
        case .fullCatalog:
            await fullCatalogPack.currentStatus()
        case .zhDictionary:
            await zhDictionaryPack.currentStatus()
        case .cooccurrence:
            await cooccurrencePack.currentStatus()
        }
    }

    private func installPack(
        kind: PackKind,
        onProgress: @escaping @Sendable (CooccurrenceDataPackStatus) -> Void
    ) async throws(CooccurrenceDataPackError) -> CooccurrenceDataPackStatus {
        switch kind {
        case .fullCatalog:
            try await fullCatalogPack.install(onProgress: onProgress)
        case .zhDictionary:
            try await zhDictionaryPack.install(onProgress: onProgress)
        case .cooccurrence:
            try await cooccurrencePack.install(onProgress: onProgress)
        }
    }

    private func cancelPackOperation(for kind: PackKind) async {
        switch kind {
        case .fullCatalog:
            await fullCatalogPack.cancelDownload()
        case .zhDictionary:
            await zhDictionaryPack.cancelDownload()
        case .cooccurrence:
            await cooccurrencePack.cancelDownload()
        }
    }

    private func uninstallPack(for kind: PackKind) async throws {
        switch kind {
        case .fullCatalog:
            try await fullCatalogPack.uninstall()
        case .zhDictionary:
            try await zhDictionaryPack.uninstall()
        case .cooccurrence:
            try await cooccurrencePack.uninstall()
        }
    }

    private func updateError(_ message: String?) {
        errorMessage = message
        onErrorChanged?(message)
    }
}

#if DEBUG
    extension CatalogPacksSettingsModel {
        static func preview(
            dependencies: AppDependencies = .preview(),
            userDefaults: UserDefaults? = nil
        ) -> CatalogPacksSettingsModel {
            CatalogPacksSettingsModel(
                fullCatalogPack: dependencies.fullCatalogPack,
                zhDictionaryPack: dependencies.zhDictionaryPack,
                cooccurrencePack: dependencies.cooccurrencePack,
                userDefaults: userDefaults ?? SettingsModel.makePreviewUserDefaults()
            )
        }
    }
#endif
