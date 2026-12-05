import SwiftUI

// Карточка «Беспроводное подключение, шаг 1: Bluetooth» в диагностике.
// Находит камеру, регистрирует телефон и показывает данные сети камеры.
// Пароль скрыт, пока его не попросят показать.
struct BluetoothCard: View {
    @ObservedObject var client: LumixBLEClient
    @State private var showPassword = false

    var body: some View {
        Card(title: "Без провода. Шаг 1: Bluetooth", hint: "Камера: меню Bluetooth, режим привязки (Pairing)") {
            Row(label: "Статус", value: client.status)
            Row(label: "Камера", value: client.connectedName)
            controls
            if client.phase == .scanning || (client.phase == .idle && !client.cameras.isEmpty) {
                cameraList
            }
            if client.info != LumixBLEClient.CameraInfo() {
                details
            }
        }
        // Новый пароль всегда сначала скрыт.
        .onChange(of: client.info.password) { _, _ in showPassword = false }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button(client.phase == .scanning ? String(localized: "Ищу…") : String(localized: "Найти камеру")) {
                client.startScan()
            }
            .buttonStyle(.borderedProminent)
            .disabled(client.phase == .scanning || isBusy)
            if client.phase == .ready {
                Button("Включить Wi-Fi камеры") { client.startCameraWiFi() }
            }
            if isBusy || client.phase == .ready || client.phase == .wifiOn {
                Button("Отключить") { client.disconnect() }
            }
        }
        .padding(.top, 4)
    }

    private var cameraList: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(client.cameras) { camera in
                Button {
                    client.connect(camera)
                } label: {
                    HStack {
                        Text(camera.name)
                        Spacer(minLength: 8)
                        Text(camera.isPairingMode ? String(localized: "привязка") : String(localized: "уже привязана"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            Row(label: "Модель", value: client.info.model)
            Row(label: "Прошивка", value: client.info.firmware)
            Row(label: "Серийный номер", value: client.info.serial)
            Row(label: "Регион", value: client.info.destination)
            Row(label: "Сеть Wi-Fi", value: client.info.ssid)
            Row(label: "Пароль Wi-Fi", value: passwordText)
            if client.info.password != nil {
                Button(showPassword ? String(localized: "Скрыть пароль") : String(localized: "Показать пароль")) {
                    showPassword.toggle()
                }
                .font(.footnote)
            }
            Row(label: "Отпечаток сертификата", value: client.info.fingerprint.map { "\($0.prefix(16))…" } ?? "—")
        }
        .padding(.top, 4)
    }

    private var passwordText: String {
        guard let password = client.info.password else { return "—" }
        return showPassword ? password : String(repeating: "•", count: password.count)
    }

    private var isBusy: Bool {
        [.connecting, .registering, .wifiStarting].contains(client.phase)
    }
}
