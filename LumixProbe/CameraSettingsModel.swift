import Foundation
import ImageCaptureCore

// Настройки камеры по PTP: читает ISO, выдержку, диафрагму, ББ, кельвины, экспокоррекцию,
// режим, фотостиль, батарею и состояние записи; меняет значения и включает запись видео.
// Все команды идут через общую очередь PTPCommandQueue вперемешку с кадрами живого изображения.
// Всё состояние меняется только в главном потоке (очередь и события отвечают туда же).
final class CameraSettingsModel: ObservableObject {
    // Текущие значения и состояние камеры. Обновляется опросом и событиями камеры.
    @Published private(set) var status = CameraStatus()
    // Допустимые значения настройки; загружаются по запросу loadOptions(for:).
    // Пустой массив после загрузки — камера не даёт менять эту настройку сейчас.
    @Published private(set) var options: [CameraSetting: [CameraValue]] = [:]
    // Какая настройка сейчас загружает варианты или применяется (для индикатора ожидания).
    @Published private(set) var pending: CameraSetting?
    // Понятная человеку причина последней неудачи; сама сбрасывается через несколько секунд.
    @Published private(set) var lastError: String?

    // Общая очередь команд; её выдаёт CameraServices.
    var commandQueue: PTPCommandQueue?

    private typealias Codec = PanasonicPropertyCodec

    // Как читается свойство: 0x9402 на базовом коде, 0x9402 на коде записи или текущее из 0x9108.
    private enum ReadPath: CaseIterable { case getBase, getSet, descriptor }
    private enum BatteryPath { case standard, vendor, none }

    private enum Timing {
        static let startDelay: TimeInterval = 1.0      // после включения живого изображения (0x9102)
        static let pollInterval: TimeInterval = 1.2
        static let batteryInterval: TimeInterval = 20
        static let errorVisible: TimeInterval = 4
        static let eventDebounce: TimeInterval = 0.15
        static let recordRecheck: TimeInterval = 0.7
        static let reprobeInterval: TimeInterval = 30
    }

    private let log: ProbeLog
    private weak var camera: ICCameraDevice?
    private var running = false
    private var generation = 0
    private var pollTimer: Timer?
    private var roundInProgress = false
    private var roundSuccesses = 0
    private var roundRejects = 0
    private var vendorSessionTried = false
    private var lastBatteryRead: Date?
    private var batteryPath: BatteryPath = .standard
    private var readPaths: [PanasonicPropKey: ReadPath] = [:]
    private var failures: [PanasonicPropKey: Int] = [:]
    private var unsupported: Set<PanasonicPropKey> = []
    private var listThreeParams = false
    private var lastKelvin: CameraValue?
    private var eventKeys: Set<PanasonicPropKey> = []
    private var eventRecordState = false
    private var eventFlushScheduled = false
    private var pendingToken = 0
    private var errorToken = 0
    private var logged: Set<String> = []
    private var errorsLogged = 0
    private var acksLogged = 0
    private var lastReprobe = Date()
    private var reprobesLogged = 0

    init(log: ProbeLog) {
        self.log = log
    }

    // MARK: - Публичный интерфейс

    // Начать читать настройки камеры (вызывается, когда камера готова).
    func start(camera: ICCameraDevice?) {
        guard let camera else { return }
        if running, self.camera === camera { return }
        if running { stop() }
        running = true
        self.camera = camera
        generation += 1
        let gen = generation
        resetCaches()
        // Сначала живое изображение открывает фирменную сессию 0x9102, потом начинаем мы.
        DispatchQueue.main.asyncAfter(deadline: .now() + Timing.startDelay) { [weak self] in
            guard let self, gen == self.generation else { return }
            self.log.add("Настройки: начинаю чтение настроек камеры")
            self.pollRound()
            self.startTimer()
        }
    }

    // Перестать опрашивать камеру (камера отключена).
    func stop() {
        guard running else { return }
        running = false
        generation += 1
        pollTimer?.invalidate()
        pollTimer = nil
        roundInProgress = false
        camera = nil
        eventKeys = []
        eventRecordState = false
        eventFlushScheduled = false
        if status != CameraStatus() { status = CameraStatus() }
        if !options.isEmpty { options = [:] }
        pending = nil
        lastError = nil
    }

