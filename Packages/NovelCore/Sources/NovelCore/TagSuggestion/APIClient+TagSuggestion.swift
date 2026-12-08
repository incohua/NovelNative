import Foundation

extension APIClient {
    /// 调用 `/ai/generate-image/suggest-tags` 获取标签联想建议，兼容 `en` 与 `jp` 异构响应。
    public func suggestTags(
        prompt: String,
        model: NovelImageModel = .v45Full,
        language: TagSuggestionLanguage = .en
    ) async throws(APIError) -> [TagSuggestion] {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let queryItems = [
            URLQueryItem(name: "model", value: model.rawIdentifier),
            URLQueryItem(name: "prompt", value: trimmed),
            URLQueryItem(name: "lang", value: language.rawValue),
        ]

        let data = try await send(
            "ai/generate-image/suggest-tags",
            method: "GET",
            queryItems: queryItems,
            accept: "application/json"
        )

        return try TagSuggestionResponseDecoder.decode(from: data)
    }
}

private enum TagSuggestionResponseDecoder {
    struct EnglishResponse: Decodable {
        struct Item: Decodable {
            var tag: String
            var count: Int
            var confidence: Double?
        }

        var tags: [Item]
    }

    struct JapaneseItem: Decodable {
        var jpTag: String
        var enTag: String
        var power: Int

        enum CodingKeys: String, CodingKey {
            case jpTag = "jp_tag"
            case enTag = "en_tag"
            case power
        }
    }

    static func decode(from data: Data) throws(APIError) -> [TagSuggestion] {
        let decoder = JSONDecoder()
        if let en = try? decoder.decode(EnglishResponse.self, from: data) {
            return en.tags.map {
                TagSuggestion(tag: $0.tag, englishTag: $0.tag, count: $0.count, confidence: $0.confidence)
            }
        }
        if let jp = try? decoder.decode([JapaneseItem].self, from: data) {
            return jp.map {
                TagSuggestion(tag: $0.jpTag, englishTag: $0.enTag, count: $0.power, confidence: nil)
            }
        }
        throw .invalidResponse
    }
}
