import SwiftUI

// Верхний край кадра, как на кинокамере. Слева связь с камерой и запись,
// по центру ISO, выдержка и баланс белого, рядом настройки записи («MP4 Lite · 25p»),
// справа частота и размер кадра, батарея, фиксация ориентации и диагностика.
// На узком экране менее важное уходит по очереди: имя камеры, частота кадра, тип файла в настройках записи,
// затем настройки записи целиком, подпись REC и, наконец, проценты батареи (значок остаётся).
// Значения камеры, запись, батарея, фиксация ориентации и диагностика остаются всегда. За камерой следит только эта строка,
// поэтому частые обновления кадров не перерисовывают весь экран.
struct MonitorTopBar: View {
    @ObservedObject var ptp: PTPProbe
    @ObservedObject var live: PTPLiveView
    @ObservedObject var wifi: LumixLiveStream
    @ObservedObject var settings: CameraSettingsModel
    let openSetting: CameraSetting?
    let onSelect: (CameraSetting) -> Void
    let recording: RecordingSettingsModel
    let isRecordingOpen: Bool
    let onRecording: () -> Void
    let onDiagnostics: () -> Void
    let onWireless: () -> Void

    static let height: CGFloat = 50

    // Насколько плотно собрана строка: каждый следующий уровень прячет ещё один элемент.
    private enum Density: Int, Comparable {
        case full, noName, noFrame, shortRecording, noRecording, compactRecord, compactBattery

        static func < (lhs: Density, rhs: Density) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    var body: some View {
        // Берётся первый вариант, который помещается целиком; последний умеет сжиматься.
        ViewThatFits(in: .horizontal) {
            row(.full)
            row(.noName)
            row(.noFrame)
            row(.shortRecording)
            row(.noRecording)
            row(.compactRecord)
            row(.compactBattery)
        }
        .padding(.leading, 12)
        .padding(.trailing, 2)
        .frame(height: Self.height)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private func row(_ density: Density) -> some View {
        let status = settings.status
        return HStack(spacing: 4) {
            // Касание по значку связи открывает окно «Без провода».
            Button(action: onWireless) {
                MonitorConnectionLabel(state: connection, cameraName: connectionText,
                                       showsName: density == .full, isWireless: isWireless)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Открывает подключение по Wi-Fi")
            MonitorRecordIndicator(record: status.record, showsText: density < .compactRecord)
            Spacer(minLength: 6)
            HStack(spacing: 2) {
                cell(.iso, status: status)
                cell(.shutter, status: status)
                cell(.whiteBalance, status: status)
                if density < .noRecording {
                    MonitorRecordingChip(recording: recording, showsFileType: density < .shortRecording,
                                         isSelected: isRecordingOpen, action: onRecording)
                }
            }
            Spacer(minLength: 6)
            if hasFrames, density < .noFrame {
                if hasCableFrames {
                    // По кабелю касание открывает выбор качества картинки (сжатие JPEG у камеры).
                    Menu {
                        Picker("Качество картинки", selection: qualityBinding) {
                            ForEach(CableLiveQuality.allCases) { option in
                                Text(option.label).tag(option)
                            }
                        }
                        if !live.qualityAccepted {
                            Text("Камера не приняла, идёт обычное")
                        }
                    } label: {
                        frameLabel
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityHint("Выбор качества картинки по кабелю")
                } else {
                    frameLabel
                }
            }
            if let battery = status.batteryPercent {
                MonitorBatteryLabel(percent: battery, showsPercent: density < .compactBattery)
            }
            MonitorOrientationLockButton(lock: OrientationLock.shared)
            diagnosticsButton
        }
    }

    private var frameLabel: some View {
        Text(frameText)
            .font(.footnote.weight(.medium))
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.85))
            .lineLimit(1)
            .fixedSize()
            .accessibilityLabel("Частота и размер кадра: \(frameText)")
            .padding(.trailing, 6)
    }

    private var qualityBinding: Binding<CableLiveQuality> {
        Binding(get: { live.quality }, set: { live.setQuality($0) })
    }

    private func cell(_ setting: CameraSetting, status: CameraStatus) -> some View {
        CameraSettingCell(status: status, setting: setting, openSetting: openSetting, onSelect: onSelect)
    }

    // MARK: - Состояние камеры

    // Во время перезапуска (смена качества) надпись и меню не прячем.
    private var hasCableFrames: Bool { (live.isRunning || live.isRestarting) && live.fps > 0 }

    // Картинка по Wi-Fi: поток открыт или открывается (кабель его останавливает, двух сразу не бывает).
    private var isWireless: Bool { wifi.phase == .streaming || wifi.phase == .starting }

    private var hasFrames: Bool { hasCableFrames || (wifi.phase == .streaming && wifi.fps > 0) }

    private var hasCamera: Bool { ptp.connectedCamera != nil && ptp.cameraName != "—" }

    private var connection: MonitorConnectionState {
        if hasFrames { return .streaming }
        return hasCamera || isWireless ? .connecting : .absent
    }

    private var connectionText: String {
        if isWireless && !hasCableFrames { return String(localized: "Wi-Fi") }
        return connection == .absent ? String(localized: "Нет камеры") : ptp.cameraName
    }

    private var frameText: String {
        hasCableFrames
            ? String(localized: "\(Int(live.fps.rounded())) к/с · \(live.frameSize)")
            : String(localized: "\(Int(wifi.fps.rounded())) к/с · \(wifi.frameSize)")
    }

    private var diagnosticsButton: some View {
        Button(action: onDiagnostics) {
            Image(systemName: "stethoscope")
                .font(.body.weight(.medium))
                .foregroundStyle(.white.opacity(0.9))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Диагностика")
    }
}
