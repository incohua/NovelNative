import Foundation
import NovelCore
import Observation

@MainActor
@Observable
final class SettingsModel {
    static let minTimeoutSeconds = 15
    static let maxTimeoutSeconds = 600
    static let defaultTimeoutSeconds = 180

    private enum PreferenceKey {
        static let streamingEnabled = "com.incohua.novelnative.preferences.streamingEnabled"
        static let outputFormat = "com.incohua.novelnative.preferences.outputFormat"
        static let requestTimeoutSeconds = "com.incohua.novelnative.preferences.requestTimeoutSeconds"
    }

    private(set) var profiles: [ServerProfile] = [.official]
    private(set) var activeServerID: UUID = ServerProfile.official.id
    private(set) var subscription: UserSubscription?
    private(set) var isRefreshingSubscription = false
    private(set) var storageBytes: Int64 = 0
    private(set) var hasConfiguredActiveToken = false
    private(set) var errorMessage: String?

    var pendingSettingsDestination: SettingsDestination?

    var streamingEnabled = true {
        didSet {
            guard !isLoadingPreferences else { return }
            userDefaults.set(streamingEnabled, forKey: PreferenceKey.streamingEnabled)
        }
    }

    var defaultOutputFormat: ImageOutputFormat = .png {
        didSet {
            guard !isLoadingPreferences else { return }
            userDefaults.set(defaultOutputFormat.rawValue, forKey: PreferenceKey.outputFormat)
        }
    }

    var requestTimeoutSeconds: Int = SettingsModel.defaultTimeoutSeconds {
        didSet {
            let clamped = Self.clampTimeout(requestTimeoutSeconds)
            if requestTimeoutSeconds != clamped {
                requestTimeoutSeconds = clamped
                return
            }
            guard !isLoadingPreferences else { return }
            userDefaults.set(clamped, forKey: PreferenceKey.requestTimeoutSeconds)
        }
    }

    var activeEditorDraft: ServerEditorDraft? {
        didSet {
            if activeEditorDraft?.id != oldValue?.id {
                activeConnectionTestID = nil
            }
        }
    }
    var connectionTestResult: ServerConnectionTestResult = .idle
    var onClearGalleryStorage: (() -> Void)?

    let catalogPacks: CatalogPacksSettingsModel
    let llm: LLMSettingsModel
    let translation: TranslationSettingsModel
    let localUpscaleModels: LocalUpscaleModelsSettingsModel

    private let credentials: any CredentialStore
    private let servers: any ServerProfileStore
    private let http: any HTTPClient
    private let imageFiles: any GalleryImageFileStore
    private let userDefaults: UserDefaults
    private var isLoadingPreferences = false
    private var activeConnectionTestID: UUID?
    private var subscriptionRefreshGeneration = 0
    private var storageUsageTask: Task<Void, Never>?

    init(
        credentials: any CredentialStore,
        servers: any ServerProfileStore,
        http: any HTTPClient,
        imageFiles: any GalleryImageFileStore,
        catalogPacks: CatalogPacksSettingsModel,
        llm: LLMSettingsModel,
        translation: TranslationSettingsModel,
        localUpscaleModels: LocalUpscaleModelsSettingsModel,
        userDefaults: UserDefaults
    ) {
        self.credentials = credentials
        self.servers = servers
        self.http = http
        self.imageFiles = imageFiles
        self.catalogPacks = catalogPacks
        self.llm = llm
        self.translation = translation
        self.localUpscaleModels = localUpscaleModels
        self.userDefaults = userDefaults

        llm.onConfigurationChanged = { [weak translation] in
            translation?.clearCache()
        }
        catalogPacks.onErrorChanged = { [weak self] message in
            self?.errorMessage = message
        }
        localUpscaleModels.onErrorChanged = { [weak self] message in
            self?.errorMessage = message
        }
    }

    var activeProfile: ServerProfile {
        profiles.first { $0.id == activeServerID } ?? .official
    }

    var isOfficialSelected: Bool {
        activeProfile.kind == .official
    }

    var supportsSubscriptionForActiveProfile: Bool {
        activeProfile.supportsSubscriptionQuery
    }

    /// 当前服务是否应展示官方样式的点数/Opus 费率信息（官方服务或已成功拉取余额的兼容中转）。
    var hasSubscriptionMetrics: Bool {
        isOfficialSelected || subscription != nil
    }

