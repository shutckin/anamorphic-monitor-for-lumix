import CoreGraphics

// Источник кадров для Metal-рендера монитора: кабель (PTPLiveView) или Wi-Fi (LumixLiveStream).
// Рендер подключается к обоим сразу; одновременно кадры идёт только от одного,
// потому что при подключении кабеля картинка по Wi-Fi останавливается (CameraServices).
protocol MonitorFrameSource: AnyObject {
    // Вызывается на фоновой очереди декодирования источника.
    var frameHandler: ((CGImage) -> Void)? { get set }
}

extension PTPLiveView: MonitorFrameSource {}
extension LumixLiveStream: MonitorFrameSource {}
