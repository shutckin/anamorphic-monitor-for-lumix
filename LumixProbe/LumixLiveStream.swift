import CryptoKit
import Foundation
import ImageIO
import Network
import UIKit

// Беспроводное подключение, шаг (в): живая картинка по Wi-Fi.
// Порядок повторяет LUMIX Flow 1.7.0 (WLRecordActivity.startLiveViewRequest / requestStartStream, UDPClient):
//   1) POST remote/camcmd {"Command":"recmode"}  — камера в режим съёмки;
//   1а) размер картинки (liveviewsize) — LumixLiveViewSizer, этого Flow не делает;
//   2) POST remote/stop-stream                   — сброс прошлого потока;
//   3) POST remote/start-stream {"UDPPortNumber":N} — успех: код 200 и ResponseStatus "0x2001";
//   4) POST remote/get-lvport (до 6 попыток)     — UDP-порт камеры;
//   5) DTLS 1.2 с нашего порта N на порт камеры, дальше пакеты кадров (LumixStreamAssembler).
// Пока идёт картинка, раз в 2 секунды спрашиваем remote/get-state, как это делает LUMIX Lab.
final class LumixLiveStream: ObservableObject {

    enum Phase: Equatable { case idle, starting, streaming, failed }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var status = String(localized: "Не запущено")
    // Кадр для карточки диагностики. Публикуется, только если publishesPreviewImage = true,
    // чтобы монитор не перерисовывал интерфейс SwiftUI 25 раз в секунду (как у PTPLiveView).
    @Published private(set) var frame: UIImage?
    var publishesPreviewImage = false
    // Размер кадра в пикселях; .zero, пока картинки по Wi-Fi нет. По нему монитор понимает, чей кадр на экране.
    @Published private(set) var sourceSize: CGSize = .zero
    @Published private(set) var frameSize = "—"
    @Published private(set) var fps: Double = 0
    // Счётчики пакетов обновляются на экране не чаще раза в секунду.
    @Published private(set) var stats = LumixStreamAssembler.Stats()
    // Получатели кадров, как у PTPLiveView: Metal-рендер монитора и анализатор (гистограмма, волна).
    // Вызываются на фоновой очереди декодирования.
    var frameHandler: ((CGImage) -> Void)?
    var analysisHandler: ((CGImage) -> Void)?
    // Можно ли сейчас запускать картинку. CameraServices запрещает, пока камера подключена кабелем:
    // два источника не должны смешивать кадры в одном мониторе.
    var canStart: (() -> Bool)?

    // Порт телефона для картинки: у Android-версии Flow 2000.
    static let localPort: UInt16 = 2000
    private static let lvPortAttempts = 6
    private static let pulseSeconds: TimeInterval = 2
    private static let firstFrameSeconds: TimeInterval = 10
    private static let startSeconds: TimeInterval = 40
    private static let stallSeconds: TimeInterval = 5

    private let http: LumixHTTPClient
    private let log: ProbeLog
    private let queue = DispatchQueue(label: "lumix.wifi.stream")
    private let decodeQueue = DispatchQueue(label: "lumix.wifi.decode", qos: .userInitiated)
    private var connection: NWConnection?
    private var assembler = LumixStreamAssembler()   // только на queue
    private var fingerprint: [UInt8] = []
    private var pulse: Timer?
    private var generation = 0
    private var watchdogToken = 0
    // Копия номера запуска для очереди декодирования: кадр старого запуска в монитор не отдаём.
    private let deliveryLock = NSLock()
    private var deliveryGeneration = 0   // только под deliveryLock
    private var decoding = false
    private var fpsWindowStart = Date()
    private var fpsWindowFrames = 0
    private var lastFrameAt: Date?
    private var stallReported = false
    private var firstFrameShown = false
    private var latestStats = LumixStreamAssembler.Stats()
    private var loggedPackets = 0   // только на queue
    private var jpegOffsetLogged = false   // только на queue

