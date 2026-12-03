import Foundation

// Текст наблюдения для копирования в чат: заголовок, шаги по номерам, в конце текущие записи группы видео
// 0x06000010 и таблица форматов 0x0600001A целиком (для расшифровки). Не больше 12 КБ.
enum PanasonicWatchReport {

    static let maxBytes = 12_000
    static let maxLinesPerStep = 16
    static let maxTableBytes = 2048

    struct Input {
        let camera: String
        let started: Date?
        let now: Date
        let groups: Int
        let steps: [PanasonicWatchStep]
        let movieRecords: PanasonicWatchItems?
        let muted: [String]
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "dd.MM.yyyy HH:mm:ss"
        return formatter
    }()

    static func make(_ input: Input) -> String {
        let head = header(input).joined(separator: "\n")
        let tail = tableSection(input.movieRecords).joined(separator: "\n")
        let budget = maxBytes - head.utf8.count - tail.utf8.count - 200
        let body = stepsSection(input.steps, budget: budget).joined(separator: "\n")
        return [head, body, tail].joined(separator: "\n")
    }

    // «Шаг 3, 12:00:01: 0x06000071: 0 → 1 (список 0, 1)», при нескольких кодах каждый своей строкой.
    static func stepLines(_ step: PanasonicWatchStep) -> [String] {
        let head = "Шаг \(step.number), \(timeFormatter.string(from: step.date))"
        let texts = step.changes.map(\.text)
        var lines: [String]
        if texts.count == 1 {
            lines = [head + ": " + texts[0]]
        } else {
            lines = [head + ":"] + texts.prefix(maxLinesPerStep).map { "  " + $0 }
            if texts.count > maxLinesPerStep { lines.append("  …ещё \(texts.count - maxLinesPerStep)") }
        }
        lines.append(step.events.isEmpty ? "  без события камеры" : "  события: " + step.events.joined(separator: ", "))
        return lines
    }

    // Строка для общего журнала: новый шаг целиком или дополнение к открытому.
    static func logText(_ added: PanasonicWatchJournal.Added, steps: [PanasonicWatchStep]) -> String {
        if added.isNew, let step = steps.last(where: { $0.number == added.number }) {
            return stepLines(step).joined(separator: "\n")
        }
        return "шаг \(added.number), дополнение:\n  " + added.changes.map(\.text).joined(separator: "\n  ")
    }

    // MARK: - Части

    private static func header(_ input: Input) -> [String] {
        let checklist = PanasonicWatchChecklist.items.enumerated().map { "\($0.offset + 1)) \($0.element)" }
        var lines = [
            "Anamorphic Monitor: наблюдение за настройками",
            "Камера: \(input.camera)",
            "Начало: \(input.started.map(dateFormatter.string) ?? "нет"), копия: \(dateFormatter.string(from: input.now))",
            "Групп под наблюдением: \(input.groups), шагов: \(input.steps.count)",
            "Порядок по списку: " + checklist.joined(separator: "; ")
        ]
        if !input.muted.isEmpty {
            lines.append("Не учитывались (меняются сами): " + input.muted.joined(separator: ", "))
        }
        lines.append("== Шаги")
        return lines
    }

    // Шаги с начала; что не влезло в размер, честно отмечаем (полный список есть в отчёте диагностики).
    private static func stepsSection(_ steps: [PanasonicWatchStep], budget: Int) -> [String] {
        guard !steps.isEmpty else { return ["Изменений пока не записано"] }
        var lines: [String] = []
        var used = 0
        for (index, step) in steps.enumerated() {
            let block = stepLines(step)
            let size = block.reduce(0) { $0 + $1.utf8.count + 1 }
            guard used + size <= budget else {
                // Шаг, который не влез целиком, обрезаем по строкам, а не выбрасываем.
                for line in block where used + line.utf8.count + 1 <= budget {
                    lines.append(line)
                    used += line.utf8.count + 1
                }
                lines.append("…не поместилось, шаги с \(index + 1) по \(steps.count) целиком есть в отчёте диагностики")
                break
            }
            lines += block
            used += size
        }
        return lines
    }

    private static func tableSection(_ items: PanasonicWatchItems?) -> [String] {
        guard let items, !items.isEmpty else { return ["== Группа 0x06000010 через 9408: не прочитана"] }
        var lines = ["== Сейчас: группа 0x06000010 через 9408"]
        for item in items.values.sorted(by: { $0.code < $1.code }) {
            if item.code == PanasonicWatchPlan.movieTable {
                lines.append(String(format: "0x%08X = %d Б:", item.code, item.raw.count))
                lines += hexLines(item.raw.prefix(maxTableBytes))
            } else {
                lines.append(String(format: "0x%08X = ", item.code) + PanasonicWatchDiff.valueText(item))
            }
        }
        return lines
    }

    // По 32 байта в строке, с адресом в начале.
    private static func hexLines(_ data: Data) -> [String] {
        let bytes = [UInt8](data)
        return stride(from: 0, to: bytes.count, by: 32).map { start in
            let row = bytes[start..<min(start + 32, bytes.count)].map { String(format: "%02X", $0) }
            return String(format: "%04X: ", start) + row.joined(separator: " ")
        }
    }
}
