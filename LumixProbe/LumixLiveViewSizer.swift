import Foundation

// Размер живой картинки по Wi-Fi. У камеры это настройка «liveviewsize» (код Flow 1.7.0:
// ResCameraSetting.Data.liveviewsize — список {item, subitem}, тот же ключ в шапке кадров RemoteUDPPacketManager).
// Flow её только читает. Мы (с согласия Артема 05.12.2026) перед запуском картинки:
//   1) POST remote/get-setting {"Type":"liveviewsize"} — какие размеры умеет камера (только чтение);
//   2) POST remote/set-setting {"Type":"liveviewsize","Value":<вариант>} — тот же формат, которым Flow
//      меняет другие настройки (u72.e/f). Вариант: выбранный вручную, иначе самый большой, если его можно узнать по названию.
// Настройка живёт в камере; вернуть прежнюю можно той же командой.
final class LumixLiveViewSizer: ObservableObject {

    @Published private(set) var options: [String] = []
    @Published private(set) var selected: String?

    private static let settingType = "liveviewsize"
    private static let savedKey = "wireless.liveViewSize"

    private let http: LumixHTTPClient
    private let log: ProbeLog

    init(http: LumixHTTPClient, log: ProbeLog) {
        self.http = http
        self.log = log
    }

    // Перед запуском потока. next() вызывается всегда, даже если камера не ответила: картинка важнее размера.
    // isCurrent: идёт ли ещё этот запуск; после «Остановить» настройку камере уже не шлём.
    func prepare(isCurrent: @escaping () -> Bool, _ next: @escaping () -> Void) {
        log.add("Wi-Fi: POST /remote/get-setting liveviewsize")
        http.command("remote/get-setting", body: ["Type": Self.settingType]) { [weak self] result in
            guard let self else { return next() }
            switch result {
            case .success(let reply):
                self.handleOptions(reply, isCurrent: isCurrent, then: next)
            case .failure(let error):
                self.log.add("Wi-Fi: get-setting liveviewsize: \(error.logText)")
                next()
            }
        }
    }

    // Ручной выбор: запоминаем. Камере его отправит следующий запуск картинки (LumixLiveStream.changeSize перезапускает её).
    func remember(_ item: String) {
        guard options.contains(item) else { return }
        log.add("Wi-Fi: выбран размер картинки \(item)")
        UserDefaults.standard.set(item, forKey: Self.savedKey)
    }

    // MARK: - Ответы

    private func handleOptions(_ reply: LumixHTTPClient.Reply, isCurrent: () -> Bool, then next: @escaping () -> Void) {
        let raw = Self.field(reply.data, Self.settingType)
        log.add("Wi-Fi: get-setting liveviewsize: код \(reply.code) \(reply.messages), варианты \(Self.describe(raw))")
        let items = Self.items(in: raw)
        options = items
        guard isCurrent() else { return next() }
        guard let target = target(in: items) else {
            log.add("Wi-Fi: размер картинки не меняю: самый большой по названиям не определить")
            return next()
        }
        apply(target, then: next)
    }

    private func target(in items: [String]) -> String? {
        if let saved = UserDefaults.standard.string(forKey: Self.savedKey), items.contains(saved) { return saved }
        return LiveViewSizeRank.largest(of: items)
    }

    private func apply(_ item: String, then next: @escaping () -> Void) {
        log.add("Wi-Fi: POST /remote/set-setting liveviewsize = \(item)")
        http.command("remote/set-setting", body: ["Type": Self.settingType, "Value": item]) { [weak self] result in
            switch result {
            case .success(let reply):
                self?.log.add("Wi-Fi: set-setting liveviewsize: \(reply.summary)")
                if reply.code == 200 { self?.selected = item }
            case .failure(let error):
                self?.log.add("Wi-Fi: set-setting liveviewsize: \(error.logText)")
            }
            next()
        }
    }

    // MARK: - Разбор

    private static func field(_ data: [String: Any], _ name: String) -> Any? {
        data.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    // [{"item": "...", "subitem": [...]}] → названия вариантов. Строки вида ["a", "b"] тоже принимаем.
    static func items(in raw: Any?) -> [String] {
        guard let list = raw as? [Any] else { return [] }
        return list.compactMap { entry in
            if let text = entry as? String { return text }
            guard let object = entry as? [String: Any] else { return nil }
            return field(object, "item") as? String
        }
    }

    // Ответ камеры целиком в журнал (не больше 600 знаков): так видно и названия, и подпункты.
    private static func describe(_ raw: Any?) -> String {
        guard let raw else { return "нет поля" }
        guard JSONSerialization.isValidJSONObject(raw),
              let data = try? JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "\(raw)" }
        return String(text.prefix(600))
    }
}

// Какой вариант крупнее, по названию. Если названия непонятные, честно не выбираем.
enum LiveViewSizeRank {

    static func largest(of items: [String]) -> String? {
        // Камера S1R II (05.12.2026) отдаёт коды «0x00», «0x01». Что из них крупнее, не известно;
        // предполагаем, что больший код, а проверяем по размеру кадра (выбор можно сменить кнопками).
        let codes = items.map(codeValue)
        if !items.isEmpty, codes.allSatisfy({ $0 != nil }) {
            return zip(items, codes).max { ($0.1 ?? 0) < ($1.1 ?? 0) }?.0
        }
        let pixels = items.map(pixelRank)
        if !items.isEmpty, pixels.allSatisfy({ $0 != nil }) {
            return zip(items, pixels).max { ($0.1 ?? 0) < ($1.1 ?? 0) }?.0
        }
        let words = items.map(wordRank)
        if !items.isEmpty, words.allSatisfy({ $0 != nil }) {
            return zip(items, words).max { ($0.1 ?? 0) < ($1.1 ?? 0) }?.0
        }
        return nil
    }

    // «0x01» → 1, «2» → 2; всё остальное не код.
    static func codeValue(_ item: String) -> Int? {
        let text = item.lowercased()
        if text.hasPrefix("0x") { return Int(text.dropFirst(2), radix: 16) }
        return Int(text)
    }

    // Число пикселей: «1920x1080», «FHD», «HD», «VGA», «1080p».
    static func pixelRank(_ item: String) -> Int? {
        let text = item.lowercased()
        let numbers = text.split { !$0.isNumber }.compactMap { Int($0) }.filter { $0 >= 240 }
        if numbers.count >= 2 { return numbers[0] * numbers[1] }
        if text.contains("4k") || text.contains("uhd") { return 3840 * 2160 }
        if text.contains("fhd") || text.contains("full") { return 1920 * 1080 }
        if text.contains("qvga") { return 320 * 240 }
        if text.contains("vga") { return 640 * 480 }
        // «qHD» бывает и 960×540, и 2560×1440: не угадываем.
        if text.contains("qhd") { return nil }
        if text.contains("hd") { return 1280 * 720 }
        if let height = numbers.first { return height * height * 16 / 9 }
        return nil
    }

    // Порядок по словам: «low» < «standard» < «high».
    static func wordRank(_ item: String) -> Int? {
        let text = item.lowercased()
        if ["high", "large", "fine", "max"].contains(where: text.contains) { return 3 }
        if ["middle", "medium", "standard", "normal", "std"].contains(where: text.contains) { return 2 }
        if ["low", "small", "eco", "min"].contains(where: text.contains) { return 1 }
        return nil
    }
}
