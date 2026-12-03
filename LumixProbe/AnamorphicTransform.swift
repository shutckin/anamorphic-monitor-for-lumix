import CoreGraphics
import simd

// Поворот картинки на экране четвертями оборота, по часовой стрелке.
enum QuarterTurn: Int, Codable, CaseIterable, Equatable {
    case r0 = 0, r90 = 90, r180 = 180, r270 = 270

    var next: QuarterTurn {
        let all = QuarterTurn.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }

    var isSideways: Bool { self == .r90 || self == .r270 }
    var steps: Int { rawValue / 90 }
}

// Геометрия прямоугольника картинки для отрисовки: 4 угла в порядке
// TL, TR, BL, BR (порядок «triangle strip»).
// positions — в координатах Metal NDC (-1…1, ось Y вверх);
// texCoords — координаты в исходной текстуре (0…1, начало в левом верхнем углу).
struct QuadGeometry: Equatable {
    let positions: [SIMD2<Float>]
    let texCoords: [SIMD2<Float>]
}

// Главное преобразование монитора. Порядок операций фиксирован:
//   1) масштаб по осям ИСХОДНОГО кадра (сенсора): scaleX, scaleY — это и есть desqueeze;
//   2) поворот на экране четвертями оборота;
//   3) отражения по осям ЭКРАНА;
//   4) вписывание в экран с сохранением пропорций и необязательным увеличением zoom.
// Какую ось растягивать, не зашито: это решает пресет, проверяется по круглому предмету в кадре.
struct AnamorphicTransform: Codable, Equatable {
    var scaleX: Double = 1
    var scaleY: Double = 1
    var rotation: QuarterTurn = .r0
    var flipHorizontal = false
    var flipVertical = false

    static let identity = AnamorphicTransform()
    // Диапазон легко поменять в одном месте.
    static let scaleRange: ClosedRange<Double> = 0.25...4.0

    // Размер картинки после масштаба и поворота (в пикселях исходника), до вписывания в экран.
    func outputSize(for source: CGSize) -> CGSize {
        let scaled = CGSize(width: source.width * clamp(scaleX), height: source.height * clamp(scaleY))
        return rotation.isSideways ? CGSize(width: scaled.height, height: scaled.width) : scaled
    }

    // Прямоугольник картинки внутри контейнера (в его точках). Нужен для наложений: сетки, рамки, круг.
    // zoom > 1 — лупа: картинка увеличивается вокруг точки center (доли выходной картинки, 0…1),
    // но край картинки не отходит от края экрана, если картинка больше экрана.
    func fittedRect(source: CGSize, in container: CGSize, zoom: Double = 1,
                    center: CGPoint = CGPoint(x: 0.5, y: 0.5)) -> CGRect {
        let output = outputSize(for: source)
        guard output.width > 0, output.height > 0, container.width > 0, container.height > 0 else { return .zero }
        let fit = min(container.width / output.width, container.height / output.height) * max(zoom, 0.01)
        let size = CGSize(width: output.width * fit, height: output.height * fit)
        return CGRect(
            x: Self.origin(length: size.width, container: container.width, center: center.x),
            y: Self.origin(length: size.height, container: container.height, center: center.y),
            width: size.width,
            height: size.height
        )
    }

    // Геометрия для Metal: углы прямоугольника на экране и какие углы текстуры в них попадают.
    func quad(source: CGSize, drawable: CGSize, zoom: Double = 1,
              center: CGPoint = CGPoint(x: 0.5, y: 0.5)) -> QuadGeometry {
        let rect = fittedRect(source: source, in: drawable, zoom: zoom, center: center)
        guard rect.width > 0, rect.height > 0 else {
            return QuadGeometry(positions: Array(repeating: .zero, count: 4), texCoords: Array(repeating: .zero, count: 4))
        }
        // Пиксели экрана (y вниз) → NDC (y вверх).
        let left = Float(rect.minX / drawable.width * 2 - 1)
        let right = Float(rect.maxX / drawable.width * 2 - 1)
        let top = Float(1 - rect.minY / drawable.height * 2)
        let bottom = Float(1 - rect.maxY / drawable.height * 2)
        let positions: [SIMD2<Float>] = [
            SIMD2(left, top), SIMD2(right, top),         // TL, TR
            SIMD2(left, bottom), SIMD2(right, bottom)    // BL, BR
        ]
        return QuadGeometry(positions: positions, texCoords: stripTexCoords())
    }

    // Начало картинки по одной оси: точка center встаёт в середину экрана;
    // если картинка больше экрана, края не отходят от краёв экрана; если меньше — по центру.
    private static func origin(length: CGFloat, container: CGFloat, center: CGFloat) -> CGFloat {
        guard length > container else { return (container - length) / 2 }
        let wanted = container / 2 - min(max(center, 0), 1) * length
        return min(max(wanted, container - length), 0)
    }

    // MARK: - Внутреннее

    // Углы исходника по часовой стрелке: TL, TR, BR, BL.
    private static let sourceCornersClockwise: [SIMD2<Float>] = [
        SIMD2(0, 0), SIMD2(1, 0), SIMD2(1, 1), SIMD2(0, 1)
    ]

    private func stripTexCoords() -> [SIMD2<Float>] {
        // Экранные углы по часовой стрелке: 0=TL, 1=TR, 2=BR, 3=BL.
        // При повороте на k четвертей по часовой экранный угол i показывает угол исходника (i - k) mod 4.
        let corners = Self.sourceCornersClockwise
        var screen = (0..<4).map { corners[($0 - rotation.steps + 4) % 4] }
        if flipHorizontal {
            screen = [screen[1], screen[0], screen[3], screen[2]]
        }
        if flipVertical {
            screen = [screen[3], screen[2], screen[1], screen[0]]
        }
        // Порядок для triangle strip: TL, TR, BL, BR.
        return [screen[0], screen[1], screen[3], screen[2]]
    }

    private func clamp(_ value: Double) -> Double {
        min(max(value, Self.scaleRange.lowerBound), Self.scaleRange.upperBound)
    }
}
