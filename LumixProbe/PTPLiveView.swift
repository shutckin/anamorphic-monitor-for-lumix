import Foundation
import ImageCaptureCore
import ImageIO
import QuartzCore
import UIKit

// Путь 2б: живое изображение через фирменные команды Panasonic.
// Последовательность сверена с открытыми проектами libgphoto2, tethr и lumix-photobooth:
//   0x9102 + 0x00010001 — фирменное открытие сессии Panasonic;
//   0x9414 + 0x0D800012 — список форматов живого изображения;
//   0x9415 + 0x0D800011 — выбрать формат (с данными);
//   0x9412 + 0x0D000010 — включить живое изображение, + 0x0D000011 — выключить;
//   0x9706 — забрать кадр: заголовок из записей 0x17xxxxxx, затем JPEG.
final class PTPLiveView: ObservableObject {

    private enum Op {
        static let vendorOpenSession: UInt16 = 0x9102
        static let liveview: UInt16 = 0x9412
        static let getLiveViewParams: UInt16 = 0x9414
        static let setLiveViewParams: UInt16 = 0x9415
        static let liveviewImage: UInt16 = 0x9706
    }

    private enum Param {
        static let vendorSession: UInt32 = 0x0001_0001
        static let start: UInt32 = 0x0D00_0010
        static let stop: UInt32 = 0x0D00_0011
        static let allFormats: UInt32 = 0x0D80_0012
    }

    private enum Timing {
        static let firstFrameDelay: TimeInterval = 0.2   // раньше камера отвечает «занята» или пустым кадром
        static let busyDelay: TimeInterval = 0.04
        static let emptyDelay: TimeInterval = 0.1
    }

    private enum Limits {
        static let errors = 25
        static let emptyBeforeRestart = 30               // ~3 с пустых кадров — перезапуск живого изображения
        static let emptyBeforeGiveUp = 100               // ~10 с — сдаёмся
    }

    private static let responseOK: UInt16 = 0x2001
    private static let deviceBusy: UInt16 = 0x2019

    // Кадр для экрана диагностики. Публикуется, только если publishesPreviewImage = true,
    // чтобы основной монитор не перерисовывал интерфейс SwiftUI 25 раз в секунду.
    @Published private(set) var frame: UIImage?
    var publishesPreviewImage = false
    // Размер исходного кадра камеры в пикселях (меняется редко).
    @Published private(set) var sourceSize: CGSize = .zero
    // Получатель кадров для Metal-рендера. Вызывается на фоновой очереди декодирования.
    var frameHandler: ((CGImage) -> Void)?
    // Второй получатель — анализатор кадров (гистограмма, волна). Тоже на фоновой очереди.
    var analysisHandler: ((CGImage) -> Void)?
    @Published private(set) var isRunning = false
    @Published private(set) var status = String(localized: "Не запущено")
    @Published private(set) var fps: Double = 0
    @Published private(set) var roundTripMs: Double = 0
    @Published private(set) var frameSize = "—"
    @Published private(set) var formats: [LiveViewFormat] = []
    @Published var selectedFormatID: String?

    private let log: ProbeLog
    private let decodeQueue = DispatchQueue(label: "probe.ptp.decode")
    private weak var camera: ICCameraDevice?

    // Состояние ниже меняется только в главном потоке.
    private var frameCount = 0
    private var windowStart = CACurrentMediaTime()
    private var firstFrameLogged = false
    private var emptyLogged = false
    private var errors = 0
    private var emptyFrames = 0
    private var restarted = false
    private var secondsMeasured = 0
    // Последний замер; на экран уходит раз в секунду вместе с частотой кадров.
    private var lastRoundTripMs: Double = 0

    init(log: ProbeLog) {
        self.log = log
    }

    // MARK: - Запуск

    func start(camera: ICCameraDevice?) {
        guard !isRunning else { return }
        guard let camera, camera.hasOpenSession else {
            setStatus("Камера не подключена или сессия не открыта")
            return
        }
        self.camera = camera
        resetCounters()
        isRunning = true
        setStatus("Открываю сессию Panasonic…")
        send(Op.vendorOpenSession, [Param.vendorSession]) { [weak self] _, code, error in
            self?.log.add("PTP live: открытие сессии Panasonic, ответ \(Self.codeText(code)) \(error?.localizedDescription ?? "")")
            self?.loadFormats()
        }
    }

