import SwiftUI

// Готовые варианты настроек камеры вместо ручного ввода: отмечаешь касанием, выбор сохраняется.
// Нужны только для того, чтобы сопоставить коды камеры с понятными названиями.
struct FormatChoiceChips: View {
    @Binding var selection: String

    // Группы вариантов: в одной группе выбирается один вариант.
    private static let groups: [(title: String, options: [String])] = [
        ("Файл", ["MP4 Lite", "MP4", "MOV"]),
        ("Область кадра", ["Полный кадр", "APS-C", "Pixel by Pixel"]),
        ("E-стабилизация", ["E-стаб. выкл", "E-стаб. вкл", "E-стаб. улучшенная"]),
        ("Анаморфотная стабилизация", ["Анаморф. выкл", "Анаморф. 1.5x"])
    ]

    private var chosen: [String] {
        selection.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Self.groups, id: \.title) { group in
                VStack(alignment: .leading, spacing: 6) {
                    Text(LocalizedStringKey(group.title))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        ForEach(group.options, id: \.self) { option in
                            chip(option, in: group.options)
                        }
                    }
                }
            }
        }
    }

    private func chip(_ option: String, in group: [String]) -> some View {
        let isOn = chosen.contains(option)
        return Button {
            toggle(option, in: group)
        } label: {
            Text(LocalizedStringKey(option))
                .font(.footnote.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(isOn ? Color.black : Color.white)
                .padding(.horizontal, 10)
                .frame(minHeight: 36)
                .background(Capsule().fill(isOn ? Color.white : Color.white.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    // В группе остаётся один вариант; повторное касание снимает отметку.
    private func toggle(_ option: String, in group: [String]) {
        let wasOn = chosen.contains(option)
        var next = chosen.filter { !group.contains($0) }
        if !wasOn { next.append(option) }
        selection = next.joined(separator: ", ")
    }
}
