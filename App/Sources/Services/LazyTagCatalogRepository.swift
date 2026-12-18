import Foundation
import NovelCore
import Synchronization

/// 延迟挂载内置 SQLite 词库的轻量代理：
/// 创建后立即以 `.utility` 低优先级在后台打开 `danbooru_tags.sqlite` 并缓存实例，
/// 消除冷启动首帧在主线程同步阻塞建库与执行 schema pragma 查询的耗时。
nonisolated final class LazyTagCatalogRepository: TagCatalogQuerying, Sendable {
    private actor Loader {
        private let databaseURL: URL?
        private let fallback: @Sendable () -> any TagCatalogQuerying
        private var cached: (any TagCatalogQuerying)?

        init(
            databaseURL: URL?,
            fallback: @escaping @Sendable () -> any TagCatalogQuerying
        ) {
            self.databaseURL = databaseURL
            self.fallback = fallback
        }

        func repository() -> any TagCatalogQuerying {
            if let cached {
                return cached
            }
            let instance: any TagCatalogQuerying
            if let databaseURL {
                do {
                    instance = try GRDBTagCatalogRepository(databaseURL: databaseURL)
                } catch {
                    Log.storage.error("加载内置 Danbooru 词库失败，回退至样例词库: \(String(describing: error))")
                    instance = fallback()
                }
            } else {
                instance = fallback()
            }
            cached = instance
            return instance
        }
    }

    private let loader: Loader
    private let warmupTask: Mutex<Task<Void, Never>?>

    init(
        databaseURL: URL?,
        fallback: @escaping @Sendable () -> any TagCatalogQuerying
    ) {
        let loader = Loader(databaseURL: databaseURL, fallback: fallback)
        self.loader = loader
        let task = Task(priority: .utility) {
            _ = await loader.repository()
        }
        self.warmupTask = Mutex(task)
    }

    deinit {
        let task = warmupTask.withLock { current -> Task<Void, Never>? in
            let copy = current
            current = nil
            return copy
        }
        task?.cancel()
    }

    func searchTags(prefix: String, limit: Int) async throws -> [TagSuggestion] {
        try await loader.repository().searchTags(prefix: prefix, limit: limit)
    }

    func searchTags(
        prefix: String,
        category: DanbooruTagCategory?,
        limit: Int
    ) async throws -> [TagSuggestion] {
        try await loader.repository().searchTags(prefix: prefix, category: category, limit: limit)
    }

    func lookupTranslations(for tags: [String]) async -> [String: String] {
        await loader.repository().lookupTranslations(for: tags)
    }

    func lookupPostCounts(for tags: [String]) async -> [String: Int] {
        await loader.repository().lookupPostCounts(for: tags)
    }

    func resolveCanonicalTags(for tags: [String]) async -> [String: CanonicalTagMatch] {
        await loader.repository().resolveCanonicalTags(for: tags)
    }
}
