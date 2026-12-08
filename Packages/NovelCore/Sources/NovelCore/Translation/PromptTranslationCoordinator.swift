import Foundation

/// 多引擎中译英快速翻译编排器：按首选引擎与自动降级链依次尝试，附带短超时保护与内存 LRU 缓存。
public actor PromptTranslationCoordinator {
    private struct CacheKey: Hashable, Sendable {
        let text: String
        let order: [TranslationEngineKind]
    }

    private let settingsStore: any TranslationSettingsStore
    private let engines: [TranslationEngineKind: any PromptTranslationEngine]
    private let perEngineTimeout: Duration
    private let maxCacheEntries: Int

    private var cache: [CacheKey: PromptTranslationResult] = [:]
    private var cacheOrder: [CacheKey] = []

    public init(
        settingsStore: any TranslationSettingsStore,
        engines: [any PromptTranslationEngine],
        perEngineTimeout: Duration = .seconds(5),
        maxCacheEntries: Int = 256
    ) {
        self.settingsStore = settingsStore
        var mapped: [TranslationEngineKind: any PromptTranslationEngine] = [:]
        for engine in engines {
            mapped[engine.kind] = engine
        }
        self.engines = mapped
        self.perEngineTimeout = perEngineTimeout
        self.maxCacheEntries = max(1, maxCacheEntries)
    }

    /// 检测文本是否包含汉字字符，供提示词联想栏判断是否需要触发中译英兜底。
    public nonisolated static func containsHanCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
                || (0x3400...0x4DBF).contains(scalar.value)
                || (0xF900...0xFAFF).contains(scalar.value)
        }
    }

    /// 根据当前偏好设置计算尝试顺序：自动模式走默认优先级链；手动模式以首选引擎为首，开启自动降级时按默认优先级补齐其余引擎。
    public nonisolated func orderedEngineKinds(for settings: TranslationSettings) -> [TranslationEngineKind] {
        switch settings.selectionMode {
        case .automatic:
            return TranslationEngineKind.defaultFallbackPriority
        case .manual:
            var ordered: [TranslationEngineKind] = [settings.preferredEngine]
            if settings.autoFallback {
                for candidate in TranslationEngineKind.defaultFallbackPriority where !ordered.contains(candidate) {
                    ordered.append(candidate)
                }
            }
            return ordered
        }
    }

    /// 清空内存翻译缓存（例如在设置页更新凭证或引擎配置后调用）。
    public func clearCache() {
        cache.removeAll()
        cacheOrder.removeAll()
    }

    /// 将中文片段快速翻译为英文标签；命中缓存时 0ms 直接返回，单引擎失败或超时自动按链降级。
    public func translateChineseToEnglish(_ text: String) async -> PromptTranslationResult? {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }

        let settings = settingsStore.loadSettings()
        let order = orderedEngineKinds(for: settings)
        let cacheKey = CacheKey(text: normalized, order: order)
        if let cached = cachedResult(for: cacheKey) {
            return cached
        }

        for kind in order {
            guard !Task.isCancelled else { return nil }
            guard let engine = engines[kind] else { continue }

            let clock = ContinuousClock()
            let started = clock.now
            do {
                let translated = try await runWithTimeout(engine: engine, text: normalized)
                guard !Task.isCancelled else { return nil }
                let cleaned = Self.normalizeTranslatedTag(translated)
                guard !cleaned.isEmpty else { continue }

                let elapsedMs = Self.elapsedMilliseconds(since: started, clock: clock)
                Log.network.debug(
                    "翻译命中引擎 \(kind.rawValue, privacy: .public)，耗时 \(elapsedMs, privacy: .public) ms"
                )
                let result = PromptTranslationResult(englishText: cleaned, engine: kind)
                storeInCache(result, for: cacheKey)
                return result
            } catch TranslationError.cancelled {
                return nil
            } catch {
                Log.network.debug(
                    "翻译引擎 \(kind.rawValue, privacy: .public) 降级跳过: \(String(describing: error), privacy: .public)"
                )
            }
        }
        return nil
    }

    /// 测试指定翻译引擎连通性与耗时（不走缓存与自动降级），供设置页「测试翻译」使用。
    public func testEngine(
        _ kind: TranslationEngineKind,
        sampleText: String = "银发少女"
    ) async throws(TranslationError) -> (result: PromptTranslationResult, elapsedMilliseconds: Int) {
        guard let engine = engines[kind] else {
            throw .unavailable
        }
        let clock = ContinuousClock()
        let started = clock.now
        let translated = try await runWithTimeout(engine: engine, text: sampleText)
        let cleaned = Self.normalizeTranslatedTag(translated)
        guard !cleaned.isEmpty else {
            throw .invalidResponse
        }
        let ms = max(1, Self.elapsedMilliseconds(since: started, clock: clock))
        return (PromptTranslationResult(englishText: cleaned, engine: kind), ms)
    }

    /// 按默认降级顺序测试自动翻译链连通性与耗时（不走缓存），供设置页自动模式下的「测试翻译」使用。
    public func testAutomaticChain(
        sampleText: String = "银发少女"
    ) async throws(TranslationError) -> (result: PromptTranslationResult, elapsedMilliseconds: Int) {
        let normalized = sampleText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            throw .emptyText
        }

        var lastError: TranslationError = .unavailable
        for kind in TranslationEngineKind.defaultFallbackPriority {
            guard !Task.isCancelled else { throw .cancelled }
            guard let engine = engines[kind] else { continue }

            let clock = ContinuousClock()
            let started = clock.now
            do {
                let translated = try await runWithTimeout(engine: engine, text: normalized)
                guard !Task.isCancelled else { throw TranslationError.cancelled }
                let cleaned = Self.normalizeTranslatedTag(translated)
                guard !cleaned.isEmpty else {
                    lastError = .invalidResponse
                    continue
                }
                let ms = max(1, Self.elapsedMilliseconds(since: started, clock: clock))
                return (PromptTranslationResult(englishText: cleaned, engine: kind), ms)
            } catch TranslationError.cancelled {
                throw .cancelled
            } catch let error as TranslationError {
                lastError = error
            } catch {
                lastError = .requestFailed(statusCode: nil)
            }
        }
        throw lastError
    }

    private func runWithTimeout(
        engine: any PromptTranslationEngine,
        text: String
    ) async throws(TranslationError) -> String {
        let timeout = perEngineTimeout
        do {
            return try await withThrowingTaskGroup(of: String.self) { group in
                group.addTask {
                    try await engine.translateChineseToEnglish(text)
                }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    throw TranslationError.timedOut
                }
                guard let first = try await group.next() else {
                    group.cancelAll()
                    throw TranslationError.invalidResponse
                }
                group.cancelAll()
                return first
            }
        } catch let error as TranslationError {
            throw error
        } catch is CancellationError {
            throw .cancelled
        } catch {
            throw .requestFailed(statusCode: nil)
        }
    }

    private func cachedResult(for key: CacheKey) -> PromptTranslationResult? {
        guard let hit = cache[key] else { return nil }
        if let index = cacheOrder.firstIndex(of: key) {
            cacheOrder.remove(at: index)
        }
        cacheOrder.append(key)
        return hit
    }

    private func storeInCache(_ result: PromptTranslationResult, for key: CacheKey) {
        cache[key] = result
        if let index = cacheOrder.firstIndex(of: key) {
            cacheOrder.remove(at: index)
        }
        cacheOrder.append(key)
        while cacheOrder.count > maxCacheEntries {
            let evicted = cacheOrder.removeFirst()
            cache.removeValue(forKey: evicted)
        }
    }

    private static func normalizeTranslatedTag(_ raw: String) -> String {
        let collapsed =
            raw
            .replacing("\n", with: " ")
            .replacing("\r", with: " ")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: ".,;。，；\"'")))
        let compactSpaces =
            collapsed
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return compactSpaces
    }

    private static func elapsedMilliseconds(
        since started: ContinuousClock.Instant,
        clock: ContinuousClock
    ) -> Int {
        let elapsed = started.duration(to: clock.now)
        return max(
            0,
            Int(elapsed.components.seconds * 1_000)
                + Int(elapsed.components.attoseconds / 1_000_000_000_000_000)
        )
    }
}
