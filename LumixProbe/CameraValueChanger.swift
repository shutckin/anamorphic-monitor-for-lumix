import SwiftUI

// Панель изменения значения камеры прямо поверх картинки, у того края, где стоит значение.
// Картинка остаётся видна, поэтому результат (баланс белого, выдержка) виден сразу.
// Посередине крупное значение, стрелки по бокам переходят к соседнему значению из списка камеры
// и сразу ставят его. Ниже популярные значения, по кнопке «Все» — полный список.
// У баланса белого в шапке переключатель «Режим / Температура».
struct CameraValueChanger: View {
    @ObservedObject var settings: CameraSettingsModel
    let onClose: () -> Void

    @State private var setting: CameraSetting
    // Значение, которое уже видно в панели, но камера его ещё не подтвердила.
    @State private var target: CameraValue?
    // Отложенная отправка в камеру: при быстрых нажатиях уходит только последнее значение.
    @State private var applyWork: DispatchWorkItem?
    @State private var showsAll = false
    // Причина неудачного чтения списка. Запоминаем у себя: модель сбрасывает ошибку через несколько секунд.
    @State private var loadFailure: String?

    private static let applyDelay = 0.15

    init(settings: CameraSettingsModel, setting: CameraSetting, onClose: @escaping () -> Void) {
        self.settings = settings
        self.onClose = onClose
        _setting = State(initialValue: setting)
    }

    private var isWhiteBalancePair: Bool { setting == .whiteBalance || setting == .kelvin }
    // Список камеры, разложенный по шкале, чтобы стрелки шли по порядку.
    private var options: [CameraValue]? {
        settings.options[setting].map { CameraPopularValues.ordered(for: setting, $0) }
    }
    private var shown: CameraValue? { target ?? settings.status.values[setting] }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        VStack(spacing: 8) {
            CameraChangerHeader(
                setting: $setting,
                showsAllToggle: canToggleAll,
                showsAll: $showsAll,
                onClose: onClose
            )
            content
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        // Полупрозрачная подложка без матового стекла: картинка просвечивает, но плотнее, чем у краёв кадра.
        .background(shape.fill(Color.black.opacity(0.55)))
        .clipShape(shape)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .sensoryFeedback(.selection, trigger: target?.raw)
        .onAppear(perform: reload)
        .onDisappear(perform: flush)
        .onChange(of: setting) { old, _ in switchSetting(from: old) }
        .onChange(of: settings.lastError) {
            // Камера не приняла значение (или не подключена): возвращаем то, что на камере на самом деле.
            if applyWork == nil, settings.pending != setting { target = nil }
            rememberFailure()
        }
        .onChange(of: settings.pending) { old, new in
            guard old == setting, new == nil else { return }
            // Камера закончила: дальше верим её значению (она могла отказать или поправить его).
            if applyWork == nil { target = nil }
            rememberFailure()
        }
    }

    // MARK: - Состояния

    @ViewBuilder
    private var content: some View {
        if let options {
            if options.isEmpty {
                CameraChangerMessage(title: String(localized: "Камера сейчас не даёт менять эту настройку"),
                                     hint: Self.emptyHint(for: setting))
            } else {
                values(options)
            }
        } else if settings.pending != setting, let error = loadFailure {
            VStack(spacing: 4) {
                CameraChangerMessage(title: error, hint: nil)
                Button("Прочитать снова", action: reload)
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
            }
        } else {
            HStack(spacing: 10) {
                ProgressView()
                Text("Читаю значения камеры")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.7))
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .accessibilityElement(children: .combine)
        }
    }

    private func values(_ options: [CameraValue]) -> some View {
        let popular = CameraPopularValues.pick(for: setting, from: options)
        let index = currentIndex(in: options)
        return VStack(spacing: 6) {
            CameraStepperRow(
                title: setting.title,
                value: shown?.label,
                isApplying: settings.pending == setting && target != nil,
                canStepBack: index.map { $0 > 0 } ?? true,
                canStepForward: index.map { $0 < options.count - 1 } ?? true,
                onStep: { step($0, in: options) }
            )
            if showsAll || popular.isEmpty {
                CameraAllValuesGrid(values: options, selectedRaw: shown?.raw) { apply($0, delay: 0) }
            } else {
                CameraPopularRow(values: popular, selectedRaw: shown?.raw) { apply($0, delay: 0) }
            }
        }
    }

    // Кнопка «Все» нужна, только если популярные — не весь список.
    private var canToggleAll: Bool {
        guard let options, !options.isEmpty else { return false }
        let popular = CameraPopularValues.pick(for: setting, from: options)
        return !popular.isEmpty && popular.count < options.count
    }

    // MARK: - Стрелки и отправка в камеру

    private func currentIndex(in options: [CameraValue]) -> Int? {
        guard let raw = shown?.raw else { return nil }
        return options.firstIndex(where: { $0.raw == raw })
    }

    // Текущего значения нет в списке — стрелка начинает с края списка.
    private func step(_ delta: Int, in options: [CameraValue]) {
        guard !options.isEmpty else { return }
        let next: Int
        if let index = currentIndex(in: options) {
            next = index + delta
        } else {
            next = delta > 0 ? 0 : options.count - 1
        }
        guard options.indices.contains(next) else { return }
        apply(options[next], delay: Self.applyDelay)
    }

    // Значение сразу видно в панели; в камеру уходит после короткой паузы (или сразу, если delay = 0).
    private func apply(_ value: CameraValue, delay: Double) {
        target = value
        applyWork?.cancel()
        let model = settings
        let current = setting
        let work = DispatchWorkItem { model.set(current, to: value) }
        applyWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard !work.isCancelled else { return }
            applyWork = nil
            work.perform()
        }
    }

    // Отправить отложенное значение немедленно (при закрытии панели или смене настройки).
    private func flush() {
        guard let work = applyWork else { return }
        applyWork = nil
        work.perform()
        work.cancel()
    }

    private func switchSetting(from old: CameraSetting) {
        flush()
        target = nil
        showsAll = false
        reload()
    }

    // MARK: - Чтение списка

    private func reload() {
        loadFailure = nil
        settings.loadOptions(for: setting)
    }

    // Ошибка пришла или чтение закончилось, а списка так и нет: значит, не удалось прочитать именно его.
    private func rememberFailure() {
        guard options == nil, settings.pending != setting else { return }
        loadFailure = settings.lastError ?? String(localized: "Не удалось прочитать значения камеры")
    }

    private static func emptyHint(for setting: CameraSetting) -> String? {
        switch setting {
        case .kelvin: return String(localized: "Выберите на камере баланс белого K1–K4")
        case .shutter, .aperture, .iso: return String(localized: "Возможно, это значение задано режимом съёмки")
        case .whiteBalance, .exposureComp: return nil
        }
    }
}
