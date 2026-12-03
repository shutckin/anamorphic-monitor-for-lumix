import SwiftUI

// Ручная настройка объектива в окне Desqueeze, двумя блоками:
// MonitorControlsView: поворот, отражения и круг-проверка (в середине окна);
// MonitorScaleControls: ширина и высота без учёта desqueeze камеры (в самом конце окна).
// Камеру эти виды не слушают, поэтому кадры их не перерисовывают.
struct MonitorControlsView: View {
    @ObservedObject var store: LensPresetStore
    @Binding var showsCircle: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            rotationPicker
            togglesRow
        }
    }

    // Правка копии преобразования и передача её в хранилище.
    private func edit(_ change: (inout AnamorphicTransform) -> Void) {
        var copy = store.transform
        change(&copy)
        store.update(copy)
    }

    // MARK: - Поворот

    // Поворот идёт отдельной командой: он не трогает растяжение и не снимает выбранный пресет.
    private var rotationBinding: Binding<QuarterTurn> {
        Binding(
            get: { store.transform.rotation },
            set: { store.setRotation($0) }
        )
    }

    private var rotationPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Поворот")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Picker("Поворот", selection: rotationBinding) {
                ForEach(QuarterTurn.allCases, id: \.self) { turn in
                    Text("\(turn.rawValue)°")
                        .monospacedDigit()
                        .tag(turn)
                }
            }
            .pickerStyle(.segmented)
            .frame(minHeight: 44)
        }
    }

    // MARK: - Отражения и круг

    private var togglesRow: some View {
        HStack(spacing: 8) {
            MonitorToggleButton(
                systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right",
                title: String(localized: "Гориз."),
                label: String(localized: "Отразить по горизонтали"),
                isOn: store.transform.flipHorizontal
            ) {
                edit { $0.flipHorizontal.toggle() }
            }
            MonitorToggleButton(
                systemName: "arrow.up.and.down.righttriangle.up.righttriangle.down",
                title: String(localized: "Верт."),
                label: String(localized: "Отразить по вертикали"),
                isOn: store.transform.flipVertical
            ) {
                edit { $0.flipVertical.toggle() }
            }
            MonitorToggleButton(
                systemName: "circle",
                title: String(localized: "Круг"),
                label: String(localized: "Круг для проверки desqueeze"),
                isOn: showsCircle
            ) {
                showsCircle.toggle()
            }
        }
    }
}

// Ширина и высота: последние пункты окна Desqueeze.
struct MonitorScaleControls: View {
    @ObservedObject var store: LensPresetStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            MonitorScaleRow(title: String(localized: "Ширина"), value: store.transform.scaleX) { newValue in
                edit { $0.scaleX = newValue }
            }
            MonitorScaleRow(title: String(localized: "Высота"), value: store.transform.scaleY) { newValue in
                edit { $0.scaleY = newValue }
            }
        }
    }

    // Правка копии преобразования и передача её в хранилище.
    private func edit(_ change: (inout AnamorphicTransform) -> Void) {
        var copy = store.transform
        change(&copy)
        store.update(copy)
    }
}

// Кнопка-переключатель: значок (и необязательная подпись), включённое состояние подсвечено.
struct MonitorToggleButton: View {
    let systemName: String
    var title: String?
    let label: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemName)
                if let title {
                    Text(title)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(isOn ? Color.black : Color.white)
            .padding(.horizontal, title == nil ? 0 : 12)
            .frame(maxWidth: title == nil ? nil : .infinity)
            .frame(minWidth: 44, minHeight: 44)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(isOn ? Color.white : Color.white.opacity(0.12)))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
