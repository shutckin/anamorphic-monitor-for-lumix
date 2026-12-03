import CoreGraphics
import Foundation

// Гистограмма по 64 корзинам, значения нормированы 0…1 (максимум = 1).
struct HistogramData: Equatable {
    let luma: [Float]
    let red: [Float]
    let green: [Float]
    let blue: [Float]
}

// Анализатор кадров: получает кадры на фоновой очереди, сам ограничивает частоту (~5 раз в секунду)
// и публикует результат в главном потоке. Считает только то, что включено.
//
// Модель потоков:
// - consume() вызывается на очереди декодирования и сразу возвращается, если скопы выключены,
//   с прошлого анализа прошло меньше 0,2 с или прошлый анализ ещё идёт (кадр просто пропускается);
// - сам расчёт идёт на собственной последовательной очереди с приоритетом utility;
// - флаги, «занят» и время последнего запуска защищены одним замком;
// - результат публикуется в главном потоке, с повторной проверкой флагов.
final class FrameAnalyzer: ObservableObject {
    @Published private(set) var histogram: HistogramData?
    @Published private(set) var waveform: CGImage?

    // Включаются интерфейсом (главный поток). Чтение — на фоновых очередях, поэтому через замок.
    var isHistogramEnabled: Bool {
        get { withLock { state.histogram } }
        set {
            withLock { state.histogram = newValue }
            if !newValue { clearOnMain(histogram: true, waveform: false) }
        }
    }

    var isWaveformEnabled: Bool {
        get { withLock { state.waveform } }
        set {
            withLock { state.waveform = newValue }
            if !newValue { clearOnMain(histogram: false, waveform: true) }
        }
    }

    // Минимальный интервал между анализами, секунды.
    static let minInterval: TimeInterval = 0.2

    private struct State {
        var histogram = false
        var waveform = false
        var isBusy = false
        var lastStart: TimeInterval = -.infinity
    }

    // Что считать в этом проходе (снимок флагов на момент запуска).
    private struct Job {
        let histogram: Bool
        let waveform: Bool
    }

    private var state = State()
    private let lock = NSLock()
    private let workQueue = DispatchQueue(label: "lumix.frame-analyzer", qos: .utility)

    // Вызывается на фоновой очереди декодирования для каждого кадра.
    func consume(_ image: CGImage) {
        guard let job = reserveJob() else { return }
        workQueue.async { [weak self] in
            self?.run(job, on: image)
        }
    }

    // MARK: - Расписание

    // Решает, брать ли кадр; если да — ставит «занят» и запоминает время.
    private func reserveJob() -> Job? {
        let now = ProcessInfo.processInfo.systemUptime
        return withLock { () -> Job? in
            guard state.histogram || state.waveform,
                  !state.isBusy,
                  now - state.lastStart >= Self.minInterval else { return nil }
            state.isBusy = true
            state.lastStart = now
            return Job(histogram: state.histogram, waveform: state.waveform)
        }
    }

    // Расчёт на рабочей очереди. «Занят» снимается в любом случае, даже при ошибке уменьшения.
    private func run(_ job: Job, on image: CGImage) {
        defer { withLock { state.isBusy = false } }
        guard let pixels = ScopeMath.downscale(image) else { return }
        let histogram = job.histogram ? ScopeMath.histogram(pixels) : nil
        let waveform = job.waveform ? ScopeMath.waveform(pixels) : nil
        DispatchQueue.main.async { [weak self] in
            self?.publish(histogram: histogram, waveform: waveform)
        }
    }

    // MARK: - Публикация (главный поток)

    // Флаги перечитываются: если скоп выключили, пока шёл расчёт, старый результат не возвращается.
    private func publish(histogram newHistogram: HistogramData?, waveform newWaveform: CGImage?) {
        let flags = withLock { (state.histogram, state.waveform) }
        if !flags.0 {
            if histogram != nil { histogram = nil }
        } else if let newHistogram, newHistogram != histogram {
            histogram = newHistogram
        }
        if !flags.1 {
            if waveform != nil { waveform = nil }
        } else if let newWaveform {
            waveform = newWaveform
        }
    }

    // Очистка всегда асинхронно: флаг могут выставить во время обновления SwiftUI.
    private func clearOnMain(histogram clearHistogram: Bool, waveform clearWaveform: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if clearHistogram, !self.isHistogramEnabled, self.histogram != nil { self.histogram = nil }
            if clearWaveform, !self.isWaveformEnabled, self.waveform != nil { self.waveform = nil }
        }
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
