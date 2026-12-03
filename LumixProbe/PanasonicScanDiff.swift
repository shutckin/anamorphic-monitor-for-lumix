import Foundation

// Сравнение двух снимков: какие значения поменялись, какие коды появились или пропали.
// Чистая логика, проверяется отдельным тестом без камеры.

struct PanasonicScanChange: Equatable {
    enum Kind: Equatable {
        case changed
        case appeared
        case disappeared
    }

    let kind: Kind
    let old: PanasonicScanItem?
    let new: PanasonicScanItem?
    let item: PanasonicScanItem     // новое значение, а для пропавшего — старое

    static func changed(_ old: PanasonicScanItem, _ new: PanasonicScanItem) -> Self {
        Self(kind: .changed, old: old, new: new, item: new)
    }

    static func appeared(_ new: PanasonicScanItem) -> Self {
        Self(kind: .appeared, old: nil, new: new, item: new)
    }

    static func disappeared(_ old: PanasonicScanItem) -> Self {
        Self(kind: .disappeared, old: old, new: nil, item: old)
    }
}

enum PanasonicScanDiff {

    static func compare(_ old: PanasonicScanSnapshot, _ new: PanasonicScanSnapshot) -> [PanasonicScanChange] {
        let oldItems = old.items()
        let newItems = new.items()
        // Сравниваем только запросы, на которые оба снимка получили внятный ответ:
        // непроверенный код не должен выглядеть как «пропавший».
        let comparable = old.decidedRequests.intersection(new.decidedRequests)
        func isComparable(_ item: PanasonicScanItem) -> Bool {
            comparable.contains(String(format: "%04X/%08X", item.op, item.group))
        }
        var changes: [PanasonicScanChange] = []
        for key in Set(oldItems.keys).union(newItems.keys).sorted() {
            let before = oldItems[key]
            let after = newItems[key]
            guard let any = after ?? before, isComparable(any) else { continue }
            switch (before, after) {
            case let (before?, after?):
                if differs(before, after) { changes.append(.changed(before, after)) }
            case let (nil, after?):
                changes.append(.appeared(after))
            case let (before?, nil):
                changes.append(.disappeared(before))
            default:
                break
            }
        }
        return changes
    }

    static func differs(_ a: PanasonicScanItem, _ b: PanasonicScanItem) -> Bool {
        a.current != b.current || a.allowed != b.allowed || a.raw != b.raw
    }

    // Участки, где сырые байты различаются: смещение и байты до/после (не больше limit участков).
    static func changedRanges(_ a: Data, _ b: Data, limit: Int = 3) -> [(offset: Int, old: Data, new: Data)] {
        let left = [UInt8](a)
        let right = [UInt8](b)
        let common = min(left.count, right.count)
        var ranges: [(Int, Data, Data)] = []
        var index = 0
        while index < common, ranges.count < limit {
            guard left[index] != right[index] else { index += 1; continue }
            let start = index
            while index < common, left[index] != right[index], index - start < 8 { index += 1 }
            ranges.append((start, Data(left[start..<index]), Data(right[start..<index])))
        }
        if left.count != right.count, ranges.count < limit {
            ranges.append((common, Data(left[common...].prefix(8)), Data(right[common...].prefix(8))))
        }
        return ranges
    }
}

// MARK: - Текст для человека

extension PanasonicScanDiff {

    private typealias Codec = PanasonicPropertyCodec

    static func line(_ change: PanasonicScanChange) -> String {
        let item = change.item
        let name = itemName(item)
        switch change.kind {
        case .appeared:
            return "+ \(name): появилось, \(valueText(item))"
        case .disappeared:
            return "- \(name): пропало, было \(valueText(item))"
        case .changed:
            guard let old = change.old, let new = change.new else { return name }
            return "* \(name): " + changeDetails(old, new).joined(separator: "; ")
        }
    }

    static func itemName(_ item: PanasonicScanItem) -> String {
        let op = String(format: "%04X", item.op)
        if item.code == item.group { return String(format: "0x%08X [%@]", item.code, op) }
        return String(format: "0x%08X [%@ гр. 0x%08X]", item.code, op, item.group)
    }

    private static func changeDetails(_ old: PanasonicScanItem, _ new: PanasonicScanItem) -> [String] {
        var parts: [String] = []
        if old.current != new.current {
            parts.append("текущее \(number(old.current, size: old.valueSize)) → \(number(new.current, size: new.valueSize))")
        }
        if old.allowed != new.allowed {
            let removed = old.allowed.filter { !new.allowed.contains($0) }
            let added = new.allowed.filter { !old.allowed.contains($0) }
            var text = "список \(old.allowed.count) → \(new.allowed.count)"
            if !removed.isEmpty { text += ", убрано: " + list(removed, size: old.valueSize, limit: 12) }
            if !added.isEmpty { text += ", добавлено: " + list(added, size: new.valueSize, limit: 12) }
            parts.append(text)
        }
        if parts.isEmpty || (old.current == nil && new.current == nil) {
            let ranges = changedRanges(old.raw, new.raw).map { range in
                String(format: "@0x%X: ", range.offset) + hexOrDash(range.old) + " → " + hexOrDash(range.new)
            }
            let lengths = old.raw.count == new.raw.count ? "" : " (длина \(old.raw.count) → \(new.raw.count))"
            parts.append("байты" + lengths + ": " + ranges.joined(separator: ", "))
        }
        return parts
    }

    static func valueText(_ item: PanasonicScanItem) -> String {
        if item.current == nil && item.allowed.isEmpty {
            return "\(item.raw.count) Б: \(hexOrDash(item.raw.prefix(16)))"
        }
        var text = "текущее \(number(item.current, size: item.valueSize))"
        if !item.allowed.isEmpty { text += ", допустимо \(item.allowed.count): " + list(item.allowed, size: item.valueSize, limit: 12) }
        return text
    }

    // «0x0019 (25)»: шестнадцатеричное и десятичное.
    static func number(_ value: UInt32?, size: Int?) -> String {
        guard let value else { return "?" }
        let digits = (size ?? 4) * 2
        return String(format: "0x%0\(digits)X", value) + " (\(value))"
    }

    // Короткий список: шестнадцатеричные значения, после limit — «…ещё N».
    static func list(_ values: [UInt32], size: Int?, limit: Int) -> String {
        let digits = (size ?? 4) * 2
        let shown = values.prefix(limit).map { String(format: "%0\(digits)X", $0) }
        let rest = values.count > limit ? " …ещё \(values.count - limit)" : ""
        return shown.joined(separator: " ") + rest
    }

    private static func hexOrDash(_ data: Data) -> String {
        data.isEmpty ? "нет" : Codec.hex(data, limit: 16)
    }
}
