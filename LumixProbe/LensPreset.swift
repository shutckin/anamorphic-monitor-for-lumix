import Foundation

// Пресет объектива: имя, преобразование картинки и пояснение.
// Встроенные пресеты зашиты в приложение, их нельзя удалить; свои пользователь сохраняет сам.
struct LensPreset: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var transform: AnamorphicTransform
    var notes: String
    var isBuiltIn: Bool

    init(id: UUID = UUID(), name: String, transform: AnamorphicTransform, notes: String = "", isBuiltIn: Bool = false) {
        self.id = id
        self.name = name
        self.transform = transform
        self.notes = notes
        self.isBuiltIn = isBuiltIn
    }
}

extension LensPreset {
    // Постоянные идентификаторы встроенных пресетов: по ним восстанавливается выбор после перезапуска.
    private static let identityID = UUID(uuidString: "6F1C2A10-0000-4000-8000-000000000001")!
    private static let sensorWidthID = UUID(uuidString: "6F1C2A10-0000-4000-8000-000000000002")!
    private static let sensorHeightID = UUID(uuidString: "6F1C2A10-0000-4000-8000-000000000003")!

    // Порядок важен: первым стоит пресет «по высоте сенсора» — он же включается при самом первом запуске.
    static let builtIns: [LensPreset] = [
        LensPreset(
            id: sensorHeightID,
            name: String(localized: "1.5x · по высоте сенсора"),
            transform: AnamorphicTransform(scaleX: 1, scaleY: 1.5, rotation: .r90),
            notes: String(localized: "Растяжение в 1,5 раза по короткой стороне сенсора, картинка повёрнута."),
            isBuiltIn: true
        ),
        LensPreset(
            id: sensorWidthID,
            name: String(localized: "1.5x · по ширине сенсора"),
            transform: AnamorphicTransform(scaleX: 1.5, scaleY: 1, rotation: .r90),
            notes: String(localized: "Растяжение в 1,5 раза по длинной стороне сенсора, картинка повёрнута."),
            isBuiltIn: true
        ),
        LensPreset(
            id: identityID,
            name: String(localized: "Без desqueeze"),
            transform: .identity,
            notes: String(localized: "Картинка как есть, без растяжения и поворота."),
            isBuiltIn: true
        )
    ]

    // Пресет для самого первого запуска, когда сохранённого состояния ещё нет.
    static var firstLaunchDefault: LensPreset { builtIns[0] }
}

extension AnamorphicTransform {
    // «Объективная» часть преобразования: растяжение по осям и отражения.
    // Поворот сюда не входит: это настройка показа, и он не меняет, какой пресет выбран.
    func hasSameLens(as other: AnamorphicTransform) -> Bool {
        abs(scaleX - other.scaleX) < 0.0001
            && abs(scaleY - other.scaleY) < 0.0001
            && flipHorizontal == other.flipHorizontal
            && flipVertical == other.flipVertical
    }
}
