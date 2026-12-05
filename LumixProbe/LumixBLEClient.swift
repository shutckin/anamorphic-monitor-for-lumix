import CoreBluetooth
import Foundation
import UIKit

// Беспроводное подключение, шаг (а): Bluetooth.
// Находит камеру Lumix, регистрирует телефон так же, как LUMIX Flow, и узнаёт
// данные сети камеры: имя сети, пароль и отпечаток сертификата для шага (б).
// Порядок записей и чтений повторяет pairCameraSequence из Flow 1.7.0 (см. WIFI.md).
// Команды по Wi-Fi и HTTPS здесь не отправляются.
final class LumixBLEClient: NSObject, ObservableObject {

    struct FoundCamera: Identifiable, Equatable {
        let id: UUID
        let name: String
        let modelByte: UInt8?
        let isPairingMode: Bool
        let rssi: Int
    }

    struct CameraInfo: Equatable {
        var model = "—"
        var firmware = "—"
        var serial = "—"
        var destination = "—"
        var ssid = "—"
        var password: String?
        var fingerprint: String?
    }

    enum Phase: Equatable { case idle, scanning, connecting, registering, ready, wifiStarting, wifiOn, failed }

    @Published private(set) var status = String(localized: "Не запущено")
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var cameras: [FoundCamera] = []
    @Published private(set) var connectedName = "—"
    @Published private(set) var info = CameraInfo()

    typealias Field = LumixBLECodec.Characteristic

    private enum Payload { case plain([UInt8]), encrypted([UInt8]) }
    private enum Step { case read(Field), write(Field, Payload) }

    private static let appUUIDKey = "wireless.appUUID"
    private static let scanSeconds: TimeInterval = 20
    private static let stepSeconds: TimeInterval = 30   // запас на системное окно «Создать пару»
    private static let wifiSeconds: TimeInterval = 30

    private let log: ProbeLog
    private var central: CBCentralManager?
    private var wantsScan = false
    private var seen: [UUID: CBPeripheral] = [:]
    private var peripheral: CBPeripheral?
    private var fields: [Field: CBCharacteristic] = [:]
    private var key: [UInt8]?
    private var steps: [Step] = []
    private var current: Step?
    private var timer: DispatchWorkItem?

    init(log: ProbeLog) {
        self.log = log
        super.init()
    }

    // MARK: - Управление

    // Менеджер Bluetooth создаётся только по кнопке, тогда же iOS спросит разрешение.
    func startScan() {
        disconnect()
        cameras = []
        connectedName = "—"
        info = CameraInfo()
        wantsScan = true
        if let central, central.state == .poweredOn {
            beginScan(central)
        } else if let central {
            // Bluetooth выключен или запрещён: сразу сообщаем, иначе поиск ждал бы вечно.
            centralManagerDidUpdateState(central)
        } else {
            status = String(localized: "Запрашиваю доступ к Bluetooth…")
            central = CBCentralManager(delegate: self, queue: nil)
        }
    }

    func connect(_ camera: FoundCamera) {
        guard let central, let target = seen[camera.id], phase == .scanning || phase == .idle else { return }
        stopScan()
        peripheral = target
        target.delegate = self
        connectedName = camera.name
        phase = .connecting
        status = String(localized: "Подключаюсь к камере…")
        log.add("BLE: подключаюсь к «\(camera.name)», режим привязки: \(camera.isPairingMode ? "да" : "нет")")
        arm(Self.stepSeconds) { $0.fail("BLE: камера не ответила на подключение") }
        central.connect(target)
    }

    // Просит камеру включить свою сеть Wi-Fi (ACTION_MODE = 1) и ждёт AP_STATE = 1.
    func startCameraWiFi() {
        guard phase == .ready else { return }
        phase = .wifiStarting
        status = String(localized: "Включаю сеть камеры…")
        steps = [.write(.actionMode, .plain([LumixBLECodec.actionModeRemote]))]
        runNext()
    }

    func disconnect() {
        central?.stopScan()
        if let peripheral, let central { central.cancelPeripheralConnection(peripheral) }
        reset()
        phase = .idle
    }

    // MARK: - Поиск

