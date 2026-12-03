import SwiftUI

// Части панели «Запись»: шапка и ряд сегментов типа файла.

// Один вариант настройки для ряда сегментов.
struct RecordingChoice: Identifiable, Equatable {
    let raw: UInt32
    let label: String
    let isEnabled: Bool
    var id: UInt32 { raw }
}

// MARK: - Шапка

// Название, индикатор ожидания, кнопка «прочитать снова» (если список не прочитался) и закрытие.
struct RecordingPanelHeader: View {
    let isBusy: Bool
    let onRetry: (() -> Void)?
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text("Запись")
                .font(.headline)
                .foregroundStyle(.white)
            if isBusy {
                ProgressView()
                    .controlSize(.small)
                    .tint(.white)
                    .accessibilityLabel("Камера применяет или читает настройки")
            }
            Spacer(minLength: 4)
            if let onRetry {
                Button(action: onRetry) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Прочитать список камеры снова")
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

// MARK: - Сегменты

// Подпись слева и сегменты справа. Недоступные варианты видны, но приглушены и не нажимаются.
struct RecordingSegmentRow: View {
    let title: String
    let choices: [RecordingChoice]
    let selected: UInt32?
    let pendingRaw: UInt32?
    // Камера применяет другое значение или идёт запись: касания не принимаем, но и не приглушаем.
    let isLocked: Bool
    let onChoose: (RecordingChoice) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.white.opacity(0.65))
                .frame(minWidth: 64, alignment: .leading)
            HStack(spacing: 2) {
                ForEach(choices) { choice in
                    segment(choice)
                }
            }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.1)))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private func segment(_ choice: RecordingChoice) -> some View {
        let isOn = choice.raw == selected
        return Button { onChoose(choice) } label: {
            HStack(spacing: 4) {
                if choice.raw == pendingRaw {
                    ProgressView().controlSize(.mini).tint(isOn ? .black : .white)
                }
                Text(choice.label)
                    .font(.footnote.weight(isOn ? .semibold : .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .foregroundStyle(isOn ? Color.black : Color.white)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(isOn ? Color.white : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(choice.isEnabled || isOn ? 1 : 0.35)
        .disabled(!choice.isEnabled || isLocked)
        .accessibilityLabel(choice.label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
