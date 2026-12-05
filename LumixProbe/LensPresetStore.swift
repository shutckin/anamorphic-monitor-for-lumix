import CoreGraphics
import Foundation

// Хранилище пресетов и текущего преобразования монитора.
// Здесь живёт преобразование объектива (transform), какой пресет выбран и поправка
// на desqueeze, включённый в самой камере. На экран идёт displayTransform: объектив плюс поправка.
// Свои пресеты пишутся в файл JSON в Application Support, последнее состояние — в UserDefaults.
// Любая ошибка записи или чтения уходит в журнал диагностики, приложение продолжает работать с данными в памяти.
final class LensPresetStore: ObservableObject {
    @Published private(set) var userPresets: [LensPreset] = []
    @Published private(set) var transform: AnamorphicTransform = .identity
    @Published private(set) var selectedPresetID: UUID?
    // Desqueeze, включённый в камере (1.0 — выключен). От пресетов не зависит.
    @Published private(set) var cameraDesqueeze: Double = DesqueezeCameraFactor.off
    // Размер последнего кадра с камеры (.zero — картинки ещё не было).
    @Published private(set) var frameSize: CGSize = .zero

    private let log: ProbeLog?
    private let defaults: UserDefaults

    private static let stateKey = "monitor.lastState"
    private static let fileName = "lens-presets.json"

    // Последнее состояние монитора, сохраняется между запусками.
    // Старые сохранения без cameraDesqueeze читаются как «выключено».
    private struct SavedState: Codable {
        var transform: AnamorphicTransform
        var selectedPresetID: UUID?
        var cameraDesqueeze: Double

        init(transform: AnamorphicTransform, selectedPresetID: UUID?, cameraDesqueeze: Double) {
            self.transform = transform
            self.selectedPresetID = selectedPresetID
            self.cameraDesqueeze = cameraDesqueeze
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            transform = try container.decode(AnamorphicTransform.self, forKey: .transform)
            selectedPresetID = try container.decodeIfPresent(UUID.self, forKey: .selectedPresetID)
            let factor = try container.decodeIfPresent(Double.self, forKey: .cameraDesqueeze)
            cameraDesqueeze = DesqueezeCameraFactor.normalized(factor ?? DesqueezeCameraFactor.off)
        }
    }

    init(log: ProbeLog? = nil, defaults: UserDefaults = .standard) {
        self.log = log
        self.defaults = defaults
        userPresets = loadUserPresets()
        restoreState()
    }

    // Все пресеты для сетки выбора: сначала встроенные, потом свои.
    var allPresets: [LensPreset] { LensPreset.builtIns + userPresets }

    var selectedPreset: LensPreset? {
        guard let id = selectedPresetID else { return nil }
        return allPresets.first(where: { $0.id == id })
    }

    // Что реально рисуется на экране: объектив плюс поправка на desqueeze, уже включённый в камере.
    // Камера сжимает высоту исходного кадра, поэтому её возвращаем по scaleY (оси исходника, поворот не важен).
    // Монитор (картинка и наложения) берёт ТОЛЬКО его, а не transform.
    var displayTransform: AnamorphicTransform {
        var result = transform
        let range = AnamorphicTransform.scaleRange
        result.scaleY = min(max(transform.scaleY * activeCameraDesqueeze, range.lowerBound), range.upperBound)
        return result
    }

    // Desqueeze камеры, который действует на ТЕКУЩИЙ кадр. При увеличении участка кадра на камере
    // (Артем, 05.12.2026) камера отдаёт кадр без своего сжатия: пропорции снова 3:2, 16:9 или 4:3.
    // Тогда высоту возвращать не нужно, иначе растяжение объектива «съедается» и картинка выглядит без desqueeze.
    // Кадр, который пропорциями не объясняется, оставляем с настройкой пользователя.
    var activeCameraDesqueeze: Double {
        guard cameraDesqueeze > DesqueezeCameraFactor.off,
              !DesqueezeCameraFactor.frame(frameSize, fits: cameraDesqueeze),
              DesqueezeCameraFactor.detect(frameSize: frameSize) == DesqueezeCameraFactor.off
        else { return cameraDesqueeze }
        return DesqueezeCameraFactor.off
    }

    // Монитор сообщает размер приходящего кадра; по нему хранилище подсказывает, включён ли desqueeze в камере.
    func updateSourceSize(_ size: CGSize) {
        guard size != frameSize, size.width >= 0, size.height >= 0 else { return }
        let old = frameSize
        frameSize = size
        guard old != .zero, size != .zero else { return }
        log?.add("Монитор: кадр сменил размер \(Self.sizeText(old)) → \(Self.sizeText(size)), "
                 + "поправка на desqueeze камеры ×\(String(format: "%.2f", activeCameraDesqueeze)).")
    }

    private static func sizeText(_ size: CGSize) -> String {
        "\(Int(size.width))×\(Int(size.height))"
    }