    private func beginScan(_ central: CBCentralManager) {
        wantsScan = false
        phase = .scanning
        status = String(localized: "Ищу камеры рядом…")
        log.add("BLE: поиск камер Panasonic")
        central.scanForPeripherals(withServices: nil, options: nil)
        arm(Self.scanSeconds) { client in
            client.stopScan()
            client.phase = .idle
            client.status = client.cameras.isEmpty
                ? String(localized: "Камера не найдена. Включите Bluetooth в меню камеры.")
                : String(localized: "Поиск закончен, выберите камеру")
        }
    }

    private func stopScan() {
        central?.stopScan()
        cancelTimer()
    }

    // MARK: - Последовательность шагов

    private func registrationSteps() -> [Step] {
        let uuid = Self.appUUIDHex()
        let uuidBytes = LumixBLECodec.bytes(hex: uuid) ?? []
        return [
            .read(.initialInform),
            .write(.appUUID, .encrypted(LumixBLECodec.frame(uuidBytes))),
            .write(.appInfo, .plain(LumixBLECodec.appInfoBytes())),
            .write(.friendlyName, .encrypted(LumixBLECodec.frame(ascii: Self.friendlyName))),
            .read(.cameraFirmware), .read(.cameraSerial), .read(.cameraModelName),
            // SET_WIFI_PROTECTED_ACCESS пропущен: Flow пишет его только телефонам без WPA3, iPhone WPA3 умеет.
            .read(.wifiSSID), .read(.wifiPassword), .read(.cameraDestination), .read(.certFingerprint)
        ]
    }

    private func runNext() {
        guard let peripheral else { return }
        guard !steps.isEmpty else { finishSteps(); return }
        let step = steps.removeFirst()
        let field: Field
        switch step { case .read(let f), .write(let f, _): field = f }
        guard let characteristic = fields[field] else {
            if field == .initialInform || field == .actionMode {
                fail("BLE: у камеры нет нужной характеристики \(field)")
            } else {
                log.add("BLE: нет характеристики \(field), пропускаю")
                runNext()
            }
            return
        }
        current = step
        arm(Self.stepSeconds) { $0.fail("BLE: камера не ответила на шаг \(field)") }
        switch step {
        case .read:
            peripheral.readValue(for: characteristic)
        case .write(_, let payload):
            guard let bytes = bytes(for: payload) else { fail("BLE: нет ключа шифрования"); return }
            peripheral.writeValue(Data(bytes), for: characteristic, type: .withResponse)
        }
    }

    private func bytes(for payload: Payload) -> [UInt8]? {
        switch payload {
        case .plain(let bytes): return bytes
        case .encrypted(let bytes): return key.flatMap { LumixBLECodec.encrypt(key: $0, bytes) }
        }
    }

    private func finishSteps() {
        current = nil
        cancelTimer()
        switch phase {
        case .registering:
            phase = .ready
            status = String(localized: "Телефон зарегистрирован, данные сети получены")
            log.add("BLE: регистрация закончена")
        case .wifiStarting:
            // Команда принята, ждём от камеры AP_STATE = 1.
            log.add("BLE: команда включения сети отправлена, жду ответа камеры")
            arm(Self.wifiSeconds) { client in
                client.phase = .ready
                client.status = String(localized: "Камера не сообщила, что включила сеть")
                client.log.add("BLE: за 30 с камера не прислала AP_STATE = 1")
            }
        default:
            break
        }
    }

    // MARK: - Ответы камеры

