import OSLog

/// 基于系统原生 `OSSignposter`（复用 `Log.subsystem`）的零隐私泄露性能区间打点工具。
/// 严禁在 signpost 元数据中记录提示词原文、查询关键字或 Token，仅记录静态区间名与数值计数。
public enum PerformanceSignposter: Sendable {
    public static let signposter = OSSignposter(
        subsystem: Log.subsystem,
        category: "performance"
    )

    public static let tagSearch: StaticString = "tagSearch"
    public static let translationLookup: StaticString = "translationLookup"
    public static let sseFirstFrame: StaticString = "sseFirstFrame"
    public static let galleryLoad: StaticString = "galleryLoad"

    public static func beginInterval(_ name: StaticString) -> OSSignpostIntervalState {
        let id = signposter.makeSignpostID()
        return signposter.beginInterval(name, id: id)
    }

    public static func endInterval(_ name: StaticString, _ state: OSSignpostIntervalState) {
        signposter.endInterval(name, state)
    }

    public static func beginTagSearch(limit: Int) -> OSSignpostIntervalState {
        let id = signposter.makeSignpostID()
        return signposter.beginInterval(tagSearch, id: id, "limit=\(limit, privacy: .public)")
    }

    public static func endTagSearch(_ state: OSSignpostIntervalState, resultCount: Int) {
        signposter.endInterval(tagSearch, state, "results=\(resultCount, privacy: .public)")
    }

    public static func beginTranslationLookup(tagCount: Int) -> OSSignpostIntervalState {
        let id = signposter.makeSignpostID()
        return signposter.beginInterval(translationLookup, id: id, "tags=\(tagCount, privacy: .public)")
    }

    public static func endTranslationLookup(_ state: OSSignpostIntervalState, hitCount: Int) {
        signposter.endInterval(translationLookup, state, "hits=\(hitCount, privacy: .public)")
    }

    public static func beginSSEFirstFrame() -> OSSignpostIntervalState {
        let id = signposter.makeSignpostID()
        return signposter.beginInterval(sseFirstFrame, id: id)
    }

    public static func endSSEFirstFrame(_ state: OSSignpostIntervalState, receivedFrame: Bool) {
        signposter.endInterval(sseFirstFrame, state, "received=\(receivedFrame, privacy: .public)")
    }

    public static func beginGalleryLoad() -> OSSignpostIntervalState {
        let id = signposter.makeSignpostID()
        return signposter.beginInterval(galleryLoad, id: id)
    }

    public static func endGalleryLoad(_ state: OSSignpostIntervalState, recordCount: Int) {
        signposter.endInterval(galleryLoad, state, "records=\(recordCount, privacy: .public)")
    }
}
