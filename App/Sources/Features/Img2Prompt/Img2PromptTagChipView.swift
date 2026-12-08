import NovelCore
import SwiftUI

/// 看图反推结果中的单条双语可勾选标签芯片：
/// 标准词/别名归一化词采用实线描边，词库外自由短语采用轻虚线描边以便一目了然区分。
struct Img2PromptTagChipView: View {
    let candidate: Img2PromptTagCandidate
    let isSelected: Bool
    let onTap: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isUnmatched: Bool {
        !candidate.isCatalogMatched
    }

    private var backgroundColor: Color {
        if isSelected {
            return Color.accentColor.opacity(isUnmatched ? 0.08 : 0.14)
        }
        return Color(.tertiarySystemFill)
    }

    private var borderColor: Color {
        if isSelected {
            return Color.accentColor.opacity(isUnmatched ? 0.55 : 0.72)
        }
        return isUnmatched ? Color(.separator) : .clear
    }

    private var primaryTextColor: Color {
        isSelected ? Color.accentColor : .primary
    }

    private var translationTextColor: Color {
        isSelected ? Color.accentColor.opacity(0.8) : .secondary
    }

    private var accessibilityText: String {
        var parts = [candidate.displayTag]
        if let translation = candidate.localizedTranslation, !translation.isEmpty {
            parts.append(translation)
        }
        switch candidate.matchStatus {
        case .exact:
            break
        case .aliasNormalized(let originalTag):
            parts.append(String(localized: "已由 \(originalTag) 规范化"))
        case .unmatched:
            parts.append(String(localized: "自由短语"))
        }
        return parts.joined(separator: "，")
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 4) {
                Text(candidate.displayTag)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(primaryTextColor)

                if let translation = candidate.localizedTranslation, !translation.isEmpty {
                    Text("·")
                        .font(.caption)
                        .foregroundStyle(translationTextColor.opacity(0.65))
                    Text(translation)
                        .font(.caption)
                        .foregroundStyle(translationTextColor)
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(backgroundColor, in: .rect(cornerRadius: 10))
            .overlay {
                if isUnmatched {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(
                            borderColor,
                            style: StrokeStyle(lineWidth: 1, dash: [3, 2])
                        )
                } else if isSelected {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(borderColor, lineWidth: 1)
                }
            }
            .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(Img2PromptChipButtonStyle(reduceMotion: reduceMotion))
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

private struct Img2PromptChipButtonStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1.0 : (configuration.isPressed ? 0.96 : 1.0))
            .opacity(configuration.isPressed ? 0.85 : 1.0)
            .animation(
                reduceMotion ? .easeOut(duration: 0.14) : .snappy(duration: 0.16),
                value: configuration.isPressed
            )
    }
}

#if DEBUG
    private struct Img2PromptTagChipPreviewContent: View {
        var body: some View {
            FlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                Img2PromptTagChipView(
                    candidate: Img2PromptTagCandidate(
                        displayTag: "silver hair",
                        canonicalKey: "silver_hair",
                        localizedTranslation: "银发",
                        category: .general,
                        matchStatus: .exact
                    ),
                    isSelected: true,
                    onTap: {}
                )
                Img2PromptTagChipView(
                    candidate: Img2PromptTagCandidate(
                        displayTag: "serafuku",
                        canonicalKey: "serafuku",
                        localizedTranslation: "水手服",
                        category: .general,
                        matchStatus: .aliasNormalized(originalTag: "sailor uniform")
                    ),
                    isSelected: false,
                    onTap: {}
                )
                Img2PromptTagChipView(
                    candidate: Img2PromptTagCandidate(
                        displayTag: "rain-soaked neon alley",
                        canonicalKey: "rain-soaked_neon_alley",
                        localizedTranslation: nil,
                        category: nil,
                        matchStatus: .unmatched
                    ),
                    isSelected: true,
                    onTap: {}
                )
            }
            .padding()
        }
    }

    #Preview("浅色") {
        Img2PromptTagChipPreviewContent()
            .preferredColorScheme(.light)
    }

    #Preview("深色") {
        Img2PromptTagChipPreviewContent()
            .preferredColorScheme(.dark)
    }
#endif
