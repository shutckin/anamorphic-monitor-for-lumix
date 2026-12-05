import MetalKit
import SwiftUI
import UIKit

// Вывод кадров камеры через Metal с преобразованием AnamorphicTransform
// и инструментами монитора (пики фокуса, зебра, ложный цвет, лупа).
// Подпись (имя, параметры) менять нельзя: на неё опирается экран монитора.
// Второй источник (картинка по Wi-Fi) необязательный и добавлен в конце.
struct MetalMonitorView: View {
    let live: PTPLiveView
    let transform: AnamorphicTransform
    var tools = MonitorToolSettings()
    var wireless: (any MonitorFrameSource)?

    var body: some View {
        MetalMonitorRepresentable(live: live, wireless: wireless, transform: transform, tools: tools)
    }
}

// Обёртка UIKit-вида для SwiftUI. Возвращает MTKView, а если Metal недоступен — чёрную заглушку с надписью.
private struct MetalMonitorRepresentable: UIViewRepresentable {
    let live: PTPLiveView
    let wireless: (any MonitorFrameSource)?
    let transform: AnamorphicTransform
    let tools: MonitorToolSettings

    func makeCoordinator() -> MetalMonitorCoordinator {
        MetalMonitorCoordinator()
    }

    func makeUIView(context: Context) -> UIView {
        let coordinator = context.coordinator
        guard let renderer = coordinator.renderer else { return MetalUnavailableView() }
        let view = renderer.makeView()
        renderer.update(transform: transform, tools: tools)
        coordinator.attach(to: live, wireless: wireless)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        let coordinator = context.coordinator
        guard let renderer = coordinator.renderer else { return }
        coordinator.attach(to: live, wireless: wireless)
        renderer.update(transform: transform, tools: tools)
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: MetalMonitorCoordinator) {
        coordinator.detach()
    }
}

// Владеет рендером и связью с источником кадров.
// Класс намеренно не привязан к главному потоку: замыкание frameHandler создаётся здесь
// и вызывается на фоновой очереди декодирования.
final class MetalMonitorCoordinator {
    let renderer = MetalRenderer()
    // Слабые ссылки: источники кадров живут дольше экрана и принадлежат сервисам камеры.
    private weak var live: PTPLiveView?
    private weak var wireless: (any MonitorFrameSource)?

    // Подключает рендер к источникам кадров. Повторный вызов с теми же источниками ничего не делает.
    func attach(to live: PTPLiveView, wireless: (any MonitorFrameSource)?) {
        if live !== self.live {
            self.live?.frameHandler = nil
            self.live = live
            live.frameHandler = makeHandler()
        }
        if wireless !== self.wireless {
            self.wireless?.frameHandler = nil
            self.wireless = wireless
            wireless?.frameHandler = makeHandler()
        }
    }

    // Отключает приём кадров, когда экран монитора закрыт.
    func detach() {
        live?.frameHandler = nil
        live = nil
        wireless?.frameHandler = nil
        wireless = nil
    }

    private func makeHandler() -> (CGImage) -> Void {
        let renderer = self.renderer
        return { [weak renderer] image in renderer?.enqueue(image) }
    }
}

// Заглушка на случай, если на устройстве нет Metal или не загрузились шейдеры.
private final class MetalUnavailableView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        addSubview(makeLabel())
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        backgroundColor = .black
        addSubview(makeLabel())
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        subviews.first?.frame = bounds
    }

    private func makeLabel() -> UILabel {
        let label = UILabel()
        label.text = String(localized: "Metal недоступен")
        label.textColor = .white
        label.textAlignment = .center
        label.font = .preferredFont(forTextStyle: .body)
        return label
    }
}