    // Подсказка: какой desqueeze камеры виден по размеру кадра, если он не совпадает с настройкой.
    // Сама ничего не меняет, применяет её только пользователь кнопкой.
    // Кадр без сжатия при включённом desqueeze камеры не подсказываем: так камера отдаёт увеличенный участок,
    // и монитор сам это учитывает (activeCameraDesqueeze).
    var suggestedCameraDesqueeze: Double? {
        guard !DesqueezeCameraFactor.frame(frameSize, fits: cameraDesqueeze),
              let detected = DesqueezeCameraFactor.detect(frameSize: frameSize),
              abs(detected - cameraDesqueeze) > 0.001,
              detected > DesqueezeCameraFactor.off else { return nil }
        return detected
    }

    // MARK: - Изменение картинки

    // Применить пресет целиком: растяжение, отражения и стартовый поворот.
    func apply(_ preset: LensPreset) {
        transform = preset.transform
        selectedPresetID = preset.id
        saveState()
    }

    // Ручная правка (ползунки, поворот, отражения). Пресет снимается, только если изменилось
    // растяжение или отражение: поворот — настройка показа, он не сбрасывает выбранный пресет.
    func update(_ newValue: AnamorphicTransform) {
        guard newValue != transform else { return }
        transform = newValue
        if let preset = selectedPreset, !preset.transform.hasSameLens(as: newValue) {
            selectedPresetID = nil
        }
        saveState()
    }

    // Поворот меняет только поворот: растяжение и выбранный пресет остаются как были.
    func setRotation(_ rotation: QuarterTurn) {
        var copy = transform
        copy.rotation = rotation
        update(copy)
    }

    // Desqueeze камеры: значение из списка выбора (1.0 — выключен).
    func setCameraDesqueeze(_ factor: Double) {
        let normalized = DesqueezeCameraFactor.normalized(factor)
        guard normalized != cameraDesqueeze else { return }
        cameraDesqueeze = normalized
        saveState()
    }

    // MARK: - Свои пресеты

    // Сохранить текущее преобразование как свой пресет и сразу выбрать его.
    func saveCurrent(name: String, notes: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let preset = LensPreset(
            name: trimmed.isEmpty ? String(localized: "Мой пресет") : trimmed,
            transform: transform,
            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        userPresets = userPresets + [preset]
        selectedPresetID = preset.id
        writeUserPresets()
        saveState()
    }

    // Удалить свой пресет. Встроенные не удаляются.
    func delete(_ preset: LensPreset) {
        guard !preset.isBuiltIn else { return }
        userPresets = userPresets.filter { $0.id != preset.id }
        if selectedPresetID == preset.id {
            selectedPresetID = nil
        }
        writeUserPresets()
        saveState()
    }

    // MARK: - Файл пресетов

    private func presetsFileURL() throws -> URL {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return base.appendingPathComponent(Self.fileName)
    }

    private func loadUserPresets() -> [LensPreset] {
        do {
            let url = try presetsFileURL()
            guard FileManager.default.fileExists(atPath: url.path) else { return [] }
            let data = try Data(contentsOf: url)
            let loaded = try JSONDecoder().decode([LensPreset].self, from: data)
            // В файле только свои пресеты; встроенные всегда берутся из приложения.
            let builtInIDs = Set(LensPreset.builtIns.map(\.id))
            return loaded
                .filter { !builtInIDs.contains($0.id) }
                .map { preset in
                    var copy = preset
                    copy.isBuiltIn = false
                    return copy
                }
        } catch {
            log?.add("Пресеты: не удалось прочитать файл: \(error.localizedDescription)")
            return []
        }
    }

    private func writeUserPresets() {
        do {
            let url = try presetsFileURL()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(userPresets)
            try data.write(to: url, options: .atomic)
        } catch {
            log?.add("Пресеты: не удалось сохранить файл: \(error.localizedDescription)")
        }
    }

    // MARK: - Последнее состояние

    private func saveState() {
        do {
            let state = SavedState(transform: transform, selectedPresetID: selectedPresetID,
                                   cameraDesqueeze: cameraDesqueeze)
            defaults.set(try JSONEncoder().encode(state), forKey: Self.stateKey)
        } catch {
            log?.add("Монитор: не удалось запомнить настройки: \(error.localizedDescription)")
        }
    }

    private func restoreState() {
        // Первый запуск: сохранённого состояния нет — включаем пресет «1.5x · по высоте сенсора».
        guard let data = defaults.data(forKey: Self.stateKey) else {
            apply(LensPreset.firstLaunchDefault)
            return
        }
        do {
            let state = try JSONDecoder().decode(SavedState.self, from: data)
            transform = state.transform
            cameraDesqueeze = state.cameraDesqueeze
            selectedPresetID = restoredSelection(savedID: state.selectedPresetID)
        } catch {
            log?.add("Монитор: сохранённые настройки не прочитались, начинаю с исходных: \(error.localizedDescription)")
        }
    }

    // Выбор восстанавливаем, только если такой пресет ещё существует. Если выбора не было
    // (раньше его снимал поворот), подсвечиваем первый пресет с тем же растяжением и отражениями.
    private func restoredSelection(savedID: UUID?) -> UUID? {
        if let savedID, allPresets.contains(where: { $0.id == savedID }) {
            return savedID
        }
        return allPresets.first(where: { $0.transform.hasSameLens(as: transform) })?.id
    }
}
