import Foundation
import UIKit

// Поиск неизвестных настроек камеры (частота кадров, разрешение, кодек, область изображения,
// анаморфная стабилизация): снимает «слепок» всех свойств, которые камера отдаёт на чтение,
// и сравнивает его с прошлым. Только команды чтения, по одной за раз через общую очередь,
// вперемешку с кадрами живого изображения. Всё состояние меняется в главном потоке.
final class PanasonicPropertyScanner: ObservableObject {

    @Published private(set) var isScanning = false
    @Published private(set) var checked = 0
    @Published private(set) var total = 0
    @Published private(set) var status = String(localized: "Снимков пока нет")
    @Published private(set) var previous: PanasonicScanSnapshot?
    @Published private(set) var last: PanasonicScanSnapshot?
    @Published private(set) var diffLines: [String] = []
    @Published private(set) var sessionEvents: [UInt32: Int] = [:]

    private typealias Codec = PanasonicPropertyCodec
    private typealias Plan = PanasonicScanPlan

    private enum Limits {
        static let deadline: TimeInterval = 60
        static let maxTimeoutsInRow = 3
        static let emptyRetryDelay: TimeInterval = 0.1
        static let eventLogGap: TimeInterval = 2
    }

    private static let operationNotSupported: UInt16 = 0x2005

    // Состояние одного прохода.
    private struct Run {
        let token: Int
        var steps: [PanasonicScanStep]
        let started: Date
        var secondPassAdded = false
        var index = 1                // шаг 0 — проверка связи, её шлёт sendCalibration
        var threeParams = false
        var entries: [PanasonicScanEntry] = []
        var timeoutsInRow = 0
        var deadOps: Set<UInt16> = []
        var deadPrefixes: Set<String> = []
    }

    private let queue: PTPCommandQueue
    private let log: ProbeLog
    private let ptp: PTPProbe
    private let store: PanasonicScanStore
    private var run: Run?
    private var nextToken = 0
    private var lastEventLog: [UInt32: Date] = [:]

    init(queue: PTPCommandQueue, log: ProbeLog, ptp: PTPProbe, store: PanasonicScanStore = PanasonicScanStore()) {
        self.queue = queue
        self.log = log
        self.ptp = ptp
        self.store = store
        let saved = store.load()
        previous = saved.previous
        last = saved.last
        if last != nil { status = String(localized: "Есть сохранённый снимок") }
    }

    // MARK: - Публичный интерфейс

    func scan() {
        guard !isScanning else { return }
        guard ptp.isReady, ptp.connectedCamera != nil else {
            status = String(localized: "Камера не подключена или ещё не готова")
            return
        }
        nextToken += 1
        let steps = [Plan.calibration] + Plan.steps()
        run = Run(token: nextToken, steps: steps, started: Date())
        isScanning = true
        checked = 0
        total = steps.count
        diffLines = []
        status = String(localized: "Снимаю настройки…")
        log.add("Поиск настроек: начинаю, кодов \(steps.count)")
        sendCalibration(token: nextToken)
    }

    func cancel() {
        guard isScanning else { return }
        finish(.cancelled)
    }

    func compare() {
        guard let previous, let last else {
            diffLines = [String(localized: "Нужно два снимка: снимите настройки, поменяйте одну настройку на камере и снимите ещё раз.")]
            return
        }
        let changes = PanasonicScanDiff.compare(previous, last)
        diffLines = changes.isEmpty ? [String(localized: "Ничего не изменилось.")] : changes.map(PanasonicScanDiff.line)
        log.add("Поиск настроек: сравнение, изменений \(changes.count)")
    }

    var report: String {
        PanasonicScanReport.make(previous: previous, last: last, sessionEvents: sessionEvents)
    }

    func copyReport() {
        UIPasteboard.general.string = report
    }

