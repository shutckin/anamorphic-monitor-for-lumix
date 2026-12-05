import SwiftUI

// Инструменты монитора: касание по кнопке в панели или по быстрому переключателю нижнего края,
// долгое нажатие (настройки), включение скопов в анализаторе и лупа.
// Панель и нижний край идут одним путём, поэтому поведение у них одинаковое.
extension MonitorView {
    // Какие инструменты сейчас включены (для подсветки быстрых переключателей).
    var activeTools: Set<MonitorTool> {
        let tools = toolStore.settings
        let transform = store.displayTransform
        return Set(MonitorTool.allCases.filter { $0.isActive(tools: tools, transform: transform) })
    }

    // Desqueeze открывает своё окно, остальные включаются и выключаются одним касанием.
    func handleToolTap(_ tool: MonitorTool) {
        if tool.tapOpensSheet {
            activeSheet = .desqueeze
        } else if tool == .lut, toolStore.settings.lutName == nil {
            // LUT ещё не загружен: вместо пустого переключения сразу окно загрузки.
            activeSheet = .settings(.lut)
        } else {
            resetPan()
            toolStore.settings = tool.toggled(toolStore.settings)
        }
    }

    func openSettings(_ tool: MonitorTool) {
        activeSheet = tool == .desqueeze ? .desqueeze : .settings(tool)
    }

    func syncAnalyzer() {
        services.analyzer.isHistogramEnabled = toolStore.settings.histogramEnabled
        services.analyzer.isWaveformEnabled = toolStore.settings.waveformEnabled
    }

    // MARK: - Лупа

    // Двойное касание: лупа выключена, включаем с центром в точке касания; включена, выключаем.
    func toggleMagnifier(at point: CGPoint) {
        resetPan()
        var tools = toolStore.settings
        tools.magnifyEnabled.toggle()
        if tools.magnifyEnabled { tools.magnifyCenter = point }
        toolStore.settings = tools
    }

    func pan(translation: CGSize, imageSize: CGSize, container: CGSize) {
        guard toolStore.settings.magnifyEnabled, imageSize.width > 0, imageSize.height > 0 else { return }
        let start = panStart ?? toolStore.settings.magnifyCenter
        panStart = start
        panCenter = MonitorMagnifierPan.center(from: start, translation: translation,
                                               imageSize: imageSize, container: container)
    }

    func endPan() {
        if let panCenter, toolStore.settings.magnifyEnabled {
            toolStore.settings.magnifyCenter = panCenter
        }
        resetPan()
    }

    func resetPan() {
        panCenter = nil
        panStart = nil
    }
}
