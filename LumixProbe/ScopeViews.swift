import SwiftUI

// Скопы. Спокойный стиль операторского монитора: тёмная полупрозрачная карточка,
// светлые тонкие линии, системный шрифт (цифры — только .monospacedDigit()).

// Общий размер и фон карточек скопов.
private enum ScopeCard {
    static let size = CGSize(width: 180, height: 96)
    static let cornerRadius: CGFloat = 8
    static let inset: CGFloat = 8
    static let guideColor = Color.white.opacity(0.14)
}

private struct ScopeCardStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(width: ScopeCard.size.width, height: ScopeCard.size.height)
            .background(
                RoundedRectangle(cornerRadius: ScopeCard.cornerRadius, style: .continuous)
                    .fill(Color.black.opacity(0.55))
            )
            .clipShape(RoundedRectangle(cornerRadius: ScopeCard.cornerRadius, style: .continuous))
    }
}

private extension View {
    func scopeCard() -> some View { modifier(ScopeCardStyle()) }
}

// MARK: - Гистограмма

// Гистограмма: яркость и каналы RGB.
struct HistogramView: View {
    let data: HistogramData?

    var body: some View {
        Canvas { context, size in
            let plot = CGRect(origin: .zero, size: size).insetBy(dx: ScopeCard.inset, dy: ScopeCard.inset)
            drawGuides(in: plot, context: context)
            guard let data else { return }
            context.fill(areaPath(data.luma, in: plot), with: .color(.white.opacity(0.32)))
            context.stroke(linePath(data.luma, in: plot), with: .color(.white.opacity(0.7)), lineWidth: 0.75)
            let channels: [([Float], Color)] = [
                (data.red, Color(red: 1, green: 0.38, blue: 0.36)),
                (data.green, Color(red: 0.42, green: 0.9, blue: 0.5)),
                (data.blue, Color(red: 0.4, green: 0.62, blue: 1))
            ]
            for (values, color) in channels {
                context.stroke(linePath(values, in: plot), with: .color(color.opacity(0.65)), lineWidth: 1)
            }
        }
        .scopeCard()
        .accessibilityLabel("Гистограмма")
    }

    // Вертикальные линии 0, 50 и 100%.
    private func drawGuides(in plot: CGRect, context: GraphicsContext) {
        var path = Path()
        for fraction in [0.0, 0.5, 1.0] {
            let x = plot.minX + plot.width * fraction
            path.move(to: CGPoint(x: x, y: plot.minY))
            path.addLine(to: CGPoint(x: x, y: plot.maxY))
        }
        context.stroke(path, with: .color(ScopeCard.guideColor), lineWidth: 0.5)
    }

    // Точки кривой: корзина i → x, значение 0…1 → высота.
    private func points(_ values: [Float], in plot: CGRect) -> [CGPoint] {
        let last = max(values.count - 1, 1)
        return values.enumerated().map { index, value in
            let x = plot.minX + plot.width * CGFloat(index) / CGFloat(last)
            let y = plot.maxY - plot.height * CGFloat(min(max(value, 0), 1))
            return CGPoint(x: x, y: y)
        }
    }

    private func linePath(_ values: [Float], in plot: CGRect) -> Path {
        var path = Path()
        path.addLines(points(values, in: plot))
        return path
    }

    // Залитая область под кривой яркости.
    private func areaPath(_ values: [Float], in plot: CGRect) -> Path {
        let line = points(values, in: plot)
        guard let first = line.first, let last = line.last else { return Path() }
        var path = Path()
        path.move(to: CGPoint(x: first.x, y: plot.maxY))
        // addLines начал бы новый контур, поэтому точки добавляются по одной.
        for point in line { path.addLine(to: point) }
        path.addLine(to: CGPoint(x: last.x, y: plot.maxY))
        path.closeSubpath()
        return path
    }
}

// MARK: - Волновой монитор

// Волновой монитор (яркость по горизонтали кадра).
struct WaveformView: View {
    let image: CGImage?

    private static let labelWidth: CGFloat = 20
    private static let levels: [(value: CGFloat, label: String)] = [(1, "100"), (0.5, "50"), (0, "0")]

    var body: some View {
        HStack(spacing: 4) {
            labels
            plot
        }
        .padding(ScopeCard.inset)
        .scopeCard()
        .accessibilityLabel("Волновой монитор")
    }

    // Подписи уровней слева от графика.
    private var labels: some View {
        GeometryReader { proxy in
            ForEach(Self.levels, id: \.label) { level in
                Text(level.label)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.5))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: Self.labelWidth, alignment: .trailing)
                    .position(x: Self.labelWidth / 2, y: proxy.size.height * (1 - level.value))
            }
        }
        .frame(width: Self.labelWidth)
    }

    // Сама картинка следа и горизонтальные линии 0/50/100.
    private var plot: some View {
        ZStack {
            Canvas { context, size in
                var path = Path()
                for level in Self.levels {
                    let y = size.height * (1 - level.value)
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(path, with: .color(ScopeCard.guideColor), lineWidth: 0.5)
            }
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.medium)
            }
        }
    }
}
