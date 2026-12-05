import CoreGraphics
import Foundation
import simd

// Настройки инструментов монитора (пики фокуса, зебра, ложный цвет, скопы, рамки, лупа).
// Это общий контракт: его читают рендер Metal, анализатор кадров и интерфейс.

// Цвет пиков фокуса.
enum PeakingColor: String, Codable, CaseIterable, Identifiable {
    case red, yellow, green, blue, white

    var id: String { rawValue }

    var title: String {
        switch self {
        case .red: return String(localized: "Красный")
        case .yellow: return String(localized: "Жёлтый")
        case .green: return String(localized: "Зелёный")
        case .blue: return String(localized: "Синий")
        case .white: return String(localized: "Белый")
        }
    }

    // Цвет для шейдера, 0…1.
    var rgb: SIMD3<Float> {
        switch self {
        case .red: return SIMD3(1, 0.15, 0.15)
        case .yellow: return SIMD3(1, 0.9, 0.1)
        case .green: return SIMD3(0.2, 1, 0.3)
        case .blue: return SIMD3(0.2, 0.55, 1)
        case .white: return SIMD3(1, 1, 1)
        }
    }
}

// Рамка кадра: пропорция ширина/высота поверх картинки. Можно включить сразу несколько.
enum FrameGuide: String, Codable, CaseIterable, Identifiable {
    case r9x16, r4x5, r1x1, r16x9, r185, r239

    var id: String { rawValue }

    var title: String {
        switch self {
        case .r9x16: return "9:16"
        case .r4x5: return "4:5"
        case .r1x1: return "1:1"
        case .r16x9: return "16:9"
        case .r185: return "1.85"
        case .r239: return "2.39"
        }
    }

    // Отношение ширины к высоте.
    var aspect: CGFloat {
        switch self {
        case .r9x16: return 9.0 / 16.0
        case .r4x5: return 4.0 / 5.0
        case .r1x1: return 1
        case .r16x9: return 16.0 / 9.0
        case .r185: return 1.85
        case .r239: return 2.39
        }
    }

    // Самое частое сочетание: горизонталь и вертикаль сразу.
    static let wideAndVertical: Set<FrameGuide> = [.r16x9, .r9x16]
}

struct MonitorToolSettings: Equatable {
    // Пики фокуса: подсветка резких границ.
    var peakingEnabled = false
    var peakingColor: PeakingColor = .red
    var peakingSensitivity: Double = 0.5          // 0…1, больше — подсвечивает более слабые границы

    // Зебра: полосы на пересвеченных участках.
    var zebraEnabled = false
    var zebraLevel: Double = 0.95                 // порог яркости 0.5…1.0 (0.95 ≈ 95 IRE)

    // Ложный цвет: яркость раскрашивается шкалой экспозиции.
    var falseColorEnabled = false

    // LUT в приложении: камера отдаёт чистый лог, LUT накладывается здесь (имя файла из LUTLibrary).
    var lutEnabled = false
    var lutName: String?

    // Яркость для улицы: экран на максимум и подъём картинки в запас яркости HDR (как у HDR-видео).
    var brightBoostEnabled = false
    var brightScreenMax = true
    var brightHDR = true

    // Скопы.
    var histogramEnabled = false
    var waveformEnabled = false

    // Рамки и сетки. guidesVisible: общий выключатель: прячет рамки, не забывая, какие выбраны.
    var frameGuides: Set<FrameGuide> = []
    var gridEnabled = false                        // сетка третей
    var safeAreaEnabled = false                    // безопасная зона 90%
    var guidesVisible = true

    // Лупа: увеличение вокруг точки центра (доли выходной картинки, 0…1).
    var magnifyEnabled = false
    var magnifyLevel: Double = 2
    var magnifyCenter = CGPoint(x: 0.5, y: 0.5)

    static let zebraRange: ClosedRange<Double> = 0.5...1.0
    static let magnifyLevels: [Double] = [2, 4]

    // Увеличение, которое реально уходит в рендер.
    var effectiveZoom: Double { magnifyEnabled ? magnifyLevel : 1 }
    var effectiveCenter: CGPoint { magnifyEnabled ? magnifyCenter : CGPoint(x: 0.5, y: 0.5) }

    // Выбрано ли хоть что-то из рамок и сеток.
    var hasGuideContent: Bool { !frameGuides.isEmpty || gridEnabled || safeAreaEnabled }

    // Видны ли рамки на картинке прямо сейчас.
    var showsGuides: Bool { guidesVisible && hasGuideContent }

    // Быстрое вкл/выкл рамок одним касанием. Если ничего не выбрано, включаются 16:9 и 9:16.
    func togglingGuides() -> MonitorToolSettings {
        var copy = self
        if showsGuides {
            copy.guidesVisible = false
        } else {
            if !hasGuideContent { copy.frameGuides = FrameGuide.wideAndVertical }
            copy.guidesVisible = true
        }
        return copy
    }
}

// Хранит настройки инструментов и помнит их между запусками.
final class MonitorToolStore: ObservableObject {
    @Published var settings: MonitorToolSettings {
        didSet { if settings != oldValue { save() } }
    }

    private let defaults: UserDefaults
    private static let key = "monitor.toolSettings"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(MonitorToolSettings.self, from: data) {
            settings = Self.droppingMissingLUT(saved)
        } else {
            settings = MonitorToolSettings()
        }
        // Встроенный LUT впервые попал в список: выбираем его, включается кнопкой «LUT».
        if settings.lutName == nil, let seeded = LUTLibrary.shared.seededNames.first {
            settings.lutName = seeded
            save()  // didSet в init не срабатывает, сохраняем сами
        }
    }

    // Файл выбранного LUT пропал (например, после восстановления телефона): не показываем LUT включённым.
    private static func droppingMissingLUT(_ saved: MonitorToolSettings) -> MonitorToolSettings {
        guard let name = saved.lutName, !LUTLibrary.shared.contains(name) else { return saved }
        var copy = saved
        copy.lutName = nil
        copy.lutEnabled = false
        return copy
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: Self.key)
    }
}

extension MonitorToolSettings {
    // Держать ли ползунок яркости экрана на максимуме, пока открыт монитор.
    var wantsScreenMax: Bool { brightBoostEnabled && brightScreenMax }
    // Поднимать ли картинку в запас яркости HDR.
    var wantsHDRBoost: Bool { brightBoostEnabled && brightHDR }
}