    private func loadFormats() {
        send(Op.getLiveViewParams, [Param.allFormats]) { [weak self] data, code, _ in
            guard let self, self.isRunning else { return }
            let list = PanasonicLiveViewCodec.parseFormats(data)
            self.log.add("PTP live: форматов \(list.count), ответ \(Self.codeText(code)): \(list.map(\.label).joined(separator: "; "))")
            self.formats = list
            guard let chosen = self.chosenFormat(from: list) else {
                self.log.add("PTP live: формат не выбран, включаю как есть")
                self.enableLiveView()
                return
            }
            // Запасные форматы: если камера откажет в выбранном (так бывает при некоторых форматах записи),
            // пробуем следующий по размеру, а не сразу самый маленький.
            let fallbacks = list
                .filter { Int($0.width) * Int($0.height) < Int(chosen.width) * Int(chosen.height) }
                .sorted { Int($0.width) * Int($0.height) > Int($1.width) * Int($1.height) }
            self.apply(chosen, fallbacks: fallbacks)
        }
    }

    // Выбранный в меню формат, а если не выбран — самый крупный.
    private func chosenFormat(from list: [LiveViewFormat]) -> LiveViewFormat? {
        if let id = selectedFormatID, let match = list.first(where: { $0.id == id }) { return match }
        let largest = list.max { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }
        selectedFormatID = largest?.id
        return largest
    }

    private func apply(_ format: LiveViewFormat, fallbacks: [LiveViewFormat] = []) {
        let payload = PanasonicLiveViewCodec.pack(format)
        send(Op.setLiveViewParams, [PanasonicLiveViewCodec.currentFormatParam], outData: payload) { [weak self] _, code, error in
            guard let self, self.isRunning else { return }
            self.log.add("PTP live: выбор формата \(format.label), ответ \(Self.codeText(code)) \(error?.localizedDescription ?? "")")
            if code != Self.responseOK, error == nil, let next = fallbacks.first {
                self.log.add("PTP live: камера отказала в \(format.label), пробую \(next.label)")
                self.apply(next, fallbacks: Array(fallbacks.dropFirst()))
                return
            }
            self.send(Op.getLiveViewParams, [PanasonicLiveViewCodec.currentFormatParam]) { data, code, _ in
                let current = PanasonicLiveViewCodec.parseCurrent(data)?.label ?? "не разобран"
                self.log.add("PTP live: текущий формат теперь \(current), ответ \(Self.codeText(code))")
                self.enableLiveView()
            }
        }
    }

    private func enableLiveView() {
        send(Op.liveview, [Param.start]) { [weak self] _, code, error in
            guard let self, self.isRunning else { return }
            if let error {
                self.finish("Камера не включила живое изображение: \(error.localizedDescription)")
                return
            }
            self.log.add("PTP live: включение, ответ \(Self.codeText(code))")
            self.setStatus("Живое изображение включено, жду кадры…")
            DispatchQueue.main.asyncAfter(deadline: .now() + Timing.firstFrameDelay) { self.requestFrame() }
        }
    }

    // MARK: - Остановка

    func stop() {
        guard isRunning else { return }
        isRunning = false
        fps = 0
        sendStop()
        setStatus("Остановлено")
    }

    private func sendStop(then next: (() -> Void)? = nil) {
        send(Op.liveview, [Param.stop]) { [weak self] _, code, error in
            self?.log.add("PTP live: выключение, ответ \(Self.codeText(code)) \(error?.localizedDescription ?? "")")
            next?()
        }
    }

    private func finish(_ reason: String.LocalizationValue) {
        stop()
        setStatus(reason)
    }

    // MARK: - Цикл кадров: следующий запрос уходит сразу, декодирование идёт параллельно

    private func requestFrame() {
        guard isRunning else { return }
        let sentAt = CACurrentMediaTime()
        send(Op.liveviewImage, []) { [weak self] data, code, error in
            guard let self, self.isRunning else { return }
            self.lastRoundTripMs = (CACurrentMediaTime() - sentAt) * 1000
            if let error {
                self.registerError("ошибка запроса: \(error.localizedDescription)", data: data)
            } else if code == Self.deviceBusy {
                self.retry(after: Timing.busyDelay)
            } else if code != Self.responseOK {
                self.registerError("ответ \(Self.codeText(code))", data: data)
            } else {
                self.handle(PanasonicLiveViewCodec.parseFrame(data), raw: data)
            }
        }
    }

    private func handle(_ frame: LiveViewFrame, raw: Data) {
        switch frame {
        case .jpeg(let jpeg):
            errors = 0
            emptyFrames = 0
            if !firstFrameLogged {
                log.add("PTP live: кадр \(raw.count) байт, JPEG \(jpeg.count) байт, заголовок: \(PanasonicLiveViewCodec.describeRecords(raw))")
            }
            requestFrame()
            decode(jpeg)
        case .empty(let offset):
            registerEmpty("пустой кадр, картинка начиналась бы с байта \(offset)", raw: raw)
        case .unreadable:
            registerEmpty("кадр без JPEG и без понятного заголовка", raw: raw)
        }
    }

