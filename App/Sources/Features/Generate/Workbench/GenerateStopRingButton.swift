import SwiftUI

/// 生成中右下角停止按钮：支持按实时步数/张数展示推进进度弧，并在无步数等待期自动切回顺滑渐隐旋转弧线。
struct GenerateStopRingButton: View {
    var progress: Double?
    var size: CGFloat = 40
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let indeterminateRevolutionDuration: Double = 1.0
    private static let shimmerRevolutionDuration: Double = 1.8

    var body: some View {
        Button(action: action) {
            TimelineView(.animation(paused: reduceMotion)) { context in
                let now = context.date.timeIntervalSinceReferenceDate
                let indeterminateDegrees =
                    reduceMotion
                    ? 0.0
                    : (now.truncatingRemainder(dividingBy: Self.indeterminateRevolutionDuration)
                        / Self.indeterminateRevolutionDuration) * 360.0
                let shimmerDegrees =
                    reduceMotion
                    ? 0.0
                    : (now.truncatingRemainder(dividingBy: Self.shimmerRevolutionDuration)
                        / Self.shimmerRevolutionDuration) * 360.0

                ZStack {
                    Circle()
                        .stroke(Color.accentColor.opacity(0.16), lineWidth: 2.75)

                    if let progress, progress > 0 {
                        let clamped = min(1.0, max(0.0, progress))
                        Circle()
                            .trim(from: 0.0, to: clamped)
                            .stroke(
                                Color.accentColor,
                                style: StrokeStyle(lineWidth: 2.75, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))

                        if !reduceMotion {
                            Circle()
                                .trim(from: 0.0, to: 0.14)
                                .stroke(
                                    Color.white.opacity(0.45),
                                    style: StrokeStyle(lineWidth: 2.75, lineCap: .round)
                                )
                                .rotationEffect(.degrees(shimmerDegrees - 90))
                                .mask {
                                    Circle()
                                        .trim(from: 0.0, to: clamped)
                                        .stroke(style: StrokeStyle(lineWidth: 4, lineCap: .round))
                                        .rotationEffect(.degrees(-90))
                                }
                        }
                    } else {
                        Circle()
                            .trim(from: 0.0, to: 0.32)
                            .stroke(
                                AngularGradient(
                                    stops: [
                                        .init(color: Color.accentColor.opacity(0.08), location: 0.0),
                                        .init(color: Color.accentColor, location: 0.32),
                                        .init(color: .clear, location: 0.33),
                                    ],
                                    center: .center
                                ),
                                style: StrokeStyle(lineWidth: 2.75, lineCap: .round)
                            )
                            .rotationEffect(.degrees(indeterminateDegrees))
                    }

                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                        .fill(Color.accentColor)
                        .frame(width: 12, height: 12)
                }
                .padding(1.5)
                .frame(width: size, height: size)
                .contentShape(Circle().inset(by: -2))
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.3), value: progress)
        .buttonStyle(GenerateStopRingButtonStyle(reduceMotion: reduceMotion))
        .accessibilityLabel("停止生成")
    }
}

private struct GenerateStopRingButtonStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1.0 : (configuration.isPressed ? 0.92 : 1.0))
            .opacity(configuration.isPressed ? 0.82 : 1.0)
            .animation(
                reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.16),
                value: configuration.isPressed
            )
    }
}

#Preview {
    GenerateStopRingButton(action: {})
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20, style: .continuous))
        .padding()
}
