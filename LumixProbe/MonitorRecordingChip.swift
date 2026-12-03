import SwiftUI

// Настройки записи в верхней строке: «MP4 Lite · 25p». Касание открывает панель «Запись».
// За моделью записи следит только этот маленький вид. Пока камера ничего не сообщила, его нет.
struct MonitorRecordingChip: View {
    @ObservedObject var recording: RecordingSettingsModel
    // false — короткий вариант без типа файла («25p»), для узкого экрана.
    let showsFileType: Bool
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        if let text = RecordingFormatCodec.summary(recording.snapshot, withFileType: showsFileType) {
            Button(action: action) {
                VStack(spacing: 0) {
                    Text("Запись")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                    Text(text)
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .fixedSize()
                }
                .padding(.horizontal, 6)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(CameraCellButtonStyle(isSelected: isSelected))
            .accessibilityLabel("Настройки записи: \(RecordingFormatCodec.summary(recording.snapshot) ?? text)")
            .accessibilityHint("Открывает выбор типа файла: MP4 Lite или MOV")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }
}

// Сообщение об ошибке записи настроек в том же стиле, что и у остальных значений камеры.
struct RecordingErrorToastHost: View {
    @ObservedObject var recording: RecordingSettingsModel

    var body: some View {
        VStack(spacing: 0) {
            if recording.lastError != nil {
                CameraErrorToast(message: recording.lastError)
                    .padding(.bottom, 8)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: recording.lastError)
    }
}
