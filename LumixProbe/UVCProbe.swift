import AVFoundation
import QuartzCore

// Путь 1: камера как USB-веб-камера (режим камеры «PC (Webcam)», стандарт UVC).
// По документации Apple это работает на iPad. Здесь мы честно проверяем,
// что ответит iPhone: найдёт ли он внешнюю камеру и пойдут ли кадры.
final class UVCProbe: NSObject, ObservableObject {

    struct FormatOption: Identifiable, Hashable {
        let id: Int
        let label: String
    }

    @Published private(set) var status = String(localized: "Не запущено")
    @Published private(set) var deviceName = "—"
    @Published private(set) var activeFormat = "—"
    @Published private(set) var measuredFPS: Double = 0
    @Published private(set) var formats: [FormatOption] = []
    @Published private(set) var hasCamera = false

    let session = AVCaptureSession()

    private let log: ProbeLog
    private let sessionQueue = DispatchQueue(label: "probe.uvc.session")
    private let frameQueue = DispatchQueue(label: "probe.uvc.frames")
    private let videoOutput = AVCaptureVideoDataOutput()

    private var discovery: AVCaptureDevice.DiscoverySession?
    private var devicesObservation: NSKeyValueObservation?
    private var currentDevice: AVCaptureDevice?
    private var started = false

    // Счётчик кадров живёт только на frameQueue.
    private var frameCount = 0
    private var windowStart = CACurrentMediaTime()
    private var firstFrameLogged = false

    init(log: ProbeLog) {
        self.log = log
        super.init()
    }

