/// 生成模块挂载的 Sheet 目的地枚举。
enum GenerateSheetDestination: String, Identifiable {
    case parameters
    case seedEditor
    case customResolution
    case multiCharacter
    case references
    case stylePresets
    case styleComparison
    case queue
    case refine
    case enhance

    var id: String { rawValue }
}
