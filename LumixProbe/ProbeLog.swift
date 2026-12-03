import Foundation
import UIKit

// Журнал проверки. Всё, что приложение узнало о камере, пишется сюда,
// чтобы потом одной кнопкой скопировать отчёт и прислать его в чат.
final class ProbeLog: ObservableObject {
    @Published private(set) var lines: [String] = []

    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    // Можно вызывать с любого потока: запись всегда уходит в главный поток.
    func add(_ message: String) {
        let stamped = "\(formatter.string(from: Date()))  \(message)"
        if Thread.isMainThread {
            lines.append(stamped)
        } else {
            DispatchQueue.main.async { self.lines.append(stamped) }
        }
    }

    var report: String {
        let device = UIDevice.current
        let header = [
            "Anamorphic Monitor, отчёт диагностики",
            "Устройство: \(device.model), \(device.systemName) \(device.systemVersion)",
            "—"
        ]
        return (header + lines).joined(separator: "\n")
    }

    func copyReport() {
        UIPasteboard.general.string = report
    }
}
