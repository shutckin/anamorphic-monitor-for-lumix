import Foundation
import Metal

// 3D LUT из файла .cube (формат Adobe/Resolve, его же понимает камера Lumix).
// В файле: необязательные TITLE, DOMAIN_MIN, DOMAIN_MAX, обязательный LUT_3D_SIZE N,
// затем N³ строк «r g b», красный меняется быстрее всех, синий медленнее всех.
struct CubeLUT {
    let title: String?
    let size: Int
    let domainMin: SIMD3<Float>
    let domainMax: SIMD3<Float>
    // N³ значений в порядке файла (r быстрее всех), альфа = 1.
    let values: [SIMD4<Float>]

    static let sizeRange = 2...65

    // MARK: - Разбор

    static func parse(_ text: String) throws(CubeLUTError) -> CubeLUT {
        var title: String?
        var size: Int?
        var domainMin = SIMD3<Float>(0, 0, 0)
        var domainMax = SIMD3<Float>(1, 1, 1)
        var values: [SIMD4<Float>] = []
        var lineNumber = 0

        for rawLine in text.split(whereSeparator: \.isNewline) {
            lineNumber += 1
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard let head = parts.first else { continue }
            switch head.uppercased() {
            case "TITLE":
                title = line.dropFirst(5).trimmingCharacters(in: CharacterSet(charactersIn: " \t\""))
            case "LUT_1D_SIZE":
                throw .only1D
            case "LUT_3D_SIZE":
                guard parts.count >= 2, let value = Int(parts[1]) else { throw .badLine(lineNumber) }
                guard sizeRange.contains(value) else { throw .unsupportedSize(value) }
                size = value
                values.reserveCapacity(value * value * value)
            case "DOMAIN_MIN":
                domainMin = try triple(parts.dropFirst(), line: lineNumber)
            case "DOMAIN_MAX":
                domainMax = try triple(parts.dropFirst(), line: lineNumber)
            case "LUT_3D_INPUT_RANGE", "LUT_1D_INPUT_RANGE":
                // Встречается у некоторых программ: «min max» для всех каналов сразу.
                guard parts.count >= 3, let low = Float(parts[1]), let high = Float(parts[2]) else {
                    throw .badLine(lineNumber)
                }
                domainMin = SIMD3(repeating: low)
                domainMax = SIMD3(repeating: high)
            default:
                // Строка значений или неизвестное ключевое слово (их по стандарту пропускают).
                guard let first = head.first, first.isNumber || "+-.".contains(first) else { continue }
                // Лишние строки сверх N³: файл испорчен, дальше не читаем.
                if let size, values.count >= size * size * size {
                    throw .wrongCount(expected: size * size * size, got: values.count + 1)
                }
                let rgb = try triple(parts[...], line: lineNumber)
                values.append(SIMD4(rgb, 1))
            }
        }

        guard let size else { throw .no3DSize }
        let expected = size * size * size
        guard values.count == expected else { throw .wrongCount(expected: expected, got: values.count) }
        guard all(domainMax .> domainMin) else { throw .badDomain }
        return CubeLUT(title: title, size: size, domainMin: domainMin, domainMax: domainMax, values: values)
    }

    private static func triple(_ parts: ArraySlice<Substring>, line: Int) throws(CubeLUTError) -> SIMD3<Float> {
        let numbers = parts.prefix(3).compactMap { Float($0) }
        guard numbers.count == 3, numbers.allSatisfy(\.isFinite) else { throw .badLine(line) }
        return SIMD3(numbers[0], numbers[1], numbers[2])
    }

    // MARK: - Текстура для шейдера

    // Трёхмерная текстура N×N×N: x = красный, y = зелёный, z = синий (тот же порядок, что в файле).
    func makeTexture(device: MTLDevice) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        // 16 бит на канал: такие текстуры плавно смешиваются на любом iPhone (32-битные — не на всех),
        // а точности с запасом хватает для 10-битного видео.
        descriptor.pixelFormat = .rgba16Float
        descriptor.width = size
        descriptor.height = size
        descriptor.depth = size
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        let halves = values.map { SIMD4<Float16>($0) }
        let bytesPerPixel = MemoryLayout<SIMD4<Float16>>.stride
        halves.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            texture.replace(region: MTLRegionMake3D(0, 0, 0, size, size, size),
                            mipmapLevel: 0,
                            slice: 0,
                            withBytes: base,
                            bytesPerRow: size * bytesPerPixel,
                            bytesPerImage: size * size * bytesPerPixel)
        }
        return texture
    }
}

enum CubeLUTError: Error, Equatable {
    case no3DSize
    case only1D
    case unsupportedSize(Int)
    case wrongCount(expected: Int, got: Int)
    case badLine(Int)
    case badDomain

    // Понятный текст для экрана, на языке телефона.
    var message: String {
        switch self {
        case .no3DSize:
            return String(localized: "В файле нет размера 3D LUT (строки LUT_3D_SIZE). Нужен файл .cube с 3D LUT.")
        case .only1D:
            return String(localized: "Это 1D LUT. Монитор понимает только 3D LUT в формате .cube.")
        case .unsupportedSize(let size):
            return String(localized: "Размер LUT \(size) не поддерживается: подходит от 2 до 65.")
        case .wrongCount(let expected, let got):
            return String(localized: "Файл обрезан или испорчен: строк с цветом \(got), а должно быть \(expected).")
        case .badLine(let line):
            return String(localized: "Не получилось прочитать строку \(line) файла.")
        case .badDomain:
            return String(localized: "Неверный диапазон входа (DOMAIN_MIN и DOMAIN_MAX).")
        }
    }
}