    private func registerEmpty(_ reason: String, raw: Data) {
        emptyFrames += 1
        if !emptyLogged {
            emptyLogged = true
            log.add("PTP live: \(reason), \(raw.count) байт. Записи: \(PanasonicLiveViewCodec.describeRecords(raw))")
            log.add("PTP live: весь ответ: \(PTPCodec.hexPrefix(raw, limit: 512))")
        }
        if emptyFrames == Limits.emptyBeforeRestart, !restarted {
            restarted = true
            setStatus("Кадры пустые 3 с, перезапускаю живое изображение…")
            sendStop { [weak self] in self?.enableLiveView() }
            return
        }
        guard emptyFrames < Limits.emptyBeforeGiveUp else {
            finish("Камера отдаёт только пустые кадры (\(emptyFrames) подряд)")
            return
        }
        retry(after: Timing.emptyDelay)
    }

    private func registerError(_ reason: String.LocalizationValue, data: Data) {
        errors += 1
        if errors <= 3 {
            log.add("PTP live: сбой кадра (\(L10n.ru(reason))), \(data.count) байт: \(PTPCodec.hexPrefix(data, limit: 64))")
        }
        guard errors < Limits.errors else {
            finish("Кадры не идут: \(String(localized: reason))")
            return
        }
        retry(after: Timing.busyDelay)
    }

    private func retry(after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.requestFrame() }
    }

    // MARK: - Показ кадра

    private func decode(_ jpeg: Data) {
        decodeQueue.async { [weak self] in
            guard let self, let image = Self.makeImage(from: jpeg) else { return }
            self.frameHandler?(image)
            self.analysisHandler?(image)
            DispatchQueue.main.async { self.didShow(image) }
        }
    }

    // Декодирование JPEG сразу в готовую к показу картинку.
    private static func makeImage(from jpeg: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil) else { return nil }
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        return CGImageSourceCreateImageAtIndex(source, 0, options)
    }

    private func didShow(_ image: CGImage) {
        guard isRunning else { return }
        let size = CGSize(width: image.width, height: image.height)
        if size != sourceSize { sourceSize = size }
        if publishesPreviewImage { frame = UIImage(cgImage: image) }
        // Присваиваем только при смене: каждое присваивание перерисовывает подписанные экраны.
        let sizeText = "\(image.width)×\(image.height)"
        if sizeText != frameSize { frameSize = sizeText }
        if !firstFrameLogged {
            firstFrameLogged = true
            log.add("PTP live: первый кадр на экране, \(frameSize)")
            setStatus("Картинка идёт")
        }
        frameCount += 1
        let now = CACurrentMediaTime()
        let elapsed = now - windowStart
        guard elapsed >= 1 else { return }
        fps = Double(frameCount) / elapsed
        roundTripMs = lastRoundTripMs
        frameCount = 0
        windowStart = now
        secondsMeasured += 1
        // Раз в 5 секунд — замер в журнал, чтобы цифры попадали в отчёт.
        if secondsMeasured % 5 == 0 {
            log.add(String(format: "PTP live: %.1f к/с, запрос кадра %.0f мс, кадр %@", fps, roundTripMs, frameSize))
        }
    }

    private func resetCounters() {
        frameCount = 0
        errors = 0
        emptyFrames = 0
        restarted = false
        secondsMeasured = 0
        firstFrameLogged = false
        emptyLogged = false
        windowStart = CACurrentMediaTime()
    }

    // MARK: - Отправка команды

    // Общая очередь команд (её выдаёт CameraServices): кадры чередуются с командами настроек.
    var commandQueue: PTPCommandQueue?

    private func send(_ code: UInt16, _ params: [UInt32], outData: Data? = nil,
                      completion: @escaping (Data, UInt16?, Error?) -> Void) {
        if let commandQueue {
            commandQueue.send(camera: camera, code: code, params: params, outData: outData, completion: completion)
            return
        }
        guard let camera else {
            completion(Data(), nil, nil)
            return
        }
        // Номер транзакции ImageCaptureCore подставляет сам.
        let command = PTPCodec.commandContainer(code: code, transactionID: 0, params: params)
        camera.requestSendPTPCommand(command, outData: outData) { data, response, error in
            let responseCode = PTPCodec.responseCode(response)
            DispatchQueue.main.async { completion(data, responseCode, error) }
        }
    }

    // На экран — на языке телефона, в журнал — по-русски.
    private func setStatus(_ text: String.LocalizationValue) {
        log.add("PTP live: \(L10n.ru(text))")
        status = String(localized: text)
    }

    private static func codeText(_ code: UInt16?) -> String {
        code.map { String(format: "0x%04X", $0) } ?? "нет"
    }
}
