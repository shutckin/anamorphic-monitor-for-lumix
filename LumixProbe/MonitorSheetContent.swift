import SwiftUI

// Содержимое окна поверх монитора: desqueeze, диагностика или настройки инструмента.
struct MonitorSheetContent: View {
    let sheet: MonitorSheet
    let services: CameraServices
    @ObservedObject var store: LensPresetStore
    @Binding var toolSettings: MonitorToolSettings
    @Binding var showsCircle: Bool

    var body: some View {
        switch sheet {
        case .desqueeze:
            MonitorDesqueezeSheet(store: store, showsCircle: $showsCircle)
        case .diagnostics:
            DiagnosticsView(services: services)
        case .wireless:
            WirelessConnectView(connector: services.wireless, ble: services.ble, stream: services.wifiStream)
        case .settings(let tool):
            MonitorToolSettingsView(tool: tool, settings: $toolSettings)
        }
    }
}
