import Foundation

// Полный разбор ответа 0x9108 ListProperty. Сверено на ответах реальной DC-S9 (фикстура tethr).
// Ответ на код группы (…10, …20 и т.д.) содержит описания ВСЕХ подсвойств группы:
//   заголовок группы: код(4) 0x14(4) + 20 байт [0x14, 0x00010001, 0, число подсвойств, общая длина]
//   подсвойство:      код(4) 0x14(4) + 20 байт [0x14, 0x00010001, 0, 1, длина тела], затем тело
//   тело — один или несколько блоков: метка(4) длина(4) + блок
//   блок: [0, 0x00010001, 0, 1] тип данных(4) форма(4) текущее значение, количество(4), значения
// Тип данных как в стандарте PTP: 2 = u8, 4 = u16, 6 = u32. Форма 2 = список допустимых значений.

struct PanasonicSubProperty: Codable, Equatable {
    let code: UInt32
    let dataType: UInt32?
    let form: UInt32?
    let current: UInt32?
    let allowed: [UInt32]
    let blockCount: Int
    let body: Data              // сырое тело подсвойства, для побайтового сравнения
}

enum PanasonicDescriptorTree {

    private typealias Codec = PanasonicPropertyCodec

    // nil — ответ не похож на дерево описаний (тогда сравниваем только сырые байты).
    static func parse(_ raw: Data) -> [PanasonicSubProperty]? {
        let data = Data(Codec.payload(raw))
        guard let headerSize = Codec.u32(data, 4), headerSize >= 20, headerSize < 256,
              let declared = Codec.u32(data, 8 + 12)
        else { return nil }
        var result: [PanasonicSubProperty] = []
        var offset = 8 + Int(headerSize)
        while result.count < Int(min(declared, 4096)), let entry = subProperty(data, at: offset) {
            result.append(entry.property)
            offset = entry.next
        }
        return result.isEmpty ? nil : result
    }

    // Одно подсвойство начиная со смещения; nil — дальше данных нет или они битые.
    private static func subProperty(_ data: Data, at offset: Int) -> (property: PanasonicSubProperty, next: Int)? {
        guard let code = Codec.u32(data, offset),
              let entryHeader = Codec.u32(data, offset + 4), entryHeader >= 4, entryHeader < 256,
              let bodyLength = Codec.u32(data, offset + 4 + Int(entryHeader))
        else { return nil }
        let bodyStart = offset + 8 + Int(entryHeader)
        let bodyEnd = bodyStart + Int(bodyLength)
        guard bodyLength < 1_000_000, bodyEnd <= data.count else { return nil }
        let body = data.subdata(in: bodyStart..<bodyEnd)
        let blocks = splitBlocks(body)
        let first = blocks.first.flatMap(parseBlock)
        let property = PanasonicSubProperty(
            code: code, dataType: first?.dataType, form: first?.form, current: first?.current,
            allowed: first?.allowed ?? [], blockCount: blocks.count, body: body)
        return (property, bodyEnd)
    }

    // Тело делится на блоки «метка(4) длина(4) данные». Битый хвост отбрасываем.
    private static func splitBlocks(_ body: Data) -> [Data] {
        var blocks: [Data] = []
        var offset = 0
        while let length = Codec.u32(body, offset + 4) {
            let start = offset + 8
            let end = start + Int(length)
            guard length < 1_000_000, end <= body.count else { break }
            blocks.append(body.subdata(in: start..<end))
            offset = end
        }
        return blocks
    }

    private struct Block {
        let dataType: UInt32
        let form: UInt32
        let current: UInt32?
        let allowed: [UInt32]
    }

    private static func parseBlock(_ block: Data) -> Block? {
        guard let dataType = Codec.u32(block, 16), let form = Codec.u32(block, 20) else { return nil }
        guard let size = valueSize(dataType) else {
            return Block(dataType: dataType, form: form, current: nil, allowed: [])
        }
        let current = value(block, 24, size: size)
        let countOffset = 24 + size
        guard form == 2, let declared = Codec.u32(block, countOffset) else {
            return Block(dataType: dataType, form: form, current: current, allowed: [])
        }
        let listStart = countOffset + 4
        let fits = max(0, (block.count - listStart) / size)
        let count = min(Int(declared), fits)
        let allowed = (0..<count).compactMap { value(block, listStart + $0 * size, size: size) }
        return Block(dataType: dataType, form: form, current: current, allowed: allowed)
    }

    // Размер значения по типу данных PTP; 8-байтовые и строки не разбираем.
    static func valueSize(_ dataType: UInt32) -> Int? {
        switch dataType {
        case 1, 2: return 1
        case 3, 4: return 2
        case 5, 6: return 4
        default: return nil
        }
    }

    private static func value(_ data: Data, _ offset: Int, size: Int) -> UInt32? {
        switch size {
        case 1: return offset >= 0 && offset < data.count ? UInt32(data[data.startIndex + offset]) : nil
        case 2: return Codec.u16(data, offset).map(UInt32.init)
        default: return Codec.u32(data, offset)
        }
    }
}
