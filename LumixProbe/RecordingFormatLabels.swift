import Foundation

// Подписи настроек записи для человека: тип файла и частота кадров текущего формата.
// Показываем только то, что опознано на камере; неизвестное не выдумываем, а прячем.
extension RecordingFormatCodec {

    // MARK: - Тип файла (0x06000014)

    // Подтверждено на S1R II: 7 MP4 Lite, 3 MOV. Другие номера (камера сообщала 2 и 6) не опознаны.
    static let knownFileTypes: [UInt32] = [7, 3]

    static func fileTypeLabel(_ raw: UInt32) -> String? {
        switch raw {
        case 7: return "MP4 Lite"
        case 3: return "MOV"
        default: return nil
        }
    }

    // MARK: - Частота кадров (строка таблицы форматов)

    // 2500 → «25p», 2398 → «23.98p», 11988 → «119.88p». Дробная часть только у нецелых частот.
    static func fpsLabel(_ fps100: UInt32) -> String? {
        guard fps100 > 0 else { return nil }
        if fps100 % 100 == 0 { return "\(fps100 / 100)p" }
        return String(format: "%d.%02dp", fps100 / 100, fps100 % 100)
    }

    // MARK: - Верхняя строка

    // «MP4 Lite · 25p». withFileType = false — короткий вариант для узкого экрана: «25p»,
    // а если частота неизвестна, тип файла (иначе пропала бы кнопка, открывающая панель «Запись»).
    // Неопознанный тип файла не показываем.
    static func summary(_ snapshot: RecordingSnapshot, withFileType: Bool = true) -> String? {
        let type = snapshot.fileType.flatMap(fileTypeLabel)
        let fps = snapshot.currentRow.flatMap { fpsLabel($0.fps100) }
        let parts = withFileType ? [type, fps].compactMap { $0 } : [fps ?? type].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: - Журнал

    // Таблица целиком: заголовок и по строке на запись таблицы.
    static func tableLog(_ body: Data) -> String {
        let bytes = [UInt8](body)
        var lines = ["Запись: таблица форматов 0x0600001A, \(bytes.count) байт, строк \(rows(in: body))"]
        if bytes.count >= 4 { lines.append("  заголовок: " + hex(bytes[0..<4])) }
        var offset = 4
        while offset + rowSize <= bytes.count {
            lines.append(String(format: "  %04X: ", offset) + hex(bytes[offset..<(offset + rowSize)]))
            offset += rowSize
        }
        if offset < bytes.count { lines.append("  хвост: " + hex(bytes[offset...])) }
        return lines.joined(separator: "\n")
    }

    private static func rows(in body: Data) -> String {
        PanasonicPropertyCodec.u16(body, 0).map(String.init) ?? "?"
    }

    private static func hex(_ bytes: ArraySlice<UInt8>) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    static func deduplicated(_ raws: [UInt32]) -> [UInt32] {
        var seen = Set<UInt32>()
        return raws.filter { seen.insert($0).inserted }
    }
}
