import Foundation

// Свойства камеры Panasonic по PTP: коды, разбор ответов, сборка данных и подписи для человека.
// Чистая логика без ImageCaptureCore, проверяется отдельным тестом на ответах реальной DC-S9.
// Источники: libgphoto2 (ptp.c, config.c) и tethr (TethrPanasonic.ts). Все числа младшим байтом вперёд.

// Какое свойство читаем: одна из шести настроек, режим съёмки или фотостиль.
enum PanasonicPropKey: Hashable {
    case setting(CameraSetting)
    case mode
    case photoStyle

    static let all: [PanasonicPropKey] = CameraSetting.allCases.map { .setting($0) } + [.mode, .photoStyle]

    var name: String {
        switch self {
        case .setting(let setting): return setting.title
        case .mode: return "Режим"
        case .photoStyle: return "Фотостиль"
        }
    }
}

// Коды одного свойства: список и чтение на базовом коде, запись на коде +1.
struct PanasonicPropSpec: Equatable {
    let base: UInt32
    let setCode: UInt32
    let valueSize: Int          // 2 или 4 байта
    let listCodes: [UInt32]     // коды для 0x9108 по порядку попыток
}

// Описание свойства из ответа 0x9108: текущее значение и допустимые.
struct PanasonicDescriptor: Equatable {
    let code: UInt32
    let current: UInt32
    let allowed: [UInt32]
    let dataType: UInt32?       // слово перед значением: 4 = u16, 6 = u32 (сверено на S9)
}

// Запись «код(4) размер(4) значение» из ответов 0x9402 и 0x9414.
struct PanasonicRecord: Equatable {
    let code: UInt32
    let body: Data
}

// Событие PTP: длина(4) тип=4(2) код(2) транзакция(4), затем параметры по 4 байта.
struct PTPEventInfo: Equatable {
    let code: UInt16
    let transactionID: UInt32
    let params: [UInt32]
}

enum PanasonicPropertyCodec {

    // MARK: - Команды и коды

    enum Op {
        static let vendorOpenSession: UInt16 = 0x9102
        static let listProperty: UInt16 = 0x9108
        static let acknowledgeEvent: UInt16 = 0x9401
        static let getProperty: UInt16 = 0x9402
        static let setProperty: UInt16 = 0x9403
        static let movieRec: UInt16 = 0x940C
        static let pollStatus: UInt16 = 0x9414
        static let getDevicePropValue: UInt16 = 0x1015
    }

    enum Code {
        static let vendorSession: UInt32 = 0x0001_0001
        static let cameraModeGroup: UInt32 = 0x0200_0080
        static let modePos: UInt32 = 0x0200_0082
        static let recordGroup: UInt32 = 0x1200_0013
        static let recordState: UInt32 = 0x1200_0013
        static let batteryGroup: UInt32 = 0x1600_0010
        static let batteryRecord: UInt32 = 0x1600_0011
        static let movieStart: UInt32 = 0x0700_0011
        static let movieStop: UInt32 = 0x0700_0012
        static let standardBattery: UInt32 = 0x5001
    }

    enum Event {
        static let acknowledgeRequired: UInt16 = 0xC101
        static let propChanged: UInt16 = 0xC102
    }

    enum Response {
        static let ok: UInt16 = 0x2001
        static let busy: UInt16 = 0x2019
        static let invalidParameter: UInt16 = 0x201D
    }

    static func spec(for key: PanasonicPropKey) -> PanasonicPropSpec {
        switch key {
        case .setting(.iso): return pair(0x0200_0020, size: 4)
        case .setting(.shutter): return pair(0x0200_0030, size: 4)
        case .setting(.aperture): return pair(0x0200_0040, size: 2)
        case .setting(.whiteBalance):
            // Источники расходятся, где список ББ: пробуем базовый код, потом +1.
            return PanasonicPropSpec(base: 0x0200_0050, setCode: 0x0200_0051, valueSize: 2,
                                     listCodes: [0x0200_0050, 0x0200_0051])
        case .setting(.kelvin):
            return PanasonicPropSpec(base: 0x0200_0052, setCode: 0x0200_0052, valueSize: 2, listCodes: [0x0200_0052])
        case .setting(.exposureComp): return pair(0x0200_0060, size: 2)
        case .mode:
            return PanasonicPropSpec(base: Code.modePos, setCode: Code.modePos, valueSize: 2, listCodes: [Code.modePos])
        case .photoStyle: return pair(0x0200_0010, size: 2)
        }
    }