    // Загрузить список допустимых значений для окна выбора.
    func loadOptions(for setting: CameraSetting) {
        guard running, camera != nil else {
            showError("Камера не подключена")
            return
        }
        let gen = generation
        let token = beginPending(setting)
        let key = PanasonicPropKey.setting(setting)
        readDescriptor(key) { [weak self] descriptor, transient in
            guard let self, gen == self.generation else { return }
            let values = Codec.values(for: setting, raws: descriptor?.allowed ?? [])
            if self.options[setting] != values { self.options[setting] = values }
            if let descriptor {
                self.apply(key, raw: descriptor.current)
            } else {
                self.showError(transient ? "Камера занята" : "Камера не отдала список значений")
            }
            self.endPending(token)
        }
    }

    // Поставить значение в камеру.
    func set(_ setting: CameraSetting, to value: CameraValue) {
        guard running, let queue = commandQueue, camera != nil else {
            showError("Камера не подключена")
            return
        }
        let gen = generation
        let token = beginPending(setting)
        let spec = Codec.spec(for: .setting(setting))
        queue.setProperty(camera: camera, code: spec.setCode, valueSize: spec.valueSize, value: value.raw,
                          attempt: { [weak self] number, response, error in
            self?.log.add(String(format: "Настройки: запись %@ = %@ (0x%X), попытка %d, ответ %@%@",
                                 setting.title, value.label, value.raw, number, Self.codeText(response),
                                 error.map { ", \($0.localizedDescription)" } ?? ""))
        }, completion: { [weak self] response, error in
            guard let self, gen == self.generation else { return }
            guard response == Codec.Response.ok else {
                self.showError(Self.failureText(response, error))
                self.endPending(token)
                return
            }
            self.rereadAfterSet(setting, gen: gen) { self.endPending(token) }
        })
    }

    // Начать или остановить запись видео.
    func toggleRecording() {
        guard running, let queue = commandQueue, camera != nil else {
            showError("Камера не подключена")
            return
        }
        let gen = generation
        let starting = status.record != .recording
        let param = starting ? Codec.Code.movieStart : Codec.Code.movieStop
        queue.send(camera: camera, code: Codec.Op.movieRec, params: [param]) { [weak self] _, response, error in
            guard let self, gen == self.generation else { return }
            self.log.add("Настройки: \(starting ? "старт" : "стоп") записи видео, ответ \(Self.codeText(response))")
            if response != Codec.Response.ok {
                let text: String.LocalizationValue = starting ? "Камера не начала запись" : "Камера не остановила запись"
                self.showError(response == Codec.Response.busy ? "Камера занята" : (error != nil ? "Камера не ответила" : text))
            }
            // Камера меняет состояние не мгновенно: читаем сразу и ещё раз чуть позже.
            self.readRecordState(gen: gen) {}
            DispatchQueue.main.asyncAfter(deadline: .now() + Timing.recordRecheck) {
                guard gen == self.generation else { return }
                self.readRecordState(gen: gen) {}
            }
        }
    }

    // Событие PTP от камеры (сырые байты), приходит из PTPProbe в главном потоке.
    func handleEvent(_ data: Data) {
        guard running else { return }
        guard let event = Codec.parseEvent(data), let param = event.params.first else {
            logOnce("event-unparsed", "Настройки: событие не разобрано: \(Codec.hex(data, limit: 48))")
            return
        }
        switch event.code {
        case Codec.Event.acknowledgeRequired:
            acknowledge(param)
        case Codec.Event.propChanged:
            let keys = Codec.keys(forChangedGroup: param)
            eventKeys.formUnion(keys)
            if keys.isEmpty, param >> 24 == 0x12 { eventRecordState = true }
            scheduleEventFlush()
        default:
            break
        }
    }

    // MARK: - Опрос

