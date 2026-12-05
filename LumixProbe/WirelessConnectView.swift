import SwiftUI

// Окно «Без провода» из монитора: одна главная кнопка, дальше приложение ведёт по шагам само.
// Единственный ручной шаг — войти в сеть камеры в Настройках (автоматически iOS позволяет
// только с платным аккаунтом разработчика). Когда картинка пошла, окно закрывается.
struct WirelessConnectView: View {
    @ObservedObject var connector: WirelessConnector
    @ObservedObject var ble: LumixBLEClient
    @ObservedObject var stream: LumixLiveStream

    @Environment(\.dismiss) private var dismiss
    @State private var passwordCopied = false
    // Окно открыли, когда картинка уже шла: тогда само не закрываемся, человек пришёл отключить.
    @State private var openedWhileStreaming = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    if connector.stage == .joinWiFi {
                        joinSteps
                    }
                    actions
                    if connector.stage == .streaming {
                        WirelessSizePicker(sizer: stream.sizer, frameSize: stream.frameSize,
                                           onChoose: stream.changeSize)
                    }
                    Text("По Wi-Fi пока идёт только картинка. ISO, выдержка, баланс белого и запись работают по кабелю.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
            }
            .navigationTitle("Без провода")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color(white: 0.09))
        .presentationDragIndicator(.visible)
        .onAppear { openedWhileStreaming = connector.stage == .streaming }
        .onChange(of: connector.stage) { _, stage in
            if stage == .streaming, !openedWhileStreaming { dismiss() }
            if stage != .joinWiFi { passwordCopied = false }
        }
    }

    // MARK: - Состояние

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            icon
                .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var icon: some View {
        if isWorking {
            ProgressView()
        } else {
            Image(systemName: iconName)
                .font(.title2)
                .foregroundStyle(iconColor)
        }
    }

    private var isWorking: Bool {
        switch connector.stage {
        case .searching, .connecting, .startingWiFi, .loggingIn, .startingPicture: return true
        default: return false
        }
    }

    private var iconName: String {
        switch connector.stage {
        case .streaming: return "wifi"
        case .failed: return "exclamationmark.triangle"
        case .cableConnected: return "cable.connector"
        default: return "wifi"
        }
    }

    private var iconColor: Color {
        switch connector.stage {
        case .streaming: return Color(red: 0.35, green: 0.85, blue: 0.45)
        case .failed: return Color(red: 1.0, green: 0.72, blue: 0.25)
        default: return .white.opacity(0.85)
        }
    }

    private var title: String {
        switch connector.stage {
        case .idle: return String(localized: "Картинка с камеры по Wi-Fi")
        case .cableConnected: return String(localized: "Камера подключена кабелем")
        case .searching: return String(localized: "Ищу камеру по Bluetooth…")
        case .connecting(let name): return String(localized: "Подключаюсь к «\(name)»…")
        case .startingWiFi: return String(localized: "Включаю сеть Wi-Fi камеры…")
        case .joinWiFi: return String(localized: "Подключите телефон к сети камеры")
        case .loggingIn: return String(localized: "Вхожу в камеру…")
        case .startingPicture: return String(localized: "Запускаю картинку…")
        case .streaming: return String(localized: "Картинка идёт по Wi-Fi")
        case .failed: return String(localized: "Не получилось подключиться")
        }
    }

    private var detail: String {
        switch connector.stage {
        case .idle:
            return String(localized: "Включите камеру. Bluetooth на телефоне должен быть включён.")
        case .cableConnected:
            return String(localized: "Пока камера подключена кабелем, картинка идёт по нему. Отключите кабель, чтобы работать по Wi-Fi.")
        case .searching:
            return String(localized: "Камера должна быть включена и рядом с телефоном.")
        case .connecting:
            return String(localized: "Если iOS спросит про пару с камерой, нажмите «Создать пару».")
        case .startingWiFi:
            return String(localized: "Обычно это занимает пару секунд.")
        case .joinWiFi:
            return connector.loginHint ?? String(localized: "Если телефон уже входил в эту сеть, подождите несколько секунд: он может подключиться сам.")
        case .loggingIn:
            return String(localized: "Если iOS спросит про доступ к локальной сети, разрешите.")
        case .startingPicture:
            // Что сейчас делает поток: перевожу камеру в режим съёмки, открываю канал, жду кадры.
            return stream.status
        case .streaming:
            return String(localized: "Монитор показывает картинку с камеры по Wi-Fi.")
        case .failed(let reason):
            return reason
        }
    }

    // MARK: - Сеть камеры

    private var joinSteps: some View {
        VStack(alignment: .leading, spacing: 10) {
            step(1, String(localized: "Нажмите «Скопировать пароль»."))
            step(2, String(localized: "Откройте Настройки → Wi-Fi и выберите сеть «\(ble.info.ssid)». Вставьте пароль."))
            step(3, String(localized: "Вернитесь сюда: вход и картинка запустятся сами."))
            Button(passwordCopied ? String(localized: "Пароль скопирован на 2 минуты") : String(localized: "Скопировать пароль")) {
                copyPassword()
            }
            .buttonStyle(.bordered)
            .disabled(ble.info.password == nil)
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        Text(verbatim: "\(number). \(text)")
            .font(.subheadline)
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
    }

    private func copyPassword() {
        guard let password = ble.info.password else { return }
        CameraWiFiPassword.copy(password)
        passwordCopied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + CameraWiFiPassword.lifetime) { passwordCopied = false }
    }

    // MARK: - Кнопки

    @ViewBuilder
    private var actions: some View {
        switch connector.stage {
        case .idle, .failed, .cableConnected:
            Button("Подключить по Wi-Fi") { connector.begin() }
                .buttonStyle(.borderedProminent)
        case .joinWiFi:
            Button("Я подключился, войти") { connector.login() }
                .buttonStyle(.borderedProminent)
            cancelButton
        case .streaming:
            Button("Отключить Wi-Fi", role: .destructive) { connector.disconnect() }
                .buttonStyle(.bordered)
        default:
            cancelButton
        }
    }

    private var cancelButton: some View {
        Button("Отменить") { connector.disconnect() }
            .buttonStyle(.bordered)
    }
}