    // Размер картинки: список вариантов камеры и выбранный.
    let sizer: LumixLiveViewSizer

    init(http: LumixHTTPClient, log: ProbeLog) {
        self.http = http
        self.log = log
        sizer = LumixLiveViewSizer(http: http, log: log)
    }

    // MARK: - Управление

    func start(fingerprint: [UInt8]) {
        guard phase != .starting && phase != .streaming else { return }
        guard canStart?() ?? true else {
            status = String(localized: "Камера подключена кабелем, картинка идёт по нему")
            return
        }
        begin(fingerprint: fingerprint)
    }

    // Другой размер картинки: запоминаем и перезапускаем поток, при запуске размер уходит камере.
    func changeSize(_ item: String) {
        sizer.remember(item)
        guard phase == .streaming, canStart?() ?? true else { return }
        log.add("Wi-Fi: перезапускаю картинку с новым размером")
        tearDown()
        begin(fingerprint: fingerprint)
    }

    // Запуск без проверок состояния: из start() и при перезапуске (без перехода в «остановлено»,
    // чтобы окно «Без провода» не решило, что картинку выключили).
    private func begin(fingerprint: [UInt8]) {
        self.fingerprint = fingerprint
        nextGeneration()
        phase = .starting
        status = String(localized: "Перевожу камеру в режим съёмки…")
        frame = nil
        sourceSize = .zero
        frameSize = "—"
        fps = 0
        stats = LumixStreamAssembler.Stats()
        latestStats = LumixStreamAssembler.Stats()
        lastFrameAt = nil
        stallReported = false
        firstFrameShown = false
        let started = generation
        command("remote/camcmd", body: ["Command": "recmode"]) { [weak self] _ in
            guard let self, started == self.generation else { return }
            self.status = String(localized: "Выбираю размер картинки…")
            self.sizer.prepare(isCurrent: { [weak self] in self?.generation == started }) { [weak self] in
                guard let self, started == self.generation else { return }
                // Выбор размера мог занять до двух ответов камеры: сторож запуска отсчитывает заново.
                self.armStartWatchdog(started)
                self.stopRemoteStream { [weak self] in
                    guard let self, started == self.generation else { return }
                    self.startRemoteStream(started)
                }
            }
        }
        armStartWatchdog(started)
    }

