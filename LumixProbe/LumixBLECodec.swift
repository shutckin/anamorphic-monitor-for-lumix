import Foundation

// Беспроводное подключение, шаг (а): Bluetooth.
// Чистые функции без CoreBluetooth: адреса характеристик, упаковка и «шифрование»
// данных так, как это делает LUMIX Flow (разбор APK 1.7.0, см. WIFI.md).
// «Шифрование» у Panasonic простое: 4 байта ключа от камеры, перестановка
// байтов в каждой четвёрке и XOR. Это не защита, а формат, его надо повторить точно.
enum LumixBLECodec {

    // MARK: Адреса Bluetooth

    // Камеры Panasonic рекламируют эту службу при поиске.
    static let advertisedService = "054ac620-3214-11e6-ac0d-0002a5d5c51b"
    // Служба, через которую Flow регистрируется и узнаёт данные Wi-Fi.
    static let flowService = "c45be1ff-0fbb-4371-8504-388a677d3f9b"
    // ID компании Panasonic в данных производителя.
    static let panasonicCompanyID: UInt16 = 0x003A

    enum Characteristic: String, CaseIterable {
        case initialInform = "7fcfac79-3680-4f9a-9ba3-cd815097b09e"
        case appUUID = "590c62be-4cf4-46bd-ab2e-9952806a7241"
        case appInfo = "7afc0b33-e1c0-4e6d-8d33-ee3708dc4d61"
        case friendlyName = "b0e6a62d-cbf4-4598-be0d-5039acdd3279"
        case actionMode = "93df901e-9006-401e-8951-cd76698929ee"
        case actionModeResult = "52a10a01-8a6a-4856-a46c-f826bb02afe1"
        case apState = "e9bfd033-f38e-4739-bd2c-3c6039ebae0f"
        case wifiSSID = "1a74c82e-590c-4816-b8e3-b7b5f3edd1b8"
        case wifiPassword = "86531f96-e692-46d3-9df9-b14a9675b490"
        case certFingerprint = "2c048b1a-6e22-47a2-8293-47ceb583c829"
        case setWifiProtectedAccess = "84d38fa4-6911-4ebb-98f7-2231c8a5a43d"
        case cameraModelName = "ce71a428-6e3b-4457-84c2-49324530fa44"
        case cameraFirmware = "8808a0b7-9690-41b9-aa75-b9079b8cb092"
        case cameraSerial = "32a3e835-31ca-4675-b6bb-4c7c83ebf0b2"
        case cameraDestination = "ee7288de-29f2-4829-8609-010862878124"
    }

    // Строка, которой Flow представляется камере (по Bluetooth и в POST /auth).
    static let appInfo = "LUMIX Flow APP 1.0.0"
    // ACTION_MODE = 1 просит камеру включить свою сеть Wi-Fi для удалённой съёмки.
    static let actionModeRemote: UInt8 = 1

    // MARK: Упаковка

    // Кадр Flow: [длина][данные][нули до кратности 4][FF до кратности 4].
    // Повторяет CameraViewModel.buildByteDataForEncrypt / buildDataForEncrypt.
    static func frame(_ payload: [UInt8]) -> [UInt8] {
        let pad = payload.count % 4 == 0 ? 0 : 4 - payload.count % 4
        let withLength = payload.count + pad + 1
        let total = withLength + (withLength % 4 == 0 ? 0 : 4 - withLength % 4)
        var out = [UInt8](repeating: 0xFF, count: total)
        out[0] = UInt8(truncatingIfNeeded: payload.count)
        for (i, byte) in payload.enumerated() { out[1 + i] = byte }
        for i in 0..<pad { out[1 + payload.count + i] = 0 }
        return out
    }

    // Текст в кадр. Flow берёт длину в символах, поэтому только ASCII.
    static func frame(ascii text: String) -> [UInt8] {
        frame(Array(asciiOnly(text).utf8))
    }

    // Строка Flow для APP_INFO: без шифрования, дополнена нулями до 32 байт.
    static func appInfoBytes() -> [UInt8] {
        let bytes = Array(appInfo.utf8)
        return bytes + [UInt8](repeating: 0, count: max(0, 32 - bytes.count))
    }

    // MARK: Шифрование

