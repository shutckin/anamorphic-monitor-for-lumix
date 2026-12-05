import SwiftUI

// Главный экран — полевой монитор. Картинка камеры на весь экран; по краям кадра, как на кинокамере,
// значения камеры: сверху ISO, выдержка, баланс белого и состояние; снизу диафрагма, быстрые
// переключатели инструментов, desqueeze, кнопка «Инструменты» и запись. Касание по значению открывает у этого края
// панель со стрелками и популярными значениями. Инструменты открываются по кнопке.
// Касание или смахивание по картинке прячет всё ради чистой картинки, двойное касание — лупа,
// перетаскивание при лупе — её сдвиг.
// Инструменты и лупа: MonitorView+Tools.swift.
// Сам экран камеру не слушает: кадры и значения камеры обновляются часто, поэтому за ними следят
// только маленькие вложенные виды (края кадра, подсказка «нет картинки», скопы, панель значения).
struct MonitorView: View {
    let services: CameraServices

    @StateObject var store: LensPresetStore
    @StateObject var toolStore = MonitorToolStore()
    @State private var chromeMode = MonitorChromeMode.edges
    @State private var panel: MonitorPanel?
    @State private var showsCircle = false
    @State var activeSheet: MonitorSheet?
    // Размеры кадра по кабелю и по Wi-Fi. Wi-Fi даёт .zero, пока его картинки нет, и кабель его останавливает,
    // поэтому ненулевой размер Wi-Fi значит, что на экране кадры Wi-Fi.
    @State private var cableSourceSize: CGSize = .zero
    @State private var wirelessSourceSize: CGSize = .zero
    // Центр лупы во время перетаскивания. В хранилище пишется только в конце жеста,
    // чтобы не сохранять настройки 60 раз в секунду.
    @State var panCenter: CGPoint?
    @State var panStart: CGPoint?

    init(services: CameraServices) {
        self.services = services
        _store = StateObject(wrappedValue: LensPresetStore(log: services.log))
    }

    // Настройки, которые уходят в рендер и наложения (с учётом идущего перетаскивания лупы).
    private var renderTools: MonitorToolSettings {
        var tools = toolStore.settings
        if let panCenter { tools.magnifyCenter = panCenter }
        return tools
    }

    private var sourceSize: CGSize {
        wirelessSourceSize == .zero ? cableSourceSize : wirelessSourceSize
    }

    var body: some View {
        GeometryReader { geometry in
            let isLandscape = geometry.size.width > geometry.size.height
            ZStack {
                MonitorImageLayer(
                    live: services.live,
                    wireless: services.wifiStream,
                    transform: store.displayTransform,
                    tools: renderTools,
                    sourceSize: sourceSize,
                    showsCircle: showsCircle,
                    onSingleTap: handleImageTap,
                    onDoubleTap: toggleMagnifier(at:),
                    onPanChanged: pan(translation:imageSize:container:),
                    onPanEnded: endPan,
                    onSwipe: toggleClean
                )
                MonitorNoSignalView(ptp: services.ptp, live: services.live, wifi: services.wifiStream,
                                    onWireless: { activeSheet = .wireless })
                MonitorScopesLayer(
                    analyzer: services.analyzer,
                    tools: toolStore.settings,
                    isLandscape: isLandscape,
                    topInset: chromeMode.showsEdges ? MonitorTopBar.height + 8 : 8
                )
                MonitorChromeLayer(
                    isLandscape: isLandscape,
                    showsEdges: chromeMode.showsEdges,
                    panelEdge: panelEdge,
                    panelIsTrailing: isLandscape && panel == .tools,
                    topBar: { topBar },
                    bottomBar: { bottomBar },
                    panel: { panelContent(isLandscape: isLandscape) },
                    toast: {
                        VStack(spacing: 0) {
                            CameraErrorToastHost(settings: services.settings)
                            RecordingErrorToastHost(recording: services.recording)
                        }
                    }
                )
            }
        }
        .background(Color.black.ignoresSafeArea())
        .statusBarHidden(!chromeMode.showsEdges)
        .persistentSystemOverlays(chromeMode.showsEdges ? .automatic : .hidden)
        .onAppear {
            startLiveIfNeeded()
            syncAnalyzer()
        }
        .onReceive(services.ptp.$isReady.removeDuplicates().dropFirst()) { ready in
            handleReadyChange(ready)
        }
        .onReceive(services.live.$sourceSize.removeDuplicates()) { size in
            cableSourceSize = size
            store.updateSourceSize(sourceSize)
        }
        .onReceive(services.wifiStream.$sourceSize.removeDuplicates()) { size in
            wirelessSourceSize = size
            store.updateSourceSize(sourceSize)
        }
        .modifier(ScreenBrightnessBoost(screenMax: toolStore.settings.wantsScreenMax,
                                        hdr: toolStore.settings.wantsHDRBoost,
                                        log: services.log))
        .onChange(of: toolStore.settings.histogramEnabled) { syncAnalyzer() }
        .onChange(of: toolStore.settings.waveformEnabled) { syncAnalyzer() }
        // После закрытия любого окна (в том числе диагностики) снова проверяем автозапуск картинки.
        .sheet(item: $activeSheet, onDismiss: startLiveIfNeeded) { sheet in
            MonitorSheetContent(sheet: sheet, services: services, store: store,
                                toolSettings: $toolStore.settings, showsCircle: $showsCircle)
        }
    }

