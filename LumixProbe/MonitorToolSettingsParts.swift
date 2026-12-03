import SwiftUI

// Мелкие части окон настроек: выбор цвета пиков, выбор рамок, легенда ложного цвета.

// MARK: - Цвет пиков

struct MonitorPeakingColorChips: View {
    @Binding var selection: PeakingColor

    var body: some View {
        HStack(spacing: 10) {
            ForEach(PeakingColor.allCases) { color in
                chip(color)
            }
        }
    }

    private func chip(_ color: PeakingColor) -> some View {
        let isSelected = color == selection
        let rgb = color.rgb
        return Button {
            selection = color
        } label: {
            Circle()
                .fill(Color(red: Double(rgb.x), green: Double(rgb.y), blue: Double(rgb.z)))
                .frame(width: 28, height: 28)
                .padding(4)
                .overlay(Circle().stroke(Color.white, lineWidth: isSelected ? 2 : 0))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(color.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Рамки кадра

// Выбор рамок: можно включить несколько сразу. Все видны без прокрутки вбок.
// Вверху быстрый набор «16:9 + 9:16», «Нет» снимает все рамки.
struct MonitorFrameGuideChips: View {
    @Binding var selection: Set<FrameGuide>

    private let columns = [GridItem(.adaptive(minimum: 64), spacing: 8)]
    private static let pair = FrameGuide.wideAndVertical

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            pairButton
            LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                chip(title: String(localized: "Нет"), isSelected: selection.isEmpty, color: nil,
                     label: String(localized: "Без рамок")) { selection = [] }
                ForEach(FrameGuide.allCases) { guide in
                    chip(title: guide.title, isSelected: selection.contains(guide), color: guide.color,
                         label: String(localized: "Рамка \(guide.title)")) { toggle(guide) }
                }
            }
        }
    }

    private func toggle(_ guide: FrameGuide) {
        var copy = selection
        if copy.contains(guide) { copy.remove(guide) } else { copy.insert(guide) }
        selection = copy
    }

    // Одно касание: включить ровно 16:9 и 9:16; повторное касание снимает их.
    private var pairButton: some View {
        let isOn = selection == Self.pair
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button {
            selection = isOn ? [] : Self.pair
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "aspectratio")
                Text("16:9 + 9:16")
                    .monospacedDigit()
                Spacer(minLength: 0)
                if isOn { Image(systemName: "checkmark").font(.footnote.weight(.bold)) }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(isOn ? Color.black : Color.white)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(shape.fill(isOn ? Color.white : Color.white.opacity(0.12)))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Рамки 16 на 9 и 9 на 16 вместе")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    // Кнопка рамки: цветная точка того же цвета, что и рамка на картинке.
    private func chip(title: String, isSelected: Bool, color: Color?, label: String,
                      action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button(action: action) {
            HStack(spacing: 6) {
                if let color {
                    Circle().fill(color).frame(width: 8, height: 8)
                }
                Text(title)
                    .monospacedDigit()
            }
            .font(.subheadline.weight(isSelected ? .semibold : .regular))
            .foregroundStyle(isSelected ? Color.black : Color.white)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(shape.fill(isSelected ? Color.white : Color.white.opacity(0.12)))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Легенда ложного цвета

// Шкала ложного цвета приложения: какой цвет какой яркости соответствует.
struct MonitorFalseColorLegend: View {
    private struct Band: Identifiable {
        let range: String
        let meaning: String
        let color: Color
        var id: String { range }
    }

    private static let bands: [Band] = [
        Band(range: String(localized: "меньше 3%"), meaning: String(localized: "провал в чёрное"), color: Color(red: 0.5, green: 0.2, blue: 0.75)),
        Band(range: "3–10%", meaning: String(localized: "глубокие тени"), color: Color(red: 0.2, green: 0.4, blue: 0.95)),
        Band(range: "10–38%", meaning: String(localized: "тени"), color: Color(white: 0.4)),
        Band(range: "38–48%", meaning: String(localized: "средний серый, кожа"), color: Color(red: 0.25, green: 0.75, blue: 0.3)),
        Band(range: "48–70%", meaning: String(localized: "светлые тона"), color: Color(white: 0.72)),
        Band(range: "70–85%", meaning: String(localized: "яркие участки"), color: Color(red: 0.95, green: 0.85, blue: 0.2)),
        Band(range: "85–97%", meaning: String(localized: "почти пересвет"), color: Color(red: 0.98, green: 0.55, blue: 0.15)),
        Band(range: String(localized: "97% и выше"), meaning: String(localized: "пересвет"), color: Color(red: 0.92, green: 0.2, blue: 0.2))
    ]

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
            ForEach(Self.bands) { band in
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(band.color)
                        .frame(width: 22, height: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(band.range)
                            .font(.footnote.weight(.semibold))
                            .monospacedDigit()
                        Text(band.meaning)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}
