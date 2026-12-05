import Combine
import Foundation
import UIKit
import UniformTypeIdentifiers

// Подключение «без провода» одной кнопкой из монитора. Сам ничего нового камере не шлёт:
// по очереди запускает уже проверенные шаги (см. WIFI.md):
//   Bluetooth: поиск → регистрация → включение сети камеры (LumixBLEClient);
//   человек сам входит в сеть камеры в Настройках (пароль копируется кнопкой);
//   HTTPS-вход (LumixHTTPClient) → картинка по DTLS (LumixLiveStream), она идёт в монитор.
// Карточки диагностики управляют теми же службами вручную; этот класс вмешивается, только пока идёт его подключение.
final class WirelessConnector: ObservableObject {

    enum Stage: Equatable {
        case idle
        case cableConnected
        case searching
        case connecting(String)
        case startingWiFi
        case joinWiFi
        case loggingIn
        case startingPicture
        case streaming
        case failed(String)
    }

    @Published private(set) var stage: Stage = .idle
    // Почему не получился вход после возврата из Настроек. Не ошибка: можно нажать ещё раз.
    @Published private(set) var loginHint: String?

    private static let loginAttempts = 3
    private static let loginRetrySeconds: TimeInterval = 2
    // Пока ждём, что человек войдёт в сеть камеры, пробуем войти сами: iPhone помнит сеть камеры
    // и часто подключается к ней без Настроек (если рядом нет сети, которую он предпочтёт).
    private static let autoJoinSeconds: TimeInterval = 4
    private static let autoJoinTicks = 20

    private let ble: LumixBLEClient
    private let http: LumixHTTPClient
    private let stream: LumixLiveStream
    private let ptp: PTPProbe
    private let log: ProbeLog
    private var cancellables = Set<AnyCancellable>()

    // Идёт ли сейчас подключение, начатое этой кнопкой.
    private var active = false
    private var wifiRequested = false
    // startScan() сначала сбрасывает Bluetooth в «остановлено»; это не конец поиска, пропускаем.
    private var skipNextIdle = false
    private var loginAttemptsLeft = 0
    private var retryScheduled = false
    private var autoJoinToken = 0
    // Отпечаток сертификата камеры из Bluetooth. Только в памяти, в журнал и на диск не попадает.
    private var fingerprint: [UInt8]?

    init(ble: LumixBLEClient, http: LumixHTTPClient, stream: LumixLiveStream, ptp: PTPProbe, log: ProbeLog) {
        self.ble = ble
        self.http = http
        self.stream = stream
        self.ptp = ptp
        self.log = log
        subscribe()
    }

    // MARK: - Кнопки

    // «Подключить по Wi-Fi»: продолжает с того места, где подключение уже есть.
    func begin() {
        guard !ptp.isReady else {
            stage = .cableConnected
            return
        }
        active = true
        loginHint = nil
        log.add("Без провода: подключение из монитора")
        if stream.phase == .streaming {
            // Картинка уже открыта (например, из диагностики): ждём первый кадр или сразу готово.
            if stream.sourceSize == .zero {
                stage = .startingPicture
            } else {
                finish(.streaming)
            }
        } else if http.phase == .authorized, let print = currentFingerprint {
            fingerprint = print
            startPicture()
        } else if ble.phase == .wifiOn, let print = currentFingerprint {
            // Сеть камеры уже включена: заново по Bluetooth не регистрируемся.
            fingerprint = print
            wifiRequested = true
            enterJoin()
        } else if ble.phase == .ready {
            requestWiFi()
        } else if [.scanning, .connecting, .registering, .wifiStarting].contains(ble.phase) {
            wifiRequested = ble.phase == .wifiStarting
            stage = .searching
            follow(ble.phase)
        } else {
            wifiRequested = false
            fingerprint = nil
            stage = .searching
            skipNextIdle = true
            ble.startScan()
        }
    }

    // «Я подключился, войти» и возврат в приложение из Настроек.
    func login() {
        guard stage == .joinWiFi, fingerprint != nil else { return }
        active = true
        loginAttemptsLeft = Self.loginAttempts
        attemptLogin()
    }

