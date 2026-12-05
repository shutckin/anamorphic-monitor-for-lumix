import SwiftUI

// Компактное окно настроек одного инструмента (открывается долгим нажатием на кнопку панели
// или на быстрый переключатель нижнего края). Настройки сразу пишутся в MonitorToolStore и запоминаются.
struct MonitorToolSettingsView: View {
    let tool: MonitorTool
    @Binding var settings: MonitorToolSettings

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    content
                }
                .padding(16)
            }
            .navigationTitle(tool.fullTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
        .presentationBackground(Color(white: 0.09))
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder
    private var content: some View {
        switch tool {
        case .lut: MonitorLUTSettings(settings: $settings)
        case .peaking: peakingSettings
        case .zebra: zebraSettings
        case .falseColor: falseColorSettings
        case .histogram:
            Toggle("Показывать гистограмму", isOn: $settings.histogramEnabled)
            note(String(localized: "Распределение яркости и каналов RGB. Видна в правом верхнем углу, даже когда панель спрятана."))
        case .waveform:
            Toggle("Показывать волну", isOn: $settings.waveformEnabled)
            note(String(localized: "Яркость по горизонтали кадра: снизу тени, сверху света. Видна в правом верхнем углу."))
        case .guides: guidesSettings
        case .magnifier: magnifierSettings
        case .brightness: MonitorBrightnessSettings(settings: $settings)
        case .desqueeze:
            // Desqueeze открывает своё окно (MonitorDesqueezeSheet), сюда не попадает.
            EmptyView()
        }
    }

    // MARK: - Пики

    private var peakingSettings: some View {
        VStack(alignment: .leading, spacing: 18) {
            Toggle("Пики фокуса", isOn: $settings.peakingEnabled)
            sectionTitle(String(localized: "Цвет"))
            MonitorPeakingColorChips(selection: $settings.peakingColor)
            sliderRow(
                title: String(localized: "Чувствительность"),
                value: $settings.peakingSensitivity,
                range: 0...1,
                accessibility: String(localized: "Чувствительность пиков")
            )
            note(String(localized: "Чем больше значение, тем больше мягких границ подсвечивается."))
        }
    }

    // MARK: - Зебра

    private var zebraSettings: some View {
        VStack(alignment: .leading, spacing: 18) {
            Toggle("Зебра", isOn: $settings.zebraEnabled)
            sliderRow(
                title: String(localized: "Порог"),
                value: $settings.zebraLevel,
                range: MonitorToolSettings.zebraRange,
                accessibility: String(localized: "Порог зебры")
            )
            note(String(localized: "Полосы появляются там, где яркость выше порога. Порог 95% означает почти пересвет."))
        }
    }

    // MARK: - Ложный цвет

    private var falseColorSettings: some View {
        VStack(alignment: .leading, spacing: 18) {
            Toggle("Ложный цвет", isOn: $settings.falseColorEnabled)
            MonitorFalseColorLegend()
            note(String(localized: "Шкала приложения, не заводской стандарт."))
        }
    }

    // MARK: - Рамки

    private var guidesSettings: some View {
        VStack(alignment: .leading, spacing: 18) {
            Toggle("Показывать рамки", isOn: $settings.guidesVisible)
            sectionTitle(String(localized: "Рамки кадра"))
            MonitorFrameGuideChips(selection: guideBinding(\.frameGuides))
            note(String(localized: "Можно выбрать несколько рамок. Вне всех рамок картинка темнее, в общей части светлая: это попадёт во все выбранные форматы."))
            Toggle("Сетка третей", isOn: guideBinding(\.gridEnabled))
            Toggle("Безопасная зона 90%", isOn: guideBinding(\.safeAreaEnabled))
        }
    }

    // Выбор рамки или сетки сразу показывает рамки, если они были спрятаны быстрым переключателем.
    // Пишем одной правкой, чтобы настройки сохранялись один раз.
    private func guideBinding<Value>(_ keyPath: WritableKeyPath<MonitorToolSettings, Value>) -> Binding<Value> {
        Binding(
            get: { settings[keyPath: keyPath] },
            set: { newValue in
                var copy = settings
                copy[keyPath: keyPath] = newValue
                if copy.hasGuideContent { copy.guidesVisible = true }
                settings = copy
            }
        )
    }

    // MARK: - Лупа

    private var magnifierSettings: some View {
        VStack(alignment: .leading, spacing: 18) {
            Toggle("Лупа", isOn: $settings.magnifyEnabled)
            Picker("Увеличение", selection: $settings.magnifyLevel) {
                ForEach(MonitorToolSettings.magnifyLevels, id: \.self) { level in
                    Text("\(Int(level))x").monospacedDigit().tag(level)
                }
            }
            .pickerStyle(.segmented)
            .frame(minHeight: 44)
            note(String(localized: "Двойное касание по картинке включает лупу, перетаскивание сдвигает увеличенную область."))
        }
    }

    // MARK: - Общие элементы

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // Ползунок с подписью и значением в процентах («95%»).
    private func sliderRow(title: String, value: Binding<Double>, range: ClosedRange<Double>,
                           accessibility: String) -> some View {
        let percent = "\(Int((value.wrappedValue * 100).rounded()))%"
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                sectionTitle(title)
                Spacer()
                Text(percent)
                    .font(.body.weight(.semibold))
                    .monospacedDigit()
            }
            Slider(value: value, in: range, step: 0.01)
                .tint(.white.opacity(0.85))
                .frame(minHeight: 44)
                .accessibilityLabel(accessibility)
                .accessibilityValue(percent)
        }
    }
}
