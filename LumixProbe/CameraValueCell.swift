import SwiftUI

// Ячейки значений по краям кадра: маленькая подпись сверху и крупное значение снизу.
// Одинаковые сверху и снизу, чтобы края выглядели как одна система.

// Ячейка настройки камеры. Касание открывает панель изменения.
// Если камера значение не отдаёт (например, диафрагма у мануального объектива), видно «—»,
// ячейка приглушена и не нажимается.
struct CameraSettingCell: View {
    let status: CameraStatus
    let setting: CameraSetting
    // Какая настройка сейчас открыта в панели (чтобы подсветить ячейку).
    let openSetting: CameraSetting?
    let onSelect: (CameraSetting) -> Void

    var body: some View {
        if setting == .whiteBalance || setting == .kelvin {
            whiteBalanceCell
        } else {
            let value = status.values[setting]?.label
            CameraValueCell(
                caption: Self.caption(for: setting),
                value: value,
                accessibilityTitle: setting.title,
                isSelected: openSetting == setting,
                action: { onSelect(setting) }
            )
        }
    }

    // Короткие подписи над значениями, в одном стиле для обоих краёв.
    static func caption(for setting: CameraSetting) -> String {
        switch setting {
        case .iso: return "ISO"
        case .shutter: return String(localized: "Выдержка")
        case .aperture: return String(localized: "Диафрагма")
        case .whiteBalance, .kelvin: return String(localized: "Баланс")
        case .exposureComp: return "EV"
        }
    }

    // Баланс белого: если на камере выбран слот K1–K4, в ячейке видна температура в кельвинах,
    // а касание открывает сразу изменение температуры.
    private var whiteBalanceCell: some View {
        let wbLabel = status.values[.whiteBalance]?.label
        let kelvin = status.values[.kelvin]?.label
        let isKelvinSlot = wbLabel?.hasPrefix("K") ?? false
        let showsKelvin = isKelvinSlot && kelvin != nil
        let title = Self.caption(for: .whiteBalance)
        let caption = showsKelvin ? "\(title) \(wbLabel ?? "")" : title
        let target: CameraSetting = isKelvinSlot ? .kelvin : .whiteBalance
        return CameraValueCell(
            caption: caption,
            value: showsKelvin ? kelvin : wbLabel,
            accessibilityTitle: CameraSetting.whiteBalance.title,
            isSelected: openSetting == .whiteBalance || openSetting == .kelvin,
            action: { onSelect(target) }
        )
    }
}

// Нажимаемая ячейка значения.
struct CameraValueCell: View {
    let caption: String
    let value: String?
    let accessibilityTitle: String
    var isSelected = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            CameraCellLabel(caption: caption, value: value ?? "—")
                .opacity(value == nil ? 0.4 : 1)
        }
        .buttonStyle(CameraCellButtonStyle(isSelected: isSelected))
        .disabled(value == nil)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var accessibilityText: String {
        guard let value else { return String(localized: "\(accessibilityTitle), камера не передаёт значение") }
        return String(localized: "\(accessibilityTitle) \(value), изменить")
    }
}

// Общий вид ячейки: подпись и значение.
struct CameraCellLabel: View {
    let caption: String
    let value: String

    static let minWidth: CGFloat = 58

    var body: some View {
        VStack(spacing: 0) {
            Text(caption)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .padding(.horizontal, 6)
        .frame(minWidth: Self.minWidth, minHeight: 44)
        .contentShape(Rectangle())
    }
}

// Нажатая или открытая в панели ячейка подсвечивается скруглённой плашкой.
struct CameraCellButtonStyle: ButtonStyle {
    var isSelected = false

    func makeBody(configuration: Configuration) -> some View {
        let strength = configuration.isPressed ? 0.18 : (isSelected ? 0.14 : 0)
        return configuration.label
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(strength))
            )
    }
}
