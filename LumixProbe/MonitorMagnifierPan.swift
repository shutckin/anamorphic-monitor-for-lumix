import CoreGraphics

// Расчёт сдвига лупы пальцем. Картинка едет за пальцем, поэтому центр сдвигается в обратную сторону.
enum MonitorMagnifierPan {
    // Новый центр лупы (доли картинки) по сдвигу пальца от начала жеста.
    static func center(from start: CGPoint, translation: CGSize, imageSize: CGSize, container: CGSize) -> CGPoint {
        CGPoint(
            x: clamp(start.x - translation.width / imageSize.width,
                     length: imageSize.width, container: container.width),
            y: clamp(start.y - translation.height / imageSize.height,
                     length: imageSize.height, container: container.height)
        )
    }

    // Центр в пределах 0…1, а если картинка больше экрана — ещё и так, чтобы край картинки
    // не отходил от края экрана (иначе у края появляется «мёртвая зона» при обратном движении).
    private static func clamp(_ value: CGFloat, length: CGFloat, container: CGFloat) -> CGFloat {
        guard length > container, length > 0 else { return min(max(value, 0), 1) }
        let half = container / length / 2
        return min(max(value, half), 1 - half)
    }
}
