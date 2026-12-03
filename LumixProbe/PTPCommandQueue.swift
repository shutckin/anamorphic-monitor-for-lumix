import Foundation
import ImageCaptureCore

// Единая очередь всех PTP-команд к камере: строго по одной, в порядке поступления.
// Кадры живого изображения и команды настроек чередуются, а не толкаются одновременно.
// Всё состояние очереди живёт в главном потоке; ответ тоже приходит в главный поток.
final class PTPCommandQueue {

    typealias Completion = (Data, UInt16?, Error?) -> Void

    enum QueueError: LocalizedError {
        case timeout
        var errorDescription: String? { String(localized: "камера не ответила за 3 с") }
    }

    private struct Job {
        weak var camera: ICCameraDevice?
        let code: UInt16
        let params: [UInt32]
        let outData: Data?
        let completion: Completion
    }

    private let log: ProbeLog
    private let timeout: TimeInterval = 3
    private var jobs: [Job] = []
    private var current: (token: Int, job: Job)?
    private var nextToken = 0
    private var timeoutsLogged = 0

    init(log: ProbeLog) {
        self.log = log
    }

    // Можно звать из любого потока.
    func send(camera: ICCameraDevice?, code: UInt16, params: [UInt32] = [], outData: Data? = nil,
              completion: @escaping Completion) {
        let job = Job(camera: camera, code: code, params: params, outData: outData, completion: completion)
        onMain {
            self.jobs.append(job)
            self.pump()
        }
    }

    // MARK: - Внутреннее

    private func pump() {
        guard current == nil, !jobs.isEmpty else { return }
        let job = jobs.removeFirst()
        nextToken += 1
        let token = nextToken
        current = (token, job)
        guard let camera = job.camera else {
            // Камеры нет: отвечаем пустым ответом, но не сразу, чтобы не уходить в рекурсию.
            DispatchQueue.main.async { self.finish(token, Data(), nil, nil) }
            return
        }
        // Номер транзакции ImageCaptureCore подставляет сам.
        let command = PTPCodec.commandContainer(code: job.code, transactionID: 0, params: job.params)
        camera.requestSendPTPCommand(command, outData: job.outData) { [weak self] data, response, error in
            let code = PTPCodec.responseCode(response)
            DispatchQueue.main.async { self?.finish(token, data, code, error) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.expire(token)
        }
    }

    // Потерянный ответ не должен останавливать очередь навсегда.
    private func expire(_ token: Int) {
        guard let current, current.token == token else { return }
        timeoutsLogged += 1
        if timeoutsLogged <= 5 {
            log.add(String(format: "PTP очередь: команда 0x%04X без ответа 3 с, иду дальше", current.job.code))
        }
        finish(token, Data(), nil, QueueError.timeout)
    }

    private func finish(_ token: Int, _ data: Data, _ code: UInt16?, _ error: Error?) {
        // Поздний ответ после истечения времени уже не относится к текущей команде.
        guard let current, current.token == token else { return }
        self.current = nil
        current.job.completion(data, code, error)
        pump()
    }

    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }
}

// MARK: - Фирменные команды Panasonic поверх очереди (с повторами из libgphoto2 и tethr)

extension PTPCommandQueue {

    private typealias Codec = PanasonicPropertyCodec

    // 0x9108 ListProperty. Сначала с одним параметром (как tethr), при отказе — с тремя (как libgphoto2).
    // Во время живого изображения камера иногда отвечает OK без данных — повторяем до 3 раз через 100 мс.
    func listProperty(camera: ICCameraDevice?, code: UInt32, threeParams: Bool,
                      completion: @escaping (Data, UInt16?, Error?, Bool) -> Void) {
        let params = threeParams ? [code, 0, 0] : [code]
        listAttempt(camera: camera, params: params, emptyRetries: 3) { [weak self] data, response, error in
            let rejected = error == nil && response != nil && response != Codec.Response.ok
            guard rejected, !threeParams, let self else {
                completion(data, response, error, threeParams)
                return
            }
            self.listAttempt(camera: camera, params: [code, 0, 0], emptyRetries: 3) { data, response, error in
                completion(data, response, error, true)
            }
        }
    }

    private func listAttempt(camera: ICCameraDevice?, params: [UInt32], emptyRetries: Int,
                             completion: @escaping Completion) {
        send(camera: camera, code: Codec.Op.listProperty, params: params) { [weak self] data, response, error in
            let emptyOK = error == nil && response == Codec.Response.ok && data.isEmpty
            guard emptyOK, emptyRetries > 0, let self else {
                completion(data, response, error)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                self.listAttempt(camera: camera, params: params, emptyRetries: emptyRetries - 1, completion: completion)
            }
        }
    }

    // 0x9403 SetProperty. На «неверный параметр» или «занята» — одна повторная попытка через 300 мс.
    // attempt сообщает о каждой попытке (для журнала).
    func setProperty(camera: ICCameraDevice?, code: UInt32, valueSize: Int, value: UInt32,
                     attempt: @escaping (Int, UInt16?, Error?) -> Void,
                     completion: @escaping (UInt16?, Error?) -> Void) {
        let payload = Codec.setPropertyData(code: code, valueSize: valueSize, value: value)
        send(camera: camera, code: Codec.Op.setProperty, params: [code], outData: payload) { [weak self] _, response, error in
            attempt(1, response, error)
            let retryable = response == Codec.Response.invalidParameter || response == Codec.Response.busy
            guard retryable, let self else {
                completion(response, error)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self.send(camera: camera, code: Codec.Op.setProperty, params: [code], outData: payload) { _, response, error in
                    attempt(2, response, error)
                    completion(response, error)
                }
            }
        }
    }
}
