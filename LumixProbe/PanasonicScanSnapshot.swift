import Foundation

// Снимок настроек камеры для поиска неизвестных кодов: что спросили, что камера ответила.
// Хранится в памяти и в файле JSON, чтобы сравнить два снимка даже после перезапуска приложения.

// Итог одного запроса при снятии настроек.
enum PanasonicScanStatus: String, Codable {
    case ok          // камера ответила OK с данными
    case empty       // OK, но без данных
    case rejected    // код ответа не OK (свойства нет)
    case timeout     // камера не ответила за 3 с
    case skipped     // не проверено (кончилось время или пропущено после зависания)
}

// Один запрос: команда (только чтение), код свойства, ответ.
struct PanasonicScanEntry: Codable, Equatable {
    let op: UInt16
    let code: UInt32
    let status: PanasonicScanStatus
    let response: UInt16?
    let length: Int             // сколько байт пришло на самом деле
    let raw: Data               // данные ответа (обрезаны до maxRaw)

    static let maxRaw = 16 * 1024
}

struct PanasonicScanSnapshot: Codable, Equatable {
    let date: Date
    let model: String
    let entries: [PanasonicScanEntry]
    let reachedEnd: Bool        // false — время вышло раньше, часть кодов не проверена
    let elapsed: TimeInterval
    let eventGroups: [UInt32: Int]   // события 0xC102 за сеанс: группа → сколько раз

    var okCount: Int { entries.filter { $0.status == .ok }.count }
    var checkedCount: Int { entries.filter { $0.status != .skipped }.count }
}

// Одно сравнимое значение: подсвойство из 0x9108 или запись из ответа «получить группу».
struct PanasonicScanItem: Equatable {
    let op: UInt16
    let group: UInt32           // код, который спрашивали
    let code: UInt32            // код подсвойства или записи
    let current: UInt32?
    let valueSize: Int?
    let allowed: [UInt32]
    let raw: Data

    var key: String { String(format: "%04X/%08X/%08X", op, group, code) }
}

extension PanasonicScanSnapshot {

    private typealias Codec = PanasonicPropertyCodec

    // Все сравнимые значения снимка, по ключу.
    func items() -> [String: PanasonicScanItem] {
        var result: [String: PanasonicScanItem] = [:]
        for entry in entries where entry.status == .ok {
            for item in Self.items(from: entry) { result[item.key] = item }
        }
        return result
    }

    // Коды, которые в этом снимке проверены: ответ OK с данными или явный отказ.
    // Пустой OK (причуда живого изображения), зависание и пропуск не считаются: иначе ложные «пропало».
    var decidedRequests: Set<String> {
        Set(entries.filter { $0.status == .ok || $0.status == .rejected }.map(Self.requestKey))
    }

    static func requestKey(_ entry: PanasonicScanEntry) -> String {
        String(format: "%04X/%08X", entry.op, entry.code)
    }

    static func items(from entry: PanasonicScanEntry) -> [PanasonicScanItem] {
        if entry.op == Codec.Op.listProperty, let subs = PanasonicDescriptorTree.parse(entry.raw) {
            return subs.map { sub in
                PanasonicScanItem(op: entry.op, group: entry.code, code: sub.code, current: sub.current,
                                  valueSize: sub.dataType.flatMap(PanasonicDescriptorTree.valueSize),
                                  allowed: sub.allowed, raw: sub.body)
            }
        }
        if entry.op != Codec.Op.listProperty {
            let records = Codec.parseRecords(entry.raw)
            let consumed = records.reduce(0) { $0 + 8 + $1.body.count }
            if !records.isEmpty, consumed == Codec.payload(entry.raw).count {
                return records.map { record in
                    let size = [1, 2, 4].contains(record.body.count) ? record.body.count : nil
                    return PanasonicScanItem(op: entry.op, group: entry.code, code: record.code,
                                             current: size.flatMap { number(record.body, size: $0) },
                                             valueSize: size, allowed: [], raw: record.body)
                }
            }
        }
        // Формат не разобран: сравниваем только сырые байты.
        return [PanasonicScanItem(op: entry.op, group: entry.code, code: entry.code, current: nil,
                                  valueSize: nil, allowed: [], raw: entry.raw)]
    }

    private static func number(_ body: Data, size: Int) -> UInt32? {
        switch size {
        case 1: return body.first.map(UInt32.init)
        case 2: return Codec.u16(body, 0).map(UInt32.init)
        default: return Codec.u32(body, 0)
        }
    }
}

// Два последних снимка на диске: прошлый и последний. Пишем только целиком снятые снимки.
struct PanasonicScanStore {
    private let folder: URL

    init(fileManager: FileManager = .default) {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        folder = base.appendingPathComponent("PropertyScans", isDirectory: true)
    }

    private var lastURL: URL { folder.appendingPathComponent("scan-last.json") }
    private var previousURL: URL { folder.appendingPathComponent("scan-previous.json") }

    func load() -> (previous: PanasonicScanSnapshot?, last: PanasonicScanSnapshot?) {
        (read(previousURL), read(lastURL))
    }

    // Последний становится прошлым, новый — последним.
    func rotate(adding snapshot: PanasonicScanSnapshot) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: lastURL.path) {
            let old = try Data(contentsOf: lastURL)
            try old.write(to: previousURL, options: .atomic)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(snapshot).write(to: lastURL, options: .atomic)
    }

    private func read(_ url: URL) -> PanasonicScanSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(PanasonicScanSnapshot.self, from: data)
    }
}
