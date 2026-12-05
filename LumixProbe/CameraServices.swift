import Combine
import Foundation

// Все службы камеры в одном месте. Создаётся один раз при запуске приложения
// и передаётся в монитор и в экран диагностики, чтобы они работали с одной и той же камерой.
final class CameraServices: ObservableObject {
    let log = ProbeLog()
    let ptp: PTPProbe          // поиск камеры по USB и связь по PTP
    let live: PTPLiveView      // живое изображение Panasonic (кадры JPEG)
    let uvc: UVCProbe          // путь «веб-камера»: на iPhone не работает, оставлен для диагностики и iPad
    let analyzer = FrameAnalyzer()   // гистограмма и волновой монитор по уменьшенным кадрам
    let settings: CameraSettingsModel   // ISO, выдержка, диафрагма, баланс белого, запись
    let recording: RecordingSettingsModel   // тип файла и частота кадров записи видео
    let commandQueue: PTPCommandQueue   // одна очередь PTP-команд на всех: кадры и настройки по очереди
    let scanner: PanasonicPropertyScanner   // поиск неизвестных настроек: снимок и сравнение (только чтение)
    let watcher: PanasonicSettingsWatcher   // наблюдение: какие коды меняются после смены настройки в меню камеры
    let ble: LumixBLEClient   // без провода, шаг 1: регистрация по Bluetooth и данные сети камеры
    let http: LumixHTTPClient   // без провода, шаг 2: вход в камеру по HTTPS
    let wifiStream: LumixLiveStream   // без провода, шаг 3: живая картинка по Wi-Fi (DTLS)
    let wireless: WirelessConnector   // без провода одной кнопкой из монитора: шаги 1–3 по очереди

    private var cancellables = Set<AnyCancellable>()

    init() {
        ptp = PTPProbe(log: log)
        live = PTPLiveView(log: log)
        uvc = UVCProbe(log: log)
        settings = CameraSettingsModel(log: log)
        recording = RecordingSettingsModel(log: log)
        commandQueue = PTPCommandQueue(log: log)
        scanner = PanasonicPropertyScanner(queue: commandQueue, log: log, ptp: ptp)
        watcher = PanasonicSettingsWatcher(queue: commandQueue, log: log, ptp: ptp, scanner: scanner)
        ble = LumixBLEClient(log: log)
        http = LumixHTTPClient(log: log)
        wifiStream = LumixLiveStream(http: http, log: log)
        wireless = WirelessConnector(ble: ble, http: http, stream: wifiStream, ptp: ptp, log: log)
        live.commandQueue = commandQueue
        settings.commandQueue = commandQueue
        recording.commandQueue = commandQueue
        live.analysisHandler = { [weak analyzer] image in analyzer?.consume(image) }
        wifiStream.analysisHandler = { [weak analyzer] image in analyzer?.consume(image) }
        wifiStream.canStart = { [weak ptp] in !(ptp?.isReady ?? false) }
        wireSettings()
    }

    // Запуск поиска камеры. UVC запускается только из диагностики.
    func start() {
        ptp.start()
    }

    // Настройки читаются, пока камера готова; события камеры идут в модель настроек.
    private func wireSettings() {
        ptp.eventHandler = { [weak settings, weak recording, weak scanner, weak watcher] data in
            settings?.handleEvent(data)
            recording?.handleEvent(data)   // 0xC103(0x06000010): группа видео поменялась, перечитать
            scanner?.noteEvent(data)   // журнал событий 0xC102: какая группа настроек поменялась
            watcher?.handleEvent(data) // наблюдение: перечитать группы после смены настройки в меню
        }
        ptp.$isReady
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] ready in
                guard let self else { return }
                if ready {
                    // Кабель главнее: два источника не должны смешивать кадры в одном мониторе.
                    if self.wifiStream.phase != .idle {
                        self.log.add("Wi-Fi: камера подключена кабелем, картинку по Wi-Fi останавливаю")
                        self.wifiStream.stop()
                    }
                    self.settings.start(camera: self.ptp.connectedCamera)
                    self.recording.start(camera: self.ptp.connectedCamera)
                } else {
                    self.settings.stop()
                    self.recording.stop()
                    self.watcher.cameraLost()
                }
            }
            .store(in: &cancellables)
    }
}