    private func startTimer() {
        pollTimer?.invalidate()
        let timer = Timer(timeInterval: Timing.pollInterval, repeats: true) { [weak self] _ in self?.pollRound() }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    // Один круг опроса за раз; команды идут цепочкой, чтобы кадры живого изображения проходили между ними.
    private func pollRound() {
        guard running, !roundInProgress, camera != nil else { return }
        reprobeIfDue()
        roundInProgress = true
        roundSuccesses = 0
        roundRejects = 0
        let gen = generation
        var steps: [(@escaping () -> Void) -> Void] = PanasonicPropKey.all
            .filter { !unsupported.contains($0) && !(skipsKelvin && $0 == .setting(.kelvin)) }
            .map { key in { done in self.read(key, gen: gen, done: done) } }
        steps.append { done in self.readRecordState(gen: gen, done: done) }
        if batteryDue { steps.append { done in self.readBattery(gen: gen, done: done) } }
        runChain(steps[...], gen: gen) { [weak self] in
            self?.roundInProgress = false
            self?.afterRound(gen: gen)
        }
    }

    // Отключённые свойства и батарею раз в 30 с пробуем снова: отказ мог быть временным.
    private func reprobeIfDue() {
        guard !unsupported.isEmpty || batteryPath == .none,
              Date().timeIntervalSince(lastReprobe) >= Timing.reprobeInterval else { return }
        lastReprobe = Date()
        if reprobesLogged < 3 {
            reprobesLogged += 1
            log.add("Настройки: снова пробую то, что не читалось (\(unsupported.map(\.name).joined(separator: ", "))\(batteryPath == .none ? ", батарея" : ""))")
        }
        // Одна неудача снова отключит свойство: проверка стоит пару команд раз в 30 с.
        unsupported.forEach { failures[$0] = 2 }
        unsupported = []
        if batteryPath == .none { batteryPath = .standard }
    }

    // Кельвины не опрашиваем, пока ББ известен и стоит не на ячейке K1…K4 (их всё равно не показываем).
    private var skipsKelvin: Bool {
        guard let wb = status.values[.whiteBalance] else { return false }
        return !Codec.isKelvinSlot(wb.raw)
    }

    private var batteryDue: Bool {
        guard batteryPath != .none else { return false }
        return lastBatteryRead.map { Date().timeIntervalSince($0) >= Timing.batteryInterval } ?? true
    }

    private func runChain(_ steps: ArraySlice<(@escaping () -> Void) -> Void>, gen: Int, finished: @escaping () -> Void) {
        guard gen == generation else { return }
        guard let step = steps.first else {
            finished()
            return
        }
        step { [weak self] in self?.runChain(steps.dropFirst(), gen: gen, finished: finished) }
    }

    // Если ни одно свойство не прочиталось, а камера отвечала кодами ошибок, — открываем
    // фирменную сессию Panasonic сами (один раз) и повторяем круг.
    private func afterRound(gen: Int) {
        guard gen == generation else { return }
        logSummaryOnce()
        guard !vendorSessionTried, roundSuccesses == 0, roundRejects > 0, let queue = commandQueue else { return }
        vendorSessionTried = true
        log.add("Настройки: камера отклоняет чтение, открываю сессию Panasonic 0x9102")
        queue.send(camera: camera, code: Codec.Op.vendorOpenSession, params: [Codec.Code.vendorSession]) { [weak self] _, response, _ in
            guard let self, gen == self.generation else { return }
            self.log.add("Настройки: 0x9102, ответ \(Self.codeText(response))")
            self.readPaths = [:]
            self.failures = [:]
            self.unsupported = []
            self.pollRound()
        }
    }

    // MARK: - Чтение одного свойства

    private func read(_ key: PanasonicPropKey, gen: Int, done: @escaping () -> Void) {
        let spec = Codec.spec(for: key)
        let all = ReadPath.allCases.filter { $0 != .getSet || spec.setCode != spec.base }
        let order = readPaths[key].map { known in [known] + all.filter { $0 != known } } ?? all
        attemptRead(key, paths: order[...], gen: gen, done: done)
    }

    private func attemptRead(_ key: PanasonicPropKey, paths: ArraySlice<ReadPath>, gen: Int, done: @escaping () -> Void) {
        guard let path = paths.first else {
            registerFailure(key)
            done()
            return
        }
        fetch(key, path: path) { [weak self] value, transient in
            guard let self, gen == self.generation else { return }
            if let value {
                // Запоминаем способ только после успеха; «занята» и тайм-аут способ не меняют.
                self.readPaths[key] = path
                self.failures[key] = 0
                self.roundSuccesses += 1
                self.apply(key, raw: value)
                done()
            } else if transient {
                done()
            } else {
                self.attemptRead(key, paths: paths.dropFirst(), gen: gen, done: done)
            }
        }
    }

    // Ответ: значение или nil; второй флаг — сбой временный (занята, тайм-аут), пробовать другие пути незачем.
    private func fetch(_ key: PanasonicPropKey, path: ReadPath, completion: @escaping (UInt32?, Bool) -> Void) {
        let spec = Codec.spec(for: key)
        switch path {
        case .descriptor:
            readDescriptor(key) { descriptor, transient in completion(descriptor?.current, transient) }
        case .getBase, .getSet:
            let code = path == .getBase ? spec.base : spec.setCode
            send(Codec.Op.getProperty, params: [code]) { [weak self] data, response, error in
                guard let self else { return }
                if self.isTransient(response, error) {
                    completion(nil, true)
                    return
                }
                self.logOnce("get-\(code)", String(format: "Настройки: 0x9402 %@ (0x%08X), ответ %@, %d байт: %@",
                                                    key.name, code, Self.codeText(response), data.count,
                                                    Codec.hex(data, limit: 64)))
                guard response == Codec.Response.ok else {
                    self.roundRejects += 1
                    completion(nil, false)
                    return
                }
                // Во время живого изображения камера иногда отвечает OK без данных: это не отказ.
                guard !data.isEmpty else {
                    completion(nil, true)
                    return
                }
                completion(Codec.recordValue(data, codes: [spec.setCode, spec.base]), false)
            }
        }
    }

    // 0x9108 по кодам списка по очереди; пустой список на первом коде — пробуем следующий.
    private func readDescriptor(_ key: PanasonicPropKey, completion: @escaping (PanasonicDescriptor?, Bool) -> Void) {
        let spec = Codec.spec(for: key)
        listDescriptor(key, codes: spec.listCodes[...], fallback: nil, completion: completion)
    }

    private func listDescriptor(_ key: PanasonicPropKey, codes: ArraySlice<UInt32>, fallback: PanasonicDescriptor?,
                                completion: @escaping (PanasonicDescriptor?, Bool) -> Void) {
        guard let code = codes.first, let queue = commandQueue else {
            completion(fallback, false)
            return
        }
        let spec = Codec.spec(for: key)
        queue.listProperty(camera: camera, code: code, threeParams: listThreeParams) { [weak self] data, response, error, three in
            guard let self else { return }
            if self.isTransient(response, error) {
                completion(fallback, fallback == nil)
                return
            }
            if three, response == Codec.Response.ok, !self.listThreeParams {
                self.listThreeParams = true
                self.log.add("Настройки: камера принимает 0x9108 только с тремя параметрами")
            }
            self.logOnce("list-\(code)", String(format: "Настройки: 0x9108 %@ (0x%08X), ответ %@, %d байт: %@",
                                                 key.name, code, Self.codeText(response), data.count,
                                                 Codec.hex(data, limit: 160)))
            if response != Codec.Response.ok { self.roundRejects += 1 }
            let descriptor = response == Codec.Response.ok ? Codec.parseDescriptor(data, valueSize: spec.valueSize) : nil
            if let descriptor { self.checkDataType(descriptor, key: key, valueSize: spec.valueSize) }
            if let descriptor, !descriptor.allowed.isEmpty {
                completion(descriptor, false)
            } else {
                self.listDescriptor(key, codes: codes.dropFirst(), fallback: fallback ?? descriptor, completion: completion)
            }
        }
    }

    // Сверка с S9: слово перед значением — тип данных PTP (4 = u16, 6 = u32). Только предупреждение.
    private func checkDataType(_ descriptor: PanasonicDescriptor, key: PanasonicPropKey, valueSize: Int) {
        let expected: UInt32 = valueSize == 4 ? 6 : 4
        guard let type = descriptor.dataType, type != expected else { return }
        logOnce("type-\(descriptor.code)", "Настройки: \(key.name): тип данных \(type), ждали \(expected); размер значения может быть другим")
    }

    private func registerFailure(_ key: PanasonicPropKey) {
        let count = (failures[key] ?? 0) + 1
        failures[key] = count
        logOnce("fail-\(key)", "Настройки: \(key.name) не читается ни одним способом")
        guard count >= 3, !unsupported.contains(key) else { return }
        unsupported.insert(key)
        log.add("Настройки: \(key.name) больше не опрашиваю (только по событиям камеры)")
    }

    // MARK: - Запись видео и батарея

    private func readRecordState(gen: Int, done: @escaping () -> Void) {
        let code = Codec.Code.recordState
        send(Codec.Op.pollStatus, params: [Codec.Code.recordGroup]) { [weak self] data, response, error in
            guard let self, gen == self.generation else { return }
            self.logOnce("rec", "Настройки: 0x9414 запись, ответ \(Self.codeText(response)), \(data.count) байт: \(Codec.hex(data, limit: 96))")
            if response == Codec.Response.ok, error == nil, let value = Codec.recordValue(data, codes: [code]) {
                self.update { $0.record = Codec.recordState(value) }
            }
            done()
        }
    }

    private func readBattery(gen: Int, done: @escaping () -> Void) {
        lastBatteryRead = Date()
        let standard = batteryPath == .standard
        let op = standard ? Codec.Op.getDevicePropValue : Codec.Op.pollStatus
        let param = standard ? Codec.Code.standardBattery : Codec.Code.batteryGroup
        send(op, params: [param]) { [weak self] data, response, error in
            guard let self, gen == self.generation else { return }
            self.logOnce("battery-\(standard)", "Настройки: батарея (\(standard ? "0x1015" : "0x9414")), ответ \(Self.codeText(response)), \(data.count) байт: \(Codec.hex(data, limit: 32))")
            let ok = response == Codec.Response.ok && error == nil
            let percent = ok ? (standard ? Codec.standardBattery(data) : Codec.vendorBattery(data)) : nil
            if let percent {
                self.update { $0.batteryPercent = percent }
            } else if !self.isTransient(response, error), !(ok && data.isEmpty) {
                self.batteryPath = standard ? .vendor : .none
                self.lastBatteryRead = nil
                if !standard { self.log.add("Настройки: заряд батареи камера не сообщает") }
            }
            done()
        }
    }

    // MARK: - События

    private func acknowledge(_ param: UInt32) {
        send(Codec.Op.acknowledgeEvent, params: [param]) { [weak self] _, response, _ in
            guard let self, self.acksLogged < 5 else { return }
            self.acksLogged += 1
            self.log.add(String(format: "Настройки: подтверждение события 0x%08X, ответ %@", param, Self.codeText(response)))
        }
    }

    // Несколько событий подряд собираем в одно перечитывание.
    private func scheduleEventFlush() {
        guard !eventFlushScheduled else { return }
        eventFlushScheduled = true
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + Timing.eventDebounce) { [weak self] in
            guard let self, gen == self.generation else { return }
            self.eventFlushScheduled = false
            let keys = PanasonicPropKey.all.filter { self.eventKeys.contains($0) }
            self.eventKeys = []
            var steps: [(@escaping () -> Void) -> Void] = keys.map { key in { done in self.read(key, gen: gen, done: done) } }
            if self.eventRecordState {
                self.eventRecordState = false
                steps.append { done in self.readRecordState(gen: gen, done: done) }
            }
            self.runChain(steps[...], gen: gen) {}
        }
    }