    // Сторож запуска: если какой-то ответ потерялся, кнопка не должна навсегда остаться в «запускаю».
    // Новый вызов отменяет прошлый отсчёт.
    private func armStartWatchdog(_ started: Int) {
        watchdogToken += 1
        let token = watchdogToken
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.startSeconds) { [weak self] in
            guard let self, token == self.watchdogToken, started == self.generation, self.phase == .starting else { return }
            self.fail(String(localized: "Камера не запустила поток, подробности в журнале"), detail: "запуск не закончился за 40 с")
        }
    }

    deinit {
        pulse?.invalidate()
        connection?.cancel()
    }

    func stop() {
        guard phase != .idle else { return }
        nextGeneration()
        tearDown()
        command("remote/stop-stream", body: nil) { _ in }
        phase = .idle
        status = String(localized: "Остановлено")
        log.add("Wi-Fi: картинка остановлена, \(describe(stats))")
    }

    // MARK: - Запуск по шагам

    private func stopRemoteStream(_ next: @escaping () -> Void) {
        command("remote/stop-stream", body: nil) { _ in next() }
    }

    private func startRemoteStream(_ started: Int) {
        guard started == generation else { return }
        status = String(localized: "Запускаю поток картинки…")
        command("remote/start-stream", body: ["UDPPortNumber": Int(Self.localPort)]) { [weak self] reply in
            guard let self, started == self.generation else { return }
            guard let reply, reply.code == 200, Self.field(reply.data, "ResponseStatus") as? String == "0x2001" else {
                self.fail(String(localized: "Камера не запустила поток, подробности в журнале"))
                return
            }
            self.requestPort(started, attemptsLeft: Self.lvPortAttempts)
        }
    }

    private func requestPort(_ started: Int, attemptsLeft: Int) {
        guard started == generation else { return }
        guard attemptsLeft > 0 else {
            fail(String(localized: "Камера не сообщила порт картинки"))
            return
        }
        command("remote/get-lvport", body: nil) { [weak self] reply in
            guard let self, started == self.generation else { return }
            if let port = Self.intField(reply?.data ?? [:], "LvPort"), (1..<65535).contains(port) {
                self.log.add("Wi-Fi: порт картинки камеры \(port)")
                self.connect(port: UInt16(port), started: started)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    self.requestPort(started, attemptsLeft: attemptsLeft - 1)
                }
            }
        }
    }

    // MARK: - DTLS

    private func connect(port: UInt16, started: Int) {
        status = String(localized: "Открываю защищённый канал картинки…")
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .DTLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .DTLSv12)
        let expected = fingerprint
        let log = self.log
        // Flow сертификат в DTLS не проверяет. Мы строже: проверка на камере 05.12.2026 показала, что канал картинки
        // подписан тем же сертификатом, что и HTTPS, поэтому пускаем только при совпадении с отпечатком из Bluetooth.
        sec_protocol_options_set_verify_block(options, { _, trustRef, complete in
            let trust = sec_trust_copy_ref(trustRef).takeRetainedValue()
            let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first
            let digest = leaf.map { Array(SHA256.hash(data: SecCertificateCopyData($0) as Data)) }
            let matches = digest == expected
            log.add("Wi-Fi: сертификат DTLS \(matches ? "совпал" : "НЕ совпал, соединение отклонено") с отпечатком из Bluetooth")
            complete(matches)
        }, queue)

        let parameters = NWParameters(dtls: tls, udp: NWProtocolUDP.Options())
        parameters.requiredInterfaceType = .wifi
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.any), port: NWEndpoint.Port(rawValue: Self.localPort)!)
        let host = NWEndpoint.Host(LumixHTTPClient.cameraURL.host ?? "192.168.54.1")
        let connection = NWConnection(host: host, port: NWEndpoint.Port(rawValue: port)!, using: parameters)
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            DispatchQueue.main.async { self?.handle(state, started: started) }
        }
        queue.async { [weak self] in
            self?.assembler = LumixStreamAssembler()
            self?.loggedPackets = 0
            self?.jpegOffsetLogged = false
        }
        connection.start(queue: queue)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.firstFrameSeconds) { [weak self] in
            guard let self, started == self.generation, self.phase == .starting else { return }
            self.fail(String(localized: "Канал картинки не открылся, подробности в журнале"), detail: "DTLS: за 10 с рукопожатие не закончилось")
        }
    }

    private func handle(_ state: NWConnection.State, started: Int) {
        guard started == generation else { return }
        switch state {
        case .ready where phase == .starting:
            log.add("Wi-Fi: DTLS установлен, жду кадры")
            phase = .streaming
            status = String(localized: "Канал открыт, жду кадры…")
            fpsWindowStart = Date()
            fpsWindowFrames = 0
            startPulse()
            if let connection { receive(on: connection, started: started) }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.firstFrameSeconds) { [weak self] in
                guard let self, started == self.generation, !self.firstFrameShown else { return }
                self.log.add("Wi-Fi: за 10 с ни одного кадра, \(self.describe(self.stats))")
                self.status = String(localized: "Канал открыт, но кадров нет. Подробности в журнале")
            }
        case .failed(let error):
            fail(String(localized: "Канал картинки оборвался, подробности в журнале"), detail: "DTLS: \(error)")
        case .waiting(let error):
            log.add("Wi-Fi: DTLS ждёт сеть: \(error)")
        default:
            break
        }
    }

    // Вызывается и на главном потоке (первый раз), и на queue: соединение передаём явно, без обращения к свойству.
    private func receive(on connection: NWConnection, started: Int) {
        connection.receiveMessage { [weak self] content, _, _, error in
            guard let self else { return }
            if let content { self.consume([UInt8](content), started: started) }
            if let error {
                DispatchQueue.main.async { [weak self] in
                    guard let self, started == self.generation else { return }
                    self.fail(String(localized: "Канал картинки оборвался, подробности в журнале"), detail: "DTLS приём: \(error)")
                }
                return
            }
            self.receive(on: connection, started: started)
        }
    }

    // Вызывается на queue.
    private func consume(_ packet: [UInt8], started: Int) {
        if loggedPackets < 3 {
            loggedPackets += 1
            let header = LumixStreamAssembler.header(packet)
            log.add("Wi-Fi: пакет \(packet.count) байт, шапка \(LumixBLECodec.hex(Array(packet.prefix(40)))), "
                    + "версия \(header.map { String($0.version) } ?? "?"), тип \(header.map { String($0.frameType) } ?? "?"), "
                    + "часть \(header.map { "\(LumixStreamAssembler.part(of: $0))" } ?? "?")")
        }
        let frameBytes = assembler.consume(packet)
        let stats = assembler.stats
        if frameBytes == nil, stats.packets % 20 == 1 {
            DispatchQueue.main.async { [weak self] in
                guard let self, started == self.generation else { return }
                self.latestStats = stats
            }
        }
        guard let jpegFrame = frameBytes else { return }
        guard let start = LumixStreamAssembler.jpegStart(in: jpegFrame) else {
            DispatchQueue.main.async { [weak self] in
                guard let self, started == self.generation else { return }
                self.latestStats = stats
            }
            return
        }
        if start != 0 && !jpegOffsetLogged {
            jpegOffsetLogged = true
            log.add("Wi-Fi: JPEG начинается не с начала данных, а со смещения \(start)")
        }
        let data = Data(jpegFrame[start...])
        DispatchQueue.main.async { [weak self] in
            guard let self, started == self.generation else { return }
            self.latestStats = stats
            self.show(data)
        }
    }

    // MARK: - Показ

    private func show(_ data: Data) {
        countFrame()
        lastFrameAt = Date()
        if stallReported {
            stallReported = false
            status = String(localized: "Картинка идёт")
        }
        // Пока прошлый кадр декодируется, новые пропускаем: на экране всегда самый свежий.
        guard !decoding else { return }
        decoding = true
        let started = generation
        // Получателей берём здесь, на главном потоке, чтобы фоновая очередь не читала изменяемые свойства.
        let frameHandler = self.frameHandler
        let analysisHandler = self.analysisHandler
        let wantsPreview = publishesPreviewImage
        decodeQueue.async { [weak self] in
            let image = Self.makeImage(from: data)
            if let image, self?.isCurrent(started) == true {
                frameHandler?(image)
                analysisHandler?(image)
            }
            let preview = wantsPreview ? image.map { UIImage(cgImage: $0) } : nil
            DispatchQueue.main.async {
                guard let self else { return }
                self.decoding = false
                guard started == self.generation, let image else { return }
                self.didShow(image, preview: preview, bytes: data.count)
            }
        }
    }

    private func nextGeneration() {
        generation += 1
        let value = generation
        deliveryLock.withLock { deliveryGeneration = value }
    }

    // Вызывается на очереди декодирования.
    private func isCurrent(_ started: Int) -> Bool {
        deliveryLock.withLock { deliveryGeneration == started }
    }

    // Тот же способ, что у PTPLiveView: JPEG сразу в готовую к показу картинку.
    private static func makeImage(from jpeg: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil) else { return nil }
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        return CGImageSourceCreateImageAtIndex(source, 0, options)
    }

    // Свойства присваиваются только при смене: каждое присваивание перерисовывает подписанные экраны.
    private func didShow(_ image: CGImage, preview: UIImage?, bytes: Int) {
        let size = CGSize(width: image.width, height: image.height)
        if size != sourceSize { sourceSize = size }
        if publishesPreviewImage, let preview { frame = preview }
        let sizeText = "\(image.width)×\(image.height)"
        if sizeText != frameSize { frameSize = sizeText }
        guard !firstFrameShown else { return }
        firstFrameShown = true
        log.add("Wi-Fi: первый кадр \(sizeText), \(bytes / 1024) КБ")
        status = String(localized: "Картинка идёт")
    }

    private func countFrame() {
        fpsWindowFrames += 1
        let elapsed = Date().timeIntervalSince(fpsWindowStart)
        if elapsed >= 1 {
            fps = Double(fpsWindowFrames) / elapsed
            fpsWindowFrames = 0
            fpsWindowStart = Date()
            if latestStats != stats { stats = latestStats }
        }
    }

    // MARK: - Пульс

    private func startPulse() {
        pulse?.invalidate()
        // Режим .common: таймер работает и пока пользователь прокручивает экран.
        let timer = Timer(timeInterval: Self.pulseSeconds, repeats: true) { [weak self] _ in
            self?.pulseTick()
        }
        RunLoop.main.add(timer, forMode: .common)
        pulse = timer
    }

    private func pulseTick() {
        command("remote/get-state", body: nil, logReply: false) { [weak self] reply in
            if let reply, reply.code != 200 { self?.log.add("Wi-Fi: пульс get-state: \(reply.summary)") }
        }
        // UDP не сообщает об обрыве: если кадры перестали приходить, говорим об этом сами.
        if let lastFrameAt, Date().timeIntervalSince(lastFrameAt) > Self.stallSeconds, !stallReported {
            stallReported = true
            fps = 0
            if latestStats != stats { stats = latestStats }
            status = String(localized: "Кадры перестали приходить")
            log.add("Wi-Fi: кадров нет больше 5 с, \(describe(stats))")
        }
    }

    // MARK: - Служебное

    private func command(_ path: String, body: [String: Any]?, logReply: Bool = true,
                         completion: @escaping (LumixHTTPClient.Reply?) -> Void) {
        if logReply { log.add("Wi-Fi: POST /\(path)") }
        http.command(path, body: body) { [weak self] result in
            switch result {
            case .success(let reply):
                if logReply { self?.log.add("Wi-Fi: /\(path): \(reply.summary)") }
                completion(reply)
            case .failure(let error):
                self?.log.add("Wi-Fi: /\(path): \(error.logText)")
                completion(nil)
            }
        }
    }

    private func fail(_ text: String, detail: String? = nil) {
        if let detail { log.add("Wi-Fi: \(detail)") }
        nextGeneration()
        tearDown()
        phase = .failed
        status = text
    }

    private func tearDown() {
        pulse?.invalidate()
        pulse = nil
        connection?.cancel()
        connection = nil
        fps = 0
        // Картинки по Wi-Fi больше нет: монитор вернётся к размеру кадра по кабелю.
        sourceSize = .zero
        if latestStats != stats { stats = latestStats }
    }

    private func describe(_ stats: LumixStreamAssembler.Stats) -> String {
        "пакетов \(stats.packets), кадров \(stats.frames), битых \(stats.broken), других типов \(stats.otherTypes), "
            + "смещение не совпало \(stats.offsetMismatches)"
    }

    // Камера пишет имена полей то с большой, то с маленькой буквы (ResponseStatus / responseStatus).
    private static func field(_ data: [String: Any], _ name: String) -> Any? {
        data.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    private static func intField(_ data: [String: Any], _ name: String) -> Int? {
        let value = field(data, name)
        return value as? Int ?? (value as? String).flatMap(Int.init)
    }
}
