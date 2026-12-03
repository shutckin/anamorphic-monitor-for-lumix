import SwiftUI

// Рамки кадра, сетка третей и безопасная зона поверх картинки.
// Можно включить несколько пропорций сразу (например, 16:9 и 9:16): каждая рамка по центру картинки,
// своим спокойным цветом и с подписью в своём углу.
// Затемнение в два слоя: вне всех рамок темнее (это не попадёт ни в один формат),
// между общей частью и краем любой рамки светлее (попадёт только в часть форматов).
// Светлая середина: то, что войдёт во все выбранные форматы.
// Сетка и безопасная зона: без рамок по всей картинке, с одной рамкой внутри неё (белым),
// с несколькими внутри каждой, цветом этой рамки.
// imageRect: прямоугольник картинки в координатах контейнера (AnamorphicTransform.fittedRect).
struct FrameGuidesOverlay: View {
    let settings: MonitorToolSettings
    let imageRect: CGRect

    private static let outsideShade = 0.5
    private static let partialShade = 0.22
    private static let corners: [Alignment] = [.topLeading, .topTrailing, .bottomLeading, .bottomTrailing]

    // Рамка, уже размещённая на картинке, и угол для её подписи.
    private struct Placed: Identifiable {
        let guide: FrameGuide
        let rect: CGRect
        let corner: Alignment
        var id: FrameGuide { guide }
    }

    private var isVisible: Bool {
        settings.guidesVisible && ScopeMath.isDrawable(imageRect)
    }

    // Углы подписей идут по кругу, чтобы подписи соседних рамок (1.85 и 2.39) не налезали друг на друга.
    private var placed: [Placed] {
        guard isVisible else { return [] }
        let active = FrameGuide.allCases.filter { settings.frameGuides.contains($0) }
        return active.enumerated().map { index, guide in
            Placed(guide: guide,
                   rect: ScopeMath.fittedRect(aspect: guide.aspect, in: imageRect),
                   corner: Self.corners[index % Self.corners.count])
        }
    }

    var body: some View {
        let guides = placed
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in draw(guides, in: context) }
            ForEach(guides) { caption(for: $0) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Рисование

    private func draw(_ guides: [Placed], in context: GraphicsContext) {
        guard isVisible else { return }
        if !guides.isEmpty { shade(guides, context: context) }
        for item in guides {
            context.stroke(Path(item.rect.insetBy(dx: 0.5, dy: 0.5)),
                           with: .color(item.guide.color.opacity(0.9)), lineWidth: 1)
        }
        drawGridAndSafeArea(guides, context: context)
    }

    // Затемнение вне всех рамок и полутень там, где рамки не совпадают.
    private func shade(_ guides: [Placed], context: GraphicsContext) {
        var outside = context
        for item in guides {
            outside.clip(to: Path(item.rect), options: .inverse)
        }
        outside.fill(Path(imageRect), with: .color(.black.opacity(Self.outsideShade)))

        guard guides.count > 1 else { return }
        let common = guides.dropFirst().reduce(guides[0].rect) { $0.intersection($1.rect) }
        var partial = context
        partial.clip(to: Path(common), options: .inverse)
        var union = Path()
        for item in guides { union.addRect(item.rect) }
        // Ненулевое правило заливки: пересекающиеся рамки закрашиваются один раз.
        partial.fill(union, with: .color(.black.opacity(Self.partialShade)))
    }

    private func drawGridAndSafeArea(_ guides: [Placed], context: GraphicsContext) {
        guard settings.gridEnabled || settings.safeAreaEnabled else { return }
        if guides.count > 1 {
            for item in guides {
                drawGridAndSafeArea(in: item.rect, color: item.guide.color, context: context)
            }
        } else {
            drawGridAndSafeArea(in: guides.first?.rect ?? imageRect, color: .white, context: context)
        }
    }

    private func drawGridAndSafeArea(in rect: CGRect, color: Color, context: GraphicsContext) {
        if settings.gridEnabled {
            var path = Path()
            for (start, end) in ScopeMath.thirdsLines(in: rect) {
                path.move(to: start)
                path.addLine(to: end)
            }
            context.stroke(path, with: .color(color.opacity(0.4)), lineWidth: 0.5)
        }
        if settings.safeAreaEnabled {
            context.stroke(Path(ScopeMath.safeAreaRect(in: rect)), with: .color(color.opacity(0.6)),
                           style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
        }
    }

    // MARK: - Подпись

    // Подпись пропорции в своём углу рамки, цветом рамки.
    private func caption(for item: Placed) -> some View {
        Text(item.guide.title)
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(item.guide.color)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.black.opacity(0.5))
            )
            .padding(6)
            .frame(width: item.rect.width, height: item.rect.height, alignment: item.corner)
            .position(x: item.rect.midX, y: item.rect.midY)
    }
}

// Цвет каждой рамки: спокойные, хорошо различимые оттенки.
extension FrameGuide {
    var color: Color {
        switch self {
        case .r16x9: return Color(red: 0.55, green: 0.78, blue: 1)     // голубой
        case .r9x16: return Color(red: 1, green: 0.78, blue: 0.45)     // тёплый янтарный
        case .r4x5: return Color(red: 0.6, green: 0.9, blue: 0.65)     // мятный
        case .r1x1: return Color(red: 1, green: 0.62, blue: 0.68)      // розовый
        case .r185: return Color(red: 0.95, green: 0.95, blue: 0.62)   // бледно-жёлтый
        case .r239: return Color(red: 0.6, green: 0.92, blue: 0.92)    // бирюзовый
        }
    }
}
