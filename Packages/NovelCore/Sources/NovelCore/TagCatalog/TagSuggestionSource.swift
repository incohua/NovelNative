import Foundation

/// 标签联想候选的来源渠道。
public enum TagSuggestionSource: String, Codable, CaseIterable, Sendable {
    case localCatalog
    case cooccurrencePrediction
    case remoteOfficial
    case remoteDanbooru
    case machineTranslation
}
