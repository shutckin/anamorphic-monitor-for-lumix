import SwiftUI

// Кнопка «Инструменты» на нижнем краю: открывает и закрывает панель инструментов.
// Маленький кружок с числом показывает, сколько инструментов сейчас включено.
// На узком экране остаётся только значок.
struct MonitorToolsButton: View {
    let showsTitle: Bool
    let activeCount: Int
    let isOpen: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 18, weight: .medium))
                    .overlay(alignment: .topTrailing) {
                        if activeCount > 0 && !showsTitle { countBadge.offset(x: 10, y: -8) }
                    }
                if showsTitle {
                    Text("Инструменты")
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .fixedSize()
                    if activeCount > 0 { countBadge }
                }
            }
            .foregroundStyle(isOpen ? Color.black : Color.white)
            .padding(.horizontal, showsTitle ? 12 : 0)
            .frame(minWidth: 44, minHeight: 36)
            .background(
                Capsule().fill(isOpen ? Color.white : Color.white.opacity(showsTitle ? 0.12 : 0))
            )
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Инструменты")
        .accessibilityValue(activeCount > 0 ? String(localized: "включено: \(activeCount)") : String(localized: "ничего не включено"))
        .accessibilityHint(isOpen ? String(localized: "Закрывает панель инструментов") : String(localized: "Открывает панель инструментов"))
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }

    private var countBadge: some View {
        Text("\(activeCount)")
            .font(.caption2.weight(.bold))
            .monospacedDigit()
            .foregroundStyle(isOpen ? Color.white : Color.black)
            .frame(minWidth: 16, minHeight: 16)
            .background(Circle().fill(isOpen ? Color.black : Color.white))
    }
}
