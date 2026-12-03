import SwiftUI

// Сводка вверху окна Desqueeze: что задаёт пресет, что добавляет камера и что в итоге на экране.
// Пример: «Пресет Ш×1.00 · В×1.50 · камера ×1.5» и ниже «итог Ш×1.00 · В×2.25 · 90°».
struct DesqueezeSummaryView: View {
    @ObservedObject var store: LensPresetStore

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.headline)
                .foregroundStyle(.white)
                .lineLimit(2)
            Text(lensLine)
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Text(resultLine)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.white)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var hasCameraDesqueeze: Bool {
        store.cameraDesqueeze != DesqueezeCameraFactor.off
    }

    private var title: String {
        store.selectedPreset?.name ?? String(localized: "Настроено вручную")
    }

    // Объектив: значения пресета (или ручные) и поправка камеры, если она включена.
    private var lensLine: String {
        let source = store.selectedPreset == nil ? String(localized: "Вручную") : String(localized: "Пресет")
        let lens = "\(source) \(Self.scales(store.transform))"
        guard hasCameraDesqueeze else { return String(localized: "\(lens) · камера выкл") }
        return String(localized: "\(lens) · камера ×\(DesqueezeCameraFactor.label(store.cameraDesqueeze))")
    }

    // Что реально на экране.
    private var resultLine: String {
        let shown = store.displayTransform
        let prefix = hasCameraDesqueeze ? String(localized: "→ итог ") : String(localized: "Итог ")
        return prefix + "\(Self.scales(shown)) · \(shown.rotation.rawValue)°"
    }

    static func scales(_ t: AnamorphicTransform) -> String {
        String(localized: "Ш\(MonitorScaleRow.format(t.scaleX)) · В\(MonitorScaleRow.format(t.scaleY))")
    }
}
