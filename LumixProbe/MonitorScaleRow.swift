import SwiftUI

// Строка «Ширина» / «Высота»: подпись со значением, кнопки −/+ и ползунок.
// Ползунок логарифмический: ×1.00 стоит ровно посередине, сжатие и растяжение занимают равные половины.
struct MonitorScaleRow: View {
    let title: String
    let value: Double
    let onChange: (Double) -> Void

    private static let range = AnamorphicTransform.scaleRange
    private static let step = 0.01

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            header
            Slider(value: sliderBinding, in: Self.logRange)
                .tint(.white.opacity(0.85))
                .accessibilityLabel(title)
                .accessibilityValue(Self.format(value))
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            stepButton(systemName: "minus", label: String(localized: "\(title): уменьшить")) { value - Self.step }
            valueLabel
            stepButton(systemName: "plus", label: String(localized: "\(title): увеличить")) { value + Self.step }
        }
    }

    // Значение «×1.50». Двойное касание возвращает ×1.00.
    private var valueLabel: some View {
        Text(Self.format(value))
            .font(.body.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .frame(minWidth: 64, minHeight: 44)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { onChange(1) }
            .accessibilityLabel("\(title) \(Self.format(value))")
            .accessibilityHint("Двойное касание возвращает ×1.00")
    }

    private func stepButton(systemName: String, label: String, newValue: @escaping () -> Double) -> some View {
        Button {
            onChange(Self.normalize(newValue()))
        } label: {
            Image(systemName: systemName)
                .font(.body.weight(.medium))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.85))
        .accessibilityLabel(label)
    }

    // MARK: - Логарифмическая шкала

    private static var logRange: ClosedRange<Double> {
        log(range.lowerBound)...log(range.upperBound)
    }

    private var sliderBinding: Binding<Double> {
        Binding(
            get: { log(Self.normalize(value)) },
            set: { onChange(Self.normalize(exp($0))) }
        )
    }

    // Округление до сотых и удержание в допустимом диапазоне, чтобы шаги −/+ не накапливали погрешность.
    static func normalize(_ raw: Double) -> Double {
        let rounded = (raw / step).rounded() * step
        return min(max(rounded, range.lowerBound), range.upperBound)
    }

    // Точка как разделитель при любом языке системы: «×1.50».
    static func format(_ value: Double) -> String {
        String(format: "×%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}
