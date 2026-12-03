import Foundation
import UIKit

// Режим наблюдения: пользователь меняет настройки в меню камеры по одной, приложение после каждой
// записывает, какие коды поменялись. Только команды чтения через общую очередь, вперемешку с живым
// изображением, и только один проход чтения за раз. Всё состояние живёт в главном потоке.
final class PanasonicSettingsWatcher: ObservableObject {

    @Published private(set) var isWatching = false
    @Published private(set) var isReady = false          // исходные значения записаны, можно менять
    @Published private(set) var status = String(localized: "Наблюдение не запущено")
    @Published private(set) var progressDone = 0
    @Published private(set) var progressTotal = 0
    @Published private(set) var steps: [PanasonicWatchStep] = []
    @Published private(set) var hasData = false

    private typealias Plan = PanasonicWatchPlan
    private typealias Codec = PanasonicPropertyCodec

    private enum Timing {
        static let debounce: TimeInterval = 0.4
        static let period: TimeInterval = 4
        static let eventFreshness: TimeInterval = 6
        static let maxTimeoutsInRow = 3
        static let timeoutsToDrop = 2
    }

    // baseline и baselineCheck: два чтения подряд до первого шага, всё, что между ними поменялось, меняется само.
    private enum Kind { case baseline, baselineCheck, targeted, full }

    private struct Pass {
        let token: Int
        let kind: Kind
        let list: [PanasonicWatchRequest]
        let started: Date
        var index = 0
        var changes: [PanasonicWatchChange] = []
        var timeoutsInRow = 0
    }

    private let queue: PTPCommandQueue
    private let log: ProbeLog
    private let ptp: PTPProbe
    private let scanner: PanasonicPropertyScanner

    private var requests: [PanasonicWatchRequest] = []
    private var dead: Set<PanasonicWatchRequest> = []
    private var timeouts: [PanasonicWatchRequest: Int] = [:]
    private var state: [PanasonicWatchRequest: PanasonicWatchItems] = [:]
    private var mute = PanasonicWatchMute()
    private var journal = PanasonicWatchJournal()
    private var pass: Pass?
    private var token = 0
    private var threeParams = false
    private var startedAt: Date?
    private var pendingGroups: [UInt32] = []
    private var pendingEvents: [String] = []
    private var lastEventDate: Date?
    private var targetedWanted = false
    private var debounceWork: DispatchWorkItem?
    private var periodicWork: DispatchWorkItem?

    init(queue: PTPCommandQueue, log: ProbeLog, ptp: PTPProbe, scanner: PanasonicPropertyScanner) {
        (self.queue, self.log, self.ptp, self.scanner) = (queue, log, ptp, scanner)
    }

    // Шагов закрыто: по этому числу пользователь понимает, что можно делать следующее действие.
    var closedSteps: Int { steps.filter { !$0.isOpen }.count }

    func start() {
        guard !isWatching else { return }
        guard ptp.isReady, ptp.connectedCamera != nil else {
            status = String(localized: "Камера не подключена или ещё не готова")
            return
        }
        reset()
        requests = Plan.requests(from: scanner.last)
        startedAt = Date()
        hasData = true
        isWatching = true
        let source = scanner.last == nil ? "встроенный список" : "по последнему снимку"
        log.add("Наблюдение: начинаю, групп \(requests.count) (\(source))")
        runPass(.baseline, requests)
    }

    func stop(reason: String.LocalizationValue? = nil) {
        guard isWatching else { return }
        token += 1
        pass = nil
        debounceWork?.cancel()
        periodicWork?.cancel()
        isWatching = false
        isReady = false
        journal.closeOpenStep()
        steps = journal.steps
        let message: String.LocalizationValue = reason ?? "Остановлено, записано шагов: \(steps.count)"
        status = String(localized: message)
        log.add("Наблюдение: \(L10n.ru(message))")
    }

    func cameraLost() {
        stop(reason: "Связь с камерой пропала, наблюдение остановлено. Записанные шаги сохранены")
    }

    func copyObservation() {
        UIPasteboard.general.string = observationText
    }

