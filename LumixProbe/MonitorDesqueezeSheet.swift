import SwiftUI

// Окно Desqueeze: сводка «пресет + камера = итог», все пресеты сеткой (ничего не прячется
// за прокруткой вбок), пояснение к выбранному, desqueeze камеры, поворот, отражения,
// круг-проверка, сохранение своего пресета и в самом конце ручные ширина и высота.
struct MonitorDesqueezeSheet: View {
    @ObservedObject var store: LensPresetStore
    @Binding var showsCircle: Bool

    @Environment(\.dismiss) private var dismiss
    @State private var showsPresetEditor = false

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 8)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    DesqueezeSummaryView(store: store)
                    presetGrid
                    selectedNotes
                    separator
                    DesqueezeCameraSection(store: store)
                    separator
                    MonitorControlsView(store: store, showsCircle: $showsCircle)
                    roundCheckNote
                    saveButton
                    separator
                    MonitorScaleControls(store: store)
                }
                .padding(16)
            }
            .navigationTitle("Desqueeze")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color(white: 0.09))
        .presentationDragIndicator(.visible)
        .sheet(isPresented: $showsPresetEditor) {
            PresetEditorView(transform: store.transform) { name, notes in
                store.saveCurrent(name: name, notes: notes)
            }
        }
    }

    // MARK: - Пресеты

    private var presetGrid: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
            ForEach(store.allPresets) { preset in
                presetCell(preset)
            }
        }
    }

    @ViewBuilder
    private func presetCell(_ preset: LensPreset) -> some View {
        let isSelected = store.selectedPresetID == preset.id
        let cell = Button {
            store.apply(preset)
        } label: {
            MonitorPresetCellLabel(preset: preset, isSelected: isSelected)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(preset.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(preset.isBuiltIn ? preset.notes : String(localized: "Свой пресет. Чтобы удалить, нажмите и удерживайте"))

        if preset.isBuiltIn {
            cell
        } else {
            // Долгое нажатие на своём пресете — меню с удалением.
            cell.contextMenu {
                Button(role: .destructive) {
                    store.delete(preset)
                } label: {
                    Label("Удалить пресет", systemImage: "trash")
                }
            }
        }
    }

    // Пояснение к выбранному пресету.
    @ViewBuilder
    private var selectedNotes: some View {
        if let preset = store.selectedPreset {
            if !preset.notes.isEmpty {
                Text(preset.notes)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text("Настроено вручную. Можно сохранить как свой пресет.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var separator: some View {
        Divider().overlay(Color.white.opacity(0.1))
    }

    // Быстрая проверка любой настройки: круг-проверка включается кнопкой «Круг» выше.
    private var roundCheckNote: some View {
        Label("Проверьте по круглому предмету: правильная настройка делает его кругом.", systemImage: "circle.dashed")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var saveButton: some View {
        Button {
            showsPresetEditor = true
        } label: {
            Label("Сохранить пресет", systemImage: "square.and.arrow.down")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.12)))
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// Карточка пресета: название и короткая сводка значений. Выбранная — белая.
private struct MonitorPresetCellLabel: View {
    let preset: LensPreset
    let isSelected: Bool

    private var summary: String {
        let t = preset.transform
        return String(localized: "Ш\(MonitorScaleRow.format(t.scaleX)) · В\(MonitorScaleRow.format(t.scaleY)) · \(t.rotation.rawValue)°")
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 3) {
                Text(preset.name)
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(summary)
                    .font(.caption2)
                    .monospacedDigit()
                    .opacity(0.7)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
            if isSelected {
                Image(systemName: "checkmark")
                    .font(.footnote.weight(.bold))
            }
        }
        .foregroundStyle(isSelected ? Color.black : Color.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .background(shape.fill(isSelected ? Color.white : Color.white.opacity(0.1)))
        .contentShape(shape)
    }
}
