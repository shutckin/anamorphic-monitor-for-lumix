import CoreGraphics
import Foundation

// Инструменты нижней панели. Порядок здесь = порядок кнопок на экране.
enum MonitorTool: String, CaseIterable, Identifiable {
    case desqueeze, lut, peaking, zebra, falseColor, histogram, waveform, guides, magnifier, brightness

    var id: String { rawValue }

    // Короткая подпись под значком.
    var title: String {
        switch self {
        case .desqueeze: return "Desqueeze"
        case .lut: return "LUT"
        case .peaking: return String(localized: "Пики")
        case .zebra: return String(localized: "Зебра")
        case .falseColor: return String(localized: "Ложный цвет")
        case .histogram: return String(localized: "Гистограмма")
        case .waveform: return String(localized: "Волна")
        case .guides: return String(localized: "Рамки")
        case .magnifier: return String(localized: "Лупа")
        case .brightness: return String(localized: "Яркость")
        }
    }

    // Полное название для заголовка окна настроек и для VoiceOver.
    var fullTitle: String {
        switch self {
        case .desqueeze: return String(localized: "Desqueeze и пресеты")
        case .lut: return String(localized: "LUT в приложении")
        case .peaking: return String(localized: "Пики фокуса")
        case .zebra: return String(localized: "Зебра")
        case .falseColor: return String(localized: "Ложный цвет")
        case .histogram: return String(localized: "Гистограмма")
        case .waveform: return String(localized: "Волновой монитор")
        case .guides: return String(localized: "Рамки и сетка")
        case .magnifier: return String(localized: "Лупа")
        case .brightness: return String(localized: "Яркость для улицы")
        }
    }

    // Значки SF Symbols (все есть в iOS 17).
    var systemImage: String {
        switch self {
        case .desqueeze: return "arrow.left.and.right.square"
        case .lut: return "camera.filters"
        case .peaking: return "scope"
        case .zebra: return "circle.lefthalf.striped.horizontal"
        case .falseColor: return "paintpalette"
        case .histogram: return "chart.bar"
        case .waveform: return "waveform"
        case .guides: return "rectangle.split.3x3"
        case .magnifier: return "plus.magnifyingglass"
        case .brightness: return "sun.max"
        }
    }

    // Касание по кнопке открывает окно (а не включает инструмент) только у Desqueeze.
    var tapOpensSheet: Bool {
        self == .desqueeze
    }

    // Быстрые переключатели на нижнем краю, в порядке на экране.
    static let quickToggles: [MonitorTool] = [.lut, .brightness, .peaking, .zebra, .falseColor, .magnifier, .guides]

    // Что остаётся на узком экране: первые в этом списке уходят последними.
    // Лупа уходит первой: её и так включает двойное касание по картинке.
    private static let quickPriority: [MonitorTool] = [.peaking, .lut, .brightness, .zebra, .guides, .falseColor, .magnifier]

    // Первые count переключателей по важности, но в порядке на экране.
    static func quickToggles(count: Int) -> [MonitorTool] {
        let kept = Set(quickPriority.prefix(count))
        return quickToggles.filter { kept.contains($0) }
    }

    // Включён ли инструмент сейчас (для подсветки кнопки).
    func isActive(tools: MonitorToolSettings, transform: AnamorphicTransform) -> Bool {
        switch self {
        case .desqueeze: return transform != .identity
        case .lut:
            // LUT, который рендер не смог загрузить, не считается включённым.
            guard tools.lutEnabled, let name = tools.lutName else { return false }
            return LUTLibrary.shared.failedName != name
        case .peaking: return tools.peakingEnabled
        case .zebra: return tools.zebraEnabled
        case .falseColor: return tools.falseColorEnabled
        case .histogram: return tools.histogramEnabled
        case .waveform: return tools.waveformEnabled
        case .guides: return tools.showsGuides
        case .magnifier: return tools.magnifyEnabled
        case .brightness: return tools.wantsScreenMax || tools.wantsHDRBoost
        }
    }

    // Переключение инструментов одним касанием. Лупа из панели включается по центру кадра,
    // рамки включаются и выключаются целиком (выбранные пропорции запоминаются).
    func toggled(_ tools: MonitorToolSettings) -> MonitorToolSettings {
        var copy = tools
        switch self {
        case .lut: copy.lutEnabled.toggle()
        case .peaking: copy.peakingEnabled.toggle()
        case .zebra: copy.zebraEnabled.toggle()
        case .falseColor: copy.falseColorEnabled.toggle()
        case .histogram: copy.histogramEnabled.toggle()
        case .waveform: copy.waveformEnabled.toggle()
        case .magnifier:
            copy.magnifyEnabled.toggle()
            if copy.magnifyEnabled { copy.magnifyCenter = CGPoint(x: 0.5, y: 0.5) }
        case .guides:
            copy = copy.togglingGuides()
        case .brightness: copy.brightBoostEnabled.toggle()
        case .desqueeze:
            break
        }
        return copy
    }
}
