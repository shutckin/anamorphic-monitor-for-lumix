import Foundation

// Качество живой картинки по кабелю. Размер у S1R II не больше 1280×960 (1920×1080 и 1920×1440 камера отклоняет, 0x201D),
// но третье поле формата камера принимает больше своего: проба 05.12.2026 при тех же 25 к/с дала
// поле3 450 → JPEG ~300 КБ, 900 → ~550 КБ, 1800 → ~540 КБ (бывают кадры до 3 МБ). Больше объём кадра = слабее сжатие = больше деталей.
enum CableLiveQuality: Int, CaseIterable, Identifiable {
    case normal = 1
    case high = 2
    case maximum = 4

    static let storageKey = "cable.liveViewQuality"
    static let defaultValue: CableLiveQuality = .high

    var id: Int { rawValue }

    var labelKey: String.LocalizationValue {
        switch self {
        case .normal: return "Обычное"
        case .high: return "Высокое"
        case .maximum: return "Максимальное"
        }
    }

    var label: String { String(localized: labelKey) }

    // Тот же размер и частота, третье поле во столько раз больше камерного.
    func boosted(_ format: LiveViewFormat) -> LiveViewFormat {
        let scaled = min(Int(format.frameSize) * rawValue, Int(UInt16.max))
        return LiveViewFormat(height: format.height, width: format.width, frameSize: UInt16(scaled), fps: format.fps)
    }

    static func load() -> CableLiveQuality {
        let stored = UserDefaults.standard.integer(forKey: storageKey)
        return CableLiveQuality(rawValue: stored) ?? defaultValue
    }

    func save() {
        UserDefaults.standard.set(rawValue, forKey: Self.storageKey)
    }
}
