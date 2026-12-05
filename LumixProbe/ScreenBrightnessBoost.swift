import SwiftUI
import UIKit

// Запас яркости HDR, который сейчас даёт экран (во сколько раз ярче обычного белого можно показать).
// Пишет рендер (главный поток), читают настройки яркости и журнал.
final class MonitorBrightnessStatus: ObservableObject {
    static let shared = MonitorBrightnessStatus()

    @Published private(set) var headroom: Double = 1

    // Обновляем только заметные изменения, чтобы не перерисовывать интерфейс на каждом кадре.
    func report(headroom value: Double) {
        guard abs(value - headroom) >= 0.05 else { return }
        headroom = value
    }
}

// Одна на всё приложение исходная яркость экрана: даже если монитор пересоздастся,
// «исходной» не станет уже поднятая до максимума яркость.
final class ScreenBrightnessKeeper {
    static let shared = ScreenBrightnessKeeper()

    private var savedBrightness: CGFloat?

    // Запомнить яркость (один раз) и поставить максимум. Возвращает прежнюю яркость, если запомнили сейчас.
    func engage(_ screen: UIScreen) -> CGFloat? {
        var justSaved: CGFloat?
        if savedBrightness == nil {
            savedBrightness = screen.brightness
            justSaved = screen.brightness
        }
        screen.brightness = 1
        return justSaved
    }

    // Вернуть запомненную яркость. Возвращает её, если было что возвращать.
    func restore(_ screen: UIScreen?) -> CGFloat? {
        guard let saved = savedBrightness else { return nil }
        savedBrightness = nil
        screen?.brightness = saved
        return saved
    }
}

// Экран на максимум, пока открыт монитор. Исходная яркость возвращается, когда режим выключили,
// монитор закрыли или приложение ушло в фон. Короткая потеря фокуса (пункт управления, баннер звонка)
// яркость не сбрасывает, чтобы на улице экран не мигал.
struct ScreenBrightnessBoost: ViewModifier {
    let screenMax: Bool
    let hdr: Bool
    let log: ProbeLog

    @Environment(\.scenePhase) private var scenePhase
    private let keeper = ScreenBrightnessKeeper.shared

    func body(content: Content) -> some View {
        content
            .onAppear { sync() }
            .onDisappear { restore() }
            .onChange(of: screenMax) { sync() }
            .onChange(of: scenePhase) { sync() }
            .onChange(of: hdr) { _, isOn in
                if isOn { logHeadroomSoon() }
            }
    }

    private func sync() {
        guard screenMax, scenePhase != .background else { return restore() }
        // Неактивную сцену не трогаем: максимум ставим, только когда приложение снова впереди.
        guard scenePhase == .active, let screen = Self.screen else { return }
        if let was = keeper.engage(screen) {
            log.add("Яркость: экран на максимум (было \(Self.percent(was))).")
        }
    }

    private func restore() {
        guard let saved = keeper.restore(Self.screen) else { return }
        log.add("Яркость: экран вернули на \(Self.percent(saved)).")
    }

    private static func percent(_ value: CGFloat) -> String {
        "\(Int((value * 100).rounded()))%"
    }

    // Запас появляется не сразу после включения, поэтому смотрим через пару секунд.
    private func logHeadroomSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            guard let screen = Self.screen else { return }
            let current = String(format: "%.2f", screen.currentEDRHeadroom)
            let potential = String(format: "%.2f", screen.potentialEDRHeadroom)
            log.add("Яркость: запас HDR сейчас ×\(current), наибольший у экрана ×\(potential).")
        }
    }

    private static var screen: UIScreen? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.screen
    }
}