    func load() {
        isLoadingPreferences = true
        if userDefaults.object(forKey: PreferenceKey.streamingEnabled) != nil {
            streamingEnabled = userDefaults.bool(forKey: PreferenceKey.streamingEnabled)
        } else {
            streamingEnabled = true
        }
        if let rawFormat = userDefaults.string(forKey: PreferenceKey.outputFormat),
            let parsed = ImageOutputFormat(rawValue: rawFormat)
        {
            defaultOutputFormat = parsed
        } else {
            defaultOutputFormat = .png
        }
        if userDefaults.object(forKey: PreferenceKey.requestTimeoutSeconds) != nil {
            requestTimeoutSeconds = Self.clampTimeout(
                userDefaults.integer(forKey: PreferenceKey.requestTimeoutSeconds)
            )
        } else {
            requestTimeoutSeconds = Self.defaultTimeoutSeconds
        }
        isLoadingPreferences = false

        do {
            profiles = try servers.allProfiles()
            let active = try servers.activeProfile()
            activeServerID = active.id
            let savedToken = try credentials.token(for: active.id) ?? ""
            hasConfiguredActiveToken = !savedToken.isEmpty
            errorMessage = nil
        } catch {
            Log.storage.error("加载服务器配置失败: \(String(describing: error))")
            profiles = [.official]
            activeServerID = ServerProfile.official.id
            hasConfiguredActiveToken = false
            errorMessage = String(localized: "无法读取已保存的配置")
        }

        llm.load()
        localUpscaleModels.load()
        translation.load()
        reloadStorageUsage()
        catalogPacks.load()
    }

    @ObservationIgnored internal var hasPendingStorageUsageReload: Bool {
        storageUsageTask != nil
    }

    func reloadStorageUsage() {
        if let diskStore = imageFiles as? ApplicationSupportImageFileStore {
            storageUsageTask?.cancel()
            storageUsageTask = Task { [weak self] in
                let bytes = await Self.computeDiskStorageBytes(store: diskStore)
                guard !Task.isCancelled, let self else { return }
                self.storageBytes = bytes
                self.storageUsageTask = nil
            }
            return
        }
        do {
            storageBytes = try imageFiles.totalAllocatedBytes()
        } catch {
            Log.storage.error("统计图片占用空间失败: \(String(describing: error))")
            storageBytes = 0
        }
    }

    @concurrent
    private static func computeDiskStorageBytes(store: ApplicationSupportImageFileStore) async -> Int64 {
        do {
            return try store.totalAllocatedBytes()
        } catch {
            Log.storage.error("后台统计图片占用空间失败: \(String(describing: error))")
            return 0
        }
    }

    private func invalidateSubscriptionRefresh() {
        subscriptionRefreshGeneration += 1
        isRefreshingSubscription = false
        subscription = nil
    }

    func selectServer(_ id: UUID) {
        guard profiles.contains(where: { $0.id == id }) else { return }
        servers.setSelectedServerID(id)
        activeServerID = id
        invalidateSubscriptionRefresh()
        do {
            let savedToken = try credentials.token(for: id) ?? ""
            hasConfiguredActiveToken = !savedToken.isEmpty
            errorMessage = nil
        } catch {
            Log.storage.error("读取服务端 token 失败: \(String(describing: error))")
            hasConfiguredActiveToken = false
            errorMessage = String(localized: "无法读取已保存的 Token")
        }
    }

    func presentAddServer() {
        activeConnectionTestID = nil
        connectionTestResult = .idle
        errorMessage = nil
        activeEditorDraft = .newCustom()
    }

    func presentEditor(for profile: ServerProfile) {
        activeConnectionTestID = nil
        connectionTestResult = .idle
        errorMessage = nil
        let existingToken = (try? credentials.token(for: profile.id)) ?? ""
        if profile.kind == .official {
            activeEditorDraft = .official(existingToken: existingToken)
        } else {
            activeEditorDraft = .existingCustom(profile, existingToken: existingToken)
        }
    }

