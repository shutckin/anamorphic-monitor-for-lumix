import CoreGraphics
import Foundation
import Metal
import MetalKit
import simd

// Вершина для шейдера. Раскладка должна совпадать с MonitorVertex в MonitorShaders.swift.
private struct MonitorVertex {
    var position: SIMD2<Float>
    var texCoord: SIMD2<Float>
}

// Рисует последний кадр камеры через Metal.
//
// Потоки:
// - enqueue(_:) вызывается на фоновой очереди декодирования: там кадр превращается в текстуру,
//   чтобы главный поток не тратил время на загрузку пикселей.
// - Всё остальное (настройка вида, смена преобразования, сама отрисовка) — только в главном потоке.
// - Общие данные между ними (последняя текстура и флаг «отрисовка уже запрошена») — под замком.
final class MetalRenderer: NSObject, MTKViewDelegate {

    private enum ShaderName {
        static let vertex = "monitorVertex"
        static let fragment = "monitorFragment"
    }

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let sampler: MTLSamplerState
    // Загрузчик используется только с одной (последовательной) очереди декодирования.
    private let textureLoader: MTKTextureLoader

    // Защищено lock: пишется из фона, читается в главном потоке.
    private let lock = NSLock()
    private var latestTexture: MTLTexture?
    private var drawScheduled = false

    // Только главный поток.
    private weak var view: MTKView?
    private var transform = AnamorphicTransform.identity
    private var zoom: Double = 1
    private var center = CGPoint(x: 0.5, y: 0.5)
    // Параметры инструментов без размера текселя: его подставляет draw по текущей текстуре.
    private var toolUniforms = MonitorUniforms()

    // Возвращает nil, если на устройстве нет Metal или не собрались шейдеры:
    // тогда вместо картинки показываем заглушку, а не падаем.
    init?(pixelFormat: MTLPixelFormat = .bgra8Unorm) {
        guard
            let device = MTLCreateSystemDefaultDevice(),
            let commandQueue = device.makeCommandQueue(),
            let pipeline = Self.makePipeline(device: device, pixelFormat: pixelFormat),
            let sampler = Self.makeSampler(device: device)
        else { return nil }
        self.device = device
        self.commandQueue = commandQueue
        self.pipeline = pipeline
        self.sampler = sampler
        self.textureLoader = MTKTextureLoader(device: device)
        super.init()
    }

    // MARK: - Настройка вида (главный поток)

    // Создаёт MTKView, который рисует только по запросу, а не 60 раз в секунду:
    // камера даёт ~25 кадров, лишние перерисовки только греют телефон.
    @MainActor
    func makeView() -> MTKView {
        let view = MTKView(frame: .zero, device: device)
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.isOpaque = true
        view.backgroundColor = .black
        view.isPaused = true
        view.enableSetNeedsDisplay = false
        view.delegate = self
        self.view = view
        return view
    }

    // Новое преобразование или инструменты: перерисовываем, только если поменялось то, что видно в кадре.
    // Сравниваем не все настройки целиком: гистограмма, сетка и рамки рисуются не здесь.
    @MainActor
    func update(transform: AnamorphicTransform, tools: MonitorToolSettings) {
        let zoom = tools.effectiveZoom
        let center = tools.effectiveCenter
        let uniforms = Self.toolUniforms(from: tools)
        guard transform != self.transform || zoom != self.zoom
                || center != self.center || uniforms != toolUniforms else { return }
        self.transform = transform
        self.zoom = zoom
        self.center = center
        toolUniforms = uniforms
        requestDraw()
    }

    // Переводит настройки в числа для шейдера (раскладка описана у MonitorUniforms).
    private static func toolUniforms(from tools: MonitorToolSettings) -> MonitorUniforms {
        let sensitivity = Float(min(max(tools.peakingSensitivity, 0), 1))
        // Чем выше чувствительность, тем ниже порог: от 0.30 (только резкие границы) до 0.06.
        let peakingThreshold = 0.30 + (0.06 - 0.30) * sensitivity
        let zebraLevel = Float(min(max(tools.zebraLevel, MonitorToolSettings.zebraRange.lowerBound),
                                   MonitorToolSettings.zebraRange.upperBound))
        return MonitorUniforms(
            texelAndLevels: SIMD4(0, 0, peakingThreshold, zebraLevel),
            peakingColor: SIMD4(tools.peakingColor.rgb, tools.peakingEnabled ? 1 : 0),
            flags: SIMD4(tools.zebraEnabled ? 1 : 0, tools.falseColorEnabled ? 1 : 0, 0, 0)
        )
    }

    // MARK: - Приём кадров (фоновая очередь)

    // Превращает кадр в текстуру и запоминает как самый свежий. Старый кадр просто заменяется:
    // если экран не успел его показать, он уже не нужен.
    func enqueue(_ image: CGImage) {
        guard let texture = makeTexture(from: image) else { return }
        lock.withLock { latestTexture = texture }
        requestDraw()
    }