    private static func pair(_ base: UInt32, size: Int) -> PanasonicPropSpec {
        PanasonicPropSpec(base: base, setCode: base + 1, valueSize: size, listCodes: [base])
    }

    // Что перечитать по событию 0xC102 «свойство изменилось» (параметр — код группы).
    static func keys(forChangedGroup group: UInt32) -> [PanasonicPropKey] {
        if group == Code.cameraModeGroup {
            return [.mode, .setting(.aperture), .setting(.shutter), .setting(.exposureComp)]
        }
        if group == spec(for: .setting(.whiteBalance)).base {
            return [.setting(.whiteBalance), .setting(.kelvin)]
        }
        return PanasonicPropKey.all.filter { spec(for: $0).base == group }
    }

    // MARK: - Разбор ответов

    // ImageCaptureCore обычно отдаёт данные без 12-байтового заголовка PTP; на всякий случай срезаем его.
    static func payload(_ data: Data) -> Data {
        let bytes = Data(data)
        guard bytes.count >= 12,
              let length = u32(bytes, 0), Int(length) == bytes.count,
              u16(bytes, 4) == 2
        else { return bytes }
        return bytes.subdata(in: 12..<bytes.count)
    }

    // Ответ 0x9108: код(4) длина заголовка в словах(4) … текущее значение по смещению длина*4+8,
    // затем количество(4) и сами значения. Пустой ответ — nil.
    static func parseDescriptor(_ raw: Data, valueSize: Int) -> PanasonicDescriptor? {
        let data = payload(raw)
        guard valueSize == 2 || valueSize == 4,
              let code = u32(data, 0), let headerWords = u32(data, 4), headerWords < 1024
        else { return nil }
        let valueOffset = Int(headerWords) * 4 + 8
        guard let current = value(data, valueOffset, size: valueSize),
              let declared = u32(data, valueOffset + valueSize)
        else { return nil }
        let listStart = valueOffset + valueSize + 4
        // Количество обрезаем по реально пришедшим байтам: битый ответ не роняет приложение.
        let fits = max(0, (data.count - listStart) / valueSize)
        let count = min(Int(declared), fits)
        let allowed = (0..<count).compactMap { value(data, listStart + $0 * valueSize, size: valueSize) }
        return PanasonicDescriptor(code: code, current: current, allowed: allowed,
                                   dataType: valueOffset >= 12 ? u32(data, valueOffset - 8) : nil)
    }

    // Записи «код(4) размер(4) тело» подряд; на битой записи разбор останавливается.
    static func parseRecords(_ raw: Data) -> [PanasonicRecord] {
        let data = payload(raw)
        var records: [PanasonicRecord] = []
        var offset = 0
        while let code = u32(data, offset), let size = u32(data, offset + 4) {
            let start = offset + 8
            guard size <= UInt32(data.count), start + Int(size) <= data.count else { break }
            records.append(PanasonicRecord(code: code, body: data.subdata(in: start..<(start + Int(size)))))
            offset = start + Int(size)
        }
        return records
    }

    // Значение из ответа 0x9402/0x9414: берём запись с нужным кодом (первый в списке важнее),
    // а если запись одна — её. Принимаем только размеры 1, 2, 4.
    static func recordValue(_ raw: Data, codes: [UInt32]) -> UInt32? {
        let records = parseRecords(raw).filter { [1, 2, 4].contains($0.body.count) }
        for code in codes {
            if let match = records.first(where: { $0.code == code }) { return number(match.body) }
        }
        let all = parseRecords(raw)
        if all.count == 1, let only = records.first { return number(only.body) }
        return nil
    }

    // Батарея по стандарту PTP (0x1015, свойство 0x5001): один байт, проценты.
    static func standardBattery(_ raw: Data) -> Int? {
        let data = payload(raw)
        guard let first = data.first, first <= 100 else { return nil }
        return Int(first)
    }

    // Запасной путь батареи: 0x9414 + 0x16000010, запись 0x16000011, первое u32 — проценты (догадка).
    static func vendorBattery(_ raw: Data) -> Int? {
        guard let record = parseRecords(raw).first(where: { $0.code == Code.batteryRecord }),
              let percent = u32(record.body, 0), percent <= 100
        else { return nil }
        return Int(percent)
    }

