import Foundation

// Режим наблюдения за настройками: чистая логика без камеры (что поменялось, текст для человека, шаги).
// Разбор ответов не свой: ответ заворачивается в PanasonicScanEntry и разбирается как в поиске настроек
// (дерево 0x9108 и плоские записи «код, размер, значение»). Проверяется отдельным тестом.

// Что читаем: команда чтения и код группы.
struct PanasonicWatchRequest: Hashable {
    let op: UInt16
    let code: UInt32
}

// Одно изменение: ключ значения, код подсвойства или записи, через какую команду пришло, готовый текст.
struct PanasonicWatchChange: Equatable {
    let key: String
    let code: UInt32
    let op: UInt16
    let text: String
}

// Значения одной группы по ключу «команда/группа/код».
typealias PanasonicWatchItems = [String: PanasonicScanItem]

enum PanasonicWatchDiff {

    private typealias Codec = PanasonicPropertyCodec

    // Длиннее этого сырые данные в шаге не расписываем, только длину и место первого отличия.
    static let longRaw = 64
    static let listLimit = 12

    static func items(_ request: PanasonicWatchRequest, data: Data) -> PanasonicWatchItems {
        let payload = Codec.payload(data)
        let entry = PanasonicScanEntry(op: request.op, code: request.code, status: .ok, response: Codec.Response.ok,
                                       length: payload.count, raw: payload)
        let pairs = PanasonicScanSnapshot.items(from: entry).map { ($0.key, $0) }
        return Dictionary(pairs, uniquingKeysWith: { _, last in last })
    }

    // Значения, которые отличаются между двумя чтениями подряд: они меняются сами, их не учитываем.
    static func changedItems(_ old: PanasonicWatchItems, _ new: PanasonicWatchItems) -> [PanasonicScanItem] {
        new.keys.sorted().compactMap { key in
            guard let before = old[key], let after = new[key], PanasonicScanDiff.differs(before, after) else { return nil }
            return after
        }
    }

    static func changes(old: PanasonicWatchItems, new: PanasonicWatchItems, muted: Set<String>) -> [PanasonicWatchChange] {
        Set(old.keys).union(new.keys).subtracting(muted).sorted().compactMap { change(old[$0], new[$0]) }
    }

    private static func change(_ old: PanasonicScanItem?, _ new: PanasonicScanItem?) -> PanasonicWatchChange? {
        switch (old, new) {
        case let (before?, after?):
            guard PanasonicScanDiff.differs(before, after) else { return nil }
            return make(after, changedText(before, after))
        case let (nil, after?):
            return make(after, "появилось, " + valueText(after))
        case let (before?, nil):
            return make(before, "пропало, было " + valueText(before))
        default:
            return nil
        }
    }

    private static func make(_ item: PanasonicScanItem, _ body: String) -> PanasonicWatchChange {
        PanasonicWatchChange(key: item.key, code: item.code, op: item.op, text: name(item) + ": " + body)
    }

    // MARK: - Текст

    // «0x06000071» для 0x9108, «0x06000013 (через 9408)» для остальных команд.
    static func name(_ item: PanasonicScanItem) -> String {
        let code = String(format: "0x%08X", item.code)
        return item.op == Codec.Op.listProperty ? code : code + String(format: " (через %04X)", item.op)
    }

    private static func changedText(_ old: PanasonicScanItem, _ new: PanasonicScanItem) -> String {
        let numeric = old.current != nil || new.current != nil
        guard numeric, old.current != new.current || old.allowed != new.allowed else {
            return bytesText(old.raw, new.raw)
        }
        let head = old.current == new.current
            ? "значение \(value(new.current))"
            : "\(value(old.current)) → \(value(new.current))"
        return head + listText(old.allowed, new.allowed)
    }

    static func valueText(_ item: PanasonicScanItem) -> String {
        guard item.current != nil else {
            return "\(item.raw.count) Б: " + (item.raw.isEmpty ? "нет" : Codec.hex(item.raw, limit: 16))
        }
        return value(item.current) + listText(item.allowed, item.allowed)
    }

    private static func listText(_ old: [UInt32], _ new: [UInt32]) -> String {
        if old == new { return new.isEmpty ? "" : " (список \(list(new)))" }
        return " (список был \(list(old)), стал \(list(new)))"
    }

