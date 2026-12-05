import SwiftUI

// Значки состояния камеры для верхней строки: связь, запись и батарея.
// Всё, о чём камера не ответила, просто не показывается.

// MARK: - Запись

// Во время записи красная точка и «REC» (на узком экране только точка);
// камера занята — короткая серая подпись; в ожидании ничего.
struct MonitorRecordIndicator: View {
    let record: CameraRecordState
    var showsText = true

    var body: some View {
        switch record {
        case .recording:
            HStack(spacing: 5) {
                Circle()
                    .fill(Color(red: 0.95, green: 0.23, blue: 0.2))
                    .frame(width: 9, height: 9)
                if showsText {
                    Text("REC")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.white)
                }
            }
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Идёт запись")
        case .busy(let label):
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(1)
                .accessibilityLabel("Камера занята: \(label)")
        case .standby, .unknown:
            EmptyView()
        }
    }
}

// MARK: - Связь с камерой

enum MonitorConnectionState: Equatable {
    case streaming, connecting, absent
}

// Значок кабеля цветом состояния: зелёный — картинка идёт, жёлтый — подключение, серый — камеры нет.
// Рядом имя камеры, если хватает места.
struct MonitorConnectionLabel: View {
    let state: MonitorConnectionState
    let cameraName: String
    let showsName: Bool
    var isWireless = false

    private var color: Color {
        switch state {
        case .streaming: return Color(red: 0.35, green: 0.85, blue: 0.45)
        case .connecting: return Color(red: 1.0, green: 0.72, blue: 0.25)
        case .absent: return Color.white.opacity(0.45)
        }
    }

    private var stateDescription: String {
        switch state {
        case .streaming: return String(localized: "картинка идёт")
        case .connecting: return String(localized: "подключение")
        case .absent: return String(localized: "камера не подключена")
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: isWireless ? "wifi" : "cable.connector")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(color)
            if showsName {
                Text(cameraName)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Камера: \(cameraName)")
        .accessibilityValue(stateDescription)
    }
}

// MARK: - Батарея

// Значок батареи по уровню заряда и проценты (на самом узком экране только значок).
// Мало заряда — значок красный.
struct MonitorBatteryLabel: View {
    let percent: Int
    var showsPercent = true

    private var symbol: String {
        switch percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    private var isLow: Bool { percent <= 15 }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.footnote.weight(.medium))
                .foregroundStyle(isLow ? Color(red: 1.0, green: 0.4, blue: 0.35) : .white.opacity(0.9))
            if showsPercent {
                Text("\(percent)%")
                    .font(.footnote.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Батарея камеры \(percent) процентов")
    }
}
