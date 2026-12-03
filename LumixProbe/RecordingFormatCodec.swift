import Foundation

// Настройки записи видео Panasonic (группа 0x06000010): тип файла и текущий формат (для частоты кадров).
// Чистая логика без ImageCaptureCore, проверяется отдельным тестом на байтах S1R II.
// Подтверждено на камере 30.11.2026 (см. PANASONIC-CODES.md, раздел «ПОДТВЕРЖДЕНО»).

// Какую настройку записи меняем. Из приложения меняется только тип файла: область кадра на камере
// не переключалась, а список форматов был непонятен без расшифровки, поэтому оба убраны (01.12.2026).
enum RecordingField: CaseIterable {
    case fileType

    var code: UInt32 {
        switch self {
        case .fileType: return RecordingFormatCodec.Code.fileType
        }
    }

    var title: String {
        switch self {
        case .fileType: return String(localized: "Файл")
        }
    }
}

// Одна строка таблицы форматов 0x0600001A (24 байта).
struct RecordingFormatRow: Equatable, Identifiable {
    let id: UInt32              // номер формата, то же число, что в 0x06000013
    let fps100: UInt32          // частота кадров ×100: 2500 = 25.00
    let flags: UInt32           // 0x8000 у всех виденных строк, смысл неизвестен
    let code: UInt32            // 0x1D: вероятно, разрешение (не подтверждено)
    let secondCode: UInt32      // 0x0110: вероятно, кодек или битность (не подтверждено)
    let bitrate: UInt32         // вероятно, Мбит/с
    let raw: Data
}

// Что камера отдала в 0x9408(0x06000010). nil — записи не было.
struct RecordingSnapshot: Equatable {
    var fileType: UInt32?
    var formatID: UInt32?
    var table: [RecordingFormatRow] = []
    var tableRaw: Data?

    var currentRow: RecordingFormatRow? {
        formatID.flatMap { id in table.first(where: { $0.id == id }) }
    }

    func value(_ field: RecordingField) -> UInt32? {
        switch field {
        case .fileType: return fileType
        }
    }
}

// Допустимые значения. nil — не загружено или не прочиталось; пустой массив — камера не даёт менять.
struct RecordingOptions: Equatable {
    var fileTypes: [UInt32]?
}

// Настройка, которая сейчас применяется, и значение, которого ждём от камеры.
struct RecordingPending: Equatable {
    let field: RecordingField
    let value: UInt32
}

enum RecordingFormatCodec {

    private typealias Codec = PanasonicPropertyCodec

    enum Op {
        static let movieGet: UInt16 = 0x9408     // чтение группы видео записями «код, размер, значение»
        static let movieSet: UInt16 = 0x9409     // запись видеонастройки (libgphoto2, для 0x06000011)
        static let setProperty: UInt16 = 0x9403  // запасной путь записи
    }

    enum Code {
        static let movieGroup: UInt32 = 0x0600_0010
        static let format: UInt32 = 0x0600_0013
        static let fileType: UInt32 = 0x0600_0014
        static let formatTable: UInt32 = 0x0600_001A
    }

    enum Event {
        static let movieChanged: UInt16 = 0xC103
        static let propChanged: UInt16 = 0xC102
    }

    static let rowSize = 24

    // Событие относится к группе видео 0x0600001x.
    static func isMovieGroupEvent(code: UInt16, param: UInt32) -> Bool {
        (code == Event.movieChanged || code == Event.propChanged) && param & 0xFFFF_FFF0 == Code.movieGroup
    }

    // MARK: - Разбор 0x9408

    static func parseSnapshot(_ raw: Data) -> RecordingSnapshot? {
        let records = Codec.parseRecords(raw)
        guard !records.isEmpty else { return nil }
        var snapshot = RecordingSnapshot()
        for record in records {
            switch record.code {
            case Code.fileType: snapshot.fileType = number(record.body)
            case Code.format: snapshot.formatID = number(record.body)
            case Code.formatTable:
                snapshot.tableRaw = record.body
                snapshot.table = parseTable(record.body) ?? []
            default: break
            }
        }
        return snapshot
    }

    // Таблица: u16 число строк, u16 длина строки, строки, u16 хвост. Битая таблица — nil.
    static func parseTable(_ body: Data) -> [RecordingFormatRow]? {
        guard let count = Codec.u16(body, 0), let size = Codec.u16(body, 2),
              Int(size) >= rowSize, Int(size) <= 256,
              4 + Int(count) * Int(size) <= body.count
        else { return nil }
        return (0..<Int(count)).compactMap { index in
            let start = 4 + index * Int(size)
            return parseRow(body.subdata(in: (body.startIndex + start)..<(body.startIndex + start + Int(size))))
        }
    }

    static func parseRow(_ row: Data) -> RecordingFormatRow? {
        guard row.count >= rowSize, let id = Codec.u16(row, 0), let fps = Codec.u16(row, 4),
              let flags = Codec.u16(row, 6), let code = Codec.u16(row, 8), let second = Codec.u16(row, 10),
              let bitrate = Codec.u32(row, 12)
        else { return nil }
        return RecordingFormatRow(id: UInt32(id), fps100: UInt32(fps), flags: UInt32(flags), code: UInt32(code),
                                  secondCode: UInt32(second), bitrate: bitrate, raw: Data(row))
    }

    // Строки, у которых два первых u16 не совпадают (видели только одинаковые): для журнала.
    static func rowsWithDifferentIDs(_ rows: [RecordingFormatRow]) -> [UInt32] {
        rows.filter { PanasonicPropertyCodec.u16($0.raw, 2).map(UInt32.init) != $0.id }.map(\.id)
    }

    // MARK: - Разбор 0x9108 одного кода

    // Ответ на 0x9108 одного кода (на S1R II так читали 0x06000013/14/15): сначала как дерево описаний (так их видел сканер на S1R II),
    // потом как простое описание. nil — разобрать не удалось (это не «список пуст»).
    static func allowed(from raw: Data, code: UInt32) -> (current: UInt32?, allowed: [UInt32])? {
        if let subs = PanasonicDescriptorTree.parse(raw) {
            let match = subs.first(where: { $0.code == code }) ?? (subs.count == 1 ? subs.first : nil)
            if let match { return (match.current, match.allowed) }
        }
        if let descriptor = Codec.parseDescriptor(raw, valueSize: 2) {
            return (descriptor.current, descriptor.allowed)
        }
        return nil
    }

    // MARK: - Запись

    // Данные для 0x9409 и 0x9403: u32 код, u32 2, u16 значение.
    static func writeData(_ field: RecordingField, value: UInt32) -> Data {
        Codec.setPropertyData(code: field.code, valueSize: 2, value: value)
    }

    private static func number(_ body: Data) -> UInt32? {
        switch body.count {
        case 1: return body.first.map(UInt32.init)
        case 2: return Codec.u16(body, 0).map(UInt32.init)
        case 4: return Codec.u32(body, 0)
        default: return nil
        }
    }
}
