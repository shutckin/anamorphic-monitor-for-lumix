import CryptoKit
import Foundation

// Беспроводное подключение, шаг (б): вход в камеру по HTTPS.
// Телефон уже в сети камеры (её сеть включена по Bluetooth, пароль введён в Настройках).
// Вход повторяет LUMIX Flow 1.7.0 (NetworkManager.getToken, см. WIFI.md, раздел 3):
// POST https://192.168.54.1/auth с тем же UUID и именем телефона, что записаны по Bluetooth.
// Сертификат камеры самоподписанный, поэтому проверяем его так же, как Flow:
// SHA-256 от сертификата должен совпасть с отпечатком, полученным по Bluetooth.
final class LumixHTTPClient: NSObject, ObservableObject {

    enum Phase: Equatable { case idle, working, authorized, failed }

    @Published private(set) var status = String(localized: "Не запущено")
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var cameraReply = "—"

    // Адрес камеры в её собственной сети (запись трафика Flow и код: шлюз сети).
    static let cameraURL = URL(string: "https://192.168.54.1/")!
    private static let timeout: TimeInterval = 8

    private let log: ProbeLog
    private let baseURL: URL
    // Свой сеанс на каждый вход: отпечаток живёт в его делегате и не меняется во время запросов.
    private var session: URLSession?
    // Номер входа: ответы на запросы прошлого входа или до сброса отбрасываются.
    private var generation = 0
    // Готовый заголовок авторизации. В журнал и на экран не попадает.
    private var authorization: String?

    // Другой адрес нужен только для проверки на поддельной камере.
    init(log: ProbeLog, baseURL: URL = LumixHTTPClient.cameraURL) {
        self.log = log
        self.baseURL = baseURL
        super.init()
    }

    // MARK: - Запросы

    // POST /auth. Ответ: {"Header":{"ResponseCode":200,…},"Data":{"AuthToken":"…"}}.
    // quiet: тихая попытка (ждём, пока телефон сам войдёт в сеть камеры) — неудача в журнал не пишется.
    func login(fingerprint: [UInt8], uuid: String, friendlyName: String, quiet: Bool = false) {
        guard phase != .working else { return }
        guard fingerprint.count == 32 else {
            finishFailed(String(localized: "Нет отпечатка сертификата, сначала пройдите шаг 1"))
            return
        }
        authorization = nil
        generation += 1
        session?.invalidateAndCancel()
        session = makeSession(fingerprint: fingerprint)
        let body: [String: String] = [
            "AppInfo": LumixBLECodec.appInfo,
            "Uuid": uuid,
            "FriendlyName": friendlyName
        ]
        begin(String(localized: "Вхожу в камеру…"))
        if !quiet { log.add("HTTPS: POST /auth, имя «\(friendlyName)»") }
        send(path: "auth", body: body, authorized: false) { [weak self] result in
            self?.handleLogin(result, quiet: quiet)
        }
    }

    // POST /remote/get-state: только чтение состояния, проверяет, что вход действует.
    func checkState() {
        guard phase == .authorized else { return }
        begin(String(localized: "Спрашиваю состояние камеры…"))
        log.add("HTTPS: POST /remote/get-state")
        send(path: "remote/get-state", body: nil, authorized: true) { [weak self] result in
            self?.handleState(result)
        }
    }

    // Команда камере от имени выполненного входа (запуск картинки, «пульс»).
    // Состояние и подписи карточки входа не меняет. Формат каждой команды взят из кода Flow.
    func command(_ path: String, body: [String: Any]?, completion: @escaping (Result<Reply, ReplyError>) -> Void) {
        guard authorization != nil else {
            completion(.failure(ReplyError(message: String(localized: "Сначала войдите в камеру (шаг 2)"), logText: "нет входа")))
            return
        }
        send(path: path, body: body, authorized: true, completion: completion)
    }

    func reset() {
        generation += 1
        session?.invalidateAndCancel()
        session = nil
        authorization = nil
        phase = .idle
        status = String(localized: "Не запущено")
        cameraReply = "—"
    }

    // MARK: - Ответы

    private func handleLogin(_ result: Result<Reply, ReplyError>, quiet: Bool) {
        switch result {
        case .success(let reply):
            guard reply.code == 200, let token = reply.data["AuthToken"] as? String, !token.isEmpty else {
                cameraReply = reply.namesOnly
                finishFailed(String(localized: "Камера не пустила, ответ в журнале"))
                log.add("HTTPS: вход не удался: \(reply.namesOnly)")
                return
            }
            // Flow сохраняет токен именно так: в одинарных кавычках (NetworkManager.saveToken).
            authorization = "'Bearer \(token)'"
            cameraReply = reply.namesOnly
            phase = .authorized
            status = String(localized: "Вход выполнен, камера выдала токен")
            log.add("HTTPS: вход выполнен, код \(reply.code), токен \(token.count) символов")
        case .failure(let error):
            finishFailed(error.message)
            if !quiet { log.add("HTTPS: /auth: \(error.logText)") }
        }
    }

