import SwiftUI

// Слой картинки на весь экран (включая зоны под вырезом и полоской «домой»):
// вывод Metal, рамки, круг-проверка и прозрачный слой жестов поверх.
// Камеру этот слой не слушает: размер кадра приходит снаружи (sourceSize меняется редко).
//
// Жесты:
//   • одно касание — закрыть открытую панель, а если её нет — спрятать/показать края кадра
//     (срабатывает, только когда двойное не состоялось);
//   • двойное касание — лупа вкл/выкл, центр лупы в точке касания;
//   • перетаскивание при включённой лупе — сдвиг области увеличения;
//   • быстрое смахивание в любую сторону при выключенной лупе — чистая картинка и обратно.
struct MonitorImageLayer: View {
    let live: PTPLiveView
    let wireless: LumixLiveStream
    let transform: AnamorphicTransform
    let tools: MonitorToolSettings
    let sourceSize: CGSize
    let showsCircle: Bool
    let onSingleTap: () -> Void
    // Точка касания в долях картинки (0…1 по каждой оси).
    let onDoubleTap: (CGPoint) -> Void
    // Сдвиг пальца, размер картинки на экране и размер экрана — для пересчёта центра лупы.
    let onPanChanged: (_ translation: CGSize, _ imageSize: CGSize, _ container: CGSize) -> Void
    let onPanEnded: () -> Void
    let onSwipe: () -> Void

    // Палец должен сдвинуться хотя бы на столько точек, чтобы это считалось перетаскиванием, а не касанием.
    private static let dragThreshold: CGFloat = 12
    // Смахивание: заметный сдвиг и быстрый палец (или просто длинный сдвиг).
    private static let swipeMinDistance: CGFloat = 40
    private static let swipeLongDistance: CGFloat = 90
    private static let swipeMinSpeed: CGFloat = 250

    var body: some View {
        GeometryReader { geometry in
            let container = geometry.size
            let rect = transform.fittedRect(
                source: sourceSize,
                in: container,
                zoom: tools.effectiveZoom,
                center: tools.effectiveCenter
            )
            ZStack {
                Color.black
                MetalMonitorView(live: live, transform: transform, tools: tools, wireless: wireless)
                FrameGuidesOverlay(settings: tools, imageRect: rect)
                    .frame(width: container.width, height: container.height)
                    .allowsHitTesting(false)
                if showsCircle {
                    MonitorCircleOverlay(imageRect: rect)
                }
                gestureSurface(imageRect: rect, container: container)
            }
        }
        .ignoresSafeArea()
    }

    // Прозрачный слой ловит жесты: так они работают при любой реализации вида Metal.
    private func gestureSurface(imageRect: CGRect, container: CGSize) -> some View {
        let doubleTap = SpatialTapGesture(count: 2)
            .onEnded { value in
                onDoubleTap(Self.normalized(value.location, in: imageRect))
            }
        let singleTap = TapGesture(count: 1)
            .onEnded { onSingleTap() }
        // Одиночное касание ждёт, пока двойное не провалится.
        let taps = doubleTap.exclusively(before: singleTap)
        let pan = DragGesture(minimumDistance: Self.dragThreshold)
            .onChanged { value in
                // Без лупы палец ничего не двигает: ждём конца жеста, вдруг это смахивание.
                guard tools.magnifyEnabled else { return }
                onPanChanged(value.translation, imageRect.size, container)
            }
            .onEnded { value in
                if tools.magnifyEnabled {
                    onPanEnded()
                } else if Self.isSwipe(value) {
                    onSwipe()
                }
            }

        return Color.clear
            .contentShape(Rectangle())
            .gesture(taps)
            .simultaneousGesture(pan)
            .accessibilityElement()
            .accessibilityLabel("Картинка камеры")
            .accessibilityHint("Касание или смахивание прячет и возвращает значения по краям кадра. Двойное касание включает лупу")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onSingleTap() }
            .accessibilityAction(named: "Лупа") {
                onDoubleTap(CGPoint(x: 0.5, y: 0.5))
            }
    }

    private static func isSwipe(_ value: DragGesture.Value) -> Bool {
        let distance = hypot(value.translation.width, value.translation.height)
        let speed = hypot(value.velocity.width, value.velocity.height)
        guard distance >= swipeMinDistance else { return false }
        return speed >= swipeMinSpeed || distance >= swipeLongDistance
    }

    // Точка экрана → доли картинки, с ограничением 0…1 (касание по чёрным полям — к ближнему краю).
    private static func normalized(_ point: CGPoint, in rect: CGRect) -> CGPoint {
        guard rect.width > 0, rect.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        return CGPoint(
            x: min(max((point.x - rect.minX) / rect.width, 0), 1),
            y: min(max((point.y - rect.minY) / rect.height, 0), 1)
        )
    }
}