    private func makeTexture(from image: CGImage) -> MTLTexture? {
        // Значения обёрнуты в NSNumber: словарь нетипизированный, и неверный тип
        // молча сломался бы только во время работы.
        let options: [MTKTextureLoader.Option: Any] = [
            .origin: MTKTextureLoader.Origin.topLeft,
            .SRGB: NSNumber(value: false),
            .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue),
            .textureStorageMode: NSNumber(value: MTLStorageMode.private.rawValue)
        ]
        return try? textureLoader.newTexture(cgImage: image, options: options)
    }

    // MARK: - Запрос отрисовки (любой поток)

    // Склеивает запросы: пока одна отрисовка ждёт в очереди главного потока, новые не добавляются.
    // Так при подтормаживании интерфейса кадры не копятся, а показывается сразу самый свежий.
    func requestDraw() {
        let shouldSchedule: Bool = lock.withLock {
            if drawScheduled { return false }
            drawScheduled = true
            return true
        }
        guard shouldSchedule else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.performScheduledDraw() }
        }
    }

    @MainActor
    private func performScheduledDraw() {
        // Флаг снимаем до отрисовки: кадр, пришедший во время рисования, закажет следующую.
        lock.withLock { drawScheduled = false }
        view?.draw()
    }

    // MARK: - MTKViewDelegate (главный поток)

    @MainActor
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        // Новый размер ещё может не примениться к виду, поэтому рисуем чуть позже, через общую очередь.
        requestDraw()
    }

    @MainActor
    func draw(in view: MTKView) {
        let texture = lock.withLock { latestTexture }
        guard
            let drawable = view.currentDrawable,
            let pass = view.currentRenderPassDescriptor,
            let commandBuffer = commandQueue.makeCommandBuffer(),
            let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass)
        else { return }
        // Без текстуры проход только очищает экран в чёрный (clearColor).
        if let texture {
            encodeQuad(encoder: encoder, texture: texture, drawableSize: view.drawableSize)
        }
        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    // MARK: - Отрисовка

    @MainActor
    private func encodeQuad(encoder: MTLRenderCommandEncoder, texture: MTLTexture, drawableSize: CGSize) {
        let source = CGSize(width: texture.width, height: texture.height)
        let quad = transform.quad(source: source, drawable: drawableSize, zoom: zoom, center: center)
        guard quad.positions.count == 4, quad.texCoords.count == 4 else { return }
        // Четыре вершины — 64 байта: передаём прямо в команде, без отдельного буфера на каждый кадр.
        var vertices = (
            MonitorVertex(position: quad.positions[0], texCoord: quad.texCoords[0]),
            MonitorVertex(position: quad.positions[1], texCoord: quad.texCoords[1]),
            MonitorVertex(position: quad.positions[2], texCoord: quad.texCoords[2]),
            MonitorVertex(position: quad.positions[3], texCoord: quad.texCoords[3])
        )
        encoder.setRenderPipelineState(pipeline)
        withUnsafeBytes(of: &vertices) { bytes in
            guard let base = bytes.baseAddress else { return }
            encoder.setVertexBytes(base, length: bytes.count, index: 0)
        }
        // Параметры инструментов — 48 байт на стеке, тоже без отдельного буфера.
        var uniforms = toolUniforms
        uniforms.texelAndLevels.x = 1 / Float(max(texture.width, 1))
        uniforms.texelAndLevels.y = 1 / Float(max(texture.height, 1))
        withUnsafeBytes(of: &uniforms) { bytes in
            guard let base = bytes.baseAddress else { return }
            encoder.setFragmentBytes(base, length: MemoryLayout<MonitorUniforms>.stride, index: 0)
        }
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentSamplerState(sampler, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    // MARK: - Сборка объектов Metal

    private static func makePipeline(device: MTLDevice, pixelFormat: MTLPixelFormat) -> MTLRenderPipelineState? {
        guard
            let library = try? device.makeLibrary(source: MonitorShaders.source, options: nil),
            let vertexFunction = library.makeFunction(name: ShaderName.vertex),
            let fragmentFunction = library.makeFunction(name: ShaderName.fragment)
        else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        return try? device.makeRenderPipelineState(descriptor: descriptor)
    }

    // Линейная фильтрация — гладкое растяжение; clampToEdge — без «ореола» с противоположного края.
    private static func makeSampler(device: MTLDevice) -> MTLSamplerState? {
        let descriptor = MTLSamplerDescriptor()
        descriptor.minFilter = .linear
        descriptor.magFilter = .linear
        descriptor.sAddressMode = .clampToEdge
        descriptor.tAddressMode = .clampToEdge
        return device.makeSamplerState(descriptor: descriptor)
    }
}