    @discardableResult
    func saveDraft(_ draft: ServerEditorDraft) -> Bool {
        let trimmedToken = draft.token.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let targetProfile: ServerProfile
            if draft.kind == .official {
                targetProfile = .official
            } else {
                let validated = try ServerProfile.custom(
                    id: draft.id,
                    name: draft.name,
                    baseURLString: draft.baseURLString,
                    apiStyle: draft.apiStyle
                )
                var customs = try servers.customProfiles()
                if let index = customs.firstIndex(where: { $0.id == validated.id }) {
                    customs[index] = validated
                } else {
                    customs.append(validated)
                }
                try servers.saveCustomProfiles(customs)
                targetProfile = validated
            }

            let previousActiveID = activeServerID
            try credentials.setToken(trimmedToken.isEmpty ? nil : trimmedToken, for: targetProfile.id)
            if draft.isNewCustomServer {
                servers.setSelectedServerID(targetProfile.id)
            }
            profiles = try servers.allProfiles()
            let active = try servers.activeProfile()
            activeServerID = active.id
            if active.id != previousActiveID || targetProfile.id == active.id {
                invalidateSubscriptionRefresh()
            }
            let activeToken = try credentials.token(for: active.id) ?? ""
            hasConfiguredActiveToken = !activeToken.isEmpty
            activeEditorDraft = nil
            errorMessage = nil
            return true
        } catch let error as ServerProfileError {
            errorMessage = APIErrorMessage.message(for: error)
            return false
        } catch {
            Log.storage.error("保存服务端配置失败: \(String(describing: error))")
            errorMessage = String(localized: "保存失败，请重试")
            return false
        }
    }

    func deleteServer(id: UUID) {
        guard id != ServerProfile.official.id else { return }
        do {
            let remaining = try servers.customProfiles().filter { $0.id != id }
            try servers.saveCustomProfiles(remaining)
            try credentials.setToken(nil, for: id)
            let wasActive = activeServerID == id
            if wasActive {
                servers.setSelectedServerID(ServerProfile.official.id)
            }
            profiles = try servers.allProfiles()
            let active = try servers.activeProfile()
            activeServerID = active.id
            if wasActive {
                invalidateSubscriptionRefresh()
            }
            let activeToken = try credentials.token(for: active.id) ?? ""
            hasConfiguredActiveToken = !activeToken.isEmpty
            activeEditorDraft = nil
            errorMessage = nil
        } catch {
            Log.storage.error("删除服务端失败: \(String(describing: error))")
            errorMessage = String(localized: "删除失败，请重试")
        }
    }

    func testConnection(for draft: ServerEditorDraft) async {
        let trimmedToken = draft.token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else {
            connectionTestResult = .failed(message: APIErrorMessage.message(for: .missingToken))
            return
        }

        let targetProfile: ServerProfile
        if draft.kind == .official {
            targetProfile = .official
        } else {
            do {
                targetProfile = try ServerProfile.custom(
                    id: draft.id,
                    name: draft.name,
                    baseURLString: draft.baseURLString,
                    apiStyle: draft.apiStyle
                )
            } catch {
                connectionTestResult = .failed(message: APIErrorMessage.message(for: error))
                return
            }
        }

        let testID = UUID()
        activeConnectionTestID = testID
        connectionTestResult = .testing
        let probeTimeout = min(TimeInterval(requestTimeoutSeconds), 30)
        let client = APIClient(
            server: targetProfile,
            token: trimmedToken,
            http: http,
            timeoutInterval: probeTimeout
        )
        let clock = ContinuousClock()
        let started = clock.now

        do {
            if targetProfile.kind == .official {
                let sub = try await client.fetchSubscription()
                guard activeConnectionTestID == testID else { return }
                if activeServerID == ServerProfile.official.id {
                    subscription = sub
                }
            } else {
                try await client.probeConnection()
                guard activeConnectionTestID == testID else { return }
            }
            let elapsed = started.duration(to: clock.now)
            let ms = max(
                1,
                Int(elapsed.components.seconds * 1_000)
                    + Int(elapsed.components.attoseconds / 1_000_000_000_000_000)
            )
            connectionTestResult = .succeeded(milliseconds: ms)

            if targetProfile.kind == .custom,
                targetProfile.supportsSubscriptionQuery,
                activeServerID == targetProfile.id
            {
                if let sub = try? await client.fetchSubscription(),
                    activeConnectionTestID == testID,
                    activeServerID == targetProfile.id
                {
                    subscription = sub
                }
            }
        } catch {
            guard activeConnectionTestID == testID else { return }
            connectionTestResult = .failed(message: APIErrorMessage.message(for: error))
        }
    }

    func refreshSubscription(silent: Bool = false) async {
        let targetProfile = activeProfile
        guard targetProfile.supportsSubscriptionQuery else {
            subscription = nil
            return
        }
        guard
            let rawToken = try? credentials.token(for: targetProfile.id),
            !rawToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            subscription = nil
            return
        }
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)

        subscriptionRefreshGeneration += 1
        let generation = subscriptionRefreshGeneration
        isRefreshingSubscription = true
        defer {
            if subscriptionRefreshGeneration == generation {
                isRefreshingSubscription = false
            }
        }

        let client = APIClient(
            server: targetProfile,
            token: token,
            http: http,
            timeoutInterval: min(TimeInterval(requestTimeoutSeconds), 30)
        )
        do {
            let fetched = try await client.fetchSubscription()
            guard subscriptionRefreshGeneration == generation, activeServerID == targetProfile.id else {
                return
            }
            subscription = fetched
            errorMessage = nil
        } catch {
            guard subscriptionRefreshGeneration == generation, activeServerID == targetProfile.id else {
                return
            }
            if targetProfile.kind == .custom {
                if Self.isSubscriptionUnsupportedOrUnauthorized(error) {
                    subscription = nil
                    Log.network.debug("自定义服务未提供兼容的 /user/subscription 响应，已静默忽略")
                }
                if !silent && !Self.isSubscriptionUnsupported(error) {
                    errorMessage = APIErrorMessage.message(for: error)
                }
            } else if !silent {
                errorMessage = APIErrorMessage.message(for: error)
            }
        }
    }

    func makeActiveAPIClient() throws(APIError) -> APIClient {
        let server = activeProfile
        let token = (try? credentials.token(for: server.id))?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let token, !token.isEmpty else {
            throw .missingToken
        }
        return APIClient(
            server: server,
            token: token,
            http: http,
            timeoutInterval: TimeInterval(requestTimeoutSeconds)
        )
    }

    func makeActiveImageService() throws(APIError) -> any ImageService {
        try makeActiveAPIClient().makeImageService()
    }

    /// 构造用于后台恢复拉取外链成图的下载闭包：按记录的 `serverID` 匹配同源鉴权，异源或未知服务一律不带 Token。
    func makeRemoteImageFetcher(
        forServerID serverID: UUID?
    ) -> @Sendable (URL) async throws(APIError) -> Data {
        let matchedProfile = serverID.flatMap { id in profiles.first { $0.id == id } }
        let resolvedToken: String?
        if let matchedProfile,
            let raw = try? credentials.token(for: matchedProfile.id)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        {
            resolvedToken = raw
        } else {
            resolvedToken = nil
        }
        let client = APIClient(
            server: matchedProfile ?? .official,
            token: matchedProfile != nil ? resolvedToken : nil,
            http: http,
            timeoutInterval: TimeInterval(requestTimeoutSeconds)
        )
        return { url in
            try await client.fetchRemoteImageData(from: url)
        }
    }

    func clearGalleryStorage() {
        storageUsageTask?.cancel()
        storageUsageTask = nil
        if let onClearGalleryStorage {
            storageBytes = 0
            errorMessage = nil
            onClearGalleryStorage()
            return
        }
        do {
            try imageFiles.removeAllImages()
            storageBytes = 0
            errorMessage = nil
        } catch {
            Log.storage.error("清空本地图库文件失败: \(String(describing: error))")
            errorMessage = String(localized: "清理存储空间失败")
        }
    }

    private static func clampTimeout(_ value: Int) -> Int {
        min(max(value, minTimeoutSeconds), maxTimeoutSeconds)
    }

    private static func isSubscriptionUnsupported(_ error: APIError) -> Bool {
        switch error {
        case .http(status: 404, _), .http(status: 405, _), .server(status: 501, _), .invalidResponse:
            true
        default:
            false
        }
    }

    private static func isSubscriptionUnsupportedOrUnauthorized(_ error: APIError) -> Bool {
        if case .unauthorized = error {
            return true
        }
        return isSubscriptionUnsupported(error)
    }
}

