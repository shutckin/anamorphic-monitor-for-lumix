import SwiftUI

// Панель «Запись» поверх картинки, у верхнего края: только тип файла (MP4 Lite или MOV).
// Касание отправляет в камеру одну запись; пока камера применяет, у варианта крутится индикатор,
// потом панель показывает то, что камера прочитала. Пока список камеры не прочитан или вариант
// камера не разрешает, он виден приглушённым. Во время записи видео ничего не меняется.
struct RecordingSettingsPanel: View {
    @ObservedObject var recording: RecordingSettingsModel
    @ObservedObject var settings: CameraSettingsModel
    let onClose: () -> Void

    private typealias Codec = RecordingFormatCodec

    private var snapshot: RecordingSnapshot { recording.snapshot }
    private var isRecordingVideo: Bool { settings.status.record == .recording }
    private var isLocked: Bool { recording.pending != nil || isRecordingVideo }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            RecordingPanelHeader(isBusy: recording.pending != nil || recording.isLoadingOptions,
                                 onRetry: showsRetry ? recording.loadOptions : nil, onClose: onClose)
            RecordingSegmentRow(title: RecordingField.fileType.title, choices: fileTypeChoices,
                                selected: snapshot.fileType, pendingRaw: pendingRaw,
                                isLocked: isLocked) { choose($0) }
            if let note {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(shape.fill(Color.black.opacity(0.55)))
        .clipShape(shape)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .sensoryFeedback(.selection, trigger: recording.pending)
        .onAppear(perform: recording.openPanel)
        .onDisappear(perform: recording.closePanel)
    }

    // Оба известных типа видны всегда; неопознанные номера камеры (2, 6) не показываем.
    private var fileTypeChoices: [RecordingChoice] {
        let allowed = recording.options?.fileTypes
        return Codec.knownFileTypes.compactMap { raw in
            Codec.fileTypeLabel(raw).map { RecordingChoice(raw: raw, label: $0, isEnabled: allowed?.contains(raw) ?? false) }
        }
    }

    // Пояснение под сегментами, только когда менять нельзя.
    private var note: String? {
        if isRecordingVideo { return String(localized: "Идёт запись. Тип файла меняется, когда запись остановлена") }
        if recording.options?.fileTypes?.isEmpty == true { return String(localized: "Камера сейчас не даёт менять тип файла") }
        return nil
    }

    private var pendingRaw: UInt32? {
        recording.pending?.field == .fileType ? recording.pending?.value : nil
    }

    // Пока список не прочитан, менять нельзя: иначе в камеру ушло бы значение, которого она не ждёт.
    private func choose(_ choice: RecordingChoice) {
        guard choice.isEnabled, !isLocked, snapshot.fileType != choice.raw else { return }
        recording.set(.fileType, to: choice.raw, label: choice.label)
    }

    // Список не прочитался (а не «пуст») или чтение не случилось вовсе: даём перечитать.
    private var showsRetry: Bool {
        guard !recording.isLoadingOptions, recording.pending == nil else { return false }
        return recording.options?.fileTypes == nil
    }
}
