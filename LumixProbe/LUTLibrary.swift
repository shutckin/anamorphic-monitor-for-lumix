import Foundation

// Свои LUT: файлы .cube в Application Support/LUTs. Импорт из «Файлов» (iCloud, AirDrop, флешка),
// при импорте файл сразу проверяется разбором, чтобы в списке не оказалось нерабочего LUT.
// Всё, кроме read(importing:) и load(_:), только в главном потоке.
final class LUTLibrary: ObservableObject {

    static let shared = LUTLibrary()

    // Имена без расширения, по алфавиту.
    @Published private(set) var names: [String] = []
    // Растёт при каждой загрузке файла: если заменили уже выбранный LUT, рендер его перечитает.
    @Published private(set) var revision = 0
    // Имя LUT, который не удалось загрузить в рендер.
    @Published private(set) var failedName: String?

    private let folder: URL?

    init(fileManager: FileManager = .default) {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        folder = base?.appendingPathComponent("LUTs", isDirectory: true)
        if let folder {
            try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        seededNames = Self.seedBundled(into: folder, fileManager: fileManager)
        reload()
    }

    // LUT, встроенные в сборку и впервые добавленные в список при этом запуске (их сразу выбирают).
    private(set) var seededNames: [String] = []

    private static let seededKey = "luts.seededBundled"

    // Свои LUT автора из папки BundledLUTs кладутся в список один раз: удалённый вручную не возвращается.
    private static func seedBundled(into folder: URL?, fileManager: FileManager) -> [String] {
        guard let folder, let bundled = Bundle.main.urls(forResourcesWithExtension: "cube", subdirectory: nil) else {
            return []
        }
        let defaults = UserDefaults.standard
        var seeded = Set(defaults.stringArray(forKey: seededKey) ?? [])
        var added: [String] = []
        for source in bundled {
            let name = cleanName(source.deletingPathExtension().lastPathComponent)
            guard !seeded.contains(name) else { continue }
            let target = folder.appendingPathComponent(name).appendingPathExtension("cube")
            if !fileManager.fileExists(atPath: target.path) {
                guard (try? fileManager.copyItem(at: source, to: target)) != nil else { continue }
            }
            seeded.insert(name)
            added.append(name)
        }
        defaults.set(Array(seeded).sorted(), forKey: seededKey)
        return added.sorted()
    }

    // Готовый к сохранению файл: проверенный разбором, с чистым именем.
    struct ImportedFile {
        let name: String
        let data: Data
    }

    // Самый большой .cube 65³ весит около 8 МБ, всё, что больше 32 МБ, точно не LUT.
    static let maxFileBytes = 32 * 1024 * 1024

    // Шаг 1, НЕ в главном потоке: прочитать и проверить файл из «Файлов» (65³ — это ~275 тысяч строк).
    static func read(importing url: URL) throws(LUTLibraryError) -> ImportedFile {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if let bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes > maxFileBytes {
            throw .tooLarge
        }
        guard let data = try? Data(contentsOf: url), data.count <= maxFileBytes,
              let text = decode(data) else { throw .unreadable }
        do throws(CubeLUTError) {
            _ = try CubeLUT.parse(text)
        } catch {
            throw .invalid(error)
        }
        return ImportedFile(name: cleanName(url.deletingPathExtension().lastPathComponent), data: data)
    }

    // Шаг 2, в главном потоке: положить к себе. Файл с тем же именем заменяется, revision сообщает рендеру перечитать его.
    func save(_ file: ImportedFile) throws(LUTLibraryError) -> String {
        guard let target = fileURL(for: file.name) else { throw .noStorage }
        do {
            try file.data.write(to: target, options: .atomic)
        } catch {
            throw .cannotSave
        }
        if failedName == file.name { failedName = nil }
        revision += 1
        reload()
        return file.name
    }

    // Рендер не смог загрузить LUT (файл пропал или испорчен): показываем это в настройках и не делаем вид, что LUT включён.
    func markFailed(_ name: String) {
        failedName = name
    }

    func markLoaded(_ name: String) {
        if failedName == name { failedName = nil }
    }

    func contains(_ name: String) -> Bool {
        names.contains(name)
    }

    func delete(_ name: String) {
        guard let url = fileURL(for: name) else { return }
        try? FileManager.default.removeItem(at: url)
        if failedName == name { failedName = nil }
        reload()
    }

    // Читает и разбирает LUT. Вызывать не в главном потоке: файл 65³ — это ~275 тысяч строк.
    func load(_ name: String) throws(LUTLibraryError) -> CubeLUT {
        guard let url = fileURL(for: name) else { throw .noStorage }
        guard let data = try? Data(contentsOf: url), let text = Self.decode(data) else { throw .unreadable }
        do throws(CubeLUTError) {
            return try CubeLUT.parse(text)
        } catch {
            throw .invalid(error)
        }
    }

    // MARK: - Внутреннее

    private func fileURL(for name: String) -> URL? {
        folder?.appendingPathComponent(Self.cleanName(name)).appendingPathExtension("cube")
    }

    private func reload() {
        guard let folder,
              let items = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        else {
            names = []
            return
        }
        names = items
            .filter { $0.pathExtension.lowercased() == "cube" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    // Имя файла без «/» и точек в начале, чтобы не выйти за пределы папки.
    private static func cleanName(_ raw: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return cleaned.isEmpty ? "LUT" : String(cleaned.prefix(80))
    }

    // .cube обычно в UTF-8, у старых программ бывает Latin-1.
    private static func decode(_ data: Data) -> String? {
        String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }
}

enum LUTLibraryError: Error {
    case noStorage
    case unreadable
    case invalid(CubeLUTError)
    case cannotSave
    case tooLarge

    var message: String {
        switch self {
        case .noStorage: return String(localized: "Не удалось открыть папку для LUT на телефоне.")
        case .unreadable: return String(localized: "Не получилось прочитать файл.")
        case .invalid(let error): return error.message
        case .cannotSave: return String(localized: "Не удалось сохранить LUT на телефоне.")
        case .tooLarge: return String(localized: "Файл слишком большой для LUT (больше 32 МБ).")
        }
    }
}
