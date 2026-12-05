// Перечисления главного экрана: открытое окно, открытая панель и видимость краёв кадра.

// Какое окно открыто поверх монитора.
enum MonitorSheet: Identifiable, Equatable {
    case desqueeze
    case diagnostics
    case wireless
    case settings(MonitorTool)

    var id: String {
        switch self {
        case .desqueeze: return "desqueeze"
        case .diagnostics: return "diagnostics"
        case .wireless: return "wireless"
        case .settings(let tool): return "settings-\(tool.rawValue)"
        }
    }
}

// Какая панель открыта поверх картинки (одна за раз).
enum MonitorPanel: Equatable, Hashable {
    case tools                              // панель инструментов по кнопке «Инструменты»
    case camera(CameraSetting, MonitorEdge) // изменение значения камеры у того края, откуда его открыли
    case recording                          // настройки записи (тип файла) у верхнего края
}

// Край кадра, у которого стоит значение и открывается его панель.
enum MonitorEdge: Equatable, Hashable {
    case top, bottom
}

// Что видно поверх картинки. Касание или смахивание по картинке переключает края и чистую картинку.
enum MonitorChromeMode: Equatable {
    case edges   // значения по верхнему и нижнему краю кадра
    case clean   // чистая картинка, без единой надписи

    var toggled: MonitorChromeMode { self == .edges ? .clean : .edges }
    var showsEdges: Bool { self == .edges }
}
