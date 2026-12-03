import SwiftUI

// MARK: - Круг-проверка

// Тонкий белый круг по центру картинки, диаметр — 60% её короткой стороны.
// Если круглый предмет в кадре совпадает с кругом по форме, desqueeze подобран верно.
// imageRect — прямоугольник картинки в координатах контейнера (с учётом лупы).
struct MonitorCircleOverlay: View {
    let imageRect: CGRect

    private static let diameterShare: CGFloat = 0.6

    var body: some View {
        ZStack {
            if imageRect.width > 0, imageRect.height > 0 {
                let diameter = min(imageRect.width, imageRect.height) * Self.diameterShare
                Circle()
                    .stroke(Color.white.opacity(0.9), lineWidth: 1.5)
                    .frame(width: diameter, height: diameter)
                    .position(x: imageRect.midX, y: imageRect.midY)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Нет картинки

// Пока кадров нет, по центру экрана спокойная подсказка: что сейчас происходит с камерой.
// Видна и при спрятанной панели, чтобы чёрный экран не выглядел как зависание.
struct MonitorNoSignalView: View {
    @ObservedObject var ptp: PTPProbe
    @ObservedObject var live: PTPLiveView

    private var hasFrames: Bool { live.isRunning && live.fps > 0 }

    private var title: String {
        ptp.connectedCamera == nil ? String(localized: "Камера не подключена") : String(localized: "Жду картинку с камеры")
    }

    private var detail: String {
        if ptp.connectedCamera == nil {
            return String(localized: "Подключите камеру кабелем USB-C и включите её")
        }
        return ptp.isReady ? live.status : ptp.status
    }

    var body: some View {
        if !hasFrames {
            VStack(spacing: 8) {
                Image(systemName: "cable.connector")
                    .font(.system(size: 28, weight: .regular))
                    .foregroundStyle(.white.opacity(0.5))
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.85))
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.55))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
            }
            .padding(.horizontal, 32)
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
        }
    }
}
