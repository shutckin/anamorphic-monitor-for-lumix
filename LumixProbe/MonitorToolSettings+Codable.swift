import CoreGraphics
import Foundation

// Сохранение настроек инструментов в UserDefaults.
// Каждое поле читается мягко: если ключа нет (настройки сохранены старой версией приложения),
// берётся значение по умолчанию, а не сбрасывается всё сразу.
// Старая версия хранила одну рамку в ключе "frameGuide" ("none", "r16x9"…):
// она превращается в набор из этой рамки, "none" и неизвестное значение превращаются в пустой набор.
// Инициализатор живёт в расширении, чтобы у структуры остался обычный MonitorToolSettings().
extension MonitorToolSettings: Codable {
    private enum CodingKeys: String, CodingKey {
        case peakingEnabled, peakingColor, peakingSensitivity
        case zebraEnabled, zebraLevel
        case falseColorEnabled
        case lutEnabled, lutName
        case brightBoostEnabled, brightScreenMax, brightHDR
        case histogramEnabled, waveformEnabled
        case frameGuides, gridEnabled, safeAreaEnabled, guidesVisible
        case magnifyEnabled, magnifyLevel, magnifyCenter
    }

    // Ключи прошлых версий: только читаются, обратно не пишутся.
    private enum LegacyKeys: String, CodingKey {
        case frameGuide
    }

    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        peakingEnabled = Self.read(c, .peakingEnabled, peakingEnabled)
        peakingColor = Self.read(c, .peakingColor, peakingColor)
        peakingSensitivity = Self.read(c, .peakingSensitivity, peakingSensitivity)
        zebraEnabled = Self.read(c, .zebraEnabled, zebraEnabled)
        zebraLevel = Self.read(c, .zebraLevel, zebraLevel)
        falseColorEnabled = Self.read(c, .falseColorEnabled, falseColorEnabled)
        lutEnabled = Self.read(c, .lutEnabled, lutEnabled)
        lutName = Self.read(c, .lutName, lutName)
        brightBoostEnabled = Self.read(c, .brightBoostEnabled, brightBoostEnabled)
        brightScreenMax = Self.read(c, .brightScreenMax, brightScreenMax)
        brightHDR = Self.read(c, .brightHDR, brightHDR)
        histogramEnabled = Self.read(c, .histogramEnabled, histogramEnabled)
        waveformEnabled = Self.read(c, .waveformEnabled, waveformEnabled)
        gridEnabled = Self.read(c, .gridEnabled, gridEnabled)
        safeAreaEnabled = Self.read(c, .safeAreaEnabled, safeAreaEnabled)
        guidesVisible = Self.read(c, .guidesVisible, guidesVisible)
        magnifyEnabled = Self.read(c, .magnifyEnabled, magnifyEnabled)
        magnifyLevel = Self.read(c, .magnifyLevel, magnifyLevel)
        magnifyCenter = Self.read(c, .magnifyCenter, magnifyCenter)
        frameGuides = Self.readGuides(c, decoder: decoder)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(peakingEnabled, forKey: .peakingEnabled)
        try c.encode(peakingColor, forKey: .peakingColor)
        try c.encode(peakingSensitivity, forKey: .peakingSensitivity)
        try c.encode(zebraEnabled, forKey: .zebraEnabled)
        try c.encode(zebraLevel, forKey: .zebraLevel)
        try c.encode(falseColorEnabled, forKey: .falseColorEnabled)
        try c.encode(lutEnabled, forKey: .lutEnabled)
        try c.encodeIfPresent(lutName, forKey: .lutName)
        try c.encode(brightBoostEnabled, forKey: .brightBoostEnabled)
        try c.encode(brightScreenMax, forKey: .brightScreenMax)
        try c.encode(brightHDR, forKey: .brightHDR)
        try c.encode(histogramEnabled, forKey: .histogramEnabled)
        try c.encode(waveformEnabled, forKey: .waveformEnabled)
        // Порядок как в списке рамок, чтобы сохранённые данные не менялись от запуска к запуску.
        try c.encode(FrameGuide.allCases.filter { frameGuides.contains($0) }, forKey: .frameGuides)
        try c.encode(gridEnabled, forKey: .gridEnabled)
        try c.encode(safeAreaEnabled, forKey: .safeAreaEnabled)
        try c.encode(guidesVisible, forKey: .guidesVisible)
        try c.encode(magnifyEnabled, forKey: .magnifyEnabled)
        try c.encode(magnifyLevel, forKey: .magnifyLevel)
        try c.encode(magnifyCenter, forKey: .magnifyCenter)
    }

    // Значение поля или запасное, если ключа нет или он не читается.
    private static func read<T: Decodable>(_ c: KeyedDecodingContainer<CodingKeys>,
                                           _ key: CodingKeys, _ fallback: T) -> T {
        ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
    }

    // Новый ключ хранит список рамок (неизвестные пропускаются); иначе старая одиночная рамка.
    private static func readGuides(_ c: KeyedDecodingContainer<CodingKeys>, decoder: Decoder) -> Set<FrameGuide> {
        if let raw = (try? c.decodeIfPresent([String].self, forKey: .frameGuides)) ?? nil {
            return Set(raw.compactMap(FrameGuide.init(rawValue:)))
        }
        guard let legacy = try? decoder.container(keyedBy: LegacyKeys.self),
              let old = (try? legacy.decodeIfPresent(String.self, forKey: .frameGuide)) ?? nil,
              let guide = FrameGuide(rawValue: old) else { return [] }
        return [guide]
    }
}
