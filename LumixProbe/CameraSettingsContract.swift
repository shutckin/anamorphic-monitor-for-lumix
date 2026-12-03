import Foundation

// Договор между протоколом камеры и интерфейсом. Интерфейс видит только эти типы
// и публичные методы CameraSettingsModel; как они ходят в камеру — забота модели.

// Настройка камеры, которую монитор показывает по краям кадра и даёт поменять.
enum CameraSetting: String, CaseIterable, Identifiable {
    case iso, shutter, aperture, whiteBalance, kelvin, exposureComp

    var id: String { rawValue }

    // Полное имя для заголовка окна выбора.
    var title: String {
        switch self {
        case .iso: return "ISO"
        case .shutter: return String(localized: "Выдержка")
        case .aperture: return String(localized: "Диафрагма")
        case .whiteBalance: return String(localized: "Баланс белого")
        case .kelvin: return String(localized: "Цветовая температура")
        case .exposureComp: return String(localized: "Экспокоррекция")
        }
    }

    // Короткая подпись над значением на краю кадра.
    var shortTitle: String {
        switch self {
        case .iso: return "ISO"
        case .shutter: return "SHUTTER"
        case .aperture: return "IRIS"
        case .whiteBalance: return "WB"
        case .kelvin: return "K"
        case .exposureComp: return "EV"
        }
    }
}

// Одно значение настройки: число, которое понимает камера (raw), и подпись для человека (label).
struct CameraValue: Hashable, Identifiable {
    let raw: UInt32
    let label: String
    var id: UInt32 { raw }
}

// Состояние записи видео.
enum CameraRecordState: Equatable {
    case unknown
    case standby
    case recording
    case busy(String)   // камера занята: меню, просмотр и т.п.; строка — подпись для человека
}

// Всё, что монитор показывает о камере. Пустые поля — «камера не ответила», интерфейс их прячет.
struct CameraStatus: Equatable {
    var values: [CameraSetting: CameraValue] = [:]
    var modeLabel: String?        // «M», «A», «S», «P», «Видео», «S&Q»…
    var photoStyleLabel: String?  // «V-Log», «Like709»…
    var batteryPercent: Int?
    var record: CameraRecordState = .unknown
    var isConnected = false       // камера хотя бы раз ответила на чтение настроек
}
