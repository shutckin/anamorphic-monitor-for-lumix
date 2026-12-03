import Foundation

// Что читает режим наблюдения. Только команды ЧТЕНИЯ (0x9108, 0x9408, 0x940A, 0x9414):
// ни 0x9403, ни 0x9409, ни 0x940C здесь нет и быть не должно.
enum PanasonicWatchPlan {

    enum Op {
        static let list: UInt16 = 0x9108         // описание группы: текущее и допустимые значения
        static let movieGet: UInt16 = 0x9408     // группа видео записями «код, размер, значение»
        static let groupGet: UInt16 = 0x940A     // группа 0x08 записями (берём, только если сканер её уже читал)
        static let poll: UInt16 = 0x9414         // состояние (в наблюдение не входит: остаток записи меняется сам)
    }

    // Жёсткий список: ничего другого наблюдение к камере не отправит.
    static let readOps: Set<UInt16> = [Op.list, Op.movieGet, Op.groupGet, Op.poll]

    // События камеры «что-то поменялось», после которых перечитываем.
    static let watchedEvents: Set<UInt16> = [0xC102, 0xC103, 0xC104, 0xC107]

    static let movieRecords = PanasonicWatchRequest(op: Op.movieGet, code: 0x0600_0010)
    static let movieTable: UInt32 = 0x0600_001A

    // Читаются всегда, первыми.
    static let always: [PanasonicWatchRequest] = [
        movieRecords,
        PanasonicWatchRequest(op: Op.list, code: 0x0600_0070),
        PanasonicWatchRequest(op: Op.list, code: 0x0200_01D0),
        PanasonicWatchRequest(op: Op.list, code: 0x0600_0010),
        PanasonicWatchRequest(op: Op.list, code: 0x0600_0030)
    ]

    // После любого события перечитываем их вместе с группой события.
    static let targetedFixed: [PanasonicWatchRequest] = Array(always.prefix(3))

    // Группы, которые меняются сами или не про настройки: живое изображение, состояние, батарея, метаданные кадра.
    static let skippedPrefixes: Set<UInt32> = [0x01, 0x0D, 0x12, 0x16, 0x17]

    // Сами шаг не открывают, но в открытый шаг попадают: 0x08000011 похоже на дату и время камеры.
    static let attachOnlyCodes: Set<UInt32> = [0x0800_0011]

    // Список групп: из последнего снимка сканера (только то, что ответило), иначе встроенный.
    static func requests(from snapshot: PanasonicScanSnapshot?) -> [PanasonicWatchRequest] {
        let found = snapshot.map(fromSnapshot) ?? []
        return withoutSubCodes(unique(always + (found.isEmpty ? defaults : found)))
    }

    private static var defaults: [PanasonicWatchRequest] {
        stride(from: UInt32(0x0200_0010), through: 0x0200_0210, by: 0x10).map {
            PanasonicWatchRequest(op: Op.list, code: $0)
        }
    }

    private static func fromSnapshot(_ snapshot: PanasonicScanSnapshot) -> [PanasonicWatchRequest] {
        snapshot.entries.compactMap { entry in
            guard entry.status == .ok, !skippedPrefixes.contains(entry.code >> 24),
                  entry.op == Op.list || entry.op == Op.groupGet else { return nil }
            return PanasonicWatchRequest(op: entry.op, code: entry.code)
        }
    }

    // Подкод (…11, …71) отдельно не читаем, если его группа (…10, …70) уже в списке: она отдаёт его сама.
    static func withoutSubCodes(_ list: [PanasonicWatchRequest]) -> [PanasonicWatchRequest] {
        let groups = Set(list.filter { $0.op == Op.list && $0.code & 0xF == 0 }.map(\.code))
        return list.filter { $0.op != Op.list || $0.code & 0xF == 0 || !groups.contains($0.code & ~0xF) }
    }

    // Что перечитать по событиям: постоянные группы и группы событий (точно или по группе …0).
    static func targeted(groups: [UInt32], in list: [PanasonicWatchRequest]) -> [PanasonicWatchRequest] {
        let matched = groups.flatMap { group -> [PanasonicWatchRequest] in
            let exact = list.filter { $0.code == group }
            return exact.isEmpty ? list.filter { $0.code == group & ~0xF } : exact
        }
        return unique(targetedFixed + matched)
    }

    static func unique(_ list: [PanasonicWatchRequest]) -> [PanasonicWatchRequest] {
        var seen = Set<PanasonicWatchRequest>()
        return list.filter { seen.insert($0).inserted }
    }
}

// Порядок, в котором пользователь меняет настройки в меню камеры. Коды потом сопоставляются по номерам шагов.
enum PanasonicWatchChecklist {
    static let items = [
        "E-стабилизация: включить",
        "E-стабилизация: улучшенная",
        "E-стабилизация: выключить",
        "Анаморфотная стабилизация: включить (1.5x)",
        "Анаморфотная стабилизация: выключить",
        "Область кадра: APS-C",
        "Область кадра: Pixel by Pixel",
        "Область кадра: полный кадр",
        "Формат файла: MOV",
        "В MOV выбрать другой формат записи (любое разрешение или частоту)",
        "Формат файла: обратно MP4 Lite"
    ]
}

// Значения, которые меняются сами (остаток времени, дата, замер): их не учитываем.
struct PanasonicWatchMute {
    static let spontaneousLimit = 2

    private(set) var keys: Set<String> = []
    private(set) var names: [String] = []
    private var spontaneous: [String: Int] = [:]

    // true, если значение только что попало в список.
    mutating func add(_ key: String, name: String) -> Bool {
        guard keys.insert(key).inserted else { return false }
        names.append(name)
        return true
    }

    // Изменение без события камеры: второй раз для того же значения значит, что оно меняется само.
    mutating func filterSpontaneous(_ changes: [PanasonicWatchChange]) -> (kept: [PanasonicWatchChange], muted: [String]) {
        var kept: [PanasonicWatchChange] = []
        var newlyMuted: [String] = []
        for change in changes where !keys.contains(change.key) {
            let count = (spontaneous[change.key] ?? 0) + 1
            spontaneous[change.key] = count
            guard count >= Self.spontaneousLimit else {
                kept.append(change)
                continue
            }
            let name = String(change.text.prefix { $0 != ":" })
            if add(change.key, name: name) { newlyMuted.append(name) }
        }
        return (kept, newlyMuted)
    }
}