    // «Отключить»: картинка, вход и Bluetooth. Сеть камеры остаётся включённой, её выключает камера.
    func disconnect() {
        log.add("Без провода: отключение")
        stopServices()
        stage = .idle
    }

    private func stopServices() {
        active = false
        wifiRequested = false
        fingerprint = nil
        loginHint = nil
        stream.stop()
        http.reset()
        ble.disconnect()
    }

    // MARK: - Шаги

    private func requestWiFi() {
        wifiRequested = true
        stage = .startingWiFi
        ble.startCameraWiFi()
    }

    private func attemptLogin() {
        guard let fingerprint else { return }
        if http.phase == .authorized {
            startPicture()
            return
        }
        loginAttemptsLeft -= 1
        stage = .loggingIn
        // Тихий вход уже идёт: его ответ придёт в followLogin как ответ на эту попытку.
        guard http.phase != .working else { return }
        http.login(fingerprint: fingerprint, uuid: LumixBLEClient.appUUIDHex(), friendlyName: LumixBLEClient.friendlyName)
    }

    private func startPicture() {
        guard let fingerprint else { return }
        guard !ptp.isReady else {
            finish(.cableConnected)
            return
        }
        stage = .startingPicture
        stream.start(fingerprint: fingerprint)
    }

    private func finish(_ final: Stage) {
        active = false
        stage = final
    }

    private var currentFingerprint: [UInt8]? {
        ble.info.fingerprint.flatMap(LumixBLECodec.bytes(hex:)).flatMap { $0.count == 32 ? $0 : nil }
    }

    // MARK: - Сам вход, пока ждём сеть

    private func enterJoin() {
        log.add("Без провода: жду сеть камеры, каждые 4 с тихо пробую войти (неудачи в журнал не пишутся)")
        stage = .joinWiFi
        autoJoinToken += 1
        scheduleAutoJoin(token: autoJoinToken, ticksLeft: Self.autoJoinTicks)
    }

