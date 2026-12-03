import SwiftUI

// Точка входа. Главный экран — монитор с desqueeze; пробник остался экраном «Диагностика».
// Картинка идёт по протоколу управления камерой (PTP, фирменные команды Panasonic):
// путь «веб-камера» (UVC) iPhone приложениям не даёт, это проверено на железе.
@main
struct LumixProbeApp: App {
    // Делегат отдаёт системе разрешённые ориентации (фиксация ориентации экрана).
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var services = CameraServices()

    var body: some Scene {
        WindowGroup {
            MonitorView(services: services)
                .preferredColorScheme(.dark)
                .onAppear {
                    OrientationLock.shared.log = services.log
                    OrientationLock.shared.reapply()
                    services.start()
                }
        }
    }
}