    // Событие PTP из PTPProbe (главный поток). Пишем в журнал группы 0xC102, повторы не чаще раза в 2 с.
    func noteEvent(_ data: Data) {
        guard let event = Codec.parseEvent(data), event.code == Codec.Event.propChanged,
              let group = event.params.first else { return }
        let count = (sessionEvents[group] ?? 0) + 1
        sessionEvents[group] = count
        let now = Date()
        if let previousLog = lastEventLog[group], now.timeIntervalSince(previousLog) < Limits.eventLogGap { return }
        lastEventLog[group] = now
        log.add(String(format: "Событие 0xC102: изменилась группа 0x%08X (всего %d)", group, count))
    }

    // MARK: - Проход

    private enum Outcome { case done, cancelled, cameraLost, noAccess }

    // Первый запрос выбирает, сколько параметров понимает 0x9108: один (как tethr) или три (как libgphoto2).
    // Через готовый listProperty очереди: он сам повторяет пустые ответы и пробует оба варианта.
    private func sendCalibration(token: Int) {
        let step = Plan.calibration
        queue.listProperty(camera: ptp.connectedCamera, code: step.code, threeParams: false) { [weak self] data, response, error, three in
            guard let self, self.isCurrent(token) else { return }
            guard response == Codec.Response.ok, !data.isEmpty else { return self.finish(.noAccess) }
            if three { self.log.add("Поиск настроек: камера понимает 0x9108 только с тремя параметрами") }
            self.run?.threeParams = three
            self.record(step, data: data, response: response, error: error)
            self.next(token)
        }
    }

    private func next(_ token: Int) {
        guard isCurrent(token), var current = run else { return }
        guard ptp.isReady, ptp.connectedCamera != nil else { return finish(.cameraLost) }
        if Date().timeIntervalSince(current.started) > Limits.deadline { return finish(.done) }
        if current.index >= current.steps.count {
            guard addSecondPass() else { return finish(.done) }
            return next(token)
        }
        let step = current.steps[current.index]
        current.index += 1
        run = current
        if current.deadOps.contains(step.op) || current.deadPrefixes.contains(prefixKey(step)) {
            recordSkipped(step)
            return next(token)
        }
        let params = step.op == Plan.ReadOp.list && current.threeParams ? [step.code, 0, 0] : [step.code]
        send(step, params: params, emptyRetry: step.op == Plan.ReadOp.list, token: token)
    }

