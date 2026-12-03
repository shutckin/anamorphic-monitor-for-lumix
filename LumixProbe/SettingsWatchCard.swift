import SwiftUI

// Карточка «Наблюдение за настройками» на экране диагностики. Пользователь меняет пункты в меню камеры
// строго по списку, приложение записывает, какие коды поменялись. Ничего вводить не нужно.
// Обычный системный шрифт, цифры с monospacedDigit, никаких моноширинных шрифтов.
struct SettingsWatchCard: View {
    @ObservedObject var watcher: PanasonicSettingsWatcher
    let cameraReady: Bool
    let scannerBusy: Bool
    @State private var copied = false

    private static let instruction = [
        String(localized: "Нажмите «Начать наблюдение» и дождитесь надписи «Можно менять настройки на камере»."),
        String(localized: "Меняйте в меню камеры по одному пункту из списка ниже, строго по порядку."),
        String(localized: "После каждого пункта подождите, пока число шагов вырастет на один, и только потом переходите к следующему."),
        String(localized: "В конце нажмите «Скопировать наблюдение» и пришлите текст в чат.")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Наблюдение за настройками").font(.headline)
            Text("Только чтение: приложение ничего не меняет в камере")
                .font(.caption)
                .foregroundStyle(.secondary)
            instructionView
            counter
            checklist
            buttons
            lastStep
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        .onChange(of: watcher.closedSteps) { _, _ in copied = false }
    }

    private var instructionView: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(Self.instruction.enumerated()), id: \.offset) { index, line in
                Text("\(index + 1). \(line)")
                    .font(.footnote)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // Крупный счётчик: по нему видно, что изменение записано и можно делать следующее.
    private var counter: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Записано шагов: \(watcher.closedSteps)")
                .font(.system(size: 30, weight: .bold))
                .monospacedDigit()
            if let open = watcher.steps.last, open.isOpen {
                Text("Шаг \(open.number) записывается, подождите")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                    .monospacedDigit()
            }
            Text(watcher.status)
                .font(.subheadline)
                .foregroundStyle(watcher.isReady ? Color.green : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if watcher.isWatching && !watcher.isReady {
                ProgressView(value: Double(watcher.progressDone), total: Double(max(watcher.progressTotal, 1)))
                Text("Прочитано групп \(watcher.progressDone) из \(watcher.progressTotal)")
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    // Список действий. Сделанные по счётчику шагов приглушены, следующее выделено.
    private var checklist: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(PanasonicWatchChecklist.items.enumerated()), id: \.offset) { index, item in
                checklistRow(index: index, item: item)
            }
        }
    }

    private func checklistRow(index: Int, item: String) -> some View {
        let done = index < watcher.closedSteps
        let isNext = watcher.isReady && index == watcher.closedSteps && watcher.steps.last?.isOpen != true
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(index + 1).")
                .monospacedDigit()
                .frame(width: 26, alignment: .trailing)
            Text(LocalizedStringKey(item))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if done {
                Image(systemName: "checkmark").foregroundStyle(.green)
            }
        }
        .font(.subheadline.weight(isNext ? .semibold : .regular))
        .foregroundStyle(done ? Color.secondary : Color.primary)
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(isNext ? Color.accentColor.opacity(0.25) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
    }

    private var buttons: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(watcher.isWatching ? String(localized: "Остановить") : String(localized: "Начать наблюдение")) {
                if watcher.isWatching { watcher.stop() } else { watcher.start() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!watcher.isWatching && (!cameraReady || scannerBusy))
            Button(copied ? String(localized: "Скопировано") : String(localized: "Скопировать наблюдение")) {
                watcher.copyObservation()
                copied = true
            }
            .disabled(!watcher.hasData)
            if scannerBusy && !watcher.isWatching {
                Text("Сначала дождитесь конца поиска настроек ниже")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.top, 4)
    }

    // Последний шаг коротко, чтобы было видно, что именно записалось.
    @ViewBuilder
    private var lastStep: some View {
        if let step = watcher.steps.last {
            Text(PanasonicWatchReport.stepLines(step).prefix(6).joined(separator: "\n"))
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
