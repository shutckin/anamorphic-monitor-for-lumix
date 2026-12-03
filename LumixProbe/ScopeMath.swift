import CoreGraphics
import Foundation

// Чистая математика скопов и рамок: без UIKit/SwiftUI, чтобы её можно было проверить отдельно на Mac.

// Уменьшенный кадр в памяти: RGBA по 8 бит, строки по bytesPerRow байт, строка 0 — верх кадра.
struct ScopePixels {
    let width: Int
    let height: Int
    let bytesPerRow: Int
    let bytes: [UInt8]
}

enum ScopeMath {
    static let histogramBins = 64
    static let analysisWidth = 256
    static let analysisMaxHeight = 192
    static let waveformColumns = 256
    static let waveformRows = 128

    // Коэффициенты яркости Rec.709.
    static let lumaR: Float = 0.2126
    static let lumaG: Float = 0.7152
    static let lumaB: Float = 0.0722

    // MARK: - Уменьшение кадра

    // Рисует кадр в маленький контекст 256 × (пропорциональная высота, не больше 192).
    // Высокие (вертикальные) кадры сжимаются по высоте — на статистику по столбцам это не влияет.
    static func downscale(_ image: CGImage) -> ScopePixels? {
        guard image.width > 0, image.height > 0 else { return nil }
        let width = analysisWidth
        let proportional = Int((Double(image.height) * Double(width) / Double(image.width)).rounded())
        let height = min(max(proportional, 1), analysisMaxHeight)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                      | CGBitmapInfo.byteOrder32Big.rawValue)
        else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(rect)
        ctx.interpolationQuality = .low
        ctx.draw(image, in: rect)
        guard let data = ctx.data else { return nil }
        let count = ctx.bytesPerRow * height
        let bytes = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: count))
        return ScopePixels(width: width, height: height, bytesPerRow: ctx.bytesPerRow, bytes: bytes)
    }

    // MARK: - Гистограмма

    // Яркость пикселя 0…255 по Rec.709.
    @inline(__always)
    static func luma(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Float {
        lumaR * Float(r) + lumaG * Float(g) + lumaB * Float(b)
    }

    // Номер корзины 0…63 для значения 0…255.
    @inline(__always)
    static func bin(_ value: Float) -> Int {
        min(histogramBins - 1, max(0, Int(value) >> 2))
    }

    // Гистограмма яркости и каналов, каждая нормирована на свой максимум.
    static func histogram(_ pixels: ScopePixels) -> HistogramData {
        var l = [Float](repeating: 0, count: histogramBins)
        var r = l, g = l, b = l
        pixels.bytes.withUnsafeBufferPointer { p in
            for y in 0..<pixels.height {
                let row = y * pixels.bytesPerRow
                for x in 0..<pixels.width {
                    let i = row + x * 4
                    let pr = p[i], pg = p[i + 1], pb = p[i + 2]
                    l[bin(luma(pr, pg, pb))] += 1
                    r[Int(pr) >> 2] += 1
                    g[Int(pg) >> 2] += 1
                    b[Int(pb) >> 2] += 1
                }
            }
        }
        return HistogramData(luma: normalized(l), red: normalized(r), green: normalized(g), blue: normalized(b))
    }

    // Делит на максимум; пустой массив остаётся нулями (без деления на ноль).
    static func normalized(_ values: [Float]) -> [Float] {
        guard let peak = values.max(), peak > 0 else { return values }
        return values.map { $0 / peak }
    }

    // MARK: - Волновой монитор

    // Счётчики: [строка * 256 + столбец], строка 0 — значение 0 (низ шкалы).
    static func waveformCounts(_ pixels: ScopePixels) -> [UInt32] {
        var counts = [UInt32](repeating: 0, count: waveformColumns * waveformRows)
        let scale = Float(waveformRows - 1) / 255
        pixels.bytes.withUnsafeBufferPointer { p in
            for column in 0..<waveformColumns {
                let x = min(pixels.width - 1, column * pixels.width / waveformColumns)
                for y in 0..<pixels.height {
                    let i = y * pixels.bytesPerRow + x * 4
                    let value = luma(p[i], p[i + 1], p[i + 2])
                    let row = min(waveformRows - 1, Int(value * scale + 0.5))
                    counts[row * waveformColumns + column] += 1
                }
            }
        }
        return counts
    }

    // Яркость точки следа 0…1. Опорное значение постоянное (высота кадра), чтобы след не «дышал»
    // от кадра к кадру; логарифм и нижний порог держат видимыми даже редкие значения.
    static func traceLevel(count: UInt32, reference: Int) -> Float {
        guard count > 0 else { return 0 }
        let curve = log1p(Float(count)) / log1p(Float(max(reference, 1)))
        return min(1, 0.22 + 0.78 * curve)
    }

    // Картинка 256×128 RGBA (премультиплицированная): светло-серый след на прозрачном фоне, верх = 100%.
    static func waveformImage(counts: [UInt32], reference: Int) -> CGImage? {
        let w = waveformColumns, h = waveformRows
        guard counts.count == w * h else { return nil }
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let grey: Float = 235
        for row in 0..<h {
            let outRow = h - 1 - row
            for column in 0..<w {
                let level = traceLevel(count: counts[row * w + column], reference: reference)
                guard level > 0 else { continue }
                let i = (outRow * w + column) * 4
                let c = UInt8(grey * level)
                rgba[i] = c
                rgba[i + 1] = c
                rgba[i + 2] = c
                rgba[i + 3] = UInt8(255 * level)
            }
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue
                                                    | CGBitmapInfo.byteOrder32Big.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // Полный путь: кадр уже уменьшен → картинка волнового монитора.
    static func waveform(_ pixels: ScopePixels) -> CGImage? {
        waveformImage(counts: waveformCounts(pixels), reference: pixels.height)
    }

    // MARK: - Геометрия рамок

    // Самый большой прямоугольник пропорции aspect (ширина/высота) внутри rect, по центру.
    static func fittedRect(aspect: CGFloat, in rect: CGRect) -> CGRect {
        guard aspect > 0, rect.width > 0, rect.height > 0 else { return rect }
        var size = CGSize(width: rect.width, height: rect.width / aspect)
        if size.height > rect.height {
            size = CGSize(width: rect.height * aspect, height: rect.height)
        }
        return CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    // Безопасная зона: 90% по каждой стороне, по центру.
    static func safeAreaRect(in rect: CGRect, fraction: CGFloat = 0.9) -> CGRect {
        rect.insetBy(dx: rect.width * (1 - fraction) / 2, dy: rect.height * (1 - fraction) / 2)
    }

    // Линии сетки третей: пары точек (начало, конец).
    static func thirdsLines(in rect: CGRect) -> [(CGPoint, CGPoint)] {
        [1.0 / 3.0, 2.0 / 3.0].flatMap { (f: CGFloat) -> [(CGPoint, CGPoint)] in
            let x = rect.minX + rect.width * f
            let y = rect.minY + rect.height * f
            return [(CGPoint(x: x, y: rect.minY), CGPoint(x: x, y: rect.maxY)),
                    (CGPoint(x: rect.minX, y: y), CGPoint(x: rect.maxX, y: y))]
        }
    }

    // Прямоугольник пригоден для рисования: конечный и не пустой.
    static func isDrawable(_ rect: CGRect) -> Bool {
        rect.width > 1 && rect.height > 1
            && rect.origin.x.isFinite && rect.origin.y.isFinite
            && rect.width.isFinite && rect.height.isFinite
    }
}