    private func rereadAfterSet(_ setting: CameraSetting, gen: Int, done: @escaping () -> Void) {
        var keys: [PanasonicPropKey] = [.setting(setting)]
        if setting == .whiteBalance { keys.append(.setting(.kelvin)) }
        let steps: [(@escaping () -> Void) -> Void] = keys.map { key in { next in self.read(key, gen: gen, done: next) } }
        runChain(steps[...], gen: gen, finished: done)
    }

    // MARK: - Состояние

    private func apply(_ key: PanasonicPropKey, raw: UInt32) {
        update { status in
            switch key {
            case .setting(let setting):
                let value = Codec.label(for: setting, raw: raw).map { CameraValue(raw: raw, label: $0) }
                if setting == .kelvin { self.lastKelvin = value }
                status.values[setting] = value
            case .mode:
                status.modeLabel = Codec.modeLabel(raw)
            case .photoStyle:
                status.photoStyleLabel = Codec.photoStyleLabel(raw)
            }
            if !status.isConnected {
                status.isConnected = true
                self.log.add("Настройки: камера отвечает на чтение настроек")
            }
        }
    }

    // Публикуем, только если что-то изменилось: интерфейс не перерисовывается зря.
    private func update(_ change: (inout CameraStatus) -> Void) {
        var next = status
        change(&next)
        // Кельвины показываем, только когда ББ стоит на ячейке K1…K4 (или ББ ещё не известен).
        if let wb = next.values[.whiteBalance] {
            next.values[.kelvin] = Codec.isKelvinSlot(wb.raw) ? lastKelvin : nil
        }
        if next != status { status = next }
    }

