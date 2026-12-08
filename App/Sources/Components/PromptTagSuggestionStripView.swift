import NovelCore
import SwiftUI

/// 可复用的标签联想与共现预测胶囊条：默认单行横滑，传入 `isExpanded` 时支持平滑展开为多行流式滚动面板。
struct PromptTagSuggestionStripView: View {
    let suggestions: [TagSuggestion]
    let cooccurrenceOfferStatus: CooccurrenceDataPackStatus?
    let onSelect: (TagSuggestion) -> Void
    var onTapCooccurrenceOffer: (() -> Void)?
    var isExpanded: Binding<Bool>?

    @State private var selectFeedbackCount = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var canExpand: Bool {
        isExpanded != nil && !suggestions.isEmpty
    }

    private var expanded: Bool {
        canExpand && isExpanded?.wrappedValue == true
    }

    private var expandAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.28)
    }

    private var contentTransition: AnyTransition {
        if reduceMotion {
            return .opacity.animation(.easeOut(duration: 0.15))
        }
        return .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.16).delay(0.14)),
            removal: .opacity.animation(.easeIn(duration: 0.08))
        )
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if expanded {
                expandedContent
                    .transition(contentTransition)
            } else {
                collapsedContent
                    .transition(contentTransition)
            }

            if canExpand {
                expandToggleButton
            }
        }
        .geometryGroup()
        .sensoryFeedback(.impact(weight: .light), trigger: selectFeedbackCount)
    }

    private var collapsedContent: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(suggestions, id: \.self) { item in
                        suggestionCapsule(for: item)
                    }

                    if suggestions.isEmpty, let offerStatus = cooccurrenceOfferStatus, let onTapCooccurrenceOffer {
                        cooccurrenceOfferCapsule(status: offerStatus, action: onTapCooccurrenceOffer)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .frame(height: 32)
            .clipShape(.capsule)

            if canExpand {
                Color.clear
                    .frame(width: 32, height: 32)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)
    }

    private var expandedContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("联想标签")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(.secondaryLabel))
                Text(suggestions.count, format: .number)
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(Color(.tertiaryLabel))
                Spacer()
            }
            .padding(.leading, 14)
            .padding(.trailing, 44)
            .frame(height: 44)

            Divider()

            ScrollView(.vertical) {
                FlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                    ForEach(suggestions, id: \.self) { item in
                        suggestionCapsule(for: item)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .scrollIndicators(.visible)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var expandToggleButton: some View {
        Button(action: toggleExpanded) {
            Group {
                if reduceMotion {
                    Image(systemName: expanded ? AppSymbols.chevronDown : AppSymbols.chevronUp)
                        .contentTransition(.opacity)
                } else {
                    Image(systemName: AppSymbols.chevronUp)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                }
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(Color(.secondaryLabel))
            .frame(width: 32, height: 32)
            .background(Color.primary.opacity(0.08), in: .circle)
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .padding(.top, 6)
        .padding(.trailing, 6)
        .accessibilityLabel(expanded ? "收起联想标签" : "展开联想标签")
    }

    private func toggleExpanded() {
        guard let isExpanded else { return }
        withAnimation(expandAnimation) {
            isExpanded.wrappedValue.toggle()
        }
    }

    private func suggestionCapsule(for item: TagSuggestion) -> some View {
        let primaryLabel = item.insertionTag
        let isPrediction = item.source == .cooccurrencePrediction
        let isTranslation = item.source == .machineTranslation
        let isAccented = isPrediction || isTranslation
        return Button {
            selectFeedbackCount += 1
            onSelect(item)
        } label: {
            HStack(spacing: 5) {
                if isPrediction {
                    Image(systemName: AppSymbols.sparkles)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tint)
                } else if isTranslation {
                    Image(systemName: AppSymbols.translate)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }

                Text(primaryLabel)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if let zh = item.localizedTranslation, !zh.isEmpty {
                    Text(zh)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 11)
            .frame(height: 32)
            .background(
                isAccented ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.08),
                in: .capsule
            )
            .contentShape(.capsule)
        }
        .buttonStyle(SuggestionCapsuleButtonStyle(reduceMotion: reduceMotion))
        .accessibilityLabel(Self.accessibilityLabel(for: item))
    }

    private func cooccurrenceOfferCapsule(
        status: CooccurrenceDataPackStatus,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                switch status {
                case .downloading(let progress, _, _):
                    ProgressView()
                        .controlSize(.mini)
                    Text(progress, format: .percent.precision(.fractionLength(0)))
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                case .verifying:
                    ProgressView()
                        .controlSize(.mini)
                    Text("校验中")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                default:
                    Image(systemName: AppSymbols.downloadPack)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tint)
                    Text("预测词包")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                }
            }
            .padding(.horizontal, 11)
            .frame(height: 32)
            .background(Color.accentColor.opacity(0.14), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(SuggestionCapsuleButtonStyle(reduceMotion: reduceMotion))
        .accessibilityLabel("下载共现预测词包")
    }

    static func accessibilityLabel(for item: TagSuggestion) -> String {
        var parts = [item.insertionTag]
        if let zh = item.localizedTranslation, !zh.isEmpty {
            parts.append(zh)
        }
        if item.source == .machineTranslation {
            if let engine = item.translationEngine {
                parts.append(TranslationEngineLabels.title(for: engine))
            } else {
                parts.append(String(localized: "自动翻译"))
            }
        }
        return parts.joined(separator: "，")
    }
}

private struct SuggestionCapsuleButtonStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1.0 : (configuration.isPressed ? 0.94 : 1.0))
            .opacity(configuration.isPressed ? 0.8 : 1.0)
            .animation(
                reduceMotion ? .easeOut(duration: 0.14) : .snappy(duration: 0.14),
                value: configuration.isPressed
            )
    }
}

#Preview {
    @Previewable @State var expanded = true
    let sampleSuggestions = [
        TagSuggestion(
            tag: "silver hair",
            englishTag: "silver hair",
            count: 920_000,
            localizedTranslation: "银发",
            source: .localCatalog
        ),
        TagSuggestion(
            tag: "sailor collar",
            englishTag: "sailor collar",
            count: 5_400,
            localizedTranslation: "水手领",
            source: .cooccurrencePrediction
        ),
        TagSuggestion(
            tag: "blue eyes",
            englishTag: "blue eyes",
            count: 1_200_000,
            localizedTranslation: "蓝眼",
            source: .localCatalog
        ),
        TagSuggestion(
            tag: "starry sky",
            englishTag: "starry sky",
            count: 0,
            localizedTranslation: "星空",
            source: .machineTranslation,
            translationEngine: .google
        ),
    ]
    VStack(spacing: 12) {
        PromptTagSuggestionStripView(
            suggestions: sampleSuggestions,
            cooccurrenceOfferStatus: nil,
            onSelect: { _ in },
            isExpanded: $expanded
        )
        .frame(height: expanded ? 180 : 44, alignment: .top)
        .clipShape(.rect(cornerRadius: 22, style: .continuous))
        .glassEffect(.regular, in: .rect(cornerRadius: 22, style: .continuous))
        .geometryGroup()

        PromptTagSuggestionStripView(
            suggestions: [],
            cooccurrenceOfferStatus: .notInstalled,
            onSelect: { _ in },
            onTapCooccurrenceOffer: {}
        )
        .frame(height: 44)
        .glassEffect(.regular, in: .capsule)
    }
    .padding()
    .background(Color(.systemGroupedBackground))
}