    private func handleRead(_ field: Field, _ value: [UInt8]) {
        switch field {
        case .initialInform:
            key = value.count >= 4 ? Array(value.prefix(4)) : nil
            if key == nil { fail("BLE: ключ короче 4 байт"); return }
            log.add("BLE: ключ получен, \(value.count) байта")
        case .cameraFirmware: info.firmware = Self.text(value)
        case .cameraSerial: info.serial = Self.text(value)
        case .cameraModelName: info.model = Self.text(value)
        case .cameraDestination: info.destination = Self.text(value)
        case .wifiSSID: info.ssid = LumixBLECodec.ssid(from: value)
        case .wifiPassword:
            info.password = key.flatMap { LumixBLECodec.decryptPassword(key: $0, value) }
            log.add("BLE: пароль Wi-Fi \(info.password.map { "получен, \($0.count) символов" } ?? "не расшифрован")")
        case .certFingerprint:
            info.fingerprint = LumixBLECodec.fingerprint(from: value).map(LumixBLECodec.hex)
            log.add("BLE: отпечаток сертификата \(info.fingerprint.map { "получен, начало \($0.prefix(8))" } ?? "не разобран")")
        default:
            break
        }
        if field != .wifiPassword && field != .certFingerprint && field != .initialInform {
            log.add("BLE: \(field) = \(Self.text(value))")
        }
        runNext()
    }

    private func handleNotification(_ field: Field, _ value: [UInt8]) {
        // Ключ, пароль и отпечаток в журнал не идут: журнал копируют в чат.
        let secret: Set<Field> = [.initialInform, .wifiPassword, .certFingerprint]
        log.add("BLE: уведомление \(field): \(secret.contains(field) ? "\(value.count) байт" : LumixBLECodec.hex(value))")
        switch (field, value.first) {
        case (.apState, 1) where phase == .wifiStarting:
            cancelTimer()
            phase = .wifiOn
            status = String(localized: "Сеть камеры включена, можно подключаться по Wi-Fi")
        case (.actionModeResult, 1) where phase == .wifiStarting:
            cancelTimer()
            phase = .ready
            status = String(localized: "Камера отказалась включать сеть")
        default:
            break
        }
    }

    // MARK: - Служебное

    private func fail(_ message: String) {
        log.add(message)
        if let peripheral, let central { central.cancelPeripheralConnection(peripheral) }
        reset()
        phase = .failed
        status = String(localized: "Ошибка, подробности в журнале")
    }

    // Bluetooth стал недоступен: всё останавливаем, поиск сам не возобновляется.
    private func stopAll() {
        wantsScan = false
        central?.stopScan()
        reset()
    }

    private func reset() {
        cancelTimer()
        steps = []
        current = nil
        key = nil
        fields = [:]
        peripheral = nil
    }

    private func arm(_ seconds: TimeInterval, _ action: @escaping (LumixBLEClient) -> Void) {
        cancelTimer()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            action(self)
        }
        timer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func cancelTimer() {
        timer?.cancel()
        timer = nil
    }

    // UUID приложения хранится постоянно, как DATA_STORE_UUID у Flow: камера узнаёт телефон по нему.
    static func appUUIDHex() -> String {
        if let saved = UserDefaults.standard.string(forKey: appUUIDKey), saved.count == 32 { return saved }
        let fresh = LumixBLECodec.newAppUUIDHex()
        UserDefaults.standard.set(fresh, forKey: appUUIDKey)
        return fresh
    }

    // Имя телефона для камеры. Flow шлёт модель телефона; то же имя пойдёт потом в POST /auth.
    static var friendlyName: String { UIDevice.current.model }