    private func scheduleAutoJoin(token: Int, ticksLeft: Int) {
        guard ticksLeft > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.autoJoinSeconds) { [weak self] in
            self?.autoJoinTick(token: token, ticksLeft: ticksLeft)
        }
    }

    // Тихая попытка: этап не меняется, ошибка не показывается. Пока идёт явный вход, просто ждём.
    private func autoJoinTick(token: Int, ticksLeft: Int) {
        guard token == autoJoinToken, active, stage == .joinWiFi || stage == .loggingIn else { return }
        if stage == .joinWiFi, http.phase != .working, let fingerprint {
            http.login(fingerprint: fingerprint, uuid: LumixBLEClient.appUUIDHex(),
                       friendlyName: LumixBLEClient.friendlyName, quiet: true)
        }
        scheduleAutoJoin(token: token, ticksLeft: ticksLeft - 1)
    }

    // MARK: - Ответы служб

    // Все подписки получают значения на главном потоке асинхронно: служба успевает дописать своё состояние
    // до того, как мы позовём её следующий шаг.
    private func subscribe() {
        ble.$phase.receive(on: DispatchQueue.main)
            .sink { [weak self] phase in self?.follow(phase) }
            .store(in: &cancellables)
        ble.$cameras.receive(on: DispatchQueue.main)
            .sink { [weak self] cameras in self?.connectFirst(of: cameras) }
            .store(in: &cancellables)
        http.$phase.receive(on: DispatchQueue.main)
            .sink { [weak self] phase in self?.followLogin(phase) }
            .store(in: &cancellables)
        stream.$phase.receive(on: DispatchQueue.main)
            .sink { [weak self] phase in self?.followPicture(phase) }
            .store(in: &cancellables)
        // Готово, когда пришёл первый кадр, а не когда открылся канал: камера может канал открыть, а кадры не слать.
        stream.$sourceSize.receive(on: DispatchQueue.main)
            .sink { [weak self] size in
                guard let self, size != .zero, self.stage == .startingPicture else { return }
                self.finish(.streaming)
            }
            .store(in: &cancellables)
        ptp.$isReady.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] ready in self?.followCable(ready) }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                guard let self, self.active, self.stage == .joinWiFi else { return }
                self.log.add("Без провода: вернулись в приложение, пробую войти")
                self.login()
            }
            .store(in: &cancellables)
    }

    // Первая найденная камера Panasonic: подключаемся к ней сразу.
    private func connectFirst(of cameras: [LumixBLEClient.FoundCamera]) {
        guard active, stage == .searching, ble.phase == .scanning, let first = cameras.first else { return }
        ble.connect(first)
    }

    // Кабель главнее: подключение по Wi-Fi сворачиваем целиком (Bluetooth и вход тоже).
    private func followCable(_ ready: Bool) {
        if ready, active || stage == .streaming {
            log.add("Без провода: камера подключена кабелем, подключение по Wi-Fi остановлено")
            stopServices()
            stage = .cableConnected
        } else if !ready, stage == .cableConnected {
            stage = .idle
        }
    }

    // Bluetooth слушаем только на своих шагах: потом Bluetooth может трогать карточка диагностики.
    private func follow(_ phase: LumixBLEClient.Phase) {
        guard active, isBeforeJoin else { return }
        switch phase {
        case .scanning:
            stage = .searching
        case .connecting, .registering:
            stage = .connecting(ble.connectedName)
        case .ready:
            if wifiRequested {
                // Камера за 30 с не сообщила, что включила сеть.
                finish(.failed(ble.status))
            } else {
                requestWiFi()
            }
        case .wifiStarting:
            stage = .startingWiFi
        case .wifiOn:
            guard isBeforeJoin else { return }
            fingerprint = currentFingerprint
            if fingerprint == nil {
                finish(.failed(String(localized: "Камера не сообщила данные сети, подробности в журнале")))
            } else {
                enterJoin()
            }
        case .idle:
            if skipNextIdle {
                skipNextIdle = false
            } else {
                followIdle()
            }
        case .failed:
            finish(.failed(ble.status))
        }
    }

    // Ещё идёт часть по Bluetooth: поиск, регистрация или включение сети.
    private var isBeforeJoin: Bool {
        switch stage {
        case .searching, .connecting, .startingWiFi: return true
        default: return false
        }
    }

    // Bluetooth остановился: поиск закончился без камеры или связь оборвалась во время включения сети.
    private func followIdle() {
        if wifiRequested, let print = currentFingerprint {
            // Камера могла отключить Bluetooth, поднимая свою сеть: данные сети уже есть, пробуем дальше.
            fingerprint = print
            if stage == .startingWiFi { enterJoin() }
        } else if isBeforeJoin {
            finish(.failed(ble.status))
        }
    }

    private func followLogin(_ phase: LumixHTTPClient.Phase) {
        if active, stage == .joinWiFi, phase == .authorized {
            log.add("Без провода: телефон сам вошёл в сеть камеры, вход выполнен")
            startPicture()
            return
        }
        guard active, stage == .loggingIn else { return }
        switch phase {
        case .authorized:
            startPicture()
        case .failed where loginAttemptsLeft > 0:
            // Первый вход часто не проходит, пока iOS спрашивает про локальную сеть или ещё подключается к Wi-Fi.
            guard !retryScheduled else { return }
            retryScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.loginRetrySeconds) { [weak self] in
                guard let self else { return }
                self.retryScheduled = false
                guard self.active, self.stage == .loggingIn else { return }
                self.attemptLogin()
            }
        case .failed:
            loginHint = http.status
            stage = .joinWiFi
        default:
            break
        }
    }

    // Картинку слушаем, пока она наша: запускается или идёт. Обрыв во время показа тоже ошибка, а не «идёт».
    private func followPicture(_ phase: LumixLiveStream.Phase) {
        guard stage == .startingPicture || stage == .streaming else { return }
        switch phase {
        case .failed:
            finish(.failed(stream.status))
        case .idle:
            finish(.idle)
        default:
            break
        }
    }
}

// Пароль сети камеры в буфер обмена: только на этом телефоне и только на 2 минуты.
enum CameraWiFiPassword {
    static let lifetime: TimeInterval = 120

    static func copy(_ password: String) {
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: password]],
            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(lifetime)]
        )
    }
}
