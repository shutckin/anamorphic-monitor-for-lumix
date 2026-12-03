import SwiftUI

// Быстрый переключатель инструмента на нижнем краю кадра: пики, зебра, ложный цвет, лупа, рамки.
// Касание включает и выключает, долгое нажатие открывает настройки этого инструмента.
// Включённый выглядит как белая плашка с чёрным значком, как в панели инструментов.
// Подпись под значком есть, когда хватает места; на узком экране остаётся только значок.
struct MonitorQuickToggle: View {
    let tool: MonitorTool
    let isActive: Bool
    let showsTitle: Bool
    let onTap: () -> Void
    let onLongPress: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        VStack(spacing: 1) {
            Image(systemName: tool.systemImage)
                .font(.system(size: 17, weight: .medium))
                .frame(height: 20)
            if showsTitle {
                Text(tool.title)
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .foregroundStyle(isActive ? Color.black : Color.white)
        .padding(.horizontal, showsTitle ? 8 : 0)
        .frame(minWidth: 44, minHeight: 44)
        .background(shape.fill(isActive ? Color.white : Color.white.opacity(0.1)))
        .contentShape(shape)
        .tapAndHold(onTap: onTap, onLongPress: onLongPress)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tool.fullTitle)
        .accessibilityValue(isActive ? String(localized: "включено") : String(localized: "выключено"))
        .accessibilityHint("Включает или выключает. Настройки открываются долгим нажатием")
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onTap() }
        .accessibilityAction(named: "Настройки") { onLongPress() }
    }
}

// Касание и долгое нажатие на одной кнопке. Обычная Button здесь не годится:
// после долгого нажатия она срабатывает ещё и как касание.
private struct TapAndHoldModifier: ViewModifier {
    let onTap: () -> Void
    let onLongPress: () -> Void

    @State private var isPressed = false
    @State private var longPressCount = 0

    func body(content: Content) -> some View {
        content
            .opacity(isPressed ? 0.6 : 1)
            .onTapGesture(perform: onTap)
            .onLongPressGesture(minimumDuration: 0.45) {
                longPressCount += 1
                onLongPress()
            } onPressingChanged: { pressing in
                isPressed = pressing
            }
            .sensoryFeedback(.impact(weight: .light), trigger: longPressCount)
    }
}

extension View {
    // Касание вызывает onTap, долгое нажатие вызывает onLongPress (с лёгким откликом), без двойного срабатывания.
    func tapAndHold(onTap: @escaping () -> Void, onLongPress: @escaping () -> Void) -> some View {
        modifier(TapAndHoldModifier(onTap: onTap, onLongPress: onLongPress))
    }
}