    private static func text(_ value: [UInt8]) -> String {
        let trimmed = String(decoding: value, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
        let printable = trimmed.unicodeScalars.allSatisfy { $0.value >= 0x20 }
        return printable && !trimmed.isEmpty ? trimmed : LumixBLECodec.hex(value)
    }

    private static func field(_ characteristic: CBCharacteristic) -> Field? {
        Field(rawValue: characteristic.uuid.uuidString.lowercased())
    }
}

// MARK: - CBCentralManagerDelegate

extension LumixBLEClient: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        log.add("BLE: состояние Bluetooth \(central.state.rawValue)")
        switch central.state {
        case .poweredOn:
            if wantsScan { beginScan(central) }
        case .unauthorized:
            stopAll()
            phase = .failed
            status = String(localized: "Нет доступа к Bluetooth. Разрешите его в Настройках.")
        case .poweredOff:
            stopAll()
            phase = .failed
            status = String(localized: "Bluetooth на телефоне выключен")
        case .unsupported:
            stopAll()
            phase = .failed
            status = String(localized: "Bluetooth недоступен на этом устройстве")
        default:
            break
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let advertised = services.contains(CBUUID(string: LumixBLECodec.advertisedService))
        let manufacturer = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let advert = manufacturer.flatMap(LumixBLECodec.advert(manufacturerData:))
        guard advertised || advert != nil else { return }

        let rawName = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? "?"
        let split = LumixBLECodec.splitName(rawName)
        let camera = FoundCamera(id: peripheral.identifier, name: split.name, modelByte: split.modelByte,
                                 isPairingMode: advert?.isPairingMode ?? false, rssi: RSSI.intValue)
        if seen[peripheral.identifier] == nil {
            log.add("BLE: найдена «\(split.name)», модель \(split.modelByte.map(String.init) ?? "?"), "
                    + "привязка \(camera.isPairingMode ? "да" : "нет"), данные \(manufacturer.map { LumixBLECodec.hex([UInt8]($0)) } ?? "нет")")
        }
        seen[peripheral.identifier] = peripheral
        if let index = cameras.firstIndex(where: { $0.id == camera.id }) {
            cameras[index] = camera
        } else {
            cameras.append(camera)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral === self.peripheral else { return }
        log.add("BLE: подключено, ищу службу Flow")
        phase = .registering
        status = String(localized: "Регистрирую телефон в камере…")
        peripheral.discoverServices([CBUUID(string: LumixBLECodec.flowService)])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral === self.peripheral else { return }
        fail("BLE: не удалось подключиться: \(error?.localizedDescription ?? "без описания")")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        log.add("BLE: связь разорвана: \(error?.localizedDescription ?? "по запросу")")
        // Сеть камеры может продолжать работать и без Bluetooth, данные сети остаются на экране.
        let keepWifi = phase == .wifiOn
        let wasStartingWifi = phase == .wifiStarting
        reset()
        phase = keepWifi ? .wifiOn : .idle
        if wasStartingWifi {
            // Камера может отключить Bluetooth, когда поднимает свою сеть.
            status = String(localized: "Bluetooth отключился во время включения сети. Проверьте сеть камеры в настройках Wi-Fi.")
        } else if !keepWifi {
            status = String(localized: "Связь по Bluetooth разорвана")
        }
    }
}

// MARK: - CBPeripheralDelegate

extension LumixBLEClient: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === self.peripheral else { return }
        guard let service = peripheral.services?.first(where: { $0.uuid == CBUUID(string: LumixBLECodec.flowService) }) else {
            fail("BLE: у камеры нет службы Flow: \(error?.localizedDescription ?? "служба не найдена")")
            return
        }
        peripheral.discoverCharacteristics(nil, for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === self.peripheral else { return }
        let list = service.characteristics ?? []
        for characteristic in list {
            guard let field = Self.field(characteristic) else { continue }
            fields[field] = characteristic
            // Как во Flow: уведомления включены у всех характеристик, которые их умеют.
            if characteristic.properties.contains(.notify) || characteristic.properties.contains(.indicate) {
                peripheral.setNotifyValue(true, for: characteristic)
            }
        }
        log.add("BLE: характеристик в службе \(list.count), знакомых \(fields.count)")
        steps = registrationSteps()
        runNext()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, let field = Self.field(characteristic) else { return }
        if case .read(let expected) = current, expected == field {
            current = nil
            if let error {
                if field == .initialInform || field == .wifiSSID || field == .wifiPassword {
                    fail("BLE: ошибка чтения \(field): \(error.localizedDescription)")
                } else {
                    log.add("BLE: не прочиталось \(field): \(error.localizedDescription), пропускаю")
                    runNext()
                }
                return
            }
            handleRead(field, [UInt8](characteristic.value ?? Data()))
        } else if error == nil {
            handleNotification(field, [UInt8](characteristic.value ?? Data()))
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, let field = Self.field(characteristic),
              case .write(let expected, _) = current, expected == field else { return }
        current = nil
        if let error { fail("BLE: ошибка записи \(field): \(error.localizedDescription)"); return }
        log.add("BLE: записано \(field)")
        runNext()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if let error, let field = Self.field(characteristic) {
            log.add("BLE: уведомления \(field) не включились: \(error.localizedDescription)")
        }
    }
}
