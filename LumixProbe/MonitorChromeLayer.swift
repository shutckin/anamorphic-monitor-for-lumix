import SwiftUI

// Раскладка поверх картинки с учётом безопасных зон, одинаковая в портрете и в альбоме:
// сверху и снизу тонкие полупрозрачные края кадра (чёрный 30%, без размытия) со значениями камеры,
// панель (инструменты или изменение значения) открывается у своего края,
// сообщение об ошибке — над нижней панелью или над нижним краем.
// В чистом режиме не показывается ничего.
// Пустое место между краями касания не перехватывает — они уходят в слой картинки.
struct MonitorChromeLayer<TopBar: View, BottomBar: View, Panel: View, Toast: View>: View {
    let isLandscape: Bool
    let showsEdges: Bool
    // У какого края открыта панель; nil — панели нет.
    let panelEdge: MonitorEdge?
    // Панель прижата вправо (инструменты в альбоме), иначе по центру.
    let panelIsTrailing: Bool
    @ViewBuilder let topBar: () -> TopBar
    @ViewBuilder let bottomBar: () -> BottomBar
    @ViewBuilder let panel: () -> Panel
    @ViewBuilder let toast: () -> Toast

    // В альбоме панель не растягивается на всю ширину, чтобы кадр оставался виден.
    private static var landscapePanelWidth: CGFloat { 520 }
    // Плотность подложки краёв: картинка просвечивает, подписи читаются благодаря тени.
    private static var barOpacity: Double { 0.3 }

    var body: some View {
        VStack(spacing: 0) {
            if showsEdges {
                topBar()
                    .barTextShadow()
                    .background { barBackground(edge: .top) }
                    .transition(.move(edge: .top).combined(with: .opacity))
                if panelEdge == .top {
                    panelSlot
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                Spacer(minLength: 0)
                toast()
                if panelEdge == .bottom {
                    panelSlot
                        .padding(.bottom, 8)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                bottomBar()
                    .barTextShadow()
                    .background { barBackground(edge: .bottom) }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                Spacer(minLength: 0)
            }
        }
    }

    private var panelSlot: some View {
        panel()
            .frame(maxWidth: isLandscape ? Self.landscapePanelWidth : .infinity)
            .frame(maxWidth: .infinity, alignment: panelIsTrailing ? .trailing : .center)
            .padding(.horizontal, 8)
    }

    // Полупрозрачная подложка края без размытия: картинка под ней видна.
    // Уходит под вырез или полоску «домой» и до краёв экрана.
    private func barBackground(edge: MonitorEdge) -> some View {
        Rectangle()
            .fill(Color.black.opacity(Self.barOpacity))
            .overlay(alignment: edge == .top ? .bottom : .top) {
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 0.5)
            }
            .ignoresSafeArea(edges: edge == .top ? [.top, .horizontal] : [.bottom, .horizontal])
    }
}

private extension View {
    // Лёгкая тень под надписями краёв, чтобы они читались на светлой картинке.
    // Ставится до подложки, иначе тень получила бы и сама подложка.
    func barTextShadow() -> some View {
        shadow(color: .black.opacity(0.55), radius: 1.5, x: 0, y: 0.5)
    }
}
