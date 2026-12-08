import Foundation
import NovelCore
import Translation

/// 封装 iOS 26 原生 `Translation` 框架的端侧离线中译英引擎；
/// 真机已安装语言包时毫秒级本地直出，模拟器或未安装语言包时抛出 `.unavailable` 交由编排器无缝降级。
nonisolated struct AppleNativePromptTranslator: PromptTranslationEngine, Sendable {
    let kind: TranslationEngineKind = .apple

    static var sourceLanguage: Locale.Language {
        Locale.Language(identifier: "zh-Hans")
    }

    static var targetLanguage: Locale.Language {
        Locale.Language(identifier: "en")
    }

    /// 探测当前设备中译英离线语言包状态（模拟器始终返回 `.unsupported`）。
    static func languagePackStatus() async -> LanguageAvailability.Status {
        #if targetEnvironment(simulator)
            return .unsupported
        #else
            let availability = LanguageAvailability()
            return await availability.status(from: sourceLanguage, to: targetLanguage)
        #endif
    }

    func translateChineseToEnglish(_ text: String) async throws(NovelCore.TranslationError) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw .emptyText
        }

        #if targetEnvironment(simulator)
            throw .unavailable
        #else
            let availability = LanguageAvailability()
            let status = await availability.status(from: Self.sourceLanguage, to: Self.targetLanguage)
            guard status == .installed else {
                throw .unavailable
            }

            let session = TranslationSession(
                installedSource: Self.sourceLanguage,
                target: Self.targetLanguage
            )
            do {
                let response = try await session.translate(trimmed)
                let output = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !output.isEmpty else {
                    throw NovelCore.TranslationError.invalidResponse
                }
                return output
            } catch let error as NovelCore.TranslationError {
                throw error
            } catch is CancellationError {
                throw .cancelled
            } catch {
                Log.network.debug("Apple 原生离线翻译不可用，准备降级")
                throw .unavailable
            }
        #endif
    }
}
