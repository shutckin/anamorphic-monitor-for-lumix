import Foundation

// Что спрашиваем при поиске настроек. Только команды ЧТЕНИЯ: ни одной команды записи здесь нет.
// Порядок: сначала самое вероятное для видео (группа 0x06 и соседи), потом сплошной перебор,
// в конце непроверенная догадка 0x9408 (если она подвесит камеру, остальное уже снято).
// Источники кодов: libgphoto2 ptp.h (PTP_DPC_PANASONIC_*), tethr TethrPanasonic.ts, wireshark packet-usb-ptp.h.
struct PanasonicScanStep: Equatable, Hashable {
    let op: UInt16
    let code: UInt32

    var prefix: UInt8 { UInt8(code >> 24) }
}

enum PanasonicScanPlan {

    enum ReadOp {
        static let list: UInt16 = 0x9108          // ListProperty: описание и допустимые значения
        static let get: UInt16 = 0x9402           // GetProperty: текущие значения записями
        static let movieGet: UInt16 = 0x9408      // догадка: «получить» к 0x9409 (запись видеонастроек)
        static let groupGet: UInt16 = 0x940A      // GetCaptureTarget, по дампу ptp.h отдаёт группу 0x08
        static let poll: UInt16 = 0x9414          // PollEvents / состояние
    }

    // Жёсткий список разрешённых команд. Сканер ничего другого не отправит.
    static let allowedOps: Set<UInt16> = [ReadOp.list, ReadOp.get, ReadOp.movieGet, ReadOp.groupGet, ReadOp.poll]

    // Код для проверки связи и выбора числа параметров (ISO, подтверждено на S1R II).
    static let calibration = PanasonicScanStep(op: ReadOp.list, code: 0x0200_0020)

    static func steps() -> [PanasonicScanStep] {
        var seen = Set<PanasonicScanStep>()
        let all = movieFirst() + groupGetters() + knownOffGrid() + sweep() + movieGetGuess()
        return all.filter { $0 != calibration && seen.insert($0).inserted }
    }

    // Видео: MovConfig 0x06000010 и подкоды 0x06000011…16 (libgphoto2 сам читает 0x06000011 через 0x9108).
    private static func movieFirst() -> [PanasonicScanStep] {
        (0x0600_0010...0x0600_0016).map { PanasonicScanStep(op: ReadOp.list, code: UInt32($0)) }
    }

    // 0x9408 с кодами видео: «получить» парное к 0x9409 — догадка, поэтому в самом конце.
    private static func movieGetGuess() -> [PanasonicScanStep] {
        (0x0600_0010...0x0600_0016).map { PanasonicScanStep(op: ReadOp.movieGet, code: UInt32($0)) }
    }

    // Второй заход: для групп, отказавших на коде …0, пробуем …1 (так libgphoto2 читает 0x06000011).
    // Только для перебора 0x9108 и только префиксы 0x03…0x20 (0x02 и 0x06 уже покрыты известными кодами).
    static func secondPass(after entries: [PanasonicScanEntry]) -> [PanasonicScanStep] {
        let asked = Set(entries.map { PanasonicScanStep(op: $0.op, code: $0.code) })
        return entries
            .filter { $0.op == ReadOp.list && $0.status == .rejected && $0.code & 0xF == 0 }
            .filter { (0x03...0x20).contains($0.code >> 24) && $0.code >> 24 != 0x06 }
            .map { PanasonicScanStep(op: ReadOp.list, code: $0.code + 1) }
            .filter { !asked.contains($0) }
    }

    // Чтение целых групп записями «код, размер, значение».
    private static func groupGetters() -> [PanasonicScanStep] {
        [
            PanasonicScanStep(op: ReadOp.get, code: 0x0600_0010),
            PanasonicScanStep(op: ReadOp.groupGet, code: 0x0800_0010),   // системная частота, HDMI, дата
            PanasonicScanStep(op: ReadOp.groupGet, code: 0x0800_0090),
            PanasonicScanStep(op: ReadOp.get, code: 0x0800_0010),
            PanasonicScanStep(op: ReadOp.get, code: 0x1200_0010),
            PanasonicScanStep(op: ReadOp.poll, code: 0x1200_0010)
        ]
    }

    // Известные коды из источников, которые не попадают в сетку перебора,
    // плюс контрольные подкоды, подтверждённые на S9 (0x02000071, 0x02000082, 0x020000A2).
    private static func knownOffGrid() -> [PanasonicScanStep] {
        let codes: [UInt32] = [
            0x0200_0071, 0x0200_0082, 0x0200_00A2,
            0x0200_0110, 0x0200_0140, 0x0200_0170, 0x0200_01A0, 0x0200_01B0,
            0x0301_0010, 0x0800_0091, 0x1201_0040, 0x0D80_0011, 0x0D80_0012
        ]
        return codes.map { PanasonicScanStep(op: ReadOp.list, code: $0) }
    }

    // Сплошной перебор: группы 0x02…0x20, подкоды 0x10…0xF0 с шагом 0x10.
    // Для 0x02 и 0x06 ещё 0x100…0x2F0: там могут жить настройки видео и области изображения.
    private static func sweep() -> [PanasonicScanStep] {
        var steps: [PanasonicScanStep] = []
        for prefix in UInt32(0x02)...UInt32(0x20) {
            for sub in stride(from: UInt32(0x10), through: 0xF0, by: 0x10) {
                steps.append(PanasonicScanStep(op: ReadOp.list, code: prefix << 24 | sub))
            }
        }
        for prefix in [UInt32(0x02), 0x06] {
            for sub in stride(from: UInt32(0x100), through: 0x2F0, by: 0x10) {
                steps.append(PanasonicScanStep(op: ReadOp.list, code: prefix << 24 | sub))
            }
        }
        return steps
    }
}