    static func parseEvent(_ raw: Data) -> PTPEventInfo? {
        let data = Data(raw)
        guard data.count >= 12, u16(data, 4) == 4,
              let code = u16(data, 6), let transaction = u32(data, 8)
        else { return nil }
        let declared = u32(data, 0).map(Int.init) ?? data.count
        let end = min(max(declared, 12), data.count)
        let params = stride(from: 12, to: end - 3, by: 4).compactMap { u32(data, $0) }
        return PTPEventInfo(code: code, transactionID: transaction, params: params)
    }

    // MARK: - Сборка данных

    // Данные для 0x9403: код записи(4) размер значения(4) значение.
    static func setPropertyData(code: UInt32, valueSize: Int, value: UInt32) -> Data {
        var data = Data()
        append(code, to: &data)
        append(UInt32(valueSize), to: &data)
        if valueSize == 4 {
            append(value, to: &data)
        } else {
            append(UInt16(truncatingIfNeeded: value), to: &data)
        }
        return data
    }

    // MARK: - Малые помощники

    static func hex(_ data: Data, limit: Int) -> String {
        data.prefix(limit).map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    static func u16(_ data: Data, _ offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else { return nil }
        let start = data.startIndex + offset
        return UInt16(data[start]) | UInt16(data[start + 1]) << 8
    }

    static func u32(_ data: Data, _ offset: Int) -> UInt32? {
        guard let low = u16(data, offset), let high = u16(data, offset + 2) else { return nil }
        return UInt32(low) | UInt32(high) << 16
    }

    private static func value(_ data: Data, _ offset: Int, size: Int) -> UInt32? {
        size == 4 ? u32(data, offset) : u16(data, offset).map(UInt32.init)
    }

    private static func number(_ body: Data) -> UInt32? {
        switch body.count {
        case 1: return body.first.map(UInt32.init)
        case 2: return u16(body, 0).map(UInt32.init)
        case 4: return u32(body, 0)
        default: return nil
        }
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
}

// MARK: - Подписи для человека

extension PanasonicPropertyCodec {

    static let minus = "\u{2212}"   // настоящий знак минус, не дефис и не тире

    // Подпись значения настройки; nil — значение служебное, его не показываем.
    static func label(for setting: CameraSetting, raw: UInt32) -> String? {
        switch setting {
        case .iso: return isoLabel(raw)
        case .shutter: return shutterLabel(raw)
        case .aperture: return apertureLabel(raw)
        case .whiteBalance: return whiteBalanceLabel(raw)
        case .kelvin: return kelvinLabel(raw)
        case .exposureComp: return exposureLabel(raw)
        }
    }

    static func values(for setting: CameraSetting, raws: [UInt32]) -> [CameraValue] {
        var seen = Set<UInt32>()
        return raws.compactMap { raw in
            guard seen.insert(raw).inserted, let label = label(for: setting, raw: raw) else { return nil }
            return CameraValue(raw: raw, label: label)
        }
    }

    static func isoLabel(_ raw: UInt32) -> String? {
        switch raw {
        case 0xFFFF_FFFF: return "AUTO"
        case 0xFFFF_FFFE: return "i-ISO"
        case 0: return nil
        default: break
        }
        // Флаг 0x10000000 у S1R II стоит на значениях ниже основного диапазона (100, 125, 160 при V-Log).
        // Камера показывает их как расширенные «L.»; значение — в младших битах.
        if raw & 0x1000_0000 != 0 {
            let value = raw & 0x0FFF_FFFF
            return value > 0 ? "L.\(value)" : nil
        }
        return "\(raw)"
    }

    // Выдержка: старший бит 0 — доля секунды «1/x», где x = значение/1000; бит 1 — секунды.
    static func shutterLabel(_ raw: UInt32) -> String? {
        switch raw {
        case 0xFFFF_FFFF, 0xFFFF_FFFE: return "B"
        case 0x0FFF_FFFF: return "AUTO"
        case 0x0FFF_FFFE: return nil
        default: break
        }
        let milli = raw & 0x7FFF_FFFF
        guard milli > 0 else { return nil }
        let number = thousandths(milli)
        return raw & 0x8000_0000 == 0 ? "1/\(number)" : "\(number)\""
    }

    // Диафрагма хранится как F×10. Ниже F10 пишем один знак после точки, как камера: F4.0, F6.3.
    static func apertureLabel(_ raw: UInt32) -> String? {
        guard raw > 0 else { return "A" }
        // 0xFFFE/0xFFFF: объектив без электроники, камера диафрагму не знает. Показываем прочерк.
        guard raw < 0xFF00 else { return nil }
        if raw >= 100, raw % 10 == 0 { return "F\(raw / 10)" }
        return "F\(raw / 10).\(raw % 10)"
    }

    static func whiteBalanceLabel(_ raw: UInt32) -> String? {
        switch raw {
        case 0x0002: return "AWB"
        case 0x0004: return String(localized: "Дневной")
        case 0x0005: return String(localized: "Флуоресц.")
        case 0x0006: return String(localized: "Лампа")
        case 0x0007: return String(localized: "Вспышка")
        case 0x8008: return String(localized: "Облачно")
        case 0x8009: return String(localized: "Ручной")
        case 0x800A: return String(localized: "Ч/Б")
        case 0x800B...0x800E: return String(localized: "Набор \(raw - 0x800A)")
        case 0x800F: return String(localized: "Тень")
        case 0x8010...0x8013: return "K\(raw - 0x800F)"
        case 0x8014: return "AWBc"
        case 0x8015: return "AWBw"
        default: return String(localized: "ББ \(String(format: "0x%04X", raw))")
        }
    }

    // Баланс белого — одна из ячеек цветовой температуры K1…K4.
    static func isKelvinSlot(_ raw: UInt32) -> Bool {
        (0x8010...0x8013).contains(raw)
    }

    static func kelvinLabel(_ raw: UInt32) -> String? {
        raw > 0 && raw < 0xFFFF ? "\(raw)K" : nil
    }

    // Экспокоррекция: бит 15 — минус, младший байт — шаги по 1/3 EV.
    static func exposureLabel(_ raw: UInt32) -> String? {
        let steps = Int(raw & 0x00FF)
        guard steps > 0 else { return "±0" }
        let sign = raw & 0x8000 != 0 ? minus : "+"
        let whole = steps / 3
        let third = steps % 3 == 0 ? "" : "\(steps % 3)/3"
        if whole == 0 { return sign + third }
        return third.isEmpty ? "\(sign)\(whole)" : "\(sign)\(whole) \(third)"
    }

    // Положение диска режимов (только по tethr); неизвестное — прячем.
    static func modeLabel(_ raw: UInt32) -> String? {
        let table: [UInt32: String] = [
            0: "P", 1: "A", 2: "S", 3: "M", 5: "Видео", 7: "iA",
            8: "C1", 9: "C2", 10: "C3", 12: "S&Q"
        ]
        return table[raw]
    }

    // Фотостили по таблице tethr; неизвестный — «Стиль N».
    static func photoStyleLabel(_ raw: UInt32) -> String {
        let table: [UInt32: String] = [
            0: "Standard", 1: "Vivid", 2: "Natural", 3: "Monochrome", 4: "Landscape", 5: "Portrait",
            14: "Like709", 15: "L.Monochrome", 17: "L.Monochrome D", 18: "Flat",
            19: "My Photo Style 1", 20: "My Photo Style 2", 21: "My Photo Style 3", 22: "My Photo Style 4",
            40: "V-Log", 41: "Cinelike D2", 42: "Cinelike V2", 44: "L.Classic Neo",
            45: "L.Monochrome S", 49: "Real Time LUT", 50: "LEICA Monochrome"
        ]
        return table[raw] ?? "Стиль \(raw)"
    }

    // Состояние записи из записи 0x12000013.
    static func recordState(_ raw: UInt32) -> CameraRecordState {
        switch raw {
        case 0: return .standby
        case 1: return .recording
        case 2, 4: return .busy(String(localized: "Просмотр"))
        case 3: return .busy(String(localized: "Занята"))
        case 5: return .busy(String(localized: "Шумоподавление"))
        case 6: return .busy(String(localized: "Меню"))
        case 7: return .busy(String(localized: "Трансляция"))
        default: return .unknown
        }
    }

    // 60000 → «60», 1300 → «1.3», 3200 → «3.2», 12500 → «12.5».
    private static func thousandths(_ milli: UInt32) -> String {
        if milli % 1000 == 0 { return "\(milli / 1000)" }
        if milli % 100 == 0 { return "\(milli / 1000).\(milli % 1000 / 100)" }
        return String(format: "%.2f", Double(milli) / 1000)
    }
}
