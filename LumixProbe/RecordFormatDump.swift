import Foundation
import ImageCaptureCore
import UIKit

// Полный снимок настроек видео для расшифровки: формат записи (0x06000013), его таблица (0x0600001A),
// группа 0x06000030. Только чтение. Текст целиком копируется, чтобы прислать его в чат.
final class RecordFormatDump: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var copied = false

    // Что читаем: команда и параметр. Записи в камеру здесь нет.
    private static let requests: [(code: UInt16, param: UInt32)] = [
        (0x9408, 0x0600_0010),
        (0x9108, 0x0600_0010),
        (0x9108, 0x0600_0013),
        (0x9108, 0x0600_0019),
        (0x9108, 0x0600_001A),
        (0x9108, 0x0600_0030),
        (0x9108, 0x0600_0070),   // эта группа менялась, когда настройку меняли в меню камеры
        (0x9108, 0x0200_01D0),   // и эта: возможно, стабилизация
        (0x9414, 0x1200_0010)
    ]

    func run(queue: PTPCommandQueue, camera: ICCameraDevice?, model: String, note: String, log: ProbeLog) {
        guard !isRunning, let camera else { return }
        isRunning = true
        copied = false
        var parts = ["Anamorphic Monitor: таблица форматов записи", "Камера: \(model)", "Что стоит на камере: \(note)"]
        next(index: 0, queue: queue, camera: camera, parts: parts) { [weak self] lines in
            parts = lines
            let text = parts.joined(separator: "\n")
            UIPasteboard.general.string = text
            // Копия в общий журнал: попадёт и в обычный отчёт диагностики.
            log.add(text)
            self?.isRunning = false
            self?.copied = true
        }
    }

    // Команды по одной, через общую очередь, чтобы не мешать живому изображению.
    private func next(index: Int, queue: PTPCommandQueue, camera: ICCameraDevice,
                      parts: [String], done: @escaping ([String]) -> Void) {
        guard index < Self.requests.count else {
            done(parts)
            return
        }
        let request = Self.requests[index]
        queue.send(camera: camera, code: request.code, params: [request.param], outData: nil) { [weak self] data, response, error in
            let head = String(format: "== 0x%04X(0x%08X): ответ %@, %d байт",
                              request.code, request.param,
                              response.map { String(format: "0x%04X", $0) } ?? "нет", data.count)
            let body = error.map { "ошибка: \($0.localizedDescription)" } ?? Self.hexLines(data)
            self?.next(index: index + 1, queue: queue, camera: camera, parts: parts + [head, body], done: done)
        }
    }

    // Шестнадцатеричный текст по 32 байта в строке, с адресом в начале строки.
    private static func hexLines(_ data: Data) -> String {
        let bytes = [UInt8](data.prefix(4096))
        return stride(from: 0, to: bytes.count, by: 32).map { start in
            let row = bytes[start..<min(start + 32, bytes.count)].map { String(format: "%02X", $0) }.joined(separator: " ")
            return String(format: "%04X: ", start) + row
        }.joined(separator: "\n")
    }
}
