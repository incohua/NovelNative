import Foundation

/// 管理热切换 SQLite 只读仓库的轻量缓存容器：随数据包安装/卸载自动释放旧句柄并按需打开新库。
public actor HotSwappableSQLiteRepository<Repository: Sendable> {
    private let open: @Sendable (URL) throws -> Repository
    private var currentURL: URL?
    private var cached: Repository?

    public init(open: @escaping @Sendable (URL) throws -> Repository) {
        self.open = open
    }

    public func repository(from pack: any SQLiteDataPackManaging) async -> Repository? {
        guard let url = await pack.activeDatabaseURL() else {
            invalidate()
            return nil
        }
        if currentURL == url, let cached {
            return cached
        }
        do {
            let repo = try open(url)
            currentURL = url
            cached = repo
            return repo
        } catch {
            Log.storage.error("热挂载 SQLite 词库仓库失败: \(String(describing: error))")
            invalidate()
            return nil
        }
    }

    public func invalidate() {
        cached = nil
        currentURL = nil
    }
}
