import SwiftUI

// Карточка «Без провода. Шаг 2: Wi-Fi и вход» в диагностике.
// Телефон входит в сеть камеры вручную через Настройки (автоматическое подключение iOS
// требует платного аккаунта Apple), затем приложение входит в камеру по HTTPS.
struct WiFiLoginCard: View {
    @ObservedObject var ble: LumixBLEClient
    @ObservedObject var http: LumixHTTPClient
    @State private var passwordCopied = false

    var body: some View {
        Card(title: "Без провода. Шаг 2: Wi-Fi и вход", hint: "Сначала шаг 1 и «Включить Wi-Fi камеры»") {
            ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                Text(verbatim: "\(index + 1). \(step)")
                    .font(.footnote)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
            Row(label: "Сеть камеры", value: ble.info.ssid)
            Row(label: "Статус", value: http.status)
            Row(label: "Ответ камеры", value: http.cameraReply)
            buttons
        }
        .onChange(of: ble.info.password) { _, _ in passwordCopied = false }
    }

    private static let steps = [
        String(localized: "Нажмите «Скопировать пароль»."),
        String(localized: "Откройте Настройки → Wi-Fi, выберите сеть камеры и вставьте пароль."),
        String(localized: "Вернитесь сюда и нажмите «Войти в камеру». Если iOS спросит про локальную сеть, разрешите."),
        String(localized: "После входа нажмите «Проверить вход», потом «Скопировать отчёт» вверху.")
    ]

    private var buttons: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(passwordCopied ? String(localized: "Пароль скопирован на 2 минуты") : String(localized: "Скопировать пароль")) {
                copyPassword()
            }
            .disabled(ble.info.password == nil)
            Button(http.phase == .working ? String(localized: "Вхожу…") : String(localized: "Войти в камеру")) {
                login()
            }
            .buttonStyle(.borderedProminent)
            .disabled(fingerprint == nil || http.phase == .working)
            Button("Проверить вход") { http.checkState() }
                .disabled(http.phase != .authorized)
        }
        .padding(.top, 4)
    }

    private var fingerprint: [UInt8]? {
        ble.info.fingerprint.flatMap(LumixBLECodec.bytes(hex:))
    }

    private func copyPassword() {
        guard let password = ble.info.password else { return }
        CameraWiFiPassword.copy(password)
        passwordCopied = true
        // Через 2 минуты пароль из буфера исчезнет, подпись кнопки возвращается.
        DispatchQueue.main.asyncAfter(deadline: .now() + CameraWiFiPassword.lifetime) { passwordCopied = false }
    }

    private func login() {
        guard let fingerprint else { return }
        http.login(fingerprint: fingerprint, uuid: LumixBLEClient.appUUIDHex(), friendlyName: LumixBLEClient.friendlyName)
    }
}
