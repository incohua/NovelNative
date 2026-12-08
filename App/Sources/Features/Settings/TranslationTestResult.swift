import Foundation
import NovelCore

/// 设置页「测试翻译」实时状态。
enum TranslationTestResult: Equatable {
    case idle
    case testing
    case succeeded(englishText: String, engine: TranslationEngineKind, milliseconds: Int)
    case failed(message: String)
}
