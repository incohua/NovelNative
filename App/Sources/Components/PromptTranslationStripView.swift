import NovelCore
import SwiftUI

/// 文本视图实时译文对照条：轻量横滑展示已识别词条的「英文 · 中文」对照，不干扰光标焦点。
struct PromptTranslationStripView: View {
    private struct TagTranslationPair: Identifiable, Equatable {
        let id: String
        let english: String
        let chinese: String
    }

    let prompt: String
    let tagCatalog: any TagCatalogQuerying
    var horizontalPadding: CGFloat = 12

    @State private var translations: [String: String] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var stripAnimation: Animation {
        AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.2)
    }

    var body: some View {
        let extractedTags = Self.extractTags(from: prompt)
        let matchedTranslations = Self.buildMatchedTranslations(
            from: extractedTags,
            translations: translations
        )

        Group {
            if !matchedTranslations.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(matchedTranslations) { pair in
                            HStack(spacing: 4) {
                                Text(pair.english)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(Color.primary)
                                Text("·")
                                    .font(.caption)
                                    .foregroundStyle(Color(.tertiaryLabel))
                                Text(pair.chinese)
                                    .font(.caption)
                                    .foregroundStyle(Color(.secondaryLabel))
                            }
                            .lineLimit(1)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color(.tertiarySystemFill), in: .capsule)
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("\(pair.english)，\(pair.chinese)")
                        }
                    }
                    .padding(.horizontal, horizontalPadding)
                    .padding(.vertical, 6)
                }
                .scrollIndicators(.hidden)
                .transition(.opacity)
            }
        }
        .animation(stripAnimation, value: matchedTranslations)
        .task(id: extractedTags) {
            guard !extractedTags.isEmpty else {
                if !translations.isEmpty {
                    withAnimation(stripAnimation) {
                        translations = [:]
                    }
                }
                return
            }
            do {
                try await Task.sleep(for: .milliseconds(100))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            let lookedUp = await tagCatalog.lookupTranslations(for: extractedTags)
            guard !Task.isCancelled else { return }
            if lookedUp != translations {
                withAnimation(stripAnimation) {
                    translations = lookedUp
                }
            }
        }
    }

    private static func extractTags(from prompt: String) -> [String] {
        var tags: [String] = []
        for token in PromptTagParser.parse(prompt) where !token.isDisabled {
            for part in token.text.split(whereSeparator: { $0 == "," || $0 == "，" }) {
                let cleaned = part.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    tags.append(cleaned)
                }
            }
        }
        return tags
    }

    private static func buildMatchedTranslations(
        from extractedTags: [String],
        translations: [String: String]
    ) -> [TagTranslationPair] {
        guard !extractedTags.isEmpty, !translations.isEmpty else { return [] }
        var seen: Set<String> = []
        var pairs: [TagTranslationPair] = []
        pairs.reserveCapacity(extractedTags.count)
        for tag in extractedTags {
            let key = GRDBTagCatalogRepository.normalizeCanonicalTag(tag)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            guard let zh = translations[key], !zh.isEmpty, zh != tag else { continue }
            pairs.append(TagTranslationPair(id: key, english: tag, chinese: zh))
        }
        return pairs
    }
}

#if DEBUG
    #Preview {
        PromptTranslationStripView(
            prompt: "1girl, silver hair, serafuku",
            tagCatalog: InMemoryTagCatalogRepository.previewSample()
        )
        .padding(.vertical)
    }
#endif
