import SwiftUI

/// 极简提示词上下文 Token 计量条：3pt 圆角进度条 + 等宽数值，超过 85% / 100% 温和变色提示。
struct PromptTokenMeterView: View, Equatable {
    let usedTokens: Int
    let maxTokens: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.usedTokens == rhs.usedTokens && lhs.maxTokens == rhs.maxTokens
    }

    private var ratio: Double {
        guard maxTokens > 0 else { return 0 }
        return Double(usedTokens) / Double(maxTokens)
    }

    private var clampedFill: Double {
        min(max(ratio, 0), 1)
    }

    private var tintColor: Color {
        if ratio >= 1.0 {
            return .red
        }
        if ratio >= 0.85 {
            return .orange
        }
        return Color(.secondaryLabel)
    }

    private var barFillColor: Color {
        if ratio >= 1.0 {
            return .red
        }
        if ratio >= 0.85 {
            return .orange
        }
        return Color.accentColor.opacity(0.6)
    }

    var body: some View {
        HStack(spacing: 8) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color(.tertiarySystemFill))
                    Capsule()
                        .fill(barFillColor)
                        .frame(width: max(usedTokens > 0 ? 3 : 0, proxy.size.width * clampedFill))
                        .animation(AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.18), value: clampedFill)
                }
            }
            .frame(height: 3)

            Text("\(usedTokens.formatted()) / \(maxTokens.formatted())")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(tintColor)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                .animation(AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.18), value: usedTokens)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("提示词长度约 \(usedTokens.formatted())，上限 \(maxTokens.formatted())")
    }
}

#Preview {
    VStack(spacing: 12) {
        PromptTokenMeterView(usedTokens: 128, maxTokens: 1_471)
        PromptTokenMeterView(usedTokens: 620, maxTokens: 703)
        PromptTokenMeterView(usedTokens: 540, maxTokens: 512)
    }
    .padding()
}
