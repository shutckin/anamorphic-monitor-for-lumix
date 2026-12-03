import SwiftUI

// Шапка панели изменения значения: название (у баланса белого — переключатель «Режим / Температура»),
// кнопка «Все» для полного списка и кнопка закрытия.
struct CameraChangerHeader: View {
    @Binding var setting: CameraSetting
    let showsAllToggle: Bool
    @Binding var showsAll: Bool
    let onClose: () -> Void

    private var isWhiteBalancePair: Bool { setting == .whiteBalance || setting == .kelvin }

    var body: some View {
        HStack(spacing: 8) {
            if isWhiteBalancePair {
                Picker("Что менять", selection: $setting) {
                    Text("Режим").tag(CameraSetting.whiteBalance)
                    Text("Температура").tag(CameraSetting.kelvin)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 230)
            } else {
                Text(setting.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 4)
            if showsAllToggle {
                Button(showsAll ? String(localized: "Популярные") : String(localized: "Все значения")) {
                    withAnimation(.easeInOut(duration: 0.2)) { showsAll.toggle() }
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white.opacity(0.85))
                .frame(minHeight: 44)
                .accessibilityHint(showsAll ? String(localized: "Показывает только популярные значения") : String(localized: "Показывает полный список значений камеры"))
            }
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Color.white.opacity(0.12)))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Закрыть")
        }
    }
}
