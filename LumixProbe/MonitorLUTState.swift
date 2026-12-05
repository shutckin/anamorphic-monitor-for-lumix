import Combine
import Foundation
import Metal

// Текущий LUT для рендера: загрузка файла в фоне и готовая 3D-текстура для шейдера.
// Всё, кроме самой загрузки, только в главном потоке (как и остальное состояние MetalRenderer).
final class MonitorLUTState {

    // Готов ли загруженный LUT (иначе шейдер его не применяет).
    private(set) var isReady = false
    // Текстура, которая всегда привязана к шейдеру: загруженный LUT или нейтральный 2×2×2.
    private(set) var texture: MTLTexture
    // Для шейдера: xyz = DOMAIN_MIN, w = размер N; xyz = DOMAIN_MAX.
    private(set) var domainMinAndSize = SIMD4<Float>(0, 0, 0, 2)
    private(set) var domainMax = SIMD4<Float>(1, 1, 1, 0)

    private let device: MTLDevice
    private let neutral: MTLTexture
    private let library: LUTLibrary
    private var requestedName: String?
    private var loadedRevision = -1
    private var onReady: () -> Void = {}
    private var revisionObserver: AnyCancellable?
    private let loadQueue = DispatchQueue(label: "monitor.lut.load", qos: .userInitiated)

    // Создавать в главном потоке: здесь же впервые создаётся LUTLibrary.shared.
    init?(device: MTLDevice, library: LUTLibrary = .shared) {
        guard let neutral = Self.makeNeutral(device: device) else { return nil }
        self.device = device
        self.neutral = neutral
        self.library = library
        texture = neutral
        // Файл выбранного LUT заменили новым с тем же именем: перечитываем.
        revisionObserver = library.$revision
            .dropFirst()
            .sink { [weak self] _ in self?.reloadIfChanged() }
    }

    // Новое имя LUT: грузим в фоне, по готовности onReady (главный поток) просит перерисовку.
    // Старый LUT остаётся на экране, пока не готов новый, чтобы картинка не мигала логом.
    func request(_ name: String?, onReady: @escaping () -> Void) {
        self.onReady = onReady
        guard name != requestedName else { return }
        requestedName = name
        guard let name else {
            reset()
            return onReady()
        }
        load(name)
    }

    private func reloadIfChanged() {
        guard let name = requestedName, loadedRevision != library.revision else { return }
        load(name)
    }

    private func load(_ name: String) {
        let device = device
        let library = library
        let revision = library.revision
        loadQueue.async { [weak self] in
            let result: Result<(CubeLUT, MTLTexture), LUTLibraryError>
            do throws(LUTLibraryError) {
                let lut = try library.load(name)
                if let texture = lut.makeTexture(device: device) {
                    result = .success((lut, texture))
                } else {
                    result = .failure(.unreadable)
                }
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.requestedName == name else { return }
                self.loadedRevision = revision
                self.apply(result, name: name)
                self.onReady()
            }
        }
    }

    private func apply(_ result: Result<(CubeLUT, MTLTexture), LUTLibraryError>, name: String) {
        switch result {
        case .success(let (lut, texture)):
            self.texture = texture
            domainMinAndSize = SIMD4(lut.domainMin, Float(lut.size))
            domainMax = SIMD4(lut.domainMax, 0)
            isReady = true
            library.markLoaded(name)
        case .failure:
            // Чужой LUT на экране хуже, чем никакого: сбрасываем и сообщаем в настройки.
            reset()
            library.markFailed(name)
        }
    }

    private func reset() {
        texture = neutral
        domainMinAndSize = SIMD4(0, 0, 0, 2)
        domainMax = SIMD4(1, 1, 1, 0)
        isReady = false
    }

    // Нейтральный LUT 2×2×2 (цвет не меняется): шейдеру всегда есть что привязать.
    private static func makeNeutral(device: MTLDevice) -> MTLTexture? {
        var values: [SIMD4<Float>] = []
        for b in 0...1 {
            for g in 0...1 {
                for r in 0...1 {
                    values.append(SIMD4(Float(r), Float(g), Float(b), 1))
                }
            }
        }
        let lut = CubeLUT(title: nil, size: 2, domainMin: .zero, domainMax: .one, values: values)
        return lut.makeTexture(device: device)
    }
}
