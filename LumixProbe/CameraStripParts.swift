import SwiftUI

// Мелкие части краёв кадра: кнопка записи и короткое сообщение об ошибке.

// MARK: - Кнопка записи

// Круглая кнопка: в ожидании белое кольцо с красной точкой, во время записи красный круг
// с белым квадратом «стоп». Пока камера занята или не отвечает, кнопка неактивна.
struct CameraRecordButton: View {
    let record: CameraRecordState
    let isEnabled: Bool
    let action: () -> Void

    private var isRecording: Bool { record == .recording }

    private var isBusy: Bool {
        if case .busy = record { return true }
        return false
    }

    private static let recordRed = Color(red: 0.95, green: 0.23, blue: 0.2)

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .stroke(isRecording ? Self.recordRed : Color.white.opacity(0.9), lineWidth: 2)
                    .frame(width: 34, height: 34)
                if isRecording {
                    Circle()
                        .fill(Self.recordRed)
                        .frame(width: 34, height: 34)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color.white)
                        .frame(width: 12, height: 12)
                } else {
                    Circle()
                        .fill(Self.recordRed)
                        .frame(width: 24, height: 24)
                }
            }
            .frame(width: 50, height: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled && !isBusy ? 1 : 0.4)
        .disabled(!isEnabled || isBusy)
        .sensoryFeedback(.impact(weight: .medium), trigger: isRecording)
        .accessibilityLabel(isRecording ? String(localized: "Остановить запись") : String(localized: "Запись"))
    }
}

// MARK: - Ошибка

// Сообщение об ошибке камеры над нижним краем. Следит за моделью только этот маленький вид.
struct CameraErrorToastHost: View {
    @ObservedObject var settings: CameraSettingsModel

    var body: some View {
        VStack(spacing: 0) {
            if settings.lastError != nil {
                CameraErrorToast(message: settings.lastError)
                    .padding(.bottom, 8)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: settings.lastError)
    }
}

// Спокойное сообщение над нижним краем. Касания не перехватывает;
// пропадает само, когда модель сбрасывает текст ошибки.
struct CameraErrorToast: View {
    let message: String?

    var body: some View {
        if let message {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(Color(red: 1.0, green: 0.5, blue: 0.45))
                Text(message)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .font(.footnote.weight(.medium))
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(
                Capsule().fill(Color(red: 0.42, green: 0.1, blue: 0.1).opacity(0.85))
            )
            .background(.ultraThinMaterial, in: Capsule())
            .padding(.horizontal, 16)
            .allowsHitTesting(false)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Ошибка: \(message)")
        }
    }
}