    // Повторяет CameraViewModel.encrypt: каждая четвёрка байтов разворачивается и XOR с ключом.
    static func encrypt(key: [UInt8], _ data: [UInt8]) -> [UInt8]? {
        guard key.count >= 4 else { return nil }
        var out = [UInt8](repeating: 0, count: data.count + data.count % 4)
        for block in 0..<(data.count / 4) {
            let i = block * 4
            out[i] = data[i + 3] ^ key[0]
            out[i + 1] = data[i + 2] ^ key[1]
            out[i + 2] = data[i + 1] ^ key[2]
            out[i + 3] = data[i] ^ key[3]
        }
        return out
    }

    // Повторяет CameraBlue.decryptWifiPassword (ключ в обратном порядке).
    static func decrypt(key: [UInt8], _ data: [UInt8]) -> [UInt8]? {
        guard key.count >= 4 else { return nil }
        var out = [UInt8](repeating: 0, count: data.count + data.count % 4)
        for block in 0..<(data.count / 4) {
            let i = block * 4
            out[i] = data[i + 3] ^ key[3]
            out[i + 1] = data[i + 2] ^ key[2]
            out[i + 2] = data[i + 1] ^ key[1]
            out[i + 3] = data[i] ^ key[0]
        }
        return out
    }

    // Пароль Wi-Fi из характеристики WIFI_PASSWORD: расшифровать, первый байт = длина.
    static func decryptPassword(key: [UInt8], _ data: [UInt8]) -> String? {
        guard let plain = decrypt(key: key, data), let length = plain.first else { return nil }
        let end = 1 + Int(length)
        guard end <= plain.count else { return nil }
        return String(bytes: plain[1..<end], encoding: .ascii)
    }

    // MARK: Разбор ответов камеры

    // SSID приходит открытым текстом, Flow убирает пробелы и нули по краям.
    static func ssid(from data: [UInt8]) -> String {
        let text = String(decoding: data, as: UTF8.self)
        return text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
    }

    // Отпечаток сертификата: ASCII «AA:BB:…», в байтах SHA-256 (32 байта).
    static func fingerprint(from data: [UInt8]) -> [UInt8]? {
        let text = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: ":", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
        guard let bytes = bytes(hex: text), bytes.count == 32 else { return nil }
        return bytes
    }

    // MARK: Рекламный пакет

    struct Advert: Equatable {
        // true, если камера в режиме привязки (байт 0 = 3); false, если уже привязана (0).
        let isPairingMode: Bool
        let publicAddress: [UInt8]
    }

    // Данные производителя от CoreBluetooth: 2 байта ID компании (little-endian) + 6 байт Panasonic.
    static func advert(manufacturerData data: Data) -> Advert? {
        let bytes = [UInt8](data)
        guard bytes.count == 8,
              UInt16(bytes[0]) | UInt16(bytes[1]) << 8 == panasonicCompanyID else { return nil }
        let payload = Array(bytes[2...])
        guard payload[0] == 3 || payload[0] == 0 else { return nil }
        return Advert(isPairingMode: payload[0] == 3, publicAddress: Array(payload[2..<6]))
    }

    // Имя в рекламе: «<имя>\n<байт модели>». Возвращает имя для экрана и байт модели.
    static func splitName(_ raw: String) -> (name: String, modelByte: UInt8?) {
        let bytes = Array(raw.utf8)
        guard bytes.count >= 2, bytes[bytes.count - 2] == 0x0A else { return (raw, nil) }
        let name = String(decoding: bytes.dropLast(2), as: UTF8.self)
        return (name, bytes[bytes.count - 1])
    }

    // MARK: Вспомогательное

    // UUID приложения: 32 hex-символа без дефисов (как UUID.randomUUID() во Flow).
    static func newAppUUIDHex() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    static func bytes(hex: String) -> [UInt8]? {
        let chars = Array(hex)
        guard chars.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(chars.count / 2)
        for i in stride(from: 0, to: chars.count, by: 2) {
            guard let byte = UInt8(String(chars[i...i + 1]), radix: 16) else { return nil }
            out.append(byte)
        }
        return out
    }

    static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined()
    }

    private static func asciiOnly(_ text: String) -> String {
        String(text.unicodeScalars.filter { $0.isASCII && $0.value >= 0x20 }.map(Character.init))
    }
}
