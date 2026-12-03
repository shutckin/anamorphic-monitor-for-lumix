import SwiftUI

// Нижний край кадра. Слева диафрагма и быстрые переключатели инструментов
// (пики, зебра, ложный цвет, лупа, рамки), справа desqueeze, кнопка «Инструменты» и кнопка записи.
// Режим, экспокоррекция и фотостиль здесь не показываются: из приложения они не меняются.
// На узком экране сначала уходят подписи у переключателей и у «Инструментов», затем
// переключатели по одному: лупа, ложный цвет, рамки, зебра, пики. Текст не сжимается.
// За настройками камеры следит только эта строка.
struct MonitorBottomBar: View {
    @ObservedObject var settings: CameraSettingsModel
    let desqueezeText: String
    let presetName: String?
    // Какие инструменты сейчас включены (для подсветки переключателей).
    let activeTools: Set<MonitorTool>
    let activeToolCount: Int
    let isToolsOpen: Bool
    let openSetting: CameraSetting?
    let onSelect: (CameraSetting) -> Void
    let onToolTap: (MonitorTool) -> Void
    let onToolSettings: (MonitorTool) -> Void
    let onDesqueeze: () -> Void
    let onTools: () -> Void

    static let height: CGFloat = 54

    // Насколько плотно собрана строка.
    private struct Density {
        var toggleCount: Int
        var togglesTitled = false
        var toolsTitled = false
    }

    private static let allToggles = MonitorTool.quickToggles.count

    var body: some View {
        // Берётся первый вариант, который помещается целиком.
        ViewThatFits(in: .horizontal) {
            row(Density(toggleCount: Self.allToggles, togglesTitled: true, toolsTitled: true))
            row(Density(toggleCount: Self.allToggles, togglesTitled: true))
            row(Density(toggleCount: Self.allToggles))
            row(Density(toggleCount: 4))
            row(Density(toggleCount: 3))
            row(Density(toggleCount: 2))
            row(Density(toggleCount: 1))
            row(Density(toggleCount: 0))
        }
        .padding(.horizontal, 6)
        .frame(height: Self.height)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private func row(_ density: Density) -> some View {
        let status = settings.status
        return HStack(spacing: 2) {
            CameraSettingCell(status: status, setting: .aperture, openSetting: openSetting, onSelect: onSelect)
            ForEach(MonitorTool.quickToggles(count: density.toggleCount)) { tool in
                MonitorQuickToggle(
                    tool: tool,
                    isActive: activeTools.contains(tool),
                    showsTitle: density.togglesTitled,
                    onTap: { onToolTap(tool) },
                    onLongPress: { onToolSettings(tool) }
                )
            }
            Spacer(minLength: 6)
            desqueezeCell
            MonitorToolsButton(
                showsTitle: density.toolsTitled,
                activeCount: activeToolCount,
                isOpen: isToolsOpen,
                action: onTools
            )
            CameraRecordButton(
                record: status.record,
                isEnabled: status.isConnected,
                action: settings.toggleRecording
            )
        }
    }

    // Что реально растянуто на экране: «В×1.50», «Ш×1.33», обе оси или «×1.00», если ничего.
    static func desqueezeText(for transform: AnamorphicTransform) -> String {
        let stretchesX = abs(transform.scaleX - 1) > 0.005
        let stretchesY = abs(transform.scaleY - 1) > 0.005
        let x = MonitorScaleRow.format(transform.scaleX)
        let y = MonitorScaleRow.format(transform.scaleY)
        switch (stretchesX, stretchesY) {
        case (false, false): return MonitorScaleRow.format(1)
        case (true, false): return String(localized: "Ш\(x)")
        case (false, true): return String(localized: "В\(y)")
        case (true, true): return String(localized: "Ш\(x) В\(y)")
        }
    }

    // Что реально растянуто на экране; касание открывает окно desqueeze.
    private var desqueezeCell: some View {
        Button(action: onDesqueeze) {
            CameraCellLabel(caption: "Desqueeze", value: desqueezeText)
        }
        .buttonStyle(CameraCellButtonStyle())
        .accessibilityLabel("Desqueeze: \(presetName ?? desqueezeText)")
        .accessibilityHint("Открывает пресеты и настройки desqueeze")
    }
}