    var observationText: String {
        PanasonicWatchReport.make(.init(
            camera: ptp.cameraName, started: startedAt, now: Date(), groups: requests.count - dead.count,
            steps: journal.steps, movieRecords: state[Plan.movieRecords], muted: mute.names))
    }

    // Событие PTP (главный поток). Копим группы и ждём 400 мс тишины, потом перечитываем.
    func handleEvent(_ data: Data) {
        guard isWatching, let event = Codec.parseEvent(data), Plan.watchedEvents.contains(event.code),
              let param = event.params.first else { return }
        // Событие состояния (0x12…: карта, остаток записи) перечитывает, но шаг открытым не держит.
        if !Plan.skippedPrefixes.contains(param >> 24) { lastEventDate = Date() }
        pendingGroups.append(param)
        let label = String(format: "%04X(0x%08X)", event.code, param)
        if !pendingEvents.contains(label) { pendingEvents.append(label) }
        debounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.eventsSettled() }
        debounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Timing.debounce, execute: work)
    }

    // MARK: - Проходы

    private func reset() {
        dead = []; timeouts = [:]; state = [:]; mute = PanasonicWatchMute()
        journal = PanasonicWatchJournal()
        steps = []
        pendingGroups = []; pendingEvents = []; lastEventDate = nil; targetedWanted = false
        isReady = false
    }

    private func eventsSettled() {
        guard isWatching else { return }
        if pass != nil { targetedWanted = true } else { runTargeted() }
    }

    private func runTargeted() {
        targetedWanted = false
        let groups = pendingGroups
        pendingGroups = []
        addUnknownGroups(groups)
        runPass(.targeted, Plan.targeted(groups: groups, in: requests))
    }

    // Группа события, которой нет в списке: пробуем прочитать её через 0x9108; первое чтение станет исходным.
    private func addUnknownGroups(_ groups: [UInt32]) {
        for group in groups where !Plan.skippedPrefixes.contains(group >> 24) {
            let candidate = PanasonicWatchRequest(op: Plan.Op.list, code: group & ~0xF)
            let known = requests.contains { $0.code == group || $0.code == candidate.code }
            guard !known, !dead.contains(candidate) else { continue }
            requests.append(candidate)
            log.add(String(format: "Наблюдение: добавляю группу 0x%08X из события", candidate.code))
        }
    }

    private func runPass(_ kind: Kind, _ list: [PanasonicWatchRequest]) {
        periodicWork?.cancel()
        token += 1
        let alive = list.filter { !dead.contains($0) }
        pass = Pass(token: token, kind: kind, list: alive, started: Date())
        if kind == .baseline || kind == .baselineCheck {
            progressDone = 0
            progressTotal = alive.count
            status = kind == .baseline ? String(localized: "Записываю исходные значения…") : String(localized: "Проверяю исходные значения…")
        }
        next(token)
    }

    private func next(_ token: Int) {
        guard var current = pass, current.token == token else { return }
        guard ptp.isReady, ptp.connectedCamera != nil else { return cameraLost() }
        guard current.index < current.list.count else { return finishPass() }
        let request = current.list[current.index]
        current.index += 1
        pass = current
        if dead.contains(request) { return next(token) }
        read(request) { [weak self] data, response, error in
            self?.received(request, data: data, response: response, error: error, token: token)
        }
    }

    // Единственная точка отправки: только команды чтения из списка, без данных к камере.
    private func read(_ request: PanasonicWatchRequest, completion: @escaping PTPCommandQueue.Completion) {
        guard Plan.readOps.contains(request.op) else {
            DispatchQueue.main.async { completion(Data(), 0x2005, nil) }
            return
        }
        guard request.op == Plan.Op.list else {
            queue.send(camera: ptp.connectedCamera, code: request.op, params: [request.code], completion: completion)
            return
        }
        queue.listProperty(camera: ptp.connectedCamera, code: request.code, threeParams: threeParams) { [weak self] data, response, error, three in
            if three, response == Codec.Response.ok, !data.isEmpty { self?.threeParams = true }
            completion(data, response, error)
        }
    }

    private func received(_ request: PanasonicWatchRequest, data: Data, response: UInt16?, error: Error?, token: Int) {
        guard let current = pass, current.token == token else { return }
        if response == nil, error == nil { return cameraLost() }
        if current.kind == .baseline || current.kind == .baselineCheck { progressDone += 1 }
        guard let response else { return timedOut(request, token: token) }
        pass?.timeoutsInRow = 0
        if response == Codec.Response.ok {
            let payload = Codec.payload(data)
            if !payload.isEmpty { absorb(request, payload: payload, kind: current.kind) }
        } else if state[request] == nil {
            // Отказ до первого удачного чтения: группы нет, больше не спрашиваем. Позже отказ (камера занята) пропускаем.
            dead.insert(request)
        }
        next(token)
    }

    private func timedOut(_ request: PanasonicWatchRequest, token: Int) {
        let count = (timeouts[request] ?? 0) + 1
        timeouts[request] = count
        if count >= Timing.timeoutsToDrop {
            dead.insert(request)
            log.add(String(format: "Наблюдение: 0x%04X(0x%08X) не отвечает, больше не спрашиваю", request.op, request.code))
        }
        pass?.timeoutsInRow += 1
        if pass?.timeoutsInRow ?? 0 >= Timing.maxTimeoutsInRow {
            log.add("Наблюдение: камера \(Timing.maxTimeoutsInRow) раза подряд не ответила, прохожу дальше позже")
            return finishPass()
        }
        next(token)
    }

    // Новые значения группы: первое удачное чтение становится исходным, дальше сравниваем.
    private func absorb(_ request: PanasonicWatchRequest, payload: Data, kind: Kind) {
        let items = PanasonicWatchDiff.items(request, data: payload)
        guard let old = state[request] else {
            state[request] = items
            return
        }
        state[request] = items
        switch kind {
        case .baseline:
            break
        case .baselineCheck:
            for item in PanasonicWatchDiff.changedItems(old, items) where mute.add(item.key, name: PanasonicWatchDiff.name(item)) {
                logMuted(PanasonicWatchDiff.name(item))
            }
        case .targeted, .full:
            pass?.changes += PanasonicWatchDiff.changes(old: old, new: items, muted: mute.keys)
        }
    }

    private func finishPass() {
        guard let done = pass else { return }
        pass = nil
        switch done.kind {
        case .baseline:
            return runPass(.baselineCheck, requests)
        case .baselineCheck:
            isReady = true
            status = String(localized: "Можно менять настройки на камере")
            log.add("Наблюдение: исходные значения записаны, групп \(requests.count - dead.count)")
        case .targeted, .full:
            record(done)
        }
        closeStepIfQuiet(after: done)
        afterPass(done.kind)
    }

    // Шаг закрывается, когда после последнего события настроек прошёл целый полный проход.
    private func closeStepIfQuiet(after done: Pass) {
        guard done.kind == .full, lastEventDate.map({ done.started > $0 }) ?? true else { return }
        journal.closeOpenStep()
        steps = journal.steps
        pendingEvents = []
    }

    private func afterPass(_ kind: Kind) {
        guard isWatching else { return }
        if targetedWanted { return runTargeted() }
        if kind == .targeted { return runPass(.full, requests) }
        schedulePeriodic()
    }

    private func schedulePeriodic() {
        periodicWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isWatching, self.pass == nil else { return }
            self.runPass(.full, self.requests)
        }
        periodicWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Timing.period, execute: work)
    }

    // MARK: - Шаги

    private func record(_ done: Pass) {
        let withEvent = lastEventDate.map { $0 > done.started.addingTimeInterval(-Timing.eventFreshness) } ?? false
        var changes = done.changes
        if !withEvent {
            let filtered = mute.filterSpontaneous(changes)
            filtered.muted.forEach(logMuted)
            changes = filtered.kept
        }
        guard let added = journal.add(changes, events: withEvent ? pendingEvents : [],
                                      attachOnly: Plan.attachOnlyCodes, at: Date()) else { return }
        if withEvent { pendingEvents = [] }
        steps = journal.steps
        log.add("Наблюдение: " + PanasonicWatchReport.logText(added, steps: journal.steps))
    }

    private func logMuted(_ name: String) {
        log.add("Наблюдение: \(name) меняется само, дальше не учитываю")
    }
}
