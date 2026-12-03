import Foundation

// Описание камеры из ответа на команду GetDeviceInfo (стандарт PTP, ISO 15740).
struct PTPDeviceInfo {
    let vendorExtensionID: UInt32
    let vendorExtensionDesc: String
    let operations: [UInt16]
    let events: [UInt16]
    let properties: [UInt16]
    let manufacturer: String
    let model: String
    let deviceVersion: String
}

// Сборка и разбор пакетов PTP. Все числа в PTP записаны младшим байтом вперёд.
enum PTPCodec {

    private static let headerSize = 12
    private static let dataContainerType: UInt16 = 2

    // Пакет команды: длина(4) тип=1(2) код(2) номер транзакции(4).
    static func commandContainer(code: UInt16, transactionID: UInt32, params: [UInt32] = []) -> Data {
        var data = Data()
        append(UInt32(headerSize + params.count * 4), to: &data)
        append(UInt16(1), to: &data)
        append(code, to: &data)
        append(transactionID, to: &data)
        params.forEach { append($0, to: &data) }
        return data
    }

    static func parseDeviceInfo(_ raw: Data) -> PTPDeviceInfo? {
        var reader = Reader(data: stripHeaderIfPresent(raw))
        guard
            reader.u16() != nil,                       // версия стандарта
            let vendorID = reader.u32(),
            reader.u16() != nil,                       // версия расширения
            let vendorDesc = reader.string(),
            reader.u16() != nil,                       // режим работы
            let operations = reader.u16Array(),
            let events = reader.u16Array(),
            let properties = reader.u16Array(),
            reader.u16Array() != nil,                  // форматы съёмки
            reader.u16Array() != nil,                  // форматы файлов
            let manufacturer = reader.string(),
            let model = reader.string(),
            let version = reader.string()
        else { return nil }

        return PTPDeviceInfo(
            vendorExtensionID: vendorID,
            vendorExtensionDesc: vendorDesc,
            operations: operations,
            events: events,
            properties: properties,
            manufacturer: manufacturer,
            model: model,
            deviceVersion: version
        )
    }

    // Код ответа лежит в байтах 6–7 пакета ответа. 0x2001 означает «OK».
    static func responseCode(_ response: Data) -> UInt16? {
        u16(response, at: 6)
    }

    static func responseCodeText(_ response: Data) -> String {
        guard let code = responseCode(response) else { return "нет кода ответа" }
        return String(format: "0x%04X%@", code, code == 0x2001 ? " (OK)" : "")
    }

    // Двухбайтовое число по смещению, nil если данных не хватает.
    static func u16(_ data: Data, at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else { return nil }
        let start = data.startIndex + offset
        return UInt16(data[start]) | UInt16(data[start + 1]) << 8
    }

    // Вырезает JPEG из ответа камеры: от маркера начала FF D8 до последнего маркера конца FF D9.
    // Так же делает libgphoto2: у Panasonic перед картинкой идёт служебный заголовок.
    static func extractJPEG(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count > 4,
              let start = (0..<(bytes.count - 1)).first(where: { bytes[$0] == 0xFF && bytes[$0 + 1] == 0xD8 })
        else { return nil }
        let end = stride(from: bytes.count - 2, to: start + 1, by: -1)
            .first(where: { bytes[$0] == 0xFF && bytes[$0 + 1] == 0xD9 })
            .map { $0 + 2 } ?? bytes.count
        return Data(bytes[start..<end])
    }

    static func hexList(_ codes: [UInt16]) -> String {
        codes.isEmpty ? "нет" : codes.map { String(format: "0x%04X", $0) }.joined(separator: " ")
    }

    static func hexPrefix(_ data: Data, limit: Int = 32) -> String {
        data.prefix(limit).map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    // ImageCaptureCore может отдать данные с 12-байтовым заголовком PTP или без него.
    private static func stripHeaderIfPresent(_ raw: Data) -> Data {
        var probe = Reader(data: raw)
        guard
            let length = probe.u32(),
            let type = probe.u16(),
            Int(length) == raw.count,
            type == dataContainerType
        else { return raw }
        return raw.dropFirst(headerSize)
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    // Последовательное чтение полей с проверкой границ: битый ответ не роняет приложение.
    private struct Reader {
        let bytes: [UInt8]
        var offset = 0

        init(data: Data) { bytes = [UInt8](data) }

        mutating func u16() -> UInt16? {
            guard offset + 2 <= bytes.count else { return nil }
            defer { offset += 2 }
            return UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
        }

        mutating func u32() -> UInt32? {
            guard offset + 4 <= bytes.count else { return nil }
            defer { offset += 4 }
            return (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[offset + $1]) << (8 * UInt32($1)) }
        }

        mutating func u16Array() -> [UInt16]? {
            guard let count = u32(), Int(count) * 2 <= bytes.count - offset else { return nil }
            return (0..<Int(count)).compactMap { _ in u16() }
        }

        // Строка PTP: 1 байт длины (в символах, с нулём на конце), затем UTF-16LE.
        mutating func string() -> String? {
            guard offset < bytes.count else { return nil }
            let length = Int(bytes[offset])
            offset += 1
            guard length > 0 else { return "" }
            guard offset + length * 2 <= bytes.count else { return nil }
            let units = (0..<length).map { i in
                UInt16(bytes[offset + i * 2]) | UInt16(bytes[offset + i * 2 + 1]) << 8
            }
            offset += length * 2
            return String(decoding: units.filter { $0 != 0 }, as: UTF16.self)
        }
    }
}
