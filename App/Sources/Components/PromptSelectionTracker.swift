import Foundation

/// 非 `@Observable` 光标与选区引用盒子：
/// 在 `UITextView` 移动光标或 120Hz 连续输入期间仅 O(1) 更新 UTF-16 `NSRange`，
/// 不触发任何 SwiftUI `@State` 写入与视图树重绘；仅在权重调优或联想查询时按需换算 Swift `Character` 偏移。
@MainActor
final class PromptSelectionTracker {
    var utf16Range: NSRange?
    var onSelectionMoved: (() -> Void)?

    func characterOffsets(in text: String) -> Range<Int>? {
        guard let utf16Range else { return nil }
        return PromptTextView.characterOffsets(fromUTF16Range: utf16Range, in: text)
    }

    func cursorOffset(in text: String) -> Int? {
        characterOffsets(in: text)?.upperBound
    }

    func setCharacterOffsets(_ offsets: Range<Int>?, in text: String) {
        guard let offsets else {
            utf16Range = nil
            return
        }
        utf16Range = PromptTextView.utf16Range(fromCharacterOffsets: offsets, in: text)
    }

    func clear() {
        utf16Range = nil
    }
}
