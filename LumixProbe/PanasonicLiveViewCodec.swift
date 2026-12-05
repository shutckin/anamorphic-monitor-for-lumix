import Foundation

// Формат живого изображения Panasonic: высота, ширина, размер кадра (КБ?), частота.
// Третье поле в libgphoto2 названо «x», в других проектах — frameSize; камера сама его сообщает,
// мы его только передаём обратно без изменений.
struct LiveViewFormat: Identifiable, Hashable {
    let height: UInt16
    let width: UInt16
    let frameSize: UInt16
    let fps: UInt16

    var id: String { "\(width)x\(height)x\(frameSize)x\(fps)" }
    var label: String { String(localized: "\(width)×\(height), \(fps) к/с") }
    // Для журнала: все четыре поля, третье как есть (его смысл не известен).
    var logText: String { "\(width)×\(height), поле3 \(frameSize), \(fps) к/с" }
}

// Разбор кадра живого изображения (ответ на 0x9706).
enum LiveViewFrame {
    case jpeg(Data)
    case empty(declaredOffset: Int)
    case unreadable
}

// Разметка ответов камеры Panasonic. Схема сверена с открытыми проектами
// libgphoto2 (ptp.c), tethr (TethrPanasonic.ts) и lumix-photobooth (PanasonicProtocol.swift).
enum PanasonicLiveViewCodec {

    static let currentFormatParam: UInt32 = 0x0D80_0011
    private static let recordGroup: UInt32 = 0x17
    private static let jpegOffsetRecord: UInt32 = 0x1700_0001

    // Ответ на 0x9414 + 0x0D800012: код(4) размер(4) количество(2) размер записи(2), затем записи по 8 байт.
    static func parseFormats(_ data: Data) -> [LiveViewFormat] {
        guard let count = PTPCodec.u16(data, at: 8), PTPCodec.u16(data, at: 10) == 8 else { return [] }
        return (0..<Int(count)).compactMap { format(in: data, at: 12 + $0 * 8) }
    }

    // Ответ на 0x9414 + 0x0D800011: код(4) размер(4), затем одна запись.
    static func parseCurrent(_ data: Data) -> LiveViewFormat? {
        format(in: data, at: 8)
    }

    // Данные для 0x9415: код 0x0D800011, размер 8, затем запись формата.
    static func pack(_ format: LiveViewFormat) -> Data {
        var data = Data()
        append(currentFormatParam, to: &data)
        append(UInt32(8), to: &data)
        [format.height, format.width, format.frameSize, format.fps].forEach { append($0, to: &data) }
        return data
    }

    // Кадр: записи «номер(4) размер(4) тело» с номерами 0x17xxxxxx, затем JPEG.
    // Смещение JPEG лежит в записи 0x17000001, в байтах 4..8 её тела.
    static func parseFrame(_ data: Data) -> LiveViewFrame {
        if let offset = jpegOffset(in: data) {
            guard offset + 2 <= data.count else { return .empty(declaredOffset: offset) }
            let start = data.startIndex + offset
            if data[start] == 0xFF, data[start + 1] == 0xD8 {
                return .jpeg(data.subdata(in: start..<data.endIndex))
            }
        }
        // Запасной путь: поиск маркера начала JPEG.
        if let jpeg = PTPCodec.extractJPEG(data) { return .jpeg(jpeg) }
        return .unreadable
    }

    // Список записей заголовка для журнала: «0x17000001(8): 01 00 01 00 34 01 00 00».
    static func describeRecords(_ data: Data) -> String {
        records(in: data)
            .map { String(format: "0x%08X(%d): ", $0.id, $0.body.count) + PTPCodec.hexPrefix($0.body, limit: 24) }
            .joined(separator: " | ")
    }

    // MARK: - Внутреннее

    private static func jpegOffset(in data: Data) -> Int? {
        guard let record = records(in: data).first(where: { $0.id == jpegOffsetRecord }),
              let value = u32(record.body, at: 4)
        else { return nil }
        return Int(value)
    }

    private static func records(in data: Data) -> [(id: UInt32, body: Data)] {
        var result: [(UInt32, Data)] = []
        var offset = 0
        while let id = u32(data, at: offset), id >> 24 == recordGroup,
              let size = u32(data, at: offset + 4) {
            let bodyStart = offset + 8
            let bodyEnd = bodyStart + Int(size)
            guard bodyEnd <= data.count else { break }
            result.append((id, data.subdata(in: (data.startIndex + bodyStart)..<(data.startIndex + bodyEnd))))
            offset = bodyEnd
        }
        return result
    }

    private static func format(in data: Data, at offset: Int) -> LiveViewFormat? {
        guard
            let height = PTPCodec.u16(data, at: offset),
            let width = PTPCodec.u16(data, at: offset + 2),
            let frameSize = PTPCodec.u16(data, at: offset + 4),
            let fps = PTPCodec.u16(data, at: offset + 6)
        else { return nil }
        return LiveViewFormat(height: height, width: width, frameSize: frameSize, fps: fps)
    }

    private static func u32(_ data: Data, at offset: Int) -> UInt32? {
        guard let low = PTPCodec.u16(data, at: offset), let high = PTPCodec.u16(data, at: offset + 2) else { return nil }
        return UInt32(low) | UInt32(high) << 16
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
}
