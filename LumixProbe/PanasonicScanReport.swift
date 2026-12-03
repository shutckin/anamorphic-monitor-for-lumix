import Foundation

// Короткий текстовый отчёт о поиске настроек для чата: шапка, изменения, таблица ответивших кодов.
// Размер ограничен (по умолчанию 15 КБ в UTF-8): таблица обрезается первой, изменения — только если их очень много.
enum PanasonicScanReport {

    static let defaultLimit = 15_000

    static func make(previous: PanasonicScanSnapshot?, last: PanasonicScanSnapshot?,
                     sessionEvents: [UInt32: Int], limit: Int = defaultLimit) -> String {
        guard let last else { return "Поиск настроек камеры: снимков ещё нет." }
        var lines = header(previous: previous, last: last, sessionEvents: sessionEvents)
        let diffLines = diffSection(previous: previous, last: last)
        lines += fit(diffLines, budget: limit * 2 / 3 - size(lines), tail: "изменений")
        lines.append("")
        lines.append("== Ответившие коды в последнем снимке ==")
        lines += fit(tableLines(last), budget: limit - size(lines) - 64, tail: "строк")
        return lines.joined(separator: "\n")
    }

    // MARK: - Части отчёта

    private static func header(previous: PanasonicScanSnapshot?, last: PanasonicScanSnapshot,
                               sessionEvents: [UInt32: Int]) -> [String] {
        var lines = ["Anamorphic Monitor: поиск настроек камеры", "Камера: \(last.model)"]
        if let previous { lines.append("Прошлый снимок: " + summary(previous)) }
        lines.append("Последний снимок: " + summary(last))
        lines.append("Отказы в последнем снимке: " + rejections(last))
        let events = sessionEvents.isEmpty ? last.eventGroups : sessionEvents
        lines.append("События 0xC102 (группа × раз): " + eventsText(events))
        lines.append("")
        return lines
    }

    static func summary(_ snapshot: PanasonicScanSnapshot) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "dd.MM.yyyy HH:mm:ss"
        let end = snapshot.reachedEnd ? "" : ", время вышло, часть кодов не проверена"
        return "\(formatter.string(from: snapshot.date)), проверено \(snapshot.checkedCount) из "
            + "\(snapshot.entries.count), OK \(snapshot.okCount), \(Int(snapshot.elapsed.rounded())) с\(end)"
    }

    // «0x2005 × 380, 0x201D × 12, без ответа × 1»
    private static func rejections(_ snapshot: PanasonicScanSnapshot) -> String {
        var counts: [String: Int] = [:]
        for entry in snapshot.entries {
            switch entry.status {
            case .rejected: counts[entry.response.map { String(format: "0x%04X", $0) } ?? "?", default: 0] += 1
            case .timeout: counts["без ответа", default: 0] += 1
            case .empty: counts["пустой OK", default: 0] += 1
            case .skipped: counts["не проверено", default: 0] += 1
            case .ok: break
            }
        }
        guard !counts.isEmpty else { return "нет" }
        return counts.sorted { $0.key < $1.key }.map { "\($0.key) × \($0.value)" }.joined(separator: ", ")
    }

    static func eventsText(_ events: [UInt32: Int]) -> String {
        guard !events.isEmpty else { return "не было" }
        return events.sorted { $0.key < $1.key }
            .map { String(format: "0x%08X × %d", $0.key, $0.value) }
            .joined(separator: ", ")
    }

    private static func diffSection(previous: PanasonicScanSnapshot?, last: PanasonicScanSnapshot) -> [String] {
        guard let previous else { return ["== Изменения ==", "Прошлого снимка нет, сравнивать не с чем."] }
        let changes = PanasonicScanDiff.compare(previous, last)
        let title = "== Изменения: \(changes.count) =="
        guard !changes.isEmpty else { return [title, "Ничего не изменилось."] }
        return [title] + changes.map(PanasonicScanDiff.line)
    }

    // Строка таблицы: код, размер, текущее, сколько допустимых и первые 12.
    static func tableLines(_ snapshot: PanasonicScanSnapshot) -> [String] {
        snapshot.items().values
            .sorted { $0.key < $1.key }
            .map { item in
                let base = PanasonicScanDiff.itemName(item) + " \(item.raw.count) Б"
                if item.current == nil && item.allowed.isEmpty {
                    return base + ": " + PanasonicPropertyCodec.hex(item.raw, limit: 12)
                }
                var text = base + ", тек. " + PanasonicScanDiff.number(item.current, size: item.valueSize)
                if !item.allowed.isEmpty {
                    text += ", n=\(item.allowed.count): "
                        + PanasonicScanDiff.list(item.allowed, size: item.valueSize, limit: 12)
                }
                return text
            }
    }

    // MARK: - Ограничение размера

    static func size(_ lines: [String]) -> Int {
        lines.reduce(0) { $0 + $1.utf8.count + 1 }
    }

    // Берём строки, пока влезают в бюджет; остаток — одной строкой «…ещё N».
    static func fit(_ lines: [String], budget: Int, tail: String) -> [String] {
        var result: [String] = []
        var used = 0
        for (index, line) in lines.enumerated() {
            let cost = line.utf8.count + 1
            if used + cost > budget - 48 {
                result.append("…ещё \(lines.count - index) \(tail) не поместилось")
                return result
            }
            result.append(line)
            used += cost
        }
        return result
    }
}