#if DEBUG
    extension SettingsModel {
        static func makePreviewUserDefaults() -> UserDefaults {
            UserDefaults(suiteName: "com.incohua.novelnative.preview.\(UUID().uuidString)") ?? .standard
        }

        static func preview(
            dependencies: AppDependencies = .preview(),
            userDefaults: UserDefaults? = nil
        ) -> SettingsModel {
            let resolvedDefaults = userDefaults ?? makePreviewUserDefaults()
            let catalogPacks = CatalogPacksSettingsModel.preview(
                dependencies: dependencies,
                userDefaults: resolvedDefaults
            )
            let llm = LLMSettingsModel.preview(
                dependencies: dependencies,
                userDefaults: resolvedDefaults
            )
            let translation = TranslationSettingsModel.preview(dependencies: dependencies)
            let localUpscaleModels = LocalUpscaleModelsSettingsModel(
                modelStore: dependencies.localUpscalerModels
            )
            return SettingsModel(
                credentials: dependencies.credentials,
                servers: dependencies.servers,
                http: dependencies.http,
                imageFiles: dependencies.imageFiles,
                catalogPacks: catalogPacks,
                llm: llm,
                translation: translation,
                localUpscaleModels: localUpscaleModels,
                userDefaults: resolvedDefaults
            )
        }
    }
#endif
