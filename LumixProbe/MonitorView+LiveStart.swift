import SwiftUI

// Автозапуск живой картинки: камера готова — картинка включается, камера пропала — выключается.
extension MonitorView {
    // Камера готова — включаем живое изображение; камера пропала — выключаем.
    // Издатель @Published срабатывает до записи нового значения, поэтому опираемся на `ready`, а не на ptp.isReady.
    func handleReadyChange(_ ready: Bool) {
        if ready {
            guard !services.live.isRunning else { return }
            services.live.start(camera: services.ptp.connectedCamera)
        } else if services.live.isRunning {
            services.live.stop()
        }
    }

    func startLiveIfNeeded() {
        guard services.ptp.isReady, !services.live.isRunning else { return }
        services.live.start(camera: services.ptp.connectedCamera)
    }
}
