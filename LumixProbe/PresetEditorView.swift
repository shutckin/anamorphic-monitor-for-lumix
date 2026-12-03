import SwiftUI

// Окно «Сохранить пресет»: имя, заметка и значения, которые будут сохранены.
struct PresetEditorView: View {
    let transform: AnamorphicTransform
    let onSave: (_ name: String, _ notes: String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var notes = ""
    @FocusState private var nameFocused: Bool

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Название") {
                    TextField("Например, анаморфот 1.5x на S1R II", text: $name)
                        .focused($nameFocused)
                        .submitLabel(.done)
                }
                Section("Заметка") {
                    TextField("Необязательно", text: $notes, axis: .vertical)
                        .lineLimit(2...5)
                }
                Section {
                    valueRow(String(localized: "Ширина"), MonitorScaleRow.format(transform.scaleX))
                    valueRow(String(localized: "Высота"), MonitorScaleRow.format(transform.scaleY))
                    valueRow(String(localized: "Поворот"), "\(transform.rotation.rawValue)°")
                    valueRow(String(localized: "Отражение по горизонтали"), transform.flipHorizontal ? String(localized: "да") : String(localized: "нет"))
                    valueRow(String(localized: "Отражение по вертикали"), transform.flipVertical ? String(localized: "да") : String(localized: "нет"))
                } header: {
                    Text("Что сохранится")
                } footer: {
                    Text("В пресет входит только объектив. Desqueeze камеры настраивается отдельно и в пресет не сохраняется.")
                }
            }
            .navigationTitle("Новый пресет")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        onSave(trimmedName, notes)
                        dismiss()
                    }
                    .disabled(trimmedName.isEmpty)
                }
            }
            .onAppear { nameFocused = true }
        }
    }

    private func valueRow(_ title: String, _ value: String) -> some View {
        LabeledContent(title) {
            Text(value)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }
}
