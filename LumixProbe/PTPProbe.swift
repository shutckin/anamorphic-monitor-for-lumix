import Foundation
import ImageCaptureCore

// Путь 2: камера в режиме управления (PTP), как у LUMIX Tether и, скорее всего, у LUMIX Flow.
// Этот путь Apple на iPhone официально поддерживает (фреймворк ImageCaptureCore).
// Пробник выясняет: видит ли iPhone камеру, пускает ли слать ей команды,
// и какие фирменные команды Panasonic камера объявляет. Среди них должна быть
// команда «дай кадр живого изображения» — её будем искать на следующем шаге.
final class PTPProbe: NSObject, ObservableObject {

    @Published private(set) var status = String(localized: "Не запущено")
    @Published private(set) var cameraName = "—"
    @Published private(set) var vendorOperationCount = 0
    // Камера ответила на команды — можно включать живое изображение.
    @Published private(set) var isReady = false

    private let log: ProbeLog
    private let browser = ICDeviceBrowser()
    private var camera: ICCameraDevice?
    private var started = false
    private var transactionID: UInt32 = 0
    private var deviceInfoReceived = false
    // События камеры могут приходить двумя путями (блок и делегат). Берём тот, что сработал первым.
    private enum EventSource: String { case block = "блок", delegate = "делегат" }
    private var eventSource: EventSource?
    private var eventsLogged = 0

    // Получатель событий PTP (сырые байты события), вызывается в главном потоке.
    var eventHandler: ((Data) -> Void)?

    init(log: ProbeLog) {
        self.log = log
        super.init()
    }

    func start() {
        guard !started else { return }
        started = true
        status = String(localized: "Запрашиваю разрешения…")
        browser.delegate = self
        // Только USB-камеры, без сетевых устройств.
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(
            rawValue: ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue
        ) ?? .camera

        browser.requestContentsAuthorization { [weak self] contents in
            self?.log.add("PTP: доступ к содержимому камеры: \(contents.rawValue)")
            self?.browser.requestControlAuthorization { control in
                self?.log.add("PTP: доступ к управлению камерой: \(control.rawValue)")
                DispatchQueue.main.async { self?.beginBrowsing() }
            }
        }
    }

    private func beginBrowsing() {
        browser.start()
        status = String(localized: "Ищу камеру в режиме управления…")
        log.add("PTP: поиск камер запущен")
    }

    // На экран — на языке телефона, в журнал — по-русски.
    private func setStatus(_ text: String.LocalizationValue) {
        log.add("PTP: \(L10n.ru(text))")
        let shown = String(localized: text)
        DispatchQueue.main.async { self.status = shown }
    }

    // MARK: - Команда GetDeviceInfo (0x1001): камера рассказывает о себе

    private func requestDeviceInfo(from camera: ICCameraDevice) {
        guard camera.capabilities.contains(ICDeviceCapability.cameraDeviceCanAcceptPTPCommands.rawValue) else {
            setStatus("Камера не принимает PTP-команды от приложения")
            return
        }
        transactionID += 1
        let command = PTPCodec.commandContainer(code: 0x1001, transactionID: transactionID)
        log.add("PTP: отправляю GetDeviceInfo")
        camera.requestSendPTPCommand(command, outData: nil) { [weak self] data, response, error in
            guard let self else { return }
            // Оба буфера пишем в журнал целиком: по ним можно разобраться даже при сбое.
            self.log.add("PTP: буфер 1 (\(data.count) байт): \(PTPCodec.hexPrefix(data, limit: 2048))")
            self.log.add("PTP: буфер 2 (\(response.count) байт): \(PTPCodec.hexPrefix(response, limit: 2048))")
            if let error {
                self.setStatus("Ошибка команды GetDeviceInfo: \(error.localizedDescription)")
                return
            }
            self.log.add("PTP: код ответа: \(PTPCodec.responseCodeText(response))")
            // На случай, если система вернула буферы в обратном порядке.
            guard let info = PTPCodec.parseDeviceInfo(data) ?? PTPCodec.parseDeviceInfo(response) else {
                self.setStatus("Камера ответила, но описание не удалось разобрать")
                return
            }
            self.deviceInfoReceived = true
            self.logDeviceInfo(info)
            DispatchQueue.main.async { self.isReady = true }
        }
    }

    // Камера для живого изображения (PTPLiveView шлёт ей фирменные команды).
    var connectedCamera: ICCameraDevice? { camera }

