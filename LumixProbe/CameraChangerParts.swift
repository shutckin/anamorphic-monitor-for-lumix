import SwiftUI

// Части панели изменения значения камеры: стрелки с крупным значением, ряд популярных значений,
// полный список и пояснение вместо списка.

// MARK: - Стрелки и значение

// Крупное текущее значение посередине, по бокам стрелки «предыдущее / следующее».
struct CameraStepperRow: View {
    let title: String
    let value: String?
    let isApplying: Bool
    let canStepBack: Bool
    let canStepForward: Bool
    let onStep: (Int) -> Void

    var body: some View {
        HStack(spacing: 12) {
            CameraChangerArrow(systemImage: "chevron.left", label: String(localized: "Предыдущее значение"),
                               isEnabled: canStepBack) { onStep(-1) }
            Spacer(minLength: 0)
            Text(value ?? "—")
                .font(.system(size: 34, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .opacity(isApplying ? 0.7 : 1)
                .contentTransition(.numericText())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityValue(value ?? String(localized: "нет значения"))
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: if canStepForward { onStep(1) }
                    case .decrement: if canStepBack { onStep(-1) }
                    @unknown default: break
                    }
                }
            Spacer(minLength: 0)
            CameraChangerArrow(systemImage: "chevron.right", label: String(localized: "Следующее значение"),
                               isEnabled: canStepForward) { onStep(1) }
        }
    }
}

// Круглая кнопка-стрелка 52×52 точки, удобная под большой палец.
struct CameraChangerArrow: View {
    let systemImage: String
    let label: String
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .background(Circle().fill(Color.white.opacity(0.14)))
                .contentShape(Circle())
        }
        .buttonStyle(CameraArrowButtonStyle())
        .opacity(isEnabled ? 1 : 0.3)
        .disabled(!isEnabled)
        .accessibilityLabel(label)
    }
}

private struct CameraArrowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

// MARK: - Популярные и все значения

// Популярные значения одной строкой; если не помещаются, строку можно прокрутить.
struct CameraPopularRow: View {
    let values: [CameraValue]
    let selectedRaw: UInt32?
    let onChoose: (CameraValue) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(values) { value in
                    CameraValueChip(option: value, isSelected: value.raw == selectedRaw) { onChoose(value) }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }
}

// Все допустимые значения сеткой с прокруткой; при открытии видно текущее.
struct CameraAllValuesGrid: View {
    let values: [CameraValue]
    let selectedRaw: UInt32?
    let onChoose: (CameraValue) -> Void

    private let columns = [GridItem(.adaptive(minimum: 76), spacing: 6)]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(values) { value in
                        CameraValueChip(option: value, isSelected: value.raw == selectedRaw) { onChoose(value) }
                            .id(value.raw)
                    }
                }
            }
            .frame(maxHeight: 156)
            .onAppear {
                guard let selectedRaw else { return }
                DispatchQueue.main.async { proxy.scrollTo(selectedRaw, anchor: .center) }
            }
        }
    }
}

// Капсула с одним значением. Выбранное — белая капсула с чёрным текстом.
struct CameraValueChip: View {
    let option: CameraValue
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(option.label)
                .font(.callout.weight(isSelected ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(isSelected ? Color.black : Color.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 12)
                .frame(minWidth: 56, maxWidth: .infinity, minHeight: 40)
                .background(Capsule().fill(isSelected ? Color.white : Color.white.opacity(0.12)))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Пояснение

// Пояснение вместо значений: заголовок и необязательная подсказка.
struct CameraChangerMessage: View {
    let title: String
    let hint: String?

    var body: some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.headline)
                .foregroundStyle(.white.opacity(0.9))
                .multilineTextAlignment(.center)
            if let hint {
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}
