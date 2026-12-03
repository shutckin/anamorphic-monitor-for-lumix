import CoreGraphics
import Foundation

// Desqueeze, включённый в самой камере. Камера сжимает высоту исходного кадра в d раз
// (кадр 3:2 1280×853 при ×1.5 приходит 1280×568). Монитор возвращает эту высоту назад,
// а растяжение объектива затем делает пресет, как будто камера ничего не трогала.
enum DesqueezeCameraFactor {
    // Выбор в окне: значение и подпись. 1.0 значит «выключено».
    static let choices: [(value: Double, label: String)] = [
        (1.0, String(localized: "Выкл")), (1.3, "1.3"), (1.33, "1.33"), (1.5, "1.5"),
        (1.6, "1.6"), (1.8, "1.8"), (2.0, "2.0")
    ]

    static let off = 1.0

    // Базовые пропорции кадра по приоритету: сенсор S1R II 3:2, затем видео 16:9, затем 4:3.
    private static let baseAspects: [Double] = [3.0 / 2.0, 16.0 / 9.0, 4.0 / 3.0]
    // Допуск по пропорции: размеры кадра округлены до пикселя.
    private static let tolerance = 0.015
    // Совпадения, отличающиеся меньше чем на 0,5 %, считаются равными.
    private static let tieMargin = 0.005
    // Сжатый камерой кадр всегда заметно шире 2:1; всё уже считаем обычным кадром.
    private static let minSqueezedAspect = 2.0

    // Подпись коэффициента: «1.5», «1.33», «2.0».
    static func label(_ value: Double) -> String {
        if let choice = choices.first(where: { abs($0.value - value) < 0.001 }) {
            return choice.label
        }
        return String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    // Значение из сохранённых настроек приводится к ближайшему пункту выбора; мусор даёт «Выкл».
    static func normalized(_ value: Double) -> Double {
        guard value.isFinite,
              let nearest = choices.min(by: { abs($0.value - value) < abs($1.value - value) }),
              abs(nearest.value - value) < 0.05 else { return off }
        return nearest.value
    }

    // Какой desqueeze камеры виден по размеру кадра. nil — понять нельзя.
    // Широкий кадр, совпадающий с «база × коэффициент», даёт этот коэффициент;
    // кадр ровно 3:2, 16:9 или 4:3 значит, что камера кадр не сжимает (1.0).
    static func detect(frameSize size: CGSize) -> Double? {
        guard size.width > 0, size.height > 0 else { return nil }
        let aspect = Double(size.width / size.height)
        if baseAspects.contains(where: { matches(aspect, $0) }) {
            return off
        }
        guard aspect >= minSqueezedAspect * (1 - tolerance) else { return nil }
        return bestSqueezedMatch(aspect)
    }

    // Самое точное совпадение. Почти равные (разница меньше tieMargin, это погрешность округления
    // размеров кадра) решает приоритет базы: сенсор 3:2 важнее всего.
    // Порог «шире 2:1» применяется только к самому кадру: 3:2 × 1.33 = 1.995 должен находиться.
    private static func bestSqueezedMatch(_ aspect: Double) -> Double? {
        let candidates = baseAspects.enumerated().flatMap { priority, base in
            choices
                .filter { $0.value > off }
                .map { (factor: $0.value, priority: priority, error: relativeError(aspect, base * $0.value)) }
        }
        .filter { $0.error <= tolerance }
        guard let bestError = candidates.map(\.error).min() else { return nil }
        return candidates
            .filter { $0.error <= bestError + tieMargin }
            .min(by: { ($0.priority, $0.error) < ($1.priority, $1.error) })?
            .factor
    }

    // Кадр уже объясняется текущей настройкой (какая-то база × factor): тогда подсказка не нужна.
    static func frame(_ size: CGSize, fits factor: Double) -> Bool {
        guard size.width > 0, size.height > 0 else { return false }
        let aspect = Double(size.width / size.height)
        return baseAspects.contains(where: { matches(aspect, $0 * factor) })
    }

    private static func matches(_ aspect: Double, _ expected: Double) -> Bool {
        relativeError(aspect, expected) <= tolerance
    }

    private static func relativeError(_ value: Double, _ expected: Double) -> Double {
        abs(value - expected) / expected
    }
}
