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
    @ObservedObject var settings: CameraSettingsModel
    let openSetting: CameraSetting?
    let onSelect: (CameraSetting) -> Void
    let recording: RecordingSettingsModel
    let isRecordingOpen: Bool
    let onRecording: () -> Void
    let onDiagnostics: () -> Void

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
            MonitorConnectionLabel(state: connection, cameraName: connectionText,
                                   showsName: density == .full)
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
                Text(frameText)
                    .font(.footnote.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityLabel("Частота и размер кадра: \(frameText)")
                    .padding(.trailing, 6)
            }
            if let battery = status.batteryPercent {
                MonitorBatteryLabel(percent: battery, showsPercent: density < .compactBattery)
            }
            MonitorOrientationLockButton(lock: OrientationLock.shared)
            diagnosticsButton
        }
    }

    private func cell(_ setting: CameraSetting, status: CameraStatus) -> some View {
        CameraSettingCell(status: status, setting: setting, openSetting: openSetting, onSelect: onSelect)
    }

    // MARK: - Состояние камеры

    private var hasFrames: Bool { live.isRunning && live.fps > 0 }

    private var hasCamera: Bool { ptp.connectedCamera != nil && ptp.cameraName != "—" }

    private var connection: MonitorConnectionState {
        if hasFrames { return .streaming }
        return hasCamera ? .connecting : .absent
    }

    private var connectionText: String {
        connection == .absent ? String(localized: "Нет камеры") : ptp.cameraName
    }

    private var frameText: String {
        String(localized: "\(Int(live.fps.rounded())) к/с · \(live.frameSize)")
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
