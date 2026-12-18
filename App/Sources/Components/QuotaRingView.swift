import SwiftUI

/// V5 周期恢复配额环形仪表：支持顶栏 26pt 环心读数与设置页 54pt 大环双规格，按余量自动切换系统语义色。
struct QuotaRingView: View {
    enum Style {
        /// 生成页顶栏胶囊内 26pt 迷你环（环心直接展示整数百分比数值）。
        case compact
        /// 设置页账户行 54pt 主视觉大环（环心展示百分比与 `V5` 标签）。
        case large

        var diameter: CGFloat {
            switch self {
            case .compact: 28
            case .large: 58
            }
        }

        var strokeWidth: CGFloat {
            switch self {
            case .compact: 2.6
            case .large: 5
            }
        }
    }

    let signedPercent: Int
    let clampedPercent: Double
    let style: Style

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var scaledLargeDiameter: CGFloat = 58

    private var resolvedDiameter: CGFloat {
        switch style {
        case .compact:
            style.diameter
        case .large:
            min(max(scaledLargeDiameter, 58), 76)
        }
    }

    private var progressFraction: Double {
        min(max(clampedPercent / 100.0, 0), 1)
    }

    private var ringColor: Color {
        if signedPercent <= 0 {
            return .red
        }
        if signedPercent < 15 {
            return .orange
        }
        return .accentColor
    }

    private var primaryNumberColor: Color {
        signedPercent <= 0 ? .red : .primary
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color(.tertiarySystemFill), lineWidth: style.strokeWidth)

            Circle()
                .trim(from: 0, to: progressFraction)
                .stroke(
                    ringColor,
                    style: StrokeStyle(lineWidth: style.strokeWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .opacity(progressFraction > 0 ? 1 : 0)

            centerLabel
        }
        .padding(style.strokeWidth / 2)
        .frame(width: resolvedDiameter, height: resolvedDiameter)
        .animation(
            AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.25),
            value: progressFraction
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("V5 额度")
        .accessibilityValue("\(signedPercent)%")
    }

    @ViewBuilder
    private var centerLabel: some View {
        switch style {
        case .compact:
            Text("\(signedPercent)")
                .font(.system(size: 11, weight: .bold).monospacedDigit())
                .foregroundStyle(primaryNumberColor)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, 2)
                .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                .animation(
                    AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.2),
                    value: signedPercent
                )
        case .large:
            let innerDiameter = resolvedDiameter - style.strokeWidth * 2
            VStack(spacing: 0) {
                Text("\(signedPercent)%")
                    .font(.system(size: max(12, resolvedDiameter * 0.225), weight: .bold).monospacedDigit())
                    .foregroundStyle(primaryNumberColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                    .animation(
                        AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.2),
                        value: signedPercent
                    )

                Text("V5")
                    .font(.system(size: max(11, resolvedDiameter * 0.18), weight: .semibold))
                    .foregroundStyle(Color(.secondaryLabel))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: innerDiameter - 4)
        }
    }
}

#if DEBUG
    #Preview {
        HStack(spacing: 24) {
            QuotaRingView(signedPercent: 72, clampedPercent: 72, style: .compact)
            QuotaRingView(signedPercent: 25, clampedPercent: 25, style: .compact)
            QuotaRingView(signedPercent: 8, clampedPercent: 8, style: .large)
            QuotaRingView(signedPercent: 0, clampedPercent: 0, style: .large)
        }
        .padding()
    }
#endif
