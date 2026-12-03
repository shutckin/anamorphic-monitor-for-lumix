import SwiftUI
import UIKit

// Фиксация ориентации экрана поверх автоповорота iPhone. Одно касание запоминает текущую ориентацию
// (портрет, альбом влево или вправо) и больше не даёт интерфейсу поворачиваться; второе касание
// возвращает все три ориентации из настроек проекта. Выбор хранится между запусками:
// система спрашивает маску у делегата приложения ещё до первого экрана, поэтому приложение
// сразу открывается в зафиксированной ориентации.
@MainActor
final class OrientationLock: ObservableObject {
    static let shared = OrientationLock()

    // Зафиксированная ориентация; nil — экран поворачивается как обычно.
    @Published private(set) var locked: UIInterfaceOrientation?

    // Журнал диагностики: туда уходят ошибки поворота.
    weak var log: ProbeLog?

    private static let storageKey = "orientationLock.locked"

    private init() {
        let raw = UserDefaults.standard.integer(forKey: Self.storageKey)
        locked = UIInterfaceOrientation(rawValue: raw).flatMap { Self.mask(for: $0) != nil ? $0 : nil }
    }

    var isLocked: Bool { locked != nil }

    // Что отдаёт делегат приложения: одна ориентация или все из настроек проекта.
    var mask: UIInterfaceOrientationMask {
        locked.flatMap(Self.mask(for:)) ?? Self.unlockedMask
    }

    func toggle() {
        if isLocked {
            setLocked(nil)
        } else {
            setLocked(Self.activeScene?.effectiveGeometry.interfaceOrientation ?? .portrait)
        }
    }

    // Повторно применить сохранённую фиксацию (при запуске), на случай если экран уже повернулся.
    func reapply() {
        guard isLocked else { return }
        apply()
    }

    private func setLocked(_ orientation: UIInterfaceOrientation?) {
        // Неизвестная ориентация (телефон лежит плашмя) фиксируется как портрет.
        let value = orientation.map { Self.mask(for: $0) != nil ? $0 : .portrait }
        locked = value
        if let value {
            UserDefaults.standard.set(value.rawValue, forKey: Self.storageKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.storageKey)
        }
        log?.add(value.map { "Ориентация: зафиксирована (\(Self.name($0)))" } ?? "Ориентация: фиксация снята")
        apply()
    }

    // Сначала просим контроллер перечитать разрешённые ориентации, потом просим сцену повернуться.
    private func apply() {
        guard let scene = Self.activeScene else { return }
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { [weak self] error in
            let text = "Ориентация: система не повернула экран: \(error.localizedDescription)"
            Task { @MainActor in self?.log?.add(text) }
        }
    }

    // MARK: - Помощники

    private static var activeScene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
    }

    // На iPhone в настройках проекта три ориентации, на iPad все четыре.
    private static var unlockedMask: UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
    }

    private static func mask(for orientation: UIInterfaceOrientation) -> UIInterfaceOrientationMask? {
        switch orientation {
        case .portrait: return .portrait
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        case .portraitUpsideDown:
            return UIDevice.current.userInterfaceIdiom == .pad ? .portraitUpsideDown : nil
        case .unknown: return nil
        @unknown default: return nil
        }
    }

    private static func name(_ orientation: UIInterfaceOrientation) -> String {
        switch orientation {
        case .portrait: return "портрет"
        case .landscapeLeft: return "альбом, влево"
        case .landscapeRight: return "альбом, вправо"
        case .portraitUpsideDown: return "портрет вверх ногами"
        default: return "неизвестно"
        }
    }
}

// Делегат приложения: система спрашивает у него, в какие ориентации можно поворачивать интерфейс.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        OrientationLock.shared.mask
    }
}
