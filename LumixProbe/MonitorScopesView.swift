import SwiftUI

// Скопы в правом верхнем углу: гистограмма и/или волновой монитор друг под другом.
// Следит за анализатором только этот вид (результат приходит ~5 раз в секунду).
// Касания не перехватывает: по картинке под скопами по-прежнему работает касание и лупа.
struct MonitorScopesView: View {
    @ObservedObject var analyzer: FrameAnalyzer
    let showsHistogram: Bool
    let showsWaveform: Bool
    let isLandscape: Bool

    private var size: CGSize {
        isLandscape ? CGSize(width: 200, height: 100) : CGSize(width: 168, height: 84)
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if showsHistogram {
                panel { HistogramView(data: analyzer.histogram) }
                    .accessibilityLabel("Гистограмма")
            }
            if showsWaveform {
                panel { WaveformView(image: analyzer.waveform) }
                    .accessibilityLabel("Волновой монитор")
            }
        }
        .allowsHitTesting(false)
    }

    private func panel<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return content()
            .frame(width: size.width, height: size.height)
            .background(shape.fill(Color.black.opacity(0.55)))
            .clipShape(shape)
            .overlay(shape.stroke(Color.white.opacity(0.12), lineWidth: 0.5))
    }
}

// Слой скопов: в правом верхнем углу под верхним краем, только когда включён хотя бы один скоп.
// Остаётся на экране и в чистом режиме.
struct MonitorScopesLayer: View {
    let analyzer: FrameAnalyzer
    let tools: MonitorToolSettings
    let isLandscape: Bool
    let topInset: CGFloat

    var body: some View {
        if tools.histogramEnabled || tools.waveformEnabled {
            VStack {
                HStack {
                    Spacer(minLength: 0)
                    MonitorScopesView(
                        analyzer: analyzer,
                        showsHistogram: tools.histogramEnabled,
                        showsWaveform: tools.waveformEnabled,
                        isLandscape: isLandscape
                    )
                }
                Spacer(minLength: 0)
            }
            .padding(.top, topInset)
            .padding(.trailing, 8)
            .allowsHitTesting(false)
        }
    }
}
