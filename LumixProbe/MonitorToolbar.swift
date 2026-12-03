import SwiftUI

// Панель инструментов по кнопке «Инструменты»: все 8 кнопок сеткой 4×2, без прокрутки.
// Портрет — во всю ширину над нижним краем; альбом — в правом нижнем углу, над нижним краем.
// Касание включает инструмент (у Desqueeze открывает окно), долгое нажатие — настройки.
// Фон полупрозрачный, но плотнее краёв кадра, чтобы подписи читались на любой картинке.
struct MonitorToolbar: View {
    let tools: MonitorToolSettings
    let transform: AnamorphicTransform
    let isLandscape: Bool
    let onTap: (MonitorTool) -> Void
    let onSettings: (MonitorTool) -> Void

    // Ширина кнопки в альбомной ориентации: панель остаётся компактной и не закрывает кадр.
    static let landscapeCellWidth: CGFloat = 78
    static let spacing: CGFloat = 6
    static let padding: CGFloat = 8
    private static let columnCount = 4

    // Сколько инструментов включено (без desqueeze: он виден отдельной ячейкой на нижнем краю).
    static func activeCount(tools: MonitorToolSettings, transform: AnamorphicTransform) -> Int {
        MonitorTool.allCases
            .filter { $0 != .desqueeze && $0.isActive(tools: tools, transform: transform) }
            .count
    }

    // Кнопки, разложенные по строкам сетки.
    private var rows: [[MonitorTool]] {
        let all = MonitorTool.allCases
        return stride(from: 0, to: all.count, by: Self.columnCount).map { start in
            Array(all[start..<min(start + Self.columnCount, all.count)])
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        Grid(horizontalSpacing: Self.spacing, verticalSpacing: Self.spacing) {
            ForEach(rows.indices, id: \.self) { index in
                GridRow {
                    ForEach(rows[index]) { tool in
                        cell(for: tool)
                    }
                }
            }
        }
        .padding(Self.padding)
        .background(shape.fill(Color.black.opacity(0.55)))
        .clipShape(shape)
    }

    private func cell(for tool: MonitorTool) -> some View {
        MonitorToolButton(
            tool: tool,
            isActive: tool.isActive(tools: tools, transform: transform),
            onTap: { onTap(tool) },
            onLongPress: { onSettings(tool) }
        )
        .frame(width: isLandscape ? Self.landscapeCellWidth : nil)
        .frame(maxWidth: isLandscape ? nil : .infinity)
    }
}

// Одна кнопка инструмента: значок и подпись внутри скруглённого квадрата.
// Включён — белый квадрат с чёрным значком; выключен — белый значок на тёмном полупрозрачном фоне.
// Касание и долгое нажатие обрабатывает общий модификатор tapAndHold (MonitorQuickToggle.swift).
private struct MonitorToolButton: View {
    let tool: MonitorTool
    let isActive: Bool
    let onTap: () -> Void
    let onLongPress: () -> Void

    private static let cornerRadius: CGFloat = 12

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        VStack(spacing: 4) {
            Image(systemName: tool.systemImage)
                .font(.system(size: 19, weight: .medium))
                .frame(height: 22)
            Text(tool.title)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .foregroundStyle(isActive ? Color.black : Color.white)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, minHeight: 54)
        .background(shape.fill(isActive ? Color.white : Color.white.opacity(0.08)))
        .contentShape(shape)
        .tapAndHold(onTap: onTap, onLongPress: onLongPress)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tool.fullTitle)
        .accessibilityValue(tool.tapOpensSheet ? "" : (isActive ? String(localized: "включено") : String(localized: "выключено")))
        .accessibilityHint(tool.tapOpensSheet ? String(localized: "Открывает настройки") : String(localized: "Включает или выключает. Настройки открываются долгим нажатием"))
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onTap() }
        .accessibilityAction(named: "Настройки") { onLongPress() }
    }
}
