import Foundation

// Популярные значения для быстрых кнопок в окне изменения настройки.
// Берём только то, что камера сама разрешает сейчас (список options), поэтому
// сравниваем не строки, а числа из подписей: камера пишет «F2.0», а не «F2», «L.100», а не «100».
enum CameraPopularValues {
    static func pick(for setting: CameraSetting, from options: [CameraValue]) -> [CameraValue] {
        switch setting {
        case .shutter:
            return exactNumbers([25, 48, 50, 60, 100, 120, 200], in: options, parse: shutterDenominator)
        case .kelvin:
            return nearestNumbers([2800, 3200, 4300, 5000, 5600, 6500], in: options, parse: kelvin)
        case .iso:
            return isoValues(options)
        case .aperture:
            return exactNumbers([1.4, 2, 2.8, 4, 5.6, 8, 11], in: options, parse: fNumber)
        case .exposureComp:
            return exposureValues(options)
        case .whiteBalance:
            // Режимов баланса белого немного: показываем все.
            return options
        }
    }

    // MARK: - Подбор

    // Значение из списка, число которого совпадает с целью (с небольшим допуском на округление).
    private static func exactNumbers(_ targets: [Double], in options: [CameraValue],
                                     parse: (String) -> Double?) -> [CameraValue] {
        let parsed = options.compactMap { option in parse(option.label).map { (option, $0) } }
        let picked = targets.compactMap { target in
            parsed.first(where: { abs($0.1 - target) <= target * 0.02 })?.0
        }
        return unique(picked)
    }

    // Ближайшее доступное значение к каждой цели (для кельвинов шаг у камеры бывает 100K и крупнее).
    private static func nearestNumbers(_ targets: [Double], in options: [CameraValue],
                                       parse: (String) -> Double?) -> [CameraValue] {
        let parsed = options.compactMap { option in parse(option.label).map { (option, $0) } }
        guard !parsed.isEmpty else { return [] }
        let picked = targets.compactMap { target in
            parsed.min(by: { abs($0.1 - target) < abs($1.1 - target) })?.0
        }
        return unique(picked)
    }

    private static func isoValues(_ options: [CameraValue]) -> [CameraValue] {
        let auto = options.filter { $0.label == "AUTO" }
        let numbers = exactNumbers([100, 200, 400, 800, 1600, 3200, 6400], in: options, parse: isoNumber)
        return unique(auto + numbers)
    }

    private static func exposureValues(_ options: [CameraValue]) -> [CameraValue] {
        let minus = "\u{2212}"
        let labels = ["\(minus)1", "\(minus)2/3", "\(minus)1/3", "±0", "+1/3", "+2/3", "+1"]
        return labels.compactMap { label in options.first(where: { $0.label == label }) }
    }

    // Без повторов, порядок сохраняется.
    private static func unique(_ values: [CameraValue]) -> [CameraValue] {
        var seen = Set<UInt32>()
        return values.filter { seen.insert($0.raw).inserted }
    }

    // MARK: - Порядок для стрелок

    // Камера отдаёт список в своём порядке (у экспокоррекции, например, сначала плюсы, потом минусы),
    // поэтому для стрелок раскладываем значения по возрастанию числа: «›» — дальше по шкале.
    // Выдержка — от длинной к короткой («›» — быстрее). Подписи без числа («AUTO», «A», «B») — в начале.
    // Режимы баланса белого остаются в порядке камеры.
    static func ordered(for setting: CameraSetting, _ options: [CameraValue]) -> [CameraValue] {
        guard let key = sortKey(for: setting) else { return options }
        return options.enumerated()
            .sorted { lhs, rhs in
                let a = key(lhs.element.label) ?? -.infinity
                let b = key(rhs.element.label) ?? -.infinity
                return a == b ? lhs.offset < rhs.offset : a < b
            }
            .map(\.element)
    }

    private static func sortKey(for setting: CameraSetting) -> ((String) -> Double?)? {
        switch setting {
        case .iso: return isoNumber
        case .shutter: return { label in shutterSeconds(label).map { -$0 } }
        case .aperture: return fNumber
        case .kelvin: return kelvin
        case .exposureComp: return exposureSteps
        case .whiteBalance: return nil
        }
    }

    // MARK: - Числа из подписей

    // «1/50» → 0.02 с, «2"» → 2 с, «B» — длиннее любой выдержки.
    private static func shutterSeconds(_ label: String) -> Double? {
        if label == "B" { return .greatestFiniteMagnitude }
        if let denominator = shutterDenominator(label), denominator > 0 { return 1 / denominator }
        guard label.hasSuffix("\"") else { return nil }
        return Double(label.dropLast())
    }

    // «−1 2/3» → −1.667, «+1/3» → 0.333, «±0» → 0.
    private static func exposureSteps(_ label: String) -> Double? {
        if label == "±0" { return 0 }
        guard let first = label.first, first == "+" || first == "\u{2212}" else { return nil }
        let sign: Double = first == "+" ? 1 : -1
        var total = 0.0
        for part in label.dropFirst().split(separator: " ") {
            let pieces = part.split(separator: "/")
            if pieces.count == 2, let top = Double(pieces[0]), let bottom = Double(pieces[1]), bottom > 0 {
                total += top / bottom
            } else if let whole = Double(part) {
                total += whole
            } else {
                return nil
            }
        }
        return sign * total
    }

    // «1/50» → 50. Длинные выдержки в секундах («2"») сюда не попадают.
    private static func shutterDenominator(_ label: String) -> Double? {
        guard label.hasPrefix("1/") else { return nil }
        return Double(label.dropFirst(2))
    }

    // «5600K» → 5600.
    private static func kelvin(_ label: String) -> Double? {
        guard label.hasSuffix("K") else { return nil }
        return Double(label.dropLast())
    }

    // «F2.8» → 2.8.
    private static func fNumber(_ label: String) -> Double? {
        guard label.hasPrefix("F") else { return nil }
        return Double(label.dropFirst())
    }

    // «800» → 800, «L.100» → 100.
    private static func isoNumber(_ label: String) -> Double? {
        Double(label.hasPrefix("L.") ? String(label.dropFirst(2)) : label)
    }
}
