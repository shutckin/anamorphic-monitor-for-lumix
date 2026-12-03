import AVFoundation
import SwiftUI
import UIKit

// Окно живой картинки для пути UVC. Использует системный слой предпросмотра:
// для пробника этого достаточно, свой Metal-рендер появится на следующем этапе.
struct PreviewView: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.backgroundColor = .black
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {}
}

final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var previewLayer: AVCaptureVideoPreviewLayer {
        // layerClass выше гарантирует нужный тип слоя.
        layer as! AVCaptureVideoPreviewLayer
    }
}