    private func beginPending(_ setting: CameraSetting) -> Int {
        pendingToken += 1
        pending = setting
        return pendingToken
    }

    private func endPending(_ token: Int) {
        if token == pendingToken { pending = nil }
    }

    // На экран — на языке телефона, в журнал — по-русски.
    private func showError(_ text: String.LocalizationValue) {
        errorToken += 1
        let token = errorToken
        lastError = String(localized: text)
        if errorsLogged < 10 {
            errorsLogged += 1
            log.add("Настройки: ошибка для человека: \(L10n.ru(text))")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Timing.errorVisible) { [weak self] in
            guard let self, self.errorToken == token else { return }
            self.lastError = nil
        }
    }

    private func resetCaches() {
        readPaths = [:]
        failures = [:]
        unsupported = []
        vendorSessionTried = false
        listThreeParams = false
        batteryPath = .standard
        lastBatteryRead = nil
        lastKelvin = nil
        lastReprobe = Date()
        roundInProgress = false
        logged.remove("summary")
    }

    private func logSummaryOnce() {
        guard status.isConnected else { return }
        let values = CameraSetting.allCases.compactMap { setting in status.values[setting].map { "\(setting.shortTitle) \($0.label)" } }
        let extras = ["режим \(status.modeLabel ?? "?")", "стиль \(status.photoStyleLabel ?? "?")",
                      "батарея \(status.batteryPercent.map { "\($0)%" } ?? "?")", "запись \(status.record)"]
        logOnce("summary", "Настройки: " + (values + extras).joined(separator: ", "))
    }

    private func logOnce(_ key: String, _ message: String) {
        guard logged.insert(key).inserted else { return }
        log.add(message)
    }

    // Команда через общую очередь; без очереди отвечаем пустым ответом, чтобы цепочка не застряла.
    private func send(_ code: UInt16, params: [UInt32], completion: @escaping PTPCommandQueue.Completion) {
        guard let commandQueue else {
            DispatchQueue.main.async { completion(Data(), nil, nil) }
            return
        }
        commandQueue.send(camera: camera, code: code, params: params, completion: completion)
    }

    private func isTransient(_ response: UInt16?, _ error: Error?) -> Bool {
        error != nil || response == nil || response == Codec.Response.busy
    }

    private static func failureText(_ response: UInt16?, _ error: Error?) -> String.LocalizationValue {
        if response == Codec.Response.busy { return "Камера занята" }
        if response == nil || error != nil { return "Камера не ответила" }
        return "Камера не приняла значение"
    }

    private static func codeText(_ code: UInt16?) -> String {
        code.map { String(format: "0x%04X", $0) } ?? "нет"
    }
}
