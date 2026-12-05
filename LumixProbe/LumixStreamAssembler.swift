import Foundation

// Беспроводное подключение, шаг (в): сборка кадров из пакетов потока камеры.
// Повторяет разбор LUMIX Flow 1.7.0 (классы g03 = шапка пакета, j03 = склейка, UDPClient = номер кадра).
// Каждое DTLS-сообщение = один пакет:
//   [шапка 32 байта, 36 если версия формата ≥ 1.5][шапка кадра extra байт][кусок данных кадра]
// Шапка пакета (big-endian): 0–1 длина пакета; 2–3 версия (little-endian, /100); 8 признак «кадр из нескольких частей»;
// 18–21 (или 18–25) номер кадра; дальше 4 байта размер всего кадра (-1 = не известен), 4 байта смещение куска, 2 байта extra.
// В начале шапки кадра 2 байта типа: 16 = живая картинка. Данные живой картинки = обычный JPEG.
struct LumixStreamAssembler {

    struct Header: Equatable {
        let packetLength: Int
        let version: Double
        let isMultiPart: Bool
        let frameID: UInt64
        let totalSize: Int      // -1, если не известен
        let offset: Int
        let extra: Int
        let headerSize: Int
        let frameType: UInt16

        var dataStart: Int { headerSize + extra }
        var dataLength: Int { max(0, packetLength - dataStart) }
    }

    enum Part: Equatable { case whole, head, body, tail }

    struct Stats: Equatable {
        var packets = 0
        var frames = 0
        var broken = 0
        var otherTypes = 0
        // Смещение куска не совпало с уже собранной длиной. Flow смещение не проверяет; считаем, чтобы понять формат.
        var offsetMismatches = 0
    }

    static let liveViewType: UInt16 = 16
    private static let maxPartials = 8
    private static let maxFrameSize = 8 * 1024 * 1024

    private(set) var stats = Stats()
    private var partials: [UInt64: [UInt8]] = [:]
    private var partialTargets: [UInt64: Int] = [:]

    // MARK: - Шапка

    static func header(_ packet: [UInt8]) -> Header? {
        guard packet.count >= 34 else { return nil }
        let version = Double(UInt16(packet[2]) | UInt16(packet[3]) << 8) / 100
        let wide = version >= 1.5
        let headerSize = wide ? 36 : 32
        guard packet.count >= headerSize + 2 else { return nil }
        var position = 18
        let idBytes = wide ? 8 : 4
        let frameID = packet[position..<position + idBytes].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        position += idBytes
        let total = Int(Int32(bitPattern: be32(packet, position)))
        let offset = Int(Int32(bitPattern: be32(packet, position + 4)))
        let extra = Int(be16(packet, position + 8))
        let length = Int(be16(packet, 0))
        guard length <= packet.count, length >= headerSize else { return nil }
        return Header(packetLength: length, version: version, isMultiPart: packet[8] != 0, frameID: frameID,
                      totalSize: total, offset: offset, extra: extra, headerSize: headerSize,
                      frameType: be16(packet, headerSize))
    }

    // Как g03.a(): какая это часть кадра.
    static func part(of header: Header) -> Part {
        if !header.isMultiPart {
            return header.totalSize == -1 || header.dataLength >= header.totalSize ? .whole : .tail
        }
        return header.offset == 0 ? .head : .body
    }

    // MARK: - Склейка

    // Возвращает готовый кадр (байты JPEG), когда он собран целиком.
    mutating func consume(_ packet: [UInt8]) -> [UInt8]? {
        stats.packets += 1
        guard let header = Self.header(packet), header.dataStart <= header.packetLength else {
            stats.broken += 1
            return nil
        }
        guard header.frameType == Self.liveViewType else {
            stats.otherTypes += 1
            return nil
        }
        let data = packet[header.dataStart..<header.packetLength]
        switch Self.part(of: header) {
        case .whole:
            stats.frames += 1
            return Array(data)
        case .head:
            guard header.totalSize > 0, header.totalSize <= Self.maxFrameSize else { stats.broken += 1; return nil }
            dropOldPartials()
            partials[header.frameID] = []
            partialTargets[header.frameID] = header.totalSize
            return append(data, offset: header.offset, to: header.frameID, isTail: false)
        case .body:
            return append(data, offset: header.offset, to: header.frameID, isTail: false)
        case .tail:
            return append(data, offset: header.offset, to: header.frameID, isTail: true)
        }
    }

    private mutating func append(_ data: ArraySlice<UInt8>, offset: Int, to id: UInt64, isTail: Bool) -> [UInt8]? {
        guard let filled = partials[id]?.count, let target = partialTargets[id] else {
            // Начало кадра потерялось: Flow такой кадр тоже выбрасывает.
            if isTail { stats.broken += 1 }
            return nil
        }
        if offset != filled { stats.offsetMismatches += 1 }
        // Дописываем на месте, без копии всего кадра.
        partials[id]?.append(contentsOf: data.prefix(target - filled))
        let count = partials[id]?.count ?? 0
        if count >= target {
            stats.frames += 1
            partialTargets[id] = nil
            return partials.removeValue(forKey: id)
        }
        if isTail {
            // Последний кусок пришёл, а кадр не полный: где-то в середине потеря.
            finish(id)
            stats.broken += 1
        }
        return nil
    }

    private mutating func finish(_ id: UInt64) {
        partials[id] = nil
        partialTargets[id] = nil
    }

    // Недособранные кадры не копятся: старые выбрасываем.
    private mutating func dropOldPartials() {
        while partials.count >= Self.maxPartials, let oldest = partials.keys.min() {
            finish(oldest)
            stats.broken += 1
        }
    }

    // MARK: - JPEG

    // Начало JPEG (FF D8). Если данные начинаются не с него, ищем в первых 4 КБ: так видно, верно ли понята шапка кадра.
    static func jpegStart(in frame: [UInt8]) -> Int? {
        let limit = min(frame.count - 1, 4096)
        guard limit > 0 else { return nil }
        return (0..<limit).first { frame[$0] == 0xFF && frame[$0 + 1] == 0xD8 }
    }

    // MARK: - Байты

    private static func be16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) << 8 | UInt16(b[i + 1]) }

    private static func be32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
    }
}
