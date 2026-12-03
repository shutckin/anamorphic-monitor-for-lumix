import SwiftUI

// Раздел «Desqueeze в камере»: тот же коэффициент, что включён в меню камеры,
// подсказка по размеру кадра и сам размер кадра мелким шрифтом.
struct DesqueezeCameraSection: View {
    @ObservedObject var store: LensPresetStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Desqueeze в камере")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
            Text("Если в камере включён desqueeze, кадр уже приходит сжатым. Укажите здесь тот же коэффициент, монитор его учтёт.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            factorPicker
            if let suggested = store.suggestedCameraDesqueeze {
                suggestionBanner(suggested)
            }
            Text(frameSizeText)
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Выбор коэффициента

    private var factorBinding: Binding<Double> {
        Binding(
            get: { store.cameraDesqueeze },
            set: { store.setCameraDesqueeze($0) }
        )
    }

    private var factorPicker: some View {
        Picker("Desqueeze в камере", selection: factorBinding) {
            ForEach(DesqueezeCameraFactor.choices, id: \.value) { choice in
                Text(choice.label)
                    .monospacedDigit()
                    .tag(choice.value)
            }
        }
        .pickerStyle(.segmented)
        .frame(minHeight: 44)
    }

    // MARK: - Подсказка по размеру кадра

    private func suggestionBanner(_ factor: Double) -> some View {
        let isOff = factor == DesqueezeCameraFactor.off
        let label = DesqueezeCameraFactor.label(factor)
        let message = isOff
            ? String(localized: "Кадр приходит \(frameSizeValue): похоже, desqueeze в камере выключен")
            : String(localized: "Кадр приходит \(frameSizeValue): похоже, в камере включён desqueeze ×\(label)")
        let buttonTitle = isOff ? String(localized: "Выключить поправку") : String(localized: "Учесть ×\(label)")
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            Label(message, systemImage: "info.circle")
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            Button(buttonTitle) { store.setCameraDesqueeze(factor) }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(shape.fill(Color.white))
                .contentShape(shape)
                .buttonStyle(.plain)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(Color.white.opacity(0.08)))
    }

    // MARK: - Размер кадра

    private var frameSizeValue: String {
        let size = store.frameSize
        return "\(Int(size.width.rounded()))×\(Int(size.height.rounded()))"
    }

    private var frameSizeText: String {
        let size = store.frameSize
        guard size.width > 0, size.height > 0 else { return String(localized: "Кадр с камеры: картинки пока нет") }
        return String(localized: "Кадр с камеры: \(frameSizeValue)")
    }
}
