import Foundation

extension OpenAILLMClient {
    /// 清洗模型输出的提示词：移除 `<think>...</think>` 等推理块、Markdown 代码围栏、包装 JSON、多余说明前缀与首尾引号。
    public static func sanitizePromptOutput(_ raw: String) -> String {
        var text = stripReasoningBlocks(from: raw)
        text = stripMarkdownCodeFences(from: text)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = unwrapJSONTextIfNeeded(from: text)
        text = stripLeadingLabelPrefix(from: text)
        text = stripWrappingQuotes(from: text)

        let rawLines =
            text
            .components(separatedBy: .newlines)
            .map { line -> String in
                var item = line.trimmingCharacters(in: .whitespacesAndNewlines)
                item = stripBulletPrefix(from: item)
                item = stripLeadingLabelPrefix(from: item)
                return item.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }

        let joined = rawLines.joined(separator: ", ")
        let normalizedCommas =
            joined
            .replacing("，", with: ", ")
            .replacing("、", with: ", ")

        let parts =
            normalizedCommas
            .split(separator: ",")
            .map { stripWrappingQuotes(from: String($0)) }
            .filter { !$0.isEmpty }

        return parts.joined(separator: ", ")
    }

    /// 清洗单条中译英标签输出：去除推理块、围栏、引号与末尾标点，取首条非空英文短语。
    public static func sanitizeTranslationOutput(_ raw: String) -> String {
        let cleaned = sanitizePromptOutput(raw)
        let trimSet = CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: ".;。；"))
        for segment in cleaned.split(separator: ",") {
            let trimmed = String(segment).trimmingCharacters(in: trimSet)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return cleaned.trimmingCharacters(in: trimSet)
    }

    /// 容错解析 OpenAI 兼容 `/chat/completions` 响应体，屏蔽第三方代理缺失元数据、非标准枚举与数组内容块差异。
    internal static func parseChatCompletionPayload(
        from data: Data,
        containsImage: Bool = false
    ) throws(LLMError) -> ParsedChatPayload {
        guard !data.isEmpty else {
            throw .invalidResponse
        }

        if let jsonObject = try? JSONSerialization.jsonObject(with: data),
            let root = jsonObject as? [String: Any]
        {
            return try parseChatCompletionDictionary(root, containsImage: containsImage)
        }

        if let ssePayload = parseSSEFallbackPayload(from: data) {
            return ssePayload
        }

        throw .invalidResponse
    }

    /// 容错解析 OpenAI 兼容 `/models` 响应体，兼容缺少 `created`/`owned_by` 字段或顶层数组的代理实现。
    internal static func extractModelIDs(from data: Data) throws(LLMError) -> [String] {
        guard !data.isEmpty,
            let jsonObject = try? JSONSerialization.jsonObject(with: data)
        else {
            throw .invalidResponse
        }

        var rawItems: [Any] = []
        if let root = jsonObject as? [String: Any] {
            if let errorDict = root["error"] as? [String: Any], root["data"] == nil, root["models"] == nil {
                throw mapEmbeddedErrorDictionary(errorDict)
            }
            if let dataArray = root["data"] as? [Any] {
                rawItems = dataArray
            } else if let modelsArray = root["models"] as? [Any] {
                rawItems = modelsArray
            }
        } else if let array = jsonObject as? [Any] {
            rawItems = array
        } else {
            throw .invalidResponse
        }

        let ids: [String] = rawItems.compactMap { item in
            if let str = item as? String {
                return str
            }
            if let dict = item as? [String: Any] {
                return (dict["id"] as? String) ?? (dict["name"] as? String)
            }
            return nil
        }
        return normalizeModelIDs(ids)
    }

    private static func parseChatCompletionDictionary(
        _ root: [String: Any],
        containsImage: Bool = false
    ) throws(LLMError) -> ParsedChatPayload {
        if let errorDict = root["error"] as? [String: Any], root["choices"] == nil, root["data"] == nil {
            throw mapEmbeddedErrorDictionary(errorDict, containsImage: containsImage)
        }

        let container: [String: Any]
        if root["choices"] == nil, let nested = root["data"] as? [String: Any] {
            container = nested
        } else {
            container = root
        }

        if let rawChoices = container["choices"] as? [Any] {
            let choices = rawChoices.compactMap { $0 as? [String: Any] }
            var firstContent: String?
            var firstFinishReason: String?
            var hasReasoning = false

            for choice in choices {
                if firstFinishReason == nil, let reason = choice["finish_reason"] as? String, !reason.isEmpty {
                    firstFinishReason = reason
                }
                if let message = choice["message"] as? [String: Any] {
                    if detectReasoning(in: message) {
                        hasReasoning = true
                    }
                    if firstContent == nil, let extracted = extractTextContent(from: message["content"]) {
                        firstContent = extracted
                    }
                }
                if firstContent == nil, let delta = choice["delta"] as? [String: Any] {
                    if detectReasoning(in: delta) {
                        hasReasoning = true
                    }
                    if let extracted = extractTextContent(from: delta["content"]) {
                        firstContent = extracted
                    }
                }
                if firstContent == nil, let legacyText = choice["text"] as? String {
                    let trimmed = legacyText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        firstContent = trimmed
                    }
                }
            }

            return ParsedChatPayload(
                hasChoices: !choices.isEmpty,
                content: firstContent,
                finishReason: firstFinishReason,
                hasReasoning: hasReasoning
            )
        }

        if let outputText = container["output_text"] as? String {
            let trimmed = outputText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return ParsedChatPayload(
                    hasChoices: true,
                    content: trimmed,
                    finishReason: "stop",
                    hasReasoning: false
                )
            }
        }

        if let outputItems = container["output"] as? [Any] {
            var collected: [String] = []
            var hasReasoning = false
            for item in outputItems {
                guard let dict = item as? [String: Any] else { continue }
                let itemType = (dict["type"] as? String)?.lowercased() ?? ""
                if itemType == "reasoning" || itemType == "thinking" {
                    hasReasoning = true
                    continue
                }
                if let extracted = extractTextContent(from: dict["content"]) {
                    collected.append(extracted)
                }
            }
            let joined = collected.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty || hasReasoning {
                return ParsedChatPayload(
                    hasChoices: true,
                    content: joined.isEmpty ? nil : joined,
                    finishReason: nil,
                    hasReasoning: hasReasoning
                )
            }
        }

        throw .invalidResponse
    }

    private static func parseSSEFallbackPayload(from data: Data) -> ParsedChatPayload? {
        guard let rawText = String(data: data, encoding: .utf8),
            rawText.contains("data:")
        else {
            return nil
        }

        var chunks: [String] = []
        var sawChoice = false
        var lastFinishReason: String?
        var hasReasoning = false

        for rawLine in rawText.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("data:") else { continue }
            let payloadText = String(line.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !payloadText.isEmpty, payloadText != "[DONE]",
                let chunkData = payloadText.data(using: .utf8),
                let dict = try? JSONSerialization.jsonObject(with: chunkData) as? [String: Any],
                let rawChoices = dict["choices"] as? [Any]
            else {
                continue
            }

            for choice in rawChoices.compactMap({ $0 as? [String: Any] }) {
                sawChoice = true
                if let reason = choice["finish_reason"] as? String, !reason.isEmpty {
                    lastFinishReason = reason
                }
                if let delta = choice["delta"] as? [String: Any] {
                    if detectReasoning(in: delta) {
                        hasReasoning = true
                    }
                    if let part = extractTextContent(from: delta["content"]) {
                        chunks.append(part)
                    }
                } else if let message = choice["message"] as? [String: Any] {
                    if detectReasoning(in: message) {
                        hasReasoning = true
                    }
                    if let part = extractTextContent(from: message["content"]) {
                        chunks.append(part)
                    }
                }
            }
        }

        guard sawChoice else { return nil }
        let combined = chunks.joined()
        return ParsedChatPayload(
            hasChoices: true,
            content: combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : combined,
            finishReason: lastFinishReason,
            hasReasoning: hasReasoning
        )
    }

    private static func detectReasoning(in message: [String: Any]) -> Bool {
        for key in ["reasoning_content", "reasoning", "thinking"] {
            if let text = message[key] as? String,
                !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                return true
            }
        }
        if let parts = message["content"] as? [Any] {
            for part in parts {
                if let dict = part as? [String: Any],
                    let type = (dict["type"] as? String)?.lowercased(),
                    type == "thinking" || type == "reasoning"
                {
                    return true
                }
            }
        }
        return false
    }

    private static func extractTextContent(from value: Any?) -> String? {
        if let text = value as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
        }
        if let parts = value as? [Any] {
            var collected: [String] = []
            for part in parts {
                if let str = part as? String {
                    let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        collected.append(trimmed)
                    }
                } else if let dict = part as? [String: Any] {
                    let partType = (dict["type"] as? String)?.lowercased() ?? ""
                    if partType == "thinking" || partType == "reasoning" {
                        continue
                    }
                    if let text = extractSingleObjectText(dict) {
                        collected.append(text)
                    }
                }
            }
            let joined = collected.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return joined.isEmpty ? nil : joined
        }
        if let dict = value as? [String: Any] {
            return extractSingleObjectText(dict)
        }
        return nil
    }

    private static func extractSingleObjectText(_ dict: [String: Any]) -> String? {
        for key in ["text", "content", "value"] {
            if let str = dict[key] as? String {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            } else if let nested = dict[key] as? [String: Any],
                let nestedValue = nested["value"] as? String
            {
                let trimmed = nestedValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        return nil
    }

    static func mapEmbeddedErrorDictionary(
        _ dict: [String: Any],
        containsImage: Bool = false
    ) -> LLMError {
        let code = (dict["code"] as? String)?.lowercased() ?? ""
        let type = (dict["type"] as? String)?.lowercased() ?? ""
        Log.network.notice("LLM 响应内嵌错误类型: \(type.isEmpty ? "unknown" : type, privacy: .public)")
        if code.contains("invalid_api_key") || type.contains("authentication") || code.contains("unauthorized") {
            return .unauthorized
        }
        if code.contains("rate_limit") || type.contains("rate_limit") {
            return .rateLimited
        }
        if containsImage,
            let message = dict["message"] as? String,
            isVisionUnsupportedMessage(message)
        {
            return .visionNotSupported
        }
        return .requestFailed(statusCode: nil)
    }

    internal static func normalizeModelIDs(_ rawIDs: [String]) -> [String] {
        let ids = Set(
            rawIDs
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
        return ids.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    internal static func hasUsableContent(_ raw: String) -> Bool {
        !stripReasoningBlocks(from: raw).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func stripReasoningBlocks(from input: String) -> String {
        let tagPairs: [(String, String)] = [
            ("<think>", "</think>"),
            ("<thought>", "</thought>"),
            ("<thinking>", "</thinking>"),
        ]
        var result = input
        for (openTag, closeTag) in tagPairs {
            while let openRange = result.range(of: openTag, options: .caseInsensitive) {
                if let closeRange = result.range(
                    of: closeTag,
                    options: .caseInsensitive,
                    range: openRange.upperBound..<result.endIndex
                ) {
                    result.removeSubrange(openRange.lowerBound..<closeRange.upperBound)
                } else {
                    result.removeSubrange(openRange.lowerBound..<result.endIndex)
                    break
                }
            }
        }
        return result
    }

    private static func stripMarkdownCodeFences(from input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```") else { return trimmed }
        var lines = trimmed.components(separatedBy: .newlines)
        if !lines.isEmpty && lines[0].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
            lines.removeFirst()
        }
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeLast()
        }
        if let last = lines.last, last.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
            lines.removeLast()
        }
        return lines.joined(separator: "\n")
    }

    private static func unwrapJSONTextIfNeeded(from input: String) -> String {
        guard input.hasPrefix("{"), input.hasSuffix("}"),
            let data = input.data(using: .utf8),
            let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return input
        }

        let preferredKeys = [
            "translation", "translated_text", "english",
            "tag", "tags", "prompt", "prompts",
            "result", "output", "text", "content",
        ]
        for key in preferredKeys {
            if let str = dict[key] as? String {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            } else if let list = dict[key] as? [String] {
                let joined =
                    list
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: ", ")
                if !joined.isEmpty {
                    return joined
                }
            }
        }
        return input
    }

    private static func stripLeadingLabelPrefix(from input: String) -> String {
        let prefixes = [
            "Prompt:", "Prompts:", "Output:", "Result:", "Tags:", "Tag:",
            "Translation:", "Translated:", "Answer:", "English:",
            "提示词：", "提示词:", "英文标签：", "英文标签:",
            "翻译结果：", "翻译结果:", "翻译：", "翻译:", "英文：", "英文:", "结果：", "结果:",
        ]
        var text = input
        for prefix in prefixes where text.lowercased().hasPrefix(prefix.lowercased()) {
            text.removeFirst(prefix.count)
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        return text
    }

    private static func stripWrappingQuotes(from input: String) -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let pairs: [(Character, Character)] = [
            ("\"", "\""),
            ("'", "'"),
            ("`", "`"),
            ("“", "”"),
            ("「", "」"),
        ]
        var changed = true
        while changed && text.count >= 2 {
            changed = false
            for (open, close) in pairs where text.first == open && text.last == close {
                text.removeFirst()
                text.removeLast()
                text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
                break
            }
        }
        return text
    }

    private static func stripBulletPrefix(from line: String) -> String {
        for prefix in ["- ", "* ", "• ", "· "] where line.hasPrefix(prefix) {
            return String(line.dropFirst(prefix.count))
        }
        // 兼容数字编号列表行，如 `1. 1girl`、`2) silver hair`、`3、serafuku`
        var index = line.startIndex
        var digitCount = 0
        while index < line.endIndex, line[index].isASCII, line[index].isNumber {
            index = line.index(after: index)
            digitCount += 1
        }
        if digitCount > 0, digitCount <= 3, index < line.endIndex {
            let delimiter = line[index]
            if delimiter == "." || delimiter == ")" || delimiter == "、" {
                let after = line.index(after: index)
                if after < line.endIndex && (delimiter == "、" || line[after].isWhitespace) {
                    return String(line[after...]).trimmingCharacters(in: .whitespaces)
                }
            }
        }
        return line
    }
}
