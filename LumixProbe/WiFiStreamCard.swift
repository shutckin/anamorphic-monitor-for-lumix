import SwiftUI

// Карточка «Без провода. Шаг 3: картинка» в диагностике.
// Запускает поток живой картинки камеры по Wi-Fi и показывает кадры как есть, без обработки.
struct WiFiStreamCard: View {
    @ObservedObject var ble: LumixBLEClient
    @ObservedObject var http: LumixHTTPClient
    @ObservedObject var stream: LumixLiveStream

    var body: some View {
        Card(title: "Без провода. Шаг 3: картинка", hint: "Сначала шаг 2: «Войти в камеру»") {
            picture
            Row(label: "Статус", value: stream.status)
            Row(label: "Кадр", value: stream.frameSize)
            Row(label: "Размеры камеры", value: sizeOptions)
            Row(label: "Реальная частота", value: stream.fps > 0 ? fpsText : "—")
            Row(label: "Пакетов / кадров / битых", value: "\(stream.stats.packets) / \(stream.stats.frames) / \(stream.stats.broken)")
            button
        }
    }

    @ViewBuilder
    private var picture: some View {
        if let frame = stream.frame {
            Image(uiImage: frame)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    private var button: some View {
        Button(isRunning ? String(localized: "Остановить картинку") : String(localized: "Запустить картинку")) {
            if isRunning {
                stream.stop()
            } else if let fingerprint {
                stream.start(fingerprint: fingerprint)
            }
        }
        .buttonStyle(.borderedProminent)
        .disabled(!isRunning && (http.phase != .authorized || fingerprint == nil))
        .padding(.top, 4)
    }

    private var isRunning: Bool {
        stream.phase == .starting || stream.phase == .streaming
    }

    private var sizeOptions: String {
        stream.sizer.options.isEmpty ? "—" : stream.sizer.options.joined(separator: ", ")
    }

    private var fingerprint: [UInt8]? {
        ble.info.fingerprint.flatMap(LumixBLECodec.bytes(hex:))
    }

    private var fpsText: String {
        let value = String(format: "%.1f", stream.fps)
        return String(localized: "\(value) к/с")
    }
}
