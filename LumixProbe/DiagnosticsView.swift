import SwiftUI

// Экран диагностики (бывший пробник): статусы путей UVC и PTP, живое изображение без обработки, журнал.
// Открывается из монитора. Обычный системный шрифт, цифры с monospacedDigit, никаких моноширинных шрифтов.
struct DiagnosticsView: View {
    @ObservedObject private var log: ProbeLog
    @ObservedObject private var uvc: UVCProbe
    @ObservedObject private var ptp: PTPProbe
    @ObservedObject private var live: PTPLiveView
    @ObservedObject private var scanner: PanasonicPropertyScanner
    @ObservedObject private var watcher: PanasonicSettingsWatcher
    private let ble: LumixBLEClient
    private let http: LumixHTTPClient
    private let wifiStream: LumixLiveStream
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var scanCopied = false
    @StateObject private var formatDump = RecordFormatDump()
    @StateObject private var sizeProbe: PTPLiveViewSizeProbe
    // Выбор сохраняется между запусками, чтобы ничего не терялось при перезапуске приложения.
    @AppStorage("diagnostics.formatChoices") private var formatChoices = ""
    private let commandQueue: PTPCommandQueue

    init(services: CameraServices) {
        log = services.log
        uvc = services.uvc
        ptp = services.ptp
        live = services.live
        scanner = services.scanner
        watcher = services.watcher
        ble = services.ble
        http = services.http
        wifiStream = services.wifiStream
        commandQueue = services.commandQueue
        _sizeProbe = StateObject(wrappedValue: PTPLiveViewSizeProbe(live: services.live, log: services.log))
    }

