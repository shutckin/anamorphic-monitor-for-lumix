import Foundation
import ImageCaptureCore

// Настройки записи видео: тип файла меняется, текущий формат читается для частоты кадров.
// Читает 0x9408(0x06000010) раз в 2 с и по событию камеры 0xC103(0x06000010); список допустимых
// типов файла (0x9108 на 0x06000014) только пока открыта панель «Запись» и после каждой смены.
// Всё состояние меняется в главном потоке; публикуется, только если что-то изменилось.
final class RecordingSettingsModel: ObservableObject {

    @Published private(set) var snapshot = RecordingSnapshot()
    @Published private(set) var options: RecordingOptions?
    @Published private(set) var isLoadingOptions = false
    @Published private(set) var pending: RecordingPending?
    @Published private(set) var lastError: String?

    var commandQueue: PTPCommandQueue?

    private typealias Codec = RecordingFormatCodec

    private enum Timing {
        static let startDelay: TimeInterval = 1.5
        static let pollInterval: TimeInterval = 2
        static let eventDebounce: TimeInterval = 0.3
        static let errorVisible: TimeInterval = 4
        // Через сколько секунд после записи проверяем, что камера поменяла значение.
        // Смена типа файла перестраивает камеру, поэтому ждём до ~4 с.
        static let confirmChecks: [TimeInterval] = [0.4, 1.0, 2.0, 4.0]
    }

    private let log: ProbeLog
    private let writer: RecordingWriter
    private weak var camera: ICCameraDevice?
    private var running = false
    private var generation = 0
    private var pollTimer: Timer?
    private var pollTicks = 0
    private var rejectStreak = 0
    private var readInFlight = false
    private var readWaiters: [(RecordingSnapshot?) -> Void] = []
    private var optionsActive = false
    private var optionsToken = 0
    private var eventWork: DispatchWorkItem?
    private var errorToken = 0
    private var loggedTables: Set<Data> = []
    private var logged: Set<String> = []
    private var eventsLogged = 0

    init(log: ProbeLog) {
        self.log = log
        writer = RecordingWriter(log: log)
    }

    // MARK: - Жизненный цикл