    func start() {
        guard !started else { return }
        started = true
        status = String(localized: "Запрашиваю доступ к камере…")
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self else { return }
                if granted {
                    self.beginDiscovery()
                } else {
                    self.status = String(localized: "Нет доступа к камере. Разрешите в Настройках.")
                    self.log.add("UVC: доступ к камере не выдан")
                }
            }
        }
    }

    // MARK: - Поиск камеры

    private func beginDiscovery() {
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external],
            mediaType: .video,
            position: .unspecified
        )
        discovery = session
        log.add("UVC: поиск внешних камер запущен")
        status = String(localized: "Ищу внешнюю камеру…")

        // Список устройств меняется сам при подключении/отключении кабеля.
        devicesObservation = session.observe(\.devices, options: [.initial, .new]) { [weak self] discovery, _ in
            let devices = discovery.devices
            DispatchQueue.main.async { self?.handle(devices: devices) }
        }

        NotificationCenter.default.addObserver(
            self, selector: #selector(runtimeError(_:)),
            name: AVCaptureSession.runtimeErrorNotification, object: self.session
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(sessionInterrupted(_:)),
            name: AVCaptureSession.wasInterruptedNotification, object: self.session
        )
    }

    private func handle(devices: [AVCaptureDevice]) {
        log.add("UVC: внешних камер найдено: \(devices.count)")
        guard let device = devices.first else {
            if currentDevice != nil {
                log.add("UVC: камера отключена")
                disconnect()
            }
            status = String(localized: "Внешних камер не найдено")
            return
        }
        guard device.uniqueID != currentDevice?.uniqueID else { return }
        connect(device)
    }

    private func connect(_ device: AVCaptureDevice) {
        currentDevice = device
        hasCamera = true
        deviceName = device.localizedName
        status = String(localized: "Камера найдена, запускаю видео…")
        log.add("UVC: камера «\(device.localizedName)», модель: \(device.modelID), производитель: \(device.manufacturer)")

        let options = device.formats.enumerated().map { index, format in
            FormatOption(id: index, label: Self.describe(format))
        }
        formats = options
        log.add("UVC: форматов у камеры: \(options.count)")
        options.forEach { log.add("UVC:   [\($0.id)] \($0.label)") }

        sessionQueue.async { [weak self] in
            self?.configureSession(with: device)
        }
    }

    private func configureSession(with device: AVCaptureDevice) {
        session.beginConfiguration()
        session.inputs.forEach { session.removeInput($0) }

        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else {
                session.commitConfiguration()
                report(status: "Система не дала подключить камеру к сессии")
                return
            }
            session.addInput(input)
        } catch {
            session.commitConfiguration()
            report(status: "Ошибка подключения: \(error.localizedDescription)")
            return
        }

        if !session.outputs.contains(videoOutput), session.canAddOutput(videoOutput) {
            // Опоздавшие кадры выбрасываем: для монитора важна задержка, а не каждый кадр.
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.setSampleBufferDelegate(self, queue: frameQueue)
            session.addOutput(videoOutput)
        }

        session.commitConfiguration()
        if !session.isRunning { session.startRunning() }

        let format = Self.describe(device.activeFormat)
        DispatchQueue.main.async {
            self.activeFormat = format
            self.status = self.session.isRunning ? String(localized: "Видео идёт") : String(localized: "Сессия не запустилась")
        }
        log.add("UVC: активный формат: \(format), сессия запущена: \(session.isRunning)")
    }

    private func disconnect() {
        currentDevice = nil
        hasCamera = false
        deviceName = "—"
        activeFormat = "—"
        measuredFPS = 0
        formats = []
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.session.beginConfiguration()
            self.session.inputs.forEach { self.session.removeInput($0) }
            self.session.commitConfiguration()
            self.session.stopRunning()
        }
    }

    // MARK: - Выбор формата

    // Включает выбранный формат и максимальную частоту кадров в нём.
    func select(formatID: Int) {
        guard let device = currentDevice, device.formats.indices.contains(formatID) else { return }
        let format = device.formats[formatID]
        sessionQueue.async { [weak self] in
            guard let self else { return }
            do {
                try device.lockForConfiguration()
                device.activeFormat = format
                if let best = format.videoSupportedFrameRateRanges.max(by: { $0.maxFrameRate < $1.maxFrameRate }) {
                    device.activeVideoMinFrameDuration = best.minFrameDuration
                }
                device.unlockForConfiguration()
                let label = Self.describe(format)
                self.log.add("UVC: выбран формат \(label)")
                DispatchQueue.main.async { self.activeFormat = label }
            } catch {
                self.log.add("UVC: не удалось сменить формат: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Ошибки сессии

    @objc private func runtimeError(_ note: Notification) {
        let error = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
        report(status: "Ошибка видео: \(error?.localizedDescription ?? String(localized: "неизвестно"))")
    }

    @objc private func sessionInterrupted(_ note: Notification) {
        log.add("UVC: сессия прервана системой (\(note.userInfo ?? [:]))")
    }

    // На экран — на языке телефона, в журнал — по-русски.
    private func report(status text: String.LocalizationValue) {
        log.add("UVC: \(L10n.ru(text))")
        let shown = String(localized: text)
        DispatchQueue.main.async { self.status = shown }
    }

    // MARK: - Описание формата для человека

    private static func describe(_ format: AVCaptureDevice.Format) -> String {
        let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let codec = fourCC(CMFormatDescriptionGetMediaSubType(format.formatDescription))
        let rates = format.videoSupportedFrameRateRanges
            .map { range -> String in
                range.minFrameRate == range.maxFrameRate
                    ? String(format: "%.0f", range.maxFrameRate)
                    : String(format: "%.0f–%.0f", range.minFrameRate, range.maxFrameRate)
            }
            .joined(separator: ", ")
        return String(localized: "\(dims.width)×\(dims.height), \(rates) к/с, \(codec)")
    }

    private static func fourCC(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }
        let text = String(bytes: bytes, encoding: .ascii) ?? ""
        return text.trimmingCharacters(in: .whitespaces).isEmpty ? String(code) : text
    }
}

// MARK: - Приём кадров (только для замера реальной частоты)

extension UVCProbe: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if !firstFrameLogged, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) {
            firstFrameLogged = true
            log.add("UVC: первый кадр получен, \(CVPixelBufferGetWidth(pixels))×\(CVPixelBufferGetHeight(pixels))")
        }
        frameCount += 1
        let now = CACurrentMediaTime()
        let elapsed = now - windowStart
        guard elapsed >= 1.0 else { return }
        let fps = Double(frameCount) / elapsed
        frameCount = 0
        windowStart = now
        DispatchQueue.main.async { self.measuredFPS = fps }
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        // Выброшенные кадры просто не считаем: замер fps это покажет.
    }
}
