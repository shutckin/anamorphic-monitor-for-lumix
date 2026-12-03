import Foundation
import ImageCaptureCore

// Запись одной настройки видео в камеру. Путь записи на S1R II НЕ проверен, поэтому пробуем по очереди:
// 0x9409 (так libgphoto2 пишет 0x06000011), при отказе 0x9403 с тем же кодом и теми же данными.
// Каждая попытка с кодом ответа идёт в журнал («Запись: …»). Сработавший опкод запоминаем.
// Что камера на самом деле поменяла, проверяет модель повторным чтением 0x9408.
final class RecordingWriter {

    enum Outcome: Equatable {
        case accepted(UInt16)   // камера ответила OK на этот опкод
        case busy               // камера занята: второй опкод не пробуем
        case noAnswer           // тайм-аут или ошибка связи: значение могло и примениться
        case rejected           // все опкоды отказали
    }

    private typealias Codec = RecordingFormatCodec
    private static let allOps: [UInt16] = [Codec.Op.movieSet, Codec.Op.setProperty]

    private let log: ProbeLog
    // Опкод, после которого камера действительно поменяла значение.
    private(set) var workingOp: UInt16?

    init(log: ProbeLog) {
        self.log = log
    }

    func remember(_ op: UInt16) {
        guard workingOp != op else { return }
        workingOp = op
        log.add(String(format: "Запись: камера меняет настройки записи через 0x%04X", op))
    }

    func reset() {
        workingOp = nil
    }

    // Опкоды по порядку: сработавший раньше первым, без уже испробованных.
    func ops(excluding tried: Set<UInt16>) -> [UInt16] {
        let order = workingOp.map { op in [op] + Self.allOps.filter { $0 != op } } ?? Self.allOps
        return order.filter { !tried.contains($0) }
    }

    func write(_ field: RecordingField, value: UInt32, label: String, ops: [UInt16],
               queue: PTPCommandQueue, camera: ICCameraDevice?,
               completion: @escaping (Outcome, Set<UInt16>) -> Void) {
        attempt(field, value: value, label: label, ops: ops[...], tried: [], queue: queue, camera: camera,
                completion: completion)
    }

    private func attempt(_ field: RecordingField, value: UInt32, label: String, ops: ArraySlice<UInt16>,
                         tried: Set<UInt16>, queue: PTPCommandQueue, camera: ICCameraDevice?,
                         completion: @escaping (Outcome, Set<UInt16>) -> Void) {
        guard let op = ops.first else {
            completion(.rejected, tried)
            return
        }
        let data = Codec.writeData(field, value: value)
        queue.send(camera: camera, code: op, params: [field.code], outData: data) { [weak self] _, response, error in
            guard let self else { return }
            let tried = tried.union([op])
            self.log.add(String(format: "Запись: 0x%04X %@ = %@ (0x%04X), данные %@, ответ %@%@",
                                 op, field.title, label, value,
                                 PanasonicPropertyCodec.hex(data, limit: 16),
                                 response.map { String(format: "0x%04X", $0) } ?? "нет",
                                 error.map { ", \($0.localizedDescription)" } ?? ""))
            if response == PanasonicPropertyCodec.Response.ok, error == nil {
                completion(.accepted(op), tried)
            } else if response == PanasonicPropertyCodec.Response.busy {
                completion(.busy, tried)
            } else if response == nil || error != nil {
                completion(.noAnswer, tried)
            } else {
                self.attempt(field, value: value, label: label, ops: ops.dropFirst(), tried: tried,
                             queue: queue, camera: camera, completion: completion)
            }
        }
    }
}