    private func send(_ step: PanasonicScanStep, params: [UInt32], emptyRetry: Bool, token: Int) {
        read(step, params: params) { [weak self] data, response, error in
            guard let self, self.isCurrent(token) else { return }
            // Камеры нет: очередь ответила пустым без ошибки и без кода.
            if response == nil, error == nil { return self.finish(.cameraLost) }
            // Во время живого изображения камера иногда отвечает OK без данных: один повтор.
            if emptyRetry, response == Codec.Response.ok, data.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + Limits.emptyRetryDelay) {
                    self.send(step, params: params, emptyRetry: false, token: token)
                }
                return
            }
            self.record(step, data: data, response: response, error: error)
            // Камера подряд молчит: если связь жива, сохраняем то, что успели, иначе снимок не годится.
            if self.run?.timeoutsInRow ?? 0 >= Limits.maxTimeoutsInRow {
                self.log.add("Поиск настроек: камера \(Limits.maxTimeoutsInRow) раза подряд не ответила, заканчиваю")
                return self.finish(self.ptp.isReady ? .done : .cameraLost)
            }
            self.next(token)
        }
    }

    // Единственная точка отправки: только команды чтения из списка, никаких данных к камере.
    private func read(_ step: PanasonicScanStep, params: [UInt32], completion: @escaping PTPCommandQueue.Completion) {
        guard Plan.allowedOps.contains(step.op) else {
            completion(Data(), nil, nil)
            return
        }
        queue.send(camera: ptp.connectedCamera, code: step.op, params: params, outData: nil, completion: completion)
    }

    // Второй заход по …1 для групп, отказавших на …0. Возвращает false, если добавлять нечего.
    private func addSecondPass() -> Bool {
        guard var current = run, !current.secondPassAdded else { return false }
        current.secondPassAdded = true
        let extra = Plan.secondPass(after: current.entries)
        current.steps += extra
        run = current
        total = current.steps.count
        if !extra.isEmpty { log.add("Поиск настроек: второй заход, ещё \(extra.count) кодов") }
        return !extra.isEmpty
    }

    // MARK: - Учёт ответов

    private func record(_ step: PanasonicScanStep, data: Data, response: UInt16?, error: Error?) {
        let payload = Codec.payload(data)
        let status: PanasonicScanStatus
        if error != nil, response == nil {
            status = .timeout
        } else if response == Codec.Response.ok {
            status = payload.isEmpty ? .empty : .ok
        } else {
            status = .rejected
        }
        if status == .timeout {
            run?.timeoutsInRow += 1
            run?.deadPrefixes.insert(prefixKey(step))
            log.add(String(format: "Поиск настроек: 0x%04X 0x%08X без ответа, пропускаю группу 0x%02X", step.op, step.code, step.prefix))
        } else {
            run?.timeoutsInRow = 0
        }
        if response == Self.operationNotSupported { run?.deadOps.insert(step.op) }
        append(PanasonicScanEntry(op: step.op, code: step.code, status: status, response: response,
                                  length: payload.count, raw: Data(payload.prefix(PanasonicScanEntry.maxRaw))))
    }

    private func recordSkipped(_ step: PanasonicScanStep) {
        append(PanasonicScanEntry(op: step.op, code: step.code, status: .skipped, response: nil, length: 0, raw: Data()))
    }

    private func append(_ entry: PanasonicScanEntry) {
        run?.entries.append(entry)
        checked = run?.entries.count ?? checked
    }

    // MARK: - Завершение

    private func finish(_ outcome: Outcome) {
        guard let current = run else { return }
        run = nil
        isScanning = false
        let message: String.LocalizationValue
        switch outcome {
        case .cancelled:
            message = "Остановлено, снимок не сохранён"
        case .cameraLost:
            message = "Связь с камерой пропала, снимок не сохранён"
        case .noAccess:
            message = "Камера не отдаёт настройки. Включите живое изображение в мониторе и попробуйте ещё раз"
        case .done:
            message = save(complete(current))
        }
        status = String(localized: message)
        log.add("Поиск настроек: \(L10n.ru(message))")
    }

    // Непройденные шаги помечаем «не проверено», чтобы сравнение их не считало пропавшими.
    private func complete(_ current: Run) -> PanasonicScanSnapshot {
        let rest = current.steps.dropFirst(current.entries.count).map {
            PanasonicScanEntry(op: $0.op, code: $0.code, status: .skipped, response: nil, length: 0, raw: Data())
        }
        return PanasonicScanSnapshot(
            date: Date(), model: ptp.cameraName, entries: current.entries + rest,
            reachedEnd: rest.isEmpty, elapsed: Date().timeIntervalSince(current.started),
            eventGroups: sessionEvents)
    }

    private func save(_ snapshot: PanasonicScanSnapshot) -> String.LocalizationValue {
        do {
            try store.rotate(adding: snapshot)
        } catch {
            log.add("Поиск настроек: не удалось записать файл снимка: \(error.localizedDescription)")
        }
        if let last { previous = last }
        last = snapshot
        checked = snapshot.checkedCount
        return snapshot.reachedEnd
            ? "Готово: ответили \(snapshot.okCount) из \(snapshot.checkedCount)"
            : "Готово: ответили \(snapshot.okCount) из \(snapshot.checkedCount), часть кодов не успела"
    }

    private func isCurrent(_ token: Int) -> Bool { run?.token == token }

    private func prefixKey(_ step: PanasonicScanStep) -> String {
        String(format: "%04X/%02X", step.op, step.prefix)
    }
}