    var body: some View {
        NavigationStack {
            // Картинка закреплена сверху и не уезжает при прокрутке блоков ниже.
            VStack(spacing: 0) {
                preview
                    .frame(maxHeight: 360)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        BluetoothCard(client: ble)
                        WiFiLoginCard(ble: ble, http: http)
                        WiFiStreamCard(ble: ble, http: http, stream: wifiStream)
                        SettingsWatchCard(watcher: watcher, cameraReady: ptp.isReady, scannerBusy: scanner.isScanning)
                        liveCard
                        sizeProbeCard
                        ptpCard
                        formatCard
                        scanCard
                        uvcCard
                        logCard
                    }
                    .padding(16)
                }
            }
            .background(Color.black)
            .navigationTitle("Диагностика")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Закрыть") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(copied ? String(localized: "Скопировано") : String(localized: "Скопировать отчёт")) {
                        log.copyReport()
                        copied = true
                    }
                }
            }
        }
        .onAppear {
            uvc.start()
            live.publishesPreviewImage = true
            wifiStream.publishesPreviewImage = true
        }
        .onDisappear {
            sizeProbe.cancel()
            live.publishesPreviewImage = false
            wifiStream.publishesPreviewImage = false
        }
    }

    // MARK: - Картинка

    @ViewBuilder
    private var preview: some View {
        if let frame = live.frame {
            // Кадр живого изображения по PTP показываем как есть, без растяжения.
            Image(uiImage: frame)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity)
                .background(Color.black)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        } else if uvc.hasCamera {
            PreviewView(session: uvc.session)
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        } else {
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.white.opacity(0.06))
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay(
                    Text("Нет видео")
                        .foregroundStyle(.secondary)
                )
        }
    }

    // MARK: - Путь 1: веб-камера

    private var uvcCard: some View {
        Card(title: "Путь 1. Веб-камера (UVC)", hint: "Камера: USB-режим «PC (Webcam)»") {
            Row(label: "Статус", value: uvc.status)
            Row(label: "Камера", value: uvc.deviceName)
            Row(label: "Формат", value: uvc.activeFormat)
            Row(label: "Реальная частота", value: uvc.measuredFPS > 0 ? Self.fpsText(uvc.measuredFPS) : "—")
            if !uvc.formats.isEmpty {
                Menu("Сменить формат") {
                    ForEach(uvc.formats) { option in
                        Button(option.label) { uvc.select(formatID: option.id) }
                    }
                }
                .padding(.top, 4)
            }
        }
    }

    // MARK: - Путь 2: управление камерой

    private var ptpCard: some View {
        Card(title: "Путь 2. Управление камерой (PTP)", hint: "Камера: USB-режим «PC (Tether)»") {
            Row(label: "Статус", value: ptp.status)
            Row(label: "Камера", value: ptp.cameraName)
            Row(label: "Фирменных команд", value: ptp.vendorOperationCount > 0 ? "\(ptp.vendorOperationCount)" : "—")
            Button("Опросить камеру ещё раз") { ptp.retry() }
                .padding(.top, 4)
        }
    }

    // MARK: - Поиск настроек камеры (частота кадров, разрешение, кодек, область, стабилизация)

    private static let scanSteps = [
        String(localized: "Поставьте диск камеры на видео и не трогайте его до конца проверки."),
        String(localized: "Нажмите «Снять настройки» и дождитесь надписи «Готово»."),
        String(localized: "Отключите кабель от телефона."),
        String(localized: "Поменяйте на камере одну настройку: частоту кадров, разрешение, кодек, область изображения или анаморфную стабилизацию."),
        String(localized: "Подключите кабель и дождитесь «Камера отвечает на команды»."),
        String(localized: "Снова нажмите «Снять настройки»."),
        String(localized: "Нажмите «Сравнить с прошлым снимком», потом «Скопировать результат» и пришлите текст в чат."),
        String(localized: "Повторите для каждой настройки по отдельности.")
    ]

    private var scanCard: some View {
        Card(title: "Поиск настроек камеры", hint: "Только чтение: приложение ничего не меняет в камере") {
            ForEach(Array(Self.scanSteps.enumerated()), id: \.offset) { index, step in
                Text("\(index + 1). \(step)")
                    .font(.footnote)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
            Row(label: "Состояние", value: scanner.status)
            if scanner.isScanning {
                ProgressView(value: Double(scanner.checked), total: Double(max(scanner.total, 1)))
                Text("Проверено \(scanner.checked) из \(scanner.total)")
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            scanButtons
            ForEach(Array(scanner.diffLines.prefix(40).enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.footnote)
                    .monospacedDigit()
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if scanner.diffLines.count > 40 {
                Text("Ещё \(scanner.diffLines.count - 40) строк в скопированном результате")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // Таблица форматов записи: чтобы вместо номера формата показывать «4K 25p 10 бит».
    private var formatCard: some View {
        Card(title: "Формат записи", hint: "Только чтение: приложение ничего не меняет в камере") {
            Text("Отметьте, что сейчас стоит на камере, и нажмите кнопку. Текст скопируется, пришлите его в чат.")
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
            FormatChoiceChips(selection: $formatChoices)
            Button(formatDump.isRunning ? String(localized: "Читаю…") : (formatDump.copied ? String(localized: "Скопировано") : String(localized: "Скопировать таблицу форматов"))) {
                formatDump.run(queue: commandQueue, camera: ptp.connectedCamera, model: ptp.cameraName, note: formatChoices.isEmpty ? "не отмечено" : formatChoices, log: log)
            }
            .buttonStyle(.borderedProminent)
            .disabled(formatDump.isRunning || !ptp.isReady)
        }
    }

    private var scanButtons: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(scanner.isScanning ? String(localized: "Остановить") : String(localized: "Снять настройки")) {
                if scanner.isScanning { scanner.cancel() } else { scanner.scan() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!scanner.isScanning && (!ptp.isReady || watcher.isWatching))
            Button("Сравнить с прошлым снимком") { scanner.compare() }
                .disabled(scanner.isScanning || scanner.previous == nil || scanner.last == nil)
            Button(scanCopied ? String(localized: "Скопировано") : String(localized: "Скопировать результат")) {
                scanner.copyReport()
                scanCopied = true
            }
            .disabled(scanner.last == nil)
        }
        .padding(.top, 4)
        .onChange(of: scanner.isScanning) { _, _ in scanCopied = false }
    }

    // MARK: - Путь 2б: живое изображение Panasonic по PTP

    private var liveCard: some View {
        Card(title: "Путь 2б. Живое изображение по PTP", hint: "Сначала дождитесь «Камера отвечает на команды» в блоке выше") {
            Row(label: "Статус", value: live.status)
            Row(label: "Кадр", value: live.frameSize)
            Row(label: "Реальная частота", value: live.fps > 0 ? Self.fpsText(live.fps) : "—")
            Row(label: "Время запроса кадра", value: live.roundTripMs > 0 ? Self.msText(live.roundTripMs) : "—")
            Button(live.isRunning ? String(localized: "Остановить") : String(localized: "Запустить живое изображение")) {
                if live.isRunning {
                    live.stop()
                } else {
                    live.start(camera: ptp.connectedCamera)
                }
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 4)
            if !live.formats.isEmpty && !live.isRunning {
                // Формат применяется при следующем запуске живого изображения.
                Picker("Формат", selection: $live.selectedFormatID) {
                    ForEach(live.formats) { format in
                        Text(format.label).tag(Optional(format.id))
                    }
                }
                .pickerStyle(.menu)
            }
        }
    }

    // MARK: - Проба размеров по кабелю

    private var sizeProbeCard: some View {
        Card(title: "Проба размеров по кабелю", hint: "Просит у камеры картинку крупнее и чётче. Отказ камеры безвреден, в конце обычный размер возвращается") {
            Text("Подключите камеру кабелем, дождитесь картинки и нажмите кнопку. Проба идёт около 35 секунд, картинка будет перезапускаться. Не закрывайте это окно до надписи «Готово», потом скопируйте отчёт кнопкой вверху.")
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
            Row(label: "Состояние", value: sizeProbe.status)
            Button(sizeProbe.isRunning ? String(localized: "Остановить пробу") : String(localized: "Проверить размеры крупнее")) {
                if sizeProbe.isRunning { sizeProbe.cancel() } else { sizeProbe.run() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!sizeProbe.isRunning && !live.isRunning)
            ForEach(Array(sizeProbe.results.enumerated()), id: \.offset) { _, line in
                Text(verbatim: line)
                    .font(.footnote)
                    .monospacedDigit()
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Журнал

    private var logCard: some View {
        Card(title: "Журнал", hint: "Скопируйте отчёт кнопкой вверху и пришлите в чат") {
            ForEach(Array(log.lines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

// MARK: - Мелкие элементы

// Частота и время кадра: число форматируется отдельно, подпись берётся из словаря.
private extension DiagnosticsView {
    static func fpsText(_ fps: Double) -> String {
        let value = String(format: "%.1f", fps)
        return String(localized: "\(value) к/с")
    }

    static func msText(_ ms: Double) -> String {
        let value = String(format: "%.0f", ms)
        return String(localized: "\(value) мс")
    }
}

// Общие для карточек диагностики (используются и в BluetoothCard.swift).
struct Card<Content: View>: View {
    let title: LocalizedStringKey
    let hint: LocalizedStringKey
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            Text(hint).font(.caption).foregroundStyle(.secondary)
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct Row: View {
    let label: LocalizedStringKey
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }
}
