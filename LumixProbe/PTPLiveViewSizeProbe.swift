import Foundation

// Проба размеров живой картинки по кабелю (согласие Артема 05.12.2026).
// Камера S1R II предлагает по PTP самое большее 1280×960; Flow берёт то же. Проверяем то, что никто не пробовал:
//   1) размеры не из списка камеры (1920×1080, 1920×1440);
//   2) тот же 1280×960 с увеличенным третьим полем записи формата (возможно, предел объёма кадра, то есть качество JPEG).
// Для каждого варианта: перезапуск живой картинки с этим форматом, 4 с кадров, в журнал ответ камеры, размер кадра
// и средний объём JPEG. В конце обычный формат возвращается. Отказ камеры безвреден: она отвечает кодом ошибки.
final class PTPLiveViewSizeProbe: ObservableObject {

    @Published private(set) var isRunning = false
    @Published private(set) var status = String(localized: "Не запускалась")
    @Published private(set) var results: [String] = []

    // Перезапуск + до 4 попыток выбора формата занимают до ~2,5 с, кадры считаем оставшееся время.
    private static let measureSeconds: TimeInterval = 6

    private let live: PTPLiveView
    private let log: ProbeLog
    // Меняется при каждом запуске и отмене: отложенные шаги старой пробы ничего не делают.
    private var token = 0

    init(live: PTPLiveView, log: ProbeLog) {
        self.live = live
        self.log = log
    }

    func run() {
        guard !isRunning else { return }
        guard live.isRunning, let base = Self.largest(live.formats) else {
            status = String(localized: "Сначала дождитесь картинки по кабелю")
            return
        }
        token += 1
        isRunning = true
        results = []
        let candidates = Self.candidates(from: base)
        log.add("Проба размеров: обычный формат \(base.logText), вариантов \(candidates.count)")
        step(candidates, index: 0, token: token)
    }

    func cancel() {
        guard isRunning else { return }
        log.add("Проба размеров: остановлена, возвращаю обычный формат")
        finish(String(localized: "Остановлено, обычный размер возвращён"))
    }

    // MARK: - Шаги

    private func step(_ candidates: [LiveViewFormat], index: Int, token: Int) {
        guard token == self.token, isRunning else { return }
        guard index < candidates.count else {
            log.add("Проба размеров: готово, возвращаю обычный формат")
            finish(String(localized: "Готово, обычный размер возвращён"))
            return
        }
        let format = candidates[index]
        status = String(localized: "Вариант \(index + 1) из \(candidates.count): \(format.label)")
        live.restart(with: format)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.measureSeconds) { [weak self] in
            guard let self, token == self.token, self.isRunning else { return }
            self.record(format)
            self.step(candidates, index: index + 1, token: token)
        }
    }

    private func record(_ format: LiveViewFormat) {
        let answer = live.lastApplyCode.map { String(format: "0x%04X", $0) } ?? "нет"
        let verdict: String
        switch live.lastApplyCode {
        case nil: verdict = "камера не ответила за \(Int(Self.measureSeconds)) с"
        case 0x2001: verdict = "камера согласилась"
        default: verdict = "камера отказала"
        }
        let average = live.jpegFrames > 0 ? live.jpegBytesTotal / live.jpegFrames / 1024 : 0
        let line = "\(format.logText) → \(verdict) (\(answer)), кадр \(live.frameSize), "
            + "JPEG в среднем \(average) КБ за \(live.jpegFrames) кадров"
        log.add("Проба размеров: \(line)")
        results.append(line)
    }

    private func finish(_ text: String) {
        token += 1
        isRunning = false
        status = text
        live.restart(with: nil)
    }

    // MARK: - Варианты

    private static func largest(_ list: [LiveViewFormat]) -> LiveViewFormat? {
        list.max { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }
    }

    // Третье поле масштабируем вместе с площадью кадра (если это предел объёма, крупному кадру нужно больше).
    static func candidates(from base: LiveViewFormat) -> [LiveViewFormat] {
        let baseArea = Double(base.width) * Double(base.height)
        func make(_ width: UInt16, _ height: UInt16, sizeFactor: Double) -> LiveViewFormat {
            let scaled = (Double(base.frameSize) * sizeFactor).rounded()
            let frameSize = UInt16(min(max(scaled, 0), Double(UInt16.max)))
            return LiveViewFormat(height: height, width: width, frameSize: frameSize, fps: base.fps)
        }
        let fullHD = Double(1920 * 1080) / baseArea
        let big43 = Double(1920 * 1440) / baseArea
        return [
            make(base.width, base.height, sizeFactor: 2),
            make(base.width, base.height, sizeFactor: 4),
            make(1920, 1080, sizeFactor: 1),
            make(1920, 1080, sizeFactor: fullHD),
            make(1920, 1440, sizeFactor: big43)
        ]
    }
}
