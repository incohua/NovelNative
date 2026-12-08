import NovelCore
import SwiftUI

/// 键盘上方统一的浮空液态玻璃标签联想条外壳（`44pt` 起高、`22pt` 连续圆角 Liquid Glass、`12pt` 水平边距，可选支持多行展开）。
struct PromptSuggestionFloatingBar: View {
    let suggestions: [TagSuggestion]
    var cooccurrenceOfferStatus: CooccurrenceDataPackStatus? = nil
    let onSelect: (TagSuggestion) -> Void
    var onTapCooccurrenceOffer: (() -> Void)? = nil
    var isExpanded: Binding<Bool>? = nil
    var maxExpandedHeight: CGFloat = 184
    var maxWidth: CGFloat? = 640
    var isVisible = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isPanelExpanded: Bool {
        (isExpanded?.wrappedValue ?? false) && !suggestions.isEmpty
    }

    private var stripTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .opacity.combined(with: .offset(y: 6))
    }

    var body: some View {
        ZStack {
            if isVisible {
                PromptTagSuggestionStripView(
                    suggestions: suggestions,
                    cooccurrenceOfferStatus: cooccurrenceOfferStatus,
                    onSelect: onSelect,
                    onTapCooccurrenceOffer: onTapCooccurrenceOffer,
                    isExpanded: isExpanded
                )
                .frame(height: isPanelExpanded ? maxExpandedHeight : 44, alignment: .top)
                .clipShape(.rect(cornerRadius: 22, style: .continuous))
                .glassEffect(.regular, in: .rect(cornerRadius: 22, style: .continuous))
                .geometryGroup()
                .frame(maxWidth: maxWidth)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
                .allowsHitTesting(isVisible)
                .transition(stripTransition)
            }
        }
    }
}