    private func handleState(_ result: Result<Reply, ReplyError>) {
        switch result {
        case .success(let reply):
            cameraReply = reply.summary
            phase = .authorized
            status = reply.code == 200
                ? String(localized: "Камера отвечает, вход действует")
                : String(localized: "Камера ответила ошибкой, подробности в журнале")
            log.add("HTTPS: get-state: \(reply.summary)")
        case .failure(let error):
            phase = .authorized
            status = error.message
            log.add("HTTPS: get-state: \(error.logText)")
        }
    }

    private func begin(_ text: String) {
        phase = .working
        status = text
        cameraReply = "—"
    }

    private func finishFailed(_ text: String) {
        phase = .failed
        status = text
    }

    // MARK: - Отправка

    struct Reply {
        let code: Int
        let messages: String
        let data: [String: Any]

        // Короткий пересказ ответа без токена: код, сообщение, имена и значения полей Data.
        var summary: String {
            let fields = data.keys.sorted().map { key -> String in
                // Любое поле с «token» в имени (камера пишет имена по-разному) в журнал не попадает.
                key.lowercased().contains("token") ? "\(key)=…" : "\(key)=\(data[key].map { "\($0)" } ?? "")"
            }
            return (["\(code) \(messages)"] + fields).joined(separator: ", ")
        }

        // Для ответа на вход: значения полей не показываем, там могут быть ключи доступа.
        var namesOnly: String {
            (["\(code) \(messages)"] + data.keys.sorted()).joined(separator: ", ")
        }
    }

    struct ReplyError: Error {
        let message: String
        let logText: String
    }

    private func send(path: String, body: [String: Any]?, authorized: Bool,
                      completion: @escaping (Result<Reply, ReplyError>) -> Void) {
        var request = URLRequest(url: baseURL.appendingPathComponent(path), timeoutInterval: Self.timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if authorized, let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
        if let body { request.httpBody = try? JSONSerialization.data(withJSONObject: body) }

        guard let session else {
            completion(.failure(ReplyError(message: String(localized: "Ошибка связи, подробности в журнале"), logText: "нет сеанса, сначала вход")))
            return
        }
        let sentGeneration = generation
        session.dataTask(with: request) { [weak self] data, response, error in
            let result = Self.parse(data: data, response: response, error: error)
            DispatchQueue.main.async {
                guard let self, self.generation == sentGeneration else { return }
                completion(result)
            }
        }.resume()
    }

    private func makeSession(fingerprint: [UInt8]) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        // Камера раздаёт сеть без интернета: запрос не должен уходить в сотовую связь.
        config.allowsCellularAccess = false
        let pinning = CertificatePinning(host: baseURL.host ?? "", fingerprint: fingerprint, log: log)
        return URLSession(configuration: config, delegate: pinning, delegateQueue: nil)
    }

    private static func parse(data: Data?, response: URLResponse?, error: Error?) -> Result<Reply, ReplyError> {
        if let error {
            let ns = error as NSError
            return .failure(ReplyError(message: message(for: ns), logText: "\(ns.domain) \(ns.code) \(ns.localizedDescription)"))
        }
        let http = response as? HTTPURLResponse
        guard let data,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failure(ReplyError(message: String(localized: "Камера ответила не JSON, подробности в журнале"),
                                       logText: "HTTP \(http?.statusCode ?? 0), \(data?.count ?? 0) байт, не JSON"))
        }
        let header = json["Header"] as? [String: Any] ?? [:]
        let code = header["ResponseCode"] as? Int ?? http?.statusCode ?? 0
        let messages = header["Messages"] as? String ?? ""
        let body = json["Data"] as? [String: Any] ?? [:]
        return .success(Reply(code: code, messages: messages, data: body))
    }

    private static func message(for error: NSError) -> String {
        switch error.code {
        case NSURLErrorCancelled, NSURLErrorServerCertificateUntrusted, NSURLErrorSecureConnectionFailed:
            return String(localized: "Сертификат камеры не совпал с отпечатком из Bluetooth")
        case NSURLErrorTimedOut, NSURLErrorCannotConnectToHost, NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost:
            return String(localized: "Камера не отвечает. Телефон в сети камеры? Разрешён ли доступ к локальной сети?")
        default:
            return String(localized: "Ошибка связи, подробности в журнале")
        }
    }
}

// MARK: - Проверка сертификата камеры

// Делегат сеанса. Держит отпечаток неизменным; клиента не держит, поэтому цикла ссылок нет.
private final class CertificatePinning: NSObject, URLSessionDelegate {
    private let host: String
    private let fingerprint: [UInt8]
    private let log: ProbeLog

    init(host: String, fingerprint: [UInt8], log: ProbeLog) {
        self.host = host
        self.fingerprint = fingerprint
        self.log = log
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              challenge.protectionSpace.host == host,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        // Доверяем только сертификату с тем отпечатком, который камера сама сообщила по Bluetooth.
        if matches(trust) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    private func matches(_ trust: SecTrust) -> Bool {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else { return false }
        let digest = Array(SHA256.hash(data: SecCertificateCopyData(leaf) as Data))
        let ok = digest == fingerprint
        log.add("HTTPS: сертификат камеры \(ok ? "совпал" : "НЕ совпал") с отпечатком из Bluetooth")
        return ok
    }
}
