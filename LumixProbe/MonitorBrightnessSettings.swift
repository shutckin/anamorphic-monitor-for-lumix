import SwiftUI

// Настройки «Яркость для улицы»: экран на максимум и подъём картинки в запас яркости HDR.
struct MonitorBrightnessSettings: View {
    @Binding var settings: MonitorToolSettings
    @ObservedObject private var status = MonitorBrightnessStatus.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Toggle("Яркость для улицы", isOn: $settings.brightBoostEnabled)
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Экран на максимум", isOn: $settings.brightScreenMax)
                Toggle("Подъём как у HDR-видео", isOn: $settings.brightHDR)
            }
            .disabled(!settings.brightBoostEnabled)
            if settings.wantsHDRBoost {
                note(headroomText)
            }
            note(String(localized: "Подъём HDR показывает картинку ярче обычного максимума экрана, белое в кадре идёт на пиковую яркость. Зебра и ложный цвет считаются до подъёма и не меняются."))
            note(String(localized: "На улице держите включённой автояркость в настройках iPhone (Универсальный доступ → Дисплей и размер текста): только с ней экран разгоняется на солнце. Горячий iPhone сам приглушает экран."))
        }
    }

    private var headroomText: String {
        guard status.headroom > 1.05 else {
            return String(localized: "Сейчас экран не даёт запаса сверх обычной яркости: так бывает на ярком солнце, когда экран уже на пике, и при нагреве.")
        }
        let value = status.headroom.formatted(.number.precision(.fractionLength(1)))
        return String(localized: "Запас яркости сейчас: ×\(value) к обычному максимуму.")
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
