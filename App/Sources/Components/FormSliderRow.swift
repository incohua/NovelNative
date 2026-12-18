import SwiftUI

/// `Form` 面板内统一参数滑杆行：标题 + 等宽数值（自动遵循 Reduce Motion）+ 原生 `Slider` + 禁用态透明度。
struct FormSliderRow: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 0.05
    var fractionLength: Int = 2
    var isDisabled = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var valueAnimation: Animation {
        AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.18)
    }

    private var formattedValue: String {
        if fractionLength <= 0 {
            return Int(value.rounded()).formatted()
        }
        return value.formatted(.number.precision(.fractionLength(fractionLength)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(formattedValue)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                    .animation(valueAnimation, value: formattedValue)
            }
            Slider(value: $value, in: range, step: step)
                .accessibilityLabel(title)
                .disabled(isDisabled)
        }
        .opacity(isDisabled ? 0.6 : 1.0)
    }
}

#if DEBUG
    #Preview {
        @Previewable @State var value = 0.65
        Form {
            FormSliderRow(title: "参考强度", value: $value, range: 0...1, step: 0.05)
        }
    }
#endif