    func start(camera: ICCameraDevice?) {
        guard let camera else { return }
        if running, self.camera === camera { return }
        if running { stop() }
        running = true
        self.camera = camera
        generation += 1
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + Timing.startDelay) { [weak self] in
            guard let self, gen == self.generation else { return }
            self.read { [weak self] _ in
                // Панель «Запись» осталась открытой, пока камера переподключалась: списки читаем заново.
                guard let self, self.optionsActive else { return }
                self.loadOptions()
            }
            self.startTimer()
        }
    }

    func stop() {
        guard running else { return }
        running = false
        generation += 1
        pollTimer?.invalidate()
        pollTimer = nil
        eventWork?.cancel()
        camera = nil
        readInFlight = false
        readWaiters = []
        rejectStreak = 0
        writer.reset()
        if snapshot != RecordingSnapshot() { snapshot = RecordingSnapshot() }
        options = nil
        isLoadingOptions = false
        pending = nil
        lastError = nil
    }

    // Панель «Запись» открылась: читаем списки и держим их свежими после смен.
    func openPanel() {
        optionsActive = true
        loadOptions()
    }

    func closePanel() {
        optionsActive = false
    }

    // MARK: - События камеры

    func handleEvent(_ data: Data) {
        guard running, let event = PanasonicPropertyCodec.parseEvent(data), let param = event.params.first,
              Codec.isMovieGroupEvent(code: event.code, param: param) else { return }
        if eventsLogged < 5 {
            eventsLogged += 1
            log.add(String(format: "Запись: событие 0x%04X(0x%08X), перечитываю настройки записи", event.code, param))
        }
        eventWork?.cancel()
        let gen = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, gen == self.generation else { return }
            self.read { [weak self] _ in
                guard let self, self.optionsActive, self.pending == nil else { return }
                self.loadOptions()
            }
        }
        eventWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Timing.eventDebounce, execute: work)
    }

    // MARK: - Чтение 0x9408

    private func startTimer() {
        pollTimer?.invalidate()
        let timer = Timer(timeInterval: Timing.pollInterval, repeats: true) { [weak self] _ in self?.pollTick() }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    // Камера трижды подряд отказала — читаем реже (раз в 10 с), вдруг отказ временный.
    private func pollTick() {
        pollTicks += 1
        guard rejectStreak < 3 || pollTicks % 5 == 0 else { return }
        read { _ in }
    }

    // Одно чтение за раз; кто попросил во время чтения, получит его результат.
    func read(_ completion: @escaping (RecordingSnapshot?) -> Void) {
        guard running, let queue = commandQueue else {
            completion(nil)
            return
        }
        readWaiters.append(completion)
        guard !readInFlight else { return }
        readInFlight = true
        let gen = generation
        queue.send(camera: camera, code: Codec.Op.movieGet, params: [Codec.Code.movieGroup]) { [weak self] data, response, error in
            guard let self, gen == self.generation else { return }
            let parsed = self.handleRead(data, response: response, error: error)
            self.readInFlight = false
            let waiters = self.readWaiters
            self.readWaiters = []
            waiters.forEach { $0(parsed) }
        }
    }

    private func handleRead(_ data: Data, response: UInt16?, error: Error?) -> RecordingSnapshot? {
        let ok = response == PanasonicPropertyCodec.Response.ok && error == nil
        logOnce("read", String(format: "Запись: 0x9408(0x06000010), ответ %@, %d байт",
                               response.map { String(format: "0x%04X", $0) } ?? "нет", data.count))
        if !ok, response != nil, response != PanasonicPropertyCodec.Response.busy { rejectStreak += 1 }
        guard ok, let parsed = Codec.parseSnapshot(data) else { return nil }
        rejectStreak = 0
        logTableIfNew(parsed.tableRaw)
        if parsed != snapshot { snapshot = parsed }
        return parsed
    }

    // Таблицу форматов целиком в журнал, один раз на каждую новую таблицу (для расшифровки).
    private func logTableIfNew(_ table: Data?) {
        guard let table, loggedTables.count < 8, loggedTables.insert(table).inserted else { return }
        log.add(Codec.tableLog(table))
        let odd = Codec.rowsWithDifferentIDs(Codec.parseTable(table) ?? [])
        if !odd.isEmpty {
            log.add("Запись: в строках \(odd.map { String(format: "0x%04X", $0) }.joined(separator: ", ")) первые два номера различаются")
        }
    }

    // MARK: - Списки допустимых значений (0x9108)

    func loadOptions() {
        guard running, let queue = commandQueue else { return }
        optionsToken += 1
        let token = optionsToken
        let gen = generation
        if !isLoadingOptions { isLoadingOptions = true }
        var collected = RecordingOptions()
        loadList(RecordingField.allCases[...], queue: queue, gen: gen, into: { field, list in
            switch field {
            case .fileType: collected.fileTypes = list
            }
        }, finished: { [weak self] in
            guard let self, token == self.optionsToken else { return }
            self.isLoadingOptions = false
            if self.options != collected { self.options = collected }
        })
    }

    private func loadList(_ fields: ArraySlice<RecordingField>, queue: PTPCommandQueue, gen: Int,
                          into store: @escaping (RecordingField, [UInt32]?) -> Void, finished: @escaping () -> Void) {
        guard let field = fields.first else {
            finished()
            return
        }
        queue.listProperty(camera: camera, code: field.code, threeParams: false) { [weak self] data, response, error, _ in
            guard let self, gen == self.generation else { return }
            let ok = response == PanasonicPropertyCodec.Response.ok && error == nil
            let parsed = ok ? Codec.allowed(from: data, code: field.code) : nil
            self.log.add(String(format: "Запись: 0x9108 %@ (0x%08X), ответ %@, %d байт, текущее %@, допустимых %@",
                                field.title, field.code,
                                response.map { String(format: "0x%04X", $0) } ?? "нет", data.count,
                                parsed?.current.map { String(format: "0x%04X", $0) } ?? "?",
                                parsed.map { "\($0.allowed.count)" } ?? "не разобрано"))
            store(field, parsed.map { Codec.deduplicated($0.allowed) })
            self.loadList(fields.dropFirst(), queue: queue, gen: gen, into: store, finished: finished)
        }
    }

    // MARK: - Смена настройки

    // Одно касание — одна запись. Повтор во время записи и смена на текущее значение не уходят в камеру.
    func set(_ field: RecordingField, to value: UInt32, label: String) {
        guard running, let queue = commandQueue else {
            showError("Камера не подключена")
            return
        }
        guard pending == nil, snapshot.value(field) != value else { return }
        pending = RecordingPending(field: field, value: value)
        writeAttempt(field, value: value, label: label, tried: [], queue: queue, gen: generation)
    }

    private func writeAttempt(_ field: RecordingField, value: UInt32, label: String, tried: Set<UInt16>,
                              queue: PTPCommandQueue, gen: Int) {
        let ops = writer.ops(excluding: tried)
        writer.write(field, value: value, label: label, ops: ops, queue: queue, camera: camera) { [weak self] outcome, used in
            guard let self, gen == self.generation else { return }
            let tried = tried.union(used)
            switch outcome {
            case .busy:
                self.finishWrite(error: "Камера занята")
            case .rejected:
                self.finishWrite(error: "Камера не приняла настройку записи")
            case .accepted, .noAnswer:
                // Даже без ответа камера могла применить значение: проверяем чтением.
                self.confirm(field, value: value, checks: Timing.confirmChecks[...], gen: gen) { changed in
                    if changed {
                        if case .accepted(let op) = outcome { self.writer.remember(op) }
                        self.log.add(String(format: "Запись: камера подтвердила %@ = %@", field.title, label))
                        self.finishWrite(error: nil)
                        return
                    }
                    let now = self.snapshot.value(field).map { String(format: "0x%04X", $0) } ?? "?"
                    self.log.add(outcome == .noAnswer
                        ? "Запись: камера не ответила, значение не поменялось (сейчас \(now))"
                        : "Запись: ответ OK, но значение не поменялось (сейчас \(now))")
                    if outcome != .noAnswer, !self.writer.ops(excluding: tried).isEmpty {
                        self.writeAttempt(field, value: value, label: label, tried: tried, queue: queue, gen: gen)
                    } else {
                        self.finishWrite(error: outcome == .noAnswer ? "Камера не ответила"
                                                                      : "Камера не приняла настройку записи")
                    }
                }
            }
        }
    }

    private func confirm(_ field: RecordingField, value: UInt32, checks: ArraySlice<TimeInterval>, gen: Int,
                         done: @escaping (Bool) -> Void) {
        guard let delay = checks.first else {
            done(false)
            return
        }
        let previous = checks.startIndex > Timing.confirmChecks.startIndex ? Timing.confirmChecks[checks.startIndex - 1] : 0
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, delay - previous)) { [weak self] in
            guard let self, gen == self.generation else { return }
            self.read { [weak self] read in
                guard let self, gen == self.generation else { return }
                if read?.value(field) == value {
                    done(true)
                } else {
                    self.confirm(field, value: value, checks: checks.dropFirst(), gen: gen, done: done)
                }
            }
        }
    }

    private func finishWrite(error: String.LocalizationValue?) {
        pending = nil
        if let error { showError(error) }
        if optionsActive { loadOptions() }
    }

    // MARK: - Помощники

    // На экран — на языке телефона, в журнал — по-русски.
    private func showError(_ text: String.LocalizationValue) {
        errorToken += 1
        let token = errorToken
        lastError = String(localized: text)
        log.add("Запись: ошибка для человека: \(L10n.ru(text))")
        DispatchQueue.main.asyncAfter(deadline: .now() + Timing.errorVisible) { [weak self] in
            guard let self, self.errorToken == token else { return }
            self.lastError = nil
        }
    }

    private func logOnce(_ key: String, _ message: String) {
        guard logged.insert(key).inserted else { return }
        log.add(message)
    }
}