    private static func bytesText(_ old: Data, _ new: Data) -> String {
        let ranges = PanasonicScanDiff.changedRanges(old, new)
        if max(old.count, new.count) > longRaw {
            let first = ranges.first.map { String(format: "0x%X", $0.offset) } ?? "?"
            return "данные \(old.count) Б → \(new.count) Б, первое отличие с байта \(first)"
        }
        let parts = ranges.map { range in
            String(format: "@0x%X: ", range.offset) + hexOrNone(range.old) + " → " + hexOrNone(range.new)
        }
        let lengths = old.count == new.count ? "" : " (длина \(old.count) → \(new.count))"
        return "байты" + lengths + ": " + parts.joined(separator: ", ")
    }

    // Малые числа десятичными, остальные шестнадцатеричными с десятичным в скобках: «0x0348 (840)».
    static func value(_ number: UInt32?) -> String {
        guard let number else { return "?" }
        return number <= 9 ? "\(number)" : short(number) + " (\(number))"
    }

    static func short(_ number: UInt32) -> String {
        if number <= 9 { return "\(number)" }
        return number <= 0xFFFF ? String(format: "0x%04X", number) : String(format: "0x%08X", number)
    }

    static func list(_ values: [UInt32]) -> String {
        guard !values.isEmpty else { return "пусто" }
        let shown = values.prefix(listLimit).map(short).joined(separator: ", ")
        return values.count > listLimit ? shown + " …ещё \(values.count - listLimit)" : shown
    }

    private static func hexOrNone(_ data: Data) -> String {
        data.isEmpty ? "нет" : Codec.hex(data, limit: 16)
    }
}

// MARK: - Шаги

// Один шаг: всё, что поменялось от одного действия пользователя в меню камеры.
struct PanasonicWatchStep: Equatable {
    let number: Int
    let date: Date
    var changes: [PanasonicWatchChange]
    var events: [String]        // события камеры, которые пришли к этому шагу («C103(0x06000070)»)
    var isOpen: Bool            // открыт, пока после последнего события не прошёл полный проход
}

// Журнал шагов. Изменения складываются в открытый шаг; новый шаг открывается, только если открытого нет.
struct PanasonicWatchJournal {
    private(set) var steps: [PanasonicWatchStep] = []

    struct Added {
        let number: Int
        let isNew: Bool
        let changes: [PanasonicWatchChange]
    }

    // attachOnly: коды, которые сами шаг не открывают (например, дата и время камеры), но в открытый шаг попадают.
    mutating func add(_ changes: [PanasonicWatchChange], events: [String], attachOnly: Set<UInt32>, at date: Date) -> Added? {
        guard !changes.isEmpty else { return nil }
        if var open = steps.last, open.isOpen {
            let added = Self.merge(changes, into: &open.changes)
            open.events = Self.unique(open.events + events)
            steps[steps.count - 1] = open
            return added.isEmpty ? nil : Added(number: open.number, isNew: false, changes: added)
        }
        guard changes.contains(where: { !attachOnly.contains($0.code) }) else { return nil }
        var fresh: [PanasonicWatchChange] = []
        let added = Self.merge(changes, into: &fresh)
        let step = PanasonicWatchStep(number: steps.count + 1, date: date, changes: fresh,
                                      events: Self.unique(events), isOpen: true)
        steps.append(step)
        return Added(number: step.number, isNew: true, changes: added)
    }

    mutating func closeOpenStep() {
        guard let last = steps.indices.last, steps[last].isOpen else { return }
        steps[last].isOpen = false
    }

    // Один код в шаге одной строкой: строка из 0x9108 (со списком допустимых) важнее строки из 0x9408.
    static func merge(_ incoming: [PanasonicWatchChange], into list: inout [PanasonicWatchChange]) -> [PanasonicWatchChange] {
        let listOp = PanasonicPropertyCodec.Op.listProperty
        var added: [PanasonicWatchChange] = []
        for change in incoming {
            if let index = list.firstIndex(where: { $0.code == change.code && $0.op != change.op }) {
                guard list[index].op != listOp, change.op == listOp else { continue }
                list[index] = change
            } else {
                list.append(change)
            }
            added.append(change)
        }
        return added
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }
}