    // Кнопка «Опросить камеру ещё раз»: на случай, если первый запрос не успел.
    func retry() {
        guard let camera else {
            setStatus("Камера не найдена: проверьте режим USB и кабель")
            return
        }
        if camera.hasOpenSession {
            requestDeviceInfo(from: camera)
        } else {
            setStatus("Открываю сессию заново…")
            camera.requestOpenSession()
        }
    }

    private func logDeviceInfo(_ info: PTPDeviceInfo) {
        log.add("PTP: производитель: \(info.manufacturer), модель: \(info.model), прошивка: \(info.deviceVersion)")
        log.add(String(format: "PTP: расширение производителя: 0x%08X, %@", info.vendorExtensionID, info.vendorExtensionDesc))
        let vendorOps = info.operations.filter { $0 >= 0x9000 }
        log.add("PTP: команд всего: \(info.operations.count), фирменных: \(vendorOps.count)")
        log.add("PTP: фирменные команды: \(PTPCodec.hexList(vendorOps))")
        log.add("PTP: стандартные команды: \(PTPCodec.hexList(info.operations.filter { $0 < 0x9000 }))")
        log.add("PTP: события: \(PTPCodec.hexList(info.events))")
        log.add("PTP: свойства: \(PTPCodec.hexList(info.properties))")
        DispatchQueue.main.async {
            self.vendorOperationCount = vendorOps.count
            self.status = String(localized: "Камера отвечает на команды. Фирменных команд: \(vendorOps.count)")
        }
    }
}

// MARK: - События PTP

extension PTPProbe {
    private func receiveEvent(_ event: Data, from source: EventSource) {
        let data = Data(event)
        DispatchQueue.main.async {
            if self.eventSource == nil { self.eventSource = source }
            guard self.eventSource == source else { return }
            // В журнал только первые события, чтобы не засорять отчёт.
            if self.eventsLogged < 10 {
                self.eventsLogged += 1
                self.log.add("PTP: событие (\(source.rawValue)): \(PTPCodec.hexPrefix(data, limit: 48))")
            }
            self.eventHandler?(data)
        }
    }
}

// MARK: - Поиск камер

extension PTPProbe: ICDeviceBrowserDelegate {
    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        let vendor = String(format: "0x%04X", device.usbVendorID)
        let product = String(format: "0x%04X", device.usbProductID)
        log.add("PTP: найдено устройство «\(device.name ?? "без имени")», тип: \(device.productKind ?? "?"), связь: \(device.transportType ?? "?"), USB vendor \(vendor), product \(product)")
        log.add("PTP: возможности: \(device.capabilities.joined(separator: ", "))")

        guard let camera = device as? ICCameraDevice else {
            log.add("PTP: это не камера, пропускаю")
            return
        }
        self.camera = camera
        camera.delegate = self
        camera.ptpEventHandler = { [weak self] event in
            self?.receiveEvent(event, from: .block)
        }
        DispatchQueue.main.async { self.cameraName = device.name ?? String(localized: "Камера") }
        setStatus("Камера найдена, открываю сессию…")
        camera.requestOpenSession()
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        log.add("PTP: устройство отключено: «\(device.name ?? "без имени")»")
        if device === camera {
            camera = nil
            deviceInfoReceived = false
            DispatchQueue.main.async {
                self.cameraName = "—"
                self.vendorOperationCount = 0
                self.isReady = false
                self.status = String(localized: "Камера отключена")
            }
        }
    }
}

// MARK: - События камеры

extension PTPProbe: ICCameraDeviceDelegate {
    func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        if let error {
            setStatus("Сессия не открылась: \(error.localizedDescription)")
            return
        }
        setStatus("Сессия открыта, спрашиваю камеру о командах…")
        if let camera = device as? ICCameraDevice { requestDeviceInfo(from: camera) }
    }

    func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {
        log.add("PTP: сессия закрыта \(error.map { "с ошибкой: \($0.localizedDescription)" } ?? "")")
    }

    func didRemove(_ device: ICDevice) {
        log.add("PTP: камера сообщила об отключении")
    }

    func device(_ device: ICDevice, didEncounterError error: Error?) {
        log.add("PTP: ошибка устройства: \(error?.localizedDescription ?? "неизвестно")")
    }

    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {
        log.add("PTP: возможности камеры изменились: \(camera.capabilities.joined(separator: ", "))")
    }
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {
        receiveEvent(eventData, from: .delegate)
    }
    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        log.add("PTP: камера готова, каталог файлов прочитан")
        // Вторая попытка, если первый запрос при открытии сессии не дал результата.
        if !deviceInfoReceived { requestDeviceInfo(from: device) }
    }
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {
        log.add("PTP: ограничение доступа снято")
    }
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {
        log.add("PTP: камера ограничила доступ")
    }
}