    // MARK: - Края кадра

    private var topBar: some View {
        MonitorTopBar(
            ptp: services.ptp,
            live: services.live,
            wifi: services.wifiStream,
            settings: services.settings,
            openSetting: openSetting,
            onSelect: { selectCamera($0, edge: .top) },
            recording: services.recording,
            isRecordingOpen: panel == .recording,
            onRecording: { setPanel(panel == .recording ? nil : .recording) },
            onDiagnostics: { activeSheet = .diagnostics },
            onWireless: { activeSheet = .wireless }
        )
    }

    private var bottomBar: some View {
        MonitorBottomBar(
            settings: services.settings,
            desqueezeText: MonitorBottomBar.desqueezeText(for: store.displayTransform),
            presetName: selectedPresetName,
            activeTools: activeTools,
            activeToolCount: MonitorToolbar.activeCount(tools: toolStore.settings, transform: store.displayTransform),
            isToolsOpen: panel == .tools,
            openSetting: openSetting,
            onSelect: { selectCamera($0, edge: .bottom) },
            onToolTap: handleToolTap,
            onToolSettings: openSettings,
            onDesqueeze: { activeSheet = .desqueeze },
            onTools: toggleTools
        )
    }

    // MARK: - Панели

    private var panelEdge: MonitorEdge? {
        switch panel {
        case .tools: return .bottom
        case .camera(_, let edge): return edge
        case .recording: return .top
        case nil: return nil
        }
    }

    private var openSetting: CameraSetting? {
        if case .camera(let setting, _) = panel { return setting }
        return nil
    }

    @ViewBuilder
    private func panelContent(isLandscape: Bool) -> some View {
        switch panel {
        case .tools:
            MonitorToolbar(
                tools: toolStore.settings,
                transform: store.displayTransform,
                isLandscape: isLandscape,
                onTap: handleToolTap,
                onSettings: openSettings
            )
        case .camera(let setting, _):
            CameraValueChanger(settings: services.settings, setting: setting, onClose: closePanel)
                .id(setting)
        case .recording:
            RecordingSettingsPanel(recording: services.recording, settings: services.settings,
                                   onClose: closePanel)
        case nil:
            EmptyView()
        }
    }

    // Касание по значению: открыть панель у этого края; повторное касание по тому же значению — закрыть.
    private func selectCamera(_ setting: CameraSetting, edge: MonitorEdge) {
        let pair: Set<CameraSetting> = [.whiteBalance, .kelvin]
        let isSame = openSetting.map { $0 == setting || (pair.contains($0) && pair.contains(setting)) } ?? false
        setPanel(isSame ? nil : .camera(setting, edge))
    }

    private func toggleTools() {
        setPanel(panel == .tools ? nil : .tools)
    }

    private func closePanel() {
        setPanel(nil)
    }

    private func setPanel(_ newValue: MonitorPanel?) {
        withAnimation(.easeInOut(duration: 0.2)) { panel = newValue }
    }

    // MARK: - Подписи

    private var selectedPresetName: String? {
        guard let id = store.selectedPresetID else { return nil }
        return store.allPresets.first(where: { $0.id == id })?.name
    }

    // MARK: - Касания по картинке

    // Открыта панель — касание её закрывает; иначе прячет или возвращает края кадра.
    private func handleImageTap() {
        if panel != nil {
            closePanel()
        } else {
            toggleClean()
        }
    }

    // Края кадра ↔ чистая картинка. В чистом режиме закрываются и панели.
    private func toggleClean() {
        withAnimation(.easeInOut(duration: 0.2)) {
            panel = nil
            chromeMode = chromeMode.toggled
        }
    }
}
