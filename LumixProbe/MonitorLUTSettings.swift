import SwiftUI
import UniformTypeIdentifiers

// Настройки LUT в приложении: включить, выбрать из загруженных, загрузить .cube из «Файлов», удалить.
// Смысл: камера отдаёт чистый лог без своего LUT, а LUT накладывается на телефоне.
struct MonitorLUTSettings: View {
    @Binding var settings: MonitorToolSettings
    @ObservedObject private var library = LUTLibrary.shared

    @State private var importing = false
    @State private var isReading = false
    @State private var errorText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Toggle("LUT в приложении", isOn: $settings.lutEnabled)
                .disabled(settings.lutName == nil)
            note(String(localized: "Выключите в камере вывод LUT на монитор (помощь просмотра LUT), иначе LUT наложится дважды: камера должна отдавать чистый V-Log."))
            if library.names.isEmpty {
                note(String(localized: "Загрузите файл .cube, например тот же LUT, что стоит в камере. Его можно передать на телефон через AirDrop или «Файлы»."))
            } else {
                list
            }
            Button {
                importing = true
            } label: {
                Label("Загрузить LUT (.cube)", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.bordered)
            .disabled(isReading)
            if isReading {
                ProgressView()
            }
            if let failed = library.failedName, failed == settings.lutName {
                warning(String(localized: "LUT «\(failed)» не загрузился, картинка идёт без него. Загрузите файл заново."))
            }
            if let errorText {
                warning(errorText)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.cubeTypes) { result in
            handleImport(result)
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle(String(localized: "Загруженные LUT"))
            ForEach(library.names, id: \.self) { name in
                HStack {
                    Button {
                        choose(name)
                    } label: {
                        HStack {
                            Image(systemName: settings.lutName == name ? "checkmark.circle.fill" : "circle")
                            Text(verbatim: name)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Button(role: .destructive) {
                        remove(name)
                    } label: {
                        Image(systemName: "trash")
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Удалить LUT \(name)")
                }
            }
        }
    }

    // MARK: - Действия

    private func choose(_ name: String) {
        var copy = settings
        copy.lutName = name
        copy.lutEnabled = true
        settings = copy
        errorText = nil
    }

    private func remove(_ name: String) {
        library.delete(name)
        guard settings.lutName == name else { return }
        var copy = settings
        copy.lutName = nil
        copy.lutEnabled = false
        settings = copy
    }

    private func handleImport(_ result: Result<URL, Error>) {
        switch result {
        case .failure:
            errorText = String(localized: "Не получилось открыть файл.")
        case .success(let url):
            // Чтение и проверка большого файла занимают до секунды: не в главном потоке.
            isReading = true
            errorText = nil
            DispatchQueue.global(qos: .userInitiated).async {
                let result: Result<LUTLibrary.ImportedFile, LUTLibraryError>
                do throws(LUTLibraryError) {
                    result = .success(try LUTLibrary.read(importing: url))
                } catch {
                    result = .failure(error)
                }
                DispatchQueue.main.async { finishImport(result) }
            }
        }
    }

    private func finishImport(_ result: Result<LUTLibrary.ImportedFile, LUTLibraryError>) {
        isReading = false
        do throws(LUTLibraryError) {
            let name = try library.save(result.get())
            choose(name)
        } catch {
            errorText = error.message
        }
    }

    // .cube у системы бывает без своего типа: принимаем по расширению и, на всякий случай, любые данные.
    private static let cubeTypes: [UTType] = [UTType(filenameExtension: "cube"), .data].compactMap { $0 }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
    }

    private func warning(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Color(red: 1.0, green: 0.72, blue: 0.25))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
